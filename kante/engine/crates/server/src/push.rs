//! Push notifications for the web app (docs/notifications.md): a page cannot follow a trip with the screen off, so the
//! engine does it for the browser and tells it by Web Push (webpush.rs).
//!
//! - `WatchTrip` (kante/proto, `grpc.rs`): a browser's push subscription, the trip's rides (trip, day, where each is
//!   boarded and left, and the words the app shows for them), and what it wants to hear: the reminder to leave (the
//!   bell), "your stop next", and the changes (a ride cancelled, another platform, a delay of `delay_min` or more).
//!   One trip per subscription: watching another replaces it; the same rides asked again (a reload) keep their tag and
//!   what was said of them (`Watch::carry`).
//! - `UnwatchTrip`: the subscription's watch taken back (following ended, the bell off).
//! - Every 15 s (`TICK_S`) each watch is held against the live data the engine already has (the same calls GetTrip
//!   answers with), and what has come due or changed since it was last said is sent: one notification, of the
//!   watch's tag, so each replaces the one before. A change that is taken back (a cancellation lifted) is not news,
//!   and a delay is said again only once it has grown by 2 minutes.
//!
//! Bounded: at most `MAX_WATCHES` watches; each ends an hour after its last ride arrives (as live data has it), two
//! days after it was made at the latest; writes per client address and in all per hour. A push service that says a
//! subscription is gone (404, 410) ends its watch. Kept in `<data>/state/push-watches.json` (`deploy/` links
//! `<data>/state` outside the releases), so a restart or a deploy loses none. What is kept is only what the
//! notifications need: the subscription (an address at the browser's push service and its keys), the rides with their
//! words, and what has been said.
//!
//! Without a VAPID key (`kante vapid`, webpush.rs) the feature is off: GetMeta lists no "push", and WatchTrip is
//! refused.

use crate::state::App;
use crate::webpush::{self, Sent, Subscription, Vapid};
use kante_core::time;
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Watches kept at most.
pub const MAX_WATCHES: usize = 10_000;
/// How often the watches are checked against the live data.
const TICK_S: u64 = 15;
/// A watch ends this long after its last ride arrives …
const AFTER_S: i64 = 3_600;
/// … and this long after it was made at the latest.
const LONGEST_S: i64 = 2 * 86_400;
/// The reminder to leave comes this much before it is time.
const LEAVE_EARLY_S: i64 = 60;
/// "Your stop next" this long before the arrival, on a ride without a stop between.
const ALIGHT_LEAD_S: i64 = 120;
/// A ride is still ahead until this long after its departure: a train late, then cancelled, is still the one waited for.
const AHEAD_S: i64 = 120;
/// A delay is said again once it has grown by this many minutes.
const DELAY_STEP: i32 = 2;
const DEFAULT_DELAY_MIN: u32 = 5;
const PER_CLIENT_HOUR: usize = 120;
/// Messages posted at once: a push service that does not answer (5 s to connect, 10 s in all: webpush.rs) holds one
/// sender, not the round.
const SENDERS: usize = 24;
const ALL_HOUR: usize = 20_000;

/// What a platform is called, as the app names it (Platform for trains and cable cars, Pier for boats, Bay for the rest).
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Default)]
#[serde(rename_all = "lowercase")]
pub enum Noun {
    Platform,
    Pier,
    #[default]
    Bay,
}

/// One ride of a watched trip, and what has been said about it.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Ride {
    pub trip_id: String,
    /// "2026-11-21"
    pub date: String,
    pub from_seq: u16,
    pub to_seq: u16,
    pub line: String,
    pub from_name: String,
    pub to_name: String,
    pub noun: Noun,
    /// Its departure and arrival as the app showed them (Unix s): what it goes by without live data.
    pub dep: i64,
    pub arr: i64,
    /// The platform last shown or said ('' not known): another one is news.
    pub plat: String,
    /// The departure's delay last shown or said, minutes.
    pub delay: i32,
    /// On board already as it starts (the vehicle goes on as this trip from the ride before).
    #[serde(default)]
    pub seated: bool,
    #[serde(default)]
    pub cancel_said: bool,
    #[serde(default)]
    pub alight_said: bool,
}

/// A trip watched for one browser.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Watch {
    pub id: String,
    pub sub: Subscription,
    pub rides: Vec<Ride>,
    /// The bell: the walk before the first ride, seconds; None: no reminder to leave.
    pub leave_before_s: Option<u32>,
    #[serde(default)]
    pub leave_said: bool,
    pub alight: bool,
    pub changes: bool,
    pub delay_min: u32,
    pub lang: Lang,
    pub dest: String,
    pub link: String,
    pub created: i64,
    pub expires: i64,
}

impl Ride {
    /// The same ride: the trip on its day, boarded and left at the same stops.
    fn same(&self, o: &Ride) -> bool {
        (&self.trip_id, &self.date, self.from_seq, self.to_seq) == (&o.trip_id, &o.date, o.from_seq, o.to_seq)
    }
}

impl Watch {
    /// What has been said of the trip `old` watched before, kept in this one that replaces it (the page asks again
    /// as it is reloaded, or as a notification's tap opens it): for the same first ride its id (the notifications'
    /// tag) and whether it was time to leave; for each ride the same as before, whether its cancellation and "your
    /// stop next" were said. Nothing is said twice under a new tag.
    fn carry(&mut self, old: &Watch) {
        let same_start = matches!((self.rides.first(), old.rides.first()), (Some(a), Some(b)) if a.same(b));
        if same_start {
            self.id.clone_from(&old.id);
            self.leave_said |= old.leave_said;
        }
        for r in &mut self.rides {
            if let Some(o) = old.rides.iter().find(|o| o.same(r)) {
                r.cancel_said |= o.cancel_said;
                r.alight_said |= o.alight_said;
            }
        }
    }
}

/// A ride as the live data has it now.
#[derive(Clone, Debug, PartialEq)]
pub struct RideNow {
    /// Leaves where it is boarded, as expected; and as timetabled.
    pub dep: i64,
    pub aimed_dep: i64,
    /// Arrives where it is left, as expected.
    pub arr: i64,
    /// Leaves the stop before the one it is left at, as expected; None when that is where it is boarded.
    pub before: Option<i64>,
    /// The departure's delay, whole minutes.
    pub delay_min: i32,
    /// The platform where it is boarded ('' not known).
    pub plat: String,
    pub cancelled: bool,
}

impl RideNow {
    /// As the app showed it, without live data.
    fn shown(r: &Ride) -> RideNow {
        RideNow { dep: r.dep, aimed_dep: r.dep - i64::from(r.delay) * 60, arr: r.arr, before: None, delay_min: r.delay, plat: String::new(), cancelled: false }
    }
}

