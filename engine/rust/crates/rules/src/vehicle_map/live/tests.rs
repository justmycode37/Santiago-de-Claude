use super::super::answer::samples::{self, line, vehicle};
use super::*;

const BERN: [f64; 2] = [46.95, 7.44];
/// The engine's time when the tests begin, and the device's.
const T: u32 = 1_798_900_000;
const NOW: f64 = 5000.;

/// A map with an engine behind it.
struct Map {
    live: Live,
    view: View,
    /// What the engine knows: nothing: it cannot be asked.
    knows: Option<Vec<Vehicle>>,
    /// Every question it got, by when.
    asked: Vec<(f64, Bounds)>,
}
fn view(now: f64, zoom: f64) -> View {
    let d = 0.02 * (14. - zoom).exp2();
    let around = |d: f64| [BERN[0] - d, BERN[1] - d, BERN[0] + d, BERN[1] + d];
    View {
        now,
        bounds: around(d),
        wide: around(2. * d),
        middle: BERN,
        zoom,
        tilted: false,
        scale: 0.1,
        rests: true,
        calm: false,
        follows: None,
        is_whole: true,
    }
}
impl Map {
    fn new(knows: Vec<Vehicle>) -> Self {
        let mut map = Self { live: Live::default(), view: view(NOW, 14.5), knows: Some(knows), asked: vec![] };
        map.tell(json!({"on":true,"seen":"yes"}));
        map
    }
    fn tell(&mut self, said: Value) {
        assert!(self.live.hear(&said.to_string()), "{said}")
    }
    fn t(&self) -> u32 {
        T + (self.view.now - NOW) as u32
    }
    /// One frame, and the engine's answer to what it asks.
    fn frame(&mut self) {
        self.live.step(&self.view);
        self.live.lie(&self.view, &|_, _| 2);
        if let Some(address) = self.live.call().map(ToOwned::to_owned) {
            let asked = IN_ADDRESS.decode(address.strip_prefix(CALL).unwrap()).unwrap();
            self.asked.push((self.view.now, samples::asked(&asked)));
            let answer = self.knows.as_ref().map(|all| samples::answer(self.t(), all));
            self.live.called(&address, answer.as_deref())
        }
    }
    fn run(&mut self, seconds: f64) {
        for _ in 0..(seconds * 10.).round() as usize {
            self.frame();
            self.view.now += 0.1
        }
    }
    fn shown(&self) -> Vec<String> {
        let mut all: Vec<_> = self.live.rows().map(|r| r.id.split('|').next().unwrap().to_owned()).collect();
        all.sort();
        all
    }
}
/// It goes north from the middle for ten minutes.
fn bus(trip: &str) -> Vehicle {
    going(trip, line(3, "B", "12"))
}
fn going(trip: &str, line: Line) -> Vehicle {
    vehicle(trip, line, [BERN, [BERN[0] + 0.01, BERN[1]]], [T - 60, T + 540], 0.1)
}
fn id(trip: &str) -> String {
    format!("{trip}|20270102")
}

#[test]
fn they_are_asked_for_on_the_device_every_15_seconds_while_the_map_is_near_enough() {
    let mut m = Map::new(vec![bus("a")]);
    m.run(31.);
    let at: Vec<f64> = m.asked.iter().map(|a| (a.0 - NOW).round()).collect();
    assert_eq!((at, m.shown()), (vec![0., 15., 30.], vec!["a".into()]));
    assert!(m.asked[0].1[0] < m.view.bounds[0] && m.asked[0].1[3] > m.view.bounds[3], "with some of what is round it");
    m.view = view(m.view.now, 13.9);
    m.run(20.);
    assert_eq!((m.asked.len(), m.shown().len(), m.live.due()), (3, 0, None));
    // …nor where somebody does not want them.
    m.view = view(m.view.now, 15.);
    m.tell(json!({"on":false}));
    m.run(20.);
    assert_eq!(m.asked.len(), 3);
}

#[test]
fn a_question_that_got_lost_is_soon_asked_again_and_an_empty_answer_too() {
    let mut m = Map::new(vec![]);
    m.knows = None;
    m.run(7.);
    let at = |m: &Map| m.asked.iter().map(|a| ((a.0 - NOW) * 10.).round() / 10.).collect::<Vec<_>>();
    assert_eq!(at(&m), [0., 2.1, 4.7]);
    // (an engine that has just begun has nobody yet; at night there is nobody at all)
    let mut m = Map::new(vec![]);
    m.run(40.);
    let waits: Vec<f64> = at(&m).windows(2).map(|w| (w[1] - w[0]).round()).collect();
    assert!(waits.len() > 3 && waits[..3].iter().all(|w| *w < 4.) && waits[3] == 15., "{waits:?}");
}

