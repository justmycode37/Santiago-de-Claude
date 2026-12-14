//! The engine's answers (`model.rs`) as the API's messages (`pb`, kante/proto), and the API's requests as the engine
//! takes them. Times follow the proto's convention: `arr`/`dep` expected, `aimed_*` as timetabled.

use crate::model;
use crate::moment::Moment;
use crate::pb;

/// A Unix time as the API's uint32 (good until 2106; a time before 1970 is 0).
fn ts(t: i64) -> u32 {
    t.clamp(0, i64::from(u32::MAX)) as u32
}

/// Seconds as the API's int32 (a duration far beyond its range is cut to it).
fn secs(s: i64) -> i32 {
    s.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
}

/// Degrees as the API's 10⁷ of a degree (a value off the earth, or no number, is cut to the range of an int32).
fn e7(deg: f64) -> i32 {
    (deg * 1e7).round() as i32
}

/// [lon, lat] as the API's position.
pub fn coord(p: [f64; 2]) -> pb::Coord {
    ll(p[1], p[0])
}

fn ll(lat: f64, lon: f64) -> pb::Coord {
    pb::Coord { lat_e7: e7(lat), lon_e7: e7(lon) }
}

impl pb::Coord {
    pub fn lat(self) -> f64 {
        f64::from(self.lat_e7) / 1e7
    }
    pub fn lon(self) -> f64 {
        f64::from(self.lon_e7) / 1e7
    }
}

/// A path as the API sends one: a Google encoded polyline of (lat, lon) in 10⁷ of a degree (precision 7), each point
/// as the difference from the one before. (A vehicle's hop, `HopWay.path`, is one at precision 5: kante_shapes::encode.)
pub fn polyline(pts: impl IntoIterator<Item = (i32, i32)>) -> String {
    fn put(out: &mut String, v: i64) {
        let mut v = if v < 0 { !(v << 1) } else { v << 1 };
        while v >= 0x20 {
            out.push((((v & 0x1f) | 0x20) as u8 + 63) as char);
            v >>= 5;
        }
        out.push((v as u8 + 63) as char);
    }
    let mut out = String::new();
    let (mut plat, mut plon) = (0i64, 0i64);
    for (lat, lon) in pts {
        let (lat, lon) = (i64::from(lat), i64::from(lon));
        put(&mut out, lat - plat);
        put(&mut out, lon - plon);
        (plat, plon) = (lat, lon);
    }
    out
}

/// [lon, lat] points as a path.
fn path(v: Vec<[f64; 2]>) -> String {
    polyline(v.into_iter().map(|[lon, lat]| (e7(lat), e7(lon))))
}

