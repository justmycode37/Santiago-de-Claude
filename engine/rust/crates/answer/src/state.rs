//! The data an answer is made from (`App`), place/quay builders, and cached stop-reach searches.

use crate::{pb, wire};
use kante_core::geo::{grid::FrozenGrid, BBox, CellGrid, LatLon};
use kante_core::{time::Secs, *};
use kante_link::ends::{self, End};
use kante_raptor::Router;
use kante_search::SearchIndex;
use kante_walk::{WalkCost, WalkRouter};
use parking_lot::{Mutex, RwLock};
use rustc_hash::FxHashMap;
use std::collections::VecDeque;
use std::sync::Arc;

pub struct PointGrid(FrozenGrid<u32>);
impl PointGrid {
    pub fn new(points: impl Iterator<Item = (u32, LatLon)>, cell_m: f32) -> Self {
        let mut g = CellGrid::new(cell_m as f64);
        for (i, p) in points.filter(|(_, p)| !p.is_none()) {
            let (x, y) = p.xy();
            g.insert(x as f64, y as f64, i);
        }
        PointGrid(g.freeze())
    }
    pub fn for_bbox(&self, bbox: &BBox, f: impl FnMut(u32)) {
        let ((x0, y0), (x1, y1)) = (bbox.min.xy(), bbox.max.xy());
        let (a, b) = (self.0.cell_of(x0 as f64, y0 as f64), self.0.cell_of(x1 as f64, y1 as f64));
        if (b.0 as i64 - a.0 as i64) * (b.1 as i64 - a.1 as i64) <= 250_000 {
            self.0.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, f);
        }
    }
    pub fn around(&self, p: LatLon, radius_m: f32, f: impl FnMut(u32)) {
        self.for_bbox(&BBox::around(p, radius_m), f);
    }
}

pub struct LiveState {
    pub view: Option<Arc<dyn LiveView>>,
    pub meta: pb::RealtimeMeta,
    pub siri_at: Option<i64>,
    pub gtfs_at: Option<i64>,
}

pub struct StopLinks {
    pub links: kante_core::flat::Arr<FlatStopLink>,
}
impl StopLinks {
    #[inline]
    pub fn get(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.get(s as usize).filter(|l| l.matched != LinkMatch::None)
    }
}

pub struct App {
    pub tt: Arc<Timetable>,
    pub router: Router,
    pub walk: Option<WalkRouter>,
    pub links: Option<StopLinks>,
    pub fp_normal: Footpaths,
    pub fp_step_free: Footpaths,
    pub fp_few: Footpaths,
    pub search: Option<SearchIndex>,
    pub stop_grid: PointGrid,
    ids: Ids,
    pub station_norm: Vec<String>,
    pub live: RwLock<LiveState>,
    pub occupancy: RwLock<Arc<crate::occupancy::Forecast>>,
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub shapes: Option<kante_shapes::Shapes>,
    pub reaches: Mutex<ReachCache>,
    pub last_time: std::sync::OnceLock<Secs>,
}

struct Ids {
    stations: Vec<StationIdx>,
    stops: Vec<StopIdx>,
    sloids: Vec<StopIdx>,
}
impl Ids {
    fn new(tt: &Timetable, with_sloids: bool) -> Ids {
        fn sorted<'a>(all: impl Iterator<Item = u32>, id: impl Fn(u32) -> &'a str) -> Vec<u32> {
            let mut v: Vec<u32> = all.collect();
            v.sort_unstable_by_key(|&i| (id(i), i));
            v
        }
        let stops = || 0..tt.stops.len() as u32;
        let sloid = |s: u32| tt.stops[s as usize].sloid.as_str();
        Ids {
            stations: sorted(0..tt.stations.len() as u32, |s| &tt.stations[s as usize].gtfs_id),
            stops: sorted(stops(), |s| &tt.stops[s as usize].gtfs_id),
            sloids: sorted(stops().filter(|&s| with_sloids && !sloid(s).is_empty()), sloid),
        }
    }
    fn find<'a, 'b>(all: &'b [u32], id: &str, of: impl Fn(u32) -> &'a str) -> &'b [u32] {
        let from = all.partition_point(|&i| of(i) < id);
        &all[from..from + all[from..].partition_point(|&i| of(i) == id)]
    }
}

