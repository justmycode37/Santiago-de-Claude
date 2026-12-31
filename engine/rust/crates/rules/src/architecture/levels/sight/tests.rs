use super::super::tests::Made;
use super::*;
use std::sync::MutexGuard;

/// Only the last few stations are kept, and the tests run side by side: one at a time has its station open.
static TURN: Mutex<()> = Mutex::new(());

/// A station as a host has it, and the tracks that the rules know of.
struct Open {
    station: Arc<Station>,
    id: u32,
    _turn: MutexGuard<'static, ()>,
}
impl Open {
    fn new(key: &str) -> Self {
        let turn = TURN.lock().unwrap_or_else(|e| e.into_inner());
        let made = Made::new(key);
        let text = made.head["sight"].as_str().unwrap();
        let mut input = (text.len() as u32).to_le_bytes().to_vec();
        input.extend(text.as_bytes());
        input.resize(4 + text.len().next_multiple_of(4), 0);
        let masks = &made.data[made.data.len() - made.count("masks")..];
        let size = ["width", "height"].map(|k| made.head["grid"][k].as_u64().unwrap() as usize);
        for f in made.floors() {
            let from = f["field"].as_u64().unwrap() as usize * size[0] * size[1];
            input.extend(&masks[from..][..size[0] * size[1]]);
        }
        let id = u32::from_le_bytes(open(&input).unwrap().try_into().unwrap());
        Self { station: get(id).unwrap(), id, _turn: turn }
    }
    fn floor(&self, level: f64) -> usize {
        self.station.floor_of(level).unwrap()
    }
    fn level(&self, level: f64, eye: Option<V3>) -> Level {
        let station = self.station.clone();
        Level { station, floor: self.floor(level), scale: [1., 1.], zero: [0., 0.], sea: 0., open: 1., eye }
    }
    fn holds(&self, level: f64, p: Point) -> bool {
        self.station.floors[self.floor(level)].1.holds(p)
    }
    /// The track of a level with the most of it in the pit of another one, led straight on at both ends.
    fn way(&self, track: f64, pit: f64) -> Way {
        let own = self.station.tracks[..self.station.own].iter().filter(|t| t.rail.floor == self.floor(track));
        let inside = |w: &Way| (0..w.long() as usize).filter(|&d| self.holds(pit, w.at(d as f64))).count();
        own.map(|t| Way::new(&t.rail)).max_by_key(inside).unwrap()
    }
    fn ask(&self, level: f64, eye: Option<V3>, leaving: bool, all: &[Asked]) -> Option<Vec<f64>> {
        let mut input = vec![];
        for v in [u32::from(eye.is_some()) | u32::from(leaving) << 1, 1, all.len() as u32] {
            input.extend(v.to_le_bytes());
        }
        self.write(level, eye, &mut input);
        for a in all {
            input.extend(u32::from(a.marked).to_le_bytes());
            input.extend((a.parts.len() as u32).to_le_bytes());
            input.extend([a.on, a.since].iter().flat_map(|v| (*v as f32).to_le_bytes()));
            for p in a.parts {
                input.extend(p.a.iter().chain(&p.b).flat_map(|v| (*v as f32).to_le_bytes()));
                input.extend((u32::from(p.under) | u32::from(p.bar) << 1).to_le_bytes());
            }
        }
        let out = vehicles(&input)?;
        Some(out.as_chunks::<4>().0.iter().map(|&b| f64::from(f32::from_le_bytes(b))).collect())
    }
    fn write(&self, level: f64, eye: Option<V3>, input: &mut Vec<u8>) {
        input.extend(self.id.to_le_bytes());
        input.extend((self.floor(level) as u32).to_le_bytes());
        let [x, y, z] = eye.unwrap_or_default();
        input.extend([1., 0., 1., 0., 0., 1., x, y, z].iter().flat_map(|v: &f64| v.to_le_bytes()));
    }
    /// One that nobody has asked for before.
    fn new_one(&self, level: f64, eye: Option<V3>, parts: &[Part]) -> Seen {
        Seen::new(&self.ask(level, eye, false, &[Asked { marked: false, on: 0., since: -1., parts }]).unwrap())
    }
}
struct Asked<'a> {
    marked: bool,
    on: f64,
    since: f64,
    parts: &'a [Part],
}
struct Seen {
    on: f64,
    badge: f64,
    goal: f64,
    /// Of each part: the heights of its ends, how clear they are, and how much of it is there.
    parts: Vec<[f64; 5]>,
}
impl Seen {
    fn new(v: &[f64]) -> Self {
        Self { on: v[0], badge: v[1], goal: v[2], parts: v[3..].as_chunks::<5>().0.to_vec() }
    }
    fn there(&self) -> Vec<f64> {
        self.parts.iter().map(|p| p[4]).collect()
    }
}

