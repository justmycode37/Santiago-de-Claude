use super::{detect as detect_in, *};

fn ask(q: Value) -> Value {
    let result: Value = serde_json::from_str(&crate::answer(&json!({"ride":q}).to_string())).unwrap();
    assert!(result.get("is").is_some(), "{result}");
    result["is"].clone()
}

// A northbound vehicle at 10 m/s, waiting 20 s at the second stop.
fn point(m: f64) -> Point {
    [7.4, 47. + (m / 6_371_000.).to_degrees()]
}

fn trip(key: &str, start: i32) -> Value {
    json!({"key": key, "live": true, "path": [point(0.),point(2000.)], "stops":[
        {"seq":3,"km":0,"arr":null,"dep":start},
        {"seq":5,"km":0.6,"arr":start+60,"dep":start+80},
        {"seq":9,"km":2,"arr":start+220,"dep":null}]})
}

// The same one as the engine answers it, straight from stop to stop.
fn whole(key: &str, start: i32) -> Value {
    json!({"key": key, "live": true, "trip": {"line": "12", "calls": [
        {"seq":3,"station":"x","ll":point(0.),"dep":start},
        {"seq":5,"station":"y","ll":point(600.),"arr":start+60,"dep":start+80},
        {"seq":9,"station":"z","ll":point(2000.),"arr":start+220}]}})
}

fn fix(s: i32, m: f64) -> Value {
    json!({"ll":point(m),"acc":10,"t":s*1000})
}

fn track(end: i32, speed: f64) -> Vec<Value> {
    (0..=end).step_by(5).map(|t| fix(t, t as f64 * speed)).collect()
}

fn ride() -> Vec<Value> {
    (0..=100).step_by(5).map(|t| fix(t, (t - (t - 60).clamp(0, 20)) as f64 * 10.)).collect()
}

fn detect(fixes: &[Value], cands: &[Value]) -> Value {
    ask(json!({"ask":"detect","fixes":fixes,"now":fixes.last().unwrap()["t"],"cands":cands}))
}

#[test]
fn window_keeps_original_indices_after_wait_gap_duplicates_and_bad_fixes() {
    let mut bad = fix(90, 0.);
    bad["acc"] = json!(61);
    let q = |fs: Vec<Value>| ask(json!({"ask":"detect","fixes":fs,"now":100000}));
    let r = q(vec![fix(100, 400.), fix(50, 0.), fix(10, 0.), fix(80, 200.), fix(80, 900.), fix(106, 0.), bad]);
    assert_eq!(r["indices"], json!([1, 3, 0]));
    assert_eq!(r["heading"], 0.);
    assert_eq!(q(vec![fix(-20, 0.), fix(0, 100.), fix(30, 200.)])["indices"], json!([1, 2]));
    let mut fs = vec![fix(0, 0.), fix(25, 2.), fix(45, 1.)];
    fs.extend((55..=95).step_by(10).map(|t| fix(t, (t - 45) as f64 * 10.)));
    let r = q(fs);
    assert_eq!(r["indices"][0], 2);
    assert_eq!(r["motion"]["spanMs"], 50_000.);
    assert!(r["motion"]["dispM"].as_f64().unwrap() > 490.);
    assert!(r["motion"]["speed"].as_f64().unwrap() > 9.);
}

#[test]
fn standing_walking_running_a_short_burst_and_a_tunnel_are_not_rides() {
    for (speed, pace) in [(0., "still"), (1.4, "walk"), (4., "vehicle")] {
        let fs = track(90, speed);
        let r = ask(json!({"ask":"rank","fixes":fs,"now":90000}));
        assert_eq!(r["pace"], pace);
        assert_eq!(r["moving"], false);
    }
    let mut burst = track(90, 4.);
    for (i, f) in burst.iter_mut().enumerate() {
        *f = fix(i as i32 * 5, (20 * i + 15 * i.saturating_sub(8).min(2)) as f64);
    }
    let mut drift = track(90, 0.);
    drift[9] = fix(45, 400.);
    for fs in [burst, drift, track(35, 12.), track(40, 7.), vec![fix(0, 0.), fix(20, 200.), fix(40, 400.)]] {
        assert_eq!(detect(&fs, &[])["decision"]["kind"], "still");
    }
    let r = ask(json!({"ask":"detect","fixes":track(60,10.),"now":80001,"crowded":true}));
    assert!(r["motion"].is_null());
    assert_eq!(r["decision"]["kind"], "still");
}

#[test]
fn heading_uses_moving_course_then_recent_motion_beyond_gps_noise() {
    let head = |f: Value| ask(json!({"ask":"detect","fixes":[fix(0,0.),f],"now":21000}))["heading"].clone();
    assert_eq!(head(json!({"ll":point(10.),"t":15000,"speed":1,"course":483,"acc":8})), 123.);
    assert_eq!(head(json!({"ll":point(80.),"t":15000,"speed":0,"course":123,"acc":8})), 0.);
    assert!(head(fix(21, 80.)).is_null());
    assert!(head(fix(15, 20.)).is_null());
    assert!(head(json!({"ll":point(40.),"t":15000,"acc":40})).is_null());
}

