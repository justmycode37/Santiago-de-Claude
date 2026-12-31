// A station by itself, drawn by the map's engine (docs/map-engine.md, "One station by itself"). The engine decides what is shown and draws it;
// here it is told the way, the trains and where one is, and what it shows comes back to the buttons of station-view.ts.
import { MapEngine } from './map-engine/map-engine.ts';
import { loadRules } from './rules.ts';
import {
  StationRoute,
  type StationRouteEndpoint,
  type StationRoutePrefs,
  type StationRouteResult,
} from './station-route.ts';
import type { Station3DUser } from './station3d.ts';
import { currentTheme, onThemeChange } from './theme.ts';
import type { TrainCoach } from './train-formation.ts';
import { layoutAtStop, layoutTrain, usualTrains, type StopPose, type TrainLayout } from './train-layout.ts';

type End = StationRouteEndpoint | null | undefined;
type Role = 'board' | 'alight';
/** What the engine shows (`station.state`). */
interface State {
  ready: boolean;
  failed: string | null;
  way: number | null;
  step: number | null;
  floor: number | null;
  playing: boolean;
  eye: boolean;
  following: boolean;
  hasBuildings: boolean;
  lift: { arrow: string; now: string; to: string } | null;
  you: {
    visible: boolean;
    away: number | null;
    onWay: boolean;
    step: number | null;
  };
}
export interface SceneChange {
  route: StationRouteResult | null;
  /** −1: all of the way. */
  step: number;
  focusLevel: number | null;
  playing: boolean;
  pov: boolean;
}
export interface SceneUser {
  visible: boolean;
  /** Metres to the station, when one is not in it. */
  far?: number;
  xy?: XY;
  level?: number | null;
  levelProb?: number | null;
  levelProbs?: Record<string, number> | null;
  acc?: number;
  onWay?: boolean;
  follow: boolean;
}
export interface SceneTrain {
  role: Role;
  kind: 'train' | 'tram' | 'bus';
  ref: string;
  coaches: TrainCoach[] | null;
  sectors: string[];
  target: number[];
  sector?: string | null;
  around?: XY | null;
  maxLen?: number;
  nearest?: boolean;
  door?: { xy: XY; inside: XY } | null;
  pose?: StopPose | null;
  heading?: number | null;
  title?: string;
}
export interface SceneOptions {
  mount: HTMLElement;
  key: string;
  /** The traveller's platform. */
  platform?: string;
  journeyRoute?: StationRouteResult | null;
  from?: End;
  to?: End;
  prefs?: StationRoutePrefs | null;
  onChange: (state: SceneChange) => void;
  onUser: (state: SceneUser) => void;
}

export class StationScene {
  readonly model: StationModel;
  readonly levels: StationSolid['levels'];
  private readonly solid: StationSolid;
  private readonly how: SceneOptions;
  private readonly engine: MapEngine;
  private readonly lift = Object.assign(document.createElement('div'), {
    className: 'stv-lift',
    hidden: true,
  });
  private readonly ends: (() => void)[] = [];
  /** The way that is shown, and those the engine is still making. */
  route: StationRouteResult | null = null;
  private readonly ways = new Map<number, StationRouteResult | null>();
  private n = 0;
  private said = '';
  private state: State | undefined;
  private all = false;
  buildings = false;
  private readonly trains = new Map<Role, { it: SceneTrain; layout: TrainLayout }>();
  private fix: Station3DUser | null = null;
  user: SceneUser = { visible: false, follow: false };

  constructor(how: SceneOptions) {
    const model = window.STATION3D?.[how.key],
      solid = window.STATION3D_SOLID?.[how.key];
    if (!model || !solid) throw new Error('No 3D model for ' + how.key);
    [this.how, this.model, this.solid] = [how, model, solid];
    this.levels = solid.levels.slice().sort((a, b) => a.id - b.id);
    const style = () => (currentTheme() === 'dark' ? 'dark' : 'light');
    const engine = (this.engine = new MapEngine(how.mount, {
      ...MapEngine.files(),
      style: style(),
      view: [0, 0, 15, 0, 0],
      input: true,
    }));
    how.mount.append(this.lift);
    this.ends.push(
      onThemeChange(() => engine.setStyle(style())),
      engine.hear('drawn', () => this.look()),
    );
    engine.update('station', JSON.stringify({ open: { key: how.key } }));
  }
  /** Once the station is there. */
  opens(): Promise<this> {
    const { from, to, prefs, journeyRoute } = this.how;
    this.plan(from, to, prefs, journeyRoute);
    return new Promise((done, fail) => {
      const ends = [
        this.engine.hear('drawn', () => {
          if (this.state?.failed) fail(new Error(this.state.failed));
          else if (this.state?.ready) done(this);
          else return;
          ends.forEach((end) => end());
        }),
        this.engine.hear('failed', () => {
          ends.forEach((end) => end());
          fail(new Error('The program for 3D did not start'));
        }),
      ];
    });
  }