struct Way {
    line: Line,
    up: f64,
}
impl Way {
    const MORE: f64 = 700.;
    fn new(r: &Rail) -> Self {
        let mut line = r.line.clone();
        let on = |a: Point, b: Point| add(a, sub(a, b), Self::MORE / len(sub(a, b)));
        let (first, last) = (on(line[0], line[1]), on(line[line.len() - 1], line[line.len() - 2]));
        line.insert(0, first);
        line.push(last);
        Self { line, up: r.up }
    }
    fn long(&self) -> f64 {
        self.line.windows(2).map(|s| len(sub(s[1], s[0]))).sum()
    }
    fn at(&self, mut d: f64) -> Point {
        for s in self.line.windows(2) {
            let l = len(sub(s[1], s[0]));
            if d <= l {
                return add(s[0], sub(s[1], s[0]), d / l.max(1e-9));
            }
            d -= l;
        }
        self.line[self.line.len() - 1]
    }
    /// Whether the station's plan has it there; what is beyond is only led straight on.
    fn is_own(&self, d: f64) -> bool {
        d >= Self::MORE && d <= self.long() - Self::MORE
    }
    fn train(&self, head: f64, coaches: usize, under: bool) -> Vec<Part> {
        self.train_at(head, coaches, under, |_| self.up)
    }
    fn train_at(&self, head: f64, coaches: usize, under: bool, up: impl Fn(f64) -> f64) -> Vec<Part> {
        let end = |k: usize| {
            let d = head - k as f64 * 25.;
            let p = self.at(d);
            [p[0], p[1], up(d)]
        };
        (0..coaches).map(|k| Part { a: end(k + 1), b: end(k), under, bar: false }).collect()
    }
}
const HIGH: Option<V3> = Some([0., 0., 5000.]);
fn one(p: Point, up: f64, under: bool) -> [Part; 1] {
    [Part { a: [p[0], p[1], up], b: [p[0] + 1., p[1], up], under, bar: false }]
}

/// Two stations lie one below the other at Zürich HB: 41 to 44 and 31 to 34 are less than two metres apart in height.
#[test]
fn a_train_is_on_the_level_of_its_track() {
    let s = Open::new("zurich");
    for level in [-5., -4., -3., 0.] {
        let way = s.way(level, level);
        let middle = way.at(way.long() / 2.);
        assert!(s.holds(level, middle), "{level}");
        // (the survey of a tunnel is a metre or two off)
        for off in [-1.5, 0., 1.5] {
            let seen = s.new_one(level, HIGH, &one(middle, way.up + off, level < 0.));
            assert_eq!((seen.on, seen.badge), (1., 1.), "{level}, {off} m");
            let [za, zb, a, b, there] = seen.parts[0];
            assert!((za - way.up).abs() < 0.01 && (zb - way.up).abs() < 0.01, "{level}: {za}, {zb}");
            assert_eq!([a, b, there], [1.; 3], "{level}, {off} m");
        }
        let over = s.new_one(level, HIGH, &one(middle, way.up + 13., false));
        assert_eq!((over.on, over.badge, over.there()), (0., 0., vec![0.]), "{level}");
        let far = s.new_one(level, HIGH, &one([5000., 5000.], 0., false));
        assert_eq!((far.on, far.badge, far.there()), (0., 1., vec![1.]), "{level}");
        // on the flat map, where nobody knows how high it is: on its own level, and on no other one that is open there
        for other in s.station.floors.iter().map(|f| f.0.id) {
            let seen = s.new_one(other, None, &one(middle, 0., level < 0.));
            let is_own = other == level;
            assert_eq!(seen.on, f64::from(is_own), "{level} on {other}");
            let is_gone = !is_own && s.holds(other, middle) && s.level(other, None).field().at(middle) > 1.;
            assert!(!is_gone || seen.there() == [0.] && seen.badge == 0., "{level} on {other}: {:?}", seen.there());
        }
    }
}