fn small(v: Vec<u16>) -> Vec<u32> {
    v.into_iter().map(u32::from).collect()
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

/// The engine's word for a mode (`kante_core::Mode::as_str`).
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

fn modes(v: Vec<&'static str>) -> Vec<i32> {
    v.into_iter().map(|m| mode(m) as i32).collect()
}

fn live_state(s: &str) -> i32 {
    use pb::LiveState as L;
    (match s {
        "observed" => L::Observed,
        "predicted" => L::Predicted,
        "timetable" => L::Timetable,
        "stale" => L::Stale,
        _ => L::Unspecified,
    }) as i32
}

fn live_source(s: &str) -> i32 {
    use pb::LiveSource as L;
    (match s {
        "siri-et" => L::SiriEt,
        "gtfs-rt" => L::GtfsRt,
        "siri-et+gtfs-rt" => L::SiriEtAndGtfsRt,
        _ => L::Unspecified,
    }) as i32
}

fn basis(s: &str) -> i32 {
    use pb::Basis as B;
    (match s {
        "observed-stop" => B::ObservedStop,
        "forecast" => B::Forecast,
        "timetable" => B::Timetable,
        _ => B::Unspecified,
    }) as i32
}

impl From<model::LineBadge> for pb::Line {
    fn from(l: model::LineBadge) -> Self {
        pb::Line { name: l.name, category: l.category, mode: mode(l.mode) as i32, operator: l.operator }
    }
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

impl From<model::Place> for pb::Place {
    fn from(p: model::Place) -> Self {
        use pb::PlaceKind as K;
        pb::Place {
            id: p.id,
            kind: (match p.kind {
                "station" => K::Station,
                "address" => K::Address,
                "poi" => K::Poi,
                "coord" => K::Coord,
                _ => K::Unspecified,
            }) as i32,
            name: p.name,
            detail: p.detail,
            pos: Some(ll(p.lat, p.lon)),
            modes: modes(p.modes.unwrap_or_default()),
            dist_m: p.dist_m,
            icon: p.icon,
            category: p.category,
            info: p.info.map(Into::into),
            prominence: p.prominence,
            tag: p.tag,
            // set only where the id does not say them (engine.proto): every station's id does today
            country: None,
            station_key: None,
        }
    }
}

impl From<model::QuaySide> for pb::QuaySide {
    fn from(s: model::QuaySide) -> Self {
        use pb::{Compass as C, SideOf as O};
        pb::QuaySide {
            street: s.street,
            side: (match s.side {
                "N" => C::N,
                "NE" => C::Ne,
                "E" => C::E,
                "SE" => C::Se,
                "S" => C::S,
                "SW" => C::Sw,
                "W" => C::W,
                "NW" => C::Nw,
                _ => C::Unspecified,
            }) as i32,
            of: (match s.of {
                "road" => O::Road,
                "tram-track" => O::TramTrack,
                "rail-track" => O::RailTrack,
                _ => O::Unspecified,
            }) as i32,
            text: s.text,
        }
    }
}

impl From<model::Quay> for pb::Quay {
    fn from(q: model::Quay) -> Self {
        use pb::{QuayAccess as A, QuayNoun as N, QuayPrecision as P};
        pb::Quay {
            id: q.id,
            sloid: q.sloid,
            station_id: q.station_id,
            station_name: q.station_name,
            label: q.label,
            sectors: q.sectors,
            noun: (match q.noun {
                "stop" => N::Stop,
                "edge" => N::Edge,
                "track" => N::Track,
                "pier" => N::Pier,
                "bay" => N::Bay,
                _ => N::Unspecified,
            }) as i32,
            pos: Some(ll(q.lat, q.lon)),
            precision: (match q.precision {
                "edge" => P::Edge,
                "edge-at-station" => P::EdgeAtStation,
                "station" => P::Station,
                _ => P::Unspecified,
            }) as i32,
            level: q.level,
            side: q.side.map(Into::into),
            access: (match q.access {
                Some("autonomous") => A::Autonomous,
                Some("assisted") => A::Assisted,
                Some("assisted-on-notice") => A::AssistedOnNotice,
                Some("not-accessible") => A::NotAccessible,
                _ => A::Unspecified,
            }) as i32,
            modes: modes(q.modes),
        }
    }
}

impl From<model::StopCall> for pb::StopCall {
    fn from(c: model::StopCall) -> Self {
        pb::StopCall {
            seq: c.seq.into(),
            quay: Some(c.quay.into()),
            arr: c.arr.map(|a| a + c.arr_delay_s.unwrap_or(0) as i64).map(ts),
            dep: c.dep.map(|d| d + c.dep_delay_s.unwrap_or(0) as i64).map(ts),
            // (a live time without a delay has no timetable time: an extra journey's stop the feed gave none for)
            aimed_arr: c.arr.filter(|_| !c.live || c.arr_delay_s.is_some()).map(ts),
            aimed_dep: c.dep.filter(|_| !c.live || c.dep_delay_s.is_some()).map(ts),
            planned_label: c.planned_label,
            skipped: c.skipped,
            on_request: c.on_request,
            live: c.live,
            occupancy: c.occupancy.map(|(first, second)| pb::Occupancy { first: first.into(), second: second.into() }),
        }
    }
}

impl From<model::LiveInfo> for pb::LiveInfo {
    fn from(i: model::LiveInfo) -> Self {
        use pb::ObservedKind as K;
        pb::LiveInfo {
            state: live_state(i.state),
            source: i.source.map_or(0, live_source),
            observed_seq: i.observed_seq.map(u32::from),
            observed_kind: (match i.observed_kind {
                Some("arr") => K::Arr,
                Some("dep") => K::Dep,
                Some("arr+dep") => K::ArrAndDep,
                _ => K::Unspecified,
            }) as i32,
            updated_at: i.updated_at.map(ts),
            age_s: i.age_s.map(secs),
            inaccurate: i.inaccurate,
            congestion: i.congestion,
        }
    }
}

fn span(s: Option<[f32; 2]>) -> Option<pb::Span> {
    s.map(|[start, end]| pb::Span { start, end })
}

fn motion(m: Option<[f32; 3]>, len: Option<f32>) -> Option<pb::Motion> {
    m.map(|[accel, brake, cruise]| pb::Motion { accel, brake, cruise, len_m: len.unwrap_or(0.0) })
}

fn hop_way(path: Option<String>, straight: bool, s: Option<[f32; 2]>, m: Option<[f32; 3]>, len: Option<f32>) -> Option<pb::HopWay> {
    (path.is_some() || straight || s.is_some() || m.is_some()).then(|| pb::HopWay { path, straight, span: span(s), motion: motion(m, len) })
}

impl From<model::Position> for pb::Position {
    fn from(p: model::Position) -> Self {
        use pb::PositionState as S;
        pb::Position {
            state: (match p.state {
                "before-start" => S::BeforeStart,
                "at" => S::At,
                "between" => S::Between,
                "ended" => S::Ended,
                _ => S::Unspecified,
            }) as i32,
            seq: p.seq.into(),
            from: Some(coord(p.from)),
            to: Some(coord(p.to)),
            frac: p.frac,
            basis: basis(p.basis),
            t: ts(p.t),
            next_seq: p.next_seq.map(u32::from),
            dep: p.dep.map(ts),
            arr: p.arr.map(ts),
            way: hop_way(p.hop_path, p.hop_straight, p.hop_span, p.motion, p.hop_len),
            point: p.point.map(coord),
            heading: p.heading,
        }
    }
}

impl From<model::Departure> for pb::Departure {
    fn from(d: model::Departure) -> Self {
        pb::Departure {
            line: Some(d.line.into()),
            headsign: d.headsign,
            number: d.number,
            trip_id: d.trip_id,
            service_date: d.service_date,
            seq: d.seq.into(),
            dep: ts(d.dep + d.delay_s.unwrap_or(0) as i64),
            aimed_dep: (!d.live || d.delay_s.is_some()).then(|| ts(d.dep)),
            live: d.live,
            cancelled: d.cancelled,
            quay_id: d.quay_id,
            planned_label: d.planned_label,
            towards: d.towards,
            bearing: d.bearing,
            headway_s: d.headway_s.map(u32::from),
            // the engine's first feed (engine.proto: empty); with more feeds than one, the feed's id from
            // `Timetable::trip_feed` (stream C, docs/dach/contracts.md)
            feed: String::new(),
        }
    }
}

impl From<model::DeparturesResponse> for pb::DeparturesResponse {
    fn from(r: model::DeparturesResponse) -> Self {
        pb::DeparturesResponse {
            station: Some(r.station.into()),
            quays: r.quays.into_iter().map(Into::into).collect(),
            departures: r.departures.into_iter().map(Into::into).collect(),
            realtime: r.realtime,
            top_ups: r.top_ups.into_iter().map(|(quay_id, d)| pb::QuayDepartures { quay_id, departures: d.into_iter().map(Into::into).collect() }).collect(),
        }
    }
}

impl From<model::TripResponse> for pb::Trip {
    fn from(t: model::TripResponse) -> Self {
        pb::Trip {
            trip_id: t.trip_id,
            service_date: t.service_date,
            line: Some(t.line.into()),
            headsign: t.headsign,
            number: t.number,
            calls: t.calls.into_iter().map(Into::into).collect(),
            geometry: path(t.geometry),
            path: path(t.path),
            path_at: t.path_at,
            straight_hops: small(t.straight_hops),
            live: live_state(t.live),
            cancelled: t.cancelled,
            headway_s: t.headway_s.map(u32::from),
            live_info: Some(t.live_info.into()),
            position: t.position.map(Into::into),
            extra: t.extra,
            feed: String::new(),
        }
    }
}

impl From<model::Vehicle> for pb::Vehicle {
    fn from(v: model::Vehicle) -> Self {
        pb::Vehicle {
            trip_id: v.trip_id,
            service_date: v.service_date,
            line: Some(v.line.into()),
            headsign: v.headsign,
            from: Some(coord(v.from)),
            to: Some(coord(v.to)),
            dep: ts(v.dep),
            arr: ts(v.arr),
            next_stop: v.next_stop,
            next_seq: v.next_seq.into(),
            live: live_state(v.live),
            frac: v.frac,
            basis: basis(v.basis),
            live_info: Some(v.live_info.into()),
            extra: v.extra,
            way: hop_way(v.hop_path, v.hop_straight, v.hop_span, v.motion, v.hop_len),
            point: v.point.map(coord),
            heading: v.heading,
            onward: v.onward.map(|o| pb::Onward {
                next_seq: o.next_seq.into(),
                to: Some(coord(o.to)),
                dep: ts(o.dep),
                arr: ts(o.arr),
                way: hop_way(o.hop_path, o.hop_straight, o.hop_span, o.motion, o.hop_len),
            }),
            behind: v.behind.map(|b| pb::HopWay { path: Some(b.hop_path), straight: false, span: span(b.hop_span), motion: None }),
        }
    }
}

impl From<model::VehiclesResponse> for pb::VehiclesResponse {
    fn from(r: model::VehiclesResponse) -> Self {
        pb::VehiclesResponse { t: ts(r.t), vehicles: r.vehicles.into_iter().map(Into::into).collect() }
    }
}

impl From<model::Due> for pb::Due {
    fn from(d: model::Due) -> Self {
        use pb::DueState as S;
        pb::Due {
            trip_id: d.trip_id,
            service_date: d.service_date,
            seq: d.seq.into(),
            line: Some(d.line.into()),
            headsign: d.headsign,
            number: d.number,
            vias: d.vias,
            quay_id: d.quay_id,
            quay_label: d.quay_label,
            planned_label: d.planned_label,
            arr: d.arr.map(ts),
            dep: d.dep.map(ts),
            delay_s: d.delay_s,
            cancelled: d.cancelled,
            approach_bearing: d.approach_bearing,
            depart_bearing: d.depart_bearing,
            state: (match d.state {
                "approaching" => S::Approaching,
                "at-stop" => S::AtStop,
                "departed" => S::Departed,
                _ => S::Unspecified,
            }) as i32,
            eta_s: secs(d.eta_s),
            live_info: Some(d.live_info.into()),
            extra: d.extra,
            profiled: d.profiled,
            forecast_arr: d.forecast_arr.map(ts),
            forecast_dep: d.forecast_dep.map(ts),
            aimed_arr: d.aimed_arr.map(ts),
            aimed_dep: d.aimed_dep.map(ts),
            pickup: d.pickup,
            serves_to: d.serves_to,
            prev_stop: d.prev_stop.map(coord),
            next_stop: d.next_stop.map(coord),
        }
    }
}

impl From<model::DueResponse> for pb::DueResponse {
    fn from(r: model::DueResponse) -> Self {
        pb::DueResponse { t: ts(r.t), complete: r.complete, truncated: r.truncated, due: r.due.into_iter().map(Into::into).collect() }
    }
}

impl From<model::IdentifyResponse> for pb::IdentifyResponse {
    fn from(r: model::IdentifyResponse) -> Self {
        use pb::{IdentifyResult as R, LineEvidence as E};
        pb::IdentifyResponse {
            t: ts(r.t),
            result: (match r.result {
                "match" => R::Match,
                "ambiguous" => R::Ambiguous,
                "none" => R::None,
                _ => R::Unspecified,
            }) as i32,
            confidence: r.confidence,
            candidates: r
                .candidates
                .into_iter()
                .map(|c| pb::IdentifyCandidate {
                    trip_id: c.trip_id,
                    service_date: c.service_date,
                    score: c.score,
                    line: Some(c.line.into()),
                    headsign: c.headsign,
                    seq: c.seq.into(),
                    quay_id: c.quay_id,
                    downstream: c.downstream.into_iter().map(|d| pb::DownstreamStop { seq: d.seq.into(), station: d.station, quay_id: d.quay_id, arr: d.arr.map(ts) }).collect(),
                    evidence: Some(pb::IdentifyEvidence {
                        line: (match c.evidence.line {
                            "exact" => E::Exact,
                            "confusable" => E::Confusable,
                            "unseen" => E::Unseen,
                            _ => E::Unspecified,
                        }) as i32,
                        text: c.evidence.text,
                        distance_m: c.evidence.distance_m,
                        time_off_s: secs(c.evidence.time_off_s),
                        bearing_diff: c.evidence.bearing_diff,
                    }),
                    live_info: Some(c.live_info.into()),
                    extra: c.extra,
                })
                .collect(),
        }
    }
}

impl From<model::MatchNext> for pb::MatchNext {
    fn from(n: model::MatchNext) -> Self {
        pb::MatchNext { trip_id: n.trip_id, service_date: n.service_date, to_seq: n.to_seq.map(u32::from) }
    }
}

impl From<model::MatchResponse> for pb::MatchResponse {
    fn from(r: model::MatchResponse) -> Self {
        use pb::MatchReason as R;
        pb::MatchResponse {
            r#match: r.matched.map(|m| pb::MatchRef {
                trip_id: m.trip_id,
                service_date: m.service_date,
                from_seq: m.from_seq.into(),
                to_seq: m.to_seq.map(u32::from),
                then: m.then.into_iter().map(Into::into).collect(),
            }),
            candidates: r.candidates as u32,
            reason: (match r.reason {
                "unique" => R::Unique,
                "ambiguous" => R::Ambiguous,
                "none" => R::None,
                _ => R::Unspecified,
            }) as i32,
        }
    }
}

