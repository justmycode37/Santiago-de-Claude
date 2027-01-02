//! kante-raptor — query-time transit engine on a [`kante_core::Timetable`]:
//! range RAPTOR journey search, departure boards, and vehicles under way.

mod lower_bounds;
mod memo;
mod plan;
pub use lower_bounds::RideBounds;
#[cfg(feature = "stats")]
pub use plan::stats;
pub use plan::MAX_CONT_GAP;
#[cfg(test)]
mod tests;

use kante_core::geo::{BBox, CellGrid, LatLon};
use kante_core::live::MAX_EARLY;
use kante_core::time::{service_day_start_unix, Date, Secs};
use kante_core::util::Fnv;
use kante_core::{
    DayIndex, DelayBounds, FootpathEdge, Footpaths, LiveView, Mode, PatternIdx, StopIdx, Timetable, TripIdx,
    FLAG_NO_PICKUP, NONE,
};
use parking_lot::Mutex;
use rayon::prelude::*;
use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

/// Upper limit on rides per journey (`max_transfers` is clamped to `MAX_RIDES - 1`).
pub const MAX_RIDES: usize = 15;
/// Most stations a journey is planned through (`Query::via`); those after are left out.
pub const MAX_VIA: usize = 3;
/// Bitmask with every [`Mode`] allowed.
pub const ALL_MODES: u16 = (1 << Mode::ALL.len()) - 1;

pub(crate) const ENT_BITS: u32 = 12;
const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);
pub(crate) const MAX_DAY: usize = 3;
const MAX_DAYS: usize = 10;
const MAX_SETS: usize = 8;
const BUCKET: Secs = 900;
const END_SLACK: Secs = 60;
/// Little memory rather than speed: no departure columns by stop, and few days kept. For the browser and the phone.
const COMPACT: bool = cfg!(any(target_arch = "wasm32", target_os = "ios", target_os = "android", feature = "compact"));
/// How late a vehicle can be for `vehicles` to find it by the quarter hours; later ones are found pattern by pattern.
const COMMON_DELAY: Secs = BUCKET;

pub struct Router {
    tt: Arc<Timetable>,
    pat_span: Vec<(Secs, Secs)>,
    has_cont: Vec<u64>,
    days: DayCache,
    ids: OnceLock<IdMaps>,
    pat_bbox: OnceLock<Vec<BBox>>,
    hop_bbox: OnceLock<HopBoxes>,
    lb_graph: lower_bounds::Graph,
    target_bounds: AtomicBool,
    memo: memo::Memo,
}

impl Router {
    pub fn new(tt: Arc<Timetable>) -> Self {
        let pat_span = tt
            .patterns
            .iter()
            .map(|p| {
                if p.n_trips == 0 {
                    return (0, 0);
                }
                let (first, last) = (tt.trip_times(p.trips_off), tt.trip_times(p.trips_off + p.n_trips - 1));
                (first.iter().min().unwrap(), last.iter().max().unwrap())
            })
            .collect();
        let mut has_cont = vec![0u64; tt.trips.len() / 64 + 1];
        for c in &tt.continuations {
            has_cont[c.from as usize >> 6] |= 1 << (c.from & 63);
        }
        assert!(plan::layers_fit(tt.stops.len()), "{} stops: too many for the via layers' keys", tt.stops.len());
        let lb_graph = lower_bounds::Graph::new(&tt);
        Router {
            tt,
            pat_span,
            has_cont,
            days: DayCache::default(),
            ids: OnceLock::new(),
            pat_bbox: OnceLock::new(),
            hop_bbox: OnceLock::new(),
            lb_graph,
            target_bounds: AtomicBool::new(true),
            memo: Default::default(),
        }
    }

    pub fn set_target_bounds(&self, on: bool) {
        self.target_bounds.store(on, Ordering::Relaxed);
    }
    pub fn prepare_footpaths(&self, fp: &Footpaths) {
        self.lb_graph.prepare(fp);
    }
    pub fn target_bounds_bytes(&self) -> usize {
        self.lb_graph.heap_bytes()
    }
    pub fn timetable(&self) -> &Arc<Timetable> {
        &self.tt
    }

    /// Pareto-optimal journeys (arrival time vs. number of rides) for every
    /// departure in `[q.from, q.from + q.window]`, sorted by departure.
    pub fn plan(&self, q: &Query) -> Vec<Journey> {
        // Only a ride arrival can finish at an egress stop. Transfer walks only prepare
        // another boarding. An onboard start or a direct walk from the last via can bypass this.
        if q.modes & ALL_MODES != ALL_MODES
            && q.onboard.is_none()
            && q.via[..q.via.len().min(MAX_VIA)].last().and_then(|v| v.to_dest).is_none()
            && !self.lb_graph.can_arrive(&self.tt, q.egress, q.modes)
        {
            return Vec::new();
        }
        self.memo.plan(q, |q| plan::plan(self, q))
    }

    /// Which trips run on that day, for the searches to come.
    pub fn prepare(&self, date: Date) {
        self.days.set(&self.tt, &self.pat_span, date);
    }

    /// Whether to keep the searches made from here on, for the same ones asked again. What was kept goes.
    pub fn remember(&self, on: bool) {
        self.memo.start(on);
    }

