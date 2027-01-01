//! kante-raptor — query-time transit engine on a [`kante_core::Timetable`]:
//! range RAPTOR journey search, departure boards, and vehicles under way.

pub mod ch;
mod lower_bounds;
mod memo;
mod plan;
pub use ch::ChGraph;
pub use lower_bounds::{PrecomputedBounds, PrecomputedWalks, RideBounds};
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
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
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

pub(crate) const PAT_THROUGH: u8 = 1 << 0;
pub(crate) const PAT_WRAPS: u8 = 1 << 1;
pub(crate) const PAT_IN_CONT: u8 = 1 << 2;

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct PatMeta {
    pub min: Secs,
    pub max: Secs,
    pub mode: u16,
    pub flags: u8,
    pub _pad: u8,
}

const _: () = assert!(std::mem::size_of::<PatMeta>() == 12);

pub struct Router {
    tt: Arc<Timetable>,
    pat_meta: Vec<PatMeta>,
    has_cont: Vec<u64>,
    days: DayCache,
    ids: OnceLock<IdMaps>,
    pat_bbox: OnceLock<Vec<BBox>>,
    hop_bbox: OnceLock<HopBoxes>,
    lb_graph: lower_bounds::Graph,
    target_bounds: AtomicBool,
    memo: memo::Memo,
}

fn build_cont_and_meta(tt: &Timetable, pat_span: &[(Secs, Secs)]) -> (Vec<u64>, Vec<PatMeta>) {
    let mut has_cont = vec![0u64; tt.trips.len() / 64 + 1];
    let mut pat_through = vec![0u64; tt.patterns.len() / 64 + 1];
    let mut pat_in_cont = vec![0u64; tt.patterns.len() / 64 + 1];
    for c in &tt.continuations {
        has_cont[c.from as usize >> 6] |= 1 << (c.from & 63);
        let p_from = tt.trips[c.from as usize].pattern as usize;
        pat_through[p_from >> 6] |= 1 << (p_from & 63);
        let p_to = tt.trips[c.to as usize].pattern as usize;
        pat_in_cont[p_to >> 6] |= 1 << (p_to & 63);
    }
    let pat_meta = tt
        .patterns
        .iter()
        .enumerate()
        .map(|(pi, pat)| {
            let (min, max) = pat_span[pi];
            let mut flags = 0u8;
            if (pat_through[pi >> 6] >> (pi & 63)) & 1 != 0 {
                flags |= PAT_THROUGH;
            }
            if max - min >= kante_core::time::DAY - 3600 {
                flags |= PAT_WRAPS;
            }
            if (pat_in_cont[pi >> 6] >> (pi & 63)) & 1 != 0 {
                flags |= PAT_IN_CONT;
            }
            PatMeta { min, max, mode: tt.lines[pat.line as usize].mode.bit(), flags, _pad: 0 }
        })
        .collect();
    (has_cont, pat_meta)
}

