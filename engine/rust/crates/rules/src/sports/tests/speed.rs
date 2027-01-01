//! The speed measured on runs and trails, and the sums that are kept.
use super::super::network::bike_seconds;
use super::super::speed::{History, Stretch, Tracker};
use super::super::wire::Tally;
use super::*;
use std::collections::BTreeMap;

fn track(sport: Sport, fixes: &[Fix], area: &Area) -> BTreeMap<String, Tally> {
    let (mut t, mut h) = (Tracker::default(), History::default());
    for f in fixes {
        if let Some(x) = t.step(sport, area, f, &area.sight(f.ll, sport)) {
            h.add("2026-12-12", &x, sport);
        }
    }
    h.stats(sport).map(|s| s.rows.into_iter().map(|r| (r.kind, r.all)).collect()).unwrap_or_default()
}
fn kmh(t: &Tally) -> f64 {
    t.m / t.s * 3.6
}
fn down_east(t: f64) -> Ll {
    p(8.012, 46.018 - t * 0.018)
}
fn west(t: f64) -> Ll {
    p(7.999, 46.018 - t * 0.018)
}
fn slopes(kind: &str) -> Area {
    let red: Vec<_> = [p(8.0003, 46.018)].into_iter().chain([0., 0.25, 0.5, 0.75].map(down_east)).chain([p(8.0003, 46.0001)]).collect();
    let black = [p(7.9997, 46.018), west(0.), west(0.5), p(7.9997, 46.0001)];
    area("test", BOX, vec![lift("Lift", kind, &[p(8., 46.), p(8., 46.009), p(8., 46.0178)])], vec![run("Red", 2, &red), run("Black", 3, &black)])
}
fn down(side: f64, jitter: f64) -> Vec<Fix> {
    fixes(down_east(0.05), down_east(0.65), 10., side, jitter)
}
fn ski(f: &[Fix]) -> BTreeMap<String, Tally> {
    track(Sport::Ski, f, &slopes("chair_lift"))
}
fn with(f: Vec<Fix>, change: impl Fn(&mut Fix)) -> Vec<Fix> {
    f.into_iter().map(|mut f| (change(&mut f), f).1).collect()
}

#[test]
fn a_run_down() {
    let sums = ski(&down(12., 0.));
    let t = sums["intermediate"];
    assert!(sums.len() == 1 && (t.m - 1200.).abs() < 15. && (t.s - 120.).abs() < 2. && (kmh(&t) - 36.).abs() < 1. && t.top < 60.);
    let own = |v: f64| ski(&with(down(0., 0.), |f| f.speed = Some(v)))["intermediate"].top;
    assert!((own(11.) - 39.6).abs() < 0.5);
    for odd in [0., 60., 25.] {
        assert!((own(odd) - 36.).abs() < 0.5, "a speed that cannot be");
    }
    let noisy = ski(&down(0., 4.))["intermediate"];
    assert!((kmh(&noisy) - 36.).abs() < 1. && noisy.top < 45.);
    let twice: Vec<_> = down(0., 0.).into_iter().flat_map(|f| [f.clone(), f]).collect();
    assert_eq!(ski(&twice)["intermediate"].s, 120.);
}

#[test]
fn what_is_not_skiing() {
    assert!(ski(&fixes(p(8., 46.), p(8., 46.0175), 5., 0., 0.)).is_empty(), "on the lift");
    assert!(ski(&fixes(west(1.), west(0.), 5., 0., 0.)).is_empty(), "up a run");
    assert!(ski(&with(down(0., 0.), |f| f.acc = 40.)).is_empty());
    assert!(ski(&with(down(0., 0.), |f| f.simulated = true)).is_empty());
    let mut cabin = slopes("gondola");
    cabin.ways.push(run("Under", 1, &[p(8.0002, 46.0178), p(8.0002, 46.001)]));
    let ride = |lon: f64| track(Sport::Ski, &fixes(p(lon, 46.0175), p(lon, 46.001), 7., 0., 0.), &cabin);
    assert!(ride(8.).is_empty(), "in the cabin above a run");
    assert!(ride(8.0004).contains_key("easy"));
    let mut both = slopes("chair_lift");
    both.ways[0].two = true;
    assert!(track(Sport::Ski, &down(0., 0.), &both).is_empty(), "a run skied both ways has no way down");
}

