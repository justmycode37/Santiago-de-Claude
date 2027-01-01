//! The areas' files, the ways through them and the piste maps.
use super::super::area::{self, distance, Info};
use super::super::network::{bike_seconds, smooth, station_indices, Request};
use super::super::wire::{LegKind, Pace, Route};
use super::super::{piste, way};
use super::*;

const V: Ll = Ll([8., 46.]);
const S: Ll = Ll([8., 46.018]);
const M: Ll = Ll([8., 46.009]);
const TOP: Ll = Ll([8., 46.0178]);
const HUT: Ll = Ll([8.012, 46.009]);

fn slopes(lifts: Vec<Lift>) -> Area {
    let red = [p(8.0003, 46.018), p(8.012, 46.018), p(8.012, 46.0135), p(8.012, 46.009), p(8.012, 46.0045), p(8.0003, 46.0001)];
    let black = [p(7.9997, 46.018), p(7.999, 46.018), p(7.999, 46.009), p(7.9997, 46.0001)];
    area("test", BOX, lifts, vec![run("Red", 2, &red), run("Black", 3, &black)])
}
fn one(kind: &str) -> Area {
    slopes(vec![lift("Lift", kind, &[V, M, TOP])])
}
fn halves(kind: &str, goes_on: bool) -> Area {
    let (a, b) = (lift("Lift", kind, &[V, M]), lift("Lift", kind, &[M, TOP]));
    slopes(vec![a, if goes_on { on(b) } else { b }])
}
/// Skis without `climb`. `waits` has those that are not the usual two minutes.
struct Going {
    kmh: f64,
    climb: Option<f64>,
    max: i32,
    no_down: bool,
    waits: Vec<Option<f64>>,
}
const SKIS: Going = Going { kmh: 25., climb: None, max: 5, no_down: false, waits: vec![] };
const BIKE: Going = Going { kmh: 16., climb: Some(600.), max: 2, no_down: false, waits: vec![] };
impl Going {
    fn request<'a>(&'a self, area: &'a Area) -> Request<'a> {
        Request { area, kmh: self.kmh, climb: self.climb, no_down: self.no_down, waits: &self.waits }
    }
    fn way(&self, a: &Area, from: Ll, to: Ll) -> Option<Route> {
        let sport = if self.climb.is_some() { Sport::Mtb } else { Sport::Ski };
        Some(way::build(a, sport, self.request(a).route(from, to, self.max)?))
    }
    fn seconds(&self, a: &Area, from: Ll, to: Ll) -> f64 {
        self.way(a, from, to).expect("there is one").seconds
    }
    fn kinds(&self, a: &Area, from: Ll, to: Ll) -> String {
        self.way(a, from, to).map_or("none".into(), |r| names(&r))
    }
    fn options(&self, a: &Area, from: Ll, to: Ll) -> Vec<Route> {
        let sport = if self.climb.is_some() { Sport::Mtb } else { Sport::Ski };
        let pace = Pace { kmh: self.kmh, climb: self.climb.unwrap_or(0.) };
        way::Routing { sport, area: a, pace, waits: &self.waits }.options(from, to, self.no_down)
    }
}
fn names(r: &Route) -> String {
    let named = r.legs.iter().filter(|l| l.kind != LegKind::Walk).map(|l| l.name.as_str());
    named.collect::<Vec<_>>().join(" ")
}
fn hardest(all: &[Route]) -> Vec<i32> {
    all.iter().map(|r| r.hardest).collect()
}

// MARK: Skis

#[test]
fn the_runs_and_lifts_allowed() {
    let (a, g) = (one("chair_lift"), one("gondola"));
    let up_to = |max| Going { max, ..SKIS };
    assert_eq!(SKIS.kinds(&a, S, V), "Black");
    assert_eq!(up_to(2).kinds(&a, S, V), "Red");
    assert_eq!(up_to(1).kinds(&a, S, V), "none", "a chair lift is not ridden down");
    assert_eq!(up_to(1).kinds(&a, S, p(8., 46.0005)), "none");
    assert_eq!(up_to(1).kinds(&g, S, V), "Lift");
    assert_eq!(Going { no_down: true, ..up_to(1) }.kinds(&g, S, V), "none");
    assert_eq!(SKIS.kinds(&a, p(9., 47.), HUT), "none");
    let r = SKIS.way(&a, V, HUT).unwrap();
    assert!(names(&r) == "Lift Red" && (120.0..=1800.).contains(&r.seconds));
    assert_eq!(r.legs.last().unwrap().line.last().unwrap()[1], HUT[1]);
    assert!((r.metres - r.legs.iter().map(|l| l.metres).sum::<f64>()).abs() < 1e-6);
}