#[test]
fn planned_section_only_masks_its_full_trip_while_it_fits() {
    let full = trip("same", 0);
    let mut plan = trip("same", 60);
    plan["planned"] = json!(true);
    let r = detect(&ride(), &[plan.clone(), full.clone()]);
    assert_eq!(r["decision"], r["local"]);
    assert_eq!(r["local"]["kind"], "planned");
    assert_eq!(r["local"]["strong"], false);
    let r = detect(&ride(), &[plan.clone(), trip("other", 0)]);
    assert_eq!(r["decision"]["kind"], "ride");
    plan["stops"].as_array_mut().unwrap().pop();
    let r = detect(&ride(), &[plan, full]);
    assert_eq!(r["local"]["kind"], "none");
    assert_eq!(r["decision"]["index"], 1);
    let m = &r["decision"]["match"];
    assert_eq!(m["key"], "same");
    assert_eq!(m["boardSeq"], 3);
    assert_eq!(m["lastSeq"], 5);
    assert_eq!(m["nextSeq"], 9);
    assert!(m["score"].as_f64().unwrap() < 1.);
    assert!((m["km"].as_f64().unwrap() - 0.8).abs() < 1e-6);
}

#[test]
fn strong_plan_wins_even_in_a_crowd_but_close_rivals_wait() {
    let decide = |delay, crowded| {
        let mut plan = trip("p", delay);
        plan["planned"] = json!(true);
        ask(json!({"ask":"detect","now":100000,"fixes":ride(),"crowded":crowded,"cands":[plan,trip("a",0)]}))
    };
    for crowd in [true, false] {
        let r = decide(25, crowd);
        assert_eq!(r["decision"]["strong"], true);
        assert_eq!(r["decision"]["key"], "p");
    }
    assert_eq!(decide(60, true)["decision"]["kind"], "unsure");
    assert_eq!(decide(600, false)["decision"]["kind"], "ride");
    let a = trip("a", 0);
    for (key, want) in [("b", "unsure"), ("a", "ride")] {
        assert_eq!(detect(&ride(), &[a.clone(), trip(key, 15)])["decision"]["kind"], want);
    }
    let mut split = trip("b", 0);
    split["path"] = json!([point(0.), point(600.), [7.42, point(600.)[1]]]);
    assert_eq!(detect(&ride(), &[a, split])["decision"]["kind"], "ride");
}

#[test]
fn confirmation_counts_new_fixes_only_and_resets_on_gap_change_or_doubt() {
    let cands: Vec<Candidate> = serde_json::from_value(json!([trip("a", 0)])).unwrap();
    let mut fixes: Vec<Fix> = serde_json::from_value(json!(ride())).unwrap();
    let on = detect_in(&cands, recent(&mut fixes, 100_000.), 100_000., false).1;
    let seen = |key: &str, at: f64, n| Some(Seen { key: key.into(), at, n });
    let first = on.confirm(None, 100_000.);
    assert_eq!(first, seen("a", 100_000., 1));
    let again = |at| on.confirm(seen("a", 100_000., 1), at);
    for at in [100_000., 114_999.] {
        assert_eq!(again(at), first);
    }
    assert_eq!(again(115_000.), seen("a", 115_000., 2));
    assert_eq!(again(190_000.), seen("a", 190_000., 2));
    assert_eq!(again(190_001.), seen("a", 190_001., 1));
    assert_eq!(on.confirm(seen("b", 0., 2), 15_000.), seen("a", 15_000., 1));
    assert_eq!(Decision::Unsure.confirm(first, 115_000.), None);
}

#[test]
fn live_times_are_tighter_and_boarding_must_be_possible() {
    let fits = |c| detect(&ride()[4..], &[c])["decision"]["kind"] == "ride";
    let mut late = trip("b", 100);
    assert!(!fits(late.clone()));
    late["live"] = json!(false);
    assert!(fits(late.clone()));
    assert_eq!(detect(&ride(), &[late])["decision"]["kind"], "none");
    assert!(!fits(trip("b", 600)));
    let mut spike = trip("b", 0);
    spike["stops"][2]["arr"] = json!(2000);
    assert!(!fits(spike));
}

#[test]
fn untimed_stops_count_for_progress_and_even_samples_use_both_middle_gaps() {
    let mut c = trip("bus", 0);
    c["stops"].as_array_mut().unwrap().insert(1, json!({"seq":4,"km":0.35}));
    // Four gaps of 0, 5, 15 and 30 seconds. The middle pair average to ten.
    let fs = [fix(0, 0.), fix(20, 150.), fix(45, 300.), fix(70, 400.)];
    let r = detect(&fs, &[c]);
    let m = &r["decision"]["match"];
    assert!((m["score"].as_f64().unwrap() - 10.).abs() < 1e-6);
    assert_eq!(m["lastSeq"], 4);
    assert_eq!(m["nextSeq"], 5);
}