#[test]
fn fixes_that_jump_and_gaps() {
    let far = p(8.02, 46.01);
    let moved = |at: &[(usize, Ll)]| {
        let mut f = down(0., 0.);
        at.iter().for_each(|(i, p)| f[*i].ll = *p);
        ski(&f)["intermediate"]
    };
    let one = moved(&[(40, far)]);
    assert!((one.m - 1200.).abs() < 15. && one.top < 40.);
    let two = moved(&[(40, far), (41, p(8.02, 46.0101))]);
    assert!((1100.0..1215.).contains(&two.m) && two.top < 40.);
    let gap: Vec<_> = down(0., 0.).into_iter().enumerate().filter(|(i, _)| !(30..=60).contains(i)).map(|x| x.1).collect();
    assert_eq!(ski(&gap)["intermediate"].s, 88., "a gap is not measured");
    let first: Vec<_> = [fix(far, -1.)].into_iter().chain(down(0., 0.)).collect();
    assert!((ski(&first)["intermediate"].m - 1200.).abs() < 25.);
}

#[test]
fn two_runs_in_a_row_and_across_a_hairpin() {
    let a = area("test", BOX, vec![], vec![run("Upper", 2, &[p(8.05, 46.02), p(8.05, 46.01)]), run("Lower", 1, &[p(8.05, 46.01), p(8.05, 46.)])]);
    let t = track(Sport::Ski, &fixes(p(8.05, 46.019), p(8.05, 46.001), 10., 0., 0.), &a);
    assert!((t["intermediate"].m + t["easy"].m - 2000.).abs() < 15.);
    for sport in SPORTS {
        let (e, d) = (east(), DEGREE);
        let legs = [[8.1, 46.02, 1500.], [8.1, 46.02 - 500. * d, 1450.], [8.1 + 40. * e, 46.02 - 500. * d, 1446.], [8.1 + 40. * e, 46.02, 1396.]];
        let a = area("test", BOX, vec![], vec![Way { two: sport == Sport::Mtb, ..trail("H", "path", 2, &legs) }]);
        let mut t = Tracker::default();
        let mut at = |x: f64, y: f64, s: f64| {
            let f = fix(p(8.1 + x * e, 46.02 - y * d), s);
            t.step(sport, &a, &f, &a.sight(f.ll, sport)).is_some()
        };
        assert!(!at(15., 400., 0.) && at(15., 450., 5.));
        assert!(!at(28., 470., 10.), "over to the other side is no way along it");
    }
}

fn straight() -> Area {
    area("test", BOX, vec![], vec![run("L", 1, &[p(8.2, 46.05), p(8.2, 46.)])])
}

#[test]
fn noisy_fixes_down_a_run() {
    let measured = |speed: f64, sigma: f64, hz: i32, stop: f64| {
        let (mut rnd, mut e, mut at) = (Random(7919), 0., 0.);
        let f: Vec<_> = (0..400 * hz)
            .map(|i| {
                let t = f64::from(i) / f64::from(hz);
                let normal = (-2. * rnd.next().ln()).sqrt() * (2. * std::f64::consts::PI * rnd.next()).cos();
                e = 0.7 * e + normal * sigma * (1_f64 - 0.49).sqrt();
                if i > 0 && t % 40. < 40. - stop {
                    at += speed / f64::from(hz);
                }
                fix(p(8.2, 46.05 - (at + e) * DEGREE), t)
            })
            .collect();
        track(Sport::Ski, &f, &straight()).get("easy").copied().unwrap_or_default()
    };
    for (speed, sigma, hz, lo, hi) in [(3., 3., 1, 10.3, 11.3), (2., 4., 1, 7.2, 10.5), (10., 2., 5, 35.5, 36.5), (2., 2., 5, 7., 8.), (25., 3., 5, 88.5, 91.5)] {
        let v = kmh(&measured(speed, sigma, hz, 0.));
        assert!((lo..=hi).contains(&v), "{speed} m/s, ±{sigma} m, {hz} Hz: {v}");
    }
    for (sigma, hz) in [(1., 1), (2., 5)] {
        let m = measured(8., sigma, hz, 15.);
        assert!((23.0..30.).contains(&kmh(&m)) && m.s < 305., "with stops");
    }
    for (sigma, hz) in [(3., 1), (2., 5)] {
        assert!(measured(0., sigma, hz, 0.).s < 100., "standing");
    }
}