/// The ride now, from the engine's timetable and live data (the calls GetTrip answers with); as shown for a trip it
/// does not know (an extra journey, another timetable).
fn ride_now(app: &App, r: &Ride) -> RideNow {
    let shown = RideNow::shown(r);
    let (Some(trip), Some(date)) = (app.router.find_trip(&r.trip_id), time::parse_date(&r.date)) else { return shown };
    let tt = &app.tt;
    let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
    let (from, to) = (r.from_seq as usize, r.to_seq as usize);
    if !tt.trip_active(trip, date) || from >= to || to >= n {
        return shown;
    }
    let live = app.live_view();
    let tl = live.as_deref().and_then(|l| l.trip(date, trip));
    let (a, b) = (app.stop_call(trip, date, from, tl), app.stop_call(trip, date, to, tl));
    let (Some(aimed_dep), Some(arr)) = (a.dep, b.arr) else { return shown };
    let delay_s = a.dep_delay_s.unwrap_or(0);
    let before = (from + 1..to).rev().map(|p| app.stop_call(trip, date, p, tl)).find(|c| !c.skipped).and_then(|c| c.dep.map(|d| d + i64::from(c.dep_delay_s.unwrap_or(0))));
    RideNow {
        dep: aimed_dep + i64::from(delay_s),
        aimed_dep,
        arr: arr + i64::from(b.arr_delay_s.unwrap_or(0)),
        before,
        delay_min: delay_s.div_euclid(60),
        plat: a.quay.label,
        cancelled: tl.is_some_and(|l| l.cancelled) || a.skipped || b.skipped,
    }
}

/// The language of a watch's notifications.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Default)]
#[serde(rename_all = "lowercase")]
pub enum Lang {
    #[default]
    En,
    De,
    Fr,
    It,
}

impl Lang {
    pub fn of(code: &str) -> Lang {
        match code.split(['-', '_']).next().unwrap_or("").to_ascii_lowercase().as_str() {
            "de" => Lang::De,
            "fr" => Lang::Fr,
            "it" => Lang::It,
            _ => Lang::En,
        }
    }
}

