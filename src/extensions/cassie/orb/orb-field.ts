/**
 * Ported from Cassie (github.com/niknal357/Hack-Apertus-Cassie, src/mycss-mock/projects/voicebot-element/src/app/orb/,
 * Apache-2.0): the drawing is hers, the colours are Santiago's greys (the add-on passes the theme's, cassie.css).
 *
 * The voice assistant's orb: a ball of water made of small blobs in grey.
 *
 * The blobs ride on a slowly turning sphere and are pushed around by a gentle
 * current. One broad S-shaped wave
 * travels through the ball: blobs swell as it passes and thin out behind it.
 * Every blob has its own soft, slightly irregular outline that keeps changing,
 * and no two blobs ever touch: sizes are limited each frame so that a minimum
 * gap to every neighbour is kept, also where the current pushes them together.
 *
 * The orb can also turn into a figure (a pictogram, a chart, an amount: see
 * figures/): `show` sends the blobs flying to the figure's dots, where they
 * flow together into solid shapes (see fluid.ts) that keep breathing like
 * water, and `show(null)` lets the shapes break up into blobs that return to
 * the ball. Blobs alone only come near a shape, so a figure brings its exact
 * shapes along: a shape fills as its blobs land and thins out as they leave,
 * and a settled figure is exactly what was drawn. A blob stands for the same area all the way: what leaves a shape
 * is as much as the drop that flies, and as much as what it adds where it
 * lands, so a picture never thins out while it changes. Drops of the ball
 * never touch; drops on their way between shapes may flow into one another.
 *
 * Plain drawing maths with no framework imports. The orb itself is a pure function
 * of `time`, built from frequencies that share no common period, so the motion
 * never visibly repeats and any moment can be drawn on its own. A figure adds
 * only what `show` was told and when.
 */

import type { OrbFigure } from './figures/figure.ts';
import { thinDots } from './figures/ink.ts';
import { type Cast, Fluid, type Shift } from './fluid.ts';

/** Just enough of a 2D canvas context to draw the orb (a real canvas or a test double). */
export interface OrbCanvas {
  fillStyle: string | CanvasGradient | CanvasPattern;
  beginPath(): void;
  moveTo(x: number, y: number): void;
  quadraticCurveTo(cpx: number, cpy: number, x: number, y: number): void;
  globalAlpha: number;
  lineTo(x: number, y: number): void;
  arc(x: number, y: number, radius: number, startAngle: number, endAngle: number): void;
  ellipse(
    x: number,
    y: number,
    radiusX: number,
    radiusY: number,
    rotation: number,
    startAngle: number,
    endAngle: number,
  ): void;
  closePath(): void;
  fill(): void;
}

export interface OrbFieldOptions {
  /** Number of blobs on the whole sphere; about half face the viewer at any time. */
  dots?: number;
  /** Blob colour. Defaults to a mid grey. */
  color?: string;
  /** Colour of the blobs a figure points out. Defaults to near-black. */
  accent?: string;
}

/** A mid grey: the orb's colour on a light page (cassie.css sets the theme's). */
export const ORB_COLOR = '#6E6E73';
/** Near-black, for the parts of a figure that are pointed out. */
export const ORB_ACCENT = '#1C1C1E';
/** Seconds the orb takes to turn into a figure, or back. */
export const MORPH_SECONDS = 1.3;
/**
 * Share of that time one blob needs for its own flight; the rest is the spread of their
 * starts. Each flight starts and lands softly. With half of the time for a flight, a shape
 * is poured from one place to the other: at any moment a part of it has not left yet, a
 * part is on its way and a part has arrived.
 */
const FLIGHT = 0.5;
/** How far a flight bends to the side, as a share of its length. All bend the same way: a slight swirl. */
const CURL = 0.12;
/**
 * The pace of a change. What there is to see of it (drops moving, shapes forming and
 * dissolving) is slowest at its start, fastest at its middle and slowest again at its end:
 * after the share `p` of its time, about the share `changeEase(p)` of it has happened,
 * whatever the two pictures are. See `measure`.
 */
export const changeEase = (p: number): number => {
  const k = Math.min(1, Math.max(0, p));
  return k * k * k * (k * (6 * k - 15) + 10);
};
/** Moments of a change that are looked at to learn its pace, and the steps of the pace kept. */
const PACE_SAMPLES = 32,
  PACE_STEPS = 128;
/** To learn the pace, the picture is looked at as a grid of this many cells each way. */
const PACE_CELLS = 64;
/** How much a change of each colour is seen on white: the brand colour, the accent, the pale one. */
const PACE_SEEN = [1, 1.5, 0.35] as const;
/** How often what was measured is evened out with its neighbours. */
const PACE_SMOOTH = 2;
/** The share of a change that goes evenly with its course, so that no stretch of it is skipped. */
const PACE_EVEN = 0.01;
/**
 * No stretch of a change is gone through faster than this many times its even pace. The
 * pace follows what is seen, but never so closely that single blobs would have to race:
 * each of them is to start slowly, be fastest half-way and land slowly too.
 */
const PACE_STEEPEST = 1.5;
/**
 * A change that is cut short by the next one: a blob in flight keeps the speed it has and
 * turns toward its new place in one curve. This is the most of that speed that is kept, in
 * body radii a second.
 */
const CAUGHT_FASTEST = 2.5;
/**
 * The pace of a change that takes over from one under way: it starts at this many times
 * its even pace, not from a standstill, and ends slowly.
 */
const CAUGHT_PACE = 1;
// What a blob does in a picture: flow with the orb, ride with the orb unseen, hold a
// place in a figure, or (only as a starting point, where a change was cut short) be
// wherever it was caught in flight, or ride with the orb at the size it was caught at.
const ROLE_FLOW = 0,
  ROLE_REST = 1,
  ROLE_PLACE = 2,
  ROLE_CAUGHT = 3,
  ROLE_RIDING = 4;
/**
 * The radius of a drop that stands for an area, as a share of the root of that area. A drop
 * on its own in the fluid shows this much of its area too (see LOOSE_SPREAD).
 */
const DROP_OF_INK = 0.53;
/**
 * How far the ink of a drop on its own spreads in the fluid, as a multiple of the root of
 * its area: so little that drops side by side flow together into a solid shape at once, and
 * so much that the fluid of a single drop stays inside the drop that is drawn. The least it
 * can be is a cell and a half of the fluid's grid.
 */
const LOOSE_SPREAD = 1.6,
  FINEST_LOOSE = 0.034;
/** The shares of a flight in which a blob comes loose from its shape and settles into the new one. */
const LIFT = 0.25,
  LAND = 0.25;
/** A blob that moves less than this from one shape to the next stays part of the fluid, the more the less it moves. */
const STILL_REACH = 0.25;
/** A blob of a shape keeps a place in the next shape if there is one this near, in body radii. */
const KEEP_REACH = 0.09;
/** A ripple that passes moves the edge of an exact shape by this much for each share its ink swells, in body radii. */
const SWELL_EDGE = 0.035;
/** Colours a figure can use: the brand colour, the accent, and the brand colour made pale. */
const TONES = 3;
/** Strength of the pale colour. */
const PALE = 0.3;
/** The pale colour is drawn first, the accent last, so that what is pointed out lies on top. */
const DRAW_ORDER = [2, 0, 1] as const;
/** How far the fluid of a figure may reach from the centre, in body radii. */
const FLUID_REACH = 1.85;
/** A moment that makes a good still picture (used when motion is reduced). */
export const ORB_STILL_TIME = 7.4;
/** Seconds from the first blob appearing to the complete orb. */
export const ORB_BUILD_SECONDS = 1.7;
/** Share of the build-up one blob takes to grow from nothing to its size. */
const BUILD_GROW = 0.36;
/**
 * How far blobs can reach beyond the body radius passed to `draw`, as a factor
 * of that radius. Size the canvas at least this much larger than the body.
 */
export const ORB_REACH = 1.48;
/** Smallest clear space between any two blobs, in body radii. */
export const ORB_GAP = 0.018;

// Blob sizes as a share of the distance between neighbouring blobs (0.5 would touch).
const REST = 0.12,
  SWELL = 0.52;
// The wave: half-width of the main ribbon, and the fainter echo beside it.
const WAVE_WIDTH = 0.28,
  ECHO = 0.34,
  ECHO_AT = 0.74,
  ECHO_WIDTH = 0.17;
/** 0 = a true sphere seen from the front (blobs crowd at the rim), 1 = evenly spread. */
const SPREAD = 0.55;
/** Speaking: outbursts come from this many overlapping voices, each with its own rhythm (seconds). */
const VOICE_PERIODS = [0.87, 1.13, 1.49, 1.93, 2.57];
/**
 * How far an outburst pushes the rim out, in body radii, and the furthest any blob may go:
 * `EASES_FROM` is where a blob begins to slow toward that limit. The limit is kept well above
 * what an ordinary outburst reaches, so its tip is not pressed flat against it.
 */
const BURST_PUSH = 0.44,
  EASES_FROM = 1.34,
  FURTHEST = 1.44;
