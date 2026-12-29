use super::*;

#[test]
fn only_the_bus_skipping_the_walkable_stop_reaches_the_destination() {
    let w = net(
        5,
        &[
            (Mode::Rail, &[0, 1], &[hm(7, 50), hm(7, 59)]),
            (Mode::Bus, &[1, 2, 3, 4], &[hm(8, 0), hm(8, 10), hm(8, 20), hm(8, 30)]),
            (Mode::Bus, &[1, 2, 3, 4], &[hm(8, 2), hm(8, 12), hm(8, 22), hm(8, 32)]),
        ],
    );
    let fp = footpaths(5, &[(1, 2, 0, 300)]);
    let mut live = TestLive::delayed(QD, w.t(1), 4, 3, 300);
    live.skip(QD, w.t(1), 4, 0).skip(QD, w.t(1), 4, 2).index(w.tt());
    let q = w.pq(hm(7, 50), &[(0, 0), (3, 600)], &[(4, 0)]).win(60).margin(60).fp(&fp).live(&live).1;
    for via in [&[][..], &[stop_via(&[4], 0)]] {
        let q = Query { via, ..q };
        assert_eq!(oracle_range(w.tt(), &q), [(hm(7, 50), 2, hm(8, 35))]);
        let js = w.plan(&q);
        assert_eq!(dat(&js), [(hm(7, 50), hm(8, 35), 1)]);
        assert_eq!(rides0(&js), [(w.t(0), 0, 1), (w.t(1), 1, 3)]);
    }
    let mut live = TestLive::default();
    live.skip(QD, w.t(2), 4, 2).index(w.tt());
    for via in [&[][..], &[stop_via(&[4], 0)]] {
        let q = Query { live: Some(&live), via, ..q };
        assert_eq!(oracle_range(w.tt(), &q), [(hm(7, 50), 2, hm(8, 32))]);
        assert_eq!(dat(&w.plan(&q)), [(hm(7, 50), hm(8, 32), 1)]);
    }
}

#[test]
fn todays_first_bus_overtakes_yesterdays_last_one() {
    let w = net(2, &[(Mode::Bus, &[0, 1], &[hm(0, 5), hm(0, 20)]), (Mode::Bus, &[0, 1], &[hm(24, 0), hm(24, 40)])]);
    assert_eq!(dat(&w.go(0, 0, 1)), [(hm(0, 5), hm(0, 20), 0)]);
}

#[test]
fn the_board_sees_an_early_train_beyond_its_first_result() {
    let w = net(2, &[(Mode::Bus, &[0, 1], &[hm(8, 5), hm(8, 20)]), (Mode::Rail, &[0, 1], &[hm(8, 30), hm(8, 40)])]);
    let mut live = TestLive::delayed(QD, w.t(1), 2, 0, -1800);
    live.index(w.tt());
    for view in [&live as &dyn LiveView, &GlobalOnly(&live)] {
        let first = w.rt.departures(&[0], QD, hm(8, 0), 1, Some(view));
        assert_eq!((first[0].trip, first[0].live_dep), (w.t(1), hm(8, 0)));
    }
}

#[test]
fn early_departures_can_overtake_within_the_matchers_timetable_limit() {
    for early in [540, 1800] {
        let w = net(
            2,
            &[(Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 9)]), (Mode::Bus, &[0, 1], &[hm(8, 6) + early, hm(8, 8) + early])],
        );
        let mut live = TestLive::delayed(QD, w.t(1), 2, 0, -early);
        live.index(w.tt());
        let expected = [(hm(8, 6), hm(8, 8), 0)];
        assert_eq!(dat(&w.go_live(hm(8, 0), 0, 1, &live)), expected);
        assert_eq!(dat(&w.q(hm(8, 5), 0, 1).win(60).live(&live).run()), expected);
    }
}

