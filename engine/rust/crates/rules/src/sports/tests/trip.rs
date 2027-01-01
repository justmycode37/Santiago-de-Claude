//! "Ski down to Valley" and "Ski there from Top": which journeys they fit, when they are quicker, and what becomes of one that is taken.
use super::app::*;
use super::*;
use kante_fares::day::instant;

fn at(minutes: f64) -> f64 {
    NOON + minutes * 60_000.
}
fn walk(from: f64, to: f64) -> Value {
    json!({"dep":at(from),"arr":at(to)})
}
/// From one minute to another, by a lift ("PB") or anything else, to a stop.
fn ride(line: &str, name: &str, to: Ll, from: f64, until: f64) -> Value {
    let cable = ["PB", "GB", "FUN"].contains(&line);
    json!({"dep":at(from),"arr":at(until),"ride":{"cable":cable,"to":{"name":name,"ll":to,"id":format!("st:{name}")},
        "stops":["st:start",format!("st:{name}")]}})
}
fn journey(parts: Vec<Value>) -> Value {
    json!({"dep":parts[0]["dep"],"arr":parts.last().unwrap()["arr"],"parts":parts})
}
fn by(line: &str, name: &str, to: Ll, from: f64, until: f64) -> Value {
    journey(vec![ride(line, name, to, from, until)])
}
fn end(name: &str, ll: Ll) -> Value {
    json!({"name":name,"ll":ll,"id":Value::Null})
}
/// A trip from the mountain to Bern, its journeys starting with the cable car down.
fn to_bern() -> Value {
    json!({"n":1,"from":end("",TOP),"to":end("Bern",AWAY),"plans":{"list":[by("PB","Valley",VALLEY,5.,13.)]}})
}
fn train(from: f64) -> impl Fn(&Value) -> Value {
    move |_| json!({"plans":{"list":[by("IC","Bern",AWAY,from,from+60.)]}})
}
fn on_top() -> App {
    let mut a = App::at(Some(TOP));
    a.q["trip"] = to_bern();
    a.engine = Box::new(train(30.));
    a
}
fn to_the_hut(walk_min: f64) -> Value {
    let direct = journey(vec![ride("B", "Valley", VALLEY, 10., 70.), walk(70., 70. + walk_min)]);
    json!({"n":1,"from":end("Bern",AWAY),"to":end("Hut",HUT),"plans":{"list":[direct]}})
}
fn in_bern(walk_min: f64) -> App {
    let mut a = App::at(Some(AWAY));
    a.q["trip"] = to_the_hut(walk_min);
    a.engine = Box::new(|p| {
        let is_top = p["to"]["ll"] == json!(TOP);
        if is_top { json!({"plans":{"list":[by("GB","Top",TOP,10.,80.)]}}) } else { Value::Null }
    });
    a
}
impl App {
    fn offer(&self) -> &Value {
        &self.last["show"]["offer"]
    }
    fn again(&mut self) -> &Value {
        let n = self.q["trip"]["n"].as_u64().unwrap();
        self.q["trip"]["n"] = json!(n + 1);
        self.go();
        self.offer()
    }
}

// MARK: Down