  private tell(channel: string, what: object): void {
    this.engine.update('station.' + channel, JSON.stringify(what));
  }
  private do(what: string | object): void {
    this.tell('do', { do: { n: ++this.n, what } });
  }
  /** What the engine shows now, for the buttons. */
  private look(): void {
    const said = this.engine.hit('station.state', 0, 0);
    if (!said || said === this.said) return;
    this.said = said;
    const state = (this.state = JSON.parse(said) as State),
      { lift } = state;
    this.lift.hidden = !lift;
    if (lift)
      this.lift.replaceChildren(
        ...Object.entries(lift).map(([className, textContent]) =>
          Object.assign(document.createElement('span'), {
            className: 'stv-lift-' + className,
            textContent,
          }),
        ),
      );
    const way = state.way ?? 0;
    if (this.ways.has(way)) {
      this.route = this.ways.get(way)!;
      for (const n of this.ways.keys()) if (n < way) this.ways.delete(n);
      this.change();
    }
    this.sayUser();
  }
  private change(): void {
    const { step = null, floor = null, playing = false, eye = false } = this.isThere ? (this.state ?? {}) : {};
    this.how.onChange({
      route: this.route,
      step: step ?? -1,
      focusLevel: floor,
      playing,
      pov: eye,
    });
  }
  /** What the engine says is of the way that is shown here. */
  private get isThere(): boolean {
    return !!this.state && this.ways.get(this.state.way ?? 0) === this.route;
  }

  // ---- The way
  /** Another way, seen whole. */
  plan(from: End, to: End, prefs?: StationRoutePrefs | null, journey?: StationRouteResult | null) {
    this.route = this.find(from, to, prefs, journey);
    this.send(this.route, false);
    this.line(from, to, prefs);
    this.change();
    return this.route;
  }
  /** Another one in place of this: one goes on looking at the same spot. */
  reaim(from: End, to: End, prefs?: StationRoutePrefs | null): void {
    this.send(this.find(from, to, prefs), true);
    this.line(from, to, prefs);
  }
  private find(from: End, to: End, prefs?: StationRoutePrefs | null, journey?: StationRouteResult | null) {
    if (this.model.layoutNote) return journey ?? null;
    return from && to ? StationRoute.route(this.model, from, to, prefs || {}) : null;
  }
  private send(route: StationRouteResult | null, stays: boolean): void {
    this.ways.set(++this.n, route);
    this.tell('way', {
      way: { n: this.n, stays, platform: this.how.platform, route },
    });
    this.sendTrains(route);
  }
  /** The line on the floors comes a moment later: it takes the place of the other, wherever one is on it. */
  private line(from: End, to: End, prefs?: StationRoutePrefs | null): void {
    const of = this.n,
      route = this.ways.get(of);
    if (!route || route.same || route.laid || this.model.layoutNote) return;
    void StationRoute.shape(this.model, this.solid, from, to, prefs || {}).then((there) => {
      if (there && Math.max(...this.ways.keys()) === of) this.send(this.find(from, to, prefs), true);
    });
  }

  // ---- What the traveller does
  readonly whole = () => this.do('whole');
  readonly next = () => this.do('next');
  readonly prev = () => this.do('previous');
  readonly play = () => this.do('play');
  readonly pause = () => this.do('pause');
  readonly locate = () => this.do('locate');
  readonly step = (step: number) => this.do({ step });
  readonly floor = (floor: number) => this.do({ floor });
  /** In the station, at the height of one's eyes. */
  readonly pov = (eye: boolean) => this.do({ eye });
  readonly follow = (follow: boolean) => this.do({ follow });

