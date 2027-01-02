//! An app without a screen: it keeps and sends what the three apps do and carries out what the rules say, and decides nothing (docs/shared-logic.md).
//! Its engine is asked through the same session as theirs, and its rules through the same door.
use super::town::{self, Files, Spot, RELEASE};
use super::world::World;
use crate::session::{Do, Rules, Said, Session};
use crate::{pb, FORMAT};
use base64::{engine::general_purpose::STANDARD, Engine};
use pb::{leg::Kind, plan_request::Start};
use prost::Message;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::Arc;

pub fn rule(q: Value) -> Value {
    let mut said: Value = serde_json::from_str(&kante_rules::answer(&q.to_string())).unwrap();
    assert!(said["wrong"].is_null(), "{} of {q}", said["wrong"]);
    said["is"].take()
}
/// What outlives the app.
#[derive(Clone, Default)]
pub struct Disk {
    timetable: bool,
    noted: Option<String>,
    /// The followed journey, which of the questions it is the answer to, and what the rules want kept beside it.
    pub trip: Option<(Arc<Trip>, String)>,
}
/// A followed journey.
#[derive(Clone)]
pub struct Trip {
    /// As the engine planned it, and by what was heard last.
    plan: pb::Journey,
    pub legs: Vec<pb::Leg>,
    /// The number of the question that it came of.
    pub asked: u32,
    /// What the engine said of it last, what was heard of its vehicles, and the walks that were asked for again on the way, as the rules are told of them.
    said: Option<pb::JourneySaid>,
    heard: BTreeMap<String, Value>,
    ways: Vec<Value>,
}
pub fn ride(l: &pb::Leg) -> Option<&pb::RideLeg> {
    match &l.kind {
        Some(Kind::Ride(r)) => Some(r),
        _ => None,
    }
}
pub fn walk(l: &pb::Leg) -> Option<&pb::Walk> {
    match &l.kind {
        Some(Kind::Walk(w)) => Some(w),
        _ => None,
    }
}
pub fn calls(r: &pb::RideLeg) -> impl Iterator<Item = &pb::StopCall> {
    r.from.iter().chain(&r.intermediate).chain(&r.to)
}
fn ll(c: &pb::Coord) -> [f64; 2] {
    [f64::from(c.lat_e7) * 1e-7, f64::from(c.lon_e7) * 1e-7]
}
pub fn stands(c: &pb::StopCall) -> [f64; 2] {
    ll(c.quay.as_ref().unwrap().pos.as_ref().unwrap())
}
pub fn ends(w: &pb::Walk) -> [[f64; 2]; 2] {
    [&w.from, &w.to].map(|p| ll(p.as_ref().unwrap().pos.as_ref().unwrap()))
}
/// When (s). Who is in the vehicle already and gets off at the next stop has a ride that begins and ends with the arrival there.
pub fn leaves(r: &pb::RideLeg) -> i64 {
    let from = r.from.as_ref().unwrap();
    from.dep.or(from.arr).unwrap().into()
}
fn key(r: &pb::RideLeg) -> String {
    format!("{}|{}", r.trip_id, r.service_date)
}
fn metres(a: [f64; 2], b: [f64; 2]) -> f64 {
    town::apart(town::spot(a), town::spot(b))
}
fn station(c: &pb::StopCall) -> &str {
    &c.quay.as_ref().unwrap().station_id
}

