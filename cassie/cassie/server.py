"""Cassie's server: one WebSocket (/ws) the Santiago add-on talks to, and /api/health.

The protocol is a small part of Cassie's own (her `<css-voicebot>` element's protocol v2), with Santiago's context added:

  app -> server   hello | context {context} | text {turn, text, lang?} | audio {turn, mime: audio/wav, data: base64}
                  | interrupt {turn} | reset
  server -> app   ready {stt, tts, llm} | transcript {turn, text, lang} | status {turn, text}
                  | say {turn, seq, text, lang, mime, audio: base64 | null} | ui {turn, cards} | cancel {turn}
                  | done {turn} | error {turn, code, message}

A new question while one is being answered drops the old one (talking over Cassie). Nothing said is logged.

    CASSIE_ORIGINS   pages allowed to connect (comma separated); default the local dev server and the live app
    CASSIE_TOKEN     if set, the page must send ?token=<it>
"""
from __future__ import annotations

import asyncio
import base64
import binascii
import hmac
import json
import os
import threading
import time
from contextlib import asynccontextmanager
from typing import Any

from fastapi import FastAPI, WebSocket, WebSocketDisconnect

from . import llm as llm_mod
from .brain import Session
from .reader import LANGS
from .stt import Recognizer, decode_wav
from .transit import OpenTransport, Transit
from .tts import Voice

DEFAULT_ORIGINS = ("http://localhost:8000", "http://127.0.0.1:8000", "https://justmycode37.github.io")
MAX_MESSAGE = 4 * 1024 * 1024  # a minute of 16 kHz WAV in base64 is ~2.6 MB
MAX_TURNS_PER_MINUTE = 30


def allowed_origins() -> set[str]:
    raw = os.environ.get("CASSIE_ORIGINS", "").strip()
    return {o.strip().rstrip("/") for o in raw.split(",") if o.strip()} if raw else set(DEFAULT_ORIGINS)


def origin_ok(origin: str | None, allowed: set[str]) -> bool:
    """No Origin: not a browser (a script, a test), which a page cannot pretend to be. '*' allows every page."""
    return origin is None or "*" in allowed or origin.rstrip("/") in allowed


def token_ok(given: str | None) -> bool:
    want = os.environ.get("CASSIE_TOKEN", "")
    return not want or hmac.compare_digest(want.encode(), (given or "").encode())


class Services:
    def __init__(self, transit: Transit, llm: llm_mod.LLM | None, voice: Voice, stt: Recognizer):
        self.transit, self.llm, self.voice, self.stt = transit, llm, voice, stt


