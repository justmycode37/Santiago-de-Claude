// Cassie's orb on a page: a canvas that draws OrbField (orb-field.ts) every frame, in the theme's greys, and the few
// texts of a figure over it. A plain-DOM port of her Angular component (orb.ts in github.com/niknal357/Hack-Apertus-Cassie,
// Apache-2.0), without the move between two places: in Santiago the orb stays in the middle of its box.
import type { FigureLabel, OrbFigure } from './figures/figure.ts';
import { ORB_BUILD_SECONDS, ORB_STILL_TIME, OrbField } from './orb-field.ts';

/** Share of the host box (its shorter side) that the orb's body spans. */
const BODY = 0.9;
/** The canvas is larger than the host on every side by this share: room for outbursts and figures. */
const MARGIN = 0.45;
/** Seconds to blend between idle and speaking. */
const BLEND_SECONDS = 0.5;
/** Following a voice: how fast the orb rises to a louder sound and settles after it. */
const VOICE_RISE_SECONDS = 0.05;
const VOICE_FALL_SECONDS = 0.22;
const MAX_PIXEL_RATIO = 3;

export interface OrbColors { color: string; accent: string }

export class OrbView {
  /** While true the orb is livelier, like a voice. */
  speaking = false;
  /** A voice to move to: its loudness right now, 0..1 (asked every frame). */
  level: (() => number) | null = null;
  private figure: OrbFigure | null = null;
  private field: OrbField;
  private readonly canvas: HTMLCanvasElement;
  private readonly texts: HTMLElement;
  private readonly ctx: CanvasRenderingContext2D | null;
  private readonly first = performance.now();
  private frame = 0;
  private last = 0;
  private blend = 0;
  private lively = 0;
  private stopped = false;
  private visible = true;
  private centre = { x: 0, y: 0, r: 0 };
  private fitted = '';
  private readonly host: HTMLElement;
  private readonly startDelay: number;
  private readonly motion = window.matchMedia('(prefers-reduced-motion: reduce)');
  private readonly resizes: ResizeObserver;
  private readonly sightings: IntersectionObserver | null;
  private readonly onMotion = () => { this.paint(performance.now()); this.wake(); };

  constructor(host: HTMLElement, colors: OrbColors, startDelay = 0) {
    this.host = host;
    this.startDelay = startDelay;
    this.field = new OrbField(colors);
    host.classList.add('cassie-orb');
    this.canvas = document.createElement('canvas');
    this.canvas.setAttribute('aria-hidden', 'true');
    this.texts = document.createElement('div');
    this.texts.className = 'cassie-orb-texts';
    this.texts.setAttribute('aria-hidden', 'true');
    host.replaceChildren(this.canvas, this.texts);
    this.ctx = this.canvas.getContext('2d');
    this.resizes = new ResizeObserver(() => { this.paint(performance.now()); this.wake(); });
    this.resizes.observe(host);
    this.sightings = typeof IntersectionObserver === 'undefined' ? null : new IntersectionObserver((entries) => {
      this.visible = entries[entries.length - 1].isIntersecting;
      if (this.visible) this.wake();
    });
    this.sightings?.observe(host);
    this.motion.addEventListener('change', this.onMotion);
    this.last = this.first;
    this.wake();
  }

  /** New colours (the theme changed): the orb is drawn anew in them, keeping its figure. */
  setColors(colors: OrbColors): void {
    if (colors.color === this.field.color && colors.accent === this.field.accent) return;
    this.field = new OrbField(colors);
    this.wake();
  }

  /** What the orb turns into, or null for the orb itself. */
  show(figure: OrbFigure | null): void {
    this.figure = figure;
    this.drawLabels(figure?.labels ?? []);
    this.host.setAttribute('aria-label', figure?.alt || '');
    this.wake();
  }

  wake(): void {
    if (this.stopped || this.frame) return;
    if (this.visible && !this.motion.matches) this.frame = requestAnimationFrame(this.tick);
    else this.paint(performance.now());
  }