#[test]
fn skiing_down_to_the_train() {
    let mut a = on_top();
    a.go();
    assert_eq!(a.plans.len(), 1, "one plan, from the valley stop itself and not from anywhere in its station");
    assert_eq!((&a.plans[0]["from"], &a.plans[0]["to"]["name"]), (&end("Valley", VALLEY), &json!("Bern")));
    let o = a.offer().clone();
    assert_eq!((&o["down"], &o["stop"]["name"], &o["area"], &o["index"]), (&json!(true), &json!("Valley"), &json!("test"), &json!(0)));
    assert_eq!((&o["plan"], &o["arrive"], &o["then"]), (&a.plans[0]["id"], &json!(at(90.)), &a.plans[0]["at"]));
    let (ride, counted) = (o["ride"].as_f64().unwrap(), o["counted"].as_f64().unwrap());
    assert_eq!(counted, ((ride + 300.) / 60.).ceil() * 60., "five minutes to get ready, in whole minutes");
    assert_eq!(o["then"], json!(NOON + counted * 1000.));
    assert!(a.last["wait"].as_f64().unwrap() <= 60., "looked at each minute: it names the first journey they still get");
    // later the train is gone; with bikes on too, it is winter
    a.later(1700.);
    a.go();
    assert!(a.offer().is_null() && a.done.is_empty());
    a.later(0.);
    a.q["trip"]["both"] = json!(true);
    a.go();
    assert!(!a.offer().is_null());

    // taken: the way is shown, and nothing is offered beside it
    a.q["trip"] = Value::Null;
    a.q["way"] = json!({"n":1,"to":VALLEY,"area":"test","down":true});
    a.go();
    assert!(a.offer().is_null());
    assert_eq!(a.done, [o["plan"].as_u64().unwrap()], "its journeys are not needed any more");
    assert_eq!(a.route(), "Black", "on skis all the way");
    let counts = |a: &App| a.way["routes"][a.way["chosen"].as_u64().unwrap() as usize]["counted"].as_f64().unwrap();
    assert_eq!((counts(&a), &a.way["then"]), (counted, &o["then"]), "the journeys begin when they are down");
    // an easier, slower way: they begin later. It stays so while nothing changes.
    a.later(65.);
    a.step(json!({"choose":0}));
    assert_eq!(a.route(), "Red");
    assert_eq!(a.way["then"], json!(NOON + 120_000. + counts(&a) * 1000.));
    let then = a.way["then"].clone();
    a.later(300.);
    a.q["kmh"] = json!(25.1);
    a.go();
    assert_eq!(a.way["then"], then);
}

#[test]
fn for_later_it_starts_from_the_time_asked_for() {
    let mut a = on_top();
    a.q["trip"]["at"] = json!(at(60.));
    a.engine = Box::new(train(90.));
    a.go();
    let counted = a.offer()["counted"].as_f64().unwrap();
    assert_eq!(a.plans[0]["at"], json!(at(60.) + counted * 1000.));
    a.q["way"] = json!({"n":1,"to":VALLEY,"area":"test","down":true,"leave":at(60.)});
    a.go();
    assert_eq!(a.way["then"], a.plans[0]["at"]);
    // a time that is over is now
    let mut a = on_top();
    a.q["trip"]["at"] = json!(at(-180.));
    a.go();
    assert_eq!(a.plans[0]["at"], json!(NOON + counted * 1000.));
}

#[test]
fn nobody_skis_down_at_night_or_when_they_want_to_arrive_by_a_time() {
    for (asked, want) in [(7. * 60., 0), (60., 1), (-5. * 60., 1)] {
        let mut a = on_top();
        a.q["trip"]["at"] = json!(at(asked));
        a.engine = Box::new(train(500.));
        a.go();
        assert_eq!((a.plans.len(), !a.offer().is_null()), (want, want == 1), "{asked}");
    }
    let mut a = on_top();
    a.q["trip"]["arrive"] = json!(true);
    a.go();
    assert!(a.plans.is_empty() && a.offer().is_null());
    // (a bike needs no lift that runs)
    for (day, hours) in [("2026-12-22", [("07:29", false), ("07:30", true), ("11:00", true), ("15:30", true), ("15:45", false), ("21:30", false)])] {
        for (t, want) in hours {
            let mut a = on_top();
            a.q["now"] = json!(instant(&format!("{day}T{t}:00Z")).unwrap());
            a.q["trip"]["at"] = a.q["now"].clone();
            a.go();
            assert_eq!(a.plans.len(), usize::from(want), "{t}");
        }
    }
    let mut a = on_top();
    a.q["now"] = json!(instant("2027-04-10T14:45:00Z").unwrap());
    a.go();
    assert!(a.plans.is_empty(), "summer time");
}

#[test]
fn the_season_decides_where_both_are_on() {
    // the swiss day: at 23:00 UTC it is December there
    for (now, skis) in [("2026-11-30T22:59:00Z", false), ("2026-11-30T23:00:00Z", true), ("2027-04-30T21:59:00Z", true), ("2027-04-30T22:00:00Z", false)] {
        let skis_at = |sport: &str, both: bool, asked: Value| {
            let mut a = in_bern(40.);
            a.q["sport"] = json!(sport);
            a.files.insert("mtb/areas.json".into(), a.files["ski/areas.json"].clone());
            a.q["now"] = json!(instant(now).unwrap());
            (a.q["trip"]["both"], a.q["trip"]["at"]) = (json!(both), asked);
            a.go();
            a.asked.iter().any(|f| f.ends_with("/test.json"))
        };
        assert_eq!(skis_at("ski", true, Value::Null), skis, "{now}");
        assert_eq!(skis_at("mtb", true, Value::Null), !skis, "{now}");
        assert!(skis_at("ski", false, Value::Null) && skis_at("mtb", false, Value::Null), "one alone is always offered");
    }
    let mut a = in_bern(40.);
    (a.q["trip"]["both"], a.q["trip"]["at"]) = (json!(true), json!(instant("2027-06-25T10:00:00Z").unwrap()));
    a.go();
    assert!(a.plans.is_empty(), "the day they travel on counts");
}