#[test]
fn later_at_the_via_but_first_at_the_destination() {
    let w = net(
        5,
        &[
            (Mode::Rail, &[0, 1], &[hm(7, 50), hm(7, 58)]),
            (Mode::Bus, &[1, 2, 3, 4], &[hm(8, 0), hm(8, 5), hm(8, 10), hm(8, 15)]),
            (Mode::Bus, &[1, 2, 3, 4], &[hm(8, 2), hm(8, 7), hm(8, 12), hm(8, 50)]),
        ],
    );
    let fp = footpaths(5, &[(1, 2, 0, 300)]);
    let mut live = TestLive::delayed(QD, w.t(1), 4, 2, 300);
    live.skip(QD, w.t(1), 4, 1).skip(QD, w.t(2), 4, 0).index(w.tt());
    let js = w.q(hm(7, 49), 0, 4).max_tr(1).fp(&fp).via(&[stop_via(&[2, 3], 0)]).live(&live).run();
    assert_eq!(arrs(&js), [hm(8, 20)]);
    assert_eq!(rides0(&js), [(w.t(0), 0, 1), (w.t(1), 0, 3)]);
}

#[test]
fn only_a_usable_continuation_needs_yesterdays_live_data() {
    for runs in [false, true] {
        let mut b = Builder::new();
        let [a, x, z] = b.stops(["A", "X", "Z"]);
        let l = b.line("1", Mode::Bus);
        let p = b.pattern(l, &[a, x]);
        b.trip(p, &[hm(0, 5), hm(0, 20)]);
        let night = b.trip(p, &[hm(24, 10), hm(24, 30)]);
        let onward = b.trip_at(l, &[x, z], &[hm(0, 32), hm(0, 45)]);
        let service = b.service(if runs { &[2] } else { &[] });
        b.cont(night, onward, service);
        let w = World::new(b);
        let eve = std::sync::atomic::AtomicBool::new(false);
        let q = Query { eve: Some(&eve), ..w.q(0, a, z).max_tr(0).1 };
        assert_eq!(!w.plan(&q).is_empty(), runs);
        assert_eq!(eve.load(Ordering::Relaxed), runs);
    }
}

#[test]
fn only_riding_yesterdays_alternative_sets_eve() {
    let w = net(2, &[(Mode::Bus, &[0, 1], &[hm(0, 5), hm(0, 20)]), (Mode::Bus, &[0, 1], &[hm(24, 10), hm(24, 30)])]);
    for (skipped, delay, ridden) in [(true, -900, false), (false, 60, false), (false, -900, true)] {
        let mut live = TestLive::delayed(QD - 1, w.t(1), 2, 1, delay);
        if skipped {
            live.skip(QD - 1, w.t(1), 2, 0);
        }
        live.index(w.tt());
        let eve = std::sync::atomic::AtomicBool::new(false);
        let q = Query { eve: Some(&eve), ..w.q(0, 0, 1).live(&live).1 };
        assert_eq!(rides0(&w.plan(&q)), [(w.t(ridden as usize), 0, 1)]);
        assert_eq!(eve.load(Ordering::Relaxed), ridden);
    }
}

