//! Work kept off the async threads, the vehicle stream, and train formations.

use crate::moment::now_unix;
use crate::pb;
use crate::state::App;
use kante_core::geo::BBox;
use std::sync::Arc;

pub const MAX_STREAMS: usize = 200;

pub async fn run_heavy<T: Send + 'static>(
    heavy: &Arc<tokio::sync::Semaphore>,
    work: impl FnOnce() -> T + Send + 'static,
) -> Option<T> {
    let permit = heavy.clone().acquire_owned().await.ok()?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        work()
    })
    .await
    .ok()
}

pub struct StreamSlot(Arc<App>);
impl StreamSlot {
    pub fn take(app: &Arc<App>) -> Option<StreamSlot> {
        use std::sync::atomic::Ordering;
        if app.streams.fetch_add(1, Ordering::SeqCst) >= MAX_STREAMS {
            app.streams.fetch_sub(1, Ordering::SeqCst);
            return None;
        }
        Some(StreamSlot(app.clone()))
    }
}
impl Drop for StreamSlot {
    fn drop(&mut self) {
        self.0.streams.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
    }
}

pub fn stream(app: Arc<App>, bbox: BBox, slot: StreamSlot) -> impl futures_util::Stream<Item = pb::VehiclesResponse> {
    let (rx, stop) = (app.live_tx.subscribe(), app.shutdown.subscribe());
    futures_util::stream::unfold((app, rx, stop, true, slot), move |(app, mut rx, mut stop, first, slot)| async move {
        if *stop.borrow() {
            return None;
        }
        if !first {
            let tick = tokio::time::sleep(std::time::Duration::from_secs(15));
            tokio::select! {
                r = rx.changed() => { r.ok()?; }
                _ = stop.changed() => return None,
                _ = tick => {}
            }
        }
        let (now, a) = (now_unix(), app.clone());
        let body = run_heavy(&app.heavy, move || kante_answer::liveapi::vehicles(&a, &bbox, now)).await?;
        Some((body, (app, rx, stop, false, slot)))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_cancelled_request_keeps_its_permit_until_the_work_ends() {
        let heavy = Arc::new(tokio::sync::Semaphore::new(1));
        let ((release, wait), (done_tx, done_rx)) =
            (std::sync::mpsc::channel::<()>(), std::sync::mpsc::channel::<()>());
        let h = heavy.clone();
        let req = tokio::spawn(async move {
            run_heavy(&h, move || {
                wait.recv().ok();
                done_tx.send(()).ok();
            })
            .await
        });
        while heavy.available_permits() > 0 {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
        req.abort();
        let _ = req.await;
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        assert_eq!(heavy.available_permits(), 0);
        release.send(()).unwrap();
        done_rx.recv().unwrap();
        for _ in 0..100 {
            if heavy.available_permits() == 1 {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
        panic!("the permit was not given back after the work ended");
    }
}

// ------------------------------------------------------------------ train formations

pub mod formation {
    use crate::pb;
    use crate::state::App;
    use axum::http::StatusCode;
    use kante_core::{time::Date, ExtraTrip, Mode, ServiceIdx, Timetable};
    use parking_lot::Mutex;
    use std::collections::{HashMap, VecDeque};
    use std::path::Path;
    use std::sync::{Arc, OnceLock};
    use std::time::{Duration, Instant};

    const URL: &str = "https://api.opentransportdata.swiss/formation/v2/formations_full";
    const URL_STOPS: &str = "https://api.opentransportdata.swiss/formation/v2/formations_stop_based";
    const KEEP: Duration = Duration::from_secs(600);
    const STALE: Duration = Duration::from_secs(2 * 3600);
    const BACK_OFF: Duration = Duration::from_secs(30);
    const KEEP_NONE: Duration = Duration::from_secs(600);
    const KEEP_FAILED: Duration = Duration::from_secs(180);
    const PER_MINUTE: usize = 45;
    const SLOT_WAIT: Duration = Duration::from_secs(4);
    const PER_DAY: usize = 18_000;
    const MAX_KEPT: usize = 4000;
    const EVUS: &[&str] = &["BLSP", "SBBP", "MBC", "OeBB", "RhB", "SOB", "THURBO", "TPF", "TRN", "VDBB", "ZB", "SZU"];

    #[derive(Clone)]
    pub struct Kept {
        at: Instant,
        pub status: StatusCode,
        pub formation: Option<Arc<pb::Formation>>,
    }
    #[derive(Clone)]
    enum Outcome {
        Kept(Kept),
        Failed(StatusCode, &'static str),
    }
    #[derive(Clone, Copy)]
    struct Failed {
        at: Instant,
        status: StatusCode,
        msg: &'static str,
        spent: bool,
    }

    #[derive(Default)]
    struct Cache {
        kept: HashMap<String, Kept>,
        asking: HashMap<String, tokio::sync::watch::Receiver<Option<Outcome>>>,
        failed: HashMap<String, Failed>,
        sent: VecDeque<Instant>,
        day: Option<(u64, usize)>,
    }

    fn without_a_call(
        kept: Option<&Kept>,
        failed: Option<&Failed>,
    ) -> Option<Result<Kept, (StatusCode, &'static str)>> {
        if let Some(k) = kept.filter(|k| k.at.elapsed() < if k.status == StatusCode::OK { KEEP } else { KEEP_NONE }) {
            return Some(Ok(k.clone()));
        }
        let f = failed?;
        let stand_in = kept.filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE);
        ((f.at.elapsed() < BACK_OFF && stand_in.is_some()) || (f.spent && f.at.elapsed() < KEEP_FAILED))
            .then(|| stand_in.cloned().ok_or((f.status, f.msg)))
    }
    fn cache() -> &'static Mutex<Cache> {
        static C: OnceLock<Mutex<Cache>> = OnceLock::new();
        C.get_or_init(|| Mutex::new(Cache::default()))
    }
    fn agent() -> &'static ureq::Agent {
        static A: OnceLock<ureq::Agent> = OnceLock::new();
        A.get_or_init(|| {
            ureq::Agent::new_with_config(
                ureq::Agent::config_builder()
                    .user_agent(kante_rt::fetch::USER_AGENT)
                    .http_status_as_error(false)
                    .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
                    .timeout_connect(Some(Duration::from_secs(8)))
                    .timeout_global(Some(Duration::from_secs(20)))
                    .build(),
            )
        })
    }
    fn day_number(s: &str) -> Option<i64> {
        let b = s.as_bytes();
        let ok = b.len() == 10
            && b[4] == b'-'
            && b[7] == b'-'
            && b.iter().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit());
        ok.then(|| kante_core::time::parse_date(s).map(i64::from)).flatten()
    }
    fn in_window(day: i64) -> bool {
        let today = crate::moment::now_unix() / 86_400;
        (today - 1..=today + 4).contains(&day)
    }

    fn on_rails(m: Mode) -> bool {
        matches!(m, Mode::Rail | Mode::RackRail)
    }

    /// The numbers of the timetable's rail trips with the services they run on, sorted.
    pub struct TrainNumbers(Vec<(u32, ServiceIdx)>);
    impl TrainNumbers {
        pub fn new(tt: &Timetable) -> Self {
            let mut all: Vec<_> = tt
                .patterns
                .iter()
                .filter(|p| on_rails(tt.lines[p.line as usize].mode))
                .flat_map(|p| &tt.trips[p.trips_off as usize..(p.trips_off + p.n_trips) as usize])
                .filter_map(|t| Some((tt.str(t.short_name).trim().parse().ok()?, t.service)))
                .collect();
            all.sort_unstable();
            all.dedup();
            all.shrink_to_fit();
            TrainNumbers(all)
        }
        fn runs(&self, tt: &Timetable, train: u32, date: Date) -> bool {
            self.0[self.0.partition_point(|x| x.0 < train)..]
                .iter()
                .take_while(|x| x.0 == train)
                .any(|x| tt.service_active(x.1, date))
        }
    }
    /// Whether a train added live has this number: it is in its reference only ("ch:1:sjyid:100001:24125-001").
    fn is_extra(x: &ExtraTrip, train: u32, date: Date) -> bool {
        let number = x.id.rsplit(':').next().and_then(|s| s.split('-').next());
        x.date == date && x.mode.is_none_or(on_rails) && number.and_then(|n| n.parse().ok()) == Some(train)
    }
    /// Whether a train of this number runs that day, by the timetable or added live. Asked before any call goes out:
    /// a made-up number would cost two of the few there are for everyone.
    fn runs(app: &App, train: u32, date: Date) -> bool {
        app.train_numbers.get_or_init(|| TrainNumbers::new(&app.tt)).runs(&app.tt, train, date)
            || app.live_view().is_some_and(|l| l.extras().iter().any(|x| is_extra(x, train, date)))
    }

    /// `asked`: who asks, if not this machine; an answer that is not here yet costs them one of their own calls.
    pub async fn fetch(
        app: Arc<App>,
        asked: Option<&crate::limits::Asked>,
        evu: &str,
        date: &str,
        train: &str,
    ) -> Result<Kept, (StatusCode, &'static str)> {
        let evu =
            EVUS.iter().find(|e| e.eq_ignore_ascii_case(evu.trim())).ok_or((StatusCode::BAD_REQUEST, "unknown evu"))?;
        let train = train.trim().trim_start_matches('0');
        if train.is_empty() || train.len() > 6 || !train.bytes().all(|c| c.is_ascii_digit()) {
            return Err((StatusCode::BAD_REQUEST, "train: a train number"));
        }
        let day = day_number(date.trim()).ok_or((StatusCode::BAD_REQUEST, "date: YYYY-MM-DD"))?;
        if !in_window(day) {
            return Err((StatusCode::NOT_FOUND, "no formation for this day"));
        }
        let (date, id) = (date.trim().to_string(), format!("{evu}/{}/{train}", date.trim()));
        let known = train.parse().is_ok_and(|n| runs(&app, n, day as Date));
        let job = {
            let mut c = cache().lock();
            if let Some(r) = without_a_call(c.kept.get(&id), c.failed.get(&id)) {
                return r;
            }
            match c.asking.get(&id) {
                Some(job) => job.clone(),
                None if !known => return Err((StatusCode::NOT_FOUND, "no such train runs that day")),
                None if asked.is_some_and(|a| !a.may_ask_on()) => {
                    return Err((StatusCode::TOO_MANY_REQUESTS, "too many formation requests; try again later"))
                }
                None => {
                    let ((evu, train, key), (tx, rx)) =
                        ((evu.to_string(), train.to_string(), id.clone()), tokio::sync::watch::channel(None));
                    tokio::spawn(async move {
                        let (got, spent) = ask(app, evu, date, train).await;
                        let mut c = cache().lock();
                        c.asking.remove(&key);
                        match &got {
                            Outcome::Failed(status, msg) => {
                                if c.failed.len() >= MAX_KEPT {
                                    c.failed.retain(|_, f| f.at.elapsed() < BACK_OFF.max(KEEP_FAILED));
                                }
                                c.failed.insert(key, Failed { at: Instant::now(), status: *status, msg, spent });
                            }
                            Outcome::Kept(k) => {
                                c.failed.remove(&key);
                                if c.kept.len() >= MAX_KEPT {
                                    evict(&mut c.kept);
                                }
                                c.kept.insert(key, k.clone());
                            }
                        }
                        tx.send_replace(Some(got));
                    });
                    c.asking.insert(id.clone(), rx.clone());
                    rx
                }
            }
        };
        let got = match job.clone().wait_for(Option::is_some).await.map(|v| v.clone()) {
            Ok(v) => v,
            Err(_) => {
                let mut c = cache().lock();
                if c.asking.get(&id).is_some_and(|x| x.same_channel(&job)) {
                    c.asking.remove(&id);
                }
                None
            }
        };
        match got.unwrap_or(Outcome::Failed(StatusCode::INTERNAL_SERVER_ERROR, "the formation request failed")) {
            Outcome::Kept(k) => Ok(k),
            Outcome::Failed(status, msg) => cache()
                .lock()
                .kept
                .get(&id)
                .filter(|k| k.status == StatusCode::OK && k.at.elapsed() < STALE)
                .cloned()
                .ok_or((status, msg)),
        }
    }

    fn evict(kept: &mut HashMap<String, Kept>) {
        kept.retain(|_, k| k.at.elapsed() < if k.status == StatusCode::OK { STALE } else { KEEP_NONE });
        while kept.len() >= MAX_KEPT {
            let Some(oldest) = kept.iter().min_by_key(|(_, k)| k.at).map(|(id, _)| id.clone()) else { break };
            kept.remove(&oldest);
        }
    }

    pub fn parse(body: &[u8]) -> Option<pb::Formation> {
        use serde_json::Value;
        let v: Value = serde_json::from_slice(body).ok()?;
        fn list<'a>(v: &'a Value, k: &str) -> &'a [Value] {
            v.get(k).and_then(Value::as_array).map_or(&[], Vec::as_slice)
        }
        fn at<'a>(v: &'a Value, path: &[&str]) -> &'a Value {
            path.iter().try_fold(v, |v, k| v.get(*k)).unwrap_or(&Value::Null)
        }
        let num = |v: &Value| v.as_f64().or_else(|| v.as_str().and_then(|s| s.trim().parse().ok())).unwrap_or(0.0);
        let (uint, flag) = (|v: &Value| num(v).max(0.0) as u32, |v: &Value| v.as_bool().unwrap_or(false));
        let text = |v: &Value| match v {
            Value::String(s) => s.clone(),
            Value::Number(n) => n.to_string(),
            _ => String::new(),
        };
        let at_stops = list(&v, "formationsAtScheduledStops");
        let mut stops: Vec<pb::FormationStop> = at_stops
            .iter()
            .map(|f| pb::FormationStop {
                uic: text(at(f, &["scheduledStop", "stopPoint", "uic"])),
                goals: list(at(f, &["formationShort"]), "vehicleGoals")
                    .iter()
                    .map(|g| pb::FormationGoal {
                        from_position: uint(at(g, &["fromVehicleAtPosition"])),
                        to_position: uint(at(g, &["toVehicleAtPosition"])),
                        destination: text(at(g, &["destinationStopPoint", "name"])),
                    })
                    .collect(),
            })
            .collect();
        let mut vehicles: Vec<pb::FormationVehicle> = list(&v, "formations")
            .iter()
            .flat_map(|f| list(f, "formationVehicles"))
            .map(|x| {
                let p = at(x, &["vehicleProperties"]);
                let picto = |k: &str| flag(at(p, &["pictoProperties", k]));
                pb::FormationVehicle {
                    position: uint(at(x, &["position"])),
                    number: Some(uint(at(x, &["number"]))).filter(|&n| n > 0),
                    type_code: text(at(x, &["vehicleIdentifier", "typeCodeName"])),
                    evn: text(at(x, &["vehicleIdentifier", "evn"])),
                    stops: list(x, "formationVehicleAtScheduledStops")
                        .iter()
                        .map(|a| pb::FormationVehicleAt {
                            uic: text(at(a, &["stopPoint", "uic"])),
                            sectors: text(at(a, &["sectors"])),
                        })
                        .collect(),
                    from_uic: text(at(p, &["fromStop", "uic"])),
                    to_uic: text(at(p, &["toStop", "uic"])),
                    length_m: num(at(p, &["length"])) as f32,
                    seats_first: uint(at(p, &["number1class"])),
                    seats_second: uint(at(p, &["number2class"])),
                    restaurant_places: uint(at(p, &["numberRestaurantSpace"])),
                    beds: uint(at(p, &["numberBeds"])),
                    bike_platform: flag(at(p, &["bikePlatform"])),
                    bike_hooks: uint(at(p, &["numberBikeHooks"])),
                    low_floor: flag(at(p, &["lowFloorTrolley"])),
                    closed: flag(at(p, &["closed"])),
                    status: text(at(p, &["trolleyStatus"])),
                    wheelchair_spaces: uint(at(p, &["accessibilityProperties", "numberWheelchairSpaces"])),
                    wheelchair: picto("wheelchairPicto"),
                    bike: picto("bikePicto"),
                    stroller: picto("strollerPicto"),
                    family: picto("familyZonePicto"),
                    business: picto("businessZonePicto"),
                    short_kind: String::new(),
                }
            })
            .collect();
        if vehicles.is_empty() {
            let strings: Vec<Option<&str>> =
                at_stops.iter().map(|f| at(f, &["formationShort", "formationShortString"]).as_str()).collect();
            vehicles = short_vehicles(&mut stops, &strings);
        }
        Some(pb::Formation { stops, vehicles })
    }

    fn read_day(path: &Path, now: u64) -> Option<(u64, usize)> {
        let text = std::fs::read_to_string(path).ok()?;
        let mut it = text.split_whitespace();
        let (start, n): (u64, usize) = (it.next()?.parse().ok()?, it.next()?.parse().ok()?);
        (start <= now && now - start < 86_400).then_some((start, n))
    }
    fn write_day(path: &Path, (start, n): (u64, usize)) {
        let tmp = path.with_extension("part");
        let wrote = std::fs::create_dir_all(path.parent().unwrap_or(Path::new(".")))
            .and_then(|_| std::fs::write(&tmp, format!("{start} {n}\n")))
            .and_then(|_| std::fs::rename(&tmp, path));
        if let Err(e) = wrote {
            eprintln!("formation: cannot keep the day's count in {}: {e}", path.display());
        }
    }

    async fn slot(started: Instant, count: &Path) -> Result<(), Outcome> {
        loop {
            let wait = {
                let mut c = cache().lock();
                let (now, unix) = (Instant::now(), crate::moment::now_unix().max(0) as u64);
                while c.sent.front().is_some_and(|t| now.duration_since(*t) > Duration::from_secs(60)) {
                    c.sent.pop_front();
                }
                if c.day.is_none() {
                    c.day = read_day(count, unix);
                }
                if c.day.is_none_or(|(start, _)| unix.saturating_sub(start) >= 86_400) {
                    c.day = Some((unix, 0));
                }
                if c.day.is_some_and(|(_, n)| n >= PER_DAY) {
                    return Err(Outcome::Failed(
                        StatusCode::TOO_MANY_REQUESTS,
                        "the formation requests of the day are used up",
                    ));
                }
                if c.sent.len() < PER_MINUTE {
                    c.sent.push_back(now);
                    if let Some((start, n)) = c.day.as_mut() {
                        *n += 1;
                        write_day(count, (*start, *n));
                    }
                    return Ok(());
                }
                c.sent
                    .front()
                    .map(|t| (*t + Duration::from_secs(60)).saturating_duration_since(now) + Duration::from_millis(20))
            };
            match wait {
                Some(w) if started.elapsed() + w <= SLOT_WAIT => tokio::time::sleep(w).await,
                _ => {
                    return Err(Outcome::Failed(
                        StatusCode::TOO_MANY_REQUESTS,
                        "too many formation requests this minute",
                    ))
                }
            }
        }
    }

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

    fn failure(status: u16) -> Outcome {
        match status {
            401 | 403 => {
                eprintln!(
                    "formation: HTTP {status}: the key was refused (is it subscribed to the Train Formation Service?)"
                );
                Outcome::Failed(
                    StatusCode::SERVICE_UNAVAILABLE,
                    "the server's key for the Train Formation Service was refused",
                )
            }
            429 => Outcome::Failed(StatusCode::TOO_MANY_REQUESTS, "the Train Formation Service's quota is used up"),
            s => {
                eprintln!("formation: HTTP {s}");
                Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service answered with an error")
            }
        }
    }
    fn stops_day(day: i64) -> bool {
        let (today, secs) = kante_core::time::from_unix(crate::moment::now_unix());
        day == today as i64 || (day == today as i64 - 1 && secs < 5 * 3600)
    }
    async fn ask(app: Arc<App>, evu: String, date: String, train: String) -> (Outcome, bool) {
        let Some(key) = crate::live::secret(&app, "KANTE_OTD_FORMATION_KEY", "formation") else {
            return (
                Outcome::Failed(
                    StatusCode::SERVICE_UNAVAILABLE,
                    "no key for the Train Formation Service on this server",
                ),
                false,
            );
        };
        let count = app.data_dir.join("state").join("formation-calls");
        if let Err(o) = slot(Instant::now(), &count).await {
            return (o, false);
        }
        (ask_with(&key, &count, &evu, &date, &train).await, true)
    }
    fn interpret(status: u16, body: &[u8]) -> Option<Outcome> {
        match status {
            200 if !body.is_empty() => match parse(body) {
                Some(f) if !f.vehicles.is_empty() => Some(Outcome::Kept(Kept {
                    at: Instant::now(),
                    status: StatusCode::OK,
                    formation: Some(Arc::new(f)),
                })),
                Some(_) => None,
                None => {
                    Some(Outcome::Failed(StatusCode::BAD_GATEWAY, "the Train Formation Service's answer is not JSON"))
                }
            },
            200 | 204 | 400 | 404 => None,
            s => Some(failure(s)),
        }
    }
    async fn ask_with(key: &str, count: &Path, evu: &str, date: &str, train: &str) -> Outcome {
        let none = || Outcome::Kept(Kept { at: Instant::now(), status: StatusCode::NOT_FOUND, formation: None });
        let (status, body) = match get(URL, key, evu, date, train).await {
            Ok(x) => x,
            Err(o) => return o,
        };
        if let Some(o) = interpret(status, &body) {
            return o;
        }
        if !day_number(date).is_some_and(stops_day) {
            return none();
        }
        if let Err(o) = slot(Instant::now(), count).await {
            return o;
        }
        let (status2, body2) = match get(URL_STOPS, key, evu, date, train).await {
            Ok(x) => x,
            Err(o) => return o,
        };
        if let Some(o) = interpret(status2, &body2) {
            return o;
        }
        if status == 400 {
            eprintln!(
                "formation: HTTP 400 for {evu}/{date}/{train}: {}",
                String::from_utf8_lossy(&body[..body.len().min(300)])
            );
        }
        none()
    }

    #[derive(Debug, Clone, PartialEq)]
    struct ShortCoach {
        kind: String,
        number: Option<u32>,
        sector: String,
        offers: Vec<String>,
        closed: bool,
    }

    fn short_coaches(text: &str) -> Option<Vec<ShortCoach>> {
        let bracketed = text.contains('[');
        let (mut inside, mut sector, mut out, mut rest) = (!bracketed, String::new(), Vec::new(), text);
        while !rest.is_empty() {
            if let Some(r) = rest.strip_prefix('@') {
                let c = r.chars().next().filter(char::is_ascii_uppercase)?;
                (sector, rest) = (c.to_string(), &r[c.len_utf8()..]);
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
            let (before, p) = part.split_at(part.find(|c: char| !"[]()-=>%".contains(c)).unwrap_or(part.len()));
            let kind_len = p.find(|c: char| !(c.is_ascii_digit() || c.is_ascii_uppercase())).unwrap_or(p.len());
            if kind_len == 0 || kind_len > 3 {
                return None;
            }
            let (kind, mut p) = p.split_at(kind_len);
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
                (number, p) = (r[..n].parse::<u32>().ok().filter(|&n| n > 0), &r[n..]);
                closers(&mut p, &mut after);
            }
            let mut offers = Vec::new();
            if let Some(r) = p.strip_prefix('#') {
                let n = r.find(|c: char| !(c.is_ascii_uppercase() || c == ';')).unwrap_or(r.len());
                (offers, p) = (r[..n].split(';').filter(|o| !o.is_empty()).map(str::to_string).collect(), &r[n..]);
                closers(&mut p, &mut after);
            }
            if !p.is_empty() {
                return None;
            }
            inside |= before.contains('[');
            if inside && kind != "F" && kind != "X" {
                out.push(ShortCoach {
                    kind: kind.to_string(),
                    number,
                    sector: sector.clone(),
                    offers,
                    closed: before.contains('-'),
                });
            }
            if bracketed && after.contains(']') {
                inside = false;
            }
        }
        (!(bracketed && inside)).then_some(out)
    }

    type CoachSig = Vec<(String, Option<u32>)>;

    fn short_vehicles(stops: &mut [pb::FormationStop], strings: &[Option<&str>]) -> Vec<pb::FormationVehicle> {
        let (mut vehicles, mut part): (Vec<pb::FormationVehicle>, Option<(Vec<usize>, CoachSig)>) = (Vec::new(), None);
        for (stop, text) in stops.iter_mut().zip(strings) {
            let Some(coaches) = text.and_then(short_coaches).filter(|c| !c.is_empty()) else { continue };
            let sig: CoachSig = coaches.iter().map(|c| (c.kind.clone(), c.number)).collect();
            let mut reversed = sig.clone();
            reversed.reverse();
            let (ids, turned) = match &part {
                Some((ids, s)) if *s == sig => (ids.clone(), false),
                Some((ids, s)) if *s == reversed => (ids.clone(), true),
                _ => {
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
                v.closed |= c.closed;
            }
            for g in &mut stop.goals {
                let places: Vec<u32> = (g.from_position.max(1)..=g.to_position.min(coaches.len() as u32))
                    .map(|p| vehicles[at(p as usize - 1)].position)
                    .collect();
                if let (Some(&lo), Some(&hi)) = (places.iter().min(), places.iter().max()) {
                    (g.from_position, g.to_position) = (lo, hi);
                }
            }
        }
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

        const STOP_BASED: &[u8] = concat!(
            r#"{"trainMetaInformation":{"trainNumber":616,"toCode":"11"},"formationsAtScheduledStops":["#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507000,"name":"Bern"}},"formationShort":{"formationShortString":"@A,[(LK,1:11@B,2:12#BHP;NF,2:13)]@C,F","#,
            r#""vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}},"#,
            r#"{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}}]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507100,"name":"Thun"}},"formationShort":{"formationShortString":"@D,[(2:13,2:12#BHP;NF@E,1:11,LK)]","#,
            r#""vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":2,"destinationStopPoint":{"uic":8507492,"name":"Interlaken Ost"}},"#,
            r#"{"fromVehicleAtPosition":3,"toVehicleAtPosition":4,"destinationStopPoint":{"uic":8507492,"name":"Spiez"}}]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507483,"name":"Spiez"}},"formationShort":{"formationShortString":"@A,[2:13,-2:12#BHP;NF]","vehicleGoals":[]}},"#,
            r#"{"scheduledStop":{"stopPoint":{"uic":8507492,"name":"Interlaken Ost"}},"formationShort":{"vehicleGoals":[]}}]}"#,
        ).as_bytes();

        #[test]
        fn day_count_backoff_and_dates() {
            let dir = std::env::temp_dir().join(format!("kante-formation-{}", std::process::id()));
            let path = dir.join("state").join("formation-calls");
            assert_eq!(read_day(&path, 1_000_000), None);
            write_day(&path, (1_000_000, 17_321));
            assert_eq!(read_day(&path, 1_000_000 + 3600), Some((1_000_000, 17_321)));
            assert_eq!((read_day(&path, 1_000_000 + 86_400), read_day(&path, 999_000)), (None, None));
            std::fs::write(&path, "garbage").unwrap();
            assert_eq!(read_day(&path, 1_000_000), None);
            std::fs::remove_dir_all(&dir).ok();

            let ago = |s: u64| Instant::now().checked_sub(Duration::from_secs(s)).unwrap();
            let failed = |s: u64, spent: bool| Failed {
                at: ago(s),
                status: StatusCode::TOO_MANY_REQUESTS,
                msg: "no slot",
                spent,
            };
            let ok = |s: u64| Kept { at: ago(s), status: StatusCode::OK, formation: None };
            let asks = |k: Option<&Kept>, f: Option<&Failed>| without_a_call(k, f).is_none();
            assert!(asks(None, None) && asks(None, Some(&failed(KEEP_FAILED.as_secs() + 1, true))));
            assert!(asks(None, Some(&failed(5, false))) && asks(Some(&ok(900)), Some(&failed(60, false))));
            assert!(matches!(without_a_call(Some(&ok(60)), None), Some(Ok(_))));
            assert!(matches!(
                without_a_call(None, Some(&failed(60, true))),
                Some(Err((StatusCode::TOO_MANY_REQUESTS, _)))
            ));
            assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(60, true))), Some(Ok(_))));
            assert!(matches!(without_a_call(Some(&ok(900)), Some(&failed(5, false))), Some(Ok(_))));

            for (s, ok_d) in [
                ("2026-11-24", true),
                ("2026-1-24", false),
                ("2026/11/24", false),
                ("today", false),
                ("2026-99-99", false),
                ("2026-02-29", false),
                ("2028-02-29", true),
            ] {
                assert_eq!(day_number(s).is_some(), ok_d, "{s}");
            }
            assert_eq!((day_number("1970-01-01"), day_number("2026-11-24")), (Some(0), Some(20_781)));
            assert!(!in_window(day_number("2020-01-01").unwrap()));
            let (today, secs) = kante_core::time::from_unix(crate::moment::now_unix());
            assert!(
                stops_day(today as i64)
                    && !stops_day(today as i64 + 1)
                    && stops_day(today as i64 - 1) == (secs < 5 * 3600)
            );
        }

        /// Two days (today and tomorrow) of an IC 616 and a bus 777, today only.
        fn timetable(today: Date) -> Timetable {
            use kante_core::{geo::LatLon, *};
            let line = |name: &str, mode| Line {
                gtfs_route_id: name.into(),
                name: name.into(),
                category: String::new(),
                mode,
                route_type: 0,
                agency: 0,
            };
            let trip = |pattern, short_name| Trip {
                pattern,
                service: 0,
                headsign: 0,
                short_name,
                gtfs_id: 0,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            };
            let mut tt = Timetable {
                start_date: today,
                n_days: 2,
                service_words: 1,
                service_bits: vec![0b01].into(),
                ..Default::default()
            };
            for s in ["", "616", "777"] {
                tt.strings.push(s);
            }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![line("IC", Mode::Rail), line("B", Mode::Bus)];
            tt.patterns =
                (0..2).map(|i| Pattern { line: i, stops_off: 0, n_stops: 1, trips_off: i, n_trips: 1 }).collect();
            let pos = LatLon::from_deg(46.949, 7.439);
            tt.stations = vec![Station {
                gtfs_id: "st".into(),
                name: "Bern".into(),
                pos,
                didok: 0,
                stops: vec![0],
                weight: 1,
                modes: 0,
            }];
            tt.stops = vec![Stop {
                gtfs_id: "q".into(),
                sloid: String::new(),
                station: 0,
                pos,
                label: String::new(),
                sectors: String::new(),
                precision: Precision::Edge,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: 0,
            }];
            (tt.pattern_stops, tt.stop_pattern_off) = (vec![0].into(), vec![0, 0].into());
            tt.trips = vec![trip(0, 1), trip(1, 2)].into();
            tt.set_times(&[0; 4]);
            tt
        }
        struct Added(Vec<ExtraTrip>);
        impl kante_core::LiveView for Added {
            fn trip(&self, _: Date, _: kante_core::TripIdx) -> Option<&kante_core::TripLive> {
                None
            }
            fn max_delay(&self) -> i32 {
                0
            }
            fn extras(&self) -> &[ExtraTrip] {
                &self.0
            }
        }

        #[tokio::test]
        async fn only_trains_that_run_are_asked_for() {
            let today = kante_core::time::from_unix(crate::moment::now_unix()).0;
            let (date, tomorrow) = (kante_core::time::fmt_date(today), kante_core::time::fmt_date(today + 1));
            let app = Arc::new(App::bare(timetable(today)));
            let extra =
                |id: &str, mode| ExtraTrip { id: format!("extra:{id}"), date: today, mode, ..Default::default() };
            app.live.write().view = Some(Arc::new(Added(vec![
                extra("ch:1:sjyid:100001:30616-001", Some(Mode::Rail)),
                extra("ch:1:sjyid:100602:888-001", Some(Mode::Bus)),
            ])));
            // (trains that run get as far as the budget, which another test or a key would spend: told by `runs`)
            for (train, day, want) in [
                (616, today, true),
                (616, today + 1, false),
                (616, today - 1, false),
                (777, today, false),
                (999_999, today, false),
                (30_616, today, true),
                (30_616, today + 1, false),
                (888, today, false),
                (1, today, false),
                (100_001, today, false),
            ] {
                assert_eq!(runs(&app, train, day), want, "{train} on day {}", day - today);
            }
            let sent = cache().lock().sent.len();
            for (train, date) in [("999999", &date), ("0777", &date), ("616", &tomorrow), ("888", &date)] {
                let got = fetch(app.clone(), None, "SBBP", date, train).await;
                assert_eq!(got.err().map(|e| e.0), Some(StatusCode::NOT_FOUND), "{train}");
                let (c, id) = (cache().lock(), format!("SBBP/{date}/{}", train.trim_start_matches('0')));
                assert!(
                    !c.asking.contains_key(&id) && !c.failed.contains_key(&id) && !c.kept.contains_key(&id),
                    "{train}: nothing asked for"
                );
            }
            assert_eq!(cache().lock().sent.len(), sent, "no call counted");
            // an answer already here is given, whatever the timetable says now
            let kept = Kept { at: Instant::now(), status: StatusCode::OK, formation: Some(Arc::default()) };
            cache().lock().kept.insert(format!("SBBP/{date}/4242"), kept);
            assert!(fetch(app, None, "SBBP", &date, "4242").await.is_ok());
        }

        #[test]
        fn full_and_stop_based_parsing() {
            let body = concat!(
                r#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":8507000}},"#,
                r#""formationShort":{"vehicleGoals":[{"fromVehicleAtPosition":1,"toVehicleAtPosition":4,"destinationStopPoint":{"name":"Brig"}}]}}],"#,
                r#""formations":[{"formationVehicles":[{"position":2,"number":11,"vehicleIdentifier":{"typeCodeName":"B","evn":"508520"},"#,
                r#""formationVehicleAtScheduledStops":[{"stopPoint":{"uic":8507000},"sectors":"CD"}],"#,
                r#""vehicleProperties":{"fromStop":{"uic":8507000},"toStop":{"uic":"8501609"},"length":26.8,"number2class":60,"trolleyStatus":"Deklassiert","#,
                r#""pictoProperties":{"bikePicto":true},"accessibilityProperties":{"numberWheelchairSpaces":2}}},{"position":1,"number":0}]}]}"#,
            ).as_bytes();
            let f = parse(body).unwrap();
            assert_eq!((f.stops[0].uic.as_str(), f.stops[0].goals[0].destination.as_str()), ("8507000", "Brig"));
            let v = &f.vehicles[0];
            assert_eq!((v.position, v.number, v.evn.as_str(), v.to_uic.as_str()), (2, Some(11), "508520", "8501609"));
            assert_eq!((v.stops[0].uic.as_str(), v.stops[0].sectors.as_str()), ("8507000", "CD"));
            assert!(
                v.bike
                    && !v.wheelchair
                    && v.wheelchair_spaces == 2
                    && v.seats_second == 60
                    && v.status == "Deklassiert"
                    && (v.length_m - 26.8).abs() < 1e-4
            );
            assert!(f.vehicles[1].number.is_none() && parse(b"not json").is_none());

            let c = short_coaches("@A,F,F@B,[(1:11#NF,W2:12@C,2:13)#VH],F").unwrap();
            let got: Vec<_> =
                c.iter().map(|c| (c.kind.as_str(), c.number, c.sector.as_str(), c.offers.join(";"))).collect();
            assert_eq!(
                got,
                [
                    ("1", Some(11), "B", "NF".into()),
                    ("W2", Some(12), "B", String::new()),
                    ("2", Some(13), "C", "VH".into())
                ]
            );
            let c = short_coaches("@A,X,X,[LK,-2:5#BHP;KW;NF,>12:6@B,2,%WR:7]").unwrap();
            assert_eq!((c.len(), c[0].kind.as_str(), c[0].number), (5, "LK", None));
            assert!(c[1].closed && c[1].offers == ["BHP", "KW", "NF"] && !c[2].closed);
            assert_eq!((c[3].kind.as_str(), c[3].number, c[3].sector.as_str()), ("2", None, "B"));
            assert!(short_coaches("[1:1,2:2]").unwrap().iter().all(|c| c.sector.is_empty()));
            for bad in ["@A,[1:1,2:2", "@A,[1:1,2:2?]", "@A,[1:12345]"] {
                assert!(short_coaches(bad).is_none(), "{bad}");
            }

            let f = parse(STOP_BASED).unwrap();
            assert_eq!((f.stops.len(), f.vehicles.len()), (4, 6));
            let v = |i: usize| &f.vehicles[i];
            assert_eq!(
                (v(0).short_kind.as_str(), v(0).position, v(0).number, v(0).from_uic.as_str(), v(0).to_uic.as_str()),
                ("LK", 1, None, "8507000", "8507483")
            );
            assert_eq!((v(1).short_kind.as_str(), v(1).position, v(1).number), ("1", 2, Some(11)));
            let at: Vec<_> = v(1).stops.iter().map(|s| (s.uic.as_str(), s.sectors.as_str())).collect();
            assert_eq!(at, [("8507000", "A"), ("8507100", "E")]);
            assert!(v(2).wheelchair && v(2).low_floor && !v(2).closed);
            let g: Vec<_> =
                f.stops[1].goals.iter().map(|g| (g.from_position, g.to_position, g.destination.as_str())).collect();
            assert_eq!(g, [(3, 4, "Interlaken Ost"), (1, 2, "Spiez")]);
            assert_eq!(
                (v(4).position, v(4).number, v(4).from_uic.as_str(), v(4).to_uic.as_str()),
                (1, Some(13), "8507483", "8507492")
            );
            assert!(v(5).closed && v(5).stops[0].sectors == "A");
            assert!(parse(br#"{"formations":[{"formationVehicles":[{"position":1}]}]}"#).unwrap().vehicles[0]
                .short_kind
                .is_empty());
            assert!(parse(br#"{"formationsAtScheduledStops":[{"scheduledStop":{"stopPoint":{"uic":1}}}]}"#)
                .unwrap()
                .vehicles
                .is_empty());
        }
    }
}