#[test]
fn stops_and_starts() {
    let along = |at: &[(f64, f64)]| {
        let f: Vec<_> = at.iter().map(|(t, m)| fix(p(8.2, 46.05 - m * DEGREE), *t)).collect();
        track(Sport::Ski, &f, &straight()).get("easy").map(|t| t.m)
    };
    assert_eq!(along(&[(0., 100.), (1., 100.), (2., 100.), (3., 100.), (4., 100.), (5., 250.), (6., 100.), (7., 100.)]), None);
    assert!((along(&[(0., 100.), (1., 100.), (2., 100.), (3., 100.), (4., 100.), (21., 270.)]).unwrap() - 170.).abs() < 0.5);
    assert_eq!(along(&[(0., 100.), (0.2, 85.), (0.4, 85.), (0.6, 100.), (0.9, 100.)]), None);
}

// MARK: Bikes

fn bikes() -> Area {
    let line = |name: &str, lon: f64, z0: f64, z1: f64, kind: &str, grade: i32| {
        let c: Vec<_> = (0..=50).map(|i| f64::from(i)).map(|i| [lon, 46.05 - i * 0.001, z0 + (z1 - z0) * i / 50.]).collect();
        trail(name, kind, grade, &c)
    };
    let ways = vec![
        line("Down", 8.2, 1500., 1000., "path", 2),
        line("Steep", 8.21, 1500., 1000., "path", 3),
        one_way(line("Flat", 8.22, 1010., 1000., "path", 1)),
        line("Under", 8.2302, 1000., 1000., "track", -1),
        line("Gentle", 8.24, 1000., 1111., "path", 4),
        line("Level", 8.25, 1000., 1000., "track", -1),
    ];
    area("test", [8.2, 46., 8.24, 46.05], vec![lift("Chair", "chair_lift", &[p(8.23, 46.), p(8.23, 46.05)])], ways)
}
fn along(y0: f64, y1: f64, speed: f64, lon: f64) -> Vec<Fix> {
    fixes(p(lon, y0), p(lon, y1), speed, 0., 0.)
}
fn ride(f: &[Fix]) -> BTreeMap<String, Tally> {
    track(Sport::Mtb, f, &bikes())
}

#[test]
fn down_and_up_a_trail() {
    let d = ride(&along(46.045, 46.005, 5., 8.2))["down2"];
    assert!(near(d.m, 4448., 0.01) && near(d.dz, -400., 0.01) && near(kmh(&d), 18., 0.01));
    let up = ride(&along(46.005, 46.045, 2., 8.2));
    let u = up["up2"];
    assert!(up.len() == 1 && near(u.dz, 400., 0.01) && near(u.dz / u.s * 3600., 648., 0.01));
    assert!(near(ride(&along(46.005, 46.045, 1.4, 8.2))["up2"].m, 4448., 0.02));
    let own = ride(&with(along(46.045, 46.005, 5., 8.2), |f| f.speed = Some(5.5)));
    assert!((own["down2"].top - 19.8).abs() < 0.5);
}

#[test]
fn what_counts_as_riding() {
    for (lon, y0, y1, speed, want) in [
        (8.2, 46.005, 46.045, 6., ""),
        (8.21, 46.005, 46.045, 2., ""),
        (8.21, 46.045, 46.005, 4., "down3"),
        (8.22, 46.045, 46.005, 5., "flat1"),
        (8.22, 46.005, 46.045, 5., ""),
        (8.23, 46.005, 46.045, 3., ""),
        (8.2302, 46.005, 46.045, 5., "flat0"),
        (8.24, 46.045, 46.005, 2., ""),
        (8.24, 46.005, 46.045, 4., "flat4"),
    ] {
        let kinds: Vec<_> = ride(&along(y0, y1, speed, lon)).into_keys().collect();
        assert_eq!(kinds.join(","), want, "{lon} from {y0} at {speed} m/s");
    }
    assert!(ride(&with(along(46.045, 46.005, 5., 8.2), |f| f.acc = 40.)).is_empty());
    for speed in [Some(0.), None] {
        let sway = |i: i32| Fix { speed, ..fix(p(8.2, 46.02 + if i % 2 == 1 { 2. } else { -2. } * DEGREE), f64::from(i)) };
        assert!(ride(&(0..600).map(sway).collect::<Vec<_>>()).is_empty());
    }
}

