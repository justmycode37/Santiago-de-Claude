// Cassie's page over the map: her orb, what was said, the cards of her answer, and the bar to switch the microphone
// or type a question. Built when opened and removed when closed (the voice session with it); cassie.css styles it.
import { buildFigure } from './orb/figures/figure.ts';
import { readFigureSpec } from './orb/figures/spec.ts';
import { OrbView, type OrbColors } from './orb/orb-view.ts';
import { figureFor, type Card, type CassieContext, type ConnectionItem } from './protocol.ts';
import { VoiceSession, type SessionState } from './session.ts';

export interface PanelHooks {
  /** The app's context right now (asked when the panel opens and before each question). */
  context(): CassieContext;
  /** A connection of a card, opened as Santiago's journey (the panel closes). */
  openTrip(card: Extract<Card, { type: 'connections' }>, item: ConnectionItem): void;
  /** A stop of a departures card, shown on the map (the panel closes). */
  showStop(lat: number, lon: number): void;
  /** The panel's own close button. */
  close(): void;
}

const STATE_TEXT: Record<SessionState, string> = {
  offline: 'Not reachable', connecting: 'Connecting…', idle: 'Microphone off', listening: 'Listening',
  hearing: 'Hearing you', thinking: 'Thinking…', speaking: 'Speaking',
};
const svg = (cls: string, d: string) => `<svg class="${cls}" viewBox="0 0 24 24" aria-hidden="true"><path d="${d}"/></svg>`;
const MIC = 'M12 3.5a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0v-5a3 3 0 0 0-3-3zM5.5 11a6.5 6.5 0 0 0 13 0M12 17.5v3';
const MIC_OFF = 'M15 9.5v-3a3 3 0 0 0-5.6-1.5M9 9v2.5a3 3 0 0 0 4.6 2.5M5.5 11a6.5 6.5 0 0 0 10.4 5.2M18.5 11a6.4 6.4 0 0 1-.5 2.5M12 17.5v3M4 4l16 16';

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, text?: string): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

function orbColors(of: Element): OrbColors {
  const s = getComputedStyle(of);
  return { color: s.getPropertyValue('--cassie-orb').trim() || '#6e6e73', accent: s.getPropertyValue('--cassie-orb-accent').trim() || '#1c1c1e' };
}

export class CassiePanel {
  readonly root: HTMLElement;
  private readonly session: VoiceSession;
  private readonly orb: OrbView;
  private readonly stateEl: HTMLElement;
  private readonly you: HTMLElement;
  private readonly says: HTMLElement;
  private readonly cardsEl: HTMLElement;
  private readonly note: HTMLElement;
  private readonly mic: HTMLButtonElement;
  private readonly themeWatch: MutationObserver;
  private readonly hooks: PanelHooks;

