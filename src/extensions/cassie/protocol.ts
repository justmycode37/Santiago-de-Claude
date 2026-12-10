// What the Cassie add-on and its server (cassie/ at the repository's root) say to each other, and the parts of the
// voice session that need no page: where the server is, waiting between tries, WAV, speech detection, and which
// figure the orb turns into for a card. tools/test_cassie.mts tests them.
import type { IconName, OrbFigureSpec } from './orb/figures/spec.ts';

export type Lang = 'de' | 'fr' | 'it' | 'en';
export const LANGS: readonly Lang[] = ['de', 'fr', 'it', 'en'];

// ---------------------------------------------------------------- messages (cassie/cassie/server.py)

export interface PlaceRef { name: string; lat: number | null; lon: number | null; here?: boolean }
export interface ConnectionItem {
  dep: string; arr: string; dep_ts: number; minutes: number; transfers: number; delay: number; platform: string;
  lines: string[]; categories: string[]; board: string;
}
export interface DepartureItem { time: string; ts: number; line: string; category: string; to: string; platform: string; delay: number }
export type Card =
  | { type: 'connections'; title: string; from: PlaceRef | null; to: PlaceRef | null; items: ConnectionItem[] }
  | { type: 'departures'; title: string; stop: PlaceRef | null; items: DepartureItem[] }
  | { type: 'info'; id?: string; title: string; body: string; url?: string }
  | { type: 'handover'; title: string; reason?: string; numbers: { label: string; tel: string }[] };

export type ServerMessage =
  | { type: 'ready'; stt: string; tts: string; llm: string; langs?: string[] }
  | { type: 'transcript'; turn: number; text: string; lang: string }
  | { type: 'status'; turn: number; text: string }
  | { type: 'say'; turn: number; seq: number; text: string; lang: string; mime: string | null; audio: string | null }
  | { type: 'ui'; turn: number; cards: Card[] }
  | { type: 'cancel'; turn: number }
  | { type: 'done'; turn: number }
  | { type: 'error'; turn: number | null; code?: string; message: string };

/** The app's context for Cassie: where the caller is, the journey open in Santiago, Home and Work, the language. */
export interface CassieContext {
  position?: { lat: number; lon: number; acc?: number };
  journey?: { from?: { title: string; lat: number; lon: number } | null; to: { title: string; lat: number; lon: number } };
  places?: { home?: { title: string; lat: number; lon: number }; work?: { title: string; lat: number; lon: number } };
  lang?: string;
}

/** A server message, checked enough that the page can trust its shape. null: not one. */
export function readMessage(raw: string): ServerMessage | null {
  let m: unknown;
  try { m = JSON.parse(raw); } catch { return null; }
  if (!m || typeof m !== 'object') return null;
  const o = m as Record<string, unknown>;
  const turnOk = typeof o.turn === 'number' && Number.isInteger(o.turn);
  switch (o.type) {
    case 'ready': return { type: 'ready', stt: String(o.stt ?? ''), tts: String(o.tts ?? ''), llm: String(o.llm ?? '') };
    case 'transcript': return turnOk && typeof o.text === 'string' ? (o as unknown as ServerMessage) : null;
    case 'status': return turnOk && typeof o.text === 'string' ? (o as unknown as ServerMessage) : null;
    case 'say': return turnOk && typeof o.text === 'string' && (o.audio === null || typeof o.audio === 'string') ? (o as unknown as ServerMessage) : null;
    case 'ui': return turnOk && Array.isArray(o.cards) ? { type: 'ui', turn: o.turn as number, cards: (o.cards as unknown[]).filter(isCard) } : null;
    case 'cancel': case 'done': return turnOk ? (o as unknown as ServerMessage) : null;
    case 'error': return typeof o.message === 'string' ? (o as unknown as ServerMessage) : null;
    default: return null;
  }
}
function isCard(c: unknown): c is Card {
  if (!c || typeof c !== 'object') return false;
  const o = c as Record<string, unknown>;
  if (o.type === 'connections' || o.type === 'departures') return Array.isArray(o.items);
  if (o.type === 'info') return typeof o.body === 'string';
  if (o.type === 'handover') return Array.isArray(o.numbers);
  return false;
}