#[test]
fn a_harder_way_is_offered_where_it_is_quicker() {
    let all = SKIS.options(&one("chair_lift"), S, V);
    assert!(hardest(&all) == [2, 3] && all[1].seconds < all[0].seconds - 60.);
    assert_eq!(SKIS.options(&one("chair_lift"), V, S).len(), 1);
    assert_eq!(names(&Going { no_down: true, ..SKIS }.options(&one("gondola"), S, V)[0]), "Red");
}

#[test]
fn speed_and_waits() {
    let a = one("chair_lift");
    let up = SKIS.seconds(&a, V, S);
    let at = |kmh| Going { kmh, ..SKIS }.seconds(&a, S, V);
    assert!(at(12.) > at(40.) * 2.);
    let wait = |s: Option<f64>| Going { waits: vec![s], ..SKIS };
    assert!((wait(Some(600.)).seconds(&a, V, S) - up - 480.).abs() < 1e-6);
    assert!(wait(None).way(&a, V, S).is_none(), "closed");
    let old = slopes(vec![lift("Lift (stillgelegt)", "gondola", &[V, M, TOP])]);
    assert!(SKIS.way(&old, V, S).is_none() && SKIS.request(&old).stations(HUT, 9).is_empty(), "it does not run any more");
    assert!(Going { kmh: 0., ..SKIS }.way(&a, S, V).is_none());
}

#[test]
fn a_ski_lift_in_pieces_has_one_wait() {
    let up = SKIS.seconds(&one("chair_lift"), V, S);
    let easy = Going { max: 0, ..SKIS };
    let s = |kind: &str, on: bool, a: Ll, b: Ll| easy.seconds(&halves(kind, on), a, b);
    assert!((s("chair_lift", true, V, S) - up).abs() < 1.);
    assert!((s("chair_lift", false, V, S) - up - 120.).abs() < 0.5);
    assert!(SKIS.way(&halves("chair_lift", true), M, S).is_some());
    assert!((s("gondola", true, TOP, M) - s("gondola", false, TOP, M)).abs() < 1.);
    assert!((s("gondola", true, TOP, V) - easy.seconds(&one("gondola"), TOP, V)).abs() < 1.);
}

#[test]
fn times_from_many_places_are_those_of_the_ways() {
    let a = one("gondola");
    let starts = [S, V, HUT, M, p(9., 47.)];
    for (s, from) in SKIS.request(&a).times(&starts, HUT).into_iter().zip(starts) {
        let one = SKIS.way(&a, from, HUT).map_or(f64::INFINITY, |r| r.seconds);
        assert!(s == one || (s - one).abs() < 1e-6, "{from:?}");
    }
}

#[test]
fn stations_to_ski_from_and_what_they_reach() {
    let more = [
        lift("Lift", "gondola", &[V, M, TOP]),
        lift("", "cable_car", &[p(7.9996, 46.), p(7.9996, 46.0179)]),
        lift("", "chair_lift", &[p(8.012, 46.), p(8.012, 46.01764)]),
        lift("", "gondola", &[V, M]),
    ];
    let a = slopes(more.to_vec());
    let found = SKIS.request(&a).stations(HUT, 9);
    assert_eq!(found.iter().map(|x| a.lifts[x.0].top()).collect::<Vec<_>>(), [TOP, M]);
    assert!((found[0].1 - SKIS.seconds(&a, TOP, HUT)).abs() < 1e-6);
    let to = |name: &str, top: f64| lift(name, "gondola", &[p(0., 0.), p(top, 0.)]);
    let unsure = Lift { unconfirmed: true, ..to("B", 0.01) };
    let lifts = vec![to("Außer Betrieb", 0.01), to("Closed", 0.01), to("A", 0.0095), unsure, to("C", 0.012)];
    let a = area("test", [0., 0., 0.02, 0.01], lifts, vec![run("", 1, &[p(0.01, 0.), p(0.02, 0.)])]);
    let of = |g: &Going| g.request(&a).stations(p(0.01, 0.), 2).iter().map(|x| x.0).collect::<Vec<_>>();
    let waits = vec![Some(0.), None];
    assert_eq!(of(&Going { waits: waits.clone(), ..SKIS }), [3, 4]);
    assert_eq!(of(&Going { waits: waits.clone(), ..BIKE }), [2, 4]);
    let reach = |waits| Going { waits, ..SKIS }.request(&a).reach(&[p(0., 0.)], 1)[0];
    assert!(reach(waits).km > 1. && reach(vec![Some(0.)]).down == 0.);
    assert_eq!(reach(vec![None; 5]).km, 0.);
}

