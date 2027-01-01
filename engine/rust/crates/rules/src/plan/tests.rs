//! One planner at a time, through the door that the apps use.
use super::request::tests::{choice, options, read};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicU32, Ordering};

const NOW: f64 = 1_790_000_000.;

fn ask(q: &Value) -> Value {
    let said: Value = serde_json::from_str(&crate::answer(&json!({ "plan": q }).to_string())).unwrap();
    assert!(said.get("wrong").is_none(), "{q} -> {said}");
    said["is"].clone()
}
fn trip() -> Value {
    json!({"from":{"lat":47.0,"lon":8.0,"station":"st:A"},"to":{"lat":46.0,"lon":7.0,"station":"st:B"},"options":options(1)})
}
/// A ride of these trains.
fn ride(key: u32, id: &str, dep: i64) -> Value {
    json!({"key":key,"id":id,"rides":id.to_uppercase(),"dep":dep,"arr":dep + 600,"ride":dep})
}
fn foot(key: u32, dep: i64) -> Value {
    json!({"key":key,"id":format!("foot{key}"),"dep":dep,"arr":dep + 900,"walk":true,"transfers":-1})
}

struct Planner {
    id: u32,
    now: f64,
    trip: Value,
    days: Value,
    /// The last thing that was asked for.
    asked: u64,
}
impl Planner {
    fn new() -> Self {
        static LAST: AtomicU32 = AtomicU32::new(700);
        let id = LAST.fetch_add(1, Ordering::Relaxed);
        Self { id, now: NOW, trip: trip(), days: Value::Null, asked: 0 }
    }
    fn did(&mut self, did: Value) -> Value {
        let r = ask(&json!({"step":{"id":self.id,"now":self.now,"trip":self.trip,"days":self.days,"did":did}}));
        if let Some(id) = r["ask"]["id"].as_u64() {
            assert!(id > self.asked, "a number twice");
            self.asked = id;
        }
        r
    }
    fn plan(&mut self, how: Value) -> Value {
        self.did(json!({ "plan": how }))
    }
    fn answer(&mut self, rows: Value, more: Value) -> Value {
        let id = self.asked;
        self.answer_to(id, rows, more)
    }
    fn answer_to(&mut self, id: u64, rows: Value, more: Value) -> Value {
        let mut a = json!({"id":id,"rows":rows,"earlier":"e","later":"l"});
        a.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        self.did(json!({ "answer": a }))
    }
    fn fail(&mut self, fault: &str, message: &str) -> Value {
        let id = self.asked;
        self.did(json!({"failed":{"id":id,"fault":fault,"message":message}}))
    }
    /// Three trains and a walk on show.
    fn with_list() -> Self {
        let mut p = Self::new();
        p.plan(json!({}));
        let c = choice(&["a", "b", "c"], Some("b"), None, false, true);
        let r = p
            .answer(json!([ride(1, "a", 100), ride(2, "b", 200), ride(3, "c", 300), foot(4, 50)]), json!({"choice":c}));
        assert_eq!(r["show"]["list"], json!([1, 2, 3]), "{r}");
        p
    }
}
fn question(r: &Value) -> Value {
    read(r["ask"]["request"].as_str().unwrap_or_else(|| panic!("nothing is asked for: {r}")))
}

#[test]
fn a_plan_is_asked_for_and_shown() {
    let mut p = Planner::new();
    let r = p.plan(json!({}));
    assert_eq!(r["show"]["phase"], "loading");
    let q = question(&r);
    assert_eq!(q["from"], json!({"id":null,"pos":[470_000_000, 80_000_000],"exact":false}));
    assert_eq!(q["to"], json!({"id":"st:B","pos":[460_000_000, 70_000_000],"exact":false}));
    assert_eq!((&q["strict"], &q["time"], &q["arriveBy"]), (&json!(true), &Value::Null, &json!(false)));
    let c = choice(&["b", "a", "b", "none"], Some("b"), None, false, true);
    let r = p.answer(json!([ride(1, "a", 100), ride(2, "b", 200), foot(3, 50)]), json!({"choice":c}));
    let s = &r["show"];
    assert_eq!((&s["phase"], &s["list"], &s["walk"]), (&json!("loaded"), &json!([2, 1]), &json!(3)));
    assert_eq!((&s["best"], &s["selected"], &s["wanted"]), (&json!(2), &json!(2), &Value::Null));
    assert_eq!((&s["earlier"], &s["later"], &s["oldAt"]), (&json!(true), &json!(true), &json!(NOW + 180.)));
    assert_eq!((&r["done"], &r["tell"], &r["say"]), (&json!(true), &json!(true), &json!([])));
}

