//! The service alerts (SIRI-SX, `kante_rt::situations`) as the API gives them: `Situations`, and the short ones put
//! on a station's departures and on a journey's rides (kante/docs/LIVE-API.md, "Service alerts").
//!
//! `live.rs` keeps the last document's situations, tied to the timetable, in `App::situations`. Without it (no key,
//! or the feed has not answered for half an hour) `Situations` answers `available: false` and departures and rides
//! carry none: the app then shows nothing rather than "no disruptions".

use crate::liveapi;
use crate::moment::Moment;
use crate::pb;
use crate::state::App;
use kante_core::{LineIdx, StationIdx};
use kante_rt::{Resolved, Severity, SituationIndex, SituationKeys};
use std::sync::Arc;

/// How far ahead a departure board's alerts look: a station's alerts valid in the next hour.
const BOARD_AHEAD_S: i64 = 3600;

fn severity(s: Severity) -> i32 {
    use pb::SituationSeverity as S;
    (match s {
        Severity::Unknown => S::Unspecified,
        Severity::NoImpact => S::NoImpact,
        Severity::Slight => S::Slight,
        Severity::Normal => S::Normal,
        Severity::Severe => S::Severe,
        Severity::VerySevere => S::VerySevere,
    }) as i32
}

fn ts(t: i64) -> Option<u32> {
    u32::try_from(t).ok()
}

fn index(app: &App) -> Option<(Arc<SituationIndex>, &SituationKeys)> {
    let idx = app.situations.read().clone()?;
    Some((idx, app.situation_keys.get()?))
}

fn short(r: &Resolved, lang: &str) -> pb::SituationRef {
    let s = &r.situation;
    pb::SituationRef { id: s.id.clone(), severity: severity(s.severity), summary: s.text(lang).map(|t| t.summary.clone()).unwrap_or_default(), version: s.version }
}

fn whole(app: &App, r: &Resolved, lang: &str) -> pb::Situation {
    let s = &r.situation;
    let t = s.text(lang).cloned().unwrap_or_default();
    let tt = &app.tt;
    pb::Situation {
        id: s.id.clone(),
        severity: severity(s.severity),
        summary: t.summary,
        description: t.description,
        reason: t.reason,
        consequence: t.consequence,
        recommendation: t.recommendation,
        duration: t.duration,
        lang: t.lang,
        periods: s.periods.iter().map(|&(a, b)| pb::ValidityPeriod { start: ts(a), end: b.and_then(ts) }).collect(),
        station_ids: r.stations.iter().map(|&st| format!("st:{}", tt.stations[st as usize].gtfs_id)).collect(),
        station_names: r.stations.iter().map(|&st| tt.stations[st as usize].name.clone()).collect(),
        lines: s.lines.iter().map(|l| l.name.clone()).filter(|n| !n.is_empty()).fold(Vec::new(), |mut v, n| {
            if !v.contains(&n) {
                v.push(n);
            }
            v
        }),
        cause: s.cause.clone(),
        planned: s.planned,
        priority: (s.priority > 0).then_some(u32::from(s.priority)),
        version: s.version,
    }
}