/**
 * How wide an outburst is round the rim, in radians: the narrowest, and how much wider one may
 * be. The push falls away from the middle of an outburst in a straight-sided peak (not a round
 * hill), so it is a spike: one drop furthest out, the flanks hollow.
 */
const BURST_WIDTH = 0.1,
  BURST_WIDER = 0.07;
/** How much the whole ball swells at full speaking energy, in body radii. */
const VOICE_SWELL = 0.03;
/** Corners of a blob outline. */
const CORNERS = 7;

const TAU = Math.PI * 2;
const GOLDEN_ANGLE = Math.PI * (3 - Math.sqrt(5));
const CORNER_COS = Array.from({ length: CORNERS }, (_, k) => Math.cos((k / CORNERS) * TAU));
const CORNER_SIN = Array.from({ length: CORNERS }, (_, k) => Math.sin((k / CORNERS) * TAU));
const smooth = (from: number, to: number, value: number) => {
  const k = Math.min(1, Math.max(0, (value - from) / (to - from)));
  return k * k * (3 - 2 * k);
};
/** Repeatable 0..1 value for a pair of whole numbers. */
const hash = (a: number, b: number) => {
  const value = Math.sin(a * 127.1 + b * 311.7) * 43758.5453;
  return value - Math.floor(value);
};
/** Small repeatable random number generator, so every orb is the same orb. */
function randomSource(seed: number) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let n = Math.imul(state ^ (state >>> 15), 1 | state);
    n = (n + Math.imul(n ^ (n >>> 7), 61 | n)) ^ n;
    return ((n ^ (n >>> 14)) >>> 0) / 4294967296;
  };
}

/** Largest circle a blob may ask for, in body radii. */
const LARGEST = 0.07;
// Neighbour search grid over the picture, in body radii: wide enough for the
// orb's outbursts and for figures. A cell is at least as wide as two of the
// largest blobs plus the gap, so blobs that could come too close are always in
// the same or a neighbouring cell. Anything further out counts to the edge cells.
const GRID = 23,
  GRID_FROM = -1.9,
  GRID_CELL = 3.8 / GRID;

export class OrbField {
  readonly count: number;
  readonly color: string;
  readonly accent: string;
  /**
   * After `update`: blob centres in body radii (origin at the orb's centre, y
   * down) and the radius of the circle each blob stays inside. Radius 0 means
   * the blob is not shown (far side of the ball, or not yet built).
   */
  readonly x: Float32Array;
  readonly y: Float32Array;
  readonly radius: Float32Array;
  /** After `update`: the colour of each blob. 0 brand, 1 accent (pointed out), 2 pale (held back). */
  readonly tone: Uint8Array;
  /**
   * After `update`: the area each blob adds to the solid shape of a figure, and
   * how far that mass spreads. A blob that is fully part of a shape has radius 0
   * and only its mass shows.
   */
  readonly mass: Float32Array;
  readonly spread: Float32Array;

  private readonly home: Float32Array;
  private readonly spacing: number;
  /** Per blob: size factor, outline wobble (two lobes, three lobes), their phases and turning speeds. */
  private readonly size: Float32Array;
  private readonly lobes: Float32Array;
  /** Per blob: when it appears during the build-up, 0..1. */
  private readonly order: Float32Array;
  private readonly chance: Float32Array;
  /** Per blob: how far it is thrown by an outburst, so a burst ends in a loose spray. */
  private readonly spray: Float32Array;
  private readonly burstAngle = new Float32Array(VOICE_PERIODS.length);
  private readonly burstPower = new Float32Array(VOICE_PERIODS.length);
  private readonly burstWidth = new Float32Array(VOICE_PERIODS.length);
  private orderedFor = Number.NaN;
  private readonly cellStart = new Int32Array(GRID * GRID + 1);
  private readonly cellFill = new Int32Array(GRID * GRID);
  private readonly cellItems: Int32Array;
  private readonly cellOf: Int32Array;
  private readonly shrink: Float32Array;
  private readonly corners = new Float64Array(CORNERS * 2);

  // Turning into a figure and back. Every blob has a role and, if it holds a place, a spot
  // in the picture being left ("from") and in the picture being formed ("to").
  // When nothing is changing, "to" is simply the picture shown.
  private target: OrbFigure | null = null;
  /** True while the orb is just the orb: no figure and no change under way. */
  private plain = true;
  private changing = false;
  private changeStart = 0;
  private changeSeconds = MORPH_SECONDS;
  private readonly fromRole: Uint8Array;
  private readonly toRole: Uint8Array;
  private readonly fromSpot: Float32Array; // x, y, how loose (caught blobs only), mass, spread per blob
  private readonly toSpot: Float32Array;
  private readonly fromTone: Uint8Array;
  private readonly toTone: Uint8Array;
  /** Per blob caught in flight: the share of its ink that was in the fluid. */
  private readonly fromWet: Float32Array;
  // Exact shapes. Per blob: whether the place it leaves and the one it goes to are parts of
  // one, and the ink it has in the shapes it leaves, with how far that spreads. That can be
  // two shapes, each in a colour, for a blob that was caught on its way from one to another.
  private readonly fromSolid: Uint8Array;
  private readonly toSolid: Uint8Array;
  private readonly leaving: Float32Array;
  private readonly leavingWide: Float32Array;
  private readonly leavingTone: Uint8Array;
  // Per blob at the moment worked out: the ink it has in the shapes it leaves (two) and in
  // the one it lands on, and the part of its mass that is loose fluid, with how far that spreads.
  private readonly wets: Float32Array;
  private readonly free: Float32Array;
  private readonly freeWide: Float32Array;
  /** The exact shapes of the figures shown so far, cast onto the fluid's grid. */
  private readonly casts = new WeakMap<OrbFigure, Cast>();
  // Per blob, while a change is under way: the area it stands for, how much it is a drop on
  // its own (0 part of a shape .. 1 loose), the share of its ink in the fluid (which also
  // frees it from keeping clear of its neighbours), and how far its ink spreads in a shape.
  private readonly ink: Float32Array;
  private readonly loose: Float32Array;
  private readonly wet: Float32Array;
  private readonly wide: Float32Array;
  /** How far along its course the change under way is. */
  private along = 1;
  /** Seconds a blob caught at full pace would need for a flight as long as the whole change. */
  private caughtScale = 0;
  private readonly fluid = new Fluid(FLUID_REACH, TONES);
  /** Per blob: when its flight starts within a change, 0..1. */
  private readonly start: Float32Array;
  /** How far along its course the change is after the share k / PACE_STEPS of its time. */
  private readonly pace = new Float32Array(PACE_STEPS + 1);
  // The picture at two moments, as a coarse grid: how much of each cell is filled, per colour.
  private seen = new Float32Array(PACE_CELLS * PACE_CELLS * TONES);
  private seenBefore = new Float32Array(PACE_CELLS * PACE_CELLS * TONES);
  private readonly hills = new Float32Array(PACE_CELLS * PACE_CELLS * TONES);
  private readonly flowing: Float32Array; // x, y, radius of the flowing orb while a pace is learnt
  // Where every blob was at the moment before the last one worked out, to tell its speed.
  private readonly before: Float32Array;
  private beforeTime = Number.NaN;
  /** Per blob: the speed (x, y) it had when a change was cut short. */
  private readonly carried: Float32Array;
  // The last moment worked out, so that `show` can start from the picture as it is.
  private lastTime = ORB_STILL_TIME;
  private lastBuild = Number.POSITIVE_INFINITY;
  private lastEnergy = 0;
  private lastTall = 1;
  private lastTaper = 0;