    /// How many rides each stop is from `egress` through `via`, to share between the searches of one request.
    pub fn ride_bounds(&self, footpaths: &Footpaths, egress: &[(StopIdx, Secs)], via: &[Via]) -> Arc<RideBounds> {
        self.memo
            .rides(footpaths, egress, via, || RideBounds::new(self, footpaths, egress, &via[..via.len().min(MAX_VIA)]))
    }

    /// Next departures from any of `stops`, sorted by live departure time.
    /// Cancelled trips (and calls skipped today) are included with `cancelled`.
    pub fn departures(
        &self,
        stops: &[StopIdx],
        date: Date,
        from: Secs,
        limit: usize,
        live: Option<&dyn LiveView>,
    ) -> Vec<DepartureEvent> {
        departures(self, stops, date, from, limit, live)
    }

    /// Trips under way inside `bbox` at `now` (service-day seconds of `date`).
    pub fn vehicles(&self, bbox: &BBox, date: Date, now: Secs, live: Option<&dyn LiveView>) -> Vec<VehicleSeg> {
        vehicles(self, bbox, date, now, live)
    }

    pub fn find_trip(&self, gtfs_trip_id: &str) -> Option<TripIdx> {
        if let Some(ids) = &self.tt.ids {
            return ids.find(gtfs_trip_id);
        }
        self.id_maps().gtfs.range(&self.tt, gtfs_trip_id, |t| t.gtfs_id).first().copied()
    }

    /// Trips carrying this Swiss journey id (several GTFS variants can share one).
    pub fn find_sjyid(&self, sjyid: &str) -> &[TripIdx] {
        if sjyid.is_empty() {
            &[]
        } else {
            self.id_maps().sj.range(&self.tt, sjyid, |t| t.sjyid)
        }
    }

    /// Build lazily initialised data (id maps, pattern boxes, day indices around `date`).
    pub fn warm_up(&self, date: Date) {
        self.id_maps();
        self.pattern_boxes();
        let set = self.days.set(&self.tt, &self.pat_span, date);
        for d in &set.days {
            d.under_way(&self.tt);
        }
    }

    fn id_maps(&self) -> &IdMaps {
        self.ids.get_or_init(|| IdMaps::build(&self.tt))
    }
    fn pattern_boxes(&self) -> &[BBox] {
        self.pat_bbox.get_or_init(|| pattern_boxes(&self.tt))
    }

    /// Set shape bounding boxes for `vehicles` before first `vehicles` / `warm_up`.
    pub fn set_shape_boxes(&self, pattern: Vec<BBox>, hops: HopBoxes) -> bool {
        if self.pat_bbox.get().is_some()
            || pattern.len() != self.tt.patterns.len()
            || hops.of.len() != self.tt.pattern_stops.len()
        {
            return false;
        }
        let mut boxes = pattern_boxes(&self.tt);
        for (b, s) in boxes.iter_mut().zip(&pattern) {
            if s.min.lat <= s.max.lat {
                b.extend(&s.min);
                b.extend(&s.max);
            }
        }
        self.pat_bbox.set(boxes).is_ok() && self.hop_bbox.set(hops).is_ok()
    }

    #[inline]
    fn trip_has_cont(&self, t: TripIdx) -> bool {
        (self.has_cont[t as usize >> 6] >> (t & 63)) & 1 == 1
    }
}

/// Boxes around the ways vehicles take between consecutive pattern stops.
pub struct HopBoxes {
    pub boxes: Vec<BBox>,
    pub of: Vec<u32>,
}

impl HopBoxes {
    pub fn hits(&self, k: usize, bbox: &BBox) -> bool {
        self.of.get(k).and_then(|&h| self.boxes.get(h as usize)).is_some_and(|b| b.intersects(bbox))
    }
}

#[derive(Clone, Copy)]
pub struct Query<'a> {
    pub date: Date,
    pub from: Secs,
    pub window: Secs,
    pub max_arr: Option<Secs>,
    pub access: &'a [(StopIdx, Secs)],
    pub access_late: &'a [Secs],
    pub egress: &'a [(StopIdx, Secs)],
    pub onboard: Option<Onboard>,
    pub footpaths: &'a Footpaths,
    pub walk_speed: f32,
    pub transfer_margin: Secs,
    pub max_walk: Secs,
    pub max_transfers: u8,
    pub modes: u16,
    pub live: Option<&'a dyn LiveView>,
    /// Intermediate stations/places every journey must go through in order (at most [`MAX_VIA`]).
    pub via: &'a [Via<'a>],
    /// From [`Router::ride_bounds`] for these ends and vias, or for more of them.
    pub rides: Option<&'a RideBounds>,
    /// (dep, arr, transfers), last departure first: only journeys better than these are wanted (with a `window`).
    pub known: &'a [(Secs, Secs, u8)],
    /// Set when the search got on a trip of the service day before `date`.
    pub eve: Option<&'a AtomicBool>,
}

/// Intermediate station or place: `stops` (get off / walk to / stay seated if `stay == 0`), plus optional `arrive`/`leave`
/// walk tables and direct `from_origin`/`to_dest` walks for place vias (`Leg::ToVia`, `Leg::FromVia`).
#[derive(Clone, Copy, Debug, Default)]
pub struct Via<'a> {
    pub stops: &'a [StopIdx],
    pub stay: Secs,
    pub arrive: &'a [(StopIdx, Secs)],
    pub leave: &'a [(StopIdx, Secs)],
    pub from_origin: Option<Secs>,
    pub to_dest: Option<Secs>,
}

