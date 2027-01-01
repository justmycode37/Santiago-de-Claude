//! Whole rides played through the door, a fix a second: when "Get off now" comes, and what is said of a ride that goes without them.
use super::tests::App;
use super::*;

/// A place so many metres east and north.
fn m(e: f64, n: f64) -> [f64; 2] {
    [n / 111_195., e / 111_195.]
}
/// A ride to the east by stops at these metres and seconds, and a walk after it by these places.
struct Trip {
    app: App,
    s: i64,
    /// When "Get off now" is booked for, and when it was said at once (s).
    booked: Option<f64>,
    said: Vec<i64>,
    orders: usize,
}
fn trip(mode: &str, stops: &[(f64, i64)], walk: &[[f64; 2]]) -> Trip {
    let line = |mode: &str, points: Vec<[f64; 2]>| {
        let mut km = vec![0.];
        for p in points.windows(2) {
            km.push(km[km.len() - 1] + (p[1][0] - p[0][0]).hypot(p[1][1] - p[0][1]) * 111.195);
        }
        json!({"mode":mode,"points":points,"km":km,"stops":if mode == "foot" { vec![] } else { km.clone() }})
    };
    let (first, last) = (stops[0], stops[stops.len() - 1]);
    let mut steps = vec![
        json!({"t0":first.1 * 1000,"t1":last.1 * 1000,"key":"0|a","from":m(first.0, 0.),"to":m(last.0, 0.),"line":"3",
        "legs":[{"key":"r|d","to":stops.len(),"stops":stops.iter().enumerate().map(|(i, _)| json!({"seq":i + 1,"call":i})).collect::<Vec<_>>()}],
        "calls":stops.iter().map(|s| json!({"at":s.1 * 1000,"dep":s.1 * 1000,"station":format!("s{}", s.1)})).collect::<Vec<_>>()}),
    ];
    let mut lines = vec![line(mode, stops.iter().map(|s| m(s.0, 0.)).collect())];
    if let Some(end) = walk.last() {
        steps.push(json!({"t0":last.1 * 1000,"t1":(last.1 + 700) * 1000,"routed":true,"finalWalk":true,"to":end}));
        lines.push(line("foot", walk.to_vec()));
    }
    let mut app = App::on(json!(steps), json!(lines));
    app.q["rings"] = json!(true);
    app.q["end"] = json!(last.1 * 1000);
    Trip { app, s: 0, booked: None, said: vec![], orders: 0 }
}
/// The tram at minute 10, by a stop between, there at 20.
fn tram() -> Trip {
    trip("local", &[(0., 600), (2000., 900), (4000., 1200)], &[])
}
fn train() -> Trip {
    trip("train", &[(0., 600), (12000., 1200)], &[])
}
impl Trip {
    fn heard(&mut self, out: &Value) -> Value {
        for a in out["alarms"].as_array().unwrap() {
            self.orders += 1;
            self.booked = a["at"].as_f64().map(|t| t / 1000.);
            if a["kind"] == "now" {
                self.said.push(self.s);
            }
        }
        out["show"].clone()
    }
    fn look(&mut self, s: i64) -> Value {
        self.s = s;
        let out = self.app.tick(s * 1000);
        self.heard(&out)
    }
    fn fix(&mut self, s: i64, e: f64, n: f64, speed: f64) -> Value {
        self.s = s;
        let fix = json!({"ll":m(e, n),"t":s * 1000,"acc":10,"speed":speed,"course":90});
        let out = self.app.with(s * 1000, json!({ "fixes": [fix] }));
        self.heard(&out)
    }
    /// Along the line to a metre of it from the next second on.
    fn ride(&mut self, from: f64, to: f64, speed: f64) -> Value {
        let (mut at, mut show) = (from, Value::Null);
        while at < to {
            at = (at + speed).min(to);
            show = self.fix(self.s + 1, at, 0., speed);
        }
        show
    }
    fn stand(&mut self, at: f64, seconds: i64) -> Value {
        (0..seconds).fold(Value::Null, |_, _| self.fix(self.s + 1, at, 0., 0.))
    }
    /// They wait at the first stop for five minutes, and it is measured leaving at 11:40.
    fn missed(mut self) -> Self {
        for k in 0..=30 {
            self.fix(400 + 10 * k, 0., 0., 0.);
        }
        self.app.q["steps"][0]["measured"] = json!(true);
        let show = self.fix(705, 0., 0., 0.);
        assert_eq!((&show["gone"], &show["track"]["missed"]), (&json!(0), &json!(0)), "{show}");
        self
    }
    /// It has come, booked for a moment that is over or said at once.
    fn came(&self) -> bool {
        !self.said.is_empty() || self.booked.is_some_and(|t| t <= self.s as f64)
    }
}