#[test]
fn links_between_runs_do_not_chain() {
    let gap = |second: [Ll; 2]| {
        let runs = [run("", 1, &[p(0., 0.), p(0.01, 0.)]), run("", 2, &second), run("", 1, &[p(0.0106, 0.), p(0.02, 0.)])];
        area("test", [0., 0., 0.02, 0.01], vec![], runs.to_vec())
    };
    let go = |a: &Area| SKIS.request(a).routes(p(0., 0.), p(0.02, 0.));
    let over = go(&gap([p(0.0103, 0.), p(0.01031, 0.)]));
    assert_eq!(over.last().unwrap().edges.iter().map(|e| e.f).collect::<Vec<_>>(), [-1, 0, -1, 1, -1, 2, -1]);
    // a second run that goes away from the gap: two walks in a row would cross it
    let away = gap([p(0.0103, 0.), p(0.0103, 0.01)]);
    assert!(go(&away).is_empty());
    let times = SKIS.request(&away).times(&[p(0., 0.), p(0.0106, 0.)], p(0.02, 0.));
    assert!(times[0].is_infinite() && times[1].is_finite());
}

#[test]
fn unrated_runs() {
    let r = run("", -1, &[V, S]);
    assert_eq!((r.counted(Sport::Ski), Way { two: true, ..r }.counted(Sport::Ski)), (2, 1));
}

// MARK: Bikes

const HALF: Ll = Ll([8.004, 46.009]);
fn road() -> Way {
    trail("Road", "track", -1, &[[8., 46., 1000.], [8.03, 46., 1140.], [8.03, 46.018, 1260.], [8., 46.018, 1400.]])
}
fn flow() -> Way {
    one_way(trail("Flow", "path", 2, &[[8., 46.018, 1400.], [8.004, 46.009, 1200.], [8., 46., 1000.]]))
}
fn wood(lifts: Vec<Lift>) -> Area {
    let steep = trail("Steep", "path", 4, &[[8., 46.018, 1400.], [7.998, 46.009, 1200.], [8., 46., 1000.]]);
    area("test", [7.99, 46., 8.04, 46.02], lifts, vec![road(), flow(), steep])
}
fn up(kind: &str) -> Vec<Lift> {
    vec![lift("Lift", kind, &[V, TOP])]
}

#[test]
fn how_fast_one_rides_and_pushes() {
    for (m, dz, d, kmh, climb, minutes) in [
        (5000., 400., 0., 16., 600., 44.2),
        (5000., 400., 0., 12., 400., 65.),
        (5000., 400., 0., 22., 900., 30.),
        (3000., -360., 2., 16., 600., 12.5),
        (3000., -360., 2., 12., 400., 16.7),
        (3000., -360., 2., 22., 900., 9.1),
        (1000., 150., 3., 16., 600., 31.1),
        (10_000., -500., 0., 16., 600., 22.5),
        (10_000., 0., 0., 16., 600., 37.5),
    ] {
        assert!(near(bike_seconds([m, dz, d], kmh, climb) / 60., minutes, 0.03), "{m} {dz} S{d}");
    }
    let s = |m, dz, d| bike_seconds([m, dz, d], 16., 600.);
    assert!(s(1000., 40., 3.) < s(1000., 60., 3.));
    assert!(near(s(1000., 60., 3.), (1000_f64 / 0.9).hypot(60. / 0.1), 0.001), "pushed");
    assert_eq!(s(1000., 60., 3.), s(1000., 60., -1.));
    assert!(near(s(1000., 10., 4.), (1000_f64 / 0.9).hypot(10. / 0.1), 0.03) && near(s(1000., -100., 5.), 1000. / 0.9, 0.001));
    assert!(near(bike_seconds([1000., -100., 5.], 22., 900.), 1000. / (22. * 0.2 / 3.6), 0.001));
    assert!(s(0., 5., 0.) == 0. && (s(1000., 900., 0.) - s(1000., 400., 0.)).abs() < 1e-9);
}