#[test]
fn a_trip_starts_at_the_position_and_ends_at_the_station() {
    let mut p = Planner::new();
    p.trip["via"] = json!([{"place":{"lat":46.5,"lon":7.5,"station":"st:V"},"stayS":-5}]);
    p.trip["arriveBy"] = json!(true);
    let q = question(&p.plan(json!({})));
    assert_eq!(q["via"], json!([[{"id":"st:V","pos":[465_000_000, 75_000_000],"exact":false}, 0]]));
    assert_eq!(q["arriveBy"], false);
    // A link can name a station without saying where it is: the trip starts at its point on the map.
    p.trip["from"] = json!({"station":"st:A"});
    p.trip["time"] = json!(42);
    let q = question(&p.plan(json!({})));
    assert_eq!(q["from"], json!({"id":"st:A","pos":null,"exact":true}));
    assert_eq!((&q["arriveBy"], &q["time"]), (&json!(true), &json!(42)));
    // Only a station's id is an end of its own.
    p.trip["to"]["station"] = json!("address:home");
    assert!(question(&p.plan(json!({})))["to"]["id"].is_null());
    p.trip["to"]["station"] = json!("st:B");
    for end in ["from", "to"] {
        let was = p.trip.clone();
        p.trip[end] = json!({"station":"address:home"});
        let r = p.plan(json!({}));
        assert_eq!((&r["ask"], &r["show"]["phase"]), (&Value::Null, &json!("noRoute")));
        p.trip = was;
    }
}

#[test]
fn what_they_prefer_counts_for_all_but_the_journey_of_a_link() {
    let mut p = Planner::new();
    p.trip["prefer"] = json!({"lessWalking":true,"flatter":true,"lessOutside":true});
    let plain = question(&p.plan(json!({})));
    assert_eq!(
        (&plain["lessWalking"], &plain["hills"], &plain["lessOutside"]),
        (&json!(true), &json!(3), &json!(true))
    );
    let linked = question(&p.plan(json!({"link":{"rides":"X"}})));
    assert_eq!(
        (&linked["wanted"], &linked["lessWalking"], &linked["strict"]),
        (&json!("X"), &json!(false), &json!(false))
    );
    assert_eq!(linked["lessOutside"], true);
    p.trip["prefer"]["own"] = json!(true);
    assert_eq!(question(&p.plan(json!({"link":{"rides":"X"}})))["lessWalking"], true);
    // A range of time counts only with a time, and then also for a link.
    p.trip["prefer"] = json!({"lessWalking":true});
    p.trip["windowS"] = json!(1800);
    assert_eq!(question(&p.plan(json!({})))["window"], 0);
    p.trip["time"] = json!(42);
    let ranged = question(&p.plan(json!({"link":{"rides":"X"}})));
    assert_eq!(
        (&ranged["window"], &ranged["lessWalking"], &ranged["strict"]),
        (&json!(1800), &json!(true), &json!(true))
    );
    // Hills are avoided only where they say so for this trip.
    p.trip["options"] = json!(options(3));
    assert_eq!(question(&p.plan(json!({})))["hills"], 2);
}

#[test]
fn an_engine_that_cannot_rank_is_told_apart_from_no_way() {
    let mut p = Planner::new();
    p.trip["prefer"] = json!({"fewerChanges":true});
    p.plan(json!({}));
    let c = choice(&["a"], Some("a"), None, false, false);
    let r = p.answer(json!([ride(1, "a", 100)]), json!({"choice":c}));
    assert_eq!(
        (&r["show"]["phase"], &r["show"]["why"], &r["show"]["retry"]),
        (&json!("failed"), &json!("unsupported"), &json!(false))
    );
}

#[test]
fn one_from_on_board_is_asked_by_its_vehicle() {
    for (at, seq) in [(NOW - 61., Value::Null), (NOW - 60., json!(3))] {
        let mut p = Planner::new();
        p.trip["aboard"] = json!({"trip":"T","date":"2026-09-21","nextSeq":3,"nextAt":at,"afterSeq":2});
        p.trip["prefer"] = json!({"lessWalking":true});
        let q = question(&p.plan(json!({})));
        assert_eq!(q["onboard"], json!(["T", "2026-09-21", seq]));
        assert_eq!((&q["from"], &q["after"], &q["lessWalking"]), (&Value::Null, &json!(2), &json!(false)));
    }
}

#[test]
fn a_late_answer_does_nothing() {
    let mut p = Planner::new();
    p.plan(json!({}));
    let first = p.asked;
    p.trip["time"] = json!(42);
    let r = p.plan(json!({}));
    assert_eq!(r["cancel"], true);
    let late = p.answer_to(first, json!([ride(1, "a", 100)]), json!({}));
    assert_eq!((&late["show"]["phase"], &late["done"]), (&json!("loading"), &json!(false)));
    let r = p.answer(json!([ride(2, "b", 100)]), json!({}));
    assert_eq!(r["show"]["selected"], 2);
    // (nor does the same one again)
    assert_eq!(p.answer(json!([ride(3, "c", 100)]), json!({}))["show"]["selected"], 2);
    p.plan(json!({}));
    let r = p.did(json!({"clear":true}));
    assert_eq!((&r["cancel"], &r["show"]["phase"]), (&json!(true), &json!("idle")));
    assert_eq!(p.answer(json!([ride(4, "d", 100)]), json!({}))["show"]["phase"], "idle");
    p.plan(json!({}));
    assert_eq!(ask(&json!({"stop":{"id":p.id}})), json!(p.asked));
}