// ---------------------------------------------------------------- where the server is

export const DEFAULT_URL = 'http://127.0.0.1:8787';
const isLocal = (u: string) => /^(https?|wss?):\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(u);
const originOf = (u: string) => { try { const x = new URL(u); return `${x.protocol}//${x.host}`; } catch { return null; } };

/**
 * The server's WebSocket address, or null (switched off). config.js `cassieUrl` names it ('' switches Cassie off);
 * a link's ?cassie= may only point at one on this machine or switch it off: what is said goes there, so a link must
 * not pick someone else's server (as for ?kante=, src/engine.ts).
 */
export function cassieAddress(search: string, config: { cassieUrl?: unknown } | null | undefined): string | null {
  const c = config?.cassieUrl;
  const configured = c === '' || c === false || c === null ? null
    : typeof c === 'string' && /^(https?|wss?):\/\//i.test(c.trim()) ? c.trim().replace(/\/+$/, '') : DEFAULT_URL;
  const q = new URLSearchParams(search).get('cassie');
  let base = configured;
  if (q != null) {
    if (/^(|off|none|0)$/i.test(q.trim())) return null;
    const o = originOf(q.trim());
    if (o && (isLocal(o) || (configured && o === originOf(configured)))) base = o;
  }
  if (!base) return null;
  const token = new URLSearchParams(search).get('cassieToken');
  const ws = base.replace(/^http/i, 'ws') + '/ws';
  return token ? `${ws}?token=${encodeURIComponent(token)}` : ws;
}

// ---------------------------------------------------------------- reaching the server again

export const RECONNECT_FIRST_MS = 1000;
export const RECONNECT_MAX_MS = 15000;
/** 1 s, 2 s, 4 s … at most 15 s, each spread by up to 30 % so that many pages do not come back at once (Cassie's). */
export function reconnectDelayMs(attempt: number, random: () => number = Math.random): number {
  const base = Math.min(RECONNECT_MAX_MS, RECONNECT_FIRST_MS * 2 ** Math.max(0, Math.min(attempt, 10)));
  return Math.round(Math.min(RECONNECT_MAX_MS, base * (1 + 0.3 * (2 * random() - 1))));
}

// ---------------------------------------------------------------- sound

export const RATE = 16000;
/** At most this much of one question is sent (the server takes 60 s). */
export const MAX_UTTERANCE_S = 30;

/** Mono samples at `from` Hz to 16 kHz, by averaging (the microphone's 44.1 or 48 kHz down to speech's 16). */
export function resample(x: Float32Array, from: number, to = RATE): Float32Array {
  if (from === to) return x;
  const n = Math.floor((x.length * to) / from);
  const out = new Float32Array(n);
  const step = from / to;
  for (let i = 0; i < n; i++) {
    const a = Math.floor(i * step), b = Math.min(x.length, Math.max(a + 1, Math.floor((i + 1) * step)));
    let s = 0;
    for (let j = a; j < b; j++) s += x[j];
    out[i] = s / (b - a);
  }
  return out;
}