#[test]
fn forty_seconds_is_enough_to_choose_a_different_trip() {
    // Whole Unix seconds at the stops keep this boundary exact even after projection.
    let mut plan = trip("plan", 1_800_000_040);
    plan["planned"] = json!(true);
    let actual = trip("actual", 1_800_000_000);
    let mut fs = ride();
    for f in &mut fs {
        f["t"] = json!(1_800_000_000_000_i64 + f["t"].as_i64().unwrap());
    }
    let r = detect(&fs, &[plan, actual]);
    assert_eq!(r["local"]["score"], 40.);
    assert_eq!(r["local"]["strong"], false);
    assert_eq!(r["decision"]["kind"], "ride");
}

#[test]
fn reject_wrong_direction_backtracking_or_too_little_of_the_ride_near_the_way() {
    let kind = |fs: &[Value]| detect(fs, &[trip("a", 0)])["decision"]["kind"].clone();
    let mut back = track(60, 10.);
    for (i, f) in back.iter_mut().enumerate() {
        *f = fix(i as i32 * 5, 600. - 50. * i as f64);
    }
    assert_eq!(kind(&back), "none");
    let mut fs = track(60, 10.);
    fs[7] = fix(35, 100.);
    assert_eq!(kind(&fs), "none");
    let mut fs = track(60, 10.);
    let away = |t| json!({"ll":[7.41,point(t as f64*10.)[1]],"t":t*1000,"acc":10});
    fs[12] = away(60);
    assert_eq!(kind(&fs), "none");
    fs[12] = fix(60, 600.);
    fs[0] = away(0);
    assert_eq!(kind(&fs), "ride");
    fs[5] = away(25);
    fs[6] = away(30);
    assert_eq!(kind(&fs), "ride");
    fs[7] = away(35);
    assert_eq!(kind(&fs), "none");
    for (i, f) in fs.iter_mut().enumerate() {
        *f = away(i as i32 * 5);
    }
    assert_eq!(kind(&fs), "none");
    fs[12] = fix(60, 600.);
    assert_eq!(kind(&fs), "none");
}

#[test]
fn loop_returns_on_the_same_or_a_parallel_street_after_skipped_blocks() {
    for dx in [0., 0.00025] {
        let path: Vec<_> = (0_i32..=128)
            .map(|i| {
                let mut p = point((64 - (64 - i).abs()) as f64 * 100.);
                if i > 64 {
                    p[0] += dx;
                }
                p
            })
            .collect();
        // The outward pass must survive skipping the distant blocks before the return.
        let passes = line::Line::new(&path).passes(point(3150.), 40.);
        assert_eq!(passes.len(), 2);
        assert!((passes[0].km - 3.15).abs() < 0.001 && (passes[1].km - 9.65).abs() < 0.01);
        let c = json!({"key":"loop","path":path,"stops":[{"seq":1,"km":0,"dep":0},{"seq":2,"km":12.8,"arr":1280}]});
        let fs: Vec<_> = (965..=1025).step_by(5).map(|s| fix(s, (1280 - s) as f64 * 10.)).collect();
        let r = detect(&fs, &[c]);
        let m = &r["decision"]["match"];
        assert!(m["km"].as_f64().unwrap() > 10.);
        assert!(m["score"].as_f64().unwrap() < 1.);
    }
    let path: Vec<_> = (0..=80).map(|i| point(i as f64 * 50.)).collect();
    let line = line::Line::new(&path);
    for m in [-39.5, 4039.5] {
        assert_eq!(line.passes(point(m), 40.).len(), 1);
        assert!(line.passes(point(m), 35.).is_empty());
    }
}

#[test]
fn snapshot_respects_dwell_interpolation_freshness_and_direction() {
    let mut c = trip("a", 0);
    c["stops"][1]["dep"] = json!(360);
    c["stops"][2]["arr"] = json!(500);
    let scan = |f: Value, now| ask(json!({"ask":"snapshot","fixes":[f],"cands":[c],"now":now}));
    for (s, m) in [(0, 0.), (30, 300.), (60, 585.), (300, 600.), (360, 615.), (500, 2000.)] {
        let r = scan(fix(s, m), s * 1000);
        assert!(r["gap"].as_f64().unwrap() < 1e-6);
        assert_eq!(r.as_object().unwrap().len(), 4);
        if s == 500 {
            assert!(r["match"]["nextSeq"].is_null());
        }
    }
    assert!(scan(fix(100, 600.), 130001).is_null());
    assert!(scan(fix(300, 200.), 300000).is_null());
    assert!(scan(json!({"ll":point(600.),"acc":8,"t":100000,"course":180,"speed":4}), 100000).is_null());
}