#[test]
fn heights_are_evened_out() {
    let (mut rnd, mut along) = (Random(7919), vec![0.]);
    while along[along.len() - 1] < 1000. {
        along.push(along[along.len() - 1] + 3. + 6. * rnd.next());
    }
    let noisy: Vec<_> = along.iter().map(|a| [8.3, 46. + a * DEGREE, (1000. + a / 10. + rnd.next() - 0.5).round()]).collect();
    let climb = |z: &[f64]| z.windows(2).map(|w| (w[1] - w[0]).max(0.)).sum::<f64>();
    let way = trail("", "path", -1, &noisy);
    let z = smooth(&way);
    assert!(climb(&way.heights) > 105. && (climb(&z) - 100.).abs() < 3.);
    let mut steep: Vec<_> = (11..z.len() - 10).map(|i| (z[i] - z[i - 1]) / (along[i] - along[i - 1])).collect();
    steep.sort_by(f64::total_cmp);
    assert!((steep[steep.len() / 2] - 0.1).abs() < 0.005 && steep[0] > 0.08 && steep[steep.len() - 1] < 0.12);
    let of = |z: [f64; 3]| smooth(&trail("", "track", -1, &[[8., 46., z[0]], [8., 46.001, z[1]], [8., 46.002, z[2]]]));
    let even = of([1000., 1011., 1022.]);
    assert!(even[0] == 1000. && (even[1] - 1011.).abs() < 1e-9 && even[2] == 1022.);
    assert!((1010.0..1013.).contains(&of([1000., 1013., 1001.])[1]));
}

#[test]
fn trails_and_lifts() {
    let up_to = |max| Going { max, ..BIKE };
    let (chair, cabin, none) = (wood(up("chair_lift")), wood(up("gondola")), wood(vec![]));
    assert_eq!(BIKE.kinds(&chair, V, S), "Lift");
    let slow = Lift { seconds: Some(3000.), ..up("chair_lift").remove(0) };
    assert_eq!(BIKE.kinds(&wood(vec![slow]), V, S), "Road", "a slow lift is not worth it");
    assert_eq!((up_to(0).kinds(&chair, S, V), up_to(0).kinds(&cabin, S, V)), ("Road".into(), "Lift".into()));
    let no_down = |max| Going { no_down: true, ..up_to(max) };
    assert_eq!((no_down(0).kinds(&cabin, S, V), no_down(2).kinds(&cabin, V, S)), ("Road".into(), "Lift".into()));
    assert_eq!(BIKE.kinds(&chair, p(9., 47.), HALF), "none");
    assert_eq!(BIKE.kinds(&none, V, HALF), "Road Flow", "Flow is one-way, down");
    let mut both = wood(vec![]);
    both.ways[1].two = true;
    assert_eq!(BIKE.kinds(&both, V, HALF), "Flow");
    assert_eq!((up_to(1).kinds(&chair, S, V), BIKE.kinds(&chair, S, V), up_to(5).kinds(&chair, S, V)), ("Road".into(), "Flow".into(), "Flow".into()));
    let r = BIKE.way(&chair, V, HALF).unwrap();
    assert!(names(&r) == "Lift Flow" && r.up == 0. && (r.down - 200.).abs() < 0.5 && (600.0..1800.).contains(&r.seconds));
    let climb = up_to(5).way(&none, V, S).unwrap();
    assert!(names(&climb) == "Road" && (climb.up - 400.).abs() < 0.5 && near(climb.seconds, 2825., 0.01));
    let at = |kmh, climb| Going { kmh, climb: Some(climb), ..BIKE }.seconds(&none, V, S);
    assert!(at(12., 400.) > at(22., 900.) * 2.);
    let odd = Lift { seconds: Some(-1000.), ..up("gondola").remove(0) };
    assert!(near(up_to(0).seconds(&wood(vec![odd]), V, S), 240. + distance(V, TOP) / 5.5 + 22. / 0.9, 0.02), "a time that is none");
    let all = BIKE.options(&chair, S, V);
    assert!(hardest(&all) == [0, 2] && all[1].seconds < all[0].seconds - 60.);
    assert_eq!(names(BIKE.options(&wood(vec![]), S, V).last().unwrap()), "Flow");
}

#[test]
fn starts_and_ends_between_a_trails_points() {
    let long = |two: bool, kind: &str| Way { two, ..trail("Long", kind, -1, &[[8.1, 46., 1000.], [8.1, 46.02, 1100.]]) };
    let on = |w: Vec<Way>| area("test", [7.99, 46., 8.2, 46.02], vec![], w);
    let (mid, north, south) = (p(8.1007, 46.01), p(8.1, 46.0195), p(8.1, 46.0005));
    let (both, one) = (on(vec![long(true, "track")]), on(vec![long(false, "track")]));
    let r = BIKE.way(&both, mid, north).unwrap();
    assert!(names(&r) == "Long" && near(r.legs[0].metres, 54., 0.05) && (r.up - 48.).abs() < 0.5);
    assert_eq!(BIKE.kinds(&both, p(8.1007, 46.005), mid), "Long");
    assert_eq!((BIKE.kinds(&one, mid, south), BIKE.kinds(&one, south, mid)), ("none".into(), "Long".into()));
    let e = east();
    let round = [[-230., 46.01], [-230., 46.025], [230., 46.025], [230., 46.01]].map(|[x, y]| [8.1 + x * e, y, 1000.]);
    let flat = trail("Long", "path", -1, &[[8.1, 46., 1000.], [8.1, 46.02, 1000.]]);
    let across = on(vec![flat, trail("Round", "track", -1, &round)]);
    assert_eq!(BIKE.kinds(&across, p(8.1 - 230. * e, 46.01), p(8.1 + 230. * e, 46.01)), "Round", "a trail is no stepping stone");
}

