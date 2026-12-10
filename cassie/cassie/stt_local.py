# Ported unchanged from Cassie (github.com/niknal357/Hack-Apertus-Cassie, src/demo-one/backend/stt_local.py,
# Apache-2.0) apart from this header and the cache folder name. Wrapped for Santiago by stt.py.
"""Local speech-to-text for demo-one: one encoder pass per utterance.

Every utterance is decoded in three steps that share one encoder output:
  1. encode      the audio (up to 30 s) once,
  2. language    one decoder step on the start token gives the language probabilities
                 (main.pick_lang keeps it to de/fr/it/en),
  3. decode      greedy (beam 1), no timestamps, no VAD filter, no previous text.
The old path ran `detect_language` and then `transcribe(beam_size=5, vad_filter=True)`: the encoder ran twice and
the beam search five times wider. Silence and noise are caught before decoding by a level gate and a Silero speech
check (`is_silence`, `has_speech`: a yes/no on the whole clip, ~5 ms, the audio is not cut), and after it by Whisper's
own no-speech rule (`no_speech`).

Two backends, chosen with STT_BACKEND:
  mlx             Apple Silicon GPU (mlx-whisper). Default on a Mac. Plain Hugging Face Whisper checkpoints
                  (e.g. Flix-AI/flix-swissgerman-full) are converted once to MLX weights in ~/.cache/santiago-cassie-stt/.
  faster-whisper  CTranslate2 on an NVIDIA GPU, else CPU. Default elsewhere. Uses the repo's ct2/ folder if it has one,
                  else converts once (needs `transformers` and `torch`).
The model is set with LOCAL_STT_MODEL (a Hugging Face repo id or a local folder).
The model is shared. MLX always uses one worker thread because streams are per thread.
"""
from __future__ import annotations

import json
import os
import platform
import shutil
import tempfile
import time
from pathlib import Path

import numpy as np

SAMPLE_RATE = 16000
N_SAMPLES = 30 * SAMPLE_RATE  # Whisper's window
CACHE = Path(os.environ.get("STT_CACHE", Path.home() / ".cache" / "santiago-cassie-stt"))
# Encoder window for short audio (mlx backend). Whisper encodes a 30 s window however short the audio is: about
# 0.85 s on the M4 for the large Flix model, the biggest part of decoding one sentence. Audio shorter than
# STT_WINDOW_S - 1 s is encoded in a STT_WINDOW_S window instead. Measured on the 16 bench sentence tails
# (experiments/fast-voice-bench, bs/be): 10 s window 0.84 s vs 1.82 s per sentence, word error rate vs. the
# Standard German reference 34.5 % vs 31.9 %. STT_WINDOW_S=30 turns it off (Whisper's normal behaviour).
WINDOW_S = float(os.environ.get("STT_WINDOW_S", "10"))

# Licence-safe and best on amounts in the team benchmark (hackathon/partners/css/speech-benchmark, branch
# docs/stt-tts-commercial-benchmark): Flix 95 % key facts, Apache-2.0. gcoli turbo is faster but turned 1000 into 100 once.
DEFAULT_MODEL = "Flix-AI/flix-swissgerman-full"


def default_backend() -> str:
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        try:
            import mlx.core  # noqa: F401
            return "mlx"
        except ImportError:
            pass
    return "faster-whisper"


def _key(model_id: str) -> str:
    """Cache folder name: the repo id, or the folder name of a local model."""
    return Path(model_id).name if Path(model_id).exists() else model_id.replace("/", "--")


def workers(backend: str) -> int:
    return max(1, int(os.environ.get("STT_WORKERS", "1"))) if backend == "faster-whisper" else 1


def offline() -> bool:
    return any(os.environ.get(k) == "1" for k in ("STT_OFFLINE", "HF_HUB_OFFLINE"))


def model_files(model_id: str, patterns: list[str]) -> Path:
    from huggingface_hub import snapshot_download

    if Path(model_id).is_dir():
        return Path(model_id)
    try:
        return Path(snapshot_download(model_id, allow_patterns=patterns, local_files_only=offline()))
    except OSError as exc:
        if offline():
            raise RuntimeError(f"STT is offline and {model_id} is missing from the local cache") from exc
        raise


def is_silence(x: np.ndarray) -> bool:
    """True when no 30 ms frame is louder than about -48 dBFS: nothing worth decoding (and nothing to hallucinate on)."""
    n = len(x) // 480 * 480
    if n == 0:
        return True
    rms = np.sqrt((x[:n].reshape(-1, 480) ** 2).mean(1))
    return float(rms.max()) < 0.004