#[test]
fn the_box_is_another_one_only_where_the_map_leaves_it() {
    let mut m = Map::new(vec![bus("a")]);
    m.run(1.);
    m.view.bounds = m.view.bounds.map(|v| v + 0.005);
    m.run(1.);
    assert_eq!(m.asked.len(), 1, "what was asked for is still enough");
    m.view.bounds = m.view.bounds.map(|v| v + 0.05);
    m.run(1.);
    assert_eq!((m.asked.len(), m.shown()), (2, vec!["a".into()]));
}

#[test]
fn an_answer_to_a_question_of_before_is_nothing_to_go_by() {
    let mut m = Map::new(vec![bus("a")]);
    m.live.step(&m.view);
    let old = m.live.call().unwrap().to_owned();
    m.tell(json!({"seen":"no"}));
    m.live.step(&m.view);
    assert_eq!(m.live.call(), None);
    m.live.called(&old, Some(&samples::answer(T, &[bus("a")])));
    m.live.step(&m.view);
    assert!(m.live.fleet.ids().next().is_none());
}

#[test]
fn a_device_that_saves_its_battery_draws_them_ten_times_a_second() {
    let mut m = Map::new(vec![bus("a")]);
    m.view.scale = 10.;
    m.run(3.);
    let wait = |m: &Map| m.live.due().unwrap() - m.live.at;
    let before = wait(&m);
    m.tell(json!({"spares":true}));
    m.frame();
    assert!(before < SPARING && wait(&m) >= SPARING - 1e-9, "{before} {}", wait(&m));
    m.tell(json!({"spares":false}));
    m.frame();
    assert!(wait(&m) < SPARING)
}

#[test]
fn nothing_begins_under_another_page_and_all_ends_when_the_map_is_not_seen() {
    let mut m = Map::new(vec![bus("a")]);
    m.tell(json!({"seen":"away"}));
    m.run(5.);
    assert!(m.asked.is_empty());
    m.tell(json!({"seen":"yes"}));
    m.run(1.);
    m.tell(json!({"seen":"away"}));
    m.run(20.);
    assert_eq!((m.asked.len(), m.shown()), (2, vec!["a".into()]), "what is under way goes on");
    m.tell(json!({"seen":"no"}));
    m.run(40.);
    assert_eq!((m.asked.len(), m.shown().len()), (2, 0));
    assert_eq!(m.live.due(), None, "no frame is asked for");
}

#[test]
fn one_that_an_answer_lacks_stays_for_two_of_them() {
    let mut m = Map::new(vec![bus("a"), bus("b")]);
    m.run(1.);
    m.knows = Some(vec![bus("a")]);
    m.run(30.);
    assert_eq!(m.shown(), ["a", "b"]);
    m.run(15.);
    assert_eq!(m.shown(), ["a"]);
}

#[test]
fn from_further_off_a_journey_has_its_own_vehicles_and_near_by_all_of_them() {
    let mut m = Map::new(vec![bus("a"), bus("b")]);
    m.view = view(NOW, 11.);
    m.tell(json!({"trips":{"ids":[id("a")],"ways":[[46.9, 7.4, 46.96, 7.45]]}}));
    m.run(1.);
    assert_eq!(m.shown(), ["a"]);
    assert!(m.asked[0].1[0] <= 46.9 && m.asked[0].1[2] < 47.05, "the box is the ride's, not the map's");
    m.view = view(m.view.now, 15.);
    // (so near they wait a moment for their roads)
    m.run(4.);
    assert_eq!(m.shown(), ["a", "b"]);
    // Back again the others go at once, and theirs goes on from where it is.
    let before = m.live.place(&id("a"));
    m.view = view(m.view.now, 11.);
    m.frame();
    assert_eq!(m.shown(), ["a"]);
    let moved = before.zip(m.live.place(&id("a"))).map(|(a, b)| (a[0] - b[0]).abs());
    assert!(moved.is_some_and(|d| d < 5e-5), "{moved:?}");
}