/// `Situations`.
pub fn query(app: &App, r: pb::SituationsRequest) -> Result<pb::SituationsResponse, String> {
    let bbox = match r.bbox {
        None => None,
        Some(pb::BBox { south_west: Some(sw), north_east: Some(ne) }) if sw.lon() <= ne.lon() && sw.lat() <= ne.lat() => {
            Some([sw.lon(), sw.lat(), ne.lon(), ne.lat()])
        }
        Some(_) => return Err("bbox needs both corners, south_west below and left of north_east".into()),
    };
    let now = Moment::now().unix();
    let from = r.from.map_or(now, i64::from);
    let to = r.to.map_or(from, i64::from);
    if to < from {
        return Err("to is before from".into());
    }
    if to - from > 400 * 86_400 {
        return Err("the window is longer than 400 days".into());
    }
    let limit = r.limit.unwrap_or(50).clamp(1, 200) as usize;
    let lang = r.lang.unwrap_or_default();
    let Some((idx, keys)) = index(app) else {
        return Ok(pb::SituationsResponse { situations: vec![], available: false, updated_at: None });
    };
    // by id: these, whenever they hold (the whole text of alerts a board or a ride carried)
    if !r.ids.is_empty() {
        let situations = idx.items.iter().filter(|s| r.ids.contains(&s.situation.id)).take(limit).map(|s| whole(app, s, &lang)).collect();
        return Ok(pb::SituationsResponse { situations, available: true, updated_at: ts(idx.timestamp) });
    }
    let mut stations: Vec<StationIdx> = Vec::new();
    for s in &r.stations {
        match liveapi::station_of(app, s).or_else(|| keys.station_of(s)) {
            Some(st) => stations.push(st),
            None => return Err(format!("unknown station {s}")),
        }
    }
    // the lines calling at those stations, for situations that name a line and no station
    let lines_here: Vec<Vec<LineIdx>> = stations.iter().map(|&st| keys.lines_at(&app.tt, st)).collect();
    let names: Vec<String> = r.lines.iter().map(|l| kante_rt::situations::norm_line(l)).filter(|l| !l.is_empty()).collect();
    let any_filter = !stations.is_empty() || !names.is_empty() || bbox.is_some();
    let situations = idx
        .active(from, to)
        .filter(|s| {
            !any_filter
                || stations.iter().zip(&lines_here).any(|(&st, here)| s.at_station(st, here))
                || s.line_names.iter().any(|n| names.contains(n))
                || bbox.is_some_and(|b| s.in_area(&app.tt, keys, b))
        })
        .take(limit)
        .map(|s| whole(app, s, &lang))
        .collect();
    Ok(pb::SituationsResponse { situations, available: true, updated_at: ts(idx.timestamp) })
}

/// Puts on a departure board the alerts of its station valid in the hour from `t`.
pub fn on_departures(app: &App, d: &mut pb::DeparturesResponse, t: i64, lang: &str) {
    let Some((idx, keys)) = index(app) else { return };
    let Some(st) = d.station.as_ref().and_then(|p| liveapi::station_of(app, &p.id)) else { return };
    let here = keys.lines_at(&app.tt, st);
    d.situations = idx.at_station(st, &here, t, t + BOARD_AHEAD_S).into_iter().map(|s| short(s, lang)).collect();
}

/// The station of a boarding point the API gave: by its station's id, else by its own.
fn station_of_quay(app: &App, q: Option<&pb::Quay>) -> Option<StationIdx> {
    let q = q?;
    if let Some(st) = (!q.station_id.is_empty()).then(|| liveapi::station_of(app, &q.station_id)).flatten() {
        return Some(st);
    }
    let s = app.quays_of(&q.id).first().copied().or_else(|| app.quays_of(&q.sloid).first().copied())?;
    Some(app.tt.stops[s as usize].station)
}