#[test]
fn nearby_uses_vehicle_position_now_and_drops_finished_or_distant_trips() {
    let scan = |s, m, now| ask(json!({"ask":"nearby","fixes":[fix(s,m)],"cands":[trip("a",0)],"now":now*1000}));
    for (s, m) in [(-60, 0.), (30, 300.), (70, 600.), (100, 800.), (340, 2000.)] {
        assert_eq!(scan(s, m, s)["distM"], 0.);
    }
    assert_eq!(scan(30, 300., 50)["distM"], 200.);
    assert!(scan(341, 2000., 341).is_null());
    assert!(scan(0, 0., 91).is_null());
    assert!(scan(-421, 0., -421).is_null());
    assert!(scan(0, -801., 0).is_null());
}

#[test]
fn rank_prefers_track_but_considers_every_rival_before_limiting_and_deduplicates() {
    let rank = |cs: Vec<Value>| ask(json!({"ask":"rank","fixes":ride(),"now":100000,"cands":cs}));
    let r = rank(vec![trip("later", 400), trip("a", 0), trip("a", 0)]);
    assert_eq!(r["ranked"].as_array().unwrap().len(), 2);
    assert_eq!(r["ranked"][0]["index"], 1);
    assert_eq!(r["ranked"][0]["track"], true);
    assert_eq!(r["moving"], true);
    assert_eq!(r["pace"], "vehicle");
    assert_eq!(r["sure"], true);
    assert_eq!(rank(vec![trip("a", 0), trip("b", 15)])["sure"], false);
    let mut cs = vec![trip("a", 45)];
    cs.extend((0..7).map(|i| trip(&i.to_string(), 90)));
    assert_eq!(rank(cs.clone())["sure"], true);
    let mut starter = trip("start", 105);
    starter["path"] = json!([point(800.), point(2800.)]);
    cs.push(starter);
    let r = rank(cs);
    assert_eq!(r["ranked"].as_array().unwrap().len(), 8);
    assert_eq!(r["ranked"][0]["match"]["key"], "a");
    assert_eq!(r["sure"], false);
}

#[test]
fn ranking_by_heading_then_destination_and_coarse_fix_when_stationary() {
    let mut south = trip("south", 0);
    south["path"] = json!([point(2000.), point(0.)]);
    let rank = |fs: Vec<Value>, dest| {
        ask(json!({"ask":"rank","fixes":fs,"now":120000,"dest":point(dest),
        "cands":[south,trip("north",0)]}))
    };
    let one = fix(120, 1000.);
    let r = rank(vec![one.clone()], 1200.);
    assert_eq!(r["moving"], false);
    assert_eq!(r["sure"], false);
    assert_eq!(r["ranked"][0]["index"], 1);
    assert_eq!(r["ranked"][0]["toward"], true);
    assert_eq!(r["ranked"][1]["toward"], false);
    assert_eq!(rank(vec![one.clone()], 0.)["ranked"][0]["index"], 0);
    let r = rank(vec![one.clone(), fix(110, 940.), fix(126, 100.)], 0.);
    assert_eq!(r["ranked"][0]["index"], 1);
    assert_eq!(r["ranked"][0]["turn"], 0.);
    assert_eq!(r["ranked"][1]["turn"], 180.);
    assert!(r["ranked"][0]["toward"].is_null());
    let mut coarse = one;
    coarse["acc"] = json!(150);
    coarse["ll"][0] = json!(7.404);
    let r = rank(vec![coarse.clone()], 2000.);
    assert_eq!(r["ranked"][0]["track"], false);
    assert!(r["ranked"][0]["distM"].as_f64().unwrap() > 250.);
    assert!(ask(json!({"ask":"snapshot","now":120000,"fixes":[coarse],"cands":[trip("a",0)]})).is_null());
}