  destroy(): void {
    this.stopped = true;
    if (this.frame) cancelAnimationFrame(this.frame);
    this.frame = 0;
    this.resizes.disconnect();
    this.sightings?.disconnect();
    this.motion.removeEventListener('change', this.onMotion);
  }

  private readonly tick = (now: number) => {
    this.frame = 0;
    if (this.stopped || !this.host.isConnected) return;
    if (now - this.last >= 14) this.paint(now); // at most about 60 pictures a second
    if (this.visible && !this.motion.matches) this.frame = requestAnimationFrame(this.tick);
  };

  /** Matches the canvas to the host (with a margin all round); false while there is nothing to draw on. */
  private fit(): boolean {
    const w = this.host.clientWidth, h = this.host.clientHeight, box = Math.min(w, h);
    if (box <= 0) return false;
    const ratio = Math.min(window.devicePixelRatio || 1, MAX_PIXEL_RATIO);
    const margin = Math.ceil(box * MARGIN);
    const size = `${w}x${h}x${ratio}`;
    if (size !== this.fitted) {
      this.fitted = size;
      const s = this.canvas.style;
      s.left = `${-margin}px`; s.top = `${-margin}px`;
      s.width = `${w + 2 * margin}px`; s.height = `${h + 2 * margin}px`;
      this.canvas.width = Math.round((w + 2 * margin) * ratio);
      this.canvas.height = Math.round((h + 2 * margin) * ratio);
      this.host.style.setProperty('--orb-unit', `${(box * BODY) / 2}px`);
    }
    this.centre = { x: this.canvas.width / 2, y: this.canvas.height / 2, r: (box * BODY * ratio) / 2 };
    return true;
  }

  private paint(now: number): void {
    const ctx = this.ctx;
    if (!ctx || !this.fit()) return;
    ctx.clearRect(0, 0, this.canvas.width, this.canvas.height);
    const { x, y, r } = this.centre;
    if (this.motion.matches) { // one complete still picture
      if (this.field.figure !== this.figure) this.field.show(this.figure, ORB_STILL_TIME, 0);
      this.field.settle();
      this.field.draw(ctx, x, y, r, ORB_STILL_TIME);
      return;
    }
    const elapsed = Math.min(0.1, Math.max(0, (now - this.last) / 1000));
    this.last = now;
    const loud = this.level ? Math.min(1, Math.max(0, this.level() || 0)) : 0;
    this.blend += (loud - this.blend) * (1 - Math.exp(-elapsed / (loud > this.blend ? VOICE_RISE_SECONDS : VOICE_FALL_SECONDS)));
    const target = this.speaking ? 1 : 0;
    this.lively = target > this.lively ? Math.min(target, this.lively + elapsed / BLEND_SECONDS)
      : Math.max(target, this.lively - elapsed / BLEND_SECONDS);
    const energy = Math.max(this.blend, this.lively * this.lively * (3 - 2 * this.lively));
    const since = (now - this.first) / 1000;
    const build = since - Math.max(0, this.startDelay) / 1000;
    const time = ORB_STILL_TIME + since;
    if (this.field.figure !== this.figure) this.field.show(this.figure, time);
    this.field.draw(ctx, x, y, r, time, build >= ORB_BUILD_SECONDS ? Infinity : build, energy);
  }

  private drawLabels(labels: readonly FigureLabel[]): void {
    const place = (v: number) => `calc(50% + var(--orb-unit, 100px) * ${v.toFixed(3)})`;
    this.texts.replaceChildren(...labels.map((l) => {
      const span = document.createElement('span');
      span.className = `cassie-orb-label is-${l.look} is-${l.align} is-${l.edge}`;
      span.style.left = place(l.x);
      span.style.top = place(l.y);
      if (l.width) span.style.maxWidth = `calc(var(--orb-unit, 100px) * ${l.width})`;
      span.textContent = l.text;
      return span;
    }));
  }
}