#[test]
fn the_valley_is_where_the_lifts_end() {
    let valley = |list: Vec<Value>, best: usize| {
        let mut a = on_top();
        a.q["trip"]["plans"] = json!({"list":list,"best":best});
        a.go();
        a.plans.first().map(|p| p["from"]["name"].as_str().unwrap().to_string())
    };
    let (foot, mid) = (VALLEY, p(8.012, 46.009));
    let lifts = || journey(vec![walk(0., 1.), ride("PB", "Mid", mid, 1., 5.), walk(5., 6.), ride("GB", "Valley", foot, 6., 12.), walk(12., 13.),
        ride("B", "Village", AWAY, 13., 20.), ride("GB", "Other", AWAY, 20., 30.)]);
    assert_eq!(valley(vec![lifts()], 0).unwrap(), "Valley", "after all lifts that follow each other");
    let bus = || by("B", "Village", foot, 0., 9.);
    let foot_first = journey(vec![ride("FUN", "Foot", foot, 0., 5.), ride("IR", "City", AWAY, 5., 50.)]);
    assert_eq!(valley(vec![bus(), foot_first.clone()], 0).unwrap(), "Foot");
    assert_eq!(valley(vec![lifts(), foot_first], 1).unwrap(), "Foot", "the one that is recommended counts first");
    assert!(valley(vec![journey(vec![walk(0., 9.)]), journey(vec![ride("B", "Village", foot, 0., 5.), ride("GB", "Up", TOP, 5., 9.)])], 0).is_none());
    // a rack railway (Gornergrat) is a train
    assert!(valley(vec![journey(vec![ride("CC", "Zermatt", foot, 0., 30.), ride("R", "Visp", AWAY, 35., 90.)])], 0).is_none());
}

#[test]
fn no_way_down_past_a_stop_on_the_lifts_or_to_a_place_in_the_area() {
    let plans = |change: &dyn Fn(&mut Value)| {
        let mut a = on_top();
        let mid = p(8.0, 46.009);
        a.q["trip"]["plans"]["list"] = json!([journey(vec![ride("PB", "mid", mid, 1., 5.), walk(5., 6.), json!({"dep":at(6.),"arr":at(12.),
            "ride":{"cable":true,"to":{"name":"Valley","ll":VALLEY,"id":"st:valley"},"stops":["st:mid2","st:valley"]}}), ride("IR", "city", AWAY, 15., 60.)])]);
        change(&mut a.q["trip"]);
        a.go();
        a.plans.len()
    };
    let via = |id: &str| json!([{"at":{"name":id,"ll":[9,47],"id":id},"stay":0}]);
    for (id, want) in [("st:mid", 0), ("st:mid2", 0), ("st:valley", 1), ("st:town", 1)] {
        assert_eq!(plans(&|t| t["vias"] = via(id)), want, "{id}");
    }
    let pin = json!([{"at":{"name":"Dropped pin","ll":[8.0001,46.009],"id":null},"stay":900}]);
    for (part, want) in [(1, 0), (3, 1)] {
        // (the walk to it: before the last lift, or after it)
        let walked = plans(&|t| {
            t["vias"] = pin.clone();
            let list = t["plans"]["list"][0]["parts"].as_array_mut().unwrap();
            if part == 3 { list.push(json!({"dep":at(60.),"arr":at(61.),"via":true})) } else { list[1]["via"] = json!(true) }
        });
        assert_eq!(walked, want);
    }
    assert_eq!(plans(&|t| t["to"] = end("Hut", HUT)), 0, "in the area");
    assert_eq!(plans(&|t| t["to"] = json!({"name":"Valley","ll":[8.05,46.0],"id":"st:valley"})), 0, "they are there then");
    assert_eq!(plans(&|t| t["from"] = end("Bern", AWAY)), 0);
}