#[derive(Default)]
struct Watch(watch::State);
impl Watch {
    fn send(&mut self, t: i32, event: Value) -> Value {
        self.send_with(t, event, &trip("a", 0))
    }
    fn send_with(&mut self, t: i32, event: Value, found: &Value) -> Value {
        self.send_all(t, event, std::slice::from_ref(found))
    }
    fn send_all(&mut self, t: i32, event: Value, found: &[Value]) -> Value {
        let mut fs = ride();
        for at in (105..=t).step_by(5) {
            fs.push(fix(at, (at - 20) as f64 * 10.))
        }
        let q = serde_json::from_value(json!({"fixes":fs,"cands":found})).unwrap();
        let o = self.0.apply(f64::from(t * 1000), serde_json::from_value(event).unwrap(), q);
        let s = &self.0;
        let asked = s.pending.as_ref().filter(|_| o.plan).map(|p| p.id);
        json!({"look":o.look,"replace":o.replace,"switch":o.switch,"rejected":o.rejected,"accepted":o.accepted,
            "decision":o.decision,"offer":s.offer.as_ref().map(|p| p.id),"taken":s.taken,
            "plan":asked.filter(|_| !s.taking),"refresh":asked.filter(|_| s.taking)})
    }
    fn observe(&mut self, t: i32) -> Value {
        self.send(t, json!({"kind":"observe","active":true,"available":true,"rides":[]}))
    }
    fn proposed() -> (Self, Value) {
        let mut w = Self::default();
        assert!(w.observe(100)["plan"].is_null());
        assert!(w.observe(100)["decision"].is_null());
        assert!(w.observe(110)["plan"].is_null());
        let id = w.observe(115)["plan"].clone();
        assert!(id.is_number());
        (w, id)
    }
    fn answer(&mut self, id: &Value) -> Value {
        self.answer_with(id, true, json!({"arrival":300000,"exit":9}))
    }
    fn answer_with(&mut self, id: &Value, active: bool, way: Value) -> Value {
        self.send(116, json!({"kind":"planned","id":id,"active":active,"way":way}))
    }
    fn accepted() -> (Self, Value, Value) {
        let (mut w, id) = Self::proposed();
        assert_eq!(w.answer(&id)["offer"], id);
        let out = w.send(116, json!({"kind":"take","id":id}));
        assert_eq!(out["accepted"], true);
        assert!(out["offer"].is_null() && out["refresh"].is_null());
        let refresh = w.send(116, json!({"kind":"refresh","id":id}))["refresh"].clone();
        (w, id, refresh)
    }
}

#[test]
fn a_watch_accepts_only_the_latest_request_and_switches_once() {
    let (mut w, id, refresh) = Watch::accepted();
    assert_ne!(refresh, id);
    assert!(w.send(116, json!({"kind":"refresh","id":id}))["refresh"].is_null());
    assert_eq!(w.answer(&id)["switch"], false);
    assert_eq!(w.answer(&refresh)["switch"], true);
    assert_eq!(w.answer(&refresh)["switch"], false);
}

#[test]
fn an_accepted_offer_survives_a_tunnel_and_reports_when_it_no_longer_helps() {
    let stop = json!({"kind":"observe","active":false,"available":true,"rides":[]});
    let way = json!({"arrival":300000,"exit":9});
    let (mut w, _, refresh) = Watch::accepted();
    w.send(116, stop.clone());
    assert_eq!(w.answer_with(&refresh, false, way.clone())["switch"], true);
    let (mut w, _, refresh) = Watch::accepted();
    let out = w.answer_with(&refresh, true, json!({"arrival":1916001,"exit":9}));
    assert_eq!((&out["switch"], &out["rejected"]), (&json!(false), &json!(true)));
    // Nobody asked for this one, so it ends with the observations.
    let (mut w, id) = Watch::proposed();
    w.send(116, stop);
    assert!(w.answer_with(&id, true, way)["offer"].is_null());
}

#[test]
fn an_offer_planned_again_is_taken_only_by_a_sensible_way() {
    let (mut w, id) = Watch::proposed();
    assert_eq!(w.answer(&id)["offer"], id);
    let end = 990_000;
    let mut take = |id: &Value, way: Value| w.send(116, json!({"kind":"take","id":id,"end":end,"way":way}));
    let late = take(&id, json!({"arrival":end + 31 * 60_000,"exit":9}));
    assert_eq!((&late["rejected"], &late["accepted"]), (&json!(true), &json!(false)));
    assert_eq!(late["offer"], id, "it can still be taken as it was offered");
    // Only the one they were asked about.
    let other = take(&json!(id.as_u64().unwrap() + 1), json!({"arrival":end,"exit":9}));
    assert_eq!((&other["rejected"], &other["accepted"], &other["offer"]), (&json!(false), &json!(false), &id));
    let taken = take(&id, json!({"arrival":end + 30 * 60_000,"exit":9}));
    assert_eq!((&taken["rejected"], &taken["accepted"]), (&json!(false), &json!(true)));
    assert!(taken["offer"].is_null());
}

#[test]
fn an_abandoned_question_does_not_stop_the_watch() {
    let (mut w, id) = Watch::proposed();
    w.answer(&id);
    w.send(116, json!({"kind":"take","id":id}));
    let plans: Vec<_> = (120..=140).step_by(5).filter(|&t| w.observe(t)["plan"].is_number()).collect();
    assert_eq!(plans.len(), 1);
}

#[test]
fn a_suspended_lookup_is_made_again_and_its_late_answer_is_ignored() {
    let mut w = Watch::default();
    let look = w.observe(100)["look"]["id"].clone();
    assert!(look.is_number());
    assert!(w.observe(105)["look"].is_null());
    w.send(105, json!({"kind":"suspend"}));
    let next = w.observe(110)["look"]["id"].clone();
    assert!(next.is_number() && next != look);
    assert_eq!(w.send(111, json!({"kind":"looked","id":look,"ok":true}))["accepted"], false);
    assert_eq!(w.send(111, json!({"kind":"looked","id":next,"ok":true}))["accepted"], true);
}