/// The notifications' words, with {line}, {time}, {stop}, {what}, {noun}, {new}, {old}, {n} put in.
struct Words {
    /// A ride named: its line, departure and stop.
    what: &'static str,
    leave_title: &'static str,
    leave_body: &'static str,
    soon_title: &'static str,
    soon_body: &'static str,
    next_title: &'static str,
    next_body: &'static str,
    cancel_title: &'static str,
    cancel_body: &'static str,
    /// Platform, Pier, Bay.
    plat_title: [&'static str; 3],
    nouns: [&'static str; 3],
    plat_body: &'static str,
    late_title: &'static str,
    late_body: &'static str,
}

// In the words SBB, ZVV and CFF/FFS use (as src/i18n/: "Gleis", "Kante", "Steg"; "Voie", "Quai", "Embarcadère";
// "Binario", "Corsia", "Imbarcadero"), Swiss spelling (no ß).
const EN: Words = Words {
    what: "{line} at {time} from {stop}",
    leave_title: "Time to leave",
    leave_body: "Leave now for the {what}",
    soon_title: "Your ride leaves soon",
    soon_body: "The {what}",
    next_title: "Next: {stop}",
    next_body: "Get off the {line} at {stop} ({time})",
    cancel_title: "Ride cancelled",
    cancel_body: "The {what} is cancelled. Open the app for another way.",
    plat_title: ["Platform changed", "Pier changed", "Bay changed"],
    nouns: ["Platform", "Pier", "Bay"],
    plat_body: "The {what} leaves from {noun} {new}, not {old}.",
    late_title: "{n} min late",
    late_body: "The {what} now leaves at {new}.",
};
const DE: Words = Words {
    what: "{line} um {time} ab {stop}",
    leave_title: "Zeit zum Losgehen",
    leave_body: "Jetzt losgehen: {what}",
    soon_title: "Ihre Verbindung fährt bald",
    soon_body: "{what}",
    next_title: "Nächster Halt: {stop}",
    next_body: "In {stop} aussteigen ({line}, an {time})",
    cancel_title: "Fahrt fällt aus",
    cancel_body: "{what} fällt aus. Öffnen Sie die App für eine andere Verbindung.",
    plat_title: ["Gleisänderung", "Stegänderung", "Kantenänderung"],
    nouns: ["Gleis", "Steg", "Kante"],
    plat_body: "{what}: {noun} {new} statt {old}.",
    late_title: "{n} Min. Verspätung",
    late_body: "{what}: neue Abfahrt {new}.",
};
const FR: Words = Words {
    what: "{line} de {time} au départ de {stop}",
    leave_title: "Il est temps de partir",
    leave_body: "Partez maintenant : {what}",
    soon_title: "Votre départ approche",
    soon_body: "{what}",
    next_title: "Prochain arrêt : {stop}",
    next_body: "Descendez à {stop} ({line}, arrivée {time})",
    cancel_title: "Course supprimée",
    cancel_body: "{what} : course supprimée. Ouvrez l’app pour un autre itinéraire.",
    plat_title: ["Changement de voie", "Changement d’embarcadère", "Changement de quai"],
    nouns: ["Voie", "Embarcadère", "Quai"],
    plat_body: "{what} : {noun} {new} au lieu de {old}.",
    late_title: "Retard de {n} min",
    late_body: "{what} : nouveau départ à {new}.",
};
const IT: Words = Words {
    what: "{line} delle {time} da {stop}",
    leave_title: "È ora di partire",
    leave_body: "Partire ora: {what}",
    soon_title: "Partenza a breve",
    soon_body: "{what}",
    next_title: "Prossima fermata: {stop}",
    next_body: "Scendere a {stop} ({line}, arrivo {time})",
    cancel_title: "Corsa soppressa",
    cancel_body: "{what}: corsa soppressa. Apra l’app per un altro collegamento.",
    plat_title: ["Cambio di binario", "Cambio d’imbarcadero", "Cambio di corsia"],
    nouns: ["Binario", "Imbarcadero", "Corsia"],
    plat_body: "{what}: {noun} {new} invece di {old}.",
    late_title: "Ritardo di {n} min",
    late_body: "{what}: nuova partenza alle {new}.",
};

fn words(l: Lang) -> &'static Words {
    match l {
        Lang::En => &EN,
        Lang::De => &DE,
        Lang::Fr => &FR,
        Lang::It => &IT,
    }
}

/// "08:12", Swiss time.
fn hm(unix: i64) -> String {
    time::fmt_iso(unix).get(11..16).unwrap_or("").to_string()
}

fn fill(t: &str, vars: &[(&str, &str)]) -> String {
    let mut s = t.to_string();
    for (k, v) in vars {
        s = s.replace(&format!("{{{k}}}"), v);
    }
    s
}

/// What a notification says, how much it matters (the first of a tick's titles is the most urgent's), and how long the
/// push service may hold it for a browser that is offline.
#[derive(Debug, PartialEq)]
pub struct Note {
    pub rank: u8,
    pub title: String,
    pub body: String,
    pub ttl: u32,
}

fn ttl_until(t: i64, now: i64) -> u32 {
    (t - now).clamp(60, 3_600) as u32
}

/// What has come due or changed for `w` at `now`, the rides being `nows`; what is said is marked in `w`. The rule of
/// each notification:
/// - leave (the bell): a minute before the walk to the first ride starts, as it leaves now; not once it has left;
/// - your stop next: as the ride leaves the stop before the one it is left at (two minutes before it arrives when
///   there is none between); not once it has arrived, nor for a ride cancelled;
/// - cancelled, another platform, a delay of `delay_min` or more grown by 2 minutes since last said: for the rides
///   still ahead (until 2 minutes after they leave).
pub fn check(w: &mut Watch, nows: &[RideNow], now: i64) -> Vec<Note> {
    let wd = words(w.lang);
    let mut notes = Vec::new();
    let what = |r: &Ride, n: &RideNow| fill(wd.what, &[("line", &r.line), ("time", &hm(n.aimed_dep)), ("stop", &r.from_name)]);
    if let (Some(lead), false, Some(n0), Some(r0)) = (w.leave_before_s, w.leave_said, nows.first(), w.rides.first()) {
        if !n0.cancelled && now >= n0.dep - i64::from(lead) - LEAVE_EARLY_S {
            w.leave_said = true;
            if now < n0.dep {
                let what = fill(wd.what, &[("line", &r0.line), ("time", &hm(n0.dep)), ("stop", &r0.from_name)]);
                let (title, body) = if lead > 0 { (wd.leave_title, wd.leave_body) } else { (wd.soon_title, wd.soon_body) };
                notes.push(Note { rank: 0, title: title.to_string(), body: fill(body, &[("what", &what)]), ttl: ttl_until(n0.dep, now) });
            }
        }
    }
    // the bell alone (not following with the changes on): the first ride cancelled is said too, instead of the
    // reminder to leave for it
    if let (false, Some(_), false, Some(r0), Some(n0)) = (w.changes, w.leave_before_s, w.leave_said, w.rides.first_mut(), nows.first()) {
        if !n0.cancelled {
            r0.cancel_said = false;
        } else if now < n0.dep + AHEAD_S && !r0.cancel_said {
            r0.cancel_said = true;
            notes.push(Note { rank: 4, title: wd.cancel_title.into(), body: fill(wd.cancel_body, &[("what", &what(r0, n0))]), ttl: ttl_until(n0.dep + AHEAD_S, now) });
        }
    }
    // (stayed on board into the next ride: not your stop)
    let through: Vec<bool> = (0..w.rides.len()).map(|i| w.rides.get(i + 1).is_some_and(|r| r.seated)).collect();
    for ((r, n), through) in w.rides.iter_mut().zip(nows).zip(through) {
        let ahead = now < n.dep + AHEAD_S;
        let departs = ahead && !r.seated; // (its departure is news: not one stayed on board into)
        if w.changes {
            if n.cancelled {
                if ahead && !r.cancel_said {
                    r.cancel_said = true;
                    notes.push(Note { rank: 4, title: wd.cancel_title.into(), body: fill(wd.cancel_body, &[("what", &what(r, n))]), ttl: ttl_until(n.dep + AHEAD_S, now) });
                }
            } else {
                r.cancel_said = false; // (taken back: nothing is said, but a new cancellation is news again)
                if departs && !n.plat.is_empty() {
                    if !r.plat.is_empty() && n.plat != r.plat {
                        let i = r.noun as usize;
                        let body = fill(wd.plat_body, &[("what", &what(r, n)), ("noun", wd.nouns[i]), ("new", &n.plat), ("old", &r.plat)]);
                        notes.push(Note { rank: 3, title: wd.plat_title[i].into(), body, ttl: ttl_until(n.dep, now) });
                    }
                    r.plat = n.plat.clone();
                }
                if departs && n.delay_min >= w.delay_min as i32 && n.delay_min >= r.delay + DELAY_STEP {
                    r.delay = n.delay_min;
                    let title = fill(wd.late_title, &[("n", &n.delay_min.to_string())]);
                    notes.push(Note { rank: 2, title, body: fill(wd.late_body, &[("what", &what(r, n)), ("new", &hm(n.dep))]), ttl: ttl_until(n.dep, now) });
                } else if n.delay_min + DELAY_STEP <= r.delay {
                    r.delay = n.delay_min; // (earlier again: a delay that grows from here is news)
                }
            }
        }
        if w.alight && !through && !r.alight_said && !n.cancelled {
            let at = n.before.unwrap_or(n.arr - ALIGHT_LEAD_S).max(n.dep);
            if now >= at {
                r.alight_said = true;
                if now < n.arr + 60 {
                    let title = fill(wd.next_title, &[("stop", &r.to_name)]);
                    let body = fill(wd.next_body, &[("line", &r.line), ("stop", &r.to_name), ("time", &hm(n.arr))]);
                    notes.push(Note { rank: 1, title, body, ttl: ttl_until(n.arr, now) });
                }
            }
        }
    }
    // the watch goes an hour after the last ride arrives as it is expected now (not later than LONGEST_S)
    if let Some(last) = nows.last() {
        w.expires = w.expires.max(last.arr + AFTER_S).min(w.created + LONGEST_S);
    }
    notes
}

/// A tick's notes as one notification: the most urgent's title, all their sentences.
pub fn merge(mut notes: Vec<Note>) -> Option<Note> {
    notes.sort_by_key(|n| std::cmp::Reverse(n.rank));
    let mut it = notes.into_iter();
    let mut first = it.next()?;
    for n in it {
        first.body = format!("{} {}", first.body, n.body);
        first.ttl = first.ttl.min(n.ttl);
    }
    Some(first)
}

/// The message a browser gets (its service worker shows it: src/sw/sw.ts, src/push-note.ts), within what a push
/// service takes (webpush::MAX_PLAINTEXT): a longer text is cut, with "…" (eight rides' changes at once, with long
/// names), and the link left out if even that is not enough.
pub fn payload(w: &Watch, n: &Note) -> Vec<u8> {
    let tag = format!("trip-{}", w.id);
    let json = |body: &str, url: &str| serde_json::to_vec(&serde_json::json!({ "title": n.title, "body": body, "tag": tag, "url": url })).unwrap_or_default();
    let mut url = w.link.as_str();
    if json("…", url).len() > webpush::MAX_PLAINTEXT {
        url = "";
    }
    let mut body = n.body.clone();
    loop {
        let out = json(&body, url);
        if out.len() <= webpush::MAX_PLAINTEXT || body.is_empty() {
            return out;
        }
        // as many characters less as bytes too many (escaped ones count more), at a character's boundary
        let over = out.len() - webpush::MAX_PLAINTEXT + "…".len();
        let mut keep = body.trim_end_matches('…').len().saturating_sub(over);
        while !body.is_char_boundary(keep) {
            keep -= 1;
        }
        body.truncate(keep);
        body.push('…');
        if keep == 0 {
            body.clear();
        }
    }
}

/// `f` of each of `jobs`, SENDERS at a time (each a thread taking the next job); the answers in no particular order.
fn posted<J: Send, R: Send>(jobs: Vec<J>, f: impl Fn(&J) -> R + Sync) -> Vec<R> {
    let n = jobs.len().min(SENDERS);
    if n <= 1 {
        return jobs.iter().map(&f).collect();
    }
    let queue = Mutex::new(jobs.into_iter());
    let done = Mutex::new(Vec::new());
    std::thread::scope(|s| {
        for _ in 0..n {
            s.spawn(|| loop {
                let Some(job) = queue.lock().next() else { return };
                let r = f(&job);
                done.lock().push(r);
            });
        }
    });
    done.into_inner()
}

/// A watch as asked for (`WatchTrip`), before it is checked.
pub struct Ask {
    pub sub: Subscription,
    pub rides: Vec<Ride>,
    pub leave_before_s: Option<u32>,
    pub alight: bool,
    pub changes: bool,
    pub delay_min: Option<u32>,
    pub lang: String,
    pub dest: String,
    pub link: String,
}

/// Why a watch was refused.
#[derive(Debug, PartialEq)]
pub enum Refused {
    /// No VAPID key: the engine sends no push messages.
    Off,
    Invalid(&'static str),
    /// As many watches as it may keep, or too many asked for in the last hour.
    Full(&'static str),
}

fn text_ok(s: &str, max: usize) -> bool {
    s.chars().count() <= max && !s.chars().any(char::is_control)
}

/// `a` as a watch, if it is one: a subscription the engine can send to, 1–8 rides of bounded words on days the
/// timetable could have (from a day before now to a week ahead), something to say, a link within the app.
pub fn checked(a: Ask, now: i64) -> Result<Watch, Refused> {
    use Refused::Invalid;
    if let Some(p) = a.sub.problem() {
        return Err(Invalid(p));
    }
    if a.rides.is_empty() || a.rides.len() > 8 {
        return Err(Invalid("1 to 8 rides"));
    }
    for r in &a.rides {
        let words = [&r.trip_id, &r.line, &r.from_name, &r.to_name, &r.plat];
        if r.trip_id.is_empty() || time::parse_date(&r.date).is_none() || !words.iter().all(|w| text_ok(w, 200)) {
            return Err(Invalid("a ride's trip, day or words"));
        }
        if r.from_seq >= r.to_seq || r.dep > r.arr || r.dep < now - 86_400 || r.dep > now + 7 * 86_400 || !(-60..=24 * 60).contains(&r.delay) {
            return Err(Invalid("a ride's stops or times"));
        }
    }
    if !(a.alight || a.changes || a.leave_before_s.is_some()) {
        return Err(Invalid("nothing to say"));
    }
    if a.leave_before_s.is_some_and(|s| s > 3 * 3_600) {
        return Err(Invalid("leave_before_s"));
    }
    if !text_ok(&a.dest, 200) || a.link.len() > 2_000 || !(a.link.is_empty() || a.link.starts_with('#')) || a.link.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err(Invalid("destination or link"));
    }
    let last = a.rides.last().map_or(now, |r| r.arr);
    let mut rides = a.rides;
    for r in &mut rides {
        r.cancel_said = false;
        r.alight_said = false;
    }
    Ok(Watch {
        id: crate::shares::new_id().map_err(|_| Refused::Full("no id"))?,
        sub: a.sub,
        rides,
        leave_before_s: a.leave_before_s,
        leave_said: false,
        alight: a.alight,
        changes: a.changes,
        delay_min: a.delay_min.filter(|&m| m > 0).unwrap_or(DEFAULT_DELAY_MIN).min(60),
        lang: Lang::of(&a.lang),
        dest: a.dest,
        link: a.link,
        created: now,
        expires: (last + AFTER_S).min(now + LONGEST_S),
    })
}

pub struct Push {
    vapid: Option<Vapid>,
    path: PathBuf,
    /// By subscription endpoint: one watch each.
    watches: Mutex<FxHashMap<String, Watch>>,
    /// Write times (Unix seconds) in the last hour, per client address and ("") in all.
    writes: Mutex<FxHashMap<String, Vec<i64>>>,
    dirty: AtomicBool,
    /// Held while the file is written: the push thread's round and the engine stopping may both write it.
    saving: Mutex<()>,
}

fn now_unix() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// The engine's VAPID key in `<data>/secrets/vapid.json`, if it has one (a key that cannot be read is said and off).
pub fn vapid_of(data: &Path) -> Option<Vapid> {
    match Vapid::load(&data.join("secrets").join("vapid.json")) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("push: {e:#}; push notifications are off");
            None
        }
    }
}