impl Trip {
    fn new(plan: pb::Journey, asked: u32) -> Self {
        Self { legs: plan.legs.clone(), said: plan.said.clone(), plan, asked, heard: BTreeMap::new(), ways: vec![] }
    }
    pub fn rides(&self) -> impl Iterator<Item = (usize, &pb::RideLeg)> {
        self.legs.iter().enumerate().filter_map(|(i, l)| Some((i, ride(l)?)))
    }
    pub fn dep(&self) -> u32 {
        self.plan.dep
    }
    pub fn keys(&self) -> Vec<String> {
        self.rides().map(|r| key(r.1)).collect()
    }
    /// As the rules are told of it.
    fn told(&self) -> Value {
        json!({"journey":base64(&self.plan),"said":self.said.as_ref().map(base64),"heard":self.heard.values().collect::<Vec<_>>(),"ways":self.ways,"pace":1.3})
    }
    /// When it is over by what is known now (s).
    pub fn end(&self, now: i64) -> i64 {
        rule(json!({"follow":{"lay":{"trip":self.told(),"now":now / 1000,"bare":true}}}))["end"].as_f64().unwrap()
            as i64
    }
    /// The live times of one of its vehicles, asked for at this time.
    fn hear(&mut self, t: &pb::Trip, at: i64) {
        let id = format!("{}|{}", t.trip_id, t.service_date);
        self.heard.insert(id.clone(), json!({"trip":base64(t),"at":at / 1000}));
        for l in &mut self.legs {
            let Some(Kind::Ride(r)) = l.kind.as_mut().filter(|k| matches!(k, Kind::Ride(r) if key(r) == id)) else {
                continue;
            };
            r.cancelled = t.cancelled;
            for c in r.from.iter_mut().chain(&mut r.intermediate).chain(&mut r.to) {
                let Some(now) = t.calls.iter().find(|n| n.seq == c.seq) else { continue };
                *c = now.clone();
            }
        }
    }
    /// The ride of this leg by another vehicle that stops at both of its ends.
    fn swap(&mut self, leg: usize, t: &pb::Trip) {
        let Some(Kind::Ride(r)) = &mut self.plan.legs[leg].kind else { return };
        let find = |c: &Option<pb::StopCall>| t.calls.iter().position(|n| station(n) == station(c.as_ref().unwrap()));
        let Some((a, b)) = find(&r.from).zip(find(&r.to)).filter(|(a, b)| a < b) else { return };
        (r.trip_id, r.service_date, r.cancelled) = (t.trip_id.clone(), t.service_date.clone(), t.cancelled);
        (r.from, r.to) = (Some(t.calls[a].clone()), Some(t.calls[b].clone()));
        r.intermediate = t.calls[a + 1..b].to_vec();
        self.legs[leg] = self.plan.legs[leg].clone();
        self.said.iter_mut().for_each(|s| s.rides.retain(|r| r.first_leg as usize != leg));
    }
    /// It as the engine is asked for it again.
    fn held(&self) -> pb::HeldJourney {
        let leg = |(was, l): (&pb::Leg, &pb::Leg)| match (ride(l), walk(l)) {
            (Some(r), _) => {
                let ends = |r: &pb::RideLeg| (r.from.clone().unwrap_or_default(), r.to.clone().unwrap_or_default());
                let ((from, to), (now, then)) = (ends(ride(was).unwrap()), ends(r));
                let at = self.heard.get(&key(r)).map(|h| h["at"].as_u64().unwrap() as u32);
                pb::held_leg::Kind::Ride(pb::HeldRide {
                    trip_id: r.trip_id.clone(),
                    service_date: r.service_date.clone(),
                    from_seq: from.seq,
                    to_seq: to.seq,
                    dep: from.dep,
                    arr: to.arr,
                    stay_on_board: r.stay_on_board,
                    onboard: r.onboard,
                    last_dep: now.dep.filter(|_| at.is_some()),
                    last_arr: then.arr.filter(|_| at.is_some()),
                    last_at: at,
                    cancelled: r.cancelled,
                })
            }
            (_, w) => pb::held_leg::Kind::Walk(w.map_or_else(Default::default, |w| pb::HeldWalk {
                kind: w.kind,
                dep: w.dep,
                duration_s: w.duration_s,
                distance_m: w.distance_m,
                door: w.door.is_some(),
            })),
        };
        let legs = self.plan.legs.iter().zip(&self.legs).map(|l| pb::HeldLeg { kind: Some(leg(l)) }).collect();
        pb::HeldJourney { legs, said: self.said.clone() }
    }
}
/// The valley has no map. Each walk in it is a road straight there.
fn on_roads(mut plan: pb::Journey) -> pb::Journey {
    for l in &mut plan.legs {
        if let Some(Kind::Walk(w)) = &mut l.kind {
            let line = ends(w).map(town::coord).map(|c| (c.lat_e7, c.lon_e7));
            (w.geometry, w.approximate) = (kante_core::geo::polyline::encode(line), false);
        }
    }
    plan
}
fn base64(m: &impl Message) -> String {
    STANDARD.encode(m.encode_to_vec())
}