/** 16-bit PCM WAV of mono samples. */
export function encodeWav(x: Float32Array, rate = RATE): Uint8Array {
  const buf = new ArrayBuffer(44 + x.length * 2);
  const v = new DataView(buf);
  const str = (at: number, s: string) => { for (let i = 0; i < s.length; i++) v.setUint8(at + i, s.charCodeAt(i)); };
  str(0, 'RIFF'); v.setUint32(4, 36 + x.length * 2, true); str(8, 'WAVE');
  str(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
  v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
  str(36, 'data'); v.setUint32(40, x.length * 2, true);
  for (let i = 0; i < x.length; i++) v.setInt16(44 + i * 2, Math.round(Math.max(-1, Math.min(1, x[i])) * 32767), true);
  return new Uint8Array(buf);
}

export function base64(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

export const rms = (x: Float32Array) => {
  let s = 0;
  for (let i = 0; i < x.length; i++) s += x[i] * x[i];
  return Math.sqrt(s / (x.length || 1));
};

/**
 * Where speech starts and ends, from the loudness of short frames: louder than the room's noise (which it learns from
 * the quiet frames) for a while is speech; quiet for a while after it is its end. While Cassie speaks the bar is higher
 * (`raise`), so her own voice through the speaker, which the browser's echo cancelling mostly removes, does not count.
 */
export class SpeechDetector {
  noise = 0.004;
  speaking = false;
  private loud = 0;
  private quiet = 0;
  private heard = 0;
  private low = Infinity;
  /** Minimum loudness that counts as speech, however quiet the room. */
  static readonly FLOOR = 0.012;
  static readonly START_MS = 120;
  static readonly END_MS = 900;
  static readonly MIN_SPEECH_MS = 280;
  /** Speech pauses between words; a sound that never drops to the bar for this long is the room (a train, a fan). */
  static readonly STEADY_MS = 6000;

  threshold(raise = 1): number {
    return Math.max(SpeechDetector.FLOOR, this.noise * 3.2) * raise;
  }

  /** One frame's loudness and length; 'start' when speech begins, 'end' when it has ended (long enough to count),
   *  'short' when what began was too short to be speech (a knock, a cough), else null. */
  feed(level: number, ms: number, raise = 1): 'start' | 'end' | 'short' | null {
    const on = level > this.threshold(raise);
    if (!this.speaking) {
      if (!on) this.noise += (Math.min(level, 0.05) - this.noise) * Math.min(1, ms / 1500); // learn the room
      this.loud = on ? this.loud + ms : 0;
      if (this.loud >= SpeechDetector.START_MS) {
        this.speaking = true;
        this.heard = this.loud;
        this.quiet = 0;
        this.low = level;
        return 'start';
      }
      return null;
    }
    this.heard += ms;
    this.low = Math.min(this.low, level);
    if (this.heard >= SpeechDetector.STEADY_MS && this.low > this.threshold(raise)) {
      this.noise = Math.min(this.low, 0.05); // never quieter than this all along: that is the room's noise
      this.speaking = false;
      this.loud = 0;
      return 'short';
    }
    this.quiet = on ? 0 : this.quiet + ms;
    if (this.quiet >= SpeechDetector.END_MS) {
      this.speaking = false;
      this.loud = 0;
      return this.heard - this.quiet >= SpeechDetector.MIN_SPEECH_MS ? 'end' : 'short';
    }
    return null;
  }

  reset(): void {
    this.speaking = false;
    this.loud = this.quiet = this.heard = 0;
    this.low = Infinity;
  }
}

// ---------------------------------------------------------------- what the orb shows for a card

const VEHICLE_ICON: Record<string, IconName> = {
  T: 'tram', TRAM: 'tram', NFT: 'tram', B: 'bus', BUS: 'bus', NFB: 'bus', BAT: 'boat', BAV: 'boat', M: 'tram',
};
const vehicleIcon = (category: string | undefined): IconName => VEHICLE_ICON[(category || '').toUpperCase()] || 'train';
const INFO_ICON: Record<string, IconName> = {
  tickets: 'ticket', halbtax: 'card', ga: 'card', visitors: 'world', children: 'family', bike: 'bike', dog: 'dog',
  access: 'accessibility', lost: 'search', delay: 'timer', platform: 'train', night: 'night', santiago: 'app',
};

/** The figure for a card: the time the ride leaves with its vehicle, the next departure, a pictogram for a travel
 *  question, a warning for an emergency. null: the orb stays itself. */
export function figureFor(card: Card): OrbFigureSpec | null {
  switch (card.type) {
    case 'connections': {
      const c = card.items[0];
      return c ? { kind: 'amount', text: c.dep, icon: vehicleIcon(c.categories[0]), alt: `${c.dep} → ${c.arr}` } : null;
    }
    case 'departures': {
      const d = card.items[0];
      return d ? { kind: 'icon', name: vehicleIcon(d.category), amount: d.time, alt: `${d.line} ${d.time}` } : null;
    }
    case 'info': return { kind: 'icon', name: INFO_ICON[card.id || ''] || 'info', alt: card.title };
    case 'handover': return { kind: 'icon', name: 'warning', alt: card.title };
  }
}
