use super::*;
use crate::own::motion::HopMotion;
use crate::vehicle_map::{body, run};
use base64::{engine::general_purpose::STANDARD, Engine};
fn data(name: &str) -> String {
    STANDARD.encode(std::fs::read(format!("../../../../apps/ios/Santiago/Resources/Data/Map/{name}.bin")).unwrap())
}
fn fixture(name: &str) -> Value {
    serde_json::from_slice(&std::fs::read(format!("../../../../apps/ios/SantiagoTests/Fixtures/{name}.json")).unwrap())
        .unwrap()
}
fn world() -> &'static Graph {
    static GRAPH: LazyLock<Graph> = LazyLock::new(|| Graph::load(vec![data("rails")]).unwrap());
    &GRAPH
}
#[test]
fn swiss_routes_preserve_distance_and_stay_on_tracks() {
    let g = world();
    let routes = fixture("track-ways");
    assert!(routes.as_array().unwrap().len() >= 35);
    for w in routes.as_array().unwrap() {
        let line = Line::measured(
            crate::geo::decode(w["path"].as_str().unwrap()).iter().map(|p| Point(p.lon, p.lat)).collect(),
        );
        let mode = w["mode"].as_i64().unwrap() as i32;
        let matched = g.match_line(&line, mode, None).unwrap_or_else(|| panic!("{}", w["name"]));
        assert!((matched.len() - line.len()).abs() < 0.01);
        assert!(matched.cum.windows(2).all(|d| d[1] > d[0]), "{}", w["name"]);
        let actual = Line::measured(matched.pts);
        let mut off = 0;
        let mut n = 0;
        let mut d = 0.;
        while d < actual.len() - 0.005 {
            let a = actual.at(d);
            let dir = a.local(actual.at(d + 0.005)).unit();
            if !g.near(a, 1.6).iter().any(|p| p.toward.dot(dir).abs() > 0.985) {
                off += 1
            }
            n += 1;
            d += 0.005f64.max(actual.len() / 800.);
        }
        assert!(off * 50 <= n, "{} {off}/{n}", w["name"]);
    }
}
#[test]
fn bern_platforms_join_across_switches() {
    let g = world();
    let f = fixture("bern-rides");
    let platforms = Platforms::load(data("platform-tracks"), Some(g.count()), Some(g.ids.len())).unwrap();
    for p in [&Platforms::default(), &platforms] {
        let mut session = Session::default();
        let mut joined = 0;
        for r in f["rides"].as_array().unwrap() {
            let way = |k: &str| {
                r[k]["path"]
                    .as_u64()
                    .map(|i| json!({"text":f["ways"][i as usize],"start":r[k]["start"],"end":r[k]["end"]}))
            };
            let stop = |k: &str| Point(r[k][1].as_f64().unwrap(), r[k][0].as_f64().unwrap());
            let standing = stop("from") == stop("to");
            let v:Vehicle=serde_json::from_value(json!({"mode":1,"from":stop("from"),"to":stop("to"),"standing":standing,"behind":way("behind"),"way":way("way"),"onward":way("onward")})).unwrap();
            let out = session.vehicle(g, p, &v, 1);
            let mut meet = |a: Option<&ways::Laid>, b: Option<&ways::Laid>, k: &str, j: &str| {
                if let (Some(a), Some(b)) = (a, b) {
                    if r[k]["end"] == 1 && r[j]["start"] == 0 {
                        let gap = a.line.pts.last().unwrap().distance(b.line.pts[0]);
                        assert!(gap < 0.5, "{} gap {gap}", r["name"]);
                        joined += 1;
                    }
                }
            };
            if standing {
                meet(out.behind.as_ref(), out.onward.as_ref(), "behind", "onward")
            } else {
                meet(out.behind.as_ref(), out.way.as_ref(), "behind", "way");
                meet(out.way.as_ref(), out.onward.as_ref(), "way", "onward")
            }
        }
        assert!(joined > 100, "{joined}");
    }
}