  constructor(options: OrbFieldOptions = {}) {
    const count = Math.max(60, Math.min(3000, Math.round(options.dots ?? 600)));
    this.count = count;
    this.color = options.color ?? ORB_COLOR;
    this.accent = options.accent ?? ORB_ACCENT;
    this.tone = new Uint8Array(count);
    this.fromRole = new Uint8Array(count);
    this.toRole = new Uint8Array(count);
    this.mass = new Float32Array(count);
    this.spread = new Float32Array(count);
    this.fromSpot = new Float32Array(count * 5);
    this.toSpot = new Float32Array(count * 5);
    this.fromTone = new Uint8Array(count);
    this.toTone = new Uint8Array(count);
    this.fromWet = new Float32Array(count);
    this.fromSolid = new Uint8Array(count);
    this.toSolid = new Uint8Array(count);
    this.leaving = new Float32Array(count * 2);
    this.leavingWide = new Float32Array(count * 2);
    this.leavingTone = new Uint8Array(count * 2);
    this.wets = new Float32Array(count * 3);
    this.free = new Float32Array(count);
    this.freeWide = new Float32Array(count);
    this.ink = new Float32Array(count);
    this.loose = new Float32Array(count);
    this.wet = new Float32Array(count);
    this.wide = new Float32Array(count);
    this.start = new Float32Array(count);
    this.flowing = new Float32Array(count * 3);
    this.before = new Float32Array(count * 2);
    this.carried = new Float32Array(count * 2);
    this.x = new Float32Array(count);
    this.y = new Float32Array(count);
    this.radius = new Float32Array(count);
    this.home = new Float32Array(count * 3);
    this.size = new Float32Array(count);
    this.lobes = new Float32Array(count * 6);
    this.order = new Float32Array(count);
    this.chance = new Float32Array(count);
    this.spray = new Float32Array(count);
    this.cellItems = new Int32Array(count);
    this.cellOf = new Int32Array(count);
    this.shrink = new Float32Array(count);
    // Distance between neighbouring blobs on the unit sphere.
    this.spacing = Math.sqrt((4 * Math.PI) / count);

    const random = randomSource(20261204);
    for (let i = 0; i < count; i++) {
      // Evenly spread starting places (a golden-angle spiral from pole to pole),
      // each nudged a little so the blobs do not line up in neat rows.
      const y = 1 - (2 * (i + 0.5)) / count;
      const ring = Math.sqrt(1 - y * y);
      const turn = i * GOLDEN_ANGLE;
      const nudge = 0.06 * this.spacing;
      const hx = Math.cos(turn) * ring + (random() - 0.5) * 2 * nudge;
      const hy = y + (random() - 0.5) * 2 * nudge;
      const hz = Math.sin(turn) * ring + (random() - 0.5) * 2 * nudge;
      const length = Math.hypot(hx, hy, hz);
      this.home[i * 3] = hx / length;
      this.home[i * 3 + 1] = hy / length;
      this.home[i * 3 + 2] = hz / length;

      this.size[i] = 0.78 + 0.34 * random() * random() + 0.2 * random();
      this.lobes[i * 6] = 0.06 + 0.13 * random(); // two-lobe depth: stretches the blob
      this.lobes[i * 6 + 1] = 0.03 + 0.07 * random(); // three-lobe depth: makes it uneven
      this.lobes[i * 6 + 2] = random() * TAU;
      this.lobes[i * 6 + 3] = random() * TAU;
      this.lobes[i * 6 + 4] = (random() < 0.5 ? -1 : 1) * (0.25 + 0.45 * random());
      this.lobes[i * 6 + 5] = (random() < 0.5 ? -1 : 1) * (0.3 + 0.6 * random());
      this.chance[i] = random();
      this.spray[i] = 0.6 + 0.9 * random() * random();
    }
  }

  // A figure breathes: it sways a little as one body and swells as a ripple passes, more so
  // while speaking. All three are told for a place in the picture at the last moment worked out.
  private readonly swayX = (px: number, py: number) =>
    0.011 * Math.sin(0.9 * this.lastTime + 1.7 * py + 0.6 * px);
  private readonly swayY = (px: number) => 0.011 * Math.sin(0.75 * this.lastTime + 1.9 * px + 2);
  private readonly swell = (px: number, py: number) =>
    1 +
    0.05 * Math.sin(1.6 * this.lastTime - 2.4 * px - 1.1 * py) +
    0.09 * this.lastEnergy * Math.sin(5.2 * this.lastTime - 3.1 * px + 0.8 * py);
  private readonly sway: Shift = { x: this.swayX, y: this.swayY };
  private readonly swellEdge = (px: number, py: number) => SWELL_EDGE * (this.swell(px, py) - 1);
  /**
   * Works out every blob for the moment `time` (seconds).
   *
   * `build` is the time in seconds since the first blob began to appear; leave
   * it out for the complete orb. A negative `build` gives an empty picture.
   *
   * `energy` (0..1) is how much the orb is speaking: 0 is the calm idle orb, 1
   * adds irregular outbursts that push out past the outline and fall back.
   * Change it gradually; the picture follows it without a jump.
   *
   * `tall` and `taper` draw the ball out of shape, for when it is moved. `tall` is its
   * height as a factor of the round ball (above 1 drawn out long, below 1 pressed flat);
   * its width changes the other way. `taper` makes its lower end thinner and its upper end
   * fuller (negative: the other way round), the shape of a drop that is drawn upward.
   */
  update(time: number, build = Number.POSITIVE_INFINITY, energy = 0, tall = 1, taper = 0): void {
    const lively = Math.min(1, Math.max(0, energy));
    const height = Math.min(2.4, Math.max(0.5, tall));
    if (this.changing && time > this.lastTime) {
      // Kept for a change that is cut short: `show` tells every blob's speed from it.
      for (let i = 0; i < this.count; i++) {
        this.before[i * 2] = this.x[i];
        this.before[i * 2 + 1] = this.y[i];
      }
      this.beforeTime = this.lastTime;
    }
    this.lastTime = time;
    this.lastBuild = build;
    this.lastEnergy = lively;
    this.lastTall = height;
    this.lastTaper = taper;
    this.flow();
    if (!this.plain) this.pose(time);
    this.separate();
  }

  /** The flowing orb at the last moment worked out, before any figure. */
  private flow(): void {
    const { lastTime: time, lastBuild: build } = this;
    if (build >= ORB_BUILD_SECONDS) {
      this.place(time, 1, this.lastEnergy, this.lastTall, this.lastTaper);
    } else {
      // Blobs appear in an order fixed at the moment the build-up began.
      const start = time - build;
      if (!(Math.abs(start - this.orderedFor) < 0.001)) this.arrange(start);
      this.place(
        time,
        Math.max(0, build) / ORB_BUILD_SECONDS,
        this.lastEnergy,
        this.lastTall,
        this.lastTaper,
      );
    }
  }

  /** The figure the orb is showing or turning into, or `null` for the orb itself. */
  get figure(): OrbFigure | null {
    return this.target;
  }

