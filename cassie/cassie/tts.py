"""Cassie's voice: the css-tts service of the Cassie project (a Qwen3-TTS voice clone that speaks Swiss German from
Standard German text, and French, Italian and English), on an NVIDIA machine at TTS_URL.

Without TTS_URL, or while it does not answer, sentences go out without sound and the Santiago add-on speaks them with
the browser's own voice instead, so Cassie is never silent.

    TTS_URL          e.g. http://127.0.0.1:8020 (unset: the browser speaks)
    TTS_DIALECT=0    German in Standard German instead of Swiss German
"""
from __future__ import annotations

import os
import time

import httpx


class Voice:
    def __init__(self, url: str | None = None, dialect: bool | None = None, client: httpx.AsyncClient | None = None):
        self.url = (url if url is not None else os.environ.get("TTS_URL", "")).strip().rstrip("/")
        self.dialect = dialect if dialect is not None else os.environ.get("TTS_DIALECT", "1") != "0"
        self.client = client or httpx.AsyncClient(timeout=httpx.Timeout(20.0, connect=2.0))
        self.failures = 0
        self.skip_until = 0.0

    @property
    def name(self) -> str:
        return "css-tts" if self.url else "browser"

    async def speak(self, text: str, lang: str) -> bytes | None:
        """A WAV of the sentence, or None (no service, or it failed: the browser speaks it then)."""
        if not self.url or time.monotonic() < self.skip_until:
            return None
        try:
            r = await self.client.post(f"{self.url}/speak", json={"text": text, "lang": lang, "dialect": self.dialect,
                                                                  "stream": False})
            r.raise_for_status()
            self.failures = 0
            return r.content if r.content[:4] == b"RIFF" else None
        except httpx.HTTPError:
            self.failures += 1
            if self.failures >= 3:  # three in a row: the browser speaks for a minute, then the service is tried again
                self.failures, self.skip_until = 0, time.monotonic() + 60
            return None

    async def aclose(self) -> None:
        await self.client.aclose()