impl Push {
    /// The service with the key in `<data>/secrets/vapid.json` and the watches kept in `<data>/state/push-watches.json`
    /// (those already over dropped).
    pub fn open(data: &Path) -> Arc<Push> {
        let vapid = vapid_of(data);
        let path = data.join("state").join("push-watches.json");
        let mut watches = FxHashMap::default();
        if vapid.is_some() {
            if let Ok(text) = std::fs::read_to_string(&path) {
                match serde_json::from_str::<Vec<Watch>>(&text) {
                    Ok(list) => {
                        let now = now_unix();
                        watches.extend(list.into_iter().filter(|w| w.expires > now).take(MAX_WATCHES).map(|w| (w.sub.endpoint.clone(), w)));
                    }
                    Err(e) => eprintln!("push: {}: {e}; starting without watches", path.display()),
                }
            }
            eprintln!("push: on, {} trips watched", watches.len());
        } else {
            eprintln!("push: no VAPID key ({}): push notifications are off", data.join("secrets/vapid.json").display());
        }
        Arc::new(Push { vapid, path, watches: Mutex::new(watches), writes: Mutex::new(FxHashMap::default()), dirty: AtomicBool::new(false), saving: Mutex::new(()) })
    }

    /// Off: no key, nothing kept (tests).
    #[cfg(test)]
    pub fn off() -> Arc<Push> {
        Arc::new(Push { vapid: None, path: PathBuf::new(), watches: Default::default(), writes: Default::default(), dirty: AtomicBool::new(false), saving: Mutex::new(()) })
    }

    /// The VAPID public key browsers subscribe with; None: push is off.
    pub fn key(&self) -> Option<&str> {
        self.vapid.as_ref().map(Vapid::public_key)
    }

    /// Counts a write by `client`; false when it or everyone has written too much in the last hour.
    fn allow(&self, client: &str, now: i64) -> bool {
        let mut w = self.writes.lock();
        w.retain(|_, times| {
            times.retain(|&t| now - t < 3_600);
            !times.is_empty()
        });
        if w.get("").map_or(0, Vec::len) >= ALL_HOUR || w.get(client).map_or(0, Vec::len) >= PER_CLIENT_HOUR {
            return false;
        }
        w.entry(String::new()).or_default().push(now);
        w.entry(client.to_string()).or_default().push(now);
        true
    }

