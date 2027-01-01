//! The data an answer is made from (`App`), place/quay builders, and cached stop-reach searches.

use crate::places::Places;
use crate::{pb, wire};
use kante_core::geo::{grid::FrozenGrid, BBox, CellGrid, LatLon};
use kante_core::{time::Secs, *};
use kante_link::ends::{self, End};
use kante_raptor::Router;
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
    /// When each feed's data is from (`FeedState::as_of`).
    pub siri_at: Option<i64>,
    pub gtfs_at: Option<i64>,
}

pub struct StopLinks {
    pub links: kante_core::flat::Arr<FlatStopLink>,
    pub side_strings: kante_core::flat::Strs,
}
impl StopLinks {
    #[inline]
    pub fn get(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.get(s as usize).filter(|l| l.matched != LinkMatch::None)
    }
    #[inline]
    pub fn side_street(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_street as usize).unwrap_or("")
    }
    #[inline]
    pub fn side_place(&self, l: &FlatStopLink) -> &str {
        self.side_strings.get(l.side_place as usize).unwrap_or("")
    }
}

pub struct App {
    pub tt: Arc<Timetable>,
    pub router: Router,
    pub walk: Option<WalkRouter>,
    /// `None`: all of the data is loaded. Else see `Ground`: an answer made while it is `short` is not to be used.
    pub ground: Option<Arc<Ground>>,
    pub links: Option<StopLinks>,
    pub fp_normal: Footpaths,
    pub fp_step_free: Footpaths,
    pub fp_few: Footpaths,
    pub search: Option<Box<dyn Places>>,
    pub stop_grid: PointGrid,
    ids: Ids,
    pub station_norm: std::sync::OnceLock<Vec<String>>,
    pub live: RwLock<LiveState>,
    pub profiles: RwLock<crate::profiles::Profiles>,
    pub occupancy: RwLock<Arc<crate::occupancy::Forecast>>,
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub doors: Option<kante_link::doors::DoorIndex>,
    pub shapes: Option<kante_shapes::Shapes>,
    pub stations: Option<crate::stations::Stations>,
    pub reaches: Mutex<ReachCache>,
    pub(crate) walk_cache: Mutex<WalkCache>,
    pub last_time: std::sync::OnceLock<Secs>,
    /// How much longer a walk without a way on the map is said to take than its length would (1: as long). For an app without its map, not on a server.
    pub guess: f32,
}

/// The timetable's stations and stops in the order of their ids, built lazily on first lookup.
struct Ids {
    with_sloids: bool,
    stations: std::sync::OnceLock<Vec<StationIdx>>,
    stops: std::sync::OnceLock<Vec<StopIdx>>,
    sloids: std::sync::OnceLock<Vec<StopIdx>>,
}
impl Ids {
    fn new(with_sloids: bool) -> Ids {
        Ids {
            with_sloids,
            stations: std::sync::OnceLock::new(),
            stops: std::sync::OnceLock::new(),
            sloids: std::sync::OnceLock::new(),
        }
    }
    fn sorted<'a>(all: impl Iterator<Item = u32>, id: impl Fn(u32) -> &'a str) -> Vec<u32> {
        let mut v: Vec<u32> = all.collect();
        v.sort_unstable_by_key(|&i| (id(i), i));
        v
    }
    fn stations(&self, tt: &Timetable) -> &[StationIdx] {
        self.stations.get_or_init(|| Self::sorted(0..tt.stations.len() as u32, |s| &tt.stations[s as usize].gtfs_id))
    }
    fn stops(&self, tt: &Timetable) -> &[StopIdx] {
        self.stops.get_or_init(|| Self::sorted(0..tt.stops.len() as u32, |s| &tt.stops[s as usize].gtfs_id))
    }
    fn sloids(&self, tt: &Timetable) -> &[StopIdx] {
        self.sloids.get_or_init(|| {
            if !self.with_sloids {
                return Vec::new();
            }
            let sloid = |s: u32| tt.stops[s as usize].sloid.as_str();
            Self::sorted((0..tt.stops.len() as u32).filter(|&s| !sloid(s).is_empty()), sloid)
        })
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
    pub via: FxHashMap<StopIdx, &'static str>,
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
    ReachKey {
        pos: ep.pos,
        station: ep.station,
        name: ep.place.name.clone(),
        profile: WalkProfile { at: None, ..*profile },
        max_s,
        to_here,
    }
}

const REACHES_KEPT: usize = 128;
const WARM_PER_KEY: usize = 4;

#[derive(PartialEq, Clone)]
struct LazyKey {
    pos: LatLon,
    station: Option<StationIdx>,
    name: String,
    profile: WalkProfile,
    to_here: bool,
}

#[derive(PartialEq, Clone)]
pub(crate) struct WalkCacheKey {
    pub kind: u8,
    pub from_pos: LatLon,
    pub from_stop: Option<StopIdx>,
    pub from_name: String,
    pub to_pos: LatLon,
    pub to_stop: Option<StopIdx>,
    pub to_name: String,
    pub profile: WalkProfile,
    pub limit: Option<u32>,
}

#[derive(Default)]
pub(crate) struct WalkCache {
    kept: VecDeque<(WalkCacheKey, Arc<[u32]>, Option<Arc<[u32]>>, wire::WalkOut)>,
}

impl WalkCache {
    pub(crate) fn get(&mut self, key: &WalkCacheKey, closed: &[u32]) -> Option<wire::WalkOut> {
        let i = self.kept.iter().rposition(|(k, c, deps, _)| {
            k == key && (**c == *closed || deps.as_deref().is_some_and(|d| alike(c, closed, d)))
        })?;
        let hit = self.kept.remove(i)?;
        let out = hit.3.clone();
        self.kept.push_back(hit);
        Some(out)
    }
    pub(crate) fn put(
        &mut self,
        key: WalkCacheKey,
        closed: Arc<[u32]>,
        deps: Option<Arc<[u32]>>,
        val: wire::WalkOut,
    ) {
        if let Some(i) = self.kept.iter().position(|(k, c, _, _)| *k == key && *c == closed) {
            self.kept.remove(i);
        }
        if self.kept.len() >= 128 {
            self.kept.pop_front();
        }
        self.kept.push_back((key, closed, deps, val));
    }
    pub(crate) fn clear(&mut self) {
        self.kept.clear();
    }
}

#[derive(Clone)]
struct LazyCached {
    end: End,
    r_init: Secs,
    far: Secs,
    deps: Option<Arc<[u32]>>,
    cands: Arc<[(StopIdx, Secs, f32)]>,
    cand_lb: Arc<FxHashMap<StopIdx, Secs>>,
    exact: FxHashMap<StopIdx, Option<Secs>>,
    verified_up_to: FxHashMap<StopIdx, Secs>,
}

#[derive(Default)]
pub struct ReachCache {
    kept: VecDeque<(ReachKey, Arc<[u32]>, Arc<Reach>)>,
    deps: VecDeque<(ReachKey, Arc<[u32]>)>,
    warm: Vec<Warm>,
    lazy: VecDeque<(LazyKey, Arc<[u32]>, LazyCached)>,
}
struct Warm {
    key: ReachKey,
    closed: Arc<[u32]>,
    deps: Arc<[u32]>,
    reach: Arc<Reach>,
}

fn alike(a: &[u32], b: &[u32], deps: &[u32]) -> bool {
    deps.iter().all(|h| a.binary_search(h).is_ok() == b.binary_search(h).is_ok())
}
fn push_lru<T>(q: &mut VecDeque<T>, v: T) {
    if q.len() >= REACHES_KEPT {
        q.pop_front();
    }
    q.push_back(v);
}

