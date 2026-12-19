//! GetFormation (kante/proto, `grpc.rs`): a train's formation (its coaches in order, the sectors each one stands in
//! at every stop, 1st and 2nd class, wheelchair and bike spaces, closed coaches), from the Train Formation Service of
//! opentransportdata.swiss (`formation/v2/formations_full`), read into the API's `Formation` (`parse()`).
//!
//! `formations_full` answers only where both of the service's sources have the train (SBB's formation service FOS
//! for the vehicles, SKI's real-time system CUS for where they stop) and agree; elsewhere it answers 400. For such a
//! train, on its operating day, the engine asks `formations_stop_based` (CUS alone, today only), whose short string per
//! stop (`formationShortString`) has the coaches in order, the sector each stands in, class, number and what it
//! offers, but no type, seats or length (`short_vehicles()`). transport.opendata.ch's `/v1/formation` reads the same.
//! Seen on 9 December 2026: SOB's trains mostly, some of TPF, BLS, SZU, Thurbo, zb and SBB (IC 616, IC 817, IR 2320).
//!
//! The key stays on the server: `KANTE_OTD_FORMATION_KEY`, or `"formation"` in `data/secrets/otd.json`. It is a
//! subscription of its own in the API manager (the SIRI-ET key does not open it). Without one the call answers
//! FAILED_PRECONDITION and the app shows the train from the timetable's sectors alone.
//!
//! The service has today and up to three days ahead (stop-based: today). Its plan allows 50 calls a minute and 20,000 a day: answers
//! are kept for ten minutes (also when there is none), requests for the same train at once share one call, and no
//! more than `PER_MINUTE` calls go out in a minute and `PER_DAY` in a day. A call over the minute's budget waits a
//! little for a slot (each of a train's two calls on its own); one that still cannot be made, or fails, gets the last
//! answer for the train (`STALE`). A train whose asking failed after it had spent a call is not asked for again for
//! `KEEP_FAILED` (the failure, or the last answer, meanwhile), so a train the service keeps failing for does not spend
//! a call on every request. The day's count is kept in `<data>/state/formation-calls` (`deploy/deploy.sh` links that
//! folder to one outside the releases), so a restart or a deploy does not begin it again. A call runs to its end and
//! is kept even when the one who asked has given up waiting.

use crate::state::App;
use axum::http::StatusCode;
use parking_lot::Mutex;
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

const URL: &str = "https://api.opentransportdata.swiss/formation/v2/formations_full";
/// CUS's view alone (the short string per stop), for a train `formations_full` has nothing for: today's trains only.
const URL_STOPS: &str = "https://api.opentransportdata.swiss/formation/v2/formations_stop_based";
const KEEP: Duration = Duration::from_secs(600);
/// How old an answer may be that stands in for one the service cannot be asked for now.
const STALE: Duration = Duration::from_secs(2 * 3600);
/// After a failed call for a train that has a stand-in, the stand-in is given without asking again for this long.
const BACK_OFF: Duration = Duration::from_secs(30);
const KEEP_NONE: Duration = Duration::from_secs(600);
/// A train whose asking failed after a call was made for it is not asked for again for this long.
const KEEP_FAILED: Duration = Duration::from_secs(180);
/// Below the plan's 50, for the clock of the service's minute and ours not to agree to the second.
const PER_MINUTE: usize = 45;
/// A call over the minute's budget waits this long at most for a slot to free (the app gives up after 8 s).
const SLOT_WAIT: Duration = Duration::from_secs(4);
/// Below the plan's 20,000 a day, with room for the odd retry.
const PER_DAY: usize = 18_000;
const MAX_KEPT: usize = 4000;
/// The railways the service has (`evu` in its OpenAPI description; SZU since 9 November 2026).
const EVUS: &[&str] = &["BLSP", "SBBP", "MBC", "OeBB", "RhB", "SOB", "THURBO", "TPF", "TRN", "VDBB", "ZB", "SZU"];

#[derive(Clone)]
pub struct Kept {
    at: Instant,
    /// OK: the service answered; NOT_FOUND: there is no formation for this train.
    pub status: StatusCode,
    /// OK: the service's answer as the API's message (`parse`), parsed once as it is kept; None where it is not JSON.
    pub formation: Option<Arc<crate::pb::Formation>>,
}

/// What one call to the service came to: an answer to keep (a formation, or that there is none), or a failure.
#[derive(Clone)]
enum Outcome {
    Kept(Kept),
    Failed(StatusCode, &'static str),
}

#[derive(Default)]
struct Cache {
    kept: HashMap<String, Kept>,
    /// Trains being asked for now: who asks for the same one meanwhile waits for that answer.
    asking: HashMap<String, tokio::sync::watch::Receiver<Option<Outcome>>>,
    /// When the last asking for a train failed, and how.
    failed: HashMap<String, Failed>,
    sent: VecDeque<Instant>,
    /// When the day's count began (Unix seconds), and the calls since; read from `<data>/state/formation-calls` once.
    day: Option<(u64, usize)>,
}

#[derive(Clone, Copy)]
struct Failed {
    at: Instant,
    status: StatusCode,
    msg: &'static str,
    /// The asking spent a call (the service failed, or its second call found no slot): not asked again for
    /// KEEP_FAILED. One that spent none (no slot for its first call) is asked again at the next request.
    spent: bool,
}

/// What a request for the train gets without a call, from what is kept and how its last asking failed: the answer kept
/// (fresh), the last answer standing in after a failure, or the failure itself for KEEP_FAILED. None: ask.
fn without_a_call(kept: Option<&Kept>, failed: Option<&Failed>) -> Option<Result<Kept, (StatusCode, &'static str)>> {
    if let Some(k) = kept {
        let keep = if k.status == StatusCode::OK { KEEP } else { KEEP_NONE };
        if k.at.elapsed() < keep {
            return Some(Ok(k.clone()));
        }
    }
    let f = failed?;
    let stand_in = kept.filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE);
    // its last asking failed a moment ago (or spent a call and failed a little while ago): the stand-in, or that
    // failure, rather than another call that would most likely fail as well
    if (f.at.elapsed() < BACK_OFF && stand_in.is_some()) || (f.spent && f.at.elapsed() < KEEP_FAILED) {
        return Some(stand_in.cloned().ok_or((f.status, f.msg)));
    }
    None
}