fn downstream_boarding(via: &[Via<'_>]) {
    let w = net(
        4,
        &[
            (Mode::Rail, &[0, 1], &[hm(7, 50), hm(7, 59)]),
            (Mode::Bus, &[1, 2, 3], &[hm(8, 0), hm(8, 10), hm(8, 20)]),
            (Mode::Bus, &[1, 2, 3], &[hm(8, 2), hm(8, 12), hm(8, 22)]),
        ],
    );
    let fp = footpaths(4, &[(1, 2, 0, 300)]);
    let mut live = TestLive::delayed(QD, w.t(1), 3, 2, 1200);
    live.skip(QD, w.t(2), 3, 0).index(w.tt());
    let js = w.q(hm(7, 49), 0, 3).margin(60).fp(&fp).via(via).live(&live).run();
    assert_eq!(arrs(&js), [hm(8, 22)]);
    assert_eq!(rides0(&js), [(w.t(0), 0, 1), (w.t(2), 1, 2)]);
}

#[test]
fn walk_to_the_first_stop_served_by_the_faster_bus() {
    downstream_boarding(&[]);
}

#[test]
fn walk_to_the_first_stop_served_by_the_faster_bus_via_feeder_stop() {
    downstream_boarding(&[stop_via(&[1], 0)]);
}

#[test]
fn only_the_later_trip_continues_after_both_skip_a_stop() {
    let mut b = Builder::new();
    let [a, x, y, z] = b.stops(["A", "X", "Y", "Z"]);
    let line = b.line("1", Mode::Bus);
    let p = b.pattern(line, &[a, x, y]);
    let ids = b.every(p, hm(8, 0), 600, 2, &[0, 300, 600]);
    let onward = b.trip_at(line, &[y, z], &[hm(8, 21), hm(8, 30)]);
    b.cont(ids[1], onward, NONE);
    let w = World::new(b);
    let mut live = TestLive::skipped(QD, w.t(ids[0]), 3, 1);
    live.skip(QD, w.t(ids[1]), 3, 1).index(w.tt());
    let js = w.q(hm(8, 0), a, z).max_tr(0).win(0).live(&live).run();
    assert_eq!(dat(&js), [(hm(8, 10), hm(8, 30), 0)]);
    assert_eq!(rides0(&js), [(w.t(ids[1]), 0, 2), (w.t(onward), 0, 1)]);
}

#[test]
fn a_slower_through_trip_keeps_its_boarding_and_passes_the_via() {
    let mut b = Builder::new();
    let [o, a, v, y, z] = b.stops(["O", "A", "V", "Y", "Z"]);
    let line = b.line("1", Mode::Bus);
    let feeder = b.trip_at(line, &[o, a], &[hm(7, 40), hm(7, 50)]);
    let p = b.pattern(line, &[a, v, y]);
    let ids = b.every(p, hm(8, 0), 600, 2, &[0, 300, 600]);
    let child = b.trip_at(line, &[y, z], &[hm(8, 21), hm(8, 30)]);
    b.cont(ids[1], child, NONE);
    let w = World::new(b);
    let js = w.q(hm(7, 40), o, z).via(&[stop_via(&[v], 0)]).max_tr(1).run();
    assert_eq!(dat(&js), [(hm(7, 40), hm(8, 30), 1)]);
    assert_eq!(rides0(&js), [(w.t(feeder), 0, 1), (w.t(ids[1]), 0, 2), (w.t(child), 0, 1)]);
}

#[test]
fn an_early_arrival_can_exceed_the_departure_slack() {
    let w = net(2, &[(Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 20)]), (Mode::Bus, &[0, 1], &[hm(8, 6), hm(8, 26)])]);
    let mut early = TripLive::with_stops(2);
    early.set_arr_delay(1, -480);
    let mut live = TestLive::one(QD, w.t(1), early);
    live.index(w.tt());
    assert_eq!(arrs(&w.go_live(hm(8, 0), 0, 1, &live)), [hm(8, 18)]);
}

#[cfg(feature = "stats")]
#[test]
fn a_punctual_second_trip_dominates_the_rest() {
    assert_eq!(ride_steps(false, false), 2 * 60);
    assert_eq!(ride_steps(true, false), 2 * 60);
}

#[cfg(feature = "stats")]
#[test]
fn dominated_trips_only_need_their_continuations() {
    assert!(ride_steps(false, true) <= 2 * 60 + 1);
}

#[cfg(feature = "stats")]
fn ride_steps(closure: bool, through: bool) -> u64 {
    let mut b = Builder::new();
    let stops: Vec<_> = (0..61).map(|i| b.stop(&i.to_string())).collect();
    let line = b.line("1", Mode::Bus);
    let p = b.pattern(line, &stops);
    let ids = b.every(p, hm(8, 0), 60, 120, &(0..=60).map(|i| i * 60).collect::<Vec<_>>());
    if through {
        let z = b.stop("Z");
        let onward = b.pattern(line, &[60, z]);
        for (&id, child) in ids.iter().zip(b.every(onward, hm(9, 1), 60, 120, &[0, 60])) {
            b.cont(id, child, NONE);
        }
    }
    let w = World::new(b);
    let mut live = TestLive::delayed(QD, w.t(ids[0]), stops.len(), 1, 7200);
    if closure {
        for id in ids {
            live.skip(QD, w.t(id), stops.len(), 30).skip(QD + 1, w.t(id), stops.len(), 30);
        }
    }
    live.index(w.tt());
    stats::take();
    let js = w.q(hm(8, 0), 0, 60).max_tr(0).live(&live).run();
    assert_eq!(arrs(&js), [hm(9, 1)]);
    stats::take().into_iter().find(|x| x.0 == "ride_steps").unwrap().1
}