impl Router {
    pub fn new(tt: Arc<Timetable>) -> Self {
        let pat_span: Vec<(Secs, Secs)> = tt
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
        let (has_cont, pat_meta) = build_cont_and_meta(&tt, &pat_span);
        assert!(plan::layers_fit(tt.stops.len()), "{} stops: too many for the via layers' keys", tt.stops.len());
        let lb_graph = lower_bounds::Graph::new(&tt);
        Router {
            tt,
            pat_meta,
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

    /// Construct a router from precomputed station lower bounds and pattern time spans (avoids scanning all trips at open).
    pub fn with_bounds(tt: Arc<Timetable>, bounds: PrecomputedBounds) -> Self {
        let ok = bounds.pat_span.len() == tt.patterns.len()
            && bounds.csr_off.len() == tt.stations.len() + 1
            && bounds.csr_from.len() == bounds.csr_w.len()
            && bounds.csr_off.last().copied().unwrap_or(0) as usize == bounds.csr_from.len();
        if !ok {
            return Self::new(tt);
        }
        let (has_cont, pat_meta) = build_cont_and_meta(&tt, &bounds.pat_span);
        assert!(plan::layers_fit(tt.stops.len()), "{} stops: too many for the via layers' keys", tt.stops.len());
        let lb_graph = lower_bounds::Graph::from_precomputed(
            &tt,
            bounds.csr_off,
            bounds.csr_from,
            bounds.csr_w,
            bounds.ch,
        );
        Router {
            tt,
            pat_meta,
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

    pub fn export_bounds(&self) -> PrecomputedBounds {
        let (csr_off, csr_from, csr_w) = self.lb_graph.export_csr();
        PrecomputedBounds {
            csr_off,
            csr_from,
            csr_w,
            pat_span: self.pat_meta.iter().map(|m| (m.min, m.max)).collect(),
            ch: self.lb_graph.export_ch(),
            walks: None,
        }
    }

    /// Export precomputed station lower-bound graph, pattern time spans, Contraction Hierarchy (CH),
    /// and station-level reverse walks for `fps[0]` (`fp_normal`) for `kante client` packing.
    pub fn export_bounds_with_ch(&self, fps: &[&Footpaths]) -> PrecomputedBounds {
        let (csr_off, csr_from, csr_w) = self.lb_graph.export_csr();
        let ch = self.lb_graph.build_ch(fps);
        let walks = fps.first().and_then(|fp| self.lb_graph.export_walks(fp));
        PrecomputedBounds {
            csr_off,
            csr_from,
            csr_w,
            pat_span: self.pat_meta.iter().map(|m| (m.min, m.max)).collect(),
            ch: Some(ch),
            walks,
        }
    }

    /// Attach precomputed station-level reverse walks to `fp` (avoids cold `Walks::new` scan).
    pub fn attach_walks(&self, fp: &Footpaths, pw: PrecomputedWalks) {
        self.lb_graph.attach_walks(fp, pw);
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

    /// Exact forward profile-jump RAPTOR over `[q.from, q.from + q.window]` (reusing persistent `TargetBounds`).
    /// When `want = Some((n, extra_slack))`, stops early once the first `n` Pareto-optimal journeys (past
    /// `dep_n + extra_slack`, and meeting `safe_dep` count) are mathematically proven undominable.
    /// `access_slack`: optional per-access-stop upper slack (0 for verified stops, `reach - lb` for unverified);
    /// when empty, every access stop uses `extra_slack`.
    pub fn plan_forward(
        &self,
        q: &Query,
        want: Option<(usize, Secs)>,
        safe_dep: Option<(Secs, usize)>,
        access_slack: &[Secs],
    ) -> Vec<Journey> {
        if q.modes & ALL_MODES != ALL_MODES
            && q.onboard.is_none()
            && q.via[..q.via.len().min(MAX_VIA)].last().and_then(|v| v.to_dest).is_none()
            && !self.lb_graph.can_arrive(&self.tt, q.egress, q.modes)
        {
            return Vec::new();
        }
        self.memo.plan_forward(q, want, safe_dep, access_slack, |q| {
            plan::plan_forward(self, q, want, safe_dep, access_slack)
        })
    }

    /// Fast O(1)-amortized check whether any stop in `stops` has at least one active trip on `date-1..=date+1`.
    pub fn any_stop_active(&self, stops: &[(StopIdx, Secs)], date: Date) -> bool {
        let days = self.days.set(&self.tt, &self.pat_meta, date);
        let tt = &*self.tt;
        let (d1, d0, d2) = (&days.days[1], &days.days[0], &days.days[2]);
        for &(s, _) in stops {
            for &(p, _) in tt.stop_patterns(s) {
                if d1.has_any_trip(tt, p) || d0.has_any_trip(tt, p) || d2.has_any_trip(tt, p) {
                    return true;
                }
            }
        }
        false
    }

    /// Run `plan_forward` across multiple `(from, window, max_arr)` intervals sharing one `TargetBounds` and seed cache.
    pub fn plan_forward_intervals(
        &self,
        q: &Query,
        intervals: &[(Secs, Secs, Option<Secs>)],
    ) -> Vec<Journey> {
        if intervals.is_empty()
            || (q.modes & ALL_MODES != ALL_MODES
                && q.onboard.is_none()
                && q.via[..q.via.len().min(MAX_VIA)].last().and_then(|v| v.to_dest).is_none()
                && !self.lb_graph.can_arrive(&self.tt, q.egress, q.modes))
        {
            return Vec::new();
        }
        self.memo.plan_forward_intervals(q, intervals, |q| plan::plan_forward_intervals(self, q, intervals))
    }

    /// Which trips run on that day, for the searches to come.
    pub fn prepare(&self, date: Date) {
        self.days.set(&self.tt, &self.pat_meta, date);
    }

    /// Admissible lower bound on total door-to-door travel time (seconds) from `access` to `egress`.
    #[allow(clippy::too_many_arguments)]
    pub fn min_transit_secs(
        &self,
        footpaths: &Footpaths,
        access: &[(StopIdx, Secs)],
        egress: &[(StopIdx, Secs)],
        walk_speed: f32,
        max_walk: Secs,
        live: Option<&dyn LiveView>,
        time_range: Option<(i64, i64)>,
    ) -> Secs {
        lower_bounds::bounds_to(self, footpaths, egress, walk_speed, max_walk, live, time_range, access, Secs::MAX, true)
            .0
    }

    /// Admissible lower bounds on door-to-door travel time for every `(stop, walk_lb)` in `origins`,
    /// capped at `cap` (`>= cap` means unreachable within `cap`).
    #[allow(clippy::too_many_arguments)]
    pub fn bounds_to(
        &self,
        footpaths: &Footpaths,
        egress: &[(StopIdx, Secs)],
        walk_speed: f32,
        max_walk: Secs,
        live: Option<&dyn LiveView>,
        time_range: Option<(i64, i64)>,
        origins: &[(StopIdx, Secs)],
        cap: Secs,
    ) -> (Secs, Vec<Secs>) {
        if origins.is_empty() || egress.is_empty() || cap <= 0 {
            return (Secs::MAX, vec![Secs::MAX; origins.len()]);
        }
        lower_bounds::bounds_to(self, footpaths, egress, walk_speed, max_walk, live, time_range, origins, cap, false)
    }

    /// Exact live-aware interval feasibility check: returns `(surviving_interval_indices, surviving_origin_mask)`.
    #[allow(clippy::too_many_arguments)]
    pub fn filter_intervals(
        &self,
        footpaths: &Footpaths,
        egress: &[(StopIdx, Secs)],
        walk_speed: f32,
        max_walk: Secs,
        live: Option<&dyn LiveView>,
        date: Date,
        origins: &[(StopIdx, Secs)],
        intervals: &[(Secs, Secs, Secs, Option<Secs>)],
    ) -> (Vec<usize>, Vec<bool>) {
        lower_bounds::filter_intervals(self, footpaths, egress, walk_speed, max_walk, live, date, origins, intervals)
    }

    /// Filter `candidates` `(stop, walk_lb)` to only those whose admissible travel time to `egress` is `<= max_total`.
    #[allow(clippy::too_many_arguments)]
    pub fn filter_by_bound(
        &self,
        footpaths: &Footpaths,
        egress: &[(StopIdx, Secs)],
        walk_speed: f32,
        max_walk: Secs,
        live: Option<&dyn LiveView>,
        time_range: Option<(i64, i64)>,
        candidates: &[(StopIdx, Secs)],
        max_total: Secs,
    ) -> Vec<(StopIdx, Secs)> {
        if candidates.is_empty() || egress.is_empty() || max_total < 0 {
            return Vec::new();
        }
        let (_, lbs) = lower_bounds::bounds_to(
            self,
            footpaths,
            egress,
            walk_speed,
            max_walk,
            live,
            time_range,
            candidates,
            max_total.saturating_add(1),
            false,
        );
        candidates.iter().zip(lbs).filter_map(|(&c, lb)| (lb <= max_total).then_some(c)).collect()
    }

    /// Whether any `(stop, walk_lb)` in `origins` has admissible travel time to `egress` `<= max_total`.
    #[allow(clippy::too_many_arguments)]
    pub fn any_within_bound(
        &self,
        footpaths: &Footpaths,
        egress: &[(StopIdx, Secs)],
        walk_speed: f32,
        max_walk: Secs,
        live: Option<&dyn LiveView>,
        time_range: Option<(i64, i64)>,
        origins: &[(StopIdx, Secs)],
        max_total: Secs,
    ) -> bool {
        if origins.is_empty() || egress.is_empty() || max_total < 0 {
            return false;
        }
        let (min_tot, _) = lower_bounds::bounds_to(
            self,
            footpaths,
            egress,
            walk_speed,
            max_walk,
            live,
            time_range,
            origins,
            max_total.saturating_add(1),
            true,
        );
        min_tot <= max_total
    }

    /// Handle holding one locked-once `DaySet` for repeated `pattern_departures` calls on `date`.
    pub fn for_date<'a>(&'a self, date: Date, live: Option<&'a dyn LiveView>) -> DayBoard<'a> {
        let tt = &*self.tt;
        let days = self.days.set(&self.tt, &self.pat_meta, date);
        let max_delay = live.map_or(0, |l| l.max_delay().max(0));
        let bounds = [0, 1, 2].map(|d| {
            live.map_or(DelayBounds::NONE, |l| l.delay_bounds(date + d - 1).fit(tt.patterns.len(), tt.stops.len()))
        });
        DayBoard { rt: self, date, days, live, max_delay, bounds }
    }

    /// Active departures of pattern `p` at stop index `pos` with live departure in `[from, until]`.
    #[allow(clippy::too_many_arguments)]
    pub fn pattern_departures(
        &self,
        p: PatternIdx,
        pos: u16,
        date: Date,
        from: Secs,
        until: Secs,
        live: Option<&dyn LiveView>,
        out: &mut Vec<DepartureEvent>,
    ) {
        self.for_date(date, live).pattern_departures(p, pos, from, until, out);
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
        let set = self.days.set(&self.tt, &self.pat_meta, date);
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

/// Reusable single-date handle avoiding repeated `DayCache` mutex locks in `pattern_departures` loops.
pub struct DayBoard<'a> {
    rt: &'a Router,
    date: Date,
    days: Arc<DaySet>,
    live: Option<&'a dyn LiveView>,
    max_delay: Secs,
    bounds: [DelayBounds<'a>; 3],
}

impl<'a> DayBoard<'a> {
    pub fn pattern_departures(
        &self,
        p: PatternIdx,
        pos: u16,
        from: Secs,
        until: Secs,
        out: &mut Vec<DepartureEvent>,
    ) {
        let tt = &*self.rt.tt;
        let stop = tt.pattern_stops(p)[pos as usize];
        let h = self.days.pat_of(&self.rt.pat_meta, p);
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let tdate = self.date + d as Date - 1;
            let bd = &self.bounds[d];
            let back = bd.pattern(p).map_or(0, |x| x.min(self.max_delay));
            let early = if bd.any() { bd.early(p) } else { 0 };
            let slo = from.saturating_sub(back);
            let shi = until.saturating_add(early);
            if h.max + shift < slo || h.min + shift > shi {
                continue;
            }
            let col = self.days.column(tt, &h, p, d, pos as usize);
            let start = col.first_at((slo as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs);
            for j in start..col.trips.len() {
                let sd = col.at(j) + shift;
                if sd > shi {
                    break;
                }
                let trip = col.trips[j];
                let (live_dep, cancelled) = match self.live.and_then(|l| l.trip(tdate, trip)) {
                    Some(l) => (sd + l.dep_delay_at(pos as usize), l.is_skipped(pos as usize)),
                    None => (sd, false),
                };
                if live_dep >= from && live_dep <= until {
                    out.push(DepartureEvent { trip, date: tdate, pos, stop, dep: sd, live_dep, cancelled });
                }
            }
        }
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

struct PatTrips {
    trips: Box<[TripIdx]>,
    starts: Box<[Secs]>,
    /// Populated only for non-uniform patterns (`uniform_off == NONE`): `(off, start)` inline to skip `trip_times` misses.
    off_start: Box<[(u32, Secs)]>,
    /// Shared `TripTimes.off` when all active trips on this day share one relative profile with non-decreasing `start`, else `NONE`.
    uniform_off: u32,
}

pub(crate) struct DayData {
    pub date: Date,
    pub idx: DayIndex,
    /// Compact mode: 1-bit active-service table + lazy per-pattern active trips (with uniform `starts` slice) + active cache.
    active_svc: Vec<u64>,
    in_range: bool,
    pat_trips: Vec<OnceLock<PatTrips>>,
    pat_active: Vec<AtomicU8>,
    lazy_idx: OnceLock<DayIndex>,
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
fn leaving(
    tt: &Timetable,
    day: &DayData,
    s: StopIdx,
    dep: impl Fn(PatternIdx, usize, usize) -> Secs,
) -> Vec<u32> {
    let mut v = Vec::new();
    for (e, &(p, pos)) in tt.stop_patterns(s).iter().enumerate() {
        let m = day.pattern_trips(tt, p).len();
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
    fn build(tt: &Timetable, date: Date, span_min: Secs, span_max: Secs) -> Self {
        if COMPACT {
            let in_range = date >= tt.start_date && date <= tt.end_date();
            let n_svc = if tt.service_words > 0 { tt.service_bits.len() / tt.service_words as usize } else { 0 };
            let mut active_svc = vec![0u64; n_svc.div_ceil(64)];
            if in_range {
                let d = (date - tt.start_date) as usize;
                let (word, bit, stride) = (d >> 6, 1u64 << (d & 63), tt.service_words as usize);
                for svc in 0..n_svc {
                    if tt.service_bits[svc * stride + word] & bit != 0 {
                        active_svc[svc >> 6] |= 1u64 << (svc & 63);
                    }
                }
            }
            return DayData {
                date,
                idx: DayIndex { date, pat_off: Vec::new(), trips: Vec::new() },
                active_svc,
                in_range,
                pat_trips: std::iter::repeat_with(OnceLock::new).take(tt.patterns.len()).collect(),
                pat_active: std::iter::repeat_with(|| AtomicU8::new(0)).take(tt.patterns.len()).collect(),
                lazy_idx: OnceLock::new(),
                col_off: Vec::new(),
                deps: Vec::new(),
                sd_off: Vec::new(),
                sd: Vec::new(),
                sd_ok: false,
                t_min: if in_range { span_min } else { Secs::MAX },
                t_max: if in_range { span_max } else { Secs::MIN },
                under: OnceLock::new(),
                reached: std::iter::repeat_with(OnceLock::new).take(tt.stops.len()).collect(),
            };
        }
        let idx = tt.day_index(date);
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
        let day_tmp = DayData {
            date,
            idx,
            active_svc: Vec::new(),
            in_range: true,
            pat_trips: Vec::new(),
            pat_active: Vec::new(),
            lazy_idx: OnceLock::new(),
            col_off,
            deps,
            sd_off: Vec::new(),
            sd: Vec::new(),
            sd_ok,
            t_min: Secs::MAX,
            t_max: Secs::MIN,
            under: OnceLock::new(),
            reached: Vec::new(),
        };
        let lists: Vec<Vec<u32>> = if !sd_ok {
            Vec::new()
        } else {
            (0..tt.stops.len() as StopIdx)
                .into_par_iter()
                .map(|s| {
                    leaving(tt, &day_tmp, s, |p, pos, j| {
                        day_tmp.deps
                            [day_tmp.col_off[p as usize] as usize + pos * day_tmp.idx.pattern_trips(p).len() + j]
                    })
                })
                .collect()
        };
        let mut day = day_tmp;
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
        (day.sd_off, day.sd, day.t_min, day.t_max) = (sd_off, sd, t_min, t_max);
        day
    }

    #[inline]
    fn pat_day(&self, tt: &Timetable, p: PatternIdx) -> &PatTrips {
        self.pat_trips[p as usize].get_or_init(|| {
            if !self.in_range {
                self.pat_active[p as usize].store(1, Ordering::Relaxed);
                return PatTrips {
                    trips: Box::default(),
                    starts: Box::default(),
                    off_start: Box::default(),
                    uniform_off: NONE,
                };
            }
            let pat = &tt.patterns[p as usize];
            let mut trips = Vec::new();
            let mut uniform_off = NONE;
            let mut prev_start = Secs::MIN;
            let mut first = true;
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                let svc = tt.trips[t as usize].service as usize;
                if (svc >> 6) < self.active_svc.len() && (self.active_svc[svc >> 6] >> (svc & 63)) & 1 != 0 {
                    let tm = tt.trip_times[t as usize];
                    if first {
                        uniform_off = tm.off;
                        prev_start = tm.start;
                        first = false;
                    } else if uniform_off != tm.off || tm.start < prev_start {
                        uniform_off = NONE;
                    } else {
                        prev_start = tm.start;
                    }
                    trips.push(t);
                }
            }
            self.pat_active[p as usize].store(if trips.is_empty() { 1 } else { 2 }, Ordering::Relaxed);
            let (starts, off_start) = if uniform_off != NONE && !trips.is_empty() {
                (
                    trips.iter().map(|&t| tt.trip_times[t as usize].start).collect::<Vec<_>>().into_boxed_slice(),
                    Box::default(),
                )
            } else if !trips.is_empty() {
                (
                    Box::default(),
                    trips
                        .iter()
                        .map(|&t| {
                            let tm = tt.trip_times[t as usize];
                            (tm.off, tm.start)
                        })
                        .collect::<Vec<_>>()
                        .into_boxed_slice(),
                )
            } else {
                (Box::default(), Box::default())
            };
            PatTrips { trips: trips.into_boxed_slice(), starts, off_start, uniform_off }
        })
    }

    #[inline]
    pub fn has_any_trip(&self, tt: &Timetable, p: PatternIdx) -> bool {
        if COMPACT {
            if !self.in_range {
                return false;
            }
            let cached = self.pat_active[p as usize].load(Ordering::Relaxed);
            if cached != 0 {
                return cached == 2;
            }
            let pat = &tt.patterns[p as usize];
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                let svc = tt.trips[t as usize].service as usize;
                if (svc >> 6) < self.active_svc.len() && (self.active_svc[svc >> 6] >> (svc & 63)) & 1 != 0 {
                    self.pat_active[p as usize].store(2, Ordering::Relaxed);
                    return true;
                }
            }
            self.pat_active[p as usize].store(1, Ordering::Relaxed);
            false
        } else {
            self.idx.pat_off[p as usize] != self.idx.pat_off[p as usize + 1]
        }
    }

    #[inline]
    pub fn pattern_trips(&self, tt: &Timetable, p: PatternIdx) -> &[TripIdx] {
        if COMPACT {
            return &self.pat_day(tt, p).trips;
        }
        self.idx.pattern_trips(p)
    }

    #[inline]
    pub fn has_stop_departures(&self, s: StopIdx) -> bool {
        !COMPACT || self.reached[s as usize].get().is_some()
    }

    /// None when they don't fit the packed form.
    #[inline]
    pub fn stop_departures(&self, tt: &Timetable, s: StopIdx) -> Option<&[u32]> {
        if COMPACT {
            return self.reached[s as usize]
                .get_or_init(|| {
                    let fits = |t: Secs| (0..MAX_PACKED_TIME).contains(&t);
                    let ok = tt.stop_patterns(s).len() <= 1 << ENT_BITS
                        && tt.stop_patterns(s).iter().all(|&(p, pos)| {
                            let pt = self.pat_day(tt, p);
                            let pos2 = 2 * pos as usize + 1;
                            if pt.uniform_off != NONE {
                                let rel = tt.times[pt.uniform_off as usize + pos2];
                                pt.starts.iter().all(|&st| fits(st + rel))
                            } else {
                                pt.trips.iter().all(|&t| {
                                    let tm = tt.trip_times[t as usize];
                                    fits(tt.times[tm.off as usize + pos2] + tm.start)
                                })
                            }
                        });
                    ok.then(|| {
                        leaving(tt, self, s, |p, pos, j| {
                            let pt = self.pat_day(tt, p);
                            if pt.uniform_off != NONE {
                                pt.starts[j] + tt.times[pt.uniform_off as usize + 2 * pos + 1]
                            } else {
                                let t = pt.trips[j];
                                let tm = tt.trip_times[t as usize];
                                tt.times[tm.off as usize + 2 * pos + 1] + tm.start
                            }
                        })
                        .into_boxed_slice()
                    })
                })
                .as_deref();
        }
        self.sd_ok.then(|| &self.sd[self.sd_off[s as usize] as usize..self.sd_off[s as usize + 1] as usize])
    }
    fn full_index(&self, tt: &Timetable) -> &DayIndex {
        if COMPACT {
            self.lazy_idx.get_or_init(|| tt.day_index(self.date))
        } else {
            &self.idx
        }
    }
    fn under_way(&self, tt: &Timetable) -> &UnderWay {
        self.under.get_or_init(|| UnderWay::build(tt, self.full_index(tt)))
    }
}

pub(crate) struct DaySet {
    date: Date,
    pub days: [Arc<DayData>; 3],
    off: [Secs; 2 * MAX_DAY + 1],
    sp_off: Vec<u32>,
    sp: Vec<Boardable>,
    pat: Vec<PatDays>,
    st_board: OnceLock<Vec<OnceLock<Box<[BoardableEntry]>>>>,
    st_alight: OnceLock<Vec<OnceLock<Box<[Alightable]>>>>,
}

/// Compact 16-byte per-stop active boardable entry for `COMPACT` mode (4 entries per cache line,
/// eliminating `pat_meta`, `patterns`, `pattern_flags`, and `pat_active` random cache misses in `scan_round`).
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct BoardableEntry {
    pub p: PatternIdx,
    pub min: Secs,
    pub max: Secs,
    pub pos: u16,
    /// Bits 0..11: mode bitmask (`ALL_MODES`); bit 12: active on d=0; bit 13: d=1; bit 14: d=2.
    pub mode_days: u16,
}

const _: () = assert!(std::mem::size_of::<BoardableEntry>() == 16 && ALL_MODES < (1 << 12));
const BD_D0: u16 = 1 << 12;
const BD_D1: u16 = 1 << 13;
const BD_D2: u16 = 1 << 14;

#[derive(Clone, Copy)]
pub(crate) struct Alightable {
    pub p: PatternIdx,
    pub pos: u16,
    pub mode: u16,
    pub min_t: Secs,
    pub max_t: Secs,
    /// Bits 0..3: active day mask (d=0,1,2); bit 3: wraps; bit 4: yesterday spills >= 0.
    pub flags: u8,
}

pub(crate) const ALIGHT_WRAPS: u8 = 1 << 3;
pub(crate) const ALIGHT_LATE_YEST: u8 = 1 << 4;
pub(crate) const ALIGHT_HAS_CONT: u8 = 1 << 5;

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
    pub fn boardable_len(&self, tt: &Timetable, s: StopIdx) -> usize {
        if COMPACT {
            tt.stop_patterns(s).len()
        } else {
            (self.sp_off[s as usize + 1] - self.sp_off[s as usize]) as usize
        }
    }
    #[inline]
    pub fn first_boardable_pat(&self, tt: &Timetable, s: StopIdx) -> usize {
        if COMPACT {
            tt.stop_patterns(s).first().map_or(0, |&(p, _)| p as usize)
        } else {
            self.sp[self.sp_off[s as usize] as usize..self.sp_off[s as usize + 1] as usize]
                .first()
                .map_or(0, |b| b.pattern as usize)
        }
    }
    #[inline]
    fn stop_boardable(&self, tt: &Timetable, pat_meta: &[PatMeta], s: StopIdx) -> &[BoardableEntry] {
        let table = self
            .st_board
            .get_or_init(|| std::iter::repeat_with(OnceLock::new).take(tt.stops.len()).collect());
        table[s as usize]
            .get_or_init(|| {
                let (d0, d1, d2) = (&self.days[0], &self.days[1], &self.days[2]);
                let raw = tt.stop_patterns(s);
                let mut out = Vec::with_capacity(raw.len());
                for &(p, pos) in raw {
                    if !is_boardable(tt, p, pos) {
                        continue;
                    }
                    let a1 = d1.has_any_trip(tt, p);
                    let a0 = d0.has_any_trip(tt, p);
                    let a2 = d2.has_any_trip(tt, p);
                    if !(a1 || a0 || a2) {
                        continue;
                    }
                    let m = pat_meta[p as usize];
                    let mode_days = m.mode
                        | if a0 { BD_D0 } else { 0 }
                        | if a1 { BD_D1 } else { 0 }
                        | if a2 { BD_D2 } else { 0 };
                    out.push(BoardableEntry { p, min: m.min, max: m.max, pos, mode_days });
                }
                out.into_boxed_slice()
            })
            .as_ref()
    }
    #[inline]
    pub fn for_each_boardable(&self, tt: &Timetable, pat_meta: &[PatMeta], s: StopIdx, mut f: impl FnMut(PatternIdx, u16, u16)) {
        if COMPACT {
            for e in self.stop_boardable(tt, pat_meta, s) {
                f(e.p, e.pos, e.mode_days & ALL_MODES);
            }
        } else {
            for &Boardable { pattern, pos, mode } in
                &self.sp[self.sp_off[s as usize] as usize..self.sp_off[s as usize + 1] as usize]
            {
                f(pattern, pos, mode);
            }
        }
    }
    #[inline]
    #[allow(clippy::too_many_arguments)]
    pub fn for_each_boardable_in(
        &self,
        tt: &Timetable,
        pat_meta: &[PatMeta],
        s: StopIdx,
        modes: u16,
        ready: Secs,
        bound: Secs,
        has_live: bool,
        direct_end: Option<&[u16]>,
        mut f: impl FnMut(PatternIdx, u16),
    ) {
        let (s0, s1, s2) = (self.shift(-1), self.shift(0), self.shift(1));
        if COMPACT {
            let entries = self.stop_boardable(tt, pat_meta, s);
            if let Some(de) = direct_end {
                for e in entries {
                    if de[e.p as usize] <= e.pos || (e.mode_days & modes) == 0 {
                        continue;
                    }
                    if !has_live {
                        let ok1 = (e.mode_days & BD_D1 != 0)
                            && e.max.saturating_add(s1) >= ready
                            && e.min.saturating_add(s1) < bound;
                        let ok0 = (e.mode_days & BD_D0 != 0)
                            && e.max.saturating_add(s0) >= ready
                            && e.min.saturating_add(s0) < bound;
                        let ok2 = (e.mode_days & BD_D2 != 0)
                            && e.max.saturating_add(s2) >= ready
                            && e.min.saturating_add(s2) < bound;
                        if !(ok1 || ok0 || ok2) {
                            continue;
                        }
                    }
                    f(e.p, e.pos);
                }
            } else {
                for e in entries {
                    if (e.mode_days & modes) == 0 {
                        continue;
                    }
                    if !has_live {
                        let ok1 = (e.mode_days & BD_D1 != 0)
                            && e.max.saturating_add(s1) >= ready
                            && e.min.saturating_add(s1) < bound;
                        let ok0 = (e.mode_days & BD_D0 != 0)
                            && e.max.saturating_add(s0) >= ready
                            && e.min.saturating_add(s0) < bound;
                        let ok2 = (e.mode_days & BD_D2 != 0)
                            && e.max.saturating_add(s2) >= ready
                            && e.min.saturating_add(s2) < bound;
                        if !(ok1 || ok0 || ok2) {
                            continue;
                        }
                    }
                    f(e.p, e.pos);
                }
            }
        } else {
            for &Boardable { pattern: p, pos, mode } in
                &self.sp[self.sp_off[s as usize] as usize..self.sp_off[s as usize + 1] as usize]
            {
                let pi = p as usize;
                if mode & modes == 0 {
                    continue;
                }
                if let Some(de) = direct_end {
                    if de[pi] <= pos {
                        continue;
                    }
                }
                if !has_live {
                    let m = pat_meta[pi];
                    let ok = (m.max.saturating_add(s1) >= ready && m.min.saturating_add(s1) < bound)
                        || (m.max.saturating_add(s0) >= ready && m.min.saturating_add(s0) < bound)
                        || (m.max.saturating_add(s2) >= ready && m.min.saturating_add(s2) < bound);
                    if !ok {
                        continue;
                    }
                }
                f(p, pos);
            }
        }
    }
    #[inline(always)]
    pub fn pat_of(&self, pat_meta: &[PatMeta], p: PatternIdx) -> PatDays {
        if COMPACT {
            let m = pat_meta[p as usize];
            PatDays {
                col: [0; 3],
                lo: [0; 3],
                m: [0; 3],
                min: m.min,
                max: m.max,
                mode: m.mode,
                through: m.flags & PAT_THROUGH != 0,
            }
        } else {
            self.pat[p as usize]
        }
    }
    pub(crate) fn station_alightable(
        &self,
        tt: &Timetable,
        pat_meta: &[PatMeta],
        lb_graph: &crate::lower_bounds::Graph,
        v: u32,
    ) -> &[Alightable] {
        let table = self
            .st_alight
            .get_or_init(|| std::iter::repeat_with(OnceLock::new).take(lb_graph.nodes()).collect());
        table[v as usize]
            .get_or_init(|| {
                let yest_shift = self.shift(-1);
                let mut out: Vec<Alightable> = Vec::new();
                lb_graph.stops_of(v, |sv| {
                    for &(p, pos) in tt.stop_patterns(sv) {
                        if pos == 0 {
                            continue;
                        }
                        let pi = p as usize;
                        let pat = &tt.patterns[pi];
                        if tt.pattern_flags[pat.stops_off as usize + pos as usize] & kante_core::FLAG_NO_DROPOFF != 0 {
                            continue;
                        }
                        let m = pat_meta[pi];
                        // Check d=1 eagerly; skip d=0/d=2 for normal daytime patterns active today.
                        let d1 = self.days[1].has_any_trip(tt, p);
                        let yest_spills = m.max.saturating_add(yest_shift) >= 0;
                        let d0 = if yest_spills || !d1 { self.days[0].has_any_trip(tt, p) } else { false };
                        let d2 = if !d1 && !d0 { self.days[2].has_any_trip(tt, p) } else { false };
                        if !d1 && !d0 && !d2 {
                            continue;
                        }
                        let mut flags = u8::from(d0) | (u8::from(d1) << 1) | (u8::from(d2) << 2);
                        if m.flags & PAT_WRAPS != 0 {
                            flags |= ALIGHT_WRAPS;
                        }
                        if d0 && yest_spills {
                            flags |= ALIGHT_LATE_YEST;
                        }
                        if m.flags & PAT_IN_CONT != 0 {
                            flags |= ALIGHT_HAS_CONT;
                        }
                        out.push(Alightable { p, pos, mode: m.mode, min_t: m.min, max_t: m.max, flags });
                    }
                });
                // Put `late_yest` or `min_t < 0` first so daytime scans can `break` on `min_t > t_v`.
                out.sort_unstable_by_key(|a| ((a.flags & ALIGHT_LATE_YEST == 0 && a.min_t >= 0), a.min_t, a.p, a.pos));
                out.into_boxed_slice()
            })
            .as_ref()
    }

    #[inline]
    fn column_day<'a>(&'a self, tt: &'a Timetable, p: PatternIdx, d: usize, pos: usize) -> Column<'a> {
        let day = &*self.days[d];
        let pos2 = 2 * pos + 1;
        if COMPACT {
            let pt = day.pat_day(tt, p);
            if pt.uniform_off != NONE {
                Column {
                    vals: &pt.starts,
                    rel: tt.times[pt.uniform_off as usize + pos2],
                    off_start: &[],
                    trips: &pt.trips,
                    tt,
                    pos2,
                }
            } else {
                Column { vals: &[], rel: 0, off_start: &pt.off_start, trips: &pt.trips, tt, pos2 }
            }
        } else {
            let h = &self.pat[p as usize];
            let m = h.m[d] as usize;
            let b = h.col[d] as usize + pos * m;
            Column {
                vals: &day.deps[b..b + m],
                rel: 0,
                off_start: &[],
                trips: &day.idx.trips[h.lo[d] as usize..h.lo[d] as usize + m],
                tt,
                pos2,
            }
        }
    }

    #[inline]
    fn column_day_arr<'a>(&'a self, tt: &'a Timetable, p: PatternIdx, d: usize, pos: usize) -> Column<'a> {
        let day = &*self.days[d];
        let pos2 = 2 * pos;
        if COMPACT {
            let pt = day.pat_day(tt, p);
            if pt.uniform_off != NONE {
                Column {
                    vals: &pt.starts,
                    rel: tt.times[pt.uniform_off as usize + pos2],
                    off_start: &[],
                    trips: &pt.trips,
                    tt,
                    pos2,
                }
            } else {
                Column { vals: &[], rel: 0, off_start: &pt.off_start, trips: &pt.trips, tt, pos2 }
            }
        } else {
            let h = &self.pat[p as usize];
            let m = h.m[d] as usize;
            Column {
                vals: &[],
                rel: 0,
                off_start: &[],
                trips: &day.idx.trips[h.lo[d] as usize..h.lo[d] as usize + m],
                tt,
                pos2,
            }
        }
    }

    #[inline]
    fn column<'a>(&'a self, tt: &'a Timetable, h: &PatDays, p: PatternIdx, d: usize, pos: usize) -> Column<'a> {
        let day = &*self.days[d];
        let pos2 = 2 * pos + 1;
        if COMPACT {
            let pt = day.pat_day(tt, p);
            if pt.uniform_off != NONE {
                Column {
                    vals: &pt.starts,
                    rel: tt.times[pt.uniform_off as usize + pos2],
                    off_start: &[],
                    trips: &pt.trips,
                    tt,
                    pos2,
                }
            } else {
                Column { vals: &[], rel: 0, off_start: &pt.off_start, trips: &pt.trips, tt, pos2 }
            }
        } else {
            let m = h.m[d] as usize;
            let b = h.col[d] as usize + pos * m;
            Column {
                vals: &day.deps[b..b + m],
                rel: 0,
                off_start: &[],
                trips: &day.idx.trips[h.lo[d] as usize..h.lo[d] as usize + m],
                tt,
                pos2,
            }
        }
    }
}

struct Column<'a> {
    vals: &'a [Secs],
    rel: Secs,
    off_start: &'a [(u32, Secs)],
    trips: &'a [TripIdx],
    tt: &'a Timetable,
    pos2: usize,
}

impl Column<'_> {
    #[inline(always)]
    fn at(&self, j: usize) -> Secs {
        if !self.vals.is_empty() {
            self.vals[j] + self.rel
        } else if !self.off_start.is_empty() {
            let (off, start) = self.off_start[j];
            self.tt.times[off as usize + self.pos2] + start
        } else {
            let tm = self.tt.trip_times[self.trips[j] as usize];
            self.tt.times[tm.off as usize + self.pos2] + tm.start
        }
    }

    #[inline(always)]
    fn first_at(&self, t: Secs) -> usize {
        if !self.vals.is_empty() {
            let want = (t as i64 - self.rel as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
            self.vals.partition_point(|&x| x < want)
        } else if !self.off_start.is_empty() {
            let (times, pos2) = (self.tt.times.as_slice(), self.pos2);
            self.off_start.partition_point(|&(off, start)| times[off as usize + pos2] + start < t)
        } else {
            let (times, ttimes, pos2) = (self.tt.times.as_slice(), self.tt.trip_times.as_slice(), self.pos2);
            self.trips.partition_point(|&tr| {
                let tm = ttimes[tr as usize];
                times[tm.off as usize + pos2] + tm.start < t
            })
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
    fn day(&self, tt: &Timetable, date: Date, span_min: Secs, span_max: Secs) -> Arc<DayData> {
        cache_get(
            &self.days,
            if COMPACT { 3 } else { MAX_DAYS },
            |d| d.date == date,
            || DayData::build(tt, date, span_min, span_max),
        )
    }

    pub(crate) fn set(&self, tt: &Timetable, pat_meta: &[PatMeta], date: Date) -> Arc<DaySet> {
        cache_get(
            &self.sets,
            if COMPACT { 1 } else { MAX_SETS },
            |s| s.date == date,
            || {
                let (mut smin, mut smax) = (Secs::MAX, Secs::MIN);
                if COMPACT {
                    for m in pat_meta {
                        if m.min <= m.max {
                            smin = smin.min(m.min);
                            smax = smax.max(m.max);
                        }
                    }
                }
                let (a, (b, c)) = rayon::join(
                    || self.day(tt, date - 1, smin, smax),
                    || rayon::join(|| self.day(tt, date, smin, smax), || self.day(tt, date + 1, smin, smax)),
                );
                let days = [a, b, c];
                if COMPACT {
                    return DaySet {
                        date,
                        days,
                        off: day_offsets(date),
                        sp_off: Vec::new(),
                        sp: Vec::new(),
                        pat: Vec::new(),
                        st_board: OnceLock::new(),
                        st_alight: OnceLock::new(),
                    };
                }
                let active =
                    |p: PatternIdx| days.iter().any(|d| d.idx.pat_off[p as usize] != d.idx.pat_off[p as usize + 1]);
                let (mut sp_off, mut sp) = (Vec::with_capacity(tt.stops.len() + 1), Vec::new());
                for s in 0..tt.stops.len() as StopIdx {
                    sp_off.push(sp.len() as u32);
                    for &(p, pos) in tt.stop_patterns(s) {
                        if active(p) && is_boardable(tt, p, pos) {
                            sp.push(Boardable { pattern: p, pos, mode: pat_meta[p as usize].mode });
                        }
                    }
                }
                sp_off.push(sp.len() as u32);
                let pat: Vec<_> = (0..tt.patterns.len())
                    .map(|p| {
                        let m = pat_meta[p];
                        PatDays {
                            col: std::array::from_fn(|d| days[d].col_off[p]),
                            lo: std::array::from_fn(|d| days[d].idx.pat_off[p]),
                            m: std::array::from_fn(|d| days[d].idx.pat_off[p + 1] - days[d].idx.pat_off[p]),
                            min: m.min,
                            max: m.max,
                            mode: m.mode,
                            through: m.flags & PAT_THROUGH != 0,
                        }
                    })
                    .collect();
                DaySet {
                    date,
                    days,
                    off: day_offsets(date),
                    sp_off,
                    sp,
                    pat,
                    st_board: OnceLock::new(),
                    st_alight: OnceLock::new(),
                }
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
    let (tt, days) = (&*rt.tt, rt.days.set(&rt.tt, &rt.pat_meta, date));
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
        days.for_each_boardable(tt, &rt.pat_meta, s, |pattern, pos, _| {
            let h = days.pat_of(&rt.pat_meta, pattern);
            for (d, bd) in bounds.iter().enumerate() {
                let shift = days.shift(d as i32 - 1);
                let lo = from.saturating_sub(bd.pattern(pattern).map_or(0, |x| x.min(max_delay)));
                if h.max + shift < lo {
                    continue;
                }
                let col = days.column(tt, &h, pattern, d, pos as usize);
                let idx = col.first_at(lo.saturating_sub(shift));
                if idx < col.trips.len() {
                    if bd.any() {
                        early = early.max(bd.early(pattern));
                    }
                    heap.push(Reverse((col.at(idx) + shift, cursors.len() as u32)));
                    cursors.push(Cursor { col, shift, date: date + d as Date - 1, idx, pos, stop: s });
                }
            }
        });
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
                b.extend(&tt.stops[s as usize].pos);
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
    let (tt, days, boxes, hop_boxes) = (
        &*rt.tt,
        rt.days.set(&rt.tt, &rt.pat_meta, date),
        rt.pattern_boxes(),
        rt.hop_bbox.get(),
    );
    let early = if live.is_some() { MAX_EARLY } else { 0 };
    let mut out = Vec::new();
    for d in 0..3usize {
        let (shift, day) = (days.shift(d as i32 - 1), &days.days[d]);
        let full_idx = day.full_index(tt);
        if full_idx.trips.is_empty() {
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
                full_idx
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
            let Some(i) =
                (0..n).find(|&i| t < dep(i)).or_else(|| (n > 1 && t < arr(n - 1) + END_SLACK).then_some(n - 1))
            else {
                continue;
            };
            let stops = tt.pattern_stops(p);
            let pos_of = |i: usize| &tt.stops[stops[i] as usize].pos;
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
        }
    }
    out.sort_unstable_by_key(|v: &VehicleSeg| (v.date, v.trip));
    out
}
