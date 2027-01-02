//! An app without a screen: it keeps and sends what the three apps do and carries out what the rules say, and decides nothing (docs/shared-logic.md).
//! Its engine is asked through the same session as theirs, and its rules through the same door.
use super::town::{self, Files, Spot, RELEASE};
use super::world::World;
use crate::session::{Do, Rules, Said, Session};
use crate::{pb, FORMAT};
use pb::{leg::Kind, plan_request::Start};
use prost::Message;
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub fn rule(q: Value) -> Value {
    let said: Value = serde_json::from_str(&kante_rules::answer(&q.to_string())).unwrap();
    assert!(said["wrong"].is_null(), "{} of {q}", said["wrong"]);
    said["is"].clone()
}
/// What outlives the app.
#[derive(Clone, Default)]
pub struct Disk {
    timetable: bool,
    noted: Option<String>,
    /// The followed journey, which of the questions it is the answer to, and what the rules want kept beside it.
    pub trip: Option<(Trip, String)>,
}
/// A followed journey.
#[derive(Clone)]
pub struct Trip {
    pub legs: Vec<pb::Leg>,
    /// The number of the question that it came of.
    pub asked: u32,
    /// Walks asked for again on the way: what is behind them, and the line from there.
    walks: BTreeMap<usize, (Value, Vec<[f64; 2]>)>,
    /// It was measured leaving, by ride. When its times were heard last (ms), and whether they were live.
    measured: Vec<usize>,
    heard: BTreeMap<usize, (i64, bool)>,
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
    fn new(legs: Vec<pb::Leg>, asked: u32) -> Self {
        Self { legs, asked, walks: BTreeMap::new(), measured: vec![], heard: BTreeMap::new() }
    }
    pub fn rides(&self) -> impl Iterator<Item = (usize, &pb::RideLeg)> {
        self.legs.iter().enumerate().filter_map(|(i, l)| Some((i, ride(l)?)))
    }
    pub fn keys(&self) -> Vec<String> {
        self.rides().map(|r| key(r.1)).collect()
    }
    /// When it is over by what is known now (s).
    pub fn end(&self) -> i64 {
        self.times().last().unwrap().1
    }
    /// When each leg begins and ends by what is known now (s).
    fn times(&self) -> Vec<(i64, i64)> {
        let mut at = None;
        let mut times = vec![];
        for l in &self.legs {
            let t = match &l.kind {
                Some(Kind::Ride(r)) => (leaves(r), r.to.as_ref().unwrap().arr.unwrap().into()),
                Some(Kind::Walk(w)) => {
                    let from = at.unwrap_or(i64::from(w.dep));
                    (from, from + i64::from(w.duration_s))
                }
                None => unreachable!(),
            };
            at = Some(t.1);
            times.push(t);
        }
        times
    }
    fn steps(&self) -> Value {
        let times = self.times();
        let step = |(i, l): (usize, &pb::Leg)| {
            let (t0, t1) = (times[i].0 * 1000, times[i].1 * 1000);
            if let Some(r) = ride(l) {
                let (from, to) = (r.from.as_ref().unwrap(), r.to.as_ref().unwrap());
                let when = |t: Option<u32>| t.map(|t| u64::from(t) * 1000);
                let all = || calls(r).enumerate();
                return json!({
                    "t0":t0,"t1":t1,"key":format!("{i}|{}", station(from)),"from":stands(from),"to":stands(to),
                    "cancelled":r.cancelled,"skipFrom":from.skipped,"skipTo":to.skipped,"onboard":r.onboard,
                    "line":r.line.as_ref().unwrap().name,"live":from.live,"forecast":from.live,
                    "measured":self.measured.contains(&i),
                    "legs":[{"key":key(r),"to":to.seq,"cancelled":r.cancelled,"end":t1,"heard":self.heard.get(&i).map(|h| h.0),
                        "live":self.heard.get(&i).is_some_and(|h| h.1),"plannedLive":calls(r).any(|c| c.live),
                        "stops":all().map(|(k, c)| json!({"seq":c.seq,"call":k})).collect::<Vec<_>>()}],
                    "calls":all().map(|(_, c)| json!({"at":when(c.arr.or(c.dep)),"dep":when(c.dep),"skipped":c.skipped,
                        "station":station(c)})).collect::<Vec<_>>(),
                });
            }
            // (the valley has no map. Each walk in it is a road straight there)
            let (w, next) = (walk(l).unwrap(), self.rides().map(|r| r.0).find(|&n| n > i));
            let mut out = json!({
                "t0":t0,"t1":t1,"routed":true,"finalWalk":next.is_none(),"to":ends(w)[1],"next":next,
                "change":i > 0 && next.is_some(),
            });
            if let Some((_, line)) = self.walks.get(&i) {
                let m: f64 = line.windows(2).map(|p| metres(p[0], p[1])).sum();
                out["pieces"] = json!([{"km":m / 1000.,"metres":m,"seconds":m / 1.3}]);
            }
            out
        };
        self.legs.iter().enumerate().map(step).collect()
    }
    fn lines(&self) -> Value {
        let line = |(i, l): (usize, &pb::Leg)| {
            let (mut points, mut walked, mut guesses, mut mode) = (vec![], 0, vec![], "foot");
            match (ride(l), self.walks.get(&i)) {
                (Some(r), _) => {
                    mode = if r.line.as_ref().unwrap().mode == pb::Mode::Rail as i32 { "train" } else { "local" };
                    points.extend(calls(r).map(stands));
                }
                (None, Some((behind, line))) => {
                    for piece in behind.as_array().unwrap() {
                        let from = points.len();
                        points.extend(serde_json::from_value::<Vec<[f64; 2]>>(piece["points"].clone()).unwrap());
                        if piece["guess"] == true {
                            guesses.push((from, points.len() - 1));
                        }
                    }
                    walked = points.len();
                    points.extend(line);
                }
                (None, None) => points.extend(ends(walk(l).unwrap())),
            }
            let mut km = vec![0.];
            for p in points.windows(2) {
                km.push(km[km.len() - 1] + metres(p[0], p[1]) / 1000.);
            }
            json!({"mode":mode,"points":points,"km":km,"walked":walked,"stops":if mode == "foot" { vec![] } else { km.clone() },
                "guesses":guesses.iter().map(|&(a, b)| json!({"a":km[a],"b":km[b]})).collect::<Vec<_>>()})
        };
        self.legs.iter().enumerate().map(line).collect()
    }
    /// The live times of one of its vehicles, asked for at this time.
    fn hear(&mut self, t: &pb::Trip, at: i64) {
        for (i, l) in self.legs.iter_mut().enumerate() {
            let Some(Kind::Ride(r)) = &mut l.kind else { continue };
            if (&r.trip_id, &r.service_date) != (&t.trip_id, &t.service_date) {
                continue;
            }
            r.cancelled = t.cancelled;
            let live = [pb::LiveState::Observed, pb::LiveState::Predicted].iter().any(|l| t.live == *l as i32);
            self.heard.insert(i, (at, live));
            let from = r.from.as_ref().unwrap().seq;
            for c in r.from.iter_mut().chain(&mut r.intermediate).chain(&mut r.to) {
                let Some(now) = t.calls.iter().find(|n| n.seq == c.seq) else { continue };
                *c = now.clone();
            }
            let observed = t.live_info.as_ref().and_then(|l| l.observed_seq);
            self.measured.retain(|&m| m != i);
            if observed.is_some_and(|seq| seq >= from) {
                self.measured.push(i);
            }
        }
    }
    /// The ride of this step by another vehicle that stops at both of its ends.
    fn swap(&mut self, step: usize, t: &pb::Trip) {
        let Some(Kind::Ride(r)) = &mut self.legs[step].kind else { return };
        let find = |c: &Option<pb::StopCall>| t.calls.iter().position(|n| station(n) == station(c.as_ref().unwrap()));
        let Some((a, b)) = find(&r.from).zip(find(&r.to)).filter(|(a, b)| a < b) else { return };
        (r.trip_id, r.service_date, r.cancelled) = (t.trip_id.clone(), t.service_date.clone(), t.cancelled);
        (r.from, r.to) = (Some(t.calls[a].clone()), Some(t.calls[b].clone()));
        r.intermediate = t.calls[a + 1..b].to_vec();
    }
}