fn ask(request: Value) -> Value {
    let s = crate::answer(&json!({"railway":request}).to_string());
    let response: Value = serde_json::from_str(&s).unwrap();
    assert!(response.get("wrong").is_none(), "{response}");
    response["is"].clone()
}
#[test]
fn graph_lifetime_profiles_and_hop_batches() {
    let file = data("rails");
    let info = ask(json!({"open":{"files":[file],"ids":false}}));
    let id = &info["id"];
    assert!(info["count"].as_u64().unwrap() > 50000);
    let speeds = ask(json!({"speeds":{"file":data("rail-speeds"),"points":info["points"]}}));
    let platforms =
        ask(json!({"platforms":{"file":data("platform-tracks"),"points":info["points"],"lines":info["count"]}}));
    let session = ask(json!({"session":{}}));
    let f = fixture("bern-rides");
    let v = json!({"mode":1,"standing":false,"from":[7.44,46.95],"to":[7.48,46.94],"way":{"text":f["ways"][0],"start":0,"end":1}});
    let laid = ask(json!({"vehicles":{"id":id,"platforms":platforms,"session":session,"turn":1,"hops":[v,v]}}));
    assert_eq!(laid[0], laid[1]);
    assert_eq!(ask(json!({"count":session})), 1);
    // The S6 comes up out of its tunnel at Stadelhofen: a host registers the way with these.
    let s6 = r"}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@";
    let v = json!({"mode":1,"standing":false,"from":[8.5487,47.3661],"to":[8.5391,47.3679],"way":{"text":s6,"start":0,"end":1}});
    let up = &ask(json!({"vehicles":{"id":id,"session":session,"turn":1,"hops":[v]}}))[0]["way"];
    let levels = |v: &Value| v.as_array().unwrap().iter().map(|l| l.as_u64().unwrap()).collect::<Vec<_>>();
    let way = levels(&up["tunnel"]);
    assert_eq!(way.len(), up["pts"].as_array().unwrap().len());
    assert!(way.contains(&1) && way.contains(&0), "{way:?}");
    // So does the line of a journey on it, between two stops.
    let sent: Vec<_> = crate::geo::decode(s6).iter().map(|p| [p.lon, p.lat]).collect();
    let stops = json!([[0, sent[0]], [sent.len() - 1, sent[sent.len() - 1]]]);
    let line = &ask(json!({"rides":{"id":id,"platforms":platforms,"rides":[{"pts":sent,"stops":stops,"mode":1}]}}))[0];
    let under = levels(&line["tunnel"]);
    assert_eq!(under.len(), line["pts"].as_array().unwrap().len());
    assert!(under.contains(&1) && under.contains(&0), "{under:?}");
    for (k, end) in ["start", "end"].iter().enumerate() {
        let rest = levels(&up["beyond"]["levels"][k]);
        assert_eq!(rest.len(), up["beyond"][end].as_array().unwrap().len());
        let near = [rest[0], rest[rest.len() - 1]][1 - k];
        assert_eq!(near == 1, [way[0], way[way.len() - 1]][k] == 1, "{end}: {rest:?}, {way:?}");
    }
    assert_eq!(ask(json!({"keep":{"id":session,"since":2}})), 0);
    let line = &laid[0]["way"];
    let profiles = ask(json!({"surveys":{"id":id,"speeds":speeds,"lines":[line,line],"step":40}}));
    assert_eq!(profiles[0], profiles[1]);
    let limits = profiles[0]["limits"].as_array().unwrap();
    assert!(limits.iter().any(|s| s.as_u64().unwrap() > 0));
    let sampled = ask(json!({"profile":{"id":id,"mode":1,"line":line,"step":40}}));
    assert_eq!(profiles[0]["sea"], sampled["sea"]);
    assert_eq!(sampled["points"].as_array().unwrap().len(), limits.len());
    let station = json!([8.5387597, 47.3788226]);
    let a = json!({"mode":1,"trip":"a","from":station,"to":station,"standing":true,"dep":200,"arr":240});
    let mut b = a.clone();
    b["trip"] = json!("b");
    let assigned = ask(json!({"assign":{"session":session,"platforms":platforms,"turn":2,"hops":[b,a]}}));
    assert_eq!(assigned[0]["sides"], json!([1, 1]));
    assert_eq!(assigned[1]["sides"], json!([0, 0]));
    for key in [id, &speeds, &platforms, &session] {
        assert_eq!(ask(json!({"release":key})), true);
    }
    assert!(ask(json!({"near":{"id":id,"point":station,"room":10}})).is_null());
}
#[test]
fn buffer_gap_and_railway_crossing() {
    use survey::{Course, Sample};
    let point = |x, y| Sample(7440000 + x, 46950000 + y, 10000);
    let a = point(-4000, 0);
    let b = point(650, 0);
    let line = [a.point(), point(0, 0).point()];
    let buffer = Graph::index(vec![a, b], vec![(0, 0, 0)]).unwrap();
    let rest = buffer.beyond(&line);
    assert!((rest.ends.unwrap() - 49.3).abs() < 1.);
    assert_eq!(rest.pts[0], line[1]);
    assert!(rest.tunnel.unwrap().iter().all(|&l| l == 0));
    let gap = Graph::index(vec![a, b, point(660, 0), point(4000, 0)], vec![(0, 0, 0), (1, 0, 2)]).unwrap();
    assert_eq!(gap.beyond(&line).ends, None);
    let crossing = Graph::index(
        vec![a, b, b, point(4000, 0), b, point(4000, 500), point(-4000, -500), b, b, point(4000, 0)],
        vec![(0, 0, 0), (1, 0, 2), (2, 0, 4), (3, 0, 6), (4, survey::ROPE, 8)],
    )
    .unwrap();
    let exits = crossing.exits(Course { line: 0, back: false }, false);
    assert_eq!(exits.len(), 2);
    assert_eq!(exits[0].1, 0.);
    assert_eq!(exits[1].1, 100.);
    let [behind, ahead] = crossing.trace(line[1], Point(1., 0.), 500.).unwrap();
    assert_eq!(behind.last().unwrap()[0], a.point().0);
    assert_eq!(ahead.last().unwrap()[1], a.point().1);
    assert_eq!(ahead.last().unwrap()[0], point(4000, 0).point().0);
}

