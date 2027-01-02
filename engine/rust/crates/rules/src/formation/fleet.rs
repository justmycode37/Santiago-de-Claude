//! Vehicle models are resources supplied by the renderer. Compile each table
//! once, preserving the indices its mesh and texture caches use.
use crate::geo::{dist_km, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::Mutex;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Query {
    Open([String; 2]),
    Close(usize),
    Regions { id: usize, at: Place },
    Names { roster: usize, line: Line, regions: Vec<String> },
    Formation { id: usize, name: String },
    Make { line: Line, roster: Option<usize>, at: Option<Place>, trip: Option<String> },
    Number([String; 2]),
    LongDistance,
}

static ROSTERS: Mutex<Vec<Option<Roster>>> = Mutex::new(Vec::new());
pub const LONG: &[&str] = &["IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "NJ", "TGV", "RJ", "RJX", "PE", "EXT"];

/// The number of a roster by its two files. Every map of the process that opens the same ones has the same.
pub fn open(vehicles: &str, table: &str) -> Option<usize> {
    let of = mark(vehicles, table);
    let is_open = ROSTERS.lock().ok()?.iter().position(|r| r.as_ref().is_some_and(|r| r.of == of));
    is_open.or_else(|| {
        let opened = Query::Open([vehicles.into(), table.into()]).answer();
        Some(opened.get("id")?.as_u64()? as usize)
    })
}
fn mark(vehicles: &str, table: &str) -> u64 {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut of = DefaultHasher::new();
    (vehicles, table).hash(&mut of);
    of.finish()
}
/// The one that is open here.
pub fn here() -> Option<usize> {
    ROSTERS.lock().ok()?.iter().position(Option::is_some)
}
impl Line {
    /// What runs there as this trip, by a roster.
    pub fn runs(&self, roster: Option<usize>, at: Option<Place>, trip: &str) -> kante_coach::Make {
        let make = Query::Make { line: self.clone(), roster, at, trip: Some(trip.into()) }.answer();
        serde_json::from_value(make).unwrap_or_default()
    }
    pub fn mode(&self) -> crate::own::motion::Mode {
        crate::vehicle_map::answer::mode(self.mode)
    }
    pub fn new(mode: i32, category: &str, name: &str, operator: &str) -> Self {
        Self { mode, category: category.into(), name: name.into(), operator: operator.into() }
    }
}

impl Query {
    pub fn answer(self) -> Value {
        let with = |id: usize, f: &dyn Fn(&Roster) -> Value| {
            ROSTERS.lock().unwrap().get(id).and_then(Option::as_ref).map(f).unwrap_or(Value::Null)
        };
        match self {
            Self::LongDistance => json!(LONG),
            Self::Number([name, cat]) => json!(number(&name, &cat)),
            Self::Open([vehicles, table]) => {
                let Some(roster) = Roster::read(&vehicles, &table) else { return Value::Null };
                let mut all = ROSTERS.lock().unwrap();
                let id = all.iter().position(Option::is_none).unwrap_or(all.len());
                let result = json!({"id":id,"names":roster.makes.keys().collect::<Vec<_>>()});
                if id == all.len() {
                    all.push(Some(roster))
                } else {
                    all[id] = Some(roster)
                }
                result
            }
            Self::Close(id) => {
                if let Some(r) = ROSTERS.lock().unwrap().get_mut(id) {
                    *r = None
                }
                Value::Null
            }
            Self::Regions { id, at } => with(id, &|r| json!(r.regions(at))),
            Self::Names { roster, line, regions } => with(roster, &|r| json!(r.names(&line, &regions))),
            Self::Formation { id, name } => with(id, &|r| json!(r.makes.get(&name))),
            Self::Make { line, roster, at, trip } => {
                let mut make = line.plain();
                if let Some(id) = roster {
                    let all = ROSTERS.lock().unwrap();
                    if let Some(Some(r)) = all.get(id) {
                        let regions = at.map(|p| r.regions(p)).unwrap_or_default();
                        let candidates: Vec<_> =
                            r.names(&line, &regions).iter().filter_map(|s| r.makes.get(s)).collect();
                        if !candidates.is_empty() {
                            let hash = trip
                                .unwrap_or_default()
                                .bytes()
                                .fold(2166136261u32, |a, b| (a ^ u32::from(b)).wrapping_mul(16777619));
                            let mut model = candidates[(hash >> 8) as usize % candidates.len()].clone();
                            model.rail = make.rail;
                            model.road = make.road;
                            model.hangs = make.hangs;
                            model.design = make.design;
                            model.faces_up = line.mode == 6 && model.parts.len() == 1;
                            make = model;
                        }
                    }
                }
                if line.mode == 7 {
                    let model = make.looks.first().map(|l| l.model.as_str());
                    make.arm = Some(ARMS.iter().find(|a| Some(a.0) == model).map_or(ARM, |a| a.1))
                }
                json!(make)
            }
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Line {
    mode: i32,
    category: String,
    pub name: String,
    operator: String,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Make {
    parts: Vec<f64>,
    width: f64,
    cabs: i32,
    gap: f64,
    rail: bool,
    road: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    doors: Vec<f64>,
    looks: Vec<Look>,
    faces_up: bool,
    hangs: bool,
    length: f64,
    joints: Vec<f64>,
    design: Option<&'static str>,
    /// Metres from the floor of a cabin to its rope.
    #[serde(skip_serializing_if = "Option::is_none")]
    arm: Option<f64>,
}
#[derive(Clone, Serialize)]
struct Look {
    car: usize,
    /// Its file and its name in there, by which the map finds its picture.
    model: String,
    turned: bool,
    width: f64,
    height: f64,
    colour: u32,
    joined: bool,
    /// What joins it to the next one: how wide, and from which height to which (m).
    join: Option<[f64; 3]>,
}

/// Metres from the floor of each modelled cabin to the rope in its grip or under its carriage, as
/// `apps/ios/scripts/vehicles/models` has them; of any other one the first. (A lift in a shaft hangs on none.)
const ARM: f64 = 6.4;
const ARMS: &[(&str, f64)] = &[
    ("neutral-gondola/cabin", 4.7),
    ("neutral-cablecar/cabin", 6.2),
    ("neutral-chair/chair", 3.4),
    ("others-eiger/cabin", 6.),
    ("others-gondola/red", 4.7),
    ("others-gondola/black", 4.7),
    ("others-gondola/silver", 4.7),
    ("others-gondola/blue", 4.7),
    ("others-tramway/red", 6.4),
    ("others-tramway/blue", 6.4),
    ("others-tramway/dragon", 6.4),
    ("others-entlebuch/rothorn", 8.),
    ("others-entlebuch/rossweid", 4.7),
    ("others-entlebuch/marbachegg", 4.7),
    ("others-gruetschalp/cabin", 7.9),
];

impl Make {
    fn new(parts: Vec<f64>, width: f64, cabs: i32, gap: f64) -> Self {
        let length = parts.iter().sum::<f64>() + gap * parts.len().saturating_sub(1) as f64;
        // Android draws joint centres in travel order, other renderers use rigid ends from the rear.
        let mut joints = vec![length / 2.0];
        let mut d = length / 2.0;
        for (i, p) in parts.iter().rev().enumerate() {
            d -= p;
            joints.push(if i + 1 == parts.len() { -length / 2.0 } else { d - gap / 2.0 });
            d -= gap;
        }
        Self {
            parts,
            width,
            cabs,
            gap,
            rail: true,
            road: false,
            doors: vec![],
            looks: vec![],
            faces_up: false,
            hangs: false,
            length,
            joints,
            design: Some("TRAIN"),
            arm: None,
        }
    }
    fn articulated(spans: &[f64], width: f64, cabs: i32, doors: &[f64]) -> Self {
        let mut m = Self::new(
            spans
                .iter()
                .enumerate()
                .map(|(i, x)| x - 0.2 * f64::from(i > 0) - 0.2 * f64::from(i + 1 < spans.len()))
                .collect(),
            width,
            cabs,
            0.4,
        );
        m.doors = doors.to_vec();
        m
    }
}

impl Line {
    fn plain(&self) -> Make {
        let op = self.operator.trim().to_lowercase();
        let name = self.name.trim().to_uppercase();
        let line = name.as_str();
        if self.mode != 3 && op.contains("région lausannoise") {
            match line {
                "M1" => return Make::articulated(&[15.5; 2], 2.65, 2, &[]),
                "M2" => return Make::articulated(&[15.; 2], 2.5, 2, &[]),
                _ => {}
            }
        }
        let mut m = match self.mode {
            1 => Make::new(
                vec![25.; if LONG.contains(&self.category.to_uppercase().as_str()) { 12 } else { 4 }],
                2.9,
                2,
                0.9,
            ),
            2 => tram(&op, line),
            3 | 10 => Make::new(
                if ["postauto", "carpostal", "autopostale"].iter().any(|s| op.contains(s)) {
                    vec![12.]
                } else {
                    vec![10.5, 7.2]
                },
                2.55,
                1,
                0.6,
            ),
            4 => Make::new(vec![20.; 3], 2.7, 2, 0.8),
            5 => Make::new(vec![50.], 9., 1, 0.),
            6 => Make::new(vec![8.8], 2.2, 2, 0.),
            7 => Make::new(vec![8.], 3., 2, 0.),
            8 => Make::new(vec![24.; 2], 2.65, 2, 0.8),
            9 => Make::new(vec![1.8], 1.8, 2, 0.),
            _ => Make::new(vec![12.], 2.5, 1, 0.6),
        };
        m.rail = matches!(self.mode, 1 | 2 | 4 | 6 | 8);
        m.hangs = matches!(self.mode, 7 | 9);
        m.road = !m.rail && !m.hangs && self.mode != 5;
        m.design = match self.mode {
            2 => Some("TRAM"),
            3 | 10 => Some("BUS"),
            _ if m.rail => Some("TRAIN"),
            _ => None,
        };
        m
    }
}

// Articulation centres and door positions from the operators' data sheets.
fn tram(op: &str, line: &str) -> Make {
    let car = Make::articulated;
    if op == "bvb" || op.contains("basler verkehrsbetriebe") || op.contains("basler verkehrs-betriebe") {
        if matches!(line, "15" | "16") {
            return car(&[6.89, 6.62, 4.61, 6.62, 6.89], 2.3, 1, &[2.08, 8.49, 11.91, 19.72, 23.14, 29.55]);
        }
        return car(
            &[6.89, 6.62, 4.61, 6.62, 4.61, 6.62, 6.89],
            2.3,
            1,
            &[2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78],
        );
    }
    if op == "blt" || op.contains("baselland transport") {
        if line == "19" {
            return car(&[7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5], 2.4, 2, &[]);
        }
        return car(&[10.155, 4.5, 7.79, 7.79, 4.5, 10.155], 2.3, 1, &[]);
    }
    if op == "tpg" || op.contains("transports publics genevois") {
        return car(&[10.044, 4.278, 7.678, 7.678, 4.278, 10.044], 2.3, 2, &[]);
    }
    if op.contains("bernmobil") || op.contains("städtische verkehrsbetriebe bern") {
        if line == "6" {
            return car(&[7.35, 6.82, 4.65, 4.86, 4.7, 6.82, 7.3], 2.3, 2, &[]);
        }
        return car(&[6.45, 7.28, 4.14, 5.73, 4.14, 7.28, 6.43], 2.3, 1, &[2.2, 8.5, 11.8, 20.7, 29., 33., 38.7]);
    }
    let vbz = matches!(op, "vbz" | "verkehrsbetriebe zürich" | "verkehrsbetriebe zürich info+");
    if vbz && matches!(line, "2" | "4" | "7" | "11" | "13" | "14" | "17") {
        return car(
            &[7.19, 6.42, 4.61, 6.42, 4.61, 6.42, 7.19],
            2.4,
            1,
            &[2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6],
        );
    }
    if vbz || matches!(op, "vbg" | "verkehrsbetriebe glattal") {
        return car(&[8.85, 6., 6.35, 5.95, 8.85], 2.4, 1, &[]);
    }
    Make::new(vec![9.5, 5.5, 9., 5.5, 9.5], 2.4, 2, 0.5)
}

#[derive(Deserialize)]
struct Car {
    #[serde(default)]
    id: String,
    length: f64,
    width: f64,
    height: f64,
    cabs: Vec<bool>,
    doors: Vec<f64>,
    tone: String,
    join: Option<[f64; 3]>,
}
#[derive(Deserialize)]
struct Cars {
    cars: Vec<Car>,
}
#[derive(Deserialize)]
struct Formation {
    cars: Vec<Vec<i32>>,
    gap: f64,
    cabs: i32,
}
#[derive(Deserialize)]
struct Rule {
    op: Option<String>,
    mode: Option<Vec<String>>,
    cat: Option<Vec<String>>,
    line: Option<Vec<String>>,
    r#in: Option<Vec<String>>,
    r#use: Vec<String>,
}
#[derive(Deserialize)]
struct Table {
    formations: BTreeMap<String, Formation>,
    operators: BTreeMap<String, Vec<String>>,
    regions: BTreeMap<String, Vec<[f64; 3]>>,
    rules: Vec<Rule>,
}
struct Roster {
    /// Its files.
    of: u64,
    makes: BTreeMap<String, Make>,
    operators: BTreeMap<String, String>,
    regions: BTreeMap<String, Vec<[f64; 3]>>,
    rules: Vec<Rule>,
}

fn number(name: &str, cat: &str) -> String {
    let tight = |s: &str| s.to_uppercase().split_whitespace().collect::<String>();
    let n = tight(name);
    n.strip_prefix(&tight(cat)).filter(|s| !s.is_empty()).unwrap_or(&n).to_owned()
}

impl Formation {
    fn make(&self, cars: &[Car]) -> Option<Make> {
        if self.cars.is_empty() {
            return None;
        }
        let mut parts = Vec::new();
        let mut looks: Vec<Look> = Vec::new();
        let mut doors = Vec::new();
        let (mut width, mut at) = (0_f64, 0.);
        for pair in &self.cars {
            let &[id, reverse] = pair.as_slice() else { return None };
            let car = id as usize;
            let c = cars.get(car)?;
            let turned = reverse != 0;
            let cab = |front: bool| c.cabs.len() == 2 && c.cabs[usize::from(front != turned)];
            if cab(false) {
                if let Some(previous) = looks.last_mut() {
                    previous.joined = false
                }
            }
            looks.push(Look {
                car,
                model: c.id.clone(),
                turned,
                width: c.width,
                height: c.height,
                colour: u32::from_str_radix(&c.tone, 16).unwrap_or(0xc8cacc),
                joined: !cab(true),
                join: c.join,
            });
            parts.push(c.length);
            width = width.max(c.width);
            doors.extend(c.doors.iter().map(|d| at + if turned { c.length - d } else { *d }));
            at += c.length + self.gap;
        }
        doors.sort_by(f64::total_cmp);
        let mut m = Make::new(parts, width, self.cabs, self.gap);
        m.looks = looks;
        m.doors = doors;
        Some(m)
    }
}

impl Roster {
    fn read(vehicles: &str, table: &str) -> Option<Self> {
        let Cars { cars } = serde_json::from_str(vehicles).ok()?;
        let Table { formations, operators, regions, rules } = serde_json::from_str(table).ok()?;
        let makes = formations.into_iter().filter_map(|(n, f)| Some((n, f.make(&cars)?))).collect();
        let operators = operators
            .into_iter()
            .flat_map(|(key, names)| names.into_iter().map(move |n| (n.trim().to_lowercase(), key.clone())))
            .collect();
        Some(Self { of: mark(vehicles, table), makes, operators, regions, rules })
    }
    fn regions(&self, at: Place) -> Vec<String> {
        self.regions
            .iter()
            .filter(|(_, circles)| circles.iter().any(|&[lat, lon, r]| dist_km(at, Place { lat, lon }) <= r))
            .map(|(k, _)| k.clone())
            .collect()
    }
    fn names(&self, line: &Line, here: &[String]) -> &[String] {
        let kind = match line.mode {
            1 => "rail",
            2 => "tram",
            4 => "metro",
            5 => "boat",
            6 => "funicular",
            7 | 9 => "cable",
            8 => "rack",
            _ => "bus",
        };
        let cat = if line.mode == 9 { "ASC".into() } else { line.category.to_uppercase() };
        let num = number(&line.name, &line.category);
        let matches =
            |set: &Option<Vec<String>>, value: &str| set.as_ref().is_none_or(|v| v.iter().any(|x| x == value));
        let find = |op: Option<&String>, mode: &str| {
            self.rules.iter().find(|r| {
                r.op.as_ref() == op
                    && (op.is_none() || line.mode != 9 || r.cat.is_some())
                    && matches(&r.mode, mode)
                    && matches(&r.cat, &cat)
                    && matches(&r.line, &num)
                    && r.r#in.as_ref().is_none_or(|regions| regions.iter().any(|s| here.contains(s)))
            })
        };
        self.operators
            .get(&line.operator.trim().to_lowercase())
            .and_then(|op| find(Some(op), kind).or_else(|| (line.mode == 8).then(|| find(Some(op), "rail")).flatten()))
            .or_else(|| find(None, kind))
            .map_or(&[], |r| &r.r#use)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(input: Value) -> Value {
        let answer = crate::answer(&json!({"formation":{"fleet":input}}).to_string());
        let value: Value = serde_json::from_str(&answer).unwrap();
        assert!(value.get("wrong").is_none(), "{answer}");
        value["is"].clone()
    }

    #[test]
    fn articulated_lengths_and_doors_are_measured_from_opposite_ends() {
        let stock = |op: &str, name: &str| ask(json!({"make":{"line":{"mode":2,"operator":op,"name":name}}}));
        let bern = stock("BERNMOBIL", "6");
        let joints = bern["joints"].as_array().unwrap();
        assert_eq!(joints.len(), 8);
        assert!((joints[0].as_f64().unwrap() - joints[1].as_f64().unwrap() - 7.3).abs() < 1e-8);
        assert!((joints[6].as_f64().unwrap() - joints[7].as_f64().unwrap() - 7.35).abs() < 1e-8);
        assert!(bern["doors"].is_null());
        assert_eq!(stock("BERNMOBIL", "9")["doors"][0], 2.2);
        assert_eq!(stock("BVB", "16")["parts"].as_array().unwrap().len(), 5);
        assert_eq!(stock("BVB", "8")["parts"].as_array().unwrap().len(), 7);
        assert_eq!(ask(json!({"make":{"line":{"mode":3,"operator":"CarPostal"}}}))["length"], 12.);
        assert_eq!(ask(json!({"make":{"line":{"mode":1,"category":"IC"}}}))["parts"].as_array().unwrap().len(), 12);
    }

    #[test]
    fn shipped_roster_resolves_real_models_and_neutral_fallbacks() {
        let vehicles = include_str!("../../../../../../data/vehicles3d/vehicles.json");
        let table = include_str!("../../../../../../data/vehicles3d/fleet.json");
        let cars: Value = serde_json::from_str(vehicles).unwrap();
        let opened = ask(json!({"open":[vehicles,table]}));
        let roster = &opened["id"];
        assert!(opened["names"].as_array().unwrap().len() > 100);
        let model =
            |line: Value| ask(json!({"make":{"line":line,"roster":roster,"trip":"same","at":[46.9489,7.4391]}}));
        let name = |m: &Value| cars["cars"][m["looks"][0]["car"].as_u64().unwrap() as usize]["id"].as_str().unwrap();
        let poly = model(json!({"operator":"Poly-Bahn Zürich","mode":6,"name":"24","category":"FUN"}));
        assert_eq!(name(&poly), "others-polybahn/car");
        assert_eq!(poly["facesUp"], true);
        assert_eq!(poly["looks"][0]["join"].as_array().unwrap().len(), 3);
        // Every cabin has air between its roof and its rope.
        for (id, arm) in ARMS {
            let car = cars["cars"].as_array().unwrap().iter().find(|c| c["id"] == *id).unwrap();
            assert!(*arm > car["height"].as_f64().unwrap() + 0.5, "{id}")
        }
        let cabin = model(json!({"operator":"Nowhere Transport","mode":7,"name":"1"}));
        assert!(ARMS.iter().any(|a| a.0 == name(&cabin) && cabin["arm"] == a.1), "{cabin}");
        assert_eq!(ask(json!({"make":{"line":{"mode":7}}}))["arm"], ARM);
        assert!(poly["arm"].is_null());
        for mode in 1..=10 {
            let unknown = model(json!({"operator":"Nowhere Transport","mode":mode,"name":"1"}));
            assert!(name(&unknown).starts_with("neutral-"));
        }
        for n in opened["names"].as_array().unwrap() {
            let m = ask(json!({"formation":{"id":roster,"name":n}}));
            let parts = m["parts"].as_array().unwrap();
            assert_eq!(parts.len(), m["looks"].as_array().unwrap().len(), "{n}");
            let len = m["length"].as_f64().unwrap();
            assert!(len > 1. && len < 420., "{n}");
            for d in m["doors"].as_array().into_iter().flatten() {
                assert!((0.0..=len).contains(&d.as_f64().unwrap()), "{n}")
            }
        }
        ask(json!({"close":roster}));
    }
}
