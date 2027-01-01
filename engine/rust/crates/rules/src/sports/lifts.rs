//! Which lifts are open, as LiftRadar read it from infosnow, and about how long one waits. Another company's service: it is asked only where the traveller said so.
use super::area::{distance, Area, Lift, M_PER_DEG, REACH_M};
use super::wire::{Bounds, LiftNow, Ll, Told};
use chrono::{Datelike, NaiveDate, NaiveDateTime, Timelike, Weekday};
use kante_fares::day;
use serde::Deserialize;
use serde_json::Value;
use std::collections::{BTreeSet, HashMap};
use std::sync::LazyLock;

pub(super) const HOME: &str = "https://liftradar.eu/";
/// What is older is not told. Asked again after an hour, or five minutes after a failure (ms).
const STALE_MS: f64 = 12. * 3_600_000.;
const KEEP_MS: f64 = 3_600_000.;
const RETRY_MS: f64 = 300_000.;

pub(super) fn is_fresh(at: f64, now: f64) -> bool {
    now - at < STALE_MS
}

#[derive(Clone)]
pub(super) struct Resort {
    pub id: String,
    country: String,
    at: Ll,
    area: Option<String>,
}
#[derive(Clone, Default)]
pub(super) struct TheirLift {
    pub name: String,
    pub kind: String,
    pub status: String,
    pub told: Option<Told>,
}
#[derive(Clone)]
pub(super) struct Report {
    told: Told,
    lifts: Vec<TheirLift>,
}
/// By lift of the area.
#[derive(Clone, PartialEq)]
pub(super) struct Status {
    pub open: Vec<Option<bool>>,
    pub told: Vec<Option<Told>>,
    /// The oldest of the reports.
    pub oldest: Told,
}

// MARK: Asking

/// One of its files.
#[derive(Clone, Debug, PartialEq)]
pub(super) enum Page {
    Index,
    /// Of an area, the page of its nth resort, and the report that it names.
    Resort(String, usize),
    Report(String, usize),
}
#[derive(Default)]
struct Index {
    until: f64,
    is_asked: bool,
    resorts: Option<Vec<Resort>>,
}
#[derive(Default)]
struct Asked {
    until: f64,
    /// An answer came, also one that says nothing.
    is_answered: bool,
    status: Option<Status>,
    reading: Option<Reading>,
}
struct Reading {
    left: usize,
    failed: bool,
    reports: Vec<Option<Report>>,
}
#[derive(Default)]
pub(super) struct Radar {
    index: Index,
    areas: HashMap<String, Asked>,
}

