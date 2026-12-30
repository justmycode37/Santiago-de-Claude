//! Joining a friend's trip (docs/journeys.md). Times in seconds, indices into the app's own lists.
use serde::{Deserialize, Serialize};
#[cfg(any(test, feature = "bindings"))]
use serde_json::json;
use serde_json::Value;
use std::cmp::Reverse;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Calls(Calls),
    Access(Access),
    Best(Best),
    Change(Change),
    Keep(Keep),
    Batches(Batches),
    Rank(Rank),
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Calls {
    now: f64,
    margin_s: i32,
    rides: Vec<Ride>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Access {
    by: u32,
    walk_s: u32,
    max_walk_min: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Best {
    ways: Vec<Feeder>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    by: u32,
    arr: u32,
    walk_s: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Keep {
    now: f64,
    dep: u32,
    at: u32,
    until: u32,
    theirs: Vec<String>,
    mine: Vec<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Batches {
    legs: Vec<usize>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Rank {
    now: f64,
    ways: Vec<Way>,
    alone: Vec<Solo>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Ride {
    from: u32,
    to: u32,
    stay: bool,
    calls: Vec<Call>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Call {
    seq: u32,
    dep: Option<u32>,
    skipped: bool,
    metres: Option<f64>, // absent without a position for the platform
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Stop {
    ride: usize,
    call: usize,
    own: bool,
    walk: bool,
    by: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Feeder {
    dep: u32,
    transfers: u32,
    rides: Vec<Leg>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Leg {
    cancelled: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Departure {
    dep: Option<u32>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Selection {
    index: Option<usize>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Transfer {
    fits: bool,
    by: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    way: Option<usize>,
    solo: Option<usize>,
    offered: bool,
    extra_s: i64,
    together_s: i64,
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Calls(q) => crate::json(q.stops()),
        Question::Access(q) => crate::json(q.departure()),
        Question::Best(q) => crate::json(q.selection()),
        Question::Change(q) => crate::json(q.transfer()),
        Question::Keep(q) => crate::json(q.keep()),
        Question::Batches(q) => crate::json(q.batches()),
        Question::Rank(q) => crate::json(rank(q.now, &q.ways, &q.alone)),
    }
}

impl Calls {
    fn stops(self) -> Vec<Stop> {
        let Self { now, margin_s, rides } = self;
        let mut stops = Vec::new();
        for (ride, r) in rides.iter().enumerate() {
            for (call, c) in r.calls.iter().enumerate() {
                let (Some(dep), Some(metres)) = (c.dep, c.metres) else { continue };
                let own = c.seq >= r.from;
                if c.seq >= r.to || c.skipped || f64::from(dep) <= now || (r.stay && !own) {
                    continue;
                }
                let by = dep.saturating_sub(margin_s.max(60) as u32);
                stops.push(Stop { ride, call, own, walk: metres < 1500., by });
            }
        }
        // Earlier stops on the same train are useful too, but try their part first if space runs out.
        if stops.len() > 60 {
            stops.sort_by_key(|s| !s.own);
            stops.truncate(60);
        }
        stops
    }
}

impl Access {
    fn departure(self) -> Departure {
        let dep = self.by.checked_sub(self.walk_s).filter(|_| f64::from(self.walk_s) <= self.max_walk_min * 60.);
        Departure { dep }
    }
}

impl Best {
    fn selection(self) -> Selection {
        let index = self
            .ways
            .iter()
            .enumerate()
            .filter(|(_, w)| !w.rides.is_empty() && !w.rides.iter().any(|r| r.cancelled))
            .min_by_key(|(_, w)| 180 * i64::from(w.transfers) - i64::from(w.dep))
            .map(|(i, _)| i);
        Selection { index }
    }
}

impl Change {
    fn transfer(self) -> Transfer {
        let Self { by, arr, walk_s } = self;
        Transfer { fits: arr <= by && walk_s <= by - arr, by: by.saturating_sub(walk_s) }
    }
}

impl Keep {
    fn keep(self) -> bool {
        // If already aboard one of their trains, an earlier stop accounts for this way.
        f64::from(self.dep) >= self.now
            && self.until.saturating_sub(self.at) >= 300
            && !self.mine.iter().any(|id| self.theirs.contains(id))
    }
}

impl Batches {
    fn batches(self) -> Vec<Vec<usize>> {
        let mut batches: Vec<Vec<usize>> = Vec::new();
        let mut room: usize = 0;
        for (i, n) in self.legs.into_iter().enumerate() {
            if i == 0 || n > room {
                batches.push(vec![]);
                room = 100;
            }
            batches.last_mut().unwrap().push(i);
            room = room.saturating_sub(n);
        }
        batches
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Way {
    dep: i64,
    at: u32,
    until: u32,
    transfers: u32,
    walk_m: u32,
    checked: bool,
    runs: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Solo {
    dep: u32,
    ride: bool,
    checked: bool,
    runs: bool,
}

impl Way {
    fn together(&self) -> i64 {
        i64::from(self.until) - i64::from(self.at)
    }

    fn better(&self, other: &Self) -> bool {
        if self.together() != other.together() {
            // Five minutes earlier is no loss if it buys more time together.
            return self.together() > other.together() && self.dep >= other.dep.saturating_sub(300);
        }
        let order = |w: &Way| (Reverse(w.dep), w.transfers, w.walk_m);
        order(self) < order(other)
    }
}

fn rank(now: f64, ways: &[Way], alone: &[Solo]) -> Vec<Row> {
    let solo = alone
        .iter()
        .enumerate()
        .filter(|(_, s)| s.ride && s.runs && f64::from(s.dep) >= now)
        .min_by_key(|(_, s)| Reverse((s.checked, s.dep)));
    let mut rows = Vec::new();
    let mut first_extra = None;
    // An unchecked way can neither displace nor come before a checked one.
    for checked in [true, false] {
        let running = || ways.iter().enumerate().filter(|(_, w)| w.checked == checked && w.runs);
        let mut kept: Vec<_> = running().filter(|(_, w)| !running().any(|(_, b)| b.better(w))).collect();
        kept.sort_by_key(|(_, w)| Reverse(w.dep));
        let mut last: Option<&Way> = None;
        for (way, w) in kept {
            let offered = last.is_none_or(|l| w.together() - l.together() >= l.dep.saturating_sub(w.dep));
            if offered {
                last = Some(w);
            }
            let extra = solo.map_or(0, |(_, s)| i64::from(s.dep).saturating_sub(w.dep).max(0));
            first_extra.get_or_insert(extra);
            rows.push(Row { way: Some(way), solo: None, offered, extra_s: extra, together_s: w.together() });
        }
        if let Some((index, s)) = solo {
            if checked == s.checked && first_extra.is_none_or(|extra| extra >= 300) {
                rows.push(Row { way: None, solo: Some(index), offered: true, extra_s: 0, together_s: 0 });
            }
        }
    }
    rows
}

#[cfg(feature = "bindings")]
pub(super) fn schema() -> Value {
    use schemars::schema_for;
    json!({
        "intent": schema_for!(Question),
        "actions": {
            "calls":schema_for!(Vec<Stop>),
            "access":schema_for!(Departure),
            "best":schema_for!(Selection),
            "change":schema_for!(Transfer),
            "keep":schema_for!(bool),
            "batches":schema_for!(Vec<Vec<usize>>),
            "rank":schema_for!(Vec<Row>),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(feature = "bindings")]
    #[test]
    fn each_join_action_takes_a_named_request_and_exposes_its_reply() {
        let contract = schema();
        let actions = contract["actions"].as_object().unwrap();
        let variants = contract["intent"]["oneOf"].as_array().unwrap();
        assert_eq!(variants.len(), actions.len());
        for variant in variants {
            let name = variant["required"][0].as_str().unwrap();
            let request = variant["properties"][name]["$ref"].as_str().unwrap();
            assert_eq!(request.rsplit('/').next().unwrap().to_lowercase(), name);
            assert!(actions.contains_key(name));
        }
    }

    fn ask(q: Value) -> Value {
        let reply: Value = serde_json::from_str(&crate::answer(&json!({"join": q}).to_string())).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    #[test]
    fn boarding_before_the_friend_is_possible_except_on_a_continuation() {
        let calls = json!([
            {"seq":0,"dep":400,"skipped":false,"metres":1},
            {"seq":1,"dep":500,"skipped":false,"metres":1499.9},
            {"seq":2,"dep":600,"skipped":false,"metres":1500},
            {"seq":3,"dep":700,"skipped":true,"metres":10},
            {"seq":4,"skipped":false,"metres":10},
            {"seq":5,"dep":800,"skipped":false},
            {"seq":6,"dep":900,"skipped":false,"metres":10}
        ]);
        let rides = [false, true].map(|stay| json!({"from":2,"to":6,"stay":stay,"calls":calls}));
        assert_eq!(
            ask(json!({"calls":{"now":400,"marginS":0,"rides":rides}})),
            json!([
                {"ride":0,"call":1,"own":false,"walk":true,"by":440},
                {"ride":0,"call":2,"own":true,"walk":false,"by":540},
                {"ride":1,"call":2,"own":true,"walk":false,"by":540}
            ])
        );
    }

    #[test]
    fn the_sixty_stop_limit_preserves_the_friends_part_first() {
        let calls: Vec<_> = (0..63).map(|seq| json!({"seq":seq,"dep":900,"metres":10,"skipped":false})).collect();
        let ride = json!({"from":60,"to":63,"stay":false,"calls":calls});
        let stops = ask(json!({"calls":{"now":100,"marginS":125,"rides":[ride]}}));
        assert_eq!(stops.as_array().unwrap().len(), 60);
        assert_eq!(stops[0]["by"], 775);
        assert_eq!([0, 2, 3, 59].map(|i| stops[i]["call"].as_u64().unwrap()), [60, 62, 0, 56]);
    }

    #[test]
    fn the_walk_can_use_the_whole_allowance_but_not_the_margin() {
        let access = |s| ask(json!({"access":{"by":900,"walkS":s,"maxWalkMin":5}}));
        assert_eq!(access(300), json!({"dep":600}));
        assert_eq!(access(301), json!({"dep":null}));
        assert_eq!(ask(json!({"access":{"by":900,"walkS":330,"maxWalkMin":5.5}})), json!({"dep":570}));
        let transfer = |arr| ask(json!({"change":{"by":900,"arr":arr,"walkS":90}}));
        assert_eq!(transfer(810), json!({"fits":true,"by":810}));
        assert_eq!(transfer(811), json!({"fits":false,"by":810}));
    }

    #[test]
    fn a_change_costs_three_minutes_and_ties_keep_engine_order() {
        let bus = |dep, transfers| json!({"dep":dep,"transfers":transfers,"rides":[{"cancelled":false}]});
        let off = json!({"dep":900,"transfers":0,"rides":[{"cancelled":false},{"cancelled":true}]});
        let walk = json!({"dep":990,"transfers":0,"rides":[]});
        assert_eq!(ask(json!({"best":{"ways":[off,walk]}})), json!({"index":null}));
        assert_eq!(ask(json!({"best":{"ways":[off,walk,bus(500,0),bus(680,1)]}})), json!({"index":2}));
        assert_eq!(ask(json!({"best":{"ways":[bus(500,0),bus(681,1)]}})), json!({"index":1}));
    }

    #[test]
    fn skip_departed_ways_short_meetings_and_repeat_boardings() {
        let keep = |now, until, id| {
            ask(json!({"keep":{"now":now,"dep":100,"at":500,"until":until,
            "theirs":["IC8","S3"],"mine":["bus",id]}}))
        };
        assert_eq!(keep(100., 800, "S1"), true);
        assert_eq!(keep(100.1, 800, "S1"), false);
        assert_eq!(keep(100., 799, "S1"), false);
        assert_eq!(keep(100., 800, "S3"), false);
        assert_eq!(ask(json!({"batches":{"legs":[30,70,2,99,1]}})), json!([[0, 1], [2], [3, 4]]));
        assert_eq!(ask(json!({"batches":{"legs":[]}})), json!([]));
    }

    fn way(dep: i64, together: u32) -> Value {
        json!({"dep":dep,"at":1000,"until":1000+together,"walkM":100,"transfers":1,"checked":true,"runs":true})
    }

    #[test]
    fn compare_with_the_last_offer_even_after_a_hidden_way() {
        let ways = [(90, 230), (0, 111), (56, 190), (30, 173), (100, 243)].map(|(e, t)| way(-e * 60, t * 60));
        let rows = ask(json!({"rank":{"now":0,"ways":ways,"alone":[]}}));
        let order: Vec<_> = rows.as_array().unwrap().iter().map(|r| json!([r["way"], r["offered"]])).collect();
        assert_eq!(json!(order), json!([[1, true], [3, true], [2, false], [0, false], [4, true]]));
    }

    #[test]
    fn five_minutes_is_a_tie_then_prefer_fewer_changes_then_less_walking() {
        let mut ways = [way(900, 500), way(600, 501), way(600, 501), way(600, 501), way(599, 501)];
        ways[1]["transfers"] = json!(2);
        ways[2]["walkM"] = json!(101);
        let rows = ask(json!({"rank":{"now":0,"ways":ways,"alone":[]}}));
        assert_eq!(rows, json!([{"way":3,"solo":null,"offered":true,"extraS":0,"togetherS":501}]));
    }

    #[test]
    fn a_cancelled_solo_neither_blocks_a_new_search_nor_counts_as_time_saved() {
        let cancelled = json!({"dep":900,"ride":true,"checked":true,"runs":false});
        let unchecked = json!({"dep":700,"ride":true,"checked":false,"runs":true});
        let rank = |ways, alone| ask(json!({"rank":{"now":100,"ways":ways,"alone":alone}}));
        assert_eq!(rank(json!([]), json!([cancelled])), json!([]));
        assert_eq!(rank(json!([]), json!([cancelled, unchecked]))[0]["solo"], 1);
        assert_eq!(
            rank(json!([way(300, 600)]), json!([cancelled])),
            json!([{"way":0,"solo":null,"offered":true,"extraS":0,"togetherS":600}])
        );
    }

    #[test]
    fn only_what_runs_can_displace_a_checked_way_and_the_solo_saving_is_inclusive() {
        let mut ways = [way(900, 800), way(800, 700), way(300, 600)];
        ways[0]["runs"] = json!(false);
        ways[1]["checked"] = json!(false);
        let solo = |dep, ride, checked| json!({"dep":dep,"ride":ride,"checked":checked,"runs":true});
        let ranked = |dep| {
            ask(json!({"rank":{"now":100.5,"ways":ways,"alone":[
                solo(850,true,false), solo(880,false,true), solo(dep,true,true), solo(100,true,true)
            ]}}))
        };
        assert_eq!(
            ranked(600),
            json!([
                {"way":2,"solo":null,"offered":true,"extraS":300,"togetherS":600},
                {"solo":2,"way":null,"offered":true,"extraS":0,"togetherS":0},
                {"way":1,"solo":null,"offered":true,"extraS":0,"togetherS":700}
            ])
        );
        assert_eq!(ranked(599).as_array().unwrap().len(), 2);
        assert_eq!(ask(json!({"rank":{"now":100.5,"ways":[],"alone":[solo(100,true,true)]}})), json!([]));
    }
}