fn cache() -> &'static Mutex<Cache> {
    static C: OnceLock<Mutex<Cache>> = OnceLock::new();
    C.get_or_init(|| Mutex::new(Cache::default()))
}

fn agent() -> &'static ureq::Agent {
    static A: OnceLock<ureq::Agent> = OnceLock::new();
    A.get_or_init(|| {
        let config = ureq::Agent::config_builder()
            .user_agent(kante_rt::fetch::USER_AGENT)
            .http_status_as_error(false)
            .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
            .timeout_connect(Some(Duration::from_secs(8)))
            .timeout_global(Some(Duration::from_secs(20)))
            .build();
        ureq::Agent::new_with_config(config)
    })
}

/// "2026-11-24" → days since 1970-01-01, for a date that exists; None otherwise.
fn day_number(s: &str) -> Option<i64> {
    let b = s.as_bytes();
    if !(b.len() == 10 && b[4] == b'-' && b[7] == b'-' && b.iter().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())) {
        return None;
    }
    let (y, m, d): (i64, i64, i64) = (s[0..4].parse().ok()?, s[5..7].parse().ok()?, s[8..10].parse().ok()?);
    let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
    let days_in = [31, if leap { 29 } else { 28 }, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if !(1..=12).contains(&m) || d < 1 || d > days_in[(m - 1) as usize] {
        return None;
    }
    // days from civil (Howard Hinnant's algorithm)
    let y2 = if m <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

/// The service has the operating day of today and up to three days ahead; a day either side is let through for
/// trains after midnight and the time zone (the service answers those with nothing, which is kept).
fn in_window(day: i64) -> bool {
    let today = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64 / 86_400).unwrap_or(0);
    (today - 1..=today + 4).contains(&day)
}

/// The service's answer for a train: kept, or asked for (one call for all who ask at once). `Ok` holds a formation, or
/// (status NOT_FOUND) that there is none; `Err` a request that cannot be asked, or a failure.
pub async fn fetch(app: Arc<App>, evu: &str, date: &str, train: &str) -> Result<Kept, (StatusCode, &'static str)> {
    let Some(evu) = EVUS.iter().find(|e| e.eq_ignore_ascii_case(evu.trim())) else {
        return Err((StatusCode::BAD_REQUEST, "unknown evu"));
    };
    let train = train.trim().trim_start_matches('0');
    if train.is_empty() || train.len() > 6 || !train.bytes().all(|c| c.is_ascii_digit()) {
        return Err((StatusCode::BAD_REQUEST, "train: a train number"));
    }
    let Some(day) = day_number(date.trim()) else {
        return Err((StatusCode::BAD_REQUEST, "date: YYYY-MM-DD"));
    };
    if !in_window(day) {
        // not asked for: the service has only these days, and the call would count against its quota
        return Err((StatusCode::NOT_FOUND, "no formation for this day"));
    }
    let date = date.trim().to_string();
    let id = format!("{evu}/{date}/{train}");
    // kept, or already being asked for (one call to the service for all who ask at once)
    let job = {
        let mut c = cache().lock();
        if let Some(r) = without_a_call(c.kept.get(&id), c.failed.get(&id)) {
            return r;
        }
        match c.asking.get(&id) {
            Some(job) => job.clone(),
            None => {
                // a task of its own: the call goes on and its answer is kept when the one who asked has gone (the
                // app gives up after 8 s, a call may take 20); the lock is held until it is listed
                let (evu, train, key) = (evu.to_string(), train.to_string(), id.clone());
                let (tx, rx) = tokio::sync::watch::channel(None);
                tokio::spawn(async move {
                    let (got, spent) = ask(app, evu, date, train).await;
                    settle(&mut cache().lock(), key, &got, spent);
                    tx.send_replace(Some(got));
                });
                c.asking.insert(id.clone(), rx.clone());
                rx
            }
        }
    };
    let mut waiting = job.clone();
    let answer = waiting.wait_for(Option::is_some).await.map(|v| v.clone());
    let got = match answer {
        Ok(v) => v,
        Err(_) => {
            // its task ended without an answer (a panic): not listed any more, so the next one asks anew
            let mut c = cache().lock();
            if c.asking.get(&id).is_some_and(|x| x.same_channel(&job)) {
                c.asking.remove(&id);
            }
            None
        }
    };
    match got.unwrap_or(Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed")) {
        Outcome::Kept(k) => Ok(k),
        Outcome::Failed(status, msg) => {
            // the service could not be asked now (out of requests, no answer): the last answer for the train, if
            // there is one, rather than nothing (a formation seldom changes within minutes)
            let c = cache().lock();
            match c.kept.get(&id).filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE) {
                Some(k) => Ok(k.clone()),
                None => Err((status, msg)),
            }
        }
    }
}