#[test]
fn two_planners_never_share_a_number() {
    let (mut a, mut b) = (Planner::new(), Planner::new());
    a.plan(json!({}));
    b.plan(json!({}));
    assert_ne!(a.asked, b.asked);
    assert_eq!(b.answer_to(a.asked, json!([ride(1, "a", 100)]), json!({}))["show"]["phase"], "loading");
}

#[test]
fn a_via_at_an_end_is_left_out_once() {
    let at_end = "engine: a via station or place is an end of the journey";
    let mut p = Planner::new();
    let via = json!({"place":{"lat":46.5,"lon":7.5},"stayS":60});
    p.trip["via"] = json!([via]);
    p.plan(json!({}));
    let r = p.fail("refused", at_end);
    assert_eq!((&question(&r)["via"], &r["ask"]["omitsVia"]), (&json!([]), &json!(true)));
    let r = p.answer(json!([ride(1, "a", 100)]), json!({}));
    assert_eq!((&r["say"], &r["show"]["phase"]), (&json!(["viaLeftOut"]), &json!("loaded")));
    // It is not said again with the next page.
    let r = p.did(json!({"more":"later"}));
    assert_eq!(question(&r)["via"], json!([]));
    assert_eq!(p.answer(json!([ride(2, "b", 200)]), json!({}))["say"], json!([]));

    p.trip["via"] = json!([via, via]);
    for (message, why) in [(at_end, "viaAtEnd"), ("two via places in a row", "adjacentVias")] {
        p.plan(json!({}));
        let r = p.fail("refused", message);
        assert_eq!((&r["ask"], &r["show"]["why"], &r["show"]["retry"]), (&Value::Null, &json!(why), &json!(false)));
    }
}

#[test]
fn what_came_to_nothing_says_why() {
    let why = |p: &Value| (p["show"]["phase"].clone(), p["show"]["why"].clone(), p["show"]["retry"].clone());
    let mut p = Planner::new();
    p.days = json!({"from":"2026-09-01","to":"2026-09-21"});
    for (fault, phase, reason, retry) in [
        ("refused", "noRoute", "noWay", false),
        ("down", "failed", "engine", true),
        ("outside", "failed", "outside", false),
    ] {
        p.plan(json!({}));
        assert_eq!(why(&p.fail(fault, "")), (json!(phase), json!(reason), json!(retry)));
    }
    p.plan(json!({}));
    assert_eq!(why(&p.answer(json!([]), json!({}))), (json!("noRoute"), json!("noWay"), json!(false)));
    p.trip["time"] = json!(NOW as i64);
    p.trip["windowS"] = json!(600);
    p.plan(json!({}));
    let none = json!({"choice":choice(&[], None, None, false, true)});
    assert_eq!(why(&p.answer(json!([]), none.clone())), (json!("noRoute"), json!("noneInRange"), json!(false)));
    p.trip["time"] = json!(NOW as i64 + 86400);
    p.plan(json!({}));
    assert_eq!(why(&p.answer(json!([]), none)), (json!("failed"), json!("outside"), json!(false)));
}

#[test]
fn start_and_destination_are_not_the_same() {
    let mut p = Planner::with_list();
    p.trip["to"] = json!({"lat":47.0001,"lon":8.0});
    let r = p.plan(json!({}));
    assert_eq!((&r["ask"], &r["show"]["why"], &r["show"]["list"]), (&Value::Null, &json!("sameEnds"), &json!([])));
    // A round trip through somewhere else is one.
    p.trip["via"] = json!([{"place":{"lat":47.2,"lon":8.0},"stayS":0}]);
    assert!(p.plan(json!({}))["ask"].is_object());
    p.trip.as_object_mut().unwrap().remove("via");
    // Where they are can be the destination: they walk about.
    p.trip["from"]["here"] = json!(true);
    assert!(p.plan(json!({}))["ask"].is_object());
}

#[test]
fn a_page_is_added_beside_the_list() {
    let mut p = Planner::with_list();
    let r = p.did(json!({"more":"later"}));
    assert_eq!((&r["show"]["phase"], &r["show"]["more"]), (&json!("loaded"), &json!("later")));
    let q = question(&r);
    assert_eq!((&q["page"], &q["shown"]), (&json!("l"), &json!(["a", "b", "c"])));
    // (one at a time)
    assert!(p.did(json!({"more":"earlier"}))["ask"].is_null());
    let c = choice(&["b", "c", "d"], Some("d"), None, false, true);
    let rows = json!([ride(5, "c", 310), ride(6, "d", 400), foot(7, 1)]);
    let r = p.answer(rows, json!({"choice":c,"earlier":"wrong","later":"l2"}));
    // The one they look at stays, the others are as the engine has them now, and the walk is that of the plan.
    assert_eq!(
        (&r["show"]["list"], &r["show"]["walk"], &r["show"]["selected"]),
        (&json!([2, 5, 6]), &json!(4), &json!(2))
    );
    assert_eq!(r["paged"], json!({"direction":"later","failed":false,"added":1,"end":null}));
    let q = question(&p.did(json!({"more":"earlier"})));
    assert_eq!((&q["page"], &q["shown"]), (&json!("e"), &json!(["b", "c", "d"])));
    let r = p.fail("down", "");
    assert_eq!(
        (&r["paged"]["failed"], &r["show"]["earlier"], &r["show"]["phase"]),
        (&json!(true), &json!(true), &json!("loaded"))
    );
    assert_eq!(question(&p.did(json!({"more":"later"})))["page"], "l2");
    // A new plan is worth more than a page.
    let page = p.asked;
    assert_eq!(p.plan(json!({"keep":true}))["cancel"], true);
    assert_eq!(p.answer_to(page, json!([ride(9, "z", 900)]), json!({}))["show"]["phase"], "loading");
}