def has_speech(x: np.ndarray) -> bool:
    """Silero VAD (shipped with faster-whisper, ONNX on the CPU) finds at least 150 ms of speech. Without this check
    Whisper writes sentences into white noise ("Wir haben es noch nicht."). The browser's VAD already sent only speech,
    so this is a safety net; it does not trim the audio."""
    from faster_whisper.vad import VadOptions, get_speech_timestamps
    return bool(get_speech_timestamps(x, VadOptions(min_speech_duration_ms=150)))


def no_speech(no_speech_prob: float, avg_logprob: float, text: str) -> bool:
    """Whisper's own rule (no-speech probability > 0.6 and a low average log probability), plus an empty-text check."""
    return not text.strip() or (no_speech_prob > 0.6 and avg_logprob < -1.0)


class Result:
    def __init__(self, text: str, lang: str, probs: dict, no_speech_prob: float, avg_logprob: float, seconds: float):
        self.text, self.lang, self.probs = text, lang, probs
        self.no_speech_prob, self.avg_logprob, self.seconds = no_speech_prob, avg_logprob, seconds


# ------------------------------------------------------------------ MLX (Apple Silicon)
def _hf_to_mlx(repo_dir: Path, out: Path) -> None:
    """Hugging Face WhisperForConditionalGeneration weights -> mlx-whisper layout (fp16). Runs once per model."""
    import mlx.core as mx

    cfg = json.loads((repo_dir / "config.json").read_text())
    dims = dict(n_mels=cfg["num_mel_bins"], n_audio_ctx=cfg["max_source_positions"], n_audio_state=cfg["d_model"],
                n_audio_head=cfg["encoder_attention_heads"], n_audio_layer=cfg["encoder_layers"],
                n_vocab=cfg["vocab_size"], n_text_ctx=cfg["max_target_positions"], n_text_state=cfg["d_model"],
                n_text_head=cfg["decoder_attention_heads"], n_text_layer=cfg["decoder_layers"])
    weights: dict = {}
    for f in sorted(repo_dir.glob("*.safetensors")):
        weights.update(mx.load(str(f)))
    names = [("self_attn_layer_norm", "attn_ln"), ("encoder_attn_layer_norm", "cross_attn_ln"),
             ("final_layer_norm", "mlp_ln"), ("encoder_attn.", "cross_attn."), ("self_attn.", "attn."),
             ("q_proj", "query"), ("k_proj", "key"), ("v_proj", "value"), ("out_proj", "out"),
             ("fc1", "mlp1"), ("fc2", "mlp2"), (".layers.", ".blocks.")]
    conv: dict = {}
    for k, v in weights.items():
        if k == "proj_out.weight" or k.startswith("model.encoder.embed_positions"):
            continue  # tied to the token embedding; the encoder uses fixed sinusoids
        k = k.removeprefix("model.")
        if k == "decoder.embed_tokens.weight":
            k = "decoder.token_embedding.weight"
        elif k == "decoder.embed_positions.weight":
            k = "decoder.positional_embedding"
        elif k.startswith("encoder.layer_norm."):
            k = k.replace("encoder.layer_norm.", "encoder.ln_post.")
        elif k.startswith("decoder.layer_norm."):
            k = k.replace("decoder.layer_norm.", "decoder.ln.")
        else:
            for a, b in names:
                k = k.replace(a, b)
        if "conv" in k and v.ndim == 3:
            v = v.swapaxes(1, 2)  # torch Conv1d [out, in, k] -> MLX [out, k, in]
        conv[k] = v.astype(mx.float16)
    out.mkdir(parents=True, exist_ok=True)
    mx.save_safetensors(str(out / "weights.safetensors"), conv)
    (out / "config.json").write_text(json.dumps(dims))


def _trimmable_encoder(base):
    """Subclass of mlx-whisper's AudioEncoder that also takes a window shorter than 30 s (the positional
    embedding is cut to fit; for a 30 s window this is the unchanged encoder) and passes input that is already
    encoded through unchanged, so `detect_language` and `decode` accept short-window features (they re-encode
    anything that is not exactly 1500 x n_state)."""

    class TrimmableEncoder(base):
        def __call__(self, x):
            import mlx.nn as nn
            if x.shape[-1] == self._positional_embedding.shape[-1]:
                return x  # already encoded features
            x = nn.gelu(self.conv1(x))
            x = nn.gelu(self.conv2(x))
            x = x + self._positional_embedding[: x.shape[1]]
            for block in self.blocks:
                x, _, _ = block(x)
            return self.ln_post(x)

    return TrimmableEncoder