/// A train at 20 m/s, held for minutes five kilometres before their stop: the system may end the app there, so it is booked for when it can be there.
#[test]
fn a_halt_far_before_the_stop_does_not_put_it_off() {
    let mut t = train();
    t.look(0);
    t.s = 950;
    t.ride(6800., 7000., 20.);
    let before = t.orders;
    for _ in 0..240 {
        t.stand(7000., 1);
        let ahead = t.booked.unwrap() - t.s as f64;
        assert!((180.0..290.0).contains(&ahead), "{ahead} s ahead at {}", t.s);
    }
    assert!(t.orders - before < 30, "not every few seconds");
    t.ride(7000., 11990., 20.);
    assert!(t.said.len() < 2 && t.came(), "{:?} {:?}", t.said, t.booked);
    let orders = t.orders;
    t.ride(11990., 12000., 2.);
    assert_eq!(t.orders, orders, "not again");
}

#[test]
fn it_is_not_said_at_the_lights_before_the_stop() {
    let mut t = tram();
    t.s = 1100;
    t.ride(3000., 3700., 10.);
    t.stand(3700., 120);
    assert!(!t.came(), "{:?} {:?}", t.said, t.booked);
    t.ride(3700., 3990., 8.);
    assert!(t.said.len() < 2 && t.came());
}

/// Off one stop early, and home on foot from there.
#[test]
fn who_got_off_early_is_not_told() {
    let mut t =
        trip("local", &[(0., 600), (3400., 1100), (4000., 1200)], &[m(4000., 0.), m(4000., 400.), m(3400., 400.)]);
    t.s = 1050;
    t.ride(2900., 3400., 10.);
    let mut show = Value::Null;
    for k in 1..=40 {
        show = t.fix(t.s + 2, 3400., 10. * k as f64, 1.4);
    }
    assert_eq!(show["track"]["arrived"], true, "{show}");
    assert!(t.said.is_empty() && t.booked.is_none(), "{:?} {:?}", t.said, t.booked);
}

/// The tram has left without them. Without a fix, by its timetable and after the app was ended it still has.
#[test]
fn a_missed_one_stays_away() {
    let mut t = tram().missed();
    assert_eq!(t.booked, None);
    let orders = t.orders;
    for s in (710..1300).step_by(10) {
        assert_eq!(t.look(s)["gone"], 0, "{s}");
    }
    let mut again = tram();
    again.app.q["kept"] = t.app.kept.clone();
    again.app.q["steps"][0]["measured"] = json!(true);
    assert_eq!(again.look(1000)["gone"], 0);
    assert_eq!((t.orders, again.booked), (orders, None));
}

/// Its news is over, and it is gone for as long as they stand there. Not with them in it, nor put off after that.
#[test]
fn a_sure_miss_outlives_its_news() {
    let silent = || {
        let mut t = tram().missed();
        t.app.q["steps"][0]["measured"] = json!(false);
        t
    };
    let mut t = silent();
    for s in (710..1060).step_by(5) {
        assert_eq!(t.fix(s, 0., 0., 0.)["gone"], 0, "{s}");
    }
    assert!(silent().ride(0., 1000., 10.)["gone"].is_null());
    let mut t = silent();
    for s in (710..830).step_by(5) {
        t.fix(s, 0., 0., 0.);
    }
    let ride = &mut t.app.q["steps"][0];
    (ride["t0"], ride["t1"]) = (json!(960_000), json!(1_560_000));
    for (call, s) in [960, 1260, 1560].iter().enumerate() {
        (ride["calls"][call]["at"], ride["calls"][call]["dep"]) = (json!(s * 1000), json!(s * 1000));
    }
    assert!(t.fix(835, 0., 0., 0.)["gone"].is_null());
    assert!(t.booked.is_some());
}