impl Radar {
    pub(super) fn known(&self, area: &str, now: f64) -> Option<&Status> {
        self.areas.get(area)?.status.as_ref().filter(|s| is_fresh(s.oldest.at, now))
    }
    pub(super) fn is_answered(&self, area: &str) -> bool {
        self.areas.get(area).is_some_and(|a| a.is_answered)
    }
    /// When something known gets too old to be told (ms).
    pub(super) fn ends(&self, now: f64) -> Option<f64> {
        let all = self.areas.values().filter_map(|a| Some(a.status.as_ref()?.oldest.at + STALE_MS));
        all.filter(|t| *t > now).min_by(f64::total_cmp)
    }
    /// What is to be read to know the lifts of an area.
    pub(super) fn want(&mut self, area: &Area, now: f64) -> Vec<(Page, String)> {
        let is_asked = |a: &Asked| a.reading.is_some() || now < a.until;
        if self.areas.get(&area.id).is_some_and(is_asked) || self.index.is_asked {
            return vec![];
        }
        if now >= self.index.until {
            self.index.is_asked = true;
            return vec![(Page::Index, format!("{HOME}json/index.json"))];
        }
        let asked = self.areas.entry(area.id.clone()).or_default();
        let Some(all) = &self.index.resorts else {
            (asked.until, asked.is_answered, asked.status) = (self.index.until, true, None);
            return vec![];
        };
        let theirs = resorts_of(&area.id, &area.bounds, all);
        if theirs.is_empty() {
            (asked.until, asked.is_answered) = (now + KEEP_MS, true);
            return vec![];
        }
        asked.reading = Some(Reading { left: theirs.len(), failed: false, reports: vec![None; theirs.len()] });
        let page = |r: &Resort| format!("{HOME}json/{}/{}.json", escaped(&r.country), escaped(&r.id));
        theirs.iter().enumerate().map(|(i, r)| (Page::Resort(area.id.clone(), i), page(r))).collect()
    }
    /// The answer to one. None: it could not be read. What is to be read next.
    pub(super) fn read(&mut self, page: Page, text: Option<&str>, area: Option<&Area>, now: f64) -> Option<(Page, String)> {
        let (id, i) = match &page {
            Page::Index => {
                let resorts = text.and_then(resorts);
                let keep = if resorts.is_some() { KEEP_MS } else { RETRY_MS };
                self.index = Index { until: now + keep, is_asked: false, resorts };
                return None;
            }
            Page::Resort(id, i) | Page::Report(id, i) => (id.clone(), *i),
        };
        let asked = self.areas.get_mut(&id)?;
        let reading = asked.reading.as_mut()?;
        match (&page, text) {
            (Page::Resort(..), Some(t)) => match details(t) {
                Ok(Some(url)) => return Some((Page::Report(id, i), url)),
                read => reading.failed |= read.is_err(),
            },
            (_, Some(t)) => match report(t) {
                Ok(r) => reading.reports[i] = r,
                Err(()) => reading.failed = true,
            },
            (_, None) => reading.failed = true,
        }
        reading.left -= 1;
        if reading.left > 0 {
            return None;
        }
        let Reading { failed, reports, .. } = asked.reading.take()?;
        let fresh: Vec<_> = reports.into_iter().flatten().filter(|r| is_fresh(r.told.at, now)).collect();
        let stale = fresh.iter().map(|r| r.told.at + STALE_MS).fold(now + KEEP_MS, f64::min);
        asked.until = if failed { stale.min(now + RETRY_MS) } else { stale };
        (asked.is_answered, asked.status) = (true, area.and_then(|a| status(&a.lifts, fresh)));
        None
    }
}

pub(super) fn escaped(s: &str) -> String {
    let plain = |b: u8| b.is_ascii_alphanumeric() || b"-_.~".contains(&b);
    s.bytes().map(|b| if plain(b) { char::from(b).to_string() } else { format!("%{b:02X}") }).collect()
}

// MARK: Its files (an entry that is not as expected is left out, not the whole file)

fn sound<T: serde::de::DeserializeOwned>(list: Vec<Value>) -> impl Iterator<Item = T> {
    list.into_iter().filter_map(|v| serde_json::from_value(v).ok())
}
pub(super) fn resorts(text: &str) -> Option<Vec<Resort>> {
    #[derive(Deserialize)]
    struct File {
        resorts: Vec<Value>,
    }
    #[derive(Deserialize)]
    struct Row {
        id: String,
        country: String,
        location: Place,
        linked_area: Option<String>,
    }
    #[derive(Deserialize)]
    struct Place {
        lat: f64,
        lon: f64,
    }
    let file: File = serde_json::from_str(text).ok()?;
    let rows = sound::<Row>(file.resorts);
    Some(rows.map(|r| Resort { id: r.id, country: r.country, at: Ll([r.location.lon, r.location.lat]), area: r.linked_area }).collect())
}
/// Where a resort's page says that its lifts are. Only its own addresses are asked, whatever its files say.
pub(super) fn details(text: &str) -> Result<Option<String>, ()> {
    #[derive(Deserialize)]
    struct File {
        details: Option<String>,
    }
    let Some(to) = serde_json::from_str::<File>(text).map_err(|_| ())?.details else { return Ok(None) };
    if to.starts_with(HOME) {
        return Ok(Some(to));
    }
    let is_elsewhere = to.contains(':') || to.contains('\\') || to.starts_with("//");
    Ok((!is_elsewhere).then(|| format!("{HOME}{}", to.trim_start_matches('/'))))
}
pub(super) fn report(text: &str) -> Result<Option<Report>, ()> {
    #[derive(Deserialize)]
    struct File {
        updated_at: Option<String>,
        fetched_at: Option<String>,
        lifts: Option<Vec<Value>>,
    }
    #[derive(Deserialize)]
    struct Row {
        name: String,
        #[serde(rename = "type")]
        kind: Option<String>,
        status: Option<String>,
    }
    let f: File = serde_json::from_str(text).map_err(|_| ())?;
    // (Davos, Klosters and Engelberg do not say when a report was made)
    let read = f.updated_at.is_none();
    let (Some(at), Some(lifts)) = (f.updated_at.or(f.fetched_at).and_then(|t| day::instant(&t)), f.lifts) else {
        return Ok(None);
    };
    let told = Told { at: at as f64, read };
    let lifts = sound::<Row>(lifts).map(|l| TheirLift {
        name: l.name,
        kind: l.kind.unwrap_or_default(),
        status: l.status.unwrap_or_default(),
        told: Some(told),
    });
    Ok(Some(Report { told, lifts: lifts.collect() }))
}

