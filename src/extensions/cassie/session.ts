// The voice session with Cassie's server: the microphone, speech detection, the WebSocket, and Cassie's voice.
//
//   microphone → speech detected (SpeechDetector) → 16 kHz WAV → server → sentences, each with its sound (Cassie's
//   voice service) or without (the browser's own voice speaks it) → played one after the other
//
// Talking while Cassie speaks stops her at once (the server drops the answer too). Typed questions go the same way.
// One session per open Cassie panel; close() lets go of the microphone and the connection.
import {
  base64, encodeWav, MAX_UTTERANCE_S, RATE, readMessage, reconnectDelayMs, resample, rms, SpeechDetector,
  type Card, type CassieContext, type Lang, type ServerMessage,
} from './protocol.ts';

export type SessionState = 'offline' | 'connecting' | 'idle' | 'listening' | 'hearing' | 'thinking' | 'speaking';

export interface SessionEvents {
  state(s: SessionState): void;
  ready(info: { stt: string; tts: string; llm: string }): void;
  /** What the caller said, as heard. */
  heard(text: string): void;
  /** A sentence of Cassie's, as it starts to be spoken. */
  said(text: string): void;
  cards(cards: Card[]): void;
  /** What the app looks like now, sent before each spoken question (where you are may have changed). */
  context(): CassieContext;
  /** Something went wrong that the caller should know of ('stt_unavailable', 'mic_blocked', …). */
  problem(code: string, message: string): void;
}

interface Line { turn: number; text: string; lang: string; audio: string | null }

/** The browser voice for a language: Swiss variants first. */
const SPEECH_TAGS: Record<string, string[]> = {
  de: ['de-CH', 'de-DE', 'de'], fr: ['fr-CH', 'fr-FR', 'fr'], it: ['it-CH', 'it-IT', 'it'], en: ['en-GB', 'en-US', 'en'],
};

// The microphone's samples, handed out of the audio thread as they come (128 at a time)
const WORKLET = `registerProcessor('cassie-mic', class extends AudioWorkletProcessor {
  process(inputs) { const c = inputs[0] && inputs[0][0]; if (c) this.port.postMessage(c.slice(0)); return true; }
});`;

export class VoiceSession {
  private ws: WebSocket | null = null;
  private attempt = 0;
  private retry = 0;
  private closed = false;
  private turn = 0;
  private waiting = false; // a question was sent and its `done` has not come
  private context: CassieContext | null = null;
  private stateNow: SessionState = 'connecting';
  // sound
  private audio: AudioContext | null = null;
  private analyser: AnalyserNode | null = null;
  private stream: MediaStream | null = null;
  private micNode: AudioNode | null = null;
  private micSource: MediaStreamAudioSourceNode | null = null;
  private workletUrl = '';
  private micStarting: Promise<boolean> | null = null;
  private pending: Float32Array[] = [];
  private pendingLen = 0;
  private preroll: Float32Array[] = [];
  private utterance: Float32Array[] | null = null;
  private utteranceLen = 0;
  private readonly detector = new SpeechDetector();
  private micLevel = 0;
  private muted = false;
  // Cassie's voice
  private queue: Line[] = [];
  private playing: { stop(): void } | null = null;
  private readonly url: string;
  private readonly on: Partial<SessionEvents>;

  constructor(url: string, on: Partial<SessionEvents>) {
    this.url = url;
    this.on = on;
    this.connect();
  }

  get state(): SessionState { return this.stateNow; }
  get micOn(): boolean { return !!this.stream && !this.muted; }

  /** How loud right now, 0..1, for the orb: Cassie's voice while she speaks, else the caller's. */
  level(): number {
    if (this.playing && this.analyser) {
      const buf = new Float32Array(this.analyser.fftSize);
      this.analyser.getFloatTimeDomainData(buf);
      return Math.min(1, rms(buf) * 4);
    }
    return this.stateNow === 'hearing' ? Math.min(1, this.micLevel * 6) : 0;
  }

  // ---------------------------------------------------------------- the connection

