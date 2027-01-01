//! One session from the first file to the last fix, as an app has it.
use super::*;
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU32, Ordering};

const VALLEY: Ll = Ll([8., 46.]);
const TOP: Ll = Ll([8., 46.0178]);
const HUT: Ll = Ll([8.012, 46.009]);
const AWAY: Ll = Ll([7.44, 46.95]);
const INDEX: &str = "https://liftradar.eu/json/index.json";

/// A lift north from the valley to the top; a red run down past a hut to the east, a black one straight down.
fn files() -> BTreeMap<String, String> {
    let area = json!({"n":"Test / Elsewhere","b":[7.99,46,8.02,46.02],"places":[{"n":"Hut","k":"restaurant","c":[8.012,46.009]}],
        "lifts":[{"n":"Furi","k":"gondola","c":[[8,46],[8,46.009],[8,46.0178]]}],
        "pistes":[{"n":"Red","d":"intermediate","c":[[8.0003,46.018],[8.012,46.018],[8.012,46.0135],[8.012,46.009],[8.012,46.0045],[8.0003,46.0001]]},
                  {"n":"Black","d":"advanced","c":[[7.9997,46.018],[7.999,46.018],[7.999,46.009],[7.9997,46.0001]]}]});
    let all = [
        ("ski/areas.json", json!([{"id":"test","n":"Test / Elsewhere","b":[7.99,46,8.02,46.02]}])),
        ("ski/maps.json", json!({"test":{"url":"https://example.org/map.html"}})),
        ("ski/test.json", area),
        (INDEX, json!({"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}},{"id":"far","country":"ch","location":{"lat":47,"lon":9}}]})),
        ("https://liftradar.eu/json/ch/r1.json", json!({"details":"details/r1.json"})),
        ("https://liftradar.eu/details/r1.json", json!({"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi (Gondelbahn)","type":"gondola","status":"closed"}]})),
    ];
    all.into_iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
}

/// An app that does what it is told.
struct App {
    id: u32,
    q: Value,
    files: BTreeMap<String, String>,
    /// What is there, but does not come now.
    gone: Vec<&'static str>,
    asked: Vec<String>,
    stored: Option<String>,
    damaged: bool,
    way: Value,
    stats: Value,
    levels: Vec<String>,
    last: Value,
}
impl Drop for App {
    fn drop(&mut self) {
        ask(json!({"stop":{"id":self.id}}));
    }
}
impl App {
    fn new() -> Self {
        static LAST: AtomicU32 = AtomicU32::new(70_000);
        let id = LAST.fetch_add(1, Ordering::Relaxed);
        Self {
            id,
            q: json!({"id":id,"sport":"ski","now":NOON,"offset":0}),
            files: files(),
            gone: vec![],
            asked: vec![],
            stored: None,
            damaged: false,
            way: Value::Null,
            stats: Value::Null,
            levels: vec![],
            last: Value::Null,
        }
    }
    fn at(here: Option<Ll>) -> Self {
        let mut a = Self::new();
        a.q["you"] = json!(here);
        a
    }
    fn tracking(here: Option<Ll>) -> Self {
        let mut a = Self::at(here);
        a.q["track"] = json!(true);
        a
    }
    /// Switched on in the hut, its area read.
    fn in_the_hut() -> Self {
        let mut a = Self::tracking(Some(HUT));
        a.go();
        a.q["you"] = Value::Null;
        a
    }
    fn once(&mut self, did: Value) -> Vec<Value> {
        self.q["did"] = did;
        let reply = ask(json!({"step":self.q}));
        let r = reply["is"].clone();
        assert!(r.is_object(), "{reply}");
        self.q["kept"] = Value::Null; // (told once)
        if let Some(text) = r["keep"].as_str() {
            self.damaged |= r["damaged"] == true;
            self.stored = Some(text.into());
        }
        for (mine, new) in [(&mut self.way, &r["way"]), (&mut self.stats, &r["stats"])] {
            if !new.is_null() {
                *mine = new.clone();
            }
        }
        let level = r["show"]["level"].as_str().unwrap().to_string();
        if self.levels.last() != Some(&level) {
            self.levels.push(level);
        }
        self.last = r.clone();
        r["ask"].as_array().unwrap().clone()
    }
    /// A step, and the files that it asks for.
    fn step(&mut self, did: Value) -> &Value {
        let mut asks = self.once(did);
        let mut welcome = self.last["show"]["welcome"].clone();
        while let Some(a) = asks.pop() {
            let file = a["file"].as_str().unwrap().to_string();
            self.asked.push(file.clone());
            let text = self.files.get(&file).filter(|_| !self.gone.contains(&file.as_str()));
            asks.extend(self.once(json!({"file":{"id":a["id"],"text":text}})));
            if welcome.is_null() {
                welcome = self.last["show"]["welcome"].clone();
            }
        }
        self.last["show"]["welcome"] = welcome;
        &self.last
    }
    fn go(&mut self) -> &Value {
        self.step(json!({}))
    }
    fn tap(&mut self, what: &str) -> &Value {
        self.step(json!({"tap":what}))
    }
    /// The clocks go on to so many seconds after noon, and there is a fix.
    fn fix(&mut self, f: &Fix) -> &Value {
        self.q["now"] = json!(f.t);
        self.step(json!({"fix":{"t":f.t,"ll":f.ll,"acc":f.acc,"speed":f.speed,"height":f.height}}))
    }
    fn is(&mut self, at: Ll, seconds: f64) -> String {
        self.fix(&fix(at, seconds));
        self.level()
    }
    fn later(&mut self, seconds: f64) {
        self.q["now"] = json!(NOON + seconds * 1000.);
    }
    fn level(&self) -> String {
        self.last["show"]["level"].as_str().unwrap().into()
    }
    fn goes(&mut self, to: Ll, area: Option<&str>) {
        let n = self.q["way"]["n"].as_u64().unwrap_or(0) + 1;
        self.q["way"] = json!({"n":n,"to":to,"area":area});
        self.go();
    }
    /// "Furi Red": the lifts and runs of the way that is shown.
    fn route(&self) -> String {
        let legs = &self.way["routes"][self.way["chosen"].as_u64().unwrap() as usize]["legs"];
        let named = |l: &&Value| l["kind"] != "walk";
        legs.as_array().map(|l| l.iter().filter(named).map(|l| l["name"].as_str().unwrap()).collect::<Vec<_>>().join(" ")).unwrap_or_default()
    }
    fn ask(&self, what: &str, mut q: Value) -> Value {
        q["id"] = json!(self.id);
        ask(json!({what:q}))["is"].clone()
    }
    fn lifts(&self) -> Value {
        self.ask("lifts", json!({"area":"test","now":self.q["now"]}))
    }
}
fn down() -> Vec<Fix> {
    fixes(p(8.012, 46.0171), p(8.012, 46.0063), 10., 0., 0.)
}

// MARK: A whole recording

#[test]
fn a_day_from_the_switch_to_the_text_that_is_kept() {
    let mut a = App::tracking(None);
    let run = down();
    a.fix(&run[0]);
    assert_eq!(a.last["show"]["welcome"], "Test");
    assert_eq!(a.last["show"]["piste"], "https://example.org/map.html");
    assert_eq!(a.level(), "measure");
    for f in &run {
        a.fix(f);
        assert!(a.last["show"]["welcome"].is_null(), "once");
    }
    let row = &a.stats["stats"]["rows"][0];
    assert_eq!((row["kind"].as_str(), a.stats["stats"]["day"].as_str()), (Some("intermediate"), Some("2026-12-08")));
    assert!((row["all"]["m"].as_f64().unwrap() - 1200.).abs() < 25., "{row}");
    // stored half a minute after the first stretch, and as the app is left
    let first = a.stored.clone().unwrap();
    assert!(a.last["wait"].as_f64().unwrap() <= 30.);
    a.tap("leave");
    let all = a.stored.clone().unwrap();
    assert_ne!(first, all);
    // GPS lost for a minute, with a way down in between: not measured
    let lost = |f: &Fix| Fix { t: f.t + 180_000., ..f.clone() };
    for f in run[..40].iter().map(lost) {
        a.fix(&f);
    }
    let m = |a: &App| a.stats["stats"]["rows"][0]["all"]["m"].as_f64().unwrap();
    let (before, old) = (m(&a), a.levels.clone());
    for f in run[101..].iter().map(lost) {
        a.fix(&f);
    }
    assert!((m(&a) - before - 10. * (run.len() - 102) as f64).abs() < 15.);
    assert_eq!(a.levels, old, "it goes on");
    // finished: kept at once, and read again after the app was ended
    a.q["track"] = json!(false);
    a.go();
    assert_eq!(a.level(), "off");
    let mut b = App::new();
    b.q["kept"] = json!(a.stored);
    b.go();
    assert_eq!(b.stats["stats"], a.stats["stats"]);
}

#[test]
fn what_is_not_stored_yet_is_told_as_the_add_on_goes() {
    let mut a = App::tracking(None);
    for f in &down()[..20] {
        a.fix(f);
    }
    assert_eq!(a.stored, None);
    let kept = ask(json!({"stop":{"id":a.id}}));
    assert!(kept["is"].as_str().unwrap().contains("intermediate"));
}

#[test]
fn a_message_that_cannot_be_read_changes_nothing_and_quotes_no_place() {
    let mut a = App::tracking(None);
    let run = down();
    for f in &run[..20] {
        a.fix(f);
    }
    for bad in [json!({"step":{"id":a.id,"now":"noon","you":[8.012,46.0171]}}), json!({"step":{"id":a.id,"now":NOON,"offset":0,"did":{"fix":{"ll":[8.012,46.0171]}}}})] {
        let wrong = ask(bad)["wrong"].as_str().unwrap().to_string();
        assert!(!wrong.contains("46") && !wrong.contains("8.01"), "{wrong}");
    }
    for f in &run[20..] {
        a.fix(f);
    }
    let all = a.stats["stats"]["rows"][0]["all"]["s"].as_f64().unwrap();
    assert!((all - 119.).abs() < 2., "{all}");
}

#[test]
fn a_history_that_cannot_be_read_is_put_aside() {
    let mut a = App::tracking(None);
    a.q["kept"] = json!("nonsense");
    for f in down() {
        a.fix(&f);
    }
    assert!(a.damaged);
    a.damaged = false;
    a.tap("leave");
    assert!(!a.damaged, "once");
}

#[test]
fn deleted_and_changed_elsewhere() {
    let mut a = App::tracking(None);
    let run = down();
    for f in &run[..35] {
        a.fix(f);
    }
    // another tab wrote a day of its own: what is not stored yet comes on top
    let other = r#"{"2026-12-01":{"easy":{"s":700,"m":7000,"dz":0,"top":40}}}"#;
    a.q["kept"] = json!(other);
    a.fix(&run[35]);
    a.q["kept"] = Value::Null;
    a.tap("leave");
    let text = a.stored.clone().unwrap();
    assert!(text.contains("2026-12-01") && text.contains("2026-12-08"));
    assert_eq!(a.stats["paces"][3], json!({"kmh":36.0,"climb":0.0}));
    a.q["mine"] = json!(true);
    a.go();
    assert_eq!(a.stats["picked"], 3);
    a.tap("delete");
    assert_eq!(a.stored.as_deref(), Some(""));
    assert!(a.stats["stats"].is_null() && a.stats["picked"] == 1, "{}", a.stats);
    for f in &run[36..60] {
        a.fix(f);
    }
    // deleted in another tab, what was not stored goes too
    a.q["kept"] = json!("");
    a.q["kept"] = json!("{}");
    a.go();
    a.q["kept"] = json!("");
    a.go();
    assert!(a.stats["stats"].is_null());
}

// MARK: Where a day is measured

#[test]
fn only_near_a_run_or_lift_and_only_while_it_is_on() {
    let mut a = App::new();
    let (hill, south) = (p(8.012, 46.009), p(8., 45.985));
    assert_eq!(a.is(hill, 1.), "off", "the switch is off");
    a.q["track"] = json!(true);
    a.go();
    assert_eq!(a.level(), "measure");
    assert_eq!(a.is(south, 200.), "measure", "1.7 km from the valley station: not yet over");
    a.is(AWAY, 3000.);
    assert_eq!(a.is(AWAY, 3100.), "off");
    assert_eq!(a.is(south, 8000.), "off", "not near enough to begin");
    assert_eq!(a.is(hill, 8200.), "measure");
    a.q["track"] = json!(false);
    a.go();
    assert_eq!(a.level(), "off");
}

#[test]
fn it_ends_without_a_fix_and_begins_as_the_app_is_opened() {
    let mut a = App::in_the_hut();
    a.is(HUT, 0.);
    assert_eq!(a.is(HUT, 660.), "rest");
    let wait = a.last["wait"].as_f64().unwrap();
    assert!((wait - 2940.).abs() < 1., "{wait}");
    a.later(660. + wait);
    a.go();
    assert!(a.level() == "off" && a.last["show"]["ended"] == true);
    assert_eq!(a.levels[1..], ["measure", "rest", "off"]);
    a.is(HUT, 3700.);
    assert_eq!(a.level(), "off", "until it is opened");
    a.tap("front");
    assert!(a.level() == "measure" && a.last["show"]["ended"] == false);
}

#[test]
fn where_they_were_yesterday_is_not_where_they_are() {
    let mut a = App::tracking(None);
    assert_eq!(a.is(HUT, 0.), "measure");
    for (later, level) in [(59., "measure"), (86_400., "off")] {
        a.q["track"] = json!(false);
        a.go();
        a.later(later);
        a.q["track"] = json!(true);
        a.go();
        assert_eq!(a.level(), level, "{later}");
    }
    // an old fix says where they were
    a.later(90_000.);
    let old = fix(HUT, 90_000. - 90.);
    a.step(json!({"fix":{"t":old.t,"ll":old.ll,"acc":5}}));
    assert_eq!(a.level(), "off");
}

#[test]
fn another_clock_than_the_devices() {
    let mut a = App::tracking(None);
    a.q["offset"] = json!(-86_400_000. * 30.);
    let f = fix(HUT, 86_400. * 30.);
    a.step(json!({"fix":{"t":f.t,"ll":f.ll,"acc":5}}));
    assert_eq!(a.level(), "measure");
}

#[test]
fn few_fixes_are_looked_at_in_a_hut() {
    let mut a = App::in_the_hut();
    for t in 0..=601 {
        a.is(HUT, f64::from(t));
    }
    assert_eq!(a.level(), "rest");
    a.is(HUT, 631.);
    assert_eq!(a.is(p(8.012, 46.0094), 635.), "rest", "44 m: to the bar");
    assert_eq!(a.is(p(8.012, 46.0105), 636.), "measure", "167 m: on they go");
}

#[test]
fn a_rough_fix_is_no_way_out() {
    let mut a = App::tracking(None);
    let far = p(8., 45.979);
    a.is(HUT, 0.);
    for (at, t, acc, level) in
        [(AWAY, 60., 1500., "measure"), (far, 120., 450., "measure"), (far, 180., 5., "measure"), (far, 230., 5., "measure"), (far, 240., 5., "off")]
    {
        a.fix(&Fix { acc, ..fix(at, t) });
        assert_eq!(a.level(), level, "{t}");
    }
}

#[test]
fn at_home_the_time_is_short() {
    for (north, minutes, goes_on) in [(150., 25., false), (400., 25., true), (400., 65., false)] {
        let mut a = App::tracking(Some(HUT));
        a.q["home"] = json!([HUT[0], HUT[1] + north * DEGREE]);
        a.go();
        assert_ne!(a.is(HUT, 0.), "off");
        assert_eq!(a.is(HUT, minutes * 60.) != "off", goes_on, "{north} m, {minutes} min");
    }
}

#[test]
fn not_at_night_nor_on_a_train_but_what_goes_on_goes_on() {
    for (hour, aboard, begins) in
        [(12., false, true), (12., true, false), (22.9, false, true), (23., false, false), (27., false, false), (29.9, false, false), (30.1, false, true)]
    {
        let mut a = App::tracking(Some(HUT));
        a.q["aboard"] = json!(aboard);
        a.later((hour - 12.) * 3600.);
        a.go();
        assert_eq!(a.level() != "off", begins, "{hour} {aboard}");
    }
    let mut a = App::tracking(Some(HUT));
    a.later(36_000.);
    a.go();
    assert_ne!(a.is(HUT, 41_400. - 2000.), "off", "sledging at night");
    a.tap("pause");
    assert_eq!(a.level(), "off");
    a.later(41_400.);
    a.tap("resume");
    assert_ne!(a.level(), "off", "asked for");
}

#[test]
fn stopped_for_today_however_often_it_is_opened() {
    let mut a = App::tracking(Some(HUT));
    let run = down();
    assert_eq!(a.is(run[0].ll, 0.), "measure");
    a.tap("pause");
    a.tap("front");
    for f in &run {
        a.fix(f);
    }
    assert!(a.level() == "off" && a.last["show"]["stopped"] == true && a.stats["stats"].is_null());
    // also after the app was ended
    let mut b = App::tracking(Some(HUT));
    b.q["kept"] = json!(a.stored);
    b.go();
    assert!(b.level() == "off" && b.last["show"]["stopped"] == true);
    b.later(86_400.);
    b.go();
    assert!(b.level() == "measure" && b.last["show"]["stopped"] == false, "a new day");
    a.q["track"] = json!(false);
    a.go();
    a.q["track"] = json!(true);
    a.go();
    assert_eq!(a.last["show"]["stopped"], false, "switched on again, it is wanted");
}

// MARK: Files

#[test]
fn it_starts_once_the_network_is_back() {
    let mut a = App::tracking(Some(HUT));
    a.q["view"] = json!({"bounds":[7.99,46,8.02,46.02],"zoom":13});
    a.gone = vec!["ski/areas.json", "ski/maps.json", "ski/test.json"];
    a.go();
    assert_eq!(a.last["show"]["lost"], true);
    a.go();
    assert_eq!(a.asked.len(), 2, "not at every step");
    a.gone = vec!["ski/maps.json", "ski/test.json"];
    a.tap("front");
    assert!(a.last["show"]["lost"] == false && a.last["show"]["view"] == json!([]) && a.level() == "off");
    a.gone.clear();
    a.later(61.);
    a.go();
    assert_eq!(a.last["show"]["view"], json!(["test"]), "after a minute by itself");
    assert!(a.last["show"]["piste"].is_string() && a.level() == "measure" && a.last["show"]["you"] == true);
}

#[test]
fn the_map_shows_the_areas_in_view() {
    let mut a = App::new();
    for (bounds, zoom, shown) in [([7.9, 45.9, 8.1, 46.1], 9., 0), ([9., 46., 9.1, 46.1], 12., 0), ([7.9, 45.9, 8.1, 46.1], 12., 1)] {
        a.q["view"] = json!({"bounds":bounds,"zoom":zoom});
        a.go();
        assert_eq!(a.last["show"]["view"].as_array().unwrap().len(), shown);
    }
}

#[test]
fn areas_out_of_sight_are_let_go() {
    let mut a = App::new();
    let ids: Vec<_> = (0..20).map(|i| format!("a{i:02}")).collect();
    let index = ids.iter().enumerate().map(|(i, id)| json!({"id":id,"n":id,"b":[i,46,i as f64 + 0.1,46.1]}));
    a.files.insert("ski/areas.json".into(), json!(index.collect::<Vec<_>>()).to_string());
    let (mut read, mut gone) = (0, 0);
    for (i, id) in ids.iter().enumerate() {
        a.files.insert(format!("ski/{id}.json"), json!({"n":id,"b":[i,46,i as f64 + 0.1,46.1],"lifts":[],"pistes":[]}).to_string());
        a.q["view"] = json!({"bounds":[i,46,i as f64+0.1,46.1],"zoom":12});
        a.go();
        assert_eq!(a.last["show"]["view"], json!([id]));
        read += a.last["read"].as_array().unwrap().len();
        gone += a.last["gone"].as_array().unwrap().len();
    }
    assert_eq!((read, gone), (20, 8));
}

// MARK: Ways

#[test]
fn a_way_from_where_they_are_and_from_a_start_of_their_own() {
    let mut a = App::at(Some(TOP));
    for text in a.files.values_mut() {
        *text = text.replace("gondola", "chair_lift"); // (it takes nobody down)
    }
    a.goes(VALLEY, None);
    assert_eq!((a.route().as_str(), a.way["routes"].as_array().unwrap().len()), ("Black", 2));
    assert!(a.way["why"].is_null() && a.way["area"] == "Test" && a.way["id"] == "test");
    // another pace keeps the difficulty they chose
    a.step(json!({"choose":0}));
    assert_eq!(a.route(), "Red");
    let slow = a.way["routes"][0]["seconds"].as_f64().unwrap();
    a.q["kmh"] = json!(40);
    a.go();
    assert_eq!(a.route(), "Red");
    assert!(a.way["routes"][0]["seconds"].as_f64().unwrap() < slow);
    a.q["you"] = json!(AWAY);
    a.q["way"]["from"] = json!(TOP);
    a.q["way"]["n"] = json!(9);
    a.go();
    assert_eq!((a.route().as_str(), &a.way["n"], &a.way["from"]), ("Black", &json!(9), &json!(TOP)));
}

#[test]
fn why_there_is_no_way() {
    let mut a = App::at(Some(AWAY));
    a.goes(HUT, Some("test"));
    assert_eq!((&a.way["why"], &a.way["from"], &a.way["area"]), (&json!("start"), &Value::Null, &json!("Test")));
    a.q["you"] = json!(TOP); // they come to the area
    a.fix(&fix(TOP, 0.));
    assert!(a.way["why"].is_null() && a.route() == "Red");
    a.goes(AWAY, None);
    assert_eq!(a.way["why"], "outside");
    let mut b = App::at(Some(TOP));
    b.gone = vec!["ski/areas.json"];
    b.goes(HUT, None);
    assert_eq!(b.way["why"], "lost");
}

#[test]
fn without_its_file_not_every_fix_asks_for_the_way() {
    let mut a = App::at(Some(TOP));
    a.gone = vec!["ski/test.json"];
    a.goes(HUT, Some("test"));
    assert_eq!(a.way["why"], "lost");
    for i in 0..20 {
        a.is(TOP, f64::from(i));
    }
    assert_eq!(a.asked.iter().filter(|f| *f == "ski/test.json").count(), 1);
    a.gone.clear();
    a.is(TOP, 61.);
    assert_eq!(a.route(), "Red");
}

#[test]
fn a_spot_held_on_the_map() {
    let mut a = App::at(Some(TOP));
    a.go();
    let at = |a: &App, p: Ll, start: Option<Ll>, you: Option<Ll>| a.ask("at", json!({"p":p,"start":start,"you":you}));
    let held = at(&a, HUT, None, Some(TOP));
    assert_eq!((&held["on"], &held["begins"], &held["outside"]), (&json!("test"), &json!(true), &json!(false)));
    assert_eq!(at(&a, AWAY, None, Some(TOP))["on"], Value::Null);
    let travel = at(&a, HUT, None, Some(AWAY));
    assert_eq!((&travel["on"], &travel["begins"], &travel["outside"]), (&json!("test"), &json!(false), &json!(true)));
    assert_eq!(at(&a, HUT, Some(TOP), Some(AWAY))["begins"], true);
    let trip = a.ask("at", json!({"p":HUT,"trip":AWAY,"you":TOP}));
    assert_eq!((&trip["begins"], &trip["outside"]), (&json!(false), &json!(true)));
}

// MARK: Lifts

#[test]
fn closed_lifts_are_left_out_while_liftradar_may_be_asked() {
    let mut a = App::at(Some(VALLEY));
    a.goes(TOP, None);
    assert_eq!(a.route(), "Furi");
    assert!(!a.asked.iter().any(|f| f.starts_with("https:")) && a.lifts().is_null(), "off: nothing is asked");
    a.q["busy"] = json!(true);
    let before = a.last["show"]["lifts"].clone();
    a.go();
    assert_eq!(a.asked.iter().filter(|f| f.starts_with("https:")).count(), 3);
    assert_eq!(a.way["why"], "none");
    assert_ne!(a.last["show"]["lifts"], before);
    let furi = a.lifts()["lifts"][0].clone();
    assert_eq!((&furi["open"], &furi["today"]), (&json!(false), &json!(false)));
    // what is older than twelve hours is not told
    a.later(12. * 3600.);
    assert!(a.lifts()["lifts"][0]["open"].is_null());
    a.q["busy"] = json!(false);
    a.go();
    assert!(a.route() == "Furi" && a.lifts().is_null());
}

#[test]
fn a_way_waits_three_seconds_for_the_lifts() {
    let mut a = App::at(Some(VALLEY));
    a.go();
    a.q["busy"] = json!(true);
    a.q["way"] = json!({"n":1,"to":TOP});
    let asks = a.once(json!({}));
    assert!(asks.len() == 1 && a.way.is_null() && a.last["show"]["finding"] == true && a.last["wait"] == 3.0);
    a.later(3.);
    a.once(json!({}));
    assert_eq!(a.route(), "Furi", "with what is known");
}

#[test]
fn switched_off_and_on_what_was_cut_short_is_no_answer() {
    let mut a = App::new();
    a.q["open"] = json!(["test"]);
    a.go();
    a.q["busy"] = json!(true);
    let first = a.once(json!({}));
    a.q["busy"] = json!(false);
    a.once(json!({}));
    a.q["busy"] = json!(true);
    let second = a.once(json!({}));
    assert_ne!(first[0]["id"], second[0]["id"]);
    assert!(a.once(json!({"file":{"id":first[0]["id"],"text":null}})).is_empty() && a.lifts()["asking"] == true);
    let pages = a.once(json!({"file":{"id":second[0]["id"],"text":a.files[INDEX]}}));
    assert_eq!(pages.len(), 1);
}

#[test]
fn asked_for_one_area_only() {
    let mut a = App::new();
    a.q["open"] = json!(["test"]);
    a.step(json!({"lifts":"test"}));
    assert_eq!(a.lifts()["lifts"][0]["open"], false);
    a.q["way"] = json!({"n":1,"to":TOP,"from":VALLEY});
    a.go();
    assert_eq!(a.route(), "Furi", "a way counts with it only while it is switched on");
}

#[test]
fn a_bike_map_has_the_ski_maps_closed_lifts() {
    let mut ski = App::new();
    ski.q["open"] = json!(["test"]);
    ski.q["busy"] = json!(true);
    ski.go();
    let mut bike = App::new();
    bike.q["sport"] = json!("mtb");
    bike.q["open"] = json!(["bikes"]);
    let line = [[8., 46.], [8., 46.009], [8., 46.0178]];
    let back: Vec<_> = line.into_iter().rev().collect();
    let lift = |c: Value| json!({"n":"Furi","k":"gondola","c":c});
    let file = json!({"n":"Bikes","b":[7.98,45.99,8.01,46.03],"trails":[],
        "lifts":[lift(json!([[8,46],[8.001,46.009],[8,46.0178]])),lift(json!(back)),lift(json!(line))]});
    bike.files.insert("mtb/areas.json".into(), json!([{"id":"bikes","n":"Bikes","b":[7.98,45.99,8.01,46.03]}]).to_string());
    bike.files.insert("mtb/bikes.json".into(), file.to_string());
    bike.go();
    let closed = |ski: &App| {
        let all = bike.ask("lifts", json!({"area":"bikes","now":NOON,"ski":ski.id}))["lifts"].clone();
        all.as_array().unwrap().iter().map(|l| l["open"] == false).collect::<Vec<_>>()
    };
    assert_eq!(closed(&ski), [false, false, true], "the one that goes the same way");
    ski.q["busy"] = json!(false);
    ski.go();
    assert_eq!(closed(&ski), [false; 3]);
}
