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
