//! Where trains, trams and buses stand in an open station, and the usual trains in place of unknown ones.
use super::{near, Coach, Mark, Platform, Point, Span, Track, COACH_M};
use crate::geo::{bearing, between, decode, dist_m, Place};
use kante_ways::platform_key;
use serde::Deserialize;
use serde_json::{json, Value};

/// The platforms, stops and tracks of a station.
pub(crate) struct Berths {
    stops: Vec<Stop>,
    tracks: Vec<Track>,
    spans: Vec<Span>,
    marks: Vec<Mark>,
}
struct Stop {
    uic: String,
    key: String,
    train: bool,
    level: f64,
    xy: Option<Point>,
    nodes: Vec<Point>,
}

fn point(v: &Value) -> Option<Point> {
    Some(Point(v[0].as_f64()?, v[1].as_f64()?))
}
fn list(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn label(v: &Value) -> String {
    v.as_str().map_or_else(|| v.as_i64().map(|n| n.to_string()).unwrap_or_default(), str::to_owned)
}
fn line(v: &Value) -> Vec<Point> {
    list(v).iter().filter_map(point).collect()
}

/// A train at a platform. Without coaches it fills its sectors, or `max_len` of them nearest to `around`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Train {
    pub r#ref: String,
    pub coaches: Option<Vec<Coach>>,
    #[serde(default)]
    pub sectors: Vec<String>,
    /// Without sectors in the model it stands along the platform's track. To draw only, never to route to.
    #[serde(default)]
    pub approx: bool,
    pub around: Option<Point>,
    pub max_len: Option<f64>,
}

/// A tram or a bus. `at` is where the timetable has its stop, `heading` is in degrees from north.
#[derive(Deserialize)]
pub(crate) struct Vehicle {
    kind: Kind,
    uic: String,
    r#ref: String,
    at: Option<Point>,
    heading: Option<f64>,
}
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Kind {
    Tram,
    Bus,
}

/// The ends of a way, and the platforms at which a train is drawn already.
#[derive(Deserialize)]
pub(crate) struct Usual {
    ends: Vec<End>,
    shown: Vec<String>,
}
#[derive(Deserialize)]
struct End {
    role: String,
    mode: String,
    r#ref: String,
    at: Point,
}

impl Berths {
    pub fn new(model: &Value) -> Self {
        let nodes = list(&model["graph"]["nodes"]);
        let key = |v: &Value| platform_key(&label(&v["ref"]));
        let stop = |s: &Value| Stop {
            uic: label(&s["uic"]),
            key: key(s),
            train: s["mode"] == "train",
            level: s["level"].as_f64().unwrap_or_default(),
            xy: point(&s["xy"]),
            nodes: list(&s["nodes"]).iter().filter_map(|i| point(nodes.get(i.as_u64()? as usize)?)).collect(),
        };
        let track = |t: &Value| Track {
            key: key(t),
            level: t["level"].as_f64().unwrap_or_default(),
            kind: t["kind"].as_str().map(str::to_owned),
            line: line(&t["line"]),
        };
        let span = |s: &Value| {
            let (a, b) = (point(&s["a"])?, point(&s["b"])?);
            Some(Span { key: key(s), name: label(&s["name"]), a, b, line: line(&s["line"]) })
        };
        let mark = |s: &Value| Some(Mark { key: key(s), name: label(&s["name"]), xy: point(&s["xy"])? });
        Self {
            stops: list(&model["stops"]).iter().map(stop).collect(),
            tracks: list(&model["tracks"]).iter().map(track).filter(|t| t.line.len() >= 2).collect(),
            spans: list(&model["sectorSpans"]).iter().filter_map(span).collect(),
            marks: list(&model["sectors"]).iter().filter_map(mark).collect(),
        }
    }

    /// The names of all sectors of a platform.
    pub fn sectors(&self, platform: &str) -> Vec<String> {
        let key = platform_key(platform);
        let mut names: Vec<String> = vec![];
        for m in self.marks.iter().filter(|m| m.key == key) {
            if !names.contains(&m.name) {
                names.push(m.name.clone());
            }
        }
        names
    }

    pub fn train(&self, t: Train) -> Option<Value> {
        self.lay(t, false)
    }