impl ReachCache {
    fn get(&mut self, key: &ReachKey, closed: &[u32], deps: Option<&[u32]>) -> Option<Arc<Reach>> {
        if let Some(i) = self
            .kept
            .iter()
            .rposition(|(k, c, _)| k == key && (**c == *closed || deps.is_some_and(|d| alike(c, closed, d))))
        {
            let hit = self.kept.remove(i)?;
            let r = hit.2.clone();
            self.kept.push_back(hit);
            return Some(r);
        }
        self.warm.iter().find(|w| w.key == *key && alike(&w.closed, closed, &w.deps)).map(|w| w.reach.clone())
    }
    fn warm_for(&self, key: &ReachKey, closed: &[u32]) -> bool {
        self.warm.iter().any(|w| w.key == *key && alike(&w.closed, closed, &w.deps))
    }
    pub fn warm_size(&self) -> (usize, usize) {
        use std::mem::size_of;
        let bytes = self.warm.iter().map(|w| {
            let r = &w.reach;
            size_of::<Reach>()
                + (w.closed.len() + w.deps.len()) * 4
                + r.stops.capacity() * size_of::<(StopIdx, Secs)>()
                + r.end.joins.capacity() * size_of::<ends::Join>()
                + r.via.capacity() * (size_of::<(StopIdx, &str)>() + 1)
        });
        (self.warm.len(), bytes.sum())
    }
    fn put_warm(&mut self, key: ReachKey, closed: Arc<[u32]>, deps: Arc<[u32]>, reach: Arc<Reach>) {
        if self.warm.iter().filter(|w| w.key == key).count() >= WARM_PER_KEY {
            if let Some(i) = self.warm.iter().position(|w| w.key == key) {
                self.warm.remove(i);
            }
        }
        self.warm.push(Warm { key, closed, deps, reach });
    }
    fn deps(&self, key: &ReachKey) -> Option<Arc<[u32]>> {
        self.warm
            .iter()
            .find(|w| w.key == *key)
            .map(|w| &w.deps)
            .or_else(|| self.deps.iter().find(|(k, _)| k == key).map(|(_, d)| d))
            .cloned()
    }
    fn put_deps(&mut self, key: ReachKey, deps: Arc<[u32]>) {
        match self.deps.iter_mut().find(|(k, _)| *k == key) {
            Some((_, d)) => *d = deps,
            None => push_lru(&mut self.deps, (key, deps)),
        }
    }
    fn put(&mut self, key: ReachKey, closed: Arc<[u32]>, r: Arc<Reach>) {
        if let Some(i) = self.kept.iter().position(|(k, c, _)| *k == key && *c == closed) {
            self.kept.remove(i);
        }
        push_lru(&mut self.kept, (key, closed, r));
    }
    fn get_lazy(&mut self, key: &LazyKey, closed: &[u32]) -> Option<LazyCached> {
        let i = self.lazy.iter().rposition(|(k, c, entry)| {
            k == key && (**c == *closed || entry.deps.as_deref().is_some_and(|d| alike(c, closed, d)))
        })?;
        let hit = self.lazy.remove(i)?;
        let out = hit.2.clone();
        self.lazy.push_back(hit);
        Some(out)
    }
    fn put_lazy(&mut self, key: LazyKey, closed: Arc<[u32]>, entry: LazyCached) {
        if let Some(i) = self.lazy.iter().position(|(k, c, _)| *k == key && *c == closed) {
            self.lazy.remove(i);
        }
        push_lru(&mut self.lazy, (key, closed, entry));
    }
    fn lookup(&mut self, key: &ReachKey, closed: &[u32], warm: bool) -> (Option<Arc<Reach>>, Option<Arc<[u32]>>) {
        let d = self.deps(key);
        let hit = if warm {
            self.warm_for(key, closed).then(|| self.get(key, closed, None).unwrap())
        } else {
            self.get(key, closed, None).or_else(|| d.as_deref().and_then(|d| self.get(key, closed, Some(d))))
        };
        (hit, d)
    }
    fn store(
        &mut self,
        key: ReachKey,
        closed: Arc<[u32]>,
        deps: Arc<[u32]>,
        r: Arc<Reach>,
        put_deps: bool,
        warm: bool,
    ) {
        if warm {
            self.put_warm(key, closed, deps, r);
        } else {
            if put_deps {
                self.put_deps(key.clone(), deps);
            }
            self.put(key, closed, r);
        }
    }
}

pub const ACCESS_BUFFER_S: Secs = 30;
const AHEAD_M: f32 = 1500.0;
const SIDE_WORDS: [&str; 8] =
    ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