  /**
   * Turns the orb into `figure`, or back into the orb for `null`, starting at
   * the moment `time` and taking `seconds` (0 changes at once). Further calls to
   * `update` and `draw` show the change. It may be called at any moment, also
   * in the middle of an earlier change: the blobs set off from wherever they are.
   */
  show(figure: OrbFigure | null, time: number, seconds = MORPH_SECONDS): void {
    if (figure === this.target) return;
    const {
      count,
      x,
      y,
      radius,
      tone,
      mass,
      fromRole,
      toRole,
      fromSpot,
      toSpot,
      fromTone,
      toTone,
    } = this;
    const { fluid, fromSolid, toSolid, leaving, leavingWide, leavingTone, wets } = this;
    // The picture as it is at this moment.
    const since = time - this.lastTime;
    this.update(
      time,
      this.lastBuild + (since > 0 ? since : 0),
      this.lastEnergy,
      this.lastTall,
      this.lastTaper,
    );
    let caught = false;
    if (this.changing) {
      // Called in mid-change. A blob that has not set off yet is still what it was, and one
      // that has landed is what it became. One in flight sets off from where it happens to
      // be, at the speed it has, so that none of them stops dead.
      const step = this.lastTime - this.beforeTime;
      const told = step > 0 && step <= 0.1;
      // The exact shapes as far as they show at this moment are what the new change leaves.
      this.lay();
      fluid.freeze();
      for (let i = 0; i < count; i++) {
        const was = fromRole[i];
        const settled = was === ROLE_FLOW || was === ROLE_REST;
        if (settled && toRole[i] === was) continue; // it only rides along
        const local = this.flightOf(i, this.along);
        if (local >= 1) {
          fromRole[i] = toRole[i];
          fromSpot.set(toSpot.subarray(i * 5, i * 5 + 5), i * 5);
          fromTone[i] = toTone[i];
          fromSolid[i] = toSolid[i];
          leaving[i * 2] = toSolid[i] ? toSpot[i * 5 + 3] : 0;
          leaving[i * 2 + 1] = 0;
          leavingWide[i * 2] = toSpot[i * 5 + 4];
          leavingTone[i * 2] = toTone[i];
          continue;
        }
        if (local > 0) {
          // With no shape behind it and none ahead it stays with the ball, at the size it has.
          const rides = (settled || was === ROLE_RIDING) && toRole[i] !== ROLE_PLACE;
          let vx = !rides && told ? (x[i] - this.before[i * 2]) / step : 0,
            vy = !rides && told ? (y[i] - this.before[i * 2 + 1]) / step : 0;
          const speed = Math.hypot(vx, vy);
          if (speed > CAUGHT_FASTEST) {
            vx *= CAUGHT_FASTEST / speed;
            vy *= CAUGHT_FASTEST / speed;
          }
          this.carried[i * 2] = vx;
          this.carried[i * 2 + 1] = vy;
          fromRole[i] = rides ? ROLE_RIDING : ROLE_CAUGHT;
          fromSpot[i * 5] = x[i];
          fromSpot[i * 5 + 1] = y[i];
          fromSpot[i * 5 + 2] = this.loose[i];
          fromSpot[i * 5 + 3] = this.ink[i];
          fromSpot[i * 5 + 4] = this.wide[i];
          this.fromWet[i] = this.wet[i];
          fromTone[i] = tone[i];
          // The ink it has in the shapes at this moment stays in them until it has come
          // loose: what it had begun to add to the new one too.
          const landing = wets[i * 3 + 2];
          leaving[i * 2] = wets[i * 3];
          leaving[i * 2 + 1] = wets[i * 3 + 1];
          if (landing > 0) {
            const slot = i * 2 + (leaving[i * 2] > 0 ? 1 : 0);
            if (!(leaving[slot] > landing)) {
              leaving[slot] = landing;
              leavingWide[slot] = toSpot[i * 5 + 4];
              leavingTone[slot] = toTone[i];
            }
          }
          fromSolid[i] = leaving[i * 2] > 0 || leaving[i * 2 + 1] > 0 ? 1 : 0;
        }
        if (fromRole[i] === ROLE_CAUGHT || fromRole[i] === ROLE_RIDING) caught = true;
      }
    } else {
      fromRole.set(toRole);
      fromSpot.set(toSpot);
      fromTone.set(toTone);
      fromSolid.set(toSolid);
      for (let i = 0; i < count; i++) {
        leaving[i * 2] = toSolid[i] ? toSpot[i * 5 + 3] : 0;
        leaving[i * 2 + 1] = 0;
        leavingWide[i * 2] = toSpot[i * 5 + 4];
        leavingTone[i * 2] = toTone[i];
      }
      fluid.leave();
    }

    // The exact shapes of the new figure, cast onto the fluid's grid the first time it is shown.
    let cast: Cast | null = null;
    const forms = figure?.forms;
    if (figure && forms?.length) {
      cast = this.casts.get(figure) ?? null;
      if (!cast) this.casts.set(figure, (cast = fluid.cast(forms)));
    }
    fluid.hold(cast);
    toSolid.fill(0);

    if (!figure) {
      toRole.fill(ROLE_FLOW);
      toTone.fill(0);
      // Back into the ball in no particular order.
      this.start.set(this.chance);
    } else {
      // A figure with more dots than there are blobs is thinned out evenly.
      const dots = thinDots(figure.dots, count);
      const used = dots.length;
      const dotOf = (n: number) => dots[n];
      // The blobs that are showing take the places: those already part of a shape
      // first, then the largest drops. The others go along and add nothing.
      const showing = (i: number) => radius[i] + (mass[i] > 0 ? 1 : 0);
      const blobs = Array.from({ length: count }, (_, i) => i).sort(
        (a, b) => showing(b) - showing(a) || a - b,
      );
      // Blobs are paired with dots by where they are: left to left, top to top.
      // A blob that already holds a spot is judged by that exact spot, so that a
      // figure with the same dots as the last one moves nothing.
      const blobX = new Float32Array(count),
        blobY = new Float32Array(count);
      for (let i = 0; i < count; i++) {
        const held = fromRole[i] === ROLE_PLACE;
        blobX[i] = held ? fromSpot[i * 5] : x[i];
        blobY[i] = held ? fromSpot[i * 5 + 1] : y[i];
      }
      const dotX = new Float32Array(used),
        dotY = new Float32Array(used);
      for (let n = 0; n < used; n++) {
        dotX[n] = dotOf(n).x;
        dotY[n] = dotOf(n).y;
      }
      const dotFor = new Int32Array(count).fill(-1);
      // What is already where the new figure needs it stays there: a blob of a shape takes
      // the nearest free dot close by, the nearest pairs first. Only the rest has to fly.
      const taken = new Uint8Array(used);
      const cells = new Map<number, number[]>();
      const cellOf = (px: number, py: number) =>
        Math.floor(px / KEEP_REACH) * 4096 + Math.floor(py / KEEP_REACH);
      for (let n = 0; n < used; n++) {
        const key = cellOf(dotX[n], dotY[n]);
        const list = cells.get(key);
        if (list) list.push(n);
        else cells.set(key, [n]);
      }
      // A blob that adds something to its shape comes before one that only went along.
      const near: [number, number, number, number][] = [];
      for (let i = 0; i < count; i++) {
        if (fromRole[i] !== ROLE_PLACE) continue;
        const spare = fromSpot[i * 5 + 3] > 0 ? 0 : 1;
        for (let cx = -1; cx <= 1; cx++)
          for (let cy = -1; cy <= 1; cy++) {
            const list = cells.get(cellOf(blobX[i] + cx * KEEP_REACH, blobY[i] + cy * KEEP_REACH));
            if (!list) continue;
            for (const n of list) {
              const distance = Math.hypot(blobX[i] - dotX[n], blobY[i] - dotY[n]);
              if (distance <= KEEP_REACH) near.push([spare, distance, i, n]);
            }
          }
      }
      near.sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2] || a[3] - b[3]);
      let kept = 0;
      for (const [, , i, n] of near) {
        if (dotFor[i] >= 0 || taken[n]) continue;
        dotFor[i] = n;
        taken[n] = 1;
        kept++;
      }
      pair(
        blobs.filter((i) => dotFor[i] < 0).slice(0, used - kept),
        Array.from({ length: used }, (_, n) => n).filter((n) => !taken[n]),
        blobX,
        blobY,
        dotX,
        dotY,
        dotFor,
        0,
      );
      for (let i = 0; i < count; i++) {
        let n = dotFor[i];
        // A blob the figure has no dot for goes into the figure all the same: it joins the
        // nearest dot and adds nothing there. So no drop is left behind or fades where it
        // is, and when more blobs are needed again they come out of the shape.
        const spare = n < 0;
        if (spare) {
          let nearest = Infinity;
          for (let m = 0; m < used; m++) {
            const distance = (blobX[i] - dotX[m]) ** 2 + (blobY[i] - dotY[m]) ** 2;
            if (distance < nearest) {
              nearest = distance;
              n = m;
            }
          }
        }
        if (n < 0) {
          // A figure of nothing: the blob rides with the orb unseen.
          toRole[i] = ROLE_REST;
          toTone[i] = fromTone[i];
          this.start[i] = 0.5 * this.chance[i];
          continue;
        }
        const dot = dotOf(n);
        toRole[i] = ROLE_PLACE;
        toSpot[i * 5] = dot.x;
        toSpot[i * 5 + 1] = dot.y;
        toSpot[i * 5 + 2] = 0;
        toSpot[i * 5 + 3] = spare ? 0 : Math.max(0, dot.mass);
        toSpot[i * 5 + 4] = Math.max(0.02, dot.spread);
        toTone[i] = dot.tone === 1 || dot.tone === 2 ? dot.tone : 0;
        // Part of an exact shape, if the dot names one of its own colour.
        const form = dot.form === undefined ? undefined : forms?.[dot.form];
        toSolid[i] = !spare && cast && form && form.tone === toTone[i] ? 1 : 0;
        if (toSolid[i]) fluid.soak(toTone[i], dot.x, dot.y, toSpot[i * 5 + 3], toSpot[i * 5 + 4]);
        this.start[i] = Math.min(1, Math.max(0, dot.order));
      }
    }
    this.shareOut();
    this.target = figure;
    this.plain = false;
    this.changing = true;
    this.changeStart = time;
    this.changeSeconds = seconds;
    this.beforeTime = Number.NaN;
    this.along = 0;
    if (!(seconds > 0 && Number.isFinite(seconds))) this.settle();
    else if (caught) this.carryOn();
    else this.measure();
  }

  /**
   * How far a blob is through its own flight when the change is `progress` of the way along
   * its course: 0 and below before it sets off, 1 and above once it has landed. Blobs set
   * off one after the other; one that was caught in flight is on its way from the start and
   * still lands in its turn.
   */
  private flightOf(i: number, progress: number): number {
    const lands = this.start[i] * (1 - FLIGHT) + FLIGHT;
    const role = this.fromRole[i];
    const sets = role === ROLE_CAUGHT || role === ROLE_RIDING ? 0 : lands - FLIGHT;
    return (progress - sets) / (lands - sets);
  }

  /**
   * The pace of a change that takes over from one cut short. The blobs are moving already,
   * so it does not start from a standstill as `measure` would have it: it carries on at
   * about the pace of the middle of a change and ends slowly.
   */
  private carryOn(): void {
    const { pace } = this;
    for (let n = 0; n <= PACE_STEPS; n++) {
      const k = n / PACE_STEPS;
      pace[n] = CAUGHT_PACE * k * (1 - k) * (1 - k) + k * k * (3 - 2 * k);
    }
    // A blob's speed is that of its flight times the pace: this turns the speed it was
    // caught at into the bend of its new flight.
    this.caughtScale = this.changeSeconds / CAUGHT_PACE;
  }

  /**
   * The blobs that have anything to do in the change that begins set off one after the
   * other at even intervals, in the order they had. A figure is drawn part by part, and
   * left as it was the blobs would go over in waves with a lull between them; and where
   * only a part of a figure changes (one bar is pointed out, a ring closes), the change
   * would be over in a part of its time.
   */
  private shareOut(): void {
    const { count, start, fromRole, toRole, fromSpot, toSpot, fromTone, toTone } = this;
    const busy: number[] = [];
    for (let i = 0; i < count; i++) {
      const from = fromRole[i];
      const still =
        from === toRole[i] &&
        fromTone[i] === toTone[i] &&
        (from !== ROLE_PLACE ||
          (Math.abs(fromSpot[i * 5] - toSpot[i * 5]) < 0.002 &&
            Math.abs(fromSpot[i * 5 + 1] - toSpot[i * 5 + 1]) < 0.002 &&
            Math.abs(fromSpot[i * 5 + 3] - toSpot[i * 5 + 3]) < 1e-5));
      if (!still) busy.push(i);
    }
    if (busy.length < 2) return;
    busy.sort((a, b) => start[a] - start[b] || a - b);
    for (let n = 0; n < busy.length; n++) start[busy[n]] = n / (busy.length - 1);
  }

  /**
   * Learns the pace of the change that begins. Every blob flies in its own time, far or
   * not, large or small, so how much there is to see at each moment differs from one pair
   * of pictures to the next. The change is gone through once and looked at as a coarse
   * picture: what changes in it from one moment to the next is added up, and from that
   * `pace` tells where on its course the change has to be at each moment for the share
   * `changeEase` of it to have been seen by then, as nearly as PACE_STEEPEST allows.
   */
  private measure(): void {
    const { count, x, y, radius, mass, tone, spread, hills, flowing, pace } = this;
    const time = this.lastTime;
    this.flow();
    for (let i = 0; i < count; i++) {
      flowing[i * 3] = x[i];
      flowing[i * 3 + 1] = y[i];
      flowing[i * 3 + 2] = radius[i];
    }
    const cell = (2 * FLUID_REACH) / PACE_CELLS;
    const layer = PACE_CELLS * PACE_CELLS;
    // What changes between each moment looked at and the one before it.
    const rate = new Float64Array(PACE_SAMPLES + 1);
    for (let k = 0; k <= PACE_SAMPLES; k++) {
      for (let i = 0; i < count; i++) {
        x[i] = flowing[i * 3];
        y[i] = flowing[i * 3 + 1];
        radius[i] = flowing[i * 3 + 2];
      }
      this.fly(k / PACE_SAMPLES);
      // The picture now: `seen` holds the drops, `hills` what the blobs add to the shapes.
      const before = this.seen;
      const now = this.seenBefore;
      this.seen = now;
      this.seenBefore = before;
      now.fill(0);
      hills.fill(0);
      for (let i = 0; i < count; i++) {
        // Where the blob is in the grid: cell (cx, cy) has its middle at cx + 0.5, cy + 0.5.
        const gx = (x[i] + FLUID_REACH) / cell - 0.5,
          gy = (y[i] + FLUID_REACH) / cell - 0.5;
        const first = tone[i] * layer;
        if (radius[i] > 0) {
          // A drop: its area in cells, shared among the four cells around it, so that a
          // small move is a small change.
          const cx = Math.floor(gx),
            cy = Math.floor(gy);
          if (cx >= 0 && cy >= 0 && cx < PACE_CELLS - 1 && cy < PACE_CELLS - 1) {
            const area = (Math.PI * radius[i] * radius[i]) / (cell * cell);
            const fx = gx - cx,
              fy = gy - cy;
            const at = first + cy * PACE_CELLS + cx;
            now[at] += area * (1 - fx) * (1 - fy);
            now[at + 1] += area * fx * (1 - fy);
            now[at + PACE_CELLS] += area * (1 - fx) * fy;
            now[at + PACE_CELLS + 1] += area * fx * fy;
          }
        }
        if (mass[i] > 0 && spread[i] > 0) {
          // What it adds to a shape: the same hill as in the fluid that is drawn (fluid.ts).
          const reach = spread[i] / cell;
          const peak = (6 * mass[i]) / (Math.PI * spread[i] * spread[i]);
          const inverse = 1 / (reach * reach);
          const top = Math.max(0, Math.ceil(gy - reach)),
            bottom = Math.min(PACE_CELLS - 1, Math.floor(gy + reach));
          const left = Math.max(0, Math.ceil(gx - reach)),
            right = Math.min(PACE_CELLS - 1, Math.floor(gx + reach));
          for (let row = top; row <= bottom; row++) {
            const high = (row - gy) * (row - gy);
            const at = first + row * PACE_CELLS;
            for (let column = left; column <= right; column++) {
              const d = 1 - ((column - gx) * (column - gx) + high) * inverse;
              if (d > 0) hills[at + column] += peak * d * d;
            }
          }
        }
      }
      let change = 0;
      for (let t = 0; t < TONES; t++) {
        let sum = 0;
        for (let at = t * layer, end = at + layer; at < end; at++) {
          // There is shape where the hills reach 1, with an edge about a cell wide. A cell
          // full of shape or of drops cannot get any fuller, and a drop on its way to a
          // shape or from one lies in the fluid it adds to: what shows is the more of the two.
          const shape = (hills[at] - 1) * 2 + 0.5;
          const filled = shape > 1 ? 1 : shape > 0 ? shape : 0;
          const drops = now[at] < 1 ? now[at] : 1;
          const a = drops > filled ? drops : filled;
          now[at] = a;
          const b = before[at];
          sum += a > b ? a - b : b - a;
        }
        change += sum * PACE_SEEN[t];
      }
      // The first picture has none before it to differ from.
      rate[k] = k > 0 ? change : 0;
    }
    // Evened out a little: a pace that follows every bump of it would make the blobs jerk.
    for (let pass = 0; pass < PACE_SMOOTH; pass++) {
      let before = rate[1];
      for (let k = 1; k <= PACE_SAMPLES; k++) {
        const here = rate[k];
        const after = k < PACE_SAMPLES ? rate[k + 1] : here;
        rate[k] = (before + 2 * here + after) / 4;
        before = here;
      }
    }
    const done = new Float64Array(PACE_SAMPLES + 1);
    for (let k = 1; k <= PACE_SAMPLES; k++) done[k] = done[k - 1] + rate[k];
    const all = done[PACE_SAMPLES];
    for (let k = 0; k <= PACE_SAMPLES; k++) {
      const even = k / PACE_SAMPLES;
      done[k] = all > 0 ? (1 - PACE_EVEN) * (done[k] / all) + PACE_EVEN * even : even;
    }
    // Turned round: for each moment, how far along the change is to have shown its share by then.
    let k = 1;
    for (let n = 0; n <= PACE_STEPS; n++) {
      const share = changeEase(n / PACE_STEPS);
      while (k < PACE_SAMPLES && done[k] < share) k++;
      const span = done[k] - done[k - 1];
      pace[n] = (k - 1 + (span > 0 ? (share - done[k - 1]) / span : 1)) / PACE_SAMPLES;
    }
    pace[0] = 0;
    pace[PACE_STEPS] = 1;
    this.temper();
    // Back to the picture as it is.
    this.update(time, this.lastBuild, this.lastEnergy, this.lastTall, this.lastTaper);
  }

  /**
   * Keeps the pace from racing. Where little is to be seen (shapes that only shift inside,
   * the last blobs coming in) the pace found would hurry through, and the blobs with it.
   * No step may be steeper than PACE_STEEPEST; what is cut off is made up by stretching
   * all the others alike, so that the course still ends where it must.
   */
  private temper(): void {
    const { pace } = this;
    const steps = new Float64Array(PACE_STEPS);
    for (let n = 0; n < PACE_STEPS; n++) steps[n] = pace[n + 1] - pace[n];
    const most = PACE_STEEPEST / PACE_STEPS;
    const whole = (stretch: number) => {
      let sum = 0;
      for (let n = 0; n < PACE_STEPS; n++) sum += Math.min(most, steps[n] * stretch);
      return sum;
    };
    if (whole(1) >= 1 - 1e-9) return; // nothing is too steep
    let low = 1,
      high = 2;
    while (whole(high) < 1 && high < 1e6) high *= 2;
    for (let turn = 0; turn < 40; turn++) {
      const middle = (low + high) / 2;
      if (whole(middle) < 1) low = middle;
      else high = middle;
    }
    for (let n = 0; n < PACE_STEPS; n++) pace[n + 1] = pace[n] + Math.min(most, steps[n] * high);
    pace[PACE_STEPS] = 1;
  }

  /** Ends a change at once: the new picture is simply there. */
  settle(): void {
    if (!this.changing) return;
    this.changing = false;
    this.along = 1;
    this.plain = this.target === null;
    // What was left is gone.
    this.fluid.forget();
    if (this.plain) {
      // Nothing is left of the figure: every blob is a drop of the orb's own colour again.
      this.tone.fill(0);
      this.mass.fill(0);
      this.wet.fill(0);
    }
  }

  /**
   * Moves every blob to where it belongs while a figure is shown or forming:
   * on its spot in the figure, on its way there, or on its way back to the ball.
   * Called after `place`, which has worked out the flowing orb.
   *
   * A blob on its spot is no longer a drop: it has given its mass to the solid
   * shape. On the way there it is a drop that melts into the shape as it lands,
   * and on the way back the shape lets it go again.
   */
  private pose(time: number): void {
    let along = 1;
    if (this.changing) {
      const progress = (time - this.changeStart) / this.changeSeconds;
      if (progress >= 1) {
        this.settle();
      } else {
        // Slow, fastest in the middle, slow: as far along as `measure` found for this moment.
        const step = (progress > 0 ? progress : 0) * PACE_STEPS;
        const n = Math.min(PACE_STEPS - 1, Math.floor(step));
        along = this.pace[n] + (this.pace[n + 1] - this.pace[n]) * (step - n);
        this.along = along;
      }
    }
    if (this.plain) {
      this.tone.fill(0);
      this.mass.fill(0);
      this.wet.fill(0);
      return;
    }
    this.fly(along);
  }

  /**
   * The picture `progress` (0..1) of the way through a change, or the picture shown.
   *
   * A blob stands for an area, its ink, all the way. In a shape the ink is spread wide in
   * the fluid and no drop is drawn. As the blob sets off, its ink is drawn together until it
   * is a drop of that area; the drop flies, and where it lands its ink spreads out again.
   * So a shape is as large while its blobs come and go as the blobs it is made of, and a
   * blob that arrives next to others is solid with them at once.
   *
   * Where the place is part of an exact shape, the ink of a blob that belongs to it is not
   * fluid of its own: it is in the shape, which is as high around the blob as the share of
   * its ink that is there (see `lay` and fluid.ts).
   */
  private fly(progress: number): void {
    const { count, x, y, radius, tone, mass, spread, start, carried } = this;
    const { fromRole, toRole, fromSpot, toSpot, fromTone, toTone, fromWet } = this;
    const { fromSolid, toSolid, leaving, wets, free, freeWide, swayX, swayY, swell } = this;
    const changing = this.changing;

    for (let i = 0; i < count; i++) {
      // The blob as a drop of the flowing orb: the area such a drop stands for.
      const flowing = (radius[i] / DROP_OF_INK) ** 2;
      // The blob in the new picture: where it is, the area it stands for, how much of a
      // drop on its own it is, the share of its ink in the fluid, and how far that spreads.
      const toPlace = toRole[i] === ROLE_PLACE;
      let bx = x[i],
        by = y[i],
        bInk = flowing,
        bLoose = 1,
        bWet = 0,
        bWide = 0;
      if (toPlace) {
        const px = toSpot[i * 5],
          py = toSpot[i * 5 + 1];
        bx = px + swayX(px, py);
        by = py + swayY(px);
        bInk = toSpot[i * 5 + 3] * swell(px, py);
        bLoose = 0;
        bWet = 1;
        bWide = toSpot[i * 5 + 4];
      } else if (toRole[i] === ROLE_REST) {
        bInk = 0;
      }
      if (!changing) {
        x[i] = bx;
        y[i] = by;
        if (toPlace || toRole[i] === ROLE_REST) radius[i] = 0;
        mass[i] = toPlace ? bInk : 0;
        spread[i] = toSpot[i * 5 + 4];
        tone[i] = toTone[i];
        this.wet[i] = 0;
        // An exact shape that is settled shows whole: only blobs without one are fluid.
        free[i] = toSolid[i] ? 0 : mass[i];
        freeWide[i] = spread[i];
        wets[i * 3] = wets[i * 3 + 1] = wets[i * 3 + 2] = 0;
        continue;
      }
      // The same for the old picture.
      const role = fromRole[i];
      let ax = x[i],
        ay = y[i],
        aInk = flowing,
        aLoose = 1,
        aWet = 0,
        aWide = 0;
      if (role === ROLE_PLACE) {
        const px = fromSpot[i * 5],
          py = fromSpot[i * 5 + 1];
        ax = px + swayX(px, py);
        ay = py + swayY(px);
        aInk = fromSpot[i * 5 + 3] * swell(px, py);
        aLoose = 0;
        aWet = 1;
        aWide = fromSpot[i * 5 + 4];
      } else if (role === ROLE_REST) {
        aInk = 0;
      } else if (role === ROLE_CAUGHT || role === ROLE_RIDING) {
        if (role === ROLE_CAUGHT) {
          ax = fromSpot[i * 5];
          ay = fromSpot[i * 5 + 1];
        }
        aLoose = fromSpot[i * 5 + 2];
        aInk = fromSpot[i * 5 + 3];
        aWide = fromSpot[i * 5 + 4];
        aWet = fromWet[i];
      }
      // Its own flight within the change: a soft start, a soft landing.
      const lands = start[i] * (1 - FLIGHT) + FLIGHT;
      const sets = role === ROLE_CAUGHT || role === ROLE_RIDING ? 0 : lands - FLIGHT;
      const local = Math.min(1, Math.max(0, (progress - sets) / (lands - sets)));
      const eased = local * local * (3 - 2 * local);
      const arc = Math.sin(Math.PI * eased);
      const bend = CURL * arc * (0.5 + this.chance[i]);
      const dx = bx - ax,
        dy = by - ay;
      let px = ax + dx * eased - dy * bend,
        py = ay + dy * eased + dx * bend;
      if (role === ROLE_CAUGHT) {
        // Caught in flight: it sets off at the speed it had and turns toward its new place
        // in one curve, without ever slowing to a stop.
        const swing = local * (1 - local) * (1 - local) * (lands - sets) * this.caughtScale;
        px += carried[i * 2] * swing;
        py += carried[i * 2 + 1] * swing;
      }
      x[i] = px;
      y[i] = py;

      // From one shape to another: a blob that hardly moves stays part of the fluid, so
      // that what does not change stays calm.
      const still =
        role === ROLE_PLACE && toPlace ? Math.max(0, 1 - Math.hypot(dx, dy) / STILL_REACH) : 0;
      // It comes loose as it sets off and settles as it lands. Its ink is in the fluid
      // wherever it has to do with a shape: all the way between two shapes, and between a
      // shape and the ball for all but the stretch next to the ball.
      const lift = smooth(0, LIFT, eased),
        land = smooth(1 - LAND, 1, eased);
      const loose = aLoose + (1 - still - aLoose) * lift;
      const nowLoose = loose + (bLoose - loose) * land;
      const nowWet =
        aWet + (bWet - aWet) * (bWet > aWet ? smooth(0.1, 0.6, eased) : smooth(0.4, 0.9, eased));
      const nowInk = aInk + (bInk - aInk) * eased;
      const wideFrom = aWide > 0 ? aWide : bWide,
        wideTo = bWide > 0 ? bWide : aWide;
      const nowWide = wideFrom + (wideTo - wideFrom) * eased;
      const drawn = Math.max(FINEST_LOOSE, LOOSE_SPREAD * Math.sqrt(nowInk));
      this.ink[i] = nowInk;
      this.loose[i] = nowLoose;
      this.wet[i] = nowWet;
      this.wide[i] = nowWide;
      const drop = DROP_OF_INK * Math.sqrt(nowInk) * nowLoose;
      radius[i] = drop < LARGEST ? drop : LARGEST;
      mass[i] = nowInk * nowWet;
      spread[i] = nowWide > 0 ? nowWide + (Math.min(nowWide, drawn) - nowWide) * nowLoose : drawn;
      // Exact shapes: as far as the blob is part of one, its ink is in the shape and it
      // adds no fluid of its own. Between two shapes it hands over: its ink is in the new
      // one before it is out of the old one, so that what stays the same stays whole.
      const over = smooth(LIFT, 1 - LAND, eased);
      const within = 1 - nowLoose;
      let solid = 0,
        old = 0,
        older = 0,
        next = 0;
      if (fromSolid[i] && role === ROLE_PLACE) {
        solid += within * (1 - over);
        old = leaving[i * 2] * within * (1 - smooth(0.5, 1, over));
      } else if (fromSolid[i] && role === ROLE_CAUGHT) {
        solid += within * (1 - over);
        old = leaving[i * 2] * (1 - lift);
        older = leaving[i * 2 + 1] * (1 - lift);
      }
      if (toPlace && toSolid[i]) {
        solid += within * over;
        next = toSpot[i * 5 + 3] * within * smooth(0, 0.5, over);
      }
      wets[i * 3] = old;
      wets[i * 3 + 1] = older;
      wets[i * 3 + 2] = next;
      free[i] = solid < 1 ? mass[i] * (1 - solid) : 0;
      // Fluid next to a place that the blobs alone shape spreads as that place does.
      const shaped = (role === ROLE_PLACE && !fromSolid[i]) || (toPlace && !toSolid[i]);
      freeWide[i] = shaped ? spread[i] : drawn;
      // The colour changes half-way. A blob that comes out of nothing has its new colour
      // from the start, and one that ends as nothing keeps its old one.
      tone[i] = aInk <= 0 ? toTone[i] : bInk <= 0 || eased < 0.5 ? fromTone[i] : toTone[i];
    }
  }

  /** Scattered first appearances near the middle, spreading to the rim. */
  private arrange(start: number): void {
    this.place(start, 1, 0);
    const { count, order, chance, x, y } = this;
    const raw = new Float32Array(count);
    for (let i = 0; i < count; i++)
      raw[i] = 0.6 * chance[i] + 0.4 * Math.min(1, Math.hypot(x[i], y[i]));
    const byTurn = Array.from({ length: count }, (_, i) => i).sort((a, b) => raw[a] - raw[b]);
    // Evenly spaced turns from the first blob (0) to the last (1), a little sparser at the start.
    for (let n = 0; n < count; n++) order[byTurn[n]] = Math.pow(n / (count - 1), 0.85);
    this.orderedFor = start;
  }

  /** Positions and wished-for sizes, before neighbours are taken into account. */
  private place(time: number, built: number, energy: number, tall = 1, taper = 0): void {
    const t = time;
    // A ball that grows taller grows thinner, and by a little more than would keep its
    // area: drawn out long it reads as squeezed from the sides.
    const wide = Math.pow(tall, -1.1);
    const bent = tall !== 1 || taper !== 0;
    // Speaking: each voice fires short outbursts at its own pace, in a new
    // direction and strength every time, and sometimes stays silent.
    let bursts = 0,
      loud = 0;
    if (energy > 0.001) {
      for (let v = 0; v < VOICE_PERIODS.length; v++) {
        const clock = t / VOICE_PERIODS[v] + v * 0.37;
        const turn = Math.floor(clock);
        if (hash(turn, v) < 0.24) continue;
        const along = (clock - turn) / (0.7 + 0.28 * hash(turn, v + 11));
        if (along >= 1) continue;
        // Quick out, slower back.
        const swing = smooth(0, 0.36, along) * (1 - smooth(0.36, 1, along));
        const power = energy * swing * (0.5 + 0.5 * hash(turn, v + 37));
        this.burstAngle[bursts] = hash(turn, v + 23) * TAU;
        this.burstPower[bursts] = power;
        this.burstWidth[bursts] = BURST_WIDTH + BURST_WIDER * hash(turn, v + 41);
        if (power > loud) loud = power;
        bursts++;
      }
    }
    // The ball turns slowly about an axis that itself sways.
    const yaw = 0.12 * t + 0.25 * Math.sin(0.19 * t);
    const pitch = 0.42 + 0.2 * Math.sin(0.083 * t + 0.6);
    const roll = 0.16 * Math.sin(0.061 * t + 2.1);
    const cy = Math.cos(yaw),
      sy = Math.sin(yaw);
    const cp = Math.cos(pitch),
      sp = Math.sin(pitch);
    const cr = Math.cos(roll),
      sr = Math.sin(roll);

    // The wave: its tilt, height, S-bend and travel all drift at their own pace.
    const tilt = -0.2 + 0.24 * Math.sin(0.057 * t + 1.3);
    const ct = Math.cos(tilt),
      st = Math.sin(tilt);
    const bend = 0.3 + 0.08 * Math.sin(0.131 * t);
    const wander = 0.12 * Math.sin(0.149 * t) + 0.06 * Math.sin(0.283 * t + 1);
    const slide = 0.42 * t;
    // The ball breathes, and swells a little with the voice.
    const breath =
      1 +
      0.016 * Math.sin(0.83 * t) +
      0.01 * Math.sin(0.37 * t + 1.7) +
      0.025 * loud +
      VOICE_SWELL * energy;
    // While the orb builds up, the wave rises with it.
    const rise = 0.2 + 0.8 * smooth(0.3, 1, built);
    const grow = 1 - BUILD_GROW;

    const { home, x, y, radius, size, order, spacing, spray, burstAngle, burstPower, burstWidth } =
      this;
    for (let i = 0; i < this.count; i++) {
      let px = home[i * 3],
        py = home[i * 3 + 1],
        pz = home[i * 3 + 2];
      // Turn: yaw about the vertical, then pitch toward the viewer, then roll.
      let a = px * cy + pz * sy,
        b = -px * sy + pz * cy;
      px = a;
      pz = b;
      a = py * cp - pz * sp;
      b = py * sp + pz * cp;
      py = a;
      pz = b;
      a = px * cr - py * sr;
      b = px * sr + py * cr;
      px = a;
      py = b;

      // Current: broad slow eddies that carry the blobs sideways, so they flow
      // like water instead of turning as one rigid shell.
      px +=
        0.15 * Math.sin(1.5 * py + 0.9 * pz + 0.37 * t) +
        0.05 * Math.sin(2.9 * pz - 1.9 * px - 0.29 * t + 1.9);
      py +=
        0.15 * Math.sin(1.4 * px - 1.1 * pz + 0.31 * t + 4.2) +
        0.05 * Math.sin(2.7 * px + 2.1 * py + 0.23 * t + 0.7);
      pz += 0.13 * Math.sin(1.6 * px + 1.2 * py - 0.34 * t + 2.4);
      const length = Math.hypot(px, py, pz) || 1;
      px /= length;
      py /= length;
      pz /= length;
      if (pz <= 0.02) {
        x[i] = px;
        y[i] = -py;
        radius[i] = 0;
        continue;
      }

      // The wave in the viewer's frame: one S-shaped ribbon through the middle
      // that travels along its own length, with a fainter echo on either side.
      const along = px * ct + py * st,
        across = py * ct - px * st;
      const off = across - wander - bend * Math.sin(2.5 * along - slide + 0.8 * pz);
      const crest =
        Math.min(1, 1.25 * Math.exp(-((off / WAVE_WIDTH) ** 2))) +
        ECHO * Math.exp(-(((Math.abs(off) - ECHO_AT) / ECHO_WIDTH) ** 2));
      // Small ripples that run across everything, like light on water.
      const ripple =
        1 +
        0.2 * Math.sin(6.1 * along + 4.3 * across - 1.3 * t + 2.2 * pz) +
        0.1 * Math.sin(9.2 * across - 3.1 * along + 0.9 * t) +
        0.22 * energy * Math.sin(7.3 * across + 2.1 * along - 3.4 * t);

      // Seen from the front a sphere crowds its blobs at the rim; spread them out part of the way.
      const spread = 1 - SPREAD + SPREAD / Math.sqrt(1 + pz);
      // The outline is not a hard circle: it bulges under the wave and wobbles like a drop of water.
      const angle = Math.atan2(py, px),
        rim = 1 - pz;
      const wobble =
        0.055 * Math.sin(2 * angle + 0.41 * t) +
        0.04 * Math.sin(3 * angle - 0.57 * t + 1.1) +
        0.018 * Math.sin(5 * angle + 0.73 * t + 4);
      // Outbursts: how strongly this blob is caught by the lobes that are out right now.
      let burst = 0;
      for (let n = 0; n < bursts; n++) {
        let away = angle - burstAngle[n];
        away -= TAU * Math.round(away / TAU);
        burst += burstPower[n] * Math.exp(-Math.abs(away) / burstWidth[n]);
      }
      if (burst > 1.1) burst = 1.1;
      const outer = 1 - pz * pz; // 0 in the middle of the picture, 1 at the rim
      let lift =
        breath *
        (1 +
          0.035 * rise * (crest - 0.3) +
          wobble * rim * (1 + 0.3 * energy) +
          // Mostly together, so the lobe keeps its point; a little apart, so it stays a spray.
          BURST_PUSH * burst * outer * (0.55 + 0.45 * spray[i]));
      // Nothing flies further than FURTHEST: ease into that limit instead of hitting it.
      if (lift > EASES_FROM)
        lift =
          EASES_FROM +
          (FURTHEST - EASES_FROM) * Math.tanh((lift - EASES_FROM) / (FURTHEST - EASES_FROM));
      x[i] = px * spread * lift;
      y[i] = -py * spread * lift;
      if (bent) {
        // Thinner toward one end, fuller toward the other, and never turned inside out.
        x[i] *= wide * Math.min(1.5, Math.max(0.3, 1 - taper * y[i]));
        y[i] *= tall;
      }

      // Blobs get smaller toward the rim and come out of nothing right at it.
      const emerge = smooth(0.02, 0.16, pz);
      const facing = (0.5 + 0.5 * smooth(0, 0.75, pz)) * emerge;
      let wish =
        spacing * (REST * ripple + SWELL * rise * crest * (1 + 0.12 * loud)) * size[i] * facing;
      if (burst > 0) {
        // Blobs thrown out by an outburst are drops one can see, also those from the very rim
        // (which are next to nothing while they rest), and the further out a drop is thrown the
        // smaller it is: the lobe ends in a point, a spike and not a bulge.
        const thrown = Math.min(1, burst * outer);
        const seen = Math.max(emerge, Math.min(1, 2.5 * thrown));
        const drop = spacing * (0.36 - 0.2 * thrown) * size[i] * seen;
        wish += (drop - wish) * Math.min(1, 1.6 * thrown);
      }
      if (built < 1) {
        // Ease out with a small overshoot: each blob pops in softly.
        const k = Math.min(1, Math.max(0, (built - order[i] * grow) / BUILD_GROW));
        const m = k - 1;
        wish *= k <= 0 ? 0 : 1 + 2.2 * m * m * m + 1.2 * m * m;
      }
      radius[i] = wish < LARGEST ? wish : LARGEST;
    }
  }

  /**
   * Shrinks blobs where needed so that every pair of drops on their own keeps at least
   * `ORB_GAP` between them.
   */
  private separate(): void {
    const { x, y, radius, wet, cellStart, cellFill, cellItems, cellOf, shrink, count } = this;
    // Sort the shown blobs into grid cells: count per cell, then first slot per cell, then fill.
    cellStart.fill(0);
    for (let i = 0; i < count; i++) {
      if (radius[i] <= 0) {
        cellOf[i] = -1;
        continue;
      }
      const column = Math.min(GRID - 1, Math.max(0, Math.floor((x[i] - GRID_FROM) / GRID_CELL)));
      const row = Math.min(GRID - 1, Math.max(0, Math.floor((y[i] - GRID_FROM) / GRID_CELL)));
      cellOf[i] = row * GRID + column;
      cellStart[cellOf[i] + 1]++;
    }
    for (let cell = 0; cell < GRID * GRID; cell++) {
      cellStart[cell + 1] += cellStart[cell];
      cellFill[cell] = cellStart[cell];
    }
    for (let i = 0; i < count; i++) if (cellOf[i] >= 0) cellItems[cellFill[cellOf[i]]++] = i;

    shrink.fill(1);
    for (let i = 0; i < count; i++) {
      const cell = cellOf[i];
      if (cell < 0) continue;
      const column = cell % GRID,
        row = (cell - column) / GRID;
      for (let nearRow = Math.max(0, row - 1); nearRow <= Math.min(GRID - 1, row + 1); nearRow++)
        for (
          let nearColumn = Math.max(0, column - 1);
          nearColumn <= Math.min(GRID - 1, column + 1);
          nearColumn++
        ) {
          const near = nearRow * GRID + nearColumn;
          for (let slot = cellStart[near]; slot < cellStart[near + 1]; slot++) {
            const j = cellItems[slot];
            if (j <= i) continue;
            const reach = radius[i] + radius[j];
            const room = Math.hypot(x[i] - x[j], y[i] - y[j]) - ORB_GAP;
            if (room >= reach) continue;
            // A drop whose ink is in the fluid may flow into its neighbours: the more of
            // it is, the less the two have to keep clear of each other.
            const fluid = wet[i] > wet[j] ? wet[i] : wet[j];
            if (fluid >= 1) continue;
            const clear = room > 0 ? room / reach : 0;
            const factor = clear + (1 - clear) * fluid;
            if (factor < shrink[i]) shrink[i] = factor;
            if (factor < shrink[j]) shrink[j] = factor;
          }
        }
    }
    // Every pair is judged on the sizes the blobs asked for, and each blob takes
    // the smallest factor it was given. A pair therefore ends up no larger than
    // its own factor allows, which is exactly the room it has: the gap holds.
    for (let i = 0; i < count; i++) radius[i] *= shrink[i];
  }

  /**
   * Fills the fluid with the picture at the last moment worked out: the loose fluid of every
   * blob, and the ink each blob has in the exact shapes. A figure sways as one body, which is
   * done to its outline as a whole when it is drawn (`Fluid.sway`); so everything is laid
   * where it is before that sway.
   */
  private lay(): void {
    const { fluid, x, y, tone, free, freeWide, wets, changing } = this;
    const { leavingWide, leavingTone, toSpot, toTone } = this;
    fluid.clear();
    for (let i = 0; i < this.count; i++) {
      const within = changing && (wets[i * 3] > 0 || wets[i * 3 + 1] > 0 || wets[i * 3 + 2] > 0);
      if (!(free[i] > 0) && !within) continue;
      const px = x[i] - this.swayX(x[i], y[i]),
        py = y[i] - this.swayY(x[i]);
      if (free[i] > 0) fluid.add(tone[i], px, py, free[i], freeWide[i]);
      if (!within) continue;
      fluid.wet(0, leavingTone[i * 2], px, py, wets[i * 3], leavingWide[i * 2]);
      fluid.wet(0, leavingTone[i * 2 + 1], px, py, wets[i * 3 + 1], leavingWide[i * 2 + 1]);
      fluid.wet(1, toTone[i], px, py, wets[i * 3 + 2], toSpot[i * 5 + 4]);
    }
  }

  /**
   * Draws the orb for the moment `time` (seconds). `centreX`, `centreY` and
   * `bodyRadius` are in the canvas's own units; the caller clears the canvas.
   * `build`, `energy`, `tall` and `taper` are as for `update`.
   */
  draw(
    ctx: OrbCanvas,
    centreX: number,
    centreY: number,
    bodyRadius: number,
    time: number,
    build = Number.POSITIVE_INFINITY,
    energy = 0,
    tall = 1,
    taper = 0,
  ): void {
    this.update(time, build, energy, tall, taper);
    const { x, y, radius, tone, lobes, corners, fluid } = this;
    if (!this.plain) {
      this.lay();
      fluid.blend(this.changing, this.swellEdge, SWELL_EDGE * (0.05 + 0.09 * this.lastEnergy));
      fluid.sway(this.sway);
    }
    // The orb is one flat colour, like the logo. A figure may use two more.
    const passes = this.plain ? 1 : TONES;
    for (let n = 0; n < passes; n++) {
      const pass = this.plain ? 0 : DRAW_ORDER[n];
      ctx.fillStyle = pass === 1 ? this.accent : this.color;
      ctx.globalAlpha = pass === 2 ? PALE : 1;
      // One path for everything of a colour, the solid shapes and the drops: a single flat fill.
      ctx.beginPath();
      if (!this.plain) fluid.trace(pass, ctx, centreX, centreY, bodyRadius);
      for (let i = 0; i < this.count; i++) {
        if (tone[i] !== pass) continue;
        const r = radius[i] * bodyRadius;
        if (r < 0.3) continue;
        const blobX = centreX + x[i] * bodyRadius,
          blobY = centreY + y[i] * bodyRadius;
        if (r < 1.1) {
          // Too small for any outline to show.
          ctx.moveTo(blobX + r, blobY);
          ctx.arc(blobX, blobY, r, 0, TAU);
          continue;
        }
        if (r < 3.2) {
          // Small enough that a slowly turning oval is all the eye can make out; one call instead of a curve per corner.
          const turned = (lobes[i * 6 + 2] + lobes[i * 6 + 4] * time) / 2;
          ctx.moveTo(blobX + r * Math.cos(turned), blobY + r * Math.sin(turned));
          ctx.ellipse(blobX, blobY, r, r * (1 - 1.7 * lobes[i * 6]), turned, 0, TAU);
          continue;
        }
        // A soft uneven outline: the corners sit at varying distances from the
        // centre, none further than r, and a smooth curve is drawn inside them.
        const two = lobes[i * 6],
          three = lobes[i * 6 + 1];
        const twoAt = lobes[i * 6 + 2] + lobes[i * 6 + 4] * time,
          threeAt = lobes[i * 6 + 3] + lobes[i * 6 + 5] * time;
        const c2 = Math.cos(twoAt),
          s2 = Math.sin(twoAt),
          c3 = Math.cos(threeAt),
          s3 = Math.sin(threeAt);
        const fit = r / (1 + two + three);
        for (let k = 0; k < CORNERS; k++) {
          const c = CORNER_COS[k],
            s = CORNER_SIN[k];
          // cos(2a - p) and cos(3a - q), from the corner's own cos and sin.
          const cos2 = (2 * c * c - 1) * c2 + 2 * s * c * s2;
          const cos3 = (4 * c * c * c - 3 * c) * c3 + (3 * s - 4 * s * s * s) * s3;
          const reach = fit * (1 + two * cos2 + three * cos3);
          corners[k * 2] = blobX + c * reach;
          corners[k * 2 + 1] = blobY + s * reach;
        }
        // From the middle of one side to the middle of the next, bending toward the corner between them.
        let fromX = corners[CORNERS * 2 - 2],
          fromY = corners[CORNERS * 2 - 1];
        ctx.moveTo((fromX + corners[0]) / 2, (fromY + corners[1]) / 2);
        for (let k = 0; k < CORNERS; k++) {
          const next = ((k + 1) % CORNERS) * 2;
          fromX = corners[k * 2];
          fromY = corners[k * 2 + 1];
          ctx.quadraticCurveTo(
            fromX,
            fromY,
            (fromX + corners[next]) / 2,
            (fromY + corners[next + 1]) / 2,
          );
        }
        ctx.closePath();
      }
      ctx.fill();
    }
    ctx.globalAlpha = 1;
  }
}

