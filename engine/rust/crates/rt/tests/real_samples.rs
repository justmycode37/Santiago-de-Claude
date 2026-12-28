//! Checks against saved national feeds (skipped when `KANTE_RT_SAMPLES` / `KANTE_TIMETABLE` absent).

use kante_core::{LiveView, Timetable, NONE, TIMETABLE_SCHEMA};
use kante_rt::{parse_gtfs_rt, parse_siri_et, LiveSnapshotBuilder, MatchMethod, Matcher, RtJourney};
use std::{path::PathBuf, time::Instant};

fn read(rel: &str) -> Option<Vec<u8>> {
    let dir = std::env::var_os("KANTE_RT_SAMPLES").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from("/home/niknal/.t3/scratch/2026-11-20-i-want-you-to-look-59090bd5/data/realtime-fable")
    });
    std::fs::read(dir.join(rel)).ok()
}
fn timetable() -> Option<Timetable> {
    let p = std::env::var_os("KANTE_TIMETABLE")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../data/built/timetable.bin"));
    kante_core::io::load::<Timetable>(&p, TIMETABLE_SCHEMA).ok().filter(|tt| tt.feed_version == "20261118")
}
#[test]
fn siri_et_sample_parses_fast() {
    let Some(data) = read("otd-siriet/siri-et.xml") else { return };
    let (t, mut js) = (Instant::now(), Vec::new());
    let meta = parse_siri_et(&data[..], |j| js.push(j)).unwrap();
    let (dt, calls) = (t.elapsed(), || js.iter().flat_map(|j| &j.calls));
    assert_eq!((meta.journeys, js.len(), meta.timestamp, calls().count()), (6812, 6812, 1_795_211_705, 113_884));
    assert!(js.iter().all(|j| !j.journey_ref.is_empty() && j.operating_day.len() == 10 && !j.operator_ref.is_empty()));
    let (cj, cc) = (
        |f: fn(&RtJourney) -> bool| js.iter().filter(|j| f(j)).count(),
        |f: fn(&kante_rt::RtCall) -> bool| calls().filter(|c| f(c)).count(),
    );
    assert_eq!(
        (
            cj(|j| j.cancelled),
            cj(|j| j.extra),
            cc(|c| c.extra_call),
            cc(|c| c.cancelled),
            cc(|c| c.actual_dep.is_some())
        ),
        (64, 280, 1182, 417, 18_566)
    );
    assert!(js.iter().all(|j| j.calls.windows(2).all(|w| w[0].recorded || !w[1].recorded)));
    if !cfg!(debug_assertions) {
        assert!(dt.as_secs_f64() < 1.5, "took {dt:?}");
    }
}
#[test]
fn gtfs_rt_sample_decodes() {
    let Some(data) = read("otd-gtfsrt/gtfs_rt.pb") else { return };
    let mut js = Vec::new();
    let meta = parse_gtfs_rt(&data, |j| js.push(j)).unwrap();
    assert_eq!((meta.journeys, meta.timestamp, meta.feed_version.as_str()), (6699, 1_795_211_721, "20261118"));
    let cj = |f: fn(&RtJourney) -> bool| js.iter().filter(|j| f(j)).count();
    let (calls, canc) = (
        js.iter().map(|j| j.calls.len()).sum::<usize>(),
        js.iter().flat_map(|j| &j.calls).filter(|c| c.cancelled).count(),
    );
    assert_eq!(
        (calls, cj(|j| j.extra), cj(|j| j.cancelled), canc, cj(|j| !j.journey_ref.is_empty())),
        (89_981, 352, 69, 443, 6630)
    );
    assert!(js
        .iter()
        .any(|j| j.journey_ref == "ch:1:sjyid:100001:733-001" && j.trip_id == ".ojp-91-1-D.1.TA.1063.j26"));
    assert!(js.iter().flat_map(|j| &j.calls).any(|c| c.arr_delay.is_some_and(|d| d < 0)));
}
#[test]
fn samples_match_the_timetable() {
    let (Some(siri), Some(pb), Some(tt)) = (read("otd-siriet/siri-et.xml"), read("otd-gtfsrt/gtfs_rt.pb"), timetable())
    else {
        return;
    };
    let (matcher, t, mut b) = (Matcher::new(&tt), Instant::now(), LiveSnapshotBuilder::with_capacity(8192));
    let c = b.add_siri_et(&tt, &matcher, &siri[..]).unwrap();
    let dt = t.elapsed();
    assert!(
        c.journeys == 6812 && c.matched() * 100 >= c.journeys * 97 && c.by_fallback > 1500 && c.by_journey_id > 4000,
        "{c:?}"
    );
    if !cfg!(debug_assertions) {
        assert!(dt.as_secs_f64() < 3.0, "took {dt:?}");
    }
    let g = b.add_gtfs_rt(&tt, &matcher, &pb).unwrap();
    let snap = b.build();
    assert!(
        (g.journeys, g.by_trip_id) == (6699, 6347)
            && snap.len() > 7000
            && snap.max_delay() <= matcher.options.max_delay
    );
    let mut js: Vec<RtJourney> = Vec::new();
    parse_siri_et(&siri[..], |j| js.push(j)).unwrap();
    for (jref, from, to) in [("ch:1:sjyid:100001:377-002", "7", "5"), ("ch:1:sjyid:100015:16484-001", "5", "7")] {
        let m = matcher.apply(&tt, js.iter().find(|j| j.journey_ref == jref).unwrap()).unwrap();
        assert_eq!(m.method, MatchMethod::JourneyId);
        let stops = tt.pattern_stops(tt.trips[m.trip as usize].pattern);
        let (p, planned, current) = m
            .platform_changes
            .iter()
            .find(|c| tt.stations[tt.stops[stops[c.0 as usize] as usize].station as usize].name == "Bern")
            .unwrap();
        let quay = m.live.quay_at(*p as usize);
        assert_eq!(
            (
                planned.as_str(),
                current.as_str(),
                quay != NONE,
                tt.stops[quay as usize].label.as_str(),
                tt.stops[quay as usize].station
            ),
            (from, to, true, to, tt.stops[stops[*p as usize] as usize].station)
        );
        assert_eq!(
            (snap.trip(m.date, m.trip).unwrap().quay_at(*p as usize), snap.platform_changes(m.date, m.trip).len()),
            (quay, m.platform_changes.len())
        );
    }
    let mut by_ref = std::collections::HashMap::new();
    parse_gtfs_rt(&pb, |j| {
        if let Some((_, rest)) = j.journey_ref.split_once(':').filter(|_| !j.journey_ref.starts_with("ch:")) {
            by_ref.insert((format!("ch:1:ServiceJourney:{rest}"), j.operating_day.clone()), j.trip_id.clone());
        }
    })
    .unwrap();
    let (mut compared, mut same) = (0, 0);
    parse_siri_et(&siri[..], |j| {
        if let Some(tid) = by_ref.get(&(j.journey_ref.clone(), j.operating_day.clone())) {
            if let Some(m) = matcher.apply(&tt, &j).filter(|m| m.method == MatchMethod::Fallback) {
                (compared, same) = (compared + 1, same + usize::from(tt.trip_gtfs_id(m.trip) == *tid));
            }
        }
    })
    .unwrap();
    assert!(compared > 1000 && same * 1000 >= compared * 995, "{same} of {compared}");
}