/// Puts on each ride of each journey the alerts valid during it that concern it.
pub fn on_plan(app: &App, p: &mut pb::PlanResponse, lang: &str) {
    let Some((idx, _)) = index(app) else { return };
    let journeys = p.journeys.iter_mut().chain(p.walk_only.as_mut());
    for j in journeys {
        for leg in &mut j.legs {
            let Some(pb::leg::Kind::Ride(r)) = &mut leg.kind else { continue };
            let (Some(board), Some(alight)) = (station_of_quay(app, r.from.as_ref().and_then(|c| c.quay.as_ref())), station_of_quay(app, r.to.as_ref().and_then(|c| c.quay.as_ref()))) else {
                continue;
            };
            let passed: Vec<StationIdx> = r.intermediate.iter().filter_map(|c| station_of_quay(app, c.quay.as_ref())).collect();
            let line = app.router.find_trip(&r.trip_id).map(|t| app.tt.patterns[app.tt.trips[t as usize].pattern as usize].line);
            let dep = r.from.as_ref().and_then(|c| c.dep.or(c.arr)).map_or(0, i64::from);
            let arr = r.to.as_ref().and_then(|c| c.arr.or(c.dep)).map_or(dep, i64::from);
            r.situations = idx.on_ride(board, alight, &passed, line, dep, arr.max(dep)).into_iter().map(|s| short(s, lang)).collect();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::*;

    const SAMPLE: &[u8] = include_bytes!("../../rt/testdata/siri-sx.xml");

    /// Bern (track 7) → Thun on SBB's S1; Bern bay A → Brückfeld on BERNMOBIL's 101.
    fn app() -> App {
        let mut tt = Timetable { feed_version: "t".into(), start_date: time::parse_date("2026-12-01").unwrap(), n_days: 60, service_words: 1, ..Default::default() };
        tt.strings.push(String::new());
        tt.agencies.push(Agency { gtfs_id: "11".into(), name: "SBB".into() });
        tt.agencies.push(Agency { gtfs_id: "801".into(), name: "BERNMOBIL".into() });
        for (name, uic, lat, lon) in [("Bern", 8507000, 46.949, 7.439), ("Thun", 8507100, 46.755, 7.630), ("Bern, Brückfeld", 8590001, 46.960, 7.430)] {
            tt.stations.push(Station { gtfs_id: format!("Parentch:1:sloid:{}", uic - 8_500_000), name: name.into(), pos: LatLon::from_deg(lat, lon), didok: uic, stops: vec![], weight: 1, modes: 0 });
        }
        for (st, sloid) in [(0, "ch:1:sloid:7000:3:7"), (0, "ch:1:sloid:76646:0:1"), (1, "ch:1:sloid:7100:1:1"), (2, "ch:1:sloid:90001:0:1")] {
            let pos = tt.stations[st as usize].pos;
            tt.stations[st as usize].stops.push(tt.stops.len() as u32);
            tt.stops.push(Stop { gtfs_id: sloid.into(), sloid: sloid.into(), station: st, pos, label: String::new(), sectors: String::new(), precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0 });
        }
        tt.lines.push(Line { gtfs_route_id: "s1".into(), name: "S1".into(), category: "S".into(), mode: Mode::Rail, route_type: 2, agency: 0 });
        tt.lines.push(Line { gtfs_route_id: "101".into(), name: "101".into(), category: "B".into(), mode: Mode::Bus, route_type: 3, agency: 1 });
        for (line, stops) in [(0u32, [0u32, 2]), (1, [1, 3])] {
            let p = tt.patterns.len() as u32;
            tt.patterns.push(Pattern { line, stops_off: tt.pattern_stops.len() as u32, n_stops: 2, trips_off: p, n_trips: 1 });
            tt.pattern_stops.push(stops[0]);
            tt.pattern_stops.push(stops[1]);
            tt.pattern_flags.push(0);
            tt.pattern_flags.push(0);
            let id = tt.strings.len() as u32;
            tt.strings.push(if line == 0 { "trip-s1" } else { "trip-101" });
            tt.trips.push(Trip { pattern: p, service: 0, headsign: 0, short_name: 0, gtfs_id: id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 });
        }
        tt.service_bits.push(u64::MAX);
        let mut per_stop = vec![vec![]; tt.stops.len()];
        for (p, pat) in tt.patterns.iter().enumerate() {
            for k in 0..pat.n_stops as usize {
                per_stop[tt.pattern_stops[pat.stops_off as usize + k] as usize].push((p as u32, k as u16));
            }
        }
        for v in per_stop {
            tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
            tt.stop_patterns.extend(v);
        }
        tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
        tt.set_times(&[36000, 36000, 37800, 37800, 36000, 36000, 36600, 36600]);
        let app = App::bare(tt);
        let keys = app.situation_keys.get_or_init(|| SituationKeys::new(&app.tt));
        let (meta, all) = kante_rt::parse_siri_sx(SAMPLE).unwrap();
        let ops = [("ch:1:sboid:100001".to_string(), vec!["11".to_string()])].into();
        let idx = SituationIndex::build(&app.tt, keys, &ops, meta.timestamp, all);
        *app.situations.write() = Some(Arc::new(idx));
        app
    }

    /// 16 December 2026, 10:00 Swiss time.
    const T: u32 = 1_797_411_600;

    #[test]
    fn situations_by_station_line_and_box() {
        let app = app();
        let ask = |r: pb::SituationsRequest| query(&app, pb::SituationsRequest { from: Some(T), lang: Some("en".into()), ..r }).unwrap();
        let all = ask(Default::default());
        assert!(all.available);
        let ids: Vec<&str> = all.situations.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, ["ch:1:sstid:100001:works-bern-thun", "ch:1:sstid:100602:strike-101"], "the closed and the past ones left out");
        let w = &all.situations[0];
        assert_eq!((w.summary.as_str(), w.lang.as_str()), ("Bern – Thun: engineering works, replacement buses", "en"));
        assert_eq!(w.station_names, ["Bern", "Thun"]);
        assert_eq!(w.station_ids[0], "st:Parentch:1:sloid:7000");
        assert_eq!(w.lines, ["S 1"]);
        assert_eq!(w.severity, pb::SituationSeverity::Severe as i32);
        assert_eq!(w.periods[0].end, Some(1_797_825_600));
        assert_eq!(w.version, 3);

        let ids = |r: pb::SituationsResponse| r.situations.into_iter().map(|s| s.id).collect::<Vec<_>>();
        // Thun: only the works; Brückfeld: the strike, through bus 101 calling there
        assert_eq!(ids(ask(pb::SituationsRequest { stations: vec!["8507100".into()], ..Default::default() })), ["ch:1:sstid:100001:works-bern-thun"]);
        assert_eq!(ids(ask(pb::SituationsRequest { stations: vec!["st:Parentch:1:sloid:90001".into()], ..Default::default() })), ["ch:1:sstid:100602:strike-101"]);
        assert_eq!(ids(ask(pb::SituationsRequest { lines: vec!["S1".into()], ..Default::default() })), ["ch:1:sstid:100001:works-bern-thun"], "S1 = S 1");
        let thun = pb::BBox { south_west: Some(pb::Coord { lat_e7: 467_000_000, lon_e7: 76_000_000 }), north_east: Some(pb::Coord { lat_e7: 468_000_000, lon_e7: 77_000_000 }) };
        assert_eq!(ids(ask(pb::SituationsRequest { bbox: Some(thun), ..Default::default() })), ["ch:1:sstid:100001:works-bern-thun"]);
        // between Bern and Thun: in the box around both, but neither is there
        let between = pb::BBox { south_west: Some(pb::Coord { lat_e7: 468_000_000, lon_e7: 75_000_000 }), north_east: Some(pb::Coord { lat_e7: 469_000_000, lon_e7: 75_800_000 }) };
        assert!(ask(pb::SituationsRequest { bbox: Some(between), ..Default::default() }).situations.is_empty());
        assert!(query(&app, pb::SituationsRequest { stations: vec!["nowhere".into()], ..Default::default() }).is_err());
        // a box with a corner missing, or upside down: refused, not "everything"
        let half = pb::BBox { south_west: Some(pb::Coord { lat_e7: 467_000_000, lon_e7: 76_000_000 }), north_east: None };
        assert!(query(&app, pb::SituationsRequest { bbox: Some(half), ..Default::default() }).is_err());
        let flipped = pb::BBox { south_west: thun.north_east, north_east: thun.south_west };
        assert!(query(&app, pb::SituationsRequest { bbox: Some(flipped), ..Default::default() }).is_err());
        // by id, whenever they hold: the works from the board, and the one over (an id it has not: left out)
        let got = ask(pb::SituationsRequest {
            ids: vec!["ch:1:sstid:100001:over".into(), "ch:1:sstid:100001:works-bern-thun".into(), "gone".into()],
            stations: vec!["8590001".into()],
            ..Default::default()
        });
        assert_eq!(ids(got), ["ch:1:sstid:100001:over", "ch:1:sstid:100001:works-bern-thun"], "most severe first; the station not looked at");
        // a window in November: the one that was over then
        let nov = query(&app, pb::SituationsRequest { from: Some(1_793_491_200), to: Some(1_793_577_600), ..Default::default() }).unwrap();
        assert_eq!(ids(nov), ["ch:1:sstid:100001:over"]);
        // no feed: not known, rather than none
        *app.situations.write() = None;
        assert!(!query(&app, Default::default()).unwrap().available);
    }

    #[test]
    fn departures_and_rides_carry_theirs() {
        let app = app();
        let mut d = pb::DeparturesResponse { station: Some(app.station_place(0).into()), ..Default::default() };
        on_departures(&app, &mut d, T as i64, "fr");
        let got: Vec<(&str, &str, u32)> = d.situations.iter().map(|s| (s.id.as_str(), s.summary.as_str(), s.version)).collect();
        assert_eq!(got, [("ch:1:sstid:100001:works-bern-thun", "Berne – Thoune : travaux, bus de remplacement", 3), ("ch:1:sstid:100602:strike-101", "Ligne 101 : grève", 1)]);

        let call = |quay: &str, t: u32| pb::StopCall { quay: Some(pb::Quay { id: quay.into(), ..Default::default() }), dep: Some(t), arr: Some(t), ..Default::default() };
        let ride = |trip: &str, from: &str, to: &str| pb::Leg {
            kind: Some(pb::leg::Kind::Ride(pb::RideLeg { trip_id: trip.into(), from: Some(call(from, T)), to: Some(call(to, T + 600)), ..Default::default() })),
        };
        let mut p = pb::PlanResponse {
            journeys: vec![pb::Journey { legs: vec![ride("trip-101", "ch:1:sloid:90001:0:1", "ch:1:sloid:76646:0:1"), ride("trip-s1", "ch:1:sloid:7000:3:7", "ch:1:sloid:7100:1:1")], ..Default::default() }],
            ..Default::default()
        };
        on_plan(&app, &mut p, "de");
        let per_leg: Vec<Vec<String>> = p.journeys[0]
            .legs
            .iter()
            .map(|l| match &l.kind {
                Some(pb::leg::Kind::Ride(r)) => r.situations.iter().map(|s| s.id.clone()).collect(),
                _ => vec![],
            })
            .collect();
        // the bus: its line's strike, not the S1's works though it ends at Bern; the train: the works
        assert_eq!(per_leg, [vec!["ch:1:sstid:100602:strike-101".to_string()], vec!["ch:1:sstid:100001:works-bern-thun".to_string()]]);
        // a quay known by its station's id alone
        let mut p = pb::PlanResponse { journeys: vec![pb::Journey { legs: vec![ride("trip-s1", "x", "y")], ..Default::default() }], ..Default::default() };
        if let Some(pb::leg::Kind::Ride(r)) = &mut p.journeys[0].legs[0].kind {
            r.from.as_mut().unwrap().quay.as_mut().unwrap().station_id = "st:Parentch:1:sloid:7000".into();
            r.to.as_mut().unwrap().quay.as_mut().unwrap().station_id = "8507100".into();
        }
        on_plan(&app, &mut p, "de");
        let Some(pb::leg::Kind::Ride(r)) = &p.journeys[0].legs[0].kind else { panic!() };
        assert_eq!(r.situations.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["ch:1:sstid:100001:works-bern-thun"]);
    }

    #[test]
    fn a_failed_answer_keeps_the_alerts_there_are() {
        let app = app();
        crate::live::ingest_sx(&app, SAMPLE);
        let before = app.situations.read().clone().unwrap();
        assert_eq!(before.items.len(), 3);
        // HTTP 200 with an error document: an error in the feed's status, the alerts kept (until they expire)
        crate::live::ingest_sx(&app, b"<Siri><ServiceDelivery><SituationExchangeDelivery><Status>false</Status></SituationExchangeDelivery></ServiceDelivery></Siri>");
        assert!(Arc::ptr_eq(&before, app.situations.read().as_ref().unwrap()), "not replaced by none");
        let meta = app.live.read().meta.clone();
        let sx = meta.feeds.iter().find(|f| f.name == "siri-sx").unwrap();
        assert!(sx.error.as_deref().is_some_and(|e| e.contains("Status false")), "{:?}", sx.error);
        assert_eq!(sx.journeys, Some(3), "still the last document's");
        crate::live::ingest_sx(&app, b"<html>Bad gateway</html>");
        assert!(Arc::ptr_eq(&before, app.situations.read().as_ref().unwrap()));
    }
}