#[test]
fn a_page_keeps_unknown_rides_and_leads_old_links_to_the_new() {
    let mut p = Planner::new();
    p.plan(json!({}));
    let c = choice(&["old", "gone"], Some("old"), None, false, true);
    let mut old = ride(1, "old", 20);
    old["rides"] = json!("X");
    p.answer(json!([old, ride(2, "gone", 30)]), json!({"choice":c}));
    p.did(json!({"take":{"row":ride(3, "kept", 10)}}));
    p.did(json!({"choose":1}));
    p.did(json!({"more":"later"}));
    let c = choice(&["new", "missing", "later"], Some("later"), None, false, true);
    let mut new = ride(4, "new", 22);
    new["rides"] = json!("X");
    let r = p.answer(json!([new, ride(5, "later", 50)]), json!({"choice":c}));
    assert_eq!((&r["show"]["list"], &r["show"]["selected"]), (&json!([3, 4, 5]), &json!(4)));
    assert_eq!((&r["show"]["aliases"], &r["paged"]["added"]), (&json!({"old":"new"}), &json!(1)));
    p.did(json!({"more":"later"}));
    let c = choice(&["newest", "later"], Some("later"), None, false, true);
    let mut newest = ride(6, "newest", 23);
    newest["rides"] = json!("X");
    let r = p.answer(json!([newest]), json!({"choice":c}));
    assert_eq!(r["show"]["aliases"], json!({"old":"newest","new":"newest"}));
}

#[test]
fn a_page_without_new_journeys_ends_where_the_timetable_does() {
    // (11:33 on 21 September 2026)
    for (from, end) in [("2026-09-21", json!("2026-09-21")), ("2026-09-20", Value::Null)] {
        let mut p = Planner::new();
        p.days = json!({"from":from,"to":"2026-12-12"});
        p.plan(json!({}));
        p.answer(json!([ride(1, "a", NOW as i64)]), json!({"choice":choice(&["a"], Some("a"), None, false, true)}));
        p.did(json!({"more":"earlier"}));
        let c = choice(&["a"], Some("a"), None, false, true);
        let r = p.answer(json!([ride(2, "a", NOW as i64)]), json!({"choice":c}));
        assert_eq!((&r["paged"]["end"], &r["paged"]["added"]), (&end, &json!(0)));
        assert_eq!((&r["show"]["earlier"], &r["show"]["later"]), (&json!(end.is_null()), &json!(true)));
    }
}

#[test]
fn a_refresh_keeps_the_chosen_journey() {
    let mut p = Planner::with_list();
    p.did(json!({"choose":1}));
    p.plan(json!({"keep":true,"stays":"unanswered"}));
    let c = || choice(&["b", "c"], Some("b"), None, false, true);
    let r = p.answer(json!([ride(5, "b", 200), ride(6, "c", 300)]), json!({"choice":c()}));
    assert_eq!(
        (&r["show"]["list"], &r["show"]["selected"], &r["show"]["trip"]),
        (&json!([1, 5, 6]), &json!(1), &json!(1))
    );
    // They chose another one while it was under way.
    p.plan(json!({"keep":true}));
    p.did(json!({"choose":6}));
    let r = p.answer(json!([ride(7, "b", 200), ride(8, "c", 300), foot(9, 10)]), json!({"choice":c()}));
    assert_eq!(r["show"]["selected"], 8);
    // A walk is another one each time, and the best one is theirs where there is none any more.
    p.did(json!({"choose":9}));
    p.plan(json!({"keep":true}));
    let r = p.answer(json!([ride(10, "b", 200), foot(11, 20)]), json!({"choice":c()}));
    assert_eq!((&r["show"]["selected"], &r["show"]["aliases"]["foot9"]), (&json!(11), &json!("foot11")));
    p.plan(json!({"keep":true}));
    assert_eq!(p.answer(json!([ride(12, "b", 200)]), json!({"choice":c()}))["show"]["selected"], 12);
}