/// By a wrong forecast the tram is well on its way, and they stand at the stop.
#[test]
fn a_forecast_alone_takes_nothing_back() {
    let mut t = tram();
    (t.app.q["steps"][0]["live"], t.app.q["steps"][0]["forecast"]) = (json!(true), json!(true));
    for k in 0..=30 {
        t.fix(400 + 10 * k, 0., 0., 0.);
    }
    let booked = t.booked;
    assert!(booked.is_some());
    for k in 0..=5 {
        t.app.q["steps"][0]["vehicleKm"] = json!(0.8 + 0.05 * k as f64);
        assert!(t.fix(720 + 5 * k, 0., 0., 0.)["gone"].is_null());
    }
    assert!(t.booked.is_some() && t.said.is_empty(), "{:?} {:?}", t.said, t.booked);
}

/// In the tram as the news comes that it leaves out the stop where they got on.
#[test]
fn the_boarding_stop_is_left_out_behind_them() {
    let mut t = tram();
    t.s = 640;
    assert_eq!(t.ride(100., 1500., 10.)["riding"], json!([0]));
    t.app.q["steps"][0]["skipFrom"] = json!(true);
    t.app.q["steps"][0]["calls"][0]["skipped"] = json!(true);
    t.look(t.s + 1);
    assert!(t.booked.is_some());
}

/// In the last coach, 90 m behind the stop's point. Two fixes at a stand are none that lasted: between them it may have gone on.
#[test]
fn a_train_that_stands_is_there_by_fixes_in_a_row() {
    let mut t = train();
    t.s = 950;
    t.ride(7000., 11600., 20.);
    t.ride(11600., 11910., 6.);
    t.said.clear();
    t.stand(11910., 9.max(1215 - t.s));
    assert!(t.came());
    for gap in [100, 20] {
        let mut t = train();
        t.s = 950;
        t.ride(7000., 9000., 20.);
        t.fix(1201, if gap == 100 { 9900. } else { 11910. }, 0., 0.);
        t.fix(1201 + gap, 11910., 0., 0.);
        assert!(t.said.is_empty(), "{gap}");
        t.stand(11910., 9);
        assert!(t.came(), "{gap}");
    }
}

/// It creeps the last stretch behind another one: the trip ends where it stands, and stays so without a fix.
#[test]
fn arrived_is_not_said_while_it_rolls() {
    let mut t = tram();
    t.look(0);
    t.s = 1140;
    t.ride(3500., 3920., 9.);
    let mut at = 3920.;
    while at < 3990. {
        at += 3.5;
        assert_eq!(t.fix(t.s + 1, at, 0., 3.5)["track"]["arrived"], false, "{at} m");
    }
    assert!(t.came() && t.said.len() < 2, "before it stands: {:?} {:?}", t.said, t.booked);
    assert_eq!(t.stand(3992., 4)["track"]["arrived"], true);
    assert_eq!(t.look(t.s + 200)["settled"], true);
}

// MARK: With the real tracker of the vehicle they sit in (`own`)