#[test]
fn remembered_join_survives_the_previous_hop() {
    let at = |x, y| survey::Sample(7440000 + x, 46950000 + y, 10000);
    let g = Graph::index(vec![at(-1300, 0), at(79000, 0), at(-1300, 36), at(79000, 36)], vec![(0, 0, 0), (1, 0, 2)])
        .unwrap();
    let way = |text, x, end, y| Way {
        text: String::from(text),
        start: 0.,
        end: 1.,
        fixed: false,
        line: Some(Line::measured(vec![at(x, y).point(), at((x + end) / 2, y).point(), at(end, y).point()])),
    };
    let a = way("a", 0, 13200, 0);
    let b = way("b", 13200, 18500, 36);
    let mut state = Session::default();
    let (alone, _) = state.path(&g, &b, 2, 1, None);
    assert!(alone.pts[0].distance(at(13200, 36).point()) < 0.5);
    let (first, _) = state.path(&g, &a, 2, 2, None);
    let (joined, start) = state.path(&g, &b, 2, 2, Some(first.pts.last().copied()));
    assert!(joined.pts[0].distance(at(13200, 0).point()) < 0.5);
    let (after, later) = state.path(&g, &b, 2, 3, None);
    assert_eq!(after.pts, joined.pts);
    assert_eq!(later, start);
    assert!(later.is_some());
    assert_eq!(state.keep(3, None), 2);
}

