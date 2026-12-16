//! Live trip sharing ("Follow my trip", docs/live-share.md): a traveller following a journey in the app shares a link,
//! and the people who open it see the journey, where the traveller is on it and when they arrive, until it ends.
//!
//! - `CreateLiveShare` (kante/proto, `grpc.rs`) with the journey (a `SharedJourney`, checked as `SaveShare` checks
//!   it) and the traveller's progress → a 12-character id and a 32-character secret token. Only the token's holder
//!   (the traveller's phone) can update or end the share; tokens are compared in constant time.
//! - `UpdateLiveShare` (id, token, progress): at most every 10 s, and 3,000 times a share.
//! - `EndLiveShare` (id, token): "Stop sharing".
//! - `GetLiveShare` (id): the journey, the latest progress, whether it has ended, and the arrival the engine works out
//!   itself from the live times of the journey's last ride (`eta`), so the people following stay right when the
//!   traveller's phone sleeps or loses its connection.
//! - `GET /s/{id}` (shares.rs) with a 12-character id: a small page for link previews that goes on to the app at
//!   `{app}#live={id}`.
//!
//! Kept in memory only, never written to disk: an engine that restarts (a deploy) has none, and the app says the
//! share has stopped. A share ends when the traveller stops it, 30 min after the arrival (expected, or reported), and
//! 12 h after it started at the latest; it can still be read for an hour after it ended ("Trip ended"), then it is
//! gone. At most 5,000 at once, 20 started per address an hour and 2,000 in all. Nothing about the traveller is kept
//! beyond what the app sends: the journey, which ride and stop they are at, the times, and (only when they chose to
//! share it) a position rounded to 0.005° (some 500 m).

use crate::model;
use crate::pb;
use crate::shares::{self, Shared};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;

pub const ID_LEN: usize = 12;
const TOKEN_LEN: usize = 32;
/// Shares kept at once (ended ones until they are gone included).
pub const MAX_LIVE: usize = 5_000;
/// A share ends this long after it started at the latest …
pub const MAX_LIFE_S: i64 = 12 * 3_600;
/// … and this long after the arrival.
pub const AFTER_ARRIVAL_S: i64 = 30 * 60;
/// An ended share can still be read this long ("Trip ended"), then it is gone.
pub const KEEP_ENDED_S: i64 = 3_600;
/// Updates of one share at least this far apart …
pub const MIN_UPDATE_S: i64 = 10;
/// … and at most this many (12 h at one every 15 s).
pub const MAX_UPDATES: u32 = 3_000;
const STARTS_PER_CLIENT_HOUR: usize = 20;
const STARTS_ALL_HOUR: usize = 2_000;
/// The engine's own arrival is worked out again when older than this (however many people follow).
const ETA_FRESH_S: i64 = 20;
/// A shared position is kept to this many degrees (0.005°: some 550 m north–south, 380 m east–west in Switzerland).
pub const NEAR_STEP: f64 = 0.005;
const MAX_TEXT: usize = 200;