// ------------------------------------------------------------------ journeys and walks

impl From<model::WalkPoint> for pb::WalkPoint {
    fn from(p: model::WalkPoint) -> Self {
        pb::WalkPoint { name: p.name, pos: Some(ll(p.lat, p.lon)), quay: p.quay.map(Into::into) }
    }
}

impl From<model::WalkDoor> for pb::WalkDoor {
    fn from(d: model::WalkDoor) -> Self {
        use pb::{DoorKind as K, Wheelchair as W};
        pb::WalkDoor {
            pos: Some(ll(d.lat, d.lon)),
            kind: (match d.kind {
                "main" => K::Main,
                "yes" => K::Yes,
                "shop" => K::Shop,
                "home" => K::Home,
                "staircase" => K::Staircase,
                "service" => K::Service,
                "exit" => K::Exit,
                "emergency" => K::Emergency,
                "garage" => K::Garage,
                "private" => K::Private,
                "addr" => K::Address,
                _ => K::Unspecified,
            }) as i32,
            addr: d.addr,
            wheelchair: (match d.wheelchair {
                Some("yes") => W::Yes,
                Some("no") => W::No,
                Some("limited") => W::Limited,
                _ => W::Unspecified,
            }) as i32,
        }
    }
}

fn step_kind(s: &str) -> i32 {
    use pb::WalkStepKind as K;
    (match s {
        "depart" => K::Depart,
        "walk" => K::Walk,
        "cross" => K::Cross,
        "stairs-up" => K::StairsUp,
        "stairs-down" => K::StairsDown,
        "escalator-up" => K::EscalatorUp,
        "escalator-down" => K::EscalatorDown,
        "lift" => K::Lift,
        "ramp-up" => K::RampUp,
        "ramp-down" => K::RampDown,
        "enter" => K::Enter,
        "exit" => K::Exit,
        "platform" => K::Platform,
        "arrive" => K::Arrive,
        _ => K::Unspecified,
    }) as i32
}