#[test]
fn pushing_up_a_hill_costs_its_climb() {
    let (low, high, north) = (p(8.2, 46.2), p(8.2 + 520. * east(), 46.2), 46.2 + 700. * DEGREE);
    let back = [[8.2, 46.2, 1000.], [8.2, north, 1075.], [high[0], north, 1075.], [high[0], 46.2, 1150.]];
    let stub = [[8.2 + 256. * east(), 46.2, 1075.], [8.2 + 264. * east(), 46.2, 1075.]];
    let hill = area("test", [8.2, 46.2, 8.21, 46.21], vec![], vec![trail("Back", "track", -1, &back), trail("Stub", "track", -1, &stub)]);
    assert!(BIKE.kinds(&hill, low, high) == "Back" && near(BIKE.seconds(&hill, low, high), 1071., 0.02));
    assert_eq!(BIKE.kinds(&hill, high, low), "Back");
}

#[test]
fn stepping_stones() {
    let round = |w: f64| [[8., 46.1, 1000.], [8. + w * east(), 46.1, 1000.], [8. + w * east(), 46.1045, 1000.], [8., 46.1045, 1000.]];
    let (f, g) = (p(8., 46.1), p(8., 46.1045));
    let spur = trail("Spur", "path", 3, &[[8., 46.10225, 1000.], [8.01, 46.10225, 1000.]]);
    let ways = [trail("Round", "track", -1, &round(1350.)), trail("Loop", "path", 2, &round(600.)), spur];
    let on = |w: &[Way]| area("test", [8., 46.1, 8.02, 46.105], vec![], w.to_vec());
    let hard = Going { max: 3, ..BIKE };
    assert_eq!(hard.kinds(&on(&ways), f, g), "Loop");
    let dot = trail("Dot", "track", -1, &[[8., 46.10225, 1000.]; 2]);
    assert_eq!(BIKE.kinds(&on(&[ways[0].clone(), dot]), f, g), "Round");
    assert_eq!(hardest(&BIKE.options(&on(&ways), f, g)), [0, 2]);
    assert!(hard.way(&on(&ways[2..]), f, g).unwrap().legs.iter().any(|l| l.kind == LegKind::Way && l.metres > 0.));
}

#[test]
fn a_bike_lift_in_pieces_has_one_wait() {
    let pieces = |goes_on: bool, name: &str| {
        let (a, b) = (lift(name, "gondola", &[V, M]), lift(name, "gondola", &[M, TOP]));
        wood(vec![a, if goes_on { on(b) } else { b }])
    };
    let easy = Going { max: 0, ..BIKE };
    let (one, two) = (distance(V, M) / 5.5, distance(M, TOP) / 5.5);
    for (on, a, b, want) in [
        (true, V, TOP, 240. + one + two),
        (true, M, TOP, 240. + two),
        (false, M, TOP, 240. + two),
        (true, TOP, V, 240. + one + two),
        (true, M, V, 240. + one),
        (false, V, TOP, 480. + one + two),
    ] {
        assert!(near(easy.seconds(&pieces(on, "G"), a, b), want, 0.001));
    }
    for (on, a, b, lifts) in [(true, V, TOP, 1), (true, TOP, V, 1), (false, V, TOP, 2)] {
        let r = easy.way(&pieces(on, ""), a, b).unwrap();
        assert_eq!(r.legs.iter().filter(|l| l.kind == LegKind::Lift).count(), lifts);
    }
}

#[test]
fn parallel_trails_keep_the_one_drawn_first() {
    let line = [[8., 46., 1000.], [8., 46.018, 1000.]];
    let ways = [3, 1, 1].map(|d| one_way(trail("Line", "track", d, &line)));
    let a = area("test", BOX, vec![], ways.to_vec());
    for level in [1, 3] {
        let found = BIKE.request(&a).route(V, S, level).unwrap();
        assert_eq!(found.edges.iter().map(|e| e.f).filter(|f| *f >= 0).collect::<Vec<_>>(), [1]);
    }
    assert!(BIKE.request(&a).route(V, S, 0).is_none());
}