    fn lay(&self, t: Train, whole: bool) -> Option<Value> {
        let key = platform_key(&t.r#ref);
        let stop = self.stops.iter().find(|s| s.train && s.key == key);
        let platform = Platform {
            level: stop.map_or(0., |s| s.level),
            tracks: &self.tracks,
            spans: self.spans.iter().filter(|s| s.key == key).collect(),
            marks: self.marks.iter().filter(|s| s.key == key).collect(),
            stop: stop.and_then(|s| s.xy),
            nodes: stop.map_or(&[], |s| &s.nodes),
            coaches: t.coaches.unwrap_or_default(),
            sectors: t.sectors,
            whole,
            approx: t.approx,
            around: t.around,
            max_len: t.max_len,
            key,
        };
        let mut out = platform.layout()?;
        out["ref"] = t.r#ref.into();
        Some(out)
    }

    /// The front of a tram or bus is at the end of the stop's edge, or at its pole, and points the way it goes.
    pub fn vehicle(&self, v: &Vehicle) -> Option<Value> {
        let key = platform_key(&v.r#ref);
        let here = || self.stops.iter().filter(|s| s.uic == v.uic && !s.train);
        let far = |s: &Stop| v.at.zip(s.xy).map_or(f64::INFINITY, |(p, q)| (p - q).len());
        let stop = here()
            .find(|s| !key.is_empty() && s.key == key)
            .or_else(|| here().min_by(|a, b| far(a).total_cmp(&far(b))));
        let pole = stop.and_then(|s| s.xy).or(v.at)?;
        let h = v.heading?.to_radians();
        let h = Point(h.sin(), h.cos());
        let level = stop.map_or(0., |s| s.level);
        let tram = v.kind == Kind::Tram;
        let rail = self
            .tracks
            .iter()
            .filter(|t| tram && matches!(t.kind.as_deref(), Some("tram" | "light_rail")))
            .filter(|t| (t.level - level).abs() < 0.6)
            .map(|t| (t, near(&t.line, pole)))
            .filter(|(_, n)| n.d < 12.)
            .min_by(|a, b| a.1.d.total_cmp(&b.1.d));
        let (foot, dir) = match &rail {
            Some((t, n)) => {
                let d = (t.line[n.i + 1] - t.line[n.i]).unit();
                (n.q, if d.dot(h) < 0. { d * -1. } else { d })
            }
            // A bus stands beside its pole.
            None => (pole + h.normal() * 1.7, h),
        };
        let along: Vec<_> = stop.iter().flat_map(|s| &s.nodes).map(|&n| (n - pole).dot(dir)).collect();
        let end = along.iter().copied().fold(f64::NEG_INFINITY, f64::max);
        let start = along.iter().copied().fold(f64::INFINITY, f64::min);
        let front = foot + dir * if end - start >= 10. { end } else { 0. };
        let parts: &[f64] = if tram { &[9.; 4] } else { &[11., 7.] };
        let back = front - dir * parts.iter().sum::<f64>();
        let mut s = 0.;
        let cars: Vec<_> = parts
            .iter()
            .enumerate()
            .map(|(i, m)| {
                let (s0, a) = (s, back + dir * s);
                s += m;
                let (first, last) = (tram && i == 0, tram && i + 1 == parts.len());
                json!({"idx":-1,"s0":s0,"s1":s,"a":a,"b":back + dir * s,"doors":[],
                    "noseA":first,"noseB":last,"cabA":first,"cabB":last})
            })
            .collect();
        Some(json!({"kind":if tram { "tram" } else { "bus" },"ref":v.r#ref,"level":level,"side":dir.normal() * -1.,
            "sectors":[],"cars":cars,"guessed":tram && rail.is_none(),"approx":false,"narrow":false}))
    }

    /// Four coaches at each rail end of a way where no train is drawn, about where the way gets there.
    pub fn usual(&self, u: Usual) -> Vec<Value> {
        let mut taken: Vec<_> = u.shown.iter().map(|r| platform_key(r)).collect();
        let mut out = vec![];
        for e in u.ends {
            let key = platform_key(&e.r#ref);
            if e.mode != "train" || key.is_empty() || taken.contains(&key) {
                continue;
            }
            let (around, max_len) = (Some(e.at), Some(4. * COACH_M));
            let train = Train { r#ref: e.r#ref, coaches: None, sectors: vec![], approx: true, around, max_len };
            if let Some(mut t) = self.lay(train, true) {
                t["role"] = e.role.into();
                taken.push(key);
                out.push(t);
            }
        }
        out
    }
}

/// The vehicles at both ends of a change. At one track or stop only the one to board is drawn.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Change {
    alight: Berth,
    board: Berth,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Berth {
    mode: String,
    /// The station's model.
    key: Option<String>,
    uic: String,
    r#ref: String,
}
impl Change {
    pub fn shared(&self) -> bool {
        let (a, b) = (&self.alight, &self.board);
        let same = a.mode == b.mode && platform_key(&a.r#ref) == platform_key(&b.r#ref);
        same && if a.mode == "train" {
            a.key.is_some() && a.key == b.key && !a.r#ref.is_empty()
        } else {
            a.uic == b.uic
        }
    }
}

/// The lines of a ride as the planner encodes them. `straight`: the path is unknown at this end.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Ride {
    path: String,
    geometry: String,
    straight: bool,
    bearing: Option<f64>,
    arriving: bool,
    rail: bool,
}
impl Ride {
    /// Degrees from north, the way a vehicle leaves its stop or arrives there.
    pub fn heading(&self) -> Option<f64> {
        let line = |text| {
            let mut p = decode(text);
            if self.arriving {
                p.reverse();
            }
            p
        };
        let from = |a, b| crate::geo::norm(bearing(a, b) + if self.arriving { 180. } else { 0. });
        let path = if self.straight { vec![] } else { line(&self.path) };
        let mut to = None;
        let mut run = 0.;
        for w in path.windows(2) {
            let d = dist_m(w[0], w[1]);
            if d > 0. && run + d >= 40. {
                to = Some(between(w[0], w[1], (40. - run) / d));
                break;
            }
            run += d;
            to = Some(w[1]);
        }
        let apart = |a: &Place, b: &Place| dist_m(*a, *b) >= 1e-6;
        let own = to.filter(|b| apart(&path[0], b)).map(|b| from(path[0], b));
        if own.is_some() || self.rail {
            return own;
        }
        self.bearing.or_else(|| match line(&self.geometry)[..] {
            [a, b, ..] if apart(&a, &b) => Some(from(a, b)),
            _ => None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rule(question: Value) -> Value {
        let mut response: Value = serde_json::from_str(&crate::answer(&question.to_string())).unwrap();
        assert!(response.get("is").is_some(), "{response}");
        response["is"].take()
    }
    fn station(mut model: Value) -> Value {
        if model["graph"].is_null() {
            model["graph"] = json!({"nodes":[]});
        }
        model["graph"]["edges"] = json!([]);
        rule(json!({"ways":{"load":{"model":model}}}))["id"].take()
    }
    fn ask(id: &Value, what: &str, from: Value) -> Value {
        let reply = rule(json!({"ways":{"ask":{"id":id,"what":what,"from":from}}}));
        reply[if what == "usual" { "layouts" } else { "layout" }].clone()
    }

    #[test]
    fn reversed_train_keeps_coach_indices_and_door_sides() {
        let id = station(json!({
            "stops":[{"mode":"train","ref":"1","level":0,"xy":[0,0]}],
            "sectorSpans":[{"ref":"1","name":"B","a":[50,0],"b":[100,0]},{"ref":"1","name":"A","a":[0,0],"b":[50,0]}],
            "tracks":[{"line":[[-10,2],[110,2]],"level":0,"kind":"narrow_gauge","ref":"1"}]
        }));
        let coaches = json!([{"kind":"loco","sectors":["B"]},{"kind":"coach","sectors":["Sektor A"]}]);
        let layout = ask(&id, "train", json!({"ref":"Gleis 1","coaches":coaches}));
        assert_eq!((&layout["ref"], &layout["kind"]), (&json!("Gleis 1"), &json!("train")));
        assert_eq!((&layout["narrow"], &layout["guessed"]), (&json!(true), &json!(false)));
        let cars = &layout["cars"];
        assert_eq!(cars[0]["idx"], 1);
        assert_eq!(cars[0]["s1"], cars[1]["s0"]);
        assert_eq!(cars[1]["doors"], json!([]));
        assert_eq!(cars[0]["doors"][0]["sector"], "A");
        assert!(cars[0]["doors"][0]["xy"][1].as_f64().unwrap() < 0.);
    }

    #[test]
    fn drawing_without_sectors_is_bounded_and_never_trusted_for_routing() {
        let id = station(json!({
            "graph":{"nodes":[[0,2,0],[500,2,0]]},"tracks":[{"ref":"4","level":0,"line":[[0,0],[500,0]]}],
            "stops":[{"mode":"train","ref":"4","level":0,"xy":[20,2],"nodes":[0,1]}]
        }));
        assert!(ask(&id, "train", json!({"ref":"4"})).is_null());
        let near = json!({"ref":"4","approx":true,"around":[485,1],"maxLen":106});
        let layout = ask(&id, "train", near);
        assert_eq!((&layout["guessed"], &layout["approx"]), (&json!(true), &json!(true)));
        assert_eq!(layout["sectors"], json!([]));
        assert_eq!(layout["cars"][0]["idx"], 1000);
        assert_eq!(layout["cars"][3]["s1"], 494.);
        // The coaches are known, only their place is not.
        let known = json!({"ref":"4","approx":true,"coaches":[{"kind":"loco"},{"kind":"coach"},{"kind":"coach"}]});
        let cars = ask(&id, "train", known)["cars"].clone();
        assert_eq!(cars.as_array().unwrap().iter().map(|c| c["idx"].clone()).collect::<Vec<_>>(), [0, 1, 2]);
    }

    #[test]
    fn a_usual_train_stands_only_where_none_is_drawn() {
        let id = station(json!({
            "stops":[{"mode":"train","ref":"1","level":0,"xy":[0,0]},{"mode":"train","ref":"2","level":0,"xy":[0,9]}],
            "sectorSpans":[{"ref":"1","name":"A","a":[0,0],"b":[300,0]},{"ref":"2","name":"A","a":[0,9],"b":[300,9]}]
        }));
        let end = |role: &str, r: &str, mode: &str| json!({"role":role,"mode":mode,"ref":r,"at":[100,0]});
        let both = json!([end("board", "2", "train"), end("alight", "1", "train")]);
        let usual = |ends: &Value, shown: Value| {
            let all = ask(&id, "usual", json!({"ends":ends,"shown":shown}));
            all.as_array().unwrap().iter().map(|t| t["role"].as_str().unwrap().to_owned()).collect::<Vec<_>>()
        };
        assert_eq!(usual(&both, json!([])), ["board", "alight"]);
        assert_eq!(usual(&both, json!(["2A-D"])), ["alight"]);
        assert_eq!(usual(&json!([end("board", "1", "train"), end("alight", "1", "train")]), json!([])), ["board"]);
        assert!(usual(&json!([end("board", "1", "bus"), end("alight", "", "train")]), json!([])).is_empty());
        let train = &ask(&id, "usual", json!({"ends":both,"shown":[]}))[0];
        assert_eq!((&train["cars"][0]["s0"], &train["cars"][3]["s1"]), (&json!(47.), &json!(153.)));
    }

    #[test]
    fn trams_snap_to_their_rails_and_buses_stand_beside_the_pole() {
        let id = station(json!({
            "graph":{"nodes":[[-15,0,0],[15,0,0],[0,50,0]]},
            "stops":[
                {"mode":"tram","uic":"8","ref":"A","level":0,"xy":[0,0],"nodes":[0,1]},
                {"mode":"bus","uic":"8","ref":"B","level":0,"xy":[0,50],"nodes":[2]},
                {"mode":"train","uic":"8","ref":"C","level":0,"xy":[0,99]}],
            "tracks":[{"kind":"tram","level":0,"line":[[-100,3],[100,3]]},{"kind":"tram","level":-1,"line":[[-9,0],[9,0]]},
                {"kind":"rail","level":0,"line":[[-100,1],[100,1]]}]
        }));
        let stand = |kind: &str, r: &str, at: Value, heading: Value| {
            ask(&id, "vehicle", json!({"kind":kind,"uic":"8","ref":r,"at":at,"heading":heading}))
        };
        let near = |a: &Value, x: f64, y: f64| {
            let p = point(a).unwrap();
            assert!((p - Point(x, y)).len() < 1e-6, "{a} is not {x} {y}");
        };
        // To the west, against the line of the rails, up to the end of the edge.
        let tram = stand("tram", "Kante A", Value::Null, json!(265));
        let cars = tram["cars"].as_array().unwrap();
        assert_eq!((cars.len(), &tram["guessed"]), (4, &json!(false)));
        near(&cars[3]["b"], -15., 3.);
        near(&cars[0]["a"], 21., 3.);
        near(&tram["side"], 0., 1.);
        assert_eq!(
            (&cars[0]["noseA"], &cars[3]["noseB"], &cars[1]["noseA"]),
            (&json!(true), &json!(true), &json!(false))
        );
        let bus = stand("bus", "B", Value::Null, json!(0));
        near(&bus["cars"][1]["b"], -1.7, 50.);
        near(&bus["cars"][0]["a"], -1.7, 32.);
        // Without its name the nearest stop is taken, never a rail platform. A stop nobody mapped is where the timetable has it.
        near(&stand("bus", "", json!([1, 90]), json!(0))["cars"][1]["b"], -1.7, 50.);
        let other = json!({"kind":"tram","uic":"9","ref":"","at":[0,200],"heading":90});
        assert_eq!(ask(&id, "vehicle", other)["guessed"], true);
        assert!(stand("bus", "B", Value::Null, Value::Null).is_null());
        assert!(ask(&id, "vehicle", json!({"kind":"bus","uic":"9","ref":"","heading":90})).is_null());
    }

    #[test]
    fn a_vehicle_faces_along_its_path_or_what_else_is_known() {
        let line = |points: &[[f64; 2]]| crate::geo::encode(&points.iter().map(|&p| p.into()).collect::<Vec<_>>());
        // North for 100 m, then east.
        let path = line(&[[47., 8.], [47.0009, 8.], [47.0009, 8.01]]);
        let geometry = line(&[[47., 8.], [47., 8.01], [46., 8.01]]);
        let ask = |straight: bool, arriving: bool, rail: bool, bearing: Value| {
            let q = json!({"path":path,"geometry":geometry,"straight":straight,"arriving":arriving,"rail":rail,"bearing":bearing});
            rule(json!({"station":{"heading":q}})).as_f64()
        };
        let is = |got: Option<f64>, want: f64| assert!((got.unwrap() - want).abs() < 0.1, "{got:?} is not {want}");
        is(ask(false, false, true, json!(12)), 0.);
        is(ask(false, true, true, Value::Null), 90.);
        assert!(ask(true, false, true, json!(12)).is_none());
        is(ask(true, false, false, json!(12)), 12.);
        is(ask(true, false, false, Value::Null), 90.);
        is(ask(true, true, false, Value::Null), 180.);
        // Only the first 40 m count: 30 m to the east and 10 to the north.
        let bend = line(&[[47., 8.], [47., 8.0004], [47.005, 8.0004]]);
        let q = json!({"path":bend,"geometry":"","straight":false,"arriving":false,"rail":true});
        let got = rule(json!({"station":{"heading":q}})).as_f64().unwrap();
        assert!((got - 71.6).abs() < 1., "{got}");
        assert!(rule(
            json!({"station":{"heading":{"path":"","geometry":"","straight":false,"arriving":true,"rail":false}}})
        )
        .is_null());
    }

    #[test]
    fn one_track_is_drawn_with_one_vehicle() {
        let shared = |a: [&str; 4], b: [&str; 4]| {
            let end = |[mode, key, uic, r]: [&str; 4]| json!({"mode":mode,"key":(!key.is_empty()).then_some(key),"uic":uic,"ref":r});
            rule(json!({"station":{"shared":{"alight":end(a),"board":end(b)}}}))
        };
        assert_eq!(shared(["train", "bern", "1", "7"], ["train", "bern", "2", "7A-D"]), true);
        assert_eq!(shared(["train", "", "1", "7"], ["train", "", "1", "7"]), false);
        assert_eq!(shared(["train", "bern", "1", ""], ["train", "bern", "1", ""]), false);
        assert_eq!(shared(["bus", "", "1", ""], ["bus", "bern", "1", ""]), true);
        assert_eq!(shared(["bus", "", "1", "A"], ["tram", "", "1", "A"]), false);
    }
}