// MARK: Which resort, which lift

/// Those that LiftRadar links to the area, and the Swiss ones within 2 km of it.
pub(super) fn resorts_of(area: &str, b: &Bounds, all: &[Resort]) -> Vec<Resort> {
    let lat = 2000. / M_PER_DEG;
    let lon = lat / ((b[1] + b[3]) / 2.).to_radians().cos();
    let wide = Bounds([b[0] - lon, b[1] - lat, b[2] + lon, b[3] + lat]);
    all.iter().filter(|r| r.area.as_deref() == Some(area) || (r.country == "ch" && wide.holds(r.at, 0.))).cloned().collect()
}

/// Words that say what a lift is, not which.
const GENERIC: &str = " bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn standseilbahn kabinenbahn funicular \
    funi chairlift chair gondola cable car telesiege telecabine teleski telepherique tbar t bar de du la le les des d l und the ";

fn kinds(theirs: &str) -> &'static [&'static str] {
    match theirs {
        "chairlift" => &["chair_lift"],
        "drag_lift" => &["drag_lift", "t-bar", "j-bar", "platter", "rope_tow"],
        "gondola" => &["gondola", "mixed_lift"],
        "cable_car" => &["cable_car"],
        "funicular" => &["funicular"],
        _ => &[],
    }
}
fn family(kind: &str) -> Option<u8> {
    Some(match kind {
        "drag_lift" | "t-bar" | "j-bar" | "platter" | "rope_tow" => 0,
        "magic_carpet" | "carpet" => 1,
        "chair_lift" | "chairlift" | "gondola" | "mixed_lift" | "cable_car" => 2,
        "funicular" => 3,
        _ => return None,
    })
}
fn may_be(a: Option<u8>, b: Option<u8>) -> bool {
    a.is_none() || b.is_none() || a == b
}

type Words = BTreeSet<String>;
/// The words that tell a lift from others: "P1 • Zermatt - Furi (Pendelbahn)" → zermatt, furi.
fn words(name: &str) -> Words {
    use unicode_normalization::UnicodeNormalization;
    let s: String = name.to_lowercase().nfkd().filter(|c| !('\u{300}'..='\u{36f}').contains(c)).collect();
    let dot = s.char_indices().enumerate().find(|(_, (_, c))| *c == '•').filter(|(n, _)| (1..=5).contains(n));
    let s = dot.map_or(&s[..], |(_, (i, c))| &s[i + c.len_utf8()..]);
    let own = s.split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty() && !GENERIC.contains(&format!(" {w} ")));
    own.map(|w| match w {
        "i" => "1".into(),
        "ii" => "2".into(),
        "iii" => "3".into(),
        "iv" => "4".into(),
        w if is_number(w) => Some(w.trim_start_matches('0')).filter(|w| !w.is_empty()).unwrap_or("0").into(),
        w => w.into(),
    })
    .collect()
}
fn is_number(w: &str) -> bool {
    w.bytes().all(|b| b.is_ascii_digit())
}
fn numbers(w: &Words) -> Vec<&String> {
    w.iter().filter(|w| is_number(w)).collect()
}
/// How much of two names is the same: 0 to 1.
fn alike(a: &Words, b: &Words) -> f64 {
    if a.is_empty() && b.is_empty() { 0. } else { 2. * a.intersection(b).count() as f64 / (a.len() + b.len()) as f64 }
}

