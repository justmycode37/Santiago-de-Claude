use super::*;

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
fn discarded_location_cannot_confirm_the_same_ride_twice() {
    let mut fixes = ride();
    let mut coarse = fix(115, 950.);
    coarse["acc"] = json!(100);
    fixes.push(coarse);
    // Sensor time is five minutes ahead of timetable time.
    let check = |fs: &[Value]| {
        ask(json!({"ask":"detect","fixes":fs, "cands":[trip("a",0)],
        "now":115000, "seen":{"key":"a","at":400000,"n":1}, "fixAt":415000}))
    };
    assert_eq!(check(&fixes)["seen"]["n"], 1);
    fixes.last_mut().unwrap()["acc"] = json!(10);
    assert_eq!(check(&fixes)["sure"], true);
}

#[test]
fn confirmation_counts_new_fixes_only_and_resets_on_gap_change_or_doubt() {
    let check = |seen: Value, at: Value, crowded| {
        ask(json!({"ask":"detect","fixes":ride(),
        "cands":[trip("a",0)],"now":117000,"seen":seen,"fixAt":at,"crowded":crowded}))
    };
    let first = check(Value::Null, Value::Null, false);
    assert_eq!(first["seen"], json!({"key":"a","at":100000.0,"n":1}));
    assert_eq!(first["sure"], false);
    let again = |at| check(first["seen"].clone(), json!(at), false);
    for at in [100000, 114999] {
        assert_eq!(again(at)["seen"], first["seen"]);
    }
    assert_eq!(again(115000)["sure"], true);
    assert_eq!(again(190000)["seen"]["n"], 2);
    assert_eq!(again(190001)["sure"], false);
    assert_eq!(check(json!({"key":"b","at":0,"n":2}), json!(15000), false)["sure"], false);
    assert!(check(first["seen"].clone(), json!(115000), true)["seen"].is_null());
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
