//! An app that does what it is told, and the world around it.
use super::*;
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU32, Ordering};

pub const VALLEY: Ll = Ll([8., 46.]);
pub const TOP: Ll = Ll([8., 46.0178]);
pub const HUT: Ll = Ll([8.012, 46.009]);
pub const AWAY: Ll = Ll([7.44, 46.95]);
pub const INDEX: &str = "https://liftradar.eu/json/index.json";

/// A lift north from the valley to the top; a red run down past a hut to the east, a black one straight down.
pub fn files() -> BTreeMap<String, String> {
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
pub struct App {
    pub id: u32,
    pub q: Value,
    pub files: BTreeMap<String, String>,
    /// What is there, but does not come now.
    pub gone: Vec<&'static str>,
    pub asked: Vec<String>,
    pub stored: Option<String>,
    pub damaged: bool,
    pub way: Value,
    pub stats: Value,
    pub levels: Vec<String>,
    pub last: Value,
    /// What the planner of this device says to a plan, and the stops near the lifts.
    pub engine: Box<dyn Fn(&Value) -> Value>,
    pub plans: Vec<Value>,
    pub done: Vec<u64>,
    pub stops: Value,
}
impl Drop for App {
    fn drop(&mut self) {
        ask(json!({"stop":{"id":self.id}}));
    }
}
impl App {
    pub fn new() -> Self {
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
            engine: Box::new(|_| Value::Null),
            plans: vec![],
            done: vec![],
            stops: Value::Null,
        }
    }
    pub fn at(here: Option<Ll>) -> Self {
        let mut a = Self::new();
        a.q["you"] = json!(here);
        a
    }
    pub fn tracking(here: Option<Ll>) -> Self {
        let mut a = Self::at(here);
        a.q["track"] = json!(true);
        a
    }
    /// Switched on in the hut, its area read.
    pub fn in_the_hut() -> Self {
        let mut a = Self::tracking(Some(HUT));
        a.go();
        a.q["you"] = Value::Null;
        a
    }
    pub fn once(&mut self, did: Value) -> Vec<Value> {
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
    /// A step, and all that it asks for.
    pub fn step(&mut self, did: Value) -> &Value {
        let mut todo = self.does(did);
        let mut welcome = self.last["show"]["welcome"].clone();
        while let Some(did) = todo.pop() {
            todo.extend(self.does(did));
            if welcome.is_null() {
                welcome = self.last["show"]["welcome"].clone();
            }
        }
        self.last["show"]["welcome"] = welcome;
        &self.last
    }
    /// One step: what the app is to tell next.
    pub fn does(&mut self, did: Value) -> Vec<Value> {
        let mut next = vec![];
        for a in self.once(did) {
            let file = a["file"].as_str().unwrap().to_string();
            let text = self.files.get(&file).filter(|_| !self.gone.contains(&file.as_str()));
            next.push(json!({"file":{"id":a["id"],"text":text}}));
            self.asked.push(file);
        }
        for p in self.last["plans"].as_array().unwrap() {
            self.plans.push(p.clone());
            let mut answer = (self.engine)(p);
            // (told later)
            if answer != "later" {
                if answer.is_null() {
                    answer = json!({});
                }
                answer["id"] = p["id"].clone();
                next.push(json!({"plan":answer}));
            }
        }
        if !self.last["stops"].is_null() {
            next.push(json!({"stops":{"id":self.last["stops"]["id"],"near":self.stops}}));
        }
        self.done.extend(self.last["done"].as_array().unwrap().iter().map(|d| d.as_u64().unwrap()));
        if self.last["wait"] == 0. {
            next.insert(0, json!({}));
        }
        next
    }
    pub fn go(&mut self) -> &Value {
        self.step(json!({}))
    }
    pub fn tap(&mut self, what: &str) -> &Value {
        self.step(json!({"tap":what}))
    }
    /// The clocks go on to so many seconds after noon, and there is a fix.
    pub fn fix(&mut self, f: &Fix) -> &Value {
        self.q["now"] = json!(f.t);
        self.step(json!({"fix":{"t":f.t,"ll":f.ll,"acc":f.acc,"speed":f.speed,"height":f.height}}))
    }
    pub fn is(&mut self, at: Ll, seconds: f64) -> String {
        self.fix(&fix(at, seconds));
        self.level()
    }
    pub fn later(&mut self, seconds: f64) {
        self.q["now"] = json!(NOON + seconds * 1000.);
    }
    pub fn level(&self) -> String {
        self.last["show"]["level"].as_str().unwrap().into()
    }
    pub fn goes(&mut self, to: Ll, area: Option<&str>) {
        let n = self.q["way"]["n"].as_u64().unwrap_or(0) + 1;
        self.q["way"] = json!({"n":n,"to":to,"area":area});
        self.go();
    }
    /// "Furi Red": the lifts and runs of the way that is shown.
    pub fn route(&self) -> String {
        let legs = &self.way["routes"][self.way["chosen"].as_u64().unwrap() as usize]["legs"];
        let named = |l: &&Value| l["kind"] != "walk";
        legs.as_array().map(|l| l.iter().filter(named).map(|l| l["name"].as_str().unwrap()).collect::<Vec<_>>().join(" ")).unwrap_or_default()
    }
    pub fn ask(&self, what: &str, mut q: Value) -> Value {
        q["id"] = json!(self.id);
        ask(json!({what:q}))["is"].clone()
    }
    pub fn lifts(&self) -> Value {
        self.ask("lifts", json!({"area":"test","now":self.q["now"]}))
    }
}