class MlxBackend:
    name = "mlx-whisper"

    def __init__(self, model_id: str):
        import mlx.core as mx
        from mlx_whisper.load_models import load_model
        from mlx_whisper.tokenizer import get_tokenizer

        self.mx = mx
        path = CACHE / "mlx" / _key(model_id)
        local = Path(model_id)
        if (local / "weights.safetensors").is_file() or (local / "weights.npz").is_file():
            path = local
        elif not (path / "weights.safetensors").is_file():
            src = model_files(model_id, ["*.json", "*.safetensors", "*.npz"])
            if (src / "weights.safetensors").is_file() or (src / "weights.npz").is_file():
                path = src
            else:
                if not any(src.glob("*.safetensors")):
                    raise RuntimeError(f"No local MLX or Hugging Face weights for {model_id} (offline={offline()})")
                print(f"STT: converting {model_id} to MLX once ({path})")
                _hf_to_mlx(src, path)
        self.model = load_model(str(path), dtype=mx.float16)
        self.model.encoder.__class__ = _trimmable_encoder(type(self.model.encoder))
        self.tok = get_tokenizer(True, num_languages=self.model.num_languages, language="de", task="transcribe")
        self.device = "Apple GPU"

    def run(self, x: np.ndarray, pick_lang, hotwords: dict, dropped) -> Result | None:
        from mlx_whisper.audio import log_mel_spectrogram, pad_or_trim
        from mlx_whisper.decoding import DecodingOptions, decode, detect_language
        mx = self.mx
        t0 = time.time()
        mel = pad_or_trim(log_mel_spectrogram(x, n_mels=self.model.dims.n_mels, padding=N_SAMPLES), 3000, axis=-2)
        if len(x) + SAMPLE_RATE <= WINDOW_S * SAMPLE_RATE < N_SAMPLES:
            mel = mel[: int(WINDOW_S * 100)]  # short audio: a shorter window (see WINDOW_S); 100 mel frames per second
        feats = self.model.encoder(mel[None].astype(mx.float16))  # the one encoder pass
        mx.eval(feats)
        if dropped.is_set():
            return None
        _, probs = detect_language(self.model, feats, self.tok)
        probs = probs[0]
        lang = pick_lang(probs.items())
        if dropped.is_set():
            return None
        res = decode(self.model, feats, DecodingOptions(language=lang, without_timestamps=True, fp16=True,
                                                        temperature=0.0, prompt=hotwords.get(lang)))[0]
        return Result(res.text.strip(), lang, probs, res.no_speech_prob, res.avg_logprob, time.time() - t0)


# ------------------------------------------------------------------ faster-whisper (CTranslate2)
def _processor_config(repo: Path) -> bytes:
    config = repo / "preprocessor_config.json"
    if config.is_file():
        return config.read_bytes()
    # Current Flix checkpoints store the Whisper feature extractor inside the processor.
    return json.dumps(json.loads((repo / "processor_config.json").read_text())["feature_extractor"]).encode()


def _ct2_path(model_id: str) -> Path:
    cached = CACHE / "ct2" / _key(model_id)
    assets = ["preprocessor_config.json", "tokenizer.json"]
    if not Path(model_id).is_dir() and all((cached / name).is_file() for name in ["model.bin", *assets]):
        return cached
    repo = model_files(model_id, ["ct2/*", "model.bin", "*.json"])
    for path in (repo, repo / "ct2", cached):
        if (path / "model.bin").is_file():
            for name in assets:
                if (path / name).is_file():
                    continue
                try:
                    data = _processor_config(repo) if name == assets[0] else (repo / name).read_bytes()
                except FileNotFoundError:
                    if path == cached or (offline() and name == "tokenizer.json"):
                        raise RuntimeError(f"Missing {name} for {model_id} (offline={offline()})") from None
                    continue  # native CT2 checkpoints may use the 80-bin Whisper default
                try:
                    with tempfile.NamedTemporaryFile(dir=path, delete=False) as file:
                        file.write(data)
                    Path(file.name).replace(path / name)
                except OSError as e:
                    if path == cached:
                        raise
                    print(f"STT: could not write {path / name}: {e!r}"[:300])  # a read-only model folder: load as before
            return path

    from ctranslate2.converters import TransformersConverter

    repo = model_files(model_id, ["*.json", "*.txt", "*.model", "*.safetensors", "*.bin"])
    if not any(repo.glob("*.safetensors")) and not any(repo.glob("*.bin")):
        raise RuntimeError(f"Missing checkpoint weights for {model_id} (offline={offline()})")
    cached.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cached.parent) as scratch:
        # Supply a legacy-format processor file without changing the downloaded checkpoint.
        source = Path(scratch) / "source"
        source.mkdir()
        for f in repo.iterdir():
            if f.is_file():
                try:
                    os.link(f.resolve(), source / f.name)
                except OSError:  # local checkpoint and conversion cache can be on different volumes
                    shutil.copyfile(f, source / f.name)
        if not (source / assets[0]).is_file():
            (source / assets[0]).write_bytes(_processor_config(repo))
        converted = Path(scratch) / "converted"
        print(f"STT: converting {model_id} to CTranslate2 once ({cached})")
        TransformersConverter(str(source), copy_files=assets).convert(str(converted), quantization="float16")
        try:
            converted.rename(cached)
        except OSError:
            if not all((cached / f).is_file() for f in ["model.bin", *assets]):
                raise
    return cached