const SIDE_COMPASS: [pb::Compass; 8] = [
    pb::Compass::N,
    pb::Compass::Ne,
    pb::Compass::E,
    pb::Compass::Se,
    pb::Compass::S,
    pb::Compass::Sw,
    pb::Compass::W,
    pb::Compass::Nw,
];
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
    /// Stations and rides alone: no walking network, places or live data yet.
    pub fn new(tt: Arc<Timetable>, router: Router, with_sloids: bool) -> App {
        App {
            router,
            walk: None,
            ground: None,
            links: None,
            search: None,
            doors: None,
            shapes: None,
            stations: Some(crate::stations::Stations::default()),
            fp_normal: Footpaths::default(),
            fp_step_free: Footpaths::default(),
            fp_few: Footpaths::default(),
            stop_grid: PointGrid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 250.0),
            ids: Ids::new(with_sloids),
            station_norm: std::sync::OnceLock::new(),
            live: RwLock::new(LiveState { view: None, meta: Default::default(), siri_at: None, gtfs_at: None }),
            profiles: Default::default(),
            occupancy: Default::default(),
            walk_bbox: BBox::from_deg(0.0, 0.0, 0.0, 0.0),
            walks_abroad: false,
            reaches: Default::default(),
            walk_cache: Default::default(),
            last_time: Default::default(),
            guess: 1.0,
            tt,
        }
    }

    /// For tests: a timetable alone.
    pub fn bare(tt: Timetable) -> App {
        let tt = Arc::new(tt);
        let mut app = Self::new(tt.clone(), Router::new(tt), false);
        app.stations = None;
        app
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
    pub fn station_norm(&self) -> &[String] {
        self.station_norm.get_or_init(|| self.tt.stations.iter().map(|s| text::normalize(&s.name)).collect())
    }
    pub fn quays_of(&self, id: &str) -> Vec<StopIdx> {
        let known = Ids::find(self.ids.sloids(&self.tt), id, |s| &self.tt.stops[s as usize].sloid);
        if known.is_empty() {
            self.stop_by_id(id).into_iter().collect()
        } else {
            known.to_vec()
        }
    }
    pub fn stop_by_id(&self, id: &str) -> Option<StopIdx> {
        Ids::find(self.ids.stops(&self.tt), id, |s| &self.tt.stops[s as usize].gtfs_id).last().copied()
    }
    pub fn station_by_id(&self, id: &str) -> Option<StationIdx> {
        Ids::find(self.ids.stations(&self.tt), id, |s| &self.tt.stations[s as usize].gtfs_id).last().copied()
    }
    pub fn live_view(&self) -> Option<Arc<dyn LiveView>> {
        self.live.read().view.clone()
    }
    pub fn footpaths_for(&self, p: &WalkProfile) -> &Footpaths {
        let (paths, name) = match p.stairs {
            StairsPref::Never => (&self.fp_step_free, "step-free"),
            StairsPref::Ok if p.escalators && !p.wheelchair => return &self.fp_normal,
            _ => (&self.fp_few, "few"),
        };
        let Some(ground) = self.ground.as_ref().filter(|_| paths.off.is_empty()) else { return paths };
        ground.want(format!("footpaths/{name}"));
        &self.fp_normal
    }
    pub fn link(&self, s: StopIdx) -> Option<&FlatStopLink> {
        self.links.as_ref().and_then(|l| l.get(s))
    }
    /// Where a boarding point joins the walking network.
    pub fn snap(&self, s: StopIdx) -> Option<Snap> {
        let snap = self.link(s)?.snap();
        if snap.edge == u32::MAX || snap.edge == kante_walk::NO_EDGE {
            return None;
        }
        Some(snap)
    }
    pub fn clear_walk_cache(&self) {
        self.walk_cache.lock().clear();
    }
    pub fn short(&self) -> bool {
        self.ground.as_ref().is_some_and(|g| g.short())
    }
    /// Has a part of the map that is about to be needed loaded at once, not piece by piece.
    pub fn ahead(&self, area: BBox) {
        if let Some(g) = &self.ground {
            g.covers_walk(&area);
        }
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
        let link = self.link(s);
        let side = link.and_then(|l| {
            let links = self.links.as_ref()?;
            if l.side_side > 7 || l.side_ref_kind > 2 || (noun == pb::QuayNoun::Track && !stop.label.is_empty()) {
                return None;
            }
            let (of, generic) = match l.side_ref_kind {
                0 => (pb::SideOf::Road, "the road"),
                1 => (pb::SideOf::TramTrack, "the tram tracks"),
                _ => (pb::SideOf::RailTrack, "the tracks"),
            };
            let (word, street, place) = (SIDE_WORDS[l.side_side as usize], links.side_street(l), links.side_place(l));
            let text = if !street.is_empty() {
                format!("{word} side of {street}")
            } else if !place.is_empty() {
                format!("on {place}, {word} side of {generic}")
            } else {
                format!("{word} side of {generic}")
            };
            Some(pb::QuaySide {
                street: if street.is_empty() { place } else { street }.to_string(),
                side: SIDE_COMPASS[l.side_side as usize] as i32,
                of: of as i32,
                text,
            })
        });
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
            level: link.and_then(|l| level_f(kante_walk::told_level(stop.pos, l.level))),
            side,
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
                if let Some(hit) = self
                    .search
                    .as_ref()
                    .and_then(|s| s.resolve(id, r.lat.zip(r.lon).map(|(a, b)| LatLon::from_deg(a, b))))
                {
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
        let tag = rev.as_ref().map(|h| h.tag.clone()).filter(|t| !t.is_empty());
        let place = pb::Place {
            id: format!("coord:{lat:.6},{lon:.6}"),
            kind: pb::PlaceKind::Coord as i32,
            name,
            detail: rev.map(|h| h.detail).filter(|d| !d.is_empty()),
            pos: Some(wire::ll(lat, lon)),
            tag,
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
            info: hit.info.as_deref().cloned().map(Into::into),
            prominence: hit.prominence.map(u32::from),
            tag: opt(&hit.tag),
        }
    }

    pub fn place_end(&self, pos: LatLon, profile: &WalkProfile, name: Option<&str>) -> End {
        match self.walk.as_ref() {
            Some(walk) => End::place_at(walk, self.doors.as_ref(), pos, profile, name),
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
        let (key, closed) = (
            reach_key(ep, profile, max_s, to_here),
            self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at)),
        );
        let (hit, deps) = self.reaches.lock().lookup(&key, &closed, warm);
        if let Some(r) = hit {
            return (r, 0);
        }
        let (had, (search, best, near, end)) = (deps.is_some(), self.reach_ends(ep, profile, max_s, to_here));
        let (r, found) = match deps {
            Some(d) => {
                (Arc::new(Reach { end: end.clone(), ..self.reach_now_from(ep, &search, best, &near, &end, max_s) }), d)
            }
            None => {
                let (r, found) = rayon::join(
                    || self.reach_now_from(ep, &search, best, &near, &end, max_s),
                    || self.reach_hours_from(&search, &near, &end, max_s),
                );
                (Arc::new(Reach { end, ..r }), found.into())
            }
        };
        // (one that passed what is not loaded yet is no good)
        if !self.short() {
            self.reaches.lock().store(key, closed, found, r.clone(), !had, warm);
        }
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
        let closed = self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let ((hit_n, d_near), (hit_f, d_far)) = {
            let mut c = self.reaches.lock();
            (c.lookup(&k_near, &closed, warm), c.lookup(&k_far, &closed, warm))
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
                let ((rn, rf), found) = rayon::join(
                    || self.reach_now_pair(ep, &search, best, &near_far, &end, reach, far),
                    || {
                        (d_near.is_none() || d_far.is_none())
                            .then(|| self.reach_hours_from(&search, &near_far, &end, far))
                    },
                );
                let found: Option<Arc<[u32]>> = found.map(Into::into);
                let (deps_n, deps_f) = (
                    d_near.or_else(|| found.clone()).unwrap_or_else(|| Arc::from([])),
                    d_far.or(found).unwrap_or_else(|| Arc::from([])),
                );
                let (rn, rf) = (Arc::new(Reach { end: end.clone(), ..rn }), Arc::new(Reach { end, ..rf }));
                if !self.short() {
                    let mut c = self.reaches.lock();
                    c.store(k_near, closed.clone(), deps_n, rn.clone(), true, warm);
                    c.store(k_far, closed, deps_f, rf.clone(), true, warm);
                }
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
        self.ahead(BBox::around(ep.pos, radius.min(AHEAD_M)));
        let end = match (ep.station, self.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, self.doors.as_ref(), ep.pos, &search),
            (None, Some(walk)) => {
                End::place_at(walk, self.doors.as_ref(), ep.pos, &search, Some(ep.place.name.as_str()))
            }
            _ => End::exact(ep.pos, None),
        };
        (search, best, near, end)
    }

    fn reach_hours_from(&self, profile: &WalkProfile, near: &[StopIdx], end: &End, max_s: Secs) -> Vec<u32> {
        let Some(walk) = self.walk.as_ref() else { return Vec::new() };
        let froms: Vec<_> = end.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect();
        let targets: Vec<_> = near.iter().filter_map(|&s| self.snap(s)).collect();
        walk.hours_within(&froms, &targets, profile, max_s as f32)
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
        let mut doubts: Vec<u8> = end.joins.iter().map(|j| j.doubt).collect();
        doubts.sort_unstable();
        doubts.dedup();
        let index0: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == doubts[0]).collect();
        let src0: Vec<_> =
            index0.iter().map(|&k| (end.joins[k].snap, end.joins[k].extra_m, end.joins[k].pen_s)).collect();
        let raw0_far = walk.many_to_many_raw(&src0, &targets_far, profile, far as f32);
        let raw0_short: Vec<_> = short_in_far.iter().map(|&k| raw0_far[k]).collect();
        let (costs_short, costs_far) = rayon::join(
            || {
                finish_reach_from_raw0(
                    walk,
                    end,
                    &doubts,
                    &index0,
                    &src0,
                    &targets_short,
                    &raw0_short,
                    profile,
                    reach as f32,
                    (reach - ACCESS_BUFFER_S).max(0) as f32,
                )
            },
            || {
                finish_reach_from_raw0(
                    walk,
                    end,
                    &doubts,
                    &index0,
                    &src0,
                    &targets_far,
                    &raw0_far,
                    profile,
                    far as f32,
                    (far - ACCESS_BUFFER_S).max(0) as f32,
                )
            },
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
        let mut via: FxHashMap<StopIdx, &'static str> = best.keys().map(|&s| (s, "station")).collect();
        for (k, c) in costs.into_iter().enumerate() {
            if let Some((c, j)) = c {
                let (i, secs) = (idx[k], walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                routed[i] = true;
                if secs <= max_s {
                    best.insert(near[i], secs);
                    via.insert(near[i], if end.joins[j].door.is_some() { "door" } else { "point" });
                }
            }
        }
        let have_network = !end.joins.is_empty();
        for (i, &s) in near.iter().enumerate() {
            let d = self.tt.stops[s as usize].pos.dist_m(&ep.pos);
            if routed[i] || (have_network && (self.link(s).is_some() || d > 250.0)) {
                continue;
            }
            let secs = (d * 1.35 * self.guess / speed).ceil() as Secs + ACCESS_BUFFER_S;
            if secs <= max_s {
                best.insert(s, secs);
                via.insert(s, "line");
            }
        }
        let mut stops: Vec<_> = best.into_iter().collect();
        stops.sort_unstable();
        Reach { stops, end: End::default(), via }
    }
}

#[allow(clippy::too_many_arguments)]
fn finish_reach_from_raw0(
    walk: &WalkRouter,
    end: &End,
    doubts: &[u8],
    index0: &[usize],
    src0: &[(Snap, f32, f32)],
    targets: &[Snap],
    raw0: &[Option<(usize, WalkCost, f32)>],
    profile: &WalkProfile,
    max_s: f32,
    limit_s: f32,
) -> Vec<Option<(WalkCost, usize)>> {
    use rayon::prelude::*;
    const PREFER_AT_MOST: usize = 8;
    let speed = profile.speed_mps.max(0.05);
    let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
    let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
    let (mut out, mut won_by) = (vec![None; targets.len()], vec![None; targets.len()]);
    for (i, r) in raw0.iter().enumerate() {
        if let Some((k, c, _)) = *r {
            won_by[i] = Some(k);
            let c = with_target(c, &targets[i]);
            if within(c) {
                out[i] = Some((c, index0[k]));
            }
        }
    }
    let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
    if !left.is_empty() {
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        let quick: Vec<_> = walk
            .quickest_many(src0, &sub, profile, limit_s)
            .into_iter()
            .enumerate()
            .filter_map(|(j, r)| {
                let (k, c) = r?;
                let c = with_target(c, &sub[j]);
                within(c).then_some((left[j], c, k))
            })
            .collect();
        let pref: Vec<usize> = quick.iter().map(|q| q.0).filter(|&i| won_by[i].is_some()).collect();
        let mut best: Vec<Option<(f32, WalkCost, usize)>> = vec![None; pref.len()];
        if !pref.is_empty() && src0.len() > 1 {
            let mut ks: Vec<usize> = (0..src0.len()).collect();
            ks.sort_by(|&x, &y| src0[x].1.total_cmp(&src0[y].1).then(x.cmp(&y)));
            ks.truncate(PREFER_AT_MOST);
            ks.sort_unstable();
            let runs: Vec<_> = ks
                .par_iter()
                .map(|&k| {
                    let idxs: Vec<usize> =
                        pref.iter().enumerate().filter(|&(_, &i)| won_by[i] != Some(k)).map(|(j, _)| j).collect();
                    let sub_k: Vec<Snap> = idxs.iter().map(|&j| targets[pref[j]]).collect();
                    let run = if idxs.is_empty() {
                        Vec::new()
                    } else {
                        walk.many_to_many_raw(std::slice::from_ref(&src0[k]), &sub_k, profile, max_s)
                    };
                    (idxs, run)
                })
                .collect();
            for (k, (idxs, run)) in ks.into_iter().zip(runs) {
                for (j, r) in idxs.into_iter().zip(run) {
                    if let Some((_, c, gen)) = r {
                        let c = with_target(c, &targets[pref[j]]);
                        if within(c) && best[j].is_none_or(|b| gen < b.0) {
                            best[j] = Some((gen, c, k));
                        }
                    }
                }
            }
        }
        for (i, c, k) in quick {
            let (c, k) = pref.iter().position(|&p| p == i).and_then(|j| best[j]).map(|b| (b.1, b.2)).unwrap_or((c, k));
            out[i] = Some((c, index0[k]));
        }
    }
    for &lv in &doubts[1..] {
        let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
        if left.is_empty() {
            break;
        }
        let lv_index: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == lv).collect();
        let lv_end = End { joins: lv_index.iter().map(|&k| end.joins[k]).collect(), ..end.clone() };
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        for (j, r) in ends::reach_costs(walk, &lv_end, &sub, profile, max_s, limit_s).into_iter().enumerate() {
            out[left[j]] = r.map(|(c, k)| (c, lv_index[k]));
        }
    }
    out
}

