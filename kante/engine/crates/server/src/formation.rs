//! GetFormation (kante/proto, `grpc.rs`): a train's formation (its coaches in order, the sectors each one stands in
//! at every stop, 1st and 2nd class, wheelchair and bike spaces, closed coaches), from the Train Formation Service of
//! opentransportdata.swiss (`formation/v2/formations_full`), read into the API's `Formation` (`parse()`).
//!
//! The key stays on the server: `KANTE_OTD_FORMATION_KEY`, or `"formation"` in `data/secrets/otd.json`. It is a
//! subscription of its own in the API manager (the SIRI-ET key does not open it). Without one the call answers
//! FAILED_PRECONDITION and the app shows the train from the timetable's sectors alone.
//!
//! The service has today and up to three days ahead. Its plan allows 50 calls a minute and 20,000 a day: answers
//! are kept for ten minutes (also when there is none), requests for the same train at once share one call, and no
//! more than `PER_MINUTE` calls go out in a minute and `PER_DAY` in a day. A call over the minute's budget waits a
//! little for a slot; one that still cannot be made, or fails, gets the last answer for the train (`STALE`). A call
//! runs to its end and is kept even when the one who asked has given up waiting.

use crate::state::App;
use axum::http::StatusCode;
use parking_lot::Mutex;
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

const URL: &str = "https://api.opentransportdata.swiss/formation/v2/formations_full";
const KEEP: Duration = Duration::from_secs(600);
/// How old an answer may be that stands in for one the service cannot be asked for now.
const STALE: Duration = Duration::from_secs(2 * 3600);
/// After a failed call for a train that has a stand-in, the stand-in is given without asking again for this long.
const BACK_OFF: Duration = Duration::from_secs(30);
const KEEP_NONE: Duration = Duration::from_secs(600);
const PER_MINUTE: usize = 30;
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
    /// When the last call for a train failed.
    failed: HashMap<String, Instant>,
    sent: VecDeque<Instant>,
    /// When the day's count began, and the calls since.
    day: Option<(Instant, usize)>,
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
        if let Some(k) = c.kept.get(&id) {
            let keep = if k.status == StatusCode::OK { KEEP } else { KEEP_NONE };
            if k.at.elapsed() < keep {
                return Ok(k.clone());
            }
            // its last call failed a moment ago: the stand-in, rather than another call that would fail as well
            if k.status == StatusCode::OK && k.at.elapsed() < STALE && c.failed.get(&id).is_some_and(|t| t.elapsed() < BACK_OFF) {
                return Ok(k.clone());
            }
        }
        match c.asking.get(&id) {
            Some(job) => job.clone(),
            None => {
                // a task of its own: the call goes on and its answer is kept when the one who asked has gone (the
                // app gives up after 8 s, a call may take 20); the lock is held until it is listed
                let (evu, train, key) = (evu.to_string(), train.to_string(), id.clone());
                let (tx, rx) = tokio::sync::watch::channel(None);
                tokio::spawn(async move {
                    let got = ask(app, evu, date, train).await;
                    let mut c = cache().lock();
                    c.asking.remove(&key);
                    if matches!(got, Outcome::Failed(..)) {
                        if c.failed.len() >= MAX_KEPT {
                            c.failed.retain(|_, t| t.elapsed() < BACK_OFF);
                        }
                        c.failed.insert(key.clone(), Instant::now());
                    } else {
                        c.failed.remove(&key);
                    }
                    if let Outcome::Kept(k) = &got {
                        if c.kept.len() >= MAX_KEPT {
                            evict(&mut c.kept);
                        }
                        c.kept.insert(key, k.clone());
                    }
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

/// Room in a full cache: answers too old to stand in for a new one go, then the oldest.
fn evict(kept: &mut HashMap<String, Kept>) {
    kept.retain(|_, k| k.at.elapsed() < if k.status == StatusCode::OK { STALE } else { KEEP_NONE });
    while kept.len() >= MAX_KEPT {
        let Some(oldest) = kept.iter().min_by_key(|(_, k)| k.at).map(|(id, _)| id.clone()) else { break };
        kept.remove(&oldest);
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
    let stops = list(&v, "formationsAtScheduledStops")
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
    let vehicles = list(&v, "formations")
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
            }
        })
        .collect();
    Some(pb::Formation { stops, vehicles })
}

/// One call to the service, within the minute's and the day's budget.
async fn ask(app: Arc<App>, evu: String, date: String, train: String) -> Outcome {
    let Some(key) = crate::live::secret(&app, "KANTE_OTD_FORMATION_KEY", "formation") else {
        return Outcome::Failed(StatusCode::SERVICE_UNAVAILABLE, "no key for the Train Formation Service on this server");
    };
    // within the minute's budget: a call over it waits for a slot when one frees soon, rather than failing
    let started = Instant::now();
    loop {
        let wait = {
            let mut c = cache().lock();
            let now = Instant::now();
            while c.sent.front().is_some_and(|t| now.duration_since(*t) > Duration::from_secs(60)) {
                c.sent.pop_front();
            }
            if c.day.is_none_or(|(start, _)| now.duration_since(start) > Duration::from_secs(86_400)) {
                c.day = Some((now, 0));
            }
            if c.day.is_some_and(|(_, n)| n >= PER_DAY) {
                return Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the formation requests of the day are used up");
            }
            if c.sent.len() < PER_MINUTE {
                c.sent.push_back(now);
                if let Some((_, n)) = c.day.as_mut() {
                    *n += 1;
                }
                break;
            }
            // when the oldest call of the minute leaves it
            c.sent.front().map(|t| (*t + Duration::from_secs(60)).saturating_duration_since(now) + Duration::from_millis(20))
        };
        match wait {
            Some(w) if started.elapsed() + w <= SLOT_WAIT => tokio::time::sleep(w).await,
            _ => return Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "too many formation requests this minute"),
        }
    }
    let (evu_, date_, train_) = (evu.clone(), date.clone(), train.clone());
    let got = tokio::task::spawn_blocking(move || -> Result<(u16, Vec<u8>), String> {
        let resp = agent()
            .get(URL)
            .query("evu", &evu)
            .query("operationDate", &date)
            .query("trainNumber", &train)
            .header("Authorization", format!("Bearer {}", key.trim()))
            .header("Accept", "application/json")
            .call()
            .map_err(|e| e.to_string())?;
        let status = resp.status().as_u16();
        let body = resp.into_body().into_with_config().limit(16 << 20).read_to_vec().map_err(|e| e.to_string())?;
        Ok((status, body))
    })
    .await;
    let (status, body) = match got {
        Ok(Ok(x)) => x,
        Ok(Err(e)) => {
            eprintln!("formation: {e}");
            return Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service could not be reached");
        }
        Err(_) => return Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed"),
    };
    match status {
        200 if !body.is_empty() => match parse(&body) {
            Some(f) => Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::OK, formation: Some(Arc::new(f)) }),
            // not kept: asked again next time
            None => Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service's answer is not JSON"),
        },
        // no formation for this train (not one of the railway's, not in the days the service has, or not planned yet)
        200 | 204 | 400 | 404 => {
            if status == 400 {
                // (what the service objects to: some trains it has are answered so; the app then asks elsewhere)
                eprintln!("formation: HTTP 400 for {evu_}/{date_}/{train_}: {}", String::from_utf8_lossy(&body[..body.len().min(300)]));
            }
            Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::NOT_FOUND, formation: None })
        }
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

#[cfg(test)]
mod tests {
    use super::*;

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
}