impl From<model::WalkLeg> for pb::Walk {
    fn from(w: model::WalkLeg) -> Self {
        use pb::{CoverKind as C, WalkKind as K};
        pb::Walk {
            kind: (match w.kind {
                "access" => K::Access,
                "transfer" => K::Transfer,
                "egress" => K::Egress,
                "direct" => K::Direct,
                _ => K::Unspecified,
            }) as i32,
            from: Some(w.from.into()),
            to: Some(w.to.into()),
            dep: ts(w.dep),
            arr: ts(w.arr),
            duration_s: secs(w.duration_s),
            distance_m: w.distance_m,
            climb_m: w.climb_m,
            descent_m: w.descent_m,
            flatter: w.flatter.map(|f| pb::FlatterWay { extra_s: secs(f.extra_s), less_climb_m: f.less_climb_m }),
            stairs_up: w.stairs_up.into(),
            stairs_down: w.stairs_down.into(),
            lifts: w.lifts.into(),
            escalators: w.escalators.into(),
            step_free: w.step_free,
            unmapped_level_changes: w.unmapped_level_changes.into(),
            closed_m: w.closed_m,
            slack_s: w.slack_s.map(secs),
            official_min_s: w.official_min_s.map(u32::from),
            approximate: w.approximate,
            geometry: path(w.geometry),
            levels: w.levels.into_iter().map(|level| pb::Floor { level }).collect(),
            steps: w
                .steps
                .into_iter()
                .map(|s| pb::WalkStep { kind: step_kind(s.kind), text: s.text, dist_m: s.dist_m, dur_s: s.dur_s, name: s.name, level: s.level, to_level: s.to_level, from: s.from, to: s.to })
                .collect(),
            door: w.door.map(Into::into),
            start_door: w.start_door.map(Into::into),
            covered: w
                .covered
                .into_iter()
                .map(|c| pb::Covered {
                    kind: (match c.kind {
                        "arcade" => C::Arcade,
                        "passage" => C::Passage,
                        "underpass" => C::Underpass,
                        "indoors" => C::Indoors,
                        _ => C::Unspecified,
                    }) as i32,
                    from: c.from,
                    to: c.to,
                })
                .collect(),
            approx_start: w.approx_start,
            approx_end: w.approx_end,
            network: w.network.map(|[from, to]| pb::Range { from, to }),
            no_step_free_door: w.no_step_free_door,
        }
    }
}