/// What the engine was asked for, and why.
enum Asked {
    /// A journey to go by, for the planner's ticket.
    Trip(u64, u32),
    /// Its live times, for this `hear`, asked for at this time and of these vehicles.
    Live(u32, i64, Vec<String>),
    Walk(Value),
    Around(Value),
    Way(Value),
}

pub struct Phone {
    engine: Session<Files>,
    ids: u64,
    /// Files on their way: when they come, and what (status 0: nothing).
    files: Vec<(i64, u64, u32, Vec<u8>)>,
    /// Answers of the engine that reach the app at this time.
    answers: Vec<(i64, u64, Option<Vec<u8>>)>,
    asked: BTreeMap<u64, Asked>,
    /// The trips of the vehicles around, as they were asked for last.
    around: Vec<pb::Trip>,

    /// The planner's state (`plan-flow`), and how often it was asked for a journey.
    planner: Value,
    pub questions: u32,
    pub trip: Option<Arc<Trip>>,
    /// The number of the followed journey for the rules; how many plans, and changes of the lines.
    follow: u32,
    plans: u32,
    version: u32,
    pub show: Value,
    /// Where each plan under way for an offer would lead.
    way: Option<pb::Journey>,
    pub seen: bool,
    pub options: u32,
    fixes: Vec<Value>,
    /// It went on by itself. Or they are asked whether to go on with the one that was left off, once its times were heard.
    returned: bool,
    pub left: Option<Arc<Trip>>,
    pub offers: bool,
    /// They took an offer, and nobody has said yet what came of it. Then what was said of it.
    pub owed: bool,
    pub ends: Vec<&'static str>,
}