class Connection:
    def __init__(self, socket: WebSocket, services: Services):
        self.socket, self.s = socket, services
        self.session = Session(services.transit, services.llm)
        self.task: asyncio.Task | None = None
        self.dropped: threading.Event | None = None
        self.turn = -1
        self.send_lock = asyncio.Lock()
        self.recent: list[float] = []

    async def send(self, msg: dict[str, Any]) -> None:
        async with self.send_lock:
            await self.socket.send_json(msg)

    def ready_message(self) -> dict[str, Any]:
        return {"type": "ready", "stt": self.s.stt.name, "tts": self.s.voice.name,
                "llm": self.s.llm.name if self.s.llm else "rules", "langs": list(LANGS)}

    async def drop(self, notify: bool = True) -> None:
        """Stops the turn being answered (its audio too, on the page: `cancel`)."""
        task, self.task = self.task, None
        if self.dropped:
            self.dropped.set()
        if task and not task.done():
            task.cancel()
            try:
                await task
            except (asyncio.CancelledError, Exception):
                pass
            if notify:
                await self.send({"type": "cancel", "turn": self.turn})

    def too_many(self) -> bool:
        now = time.monotonic()
        self.recent = [t for t in self.recent if now - t < 60]
        if len(self.recent) >= MAX_TURNS_PER_MINUTE:
            return True
        self.recent.append(now)
        return False

    async def handle(self, msg: Any) -> None:
        if not isinstance(msg, dict):
            return
        kind = msg.get("type")
        if kind == "hello":
            await self.send(self.ready_message())
        elif kind == "context":
            self.session.set_context(msg.get("context"))
        elif kind == "reset":
            await self.drop()
            ctx = self.session.context
            self.session = Session(self.s.transit, self.s.llm)
            self.session.context = ctx
        elif kind == "interrupt":
            await self.drop()
        elif kind in ("text", "audio"):
            turn = msg.get("turn")
            if not isinstance(turn, int) or turn < 0:
                await self.send({"type": "error", "turn": None, "code": "bad_turn", "message": "turn must be a number"})
                return
            if self.too_many():
                await self.send({"type": "error", "turn": turn, "code": "busy", "message": "Too many questions"})
                await self.send({"type": "done", "turn": turn})  # (the client stops waiting for an answer)
                return
            await self.drop(notify=self.turn != turn)
            self.turn = turn
            self.dropped = threading.Event()
            lang = msg.get("lang") if msg.get("lang") in LANGS else None
            if kind == "text":
                text = msg.get("text")
                if not isinstance(text, str) or not text.strip():
                    return
                self.task = asyncio.create_task(self.answer(turn, text, lang))
            else:
                data = msg.get("data")
                if not isinstance(data, str) or msg.get("mime", "audio/wav") != "audio/wav":
                    await self.send({"type": "error", "turn": turn, "code": "bad_audio", "message": "WAV expected"})
                    await self.send({"type": "done", "turn": turn})
                    return
                self.task = asyncio.create_task(self.hear(turn, data, lang, self.dropped))

    async def hear(self, turn: int, data: str, lang: str | None, dropped: threading.Event) -> None:
        if not self.s.stt.ready:
            await self.send({"type": "error", "turn": turn, "code": "stt_unavailable",
                             "message": f"Speech recognition is {self.s.stt.state}"})
            await self.send({"type": "done", "turn": turn})
            return
        try:
            x = decode_wav(base64.b64decode(data, validate=True))
        except (ValueError, binascii.Error):
            await self.send({"type": "error", "turn": turn, "code": "bad_audio", "message": "Unreadable audio"})
            await self.send({"type": "done", "turn": turn})
            return
        try:
            text, heard_lang = await asyncio.to_thread(self.s.stt.transcribe, x, dropped)
        except Exception as e:
            print(f"stt failed: {e.__class__.__name__}", flush=True)
            await self.send({"type": "error", "turn": turn, "code": "stt_failed", "message": "Speech recognition failed"})
            await self.send({"type": "done", "turn": turn})
            return
        await self.send({"type": "transcript", "turn": turn, "text": text, "lang": heard_lang})
        if not text:
            await self.send({"type": "done", "turn": turn})  # silence or noise: back to listening, nothing said
            return
        await self.answer(turn, text, heard_lang or lang)

    async def answer(self, turn: int, text: str, lang: str | None) -> None:
        seq = 0
        try:
            async for ev in self.session.turn(text, lang):
                if "status" in ev:
                    await self.send({"type": "status", "turn": turn, "text": ev["status"]})
                elif "say" in ev:
                    audio = await self.s.voice.speak(ev["say"], self.session.lang)
                    await self.send({"type": "say", "turn": turn, "seq": seq, "text": ev["say"],
                                     "lang": self.session.lang, "mime": "audio/wav" if audio else None,
                                     "audio": base64.b64encode(audio).decode() if audio else None})
                    seq += 1
                elif "ui" in ev:
                    await self.send({"type": "ui", "turn": turn, "cards": ev["ui"]})
        except asyncio.CancelledError:
            raise
        except Exception as e:  # a bug must not end the conversation: say so, and listen again
            print(f"turn failed: {e.__class__.__name__}: {e}"[:300], flush=True)
            await self.send({"type": "error", "turn": turn, "code": "engine_failed", "message": "Something went wrong"})
        await self.send({"type": "done", "turn": turn})


def create_app(services: Services | None = None, load_stt: bool = True) -> FastAPI:
    holder: dict[str, Services] = {}

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        s = services or Services(OpenTransport(), llm_mod.from_env(), Voice(), Recognizer())
        holder["s"] = s
        if load_stt:
            threading.Thread(target=s.stt.load, daemon=True, name="stt-load").start()
        yield
        for part in (s.transit, s.llm, s.voice):
            close = getattr(part, "aclose", None)
            if close:
                await close()

    app = FastAPI(title="Cassie for Santiago", lifespan=lifespan, docs_url=None, redoc_url=None)
    origins = allowed_origins()

    @app.get("/api/health")
    async def health() -> dict[str, Any]:
        s = holder["s"]
        return {"ok": True, "stt": s.stt.name, "tts": s.voice.name, "llm": s.llm.name if s.llm else "rules"}

    @app.websocket("/ws")
    async def ws(socket: WebSocket) -> None:
        if not origin_ok(socket.headers.get("origin"), origins) or not token_ok(socket.query_params.get("token")):
            await socket.close(code=1008)
            return
        await socket.accept()
        conn = Connection(socket, holder["s"])
        try:
            await conn.send(conn.ready_message())
            while True:
                raw = await socket.receive_text()
                if len(raw) > MAX_MESSAGE:
                    await conn.send({"type": "error", "turn": None, "code": "too_big", "message": "Message too big"})
                    continue
                try:
                    msg = json.loads(raw)
                except ValueError:
                    continue
                await conn.handle(msg)
        except WebSocketDisconnect:
            pass
        finally:
            await conn.drop(notify=False)

    return app