/// From one frame to the next only as much less of it is seen as has gone under the rim, and which level it is on
/// changes only where nothing of it is at the rim.
#[test]
fn no_coach_comes_or_goes_at_once() {
    for (key, track, shown, is_here) in [
        ("baden", 0., -1., false),
        ("hardbruecke", 0., -1., false),
        ("zurich", 0., -4., false),
        ("zurich", -5., -3., false),
        ("zurich", -3., -5., false),
        ("zurich", -5., -5., true),
        ("zurich", -4., -4., true),
    ] {
        let s = Open::new(key);
        let (way, l) = (s.way(track, shown), s.level(shown, HIGH));
        let about: Vec<_> = (0..way.long() as usize).map(|d| d as f64).filter(|&d| s.holds(shown, way.at(d))).collect();
        let (from, to, long) = (about[0], about[about.len() - 1], 100.);
        // (led straight on beyond its plan a track may come over another level's: no train goes there)
        let is_alien = |d: f64| {
            let on = s.station.rail(way.at(d), way.up);
            !way.is_own(d) && on.is_some_and(|n| n != s.floor(track))
        };
        let (mut last, mut was): (Option<Vec<f64>>, Option<(bool, f64)>) = (None, None);
        let (mut most, mut least) = (0f64, 1f64);
        let steps = ((to - from + long + 60.) * 2.) as usize;
        for head in (0..steps).map(|k| from - 30. + k as f64 / 2.) {
            if (0..=22).any(|k| is_alien(head + 5. - f64::from(k) * 5.)) {
                (last, was) = (None, None);
                continue;
            }
            let train = way.train(head, 4, track < 0.);
            let here = Stands::new(&l, &train).here;
            let each: Vec<_> = train.iter().map(|p| if here { 1. } else { share(&l, p.on(&l)) }).collect();
            let whole = train.iter().map(|p| share(&l, p.on(&l))).sum::<f64>() / 4.;
            if let Some((_, before)) = was.filter(|w| w.0 != here) {
                assert!(before.min(whole) > 0.999, "{key} {track} on {shown}, {head}: {before}, {whole}");
            }
            for (a, b) in last.iter().flatten().zip(&each) {
                most = most.max((a - b).abs());
            }
            least = each.iter().fold(least, |a, &b| a.min(b));
            (last, was) = (Some(each), Some((here, whole)));
        }
        assert!(most < 0.08, "{key} {track} on {shown}: {most} of a coach at once");
        assert_eq!(least, f64::from(is_here), "{key} {track} on {shown}");
    }
}

