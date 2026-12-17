//! Protobuf wire helpers, request decoding types, and shared-journey conversions (`pb`, kante/proto).
//! Times follow the proto's convention: `arr`/`dep` expected, `aimed_*` as timetabled.

use crate::moment::Moment;
use crate::pb;
use kante_core::geo::LatLon;

/// Internal routing options decoded from `pb::PlanOptions`.
#[derive(Clone, Debug)]
pub struct PlanOptions {
    pub walk_speed: f32,
    pub stairs: String,
    pub escalators: bool,
    pub wheelchair: bool,
    pub hills: String,
    pub flatter_changes: bool,
    pub transfer_margin_s: i32,
    pub max_walk_min: f32,
    pub modes: Option<Vec<String>>,
    pub max_transfers: Option<u8>,
}

impl Default for PlanOptions {
    fn default() -> Self {
        Self {
            walk_speed: 1.3,
            stairs: "ok".into(),
            escalators: true,
            wheelchair: false,
            hills: "normal".into(),
            flatter_changes: true,
            transfer_margin_s: 0,
            max_walk_min: 20.0,
            modes: None,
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
pub struct OnboardRef {
    pub trip_id: String,
    pub service_date: String,
    pub next_seq: Option<u16>,
}

#[derive(Clone, Debug)]
pub struct PlanRequest {
    pub from: Option<PlaceRef>,
    pub to: PlaceRef,
    pub time: Option<Moment>,
    pub arrive_by: bool,
    pub onboard: Option<OnboardRef>,
    pub options: PlanOptions,
    pub page: Option<crate::plan::Page>,
}

#[derive(Clone, Debug)]
pub struct WalkRequest {
    pub from: PlaceRef,
    pub to: PlaceRef,
    pub options: PlanOptions,
    pub limit_s: Option<f32>,
    pub time: Option<Moment>,
}

/// A built `pb::Walk` plus two planner-internal metadata fields not sent on the wire.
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

/// Google encoded polyline of `(lat, lon)` integer deltas (precision 7 for API paths).
pub fn polyline(pts: impl IntoIterator<Item = (i32, i32)>) -> String {
    kante_core::geo::polyline::encode(pts)
}

/// `[lon, lat]` points as a precision-7 encoded polyline.
#[cfg(test)]
pub fn path(v: &[[f64; 2]]) -> String {
    polyline(v.iter().map(|&[lon, lat]| (e7(lat), e7(lon))))
}

/// `LatLon` points as a precision-7 encoded polyline.
pub fn path_ll(v: &[LatLon]) -> String {
    polyline(v.iter().map(|p| (p.lat, p.lon)))
}

pub fn mode(s: &str) -> pb::Mode {
    use pb::Mode as M;
    match s {
        "rail" => M::Rail,
        "tram" => M::Tram,
        "bus" => M::Bus,
        "metro" => M::Metro,
        "boat" => M::Boat,
        "funicular" => M::Funicular,
        "cableway" => M::Cableway,
        "rack" => M::Rack,
        "lift" => M::Lift,
        "ondemand" => M::OnDemand,
        "other" => M::Other,
        _ => M::Unspecified,
    }
}

pub fn mode_word(m: pb::Mode) -> Option<&'static str> {
    use pb::Mode as M;
    Some(match m {
        M::Rail => "rail",
        M::Tram => "tram",
        M::Bus => "bus",
        M::Metro => "metro",
        M::Boat => "boat",
        M::Funicular => "funicular",
        M::Cableway => "cableway",
        M::Rack => "rack",
        M::Lift => "lift",
        M::OnDemand => "ondemand",
        M::Other => "other",
        M::Unspecified => return None,
    })
}

pub fn hop_way(path: Option<String>, straight: bool, s: Option<[f32; 2]>, m: Option<[f32; 3]>, len: Option<f32>) -> Option<pb::HopWay> {
    (path.is_some() || straight || s.is_some() || m.is_some()).then(|| pb::HopWay {
        path,
        straight,
        span: s.map(|[start, end]| pb::Span { start, end }),
        motion: m.map(|[accel, brake, cruise]| pb::Motion { accel, brake, cruise, len_m: len.unwrap_or(0.0) }),
    })
}

/// Build a `pb::StopCall` applying the API's `(expected, aimed)` time convention.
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
        // A live time without a delay has no timetable time (an extra journey stop without aimed time).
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
    use pb::ReachVia as V;
    (match s {
        "station" => V::Station,
        "point" => V::Point,
        "door" => V::Door,
        "line" => V::Line,
        _ => V::Unspecified,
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

/// `[west, south, east, north]` of a box.
pub fn bbox(b: Option<pb::BBox>) -> Vec<f64> {
    match b {
        Some(pb::BBox { south_west: Some(sw), north_east: Some(ne) }) => vec![sw.lon(), sw.lat(), ne.lon(), ne.lat()],
        _ => Vec::new(),
    }
}

impl From<pb::PlanOptions> for PlanOptions {
    fn from(o: pb::PlanOptions) -> Self {
        let d = PlanOptions::default();
        let stairs = match o.stairs() {
            pb::Stairs::Avoid => "avoid",
            pb::Stairs::Never => "never",
            pb::Stairs::Ok | pb::Stairs::Unspecified => "ok",
        };
        let hills = match o.hills() {
            pb::Hills::Ignore => "ignore",
            pb::Hills::Avoid => "avoid",
            pb::Hills::Normal | pb::Hills::Unspecified => "normal",
        };
        let modes: Vec<String> = o.modes().filter_map(mode_word).map(str::to_string).collect();
        PlanOptions {
            walk_speed: o.walk_speed.unwrap_or(d.walk_speed),
            stairs: stairs.into(),
            escalators: o.escalators.unwrap_or(d.escalators),
            wheelchair: o.wheelchair.unwrap_or(d.wheelchair),
            hills: hills.into(),
            flatter_changes: o.flatter_changes.unwrap_or(d.flatter_changes),
            transfer_margin_s: o.transfer_margin_s.unwrap_or(d.transfer_margin_s),
            max_walk_min: o.max_walk_min.unwrap_or(d.max_walk_min),
            modes: (!modes.is_empty()).then_some(modes),
            max_transfers: o.max_transfers.map(|n| n.min(u8::MAX as u32) as u8),
        }
    }
}

pub fn options(o: Option<pb::PlanOptions>) -> PlanOptions {
    o.map(Into::into).unwrap_or_default()
}

impl From<pb::PlaceRef> for PlaceRef {
    fn from(r: pb::PlaceRef) -> Self {
        PlaceRef { id: r.id, lat: r.pos.map(pb::Coord::lat), lon: r.pos.map(pb::Coord::lon), name: r.name, quay: r.quay, exact: r.exact, heading: r.heading }
    }
}

impl TryFrom<pb::PlanRequest> for PlanRequest {
    type Error = String;
    fn try_from(r: pb::PlanRequest) -> Result<Self, String> {
        use pb::plan_request::Start;
        let (from, onboard) = match r.start {
            Some(Start::From(f)) => (Some(f.into()), None),
            Some(Start::Onboard(o)) => (None, Some(OnboardRef { trip_id: o.trip_id, service_date: o.service_date, next_seq: o.next_seq.map(|s| s.min(u16::MAX as u32) as u16) })),
            None => (None, None),
        };
        let time = r.time.map(|t| Moment::try_from(i64::from(t))).transpose()?;
        let page = r.page.map(crate::plan::Page::try_from).transpose()?;
        Ok(PlanRequest { from, to: r.to.map(Into::into).unwrap_or_default(), time, arrive_by: r.arrive_by, onboard, options: options(r.options), page })
    }
}

impl TryFrom<pb::WalkRequest> for WalkRequest {
    type Error = String;
    fn try_from(r: pb::WalkRequest) -> Result<Self, String> {
        let time = r.time.map(|t| Moment::try_from(i64::from(t))).transpose()?;
        Ok(WalkRequest { from: r.from.map(Into::into).unwrap_or_default(), to: r.to.map(Into::into).unwrap_or_default(), options: options(r.options), limit_s: r.limit_s, time })
    }
}

// ------------------------------------------------------------------ shared journeys

fn number(v: f32) -> serde_json::Value {
    if v.fract() == 0.0 && v.abs() < 1e9 {
        return (v as i64).into();
    }
    v.to_string().parse::<f64>().map_or(serde_json::Value::Null, Into::into)
}

fn options_json(o: &pb::PlanOptions) -> serde_json::Map<String, serde_json::Value> {
    let j = PlanOptions::from(o.clone());
    let mut m = serde_json::Map::new();
    let mut put = |k: &str, v: serde_json::Value| {
        m.insert(k.to_string(), v);
    };
    if o.walk_speed.is_some() {
        put("walkSpeed", number(j.walk_speed));
    }
    if o.stairs() != pb::Stairs::Unspecified {
        put("stairs", j.stairs.into());
    }
    if o.escalators.is_some() {
        put("escalators", j.escalators.into());
    }
    if o.wheelchair.is_some() {
        put("wheelchair", j.wheelchair.into());
    }
    if o.hills() != pb::Hills::Unspecified {
        put("hills", j.hills.into());
    }
    if o.flatter_changes.is_some() {
        put("flatterChanges", j.flatter_changes.into());
    }
    if o.transfer_margin_s.is_some() {
        put("transferMarginS", j.transfer_margin_s.into());
    }
    if o.max_walk_min.is_some() {
        put("maxWalkMin", number(j.max_walk_min));
    }
    if let Some(modes) = j.modes {
        put("modes", modes.into());
    }
    if let Some(n) = j.max_transfers {
        put("maxTransfers", n.into());
    }
    m
}

fn options_of(m: &serde_json::Map<String, serde_json::Value>) -> pb::PlanOptions {
    let f = |k: &str| m.get(k).and_then(serde_json::Value::as_f64);
    let b = |k: &str| m.get(k).and_then(serde_json::Value::as_bool);
    let s = |k: &str| m.get(k).and_then(serde_json::Value::as_str).unwrap_or("");
    pb::PlanOptions {
        walk_speed: f("walkSpeed").map(|v| v as f32),
        stairs: (match s("stairs") {
            "ok" => pb::Stairs::Ok,
            "avoid" => pb::Stairs::Avoid,
            "never" => pb::Stairs::Never,
            _ => pb::Stairs::Unspecified,
        }) as i32,
        escalators: b("escalators"),
        wheelchair: b("wheelchair"),
        hills: (match s("hills") {
            "ignore" => pb::Hills::Ignore,
            "normal" => pb::Hills::Normal,
            "avoid" => pb::Hills::Avoid,
            _ => pb::Hills::Unspecified,
        }) as i32,
        flatter_changes: b("flatterChanges"),
        transfer_margin_s: f("transferMarginS").map(|v| v as i32),
        max_walk_min: f("maxWalkMin").map(|v| v as f32),
        modes: m.get("modes").and_then(serde_json::Value::as_array).into_iter().flatten().filter_map(|v| v.as_str()).map(|s| mode(s) as i32).filter(|&m| m != 0).collect(),
        max_transfers: f("maxTransfers").map(|v| v.max(0.0) as u32),
    }
}

fn end_of(e: crate::shares::End) -> pb::ShareEnd {
    pb::ShareEnd { title: e.title, subtitle: e.subtitle, pos: Some(coord(e.lng_lat)), kante_id: e.kante_id }
}

fn end(e: Option<pb::ShareEnd>, name: &str) -> Result<crate::shares::End, String> {
    let e = e.ok_or_else(|| format!("{name} is required"))?;
    let p = e.pos.ok_or_else(|| format!("{name}.pos is required"))?;
    Ok(crate::shares::End { title: e.title, subtitle: e.subtitle, lng_lat: [p.lon(), p.lat()], kante_id: e.kante_id })
}

impl From<crate::shares::Shared> for pb::SharedJourney {
    fn from(s: crate::shares::Shared) -> Self {
        pb::SharedJourney {
            from: Some(end_of(s.from)),
            to: Some(end_of(s.to)),
            mode: (match s.mode.as_str() {
                "dep" => pb::TimeMode::Depart,
                "arr" => pb::TimeMode::Arrive,
                _ => pb::TimeMode::Unspecified,
            }) as i32,
            at: ts(s.at),
            rides: s.rides,
            description: s.description,
            options: s.options.as_ref().map(options_of),
            core: s.core,
        }
    }
}

impl TryFrom<pb::SharedJourney> for crate::shares::Shared {
    type Error = String;
    fn try_from(s: pb::SharedJourney) -> Result<Self, String> {
        let mode = match s.mode() {
            pb::TimeMode::Depart => "dep",
            pb::TimeMode::Arrive => "arr",
            pb::TimeMode::Unspecified => "",
        };
        Ok(crate::shares::Shared {
            from: end(s.from, "from")?,
            to: end(s.to, "to")?,
            mode: mode.into(),
            at: i64::from(s.at),
            rides: s.rides,
            description: s.description,
            options: s.options.as_ref().map(options_json),
            core: s.core,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times_are_expected_and_aimed() {
        let quay = pb::Quay {
            id: "q".into(),
            noun: pb::QuayNoun::Edge as i32,
            pos: Some(ll(46.9, 7.4)),
            precision: pb::QuayPrecision::Edge as i32,
            modes: vec![pb::Mode::Tram as i32],
            ..Default::default()
        };
        let p = stop_call(3, quay, Some(1000), Some(1060), Some(120), None, None, false, false, true, Some((1, 3)));
        assert_eq!((p.arr, p.aimed_arr, p.dep, p.aimed_dep), (Some(1120), Some(1000), Some(1060), None));
        let o = p.occupancy.unwrap();
        assert_eq!((o.first(), o.second()), (pb::OccupancyLevel::Low, pb::OccupancyLevel::High));
        let q = p.quay.unwrap();
        assert_eq!((q.pos.unwrap().lat(), q.noun(), q.modes().collect::<Vec<_>>()), (46.9, pb::QuayNoun::Edge, vec![pb::Mode::Tram]));
    }

    #[test]
    fn a_path_is_an_encoded_polyline_of_1e7_degrees() {
        assert_eq!(polyline([(3_850_000, -12_020_000), (4_070_000, -12_095_000), (4_325_200, -12_645_300)]), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
        assert_eq!(path(&[[7.4402065, 46.9481075], [7.4402066, 46.9481075]]), polyline([(469_481_075, 74_402_065), (469_481_075, 74_402_066)]));
        let c = coord([7.4402064999999995, 46.9481075]);
        assert_eq!((c.lat_e7, c.lon_e7, c.lon()), (469_481_075, 74_402_065, 7.4402065));
    }
}