/// What a train's asking came to, into the cache: its answer kept, or its failure listed. Neither list grows past
/// MAX_KEPT, whatever is asked for.
fn settle(c: &mut Cache, key: String, got: &Outcome, spent: bool) {
    c.asking.remove(&key);
    match got {
        Outcome::Kept(k) => {
            c.failed.remove(&key);
            if c.kept.len() >= MAX_KEPT {
                evict(&mut c.kept, |k| k.at, |k| k.at.elapsed() < if k.status == StatusCode::OK { STALE } else { KEEP_NONE });
            }
            c.kept.insert(key, k.clone());
        }
        Outcome::Failed(status, msg) => {
            // a failure that spent no call is read only while an answer stands in for it (`without_a_call`): any
            // other is not listed, so made-up train numbers, which get no further than the minute's budget, fill nothing
            let stand_in = c.kept.get(&key).is_some_and(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE);
            if !spent && !stand_in {
                c.failed.remove(&key);
                return;
            }
            if c.failed.len() >= MAX_KEPT {
                // (as long as `without_a_call` reads each)
                evict(&mut c.failed, |f| f.at, |f| f.at.elapsed() < if f.spent { KEEP_FAILED } else { BACK_OFF });
            }
            c.failed.insert(key, Failed { at: Instant::now(), status: *status, msg, spent });
        }
    }
}

/// Room in a full list (the answers kept, the failures): the entries no longer `live` (too old to be read) go, then
/// the oldest by `at`.
fn evict<V>(list: &mut HashMap<String, V>, at: impl Fn(&V) -> Instant, live: impl Fn(&V) -> bool) {
    list.retain(|_, v| live(v));
    while list.len() >= MAX_KEPT {
        let Some(oldest) = list.iter().min_by_key(|(_, v)| at(v)).map(|(id, _)| id.clone()) else { break };
        list.remove(&oldest);
    }
}

/// The parts of the service's answer (formations_full, v2) the app reads, as the API's message: every part of the
/// journey's vehicles in order, and the stops where the train splits. None for an answer that is not JSON.
pub fn parse(body: &[u8]) -> Option<crate::pb::Formation> {
    use crate::pb;
    use serde_json::Value;
    let v: Value = serde_json::from_slice(body).ok()?;
    let list = |v: &Value, k: &str| v.get(k).and_then(Value::as_array).cloned().unwrap_or_default();
    let at = |v: &Value, path: &[&str]| path.iter().try_fold(v, |v, k| v.get(*k)).cloned().unwrap_or(Value::Null);
    let num = |v: &Value| v.as_f64().or_else(|| v.as_str().and_then(|s| s.trim().parse().ok())).unwrap_or(0.0);
    let uint = |v: &Value| num(v).max(0.0) as u32;
    let flag = |v: &Value| v.as_bool().unwrap_or(false);
    let text = |v: &Value| match v {
        Value::String(s) => s.clone(),
        Value::Number(n) => n.to_string(),
        _ => String::new(),
    };
    let at_stops = list(&v, "formationsAtScheduledStops");
    let mut stops: Vec<pb::FormationStop> = at_stops
        .iter()
        .map(|f| pb::FormationStop {
            uic: text(&at(f, &["scheduledStop", "stopPoint", "uic"])),
            goals: list(&at(f, &["formationShort"]), "vehicleGoals")
                .iter()
                .map(|g| pb::FormationGoal {
                    from_position: uint(&at(g, &["fromVehicleAtPosition"])),
                    to_position: uint(&at(g, &["toVehicleAtPosition"])),
                    destination: text(&at(g, &["destinationStopPoint", "name"])),
                })
                .collect(),
        })
        .collect();
    let vehicles: Vec<pb::FormationVehicle> = list(&v, "formations")
        .iter()
        .flat_map(|f| list(f, "formationVehicles"))
        .map(|x| {
            let p = at(&x, &["vehicleProperties"]);
            let picto = |k: &str| flag(&at(&p, &["pictoProperties", k]));
            pb::FormationVehicle {
                position: uint(&at(&x, &["position"])),
                number: Some(uint(&at(&x, &["number"]))).filter(|&n| n > 0),
                type_code: text(&at(&x, &["vehicleIdentifier", "typeCodeName"])),
                evn: text(&at(&x, &["vehicleIdentifier", "evn"])),
                stops: list(&x, "formationVehicleAtScheduledStops")
                    .iter()
                    .map(|a| pb::FormationVehicleAt { uic: text(&at(a, &["stopPoint", "uic"])), sectors: text(&at(a, &["sectors"])) })
                    .collect(),
                from_uic: text(&at(&p, &["fromStop", "uic"])),
                to_uic: text(&at(&p, &["toStop", "uic"])),
                length_m: num(&at(&p, &["length"])) as f32,
                seats_first: uint(&at(&p, &["number1class"])),
                seats_second: uint(&at(&p, &["number2class"])),
                restaurant_places: uint(&at(&p, &["numberRestaurantSpace"])),
                beds: uint(&at(&p, &["numberBeds"])),
                bike_platform: flag(&at(&p, &["bikePlatform"])),
                bike_hooks: uint(&at(&p, &["numberBikeHooks"])),
                low_floor: flag(&at(&p, &["lowFloorTrolley"])),
                closed: flag(&at(&p, &["closed"])),
                status: text(&at(&p, &["trolleyStatus"])),
                wheelchair_spaces: uint(&at(&p, &["accessibilityProperties", "numberWheelchairSpaces"])),
                wheelchair: picto("wheelchairPicto"),
                bike: picto("bikePicto"),
                stroller: picto("strollerPicto"),
                family: picto("familyZonePicto"),
                business: picto("businessZonePicto"),
                short_kind: String::new(),
            }
        })
        .collect();
    // formations_stop_based (or a full answer without its vehicles): the short strings of the stops
    let vehicles = if vehicles.is_empty() {
        let strings: Vec<Option<String>> =
            at_stops.iter().map(|f| at(f, &["formationShort", "formationShortString"]).as_str().map(str::to_string)).collect();
        short_vehicles(&mut stops, &strings)
    } else {
        vehicles
    };
    Some(pb::Formation { stops, vehicles })
}