#[test]
fn a_journey_from_on_board_stays_beside_the_list() {
    let mut p = Planner::with_list();
    let r = p.did(json!({"take":{"row":ride(9, "on", 90),"aboard":true}}));
    assert_eq!(
        (&r["show"]["selected"], &r["show"]["aboard"], &r["show"]["list"]),
        (&json!(9), &json!(9), &json!([1, 2, 3]))
    );
    p.plan(json!({"keep":true}));
    let r = p.answer(json!([ride(10, "a", 100)]), json!({}));
    assert_eq!((&r["show"]["selected"], &r["show"]["list"]), (&json!(9), &json!([10])));
    let r = p.plan(json!({}));
    assert!(r["show"]["aboard"].is_null());
}

#[test]
fn a_change_that_is_missed_by_now_is_not_shown_first() {
    for (arrive_by, selected) in [(false, 3), (true, 2)] {
        let mut p = Planner::new();
        p.trip["time"] = json!(1000);
        p.trip["arriveBy"] = json!(arrive_by);
        p.plan(json!({}));
        let row = |key, id: &str, dep, arr, more: Value| {
            let mut j = json!({"key":key,"id":id,"rides":id,"dep":dep,"arr":arr});
            j.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            j
        };
        let rows = json!([
            row(1, "best", 10, 90, json!({"missed":true})),
            row(2, "direct", 90, 900, json!({})),
            row(3, "change", 80, 700, json!({"transfers":1})),
            row(4, "off", 95, 100, json!({"cancelled":true}))
        ]);
        let c = choice(&["change", "direct", "off", "best"], Some("best"), None, false, true);
        let r = p.answer(rows, json!({"choice":c}));
        assert_eq!((&r["show"]["best"], &r["show"]["selected"]), (&json!(1), &json!(selected)));
        assert_eq!(r["show"]["deadline"], if arrive_by { json!(1000) } else { Value::Null });
    }
}

#[test]
fn the_journey_of_a_link_is_opened_and_remembered() {
    let mut p = Planner::new();
    p.plan(json!({"link":{"rides":"X"}}));
    let found = || choice(&["a", "x"], Some("a"), Some("x"), true, true);
    let r = p.answer(json!([ride(1, "a", 100), ride(2, "x", 200)]), json!({"choice":found()}));
    assert_eq!((&r["open"], &r["renew"], &r["say"]), (&json!(2), &json!(false), &json!(["changed"])));
    assert_eq!(
        (&r["show"]["selected"], &r["show"]["link"], &r["show"]["missing"]),
        (&json!(2), &json!(true), &json!(false))
    );
    // A refresh does not open it again, and it is asked for by its rides.
    assert_eq!(question(&p.plan(json!({"keep":true})))["wanted"], "X");
    let r = p.answer(json!([ride(3, "a", 100), ride(4, "x", 200)]), json!({"choice":found()}));
    assert_eq!((&r["open"], &r["show"]["selected"]), (&Value::Null, &json!(4)));
    // Another one is a trip like any other.
    let r = p.did(json!({"choose":3}));
    assert_eq!((&r["show"]["link"], &r["show"]["selected"]), (&json!(false), &json!(3)));
    assert!(question(&p.plan(json!({})))["wanted"].is_null());
}

#[test]
fn a_link_that_is_not_offered_may_be_found_on_a_page() {
    let mut p = Planner::new();
    p.plan(json!({"link":{"rides":"X"}}));
    let c = choice(&["a"], Some("a"), None, false, true);
    let r = p.answer(json!([ride(1, "a", 100)]), json!({"choice":c}));
    assert_eq!((&r["open"], &r["show"]["missing"], &r["say"]), (&Value::Null, &json!(true), &json!([])));
    assert_eq!(question(&p.did(json!({"more":"later"})))["wanted"], "X");
    let c = choice(&["a", "x"], Some("a"), Some("x"), false, true);
    let r = p.answer(json!([ride(2, "x", 200)]), json!({"choice":c}));
    assert_eq!(
        (&r["show"]["selected"], &r["show"]["missing"], &r["show"]["aliases"]),
        (&json!(2), &json!(false), &json!({}))
    );
    // Another trip is not the link's.
    p.trip["time"] = json!(5);
    assert_eq!(p.plan(json!({}))["show"]["link"], false);
}

#[test]
fn a_saved_journey_is_renewed_or_gone() {
    let mut p = Planner::new();
    p.plan(json!({"link":{"rides":"OLD","saved":true}}));
    let c = choice(&["a", "x"], Some("a"), Some("x"), false, true);
    let r = p.answer(json!([ride(1, "a", 100), ride(2, "x", 200)]), json!({"choice":c}));
    assert_eq!((&r["open"], &r["renew"], &r["show"]["link"]), (&json!(2), &json!(true), &json!(false)));
    for (shown, say) in [(false, json!(["changed", "gone"])), (true, json!([]))] {
        p.plan(json!({"link":{"rides":"OLD","saved":true,"shown":shown}}));
        let c = choice(&["a"], Some("a"), None, true, true);
        let r = p.answer(json!([ride(3, "a", 100)]), json!({"choice":c}));
        assert_eq!((&r["say"], &r["show"]["selected"], &r["show"]["link"]), (&say, &json!(3), &json!(false)));
    }
}