    /// Watches the trip `a` asks for, by `client` (its address): its id and when it ends.
    pub fn watch(&self, a: Ask, client: &str) -> Result<(String, i64), Refused> {
        if self.vapid.is_none() {
            return Err(Refused::Off);
        }
        let now = now_unix();
        let mut w = checked(a, now)?;
        if !self.allow(client, now) {
            return Err(Refused::Full("too many watches asked for; try again later"));
        }
        let mut all = self.watches.lock();
        if all.len() >= MAX_WATCHES && !all.contains_key(&w.sub.endpoint) {
            all.retain(|_, w| w.expires > now);
            if all.len() >= MAX_WATCHES {
                return Err(Refused::Full("the engine watches as many trips as it may"));
            }
        }
        if let Some(old) = all.get(&w.sub.endpoint) {
            w.carry(old);
        }
        let got = (w.id.clone(), w.expires);
        all.insert(w.sub.endpoint.clone(), w);
        self.dirty.store(true, Ordering::Relaxed);
        Ok(got)
    }

    /// The watch of the subscription at `endpoint` taken back; whether there was one.
    pub fn unwatch(&self, endpoint: &str) -> bool {
        let gone = self.watches.lock().remove(endpoint).is_some();
        if gone {
            self.dirty.store(true, Ordering::Relaxed);
        }
        gone
    }

    /// Checks the watches every TICK_S in a thread of its own (with a key; else nothing): each round starts at its own
    /// time, not TICK_S after the last one ended; one that took longer is followed by the next at once, not by several.
    pub fn start(self: &Arc<Push>, app: Arc<App>) {
        if self.vapid.is_none() {
            return;
        }
        let push = Arc::downgrade(self);
        let every = std::time::Duration::from_secs(TICK_S);
        std::thread::Builder::new()
            .name("push".into())
            .spawn(move || {
                let mut next = std::time::Instant::now() + every;
                loop {
                    std::thread::sleep(next.saturating_duration_since(std::time::Instant::now()));
                    next = (next + every).max(std::time::Instant::now());
                    let Some(p) = push.upgrade() else { return };
                    p.tick(&app, now_unix());
                }
            })
            .expect("spawn push thread");
    }

    /// One round: each watch held against the live data, what is due sent, the watches over and those whose
    /// subscription is gone dropped, and the watches kept when any changed.
    fn tick(&self, app: &App, now: i64) {
        let Some(vapid) = &self.vapid else { return };
        let mut out = Vec::new();
        {
            let mut all = self.watches.lock();
            let before = all.len();
            all.retain(|_, w| w.expires > now);
            if all.len() != before {
                self.dirty.store(true, Ordering::Relaxed);
            }
            for w in all.values_mut() {
                let nows: Vec<RideNow> = w.rides.iter().map(|r| ride_now(app, r)).collect();
                let was = w.clone();
                let note = merge(check(w, &nows, now));
                if *w != was {
                    self.dirty.store(true, Ordering::Relaxed);
                }
                if let Some(n) = note {
                    out.push((w.sub.clone(), payload(w, &n), n.ttl, w.id.clone()));
                }
            }
        }
        let sends = posted(out, |(sub, body, ttl, topic)| (sub.endpoint.clone(), webpush::send(vapid, sub, body, *ttl, topic, now)));
        let (mut sent, mut failed, mut gone) = (0, 0, Vec::new());
        for (endpoint, res) in sends {
            match res {
                Sent::Ok => sent += 1,
                Sent::Gone => gone.push(endpoint),
                Sent::Failed(e) => {
                    failed += 1;
                    // (the push service alone: the rest of the address is the subscription's secret)
                    eprintln!("push: {}: {e}", webpush::origin(&endpoint).unwrap_or_default());
                }
            }
        }
        if sent + failed + gone.len() > 0 {
            eprintln!("push: {sent} sent, {failed} failed, {} subscriptions gone", gone.len());
        }
        if !gone.is_empty() {
            let mut all = self.watches.lock();
            for e in &gone {
                all.remove(e);
            }
            self.dirty.store(true, Ordering::Relaxed);
        }
        self.flush();
    }

    /// The watches into their file if any changed since they were last kept (each round, and as the engine stops); one
    /// that could not be written is tried again the next time.
    pub fn flush(&self) {
        if self.vapid.is_none() || !self.dirty.swap(false, Ordering::Relaxed) {
            return;
        }
        if let Err(e) = self.save() {
            self.dirty.store(true, Ordering::Relaxed);
            eprintln!("push: cannot keep the watches in {}: {e}", self.path.display());
        }
    }