#[test]
fn stations_that_carry_bikes() {
    let (a, b, c, d) = (p(8.01, 46.01), p(8.01 + 60. * east(), 46.01), p(8.02, 46.01), p(8.03, 46.01));
    let lifts = vec![
        lift("", "gondola", &[V, a]),
        lift("", "cable_car", &[V, b]),
        Lift { unconfirmed: true, ..lift("", "funicular", &[V, c]) },
        lift("", "chair_lift", &[V, d]),
        on(lift("", "gondola", &[a, S])),
    ];
    let wood = wood(lifts);
    let found = BIKE.request(&wood).stations(HALF, 99);
    assert_eq!(found.iter().map(|x| wood.lifts[x.0].top()).collect::<Vec<_>>(), [a, S]);
    assert_eq!(station_indices(&[p(0., 0.), p(0., 0.0008), p(0., 0.001), p(0., 0.002)], 2), [0, 2]);
}

// MARK: Areas

fn info(id: &str, b: [f64; 4]) -> Info {
    Info { id: id.into(), name: id.into(), bounds: Bounds(b) }
}

#[test]
fn the_nearest_network_first() {
    let list = [info("big", [7.99, 46., 8.03, 46.03]), info("small", [8., 46., 8.01, 46.01])];
    let big = run("", 1, &[p(8.005, 46.006), p(8.005, 46.004)]);
    let long = trail("", "track", -1, &[[8.005, 45.99, 0.], [8.005, 46.02, 0.]]);
    let drag = lift("", "drag_lift", &[p(8.009, 46.018), p(8.0095, 46.019)]);
    let cabin = lift("", "gondola", &[p(8.005, 46.0068), p(8.006, 46.008)]);
    let at = |loaded: &[(&str, Area)], place: Ll, m: f64| {
        let nearest = |id: &str| loaded.iter().find(|a| a.0 == id).map(|a| a.1.sight(place, Sport::Ski).nearest);
        area::ranked(&list, place, m, nearest).iter().map(|a| a.id.as_str()).collect::<Vec<_>>().join(",")
    };
    let a = |lifts: Vec<Lift>, ways: Vec<Way>| area("", BOX, lifts, ways);
    let here = p(8.005, 46.005);
    let small = ("small", a(vec![drag], vec![]));
    assert_eq!(at(&[("big", a(vec![], vec![big])), small.clone()], here, 0.), "big,small");
    assert_eq!((at(&[], here, 0.), at(&[small], here, 0.)), ("small,big".into(), "small,big".into()));
    assert_eq!(at(&[], p(8.0105, 46.005), 111.), "big,small");
    assert_eq!((at(&[], p(9., 47.), 0.), at(&[], p(8.0312, 46.005), 111.)), (String::new(), "big".into()));
    // a long line beside them counts, not only its points
    assert_eq!(at(&[("big", a(vec![], vec![long])), ("small", a(vec![cabin], vec![]))], here, 0.), "big,small");
}

#[test]
fn the_area_that_has_a_way() {
    let a = Area { id: "A".into(), ..one("chair_lift") };
    let drag = lift("", "drag_lift", &[p(8.025, 46.005), p(8.026, 46.01)]);
    let b = area("B", [8.005, 46., 8.03, 46.02], vec![drag], vec![]);
    let in_b = p(8.025, 46.012);
    let pick = |near: &[&Area], lost: &[&Area], start: Option<Ll>, you: Option<Ll>| {
        let lost: Vec<_> = lost.iter().map(|a| a.bounds).collect();
        let found = way::pick(near, &lost, start, you, |a, from| SKIS.options(a, from, HUT))?;
        Some((found.area.id.clone(), found.from, !found.routes.is_empty()))
    };
    let is = |id: &str, from: Option<Ll>, way: bool| Some((id.to_string(), from, way));
    assert_eq!(pick(&[&b, &a], &[], Some(S), Some(in_b)), is("A", Some(S), true));
    assert_eq!(pick(&[&b, &a], &[], Some(in_b), Some(V)), is("B", Some(in_b), false));
    assert_eq!(pick(&[&a], &[&b], Some(in_b), Some(V)), None, "the area it starts in could not be read");
    assert_eq!(pick(&[&a], &[&b], None, Some(V)), is("A", Some(V), true));
    assert_eq!(pick(&[], &[&a, &b], None, Some(V)), None);
    assert_eq!(pick(&[&a], &[], None, None), is("A", None, false));
}