fn unix_now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// The day's count kept in `path` ("<when it began, Unix seconds> <calls>"): None when there is none, it cannot be
/// read, or its day is over (at `now`).
fn read_day(path: &std::path::Path, now: u64) -> Option<(u64, usize)> {
    let text = std::fs::read_to_string(path).ok()?;
    let mut it = text.split_whitespace();
    let (start, n): (u64, usize) = (it.next()?.parse().ok()?, it.next()?.parse().ok()?);
    (start <= now && now - start < 86_400).then_some((start, n))
}

/// The day's count into `path`, whole or not at all (a file of its own, renamed over it).
fn write_day(path: &std::path::Path, (start, n): (u64, usize)) {
    let tmp = path.with_extension("part");
    let wrote = std::fs::create_dir_all(path.parent().unwrap_or(std::path::Path::new("."))).and_then(|_| std::fs::write(&tmp, format!("{start} {n}\n"))).and_then(|_| std::fs::rename(&tmp, path));
    if let Err(e) = wrote {
        // the count goes on in memory; only a restart would begin it again
        eprintln!("formation: cannot keep the day's count in {}: {e}", path.display());
    }
}

/// A slot in the minute's and the day's budget: a call over the minute's waits for one when it frees soon (by
/// `started` + SLOT_WAIT, `started` being when this call began waiting), rather than failing. `count` is the file the
/// day's count is kept in.
async fn slot(started: Instant, count: &std::path::Path) -> Result<(), Outcome> {
    loop {
        let wait = {
            let mut c = cache().lock();
            let now = Instant::now();
            let unix = unix_now();
            while c.sent.front().is_some_and(|t| now.duration_since(*t) > Duration::from_secs(60)) {
                c.sent.pop_front();
            }
            if c.day.is_none() {
                // the first call since the start: the count of the day so far, from before a restart
                c.day = read_day(count, unix);
            }
            if c.day.is_none_or(|(start, _)| unix.saturating_sub(start) >= 86_400) {
                c.day = Some((unix, 0));
            }
            if c.day.is_some_and(|(_, n)| n >= PER_DAY) {
                return Err(Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the formation requests of the day are used up"));
            }
            if c.sent.len() < PER_MINUTE {
                c.sent.push_back(now);
                if let Some((_, n)) = c.day.as_mut() {
                    *n += 1;
                }
                // (a few bytes, at most PER_MINUTE times a minute; under the lock, so the counts are written in order)
                if let Some(day) = c.day {
                    write_day(count, day);
                }
                return Ok(());
            }
            // when the oldest call of the minute leaves it
            c.sent.front().map(|t| (*t + Duration::from_secs(60)).saturating_duration_since(now) + Duration::from_millis(20))
        };
        match wait {
            Some(w) if started.elapsed() + w <= SLOT_WAIT => tokio::time::sleep(w).await,
            _ => return Err(Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "too many formation requests this minute")),
        }
    }
}

/// One GET of `url` for the train: its status and body, or a failure to keep.
async fn get(url: &'static str, key: &str, evu: &str, date: &str, train: &str) -> Result<(u16, Vec<u8>), Outcome> {
    let (key, evu, date, train) = (key.trim().to_string(), evu.to_string(), date.to_string(), train.to_string());
    let got = tokio::task::spawn_blocking(move || -> Result<(u16, Vec<u8>), String> {
        let resp = agent()
            .get(url)
            .query("evu", &evu)
            .query("operationDate", &date)
            .query("trainNumber", &train)
            .header("Authorization", format!("Bearer {key}"))
            .header("Accept", "application/json")
            .call()
            .map_err(|e| e.to_string())?;
        let status = resp.status().as_u16();
        let body = resp.into_body().into_with_config().limit(16 << 20).read_to_vec().map_err(|e| e.to_string())?;
        Ok((status, body))
    })
    .await;
    match got {
        Ok(Ok(x)) => Ok(x),
        Ok(Err(e)) => {
            eprintln!("formation: {e}");
            Err(Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service could not be reached"))
        }
        Err(_) => Err(Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed")),
    }
}

/// What a status other than an answer or "none" comes to (the key refused, the quota, a fault of the service).
fn failure(status: u16) -> Outcome {
    match status {
        401 | 403 => {
            eprintln!("formation: HTTP {status}: the key was refused (is it subscribed to the Train Formation Service?)");
            Outcome::Failed(StatusCode::SERVICE_UNAVAILABLE, "the server's key for the Train Formation Service was refused")
        }
        429 => Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the Train Formation Service's quota is used up"),
        s => {
            eprintln!("formation: HTTP {s}");
            Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service answered with an error")
        }
    }
}

/// The stop-based view has the operating day of today only (CUS): today's in Switzerland, and yesterday's in the
/// small hours (trains after midnight).
fn stops_day(day: i64) -> bool {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    let (today, secs) = kante_core::time::from_unix(now);
    day == today as i64 || (day == today as i64 - 1 && secs < 5 * 3600)
}

/// One train from the service, within the minute's and the day's budget: `formations_full`, and for a train it has
/// nothing for, on its day, `formations_stop_based`. Also whether a call was made (spent from the budget).
async fn ask(app: Arc<App>, evu: String, date: String, train: String) -> (Outcome, bool) {
    let Some(key) = crate::live::secret(&app, "KANTE_OTD_FORMATION_KEY", "formation") else {
        return (Outcome::Failed(StatusCode::SERVICE_UNAVAILABLE, "no key for the Train Formation Service on this server"), false);
    };
    let count = app.data_dir.join("state").join("formation-calls");
    if let Err(o) = slot(Instant::now(), &count).await {
        return (o, false);
    }
    (ask_with(&key, &count, &evu, &date, &train).await, true)
}

/// `ask` once its first slot is had.
async fn ask_with(key: &str, count: &std::path::Path, evu: &str, date: &str, train: &str) -> Outcome {
    let none = || Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::NOT_FOUND, formation: None });
    let found = |f: crate::pb::Formation| Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::OK, formation: Some(Arc::new(f)) });
    let (status, body) = match get(URL, key, evu, date, train).await {
        Ok(x) => x,
        Err(o) => return o,
    };
    match status {
        200 if !body.is_empty() => match parse(&body) {
            Some(f) if !f.vehicles.is_empty() => return found(f),
            // (no vehicles, neither in the formations nor in the short strings: as none)
            Some(_) => {}
            // not kept: asked again next time
            None => return Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service's answer is not JSON"),
        },
        // no formation for this train (not one of the railway's, not in the days the service has, not planned yet, or
        // its two sources do not both have it: 400)
        200 | 204 | 400 | 404 => {}
        s => return failure(s),
    }
    if !day_number(date).is_some_and(stops_day) {
        return none();
    }
    // CUS alone: most trains formations_full has nothing for (400) are here. Its own wait for a slot: the first
    // call's (up to 20 s) is not counted against it
    if let Err(o) = slot(Instant::now(), count).await {
        return o;
    }
    let (status2, body2) = match get(URL_STOPS, key, evu, date, train).await {
        Ok(x) => x,
        Err(o) => return o,
    };
    match status2 {
        200 if !body2.is_empty() => match parse(&body2) {
            Some(f) if !f.vehicles.is_empty() => found(f),
            Some(_) => none(),
            None => Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service's answer is not JSON"),
        },
        200 | 204 | 400 | 404 => {
            if status == 400 {
                // both answered nothing: what the full view objected to
                eprintln!("formation: HTTP 400 for {evu}/{date}/{train}: {}", String::from_utf8_lossy(&body[..body.len().min(300)]));
            }
            none()
        }
        s => failure(s),
    }
}