    /// The watches into their file, whole or not at all (a file of its own, renamed over it), readable by the
    /// engine's user alone (it holds the subscriptions' keys).
    fn save(&self) -> std::io::Result<()> {
        let _one = self.saving.lock();
        let list: Vec<Watch> = self.watches.lock().values().cloned().collect();
        let json = serde_json::to_vec(&list).map_err(std::io::Error::other)?;
        let tmp = self.path.with_extension("part");
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        {
            use std::io::Write;
            let mut o = std::fs::OpenOptions::new();
            o.write(true).create(true).truncate(true);
            #[cfg(unix)]
            std::os::unix::fs::OpenOptionsExt::mode(&mut o, 0o600);
            o.open(&tmp)?.write_all(&json)?;
        }
        std::fs::rename(&tmp, &self.path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const T0: i64 = 1_800_000_000; // 2027-01-15 08:00 UTC (09:00 in Switzerland)

    fn ride(dep: i64, arr: i64) -> Ride {
        Ride {
            trip_id: "t1".into(),
            date: "2027-01-15".into(),
            from_seq: 2,
            to_seq: 6,
            line: "IC 6".into(),
            from_name: "Bern".into(),
            to_name: "Zürich HB".into(),
            noun: Noun::Platform,
            dep,
            arr,
            plat: "7".into(),
            delay: 0,
            seated: false,
            cancel_said: false,
            alight_said: false,
        }
    }

    fn sub() -> Subscription {
        Subscription { endpoint: "https://fcm.googleapis.com/fcm/send/x".into(), p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4".into(), auth: "BTBZMqHH6r4Tts7J_aSIgg".into() }
    }

    fn ask(rides: Vec<Ride>) -> Ask {
        Ask { sub: sub(), rides, leave_before_s: Some(600), alight: true, changes: true, delay_min: None, lang: "en".into(), dest: "Zürich, Bellevue".into(), link: "#r=abc".into() }
    }

    fn watch(rides: Vec<Ride>) -> Watch {
        checked(ask(rides), T0).unwrap()
    }

    /// The ride as timetabled, on time.
    fn on_time(r: &Ride) -> RideNow {
        RideNow { dep: r.dep, aimed_dep: r.dep, arr: r.arr, before: Some(r.arr - 600), delay_min: 0, plat: r.plat.clone(), cancelled: false }
    }

    fn titles(n: &[Note]) -> Vec<&str> {
        n.iter().map(|n| n.title.as_str()).collect()
    }

    #[test]
    fn time_to_leave_comes_a_minute_before_the_walk_and_once() {
        let mut w = watch(vec![ride(T0 + 1800, T0 + 5400)]);
        let n = [on_time(&w.rides[0])];
        // the walk is 10 minutes: at 09:19 the reminder for the 09:30
        assert!(check(&mut w, &n, T0 + 1800 - 600 - 61).is_empty());
        let got = check(&mut w, &n, T0 + 1800 - 600 - 60);
        assert_eq!(titles(&got), ["Time to leave"]);
        assert_eq!(got[0].body, "Leave now for the IC 6 at 09:30 from Bern");
        assert!(check(&mut w, &n, T0 + 1800 - 500).is_empty(), "once");
        // a ride that leaves later than planned moves it
        let mut w = watch(vec![ride(T0 + 1800, T0 + 5400)]);
        let late = RideNow { dep: T0 + 1800 + 300, delay_min: 5, ..on_time(&w.rides[0]) };
        assert!(check(&mut w, std::slice::from_ref(&late), T0 + 1800 - 660).iter().all(|n| n.title != "Time to leave"));
        assert!(check(&mut w, &[late], T0 + 1800 + 300 - 660).iter().any(|n| n.title == "Time to leave"));
        // no walk before it: "leaves soon"
        let mut w = checked(Ask { leave_before_s: Some(0), ..ask(vec![ride(T0 + 1800, T0 + 5400)]) }, T0).unwrap();
        let n = [on_time(&w.rides[0])];
        assert_eq!(titles(&check(&mut w, &n, T0 + 1740)), ["Your ride leaves soon"]);
        // set after it has left: nothing
        let mut w = watch(vec![ride(T0 + 1800, T0 + 5400)]);
        let n = [on_time(&w.rides[0])];
        assert!(check(&mut w, &n, T0 + 1900).iter().all(|n| n.title != "Time to leave"));
    }

    #[test]
    fn your_stop_is_said_as_the_ride_leaves_the_stop_before() {
        let mut w = watch(vec![ride(T0, T0 + 3600)]);
        w.leave_before_s = None;
        let n = [on_time(&w.rides[0])];
        assert!(check(&mut w, &n, T0 + 2999).is_empty());
        let got = check(&mut w, &n, T0 + 3000);
        assert_eq!(titles(&got), ["Next: Zürich HB"]);
        assert_eq!(got[0].body, "Get off the IC 6 at Zürich HB (10:00)");
        assert!(check(&mut w, &n, T0 + 3100).is_empty(), "once");
        // no stop between: two minutes before it arrives
        let mut w = watch(vec![ride(T0, T0 + 3600)]);
        w.leave_before_s = None;
        let n = [RideNow { before: None, ..on_time(&w.rides[0]) }];
        assert!(check(&mut w, &n, T0 + 3600 - 121).is_empty());
        assert_eq!(titles(&check(&mut w, &n, T0 + 3600 - 120)), ["Next: Zürich HB"]);
        // not when the watch comes after the arrival, nor for a ride cancelled
        let mut w = watch(vec![ride(T0, T0 + 3600)]);
        w.leave_before_s = None;
        assert!(check(&mut w, &n, T0 + 3700).is_empty());
        let mut w = watch(vec![ride(T0, T0 + 3600)]);
        w.leave_before_s = None;
        w.changes = false;
        let gone = RideNow { cancelled: true, ..on_time(&w.rides[0]) };
        assert!(check(&mut w, &[gone], T0 + 3500).is_empty());
    }

    #[test]
    fn a_change_is_said_once_and_only_for_rides_ahead() {
        let mut w = watch(vec![ride(T0 + 1800, T0 + 5400), Ride { from_name: "Zürich HB".into(), to_name: "Winterthur".into(), line: "S 12".into(), ..ride(T0 + 6000, T0 + 7200) }]);
        w.leave_before_s = None;
        w.alight = false;
        let (a, b) = (on_time(&w.rides[0]), on_time(&w.rides[1]));
        assert!(check(&mut w, &[a.clone(), b.clone()], T0).is_empty(), "as shown: nothing new");
        // another platform
        let moved = RideNow { plat: "9".into(), ..a.clone() };
        let got = check(&mut w, &[moved.clone(), b.clone()], T0 + 15);
        assert_eq!(titles(&got), ["Platform changed"]);
        assert_eq!(got[0].body, "The IC 6 at 09:30 from Bern leaves from Platform 9, not 7.");
        assert!(check(&mut w, &[moved.clone(), b.clone()], T0 + 30).is_empty(), "once");
        // a platform the live data leaves out is not a change, nor its coming back
        assert!(check(&mut w, &[RideNow { plat: String::new(), ..moved.clone() }, b.clone()], T0 + 45).is_empty());
        assert!(check(&mut w, &[moved.clone(), b.clone()], T0 + 60).is_empty());
        // late: from 5 minutes, again once it has grown by 2
        let late = |m: i32| RideNow { dep: a.dep + i64::from(m) * 60, delay_min: m, ..moved.clone() };
        assert!(check(&mut w, &[late(4), b.clone()], T0 + 75).is_empty());
        let got = check(&mut w, &[late(5), b.clone()], T0 + 90);
        assert_eq!(titles(&got), ["5 min late"]);
        assert_eq!(got[0].body, "The IC 6 at 09:30 from Bern now leaves at 09:35.");
        assert!(check(&mut w, &[late(6), b.clone()], T0 + 105).is_empty(), "one more minute: not news");
        assert_eq!(titles(&check(&mut w, &[late(7), b.clone()], T0 + 120)), ["7 min late"]);
        // the second ride cancelled
        let got = check(&mut w, &[late(7), RideNow { cancelled: true, ..b.clone() }], T0 + 135);
        assert_eq!(titles(&got), ["Ride cancelled"]);
        assert_eq!(got[0].body, "The S 12 at 10:40 from Zürich HB is cancelled. Open the app for another way.");
        assert!(check(&mut w, &[late(7), RideNow { cancelled: true, ..b.clone() }], T0 + 150).is_empty(), "once");
        // lifted: nothing said; cancelled again: news again
        assert!(check(&mut w, &[late(7), b.clone()], T0 + 165).is_empty());
        assert_eq!(titles(&check(&mut w, &[late(7), RideNow { cancelled: true, ..b.clone() }], T0 + 180)), ["Ride cancelled"]);
        // a ride left long ago: its changes are no news
        let mut w = watch(vec![ride(T0, T0 + 5400)]);
        w.alight = false;
        w.leave_before_s = None;
        let a = on_time(&w.rides[0]);
        assert!(check(&mut w, &[RideNow { cancelled: true, ..a.clone() }], T0 + AHEAD_S + 1).is_empty());
        assert!(check(&mut w, &[RideNow { plat: "1".into(), ..a }], T0 + AHEAD_S + 1).is_empty());
    }

    #[test]
    fn with_the_bell_alone_the_first_ride_cancelled_is_said() {
        let mut w = checked(Ask { alight: false, changes: false, ..ask(vec![ride(T0 + 1800, T0 + 5400), ride(T0 + 6000, T0 + 7200)]) }, T0).unwrap();
        let (a, b) = (on_time(&w.rides[0]), on_time(&w.rides[1]));
        assert!(check(&mut w, &[a.clone(), RideNow { cancelled: true, ..b.clone() }], T0).is_empty(), "a later ride's is no news to the bell");
        let gone = RideNow { cancelled: true, ..a.clone() };
        let got = check(&mut w, &[gone.clone(), b.clone()], T0 + 15);
        assert_eq!(titles(&got), ["Ride cancelled"]);
        assert!(check(&mut w, &[gone.clone(), b.clone()], T0 + 1800 - 660).is_empty(), "once, and no reminder to leave for it");
        // lifted: the reminder comes as before
        assert_eq!(titles(&check(&mut w, &[a, b], T0 + 1800 - 660)), ["Time to leave"]);
    }

    #[test]
    fn a_ride_stayed_on_board_into_is_neither_a_departure_nor_a_stop() {
        let mut w = watch(vec![ride(T0, T0 + 1800), Ride { seated: true, line: "IR 16".into(), from_seq: 0, to_seq: 4, ..ride(T0 + 1860, T0 + 3600) }]);
        w.leave_before_s = None;
        let (a, b) = (on_time(&w.rides[0]), on_time(&w.rides[1]));
        // where the first ends you stay on: no "your stop next" there, only before the second's end
        assert!(check(&mut w, &[a.clone(), b.clone()], T0 + 1800 - 30).is_empty());
        assert!(check(&mut w, &[a.clone(), RideNow { plat: "3".into(), delay_min: 9, dep: b.dep + 540, ..b.clone() }], T0 + 1800).is_empty(), "its departure is no news");
        // but its cancellation is
        assert_eq!(titles(&check(&mut w, &[a.clone(), RideNow { cancelled: true, ..b.clone() }], T0 + 1810)), ["Ride cancelled"]);
        assert_eq!(titles(&check(&mut w, &[a, b], T0 + 3000)), ["Next: Zürich HB"]);
    }

    #[test]
    fn the_notifications_are_in_the_watch_s_language() {
        let mut w = checked(Ask { lang: "de-CH".into(), ..ask(vec![ride(T0 + 1800, T0 + 5400)]) }, T0).unwrap();
        w.leave_before_s = None;
        let a = on_time(&w.rides[0]);
        let got = check(&mut w, &[RideNow { plat: "9".into(), ..a.clone() }], T0);
        assert_eq!((got[0].title.as_str(), got[0].body.as_str()), ("Gleisänderung", "IC 6 um 09:30 ab Bern: Gleis 9 statt 7."));
        for (lang, title) in [("fr", "Changement de voie"), ("it", "Cambio di binario"), ("xx", "Platform changed")] {
            let mut w = checked(Ask { lang: lang.into(), ..ask(vec![ride(T0 + 1800, T0 + 5400)]) }, T0).unwrap();
            assert_eq!(titles(&check(&mut w, &[RideNow { plat: "9".into(), ..a.clone() }], T0)), [title], "{lang}");
        }
        for wd in [&EN, &DE, &FR, &IT] {
            assert!(![wd.what, wd.leave_body, wd.cancel_body, wd.plat_body, wd.late_body, wd.next_body].iter().any(|t| t.contains('ß')), "Swiss spelling");
        }
    }

    #[test]
    fn several_at_once_are_one_notification_the_most_urgent_first() {
        let n = merge(vec![
            Note { rank: 2, title: "5 min late".into(), body: "A.".into(), ttl: 900 },
            Note { rank: 4, title: "Ride cancelled".into(), body: "B.".into(), ttl: 600 },
        ])
        .unwrap();
        assert_eq!((n.title.as_str(), n.body.as_str(), n.ttl), ("Ride cancelled", "B. A.", 600));
        assert!(merge(vec![]).is_none());
        let w = watch(vec![ride(T0 + 1800, T0 + 5400)]);
        let p: serde_json::Value = serde_json::from_slice(&payload(&w, &n)).unwrap();
        assert_eq!(p["tag"], format!("trip-{}", w.id));
        assert_eq!(p["url"], "#r=abc");
        assert_eq!(p.as_object().unwrap().len(), 4, "title, body, tag, url: nothing else");
    }

    #[test]
    fn a_message_is_never_longer_than_a_push_service_takes() {
        // eight rides of long names, each late, on another platform and at your stop at once: one notification
        let long: String = "Zürich \"Flughafen\" – Ankunftsebene ".repeat(8).chars().take(200).collect();
        let r = Ride { from_name: long.clone(), to_name: long.clone(), line: "IC 61".into(), ..ride(T0 + 1800, T0 + 5400) };
        let mut w = watch((0..8).map(|i| Ride { from_seq: i, to_seq: i + 1, ..r.clone() }).collect());
        w.link = format!("#r={}", "x".repeat(1990));
        let nows: Vec<RideNow> = w.rides.iter().map(|r| RideNow { plat: "9".into(), delay_min: 10, dep: r.dep + 600, before: Some(T0), ..on_time(r) }).collect();
        let n = merge(check(&mut w, &nows, T0 + 2400)).unwrap();
        assert!(n.body.len() > webpush::MAX_PLAINTEXT, "the case: {} bytes", n.body.len());
        let msg = payload(&w, &n);
        assert!(msg.len() <= webpush::MAX_PLAINTEXT, "{} bytes", msg.len());
        let p: serde_json::Value = serde_json::from_slice(&msg).unwrap();
        let body = p["body"].as_str().unwrap();
        assert!(body.ends_with('…') && n.body.starts_with(body.trim_end_matches('…')), "cut, at a character");
        assert_eq!(p["title"], "Platform changed");
        assert_eq!(p["url"], w.link, "the link kept while the text can be cut instead");
        assert!(webpush::encrypt(&sub(), &msg).is_ok(), "sent, not dropped");
        // a short one as it is
        let short = Note { rank: 0, title: "Time to leave".into(), body: "Leave now.".into(), ttl: 60 };
        assert_eq!(serde_json::from_slice::<serde_json::Value>(&payload(&w, &short)).unwrap()["body"], "Leave now.");
    }

    #[test]
    fn a_watch_asked_for_again_keeps_what_was_said() {
        let a = ride(T0 + 1800, T0 + 5400);
        let b = Ride { trip_id: "t2".into(), from_seq: 0, to_seq: 3, ..ride(T0 + 6000, T0 + 7200) };
        let mut old = watch(vec![a.clone(), b.clone()]);
        old.leave_said = true;
        old.rides[0].alight_said = true;
        old.rides[1].cancel_said = true;
        // the same rides: the same tag, nothing said again
        let mut w = watch(vec![a.clone(), b.clone()]);
        w.carry(&old);
        assert_eq!(w.id, old.id);
        assert!(w.leave_said && w.rides[0].alight_said && w.rides[1].cancel_said);
        let n = [on_time(&w.rides[0]), RideNow { cancelled: true, ..on_time(&w.rides[1]) }];
        assert!(check(&mut w, &n, T0 + 1800 - 600 - 30).is_empty(), "no second \"Time to leave\" nor \"Ride cancelled\"");
        // another way on after the first ride: the first's kept, the new one's news
        let c = Ride { trip_id: "t3".into(), ..b.clone() };
        let mut w = watch(vec![a.clone(), c]);
        w.carry(&old);
        assert_eq!(w.id, old.id);
        assert!(w.rides[0].alight_said && !w.rides[1].cancel_said);
        // another first ride: another trip, its own tag
        let mut w = watch(vec![Ride { trip_id: "t9".into(), ..a }, b]);
        w.carry(&old);
        assert_ne!(w.id, old.id);
        assert!(!w.leave_said && w.rides[1].cancel_said, "the same second ride: still said");
    }

    #[test]
    fn messages_are_posted_side_by_side_so_one_slow_push_service_holds_up_no_other() {
        let t0 = std::time::Instant::now();
        let got = posted((0..48u64).collect(), |&i| {
            std::thread::sleep(std::time::Duration::from_millis(100));
            i * 2
        });
        let mut got = got;
        got.sort_unstable();
        assert_eq!(got, (0..48u64).map(|i| i * 2).collect::<Vec<_>>(), "each one, once");
        // 48 that take 0.1 s each, SENDERS (24) at a time: two rounds, not 4.8 s
        assert!(t0.elapsed() < std::time::Duration::from_millis(1500), "{:?}", t0.elapsed());
        assert!(posted(Vec::<u8>::new(), |_| 0).is_empty());
    }

    #[test]
    fn a_watch_ends_an_hour_after_its_last_ride_arrives() {
        let mut w = watch(vec![ride(T0 + 1800, T0 + 5400)]);
        assert_eq!(w.expires, T0 + 5400 + AFTER_S);
        let a = on_time(&w.rides[0]);
        check(&mut w, &[RideNow { arr: a.arr + 1200, ..a.clone() }], T0);
        assert_eq!(w.expires, T0 + 5400 + 1200 + AFTER_S, "later as the ride is later");
        check(&mut w, &[RideNow { arr: a.arr + 30 * 86_400, ..a }], T0);
        assert_eq!(w.expires, T0 + LONGEST_S, "two days at most");
    }

    #[test]
    fn only_a_watch_that_can_be_kept_is_taken() {
        let r = ride(T0 + 1800, T0 + 5400);
        assert!(checked(ask(vec![r.clone()]), T0).is_ok());
        let bad = |a: Ask| checked(a, T0).is_err();
        assert!(bad(ask(vec![])));
        assert!(bad(ask(vec![r.clone(); 9])));
        assert!(bad(Ask { sub: Subscription { endpoint: "https://example.org/push".into(), ..sub() }, ..ask(vec![r.clone()]) }));
        assert!(bad(ask(vec![Ride { from_seq: 6, to_seq: 6, ..r.clone() }])));
        assert!(bad(ask(vec![Ride { date: "15.01.2027".into(), ..r.clone() }])));
        assert!(bad(ask(vec![Ride { dep: T0 + 30 * 86_400, arr: T0 + 30 * 86_400 + 60, ..r.clone() }])), "a month ahead");
        assert!(bad(ask(vec![Ride { line: "IC\u{7}6".into(), ..r.clone() }])));
        assert!(bad(Ask { link: "https://evil.example/".into(), ..ask(vec![r.clone()]) }), "only a link within the app");
        assert!(bad(Ask { leave_before_s: None, alight: false, changes: false, ..ask(vec![r.clone()]) }), "nothing to say");
        let w = checked(Ask { delay_min: Some(500), ..ask(vec![r.clone()]) }, T0).unwrap();
        assert_eq!(w.delay_min, 60);
        assert_eq!(checked(Ask { delay_min: None, ..ask(vec![r]) }, T0).unwrap().delay_min, DEFAULT_DELAY_MIN);
    }

    #[test]
    fn watches_are_one_per_subscription_bounded_and_kept_across_restarts() {
        let dir = std::env::temp_dir().join(format!("kante-push-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("secrets")).unwrap();
        // off without a key
        let p = Push::open(&dir);
        assert_eq!(p.key(), None);
        assert_eq!(p.watch(ask(vec![ride(now_unix() + 1800, now_unix() + 5400)]), "a"), Err(Refused::Off));
        std::fs::write(dir.join("secrets/vapid.json"), Vapid::generate("mailto:ops@example.org").unwrap()).unwrap();
        let p = Push::open(&dir);
        assert!(p.key().is_some());
        let now = now_unix();
        let (id1, _) = p.watch(ask(vec![ride(now + 1800, now + 5400)]), "a").unwrap();
        // asked again for the same trip (a reload): the same watch, what was said kept
        p.watches.lock().get_mut(&sub().endpoint).unwrap().leave_said = true;
        p.watches.lock().get_mut(&sub().endpoint).unwrap().rides[0].cancel_said = true;
        let (id1b, _) = p.watch(ask(vec![ride(now + 1800, now + 5400)]), "a").unwrap();
        assert_eq!(id1, id1b, "the same tag");
        let w = p.watches.lock()[&sub().endpoint].clone();
        assert!(w.leave_said && w.rides[0].cancel_said, "not said again");
        // another trip: another watch
        let (id2, exp) = p.watch(ask(vec![Ride { trip_id: "t2".into(), ..ride(now + 3600, now + 7200) }]), "a").unwrap();
        assert_ne!(id1, id2);
        assert!(!p.watches.lock()[&sub().endpoint].leave_said);
        assert_eq!(exp, now + 7200 + AFTER_S);
        assert_eq!(p.watches.lock().len(), 1, "the same subscription: replaced");
        let other = Subscription { endpoint: "https://web.push.apple.com/other".into(), ..sub() };
        p.watch(Ask { sub: other.clone(), ..ask(vec![ride(now + 1800, now + 5400)]) }, "b").unwrap();
        p.flush();
        assert!(!p.dirty.load(Ordering::Relaxed));
        let again = Push::open(&dir);
        assert_eq!(*again.watches.lock(), *p.watches.lock(), "kept across a restart");
        assert!(again.unwatch(&other.endpoint));
        assert!(!again.unwatch(&other.endpoint));
        // one client may ask so many times an hour
        for _ in 0..PER_CLIENT_HOUR {
            let _ = again.watch(ask(vec![ride(now + 1800, now + 5400)]), "c");
        }
        assert!(matches!(again.watch(ask(vec![ride(now + 1800, now + 5400)]), "c"), Err(Refused::Full(_))));
        // a file that cannot be written: tried again with the next flush
        let blocked = Push { path: dir.join("secrets/vapid.json/push-watches.json"), ..Arc::into_inner(Push::open(&dir)).unwrap() };
        blocked.dirty.store(true, Ordering::Relaxed);
        blocked.flush();
        assert!(blocked.dirty.load(Ordering::Relaxed), "still to be kept");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