/// What the engine was asked for, and why.
enum Asked {
    /// A journey to go by, for the planner's ticket.
    Trip(u64, u32),
    /// The live times of one of its vehicles, for this `hear` and asked for at this time.
    Live(u32, i64),
    Walk(Value),
    Around(Value),
    /// A vehicle around, for this `look`, which has to come with so many others.
    Vehicle(u64),
    Way(Value),
    Swap(Value),
}

pub struct Phone {
    engine: Session<Files>,
    ids: u64,
    /// Files on their way: when they come, and what (status 0: nothing).
    files: Vec<(i64, u64, u32, Vec<u8>)>,
    /// Answers of the engine that reach the app at this time.
    answers: Vec<(i64, u64, Option<Vec<u8>>)>,
    asked: BTreeMap<u64, Asked>,
    /// The vehicles around that were asked for: how many are still to come.
    around: (usize, Vec<Value>, bool),

    /// The planner's state (`plan-flow`), and how often it was asked for a journey.
    planner: Value,
    pub questions: u32,
    pub trip: Option<Trip>,
    /// The number of the followed journey for the rules; how many plans, and changes of the lines.
    follow: u32,
    plans: u32,
    version: u32,
    pub show: Value,
    /// Where each plan under way for an offer would lead.
    way: Option<Vec<pb::Leg>>,
    /// Another way is wanted as soon as there is a position, until then.
    waits: Option<i64>,
    pub seen: bool,
    pub options: u32,
    fixes: Vec<Value>,
    /// The live times that were asked for last: how many are still to come, and whether any came.
    hearing: (u32, usize, bool),
    /// It went on by itself. Or they are asked whether to go on with the one that was left off, once its times were heard.
    returned: bool,
    pub left: Option<Trip>,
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
            around: Default::default(),
            planner: Value::Null,
            questions: 0,
            trip: None,
            follow: FOLLOWS.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            plans: 1,
            version: 0,
            show: Value::Null,
            way: None,
            waits: None,
            seen: true,
            options: 0,
            fixes: vec![],
            hearing: (0, 0, false),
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
        let end = trip.end() * 1000;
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
                let all = trip.rides().map(|r| r.0).collect();
                self.hear(w, 0, all);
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
            Asked::Live(id, at) => {
                let found = read(&data);
                if let Some((trip, t)) = self.trip.as_mut().or(self.left.as_mut()).zip(found.as_ref()) {
                    trip.hear(t, at);
                }
                if self.hearing.0 != id {
                    return;
                }
                self.hearing = (id, self.hearing.1 - 1, self.hearing.2 || found.is_some());
                if self.hearing.1 > 0 {
                    return;
                }
                if self.trip.is_some() {
                    self.tell(w, json!({"heard":{"id":id,"ok":self.hearing.2}}));
                } else {
                    self.comes_back(w, true, false);
                }
            }
            Asked::Walk(q) => {
                // (the valley has no map of its ways: here there is always one, straight to where the walk leads)
                let Some(trip) = &self.trip else { return };
                let Some(walk) = trip.legs.get(q["step"].as_u64().unwrap() as usize).and_then(walk) else { return };
                let line = json!([q["from"], ends(walk)[1]]);
                let line = if data.is_none() { Value::Null } else { line };
                let out = self.tell(w, json!({"walk":{"id":q["id"],"line":line}}));
                if let Some(take) = out.as_ref().map(|o| &o["take"]).filter(|t| !t.is_null()) {
                    let step = take["step"].as_u64().unwrap() as usize;
                    let line = serde_json::from_value(line).unwrap();
                    self.trip.as_mut().unwrap().walks.insert(step, (take["walked"].clone(), line));
                    self.version += 1;
                    self.tell(w, json!({}));
                }
            }
            Asked::Around(q) => {
                let Some(all) = read::<pb::VehiclesResponse>(&data) else {
                    self.tell(w, json!({"trips":{"id":q["id"]}}));
                    return;
                };
                let of = |v: &pb::Vehicle| {
                    let p = |c: &Option<pb::Coord>| c.as_ref().map(|c| [ll(c)[1], ll(c)[0]]);
                    json!({"key":format!("{}|{}", v.trip_id, v.service_date),"from":p(&v.from),"to":p(&v.to)})
                };
                let here = [&q["center"][1], &q["center"][0]];
                let picks =
                    rule(json!({"ride":{"ask":"pick","now":w.clock(),"pick":{"here":here,"heading":q["heading"],
                    "limit":6,"vehicles":all.vehicles.iter().map(of).collect::<Vec<_>>()}}}));
                let picked: Vec<_> =
                    picks["picks"].as_array().unwrap().iter().map(|p| p["index"].as_u64().unwrap()).collect();
                self.around = (picked.len(), vec![], picks["crowded"] == true);
                for i in &picked {
                    let v = &all.vehicles[*i as usize];
                    let r = trip_request(w, &v.trip_id, &v.service_date);
                    self.ask(w, "GetTrip", r, Asked::Vehicle(q["id"].as_u64().unwrap()));
                }
                if picked.is_empty() {
                    self.tell(w, json!({"trips":{"id":q["id"],"trips":[]}}));
                }
            }
            Asked::Vehicle(look) => {
                self.around.0 = self.around.0.saturating_sub(1);
                if let Some(t) = read::<pb::Trip>(&data) {
                    let call = |c: &pb::StopCall| json!({"seq":c.seq,"arr":c.arr,"dep":c.dep,"skipped":c.skipped,"station":station(c),"at":stands(c)});
                    self.around.1.push(
                        json!({"key":format!("{}|{}", t.trip_id, t.service_date),"cancelled":t.cancelled,
                        "live":t.live == pb::LiveState::Observed as i32 || t.live == pb::LiveState::Predicted as i32,
                        "line":t.line.as_ref().unwrap().name,"path":t.path,"pathAt":t.path_at,
                        "calls":t.calls.iter().map(call).collect::<Vec<_>>()}),
                    );
                }
                if self.around.0 == 0 {
                    let (_, trips, crowded) = std::mem::take(&mut self.around);
                    self.tell(w, json!({"trips":{"id":look,"trips":trips,"crowded":crowded}}));
                }
            }
            Asked::Way(q) => {
                let found = read::<pb::PlanResponse>(&data);
                let down = found.is_none();
                let legs = found.and_then(|p| Some(p.journeys.into_iter().next()?.legs));
                let way = legs.as_ref().and_then(|legs| {
                    let first = legs.iter().find_map(ride)?;
                    let end = Trip::new(legs.clone(), 0).times().last()?.1;
                    Some(json!({"arrival":end * 1000,"exit":first.to.as_ref()?.seq,"from":first.from.as_ref().map(stands)}))
                });
                self.way = legs;
                self.tell(w, json!({"way":{"id":q["id"],"way":way,"down":down}}));
            }
            Asked::Swap(q) => {
                let Some((trip, t)) = self.trip.as_mut().zip(read(&data)) else { return };
                trip.swap(q["step"].as_u64().unwrap() as usize, &t);
                self.tell(w, json!({}));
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
        let legs = found.unwrap().journeys.swap_remove(i).legs;
        self.go_by(w, legs, question);
    }
    /// They follow this journey from now on.
    fn go_by(&mut self, w: &mut World, legs: Vec<pb::Leg>, question: u32) {
        w.installs(question);
        let kept = w.disk.trip.take().map(|t| t.1).unwrap_or_default();
        self.trip = Some(Trip::new(legs, question));
        (self.plans, self.waits, self.returned, self.left, self.offers) = (self.plans + 1, None, false, None, false);
        w.disk.trip = Some((self.trip.clone().unwrap(), kept));
        self.tell(w, json!({}));
    }
    /// "Replan": another way from where the rules say.
    pub fn replan(&mut self, w: &mut World) {
        if self.trip.is_none() {
            return;
        }
        self.tell(w, json!({"cancel":true}));
        self.owed = false;
        let (trip, on) = (self.trip.as_ref().unwrap(), &self.show["onward"]);
        let point = |p: &Value| Start::From(at(serde_json::from_value(p.clone()).unwrap()));
        let mut after = None;
        let start = match on["start"].as_str() {
            Some("position") => point(&self.show["fix"]["ll"]),
            Some("restart") => point(&on["restart"]["ll"]),
            Some("stop") => {
                let r = ride(&trip.legs[on["last"]["step"].as_u64().unwrap() as usize]).unwrap();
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
            _ => {
                self.waits.get_or_insert(w.now + 60_000);
                return;
            }
        };
        w.replans_from(trip, &self.show);
        self.waits = None;
        self.plan(w, start, after);
    }

    // ---- following

    fn now(&self, w: &World, did: Value) -> Value {
        let trip = self.trip.as_ref().unwrap();
        let times = trip.times();
        json!({
            "id":self.follow,"now":w.clock(),"offset":w.offset(),"seen":self.seen,"hidden":!self.seen,"online":w.online,"returned":self.returned,
            "offers":true,"alight":true,"rings":true,
            "journey":self.plans,"version":self.version,"steps":trip.steps(),"planned":times[0].0 * 1000,
            "end":times[times.len() - 1].1 * 1000,"destination":town::place(town::GOAL),"pace":1.3,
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
        if out["needsLayout"] == true {
            q["layout"] = self.trip.as_ref().unwrap().lines();
            out = rule(json!({"follow":{"step":q}}));
        }
        let ends = ["install", "rejected", "lost"];
        self.ends.extend(ends.iter().filter(|e| out[**e] == true));
        if !out["take"].is_null() {
            return Some(out);
        }
        self.show = out["show"].clone();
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
            let legs = self.way.take().expect("a way to go on by");
            self.go_by(w, legs, self.questions);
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
            let due = out["hear"]["due"].as_array().unwrap().iter();
            self.hear(
                w,
                out["hear"]["id"].as_u64().unwrap() as u32,
                due.map(|d| d["step"].as_u64().unwrap() as usize).collect(),
            );
        }
        if !out["walk"].is_null() {
            let from = serde_json::from_value(out["walk"]["from"].clone()).unwrap();
            let request = plan_request(w, Start::From(at(from)), None);
            self.ask(w, "Plan", request, Asked::Walk(out["walk"].clone()));
        }
        if !out["look"].is_null() {
            let (c, half) =
                (town::spot(serde_json::from_value(out["look"]["center"].clone()).unwrap()), &out["look"]["half"]);
            let half = half.as_f64().unwrap();
            let corner = |k: f64| Some(town::coord(town::place([c[0] + k * half, c[1] + k * half])));
            let bbox = Some(pb::BBox { south_west: corner(-1.), north_east: corner(1.) });
            let r = pb::VehiclesRequest { bbox, t: Some(w.clock_s()) };
            self.ask(w, "Vehicles", r.encode_to_vec(), Asked::Around(out["look"].clone()));
        }
        if !out["plan"].is_null() {
            let (id, date) = out["plan"]["key"].as_str().unwrap().split_once('|').unwrap();
            let seq = |k: &str| out["plan"][k].as_u64().map(|s| s as u32);
            let on = pb::OnboardRef { trip_id: id.into(), service_date: date.into(), next_seq: seq("nextSeq") };
            let request = plan_request(w, Start::Onboard(on), seq("lastSeq"));
            self.ask(w, "Plan", request, Asked::Way(out["plan"].clone()));
        }
        if !out["replace"].is_null() {
            let (id, date) = out["replace"]["key"].as_str().unwrap().split_once('|').unwrap();
            let r = trip_request(w, id, date);
            self.ask(w, "GetTrip", r, Asked::Swap(out["replace"].clone()));
        }
        Some(out)
    }
    /// Asks for the live times of these rides.
    fn hear(&mut self, w: &World, id: u32, steps: Vec<usize>) {
        self.hearing = (id, steps.len(), false);
        for i in steps {
            let r = ride(&self.trip.as_ref().or(self.left.as_ref()).unwrap().legs[i]).unwrap();
            let request = trip_request(w, &r.trip_id, &r.service_date);
            self.ask(w, "GetTrip", request, Asked::Live(id, w.clock()));
        }
    }
    /// A second later. The rules are told of it with each fix, every other one.
    pub fn tick(&mut self, w: &mut World) {
        self.wake(w);
        let Some(trip) = &self.trip else { return };
        w.should_be_over(trip);
        if w.now / 1000 % 2 == 0 {
            self.tell(w, json!({}));
        }
        match self.waits {
            Some(till) if till < w.now => self.waits = None,
            Some(_) => self.replan(w),
            None => {}
        }
    }
    pub fn accept(&mut self, w: &mut World) {
        let id = json!({"id":self.show["offer"]["id"]});
        if self.trip.is_none() || id["id"].is_null() || self.show["offer"]["taken"] == true {
            return;
        }
        // (from the tap on, whatever else comes)
        self.ends.clear();
        self.owed = true;
        let out = self.tell(w, json!({"accept":id})).unwrap();
        if out["accepted"] == true {
            self.tell(w, json!({"refresh":id}));
        } else {
            self.owed = false;
        }
    }
    pub fn end(&mut self, w: &mut World) {
        let kept = w.disk.trip.take().map(|t| t.1);
        rule(json!({"follow":{"stop":{"id":self.follow,"kept":kept}}}));
        self.flow(json!({"event":"cancel"}));
        (self.trip, self.left, self.show, self.way) = (None, None, Value::Null, None);
        (self.waits, self.owed, self.returned, self.offers) = (None, false, false, false);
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
fn trip_request(w: &World, id: &str, date: &str) -> Vec<u8> {
    pb::TripRequest { id: id.into(), date: date.into(), t: Some(w.clock_s()) }.encode_to_vec()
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
