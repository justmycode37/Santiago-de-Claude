"""Speech to text for Cassie: Swiss German (and French, Italian, English) speech in, Standard German (or the language
spoken) text out, on this computer with open weights.

The Whisper model and the decoding are Cassie's (stt_local.py): Flix-AI/flix-swissgerman-full by default, mlx-whisper
on Apple Silicon, faster-whisper elsewhere. This file adds what the server needs around it: reading the browser's WAV,
the language pick, long audio in pieces, and words that help Whisper with Swiss transport names.

    STT=off            no speech recognition (typed questions only)
    STT_BACKEND        mlx | faster-whisper (default: mlx on Apple Silicon)
    LOCAL_STT_MODEL    a Hugging Face repo id or a local folder
"""
from __future__ import annotations

import io
import os
import threading
import wave

import numpy as np

LANGS = ("de", "fr", "it", "en")
MAX_SECONDS = 60
# Words Whisper is primed with, per language: the names and terms passengers say most
HOTWORDS = {
    "de": "SBB BLS Postauto Gleis Perron Halbtax GA Billett S-Bahn Tram Bus umsteigen Anschluss Bahnhof Haltestelle "
          "Zürich HB Bern Basel SBB Luzern Genf Lausanne Winterthur St. Gallen Wankdorf",
    "fr": "CFF voie quai demi-tarif AG billet correspondance gare arrêt Genève Lausanne Berne Fribourg Neuchâtel",
    "it": "FFS binario metà-prezzo AG biglietto coincidenza stazione fermata Lugano Bellinzona Locarno Chiasso",
    "en": "SBB platform half-fare travelcard ticket connection station stop Zurich Bern Geneva Lucerne Interlaken",
}


def decode_wav(audio: bytes) -> np.ndarray:
    """16-bit PCM WAV -> mono float32 at 16 kHz. Raises ValueError on anything else or on more than 60 s."""
    try:
        with wave.open(io.BytesIO(audio)) as w:
            sr, ch, width, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
            if width != 2:
                raise ValueError(f"expected 16-bit WAV, got {8 * width}-bit")
            if sr <= 0 or ch <= 0:
                raise ValueError("bad WAV header")
            if n > MAX_SECONDS * sr:
                raise ValueError(f"audio longer than {MAX_SECONDS} s")
            x = np.frombuffer(w.readframes(n), np.int16)
    except (wave.Error, EOFError) as e:
        raise ValueError(f"not a WAV file: {e}") from e
    x = x[: len(x) // ch * ch].reshape(-1, ch).mean(1) / 32768
    if sr != 16000 and len(x):
        m = int(len(x) * 16000 / sr)
        x = np.fft.irfft(np.fft.rfft(x), m) * m / len(x)
    return x.astype(np.float32)


def pick_lang(probs) -> str:
    """German unless French, Italian or English is clearly heard. Whisper scores Swiss German low as German and may
    call it Dutch or something else; real French or Italian scores well above one half."""
    p = dict(probs)
    best = max(LANGS[1:], key=lambda lang: p.get(lang, 0.0))
    return best if p.get(best, 0.0) >= 0.5 else "de"


def split_long(x: np.ndarray, max_s: float = 28.0, min_s: float = 18.0) -> list[np.ndarray]:
    """Audio longer than Whisper's 30 s window, cut at the quietest 100 ms between `min_s` and `max_s`."""
    sr, out, start = 16000, [], 0
    frame = sr // 10
    while len(x) - start > max_s * sr:
        lo, hi = start + int(min_s * sr), start + int(max_s * sr)
        seg = x[lo:hi]
        n = len(seg) // frame
        rms = np.sqrt(np.mean(seg[: n * frame].reshape(n, frame) ** 2, axis=1))
        cut = lo + int(np.argmin(rms)) * frame + frame // 2
        out.append(x[start:cut])
        start = cut
    out.append(x[start:])
    return out


class Recognizer:
    """The loaded model, or why there is none. Loading runs in the background so the server answers at once."""

    def __init__(self) -> None:
        self.model = None
        self.state = "off" if os.environ.get("STT", "").strip().lower() == "off" else "loading"
        self.error = ""
        self.lock = threading.Lock()  # one decode at a time: MLX streams are per thread, the GPU is shared

    @property
    def name(self) -> str:
        return getattr(self.model, "name", "") if self.model else self.state

    def load(self) -> None:
        if self.state == "off":
            return
        try:
            from . import stt_local
            backend = os.environ.get("STT_BACKEND", "").strip().lower() or stt_local.default_backend()
            model_id = os.environ.get("LOCAL_STT_MODEL", "").strip() or stt_local.DEFAULT_MODEL
            self.model = stt_local.load(backend, model_id)
            self.state = "ready"
        except Exception as e:  # missing packages, no weights offline, no GPU libraries ...
            self.state, self.error = "unavailable", f"{e.__class__.__name__}: {e}"[:300]
            print(f"STT unavailable, typed questions only: {self.error}", flush=True)

    @property
    def ready(self) -> bool:
        return self.state == "ready" and self.model is not None

    def transcribe(self, x: np.ndarray, dropped: threading.Event, force_lang: str | None = None) -> tuple[str, str]:
        """(text, language); ("", "") for silence, noise or a turn that was dropped meanwhile."""
        from . import stt_local
        if not self.ready or dropped.is_set() or len(x) < 1600 or stt_local.is_silence(x) or not stt_local.has_speech(x):
            return "", ""
        if len(x) > stt_local.N_SAMPLES:
            texts, lang = [], force_lang
            for piece in split_long(x):
                text, piece_lang = self.transcribe(piece, dropped, lang)
                if text:
                    texts.append(text)
                    lang = lang or piece_lang
            return " ".join(texts), lang or ""
        pick = (lambda probs: force_lang) if force_lang else pick_lang
        with self.lock:
            r = self.model.run(x, pick, HOTWORDS, dropped)
        if r is None or stt_local.no_speech(r.no_speech_prob, r.avg_logprob, r.text):
            return "", ""
        return r.text, r.lang
