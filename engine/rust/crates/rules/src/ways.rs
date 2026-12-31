//! Only public models survive a query. Coordinates, journey times and
//! preferences live just for the call. A handle stays valid until the app ends.
mod doors;
mod library;
mod ride;
mod transfer;
use kante_ways::{Change, Prefs, Quay, Station};
pub(super) use library::{get, Load, Model, Record};
use serde::Deserialize;
use serde_json::{json, Value};
pub(crate) use transfer::Reroute;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Path(transfer::Path),
    Reroute(transfer::Reroute),
    Indoor(transfer::Indoor),
    Change(Change),
    Ride(ride::Rides),
    Revision {
        was: Box<Quay>,
        now: Box<Quay>,
    },
    Load(Box<library::Load>),
    Ask {
        id: u64,
        what: String,
        #[serde(default)]
        from: Value,
        #[serde(default)]
        to: Value,
        #[serde(default)]
        prefs: Prefs,
    },
}

#[derive(Deserialize)]
struct Place {
    xy: Option<[f64; 2]>,
    number: f64,
}

/// The surveyed floors of places whose floors are known by their numbers.
fn floors(station: &Station, places: Value) -> Result<Value, String> {
    let places: Vec<Place> = read(places)?;
    Ok(places.iter().map(|p| station.floor_of(p.number, p.xy.map(|[x, y]| [x, y, 0.]))).collect())
}

fn read<T: serde::de::DeserializeOwned>(v: Value) -> Result<T, String> {
    T::deserialize(v).map_err(|e| e.to_string())
}

