use super::*;

/// The stops of a world in stations of three: each has platforms to be moved to.
fn in_stations(w: World) -> World {
    let (mut tt, n) = (w.tt().clone(), w.tt().stops.len());
    for (s, stop) in tt.stops.iter_mut().enumerate() {
        stop.station = s as u32 / 3;
    }
    for (i, station) in tt.stations.iter_mut().enumerate() {
        station.stops = (3 * i..(3 * i + 3).min(n)).map(|s| s as StopIdx).collect();
    }
    World { rt: Router::new(Arc::new(tt)), ..w }
}

fn move_some(rng: &mut Rng, tt: &Timetable, live: &mut TestLive, dates: &[Date]) {
    for t in 0..tt.trips.len() as TripIdx {
        let stops = tt.pattern_stops(tt.trips[t as usize].pattern);
        for &date in dates {
            if rng.below(6) != 0 || live.map.get(&(date, t)).is_some_and(|l| l.cancelled) {
                continue;
            }
            let l = live.map.entry((date, t)).or_insert_with(|| TripLive::with_stops(stops.len()));
            l.resize_stops(stops.len());
            for (i, &s) in stops.iter().enumerate() {
                let other = s / 3 * 3 + rng.below(3) as StopIdx;
                if rng.below(2) == 0 && (other as usize) < tt.stops.len() {
                    l.set_quay(i, other);
                }
            }
        }
    }
}

#[test]
fn random_moved_platforms_match_brute_force() {
    let (mut found, dates) = (0, (D0 + 1..D0 + 8).collect::<Vec<_>>());
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 1300, false, false);
        let (w, mut rng) = (in_stations(w), Rng(seed * 71 + 13));
        let tt = w.tt();
        let mut live = if seed % 2 == 0 { gen_live(&mut rng, tt, &dates, false) } else { TestLive::default() };
        move_some(&mut rng, tt, &mut live, &dates);
        if seed % 3 == 0 {
            live.index(tt);
        }
        for i in 0..8 {
            let mut case = random_case(&mut rng, tt.stops.len());
            let via_stops = [rng.below(tt.stops.len() as u64) as StopIdx / 3 * 3; 1];
            let via = [stop_via(&via_stops, rng.range(0, 2) * 300)];
            case.window = if i % 2 == 0 { 0 } else { rng.range(1, 4) * 900 };
            let q = Query { live: Some(&live), via: if i % 4 == 3 { &via } else { &[] }, ..case.q(&fps[0]) };
            let js = w.plan(&q);
            if case.window > 0 {
                let got = sorted(js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect());
                assert_eq!(got, oracle_range(tt, &q), "seed {seed} case {i}");
            } else {
                let got = sorted(js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect());
                assert_eq!(got, oracle(tt, &q, q.from, INF - 100_000), "seed {seed} case {i}");
            }
            let moved = |l: &Leg| matches!(*l, Leg::Ride { trip, date, .. } if live.trip(date, trip).is_some_and(|l| l.has_quay_changes()));
            found += js.iter().filter(|j| j.legs.iter().any(moved)).count();
        }
    }
    assert!(found > 100, "found={found}");
}