/**
 * Pairs blobs with dots so that both lists are cut in the same way: sorted
 * along one direction and halved, then each half along the other direction,
 * and so on. Blobs on the left end up with dots on the left, those at the top
 * with dots at the top, and flights rarely cross.
 */
function pair(
  blobs: number[],
  dots: number[],
  blobX: Float32Array,
  blobY: Float32Array,
  dotX: Float32Array,
  dotY: Float32Array,
  dotFor: Int32Array,
  direction: 0 | 1,
): void {
  if (blobs.length <= 1) {
    if (blobs.length) dotFor[blobs[0]] = dots[0];
    return;
  }
  const [blobMain, blobOther] = direction ? [blobY, blobX] : [blobX, blobY];
  const [dotMain, dotOther] = direction ? [dotY, dotX] : [dotX, dotY];
  blobs.sort((a, b) => blobMain[a] - blobMain[b] || blobOther[a] - blobOther[b] || a - b);
  dots.sort((a, b) => dotMain[a] - dotMain[b] || dotOther[a] - dotOther[b] || a - b);
  const half = blobs.length >> 1;
  const next = direction ? 0 : 1;
  pair(blobs.slice(0, half), dots.slice(0, half), blobX, blobY, dotX, dotY, dotFor, next);
  pair(blobs.slice(half), dots.slice(half), blobX, blobY, dotX, dotY, dotFor, next);
}