#[test]
fn a_rider_whose_fixes_wander() {
    let mut rnd = Random(7919);
    let mut wander = |f: Vec<Fix>, sigma: f64, acc: f64| {
        let (mut x, mut y) = (0., 0.);
        with_mut(f, |f| {
            x = 0.9 * x + (rnd.next() * 2. - 1.) * sigma * 0.75;
            y = 0.9 * y + (rnd.next() * 2. - 1.) * sigma * 0.75;
            (f.ll, f.acc) = (p(f.ll[0] + x * east(), f.ll[1] + y * DEGREE), acc);
        })
    };
    fn with_mut(mut f: Vec<Fix>, change: impl FnMut(&mut Fix)) -> Vec<Fix> {
        f.iter_mut().for_each(change);
        f
    }
    let climb = ride(&wander(along(46.005, 46.045, 1.39, 8.2), 8., 20.))["up2"];
    assert!(climb.m > 4448. * 0.8 && near(kmh(&climb), 5., 0.15));
    let level = ride(&wander(along(46.005, 46.045, 5., 8.25), 6., 15.))["flat0"];
    assert!(level.m > 4448. * 0.9 && near(kmh(&level), 18., 0.1));
    let idle = wander((0..600).map(|i| fix(p(8.2, 46.02), f64::from(i))).collect(), 8., 15.);
    assert!(ride(&idle).values().map(|t| t.m).sum::<f64>() < 30.);
}

// MARK: What is kept

fn read(text: &str, sport: Sport) -> History {
    History::read(text, sport).unwrap_or_default()
}
fn kinds(h: &History) -> Vec<String> {
    h.0.iter().flat_map(|(d, k)| k.keys().map(move |k| format!("{d} {k}"))).collect()
}

#[test]
fn a_kept_history_is_read_without_what_cannot_be() {
    for odd in ["null", "[]", "\"x\"", "5", ""] {
        assert!(History::read(odd, Sport::Ski).is_none());
    }
    let bad = read(
        r#"{"2026-12-12":{"easy":null,"bogus":{"s":1,"m":1,"top":1},"intermediate":{"s":0,"m":1,"top":1},"advanced":{"s":10,"m":"x","top":1},
          "expert":{"s":10,"m":5,"top":-1},"novice":{"s":10,"m":50,"top":20}},"garbage":{"easy":{"s":1,"m":1,"top":1}},"2026-12-11":{"easy":{"s":10}},"2026-12-10":[],
          "stopped":"2026-12-12"}"#,
        Sport::Ski,
    );
    assert_eq!(kinds(&bad), ["2026-12-12 novice"]);
    assert_eq!(bad.0["2026-12-12"]["novice"], Tally { s: 10., m: 50., dz: 0., top: 20. });
    let huge = r#"{"2026-12-12":{"novice":{"s":1e300,"m":1,"top":1},"expert":{"s":1,"m":1e300,"top":1},"advanced":{"s":1,"m":1,"top":1e300}}}"#;
    assert!(kinds(&read(huge, Sport::Ski)).is_empty());
    let t = r#"{"s":10,"m":50,"dz":-5,"top":20}"#;
    let text = format!(
        r#"{{"2026-99-99":{{"down2:-10":{t}}},"2026-02-30":{{"down2:-10":{t}}},"2026-02-28":{{"down2:-10":{t},"down2:x":{t},"up4:+2":{t}}},"2026-02-27":{{"flat0:-0":{{"s":10,"m":0,"dz":0,"top":0}}}}}}"#
    );
    assert_eq!(kinds(&read(&text, Sport::Mtb)), ["2026-02-28 down2:-10"]);
}

/// The web's first bike histories had the slope without its sign, or none.
#[test]
fn the_first_bike_histories_are_still_read() {
    let old = r#"{"2026-02-28":{"down2":{"s":10,"m":50,"dz":-5,"top":20},"up1:8":{"s":10,"m":50,"dz":4,"top":9}}}"#;
    assert_eq!(kinds(&read(old, Sport::Mtb)), ["2026-02-28 down2:-10", "2026-02-28 up1:+8"]);
}

