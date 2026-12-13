// What an add-on is (docs/extensions.md). Each add-on is a folder of src/extensions/:
//
//   manifest.ts   its manifest (ExtensionManifest): small, in the page's main script, so the Add-ons page can list it
//                 and the host can check what it needs without downloading it
//   index.ts      its code: `export function activate(ctx)`. A file of its own in the build (chunks/), downloaded with
//                 "Get" in Add-ons and loaded at start-up while it is installed and on; nothing of the core imports it
//
// activate() wires the add-on into the app through `ctx`: it puts items into the extension points (ctx.contribute,
// slots.ts) and registers whatever it starts with ctx.onDispose. Switching the add-on off undoes all of it, in reverse
// order, without a reload, and aborts ctx.signal for work still under way.
import type { KANTE } from '../engine.ts';
import type { SlotMap, SlotName } from './slots.ts';
import type { AddressLayers, Layer, LayerKind } from '../layers.ts';

/** An optional part of the Kante engine (its GetMeta `features`) and what the add-on does with it. */
export interface KanteUse {
  feature: string;
  /** "what is due at the stop", for the Add-ons page */
  for: string;
}
export interface ExtensionManifest {
  /** Lower-case, with dashes: 'station-3d'. Also the key it is saved under, so it never changes. */
  id: string;
  name: string;
  /** One line for the Add-ons list. */
  summary: string;
  /** A few sentences: what it adds and where. */
  description: string;
  version: string;
  /** Its icon in the Add-ons list: SVG path data on a 24 × 24 grid, stroked, on a tile of `color` (a CSS colour). */
  icon: { path: string; color: string; ink?: string };
  /** What it needs of the device; a device without it cannot install it (the Add-ons page says why). */
  requires?: { webgl?: boolean; camera?: boolean; secureContext?: boolean };
  /** The Kante engine (src/engine.ts): `needs` are features it cannot work without (it waits for the engine's
   *  GetMeta, and does not start on an engine without them); `uses` are features it is better with (shown on its
   *  card, with whether this engine has them). */
  kante?: { needs?: KanteUse[]; uses?: KanteUse[] };
  /** Files besides its code, next to index.html: `scripts` (generated data that puts itself on window) are run before
   *  activate(), once per page; `styles` are linked while it is on. "Get" downloads them with the code. */
  assets?: { scripts?: string[]; styles?: string[] };
  /** Page addresses it answers (a hash prefix: '#event/'): while it is not on, the Add-ons page offers it instead. */
  links?: string[];
  /** Its code: `() => load(import.meta.url, () => import('./index.ts'))` (src/lazy.ts), always in that shape. */
  load: () => Promise<ExtensionModule>;
}
export interface ExtensionModule {
  activate: (ctx: ExtensionContext) => void | Promise<void>;
}
/** What `activate()` gets. Everything registered through it is undone when the add-on is switched off. */
export interface ExtensionContext {
  readonly manifest: ExtensionManifest;
  /** Aborted when the add-on is switched off (also while activate() is still running): drop late answers. */
  readonly signal: AbortSignal;
  /** The page's one client of the Kante engine: the same engine, the same up/down state as the rest of the app. */
  readonly kante: typeof KANTE;
  /** Puts an item into an extension point (slots.ts) while the add-on is on. */
  contribute<K extends SlotName>(slot: K, item: SlotMap[K]): void;
  /** `fn` runs when the add-on is switched off (last registered, first run). */
  onDispose(fn: () => void): void;
  /** A layer over the map that it opens (its page, its view): Back closes it like any other (src/layers.ts,
   *  docs/back.md). Closed, and no longer one, when the add-on is switched off. */
  layer(kind: string, spec: LayerKind): Layer;
  /** The layers a page address asks of it ('#event/…'), bottom first: a link, an address typed in, and the address
   *  the page was opened with. `rank` orders them among the app's (a journey 0, Settings 20). */
  readAddress(rank: number, read: (url: URL) => AddressLayers): void;
  /** addEventListener, removed again when the add-on is switched off. */
  listen<T extends EventTarget>(target: T, type: string, fn: (e: Event) => void, options?: AddEventListenerOptions): void;
  /** This add-on's own keys in localStorage ("ext:<id>:<key>"); kept when it is switched off or removed. */
  readonly storage: { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): void };
  /** Whether another add-on (its id) is on and running now. */
  isOn(id: string): boolean;
}
