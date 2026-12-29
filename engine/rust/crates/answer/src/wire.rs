//! Conversions between the wire types and the engine's own.

use crate::pb;
use kante_core::geo::LatLon;
use kante_core::{HillsPref, Mode, StairsPref};

const MODES: [(pb::Mode, &str, Mode); 11] = [
    (pb::Mode::Rail, "rail", Mode::Rail),
    (pb::Mode::Tram, "tram", Mode::Tram),
    (pb::Mode::Bus, "bus", Mode::Bus),
    (pb::Mode::Metro, "metro", Mode::Metro),
    (pb::Mode::Boat, "boat", Mode::Boat),
    (pb::Mode::Funicular, "funicular", Mode::Funicular),
    (pb::Mode::Cableway, "cableway", Mode::Cableway),
    (pb::Mode::Rack, "rack", Mode::RackRail),
    (pb::Mode::Lift, "lift", Mode::Lift),
    (pb::Mode::OnDemand, "ondemand", Mode::OnDemand),
    (pb::Mode::Other, "other", Mode::Other),
];
pub const STAIRS: [(pb::Stairs, &str, StairsPref); 3] = [
    (pb::Stairs::Ok, "ok", StairsPref::Ok),
    (pb::Stairs::Avoid, "avoid", StairsPref::Avoid),
    (pb::Stairs::Never, "never", StairsPref::Never),
];
pub const HILLS: [(pb::Hills, &str, HillsPref); 3] = [
    (pb::Hills::Ignore, "ignore", HillsPref::Ignore),
    (pb::Hills::Normal, "normal", HillsPref::Normal),
    (pb::Hills::Avoid, "avoid", HillsPref::Avoid),
];