#[test]
fn without_an_answer_all_stays_as_it_was() {
    let mut p = Planner::with_list();
    p.did(json!({"choose":3}));
    let was = p.did(json!({}))["show"].clone();
    p.trip["time"] = json!(77);
    p.plan(json!({"stays":"unanswered"}));
    let r = p.fail("down", "");
    assert_eq!((&r["back"], &r["say"], &r["show"]["list"]), (&json!(true), &json!(["stays"]), &was["list"]));
    assert_eq!((&r["show"]["phase"], &r["show"]["selected"]), (&json!("loaded"), &json!(3)));
    // Pages go on from there.
    assert_eq!(question(&p.did(json!({"more":"later"})))["time"], Value::Null);
    // That there is no way is an answer, unless they are on the way.
    p.plan(json!({"stays":"unanswered"}));
    assert_eq!(p.fail("refused", "")["show"]["phase"], "noRoute");
    for (fault, back) in [("refused", true), ("outside", false)] {
        let mut p = Planner::with_list();
        p.plan(json!({"stays":"always"}));
        assert_eq!(p.fail(fault, "")["back"], back);
    }
}

#[test]
fn back_to_a_plan_under_way_it_is_asked_for_again() {
    let mut p = Planner::new();
    p.plan(json!({}));
    p.trip["time"] = json!(77);
    p.plan(json!({"stays":"always"}));
    p.trip["time"] = json!(78);
    p.plan(json!({"stays":"always"}));
    let r = p.fail("refused", "");
    assert_eq!(
        (&r["back"], &r["show"]["phase"], &question(&r)["time"]),
        (&json!(true), &json!("loading"), &Value::Null)
    );
}

#[test]
fn they_are_planned_again_only_where_something_is_new() {
    let mut p = Planner::with_list();
    let asks = |p: &mut Planner| p.plan(json!({"ifNew":true}))["ask"].is_object();
    assert!(!asks(&mut p));
    p.trip["prefer"] = json!({"lessOutside":true});
    assert!(asks(&mut p));
    assert!(!asks(&mut p), "it is under way");
    p.fail("down", "");
    assert!(asks(&mut p), "it failed");

    // From about where they are to just where: once.
    let mut p = Planner::new();
    p.trip["from"] = json!({"lat":47.0,"lon":8.0,"here":true,"rough":true});
    p.plan(json!({}));
    p.answer(json!([ride(1, "a", 100)]), json!({}));
    p.trip["from"]["lat"] = json!(47.1);
    assert!(!asks(&mut p));
    p.trip["from"]["rough"] = json!(false);
    assert!(asks(&mut p));
    p.answer(json!([ride(2, "a", 100)]), json!({}));
    // Where they are is not known for the moment: the list stays.
    p.trip["from"] = Value::Null;
    let r = p.plan(json!({"ifNew":true}));
    assert_eq!((&r["ask"], &r["show"]["list"]), (&Value::Null, &json!([2])));
    p.trip["to"] = Value::Null;
    assert_eq!(p.plan(json!({"ifNew":true}))["show"]["phase"], "idle");
}

#[test]
fn back_at_the_app_old_times_are_asked_for_again_quietly() {
    let mut p = Planner::with_list();
    let look = json!({"look":{"online":true,"list":true,"leave":[NOW + 9000.]}});
    p.now = NOW + 180.;
    assert!(p.did(look.clone())["ask"].is_null());
    p.now = NOW + 181.;
    assert!(p.did(json!({"look":{"online":false,"list":true}}))["ask"].is_null());
    let r = p.did(look.clone());
    assert_eq!((&r["show"]["refreshing"], &r["show"]["list"]), (&json!(true), &json!([1, 2, 3])));
    let r = p.fail("down", "");
    assert_eq!(
        (&r["say"], &r["tell"], &r["show"]["phase"], &r["show"]["refreshing"]),
        (&json!([]), &json!(false), &json!("loaded"), &json!(false))
    );
    // Pages that they added are not taken away.
    p.did(json!({"more":"later"}));
    p.answer(json!([ride(5, "d", 400)]), json!({}));
    assert!(p.did(look)["ask"].is_null());
}

#[test]
fn a_list_whose_rides_have_all_left_is_replaced() {
    let gone = |more: Value| {
        let mut l = json!({"online":true,"list":true,"leave":[NOW - 20., NOW - 10.]});
        l.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        json!({ "look": l })
    };
    let mut p = Planner::with_list();
    for stays in [json!({"page":true}), json!({"follows":true}), json!({"leave":[NOW - 20., NOW]})] {
        assert!(p.did(gone(stays))["ask"].is_null());
    }
    let r = p.did(gone(json!({})));
    assert_eq!(
        (&r["show"]["refreshing"], &r["show"]["auto"], &r["show"]["trip"]),
        (&json!(false), &json!(true), &json!(2))
    );
    assert_eq!(p.fail("down", "")["say"], json!(["stays"]));
    // Not from where they were when the phone was locked.
    p.trip["from"]["here"] = json!(true);
    let r = p.did(gone(json!({})));
    assert_eq!((&r["locate"], &r["ask"]), (&json!(true), &Value::Null));
    assert!(p.did(gone(json!({"here":true})))["ask"].is_object());
    // For another time than now it stays.
    let mut p = Planner::with_list();
    p.trip["time"] = json!(50);
    assert!(p.did(gone(json!({})))["ask"].is_null());
    // Nor does one list take the place of a journey that was sent to them, or of the ways onto a friend's trains.
    for how in [json!({"link":{"rides":"a"}}), json!({"join":true})] {
        let mut p = Planner::new();
        p.plan(how);
        p.answer(json!([ride(1, "a", NOW as i64)]), json!({}));
        assert!(p.did(gone(json!({})))["ask"].is_null());
    }
}