#[test]
fn preserve_passing_loops_and_unsurveyed_berths() {
    let session = ask(json!({"session":{}}));
    let assigned = ask(json!({"assign":{"session":session,"turn":1,"hops":[
        {"mode":1,"trip":"t","from":[7,47],"to":[7,47],"standing":true,"dep":10,"arr":30,"sides":[1,1]}]}}));
    assert_eq!(assigned[0]["sides"], json!([1, 1]));
    assert_eq!(ask(json!({"release":session})), true);
    let mut state = Session::default();
    for y in [47., 47.00004] {
        let v: Vehicle = serde_json::from_value(json!({
            "mode":6,"standing":true,"from":[7,47],"to":[7,47],"point":[7,47],
            "onward":{"text":"loop","start":0,"end":1,"line":{"pts":[[7,y],[7.01,y]]},"fixed":true}
        }))
        .unwrap();
        let result = json!(state.vehicle(world(), &Platforms::default(), &v, 1));
        assert_eq!(result["point"], json!([7.0, y]));
        assert!(result["onward"].is_null());
    }
}

#[test]
fn reject_truncated_surveys_and_tables_from_a_different_survey() {
    let bytes = STANDARD.decode(data("rails")).unwrap();
    for cut in [0, 100_000, bytes.len() - 4] {
        assert!(Graph::load(vec![STANDARD.encode(&bytes[..cut])]).is_none());
    }
    let wrong_count = world().count() + 1;
    assert!(survey::speeds(data("rail-speeds"), wrong_count).is_none());
    assert!(Platforms::load(data("platform-tracks"), Some(wrong_count), None).is_none());
}

/// Rows as a host sends them, of all rides through Bern in one answer.
fn answer_of(f: &Value) -> Vec<Value> {
    let rides = f["rides"].as_array().unwrap();
    let way =
        |w: &Value| w["path"].as_u64().map(|i| json!({"path":f["ways"][i as usize],"start":w["start"],"end":w["end"]}));
    rides
        .iter()
        .enumerate()
        .map(|(i, r)| {
            let onward = way(&r["onward"]).map(|w| json!({"dep":200,"way":w}));
            json!({"id":format!("{i}|2026-12-31"),"mode":1,"from":r["from"],"to":r["to"],"point":r["from"],"dep":100,"arr":160,
                "t":130,"anchor":[130,0.5],"behind":way(&r["behind"]),"way":way(&r["way"]),"onward":onward})
        })
        .collect()
}
fn opened() -> [Value; 3] {
    let got = ask(json!({"load":{"rails":data("rails"),"platforms":data("platform-tracks")}}));
    // (read again, it goes on with what was laid; and without the platforms' file it is there as well)
    let again = ask(json!({"load":{"rails":data("rails"),"platforms":"","session":got["session"]}}));
    assert!(again["session"] == got["session"] && again["platforms"].is_null() && again["id"] != got["id"]);
    ask(json!({"release":again["id"]}));
    assert!(ask(json!({"load":{"rails":"bm9uZQ=="}})).is_null());
    [got["id"].clone(), got["session"].clone(), got["platforms"].clone()]
}
fn map(request: Value) -> Value {
    of("vehicle-map", request)
}
fn own(request: Value) -> Value {
    of("own", request)
}
fn of(rule: &str, request: Value) -> Value {
    let s = crate::answer(&json!({rule:request}).to_string());
    let response: Value = serde_json::from_str(&s).unwrap();
    assert!(response.get("wrong").is_none(), "{response}");
    response["is"].clone()
}