/// Why a request was refused.
#[derive(Debug, PartialEq)]
pub enum Refusal {
    /// Not a journey, or not a progress (INVALID_ARGUMENT).
    Invalid(String),
    /// Not the share's token (PERMISSION_DENIED).
    Denied,
    /// No such share, or no more (NOT_FOUND).
    NotFound,
    /// It has ended (FAILED_PRECONDITION).
    Ended,
    /// Too soon after the last update, too many updates, starts or shares (RESOURCE_EXHAUSTED).
    TooMany(&'static str),
}

struct Live {
    journey: Shared,
    token: String,
    started: i64,
    updated: i64,
    progress: pb::LiveProgress,
    updates: u32,
    /// When the traveller first said they had arrived.
    arrived: Option<i64>,
    /// When it was ended ("Stop sharing").
    stopped: Option<i64>,
    ends_at: i64,
    /// The engine's own arrival and when it was worked out.
    eta: Option<(i64, Option<pb::LiveEta>)>,
}

impl Live {
    fn ended(&self, now: i64) -> bool {
        self.stopped.is_some() || now >= self.ends_at
    }
    /// When it ended, or will end by itself.
    fn end_time(&self) -> i64 {
        self.stopped.map_or(self.ends_at, |s| s.min(self.ends_at))
    }
    /// When it ends by itself: 30 min after the arrival (the one reported, else the later of the expected one and
    /// now: a share still updated goes on), and 12 h after it started at the latest.
    fn work_out_end(&mut self, now: i64) {
        let after = match self.arrived {
            Some(t) => t,
            None => i64::from(self.progress.arr).max(now),
        };
        self.ends_at = (self.started + MAX_LIFE_S).min(after + AFTER_ARRIVAL_S);
    }
}

/// A live share as its link shows it (`GetLiveShare`).
pub struct View {
    pub journey: Shared,
    pub progress: pb::LiveProgress,
    pub started: i64,
    pub updated: i64,
    pub ended: bool,
    pub ends_at: i64,
    /// The engine's own arrival, when worked out within the last 20 s (else it is to be worked out again: `stale`).
    pub eta: Option<pb::LiveEta>,
    pub stale: bool,
}

#[derive(Default)]
struct Inner {
    shares: FxHashMap<String, Live>,
    /// Start times (Unix seconds) in the last hour, per client address and ("") in all.
    starts: FxHashMap<String, Vec<i64>>,
}

#[derive(Default)]
pub struct LiveShares {
    inner: Mutex<Inner>,
}

/// Whether `a` and `b` are the same, in a time that does not depend on where they differ (a token guessed a character
/// at a time learns nothing from how long the answer took). Their lengths are no secret.
pub fn same_secret(a: &str, b: &str) -> bool {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    if a.len() != b.len() {
        return false;
    }
    let diff = a.iter().zip(b).fold(0u8, |d, (x, y)| d | (x ^ y));
    std::hint::black_box(diff) == 0
}

pub fn valid_id(id: &str) -> bool {
    id.len() == ID_LEN && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn text_ok(s: &str) -> bool {
    s.chars().count() <= MAX_TEXT && !s.chars().any(char::is_control)
}

/// `v` to the nearest multiple of NEAR_STEP.
fn coarse(v: f64) -> f64 {
    (v / NEAR_STEP).round() * NEAR_STEP
}

/// A progress as it may be kept: its fields in range, its text short, its times near now, and the position (if any)
/// made coarse whatever the app sent.
pub fn clean(mut p: pb::LiveProgress, journey: &Shared, now: i64) -> Result<pb::LiveProgress, String> {
    if !matches!(pb::LivePhase::try_from(p.phase), Ok(pb::LivePhase::Walking | pb::LivePhase::OnBoard | pb::LivePhase::Arrived)) {
        return Err("progress.phase is required".into());
    }
    // (a ride of the app may be more than one of the journey's legs: never more rides than legs)
    let legs = journey.rides.split(' ').filter(|r| !r.is_empty()).count() as u32;
    if p.ride > legs {
        return Err("progress.ride is not one of the journey's".into());
    }
    if p.last_stop_index.is_some_and(|i| i > 1_000) || !text_ok(&p.last_stop) || !text_ok(&p.next_stop) {
        return Err("progress names a stop that cannot be".into());
    }
    let near_now = |t: u32| t == 0 || (i64::from(t) - now).abs() <= 2 * 86_400;
    if !near_now(p.arr) || !near_now(p.aimed_arr) || p.tail_s > 6 * 3_600 {
        return Err("progress has times that cannot be".into());
    }
    if let Some(c) = p.near {
        let (lat, lon) = (c.lat(), c.lon());
        if !(lat.abs() <= 90.0 && lon.abs() <= 180.0) {
            return Err("progress.near is not on the earth".into());
        }
        p.near = Some(crate::wire::coord([coarse(lon), coarse(lat)]));
    }
    Ok(p)
}

/// The journey's last leg: its trip, its operating day and the stop it is left at (its seq).
pub fn last_leg(rides: &str) -> Option<(String, String, u16)> {
    let leg = rides.split(' ').rfind(|r| !r.is_empty())?;
    let p: Vec<&str> = leg.split('|').collect();
    (p.len() == 4).then(|| Some((p[0].to_string(), p[1].to_string(), p[3].parse().ok()?)))?
}

/// The arrival at the destination from the calls of the last ride's trip: its expected arrival where it is left,
/// plus the last walk. None when the trip is cancelled or no longer stops there: it does not get them there, and the
/// one following is shown the traveller's own arrival instead.
pub fn eta_from(calls: &[model::StopCall], cancelled: bool, alight: u16, tail_s: u32) -> Option<pb::LiveEta> {
    if cancelled {
        return None;
    }
    let c = calls.iter().find(|c| c.seq == alight).filter(|c| !c.skipped)?;
    let aimed = c.arr.or(c.dep)?;
    let delay = if c.arr.is_some() { c.arr_delay_s } else { c.dep_delay_s };
    let arr = aimed + i64::from(delay.unwrap_or(0));
    let t = |v: i64| u32::try_from(v + i64::from(tail_s)).ok();
    Some(pb::LiveEta { arr: t(arr)?, aimed_arr: t(aimed)?, live: c.live })
}

impl LiveShares {
    /// Removes the shares that ended more than an hour ago.
    fn sweep(inner: &mut Inner, now: i64) {
        inner.shares.retain(|_, l| now < l.end_time() + KEEP_ENDED_S);
    }

    /// Counts a start by `client`; false when it or everyone has started too many in the last hour.
    fn allow(inner: &mut Inner, client: &str, now: i64) -> bool {
        inner.starts.retain(|_, times| {
            times.retain(|&t| now - t < 3_600);
            !times.is_empty()
        });
        let all = inner.starts.get("").map_or(0, Vec::len);
        let mine = inner.starts.get(client).map_or(0, Vec::len);
        if all >= STARTS_ALL_HOUR || mine >= STARTS_PER_CLIENT_HOUR {
            return false;
        }
        inner.starts.entry(String::new()).or_default().push(now);
        inner.starts.entry(client.to_string()).or_default().push(now);
        true
    }

    /// Starts sharing `journey` with `progress`, for `client` (its address) → its id, token and end.
    pub fn create(&self, mut journey: Shared, progress: pb::LiveProgress, client: &str, now: i64) -> Result<(String, String, i64), Refusal> {
        // (as SaveShare keeps a journey: shares::keep())
        for e in [&mut journey.from, &mut journey.to] {
            e.lng_lat = e.lng_lat.map(|v| (v * 1e7).round() / 1e7);
        }
        if !shares::valid(&journey, now) {
            return Err(Refusal::Invalid("not a journey".into()));
        }
        let progress = clean(progress, &journey, now).map_err(Refusal::Invalid)?;
        let mut inner = self.inner.lock();
        Self::sweep(&mut inner, now);
        if inner.shares.len() >= MAX_LIVE {
            return Err(Refusal::TooMany("no room for more live shares"));
        }
        if !Self::allow(&mut inner, client, now) {
            return Err(Refusal::TooMany("too many live shares started; try again later"));
        }
        let token = shares::random_text(TOKEN_LEN).map_err(|_| Refusal::TooMany("no random numbers"))?;
        let id = loop {
            let id = shares::random_text(ID_LEN).map_err(|_| Refusal::TooMany("no random numbers"))?;
            if !inner.shares.contains_key(&id) {
                break id;
            }
        };
        let arrived = (progress.phase == pb::LivePhase::Arrived as i32).then_some(now);
        let mut live = Live { journey, token: token.clone(), started: now, updated: now, progress, updates: 0, arrived, stopped: None, ends_at: 0, eta: None };
        live.work_out_end(now);
        let ends_at = live.ends_at;
        inner.shares.insert(id.clone(), live);
        Ok((id, token, ends_at))
    }

    /// The share `id` for the holder of `token`: NotFound, Denied.
    fn owned<'a>(inner: &'a mut Inner, id: &str, token: &str, now: i64) -> Result<&'a mut Live, Refusal> {
        let live = inner.shares.get_mut(id).filter(|l| now < l.end_time() + KEEP_ENDED_S).ok_or(Refusal::NotFound)?;
        if !same_secret(&live.token, token) {
            return Err(Refusal::Denied);
        }
        Ok(live)
    }