#[test]
fn suspending_drops_a_plan_nobody_asked_for_but_not_an_accepted_one() {
    let (mut w, id) = Watch::proposed();
    w.send(116, json!({"kind":"suspend"}));
    assert!(w.answer(&id)["offer"].is_null());
    let (mut w, _, refresh) = Watch::accepted();
    w.send(116, json!({"kind":"suspend"}));
    assert_eq!(w.answer(&refresh)["switch"], true);
    // The question about vias may still be open.
    let (mut w, id) = Watch::proposed();
    w.answer(&id);
    w.send(116, json!({"kind":"take","id":id}));
    w.send(116, json!({"kind":"suspend"}));
    assert!(w.send(117, json!({"kind":"refresh","id":id}))["refresh"].is_number());
}

#[test]
fn a_failed_or_senseless_plan_waits_before_the_next_one() {
    for (down, wait) in [(true, 30), (false, 120)] {
        let (mut w, id) = Watch::proposed();
        w.send(116, json!({"kind":"planned","id":id,"active":true,"down":down}));
        // The trip ends 220 s after its start, so only the short wait can be seen from the fixes.
        let again = (120..=200).step_by(5).find(|&t| w.observe(t)["plan"].is_number());
        assert_eq!(again, (wait == 30).then_some(150), "{wait}");
    }
}

#[test]
fn a_way_must_arrive_in_time_and_not_turn_straight_back() {
    let sensible = |way: Value, end: Value, planned: bool| {
        let way: watch::Way = serde_json::from_value(way).unwrap();
        way.sensible(100_000., end.as_f64(), planned, Some(5))
    };
    let at = |m: f64| [point(m)[1], point(m)[0]];
    let way = |arrival, exit: Value| {
        json!({"arrival":arrival,"exit":exit,
        "from":at(0.),"onward":[at(600.),at(150.)]})
    };
    let end = json!(990_000);
    assert!(sensible(way(990_000 + 1_800_000, json!(9)), end.clone(), false));
    assert!(!sensible(way(990_000 + 1_800_001, json!(9)), end.clone(), false));
    // The journey followed can no longer be made, or its end is unknown: measured from now.
    for end in [json!(50_000), Value::Null] {
        assert!(sensible(way(1_900_000, json!(9)), end.clone(), false));
        assert!(!sensible(way(1_900_001, json!(9)), end, false));
    }
    assert!(!sensible(way(300_000, Value::Null), end.clone(), true));
    assert!(!sensible(way(300_000, json!(5)), end.clone(), false));
    assert!(sensible(way(300_000, json!(5)), end.clone(), true));
    let mut on = way(300_000, json!(5));
    on["onward"] = json!([at(600.), at(5000.)]);
    assert!(sensible(on, end.clone(), false));
    let mut through = way(300_000, json!(5));
    through["through"] = json!(true);
    assert!(sensible(through, end, false));
}

#[test]
fn another_run_of_the_planned_line_replaces_it_and_plans_on_only_before_the_last_ride() {
    let run = whole("a", 0);
    let mine = json!({"keys":["p"],"exit":9,"line":"12","stations":["x","y","z"]});
    let next = json!({"keys":["q"],"exit":4,"line":"20","stations":["z","w"]});
    let swap = |run: &Value, rides: Value| {
        let mut w = Watch::default();
        (100..=120).step_by(5).find_map(|t| {
            let out = w.send_with(t, json!({"kind":"observe","active":true,"available":true,"rides":rides}), run);
            out["replace"].is_array().then_some(out)
        })
    };
    for (rides, plans) in [(json!([mine]), false), (json!([mine, next]), true)] {
        let out = swap(&run, rides).unwrap();
        assert_eq!(out["replace"], json!([0, 0]));
        assert_eq!(out["taken"], "a");
        assert_eq!(out["plan"].is_number(), plans);
    }
    let change = |f: &dyn Fn(&mut Value)| {
        let mut other = run.clone();
        f(&mut other["trip"]);
        other
    };
    for other in [
        change(&|t| t["cancelled"] = json!(true)),
        change(&|t| t["line"] = json!("11")),
        change(&|t| t["calls"][2]["station"] = json!("elsewhere")),
        change(&|t| t["calls"][1]["skipped"] = json!(true)),
    ] {
        assert!(swap(&other, json!([mine])).is_none(), "{other}");
    }
    // They are on it, but it has not come to their first stop yet, or is past their last one.
    let longer = change(&|t| {
        t["calls"].as_array_mut().unwrap().push(json!({"seq":12,"station":"e","ll":point(2600.),"arr":290}));
    });
    for (stations, is) in [(["y", "z"], true), (["z", "e"], false), (["x", "y"], false)] {
        let mut ride = mine.clone();
        ride["stations"] = json!(stations);
        assert_eq!(swap(&longer, json!([ride])).is_some(), is, "{ride}");
    }
    for stations in [json!(["x"]), json!(["x", "", "z"])] {
        let mut ride = mine.clone();
        ride["stations"] = stations;
        assert!(swap(&run, json!([ride])).is_none(), "{ride}");
    }
    let mut own = mine.clone();
    own["keys"] = json!(["a"]);
    assert!(swap(&run, json!([own])).is_none(), "the planned one itself");
}