impl From<model::OtherWay> for pb::OtherWay {
    fn from(o: model::OtherWay) -> Self {
        use pb::other_way::Way;
        let way = match o.kind {
            "ride" => Way::Ride(pb::OtherRide {
                line: o.line.map(Into::into),
                headsign: o.headsign.unwrap_or_default(),
                trip_id: o.trip_id.unwrap_or_default(),
                service_date: o.service_date.unwrap_or_default(),
                board: o.board.map(Into::into),
                alight: o.alight.map(Into::into),
            }),
            "stay" => Way::Stay(pb::OtherStay {
                alight: o.alight.map(Into::into),
                line: o.line.map(Into::into),
                headsign: o.headsign.unwrap_or_default(),
                trip_id: o.trip_id.unwrap_or_default(),
                service_date: o.service_date.unwrap_or_default(),
            }),
            _ => Way::Walk(pb::OtherWalk {}),
        };
        pb::OtherWay { way: Some(way), walk_s: secs(o.walk_s), dep: ts(o.dep), arr: ts(o.arr) }
    }
}

impl From<model::RideLeg> for pb::RideLeg {
    fn from(r: model::RideLeg) -> Self {
        pb::RideLeg {
            line: Some(r.line.into()),
            headsign: r.headsign,
            number: r.number,
            trip_id: r.trip_id,
            service_date: r.service_date,
            from: Some(r.from.into()),
            to: Some(r.to.into()),
            intermediate: r.intermediate.into_iter().map(Into::into).collect(),
            geometry: path(r.geometry),
            path: path(r.path),
            path_at: r.path_at,
            straight_hops: small(r.straight_hops),
            stay_on_board: r.stay_on_board,
            onboard: r.onboard,
            headway_s: r.headway_s.map(u32::from),
            cancelled: r.cancelled,
            live: live_state(r.live),
            towards: r.towards,
            bearing: r.bearing,
            other_ways: r.other_ways.into_iter().map(Into::into).collect(),
            change_stops: r
                .change_stops
                .into_iter()
                .map(|c| pb::ChangeStop { alight: Some(c.alight.into()), board: Some(c.board.into()), walk_s: secs(c.walk_s), spare_s: secs(c.spare_s), planned: c.planned })
                .collect(),
            bikes: r.bikes.into(),
            feed: String::new(),
        }
    }
}