#[test]
fn what_is_near_a_place() {
    let down = |lon: f64, grade: i32| run("", grade, &[p(lon, 46.01), p(lon, 46.)]);
    let lifts = vec![lift("L", "chair_lift", &[V, p(8., 46. + 1000. * DEGREE)]), lift("C", "gondola", &[p(8.002, 46.), p(8.002, 46.01)])];
    let ways = vec![down(8.0001, -1), Way { two: true, ..down(8.0001, 1) }, down(8.0003, 1), down(8.0004, 3)];
    let a = area("test", BOX, lifts, ways);
    let at = p(8.00015, 46.005);
    let (ski, bike) = (a.sight(at, Sport::Ski), a.sight(at, Sport::Mtb));
    assert!((ski.nearest - 0.00005 / east()).abs() < 0.1);
    assert_eq!(ski.way.unwrap().0, 2, "a run of a known difficulty, skied one way");
    assert!((ski.lift - 0.00185 / east()).abs() < 1., "nobody skis down a chair lift");
    assert!(bike.way.unwrap().0 == 0 && (bike.lift - 0.00015 / east()).abs() < 0.1);
    assert!(a.sight(p(8.0012, 46.005), Sport::Ski).way.is_none(), "too far from all of them");
}

#[test]
fn files_are_read_without_what_cannot_be() {
    let text = r#"[{"id":"x-1","n":"4 Vallées – Verbier/La Tzoumaz","b":[7,46,7.1,46.1]},{"id":"../x","n":"Bad","b":[7,46,7.1,46.1]},{"id":"z","n":"Zermatt - Cervinia/V","b":[-1e300,46,1e300,46.1]}]"#;
    let list = area::index(text).unwrap();
    assert_eq!(list.iter().map(|a| (a.id.as_str(), a.name.as_str())).collect::<Vec<_>>(), [("x-1", "4 Vallées – Verbier")]);
    assert!(area::index("<html>").is_none());
    let ski = r#"{"n":"A - C/B","b":[7,46,7.1,46.1],"lifts":[{"n":"G","k":"gondola","c":[[7,46],[7,46.01]],"s":300,"j":1},{"k":"platter","c":[[7,46]]}],
        "pistes":[{"n":"","r":"5","d":"easy","c":[[7,46.01],[7,46]],"w":1},{"d":"odd","c":[[7,46.01],[7,46]]},{"c":[[7,146],[7,46]]}],"places":[{"n":"Hut","k":"restaurant","c":[7,46]}]}"#;
    let a = area::read(ski, "a", Sport::Ski).unwrap();
    assert!(a.name == "A – C" && a.lifts.len() == 1 && a.lifts[0].joined && a.lifts[0].seconds == Some(300.));
    assert_eq!(a.ways.iter().map(|w| (w.name.as_str(), w.grade, w.two)).collect::<Vec<_>>(), [("5", Some(1), true), ("", Some(5), false)]);
    assert_eq!(a.places[0].name, "Hut");
    let bikes = r#"{"n":"A","b":[7,46,7.1,46.1],"lifts":[{"k":"gondola","c":[[7,46],[7,46.01]],"u":1,"s":1e300}],"places":[],
        "trails":[{"d":3,"k":"path","o":1,"c":[[7,46,900],[7,46.01,1000]]},{"k":"track","c":[[7,46],[7,46.01]]},{"k":"path","c":[[7,46,1e20],[7,46.01,1000]]}]}"#;
    let b = area::read(bikes, "a", Sport::Mtb).unwrap();
    assert!(b.lifts[0].unconfirmed && b.ways.len() == 1 && b.ways[0].heights == [900., 1000.] && !b.ways[0].two);
    assert!((BIKE.seconds(&b, b.lifts[0].bottom(), b.lifts[0].top()) - 240. - 1112. / 5.5).abs() < 1., "a time no ride has");
    assert!(area::read("[]", "a", Sport::Ski).is_none());
    let polar = area("p", [6., 89., 8., 90.], vec![lift("Polar", "gondola", &[p(7., 89.99), p(7., 89.999)])], vec![]);
    assert!(SKIS.way(&polar, p(7., 90.), p(7., 89.99)).is_some());
}

/// The published files themselves.
#[test]
fn every_published_area_is_read() {
    let root = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data");
    for (sport, folder) in SPORTS.into_iter().zip(["ski", "mtb"]) {
        let text = |name: &str| std::fs::read_to_string(format!("{root}/{folder}/{name}.json")).unwrap();
        let list = area::index(&text("areas")).unwrap();
        assert!(list.len() > 50);
        for a in &list {
            let read = area::read(&text(&a.id), &a.id, sport).unwrap();
            assert!(read.lifts.len() + read.ways.len() > 0 && read.name == a.name, "{}", a.id);
        }
    }
    assert!(piste::read(&std::fs::read_to_string(format!("{root}/ski/maps.json")).unwrap()).unwrap().len() > 50);
}

