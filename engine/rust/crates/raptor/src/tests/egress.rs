use super::*;

#[test]
fn excluded_egress_skips_day_search_but_wider_walk_still_works() {
    let w = net(
        6,
        &[
            (Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[2, 3], &[hm(8, 15), hm(8, 30)]),
            (Mode::RackRail, &[3, 4], &[hm(8, 35), hm(8, 40)]),
            (Mode::Cableway, &[3, 5], &[hm(8, 35), hm(8, 45)]),
        ],
    );
    let fp = footpaths(6, &[(1, 2, 0, 60), (3, 4, 0, 60)]);
    let via = [stop_via(&[1], 0)];
    let q = Query {
        modes: Mode::Rail.bit() | Mode::Bus.bit() | Mode::Tram.bit() | Mode::Metro.bit(),
        via: &via,
        window: 4 * 3600,
        ..Query::new(QD, hm(7, 50), &[(0, 0)], &[(4, 0), (5, 60)], &fp)
    };
    // A footpath to 4 only prepares a boarding there.
    assert!(w.rt.plan(&q).is_empty());
    assert!(w.rt.days.sets.lock().is_empty(), "ran a day search with no possible last ride");
    assert!(plan::plan(&w.rt, &q).is_empty());

    let wide = Query { egress: &[(4, 0), (5, 60), (3, 1200)], ..q };
    for max_arr in [None, Some(hm(8, 50))] {
        let found = w.rt.plan(&Query { max_arr, ..wide });
        assert_eq!(found[0].arr, hm(8, 50));
        assert_eq!(rides0(&found), vec![(w.t(0), 0, 1), (w.t(1), 0, 1)]);
    }
}

#[test]
fn excluded_continuation_cycle_does_not_require_a_search() {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let rail = b.line("R", Mode::Rail);
    let rack = b.line("W", Mode::RackRail);
    b.trip_at(rail, &[a, x], &[100, 200]);
    let p = b.pattern(rack, &[x, z]);
    let first = b.trip(p, &[400, 500]);
    let back = b.trip_at(rack, &[z, x], &[600, 700]);
    let next = b.trip(p, &[800, 900]);
    b.cont(first, back, NONE);
    b.cont(back, next, NONE);
    let w = World::new(b);
    assert!(w.q(50, a, z).modes(Mode::Rail.bit()).run().is_empty());
    assert!(w.rt.days.sets.lock().is_empty());
}

#[test]
fn excluded_egress_can_be_reached_without_boarding_that_mode() {
    let mut b = Builder::new();
    let [a, x, y, z] = b.stops(["A", "X", "Y", "Z"]);
    let rail = b.line("R", Mode::Rail);
    let rack = b.line("W", Mode::RackRail);
    let t1 = b.trip_at(rail, &[a, x], &[hm(8, 0), hm(8, 10)]);
    let t2 = b.trip_at(rack, &[x, y], &[hm(8, 11), hm(8, 20)]);
    let t3 = b.trip_at(rack, &[y, z], &[hm(8, 21), hm(8, 30)]);
    b.cont(t1, t2, NONE);
    b.cont(t2, t3, NONE);
    let w = World::new(b);
    let q = w.q(hm(7, 50), a, z).modes(Mode::Rail.bit()).max_tr(0).1;
    let found = w.rt.plan(&q);
    assert_eq!(found[0].arr, hm(8, 30));
    assert_eq!(found, plan::plan(&w.rt, &q));
    // Even a mode excluded at every boarding can be the trip we're already on.
    let ob = Onboard { trip: w.t(t3), date: QD, next_pos: 1 };
    let onboard = Query { modes: Mode::Bus.bit(), onboard: Some(ob), access: &[], ..q };
    assert_eq!(w.rt.plan(&onboard)[0].arr, hm(8, 30));
}

#[test]
fn last_via_walk_bypasses_excluded_egress() {
    let w = net(3, &[(Mode::Rail, &[0, 1], &[100, 200]), (Mode::Cableway, &[1, 2], &[400, 500])]);
    let via = [Via { arrive: &[(1, 60)], to_dest: Some(120), ..Default::default() }];
    let q = w.q(50, 0, 2).via(&via).modes(Mode::Rail.bit()).1;
    assert_eq!(w.rt.plan(&q)[0].arr, 380);
}

#[test]
fn excluded_egress_matches_search_with_live_extra() {
    struct Live(ExtraTrip);
    impl LiveView for Live {
        fn trip(&self, _: Date, _: TripIdx) -> Option<&TripLive> {
            None
        }
        fn max_delay(&self) -> Secs {
            0
        }
        fn extras(&self) -> &[ExtraTrip] {
            std::slice::from_ref(&self.0)
        }
    }
    let call = |stop, t| ExtraCall {
        station: stop,
        stop,
        platform: String::new(),
        aimed_arr: None,
        aimed_dep: None,
        arr: Some(time::to_unix(QD, t)),
        dep: Some(time::to_unix(QD, t)),
        skipped: false,
    };
    let live = Live(ExtraTrip {
        date: QD,
        mode: Some(Mode::Rail),
        calls: vec![call(0, 100), call(1, 200)],
        ..Default::default()
    });
    let w = net(2, &[(Mode::Cableway, &[0, 1], &[100, 200])]);
    let q = w.q(50, 0, 1).modes(Mode::Rail.bit()).live(&live).1;
    // RAPTOR only rides timetable patterns. Revisit the guard if it starts routing live extras.
    assert_eq!(w.rt.plan(&q), plan::plan(&w.rt, &q));
}

#[test]
#[ignore]
fn excluded_egress_bench() {
    let mut b = Builder::new();
    let [a, v, y, z] = b.stops(["A", "V", "Y", "Z"]);
    let rail = b.line("R", Mode::Rail);
    let rack = b.line("W", Mode::RackRail);
    let p = b.pattern(rail, &[a, v, y]);
    b.every(p, 0, 60, 1440, &[0, 300, 600]);
    b.trip_at(rack, &[y, z], &[7200, 7800]);
    let w = World::new(b);
    let vs = [v];
    let via = [stop_via(&vs, 0)];
    let modes = Mode::Rail.bit() | Mode::Bus.bit() | Mode::Tram.bit() | Mode::Metro.bit();
    let q = w.q(0, a, z).via(&via).modes(modes).win(48 * 3600).1;
    let rides = w.rt.ride_bounds(q.footpaths, q.egress, q.via);
    let q = Query { rides: Some(&rides), ..q };
    w.rt.prepare(QD);
    // Batch the fast path because one call takes less than a clock tick.
    for (guard, batch) in [(false, 1), (true, 100_000)] {
        let mut samples = Vec::new();
        for _ in 0..101 {
            let t = std::time::Instant::now();
            for _ in 0..batch {
                let q = std::hint::black_box(&q);
                let journeys = if guard { w.rt.plan(q) } else { plan::plan(&w.rt, q) };
                assert!(journeys.is_empty());
            }
            samples.push(t.elapsed() / batch);
        }
        samples.sort();
        eprintln!("egress check {guard} median {:?}, p90 {:?}", samples[50], samples[90]);
    }
}
