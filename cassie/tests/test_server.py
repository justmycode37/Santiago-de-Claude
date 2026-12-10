import base64
import io
import wave

import numpy as np
from fastapi.testclient import TestClient

from cassie.server import Services, create_app, origin_ok
from cassie.stt import decode_wav
from test_brain import FakeTransit


class FakeVoice:
    name = "fake-voice"

    async def speak(self, text, lang):
        return b"RIFF....WAVE" if "08:18" in text else None


class FakeSTT:
    name, state = "fake-stt", "ready"
    ready = True

    def transcribe(self, x, dropped, force_lang=None):
        return ("Wie komme ich nach Zürich HB?", "de") if len(x) > 8000 else ("", "")

    def load(self):
        pass


def app():
    return create_app(Services(FakeTransit(), None, FakeVoice(), FakeSTT()), load_stt=False)


def wav(seconds=1.0, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(rate)
        w.writeframes((np.sin(np.arange(int(seconds * rate)) / 5) * 8000).astype(np.int16).tobytes())
    return buf.getvalue()


def until_done(ws):
    out = []
    while True:
        m = ws.receive_json()
        out.append(m)
        if m["type"] == "done":
            return out


def test_health():
    with TestClient(app()) as c:
        assert c.get("/api/health").json() == {"ok": True, "stt": "fake-stt", "tts": "fake-voice", "llm": "rules"}


def test_text_turn_with_context_and_voice():
    with TestClient(app()) as c, c.websocket_connect("/ws") as ws:
        assert ws.receive_json()["type"] == "ready"
        ws.send_json({"type": "context", "context": {"position": {"lat": 46.948, "lon": 7.447}, "lang": "de"}})
        ws.send_json({"type": "text", "turn": 1, "text": "Wie komme ich nach Zürich HB?"})
        msgs = until_done(ws)
        says = [m for m in msgs if m["type"] == "say"]
        assert says[0]["audio"] and says[0]["mime"] == "audio/wav" and says[0]["seq"] == 0
        assert says[1]["audio"] is None  # no voice for it: the browser speaks it
        assert any(m["type"] == "ui" and m["cards"][0]["type"] == "connections" for m in msgs)
        assert all(m["turn"] == 1 for m in msgs)


def test_audio_turn_and_silence():
    with TestClient(app()) as c, c.websocket_connect("/ws") as ws:
        ws.receive_json()
        ws.send_json({"type": "context", "context": {"position": {"lat": 46.948, "lon": 7.447}}})
        ws.send_json({"type": "audio", "turn": 2, "mime": "audio/wav", "data": base64.b64encode(wav()).decode()})
        msgs = until_done(ws)
        assert msgs[0] == {"type": "transcript", "turn": 2, "text": "Wie komme ich nach Zürich HB?", "lang": "de"}
        assert any(m["type"] == "say" for m in msgs)
        ws.send_json({"type": "audio", "turn": 3, "data": base64.b64encode(wav(0.2)).decode()})
        assert [m["type"] for m in until_done(ws)] == ["transcript", "done"]


def test_bad_input_is_answered_not_crashed():
    with TestClient(app()) as c, c.websocket_connect("/ws") as ws:
        ws.receive_json()
        ws.send_text("not json")
        ws.send_json({"type": "audio", "turn": 4, "data": "%%%"})
        assert [m["type"] for m in until_done(ws)] == ["error", "done"]
        ws.send_json({"type": "text", "turn": "x", "text": "hi"})
        assert ws.receive_json()["code"] == "bad_turn"


def test_origins():
    allowed = {"https://justmycode37.github.io"}
    assert origin_ok("https://justmycode37.github.io", allowed) and origin_ok(None, allowed)
    assert not origin_ok("https://evil.example", allowed)
    c = TestClient(app())
    with c:
        try:
            with c.websocket_connect("/ws", headers={"origin": "https://evil.example"}) as ws:
                ws.receive_json()
        except Exception:
            pass
        else:
            raise AssertionError("a page from another origin must not connect")


def test_decode_wav_resamples_and_rejects():
    x = decode_wav(wav(1.0, rate=48000))
    assert abs(len(x) - 16000) <= 1 and x.dtype == np.float32
    for bad in (b"nope", wav(61, rate=8000)):
        try:
            decode_wav(bad)
        except ValueError:
            continue
        raise AssertionError("must reject")