#[test]
fn an_answer_is_laid_for_the_fleet_and_keeps_its_lines() {
    let [id, session, platforms] = opened();
    let f = fixture("bern-rides");
    let rows = answer_of(&f);
    let place = |rows: &[Value]| {
        ask(json!({"place":{"id":id,"session":session,"platforms":platforms,"rows":rows}}))["rows"].clone()
    };
    let began = std::time::Instant::now();
    let laid = place(&rows);
    let first = began.elapsed();
    let again = place(&rows);
    println!("{} trains: {first:?}, once more {:?}", rows.len(), began.elapsed() - first);
    assert_eq!(laid, again, "the same tracks have the same handles in the next answer");
    let g = get::<Graph>(id.as_u64().unwrap() as u32).unwrap();
    let mut off = [0, 0];
    for (row, laid) in rows.iter().zip(laid.as_array().unwrap()) {
        let mut record = row.clone();
        for k in ["behind", "way", "point"] {
            record[k] = laid[k].clone()
        }
        record["seq"] = json!(4);
        record["onward"] = json!({"to":[47.3,7.9],"seq":5,"dep":200,"arr":900,"way":laid["onward"]});
        for (was, record) in [
            (0, record),
            (1, {
                let mut raw = row.clone();
                for k in ["behind", "way"] {
                    let points = row[k]["path"].as_str().map(crate::geo::decode);
                    let handle = points.map(|p| map(json!({"register":{"raw":true,"points":p}}))[0].clone());
                    raw[k] = handle.map_or(Value::Null, |h| json!({"id":h,"start":row[k]["start"],"end":row[k]["end"]}))
                }
                raw["raw"] = json!(true);
                raw["onward"] = Value::Null;
                raw
            }),
        ] {
            let at = map(json!({"once":{"row":record,"now":130}}))["mark"]["at"].clone();
            let at = Point(at[1].as_f64().unwrap(), at[0].as_f64().unwrap());
            off[was] += usize::from(g.near(at, 0.3).is_empty())
        }
    }
    println!("beside every track: {off:?} of {}", rows.len());
    assert!(off[0] == 0 && off[1] > rows.len() / 2, "{off:?}");
    // One on the road, one without a way and one that goes nobody knows where stay as they were sent.
    let mut others = vec![rows[0].clone(), rows[0].clone(), rows[0].clone()];
    others[0]["mode"] = json!(3);
    (others[1]["behind"], others[1]["onward"]) = (Value::Null, Value::Null);
    others[2]["to"] = json!([47.0, 7.5]);
    assert_eq!(place(&others), json!([null, null, null]));
    for key in [id, session, platforms] {
        ask(json!({"release":key}));
    }
    let gone = ask(json!({"place":{"id":9_999_999,"session":9_999_999,"rows":rows[..1]}}));
    assert!(gone.is_null());
}