/// Admissible lower bound on walking seconds (including `ACCESS_BUFFER_S`) from `end` to `snap`.
fn walk_lb_secs(end: &End, snap: &Snap, profile: &WalkProfile, lifts: &(f32, Vec<f32>)) -> Secs {
    let speed = profile.speed_mps.max(0.05);
    let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
    let slack = lifts.0 + 1.0;
    let (rate_l, save) = if profile.lifts {
        (plain.min(LIFT_S / slack), lifts.1.iter().map(|r| (plain * r - LIFT_S).max(0.0)).sum::<f32>())
    } else {
        (plain, 0.0)
    };
    let mut best_s = f32::INFINITY;
    for j in &end.joins {
        let d = j.snap.pos.dist_m(&snap.pos);
        let graph_s = (rate_l * d).max(plain * d - save);
        let tot = graph_s + (j.extra_m + snap.dist_m) / speed;
        if tot < best_s {
            best_s = tot;
        }
    }
    if !best_s.is_finite() {
        return Secs::MAX;
    }
    (best_s.floor().max(0.0) as Secs) + ACCESS_BUFFER_S
}

/// Exact single-target walk seconds matching `reach_costs` + `finish_reach_from_raw0`, using goal-directed A*.
fn exact_walk_one(
    walk: &WalkRouter,
    end: &End,
    target: &Snap,
    profile: &WalkProfile,
    max_s: Secs,
) -> Option<Secs> {
    const PREFER_AT_MOST: usize = 8;
    let speed = profile.speed_mps.max(0.05);
    let limit_s = (max_s - ACCESS_BUFFER_S).max(0) as f32;
    let with_target = |c: WalkCost| WalkCost { var_m: c.var_m + target.dist_m, fix_s: c.fix_s };
    let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;

    let mut doubts: Vec<u8> = end.joins.iter().map(|j| j.doubt).collect();
    doubts.sort_unstable();
    doubts.dedup();

    for lv in doubts {
        let src: Vec<(Snap, f32, f32)> = end
            .joins
            .iter()
            .filter(|j| j.doubt == lv)
            .map(|j| (j.snap, j.extra_m, j.pen_s))
            .collect();
        if src.is_empty() {
            continue;
        }
        let raw0 = walk.shortest_cost_one(&src, target, profile, max_s as f32, false);
        let won_by = raw0.map(|r| r.0);
        if let Some((_, c, _)) = raw0 {
            let c = with_target(c);
            if within(c) {
                return Some(walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
            }
        }
        // Fallback: quickest walk ignoring route-choice penalties, then check preferred single sources.
        let plain_src: Vec<(Snap, f32, f32)> = src.iter().map(|&(s, m, _)| (s, m, 0.0)).collect();
        let quick = walk.shortest_cost_one(&plain_src, target, profile, limit_s, true);
        if let Some((_, qc, _)) = quick {
            let qc = with_target(qc);
            if within(qc) {
                let mut best: Option<(f32, WalkCost)> = None;
                if won_by.is_some() && src.len() > 1 {
                    let mut ks: Vec<usize> = (0..src.len()).collect();
                    ks.sort_by(|&x, &y| src[x].1.total_cmp(&src[y].1).then(x.cmp(&y)));
                    ks.truncate(PREFER_AT_MOST);
                    ks.sort_unstable();
                    for k in ks {
                        if won_by == Some(k) {
                            continue;
                        }
                        if let Some((_, c, gen)) = walk.shortest_cost_one(&src[k..=k], target, profile, max_s as f32, false) {
                            let c = with_target(c);
                            if within(c) && best.is_none_or(|b| gen < b.0) {
                                best = Some((gen, c));
                            }
                        }
                    }
                }
                let chosen = best.map_or(qc, |b| b.1);
                return Some(walk_secs(chosen.var_m, chosen.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
            }
        }
    }
    None
}

/// Exact multi-target walk seconds for a tight cluster (e.g. platforms of one station), using
/// goal-directed cluster A* so all platforms are verified in one corridor pass without 360° Dijkstra.
fn exact_walk_cluster(
    walk: &WalkRouter,
    end: &End,
    targets: &[Snap],
    profile: &WalkProfile,
    max_s: Secs,
) -> Vec<Option<Secs>> {
    const PREFER_AT_MOST: usize = 8;
    let mut out = vec![None; targets.len()];
    if targets.is_empty() {
        return out;
    }
    if targets.len() == 1 {
        out[0] = exact_walk_one(walk, end, &targets[0], profile, max_s);
        return out;
    }
    let speed = profile.speed_mps.max(0.05);
    let limit_s = (max_s - ACCESS_BUFFER_S).max(0) as f32;
    let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
    let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;

    let mut doubts: Vec<u8> = end.joins.iter().map(|j| j.doubt).collect();
    doubts.sort_unstable();
    doubts.dedup();

    for lv in doubts {
        let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
        if left.is_empty() {
            break;
        }
        let src: Vec<(Snap, f32, f32)> = end
            .joins
            .iter()
            .filter(|j| j.doubt == lv)
            .map(|j| (j.snap, j.extra_m, j.pen_s))
            .collect();
        if src.is_empty() {
            continue;
        }
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        let raw0 = walk.shortest_cost_many(&src, &sub, profile, max_s as f32, false);
        let mut won_by = vec![None; sub.len()];
        let mut need_quick = Vec::new();
        for (j, r) in raw0.into_iter().enumerate() {
            if let Some((k, c, _)) = r {
                won_by[j] = Some(k);
                let c = with_target(c, &sub[j]);
                if within(c) {
                    out[left[j]] = Some(walk_secs(c.var_m, c.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                    continue;
                }
            }
            need_quick.push(j);
        }
        if !need_quick.is_empty() {
            let plain_src: Vec<(Snap, f32, f32)> = src.iter().map(|&(s, m, _)| (s, m, 0.0)).collect();
            let qsub: Vec<Snap> = need_quick.iter().map(|&j| sub[j]).collect();
            let quick = walk.shortest_cost_many(&plain_src, &qsub, profile, limit_s, true);
            let mut pref_js: Vec<(usize, WalkCost)> = Vec::new();
            for (qi, r) in quick.into_iter().enumerate() {
                if let Some((_, qc, _)) = r {
                    let j = need_quick[qi];
                    let qc = with_target(qc, &sub[j]);
                    if within(qc) {
                        if won_by[j].is_some() && src.len() > 1 {
                            pref_js.push((j, qc));
                        } else {
                            out[left[j]] = Some(walk_secs(qc.var_m, qc.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                        }
                    }
                }
            }
            if !pref_js.is_empty() {
                let mut best: Vec<Option<(f32, WalkCost)>> = vec![None; pref_js.len()];
                let mut ks: Vec<usize> = (0..src.len()).collect();
                ks.sort_by(|&x, &y| src[x].1.total_cmp(&src[y].1).then(x.cmp(&y)));
                ks.truncate(PREFER_AT_MOST);
                ks.sort_unstable();
                for k in ks {
                    let idxs: Vec<usize> =
                        pref_js.iter().enumerate().filter(|&(_, &(j, _))| won_by[j] != Some(k)).map(|(pi, _)| pi).collect();
                    if idxs.is_empty() {
                        continue;
                    }
                    let ksub: Vec<Snap> = idxs.iter().map(|&pi| sub[pref_js[pi].0]).collect();
                    for (pi, r) in idxs.into_iter().zip(walk.shortest_cost_many(&src[k..=k], &ksub, profile, max_s as f32, false)) {
                        if let Some((_, c, gen)) = r {
                            let c = with_target(c, &sub[pref_js[pi].0]);
                            if within(c) && best[pi].is_none_or(|b| gen < b.0) {
                                best[pi] = Some((gen, c));
                            }
                        }
                    }
                }
                for ((j, qc), b) in pref_js.into_iter().zip(best) {
                    let chosen = b.map_or(qc, |x| x.1);
                    out[left[j]] = Some(walk_secs(chosen.var_m, chosen.fix_s, speed).ceil() as Secs + ACCESS_BUFFER_S);
                }
            }
        }
    }
    out
}

/// Exact lower-bound-guided lazy access/egress reach around one endpoint.
/// Runs only a tiny local Dijkstra (`r_init`, 1-2 walk tiles) upfront, keeps exact admissible lower bounds
/// for all other stops up to `far`, and verifies only winning stops on demand via goal-directed A*.
pub struct LazyReach<'a> {
    app: &'a App,
    key: LazyKey,
    closed: Arc<[u32]>,
    pub end: End,
    search: WalkProfile,
    pub r_init: Secs,
    pub reach: Secs,
    pub far: Secs,
    base_best: FxHashMap<StopIdx, Secs>,
    /// `(stop, lb_secs, dist_m)` for all candidate stops within `far * speed` not in `base_best`.
    cands: Arc<[(StopIdx, Secs, f32)]>,
    cand_lb: Arc<FxHashMap<StopIdx, Secs>>,
    exact: FxHashMap<StopIdx, Option<Secs>>,
    verified_up_to: FxHashMap<StopIdx, Secs>,
    deps: Option<Arc<[u32]>>,
    end_complete: bool,
    dirty: bool,
}

impl<'a> LazyReach<'a> {
    pub fn new(
        app: &'a App,
        ep: &Endpoint,
        profile: &WalkProfile,
        reach: Secs,
        far: Secs,
        to_here: bool,
    ) -> LazyReach<'a> {
        let search = WalkProfile { backwards: to_here, ..*profile };
        let speed = search.speed_mps.max(0.05);
        let base_best: FxHashMap<StopIdx, Secs> = ep
            .station
            .map(|st| app.tt.stations[st as usize].stops.iter().map(|&s| (s, 0)).collect())
            .unwrap_or_default();
        let closed = app.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at));
        let key = LazyKey {
            pos: ep.pos,
            station: ep.station,
            name: ep.place.name.clone(),
            profile: WalkProfile { at: None, ..*profile },
            to_here,
        };

        let cached = app.reaches.lock().get_lazy(&key, &closed);
        if let Some(c) = cached {
            if c.far >= far && c.r_init > 0 {
                return LazyReach {
                    app,
                    key,
                    closed,
                    end: c.end,
                    search,
                    r_init: c.r_init,
                    reach,
                    far,
                    base_best,
                    cands: c.cands,
                    cand_lb: c.cand_lb,
                    exact: c.exact,
                    verified_up_to: c.verified_up_to,
                    deps: c.deps,
                    end_complete: true,
                    dirty: false,
                };
            }
        }

        // Collect all candidate stops within `far * speed`.
        let radius_far = far as f32 * speed;
        let mut near_all = Vec::new();
        let mut d_min = f32::INFINITY;
        app.stop_grid.around(ep.pos, radius_far, |s| {
            if !base_best.contains_key(&s) {
                let d = app.tt.stops[s as usize].pos.dist_m(&ep.pos);
                if d <= radius_far {
                    if d < d_min {
                        d_min = d;
                    }
                    near_all.push((s, d));
                }
            }
        });
        let want_r_init = if ep.station.is_some() {
            120.min(reach)
        } else if d_min <= 220.0 {
            260.min(reach)
        } else if d_min <= 300.0 {
            300.min(reach)
        } else if d_min.is_finite() {
            (((d_min * 1.45 / speed).ceil() as Secs) + 120).clamp(240.min(reach), far)
        } else {
            240.min(reach)
        };

        app.ahead(BBox::around(ep.pos, (want_r_init as f32 * speed).min(AHEAD_M)));
        let end = match (ep.station, app.walk.as_ref()) {
            (Some(_), Some(walk)) => End::station(walk, app.doors.as_ref(), ep.pos, &search),
            (None, Some(walk)) => {
                End::place_at(walk, app.doors.as_ref(), ep.pos, &search, Some(ep.place.name.as_str()))
            }
            _ => End::exact(ep.pos, None),
        };
        let mut exact = FxHashMap::default();
        let mut init_ok = !app.short();
        if init_ok {
            if let (Some(walk), false) = (app.walk.as_ref(), end.joins.is_empty()) {
                let lifts = walk.lifts();
                let init_radius = want_r_init as f32 * speed;
                let mut init_stops = Vec::new();
                let mut init_targets = Vec::new();
                for &(s, d) in &near_all {
                    if d <= init_radius {
                        if let Some(snap) = app.snap(s) {
                            if walk_lb_secs(&end, &snap, &search, &lifts) <= want_r_init {
                                init_stops.push(s);
                                init_targets.push(snap);
                            }
                        }
                    }
                }
                if !init_targets.is_empty() {
                    let min_doubt = end.joins.iter().map(|j| j.doubt).min().unwrap_or(0);
                    let src0: Vec<(Snap, f32, f32)> = end
                        .joins
                        .iter()
                        .filter(|j| j.doubt == min_doubt)
                        .map(|j| (j.snap, j.extra_m, j.pen_s))
                        .collect();
                    let limit_s = (want_r_init - ACCESS_BUFFER_S).max(0) as f32;
                    let raw0 = walk.many_to_many_raw(&src0, &init_targets, &search, want_r_init as f32);
                    if app.short() {
                        init_ok = false;
                    } else {
                        for ((s, snap), r) in init_stops.into_iter().zip(init_targets).zip(raw0) {
                            if let Some((_, c, _)) = r {
                                let w = walk_secs(c.var_m + snap.dist_m, c.fix_s, speed).ceil();
                                if w <= limit_s {
                                    exact.insert(s, Some(w as Secs + ACCESS_BUFFER_S));
                                }
                            }
                        }
                    }
                }
            }
        }
        let r_init = if init_ok { want_r_init } else { 0 };
        let verified_up_to = FxHashMap::default();
        let end_complete = init_ok;
        let mut dirty = init_ok;

        // Populate exact line-fallback stops and admissible lower bounds for all remaining mapped candidates.
        let have_network = !end.joins.is_empty();
        let lifts = app.walk.as_ref().map_or_else(Default::default, WalkRouter::lifts);
        let mut cands = Vec::with_capacity(near_all.len());
        let mut cand_lb = FxHashMap::default();
        for &(s, d) in &near_all {
            if !have_network || (app.link(s).is_none() && d <= 250.0) {
                let secs = (d * 1.35 * app.guess / speed).ceil() as Secs + ACCESS_BUFFER_S;
                if secs <= far {
                    exact.entry(s).or_insert(Some(secs));
                    cands.push((s, secs, d));
                    cand_lb.insert(s, secs);
                }
                continue;
            }
            if let Some(snap) = app.snap(s) {
                let lb = walk_lb_secs(&end, &snap, &search, &lifts);
                if lb <= far {
                    cands.push((s, lb, d));
                    cand_lb.insert(s, lb);
                }
            }
        }
        if !have_network {
            dirty = false;
        }
        LazyReach {
            app,
            key,
            closed,
            end,
            search,
            r_init,
            reach,
            far,
            base_best,
            cands: cands.into(),
            cand_lb: Arc::new(cand_lb),
            exact,
            verified_up_to,
            deps: None,
            end_complete,
            dirty,
        }
    }

    /// Per-stop unverified slack aligned with `stops` (`0` for verified stops, `(max_s - lb).max(0)` for unverified).
    pub fn access_slacks(&self, stops: &[(StopIdx, Secs)], max_s: Secs) -> Vec<Secs> {
        stops
            .iter()
            .map(|&(s, lb)| if self.is_verified(s, max_s) { 0 } else { (max_s - lb).max(0) })
            .collect()
    }

    /// True if at least one candidate stop has been verified reachable within `max_s`.
    pub fn has_verified_reachable(&self, max_s: Secs) -> bool {
        self.exact.values().any(|v| v.is_some_and(|t| t <= max_s))
    }

    /// Settle every remaining unverified stop up to `max_s` in one exact `reach_costs` Dijkstra pass.
    /// Used as a bounded-iteration escape hatch on pathological terrain (e.g. steep mountain cliffs where
    /// straight-line lower bounds vastly underestimate trail time).
    pub fn settle_all(&mut self, max_s: Secs) -> bool {
        let Some(walk) = self.app.walk.as_ref() else { return false };
        let speed = self.search.speed_mps.max(0.05);
        let radius = max_s as f32 * speed;
        let mut stops = Vec::new();
        let mut snaps = Vec::new();
        let mut old_lbs = Vec::new();
        for &(s, lb, d) in self.cands.iter() {
            if d <= radius && lb <= max_s && !self.is_verified(s, max_s) {
                if let Some(snap) = self.app.snap(s) {
                    stops.push(s);
                    snaps.push(snap);
                    old_lbs.push(lb);
                }
            }
        }
        if stops.is_empty() {
            return false;
        }
        let rad_box = (radius + 60.0).min(3500.0);
        if let Some(g) = &self.app.ground {
            g.covers_walk(&BBox::around(self.end.pos, rad_box));
            if self.app.short() {
                return true;
            }
        }
        let limit_s = (max_s - ACCESS_BUFFER_S).max(0) as f32;
        let costs = kante_link::ends::reach_costs(walk, &self.end, &snaps, &self.search, max_s as f32, limit_s);
        if self.app.short() {
            return true;
        }
        let mut changed = false;
        for ((s, old_lb), c_opt) in stops.into_iter().zip(old_lbs).zip(costs) {
            let res = c_opt.and_then(|(c, _)| {
                let w = walk_secs(c.var_m, c.fix_s, speed).ceil();
                (w <= limit_s).then(|| w as Secs + ACCESS_BUFFER_S)
            });
            match res {
                Some(t) => {
                    self.exact.insert(s, Some(t));
                }
                None => {
                    self.exact.insert(s, None);
                    self.verified_up_to.insert(s, max_s);
                }
            }
            self.dirty = true;
            if res != Some(old_lb) {
                changed = true;
            }
        }
        changed
    }

    /// Opportunistically settle all unverified candidate stops up to `max_s` that lie inside
    /// already-loaded `WalkTile`s via ONE single-pass `d_miss`-exact Dijkstra (zero extra tile fetches!).
    pub fn expand_loaded(&mut self, max_s: Secs) -> bool {
        let Some(walk) = self.app.walk.as_ref() else { return false };
        if self.end.joins.is_empty() {
            return false;
        }
        let speed = self.search.speed_mps.max(0.05);
        let radius = max_s as f32 * speed;
        let mut stops = Vec::new();
        let mut snaps = Vec::new();
        let mut old_lbs = Vec::new();
        for &(s, lb, d) in self.cands.iter() {
            if d <= radius && lb <= max_s && !self.is_verified(s, max_s) {
                if let Some(snap) = self.app.snap(s) {
                    stops.push(s);
                    snaps.push(snap);
                    old_lbs.push(lb);
                }
            }
        }
        if stops.is_empty() {
            return false;
        }
        let min_doubt = self.end.joins.iter().map(|j| j.doubt).min().unwrap_or(0);
        let src0: Vec<(Snap, f32, f32)> = self
            .end
            .joins
            .iter()
            .filter(|j| j.doubt == min_doubt)
            .map(|j| (j.snap, j.extra_m, j.pen_s))
            .collect();
        let limit_s = (max_s - ACCESS_BUFFER_S).max(0) as f32;
        let raw = walk.many_to_many_raw_loaded(&src0, &snaps, &self.search, max_s as f32);
        let mut changed = false;
        for (((s, snap), old_lb), r) in stops.into_iter().zip(snaps).zip(old_lbs).zip(raw) {
            if let Some((_, c, _)) = r {
                let w = walk_secs(c.var_m + snap.dist_m, c.fix_s, speed).ceil();
                if w <= limit_s {
                    let secs = w as Secs + ACCESS_BUFFER_S;
                    self.exact.insert(s, Some(secs));
                    self.dirty = true;
                    if secs != old_lb {
                        changed = true;
                    }
                }
            }
        }
        changed
    }

    pub fn is_verified(&self, s: StopIdx, max_s: Secs) -> bool {
        if self.base_best.contains_key(&s) {
            return true;
        }
        match self.exact.get(&s) {
            Some(Some(_)) => true,
            Some(None) => self.verified_up_to.get(&s).copied().unwrap_or(0) >= max_s,
            None => false,
        }
    }

    /// Collect all unverified candidate stops sharing the same station as `s` (within `max_s`),
    /// so multi-platform stations verify all tracks in one round instead of re-planning per platform.
    pub fn unverified_siblings(&self, s: StopIdx, max_s: Secs, out: &mut Vec<StopIdx>) {
        let st = self.app.stop_station(s);
        let radius = max_s as f32 * self.search.speed_mps.max(0.05);
        for &sib in &self.app.tt.stations[st as usize].stops {
            if !self.is_verified(sib, max_s)
                && self.cand_lb.get(&sib).is_some_and(|&lb| lb <= max_s)
                && self.app.tt.stops[sib as usize].pos.dist_m(&self.key.pos) <= radius
            {
                out.push(sib);
            }
        }
    }

    /// Collect all unverified candidate stops sharing the same station as `s`, plus any unverified
    /// candidate stops within `radius_m` of `s` (same street/corridor, verified together in one cluster A*).
    pub fn unverified_cluster_around(&self, s: StopIdx, max_s: Secs, radius_m: f32, out: &mut Vec<StopIdx>) {
        self.unverified_siblings(s, max_s, out);
        if radius_m <= 0.0 {
            return;
        }
        let sp = self.app.tt.stops[s as usize].pos;
        let ep_radius = max_s as f32 * self.search.speed_mps.max(0.05);
        for &(c, lb, d) in self.cands.iter() {
            if d <= ep_radius
                && lb <= max_s
                && !self.is_verified(c, max_s)
                && self.app.tt.stops[c as usize].pos.dist_m(&sp) <= radius_m
            {
                out.push(c);
            }
        }
    }

    pub fn lb_of(&self, s: StopIdx) -> Secs {
        if self.base_best.contains_key(&s) {
            return 0;
        }
        if let Some(Some(t)) = self.exact.get(&s) {
            return *t;
        }
        self.cand_lb.get(&s).copied().unwrap_or(self.reach)
    }

    /// Maximum `(max_s - lb)` over unverified stops that could appear in `near_stops()` (when `max_s == reach`)
    /// or `far_candidates()` (when `max_s == far`). Returns `0` when all relevant stops are verified.
    pub fn max_unverified_slack(&self, max_s: Secs) -> Secs {
        let radius = max_s as f32 * self.search.speed_mps.max(0.05);
        let mut best = 0;
        for &(s, lb, d) in self.cands.iter() {
            if d > radius || lb > max_s {
                continue;
            }
            if !self.is_verified(s, max_s) {
                best = best.max((max_s - lb).max(0));
            }
        }
        best
    }

    /// Whether any candidate stop with `lb <= limit` (and within `max_s`) is still unverified.
    pub fn has_unverified_within(&self, limit: Secs, max_s: Secs) -> bool {
        let radius = max_s as f32 * self.search.speed_mps.max(0.05);
        self.cands
            .iter()
            .any(|&(s, lb, d)| d <= radius && lb <= limit && lb <= max_s && !self.is_verified(s, max_s))
    }

    /// Unverified near stops only (for exact `window > 0` boundary probing without verified-stop dominance).
    pub fn unverified_near_stops(&self) -> Vec<(StopIdx, Secs)> {
        let radius_near = self.reach as f32 * self.search.speed_mps.max(0.05);
        let mut out = Vec::new();
        for &(s, lb, d) in self.cands.iter() {
            if d <= radius_near && lb <= self.reach && !self.is_verified(s, self.reach) {
                out.push((s, lb));
            }
        }
        out.sort_unstable_by_key(|x| x.0);
        out
    }

    /// Mixed exact + admissible lower-bound stop list for `<= reach`.
    pub fn near_stops(&self) -> Vec<(StopIdx, Secs)> {
        let radius_near = self.reach as f32 * self.search.speed_mps.max(0.05);
        let mut out: Vec<(StopIdx, Secs)> = self.base_best.iter().map(|(&s, &t)| (s, t)).collect();
        for &(s, lb, d) in self.cands.iter() {
            if d > radius_near {
                continue;
            }
            match self.exact.get(&s) {
                Some(Some(t)) => {
                    if *t <= self.reach {
                        out.push((s, *t));
                    }
                }
                Some(None) => {
                    if self.verified_up_to.get(&s).copied().unwrap_or(0) < self.reach && lb <= self.reach {
                        out.push((s, lb));
                    }
                }
                None => {
                    if lb <= self.reach {
                        out.push((s, lb));
                    }
                }
            }
        }
        out.sort_unstable_by_key(|x| x.0);
        out
    }

    /// Only already-verified exact stops for `<= reach` (for `Leeway` / `other_ways` / `restore`).
    pub fn verified_near_stops(&self) -> Vec<(StopIdx, Secs)> {
        let radius_near = self.reach as f32 * self.search.speed_mps.max(0.05);
        let mut out: Vec<(StopIdx, Secs)> = self.base_best.iter().map(|(&s, &t)| (s, t)).collect();
        for &(s, _, d) in self.cands.iter() {
            if d <= radius_near {
                if let Some(Some(t)) = self.exact.get(&s) {
                    if *t <= self.reach && !self.base_best.contains_key(&s) {
                        out.push((s, *t));
                    }
                }
            }
        }
        out.sort_unstable_by_key(|x| x.0);
        out
    }

    /// Only already-verified exact stops beyond `near` and within `far` (for `restore`).
    pub fn verified_far_stops(&self) -> Vec<(StopIdx, Secs)> {
        if self.far <= self.reach {
            return Vec::new();
        }
        let radius_near = self.reach as f32 * self.search.speed_mps.max(0.05);
        let mut out = Vec::new();
        for &(s, _, d) in self.cands.iter() {
            if let Some(Some(t)) = self.exact.get(&s) {
                if (*t > self.reach || d > radius_near) && *t <= self.far {
                    out.push((s, *t));
                }
            }
        }
        out.sort_unstable_by_key(|x| x.0);
        out
    }

    /// Candidates strictly beyond `near` and within `far`, with exact time or admissible LB.
    pub fn far_candidates(&self) -> Vec<(StopIdx, Secs)> {
        if self.far <= self.reach {
            return Vec::new();
        }
        let radius_near = self.reach as f32 * self.search.speed_mps.max(0.05);
        let mut out = Vec::new();
        for &(s, lb, d) in self.cands.iter() {
            match self.exact.get(&s) {
                Some(Some(t)) => {
                    if (*t > self.reach || d > radius_near) && *t <= self.far {
                        out.push((s, *t));
                    }
                }
                Some(None) => {
                    let v = self.verified_up_to.get(&s).copied().unwrap_or(0);
                    if v < self.far {
                        let flb = if d > radius_near { lb.max(v + 1) } else { lb.max(v + 1).max(self.reach + 1) };
                        if flb <= self.far {
                            out.push((s, flb));
                        }
                    }
                }
                None => {
                    // Stops with `d <= radius_near && lb <= reach` already competed in `near` without handicap.
                    if (lb > self.reach || d > radius_near) && lb <= self.far {
                        out.push((s, lb));
                    }
                }
            }
        }
        out.sort_unstable_by_key(|x| x.0);
        out
    }

    /// Prefetch all walk-tile corridors needed to verify `stops` in ONE batch before running A*
    /// (prevents sequential per-cluster RTTs and keeps `self.exact` unmutated on `SHORT` so `router.memo` hits).
    pub fn prefetch_walk_corridors(&self, stops: &[StopIdx], max_s: Secs) {
        let Some(g) = &self.app.ground else { return };
        for &s in stops {
            if !self.is_verified(s, max_s) {
                if let Some(snap) = self.app.snap(s) {
                    if self.end.pos.dist_m(&snap.pos) < 3500.0 {
                        let mut bb = BBox::around(self.end.pos, 50.0);
                        let sb = BBox::around(snap.pos, 50.0);
                        bb.extend(&sb.min);
                        bb.extend(&sb.max);
                        g.covers_walk(&bb);
                    }
                }
            }
        }
    }

    /// Verify a batch of stops up to `max_s`, grouping nearby stops into compact spatial clusters
    /// (`<= 250 m` radius) so ONE goal-directed cluster A* verifies every stop in a neighborhood/station
    /// in a single corridor pass without 360° Dijkstra.
    pub fn verify_many(&mut self, stops: &[StopIdx], max_s: Secs) -> bool {
        let mut unv: Vec<(StopIdx, Secs, LatLon)> = Vec::new();
        for &s in stops {
            if !self.is_verified(s, max_s) {
                unv.push((s, self.lb_of(s), self.app.tt.stops[s as usize].pos));
            }
        }
        if unv.is_empty() {
            return false;
        }
        unv.sort_unstable_by_key(|x| x.0);
        unv.dedup_by_key(|x| x.0);

        // Request every cluster's corridor tiles upfront so missing tiles arrive in ONE round-trip.
        self.prefetch_walk_corridors(stops, max_s);
        if self.app.short() {
            return true;
        }

        // Greedy spatial clustering: group unverified stops within 260 m of cluster anchor.
        let mut clusters: Vec<Vec<(StopIdx, Secs)>> = Vec::new();
        let mut anchors: Vec<LatLon> = Vec::new();
        for &(s, old_lb, pos) in &unv {
            if let Some(ci) = anchors.iter().position(|a| a.dist_m(&pos) <= 260.0) {
                clusters[ci].push((s, old_lb));
            } else {
                anchors.push(pos);
                clusters.push(vec![(s, old_lb)]);
            }
        }

        let mut changed = false;
        for group in clusters {
            if group.len() == 1 {
                let (s, old_lb) = group[0];
                let res = self.verify(s, max_s);
                if self.app.short() {
                    return true;
                }
                if res != Some(old_lb) {
                    changed = true;
                }
            } else {
                let Some(walk) = self.app.walk.as_ref() else { continue };
                let mut g_stops = Vec::with_capacity(group.len());
                let mut g_snaps = Vec::with_capacity(group.len());
                let mut g_lbs = Vec::with_capacity(group.len());
                let mut bb = BBox::around(self.end.pos, 50.0);
                let mut any_near = false;
                for &(s, old_lb) in &group {
                    if let Some(snap) = self.app.snap(s) {
                        if self.end.pos.dist_m(&snap.pos) < 3500.0 {
                            let sb = BBox::around(snap.pos, 50.0);
                            bb.extend(&sb.min);
                            bb.extend(&sb.max);
                            any_near = true;
                        }
                        g_stops.push(s);
                        g_snaps.push(snap);
                        g_lbs.push(old_lb);
                    }
                }
                if any_near {
                    if let Some(g) = &self.app.ground {
                        g.covers_walk(&bb);
                    }
                }
                let results = exact_walk_cluster(walk, &self.end, &g_snaps, &self.search, max_s);
                if self.app.short() {
                    return true;
                }
                for ((s, old_lb), res) in g_stops.into_iter().zip(g_lbs).zip(results) {
                    match res {
                        Some(t) => {
                            self.exact.insert(s, Some(t));
                        }
                        None => {
                            self.exact.insert(s, None);
                            self.verified_up_to.insert(s, max_s);
                        }
                    }
                    self.dirty = true;
                    if res != Some(old_lb) {
                        changed = true;
                    }
                }
            }
        }
        changed
    }

    /// Verify one stop via goal-directed A* (touches only walk tiles along the corridor to `s`).
    pub fn verify(&mut self, s: StopIdx, max_s: Secs) -> Option<Secs> {
        if let Some(&t) = self.base_best.get(&s) {
            return Some(t);
        }
        match self.exact.get(&s) {
            Some(Some(t)) => return (*t <= max_s).then_some(*t),
            Some(None) if self.verified_up_to.get(&s).copied().unwrap_or(0) >= max_s => return None,
            _ => {}
        }
        let walk = self.app.walk.as_ref()?;
        let snap = self.app.snap(s)?;
        // Prefetch walk tiles along the corridor so any missing tiles arrive in one round.
        if let Some(g) = &self.app.ground {
            if self.end.pos.dist_m(&snap.pos) < 3500.0 {
                let mut bb = BBox::around(self.end.pos, 50.0);
                let sb = BBox::around(snap.pos, 50.0);
                bb.extend(&sb.min);
                bb.extend(&sb.max);
                g.covers_walk(&bb);
            }
        }
        let res = exact_walk_one(walk, &self.end, &snap, &self.search, max_s);
        if !self.app.short() {
            match res {
                Some(t) => {
                    self.exact.insert(s, Some(t));
                }
                None => {
                    self.exact.insert(s, None);
                    self.verified_up_to.insert(s, max_s);
                }
            }
            self.dirty = true;
        }
        res
    }

    pub fn commit(&self) {
        if self.dirty && self.end_complete {
            let deps = self.deps.clone().or_else(|| {
                let rad = (self.far as f32 * self.search.speed_mps.max(0.05)).min(3500.0);
                self.app
                    .walk
                    .as_ref()
                    .and_then(|w| w.hours_in_bbox(&BBox::around(self.key.pos, rad)))
                    .map(Into::into)
            });
            self.app.reaches.lock().put_lazy(
                self.key.clone(),
                self.closed.clone(),
                LazyCached {
                    end: self.end.clone(),
                    r_init: self.r_init,
                    far: self.far,
                    deps,
                    cands: self.cands.clone(),
                    cand_lb: self.cand_lb.clone(),
                    exact: self.exact.clone(),
                    verified_up_to: self.verified_up_to.clone(),
                },
            );
        }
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
        Arc::new(Reach { stops: vec![(n, 60)], end: End::default(), via: FxHashMap::default() })
    }
    const NONE: &[u32] = &[];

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
        app.search = Some(Box::new(ix));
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
    fn reach_cache_eviction_deps_and_warm() {
        let (mut c, r) = (ReachCache::default(), reach(1));
        c.put(key(1), NONE.into(), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), NONE, None).unwrap(), &r));
        assert!(c.get(&key(2), NONE, None).is_none() && c.get(&key(1), &[7], None).is_none());

        let mut c = ReachCache::default();
        c.put(key(1), Arc::from([3, 7]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[7], Some(&[7, 8])).unwrap(), &r));
        for (k, cl, d) in [(1, &[7, 9][..], &[7, 9][..]), (1, NONE, &[7]), (2, &[3, 7], &[])] {
            assert!(c.get(&key(k), cl, Some(d)).is_none());
        }
        c.put_deps(key(1), Arc::from([7, 8]));
        assert_eq!((c.deps(&key(1)).as_deref(), c.deps(&key(2))), (Some(&[7, 8][..]), None));

        let mut c = ReachCache::default();
        c.put_warm(key(1), Arc::from([3]), Arc::from([3, 4]), r.clone());
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3, 9], None).unwrap(), &r));
        assert!(c.warm_for(&key(1), &[3]) && !c.warm_for(&key(1), &[3, 4]) && !c.warm_for(&key(2), &[3]));
        assert_eq!((c.deps(&key(1)).as_deref(), c.get(&key(1), &[4], None).is_none()), (Some(&[3, 4][..]), true));
        for n in 10..10 + REACHES_KEPT as i32 + 1 {
            c.put(key(n), NONE.into(), reach(0));
        }
        assert!(Arc::ptr_eq(&c.get(&key(1), &[3], None).unwrap(), &r));
        for n in 0..WARM_PER_KEY as u32 {
            c.put_warm(key(1), Arc::from([100 + n]), Arc::from([3, 4, 100 + n]), reach(n));
        }
        assert!(c.warm.len() == WARM_PER_KEY && !c.warm_for(&key(1), &[3]));

        let mut c = ReachCache::default();
        for n in 0..REACHES_KEPT as i32 {
            c.put(key(n), NONE.into(), reach(n as u32));
        }
        assert!(c.get(&key(0), NONE, None).is_some());
        c.put(key(-1), NONE.into(), reach(0));
        assert!(
            c.kept.len() == REACHES_KEPT
                && c.get(&key(0), NONE, None).is_some()
                && c.get(&key(1), NONE, None).is_none()
                && c.get(&key(-1), NONE, None).is_some()
        );
    }
}