/// One coach of a stop's short string (`formationShortString`), the front first in the direction the train leaves.
#[derive(Debug, Clone, PartialEq)]
struct ShortCoach {
    /// "1", "2", "12", "FA", "CC", "WL", "WR", "W1", "W2", "LK", "D", "K", … (the service's FzTypKI).
    kind: String,
    number: Option<u32>,
    /// The platform's sector it stands in ("" where the platform has none).
    sector: String,
    offers: Vec<String>,
    closed: bool,
}

/// The coaches of the train in a short string, in its order: `@A,F,F@B,[(1:11#NF,W2:12@C,2:13)#VH],F`. `@B` begins
/// sector B; `[` … `]` hold the train (what is outside is empty platform `F` or parked coaches `X`); `(` `)` close a
/// unit; a coach is its kind, `:` its number and `#` its offers (`;` between), with `-` closed, `>` groups boarding,
/// `=` reserved for groups, `%` unattended in front. None where it cannot be read (or is cut off). The cookbook:
/// opentransportdata.swiss/de/cookbook/formationsdaten ("Interpretation des Formationskurzstring").
fn short_coaches(text: &str) -> Option<Vec<ShortCoach>> {
    let bracketed = text.contains('[');
    let mut inside = !bracketed;
    let mut sector = String::new();
    let mut out = Vec::new();
    // the parts between ',' and '@'; '@' and the letter after it set the sector
    let mut rest = text;
    while !rest.is_empty() {
        if let Some(r) = rest.strip_prefix('@') {
            let c = r.chars().next()?;
            if !c.is_ascii_uppercase() {
                return None;
            }
            sector = c.to_string();
            rest = &r[c.len_utf8()..];
            continue;
        }
        if let Some(r) = rest.strip_prefix(',') {
            rest = r;
            continue;
        }
        let end = rest.find([',', '@']).unwrap_or(rest.len());
        let part = rest[..end].trim();
        rest = &rest[end..];
        if part.is_empty() {
            continue;
        }
        let marks = |c: char| "[]()-=>%".contains(c);
        let before_len = part.find(|c: char| !marks(c)).unwrap_or(part.len());
        let before = &part[..before_len];
        let p = &part[before_len..];
        let kind_len = p.find(|c: char| !(c.is_ascii_digit() || c.is_ascii_uppercase())).unwrap_or(p.len());
        if kind_len == 0 || kind_len > 3 {
            return None;
        }
        let kind = &p[..kind_len];
        let mut p = &p[kind_len..];
        let mut after = String::new();
        let closers = |p: &mut &str, after: &mut String| {
            let n = p.find(|c: char| c != ']' && c != ')').unwrap_or(p.len());
            after.push_str(&p[..n]);
            *p = &p[n..];
        };
        closers(&mut p, &mut after);
        let mut number = None;
        if let Some(r) = p.strip_prefix(':') {
            let n = r.find(|c: char| !c.is_ascii_digit()).unwrap_or(r.len());
            if n == 0 || n > 4 {
                return None;
            }
            number = r[..n].parse::<u32>().ok().filter(|&n| n > 0);
            p = &r[n..];
            closers(&mut p, &mut after);
        }
        let mut offers = Vec::new();
        if let Some(r) = p.strip_prefix('#') {
            let n = r.find(|c: char| !(c.is_ascii_uppercase() || c == ';')).unwrap_or(r.len());
            offers = r[..n].split(';').filter(|o| !o.is_empty()).map(str::to_string).collect();
            p = &r[n..];
            closers(&mut p, &mut after);
        }
        if !p.is_empty() {
            return None;
        }
        inside = inside || before.contains('[');
        // (F: platform the train does not fill; X: a parked coach, not the train's)
        if inside && kind != "F" && kind != "X" {
            out.push(ShortCoach { kind: kind.to_string(), number, sector: sector.clone(), offers, closed: before.contains('-') });
        }
        if bracketed && after.contains(']') {
            inside = false;
        }
    }
    if bracketed && inside {
        return None; // cut off
    }
    Some(out)
}