#[test]
fn who_sits_in_a_train_is_on_the_tracks_the_map_draws_it_on() {
    let [id, session, platforms] = opened();
    let f = fixture("bern-rides");
    let (mut seen, mut under) = (0, 0);
    for row in answer_of(&f).iter().filter(|r| r["from"] != r["to"] && !r["way"].is_null()) {
        let laid =
            ask(json!({"place":{"id":id,"session":session,"platforms":platforms,"rows":[row]}}))["rows"][0].clone();
        let onward =
            row["onward"]["way"].as_object().map(|w| json!({"seq":5,"to":[47.3,7.9],"dep":200,"arr":900,"way":w}));
        let hop = json!({"mode":"rail","from":row["from"],"to":row["to"],"dep":100,"arr":160,"seq":4,
            "way":row["way"],"behind":row["behind"],"onward":onward});
        let hops =
            own(json!({"lay":{"id":id,"session":session,"platforms":platforms,"rides":[{"id":row["id"],"hop":hop}]}}));
        assert_eq!(hops[0]["way"]["path"], row["way"]["path"]);
        // The rules of the ride give back what they were told of, which is then the map's own track.
        let ridden = own(json!({"ridden":hops[0]}));
        for k in ["key", "laid", "sides", "start", "end"] {
            assert_eq!(ridden["way"][k], laid["way"][k], "{k}")
        }
        // Its tunnels too, by the survey, also those of the tracks before and after it.
        for k in ["id", "tail", "lead"] {
            let of = |way: &Value| {
                let line = body::told(way["way"][k].as_u64().unwrap() as usize).unwrap();
                let metres = line.tunnels(Some(kante_tunnel::Track::Train));
                metres.iter().map(|t| t.map(|m| (m * 100.).round())).collect::<Vec<_>>()
            };
            let there = if laid["way"][k].is_null() { continue } else { of(&laid) };
            assert_eq!(of(&ridden), there, "{k}");
            under += usize::from(!there.is_empty())
        }
        for f in [0., 0.3, 1.] {
            let at = |mut record: Value| {
                for (k, v) in [("id", json!("x")), ("mode", json!(1)), ("make", json!({"length":200}))] {
                    record[k] = v
                }
                map(json!({"once":{"row":record,"f":f}}))["mark"]["at"].clone()
            };
            let mut record = row.clone();
            (record["way"], record["behind"], record["onward"]) =
                (laid["way"].clone(), laid["behind"].clone(), Value::Null);
            let [a, b] = [at(record), at(ridden.clone())].map(|p| serde_json::from_value(p).unwrap());
            assert!(crate::geo::dist_m(a, b) < 0.05, "{a:?} {b:?}");
        }
        seen += 1
    }
    assert!(seen > 20 && under > 0, "{seen} {under}");
    // A planned ride's hops follow each other: each is led to the platform track where the next one begins.
    let way = |x: f64, y: f64| crate::geo::encode(&[[46.95, x].into(), [46.95, y].into()]);
    let hop = |seq: i64, x: f64, y: f64| json!({"mode":"rail","from":[46.95,x],"to":[46.95,y],"dep":100*seq,"arr":100*seq+60,"seq":seq,"way":{"path":way(x, y)}});
    let rides = json!([{"id":"a","hop":hop(1, 7.40, 7.42)},{"id":"a","hop":hop(2, 7.42, 7.44)}]);
    let hops = own(json!({"lay":{"id":id,"session":session,"rides":rides,"linked":true}}));
    assert_eq!(hops.as_array().unwrap().len(), 2);
    assert!(hops.as_array().unwrap().iter().all(|h| h["way"]["survey"].is_object() && h["behind"].is_null()));
    let bus = json!({"mode":"bus","from":[46.95,7.4],"to":[46.95,7.42],"dep":1,"arr":2,"seq":1,"way":{"path":way(7.4, 7.42)}});
    let hops = own(json!({"lay":{"id":id,"session":session,"rides":[{"id":"b","hop":bus}]}}));
    assert!(hops[0]["way"]["survey"].is_null());
    assert!(own(json!({"ridden":hops[0]})).is_null());
    for key in [id, session, platforms] {
        ask(json!({"release":key}));
    }
}

