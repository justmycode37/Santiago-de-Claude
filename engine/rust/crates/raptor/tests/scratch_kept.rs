//! Heap memory kept between plan searches: via searches must add nothing to what plain searches keep.

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

use kante_core::geo::LatLon;
use kante_core::mem::{heap, heap_peak, reset_peak};
use kante_core::time::{Date, Secs};
use kante_core::*;
use kante_raptor::{Query, Router, Via};
use std::sync::Arc;

fn build_timetable() -> (Timetable, [StopIdx; 5]) {
    let mut tt = Timetable { start_date: 20_000, n_days: 16, service_words: 1, ..Default::default() };
    tt.strings.push(String::new());
    tt.agencies.push(Agency { gtfs_id: "a".into(), name: "A".into() });
    tt.service_bits.push((1u64 << 16) - 1);
    let mut add_stop = |name: String| {
        let (s, pos) = (tt.stops.len() as StopIdx, LatLon::from_xy(tt.stops.len() as f32 * 10_000.0, 0.0));
        tt.stations.push(Station {
            gtfs_id: name.clone(),
            name: name.clone(),
            pos,
            didok: 0,
            stops: vec![s],
            weight: 1,
            modes: 0,
        });
        tt.stops.push(Stop {
            gtfs_id: name,
            sloid: String::new(),
            station: s,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        });
        s
    };
    let s = ["A", "V1", "V2", "V3", "Z"].map(|n| add_stop(n.into()));
    for i in 0..10_000 {
        add_stop(format!("x{i}"));
    }
    tt.lines.push(Line {
        gtfs_route_id: "1".into(),
        name: "1".into(),
        category: String::new(),
        mode: Mode::Rail,
        route_type: 0,
        agency: 0,
    });
    tt.patterns.push(Pattern { line: 0, stops_off: 0, n_stops: 5, trips_off: 0, n_trips: 12 });
    tt.pattern_stops.extend(&s);
    tt.pattern_flags.extend([0u8; 5]);
    let mut times = Vec::with_capacity(12 * 10);
    for i in 0..12 {
        let base = 8 * 3600 + i * 600;
        tt.trips.push(Trip {
            pattern: 0,
            service: 0,
            headsign: 0,
            short_name: 0,
            gtfs_id: 0,
            sjyid: 0,
            flags: 0,
            headway_s: 0,
            pad: 0,
        });
        for k in 0..5 {
            let t = base + k * 600;
            times.extend([t, t]);
        }
    }
    tt.set_times(&times);
    tt.stop_pattern_off.push(0);
    for st in 0..tt.stops.len() as StopIdx {
        if let Some(pos) = s.iter().position(|&x| x == st) {
            tt.stop_patterns.push((0, pos as u16));
            tt.stops[st as usize].modes |= Mode::Rail.bit();
        }
        tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
    }
    (tt, s)
}

#[test]
fn via_searches_keep_no_more_than_plain_ones() {
    let (tt, s) = build_timetable();
    let fp = Footpaths { off: vec![0; tt.stops.len() + 1].into(), ..Default::default() };
    let rt = Router::new(Arc::new(tt));
    let (acc, egr) = ([(s[0], 0)], [(s[4], 0)]);
    let q = Query { window: 3600, ..Query::new(20_003, 7 * 3600 + 50 * 60, &acc, &egr, &fp) };
    let (v1, v2, v3) = ([s[1]], [s[2]], [s[3]]);
    let one = [Via { stops: &v2, ..Default::default() }];
    let three = [
        Via { stops: &v1, ..Default::default() },
        Via { stops: &v2, ..Default::default() },
        Via { stops: &v3, ..Default::default() },
    ];
    let at = [[(s[1], 60)], [(s[2], 60)], [(s[3], 60)]];
    let places = [0, 1, 2].map(|i| Via { arrive: &at[i], leave: &at[i], ..Default::default() });
    let plan = |via| assert!(!rt.plan(&Query { via, ..q }).is_empty());

    plan(&[]);
    let plain = heap();
    assert!(plain > 0, "counting allocator not in use");
    let slack = 256 << 10;
    reset_peak();
    plan(&three);
    let peak = heap_peak();
    plan(&one);
    plan(&places);
    plan(&[]);
    let mixed = heap();
    assert!(peak < plain + 4 * 10_005 * 5 + (1 << 20), "3-via peak held {} bytes more", peak - plain);
    assert!(mixed < plain + slack, "via searches kept {} bytes more", mixed as isize - plain as isize);

    struct Hold<'a>(&'a std::sync::Barrier);
    impl LiveView for Hold<'_> {
        fn trip(&self, _: Date, _: TripIdx) -> Option<&TripLive> {
            None
        }
        fn max_delay(&self) -> Secs {
            self.0.wait();
            0
        }
    }
    let go = std::sync::Barrier::new(4);
    let hold = Hold(&go);
    std::thread::scope(|t| {
        for _ in 0..4 {
            t.spawn(|| assert!(!rt.plan(&Query { live: Some(&hold), ..q }).is_empty()));
        }
    });
    let warm = heap();
    plan(&three);
    plan(&places);
    let after = heap();
    assert!(
        after < warm + slack,
        "3-via searches kept {} bytes more after warm plain pool",
        after as isize - warm as isize
    );
}