pub struct Endpoint {
    pub place: pb::Place,
    pub pos: LatLon,
    pub station: Option<StationIdx>,
}
pub struct Reach {
    pub stops: Vec<(StopIdx, Secs)>,
    pub end: End,
}

#[derive(PartialEq, Clone)]
struct ReachKey {
    pos: LatLon,
    station: Option<StationIdx>,
    name: String,
    profile: WalkProfile,
    max_s: Secs,
    to_here: bool,
}

fn reach_key(ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> ReachKey {
    ReachKey { pos: ep.pos, station: ep.station, name: ep.place.name.clone(), profile: *profile, max_s, to_here }
}

const REACHES_KEPT: usize = 128;

#[derive(Default)]
pub struct ReachCache {
    kept: VecDeque<(ReachKey, Arc<Reach>)>,
    warm: Vec<(ReachKey, Arc<Reach>)>,
}

impl ReachCache {
    fn get(&mut self, key: &ReachKey, warm: bool) -> Option<Arc<Reach>> {
        if let Some((_, r)) = self.warm.iter().find(|(k, _)| k == key) {
            return Some(r.clone());
        }
        if warm {
            return None;
        }
        let i = self.kept.iter().rposition(|(k, _)| k == key)?;
        let hit = self.kept.remove(i)?;
        let r = hit.1.clone();
        self.kept.push_back(hit);
        Some(r)
    }
    fn store(&mut self, key: ReachKey, r: Arc<Reach>, warm: bool) {
        if warm {
            if !self.warm.iter().any(|(k, _)| *k == key) {
                self.warm.push((key, r));
            }
            return;
        }
        if let Some(i) = self.kept.iter().position(|(k, _)| *k == key) {
            self.kept.remove(i);
        }
        if self.kept.len() >= REACHES_KEPT {
            self.kept.pop_front();
        }
        self.kept.push_back((key, r));
    }
}

pub const ACCESS_BUFFER_S: Secs = 30;
const MODE_ORDER: [Mode; 11] = [
    Mode::Rail,
    Mode::Metro,
    Mode::Tram,
    Mode::Bus,
    Mode::Boat,
    Mode::RackRail,
    Mode::Funicular,
    Mode::Cableway,
    Mode::Lift,
    Mode::OnDemand,
    Mode::Other,
];

pub fn modes_pb(mask: u16) -> Vec<i32> {
    MODE_ORDER.iter().filter(|m| mask & m.bit() != 0).map(|m| wire::mode(m.as_str()) as i32).collect()
}
pub fn level_f(l: Level2) -> Option<f32> {
    (l != LEVEL_NONE).then_some(l as f32 * 0.5)
}
fn in_area(lat: f64, lon: f64) -> bool {
    (40.0..=52.0).contains(&lat) && (0.0..=20.0).contains(&lon)
}

impl App {
    pub fn new(tt: Arc<Timetable>, router: Router, with_sloids: bool) -> App {
        App {
            router,
            walk: None,
            links: None,
            search: None,
            shapes: None,
            fp_normal: Footpaths::default(),
            fp_step_free: Footpaths::default(),
            fp_few: Footpaths::default(),
            stop_grid: PointGrid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 250.0),
            ids: Ids::new(&tt, with_sloids),
            station_norm: tt.stations.iter().map(|s| text::normalize(&s.name)).collect(),
            live: RwLock::new(LiveState { view: None, meta: Default::default(), siri_at: None, gtfs_at: None }),
            occupancy: Default::default(),
            walk_bbox: BBox::from_deg(0.0, 0.0, 0.0, 0.0),
            walks_abroad: false,
            reaches: Default::default(),
            last_time: Default::default(),
            tt,
        }
    }

    pub fn bare(tt: Timetable) -> App {
        let tt = Arc::new(tt);
        Self::new(tt.clone(), Router::new(tt), false)
    }

    pub fn last_time(&self) -> Secs {
        *self.last_time.get_or_init(|| {
            (0..self.tt.trips.len()).filter_map(|t| self.tt.trip_times(t as TripIdx).last()).max().unwrap_or(0)
        })
    }

    #[inline]
    pub fn stop_station(&self, s: StopIdx) -> StationIdx {
        self.tt.stops[s as usize].station
    }
    #[inline]
    pub fn stop_name(&self, s: StopIdx) -> &str {
        &self.tt.stations[self.stop_station(s) as usize].name
    }
    #[inline]
    pub fn trip_stops(&self, t: TripIdx) -> &[StopIdx] {
        self.tt.pattern_stops(self.tt.trips[t as usize].pattern)
    }
    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        let known = Ids::find(&self.ids.sloids, id, |s| &self.tt.stops[s as usize].sloid);
        if known.is_empty() {
            self.stop_by_id(id).into_iter().collect()
        } else {
            known.to_vec()
        }
    }
    pub fn stop_by_id(&self, id: &str) -> Option<StopIdx> {
        Ids::find(&self.ids.stops, id, |s| &self.tt.stops[s as usize].gtfs_id).last().copied()
    }
    pub fn station_by_id(&self, id: &str) -> Option<StationIdx> {
        Ids::find(&self.ids.stations, id, |s| &self.tt.stations[s as usize].gtfs_id).last().copied()
    }
    pub fn live_view(&self) -> Option<Arc<dyn LiveView>> {
        self.live.read().view.clone()
    }
    pub fn footpaths_for(&self, p: &WalkProfile) -> &Footpaths {
        match p.stairs {
            StairsPref::Never => &self.fp_step_free,
            StairsPref::Ok if p.escalators && !p.wheelchair => &self.fp_normal,
            _ => &self.fp_few,
        }
    }
    pub fn link(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.as_ref().and_then(|l| l.get(s))
    }
    pub fn snap(&self, s: StopIdx) -> Option<Snap> {
        Some(self.link(s)?.snap())
    }
    pub fn station_end(&self, st: StationIdx) -> Endpoint {
        Endpoint { place: self.station_place(st), pos: self.tt.stations[st as usize].pos, station: Some(st) }
    }

    pub fn station_place(&self, st: StationIdx) -> pb::Place {
        let s = &self.tt.stations[st as usize];
        pb::Place {
            id: format!("st:{}", s.gtfs_id),
            kind: pb::PlaceKind::Station as i32,
            name: s.name.clone(),
            pos: Some(wire::ll_of(s.pos)),
            modes: modes_pb(s.modes),
            icon: Some("station".into()),
            ..Default::default()
        }
    }

    pub fn line_badge(&self, trip: TripIdx) -> pb::Line {
        let line = self.tt.trip_line(trip);
        let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift)
            && line.name.len() >= 3
            && line.name.chars().all(|c| c.is_ascii_digit());
        pb::Line {
            name: if internal { String::new() } else { line.name.clone() },
            category: line.category.clone(),
            mode: wire::mode(line.mode.as_str()) as i32,
            operator: self.tt.agencies.get(line.agency as usize).map(|a| a.name.clone()).unwrap_or_default(),
        }
    }

    pub fn quay(&self, s: StopIdx) -> pb::Quay {
        let (stop, station) = (&self.tt.stops[s as usize], &self.tt.stations[self.stop_station(s) as usize]);
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let noun = match () {
            _ if stop.precision == Precision::Station => pb::QuayNoun::Stop,
            _ if stop.modes & railish != 0 => {
                if stop.label.is_empty() {
                    pb::QuayNoun::Edge
                } else {
                    pb::QuayNoun::Track
                }
            }
            _ if stop.modes & Mode::Boat.bit() != 0 => pb::QuayNoun::Pier,
            _ if !stop.label.is_empty() => pb::QuayNoun::Bay,
            _ => pb::QuayNoun::Edge,
        };
        let precision = match stop.precision {
            Precision::Edge => pb::QuayPrecision::Edge,
            Precision::EdgeAtStation => pb::QuayPrecision::EdgeAtStation,
            Precision::Station => pb::QuayPrecision::Station,
        };
        let access = match stop.access {
            QuayAccess::Unknown => pb::QuayAccess::Unspecified,
            QuayAccess::Autonomous => pb::QuayAccess::Autonomous,
            QuayAccess::Assisted => pb::QuayAccess::Assisted,
            QuayAccess::AssistedOnNotice => pb::QuayAccess::AssistedOnNotice,
            QuayAccess::NotAccessible => pb::QuayAccess::NotAccessible,
        };
        pb::Quay {
            id: stop.gtfs_id.clone(),
            sloid: stop.sloid.clone(),
            station_id: format!("st:{}", station.gtfs_id),
            station_name: station.name.clone(),
            label: stop.label.clone(),
            sectors: (!stop.sectors.is_empty()).then(|| stop.sectors.clone()),
            noun: noun as i32,
            pos: Some(wire::ll_of(stop.pos)),
            precision: precision as i32,
            level: self.link(s).and_then(|l| level_f(l.level)),
            side: None,
            access: access as i32,
            modes: modes_pb(stop.modes),
        }
    }

    pub fn resolve(&self, r: &wire::PlaceRef) -> Result<Endpoint, String> {
        if let Some(id) = r.id.as_deref() {
            if let Some(st) = id.strip_prefix("st:") {
                return Ok(self.station_end(self.station_by_id(st).ok_or_else(|| format!("unknown station {id}"))?));
            }
            if id.starts_with("addr:") || id.starts_with("poi:") {
                if let Some(hit) = self.search.as_ref().and_then(|s| s.resolve(id)) {
                    let pos = match (r.lat, r.lon) {
                        (Some(lat), Some(lon)) if in_area(lat, lon) => LatLon::from_deg(lat, lon),
                        _ => hit.pos,
                    };
                    return Ok(Endpoint { place: self.hit_place(&hit, None), pos, station: None });
                }
            }
        }
        let (Some(lat), Some(lon)) = (r.lat, r.lon) else { return Err("place needs an id or lat/lon".into()) };
        self.pinned(lat, lon, r.name.clone()).map(|(end, _)| end)
    }

    pub fn pinned(&self, lat: f64, lon: f64, name: Option<String>) -> Result<(Endpoint, Option<u32>), String> {
        if !in_area(lat, lon) {
            return Err("coordinate outside the supported area".into());
        }
        let pos = LatLon::from_deg(lat, lon);
        let rev = self.search.as_ref().and_then(|s| s.reverse(pos));
        let dist = rev.as_ref().map(|h| h.score.max(0.0).round() as u32);
        let name = name
            .filter(|n| !n.is_empty())
            .or_else(|| rev.as_ref().map(|h| h.name.clone()))
            .unwrap_or_else(|| "Pinned location".into());
        let place = pb::Place {
            id: format!("coord:{lat:.6},{lon:.6}"),
            kind: pb::PlaceKind::Coord as i32,
            name,
            detail: rev.map(|h| h.detail).filter(|d| !d.is_empty()),
            pos: Some(wire::ll(lat, lon)),
            ..Default::default()
        };
        Ok((Endpoint { place, pos, station: None }, dist))
    }

    pub fn hit_place(&self, hit: &kante_search::Hit, near: Option<LatLon>) -> pb::Place {
        let dist_m = near.map(|n| n.dist_m(&hit.pos) as u32);
        if let Some(st) = hit.station {
            let mut p = self.station_place(st);
            p.dist_m = dist_m;
            return p;
        }
        let kind = match hit.kind {
            kante_search::HitKind::Station => pb::PlaceKind::Station,
            kante_search::HitKind::Address => pb::PlaceKind::Address,
            kante_search::HitKind::Poi => pb::PlaceKind::Poi,
        };
        let opt = |s: &String| (!s.is_empty()).then(|| s.clone());
        pb::Place {
            id: hit.id.clone(),
            kind: kind as i32,
            name: hit.name.clone(),
            detail: opt(&hit.detail),
            pos: Some(wire::ll_of(hit.pos)),
            modes: Vec::new(),
            dist_m,
            icon: Some(hit.icon.clone()),
            category: opt(&hit.category),
            info: None,
            prominence: None,
            tag: None,
        }
    }

    pub fn place_end(&self, pos: LatLon, profile: &WalkProfile) -> End {
        match self.walk.as_ref() {
            Some(walk) => End::place(walk, pos, profile),
            None => End::exact(pos, None),
        }
    }

    fn reach_one(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        max_s: Secs,
        to_here: bool,
        warm: bool,
    ) -> (Arc<Reach>, usize) {
        let key = reach_key(ep, profile, max_s, to_here);
        if let Some(r) = self.reaches.lock().get(&key, warm) {
            return (r, 0);
        }
        let (search, best, near, end) = self.reach_ends(ep, profile, max_s, to_here);
        let r = Arc::new(Reach { end: end.clone(), ..self.reach_now_from(ep, &search, best, &near, &end, max_s) });
        self.reaches.lock().store(key, r.clone(), warm);
        (r, 1)
    }

    pub fn reach(&self, ep: &Endpoint, profile: &WalkProfile, max_s: Secs, to_here: bool) -> Arc<Reach> {
        self.reach_one(ep, profile, max_s, to_here, false).0
    }

    fn pair_inner(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        reach: Secs,
        far: Secs,
        to_here: bool,
        warm: bool,
    ) -> (Arc<Reach>, Arc<Reach>, usize) {
        if far <= reach {
            let (r, n) = self.reach_one(ep, profile, reach, to_here, warm);
            return (r.clone(), r, n);
        }
        let (k_near, k_far) = (reach_key(ep, profile, reach, to_here), reach_key(ep, profile, far, to_here));
        let (hit_n, hit_f) = {
            let mut c = self.reaches.lock();
            (c.get(&k_near, warm), c.get(&k_far, warm))
        };
        match (hit_n, hit_f) {
            (Some(rn), Some(rf)) => (rn, rf, 0),
            (Some(rn), None) => {
                let (rf, n) = self.reach_one(ep, profile, far, to_here, warm);
                (rn, rf, n)
            }
            (None, Some(rf)) => {
                let (rn, n) = self.reach_one(ep, profile, reach, to_here, warm);
                (rn, rf, n)
            }
            (None, None) => {
                let (search, best, near_far, end) = self.reach_ends(ep, profile, far, to_here);
                let (rn, rf) = self.reach_now_pair(ep, &search, best, &near_far, &end, reach, far);
                let (rn, rf) = (Arc::new(Reach { end: end.clone(), ..rn }), Arc::new(Reach { end, ..rf }));
                let mut c = self.reaches.lock();
                c.store(k_near, rn.clone(), warm);
                c.store(k_far, rf.clone(), warm);
                (rn, rf, 2)
            }
        }
    }

    pub fn reach_pair(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        reach: Secs,
        far: Secs,
        to_here: bool,
    ) -> (Arc<Reach>, Arc<Reach>) {
        let (rn, rf, _) = self.pair_inner(ep, profile, reach, far, to_here, false);
        (rn, rf)
    }
    pub fn warm_pair(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> usize {
        if self.walk.is_none() {
            0
        } else {
            self.pair_inner(ep, profile, reach, far, to_here, true).2
        }
    }

    fn reach_ends(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        max_s: Secs,
        to_here: bool,
    ) -> (WalkProfile, FxHashMap<StopIdx, Secs>, Vec<StopIdx>, End) {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let best: FxHashMap<StopIdx, Secs> = ep
            .station
            .map(|st| self.tt.stations[st as usize].stops.iter().map(|&s| (s, 0)).collect())
            .unwrap_or_default();
        let (radius, mut near) = (max_s as f32 * search.speed_mps, Vec::new());
        self.stop_grid.around(ep.pos, radius, |s| {
            if !best.contains_key(&s) && self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius {
                near.push(s);
            }
        });
        let end = match (ep.station, self.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, ep.pos, &search),
            (None, Some(walk)) => End::place(walk, ep.pos, &search),
            _ => End::exact(ep.pos, None),
        };
        (search, best, near, end)
    }

    fn reach_now_from(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        best: FxHashMap<StopIdx, Secs>,
        near: &[StopIdx],
        end: &End,
        max_s: Secs,
    ) -> Reach {
        let (mut idx, mut targets) = (Vec::new(), Vec::new());
        let costs = if let (Some(walk), false) = (self.walk.as_ref(), end.joins.is_empty()) {
            for (i, &s) in near.iter().enumerate() {
                if let Some(snap) = self.snap(s) {
                    idx.push(i);
                    targets.push(snap);
                }
            }
            ends::reach_costs(walk, end, &targets, profile, max_s as f32, (max_s - ACCESS_BUFFER_S).max(0) as f32)
        } else {
            Vec::new()
        };
        self.finish_reach(ep, profile, best, near, end, &idx, costs, max_s)
    }

    #[allow(clippy::too_many_arguments)]
    fn reach_now_pair(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        best: FxHashMap<StopIdx, Secs>,
        near_far: &[StopIdx],
        end: &End,
        reach: Secs,
        far: Secs,
    ) -> (Reach, Reach) {
        let radius_near = reach as f32 * profile.speed_mps;
        let near_short: Vec<StopIdx> = near_far
            .iter()
            .copied()
            .filter(|&s| self.tt.stops[s as usize].pos.dist_m(&ep.pos) <= radius_near)
            .collect();
        let Some(walk) = self.walk.as_ref().filter(|_| !end.joins.is_empty()) else {
            return (
                self.finish_reach(ep, profile, best.clone(), &near_short, end, &[], Vec::new(), reach),
                self.finish_reach(ep, profile, best, near_far, end, &[], Vec::new(), far),
            );
        };
        let (mut idx_far, mut targets_far) = (Vec::with_capacity(near_far.len()), Vec::with_capacity(near_far.len()));
        let (mut idx_short, mut targets_short, mut short_in_far, mut si) = (Vec::new(), Vec::new(), Vec::new(), 0usize);
        for (i, &s) in near_far.iter().enumerate() {
            let is_short = near_short.get(si) == Some(&s);
            if let Some(snap) = self.snap(s) {
                let k = targets_far.len();
                idx_far.push(i);
                targets_far.push(snap);
                if is_short {
                    idx_short.push(si);
                    targets_short.push(snap);
                    short_in_far.push(k);
                }
            }
            si += is_short as usize;
        }
        let src: Vec<_> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let raw_far = walk.many_to_many_raw(&src, &targets_far, profile, far as f32);
        let raw_short: Vec<_> = short_in_far.iter().map(|&k| raw_far[k]).collect();
        let pick = |targets: &[Snap],
                    raw: &[Option<(usize, WalkCost, f32)>],
                    limit_s: f32|
         -> Vec<Option<(WalkCost, usize)>> {
            let speed = profile.speed_mps.max(0.05);
            let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
            let mut out: Vec<_> = raw
                .iter()
                .enumerate()
                .map(|(i, r)| {
                    let (k, c, _) = (*r)?;
                    let c = WalkCost { var_m: c.var_m + targets[i].dist_m, fix_s: c.fix_s };
                    within(c).then_some((c, k))
                })
                .collect();
            let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
            if !left.is_empty() {
                let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
                for (j, r) in walk.quickest_many(&src, &sub, profile, limit_s).into_iter().enumerate() {
                    if let Some((k, c)) = r {
                        let c = WalkCost { var_m: c.var_m + sub[j].dist_m, fix_s: c.fix_s };
                        if within(c) {
                            out[left[j]] = Some((c, k));
                        }
                    }
                }
            }
            out
        };
        let (costs_short, costs_far) = rayon::join(
            || pick(&targets_short, &raw_short, (reach - ACCESS_BUFFER_S).max(0) as f32),
            || pick(&targets_far, &raw_far, (far - ACCESS_BUFFER_S).max(0) as f32),
        );
        (
            self.finish_reach(ep, profile, best.clone(), &near_short, end, &idx_short, costs_short, reach),
            self.finish_reach(ep, profile, best, near_far, end, &idx_far, costs_far, far),
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn finish_reach(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        mut best: FxHashMap<StopIdx, Secs>,
        near: &[StopIdx],
        end: &End,
        idx: &[usize],
        costs: Vec<Option<(WalkCost, usize)>>,
        max_s: Secs,
    ) -> Reach {
        let (speed, mut routed) = (profile.speed_mps, vec![false; near.len()]);
        for (k, c) in costs.into_iter().enumerate() {
            if let Some((c, _)) = c {
                let (i, secs) = (idx[k], walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                routed[i] = true;
                if secs <= max_s {
                    best.insert(near[i], secs);
                }
            }
        }
        let have_network = !end.joins.is_empty();
        for (i, &s) in near.iter().enumerate() {
            let d = self.tt.stops[s as usize].pos.dist_m(&ep.pos);
            if routed[i] || (have_network && (self.link(s).is_some() || d > 250.0)) {
                continue;
            }
            let secs = (d * 1.35 / speed).ceil() as Secs + ACCESS_BUFFER_S;
            if secs <= max_s {
                best.insert(s, secs);
            }
        }
        let mut stops: Vec<_> = best.into_iter().collect();
        stops.sort_unstable();
        Reach { stops, end: End::default() }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(n: i32) -> ReachKey {
        ReachKey {
            pos: LatLon { lat: 469_490_000 + n, lon: 74_391_000 },
            station: None,
            name: "Pinned location".into(),
            profile: crate::plan::profile_from(&wire::PlanOptions::default()),
            max_s: 1200,
            to_here: false,
        }
    }
    fn reach(n: u32) -> Arc<Reach> {
        Arc::new(Reach { stops: vec![(n, 60)], end: End::default() })
    }

    #[test]
    fn address_coordinate_clamped_to_area() {
        let (tt, mut raw, house) = (
            Timetable { feed_version: "test-feed".into(), ..Default::default() },
            kante_search::RawData::default(),
            LatLon::from_deg(46.94818, 7.44850),
        );
        raw.add_addr("Kramgasse", "49", "3011", "Bern", house);
        let ix = kante_search::build_from_raw(&tt, &raw);
        let id = ix.reverse(house).expect("the house").id;
        let mut app = App::bare(tt);
        app.search = Some(ix);
        let at = |lat: f64, lon: f64| {
            app.resolve(&wire::PlaceRef { id: Some(id.clone()), lat: Some(lat), lon: Some(lon), ..Default::default() })
                .unwrap()
                .pos
        };
        assert_eq!(at(46.95, 7.44), LatLon::from_deg(46.95, 7.44));
        for (lat, lon) in
            [(f64::NAN, 7.44), (46.95, f64::INFINITY), (1e300, 1e300), (-214.7, 7.44), (46.95, 25.0), (0.0, 0.0)]
        {
            assert_eq!(at(lat, lon), house, "{lat},{lon}");
        }
        let far: wire::PlaceRef = pb::PlaceRef {
            id: Some(id),
            pos: Some(pb::Coord { lat_e7: i32::MAX, lon_e7: i32::MIN }),
            ..Default::default()
        }
        .into();
        assert_eq!(app.resolve(&far).unwrap().pos, house);
    }

    #[test]
    fn reach_cache_eviction_and_warm() {
        let (mut c, r) = (ReachCache::default(), reach(1));
        c.store(key(1), r.clone(), false);
        assert!(Arc::ptr_eq(&c.get(&key(1), false).unwrap(), &r));
        assert!(c.get(&key(2), false).is_none());
        c.store(key(10), r.clone(), true);
        for n in 0..REACHES_KEPT as i32 + 1 {
            c.store(key(100 + n), reach(n as u32), false);
        }
        assert!(Arc::ptr_eq(&c.get(&key(10), false).unwrap(), &r));
        assert!(c.get(&key(100), false).is_none() && c.get(&key(101), false).is_some());
    }
}