  private connect(): void {
    if (this.closed) return;
    this.setState('connecting');
    let ws: WebSocket;
    try { ws = new WebSocket(this.url); } catch { this.again(); return; }
    this.ws = ws;
    ws.onopen = () => {
      this.attempt = 0;
      ws.send(JSON.stringify({ type: 'hello' }));
      if (this.context) ws.send(JSON.stringify({ type: 'context', context: this.context }));
    };
    ws.onmessage = (e) => { const m = typeof e.data === 'string' ? readMessage(e.data) : null; if (m) this.receive(m); };
    ws.onclose = () => {
      if (this.ws !== ws) return;
      this.ws = null;
      this.waiting = false;
      this.again();
    };
  }

  private again(): void {
    if (this.closed) return;
    this.setState('offline');
    clearTimeout(this.retry);
    this.retry = window.setTimeout(() => this.connect(), reconnectDelayMs(this.attempt++));
  }

  private send(msg: Record<string, unknown>): boolean {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return false;
    this.ws.send(JSON.stringify(msg));
    return true;
  }

  /** What Cassie should know of the app (sent again after each reconnect). */
  setContext(ctx: CassieContext): void {
    this.context = ctx;
    this.send({ type: 'context', context: ctx });
  }

  private receive(m: ServerMessage): void {
    switch (m.type) {
      case 'ready':
        this.on.ready?.(m);
        this.settle();
        return;
      case 'error':
        if (m.turn === null || m.turn === this.turn) {
          this.on.problem?.(m.code || 'error', m.message);
          this.waiting = false;
          this.settle();
        }
        return;
    }
    if (m.turn !== this.turn) return; // an answer to a question the caller has talked over
    switch (m.type) {
      case 'transcript': if (m.text) this.on.heard?.(m.text); return;
      case 'status': this.setState('thinking'); return;
      case 'say': this.queue.push({ turn: m.turn, text: m.text, lang: m.lang, audio: m.audio }); this.playNext(); return;
      case 'ui': this.on.cards?.(m.cards); return;
      case 'cancel': this.stopSpeaking(false); return;
      case 'done': this.waiting = false; this.settle(); return;
    }
  }

  // ---------------------------------------------------------------- asking

  /** A typed question. */
  ask(text: string, lang?: Lang): void {
    const t = text.trim();
    if (!t) return;
    this.stopSpeaking(false);
    this.turn++;
    if (this.send({ type: 'text', turn: this.turn, text: t, ...(lang ? { lang } : {}) })) {
      this.waiting = true;
      this.on.heard?.(t);
      this.setState('thinking');
    } else this.on.problem?.('offline', 'Cassie is not reachable');
  }

  private sendUtterance(frames: Float32Array[], length: number, rate: number): void {
    const all = new Float32Array(length);
    let at = 0;
    for (const f of frames) { all.set(f.subarray(0, Math.min(f.length, length - at)), at); at += f.length; if (at >= length) break; }
    const wav = encodeWav(resample(all, rate, RATE));
    const ctx = this.on.context?.();
    if (ctx) this.setContext(ctx);
    this.stopSpeaking(false); // what is left of the answer before goes: the caller has asked again
    this.turn++;
    if (this.send({ type: 'audio', turn: this.turn, mime: 'audio/wav', data: base64(wav) })) {
      this.waiting = true;
      this.setState('thinking');
    } else { this.on.problem?.('offline', 'Cassie is not reachable'); this.settle(); }
  }

  // ---------------------------------------------------------------- the microphone

  /** Opens the microphone (call it from a tap: browsers allow sound and the microphone only then). */
  startMic(): Promise<boolean> {
    // (a second tap while the browser still asks: the same microphone, not a second one that would stay on)
    if (!this.micStarting) this.micStarting = this.openMic().finally(() => { this.micStarting = null; });
    return this.micStarting;
  }

