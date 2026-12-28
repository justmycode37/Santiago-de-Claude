// Only display fields from the scheduled legs. In particular, no walk paths, door addresses or vehicle positions.
import type { Leg, StopCall } from './kante-api.ts';
import { rulesNow } from './rules.ts';
import { linkTrip, viasOf, type LinkTrip, type SharedJourney } from './shared-journey.ts';

interface Stop {
  name: string;
  platform: string;
  pos: [number, number] | null;
}
interface Service {
  from: Stop;
  to: Stop;
  dep: number;
  arr: number;
  line: string;
  towards: string;
  stay: boolean;
}
export interface Snapshot {
  trip: LinkTrip;
  schedule: {
    from: string;
    to: string;
    via: string[];
    rides: Service[];
    walks: { after: number; seconds: number; metres: number }[];
    dep: number;
    arr: number;
  };
}

function stop(c: StopCall): Stop {
  const q = c.quay,
    p = q?.pos;
  return {
    name: q?.stationName || '',
    platform: c.plannedLabel ?? q?.label ?? '',
    pos: p && c.plannedLabel == null ? [Math.round(p.latE7 / 100), Math.round(p.lonE7 / 100)] : null,
  };
}

export function snapshotLink(
  s: SharedJourney,
  legs: readonly Leg[],
  omitStart = false,
  omitEnd = false,
): string | null {
  const rides: Service[] = [],
    walks: Snapshot['schedule']['walks'] = [];
  const first = legs.findIndex((l) => l.kind.case === 'ride'),
    last = legs.findLastIndex((l) => l.kind.case === 'ride');
  let before = 0,
    after = 0;
  for (const [i, { kind }] of legs.entries()) {
    if (kind.case === 'ride') {
      const r = kind.value,
        a = r.from,
        b = r.to;
      if (!a || !b || a.aimedDep == null || b.aimedArr == null) return null;
      rides.push({
        from: stop(a),
        to: stop(b),
        dep: a.aimedDep,
        arr: b.aimedArr,
        line: r.line?.name || r.line?.category || '',
        towards: r.headsign,
        stay: r.stayOnBoard,
      });
    } else if (kind.case === 'walk') {
      if (first >= 0 && ((i < first && omitStart) || (i > last && omitEnd))) continue;
      const w = kind.value;
      walks.push({ after: rides.length, seconds: w.durationS, metres: w.distanceM });
      if (i < first) before += w.durationS + (w.slackS ?? 0);
      if (i > last) after += w.durationS;
    }
  }
  const dep = rides.length ? rides[0].dep - before : s.at;
  const schedule = {
    from: s.from.title,
    to: s.to.title,
    via: viasOf(s.via).map((v) => v.title),
    rides,
    walks,
    dep,
    arr: (rides.at(-1)?.arr ?? dep) + after,
  };
  return rulesNow()?.<string | null>('share', { pack: { trip: linkTrip(s), schedule } }) ?? null;
}

/** Only an explicitly configured host can receive itineraries in the request path. */
export function snapshotUrl(page: string, token: string, preview?: string) {
  if (preview && token.startsWith('j1.')) {
    try {
      const url = new URL(preview);
      if (url.protocol === 'https:' && !url.username && !url.password) return new URL('/j/' + token, url).href;
    } catch {
      /* Keep the locally readable fragment. */
    }
  }
  return Object.assign(new URL(page), { search: '', hash: token }).href;
}