    /// The traveller's progress now → when the share ends by itself.
    pub fn update(&self, id: &str, token: &str, progress: pb::LiveProgress, now: i64) -> Result<i64, Refusal> {
        let mut inner = self.inner.lock();
        let live = Self::owned(&mut inner, id, token, now)?;
        if live.ended(now) {
            return Err(Refusal::Ended);
        }
        if now - live.updated < MIN_UPDATE_S {
            return Err(Refusal::TooMany("too soon after the last update"));
        }
        if live.updates >= MAX_UPDATES {
            return Err(Refusal::TooMany("too many updates"));
        }
        let progress = clean(progress, &live.journey, now).map_err(Refusal::Invalid)?;
        if progress.phase == pb::LivePhase::Arrived as i32 && live.arrived.is_none() {
            live.arrived = Some(now);
        }
        live.progress = progress;
        live.updated = now;
        live.updates += 1;
        live.work_out_end(now);
        Ok(live.ends_at)
    }

    /// Stops sharing (ended already: all the same).
    pub fn end(&self, id: &str, token: &str, now: i64) -> Result<(), Refusal> {
        let mut inner = self.inner.lock();
        let live = Self::owned(&mut inner, id, token, now)?;
        if !live.ended(now) {
            live.stopped = Some(now);
        }
        Ok(())
    }