  private async openMic(): Promise<boolean> {
    this.muted = false;
    const ctx = this.ensureAudio();
    if (ctx.state === 'suspended') await ctx.resume().catch(() => {});
    if (this.stream) { this.settle(); return true; }
    if (!navigator.mediaDevices?.getUserMedia) { this.on.problem?.('mic_missing', 'This browser has no microphone access'); return false; }
    try {
      this.stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 },
      });
    } catch (e) {
      this.on.problem?.(window.isSecureContext ? 'mic_blocked' : 'mic_insecure', String(e));
      return false;
    }
    if (this.closed) { this.releaseMic(); return false; }
    this.micSource = ctx.createMediaStreamSource(this.stream);
    const onSamples = (x: Float32Array) => this.onSamples(x, ctx.sampleRate);
    try {
      if (!ctx.audioWorklet) throw new Error('no AudioWorklet');
      if (!this.workletUrl) this.workletUrl = URL.createObjectURL(new Blob([WORKLET], { type: 'application/javascript' }));
      await ctx.audioWorklet.addModule(this.workletUrl);
      const node = new AudioWorkletNode(ctx, 'cassie-mic');
      node.port.onmessage = (e) => onSamples(e.data as Float32Array);
      this.micNode = node;
    } catch {
      // older browsers: the deprecated ScriptProcessor does the same on the main thread
      const node = ctx.createScriptProcessor(2048, 1, 1);
      node.onaudioprocess = (e) => onSamples(e.inputBuffer.getChannelData(0).slice(0));
      this.micNode = node;
    }
    if (this.closed || !this.micSource) { this.releaseMic(); return false; } // closed while the worklet loaded
    // (connected to a silent gain: some browsers only run a node that leads to the speakers)
    const mute = ctx.createGain();
    mute.gain.value = 0;
    this.micSource.connect(this.micNode);
    this.micNode.connect(mute).connect(ctx.destination);
    this.settle();
    return true;
  }

  /** The microphone off (kept open: on again without asking). */
  mute(on: boolean): void {
    this.muted = on;
    if (on) { this.utterance = null; this.detector.reset(); }
    this.settle();
  }

  private onSamples(x: Float32Array, rate: number): void {
    if (this.muted || this.closed) return;
    this.pending.push(x);
    this.pendingLen += x.length;
    const frameLen = Math.round(rate * 0.02); // 20 ms frames
    while (this.pendingLen >= frameLen) {
      const frame = new Float32Array(frameLen);
      let at = 0;
      while (at < frameLen) {
        const head = this.pending[0];
        const take = Math.min(head.length, frameLen - at);
        frame.set(head.subarray(0, take), at);
        at += take;
        if (take === head.length) this.pending.shift(); else this.pending[0] = head.subarray(take);
      }
      this.pendingLen -= frameLen;
      this.onFrame(frame, rate);
    }
  }

  private onFrame(frame: Float32Array, rate: number): void {
    this.micLevel = rms(frame);
    const cassieSpeaks = !!this.playing || (this.queue.length > 0 && !this.utterance);
    const event = this.detector.feed(this.micLevel, 20, cassieSpeaks ? 2.5 : 1);
    if (event === 'start') {
      if (cassieSpeaks) { this.stopSpeaking(true); } // talked over: she stops, and the server drops the answer
      this.utterance = [...this.preroll];
      this.utteranceLen = this.preroll.reduce((n, f) => n + f.length, 0);
      this.setState('hearing');
    }
    if (this.utterance) {
      this.utterance.push(frame);
      this.utteranceLen += frame.length;
      if (event === 'end' || this.utteranceLen >= MAX_UTTERANCE_S * rate) {
        const frames = this.utterance, len = this.utteranceLen;
        this.utterance = null;
        // (at the cap the detector is left speaking: the rest of the sentence ends with its silence, and is not
        //  taken for a new question that would drop this one)
        this.sendUtterance(frames, len, rate);
      } else if (event === 'short') {
        this.utterance = null;
        this.settle();
        this.playNext(); // (a cough: the answer held meanwhile is said)
      }
    }
    this.preroll.push(frame);
    if (this.preroll.length > 15) this.preroll.shift(); // the 300 ms before speech was detected: its first syllable
  }

  private releaseMic(): void {
    this.micNode?.disconnect();
    this.micSource?.disconnect();
    this.stream?.getTracks().forEach((t) => t.stop());
    this.micNode = null;
    this.micSource = null;
    this.stream = null;
    this.utterance = null;
  }

  // ---------------------------------------------------------------- Cassie's voice

  private ensureAudio(): AudioContext {
    if (!this.audio) {
      this.audio = new AudioContext();
      this.analyser = this.audio.createAnalyser();
      this.analyser.fftSize = 512;
      this.analyser.connect(this.audio.destination);
    }
    return this.audio;
  }

  private playNext(): void {
    if (this.playing || this.closed) return;
    if (this.utterance) { this.settle(); return; } // the caller is speaking: the answer waits (or goes, if they ask again)
    this.queue = this.queue.filter((l) => l.turn === this.turn);
    const line = this.queue.shift();
    if (!line) { this.settle(); return; }
    this.setState('speaking');
    this.on.said?.(line.text);
    const next = () => { if (this.playing === handle) { this.playing = null; this.playNext(); } };
    const handle: { stop(): void } = { stop: () => {} };
    this.playing = handle; // (before anything can end: a voice that fails at once still moves the queue on)
    let bytes: Uint8Array | null = null;
    try { bytes = line.audio ? Uint8Array.from(atob(line.audio), (c) => c.charCodeAt(0)) : null; } catch { bytes = null; }
    if (bytes) {
      const ctx = this.ensureAudio();
      if (ctx.state === 'suspended') ctx.resume().catch(() => {});
      let source: AudioBufferSourceNode | null = null;
      let stopped = false;
      let watchdog = 0;
      handle.stop = () => { stopped = true; clearTimeout(watchdog); try { source?.stop(); } catch { /* not started */ } };
      ctx.decodeAudioData(bytes.buffer as ArrayBuffer).then((buf) => {
        if (stopped) return;
        source = ctx.createBufferSource();
        source.buffer = buf;
        source.connect(this.analyser!);
        source.onended = () => { clearTimeout(watchdog); next(); };
        source.start();
        // (a context the browser keeps suspended never ends the sound: she goes on after its length)
        watchdog = window.setTimeout(next, buf.duration * 1000 + 2000);
      }, () => { if (!stopped) this.speakInBrowser(line, next, (h) => { handle.stop = h.stop; }); });
    } else {
      this.speakInBrowser(line, next, (h) => { handle.stop = h.stop; });
    }
  }

  /** The browser's own voice, for a sentence without sound (no voice service, or it failed). */
  private speakInBrowser(line: Line, done: () => void, keep: (h: { stop(): void }) => void): void {
    const synth = window.speechSynthesis;
    if (!synth) { window.setTimeout(done, Math.min(6000, 400 + line.text.length * 55)); return; } // as long as reading it
    const u = new SpeechSynthesisUtterance(line.text);
    const tags = SPEECH_TAGS[line.lang] || SPEECH_TAGS.de;
    const voices = synth.getVoices();
    const voice = tags.map((t) => voices.find((v) => v.lang.replace('_', '-').toLowerCase().startsWith(t.toLowerCase()))).find(Boolean);
    if (voice) u.voice = voice;
    u.lang = voice?.lang || tags[0];
    u.rate = 1.02;
    let over = false;
    // (some browsers never say a sentence ended, or drop it unsaid: she goes on after a generous reading time)
    const watchdog = window.setTimeout(() => end(), Math.min(30_000, 3000 + line.text.length * 120));
    const end = () => { if (!over) { over = true; clearTimeout(watchdog); done(); } };
    u.onend = end;
    u.onerror = end;
    keep({ stop: () => { over = true; clearTimeout(watchdog); synth.cancel(); } });
    synth.speak(u);
  }

  /** Stops what Cassie says; `tellServer`: the caller talked over her, so the answer is dropped there too. */
  stopSpeaking(tellServer: boolean): void {
    const was = !!this.playing || this.queue.length > 0 || this.waiting;
    this.queue = [];
    const p = this.playing;
    this.playing = null;
    p?.stop();
    if (tellServer && was) { this.send({ type: 'interrupt', turn: this.turn }); this.waiting = false; this.turn++; }
    this.settle();
  }

  // ---------------------------------------------------------------- state

  private settle(): void {
    if (this.closed) return;
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) { this.setState(this.ws ? 'connecting' : 'offline'); return; }
    if (this.playing) this.setState('speaking');
    else if (this.utterance) this.setState('hearing');
    else if (this.queue.length) this.setState('speaking');
    else if (this.waiting) this.setState('thinking');
    else this.setState(this.micOn ? 'listening' : 'idle');
  }

  private setState(s: SessionState): void {
    if (s === this.stateNow) return;
    this.stateNow = s;
    this.on.state?.(s);
  }

  /** Lets go of everything: the microphone, the sound, the connection. */
  close(): void {
    this.closed = true;
    clearTimeout(this.retry);
    this.stopSpeaking(false);
    window.speechSynthesis?.cancel();
    this.releaseMic();
    if (this.workletUrl) URL.revokeObjectURL(this.workletUrl);
    const ws = this.ws;
    this.ws = null;
    ws?.close();
    this.audio?.close().catch(() => {});
    this.audio = null;
  }
}