/// A tram by stops 900 m apart, at seconds 600, 700 and 820. They get off at the third one.
struct Tracked {
    t: Trip,
    id: u32,
    at: f64,
    steps: i64,
    /// The app does not run, only the tracker is told.
    asleep: bool,
}
impl Drop for Tracked {
    fn drop(&mut self) {
        self.ask("forget", json!({}));
    }
}
impl Tracked {
    fn new(walk: &[[f64; 2]]) -> Self {
        let t = trip("local", &[(0., 600), (900., 700), (1800., 820)], walk);
        let id = 77_000 + t.app.q["id"].as_u64().unwrap() as u32;
        let mut it = Self { id, t, at: 0., steps: 0, asleep: false };
        (it.t.app.q["own"], it.t.s) = (json!(id), 500);
        let hops = [1, 2, 3].map(Self::hop);
        let plan = json!({"id":"r|d","hops":hops,"length":40,"isSure":true,"from":1,"to":3});
        it.ask("plan", json!({ "plan": plan }));
        it
    }
    fn hop(k: i64) -> Value {
        let (a, b) = (m(900. * (k - 1) as f64, 0.), m(900. * k as f64, 0.));
        let path = crate::geo::encode(&[a, b].map(|p| Place { lat: p[0], lon: p[1] }));
        json!({"from":a,"to":b,"dep":480 + 120 * k,"arr":580 + 120 * k,"seq":k + 1,"mode":"tram","way":{"path":path}})
    }
    /// The journey has the times of a tram that comes three minutes later: nothing is said by them.
    fn late(mut self) -> Self {
        let ride = &mut self.t.app.q["steps"][0];
        (ride["t1"], ride["calls"][2]["at"]) = (json!(1_000_000), json!(1_000_000));
        self
    }
    fn ask(&self, op: &str, mut q: Value) -> Value {
        (q["tracker"], q["op"]) = (json!(self.id), json!(op));
        (q["engine"], q["device"]) = (json!(self.t.s), json!(self.t.s));
        own::answer(&json!({ "track": q }).to_string()).unwrap()
    }
    fn aboard(&self) -> own::Aboard {
        own::aboard(self.id, self.t.s as f64, self.t.s as f64).unwrap()
    }
    /// A second later they are at this metre of the line. `seen`: a fix says so to the journey too, and not only to the tracker.
    fn go(&mut self, to: f64, seen: bool) -> Value {
        let (s, speed) = (self.t.s + 1, to - self.at);
        (self.at, self.t.s) = (to, s);
        let fix = json!({"at":m(to, 1.),"accuracy":6,"t":s,"speed":speed,"course":90});
        self.ask("fix", json!({"dot":m(to, 1.),"fix":fix}));
        match seen {
            true => self.t.fix(s, to, 1., speed),
            false if self.asleep => Value::Null,
            false => self.t.look(s),
        }
    }
    /// With the tram up to this second.
    fn to(&mut self, s: i64, seen: bool) -> Value {
        let mut show = Value::Null;
        while self.t.s < s {
            let gone = |from: i64| (from..=self.t.s + 1).map(|t| ((t - from) as f64).min(10.)).sum::<f64>().min(900.);
            show = self.go(gone(600) + if self.t.s >= 719 { gone(720) } else { 0. }, seen);
        }
        show
    }
    /// At their stop, and by their steps they walk away from it, out of sight.
    fn walk_off(&mut self) -> Value {
        let mut show = Value::Null;
        while self.aboard().got_off.is_none() {
            (self.t.s, self.steps) = (self.t.s + 1, self.steps + 2);
            assert!(self.t.s < 900, "the tracker lets them go");
            self.ask("step", json!({"steps":self.steps,"t":self.t.s}));
            if !self.asleep {
                show = self.t.look(self.t.s);
            }
        }
        show
    }
    /// A rough fix, as below ground.
    fn rough(&mut self, e: f64, n: f64) -> Value {
        self.t.s += 5;
        let fix = json!({"ll":m(e, n),"t":self.t.s * 1000,"acc":60});
        self.t.app.with(self.t.s * 1000, json!({ "fixes": [fix] }))["show"].clone()
    }
}

/// Underground no fix says so: the vehicle stands at their stop by its own place. Not at the one before.
#[test]
fn it_comes_where_the_vehicle_stands() {
    let mut r = Tracked::new(&[]).late();
    r.to(690, true);
    r.to(719, false);
    assert_eq!(r.aboard().stands, Some(2));
    assert!(!r.t.came(), "{:?} {:?}", r.t.said, r.t.booked);
    r.to(840, false);
    assert!(r.t.said.len() == 1 && (805..825).contains(&r.t.said[0]), "{:?}", r.t.said);
}

/// Off it while the app was asleep, before anybody has said so: it is said all the same.
#[test]
fn who_is_off_unheard_is_told() {
    let mut r = Tracked::new(&[]).late();
    r.to(770, true);
    r.asleep = true;
    r.to(825, false);
    r.walk_off();
    assert!(!r.t.came(), "{:?} {:?}", r.t.said, r.t.booked);
    let show = r.t.look(r.t.s + 1);
    assert_eq!((r.t.said.len(), &show["arrived"]), (1, &json!(true)), "{show}");
}

/// No fix for minutes, and the steps say that they are off the last ride: they have arrived, for good.
#[test]
fn off_the_last_ride_below_ground_is_arrived() {
    let mut r = Tracked::new(&[]);
    r.to(740, true);
    assert_eq!(r.to(825, false)["arrived"], false);
    let show = r.walk_off();
    assert_eq!((&show["arrived"], &show["settled"]), (&json!(true), &json!(true)), "{show}");
    assert!(r.t.came());
    assert_eq!(r.t.look(r.t.s + 200)["settled"], true);
}