fn encoded(points: &[Point]) -> String {
    let (mut out, mut was) = (String::new(), [0_i64; 2]);
    for p in points {
        for (k, d) in [(1, 0), (0, 1)] {
            let v = (p[k] * 1e7).round() as i64;
            let mut n = ((v - was[d]) << 1) ^ ((v - was[d]) >> 63);
            was[d] = v;
            while n >= 32 {
                out.push(char::from((n & 31 | 32) as u8 + 63));
                n >>= 5;
            }
            out.push(char::from(n as u8 + 63));
        }
    }
    out
}

#[test]
fn a_whole_trip_is_followed_along_its_way_or_from_stop_to_stop() {
    let fixes = ride();
    let on = |t: &Value| detect(&fixes, std::slice::from_ref(t))["decision"].clone();
    let given = on(&trip("a", 0));
    let same = |t: &Value| {
        let d = on(t);
        assert_eq!(d["kind"], "ride", "{t}");
        for key in ["boardSeq", "lastSeq", "nextSeq"] {
            assert_eq!(d["match"][key], given["match"][key], "{key} {t}");
        }
        assert!((d["match"]["km"].as_f64().unwrap() - given["match"]["km"].as_f64().unwrap()).abs() < 0.001, "{t}");
    };
    same(&whole("a", 0));
    let mut way = whole("a", 0);
    way["trip"]["path"] = json!(encoded(&[point(0.), point(300.), point(600.), point(1500.), point(2000.)]));
    way["trip"]["pathAt"] = json!([0, 2, 4]);
    same(&way);
    // Known only where its way does not lead past them.
    way["trip"]["calls"][1].as_object_mut().unwrap().remove("ll");
    same(&way);
    // What a way says of its stops must be so. Else it is none, wherever it leads.
    way = whole("a", 0);
    way["trip"]["path"] = json!(encoded(&[[7.5, 47.], [7.5, 47.01], [7.5, 47.02]]));
    for at in [json!([0, 1, 3]), json!([0, 2, 1]), json!([0, 2]), json!([])] {
        way["trip"]["pathAt"] = at;
        same(&way);
    }
    way["trip"]["path"] = json!("no path");
    same(&way);
    way = whole("a", 0);
    way["trip"]["calls"][1].as_object_mut().unwrap().remove("ll");
    assert_eq!(on(&way)["match"]["lastSeq"], 5, "a stop nobody knows the place of is where the one before it is");
    way = whole("a", 0);
    way["trip"]["calls"][1]["skipped"] = json!(true);
    assert_eq!(on(&way)["match"]["lastSeq"], 3);
}

#[test]
fn a_trip_nobody_can_be_placed_on_leaves_it_open() {
    let mut lone = whole("lone", 0);
    lone["trip"]["calls"].as_array_mut().unwrap().truncate(1);
    let mut nowhere = whole("nowhere", 0);
    for i in 1..3 {
        nowhere["trip"]["calls"][i].as_object_mut().unwrap().remove("ll");
    }
    let mut planned = trip("p", 0);
    planned["planned"] = json!(true);
    for unknown in [lone, nowhere] {
        let d = |cands: &[Value]| detect(&ride(), cands)["decision"]["kind"].clone();
        assert_eq!(d(std::slice::from_ref(&unknown)), "unsure", "{unknown}");
        assert_eq!(d(&[trip("a", 0), unknown.clone()]), "unsure", "{unknown}");
        assert_eq!(d(&[planned.clone(), unknown]), "planned");
    }
}