#[test]
fn sums_of_many_days() {
    let mut h = History::default();
    for i in 0..105 {
        let day = kante_fares::day::written(kante_fares::day::read("2026-01-01").unwrap() + chrono::Days::new(i));
        h.add(&day, &Stretch { kind: "easy".into(), sum: Tally { s: 1., m: 5., dz: 0., top: 18. } }, Sport::Ski);
    }
    assert!(h.0.len() == 100 && !h.0.contains_key("2026-01-01"));
    assert_eq!(h.stats(Sport::Ski).unwrap().rows[0].all.s, 100.);
    let mut signs = History::default();
    for (s, m, dz, top, kind) in [(60., 300., -3., 18., "flat0:-2"), (60.04, 300.04, 5.004, 18.04, "flat0:+2")] {
        signs.add("2026-12-12", &Stretch { kind: kind.into(), sum: Tally { s, m, dz, top } }, Sport::Mtb);
    }
    assert_eq!(signs.0["2026-12-12"]["flat0:+2"], Tally { s: 60., m: 300., dz: 5., top: 18. });
}

#[test]
fn their_own_speed() {
    let ski = |text: &str| read(text, Sport::Ski).pace(Sport::Ski).map(|p| p.kmh);
    assert_eq!(ski(r#"{"2026-12-12":{"novice":{"s":10,"m":50,"top":20}}}"#), None);
    assert_eq!(ski(r#"{"2026-12-12":{"intermediate":{"s":600,"m":6000,"top":50}}}"#), Some(40.));
    assert_eq!(ski(r#"{"2026-12-12":{"easy":{"s":300,"m":3000,"top":40}},"2026-12-13":{"advanced":{"s":300,"m":2250,"top":30}}}"#), Some(36.));
    assert_eq!(ski(r#"{"2026-12-12":{"easy":{"s":600,"m":24000,"top":0}}}"#), Some(80.));
    assert_eq!(ski(r#"{"2026-12-12":{"easy":{"s":600,"m":300,"top":0}}}"#), Some(5.));
    let measure = |kmh: f64, climb: f64, rides: &[(&str, f64, f64)]| {
        let mut h = History::default();
        for (kind, m, dz) in rides {
            let grade = kind.chars().last().unwrap().to_digit(10).unwrap();
            let sign = if *dz < 0. { '-' } else { '+' };
            let kind = format!("{kind}:{sign}{}", ((dz / m).abs() * 50.).round() * 2.);
            let s = bike_seconds([*m, *dz, f64::from(grade)], kmh, climb);
            h.add("2026-12-01", &Stretch { kind, sum: Tally { s, m: *m, dz: *dz, top: 30. } }, Sport::Mtb);
        }
        h.pace(Sport::Mtb).map(|p| (p.kmh, p.climb))
    };
    let mixed = [
        ("down0", 5000., -400.),
        ("down2", 3000., -300.),
        ("down5", 1000., -200.),
        ("flat1", 2000., -20.),
        ("flat0", 2000., 40.),
        ("up0", 4000., 320.),
        ("up1", 2000., 200.),
        ("up2", 1000., 100.),
    ];
    for pace in [(20., 750.), (32., 600.), (9., 300.)] {
        assert_eq!(measure(pace.0, pace.1, &mixed), Some(pace));
    }
    // without enough climbing it is guessed from the speed
    assert_eq!(measure(24., 900., &[("flat0", 5000., 149.), ("flat1", 2000., 50.), ("flat2", 1000., 20.)]), Some((24., 900.)));
    assert_eq!(measure(12., 450., &[("flat0", 5000., 149.), ("flat1", 2000., 50.), ("flat2", 1000., 20.)]), Some((12., 450.)));
    let one = |kind: &str, t: &str| read(&format!(r#"{{"2026-12-12":{{"{kind}":{t}}}}}"#), Sport::Mtb).pace(Sport::Mtb);
    assert_eq!(one("down0:-6", r#"{"s":600,"m":30000,"dz":-2000,"top":0}"#).unwrap().kmh, 40.);
    assert_eq!(one("down0:-6", r#"{"s":600,"m":300,"dz":-20,"top":0}"#).unwrap().kmh, 6.);
    assert!(one("up0:+8", r#"{"s":6000,"m":2000,"dz":150,"top":0}"#).is_none());
}