/// Out of the open level into its tunnel it stays whole, and no part of it jumps, however far the tunnel's survey is
/// from the station's tracks.
#[test]
fn a_train_comes_into_a_level_as_a_whole() {
    let s = Open::new("zurich");
    let way = s.way(-4., -4.);
    for off in [-5., 2., 5.] {
        let up = |d: f64| way.up + off * ((Way::MORE - d) / 20.).clamp(0., 1.);
        let (mut last, mut clear): (Option<Seen>, Option<f64>) = (None, None);
        let mut most = 0f64;
        for x in -150..=60 {
            let head = Way::MORE + f64::from(x);
            let seen = s.new_one(-4., HIGH, &way.train_at(head, 8, true, up));
            assert_eq!(seen.parts.len(), 8);
            if seen.on > 0. {
                clear.get_or_insert(head);
                assert_eq!(seen.there(), [1.; 8], "{off}, {x}");
            }
            assert!(clear.is_none() || seen.on == 1., "{off}, {x}: it is on its level, and then it is not");
            // (two parts that meet are as high there, and as clear)
            for p in seen.parts.windows(2) {
                assert!((p[0][0] - p[1][1]).abs() < 0.01 && (p[0][2] - p[1][3]).abs() < 0.01, "{off}, {x}");
            }
            for (a, b) in last.iter().flat_map(|l| &l.parts).zip(&seen.parts) {
                most = most.max((a[0] - b[0]).abs());
            }
            last = Some(seen);
        }
        assert!(most < 0.5, "{off}: {most} m at once");
        let seen = s.new_one(-4., HIGH, &way.train_at(Way::MORE + 60., 8, true, up));
        assert!(seen.parts[0][3] == 1. && seen.parts[7][2] == 0., "clear in the station, and as its tunnel behind it");
        // on another level it is that one's rim that ends it, and none of it is moved
        let other = s.new_one(0., HIGH, &way.train_at(Way::MORE + 60., 8, true, up));
        assert!(other.on == 0. && other.parts.iter().all(|p| p[2] == 0. && p[3] == 0.));
    }
}

#[test]
fn it_goes_over_from_level_to_level() {
    let s = Open::new("zurich");
    let way = s.way(-4., -4.);
    let train = way.train(way.long() / 2. + 50., 4, true);
    let go = |on: f64, since: f64, leaving: bool, marked: bool| {
        Seen::new(&s.ask(-4., HIGH, leaving, &[Asked { marked, on, since, parts: &train }]).unwrap())
    };
    let (mut on, mut steps) = (0., 0);
    while on < 1. {
        let next = go(on, 1. / 60., false, false);
        assert!(next.on > on && next.on - on < 0.05 && next.goal == 1.);
        assert!(next.there().iter().all(|t| (t - next.on).abs() < 1e-6), "{:?} at {}", next.there(), next.on);
        assert!((next.badge - (next.on * 4.).min(1.)).abs() < 1e-5);
        (on, steps) = (next.on, steps + 1);
    }
    assert!((27..=28).contains(&steps), "{steps} pictures at 60 a second");
    // (who is new is there as it is; for a level that has just been opened it begins with nothing)
    assert_eq!((go(0., -1., false, false).on, go(0., 2., false, false).on, go(0., 0., false, false).on), (1., 1., 0.));
    // none is on a level that closes; the badge of the one that is followed says where it is
    let left = go(1., 0.1, true, false);
    assert!(left.goal == 0. && left.on < 1. && left.on > 0.7);
    assert_eq!((go(0., 0.1, true, false).badge, go(0., 0.1, true, true).badge), (0., 1.));
}

/// While the land has only begun to open, only as much of it goes.
#[test]
fn as_far_as_the_level_is_open() {
    let s = Open::new("zurich");
    let way = s.way(0., -4.);
    let d = (0..way.long() as usize).map(|d| d as f64).find(|&d| s.level(-4., None).field().at(way.at(d)) > 5.);
    let part = one(way.at(d.unwrap()), way.up, false);
    let mut input: Vec<u8> = [1u32, 1, 1].iter().flat_map(|v| v.to_le_bytes()).collect();
    s.write(-4., HIGH, &mut input);
    let open = input.len() - 32;
    input[open..open + 8].copy_from_slice(&0.25f64.to_le_bytes());
    input.extend([0u32, 1].iter().flat_map(|v| v.to_le_bytes()));
    let numbers = [0., -1.].into_iter().chain(part[0].a).chain(part[0].b);
    input.extend(numbers.flat_map(|v| (v as f32).to_le_bytes()));
    input.extend(0u32.to_le_bytes());
    let out = vehicles(&input).unwrap();
    let out: Vec<_> = out.as_chunks::<4>().0.iter().map(|&b| f64::from(f32::from_le_bytes(b))).collect();
    let seen = Seen::new(&out);
    assert_eq!((seen.badge, seen.there()), (0.75, vec![0.75]));
}