#[test]
fn the_area_whose_runs_are_nearer_counts_where_two_lie_over_one_another() {
    let mut a = on_top();
    a.files.insert("ski/areas.json".into(), json!([{"id":"small","n":"Small","b":[7.995,46,8.015,46.019]},{"id":"test","n":"Test","b":[7.99,46,8.02,46.02]}]).to_string());
    // (its lift is further off, and its run a long way round)
    let small = json!({"n":"Small","b":[7.995,46,8.015,46.019],"places":[],"lifts":[],"pistes":[{"n":"Far","d":"easy","c":[[8.0015,46.0178],[8.014,46.0178],[8.014,46.0005],[8.0015,46.0002]]}]});
    a.files.insert("ski/small.json".into(), small.to_string());
    a.engine = Box::new(train(40.));
    a.go();
    assert_eq!(a.offer()["area"], "test");
    // one that could not be read may be the one that counts: nothing is offered
    let mut b = on_top();
    b.files = std::mem::take(&mut a.files);
    b.gone = vec!["ski/small.json"];
    b.go();
    assert!(b.offer().is_null() && b.plans.is_empty());
}

#[test]
fn the_same_trip_planned_again_keeps_its_offer_until_the_new_one_is_known() {
    let mut a = on_top();
    a.go();
    let first = a.plans[0]["id"].clone();
    a.engine = Box::new(|_| json!("later"));
    assert_eq!(a.again()["plan"], first);
    let second = a.plans[1]["id"].clone();
    a.step(json!({"plan":{"id":second,"plans":{"list":[by("IC","Bern",AWAY,20.,70.)]}}}));
    assert_eq!((&a.offer()["plan"], &a.offer()["arrive"]), (&second, &json!(at(70.))));
    assert_eq!(a.done, [first.as_u64().unwrap()]);
    // another trip has none of it, and an answer for the one before is not kept
    a.q["trip"]["to"] = end("Thun", p(7.6, 46.75));
    assert!(a.again().is_null());
    let third = a.plans[2]["id"].as_u64().unwrap();
    a.q["trip"] = Value::Null;
    a.go();
    assert!(a.done.contains(&third));
    a.step(json!({"plan":{"id":third,"plans":{"list":[]}}}));
    assert_eq!(a.last["done"], json!([third]));
}

// MARK: There

#[test]
fn skiing_on_from_the_top_to_the_hut() {
    let mut a = in_bern(40.);
    a.go();
    let o = a.offer().clone();
    assert_eq!((&o["down"], &o["stop"]["name"], &o["area"], &o["then"]), (&json!(false), &json!("Top"), &json!("test"), &Value::Null));
    assert_eq!((&a.plans[0]["from"]["name"], &a.plans[0]["at"], &a.plans[0]["vias"]), (&json!("Bern"), &Value::Null, &json!(false)));
    let counted = o["counted"].as_f64().unwrap();
    assert_eq!(counted, ((o["ride"].as_f64().unwrap() + 120.) / 60.).ceil() * 60.);
    assert_eq!(o["arrive"], json!(at(80.) + counted * 1000.));
    // a way there, as from any start
    (a.q["trip"], a.q["way"]) = (Value::Null, json!({"n":1,"to":HUT,"area":"test","from":TOP}));
    a.go();
    assert_eq!((a.route().as_str(), &a.way["then"]), ("Red", &Value::Null));
    assert_eq!(a.way["routes"][0]["counted"], o["counted"]);
}

#[test]
fn not_where_the_journeys_go_there_anyway() {
    let offered = |change: &dyn Fn(&mut App)| {
        let mut a = in_bern(40.);
        change(&mut a);
        a.go();
        !a.offer().is_null()
    };
    assert!(offered(&|_| {}));
    assert!(!offered(&|a| a.q["trip"]["to"]["id"] = json!("st:hut")), "a station");
    assert!(!offered(&|a| a.q["trip"] = to_the_hut(5.)), "a short walk at the end");
    assert!(!offered(&|a| (a.q["trip"]["arrive"], a.q["trip"]["at"]) = (json!(true), json!(at(120.)))));
    assert!(!offered(&|a| a.q["trip"]["from"] = end("", VALLEY)), "they are in the area already");
    assert!(!offered(&|a| a.q["trip"]["to"] = end("", p(8.5, 46.5))), "not on the slopes");
    // a minute quicker than without, at least. (at the hut by 13:23)
    let arrives = {
        let mut a = in_bern(40.);
        a.go();
        (a.offer()["arrive"].as_f64().unwrap() - at(70.)) / 60_000.
    };
    assert!(offered(&|a| a.q["trip"] = to_the_hut(arrives + 1.)));
    assert!(!offered(&|a| a.q["trip"] = to_the_hut(arrives)));
    // no journey gets there without: any way counts
    assert!(offered(&|a| a.q["trip"]["plans"] = json!({"list":[]})));
}