impl From<model::Journey> for pb::Journey {
    fn from(j: model::Journey) -> Self {
        use pb::{leg::Kind, AlertKind as K, AlertSeverity as S};
        pb::Journey {
            id: j.id,
            dep: ts(j.dep),
            arr: ts(j.arr),
            duration_s: secs(j.duration_s),
            transfers: j.transfers.into(),
            walk_s: secs(j.walk_s),
            walk_m: j.walk_m,
            legs: j
                .legs
                .into_iter()
                .map(|l| pb::Leg {
                    kind: Some(match l {
                        model::Leg::Ride(r) => Kind::Ride(r.into()),
                        model::Leg::Walk(w) => Kind::Walk(w.into()),
                    }),
                })
                .collect(),
            alerts: j
                .alerts
                .into_iter()
                .map(|a| pb::JourneyAlert {
                    severity: (match a.severity {
                        "info" => S::Info,
                        "warning" => S::Warning,
                        "severe" => S::Severe,
                        _ => S::Unspecified,
                    }) as i32,
                    kind: (match a.kind {
                        "missed-connection" => K::MissedConnection,
                        "tight-change" => K::TightChange,
                        "cancelled" => K::Cancelled,
                        "delay" => K::Delay,
                        "platform-change" => K::PlatformChange,
                        "long-walk" => K::LongWalk,
                        "other" => K::Other,
                        _ => K::Unspecified,
                    }) as i32,
                    leg: a.leg.map(|l| l as u32),
                    text: a.text,
                })
                .collect(),
        }
    }
}

impl From<model::PlanResponse> for pb::PlanResponse {
    fn from(r: model::PlanResponse) -> Self {
        pb::PlanResponse {
            from: Some(r.from.into()),
            to: Some(r.to.into()),
            journeys: r.journeys.into_iter().map(Into::into).collect(),
            walk_only: r.walk_only.map(Into::into),
            earlier: r.earlier,
            later: r.later,
            took_ms: r.took_ms,
            realtime: r.realtime,
        }
    }
}