  get focused(): boolean {
    return !this.all && !!this.route && !this.route.same;
  }
  get hasBuildings(): boolean {
    return !!this.state?.hasBuildings;
  }
  /** All of the station, not only what lies round the way. */
  showAll(on: boolean): void {
    this.all = on;
    this.tell('how', { how: { all: on, buildings: this.buildings } });
  }
  showBuildings(on: boolean): void {
    this.buildings = on;
    this.tell('how', { how: { all: this.all, buildings: on } });
  }
  /** What lies over the picture, px. */
  setInsets({ top, bottom }: { top: number; bottom: number }): void {
    this.engine.go({ room: { left: 0, top, right: 0, bottom } });
  }

  // ---- Trains, trams and buses
  setTrain(it: SceneTrain): TrainLayout | null {
    const { model } = this,
      { coaches, sectors, around, maxLen } = it,
      layout =
        it.kind === 'train'
          ? layoutTrain(model, it.ref, { ...{ coaches, sectors, around, maxLen }, approx: true })
          : it.pose
            ? layoutAtStop(model, it.kind, it.pose)
            : null;
    if (layout?.cars.length) this.trains.set(it.role, { it, layout });
    else this.trains.delete(it.role);
    this.sendTrains(this.shown);
    return layout;
  }
  clearTrain(role: Role): void {
    this.trains.delete(role);
    this.sendTrains(this.shown);
  }
  /** The way asked for last. */
  private get shown(): StationRouteResult | null {
    return [...this.ways.values()].at(-1) ?? null;
  }
  private sendTrains(route: StationRouteResult | null): void {
    const own = [...this.trains.values()],
      end = (role: Role, stop: StationRouteResult['toStop'], at?: XYL) =>
        stop && at
          ? [
              {
                role,
                mode: stop.mode,
                ref: stop.ref ?? '',
                at: [at[0], at[1]] as XY,
              },
            ]
          : [],
      ends =
        route && !route.same
          ? [...end('board', route.toStop, route.points.at(-1)), ...end('alight', route.fromStop, route.points[0])]
          : [],
      usual = usualTrains(
        this.model,
        ends,
        own.filter((t) => t.layout.kind === 'train').map((t) => t.it.ref),
      );
    this.tell('trains', {
      trains: [
        ...own.map(({ it, layout }) => ({
          ...{
            role: it.role,
            layout,
            targets: it.target,
            sector: it.sector,
            door: it.door,
            nearest: !!it.nearest,
          },
          ...{
            title: it.title ?? '',
            heading: it.heading,
            sectors: it.sectors,
          },
        })),
        ...usual.map((layout) => ({ role: layout.role, layout, usual: true })),
      ],
    });
  }

  // ---- Where one is
  setUser(u: Station3DUser | null | undefined): void {
    this.fix = u && (u.xy || u.ll) ? u : null;
    const { ll: at, xy, level, levelSure: sure = false, accuracy, heading } = this.fix ?? {};
    // (the same place again is news, too: two of them make another step)
    this.tell('you', {
      you: this.fix && { n: ++this.n, at, xy, level, sure, accuracy, heading },
    });
    this.sayUser();
  }
  private sayUser(): void {
    const { fix, state } = this,
      follow = !!state?.following,
      was = JSON.stringify(this.user);
    if (!fix || !state || !(state.you.visible || state.you.away != null)) this.user = { visible: false, follow };
    else if (state.you.away != null) this.user = { visible: false, far: state.you.away, follow };
    else
      this.user = {
        ...{
          visible: true,
          xy: fix.xy ?? StationRoute.toLocal(this.model, fix.ll!),
          level: fix.level ?? null,
        },
        ...{
          levelProb: fix.levelProb ?? null,
          levelProbs: fix.levelProbs ?? null,
          acc: fix.accuracy ?? 25,
        },
        ...{ onWay: state.you.onWay, follow },
      };
    if (JSON.stringify(this.user) !== was) this.how.onUser(this.user);
  }

  dispose(): void {
    this.ends.forEach((end) => end());
    this.engine.remove();
    this.lift.remove();
  }
}

export async function openScene(how: SceneOptions): Promise<StationScene> {
  await loadRules();
  const scene = new StationScene(how);
  try {
    return await scene.opens();
  } catch (e) {
    scene.dispose();
    throw e;
  }
}