#[derive(Clone, Debug)]
pub struct PlanOptions {
    pub walk_speed: f32,
    pub stairs: StairsPref,
    pub escalators: bool,
    pub wheelchair: bool,
    pub hills: HillsPref,
    pub flatter_changes: bool,
    pub transfer_margin_s: i32,
    pub max_walk_min: f32,
    pub modes: u16,
    pub max_transfers: Option<u8>,
}
impl Default for PlanOptions {
    fn default() -> Self {
        Self {
            walk_speed: 1.3,
            stairs: StairsPref::Ok,
            escalators: true,
            wheelchair: false,
            hills: HillsPref::Normal,
            flatter_changes: true,
            transfer_margin_s: 0,
            max_walk_min: 20.0,
            modes: u16::MAX,
            max_transfers: None,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct PlaceRef {
    pub id: Option<String>,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub name: Option<String>,
    pub quay: Option<String>,
    pub exact: bool,
    pub heading: Option<f32>,
}

#[derive(Clone, Debug)]
pub struct WalkOut {
    pub walk: pb::Walk,
    pub unsure_end: bool,
    pub drawn_s: Option<i64>,
}

pub fn ts(t: i64) -> u32 {
    t.clamp(0, i64::from(u32::MAX)) as u32
}
pub fn secs(s: i64) -> i32 {
    s.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
}
pub fn e7(deg: f64) -> i32 {
    (deg * 1e7).round() as i32
}
pub fn coord(p: [f64; 2]) -> pb::Coord {
    ll(p[1], p[0])
}
pub fn ll(lat: f64, lon: f64) -> pb::Coord {
    pb::Coord { lat_e7: e7(lat), lon_e7: e7(lon) }
}
pub fn ll_of(p: LatLon) -> pb::Coord {
    pb::Coord { lat_e7: p.lat, lon_e7: p.lon }
}

impl pb::Coord {
    pub fn lat(self) -> f64 {
        f64::from(self.lat_e7) / 1e7
    }
    pub fn lon(self) -> f64 {
        f64::from(self.lon_e7) / 1e7
    }
    pub fn lat_lon(self) -> LatLon {
        LatLon { lat: self.lat_e7, lon: self.lon_e7 }
    }
}

pub fn polyline(pts: impl IntoIterator<Item = (i32, i32)>) -> String {
    kante_core::geo::polyline::encode(pts)
}
/// For tests: a path of [lon, lat].
pub fn path(v: &[[f64; 2]]) -> String {
    polyline(v.iter().map(|&[lon, lat]| (e7(lat), e7(lon))))
}
pub fn path_ll(v: &[LatLon]) -> String {
    polyline(v.iter().map(|p| (p.lat, p.lon)))
}
pub fn mode(s: &str) -> pb::Mode {
    MODES.iter().find(|x| x.1 == s).map_or(pb::Mode::Unspecified, |x| x.0)
}
pub fn mode_word(m: pb::Mode) -> Option<&'static str> {
    MODES.iter().find(|x| x.0 == m).map(|x| x.1)
}

pub fn hop_way(
    path: Option<String>,
    straight: bool,
    s: Option<[f32; 2]>,
    m: Option<[f32; 3]>,
    len: Option<f32>,
) -> Option<pb::HopWay> {
    (path.is_some() || straight || s.is_some() || m.is_some()).then(|| pb::HopWay {
        path,
        straight,
        span: s.map(|[start, end]| pb::Span { start, end }),
        motion: m.map(|[accel, brake, cruise]| pb::Motion { accel, brake, cruise, len_m: len.unwrap_or(0.0) }),
    })
}

#[allow(clippy::too_many_arguments)]
pub fn stop_call(
    seq: u16,
    quay: pb::Quay,
    aimed_arr: Option<i64>,
    aimed_dep: Option<i64>,
    arr_delay_s: Option<i32>,
    dep_delay_s: Option<i32>,
    planned_label: Option<String>,
    skipped: bool,
    on_request: bool,
    live: bool,
    occupancy: Option<(u8, u8)>,
) -> pb::StopCall {
    pb::StopCall {
        seq: seq.into(),
        quay: Some(quay),
        arr: aimed_arr.map(|a| ts(a + arr_delay_s.unwrap_or(0) as i64)),
        dep: aimed_dep.map(|d| ts(d + dep_delay_s.unwrap_or(0) as i64)),
        aimed_arr: aimed_arr.filter(|_| !live || arr_delay_s.is_some()).map(ts),
        aimed_dep: aimed_dep.filter(|_| !live || dep_delay_s.is_some()).map(ts),
        planned_label,
        skipped,
        on_request,
        live,
        occupancy: occupancy.map(|(first, second)| pb::Occupancy { first: first.into(), second: second.into() }),
    }
}

pub fn reach_via(s: &str) -> i32 {
    (match s {
        "station" => pb::ReachVia::Station,
        "point" => pb::ReachVia::Point,
        "door" => pb::ReachVia::Door,
        "line" => pb::ReachVia::Line,
        _ => pb::ReachVia::Unspecified,
    }) as i32
}

impl From<kante_search::PoiInfo> for pb::PoiInfo {
    fn from(i: kante_search::PoiInfo) -> Self {
        pb::PoiInfo {
            cuisine: i.cuisine,
            diet: i.diet,
            opening_hours: i.opening_hours,
            website: i.website,
            phone: i.phone,
            image: i.image,
            wikidata: i.wikidata,
            brand_wikidata: i.brand_wikidata,
            stars: i.stars,
            wheelchair: i.wheelchair,
            logo: i.logo,
        }
    }
}

impl From<pb::PlanOptions> for PlanOptions {
    fn from(o: pb::PlanOptions) -> Self {
        let d = PlanOptions::default();
        let mask = o.modes().fold(0u16, |a, m| a | MODES.iter().find(|x| x.0 == m).map_or(0, |x| x.2.bit()));
        PlanOptions {
            walk_speed: o.walk_speed.unwrap_or(d.walk_speed),
            stairs: STAIRS.iter().find(|x| x.0 == o.stairs()).map_or(d.stairs, |x| x.2),
            escalators: o.escalators.unwrap_or(d.escalators),
            wheelchair: o.wheelchair.unwrap_or(d.wheelchair),
            hills: HILLS.iter().find(|x| x.0 == o.hills()).map_or(d.hills, |x| x.2),
            flatter_changes: o.flatter_changes.unwrap_or(d.flatter_changes),
            transfer_margin_s: o.transfer_margin_s.unwrap_or(d.transfer_margin_s),
            max_walk_min: o.max_walk_min.unwrap_or(d.max_walk_min),
            modes: if mask == 0 { u16::MAX } else { mask },
            max_transfers: o.max_transfers.map(|n| n.min(u8::MAX as u32) as u8),
        }
    }
}

pub fn options(o: Option<&pb::PlanOptions>) -> PlanOptions {
    o.cloned().map(Into::into).unwrap_or_default()
}

impl From<pb::PlaceRef> for PlaceRef {
    fn from(r: pb::PlaceRef) -> Self {
        PlaceRef {
            id: r.id,
            lat: r.pos.map(pb::Coord::lat),
            lon: r.pos.map(pb::Coord::lon),
            name: r.name,
            quay: r.quay,
            exact: r.exact,
            heading: r.heading,
        }
    }
}