impl Phone {
    pub fn new(w: &mut World) -> Self {
        static FOLLOWS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);
        let noted = w.disk.noted.clone();
        let rules = Rules { format: FORMAT, sleeps: true };
        let mut engine = Session::new(Files, rules, noted.as_deref().map(str::as_bytes), false, w.now);
        engine.front(true, w.now);
        let mut phone = Self {
            engine,
            ids: 0,
            files: vec![],
            answers: vec![],
            asked: BTreeMap::new(),
            around: vec![],
            planner: Value::Null,
            questions: 0,
            trip: None,
            follow: FOLLOWS.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            plans: 1,
            version: 0,
            show: Value::Null,
            way: None,
            seen: true,
            options: 0,
            fixes: vec![],
            returned: false,
            left: w.disk.trip.as_ref().map(|t| t.0.clone()),
            offers: false,
            owed: false,
            ends: vec![],
        };
        phone.comes_back(w, false, false);
        phone
    }
    /// What becomes of the journey that was followed when the app was ended.
    fn comes_back(&mut self, w: &mut World, heard: bool, wanted: bool) {
        let Some(trip) = &self.left else { return };
        let end = trip.end(w.clock()) * 1000;
        let q = json!({"now":w.clock(),"end":end,"asks":true,"heard":heard,"wanted":wanted});
        let is = rule(json!({"follow":{"back":q}}));
        self.offers = is == "offer";
        match is.as_str().unwrap() {
            "go" => {
                self.planner = rule(json!({"plan-flow":{"event":"restore"}}))["state"].clone();
                self.questions = self.questions.max(trip.asked);
                (self.trip, self.returned) = (self.left.take(), !wanted);
                self.tell(w, json!({}));
            }
            "hear" => {
                self.hear(w, 0);
            }
            "over" => self.end(w),
            _ => {}
        }
    }
    /// They want to go on with the one that was left off.
    pub fn goes_on(&mut self, w: &mut World) {
        if self.offers {
            self.comes_back(w, true, true);
        }
    }

    // ---- the engine on the phone

    fn ask(&mut self, w: &World, method: &str, request: Vec<u8>, what: Asked) {
        self.ids += 1;
        self.asked.insert(self.ids, what);
        self.engine.ask(self.ids, method, request, true, w.now);
    }
    /// All that the session wants done now.
    fn pump(&mut self, w: &mut World) {
        for _ in 0..1000 {
            match self.engine.next(w.now) {
                Do::Wait(_) => return,
                Do::Get { id, path, kept_only, .. } => {
                    let has = path.ends_with("base.bin") && w.disk.timetable;
                    let data = match path.as_str() {
                        _ if has => b"here".to_vec(),
                        _ if !w.online || kept_only => {
                            self.files.push((w.now + 50, id, 0, vec![]));
                            continue;
                        }
                        "client/release.json" => {
                            format!("{{\"format\":{FORMAT},\"release\":\"{RELEASE}\"}}").into_bytes()
                        }
                        "live/now" => w.town.feed(w.now / 1000),
                        _ => b"here".to_vec(),
                    };
                    w.disk.timetable |= path.ends_with("base.bin");
                    self.files.push((w.now + if has { 10 } else { 50 }, id, 200, data));
                }
                Do::Room => self.engine.room(true, true),
                Do::Note(release) => w.disk.noted = Some(release),
                Do::Answer(id, said) => {
                    let data = match said {
                        Said::Done { data, .. } => Some(data),
                        _ => None,
                    };
                    self.answers.push((w.now + w.late, id, data));
                }
                _ => {}
            }
        }
        panic!("the session does not come to an end");
    }
    /// What has come of all that is under way.
    pub fn wake(&mut self, w: &mut World) {
        self.pump(w);
        while let Some(n) = self.files.iter().position(|f| f.0 <= w.now) {
            let (came, id, status, data) = self.files.remove(n);
            self.engine.got(id, status, data, "", 0, came, w.now);
            self.pump(w);
        }
        while let Some(n) = self.answers.iter().position(|a| a.0 <= w.now) {
            let (_, id, data) = self.answers.remove(n);
            if let Some(asked) = self.asked.remove(&id) {
                self.answered(w, asked, data.filter(|_| !w.fails));
            }
            self.pump(w);
        }
    }
    fn answered(&mut self, w: &mut World, asked: Asked, data: Option<Vec<u8>>) {
        fn read<M: Message + Default>(data: &Option<Vec<u8>>) -> Option<M> {
            M::decode(data.as_deref()?).ok()
        }
        match asked {
            Asked::Trip(ticket, question) => self.planned(w, ticket, question, read(&data)),
            Asked::Live(id, at, of) => {
                let found: Option<pb::RefreshResponse> = read(&data).filter(|f: &pb::RefreshResponse| f.realtime);
                if let Some((trip, f)) = self.trip.as_mut().or(self.left.as_mut()).zip(found.as_ref()) {
                    let trip = Arc::make_mut(trip);
                    f.trips.iter().for_each(|t| trip.hear(t, at));
                    if let Some(said) = f.said.first().filter(|s| s.leave > 0 && trip.keys() == of) {
                        trip.said = Some(said.clone());
                    }
                    self.version += 1;
                }
                if self.trip.is_some() {
                    self.tell(w, json!({"heard":{"id":id,"ok":found.is_some()}}));
                } else {
                    self.comes_back(w, true, false);
                }
            }
            Asked::Walk(q) => {
                // (the valley has no map of its ways: here there is always one, straight to where the walk leads)
                let legs = self.legs_of(&q["step"]);
                let Some(walk) = legs.last().zip(self.trip.as_ref()).and_then(|(&l, t)| walk(&t.legs[l])) else {
                    return;
                };
                let (from, to) = (serde_json::from_value(q["from"].clone()).unwrap(), ends(walk)[1]);
                let line = data.map(|_| json!([from, to]));
                let out = self.tell(w, json!({"walk":{"id":q["id"],"line":line}}));
                if let Some(mut way) = out.map(|mut o| o["take"].take()).filter(|t| !t.is_null()) {
                    let m = metres(from, to);
                    way["lines"] = json!([{"points":line,"metres":m,"seconds":m / 1.3}]);
                    Arc::make_mut(self.trip.as_mut().unwrap()).ways.push(way);
                    self.version += 1;
                    self.tell(w, json!({}));
                }
            }
            Asked::Around(q) => {
                let found = read::<pb::AroundResponse>(&data);
                let known = found.as_ref().map(|f| f.known.clone());
                self.around = found.map(|f| f.trips).unwrap_or_default();
                self.tell(w, json!({"trips":{"id":q["id"],"known":known}}));
            }
            Asked::Way(q) => {
                let found = read::<pb::PlanResponse>(&data);
                let (down, onward) = (found.is_none(), found.as_ref().map(|p| p.onward.clone()));
                self.way = found.and_then(|p| Some(on_roads(p.journeys.into_iter().next()?)));
                self.tell(w, json!({"way":{"id":q["id"],"way":onward.filter(|o| !o.is_empty()),"down":down}}));
            }
        }
    }

    // ---- planning

    fn flow(&mut self, event: Value) -> Value {
        let mut q = event;
        q["state"] = self.planner.clone();
        let out = rule(json!({ "plan-flow": q }));
        self.planner = out["state"].clone();
        out
    }
    /// They ask for a journey.
    fn plan(&mut self, w: &mut World, start: Start, after_seq: Option<u32>) {
        let ticket = self.flow(json!({"event":"begin"}))["state"]["id"].as_u64().unwrap();
        self.questions += 1;
        w.wanted = Some(self.questions);
        let request = plan_request(w, start, after_seq);
        self.ask(w, "Plan", request, Asked::Trip(ticket, self.questions));
    }
    pub fn plan_from_home(&mut self, w: &mut World) {
        self.plan(w, Start::From(at(town::place(w.me.at))), None);
    }
    fn planned(&mut self, w: &mut World, ticket: u64, question: u32, found: Option<pb::PlanResponse>) {
        let row = |j: &pb::Journey| json!({"id":j.id,"dep":j.dep,"arr":j.arr,"transfers":j.transfers});
        let results = found.as_ref().map_or(json!({}), |p| {
            json!({"incoming":p.journeys.iter().map(row).collect::<Vec<_>>(),"best":p.choice.as_ref().and_then(|c| c.best.clone()),
                "realtime":p.realtime})
        });
        let out = self.flow(json!({"event":"complete","id":ticket,"results":results}));
        if out["effect"] != "publish" {
            return;
        }
        // (the first of the rows, then those of before: here there are none of these)
        let i = out["rows"]["sources"]["selected"].as_u64().unwrap() as usize;
        let plan = on_roads(found.unwrap().journeys.swap_remove(i));
        self.go_by(w, plan, question);
    }
    /// They follow this journey from now on.
    fn go_by(&mut self, w: &mut World, plan: pb::Journey, question: u32) {
        w.installs(question);
        let kept = w.disk.trip.take().map(|t| t.1).unwrap_or_default();
        self.trip = Some(Arc::new(Trip::new(plan, question)));
        (self.plans, self.returned, self.left, self.offers) = (self.plans + 1, false, None, false);
        w.disk.trip = Some((self.trip.clone().unwrap(), kept));
        self.tell(w, json!({}));
    }
    /// "Replan": another way from where the rules say.
    pub fn replan(&mut self, w: &mut World) {
        if self.trip.is_none() {
            return;
        }
        self.owed = false;
        self.tell(w, json!({"cancel":true,"another":{}}));
    }
    fn goes_another_way(&mut self, w: &mut World) {
        let (trip, on) = (self.trip.as_ref().unwrap(), &self.show["onward"]);
        let point = |p: &Value| Start::From(at(serde_json::from_value(p.clone()).unwrap()));
        let mut after = None;
        let start = match on["start"].as_str() {
            Some("position") => point(&self.show["fix"]["ll"]),
            Some("restart") => point(&on["restart"]["ll"]),
            Some("stop") => {
                let r = ride(&trip.legs[self.legs_of(&on["last"]["step"])[0]]).unwrap();
                let call =
                    on["last"]["call"].as_u64().map_or(r.to.as_ref().unwrap(), |k| calls(r).nth(k as usize).unwrap());
                Start::From(at(stands(call)))
            }
            Some("vehicle") => {
                let (id, date) = on["aboard"]["key"].as_str().unwrap().split_once('|').unwrap();
                after = on["aboard"]["lastSeq"].as_u64().map(|s| s as u32);
                let next_seq = on["aboard"]["nextSeq"].as_u64().map(|s| s as u32);
                Start::Onboard(pb::OnboardRef { trip_id: id.into(), service_date: date.into(), next_seq })
            }
            // (nobody knows where they are)
            _ => return,
        };
        w.replans_from(trip, &self.show, &|step| self.legs_of(step)[0]);
        self.plan(w, start, after);
    }

    // ---- following

    fn now(&self, w: &World, did: Value) -> Value {
        json!({
            "id":self.follow,"now":w.clock(),"offset":w.offset(),"seen":self.seen,"hidden":!self.seen,"online":w.online,"returned":self.returned,
            "offers":true,"located":true,"alight":true,"rings":true,
            "journey":self.plans,"version":self.version,"destination":town::place(town::GOAL),"pace":1.3,
            "options":self.options.to_string(),"fixes":self.fixes,"kept":w.disk.trip.as_ref().map(|t| &t.1),"did":did,
        })
    }
    pub fn fix(&mut self, fix: Value) {
        let from = self.fixes.len().saturating_sub(3);
        self.fixes.drain(..from);
        self.fixes.push(fix);
    }
    /// How things stand, what happened, and what the rules want done for it.
    pub fn tell(&mut self, w: &mut World, did: Value) -> Option<Value> {
        self.trip.as_ref()?;
        let mut q = self.now(w, did);
        let mut out = rule(json!({"follow":{"step":q}}));
        if out["needsTrip"] == true {
            q["trip"] = self.trip.as_ref().unwrap().told();
            out = rule(json!({"follow":{"step":q}}));
        }
        let ends = ["install", "rejected", "lost"];
        self.ends.extend(ends.iter().filter(|e| out[**e] == true));
        if !out["take"].is_null() {
            return Some(out);
        }
        self.show = out["show"].take();
        if let Some(keep) = out["keep"].as_str() {
            w.disk.trip.as_mut().unwrap().1 = keep.into();
        }
        w.disk.trip.as_mut().unwrap().0 = self.trip.clone().unwrap();
        if out["install"] == true {
            if !std::mem::take(&mut self.owed) {
                w.breaks("another way was installed that nobody took".into());
            }
            self.questions += 1;
            w.wanted = w.wanted.map(|_| self.questions);
            self.flow(json!({"event":"restore"}));
            let plan = self.way.take().expect("a way to go on by");
            self.go_by(w, plan, self.questions);
            return Some(out);
        }
        if out["rejected"] == true || out["lost"] == true {
            self.owed = false;
        }
        if self.show["over"] == true {
            w.ends_by_itself(self.trip.as_ref().unwrap());
            self.end(w);
            return Some(out);
        }
        if self.show["elsewhere"] == true {
            w.is_elsewhere(self.trip.as_ref().unwrap());
            rule(json!({"follow":{"stop":{"id":self.follow}}}));
            (self.left, self.returned, self.offers, self.show) = (self.trip.take(), false, true, Value::Null);
            return Some(out);
        }
        if !out["hear"].is_null() {
            self.hear(w, out["hear"]["id"].as_u64().unwrap() as u32);
        }
        if !out["walk"].is_null() {
            let from = serde_json::from_value(out["walk"]["from"].clone()).unwrap();
            let request = plan_request(w, Start::From(at(from)), None);
            self.ask(w, "Plan", request, Asked::Walk(out["walk"].clone()));
        }
        if !out["look"].is_null() {
            let (center, half_m) = (&out["look"]["center"], out["look"]["half"].as_f64().unwrap() as u32);
            let center = Some(town::coord(serde_json::from_value(center.clone()).unwrap()));
            let heading = out["look"]["heading"].as_f64().map(|h| h as f32);
            let r = pb::AroundRequest { center, half_m, heading, t: Some(w.clock_s()) };
            self.ask(w, "Around", r.encode_to_vec(), Asked::Around(out["look"].clone()));
        }
        if !out["plan"].is_null() {
            let (id, date) = out["plan"]["key"].as_str().unwrap().split_once('|').unwrap();
            let seq = |k: &str| out["plan"][k].as_u64().map(|s| s as u32);
            let on = pb::OnboardRef { trip_id: id.into(), service_date: date.into(), next_seq: seq("nextSeq") };
            let request = plan_request(w, Start::Onboard(on), seq("lastSeq"));
            self.ask(w, "Plan", request, Asked::Way(out["plan"].clone()));
        }
        if let Some(key) = out["replace"]["key"].as_str() {
            let t = self.around.iter().find(|t| key == format!("{}|{}", t.trip_id, t.service_date)).unwrap();
            let leg = self.legs_of(&out["replace"]["step"])[0];
            Arc::make_mut(self.trip.as_mut().unwrap()).swap(leg, t);
            self.version += 1;
            self.tell(w, json!({}));
        }
        if !out["another"].is_null() {
            self.goes_another_way(w);
        }
        Some(out)
    }
    /// The legs of the journey that this step is made of.
    fn legs_of(&self, step: &Value) -> Vec<usize> {
        serde_json::from_value(self.show["trip"]["steps"][step.as_u64().unwrap() as usize]["legs"].clone()).unwrap()
    }
    /// Asks for the live times.
    fn hear(&mut self, w: &World, id: u32) {
        let trip = self.trip.as_ref().or(self.left.as_ref()).unwrap();
        let (held, of) = (trip.held(), trip.keys());
        let request = pb::RefreshRequest { journeys: vec![held], t: Some(w.clock_s()) };
        self.ask(w, "Refresh", request.encode_to_vec(), Asked::Live(id, w.clock(), of));
    }
    /// A second later. The rules are told of it with each fix, every other one.
    pub fn tick(&mut self, w: &mut World) {
        self.wake(w);
        let Some(trip) = &self.trip else { return };
        w.should_be_over(trip, &self.show);
        if w.now / 1000 % 2 == 0 {
            self.tell(w, json!({}));
        }
    }
    pub fn accept(&mut self, w: &mut World) {
        let id = json!({"id":self.show["offer"]["id"]});
        if self.trip.is_none() || id["id"].is_null() || self.show["offer"]["kind"] == "taken" {
            return;
        }
        // (from the tap on, whatever else comes)
        self.ends.clear();
        self.owed = true;
        if self.tell(w, json!({"accept":id})).unwrap()["accepted"] == false {
            self.owed = false;
        }
    }
    pub fn end(&mut self, w: &mut World) {
        let kept = w.disk.trip.take().map(|t| t.1);
        rule(json!({"follow":{"stop":{"id":self.follow,"kept":kept}}}));
        self.flow(json!({"event":"cancel"}));
        (self.trip, self.left, self.show, self.way) = (None, None, Value::Null, None);
        (self.owed, self.returned, self.offers) = (false, false, false);
    }
}
impl Drop for Phone {
    fn drop(&mut self) {
        rule(json!({"follow":{"stop":{"id":self.follow}}}));
    }
}

fn at(p: [f64; 2]) -> pb::PlaceRef {
    pb::PlaceRef { pos: Some(town::coord(p)), ..Default::default() }
}
fn plan_request(w: &World, start: Start, after_seq: Option<u32>) -> Vec<u8> {
    let goal: Spot = town::GOAL;
    pb::PlanRequest {
        start: Some(start),
        to: Some(at(town::place(goal))),
        time: Some(w.clock_s()),
        choose: Some(pb::Choose { after_seq, ..Default::default() }),
        ..Default::default()
    }
    .encode_to_vec()
}