pub fn answer(q: Question) -> Result<Value, String> {
    match q {
        Question::Path(p) => Ok(json!(p.choice())),
        Question::Reroute(r) => Ok(r.request()),
        Question::Indoor(i) => Ok(i.next()),
        Question::Change(c) => Ok(super::json(c.timing())),
        Question::Ride(r) => Ok(r.plans()),
        Question::Revision { was, now } => Ok(json!(now.revision(&was))),
        Question::Load(station) => station.open(),
        Question::Ask { id, what, from, to, prefs } => {
            let model = get(id).ok_or("unknown station")?;
            let station = &model.graph;
            Ok(match what.as_str() {
                // A walk is a route with its line on the floors; who compares many needs only the route.
                "route" | "walk" => match model.route(&what, &from, &to, &prefs) {
                    Ok(r) => json!({"route":r}),
                    Err(reason) => json!({"fail":reason}),
                },
                "doors" => doors::answer(station, &from, &to, &prefs),
                "boarding" => json!({"stop":station.boarding(&from)}),
                "entrance" => {
                    let (entrance, node) = station.entrance_at(&from, &prefs.day).unzip();
                    json!({"entrance":entrance,"node":node})
                }
                "access" => json!({"access":station.access(&from,&prefs.day)}),
                "path" => json!({"level":station.on_path(&from,&prefs.day)}),
                "hall" => json!({"level":station.in_hall(&from,&prefs.day)}),
                "section" => json!({"shown":station.is_section(&from,&to,&prefs)}),
                "resolve" => json!({"ends":station.resolve(&from,&prefs.day)}),
                "sectors" => json!({"times":station.sector_times(&from,&to,&prefs)}),
                "floors" => json!({"floors":floors(station,from)?}),
                "closures" => json!({"closures":model.closures(&prefs.day)}),
                "train" => json!({"layout":model.berths.train(read(from)?)}),
                "vehicle" => json!({"layout":model.berths.vehicle(&read(from)?)}),
                "usual" => json!({"layouts":model.berths.usual(read(from)?)}),
                _ => return Err("unknown station question".into()),
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(q: Value) -> Value {
        door("ways", q)
    }
    fn ask_station(q: Value) -> Value {
        door("station", q)
    }
    fn door(rule: &str, q: Value) -> Value {
        let text = crate::answer(&json!({rule:q}).to_string());
        let reply: Value = serde_json::from_str(&text).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    #[test]
    fn partial_routes_and_unreported_barriers_do_not_replace_directions() {
        let path = |blocked, same, points, relaxed, notice| {
            ask(json!({"path": {
                "blocked":blocked,"same":same,"points":points,"relaxed":relaxed,"withNotice":notice
            }}))
        };
        assert_eq!(path(true, false, 2, true, true), "closed");
        assert_eq!(path(false, false, 2, true, false), "warning");
        assert_eq!(path(false, false, 2, true, true), "walk");
        assert_eq!(path(false, true, 2, false, false), "empty");
        assert_eq!(path(false, false, 1, false, false), "empty");
        assert_eq!(path(false, false, 2, false, false), "walk");
    }

    #[test]
    fn rerouting_reserves_margin_only_for_changes_and_counts_inside_once() {
        let window = |change, last, dep: Option<f64>| {
            ask(json!({"reroute":{
                "change":change,"finalWalk":last,"departureS":dep,"nowS":100.5,"marginS":60
            }}))
        };
        assert_eq!(window(false, false, Some(200.)), json!({"time":100,"limitS":100}));
        assert_eq!(window(true, false, Some(200.))["limitS"], 40);
        assert_eq!(window(true, false, Some(101.))["limitS"], 0);
        assert!(window(false, true, Some(200.))["limitS"].is_null());
        assert!(window(true, false, None)["limitS"].is_null());
        let link = ask(json!({"reroute":{"change":true,"nowS":100,"departureS":400,"marginS":30,"insideS":85}}));
        assert_eq!(link["limitS"], 185);
    }

    #[test]
    fn indoor_rerouting_distinguishes_drift_stairs_and_arrival() {
        let mut m = json!({"now":100., "joined":false, "remainingM":60., "platformGoal":true,
            "onGoal":false,"startsOnGoal":false,"otherStairs":false,"recent":0});
        let next = |m: &Value| ask(json!({"indoor":m}));
        assert_eq!(next(&m), json!({"action":"wait","offSince":100.}));
        m["offSince"] = json!(98.);
        m["joined"] = json!(true);
        assert_eq!(next(&m)["action"], "on");
        m["sigma"] = json!(5.);
        assert_eq!(next(&m)["action"], "route");
        m["sigma"] = json!(12.);
        assert_eq!(next(&m)["action"], "on");
        m["otherStairs"] = json!(true);
        assert_eq!(next(&m)["action"], "route");
        m["recent"] = json!(4);
        assert_eq!(next(&m)["action"], "on");
        m["now"] = json!(125.);
        assert_eq!(next(&m)["action"], "route");
        m["remainingM"] = json!(12.);
        m["endM"] = json!(40.);
        assert_eq!(next(&m)["action"], "route");
        m["onGoal"] = json!(true);
        assert_eq!(next(&m), json!({"action":"on"}));
        m["onGoal"] = json!(false);
        m["sigma"] = Value::Null;
        assert_eq!(next(&m), json!({"action":"on"}));
        m["endM"] = Value::Null;
        assert_eq!(next(&m)["action"], "route");
    }

    #[test]
    fn platform_revision_wire_values() {
        for (label, expected) in [("6", "same"), ("6B", "refresh"), ("3", "platform")] {
            assert_eq!(ask(json!({"revision":{"was":{"label":"6"},"now":{"label":label}}})), expected);
        }
    }

    const DATA: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data/stations3d");
    fn text(name: &str) -> String {
        std::fs::read_to_string(format!("{DATA}/{name}")).unwrap()
    }

    #[test]
    fn a_handle_outlives_many_other_stations() {
        let file = text("zurich.js");
        let model = kante_ways::file::payload(&file).and_then(|v| kante_ways::file::model(v, "zurich")).unwrap();
        let direct = Station::new(&model).unwrap();
        let id = ask(json!({"load":{"model":file}}))["id"].clone();
        let from = json!({"stop":{"ref":"41/42","at":[95.27,91.37]}});
        let to = json!({"stop":{"ref":"14","at":[-61.62,125.39]}});
        let walk = |step_free| json!({"ask":{"id":id,"what":"route","from":from,"to":to,"prefs":{"stepFree":step_free,"day":"2026-12-28"}}});
        let compare = || {
            for step_free in [false, true] {
                let prefs = Prefs { step_free, day: "2026-12-28".into(), ..Default::default() };
                let route = direct.route(&from, &to, &prefs).unwrap();
                let answer = ask(walk(step_free));
                assert_eq!(route.seconds, if step_free { 252 } else { 191 });
                assert_eq!(answer["route"]["seconds"], route.seconds);
                assert_eq!(answer["route"]["nodes"], json!(route.nodes));
            }
        };
        compare();
        for i in 0..6 {
            ask(json!({"load":{"model":{"name":format!("other {i}"),"graph":{"nodes":[],"edges":[]}}}}));
        }
        // It is read anew, and still is the station the host knows by this number.
        compare();
        assert_eq!(ask(json!({"load":{"model":model}}))["id"], id, "text and record are one station");
        let wrong = crate::answer(&json!({"ways":{"ask":{"id":1u64<<40,"what":"route"}}}).to_string());
        assert!(wrong.contains("wrong"));
    }

    #[test]
    fn a_compact_layout_is_opened_with_its_drawing() {
        let pack = text("layouts/85030.json");
        let id = ask(json!({"load":{"layout":pack,"key":"8503016"}}))["id"].clone();
        let (model, solid) = get(id.as_u64().unwrap()).unwrap().records();
        assert_eq!(model["key"], "rail-8503016");
        assert_eq!(solid.as_ref().unwrap()["street"], 430.5);
        let file = ask_station(json!({"file":{"kind":"layout","key":"8503016","text":pack}}));
        assert_eq!((&file["model"], &file["solid"]), (&model, solid.as_ref().unwrap()));
        let again = json!({"load":{"model":file["model"],"solid":file["solid"]}});
        assert_eq!(ask(again)["id"], id, "the records are the same station");
        assert_eq!(ask_station(json!({"open":{"layout":pack,"key":"8503016"}})), id);
        let bern = json!({"model":text("bern.js"),"solid":text("bern.solid.js")});
        assert_eq!(ask_station(json!({"open":bern})), ask(json!({"load":bern}))["id"]);
    }

    #[test]
    fn a_walk_is_laid_on_the_floors_from_the_published_files() {
        let id = ask(json!({"load":{"model":text("bern.js"),"solid":text("bern.solid.js")}}))["id"].clone();
        let go = |what| {
            ask(json!({"ask":{"id":id,"what":what,"from":{"stop":{"uic":"8507000","ref":"3"}},
                "to":{"stop":{"uic":"8507000","ref":"10"}},"prefs":{"day":"2026-12-28"}}}))["route"]
                .clone()
        };
        let (plain, laid) = (go("route"), go("walk"));
        assert!(plain["shape"].is_null() && laid["shape"]["pts"].as_array().unwrap().len() > 2);
        assert_eq!((&plain["seconds"], &plain["nodes"]), (&laid["seconds"], &laid["nodes"]));
    }

    #[test]
    fn the_best_door_of_each_coach_is_the_one_with_the_shortest_walk() {
        let id = ask(json!({"load":{"model":text("bern.js")}}))["id"].clone();
        let go = |what: &str, from: &Value, to: &Value, prefs: &Value| {
            ask(json!({"ask":{"id":id,"what":what,"from":from,"to":to,"prefs":prefs}}))
        };
        let day = json!({"day":"2026-12-28"});
        let train = |r: &str| {
            let coaches: Vec<_> = ["A", "B", "C"].iter().map(|s| json!({"kind":"coach","sectors":[s]})).collect();
            let layout =
                go("train", &json!({"ref":r,"coaches":coaches,"sectors":[]}), &Value::Null, &day)["layout"].clone();
            let doors: Vec<_> = layout["cars"].as_array().unwrap().iter().map(|c| c["doors"].clone()).collect();
            assert!(doors.len() == 3 && doors.iter().all(|d| !d.as_array().unwrap().is_empty()), "{layout}");
            json!({"stop":{"uic":"8507000","ref":r},"doors":doors})
        };
        let at = |t: &Value, c: usize, d: usize| {
            let door = &t["doors"][c][d];
            json!({"stop":{"uic":"8507000","ref":t["stop"]["ref"],"at":door["xy"],"sector":door["sector"]}})
        };
        let count = |t: &Value, c: usize| t["doors"][c].as_array().unwrap().len();
        let (three, ten) = (train("3"), train("10"));
        let found = go("doors", &three, &ten, &day);
        let mut least = (f64::INFINITY, json!(null));
        for a in 0..3 {
            for b in 0..3 {
                let pairs = (0..count(&three, a)).flat_map(|i| (0..count(&ten, b)).map(move |j| (i, j)));
                let each = pairs.map(|(i, j)| {
                    go("route", &at(&three, a, i), &at(&ten, b, j), &day)["route"]["seconds"].as_f64().unwrap()
                });
                let shortest = each.fold(f64::INFINITY, f64::min);
                let walk = &found["walks"][a][b];
                assert_eq!((walk["seconds"].as_f64(), walk["rank"].as_f64()), (Some(shortest), Some(shortest)));
                let [i, j] = ["from", "to"].map(|k| walk[k].as_u64().unwrap() as usize);
                let taken = go("route", &at(&three, a, i), &at(&ten, b, j), &day);
                assert_eq!(taken["route"]["seconds"].as_f64(), Some(shortest));
                if shortest < least.0 {
                    least = (shortest, json!([a, b]));
                }
            }
        }
        assert_eq!(found["best"], least.1);

        // From any other place there is one row. A train without doors, or that is not there, has no walk.
        let from = json!({"entrance":"Bahnhofplatz (main hall)"});
        let mut far = ten.clone();
        far["exact"] = json!(true);
        far["doors"][1] = json!([]);
        far["doors"][2] = json!([{"xy":[5000,5000],"sector":"C"}]);
        let found = go("doors", &from, &far, &day);
        assert_eq!(found["best"], json!([0, 0]));
        assert!(found["walks"][0][1].is_null() && found["walks"][0][2].is_null());
        far["stop"] = json!({"uic":"8507000","ref":"no such platform"});
        let found = go("doors", &from, &far, &day);
        assert_eq!(found, json!({"walks":[[null,null,null]],"best":null}));
    }

    #[test]
    fn a_door_reached_against_a_preference_comes_last() {
        // Straight on by stairs to one coach. The long way round to the other has none.
        let stop = |r: &str, node: usize| json!({"uic":"8500001","ref":r,"level":0,"node":node});
        let sector = |r: &str, node: usize| json!({"ref":r,"name":"A","node":node});
        let model = json!({"name":"D","levels":[{"id":0,"z":0}],
            "graph":{"nodes":[[0,0,0],[20,0,0],[300,0,0]],
                "edges":[{"a":0,"b":1,"kind":"stairs"},{"a":0,"b":2,"kind":"walk"}]},
            "stops":[stop("1", 1), stop("2", 2)],"sectors":[sector("1", 1), sector("2", 2)]});
        let id = ask(json!({"load":{"model":model}}))["id"].clone();
        let seconds = |r: &str, step_free: bool| {
            let end = json!({"stop":{"uic":"8500001","ref":r},"doors":[[{"xy":[0,900],"sector":"A"}]]});
            let q = json!({"id":id,"what":"doors","from":{"node":0},"to":end,"prefs":{"stepFree":step_free}});
            ask(json!({"ask":q}))["walks"][0][0].clone()
        };
        let (near, far) = (seconds("1", true), seconds("2", true));
        assert!(near["seconds"].as_f64() < far["seconds"].as_f64(), "{near} {far}");
        assert_eq!(near["rank"].as_f64().unwrap(), near["seconds"].as_f64().unwrap() + 100_000.);
        assert_eq!(far["rank"], far["seconds"].as_f64().unwrap());
        assert_eq!(seconds("1", false)["rank"], near["seconds"].as_f64().unwrap());
    }

    #[test]
    fn a_timed_walk_needs_proof_that_the_explorer_does_not() {
        let model = json!({"name":"X","levels":[{"id":0,"z":0}],"graph":{"nodes":[[0,0,0],[30,0,0],[60,0,0]],
            "edges":[{"a":0,"b":1,"kind":"walk"},{"a":1,"b":2,"kind":"walk"}]},
            "stops":[{"uic":"8500001","ref":"1","level":0,"node":0,"at":[0,0]},
                {"uic":"8500001","ref":"","level":0,"node":2,"at":[60,0]}]});
        let id = ask(json!({"load":{"model":model}}))["id"].clone();
        let found = |from: Value, to: Value, timed: bool| {
            let q = json!({"ask":{"id":id,"what":"route","from":from,"to":to,"prefs":{"timed":timed}}});
            !ask(q)["route"].is_null()
        };
        let stop = |uic: &str, r: &str| json!({"stop":{"uic":uic,"ref":r}});
        let bay = |x: f64, tolerance: f64| json!({"xy":[x,0],"uic":"8500001","tolerance":tolerance});
        let street = json!({"xy":[30,5]});
        assert!(found(stop("8500001", "1"), street.clone(), true));
        // Another station's platform 1 leads somewhere in the explorer only.
        assert!(
            found(stop("8500009", "1"), street.clone(), false) && !found(stop("8500009", "1"), street.clone(), true)
        );
        // A platform the model does not have is where the train stands. The position alone can be the station's.
        let mut lost = json!({"stop":{"uic":"8500001","ref":"9"},"xy":[55,5]});
        assert!(!found(lost.clone(), stop("8500001", "1"), true));
        lost["stop"]["at"] = json!([55, 5]);
        assert!(found(lost, stop("8500001", "1"), true));
        assert!(!found(stop("8500001", "9"), stop("8500001", "1"), true));
        for timed in [false, true] {
            assert!(found(street.clone(), bay(62., 3.), timed));
            assert!(!found(street.clone(), bay(62., 0.25), timed));
            assert!(!found(street.clone(), bay(30., 3.), timed), "a bay is not the nearest pavement");
        }
        let strict = json!({"xy":[30,1],"level":0,"within":2});
        assert!(found(strict.clone(), stop("8500001", "1"), true));
        assert!(!found(json!({"xy":[30,3],"level":0,"within":2}), stop("8500001", "1"), true));
    }

    #[test]
    fn closures_count_from_the_first_day_and_not_on_the_last() {
        let shut = json!({"from":"2026-12-01","until":"2026-12-14"});
        let model = json!({"graph":{"nodes":[[0,0,0],[9,0,0]],"edges":[{"a":0,"b":1,"closed":shut}]},
            "stops":[{"ref":"1","closed":{}},{"ref":"2","closed":shut}],"entrances":[{"closed":{"until":"2026-12-01"}}],
            "notices":[{"text":"always"},{"text":"","from":"2026-12-01"},{"text":"works","from":"2026-12-01","until":"2026-12-14"}]});
        let id = ask(json!({"load":{"model":model}}))["id"].clone();
        let on = |day: &str| {
            let c = ask(json!({"ask":{"id":id,"what":"closures","prefs":{"day":day}}}))["closures"].clone();
            let texts: Vec<_> = c["notices"].as_array().unwrap().iter().map(|n| n["text"].clone()).collect();
            (c["stops"].clone(), c["entrances"].clone(), c["edges"].clone(), json!(texts))
        };
        let (none, first) = (json!([]), json!([0]));
        assert_eq!(on("2026-11-30"), (first.clone(), first.clone(), none.clone(), json!(["always"])));
        for day in ["2026-12-01", "2026-12-13"] {
            assert_eq!(on(day), (json!([0, 1]), none.clone(), first.clone(), json!(["always", "works"])));
        }
        assert_eq!(on("2026-12-14"), (first, none.clone(), none, json!(["always"])));
    }

    #[test]
    fn numbers_of_floors_come_back_for_each_place() {
        let id = ask(json!({"load":{"model":text("langenthal.js")}}))["id"].clone();
        let floors = |places: Value| ask(json!({"ask":{"id":id,"what":"floors","from":places}}))["floors"].clone();
        assert_eq!(floors(json!([{"number":0},{"number":-1},{"xy":[0,0],"number":0.5}]))[1], Value::Null);
        let id = ask(json!({"load":{"model":text("zurich.js")}}))["id"].clone();
        let r = ask(json!({"ask":{"id":id,"what":"floors","from":[{"number":-4},{"number":-3.5},{"number":-2}]}}));
        assert_eq!(r["floors"], json!([-5., -4.5, null]));
    }
}