/// The train's vehicles from the short strings of its stops (`formationShort.formationShortString`), in the API's
/// `Formation` (as `formations` would have them): a run of stops with the same coaches (or the same reversed, where the
/// train turns) is one part of the journey, whose vehicles keep their place from where it starts; a stop with other
/// coaches begins another. The stops' goals are turned into those places. A vehicle has `short_kind`, no type, seats
/// or length.
fn short_vehicles(stops: &mut [crate::pb::FormationStop], strings: &[Option<String>]) -> Vec<crate::pb::FormationVehicle> {
    use crate::pb;
    let mut vehicles: Vec<pb::FormationVehicle> = Vec::new();
    // the part of the journey: its vehicles' indices and the coaches (kind, number) in its first stop's order
    let mut part: Option<(Vec<usize>, Vec<(String, Option<u32>)>)> = None;
    for (stop, text) in stops.iter_mut().zip(strings) {
        let Some(coaches) = text.as_deref().and_then(short_coaches).filter(|c| !c.is_empty()) else { continue };
        let sig: Vec<(String, Option<u32>)> = coaches.iter().map(|c| (c.kind.clone(), c.number)).collect();
        let mut reversed = sig.clone();
        reversed.reverse();
        let (ids, turned) = match &part {
            Some((ids, s)) if *s == sig => (ids.clone(), false),
            Some((ids, s)) if *s == reversed => (ids.clone(), true),
            _ => {
                // another part of the journey: the last one's vehicles are in it to here
                if let Some((ids, _)) = &part {
                    for &i in ids {
                        vehicles[i].to_uic = stop.uic.clone();
                    }
                }
                let ids: Vec<usize> = (vehicles.len()..vehicles.len() + coaches.len()).collect();
                for (i, c) in coaches.iter().enumerate() {
                    let has = |o: &str| c.offers.iter().any(|x| x == o);
                    vehicles.push(pb::FormationVehicle {
                        position: i as u32 + 1,
                        number: c.number,
                        short_kind: c.kind.clone(),
                        from_uic: stop.uic.clone(),
                        closed: c.closed,
                        low_floor: has("NF"),
                        wheelchair: has("BHP"),
                        bike: has("VH") || has("VR"),
                        stroller: has("KW"),
                        family: has("FZ") || c.kind == "FA",
                        business: has("BZ"),
                        ..Default::default()
                    });
                }
                part = Some((ids.clone(), sig));
                (ids, false)
            }
        };
        let at = |i: usize| ids[if turned { ids.len() - 1 - i } else { i }];
        for (i, c) in coaches.iter().enumerate() {
            let v = &mut vehicles[at(i)];
            v.stops.push(pb::FormationVehicleAt { uic: stop.uic.clone(), sectors: c.sector.clone() });
            // (closed at one stop is closed: the app reads one figure per vehicle)
            v.closed |= c.closed;
        }
        // the goals' places at this stop (1 = the front here) as the vehicles' places
        for g in &mut stop.goals {
            let places: Vec<u32> = (g.from_position.max(1)..=g.to_position.min(coaches.len() as u32))
                .map(|p| vehicles[at(p as usize - 1)].position)
                .collect();
            if let (Some(&lo), Some(&hi)) = (places.iter().min(), places.iter().max()) {
                (g.from_position, g.to_position) = (lo, hi);
            }
        }
    }
    // the last part runs to the train's last stop
    if let (Some((ids, _)), Some(last)) = (&part, stops.last()) {
        for &i in ids {
            vehicles[i].to_uic = last.uic.clone();
        }
    }
    vehicles
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The day's count outlives a restart within its day, and only within it.
    #[test]
    fn the_day_s_count_is_kept() {
        let dir = std::env::temp_dir().join(format!("kante-formation-{}", std::process::id()));
        let path = dir.join("state").join("formation-calls");
        assert_eq!(read_day(&path, 1_000_000), None);
        write_day(&path, (1_000_000, 17_321));
        assert_eq!(read_day(&path, 1_000_000 + 3600), Some((1_000_000, 17_321)));
        assert_eq!(read_day(&path, 1_000_000 + 86_400), None, "a new day begins at zero");
        assert_eq!(read_day(&path, 999_000), None, "a count from the future (the clock went back) is not trusted");
        std::fs::write(&path, "garbage").unwrap();
        assert_eq!(read_day(&path, 1_000_000), None);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A train whose asking failed after spending a call is not asked for again for a while; one that spent none is.
    #[test]
    fn a_failed_train_is_not_asked_for_on_every_request() {
        let ago = |s: u64| Instant::now().checked_sub(Duration::from_secs(s)).unwrap();
        let failed = |s: u64, spent: bool| Failed { at: ago(s), status: StatusCode::TOO_MANY_REQUESTS, msg: "no slot", spent };
        let ok = |s: u64| Kept { at: ago(s), status: StatusCode::OK, formation: None };
        let asks = |k: Option<&Kept>, f: Option<&Failed>| without_a_call(k, f).is_none();
        // nothing kept, never failed: asked
        assert!(asks(None, None));
        // a fresh answer: not asked
        assert!(matches!(without_a_call(Some(&ok(60)), None), Some(Ok(_))));
        // failed a minute ago after a call, nothing to stand in: the failure, not another call
        assert!(matches!(without_a_call(None, Some(&failed(60, true))), Some(Err((StatusCode::TOO_MANY_REQUESTS, _)))));
        // … with an old answer to stand in: that answer
        assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(60, true))), Some(Ok(_))));
        // failed long enough ago: asked again
        assert!(asks(None, Some(&failed(KEEP_FAILED.as_secs() + 1, true))));
        // no call was spent (no slot for the first): asked again at once when there is nothing to stand in
        assert!(asks(None, Some(&failed(5, false))));
        assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(5, false))), Some(Ok(_))));
        assert!(asks(Some(&ok(900)), Some(&failed(60, false))));
    }

    /// A flood of made-up train numbers does not grow the list of failures: one that spent no call is listed only
    /// while an answer stands in for it, and a full list drops its oldest for a new one.
    #[test]
    fn the_failures_listed_are_bounded() {
        let ago = |s: u64| Instant::now().checked_sub(Duration::from_secs(s)).unwrap();
        let no_slot = Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "no slot");
        let mut c = Cache::default();
        for n in 0..3 * MAX_KEPT {
            settle(&mut c, format!("SBBP/2026-12-12/{n}"), &no_slot, false);
        }
        assert!(c.failed.is_empty(), "no call spent, nothing to stand in: not listed");
        c.kept.insert("old".into(), Kept { at: ago(900), status: StatusCode::OK, formation: None });
        settle(&mut c, "old".into(), &no_slot, false);
        assert!(c.failed.contains_key("old"), "its last answer stands in for BACK_OFF: listed");
        // full of failures still read (all within KEEP_FAILED): the oldest goes for a new one
        c.failed.clear();
        c.failed.insert("oldest".into(), Failed { at: ago(100), status: StatusCode::BAD_GATEWAY, msg: "", spent: true });
        for n in 1..MAX_KEPT {
            c.failed.insert(n.to_string(), Failed { at: ago(10), status: StatusCode::BAD_GATEWAY, msg: "", spent: true });
        }
        for n in 0..50 {
            settle(&mut c, format!("new{n}"), &Outcome::Failed(StatusCode::BAD_GATEWAY, ""), true);
            assert!(c.failed.len() <= MAX_KEPT, "{}", c.failed.len());
        }
        assert!(!c.failed.contains_key("oldest") && c.failed.contains_key("new49"));
        // one that spent no call is read for BACK_OFF only: past it, it goes before any that is still read
        // (in a full list, in the place of two others)
        assert!(c.failed.remove(&(MAX_KEPT - 1).to_string()).is_some() && c.failed.remove(&(MAX_KEPT - 2).to_string()).is_some());
        c.failed.insert("unread".into(), Failed { at: ago(BACK_OFF.as_secs() + 1), status: StatusCode::TOO_MANY_REQUESTS, msg: "", spent: false });
        c.failed.insert("read".into(), Failed { at: ago(150), status: StatusCode::BAD_GATEWAY, msg: "", spent: true });
        assert_eq!(c.failed.len(), MAX_KEPT);
        settle(&mut c, "new50".into(), &Outcome::Failed(StatusCode::BAD_GATEWAY, ""), true);
        assert!(!c.failed.contains_key("unread") && c.failed.contains_key("read") && c.failed.len() <= MAX_KEPT);
        // an answer takes the train off the list
        settle(&mut c, "new49".into(), &Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::NOT_FOUND, formation: None }), true);
        assert!(!c.failed.contains_key("new49") && c.kept.contains_key("new49"));
    }

    #[test]
    fn dates() {
        let is_date = |s| day_number(s).is_some();
        assert!(is_date("2026-11-24"));
        assert!(!is_date("2026-1-24"));
        assert!(!is_date("2026/11/24"));
        assert!(!is_date("today"));
        assert!(!is_date("2026-99-99"));
        assert!(!is_date("2026-02-29"));
        assert!(is_date("2028-02-29"));
    }

    #[test]
    fn the_answer_is_read_as_the_app_reads_it() {
        let body = br#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":8507000}},"formationShort":{"vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":4,"destinationStopPoint":{"name":"Brig"}}]}}],
            "formations":[{"formationVehicles":[{"position":2,"number":11,"vehicleIdentifier":{"typeCodeName":"B","evn":"508520"},
            "formationVehicleAtScheduledStops":[{"stopPoint":{"uic":8507000},"sectors":"CD"}],
            "vehicleProperties":{"fromStop":{"uic":8507000},"toStop":{"uic":"8501609"},"length":26.8,"number2class":60,"trolleyStatus":"Deklassiert","pictoProperties":{"bikePicto":true},"accessibilityProperties":{"numberWheelchairSpaces":2}}},
            {"position":1,"number":0}]}]}"#;
        let f = parse(body).unwrap();
        assert_eq!(f.stops[0].uic, "8507000");
        assert_eq!(f.stops[0].goals[0].destination, "Brig");
        let v = &f.vehicles[0];
        assert_eq!((v.position, v.number, v.evn.as_str(), v.to_uic.as_str()), (2, Some(11), "508520", "8501609"));
        assert_eq!((v.stops[0].uic.as_str(), v.stops[0].sectors.as_str()), ("8507000", "CD"));
        assert!(v.bike && !v.wheelchair && v.wheelchair_spaces == 2 && v.seats_second == 60 && v.status == "Deklassiert");
        assert!((v.length_m - 26.8).abs() < 1e-4);
        assert_eq!(f.vehicles[1].number, None);
        assert!(parse(b"not json").is_none());
    }

    #[test]
    fn day_numbers() {
        assert_eq!(day_number("1970-01-01"), Some(0));
        assert_eq!(day_number("2026-11-24"), Some(20_781));
        assert!(!in_window(day_number("2020-01-01").unwrap()));
    }

    #[test]
    fn short_strings_are_read_as_the_cookbook_writes_them() {
        // the cookbook's example: empty platform in A, the train from B; a unit (no way through) round the first three
        let c = short_coaches("@A,F,F@B,[(1:11#NF,W2:12@C,2:13)#VH],F").unwrap();
        let got: Vec<_> = c.iter().map(|c| (c.kind.as_str(), c.number, c.sector.as_str(), c.offers.join(";"))).collect();
        assert_eq!(got, [("1", Some(11), "B", "NF".to_string()), ("W2", Some(12), "B", String::new()), ("2", Some(13), "C", "VH".to_string())]);
        // closed, several offers, parked coaches outside the train, a locomotive and a coach without number
        let c = short_coaches("@A,X,X,[LK,-2:5#BHP;KW;NF,>12:6@B,2,%WR:7]").unwrap();
        assert_eq!(c.len(), 5);
        assert_eq!((c[0].kind.as_str(), c[0].number), ("LK", None));
        assert!(c[1].closed && c[1].offers == ["BHP", "KW", "NF"] && !c[2].closed);
        assert_eq!((c[3].kind.as_str(), c[3].number, c[3].sector.as_str()), ("2", None, "B"));
        // a platform without sectors
        let c = short_coaches("[1:1,2:2]").unwrap();
        assert!(c.iter().all(|c| c.sector.is_empty()) && c.len() == 2);
        // cut off, or not a short string
        assert!(short_coaches("@A,[1:1,2:2").is_none());
        assert!(short_coaches("@A,[1:1,2:2?]").is_none());
        assert!(short_coaches("@A,[1:12345]").is_none());
    }

    /// A stop-based answer (formations_stop_based, v2): Bern → Thun (the train turns: the same coaches the other way
    /// round) → Spiez, where the train goes on shorter, and Interlaken Ost.
    const STOP_BASED: &[u8] = br#"{"trainMetaInformation":{"trainNumber":616,"toCode":"11"},"formationsAtScheduledStops":[
        {"scheduledStop":{"stopPoint":{"uic":8507000,"name":"Bern"}},"formationShort":{"formationShortString":"@A,[(LK,1:11@B,2:12#BHP;NF,2:13)]@C,F",
            "vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}},{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}}]}},
        {"scheduledStop":{"stopPoint":{"uic":8507100,"name":"Thun"}},"formationShort":{"formationShortString":"@D,[(2:13,2:12#BHP;NF@E,1:11,LK)]",
            "vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}},{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}}]}},
        {"scheduledStop":{"stopPoint":{"uic":8507483,"name":"Spiez"}},"formationShort":{"formationShortString":"@A,[2:13,-2:12#BHP;NF]","vehicleGoals":[]}},
        {"scheduledStop":{"stopPoint":{"uic":8507492,"name":"Interlaken Ost"}},"formationShort":{"vehicleGoals":[]}}]}"#;

    #[test]
    fn a_stop_based_answer_is_read_into_vehicles() {
        let f = parse(STOP_BASED).unwrap();
        assert_eq!(f.stops.len(), 4);
        // two parts of the journey: four vehicles from Bern, two from Spiez
        assert_eq!(f.vehicles.len(), 6);
        let v = |i: usize| &f.vehicles[i];
        assert_eq!((v(0).short_kind.as_str(), v(0).position, v(0).number), ("LK", 1, None));
        assert_eq!((v(1).short_kind.as_str(), v(1).position, v(1).number), ("1", 2, Some(11)));
        assert_eq!((v(0).from_uic.as_str(), v(0).to_uic.as_str()), ("8507000", "8507483"));
        // the coach keeps its place where the train turns, and is at both stops with its sector there
        let at: Vec<_> = v(1).stops.iter().map(|s| (s.uic.as_str(), s.sectors.as_str())).collect();
        assert_eq!(at, [("8507000", "A"), ("8507100", "E")]);
        assert!(v(2).wheelchair && v(2).low_floor && !v(2).closed);
        // Thun's goals (the front there is the back at Bern) are turned into the places from Bern
        let g: Vec<_> = f.stops[1].goals.iter().map(|g| (g.from_position, g.to_position, g.destination.as_str())).collect();
        assert_eq!(g, [(3, 4, "Interlaken Ost"), (1, 2, "Spiez")]);
        // from Spiez: another part, to the last stop; the closed coach
        assert_eq!((v(4).position, v(4).number, v(4).from_uic.as_str(), v(4).to_uic.as_str()), (1, Some(13), "8507483", "8507492"));
        assert!(v(5).closed && v(5).stops[0].sectors == "A");
        // a vehicle of formations_full has no short kind
        assert!(parse(br#"{"formations":[{"formationVehicles":[{"position":1}]}]}"#).unwrap().vehicles[0].short_kind.is_empty());
        // no short string anywhere: no vehicles (the train is answered as without a formation)
        assert!(parse(br#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":1}}}]}"#).unwrap().vehicles.is_empty());
    }

    #[test]
    fn the_stop_based_view_is_asked_for_today_only() {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
        let (today, secs) = kante_core::time::from_unix(now);
        assert!(stops_day(today as i64));
        assert!(!stops_day(today as i64 + 1));
        assert_eq!(stops_day(today as i64 - 1), secs < 5 * 3600);
    }
}