#[test]
fn nobody_sits_in_a_cancelled_one_and_the_next_of_its_line_takes_its_place() {
    let mut planned = trip("p", 0);
    planned["planned"] = json!(true);
    let mut off = planned.clone();
    off["cancelled"] = json!(true);
    let mut near = whole("p", 0);
    near["trip"]["cancelled"] = json!(true);
    let d = |cands: &[Value]| detect(&ride(), cands)["decision"].clone();
    assert_eq!(d(&[planned.clone(), whole("a", 0)])["kind"], "planned", "of two alike the planned one is theirs");
    let found = d(&[off.clone(), near.clone(), whole("a", 0)]);
    assert_eq!((&found["kind"], &found["match"]["key"]), (&json!("ride"), &json!("a")));
    for gone in [&off, &near] {
        assert_eq!(d(std::slice::from_ref(gone))["kind"], "none", "{gone}");
    }
    let mine = json!({"keys":["p"],"exit":9,"line":"12","stations":["x","y","z"]});
    let swap = |p: &Value| {
        let mut w = Watch::default();
        (100..=120).step_by(5).find_map(|t| {
            let observe = json!({"kind":"observe","active":true,"available":true,"rides":[mine]});
            let out = w.send_all(t, observe, &[p.clone(), near.clone(), whole("a", 0)]);
            out["replace"].is_array().then(|| out["taken"].clone())
        })
    };
    assert_eq!(swap(&planned), None);
    assert_eq!(swap(&off), Some(json!("a")));
}

#[test]
fn nearby_vehicles_are_picked_by_their_way_and_the_travellers() {
    let v = |key: &str, from: f64, to: f64| json!({"key":key,"from":point(from),"to":point(to)});
    let pick = |vehicles: Vec<Value>, more: Value| {
        let mut q = json!({"here":point(0.),"heading":0,"limit":2,"vehicles":vehicles});
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        let out = ask(json!({"ask":"pick","now":0,"pick":q}));
        let rows: Vec<_> = out["picks"].as_array().unwrap().iter().map(|p| p["index"].as_u64().unwrap()).collect();
        (rows, out["crowded"] == true)
    };
    let mut extra = v("extra", 0., 900.);
    extra["extra"] = json!(true);
    let all = vec![v("near", 300., 900.), v("back", 900., 0.), v("here", 0., 900.), extra, v("far", 401., 900.)];
    assert_eq!(pick(all.clone(), json!({})), (vec![2, 0], false));
    assert_eq!(pick(all.clone(), json!({"heading":null,"limit":5})).0, [1, 2, 0]);
    assert_eq!(pick(all, json!({"wide":800,"limit":5})).0, [2, 0, 4, 1]);
    // Its drawn position, or the hop after this one, brings it near.
    let mut drawn = v("drawn", 5000., 9000.);
    drawn["point"] = json!(point(10.));
    let mut standing = v("standing", 700., 700.);
    standing["next"] = json!(point(-700.));
    assert_eq!(pick(vec![drawn, standing.clone()], json!({})).0, [0]);
    assert_eq!(pick(vec![standing], json!({"heading":180})).0, [0]);
    let crowd: Vec<_> = (0..4).map(|i| v(&i.to_string(), 0., 900.)).collect();
    assert_eq!(pick(crowd.clone(), json!({})), (vec![0, 1], true));
    assert!(!pick(vec![crowd[0].clone(), crowd[0].clone(), crowd[0].clone()], json!({})).1, "one trip, drawn thrice");
}

#[test]
fn replanning_keeps_dismissals_but_rejects_old_lookups_and_plans() {
    let (mut w, id) = Watch::proposed();
    assert_eq!(w.answer(&id)["offer"], id);
    assert!(w.send(116, json!({"kind":"dismiss"}))["offer"].is_null());
    w.send(117, json!({"kind":"replan"}));
    let lookup = w.observe(120)["look"]["id"].clone();
    assert!(w.observe(135)["plan"].is_null());
    w.send(135, json!({"kind":"clock"}));
    assert_eq!(w.send(135, json!({"kind":"looked","id":lookup,"ok":true}))["accepted"], false);
    assert_ne!(w.observe(140)["look"]["id"], lookup);
}
#[test]
fn expired_offers_and_cancelled_refreshes_cannot_switch() {
    let (mut w, id) = Watch::proposed();
    w.answer(&id);
    assert_eq!(w.send(177, json!({"kind":"take","id":id}))["accepted"], false);
    let (mut w, _, refresh) = Watch::accepted();
    w.send(116, json!({"kind":"cancel"}));
    assert_eq!(w.answer(&refresh)["switch"], false);
}
#[test]
fn who_stays_on_past_their_stop_is_offered_the_way_on_from_there() {
    let plan = |exit: i32| {
        let mut w = Watch::default();
        let rides = json!([{"keys":["a"],"exit":exit}]);
        let event = json!({"kind":"observe","active":true,"available":true,"rides":rides});
        [100, 110, 115].iter().any(|&t| w.send(t, event.clone())["plan"].is_number())
    };
    assert!(plan(3));
    assert!(!plan(9), "their stop is still ahead");
}
#[test]
fn a_through_ride_is_never_offered_as_an_alternative() {
    let mut w = Watch::default();
    for t in [100, 115, 130] {
        let out = w.send(
            t,
            json!({"kind":"observe","active":true,"available":true,
            "rides":[{"keys":["a","b"],"exit":3}]}),
        );
        assert!(out["plan"].is_null());
    }
}