  constructor(url: string, hooks: PanelHooks) {
    this.hooks = hooks;
    const root = this.root = el('div', 'cassie');
    root.setAttribute('role', 'dialog');
    root.setAttribute('aria-label', 'Cassie, your voice assistant for public transport');

    const top = el('header', 'cassie-top');
    const name = el('div', 'cassie-name');
    name.append(el('b', '', 'Cassie'), this.stateEl = el('span', 'cassie-state', STATE_TEXT.connecting));
    const x = el('button', 'cassie-x');
    x.type = 'button';
    x.setAttribute('aria-label', 'Close Cassie');
    x.innerHTML = svg('', 'M5 5l14 14M19 5L5 19');
    x.addEventListener('click', () => hooks.close());
    top.append(name, x);

    const stage = el('div', 'cassie-stage');
    const orbBox = el('div', 'cassie-orb-box');
    orbBox.setAttribute('role', 'img');
    stage.append(orbBox);

    const captions = el('div', 'cassie-captions');
    captions.setAttribute('aria-live', 'polite');
    captions.append(this.you = el('p', 'cassie-you'), this.says = el('p', 'cassie-says', 'Hi, I’m Cassie. Where would you like to go?'));

    this.cardsEl = el('div', 'cassie-cards');
    this.note = el('div', 'cassie-note');
    this.note.hidden = true;

    const bar = el('form', 'cassie-bar');
    this.mic = el('button', 'cassie-mic');
    this.mic.type = 'button';
    this.mic.setAttribute('aria-label', 'Microphone');
    this.mic.setAttribute('aria-pressed', 'false');
    this.mic.innerHTML = svg('on', MIC) + svg('off', MIC_OFF);
    this.mic.addEventListener('click', () => this.toggleMic());
    const type = el('label', 'cassie-type');
    const input = el('input');
    input.type = 'text';
    input.placeholder = 'Ask Cassie, e.g. “How do I get to Bern?”';
    input.enterKeyHint = 'send';
    input.autocomplete = 'off';
    input.setAttribute('aria-label', 'Type a question for Cassie');
    const send = el('button', 'cassie-send');
    send.type = 'submit';
    send.setAttribute('aria-label', 'Ask');
    send.innerHTML = svg('', 'M5 12h13M13 6l6 6-6 6');
    type.append(input, send);
    bar.append(this.mic, type);
    bar.addEventListener('submit', (e) => {
      e.preventDefault();
      if (!input.value.trim()) return;
      this.session.setContext(this.hooks.context());
      this.session.ask(input.value);
      input.value = '';
      input.blur();
    });

    root.append(top, stage, captions, this.cardsEl, this.note, bar);
    document.body.append(root);

    this.orb = new OrbView(orbBox, orbColors(root), 150);
    this.themeWatch = new MutationObserver(() => this.orb.setColors(orbColors(root)));
    this.themeWatch.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });

    this.session = new VoiceSession(url, {
      state: (s) => this.onState(s),
      ready: () => { this.note.hidden = true; this.session.setContext(this.hooks.context()); },
      context: () => this.hooks.context(),
      heard: (t) => { this.you.textContent = t; this.says.textContent = ''; this.cardsEl.replaceChildren(); this.orb.show(null); },
      said: (t) => { this.says.textContent = t; },
      cards: (cards) => this.showCards(cards),
      problem: (code, message) => this.onProblem(code, message),
    });
    this.orb.level = () => this.session.level();
  }

  /** The microphone on (from the tap that opened the panel: browsers allow it only then). */
  async listen(): Promise<void> {
    const ok = await this.session.startMic();
    this.mic.setAttribute('aria-pressed', String(ok && this.session.micOn));
  }

  private async toggleMic(): Promise<void> {
    if (this.session.micOn) {
      this.session.mute(true);
      this.mic.setAttribute('aria-pressed', 'false');
    } else await this.listen();
  }

  private onState(s: SessionState): void {
    this.stateEl.textContent = STATE_TEXT[s];
    this.orb.speaking = s === 'speaking' || s === 'thinking';
    this.root.dataset.state = s;
    if (s === 'offline') this.onProblem('offline', '');
  }

  private onProblem(code: string, _message: string): void {
    const text: Record<string, string> = {
      offline: 'Cassie’s voice service is not reachable. Start it on this computer with <code>cd cassie && uv run python -m cassie</code>, or set <code>cassieUrl</code> in config.js.',
      stt_unavailable: 'Speech recognition is still loading or not installed on Cassie’s server. Type your question below meanwhile.',
      mic_blocked: 'The microphone is blocked for this site. Allow it in the browser’s site settings, or type your question below.',
      mic_insecure: 'The microphone needs this page over HTTPS. Type your question below instead.',
      mic_missing: 'This browser has no microphone access. Type your question below instead.',
      busy: 'That was a lot of questions at once. Wait a moment, then ask again.',
      too_big: 'That was too long to send. Ask a shorter question.',
      bad_audio: 'Your question could not be heard. Try again, or type it below.',
      stt_failed: 'Your question could not be heard. Try again, or type it below.',
      engine_failed: 'Something went wrong. Ask again.',
    };
    const html = Object.hasOwn(text, code) ? text[code] : '';
    if (!html) return;
    this.note.innerHTML = html; // (fixed texts only, nothing from the server)
    this.note.hidden = false;
  }

  private showCards(cards: Card[]): void {
    this.cardsEl.replaceChildren(...cards.map((c) => this.card(c)).filter((c): c is HTMLElement => !!c));
    const spec = cards.length ? readFigureSpec(figureFor(cards[0])) : null;
    this.orb.show(spec ? buildFigure(spec) : null);
  }

  private card(c: Card): HTMLElement | null {
    const box = el('section', 'cassie-card');
    box.append(el('h3', '', c.title));
    const go = '<svg class="cassie-go" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 5l7 7-7 7"/></svg>';
    switch (c.type) {
      case 'connections': {
        const canOpen = !!c.to && c.to.lat != null && c.to.lon != null;
        for (const item of c.items) {
          const row = el('button', 'cassie-row');
          row.type = 'button';
          row.disabled = !canOpen;
          const what = el('span', 'cassie-what');
          for (const l of item.lines.slice(0, 3)) what.append(el('span', 'cassie-badge', l));
          what.append(`${item.minutes} min${item.transfers ? ` · ${item.transfers} change${item.transfers > 1 ? 's' : ''}` : ''}`);
          if (item.delay) what.append(' · ', el('span', 'cassie-late', `+${item.delay}′`));
          row.append(el('span', 'cassie-time', `${item.dep} – ${item.arr}`), what);
          if (canOpen) {
            row.insertAdjacentHTML('beforeend', go);
            row.setAttribute('aria-label', `Open the journey leaving ${item.dep} in Santiago`);
            row.addEventListener('click', () => this.hooks.openTrip(c, item));
          }
          box.append(row);
        }
        return box;
      }
      case 'departures': {
        for (const d of c.items) {
          const row = el('div', 'cassie-row');
          const what = el('span', 'cassie-what');
          what.append(el('span', 'cassie-badge', d.line), `→ ${d.to}${d.platform ? ` · ${d.platform}` : ''}`);
          if (d.delay) what.append(' · ', el('span', 'cassie-late', `+${d.delay}′`));
          row.append(el('span', 'cassie-time', d.time), what);
          box.append(row);
        }
        const stop = c.stop;
        if (stop && stop.lat != null && stop.lon != null) {
          const show = el('button', 'cassie-row');
          show.type = 'button';
          show.append(el('span', 'cassie-what', `Show ${stop.name} on the map`));
          show.insertAdjacentHTML('beforeend', go);
          show.addEventListener('click', () => this.hooks.showStop(stop.lat!, stop.lon!));
          box.append(show);
        }
        return box;
      }
      case 'info': {
        box.append(el('p', '', c.body));
        let host = '';
        try { host = c.url && /^https:\/\//.test(c.url) ? new URL(c.url).hostname.replace(/^www\./, '') : ''; } catch { /* no link */ }
        if (host) {
          const a = el('a', '', host);
          a.href = c.url!;
          a.target = '_blank';
          a.rel = 'noopener';
          const p = el('p');
          p.style.marginTop = '6px';
          p.append(a);
          box.append(p);
        }
        return box;
      }
      case 'handover': {
        const calls = el('div', 'cassie-calls');
        for (const n of c.numbers) {
          if (!/^[0-9+]{3,15}$/.test(n.tel)) continue;
          const a = el('a', '', n.label);
          a.href = `tel:${n.tel}`;
          calls.append(a);
        }
        box.append(calls);
        return box;
      }
    }
  }

  destroy(): void {
    this.session.close();
    this.orb.destroy();
    this.themeWatch.disconnect();
    this.root.remove();
  }
}