#[test]
fn how_fast_a_line_may_be_run_goes_with_its_tracks() {
    let open = |speeds: Option<String>| {
        ask(json!({"load":{"rails":data("rails"),"platforms":data("platform-tracks"),"speeds":speeds}}))
    };
    let survey = [open(Some(data("rail-speeds"))), open(None)];
    let f = fixture("bern-rides");
    let mut rows: Vec<_> = answer_of(&f).into_iter().filter(|r| r["from"] != r["to"] && !r["way"].is_null()).collect();
    // (both are told of the one hop alone: what comes before and after it has a say in the track)
    for r in &mut rows {
        ["behind", "onward", "point"].iter().for_each(|k| r[*k] = Value::Null);
    }
    let rides: Vec<_> = rows
        .iter()
        .map(|r| {
            json!({"id":r["id"],"hop":{"mode":"rail","from":r["from"],"to":r["to"],"dep":100,"arr":160,"seq":4,
                "way":r["way"]}})
        })
        .collect();
    let of = |on: &Value, rest: Value| {
        let mut q = json!({"id":on["id"],"session":on["session"],"platforms":on["platforms"]});
        q.as_object_mut().unwrap().extend(rest.as_object().unwrap().clone());
        q
    };
    let [with, without] = survey.each_ref().map(|on| own(json!({"lay":of(on, json!({"rides":rides}))})));
    let known = with.as_array().unwrap().iter().filter(|h| h["way"]["survey"]["limits"].is_array()).count();
    assert!(known * 10 > rows.len() * 9, "{known} of {}", rows.len());
    assert!(without.as_array().unwrap().iter().all(|h| h["way"]["survey"]["limits"].is_null()));
    // The map's train and the one somebody sits in run alike, and other than one of which nothing is known.
    let laid = ask(json!({"place":of(&survey[0], json!({"rows":rows}))}))["rows"].clone();
    let mut other = 0;
    for ((row, laid), hops) in
        rows.iter().zip(laid.as_array().unwrap()).zip(with.as_array().unwrap().iter().zip(without.as_array().unwrap()))
    {
        let share = |way: Value| {
            let row = json!({"id":"x","mode":1,"from":row["from"],"to":row["to"],"seq":4,"dep":0,"arr":600,
                "motion":{"accel":0.5,"brake":0.6,"cruise":30,"lenM":12_000},"way":way});
            map(json!({"once":{"row":row,"now":200}}))["mark"]["f"].as_f64()
        };
        let [map, own, none] = [
            laid["way"].clone(),
            own(json!({"ridden":hops.0}))["way"].clone(),
            own(json!({"ridden":hops.1}))["way"].clone(),
        ]
        .map(share);
        assert_eq!(map, own);
        other += usize::from(own != none)
    }
    assert!(other * 2 > rows.len(), "{other} of {}", rows.len());
    for key in survey.iter().flat_map(|on| ["id", "session", "platforms"].map(|k| &on[k])) {
        ask(json!({"release":key}));
    }
}

/// The IC 8 of 27 December 2026 left Thun at 19:33:44 and was in Bern at 19:52:12. A phone in it went 212 m from second 33.2
/// to second 50.5, measured on a recording of its screen.
#[test]
fn a_train_is_where_one_really_was() {
    let path = fixture("thun-bern")["path"].as_str().unwrap().to_owned();
    let pts = crate::geo::decode(&path).iter().map(|p| Point(p.lon, p.lat)).collect();
    let g = world();
    let speeds = survey::speeds(data("rail-speeds"), g.count()).unwrap();
    let limits = Arc::new(profile::Profile::survey(Line::measured(pts), g, &speeds, run::STEP).unwrap().1);
    let m = HopMotion { accel: 0.5, brake: 0.6, cruise: 32.5, len_m: 31_456. };
    let run = run::of(1, Some(m), 1108., Some(run::Known { start: 0., end: 1., limits: &limits })).unwrap();
    let at = |run: &run::Table, second: f64| run::sample(run, second / 1108.).unwrap() * m.len_m;
    let gone = at(&run, 50.5) - at(&run, 33.2);
    assert!((gone - 212.).abs() < 25., "{gone} m");
    // It never goes back, stands at both ends, and is no faster than it can be.
    let steps: Vec<_> = (0..1108).map(|s| at(&run, f64::from(s + 1)) - at(&run, f64::from(s))).collect();
    assert!(steps.iter().all(|s| (0. ..200. / 3.6).contains(s)));
    assert!(steps[0] < 1. && steps[1107] < 1., "{} {}", steps[0], steps[1107]);
    // Of a long hop only the part round the picture is sent. What it does there hangs little on how much that is.
    let n = limits.len() / 4;
    let (part, end) = (Arc::new(limits[..=n].to_vec()), n as f64 / (limits.len() - 1) as f64);
    let some = run::of(1, Some(m), 1108., Some(run::Known { start: 0., end, limits: &part })).unwrap();
    for t in [20., 60., 120., 200.] {
        let (whole, some) = (at(&run, t), at(&some, t));
        assert!((whole - some).abs() < 40. + 0.08 * whole, "{whole} {some} after {t} s");
    }
}