#[test]
fn what_failed_is_made_again_when_they_are_back() {
    let look = json!({"look":{"online":true}});
    let mut p = Planner::new();
    p.plan(json!({}));
    p.fail("down", "");
    let r = p.did(look.clone());
    assert_eq!((&r["show"]["phase"], &r["show"]["auto"]), (&json!("loading"), &json!(true)));
    // It was under way as they left the app, and fails only now: once more.
    p.did(look.clone());
    assert!(p.fail("down", "")["ask"].is_object());
    let r = p.fail("down", "");
    assert_eq!((&r["ask"], &r["tell"]), (&Value::Null, &json!(true)));
    p.did(look.clone());
    p.fail("outside", "");
    assert!(p.did(look)["ask"].is_null());
}

#[test]
fn guessed_walks_are_asked_for_again_with_live_data_only() {
    let start = || {
        let mut p = Planner::new();
        p.plan(json!({"link":{"rides":"X"}}));
        let mut x = ride(2, "x", 200);
        x["guess"] = json!(true);
        let c = choice(&["a", "x"], Some("a"), Some("x"), false, true);
        p.answer(json!([ride(1, "a", 100), x]), json!({"choice":c}));
        p
    };
    let c = || choice(&["y"], Some("y"), Some("y"), false, true);
    let mut p = start();
    let r = p.did(json!({"walks":true}));
    assert_eq!((&question(&r)["wanted"], &r["show"]["refreshing"]), (&json!("X"), &json!(true)));
    let mut y = ride(3, "y", 200);
    y["rides"] = json!("X");
    let r = p.answer(json!([y]), json!({"choice":c(),"realtime":true}));
    assert_eq!(
        (&r["show"]["selected"], &r["show"]["aliases"], &r["open"]),
        (&json!(3), &json!({"x":"y"}), &Value::Null)
    );
    assert!(p.did(json!({"walks":true}))["ask"].is_null());
    // Without live data, without the journey or without a way all stays, and nothing is said.
    for (rows, more) in [
        (json!([y]), json!({"choice":c()})),
        (json!([ride(5, "a", 1)]), json!({"realtime":true})),
        (json!([]), json!({})),
    ] {
        let mut p = start();
        p.did(json!({"walks":true}));
        let r = p.answer(rows, more);
        assert_eq!((&r["show"]["selected"], &r["show"]["phase"], &r["say"]), (&json!(2), &json!("loaded"), &json!([])));
    }
    let mut p = start();
    p.did(json!({"choose":1}));
    assert!(p.did(json!({"walks":true}))["ask"].is_null());
}

#[test]
fn onto_a_friends_trains() {
    let mut p = Planner::new();
    let r = p.plan(json!({"join":true}));
    assert_eq!(r["ask"]["join"], true);
    p.trip["time"] = json!(5000);
    p.trip["arriveBy"] = json!(true);
    let r = p.answer(json!([ride(1, "a", 100), ride(2, "b", 200)]), json!({"earlier":null,"later":null}));
    assert_eq!(
        (&r["show"]["list"], &r["show"]["selected"], &r["show"]["deadline"]),
        (&json!([1, 2]), &json!(1), &json!(5000))
    );
    assert!(p.plan(json!({"ifNew":true}))["ask"].is_null());
    // They are not caught: a plan like any other, for now.
    let mut p = Planner::new();
    p.trip["time"] = json!(5000);
    p.plan(json!({"join":true}));
    p.trip["time"] = Value::Null;
    let r = p.fail("noMeeting", "");
    assert_eq!((&r["ask"]["join"], &question(&r)["time"]), (&json!(false), &Value::Null));
}