/// For each of the area's lifts, the one of theirs with its name.
pub(super) fn matched(ours: &[Lift], theirs: &[TheirLift]) -> Vec<Option<usize>> {
    let their: Vec<_> = theirs.iter().map(|t| words(&t.name)).collect();
    let mine: Vec<_> = ours.iter().map(|o| words(&o.name)).collect();
    let mut pairs = vec![];
    for (i, o) in ours.iter().enumerate().filter(|(_, o)| !o.joined && !o.name.is_empty()) {
        for (j, w) in their.iter().enumerate() {
            let (a, b) = (numbers(&mine[i]), numbers(w));
            let dice = alike(&mine[i], w);
            if (!a.is_empty() && !b.is_empty() && a != b) || dice < 0.6 || !may_be(family(&o.kind), family(&theirs[j].kind)) {
                continue;
            }
            let both = mine[i].intersection(w).count() as f64 / mine[i].len().min(w.len()) as f64;
            let same = f64::from(u8::from(kinds(&theirs[j].kind).contains(&o.kind.as_str())));
            pairs.push(([both, same, dice], i, j));
        }
    }
    pairs.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
    let (mut out, mut used) = (vec![None; ours.len()], BTreeSet::new());
    for (_, i, j) in pairs {
        if out[i].is_none() && used.insert(j) {
            out[i] = Some(j);
        }
    }
    // "Zermatt - Furi (Matterhorn-Express)" is the Matterhorn Express 1, which stands beside the cable car Zermatt - Furi (2 to 4 go on from there).
    static BRACKETS: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(r"^(.+?)\s*\(([^)]+)\)").expect("it is a pattern"));
    for (j, t) in theirs.iter().enumerate() {
        let Some(m) = BRACKETS.captures(&t.name).filter(|_| !used.contains(&j)) else { continue };
        let (ends, own) = (words(&m[1]), words(&m[2]));
        let number = numbers(&own);
        let is_its = |i: usize| {
            let o = &ours[i];
            let near = |a: Ll, b: Ll| distance(a, b) <= REACH_M;
            let beside = |(k, q): (usize, &Lift)| {
                k != i && !q.name.is_empty() && alike(&mine[k], &ends) == 1. && near(q.bottom(), o.bottom()) && near(q.top(), o.top())
            };
            !o.name.is_empty()
                && !o.joined
                && kinds(&t.kind).contains(&o.kind.as_str())
                && alike(&mine[i], &own) >= 0.6
                && (number.is_empty() || number == numbers(&mine[i]))
                && ours.iter().enumerate().any(beside)
        };
        if let Some(i) = (0..ours.len()).find(|&i| out[i].is_none() && is_its(i)) {
            out[i] = Some(j);
            used.insert(j);
        }
    }
    // A piece that goes on from another is that lift too.
    loop {
        let from = |o: &Lift| ours.iter().position(|q| q.name == o.name && q.kind == o.kind && q.top() == o.bottom());
        let next = (0..ours.len())
            .filter(|&i| ours[i].joined && out[i].is_none())
            .find_map(|i| Some((i, out[from(&ours[i])?]?)));
        let Some((i, j)) = next else { return out };
        out[i] = Some(j);
    }
}

/// None: no report is fresh.
pub(super) fn status(lifts: &[Lift], fresh: Vec<Report>) -> Option<Status> {
    let oldest = fresh.iter().map(|r| r.told).min_by(|a, b| a.at.total_cmp(&b.at))?;
    let theirs = agreed(fresh.into_iter().map(|r| r.lifts).collect());
    let matched = matched(lifts, &theirs);
    let open = |i: &Option<usize>| match theirs[(*i)?].status.as_str() {
        "open" => Some(true),
        "closed" => Some(false),
        _ => None,
    };
    Some(Status { open: matched.iter().map(open).collect(), told: matched.iter().map(|i| theirs[(*i)?].told).collect(), oldest })
}
/// The lifts of all reports. Where two resorts tell of the same one, closed counts: rather a way round than one that ends at a lift that stands still.
pub(super) fn agreed(reports: Vec<Vec<TheirLift>>) -> Vec<TheirLift> {
    let named: Vec<_> = reports.into_iter().enumerate().flat_map(|(r, l)| l.into_iter().map(move |l| (r, words(&l.name), l))).collect();
    let closed: Vec<_> = named.iter().filter(|n| n.2.status == "closed" && !n.1.is_empty()).cloned().collect();
    let other = |(r, w, l): &(usize, Words, TheirLift)| {
        closed.iter().find(|c| c.0 != *r && c.1 == *w && may_be(family(&c.2.kind), family(&l.kind))).map(|c| c.2.told)
    };
    let one = |n: &(usize, Words, TheirLift)| match other(n).filter(|_| n.2.status == "open") {
        Some(told) => TheirLift { status: "closed".into(), told, ..n.2.clone() },
        None => n.2.clone(),
    };
    named.iter().map(one).collect()
}