impl<'a> Query<'a> {
    /// Common defaults: no window, 1.3 m/s, 120 s margin, 15 min max walk, 5 transfers, all modes, no live data.
    pub fn new(
        date: Date,
        from: Secs,
        access: &'a [(StopIdx, Secs)],
        egress: &'a [(StopIdx, Secs)],
        footpaths: &'a Footpaths,
    ) -> Self {
        Query {
            date,
            from,
            window: 0,
            max_arr: None,
            access,
            access_late: &[],
            egress,
            onboard: None,
            footpaths,
            walk_speed: kante_core::DEFAULT_SPEED_MPS,
            transfer_margin: 120,
            max_walk: 900,
            max_transfers: 5,
            modes: ALL_MODES,
            live: None,
            via: &[],
            rides: None,
            known: &[],
            eve: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Onboard {
    pub trip: TripIdx,
    pub date: Date,
    pub next_pos: u16,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Journey {
    pub dep: Secs,
    pub arr: Secs,
    pub transfers: u8,
    pub legs: Vec<Leg>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Leg {
    Access {
        to: StopIdx,
        dep: Secs,
        arr: Secs,
    },
    Ride {
        trip: TripIdx,
        date: Date,
        from_pos: u16,
        to_pos: u16,
        dep: Secs,
        arr: Secs,
        stay_seated: bool,
        onboard: bool,
    },
    Transfer {
        from: StopIdx,
        to: StopIdx,
        dep: Secs,
        arr: Secs,
        var_m: u16,
        fix_s: u16,
        stay: Secs,
    },
    Egress {
        from: StopIdx,
        dep: Secs,
        arr: Secs,
    },
    ToVia {
        via: u8,
        from: StopIdx,
        dep: Secs,
        arr: Secs,
    },
    FromVia {
        via: u8,
        to: StopIdx,
        dep: Secs,
        arr: Secs,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DepartureEvent {
    pub trip: TripIdx,
    pub date: Date,
    pub pos: u16,
    pub stop: StopIdx,
    pub dep: Secs,
    pub live_dep: Secs,
    pub cancelled: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VehicleSeg {
    pub trip: TripIdx,
    pub date: Date,
    pub pos: u16,
    pub dwell: bool,
    pub dep: Secs,
    pub arr: Secs,
}

// ───────────────────────── straight-line footpaths ─────────────────────────

/// Footpaths between all pairs of stops closer than `max_m` as the crow flies.
pub fn crowfly_footpaths(tt: &Timetable, max_m: f32, detour: f32) -> Footpaths {
    let n = tt.stops.len();
    let mut grid = CellGrid::new((max_m.max(1.0) * 1.03) as f64);
    for (s, st) in tt.stops.iter().enumerate() {
        if !st.pos.is_none() {
            let (x, y) = st.pos.xy();
            grid.insert(x as f64, y as f64, s as StopIdx);
        }
    }
    let lists: Vec<Vec<(StopIdx, u16)>> = (0..n)
        .into_par_iter()
        .map(|s| {
            let p = tt.stops[s].pos;
            if p.is_none() {
                return Vec::new();
            }
            let (x, y) = p.xy();
            let (cx, cy) = grid.cell_of(x as f64, y as f64);
            let mut out = Vec::new();
            for dx in -1..=1 {
                for dy in -1..=1 {
                    for &o in grid.cell((cx + dx, cy + dy)) {
                        if o as usize != s {
                            let d = p.dist_m(&tt.stops[o as usize].pos);
                            if d < max_m {
                                out.push((o, (d * detour).round().min(65_535.0) as u16));
                            }
                        }
                    }
                }
            }
            out.sort_unstable();
            out
        })
        .collect();
    let mut fp = Footpaths {
        off: Vec::with_capacity(n + 1).into(),
        edges: Vec::with_capacity(lists.iter().map(Vec::len).sum()).into(),
        ..Default::default()
    };
    fp.off.push(0);
    for l in &lists {
        fp.edges.extend(l.iter().map(|&(to, var_m)| FootpathEdge { to, var_m, fix_s: 0 }));
        fp.off.push(fp.edges.len() as u32);
    }
    fp
}

// ───────────────────────── trip id maps ─────────────────────────

struct IdTable {
    keys: Vec<u64>,
    trips: Vec<TripIdx>,
}
struct IdMaps {
    gtfs: IdTable,
    sj: IdTable,
}

fn id_hash(s: &str) -> u64 {
    let mut h = Fnv::new();
    h.bytes(s.as_bytes());
    let x = (h.0 ^ (h.0 >> 32)).wrapping_mul(0x9e37_79b9_7f4a_7c15);
    x ^ (x >> 29)
}

impl IdTable {
    fn build(tt: &Timetable, field: impl Fn(&kante_core::Trip) -> u32 + Sync, skip_empty: bool) -> Self {
        let mut v: Vec<(u64, TripIdx)> = (0..tt.trips.len() as TripIdx)
            .into_par_iter()
            .filter_map(|t| {
                let s = tt.str(field(&tt.trips[t as usize]));
                (!(skip_empty && s.is_empty())).then(|| (id_hash(s), t))
            })
            .collect();
        v.par_sort_unstable_by(|a, b| {
            a.0.cmp(&b.0)
                .then_with(|| tt.str(field(&tt.trips[a.1 as usize])).cmp(tt.str(field(&tt.trips[b.1 as usize]))))
                .then(a.1.cmp(&b.1))
        });
        let (keys, trips) = v.into_iter().unzip();
        IdTable { keys, trips }
    }

    fn range<'a>(&'a self, tt: &Timetable, id: &str, field: impl Fn(&kante_core::Trip) -> u32) -> &'a [TripIdx] {
        let h = id_hash(id);
        let run = &self.trips[self.keys.partition_point(|&k| k < h)..self.keys.partition_point(|&k| k <= h)];
        let s = |t: TripIdx| tt.str(field(&tt.trips[t as usize]));
        &run[run.partition_point(|&t| s(t) < id)..run.partition_point(|&t| s(t) <= id)]
    }
}

impl IdMaps {
    fn build(tt: &Timetable) -> Self {
        let (gtfs, sj) =
            rayon::join(|| IdTable::build(tt, |t| t.gtfs_id, false), || IdTable::build(tt, |t| t.sjyid, true));
        IdMaps { gtfs, sj }
    }
}

// ───────────────────────── per-date indices & cache ─────────────────────────

#[inline]
fn is_boardable(tt: &Timetable, p: PatternIdx, pos: u16) -> bool {
    let pat = &tt.patterns[p as usize];
    pos + 1 < pat.n_stops && tt.pattern_flags[pat.stops_off as usize + pos as usize] & FLAG_NO_PICKUP == 0
}

pub(crate) struct DayData {
    pub idx: DayIndex,
    col_off: Vec<u32>,
    deps: Vec<Secs>,
    sd_off: Vec<u32>,
    sd: Vec<u32>,
    sd_ok: bool,
    pub t_min: Secs,
    pub t_max: Secs,
    under: OnceLock<UnderWay>,
    /// Compact: a stop's departures, made when a search first reaches it.
    reached: Vec<OnceLock<Option<Box<[u32]>>>>,
}

/// The boardable departures of a stop, in order: time, and the entry of `stop_patterns` it belongs to.
fn leaving(tt: &Timetable, idx: &DayIndex, s: StopIdx, dep: impl Fn(PatternIdx, usize, usize) -> Secs) -> Vec<u32> {
    let mut v = Vec::new();
    for (e, &(p, pos)) in tt.stop_patterns(s).iter().enumerate() {
        let m = idx.pattern_trips(p).len();
        if m == 0 || !is_boardable(tt, p, pos) {
            continue;
        }
        v.extend(
            (0..m).map(|j| ((dep(p, pos as usize, j).clamp(0, MAX_PACKED_TIME - 1) as u32) << ENT_BITS) | e as u32),
        );
    }
    v.sort_unstable();
    v
}

impl DayData {
    fn build(tt: &Timetable, date: Date) -> Self {
        let idx = tt.day_index(date);
        if COMPACT {
            return DayData {
                idx,
                col_off: Vec::new(),
                deps: Vec::new(),
                sd_off: Vec::new(),
                sd: Vec::new(),
                sd_ok: false,
                t_min: Secs::MIN,
                t_max: Secs::MAX,
                under: OnceLock::new(),
                reached: std::iter::repeat_with(OnceLock::new).take(tt.stops.len()).collect(),
            };
        }
        let (mut col_off, mut total) = (Vec::with_capacity(tt.patterns.len() + 1), 0u32);
        for (p, pat) in tt.patterns.iter().enumerate() {
            col_off.push(total);
            total += (idx.pat_off[p + 1] - idx.pat_off[p]) * pat.n_stops as u32;
        }
        col_off.push(total);
        let mut deps = vec![0; total as usize];
        for p in 0..tt.patterns.len() {
            let (trips, block) =
                (idx.pattern_trips(p as PatternIdx), &mut deps[col_off[p] as usize..col_off[p + 1] as usize]);
            let m = trips.len();
            for (j, &t) in trips.iter().enumerate() {
                let tm = tt.trip_times(t);
                for (i, d) in tm.rel.as_chunks::<2>().0.iter().enumerate() {
                    block[i * m + j] = d[1] + tm.start;
                }
            }
        }
        let sd_ok = tt.stop_pattern_off.windows(2).all(|w| w[1] - w[0] <= 1 << ENT_BITS)
            && (0..tt.trips.len() as u32).all(|t| tt.trip_times(t).iter().all(|x| (0..MAX_PACKED_TIME).contains(&x)));
        let lists: Vec<Vec<u32>> = if !sd_ok {
            Vec::new()
        } else {
            (0..tt.stops.len() as StopIdx)
                .into_par_iter()
                .map(|s| {
                    leaving(tt, &idx, s, |p, pos, j| {
                        deps[col_off[p as usize] as usize + pos * idx.pattern_trips(p).len() + j]
                    })
                })
                .collect()
        };
        let (mut sd_off, mut sd, mut t_min, mut t_max) = (
            Vec::with_capacity(tt.stops.len() + 1),
            Vec::with_capacity(lists.iter().map(Vec::len).sum()),
            Secs::MAX,
            Secs::MIN,
        );
        sd_off.push(0);
        for l in &lists {
            if let (Some(a), Some(b)) = (l.first(), l.last()) {
                (t_min, t_max) = (t_min.min((a >> ENT_BITS) as Secs), t_max.max((b >> ENT_BITS) as Secs));
            }
            sd.extend_from_slice(l);
            sd_off.push(sd.len() as u32);
        }
        if !sd_ok {
            sd_off.resize(tt.stops.len() + 1, 0);
        }
        DayData { idx, col_off, deps, sd_off, sd, sd_ok, t_min, t_max, under: OnceLock::new(), reached: Vec::new() }
    }

    /// None when they don't fit the packed form.
    #[inline]
    pub fn stop_departures(&self, tt: &Timetable, s: StopIdx) -> Option<&[u32]> {
        if COMPACT {
            return self.reached[s as usize]
                .get_or_init(|| {
                    let fits = |t: Secs| (0..MAX_PACKED_TIME).contains(&t);
                    let ok = tt.stop_patterns(s).len() <= 1 << ENT_BITS
                        && tt
                            .stop_patterns(s)
                            .iter()
                            .all(|&(p, pos)| self.idx.pattern_trips(p).iter().all(|&t| fits(tt.dep(t, pos as usize))));
                    ok.then(|| {
                        leaving(tt, &self.idx, s, |p, pos, j| tt.dep(self.idx.pattern_trips(p)[j], pos))
                            .into_boxed_slice()
                    })
                })
                .as_deref();
        }
        self.sd_ok.then(|| &self.sd[self.sd_off[s as usize] as usize..self.sd_off[s as usize + 1] as usize])
    }
    fn under_way(&self, tt: &Timetable) -> &UnderWay {
        self.under.get_or_init(|| UnderWay::build(tt, &self.idx))
    }
}

pub(crate) struct DaySet {
    date: Date,
    pub days: [Arc<DayData>; 3],
    off: [Secs; 2 * MAX_DAY + 1],
    sp_off: Vec<u32>,
    sp: Vec<Boardable>,
    pat: Vec<PatDays>,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct PatDays {
    col: [u32; 3],
    lo: [u32; 3],
    m: [u32; 3],
    pub min: Secs,
    pub max: Secs,
    pub mode: u16,
    pub through: bool,
}

impl PatDays {
    #[inline]
    pub fn wraps(&self) -> bool {
        self.max - self.min >= kante_core::time::DAY - 3600
    }
}

#[derive(Clone, Copy)]
pub(crate) struct Boardable {
    pub pattern: PatternIdx,
    pub pos: u16,
    pub mode: u16,
}

pub(crate) fn day_offsets(date: Date) -> [Secs; 2 * MAX_DAY + 1] {
    let base = service_day_start_unix(date);
    std::array::from_fn(|i| (service_day_start_unix(date + i as Date - MAX_DAY as Date) - base) as Secs)
}

impl DaySet {
    #[inline]
    pub fn shift(&self, day: i32) -> Secs {
        self.off[(day + MAX_DAY as i32) as usize]
    }
    #[inline]
    pub fn boardable(&self, s: StopIdx) -> &[Boardable] {
        &self.sp[self.sp_off[s as usize] as usize..self.sp_off[s as usize + 1] as usize]
    }
    #[inline]
    pub fn pat(&self, p: PatternIdx) -> &PatDays {
        &self.pat[p as usize]
    }
    #[inline]
    fn column<'a>(&'a self, tt: &'a Timetable, h: &PatDays, d: usize, pos: usize) -> Column<'a> {
        let (day, m) = (&*self.days[d], h.m[d] as usize);
        let b = h.col[d] as usize + pos * m;
        let cached = if COMPACT { &[] } else { &day.deps[b..b + m] };
        Column { cached, tt, pos, trips: &day.idx.trips[h.lo[d] as usize..h.lo[d] as usize + m] }
    }
}

struct Column<'a> {
    cached: &'a [Secs],
    tt: &'a Timetable,
    pos: usize,
    trips: &'a [TripIdx],
}

impl Column<'_> {
    #[inline]
    fn at(&self, j: usize) -> Secs {
        if COMPACT {
            self.tt.dep(self.trips[j], self.pos)
        } else {
            self.cached[j]
        }
    }

    #[inline]
    fn first_at(&self, t: Secs) -> usize {
        if COMPACT {
            self.trips.partition_point(|&trip| self.tt.dep(trip, self.pos) < t)
        } else {
            self.cached.partition_point(|&x| x < t)
        }
    }
}

#[derive(Default)]
struct DayCache {
    days: Mutex<Vec<Arc<DayData>>>,
    sets: Mutex<Vec<Arc<DaySet>>>,
}

fn cache_get<T>(slot: &Mutex<Vec<Arc<T>>>, cap: usize, hit: impl Fn(&T) -> bool, build: impl FnOnce() -> T) -> Arc<T> {
    {
        let mut g = slot.lock();
        if let Some(i) = g.iter().position(|x| hit(x)) {
            if i + 1 != g.len() {
                let x = g.remove(i);
                g.push(x);
            }
            return g.last().unwrap().clone();
        }
        // (frees the old one before the new one is made, which then takes its place)
        if cap == 1 {
            g.clear();
        }
    }
    let built = Arc::new(build());
    let mut g = slot.lock();
    if let Some(x) = g.iter().find(|x| hit(x)) {
        return x.clone();
    }
    if g.len() >= cap {
        g.remove(0);
    }
    g.push(built.clone());
    built
}

impl DayCache {
    fn day(&self, tt: &Timetable, date: Date) -> Arc<DayData> {
        cache_get(&self.days, if COMPACT { 3 } else { MAX_DAYS }, |d| d.idx.date == date, || DayData::build(tt, date))
    }

    pub(crate) fn set(&self, tt: &Timetable, span: &[(Secs, Secs)], date: Date) -> Arc<DaySet> {
        cache_get(
            &self.sets,
            if COMPACT { 1 } else { MAX_SETS },
            |s| s.date == date,
            || {
                let (a, (b, c)) = rayon::join(
                    || self.day(tt, date - 1),
                    || rayon::join(|| self.day(tt, date), || self.day(tt, date + 1)),
                );
                let days = [a, b, c];
                let active =
                    |p: PatternIdx| days.iter().any(|d| d.idx.pat_off[p as usize] != d.idx.pat_off[p as usize + 1]);
                let (mut sp_off, mut sp) = (Vec::with_capacity(tt.stops.len() + 1), Vec::new());
                for s in 0..tt.stops.len() as StopIdx {
                    sp_off.push(sp.len() as u32);
                    for &(p, pos) in tt.stop_patterns(s) {
                        if active(p) && is_boardable(tt, p, pos) {
                            sp.push(Boardable {
                                pattern: p,
                                pos,
                                mode: tt.lines[tt.patterns[p as usize].line as usize].mode.bit(),
                            });
                        }
                    }
                }
                sp_off.push(sp.len() as u32);
                let mut pat: Vec<_> = (0..tt.patterns.len())
                    .map(|p| PatDays {
                        col: std::array::from_fn(|d| if COMPACT { 0 } else { days[d].col_off[p] }),
                        lo: std::array::from_fn(|d| days[d].idx.pat_off[p]),
                        m: std::array::from_fn(|d| days[d].idx.pat_off[p + 1] - days[d].idx.pat_off[p]),
                        min: span[p].0,
                        max: span[p].1,
                        mode: tt.lines[tt.patterns[p].line as usize].mode.bit(),
                        through: false,
                    })
                    .collect();
                for c in &tt.continuations {
                    pat[tt.trips[c.from as usize].pattern as usize].through = true;
                }
                DaySet { date, days, off: day_offsets(date), sp_off, sp, pat }
            },
        )
    }
}

// ───────────────────────── departure board ─────────────────────────

struct Cursor<'a> {
    col: Column<'a>,
    shift: Secs,
    date: Date,
    idx: usize,
    pos: u16,
    stop: StopIdx,
}

fn departures(
    rt: &Router,
    stops: &[StopIdx],
    date: Date,
    from: Secs,
    limit: usize,
    live: Option<&dyn LiveView>,
) -> Vec<DepartureEvent> {
    if limit == 0 {
        return Vec::new();
    }
    let (tt, days) = (&*rt.tt, rt.days.set(&rt.tt, &rt.pat_span, date));
    let max_delay = live.map_or(0, |l| l.max_delay().max(0));
    let mut early = 0;
    let bounds = [0, 1, 2].map(|d| {
        live.map_or(DelayBounds::NONE, |l| l.delay_bounds(date + d - 1).fit(tt.patterns.len(), tt.stops.len()))
    });
    let mut uniq: Vec<StopIdx> = stops.iter().copied().filter(|&s| (s as usize) < tt.stops.len()).collect();
    uniq.sort_unstable();
    uniq.dedup();
    let (mut cursors, mut heap) = (Vec::new(), BinaryHeap::<Reverse<(Secs, u32)>>::new());
    for &s in &uniq {
        for b in days.boardable(s) {
            let h = days.pat(b.pattern);
            for (d, bd) in bounds.iter().enumerate() {
                let shift = days.shift(d as i32 - 1);
                let lo = from.saturating_sub(bd.pattern(b.pattern).map_or(0, |x| x.min(max_delay)));
                if h.max + shift < lo {
                    continue;
                }
                let col = days.column(tt, h, d, b.pos as usize);
                let idx = col.first_at(lo.saturating_sub(shift));
                if idx < col.trips.len() {
                    if bd.any() {
                        early = early.max(bd.early(b.pattern));
                    }
                    heap.push(Reverse((col.at(idx) + shift, cursors.len() as u32)));
                    cursors.push(Cursor { col, shift, date: date + d as Date - 1, idx, pos: b.pos, stop: s });
                }
            }
        }
    }
    let mut kept: BinaryHeap<(Secs, Secs, TripIdx, Date, u16, StopIdx, bool)> = BinaryHeap::with_capacity(limit + 1);
    while let Some(Reverse((sd, ci))) = heap.pop() {
        if kept.len() == limit && sd - early > kept.peek().unwrap().0 {
            break;
        }
        let c = &mut cursors[ci as usize];
        let trip = c.col.trips[c.idx];
        let (live_dep, cancelled) = match live.and_then(|l| l.trip(c.date, trip)) {
            Some(l) => (sd + l.dep_delay_at(c.pos as usize), l.is_skipped(c.pos as usize)),
            None => (sd, false),
        };
        if live_dep >= from {
            kept.push((live_dep, sd, trip, c.date, c.pos, c.stop, cancelled));
            if kept.len() > limit {
                kept.pop();
            }
        }
        c.idx += 1;
        if c.idx < c.col.trips.len() {
            heap.push(Reverse((c.col.at(c.idx) + c.shift, ci)));
        }
    }
    kept.into_sorted_vec()
        .into_iter()
        .map(|(live_dep, dep, trip, date, pos, stop, cancelled)| DepartureEvent {
            trip,
            date,
            pos,
            stop,
            dep,
            live_dep,
            cancelled,
        })
        .collect()
}

// ───────────────────────── vehicles under way ─────────────────────────

struct UnderWay {
    off: Vec<u32>,
    trips: Vec<(TripIdx, PatternIdx)>,
}

/// The first and last quarter hour a trip is planned to be under way in.
fn quarters(tt: &Timetable, t: TripIdx) -> (usize, usize) {
    let times = tt.trip_times(t);
    let b0 = (times.get(1).max(0) / BUCKET) as usize;
    (b0, ((times.get(times.len() - 2).max(0) / BUCKET) as usize).max(b0))
}

impl UnderWay {
    fn build(tt: &Timetable, idx: &DayIndex) -> Self {
        let span = |t: TripIdx| quarters(tt, t);
        let nb = idx.trips.iter().map(|&t| span(t).1 + 1).max().unwrap_or(0);
        let mut off = vec![0u32; nb + 1];
        for &t in &idx.trips {
            let (b0, b1) = span(t);
            for b in b0..=b1 {
                off[b + 1] += 1;
            }
        }
        for b in 0..nb {
            off[b + 1] += off[b];
        }
        let (mut fill, mut trips) = (off.clone(), vec![(0, 0); off[nb] as usize]);
        for &t in &idx.trips {
            let ((b0, b1), p) = (span(t), tt.trips[t as usize].pattern);
            for b in b0..=b1 {
                trips[fill[b] as usize] = (t, p);
                fill[b] += 1;
            }
        }
        UnderWay { off, trips }
    }
}

fn pattern_boxes(tt: &Timetable) -> Vec<BBox> {
    (0..tt.patterns.len() as PatternIdx)
        .map(|p| {
            let mut b = BBox::empty();
            for &s in tt.pattern_stops(p) {
                let stop = &tt.stops[s as usize];
                b.extend(&stop.pos);
                if let Some(st) = tt.stations.get(stop.station as usize) {
                    for &q in &st.stops {
                        b.extend(&tt.stops[q as usize].pos);
                    }
                }
            }
            b
        })
        .collect()
}

fn segment_hits(a: &LatLon, b: &LatLon, bbox: &BBox) -> bool {
    if bbox.contains(a) || bbox.contains(b) {
        return true;
    }
    let ((x0, y0), (dx, dy)) =
        ((a.lon as f64, a.lat as f64), (b.lon as f64 - a.lon as f64, b.lat as f64 - a.lat as f64));
    let (mut t0, mut t1) = (0.0f64, 1.0f64);
    for (p, q) in [
        (-dx, x0 - bbox.min.lon as f64),
        (dx, bbox.max.lon as f64 - x0),
        (-dy, y0 - bbox.min.lat as f64),
        (dy, bbox.max.lat as f64 - y0),
    ] {
        if p == 0.0 {
            if q < 0.0 {
                return false;
            }
        } else if p < 0.0 {
            t0 = t0.max(q / p);
        } else {
            t1 = t1.min(q / p);
        }
        if t0 > t1 {
            return false;
        }
    }
    true
}

fn vehicles(rt: &Router, bbox: &BBox, date: Date, now: Secs, live: Option<&dyn LiveView>) -> Vec<VehicleSeg> {
    let (tt, days, boxes, hop_boxes) =
        (&*rt.tt, rt.days.set(&rt.tt, &rt.pat_span, date), rt.pattern_boxes(), rt.hop_bbox.get());
    let early = if live.is_some() { MAX_EARLY } else { 0 };
    let mut out = Vec::new();
    for d in 0..3usize {
        let (shift, day) = (days.shift(d as i32 - 1), &days.days[d]);
        if day.idx.trips.is_empty() {
            continue;
        }
        let (t, uw) = (now - shift, day.under_way(tt));
        let (tdate, hi, nb) = (date + d as Date - 1, t + early, uw.off.len() - 1);
        if hi < 0 || nb == 0 {
            continue;
        }
        let bounds = live.map_or(DelayBounds::NONE, |l| l.delay_bounds(tdate).fit(tt.patterns.len(), tt.stops.len()));
        let latest = bounds.max.max(0);
        if (t - latest - END_SLACK) / BUCKET >= nb as Secs {
            continue;
        }
        let back = |p: PatternIdx| bounds.pattern(p).unwrap_or(0);
        let common = if bounds.pattern.is_empty() { latest } else { latest.min(COMMON_DELAY) };
        let (b_lo, b_hi) = (((t - common - END_SLACK).max(0) / BUCKET) as usize, ((hi / BUCKET) as usize).min(nb - 1));
        let recent = (b_lo..=b_hi)
            .flat_map(|b| {
                uw.trips[uw.off[b] as usize..uw.off[b + 1] as usize].iter().map(move |&(trip, p)| (b, trip, p))
            })
            .filter(|&(b, trip, p)| boxes[p as usize].intersects(bbox) && (b == b_lo || quarters(tt, trip).0 == b))
            .map(|(_, trip, p)| (trip, p));
        let late = (0..if latest > common { bounds.pattern.len() as PatternIdx } else { 0 })
            .filter(|&p| back(p) > common && boxes[p as usize].intersects(bbox))
            .flat_map(|p| {
                let lo = ((t - back(p) - END_SLACK).max(0) / BUCKET) as usize;
                day.idx
                    .pattern_trips(p)
                    .iter()
                    .filter(move |&&trip| (lo..b_lo).contains(&quarters(tt, trip).1))
                    .map(move |&trip| (trip, p))
            });
        for (trip, p) in recent.chain(late) {
            let times = tt.trip_times(trip);
            let lv = live.and_then(|l| l.trip(tdate, trip));
            if lv.is_some_and(|l| l.cancelled) {
                continue;
            }
            let n = times.len() / 2;
            let arr = |i: usize| times.get(2 * i) + lv.map_or(0, |l| l.arr_delay_at(i));
            let dep = |i: usize| times.get(2 * i + 1) + lv.map_or(0, |l| l.dep_delay_at(i));
            let stops = tt.pattern_stops(p);
            let pos_of = |i: usize| {
                let q = lv.map_or(NONE, |l| l.quay_at(i));
                &tt.stops[if q != NONE { q } else { stops[i] } as usize].pos
            };
            if !lv.is_some_and(|l| l.has_skipped()) {
                let Some(i) =
                    (0..n).find(|&i| t < dep(i)).or_else(|| (n > 1 && t < arr(n - 1) + END_SLACK).then_some(n - 1))
                else {
                    continue;
                };
                if i + 1 < n && t >= arr(i) {
                    if bbox.contains(pos_of(i)) {
                        out.push(VehicleSeg {
                            trip,
                            date: tdate,
                            pos: i as u16,
                            dwell: true,
                            dep: dep(i) + shift,
                            arr: arr(i + 1) + shift,
                        });
                    }
                } else if i > 0
                    && (segment_hits(pos_of(i - 1), pos_of(i), bbox)
                        || hop_boxes.is_some_and(|h| {
                            let off = tt.patterns[p as usize].stops_off as usize;
                            (i.saturating_sub(2)..=i.min(n - 2)).any(|k| h.hits(off + k, bbox))
                        }))
                {
                    out.push(VehicleSeg {
                        trip,
                        date: tdate,
                        pos: i as u16 - 1,
                        dwell: false,
                        dep: dep(i - 1) + shift,
                        arr: arr(i) + shift,
                    });
                }
                continue;
            }
            let lv = lv.unwrap();
            let served_arr = |i: usize| if i > 0 { arr(i) } else { dep(i) };
            let served_dep = |i: usize| if i + 1 < n { dep(i).max(served_arr(i)) } else { served_arr(i) };
            let (mut prev, mut cur, mut next) = (None, None, None);
            for k in (0..n).filter(|&k| !lv.is_stop_skipped(k)) {
                if cur.is_none() {
                    if t < served_dep(k) {
                        cur = Some(k);
                    } else {
                        prev = Some(k);
                    }
                } else {
                    next = Some(k);
                    break;
                }
            }
            let (prev, i, next) = match cur {
                Some(i) => (prev, i, next),
                None => {
                    let Some(last) = prev else { continue };
                    if t >= served_arr(last) + END_SLACK {
                        continue;
                    }
                    let before = (0..last).rev().find(|&k| !lv.is_stop_skipped(k));
                    (before, last, None)
                }
            };
            if let Some(j) = next {
                if t >= served_arr(i) {
                    if bbox.contains(pos_of(i)) {
                        out.push(VehicleSeg {
                            trip,
                            date: tdate,
                            pos: i as u16,
                            dwell: true,
                            dep: served_dep(i) + shift,
                            arr: served_arr(j) + shift,
                        });
                    }
                    continue;
                }
            } else if t >= served_arr(i) + END_SLACK {
                continue;
            }
            if let Some(prev) = prev {
                if segment_hits(pos_of(prev), pos_of(i), bbox)
                    || hop_boxes.is_some_and(|h| {
                        let off = tt.patterns[p as usize].stops_off as usize;
                        (prev.saturating_sub(1)..=i.min(n - 2)).any(|k| h.hits(off + k, bbox))
                    })
                {
                    out.push(VehicleSeg {
                        trip,
                        date: tdate,
                        pos: prev as u16,
                        dwell: false,
                        dep: served_dep(prev) + shift,
                        arr: served_arr(i) + shift,
                    });
                }
            }
        }
    }
    out.sort_unstable_by_key(|v: &VehicleSeg| (v.date, v.trip));
    out
}