#[test]
fn only_while_the_lifts_run_once_they_are_up_there() {
    // (the journeys are 80 minutes long)
    for (from, want) in [("06:00", false), ("07:15", true), ("15:05", true), ("15:20", false), ("22:30", false)] {
        let mut a = in_bern(40.);
        let now = instant(&format!("2026-12-08T{from}:00+01:00")).unwrap() as f64;
        a.q["now"] = json!(now);
        let moved = now - NOON;
        let shift = move |v: &Value| json!(v.as_f64().unwrap() + moved);
        let late = move |mut j: Value| {
            (j["dep"], j["arr"]) = (shift(&j["dep"]), shift(&j["arr"]));
            for p in j["parts"].as_array_mut().unwrap() {
                (p["dep"], p["arr"]) = (shift(&p["dep"]), shift(&p["arr"]));
            }
            j
        };
        let direct = a.q["trip"]["plans"]["list"][0].clone();
        a.q["trip"]["plans"]["list"] = json!([late(direct)]);
        a.engine = Box::new(move |_| json!({"plans":{"list":[late(by("GB","Top",TOP,10.,80.))]}}));
        a.go();
        assert_eq!(!a.offer().is_null(), want, "{from}");
    }
}

#[test]
fn a_journey_that_cannot_be_made_or_has_left_is_not_the_first() {
    let first = |list: Vec<Value>, walk: Value, now: f64| {
        let mut a = on_top();
        a.q["now"] = json!(at(now));
        let plans = json!({"plans":{"list":list,"walk":walk}});
        a.engine = Box::new(move |_| plans.clone());
        a.go();
        let o = a.offer().clone();
        (!o.is_null()).then(|| (o["index"].as_u64(), (o["arrive"].as_f64().unwrap() - NOON) / 60_000., (o["then"].as_f64().unwrap() - NOON) / 60_000.))
    };
    let train = |from: f64, to: f64| by("IC", "Bern", AWAY, from, to);
    let broken = |mut j: Value| {
        j["broken"] = json!(true);
        j
    };
    let none = || Value::Null;
    assert_eq!(first(vec![train(20., 50.), train(20., 40.)], none(), 0.).map(|o| (o.0, o.1)), Some((Some(1), 40.)));
    assert_eq!(first(vec![broken(train(20., 30.)), train(20., 50.)], none(), 0.).map(|o| (o.0, o.1)), Some((Some(1), 50.)));
    assert_eq!(first(vec![broken(train(20., 30.))], none(), 0.), None);
    assert_eq!(first(vec![train(20., 40.)], none(), 15.), None, "gone before they are down");
    // a walk leaves whenever they do
    let (index, arrives, then) = first(vec![train(20., 90.)], journey(vec![walk(0., 15.)]), 0.).unwrap();
    assert_eq!((index, arrives), (None, then + 15.));
}

#[test]
fn the_way_on_starts_where_the_last_ride_ends_and_a_stay_counts() {
    // (getting off at the top at 80, with what follows)
    let arrives = |tail: Vec<Value>| {
        let mut a = in_bern(90.);
        let j = journey([vec![ride("GB", "Top", TOP, 10., 80.)], tail].concat());
        a.engine = Box::new(move |_| json!({"plans":{"list":[j]}}));
        a.go();
        (a.offer()["arrive"].as_f64().unwrap() - a.offer()["counted"].as_f64().unwrap() * 1000. - NOON) / 60_000.
    };
    assert_eq!(arrives(vec![]), 80.);
    assert_eq!(arrives(vec![walk(80., 95.)]), 80., "not at the end of its walk");
    assert_eq!(arrives(vec![walk(90., 105.)]), 90., "a stay at the stop");
    assert_eq!(arrives(vec![json!({"dep":at(80.),"arr":at(95.),"via":true})]), 95., "a walk to the stop on the way");
}