// MARK: Waits

/// The share of the busiest hour's wait, by the hour of the day.
const DAY: [[f64; 2]; 10] =
    [[8.25, 0.3], [9., 0.9], [10., 1.], [10.5, 0.8], [11.5, 0.4], [12.5, 0.2], [13.5, 0.5], [14., 0.55], [15., 0.3], [16.5, 0.1]];

/// About how many minutes one waits at a kind of lift, longer at weekends and in the holidays. 0: outside the opening hours.
pub(super) fn minutes(kind: &str, at: NaiveDateTime) -> u32 {
    let h = f64::from(at.hour()) + f64::from(at.minute()) / 60.;
    let Some(k) = DAY.iter().position(|d| d[0] >= h).filter(|_| h >= DAY[0][0]) else { return 0 };
    let (a, b) = (DAY[k.saturating_sub(1)], DAY[k]);
    let share = if b[0] == a[0] { b[1] } else { a[1] + (b[1] - a[1]) * (h - a[0]) / (b[0] - a[0]) };
    let peak = match kind {
        "cable_car" => 12.,
        "gondola" | "mixed_lift" | "funicular" => 10.,
        "chair_lift" => 7.,
        "drag_lift" | "t-bar" | "j-bar" | "platter" => 4.,
        "rope_tow" | "magic_carpet" => 1.,
        _ => 5.,
    };
    let weekend = if matches!(at.weekday(), Weekday::Sat | Weekday::Sun) { 1.6 } else { 1. };
    let holidays = if matches!((at.month(), at.day()), (2, _) | (12, 24..) | (1, ..=6)) { 1.4 } else { 1. };
    (peak * share * weekend * holidays).round().clamp(1., 25.) as u32
}
/// The waits that a way counts (s): at night the usual two minutes, as none would favour lifts then. No way goes up a lift that is closed.
pub(super) fn waits(lifts: &[Lift], status: Option<&Status>, at: NaiveDateTime) -> Vec<Option<f64>> {
    let is_closed = |i: usize| status.is_some_and(|s| s.open[i] == Some(false));
    let wait = |l: &Lift| f64::from(Some(minutes(&l.kind, at)).filter(|m| *m > 0).unwrap_or(2) * 60);
    lifts.iter().enumerate().map(|(i, l)| (!is_closed(i)).then(|| wait(l))).collect()
}

/// Whether the lifts usually run.
pub(super) fn are_open(at: NaiveDateTime) -> bool {
    (510..=990).contains(&(at.hour() * 60 + at.minute()))
}
/// Whether lifts are open on a day as far as one can say now: only what was reported on it while they run.
pub(super) fn on_day(s: &Status, day: Option<NaiveDate>, now: f64) -> Vec<Option<bool>> {
    let counts = |t: &Told| {
        t.at <= now && day::swiss_time(t.at as i64).is_some_and(|at| Some(at.date()) == day && are_open(at))
    };
    s.open.iter().zip(&s.told).map(|(o, t)| o.filter(|_| t.is_some_and(|t| counts(&t)))).collect()
}
pub(super) fn now_at(area: &Area, status: Option<&Status>, now: f64, at: NaiveDateTime) -> Vec<LiftNow> {
    let today = status.map(|s| on_day(s, Some(at.date()), now));
    let one = |(i, l): (usize, &Lift)| LiftNow {
        open: status.and_then(|s| s.open[i]),
        today: today.as_ref().and_then(|t| t[i]),
        minutes: minutes(&l.kind, at),
        told: status.and_then(|s| s.told[i]),
    };
    area.lifts.iter().enumerate().map(one).collect()
}