// MARK: Piste maps

fn flat(at: Ll) -> [f64; 2] {
    [1000. + (at[0] - 8.) * 20_000. - (at[1] - 46.) * 3000., 800. - (at[1] - 46.) * 25_000. + (at[0] - 8.) * 2000.]
}
const MARKS: [Ll; 5] = [Ll([7.98, 45.99]), Ll([8.02, 45.99]), Ll([7.98, 46.02]), Ll([8.02, 46.02]), Ll([8., 46.005])];
fn picture(url: &str, east: f64, marks: &[[f64; 4]]) -> Value {
    let marks: Vec<_> = marks.iter().map(|m| [m[0] + east, m[1], m[2], m[3]]).collect();
    json!({"url":format!("https://x.ch/{url}"),"w":2000,"h":1200,"p":marks})
}
fn marks() -> Vec<[f64; 4]> {
    MARKS.iter().map(|m| [m[0], m[1], flat(*m)[0], flat(*m)[1]]).collect()
}
fn off(a: Option<Ll>, b: [f64; 2]) -> f64 {
    a.map_or(f64::INFINITY, |a| (a[0] - b[0]).hypot(a[1] - b[1]))
}

#[test]
fn a_place_in_the_picture() {
    let map = |m: &[[f64; 4]]| piste::read(&json!({"a":picture("a.jpg", 0., m)}).to_string()).unwrap().remove(0);
    let at = p(8.011, 46.013);
    assert!(off(map(&marks()).spot(at), flat(at)) < 1e-6);
    let mut bent = marks();
    bent[4][2] += 40.;
    let map_bent = map(&bent);
    for m in &bent[..1] {
        assert!(off(map_bent.spot(p(m[0], m[1])), [m[2], m[3]]) < 1e-6, "the marks stay where they are");
    }
    let (half, straight) = (map_bent.spot(p(8.01, 46.005)), flat(p(8.01, 46.005)));
    assert!(off(half, straight) < 40. && half.unwrap()[0] > straight[0]);
    assert!(map_bent.spot(p(8.2, 46.005)).is_none(), "far from every mark");
    assert!(map_bent.spot(p(8., 46.045)).is_none(), "over the picture's edge");
    let line: Vec<_> = (0..5).map(f64::from).map(|i| [8. + i * 0.005, 46. + i * 0.003, 100. + i * 200., 100. + i * 150.]).collect();
    assert!(map(&line).spot(p(8.01, 46.006)).is_none(), "marks in one line say nothing about the sides");
}

#[test]
fn which_picture() {
    let (here, moved, link) = (picture("flat", 0., &marks()), picture("moved", 0.01, &marks()), json!({"url":"https://x.ch/link"}));
    let maps = piste::read(&json!({"x":here,"z":[link,moved],"w":[here,moved],"l":link}).to_string()).unwrap();
    let pick = |ids: &str, lon: f64, lat: f64| {
        let ids: Vec<_> = ids.split_whitespace().map(String::from).collect();
        let m = piste::pick(&maps, &ids, p(lon, lat));
        m.map_or("-".into(), |m| format!("{}:{}", m.shown.area, m.shown.url.rsplit('/').next().unwrap()))
    };
    for (ids, lon, lat, want) in [
        ("x z", 8.012, 46.005, "x:flat"),
        ("x z", 7.99, 46.005, "x:flat"),
        ("w", 8.012, 46.005, "w:moved"),
        ("w", 8.02, 46.019, "w:flat"),
        ("x l", 7.95, 46.005, "x:flat"),
        ("x", 9., 47., "x:flat"),
        ("z x", 9., 47., "z:link"),
        ("l x", 9., 47., "l:link"),
        ("l x", 8., 46.005, "x:flat"),
        ("", 8., 46.005, "-"),
        ("y", 8., 46.005, "-"),
        ("y l", 9., 47., "-"),
        ("y x", 8., 46.005, "-"),
    ] {
        assert_eq!(pick(ids, lon, lat), want, "{ids} at {lon}, {lat}");
    }
    let odd = json!({"b":[{"url":"https://x.ch/b"},{"url":"http://x.ch/c"}],"c":{"url":"javascript:alert(1)"},"d":{"url":"https://x.ch/d.jpg","w":-1,"h":10,"p":marks()}});
    let read = piste::read(&odd.to_string()).unwrap();
    assert_eq!(read.iter().map(|m| (m.shown.area.as_str(), m.shown.size)).collect::<Vec<_>>(), [("b", None), ("d", None)], "a size that is none: only its link");
}