#[test]
fn the_last_connection_of_an_evening() {
    // (the night from 04:00 on 21 September 2026)
    let four = 1_789_956_000;
    let mut p = Planner::new();
    let r = p.plan(json!({"last":"2026-09-21"}));
    let q = question(&r);
    assert_eq!((&q["time"], &q["arriveBy"], &q["strict"]), (&json!(four + 25 * 3600), &json!(true), &json!(false)));
    // Only after the night: those before them are asked for, three times at most.
    let c = choice(&["late"], Some("late"), None, false, true);
    let mut r = p.answer(json!([ride(1, "late", four + 86400)]), json!({"choice":c}));
    for n in 0..3 {
        assert_eq!(question(&r)["page"], "e", "{n}");
        assert_eq!(r["show"]["phase"], "loading");
        r = p.answer(json!([ride(2 + n, &format!("r{n}"), four + 86400)]), json!({}));
    }
    assert_eq!((&r["ask"], &r["done"], &r["show"]["selected"]), (&Value::Null, &json!(true), &Value::Null));
    p.plan(json!({"last":"2026-09-21"}));
    let mut off = ride(3, "off", four + 80000);
    off["cancelled"] = json!(true);
    let r = p.answer(json!([ride(1, "a", four), ride(2, "b", four + 70000), off]), json!({}));
    assert_eq!((&r["show"]["selected"], &r["done"]), (&json!(2), &json!(true)));
}

#[test]
fn journeys_of_before_are_on_show_again_and_count_as_old() {
    let mut p = Planner::new();
    let c = choice(&["a", "b"], Some("a"), None, false, true);
    let kept = json!({"rows":[ride(1, "a", 100), ride(2, "b", 200)],"choice":c,"later":"l","at":NOW - 5.,"selected":2});
    let r = p.did(json!({ "restore": kept }));
    assert_eq!(
        (&r["show"]["phase"], &r["show"]["list"], &r["show"]["selected"]),
        (&json!("loaded"), &json!([1, 2]), &json!(2))
    );
    assert_eq!(
        (&r["show"]["at"], &r["show"]["oldAt"], &r["show"]["earlier"]),
        (&json!(NOW - 5.), &json!(NOW - 5.), &json!(false))
    );
    assert_eq!(question(&p.did(json!({"more":"later"})))["shown"], json!(["a", "b"]));
    p.fail("down", "");
    assert!(p.plan(json!({"ifNew":true}))["ask"].is_null());
    assert!(p.did(json!({"look":{"online":true,"list":true}}))["ask"].is_object());
}

#[test]
fn what_cannot_be_read_is_said_without_a_place() {
    let said = crate::answer(r#"{"plan":{"step":{"id":1,"now":1,"trip":{"from":{"lat":"47.123"}}}}}"#);
    assert!(said.contains("cannot be read, column") && !said.contains("47.123"), "{said}");
}

#[test]
fn recovery_obeys_the_open_trips_time_and_rejects_a_foreign_start() {
    let reset = ask(&json!({"context":{"hasEnd":true,"hasStart":true,"liveStart":true,
        "hasDestination":true,"hasOrigin":true,"onboard":true}}));
    assert_eq!(reset, json!({"available":true,"dropOnboard":true,"pin":false,"reset":true,"useEnd":true}));
    let mut input = json!({"current":{"dep":200,"arr":600,"missed":true},"time":220,
        "now":201,"earlier":true,"detailsOverList":true});
    assert_eq!(ask(&json!({"recover":input}))["effect"], "route");
    input["now"] = json!(220);
    assert_eq!(ask(&json!({"recover":input}))["effect"], "leaveNow");
    input["arriveBy"] = json!(true);
    assert_eq!(ask(&json!({"recover":input}))["effect"], "earlier");
    input["now"] = json!(721);
    let expired = ask(&json!({"recover":input}));
    assert_eq!(expired["effect"], "leaveNow");
    assert_eq!(expired["dropOnboard"], true);
}

#[test]
fn recovery_reasons_keep_their_wire_case_and_precedence() {
    let mut current = json!({"dep":100,"arr":200,"leftOut":true,"cancelled":true,"missed":true});
    for (key, expected) in [("cancelled", "CANCELLED"), ("missed", "MISSED"), ("leftOut", "LEFT_OUT")] {
        let reply = ask(&json!({"recover":{"current":current,"now":120}}));
        assert_eq!(reply["reason"], expected);
        current[key] = json!(false);
    }
    assert_eq!(ask(&json!({"recover":{"current":current,"now":320}}))["reason"], "NONE");
    assert_eq!(ask(&json!({"recover":{"current":current,"now":321}}))["reason"], "ENDED");
}

#[test]
fn alternatives_respect_outdoor_preference_and_departure_grace_for_walks() {
    let mut input = json!({"current":{"dep":100,"arr":610,"cancelled":true},"now":100,
    "maxWalkMin":20,"alternatives":[
        {"dep":200,"arr":800,"outsideMs":500000},
        {"dep":250,"arr":980,"outsideMs":120000},
        {"dep":300,"arr":1500,"outsideMs":0}
    ]});
    assert_eq!(ask(&json!({"recover":input}))["alternative"], 0);
    input["lessOutside"] = json!(true);
    assert_eq!(ask(&json!({"recover":input}))["alternative"], 1);
    input["alternatives"] = json!([{"dep":54,"arr":600,"walkS":546}]);
    assert!(ask(&json!({"recover":input}))["alternative"].is_null());
    input["alternatives"][0]["dep"] = json!(55);
    assert_eq!(ask(&json!({"recover":input}))["alternative"], 0);
}