#[test]
fn the_trains_of_the_journey_have_the_times_that_were_told() {
    let train = |trip| {
        let mut v = going(trip, line(1, "IC", "1"));
        v = samples::forecast(v);
        v
    };
    let mut m = Map::new(vec![train("a"), train("b")]);
    m.tell(json!({"trips":{"ids":[id("a")]},"dear":true}));
    m.run(1.);
    let f = |t: &str| m.live.fleet.mark(&id(t)).unwrap().f;
    assert!(f("a") != f("b"), "another train most likely runs later than its forecast: {}", f("a"));
}

#[test]
fn a_line_is_shown_alone_at_any_zoom() {
    let mut m = Map::new(vec![bus("a"), going("b", line(2, "T", "6"))]);
    m.view = view(NOW, 11.);
    let key = line(2, "T", "6").key();
    m.tell(json!({"line":{"key":key,"box":[46.9, 7.4, 47., 7.5]},"dear":true}));
    assert!(m.live.tell("line").unwrap().contains(r#""answered":false"#));
    m.run(1.);
    assert_eq!((m.shown(), m.live.is_any_zoom()), (vec!["b".into()], true));
    let said: Value = serde_json::from_str(&m.live.tell("line").unwrap()).unwrap();
    assert_eq!((said["answered"].clone(), said["vehicles"].as_array().unwrap().len()), (json!(true), 1));
    m.tell(json!({"line":null}));
    m.run(1.);
    assert!(m.shown().is_empty());
}

#[test]
fn one_that_is_followed_is_there_whatever_the_setting() {
    let mut m = Map::new(vec![bus("a"), bus("b")]);
    m.tell(json!({"on":false}));
    m.view.follows = Some(id("b"));
    m.run(1.);
    assert_eq!((m.shown(), m.live.is_aside(), m.live.focus()), (vec!["b".into()], true, Some(&id("b"))));
}

#[test]
fn what_is_told_of_a_trip_is_on_the_map_until_nobody_tells_of_it() {
    let stops = [[46.94, 7.44], BERN, [46.96, 7.44], [46.97, 7.44]];
    let told =
        |state, seq| BASE64.encode(samples::trip("x", line(3, "B", "10"), &stops, T - 130, state, seq).encode_to_vec());
    let mut m = Map::new(vec![]);
    m.tell(json!({"on":false,"told":[told(3, 1)]}));
    m.run(1.);
    assert_eq!((m.shown(), m.asked.len()), (vec!["x".into()], 0));
    let at = m.live.place(&id("x")).unwrap();
    m.run(5.);
    assert!(m.live.place(&id("x")).unwrap()[0] > at[0], "it goes on by its times");
    m.tell(json!({"told":[]}));
    m.run(0.2);
    assert!(m.shown().is_empty());
    // (one that has not started is nowhere, but a camera knows where that will be)
    m.tell(json!({"told":[told(1, 0)]}));
    m.run(0.2);
    assert_eq!((m.shown().len(), m.live.place(&id("x"))), (0, Some(stops[0])));
}

#[test]
fn the_ride_under_way_is_there_though_no_answer_has_it() {
    let stops = [[46.94, 7.44], BERN, [46.96, 7.44], [46.97, 7.44]];
    let trip = samples::trip("x", line(3, "B", "10"), &stops, T - 130, 3, 1);
    let mut m = Map::new(vec![bus("a")]);
    m.tell(json!({"trips":{"ids":[id("x")]},"told":[BASE64.encode(trip.encode_to_vec())]}));
    m.run(70.);
    assert_eq!(m.shown(), ["a", "x"]);
}

#[test]
fn the_vehicle_they_are_in_is_where_the_phone_has_it() {
    let mut m = Map::new(vec![bus("a")]);
    m.run(1.);
    let hop = bus("a").hop(|_| None).unwrap();
    let own = |hop: Option<&Hop>, share| json!({"own":{"id":id("a"),"share":share,"speed":8.,"hop":hop,"dot":BERN}});
    assert!(!m.live.hear(&own(None, 0.5).to_string()), "its way was never told: it is to be said again");
    m.tell(own(Some(&hop), 0.5));
    m.run(1.);
    let at = m.live.place(&id("a")).unwrap()[0];
    assert!((at - (BERN[0] + 0.005)).abs() < 1e-5, "{at}");
    m.tell(own(None, 0.6));
    m.run(0.1);
    assert!((m.live.seat().unwrap()[0] - (BERN[0] + 0.006)).abs() < 1e-5);
    assert_eq!(m.live.carries(), Some(&id("a")));
    // No answer has it any more: it is there as long as they are in it.
    m.knows = Some(vec![bus("b")]);
    m.run(200.);
    assert_eq!(m.shown(), ["a", "b"]);
    m.tell(json!({"own":null}));
    m.run(40.);
    assert_eq!(m.shown(), ["b"]);
}

#[test]
fn a_wider_box_is_asked_for_while_they_go_in_a_vehicle() {
    let mut m = Map::new(vec![bus("a")]);
    m.run(1.);
    m.tell(json!({"goes":true}));
    m.run(1.);
    let wide = |b: Bounds| b[2] - b[0];
    assert!(m.asked.len() == 2 && wide(m.asked[1].1) > wide(m.asked[0].1));
}

#[test]
fn at_another_time_all_begins_anew() {
    let mut m = Map::new(vec![bus("a")]);
    m.run(1.);
    m.tell(json!({"anew":true}));
    assert!(m.live.fleet.ids().next().is_none());
    // (the clock may go back then)
    m.view.now += 1.;
    m.frame();
    m.live.step(&View { now: m.view.now + 0.1, ..view(0., 14.5) });
    assert_eq!((m.asked.len(), m.live.fleet.ids().count()), (2, 1));
}

#[test]
fn a_train_waits_for_its_tracks_but_not_for_long() {
    let mut m = Map::new(vec![going("a", line(1, "IC", "1")), bus("b")]);
    m.run(1.);
    assert_eq!(m.shown(), ["b"]);
    assert!(m.live.files().iter().any(|f| f.ends_with("rails.bin")));
    m.run(3.);
    assert_eq!(m.shown(), ["a", "b"], "as it was sent");
    // Where data is to be saved they are not loaded, and nobody waits.
    let mut m = Map::new(vec![going("a", line(1, "IC", "1"))]);
    m.tell(json!({"dear":true}));
    m.run(0.5);
    assert_eq!(m.shown(), ["a"]);
    assert!(!m.live.files().iter().any(|f| f.contains("rails")));
}

#[test]
fn a_train_runs_on_the_surveys_tracks_and_they_are_let_go_of_without_trains() {
    let data = |name: &str| {
        let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/");
        std::fs::read(format!("{dir}{name}")).unwrap()
    };
    // (from Bern to Münsingen, a few metres off all tracks)
    let ends = [[46.9489, 7.4391], [46.8730, 7.5600]];
    let path = [ends[0], [46.9530, 7.4600], [46.9300, 7.5000], ends[1]];
    let mut train = vehicle("a", line(1, "S", "1"), ends, [T - 200, T + 400], 0.3);
    samples::along(&mut train, &path);
    let ride = train.hop(|_| None).unwrap();
    let mut m = Map::new(vec![train]);
    m.tell(json!({"plan":{"id":id("a"),"hops":[ride]}}));
    m.run(0.5);
    assert!(m.shown().is_empty() && m.live.tell("plan").is_none());
    for f in m.live.files() {
        let file = f.strip_prefix("app:rails/").map(data);
        m.live.file(&f, file.as_deref())
    }
    let job = m.live.job().unwrap();
    assert!(m.live.job().is_none(), "one after another");
    let made = crate::vehicles::run(&job);
    m.live.made(made.as_deref());
    m.run(0.1);
    assert_eq!(m.shown(), ["a"]);
    let hop = m.live.near(BERN).unwrap();
    assert!(hop.contains(r#""survey":{"#), "{}", &hop[..200.min(hop.len())]);
    // So does the ride they follow, for the rules that find out which vehicle they are in.
    let plan = m.live.tell("plan").unwrap();
    assert!(plan.contains(r#""survey":{"#) && m.live.has_changed());
    m.tell(json!({"plan":null}));
    assert!(m.live.tell("plan").is_none());
    // The next answer tells of the same way: it stays where it is, and the worker says so in a word.
    m.run(15.);
    let made = crate::vehicles::run(&m.live.job().unwrap()).unwrap();
    assert!(made.len() < 100, "{}", made.len());
    m.live.made(Some(&made));
    m.tell(json!({"seen":"no"}));
    m.run(0.2);
    let left = crate::vehicles::run(&m.live.job().unwrap());
    m.live.made(left.as_deref());
    assert!(m.live.job().is_none());
}

#[test]
fn a_worker_that_began_anew_gets_the_survey_once_more() {
    let (mut lines, mut roads) = (Lines::default(), roads::State::default());
    let going = Going { id: "a".into(), mode: 1, hop: Hop::at(BERN.into()), t: None, point: None };
    lines.want(vec![going]);
    {
        for f in lines.files(0.) {
            lines.file(&f, Some(b"?"), 0.);
        }
        lines.job(0., &mut roads).unwrap();
    }
    // (it could not read it: nobody waits, and it is asked for again later)
    let lost = crate::vehicles::run(&open_nothing(&lines));
    assert_eq!(lines.made(lost.as_deref(), 0., &mut roads).len(), 1);
    assert!(!lines.may_come(1.) && lines.may_come(30.));
}
fn open_nothing(lines: &Lines) -> Vec<Option<Vec<u8>>> {
    super::super::lines::tests::job_without_survey(lines)
}

/// Each asks for its own tiles and has its own, though both look at one street and share a worker.
#[test]
fn two_maps_take_no_roads_from_each_other() {
    let told: Value = serde_json::from_str(include_str!("../../../tests/roads/laid.json")).unwrap();
    let file = BASE64.decode(told["file"].as_str().unwrap()).unwrap();
    let way = |k: usize| serde_json::from_value::<Vec<[f64; 2]>>(told["ways"][k]["way"].clone()).unwrap();
    let on = |trip: &str, k: usize| {
        let path = way(k);
        let mut v = vehicle(trip, line(3, "B", "12"), [path[0], path[path.len() - 1]], [T - 50, T + 50], 0.5);
        samples::along(&mut v, &path);
        v
    };
    let map = |k: usize| {
        let mut m = Map::new(vec![on("a", k)]);
        let at = way(k)[1];
        m.view = View { zoom: 17., middle: at, ..view(NOW, 17.) };
        m.view.bounds = [at[0] - 1e-4, at[1] - 1e-4, at[0] + 1e-4, at[1] + 1e-4];
        (m.view.wide, m.view.scale) = (m.view.bounds, 1.);
        m
    };
    let mut maps = [map(0), map(0)];
    // (frame by frame by turns: what one has in view is nothing the other one has to wait for)
    (0..5).for_each(|_| maps.iter_mut().for_each(|m| m.run(0.1)));
    let tiles = |m: &Map| m.live.tiles();
    let [one, other] = &mut maps;
    assert_eq!((tiles(one).len(), tiles(one)), (1, tiles(other)));
    for m in [&mut *one, other] {
        assert!(m.shown().is_empty(), "its road is on the way");
        let tile = tiles(m).remove(0);
        m.live.tile(tile, Some(&file));
    }
    let work = |m: &mut Map| {
        let mut found = 0;
        while let Some(job) = m.live.job() {
            let made = crate::vehicles::run(&job).unwrap();
            found += super::super::lines::tests::roads_found(&made);
            m.live.made(Some(&made))
        }
        found
    };
    assert_eq!((work(one), work(other)), (1, 1));
    maps.iter_mut().for_each(|m| m.run(0.1));
    assert!(maps.iter().all(|m| m.shown() == ["a"]));
    // One goes. The other one still has the street, for the next bus too.
    let [mut one, other] = maps;
    drop(other);
    one.knows = Some(vec![on("a", 0), on("b", 1)]);
    one.run(16.);
    assert!(tiles(&one).is_empty() && work(&mut one) > 0);
}

/// Five minutes of trams and buses at sixty frames a second, by answers that come a little late every 15 s and are of another mind about the delays
/// each time, on a map that is moved now and then: nobody leaps, goes back, or moves sideways off its way, and trams do not run into each other.
#[test]
fn they_drive_smoothly_by_answers_that_change_their_mind() {
    const FPS: f64 = 60.;
    let stops = [[46.944, 7.432], [46.947, 7.436], [46.949, 7.442], [46.952, 7.446], [46.953, 7.453], [46.957, 7.457]];
    let runs: Vec<(String, Line, u32)> = (0..14)
        .map(|k| {
            if k % 2 == 0 {
                (format!("tram{k}"), line(2, "T", "9"), k)
            } else {
                (format!("bus{k}"), line(3, "B", "12"), k)
            }
        })
        .map(|(id, line, k)| (id, line, T - 420 + 55 * k - 85 * u32::from(k % 4 == 2)))
        .collect();
    // (every other tram is close behind the one before it; an answer knows each delay to some seconds)
    let knows = |t: u32, answer: u32| -> Vec<Vehicle> {
        let one = |(k, (id, line, dep)): (usize, &(String, Line, u32))| {
            let dep = dep + (answer * 7 + k as u32 * 5) % 13;
            let (seq, into) = (t.checked_sub(dep)? / 120, t.checked_sub(dep)? % 120);
            let state = if into < 100 { 3 } else { 2 };
            let seq = if state == 2 { seq + 1 } else { seq };
            let trip = samples::trip(id, line.clone(), &stops, dep, state, seq);
            let v = (seq as usize + 1 < stops.len()).then(|| trip.vehicle())??;
            Some(samples::gone(v, if state == 3 { into as f32 / 100. } else { 0. }))
        };
        runs.iter().enumerate().filter_map(one).collect()
    };
    let mut m = Map::new(vec![]);
    m.tell(json!({"dear":true}));
    m.view = View { scale: 1., rests: false, ..view(NOW, 17.) };
    let metre = [111_195., 111_195. * BERN[0].to_radians().cos()];
    let xy = |p: [f64; 2]| [(p[1] - BERN[1]) * metre[1], (p[0] - BERN[0]) * metre[0]];
    struct Was {
        at: [f64; 2],
        back: f64,
        side: f64,
    }
    let (mut tracks, mut comes): (HashMap<String, Was>, Option<(f64, String, Vec<u8>)>) = Default::default();
    let (mut answers, mut drove, mut met) = (0, 0., 0.);
    for k in 0..(300. * FPS) as u32 {
        let s = f64::from(k) / FPS;
        // (there and back again)
        let pan = [0., 0.004, 0., -0.004][(s / 75.) as usize % 4];
        m.view.now = NOW + s;
        m.view.middle = [BERN[0] + pan, BERN[1] + pan];
        let round = |d: f64| [m.view.middle[0] - d, m.view.middle[1] - d, m.view.middle[0] + d, m.view.middle[1] + d];
        (m.view.bounds, m.view.wide) = (round(0.008), round(0.012));
        m.live.step(&m.view);
        m.live.lie(&m.view, &|_, _| 2);
        if let Some((_, address, answer)) = comes.take_if(|c| s >= c.0) {
            m.live.called(&address, Some(&answer))
        } else if let Some(address) = m.live.call().filter(|_| comes.is_none()).map(ToOwned::to_owned) {
            let t = T + s as u32;
            answers += 1;
            comes = Some((s + 0.1 + 0.3 * f64::from(answers % 3), address, samples::answer(t, &knows(t, answers))))
        }
        let mut now: HashMap<String, Was> = HashMap::new();
        let mut trams: Vec<(Vec<f64>, String)> = vec![];
        for row in m.live.rows() {
            let [rear, front] = row.cars[row.cars.len() / 2].map(xy);
            let long = (front[0] - rear[0]).hypot(front[1] - rear[1]);
            let ahead = [(front[0] - rear[0]) / long, (front[1] - rear[1]) / long];
            let at = [(front[0] + rear[0]) / 2., (front[1] + rear[1]) / 2.];
            if row.mode == 2 {
                trams.push((vec![at[0], at[1]], row.id.into()))
            }
            let mut is = Was { at, back: 0., side: 0. };
            if let Some(was) = tracks.get(row.id) {
                let by = [at[0] - was.at[0], at[1] - was.at[1]];
                let along = by[0] * ahead[0] + by[1] * ahead[1];
                let side = (by[1] * ahead[0] - by[0] * ahead[1]).abs();
                let why = format!("{} at {s:.2} s: {along:.3} m ahead, {side:.3} m aside", row.id);
                assert!(along.hypot(side) < 3., "a leap. {why}");
                is.back = if along < -0.01 { was.back - along } else { 0. };
                is.side = if side > along.abs().mul_add(0.35, 0.).max(0.03) { was.side + side } else { 0. };
                assert!(is.back < 0.3, "it goes back. {why}");
                assert!(is.side < 0.3, "it leaves its way. {why}");
                drove += along
            }
            now.insert(row.id.into(), is);
        }
        for (i, a) in trams.iter().enumerate() {
            for b in &trams[i + 1..] {
                let apart = (a.0[0] - b.0[0]).hypot(a.0[1] - b.0[1]);
                assert!(apart > 30., "{} and {} are {apart:.1} m apart at {s:.2} s", a.1, b.1);
                met += f64::from(u8::from(apart < 80.))
            }
        }
        tracks = now
    }
    assert!(answers >= 19 && drove > 8000., "{answers} answers, {drove} m");
    assert!(met > 0., "no two trams came near each other")
}