#[test]
fn the_side_of_a_platform_is_the_one_the_map_gave_also_from_another_session() {
    let [id, session, platforms] = opened();
    let f = fixture("bern-rides");
    let rows: Vec<_> = answer_of(&f).into_iter().filter(|r| r["from"] != r["to"] && !r["way"].is_null()).collect();
    let laid = ask(json!({"place":{"id":id,"session":session,"platforms":platforms,"rows":rows}}))["rows"].clone();
    // As the website has it: who is where in one session, and the ways in a new one with each tile.
    let ways = ask(json!({"session":{}}));
    let rides: Vec<_> = rows
        .iter()
        .map(|r| {
            let onward =
                r["onward"]["way"].as_object().map(|w| json!({"seq":5,"to":[47.3,7.9],"dep":200,"arr":900,"way":w}));
            json!([r["id"], {"mode":"rail","from":r["from"],"to":r["to"],"dep":100,"arr":160,"seq":4,"way":r["way"],
                "behind":r["behind"],"onward":onward}])
        })
        .collect();
    let asked = json!({"own":{"id":id,"session":ways,"berths":session,"platforms":platforms,"rides":rides}});
    let hops = ask(asked.clone());
    for (hop, laid) in hops.as_array().unwrap().iter().zip(laid.as_array().unwrap()) {
        let ridden = own(json!({"ridden":hop}));
        assert_eq!([&ridden["way"]["laid"], &ridden["way"]["sides"]], [&laid["way"]["laid"], &laid["way"]["sides"]]);
    }
    // What the map laid last is not older for having been asked about here too.
    ask(json!({"release":ways}));
    let ways = ask(json!({"session":{}}));
    let lay = |r: &Value| {
        let flip = |p: &Value| json!([p[1], p[0]]);
        let way = |w: &Value| w.as_object().map(|w| json!({"text":w["path"],"start":w["start"],"end":w["end"]}));
        json!({"mode":1,"from":flip(&r["from"]),"to":flip(&r["to"]),"standing":false,"point":null,
            "behind":way(&r["behind"]),"way":way(&r["way"]),"onward":way(&r["onward"]["way"])})
    };
    let hops: Vec<_> = rows.iter().map(lay).collect();
    ask(json!({"vehicles":{"id":id,"session":ways,"platforms":platforms,"turn":100,"hops":hops}}));
    let count = ask(json!({"count":ways})).as_u64().unwrap();
    let mut asked = asked;
    asked["own"]["session"] = ways.clone();
    ask(asked);
    assert!(count > 0 && ask(json!({"keep":{"id":ways,"since":100}})).as_u64().unwrap() >= count);
    for key in [id, session, platforms, ways] {
        ask(json!({"release":key}));
    }
}

#[test]
fn the_tracks_after_a_line_know_their_tunnels() {
    let at = |x| survey::Sample(7440000 + x, 46950000, 10000);
    // (open for 49 m after the line, then a tunnel up to a buffer)
    let g = Graph::index(vec![at(-4000), at(650), at(650), at(2000)], vec![(0, 0, 0), (1, survey::UNDER, 2)]).unwrap();
    let line = [at(-4000).point(), at(0).point()];
    let levels = g.beyond(&line).tunnel.unwrap();
    let open = levels.iter().take_while(|&&l| l == 0).count();
    assert!((5..=7).contains(&open), "{levels:?}");
    assert!(levels[open..].iter().all(|&l| l == 1) && levels.len() > 12, "{levels:?}");
    // From the other side the same metres of it are in the tunnel.
    let back = g.beyond(&line).reversed();
    let under = |l: &[u8]| l.iter().skip(1).filter(|&&l| l == 1).count();
    assert_eq!(under(&back.tunnel.clone().unwrap()), under(&levels));
    assert_eq!(back.pts.len(), levels.len());
    assert_eq!((back.tunnel.as_ref().unwrap()[1], *back.tunnel.unwrap().last().unwrap()), (1, 0));
}