// ------------------------------------------------------------------ the engine

impl From<model::FeedStatus> for pb::FeedStatus {
    fn from(f: model::FeedStatus) -> Self {
        use pb::Feed as F;
        pb::FeedStatus {
            name: (match f.name {
                "siri-et" => F::SiriEt,
                "gtfs-rt" => F::GtfsRt,
                _ => F::Unspecified,
            }) as i32,
            updated_at: f.updated_at.map(ts),
            polled_at: f.polled_at.map(ts),
            journeys: f.journeys.map(|n| n as u32),
            matched: f.matched.map(|n| n as u32),
            error: f.error,
        }
    }
}

impl From<model::RealtimeMeta> for pb::RealtimeMeta {
    fn from(r: model::RealtimeMeta) -> Self {
        pb::RealtimeMeta {
            enabled: r.enabled,
            source: r.source.as_deref().map_or(0, live_source),
            updated_at: r.updated_at.map(ts),
            trips: r.trips.map(|n| n as u32),
            extras: r.extras.map(|n| n as u32),
            error: r.error,
            feeds: r.feeds.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<model::Region> for pb::Region {
    fn from(r: model::Region) -> Self {
        let [w, s, e, n] = r.bounds;
        pb::Region {
            id: r.id.to_string(),
            name: r.name.to_string(),
            countries: r.countries.into_iter().map(str::to_string).collect(),
            bounds: Some(pb::BBox { south_west: Some(ll(s, w)), north_east: Some(ll(n, e)) }),
            valid_from: r.valid_from,
            valid_to: r.valid_to,
            features: r.features.into_iter().map(str::to_string).collect(),
            attribution: r.attribution,
            feeds: r
                .feeds
                .into_iter()
                .map(|f| pb::FeedInfo { id: f.id, name: f.name, version: f.version, valid_from: f.valid_from, valid_to: f.valid_to, realtime: f.realtime.map(Into::into) })
                .collect(),
        }
    }
}

impl From<model::MetaResponse> for pb::Meta {
    fn from(m: model::MetaResponse) -> Self {
        let [w, s, e, n] = m.walk_bbox;
        let c = m.counts;
        pb::Meta {
            feed_version: m.feed_version,
            valid_from: m.valid_from,
            valid_to: m.valid_to,
            walk_bbox: Some(pb::BBox { south_west: Some(ll(s, w)), north_east: Some(ll(n, e)) }),
            realtime: Some(m.realtime.into()),
            features: m.features.into_iter().map(str::to_string).collect(),
            counts: Some(pb::Counts {
                stations: c.stations as u32,
                quays: c.quays as u32,
                trips: c.trips as u32,
                walk_edges: c.walk_edges as u32,
                doors: c.doors as u32,
                register_doors: c.register_doors as u32,
                sloped_edges: c.sloped_edges as u32,
            }),
            attribution: m.attribution.into_iter().map(str::to_string).collect(),
            commit: m.commit.map(str::to_string),
            release: m.release,
            regions: m.regions.into_iter().map(Into::into).collect(),
            // (stream T lists its tile sets here)
            tiles: Vec::new(),
        }
    }
}

// ------------------------------------------------------------------ requests

/// [west, south, east, north] of a box.
pub fn bbox(b: Option<pb::BBox>) -> Vec<f64> {
    match b {
        Some(pb::BBox { south_west: Some(sw), north_east: Some(ne) }) => vec![sw.lon(), sw.lat(), ne.lon(), ne.lat()],
        _ => Vec::new(),
    }
}

impl From<pb::PlanOptions> for model::PlanOptions {
    fn from(o: pb::PlanOptions) -> Self {
        let d = model::PlanOptions::default();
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
        model::PlanOptions {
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

fn options(o: Option<pb::PlanOptions>) -> model::PlanOptions {
    o.map(Into::into).unwrap_or_default()
}

impl From<pb::PlaceRef> for model::PlaceRef {
    fn from(r: pb::PlaceRef) -> Self {
        model::PlaceRef { id: r.id, lat: r.pos.map(pb::Coord::lat), lon: r.pos.map(pb::Coord::lon), name: r.name, quay: r.quay, exact: r.exact, heading: r.heading }
    }
}

/// A plan request as the planner takes it; its time and page are checked (moment.rs): Err is why not.
impl TryFrom<pb::PlanRequest> for model::PlanRequest {
    type Error = String;
    fn try_from(r: pb::PlanRequest) -> Result<Self, String> {
        use pb::plan_request::Start;
        let (from, onboard) = match r.start {
            Some(Start::From(f)) => (Some(f.into()), None),
            Some(Start::Onboard(o)) => (None, Some(model::OnboardRef { trip_id: o.trip_id, service_date: o.service_date, next_seq: o.next_seq.map(|s| s.min(u16::MAX as u32) as u16) })),
            None => (None, None),
        };
        let time = r.time.map(|t| Moment::try_from(i64::from(t))).transpose()?;
        let page = r.page.map(crate::plan::Page::try_from).transpose()?;
        Ok(model::PlanRequest { from, to: r.to.map(Into::into).unwrap_or_default(), time, arrive_by: r.arrive_by, onboard, options: options(r.options), page })
    }
}

/// A walk request as the planner takes it; its time is checked (moment.rs).
impl TryFrom<pb::WalkRequest> for model::WalkRequest {
    type Error = String;
    fn try_from(r: pb::WalkRequest) -> Result<Self, String> {
        let time = r.time.map(|t| Moment::try_from(i64::from(t))).transpose()?;
        Ok(model::WalkRequest { from: r.from.map(Into::into).unwrap_or_default(), to: r.to.map(Into::into).unwrap_or_default(), options: options(r.options), limit_s: r.limit_s, time })
    }
}

impl From<pb::ReachRequest> for crate::api::ReachRequest {
    fn from(r: pb::ReachRequest) -> Self {
        crate::api::ReachRequest { from: r.from.map(Into::into).unwrap_or_default(), options: options(r.options) }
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

// ------------------------------------------------------------------ shared journeys

/// A float as JSON writes the number the app sent: 1.3, not the float's 1.2999999523162842; 20, not 20.0.
fn number(v: f32) -> serde_json::Value {
    if v.fract() == 0.0 && v.abs() < 1e9 {
        return (v as i64).into();
    }
    v.to_string().parse::<f64>().map_or(serde_json::Value::Null, Into::into)
}

/// The routing options as a shared journey keeps them (the app's names: `walkSpeed`, `stairs: "avoid"` …), written
/// as the JSON the app sent would be.
fn options_json(o: &pb::PlanOptions) -> serde_json::Map<String, serde_json::Value> {
    let j = model::PlanOptions::from(o.clone());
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

/// A kept journey's options (as the app sent them) as the API's.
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

/// A journey to keep, as a JSON one is kept (so the same journey is kept once, sent either way); Err: an end missing.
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
        let quay = model::Quay {
            id: "q".into(),
            sloid: String::new(),
            station_id: String::new(),
            station_name: String::new(),
            label: String::new(),
            sectors: None,
            noun: "edge",
            lat: 46.9,
            lon: 7.4,
            precision: "edge",
            level: None,
            side: None,
            access: None,
            modes: vec!["tram"],
        };
        let c = model::StopCall { seq: 3, quay, arr: Some(1000), dep: Some(1060), arr_delay_s: Some(120), dep_delay_s: None, planned_label: None, skipped: false, on_request: false, live: true, occupancy: Some((1, 3)) };
        let p = pb::StopCall::from(c);
        // (a live time without a delay: an extra journey's, the feed gave no timetable time for it)
        assert_eq!((p.arr, p.aimed_arr, p.dep, p.aimed_dep), (Some(1120), Some(1000), Some(1060), None));
        let o = p.occupancy.unwrap();
        assert_eq!((o.first(), o.second()), (pb::OccupancyLevel::Low, pb::OccupancyLevel::High));
        let q = p.quay.unwrap();
        assert_eq!((q.pos.unwrap().lat(), q.noun(), q.modes().collect::<Vec<_>>()), (46.9, pb::QuayNoun::Edge, vec![pb::Mode::Tram]));
    }

    #[test]
    fn a_path_is_an_encoded_polyline_of_1e7_degrees() {
        // Google's example (precision 5), its points given in 10⁵ of a degree
        assert_eq!(polyline([(3_850_000, -12_020_000), (4_070_000, -12_095_000), (4_325_200, -12_645_300)]), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
        // as the API sends one: no precision lost from the engine's 10⁷ of a degree
        assert_eq!(path(vec![[7.4402065, 46.9481075], [7.4402066, 46.9481075]]), polyline([(469_481_075, 74_402_065), (469_481_075, 74_402_066)]));
        let c = coord([7.4402064999999995, 46.9481075]);
        assert_eq!((c.lat_e7, c.lon_e7, c.lon()), (469_481_075, 74_402_065, 7.4402065));
    }
}