/// What stands on the land between the eye and the pit is not in the way either.
#[test]
fn what_is_before_the_pit_goes() {
    let s = Open::new("zurich");
    let way = s.way(-4., -4.);
    let middle = way.at(way.long() / 2.);
    let ground = 3.;
    let l = s.level(-4., HIGH);
    // from a place beside the pit one looks over the land into it
    let edge = (0..400).map(|d| [middle[0], middle[1] - f64::from(d)]).find(|&p| l.field().at(p) < -5.).unwrap();
    let eye = Some([edge[0], edge[1] - 40., 60.]);
    let (tram, bush) = (one(edge, ground + 6., false), [edge[0] as f32, edge[1] as f32, ground as f32 + 6.]);
    let k = s.level(-4., eye).is_before([edge[0], edge[1], ground + 6.]);
    let seen = s.new_one(-4., eye, &tram);
    assert_eq!(seen.there(), [f64::from(!k)]);
    let ask = |eye: Option<V3>, places: &[[f32; 3]]| {
        let mut input: Vec<u8> =
            [u32::from(eye.is_some()), places.len() as u32].iter().flat_map(|v| v.to_le_bytes()).collect();
        s.write(-4., eye, &mut input);
        input.extend(places.iter().flatten().flat_map(|v| v.to_le_bytes()));
        super::places(&input).unwrap()
    };
    let within = [middle[0] as f32, middle[1] as f32, ground as f32];
    assert_eq!(ask(eye, &[bush, within, [5000., 5000., 0.]]), [u8::from(k), 1, 0]);
    assert_eq!(ask(None, &[bush, within]), [0, 1]);
    assert!(k, "the place is not before the pit: the test looks from elsewhere");
}

/// Trams stop over the tracks at Hardbrücke, buses under them at Wiesendangen: on the flat map their stop tells.
#[test]
fn a_tram_or_a_bus_is_on_the_level_of_its_stop() {
    for (key, level) in [("hardbruecke", 1.), ("wiesendangen", -1.), ("zurich", 0.)] {
        let s = Open::new(key);
        let stop = s.station.others.iter().find(|o| s.station.floor_of(o.1) == s.station.floor_of(level));
        let at = stop.unwrap_or_else(|| panic!("{key}: {:?}", s.station.others)).0;
        for f in &s.station.floors {
            let seen = s.new_one(f.0.id, None, &one(at, 0., false));
            let is_train = s.station.rail_on_plan(add(at, [1., 0.], 0.5), false).is_some();
            assert!(is_train || seen.on == f64::from(s.floor(level) == s.floor(f.0.id)), "{key}, {}", f.0.id);
        }
    }
}

/// What a cabin hangs on goes where its cabin stands on the level's plan.
#[test]
fn a_bar_is_no_coach() {
    let s = Open::new("zurich");
    let way = s.way(0., 0.);
    let mut parts = way.train(way.long() / 2., 2, false);
    parts[1].bar = true;
    assert_eq!(s.new_one(0., HIGH, &parts).there(), [1., 0.]);
}

#[test]
fn only_what_is_whole_is_answered() {
    let mut s = Open::new("baden");
    let way = s.way(0., 0.);
    let train = way.train(way.long() / 2., 2, false);
    let ask = |s: &Open| s.ask(0., HIGH, false, &[Asked { marked: false, on: 0., since: 0., parts: &train }]);
    assert!(ask(&s).is_some());
    let id = std::mem::replace(&mut s.id, u32::MAX);
    assert!(ask(&s).is_none(), "nobody knows this number");
    s.id = id;
    assert!(vehicles(&[]).is_none() && places(&[]).is_none() && open(&[4, 0, 0, 0, b'n']).is_none());
    // (none at all is an answer too)
    assert_eq!(s.ask(0., HIGH, false, &[]), Some(vec![]));
}