    /// The share as its link shows it; None when there is none (or no more).
    pub fn view(&self, id: &str, now: i64) -> Option<View> {
        if !valid_id(id) {
            return None;
        }
        let inner = self.inner.lock();
        let l = inner.shares.get(id).filter(|l| now < l.end_time() + KEEP_ENDED_S)?;
        let stale = l.eta.as_ref().is_none_or(|(at, _)| now - at >= ETA_FRESH_S);
        Some(View {
            journey: l.journey.clone(),
            progress: l.progress.clone(),
            started: l.started,
            updated: l.updated,
            ended: l.ended(now),
            ends_at: l.end_time(),
            eta: l.eta.as_ref().and_then(|(_, e)| *e),
            stale,
        })
    }

    /// Keeps the engine's own arrival for `id`, worked out at `now`.
    pub fn set_eta(&self, id: &str, eta: Option<pb::LiveEta>, now: i64) {
        if let Some(l) = self.inner.lock().shares.get_mut(id) {
            l.eta = Some((now, eta));
        }
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.inner.lock().shares.len()
    }
}

/// The page behind a live share's link: its title names the journey's two ends (in link previews too), and it goes
/// on to the app at once. Gone: says so, and leads to the app only.
pub fn page_html(app: &str, id: &str, s: Option<&Shared>) -> String {
    let (title, desc) = match s {
        Some(s) => (
            format!("Live trip: {} → {}", s.from.title, s.to.title),
            "Where the traveller is on this journey and when they arrive, live, until the trip ends.".to_string(),
        ),
        None => ("Live trip not found".to_string(), "This trip is not shared live any more.".to_string()),
    };
    let to = if s.is_some() { format!("{app}#live={id}") } else { app.to_string() };
    let (title, desc, to) = (shares::escape(&title), shares::escape(&desc), shares::escape(&to));
    // JSON keeps the address a valid script string ('<' is escaped too, so it cannot end the script)
    let to_js = serde_json::to_string(&format!("{app}#live={id}")).unwrap_or_default().replace('<', "\\u003c");
    let go = if s.is_some() { format!("<meta http-equiv=\"refresh\" content=\"0; url={to}\"><script>location.replace({to_js})</script>") } else { String::new() };
    format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
<title>{title}</title><meta property=\"og:type\" content=\"website\"><meta property=\"og:title\" content=\"{title}\">\
<meta property=\"og:description\" content=\"{desc}\"><meta name=\"description\" content=\"{desc}\">{go}</head>\
<body style=\"font:16px system-ui,sans-serif;margin:2rem\"><p><strong>{title}</strong><br>{desc}</p><p><a href=\"{to}\">Open in the journey planner</a></p></body></html>"
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::moment::now_unix;

    fn trip(now: i64) -> Shared {
        serde_json::from_value(serde_json::json!({
            "from": { "title": "Bern, Bahnhof", "lngLat": [7.439134, 46.948831] },
            "to": { "title": "Zürich HB", "lngLat": [8.54021, 47.37806], "kanteId": "st:8503000" },
            "mode": "dep", "at": now, "rides": "a|2026-12-16|3|5 b|2026-12-16|1|9", "description": "",
        }))
        .unwrap()
    }

    fn on_board(arr: i64) -> pb::LiveProgress {
        pb::LiveProgress {
            phase: pb::LivePhase::OnBoard as i32,
            ride: 0,
            last_stop_index: Some(2),
            last_stop: "Olten".into(),
            next_stop: "Aarau".into(),
            arr: arr as u32,
            aimed_arr: arr as u32 - 180,
            tail_s: 240,
            near: None,
        }
    }

    #[test]
    fn tokens_are_compared_whole() {
        assert!(same_secret("abc", "abc"));
        assert!(!same_secret("abc", "abd"));
        assert!(!same_secret("abc", "ab"));
        assert!(!same_secret("", "a"));
        assert!(same_secret("", ""));
    }

    #[test]
    fn only_the_token_updates_and_ends_a_share() {
        let now = now_unix();
        let live = LiveShares::default();
        let (id, token, _) = live.create(trip(now), on_board(now + 3_600), "1.2.3.4", now).unwrap();
        assert!(valid_id(&id) && token.len() == TOKEN_LEN && token.bytes().all(|b| b.is_ascii_alphanumeric()), "{id} {token}");
        let wrong = format!("{}x", &token[..TOKEN_LEN - 1]);
        assert_eq!(live.update(&id, &wrong, on_board(now + 3_600), now + 20), Err(Refusal::Denied));
        assert_eq!(live.update(&id, "", on_board(now + 3_600), now + 20), Err(Refusal::Denied));
        assert_eq!(live.end(&id, &wrong, now + 20), Err(Refusal::Denied));
        assert_eq!(live.update("000000000000", &token, on_board(now + 3_600), now + 20), Err(Refusal::NotFound));
        assert!(live.update(&id, &token, on_board(now + 3_600), now + 20).is_ok());
        assert!(!live.view(&id, now + 20).unwrap().ended);
        live.end(&id, &token, now + 30).unwrap();
        live.end(&id, &token, now + 40).unwrap(); // (again: all the same)
        let v = live.view(&id, now + 40).unwrap();
        assert!(v.ended && v.ends_at == now + 30);
        assert_eq!(live.update(&id, &token, on_board(now + 3_600), now + 60), Err(Refusal::Ended));
        assert!(live.view(&id, now + 30 + KEEP_ENDED_S - 1).is_some(), "read as ended for an hour");
        assert!(live.view(&id, now + 30 + KEEP_ENDED_S).is_none(), "then gone");
        assert!(live.view("../../x", now).is_none());
    }

    #[test]
    fn updates_are_limited() {
        let now = now_unix();
        let live = LiveShares::default();
        let (id, token, _) = live.create(trip(now), on_board(now + 3_600), "1.2.3.4", now).unwrap();
        assert_eq!(live.update(&id, &token, on_board(now + 3_600), now + MIN_UPDATE_S - 1), Err(Refusal::TooMany("too soon after the last update")));
        let mut t = now;
        for _ in 0..MAX_UPDATES {
            t += MIN_UPDATE_S;
            live.update(&id, &token, on_board(t + 600), t).unwrap();
        }
        t += MIN_UPDATE_S;
        assert_eq!(live.update(&id, &token, on_board(t + 600), t), Err(Refusal::TooMany("too many updates")));
    }

    #[test]
    fn starts_are_limited_per_client_and_in_all() {
        let now = now_unix();
        let live = LiveShares::default();
        for _ in 0..STARTS_PER_CLIENT_HOUR {
            live.create(trip(now), on_board(now + 600), "1.2.3.4", now).unwrap();
        }
        assert!(matches!(live.create(trip(now), on_board(now + 600), "1.2.3.4", now + 1), Err(Refusal::TooMany(_))));
        assert!(live.create(trip(now), on_board(now + 600), "5.6.7.8", now + 1).is_ok());
        assert!(live.create(trip(now + 3_600), on_board(now + 4_200), "1.2.3.4", now + 3_600).is_ok(), "an hour later it may again");
    }

    #[test]
    fn a_share_ends_after_the_arrival_and_after_12_hours_at_most() {
        let now = now_unix();
        let live = LiveShares::default();
        // 30 min after the expected arrival
        let (a, token, ends) = live.create(trip(now), on_board(now + 3_600), "x", now).unwrap();
        assert_eq!(ends, now + 3_600 + AFTER_ARRIVAL_S);
        assert!(!live.view(&a, ends - 1).unwrap().ended);
        assert!(live.view(&a, ends).unwrap().ended);
        assert!(live.view(&a, ends + KEEP_ENDED_S).is_none());
        // later than expected and still sending: it goes on
        let t = now + 3_600 + 600;
        assert_eq!(live.update(&a, &token, on_board(now + 3_600), t), Ok(t + AFTER_ARRIVAL_S));
        // 30 min after the traveller said they had arrived
        let arrived = pb::LiveProgress { phase: pb::LivePhase::Arrived as i32, ..on_board(now + 3_600) };
        assert_eq!(live.update(&a, &token, arrived.clone(), t + 60), Ok(t + 60 + AFTER_ARRIVAL_S));
        assert_eq!(live.update(&a, &token, arrived, t + 600), Ok(t + 60 + AFTER_ARRIVAL_S), "the first arrival counts");
        // a journey that never arrives: 12 h
        let (b, token, _) = live.create(trip(now), on_board(now + 20 * 3_600), "x", now).unwrap();
        assert_eq!(live.view(&b, now).unwrap().ends_at, now + MAX_LIFE_S);
        assert_eq!(live.update(&b, &token, on_board(now + 20 * 3_600), now + MAX_LIFE_S), Err(Refusal::Ended));
        assert_eq!(live.len(), 2);
        // swept when another starts
        live.create(trip(now), on_board(now + 600), "y", now + MAX_LIFE_S + KEEP_ENDED_S).unwrap();
        assert_eq!(live.len(), 1);
    }

    #[test]
    fn only_progress_that_can_be_is_kept_and_a_position_only_coarse() {
        let now = now_unix();
        let j = trip(now);
        assert!(clean(on_board(now + 600), &j, now).is_ok());
        let bad = [
            pb::LiveProgress { phase: 0, ..on_board(now) },
            pb::LiveProgress { phase: 9, ..on_board(now) },
            pb::LiveProgress { ride: 3, ..on_board(now) },
            pb::LiveProgress { last_stop: "x".repeat(MAX_TEXT + 1), ..on_board(now) },
            pb::LiveProgress { next_stop: "a\u{7}".into(), ..on_board(now) },
            pb::LiveProgress { last_stop_index: Some(5_000), ..on_board(now) },
            pb::LiveProgress { arr: (now + 3 * 86_400) as u32, ..on_board(now) },
            pb::LiveProgress { tail_s: 7 * 3_600, ..on_board(now) },
            pb::LiveProgress { near: Some(pb::Coord { lat_e7: 950_000_000, lon_e7: 0 }), ..on_board(now) },
        ];
        for b in bad {
            assert!(clean(b.clone(), &j, now).is_err(), "{b:?}");
        }
        let near = pb::LiveProgress { near: Some(pb::Coord { lat_e7: 469_488_311, lon_e7: 74_391_340 }), ..on_board(now) };
        let c = clean(near, &j, now).unwrap().near.unwrap();
        assert_eq!((c.lat_e7, c.lon_e7), (469_500_000, 74_400_000));
        // a journey that is none is not shared live either
        let live = LiveShares::default();
        let mut walk = trip(now);
        walk.mode = "x".into();
        assert!(matches!(live.create(walk, on_board(now), "x", now), Err(Refusal::Invalid(_))));
    }

    #[test]
    fn the_engine_works_out_the_arrival_from_the_last_ride() {
        assert_eq!(last_leg("a|2026-12-16|3|5 b|2026-12-16|1|9"), Some(("b".into(), "2026-12-16".into(), 9)));
        assert_eq!(last_leg(""), None);
        assert_eq!(last_leg("a|b|1|x"), None);
        let quay = model::Quay {
            id: "q".into(),
            sloid: String::new(),
            station_id: String::new(),
            station_name: "Zürich HB".into(),
            label: String::new(),
            sectors: None,
            noun: "platform",
            lat: 47.0,
            lon: 8.0,
            precision: "edge",
            level: None,
            side: None,
            access: None,
            modes: Vec::new(),
        };
        let call = |seq, arr: Option<i64>, delay: Option<i32>, live| model::StopCall {
            seq,
            quay: quay.clone(),
            arr,
            dep: None,
            arr_delay_s: delay,
            dep_delay_s: None,
            planned_label: None,
            skipped: false,
            on_request: false,
            live,
            occupancy: None,
        };
        let calls = [call(1, None, None, false), call(9, Some(1_000), Some(180), true)];
        assert_eq!(eta_from(&calls, false, 9, 240), Some(pb::LiveEta { arr: 1_420, aimed_arr: 1_240, live: true }));
        assert_eq!(eta_from(&calls, false, 4, 240), None);
        let timetable = [call(9, Some(1_000), None, false)];
        assert_eq!(eta_from(&timetable, false, 9, 0), Some(pb::LiveEta { arr: 1_000, aimed_arr: 1_000, live: false }));
        // the trip cancelled, or no longer stopping where it is left: no arrival of the engine's own
        assert_eq!(eta_from(&calls, true, 9, 240), None);
        let skipped = [model::StopCall { skipped: true, ..call(9, Some(1_000), Some(180), true) }];
        assert_eq!(eta_from(&skipped, false, 9, 240), None);
    }

    #[test]
    fn the_page_names_the_trip_and_leads_only_to_the_app() {
        let html = page_html(shares::DEFAULT_APP, "Ab3dE6fG9hJk", Some(&trip(now_unix())));
        assert!(html.contains("<title>Live trip: Bern, Bahnhof → Zürich HB</title>"), "{html}");
        assert!(html.contains("url=https://justmycode37.github.io/Santiago-de-Claude/#live=Ab3dE6fG9hJk\""));
        let gone = page_html(shares::DEFAULT_APP, "Ab3dE6fG9hJk", None);
        assert!(gone.contains("not found") && !gone.contains("refresh") && !gone.contains("#live="));
    }
}
