// The external reference format is confined to comparison tools and fixture tests.
import { sectorList } from '../apps/web/src/train-formation.ts';
import type { TrainCoach } from '../apps/web/src/train-formation.ts';
export interface TripFormationStop {
  station?: { id?: string | null } | null;
  coaches?: {
    position?: number;
    sector?: string | null;
    number?: string | number | null;
    type?: string;
    classes?: number[];
    offers?: string[];
    closed?: boolean;
  }[];
  destinations?: { id?: string | null; name?: string | null; fromPosition?: number; toPosition?: number }[];
}

export function parseTripFormation(
  stops: TripFormationStop[] | null | undefined,
  uic: string | number,
  toUic?: string | number | null,
): TrainCoach[] | null {
  const here = stops?.find((s) => String(s.station?.id) === String(uic));
  if (!here?.coaches?.length) return null;
  const goals = here.destinations ?? [];
  const id = (n: string | number | null | undefined, p: number | undefined, at: string | number) =>
    n != null && n !== '' ? `no:${n}` : `pos:${p ?? ''}@${at}`;
  const there = toUic == null ? null : stops?.find((s) => String(s.station?.id) === String(toUic))?.coaches;
  const list = here.coaches.map((c, i): TrainCoach => {
    const pos = c.position || i + 1;
    const goal =
      goals.length < 2 ? undefined : goals.find((g) => (g.fromPosition ?? 0) <= pos && pos <= (g.toPosition ?? 0));
    const has = (name: string) => c.offers?.includes(name) ?? false;
    const cls1 = c.classes?.includes(1),
      cls2 = c.classes?.includes(2);
    const kind: TrainCoach['kind'] =
      c.type === 'locomotive'
        ? 'loco'
        : c.type === 'restaurant'
          ? 'restaurant'
          : c.type === 'baggage'
            ? 'luggage'
            : c.type === 'couchette' || c.type === 'sleeper'
              ? 'sleeper'
              : (c.type === 'coach' || c.type === 'family') && c.classes?.length
                ? 'coach'
                : 'other';
    const key = id(c.number, c.position, uic);
    let reaches: boolean | null = null;
    if (toUic != null && goal?.id != null && String(goal.id) === String(toUic)) reaches = true;
    else if (there && toUic != null) {
      const dest = id(c.number, c.position, toUic);
      if (there.some((other) => other.type !== 'parked' && id(other.number, other.position, toUic) === dest))
        reaches = true;
      else if (key.startsWith('pos:')) reaches = goals.length <= 1 ? true : null;
      else reaches = false;
    }
    return {
      pos,
      id: key,
      number: Number(c.number) > 0 ? Number(c.number) : null,
      kind,
      sectors: sectorList(c.sector),
      cls: cls1 && cls2 ? 12 : cls1 ? 1 : cls2 ? 2 : null,
      len: kind === 'loco' ? 18.5 : 26.5,
      closed: !!c.closed || c.type === 'parked',
      declassed: false,
      wheelchair: has('wheelchair'),
      bike: has('bicycle') || has('bicycleReservation'),
      stroller: has('stroller'),
      family: c.type === 'family' || has('family'),
      business: has('business'),
      lowFloor: has('lowFloor'),
      goesTo: goal?.name ?? null,
      reaches,
    };
  });
  if (!list.some((c) => c.reaches)) for (const c of list) c.reaches = null;
  return list.sort((a, b) => a.pos - b.pos);
}