class FasterWhisperBackend:
    name = "faster-whisper"

    def __init__(self, model_id: str):
        if os.name == "nt":  # CUDA DLLs come as pip packages (nvidia-cublas-cu12, nvidia-cudnn-cu12)
            import glob
            import site
            for sp in site.getsitepackages():
                for d in glob.glob(os.path.join(sp, "nvidia", "*", "bin")):
                    os.environ["PATH"] = d + os.pathsep + os.environ["PATH"]
                    os.add_dll_directory(d)
        from faster_whisper import WhisperModel

        path = _ct2_path(model_id)
        errors = []
        for device, compute in (("cuda", "int8_float16"), ("cpu", "int8")):
            try:
                self.model = WhisperModel(str(path), device=device, compute_type=compute,
                                          num_workers=workers("faster-whisper"), local_files_only=offline())
                bins = self.model.feature_extractor.mel_filters.shape[0]
                if bins != self.model.model.n_mels:
                    raise ValueError(f"Whisper expects {self.model.model.n_mels} mel bins, feature extractor uses {bins}")
                self.device = f"{device}, {compute}"
                self._warm()  # missing CUDA libraries fail here, not on the first question
                break
            except Exception as e:
                errors.append(f"{device}: {e!r}"[:300])
                print(f"STT: loading on {device} failed: {errors[-1]}")
        else:
            raise RuntimeError("; ".join(errors))
        if device == "cpu":
            print("STT WARNING: running on CPU, transcription will be slow (several seconds per question).")

    def _warm(self) -> None:
        import threading
        self.run(np.zeros(SAMPLE_RATE, np.float32), lambda p: "de", {}, threading.Event())

    def run(self, x: np.ndarray, pick_lang, hotwords: dict, dropped) -> Result | None:
        from faster_whisper.audio import pad_or_trim
        from faster_whisper.tokenizer import Tokenizer
        from faster_whisper.transcribe import get_suppressed_tokens
        m = self.model
        t0 = time.time()
        feats = pad_or_trim(m.feature_extractor(x)[:, :3000], 3000)
        enc = m.encode(feats)  # the one encoder pass
        if dropped.is_set():
            return None
        probs = dict(m.model.detect_language(enc)[0])
        probs = {k.strip("<|>"): v for k, v in probs.items()}
        lang = pick_lang(probs.items())
        if dropped.is_set():
            return None
        tok = Tokenizer(m.hf_tokenizer, True, task="transcribe", language=lang)
        prompt = m.get_prompt(tok, [], without_timestamps=True, hotwords=hotwords.get(lang))
        r = m.model.generate(enc, [prompt], beam_size=1, max_length=224, return_scores=True, return_no_speech_prob=True,
                             suppress_blank=True, suppress_tokens=list(get_suppressed_tokens(tok, [-1])))[0]
        tokens = r.sequences_ids[0]
        avg = r.scores[0] * len(tokens) / (len(tokens) + 1) if tokens else -10.0
        return Result(tok.decode(tokens).strip(), lang, probs, r.no_speech_prob, avg, time.time() - t0)


def load(backend: str, model_id: str):
    t0 = time.time()
    b = MlxBackend(model_id) if backend == "mlx" else FasterWhisperBackend(model_id)
    import threading
    b.run(np.zeros(SAMPLE_RATE, np.float32), lambda p: "de", {}, threading.Event())  # warm-up: a silent second
    has_speech(np.zeros(SAMPLE_RATE, np.float32))  # loads the Silero model
    print(f"STT: {model_id} on {b.name} ({b.device}), loaded and warmed in {time.time() - t0:.1f}s")
    return b