/// With a walk after it they are at its beginning, until a fix says more.
#[test]
fn off_below_ground_is_at_the_walk() {
    let mut r = Tracked::new(&[m(1800., 0.), m(1800., 300.)]).late();
    r.to(740, true);
    assert_eq!(r.to(825, false)["i"], 0);
    let show = r.walk_off();
    let (at, mark) = (r.t.s as f64 * 1000., &show["marks"][0]);
    assert_eq!((&show["passed"], &show["i"]), (&json!(0), &json!(1)), "{show}");
    assert!((mark["got"].as_f64().unwrap() - at).abs() < 20_000. && mark["place"].is_array(), "{mark}");
    for _ in 0..3 {
        assert_eq!(r.t.look(r.t.s + 40)["i"], 1);
    }
    let on = r.t.fix(r.t.s + 5, 1800., 100., 1.3);
    assert!(on["track"]["i"] == 1 && on["track"]["kmIn"].as_f64().unwrap() > 0.05, "{on}");
}

/// Once they have got off, no rough fix has them in it again.
#[test]
fn off_the_ride_stays_off() {
    let mut r = Tracked::new(&[m(1800., 0.), m(1800., 300.)]).late();
    r.to(740, true);
    r.to(815, false);
    assert_eq!(r.rough(1770., 0.)["track"]["i"], 0);
    r.walk_off();
    for (e, n) in [(1760., 10.), (1700., 0.)] {
        assert_eq!(r.rough(e, n)["track"]["i"], 1, "{e}");
    }
    assert_eq!(r.t.fix(r.t.s + 60, 1800., 80., 1.3)["track"]["i"], 1);
}

/// The ride they got off is theirs again as soon as they go on with it, and nothing of it is left in another journey.
#[test]
fn off_it_the_ride_is_over_until_they_are_in_it_again() {
    let mut r = Tracked::new(&[m(1800., 0.), m(1800., 300.)]).late();
    r.to(740, true);
    r.to(825, false);
    r.walk_off();
    let gone = r.t.look(r.t.s + 1);
    assert_eq!((&gone["passed"], gone["marks"][0]["got"].is_number()), (&json!(0), true));
    let mut other = r.t.app.q["steps"].clone();
    other[0]["legs"][0]["key"] = json!("s|d");
    let mine = std::mem::replace(&mut r.t.app.q["steps"], other);
    r.t.app.q["journey"] = json!(2);
    let new = r.t.look(r.t.s + 1);
    assert_eq!((&new["passed"], &new["marks"][0]["got"]), (&Value::Null, &Value::Null));
    (r.t.app.q["steps"], r.t.app.q["journey"]) = (mine, json!(3));
    assert_eq!(r.t.look(r.t.s + 1)["passed"], 0);
    // (it stands there for a quarter of an hour: so long the tracker itself does not have them in it again)
    r.t.s += 900;
    let mut hops = [1, 2, 3].map(Tracked::hop);
    (hops[1]["arr"], hops[2]["dep"], hops[2]["arr"]) = (json!(r.t.s), json!(r.t.s + 10), json!(r.t.s + 105));
    r.ask("plan", json!({"plan":{"id":"r|d","hops":hops,"length":40,"isSure":true,"from":1,"to":3}}));
    let (mut show, mut at) = (Value::Null, 1800.);
    for k in 0..90 {
        at += f64::from(k - 10).clamp(0., 10.);
        show = r.go(at, true);
    }
    assert!(show["passed"].is_null(), "{show}");
}

/// Held before the stop, rough fixes had them on the walk after it. It rolls on, and they are in it again, not on foot.
#[test]
fn a_train_that_goes_on_has_them_again() {
    let back = [m(1800., 0.), m(1700., 0.), m(1700., 200.)];
    let mut r = Tracked::new(&back).late();
    r.to(805, true);
    let own = r.t.app.q["own"].take();
    let mut show = Value::Null;
    for k in 0..40 {
        r.t.s += 1;
        show = r.t.fix(r.t.s, 1700., 2. + 1.3 * k as f64, 1.3);
    }
    assert_eq!(show["track"]["i"], 1, "{show}");
    r.t.app.q["own"] = own;
    for at in [1710., 1720., 1730.] {
        r.go(at, false);
    }
    assert_eq!(r.go(1740., true)["track"]["i"], 0);
}