#[test]
fn a_stop_on_the_way_that_is_the_top() {
    let platform = p(8., 46.0178 - 100. * DEGREE);
    let plans = |vias: Value, stop: Ll| {
        let mut a = in_bern(90.);
        a.q["trip"]["vias"] = vias;
        a.engine = Box::new(move |_| json!({"plans":{"list":[by("GB","Top",stop,10.,80.)]}}));
        a.go();
        let asked: Vec<_> = a.plans.iter().map(|p| p["vias"] == true).collect();
        let arrive = a.offer()["arrive"].as_f64().map(|t| (t - a.offer()["counted"].as_f64().unwrap() * 1000. - NOON) / 60_000.);
        (asked, arrive)
    };
    let pin = |ll: Ll, stay: f64| json!({"at":{"name":"Dropped pin","ll":ll,"id":null},"stay":stay});
    let top = p(8.0001, 46.0178);
    assert_eq!(plans(json!([pin(top, 900.)]), TOP), (vec![false], Some(95.)), "left out of the plan, and its stay counted after it");
    assert_eq!(plans(json!([pin(p(8.05, 46.0178), 900.)]), TOP), (vec![true], Some(80.)));
    assert_eq!(plans(json!([pin(top, 900.)]), platform), (vec![false, true], Some(80.)), "the journeys end elsewhere: once more, through it");
    assert_eq!(plans(json!([pin(AWAY, 0.), pin(top, 900.)]), TOP), (vec![], None), "the engine does not leave out one of several");
}

#[test]
fn every_stop_near_a_top_has_its_own_way_and_others_have_none() {
    let mut a = in_bern(90.);
    let beside = p(8.002, 46.0178);
    a.engine = Box::new(move |_| json!({"plans":{"list":[by("GB","Far",AWAY,10.,60.),by("GB","Top",TOP,10.,80.),by("GB","Beside",beside,10.,78.)]}}));
    a.go();
    assert_eq!((&a.offer()["stop"]["name"], &a.offer()["index"], a.plans.len()), (&json!("Beside"), &json!(2), 1));
    // a closed lift is none to ride up, and nobody answers
    a.q["busy"] = json!(true);
    a.go();
    a.plans.clear();
    assert!(a.again().is_null() && a.plans.is_empty());
    let mut b = in_bern(90.);
    b.engine = Box::new(|_| Value::Null);
    b.go();
    assert!(b.offer().is_null() && b.last["wait"].is_null());
}

#[test]
fn a_bike_goes_only_with_what_takes_it() {
    let trail = json!({"n":"Flow","k":"path","d":2,"o":1,"c":[[8,46.018,1400],[8.004,46.009,1200],[8,46,1000]]});
    let area = json!({"n":"Test","b":[7.99,46,8.04,46.02],"places":[],"lifts":[{"n":"Furi","k":"gondola","c":[[8,46],[8,46.0178]]}],"trails":[trail]});
    let mut a = in_bern(90.);
    a.files.insert("mtb/areas.json".into(), a.files["ski/areas.json"].clone());
    a.files.insert("mtb/test.json".into(), area.to_string());
    a.q["sport"] = json!("mtb");
    a.q["trip"]["to"] = end("Hut", p(8.004, 46.009));
    let refused = |mut j: Value| {
        j["noBikes"] = json!(true);
        j
    };
    a.engine = Box::new(move |_| json!({"plans":{"list":[refused(by("GB","Top",TOP,5.,20.)),by("GB","Top",TOP,10.,80.)]}}));
    a.go();
    assert_eq!((&a.offer()["stop"]["name"], &a.offer()["index"]), (&json!("Top"), &json!(1)));
    let (ride, counted) = (a.offer()["ride"].as_f64().unwrap(), a.offer()["counted"].as_f64().unwrap());
    assert_eq!(counted, ((ride + 120.) / 60.).ceil() * 60.);
    // and a direct journey without bikes is none either
    a.q["trip"]["plans"]["list"] = json!([refused(by("B", "Hut", HUT, 5., 20.))]);
    assert!(!a.again().is_null());
}
