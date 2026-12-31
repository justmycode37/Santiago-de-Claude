//! Train formation at a stop, the portion to board and the position of its coaches on a platform.
//! Adapters supply timetable identifiers, local station geometry in metres and walk costs.
pub(crate) mod berth;
pub mod fleet;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use unicode_normalization::UnicodeNormalization;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Question {
    Fleet(fleet::Query),
    Evu(String),
    Sectors(String),
    Destination(String),
    Split(Vec<Leg>),
    At(At),
    Section(Vec<Coach>),
    Picks { coaches: Vec<Coach>, cls: u8, wheelchair: bool },
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Fleet(q) => q.answer(),
            Self::Evu(name) => json!(evu(&name)),
            Self::Sectors(text) => json!(sectors(&text)),
            Self::Destination(text) => json!(destination(&text)),
            Self::Split(legs) => split(&legs),
            Self::At(at) => at.answer(),
            Self::Section(coaches) => json!(exclusive(&coaches)),
            Self::Picks { coaches, cls, wheelchair } => match fitting(&coaches, cls, wheelchair) {
                Ok(picks) => json!({"picks":picks,"missing":null}),
                Err(missing) => json!({"picks":[],"missing":missing}),
            },
        }
    }
}

fn evu(name: &str) -> Option<&'static str> {
    let words = |c: char| !c.is_alphanumeric() && c != '_';
    if name.contains("Oensingen") || name.split(words).any(|s| s == "OeBB") {
        return Some("OeBB");
    }
    let s = name.to_lowercase();
    if s.contains("sterreichische bundesbahnen") || s.split(words).any(|w| w.ends_with("öbb") || w.ends_with("obb")) {
        return None;
    }
    let word = |code| s.split(words).any(|w| w == code);
    Some(if word("sbb") || word("cff") || word("ffs") || s.contains("schweizerische bundesbahnen") {
        "SBBP"
    } else if word("bls") {
        "BLSP"
    } else if word("sob") || s.contains("südostbahn") || s.contains("sudostbahn") {
        "SOB"
    } else if s.contains("thurbo") {
        "THURBO"
    } else if word("rhb") || s.contains("rhätische") || s.contains("rhatische") {
        "RhB"
    } else if word("zb") || s.contains("zentralbahn") {
        "ZB"
    } else if word("tpf") || s.contains("fribourgeois") {
        "TPF"
    } else if word("trn") || s.contains("transn") {
        "TRN"
    } else if word("mbc") || s.contains("morges-bière") || s.contains("morges-biere") {
        "MBC"
    } else if word("szu") || s.contains("sihltal") {
        "SZU"
    } else if word("vdbb") || s.contains("dampfbahn bern") {
        "VDBB"
    } else {
        return None;
    })
}

pub(crate) fn sectors(text: &str) -> Vec<String> {
    let text: String = text.to_uppercase().chars().filter(|c| !c.is_whitespace()).collect();
    let mut out = BTreeSet::new();
    if text != "N/A" {
        for part in text.split(',') {
            match part.chars().collect::<Vec<_>>()[..] {
                [a, '-' | '–', b] if a.is_ascii_uppercase() && b.is_ascii_uppercase() => {
                    out.extend(a.min(b)..=a.max(b))
                }
                _ => out.extend(part.chars().filter(char::is_ascii_uppercase)),
            }
        }
    }
    out.into_iter().map(|c| c.to_string()).collect()
}

fn destination(text: &str) -> String {
    let mut parts: Vec<_> = text.split_whitespace().collect();
    if parts.len() > 1 && matches!(parts.last(), Some(&"(I)" | &"(D)" | &"(F)" | &"(A)")) {
        parts.pop();
    }
    parts.join(" ").nfc().collect::<String>().to_lowercase()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Leg {
    rail: bool,
    stay: bool,
    from: String,
    to: String,
    station: String,
    headsign: String,
}

fn split(legs: &[Leg]) -> Value {
    for (i, pair) in legs.windows(2).enumerate() {
        let (a, b) = (&pair[0], &pair[1]);
        if !a.rail || !b.rail || !b.stay || b.from.is_empty() || b.from != a.to || b.station.is_empty() {
            continue;
        }
        let mut parts = BTreeSet::new();
        if a.headsign.split('|').map(destination).all(|s| !s.is_empty() && parts.insert(s))
            && parts.len() > 1
            && parts.contains(&destination(&b.headsign))
        {
            return json!({"next":i+1,"at":b.station,"destination":b.headsign.trim()});
        }
    }
    Value::Null
}

#[derive(Default, Deserialize, Serialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Kind {
    Coach,
    Loco,
    Restaurant,
    Sleeper,
    Luggage,
    #[default]
    Other,
}

pub(crate) const COACH_M: f64 = 26.5;
fn length(kind: Kind, metres: f64) -> f64 {
    if metres > 8. && metres < 40. {
        metres
    } else if kind == Kind::Loco {
        18.5
    } else {
        COACH_M
    }
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Coach {
    id: String,
    pos: i64,
    number: Option<i64>,
    sectors: Vec<String>,
    cls: Option<u8>,
    kind: Kind,
    len: f64,
    closed: bool,
    declassed: bool,
    wheelchair: bool,
    bike: bool,
    stroller: bool,
    family: bool,
    business: bool,
    low_floor: bool,
    goes_to: Option<String>,
    reaches: Option<bool>,
}

impl Coach {
    pub(crate) fn id(&self) -> &str {
        &self.id
    }
    fn open(&self) -> bool {
        !self.closed && matches!(self.kind, Kind::Coach | Kind::Sleeper)
    }
}

fn class(first: bool, second: bool) -> Option<u8> {
    match (first, second) {
        (true, true) => Some(12),
        (true, false) => Some(1),
        (false, true) => Some(2),
        _ => None,
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Vehicle {
    position: u32,
    number: Option<u32>,
    type_code: String,
    evn: String,
    stops: Vec<Stop>,
    from_uic: String,
    to_uic: String,
    length_m: Option<f64>,
    seats_first: u32,
    seats_second: u32,
    restaurant_places: u32,
    beds: u32,
    bike_platform: bool,
    bike_hooks: u32,
    low_floor: bool,
    closed: bool,
    status: String,
    wheelchair_spaces: u32,
    wheelchair: bool,
    bike: bool,
    stroller: bool,
    family: bool,
    business: bool,
    short_kind: String,
}

impl Vehicle {
    fn kind(&self) -> (Kind, Option<u8>) {
        use Kind::*;
        if !self.short_kind.is_empty() {
            return match self.short_kind.as_str() {
                "1" => (Coach, Some(1)),
                "2" | "FA" => (Coach, Some(2)),
                "12" => (Coach, Some(12)),
                "CC" => (Sleeper, Some(2)),
                "WL" => (Sleeper, None),
                "WR" => (Restaurant, None),
                "W1" => (Restaurant, Some(1)),
                "W2" => (Restaurant, Some(2)),
                "LK" => (Loco, None),
                "D" => (Luggage, None),
                _ => (Other, None),
            };
        }
        let seats = u64::from(self.seats_first) + u64::from(self.seats_second);
        let prefix = self
            .type_code
            .split(|c: char| c == '_' || c.is_ascii_digit() || c.is_whitespace())
            .next()
            .unwrap_or_default()
            .to_ascii_lowercase();
        let kind = if self.restaurant_places > 0 && u64::from(self.restaurant_places) >= seats {
            Restaurant
        } else if self.beds > 0 {
            Sleeper
        } else if seats > 0 {
            Coach
        } else if matches!(
            prefix.as_str(),
            "re" | "ae" | "ee" | "am" | "bm" | "tm" | "aem" | "eem" | "rem" | "be" | "ge" | "hge" | "gem"
        ) {
            Loco
        } else if self.type_code.starts_with('D') {
            Luggage
        } else {
            Other
        };
        (kind, class(self.seats_first > 0, self.seats_second > 0))
    }
    fn part(&self) -> (&str, &str, &str) {
        (&self.evn, &self.from_uic, &self.to_uic)
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Goal {
    from_position: Option<i64>,
    to_position: Option<i64>,
    destination: Option<String>,
}
fn goal(goals: &[Goal], pos: i64) -> Option<&Goal> {
    if goals.len() < 2 {
        return None;
    }
    goals.iter().find(|g| g.from_position.unwrap_or_default() <= pos && pos <= g.to_position.unwrap_or_default())
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
struct Stop {
    uic: String,
    goals: Vec<Goal>,
    sectors: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Formation {
    stops: Vec<Stop>,
    vehicles: Vec<Vehicle>,
}

#[derive(Deserialize)]
pub struct At {
    #[serde(flatten)]
    call: Call,
    formation: Formation,
}
impl At {
    fn answer(&self) -> Value {
        let list = self.call.coaches(&self.formation);
        if list.is_empty() {
            return Value::Null;
        }
        let sectors: BTreeSet<_> = list.iter().flat_map(|c| &c.sectors).collect();
        json!({"coaches":list,"sectors":sectors})
    }
}

/// Where a train is boarded for a stop, or left.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Call {
    pub(crate) uic: String,
    pub(crate) to_uic: Option<String>,
    #[serde(default)]
    pub(crate) arriving: bool,
    pub(crate) section: Option<String>,
}

impl Call {
    /// The coaches in their order there, with the sectors they stand in.
    pub(crate) fn coaches(&self, formation: &Formation) -> Vec<Coach> {
        let mut list = self.engine_coaches(formation);
        // When the feed omits an intermediate stop, the whole train's reach is unknown.
        if !list.iter().any(|c| c.reaches == Some(true)) {
            for c in &mut list {
                c.reaches = None;
            }
        }
        if let Some(section) = &self.section {
            let key = destination(section);
            for c in &mut list {
                c.reaches =
                    Some(c.reaches != Some(false) && c.goes_to.as_deref().is_some_and(|s| destination(s) == key));
            }
        }
        list.sort_by_key(|c| c.pos);
        list
    }

    fn engine_coaches(&self, f: &Formation) -> Vec<Coach> {
        let here = |u: &str| !u.is_empty() && u == self.uic;
        let order: BTreeMap<_, _> = f.stops.iter().enumerate().map(|(i, s)| (s.uic.as_str(), i)).collect();
        let goals = f.stops.iter().find(|s| here(&s.uic)).map_or(&[][..], |s| s.goals.as_slice());
        let within = |v: &Vehicle, u: &str| {
            order.get(u).is_none_or(|i| {
                order.get(v.from_uic.as_str()).is_none_or(|a| a <= i)
                    && order.get(v.to_uic.as_str()).is_none_or(|b| i <= b)
            })
        };
        // Some multiple units repeat the same EVN on every coach. Use type and occurrence within the run.
        let mut positions = BTreeMap::new();
        let mut units = BTreeSet::new();
        let mut by_type = BTreeMap::new();
        let mut candidates = vec![];
        for v in &f.vehicles {
            if !v.evn.is_empty() {
                if positions.insert(v.part(), v.position).is_some_and(|p| p != v.position) {
                    units.insert(&v.evn);
                }
                by_type.entry((v.part(), &v.type_code)).or_insert_with(Vec::new).push(v.position);
            }
            if let Some(s) = v.stops.iter().find(|s| here(&s.uic)) {
                if within(v, &self.uic) {
                    candidates.push((v, s));
                }
            }
        }
        for ps in by_type.values_mut() {
            ps.sort_unstable();
        }
        let turns = |v: &Vehicle| here(if self.arriving { &v.from_uic } else { &v.to_uic });
        if candidates.iter().any(|(v, _)| !turns(v)) {
            candidates.retain(|(v, _)| !turns(v));
        }
        candidates.sort_by_key(|(v, _)| !here(if self.arriving { &v.to_uic } else { &v.from_uic }));
        let mut seen = BTreeSet::new();
        candidates
            .into_iter()
            .filter_map(|(v, stop)| {
                let pos = i64::from(v.position);
                let number = v.number.filter(|&n| n > 0).map(i64::from);
                let evn = if v.evn.is_empty() {
                    number.filter(|_| !v.short_kind.is_empty()).map(|n| format!("no:{n}"))
                } else if units.contains(&v.evn) {
                    let n = by_type[&(v.part(), &v.type_code)].partition_point(|&p| p < v.position);
                    let suffix = if n > 0 { format!("#{n}") } else { String::new() };
                    Some(format!("{}/{}{suffix}", v.evn, v.type_code))
                } else {
                    Some(v.evn.clone())
                };
                let id = evn.clone().unwrap_or_else(|| format!("pos:{pos}"));
                if !seen.insert((evn.is_some(), id.clone())) {
                    return None;
                }
                let (kind, cls) = v.kind();
                Some(Coach {
                    id,
                    pos,
                    number,
                    kind,
                    cls,
                    sectors: sectors(&stop.sectors),
                    len: length(kind, v.length_m.unwrap_or_default()),
                    closed: v.closed || v.status.starts_with("Geschlossen"),
                    declassed: v.status.contains("Deklassiert"),
                    wheelchair: v.wheelchair || v.wheelchair_spaces > 0,
                    bike: v.bike || v.bike_platform || v.bike_hooks > 0,
                    stroller: v.stroller,
                    family: v.family,
                    business: v.business,
                    low_floor: v.low_floor,
                    goes_to: goal(goals, pos).and_then(|g| g.destination.clone()).filter(|s| !s.is_empty()),
                    reaches: self
                        .to_uic
                        .as_deref()
                        .map(|u| !u.is_empty() && v.stops.iter().any(|s| s.uic == u) && within(v, u)),
                })
            })
            .collect()
    }
}

fn exclusive(coaches: &[Coach]) -> BTreeSet<&String> {
    let mut ours = BTreeSet::new();
    let mut other = BTreeSet::new();
    for c in coaches {
        if c.sectors.is_empty() {
            return BTreeSet::new();
        }
        if c.reaches != Some(true) {
            other.extend(&c.sectors);
        } else if c.open() {
            ours.extend(&c.sectors);
        }
    }
    ours.retain(|s| !other.contains(s));
    ours
}

/// Why no coach is known to be right: which part of the train goes on, none of your class or with wheelchair spaces, no
/// way to any, or none that is still in the train where you get off.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, PartialEq, Debug, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Missing {
    Portion,
    Class,
    Wheelchair,
    Unreachable,
    Unmatched,
}

/// The coaches with a place for you, or why there is none.
fn fitting(coaches: &[Coach], cls: u8, wheelchair: bool) -> Result<Vec<usize>, Missing> {
    let mut pool: Vec<_> = coaches.iter().enumerate().filter(|(_, c)| c.open() && !c.sectors.is_empty()).collect();
    if pool.iter().any(|(_, c)| c.reaches == Some(true)) {
        pool.retain(|(_, c)| c.reaches == Some(true));
    } else if coaches.iter().any(|c| c.reaches == Some(false))
        || coaches.iter().filter_map(|c| c.goes_to.as_deref()).collect::<BTreeSet<_>>().len() > 1
    {
        return Err(Missing::Portion);
    }
    pool.retain(|(_, c)| c.cls == Some(cls) || c.cls == Some(12) || (cls == 2 && c.declassed));
    if pool.is_empty() {
        return Err(Missing::Class);
    }
    if wheelchair {
        pool.retain(|(_, c)| c.wheelchair);
        if pool.is_empty() {
            return Err(Missing::Wheelchair);
        }
    }
    Ok(pool.into_iter().map(|(i, _)| i).collect())
}

/// A coach with a place for you: its index where you get on, and where you get off if its order there is known.
pub(crate) struct Fit {
    pub id: String,
    pub on: usize,
    pub off: Option<usize>,
}
pub(crate) fn fits(on: &[Coach], off: Option<&[Coach]>, cls: u8, wheelchair: bool) -> Result<Vec<Fit>, Missing> {
    let fit = |i: usize| {
        let id = &on[i].id;
        let off = off.map(|list| list.iter().position(|c| c.id == *id));
        // (a coach that is not in the train any more where you get off)
        (off != Some(None)).then(|| Fit { id: id.clone(), on: i, off: off.flatten() })
    };
    let all: Vec<_> = fitting(on, cls, wheelchair)?.into_iter().filter_map(fit).collect();
    if all.is_empty() {
        return Err(Missing::Unmatched);
    }
    Ok(all)
}

/// The coaches one can get on by at all, where none was found to have a place for you. Nothing where they could lead into the wrong part of a train.
pub(crate) fn boardable(coaches: &[Coach], section: bool, missing: Option<Missing>) -> Option<Vec<usize>> {
    let known = coaches.iter().any(|c| c.reaches == Some(true));
    if section && !known || matches!(missing, Some(Missing::Portion | Missing::Unmatched)) {
        return None;
    }
    let ok = |c: &Coach| c.open() && if known { c.reaches == Some(true) } else { c.reaches != Some(false) };
    Some((0..coaches.len()).filter(|&i| ok(&coaches[i])).collect())
}
pub(crate) fn sectors_of(coaches: &[Coach]) -> bool {
    coaches.iter().any(|c| !c.sectors.is_empty())
}

// Station geometry (berth.rs reads it from the open station).
#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq)]
pub(crate) struct Point(pub f64, pub f64);
impl std::ops::Sub for Point {
    type Output = Self;
    fn sub(self, p: Self) -> Self {
        Self(self.0 - p.0, self.1 - p.1)
    }
}
impl std::ops::Add for Point {
    type Output = Self;
    fn add(self, p: Self) -> Self {
        Self(self.0 + p.0, self.1 + p.1)
    }
}
impl std::ops::Mul<f64> for Point {
    type Output = Self;
    fn mul(self, k: f64) -> Self {
        Self(self.0 * k, self.1 * k)
    }
}
impl Point {
    fn dot(self, p: Self) -> f64 {
        self.0 * p.0 + self.1 * p.1
    }
    fn len(self) -> f64 {
        self.0.hypot(self.1)
    }
    fn unit(self) -> Self {
        self * (1. / self.len().max(1e-9))
    }
    fn normal(self) -> Self {
        Self(-self.1, self.0)
    }
}

struct Track {
    key: String,
    level: f64,
    kind: Option<String>,
    line: Vec<Point>,
}
struct Span {
    key: String,
    name: String,
    a: Point,
    b: Point,
    line: Vec<Point>,
}
struct Mark {
    key: String,
    name: String,
    xy: Point,
}
struct Platform<'a> {
    key: String,
    level: f64,
    tracks: &'a [Track],
    spans: Vec<&'a Span>,
    marks: Vec<&'a Mark>,
    stop: Option<Point>,
    nodes: &'a [Point],
    coaches: Vec<Coach>,
    sectors: Vec<String>,
    /// Any part of the platform will do for a train without coaches.
    whole: bool,
    approx: bool,
    around: Option<Point>,
    max_len: Option<f64>,
}
struct Near {
    d: f64,
    q: Point,
    i: usize,
    end: bool,
}
fn near(line: &[Point], p: Point) -> Near {
    let mut best = Near { d: f64::INFINITY, q: line[0], i: 0, end: false };
    for (i, w) in line.windows(2).enumerate() {
        let delta = w[1] - w[0];
        let t = (p - w[0]).dot(delta) / delta.dot(delta).max(1e-9);
        let q = w[0] + delta * t.clamp(0., 1.);
        let d = (p - q).len();
        if d < best.d {
            best = Near { d, q, i, end: (i == 0 && t < 0.) || (i + 2 == line.len() && t > 1.) };
        }
    }
    best
}
fn along(line: &[Point], acc: &[f64], p: Point) -> f64 {
    let n = near(line, p);
    acc[n.i] + (n.q - line[n.i]).len()
}
fn lengths(line: &[Point]) -> Vec<f64> {
    let mut acc = vec![0.];
    for (i, w) in line.windows(2).enumerate() {
        acc.push(acc[i] + (w[1] - w[0]).len());
    }
    acc
}
fn at(line: &[Point], acc: &[f64], off: &[Point], s: f64) -> Point {
    let i = crate::geo::seg_at(acc, s) - 1;
    let t = (s - acc[i]) / (acc[i + 1] - acc[i]).max(1e-9);
    let p = line[i] + (line[i + 1] - line[i]) * t;
    if off.is_empty() {
        p
    } else {
        p + off[i] + (off[i + 1] - off[i]) * t.clamp(0., 1.)
    }
}
struct Sector {
    name: String,
    s0: f64,
    s1: f64,
}
struct Edge {
    points: Vec<Point>,
    sectors: Vec<Sector>,
    approx: bool,
}
use kante_ways::identity::sector_key;

impl Edge {
    fn new(points: Vec<Point>, sectors: Vec<Sector>, approx: bool) -> Option<Self> {
        let points: Vec<_> = points
            .iter()
            .enumerate()
            .filter_map(|(i, &p)| (i == 0 || (p - points[i - 1]).len() > 0.05).then_some(p))
            .collect();
        (points.len() >= 2).then_some(Self { points, sectors, approx })
    }
    fn range(&self, names: &[String]) -> Option<(f64, f64)> {
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        for s in &self.sectors {
            if self.approx || names.iter().any(|n| sector_key(n) == sector_key(&s.name)) {
                lo = lo.min(s.s0);
                hi = hi.max(s.s1);
            }
        }
        (lo <= hi).then_some((lo, hi))
    }
}
const NEAR: f64 = 14.;
impl Platform<'_> {
    fn tagged(&self, t: &Track) -> bool {
        !t.key.is_empty() && t.key == self.key
    }
    fn tracks(&self, same_level: bool) -> impl Iterator<Item = &Track> {
        self.tracks.iter().filter(move |t| {
            t.kind.as_deref() != Some("tram") && (!same_level || (t.level + 0.5).floor() == (self.level + 0.5).floor())
        })
    }
    fn closest(&self, p: Point, on_platform: bool) -> Option<(&Track, Near)> {
        let tagged = self.tracks(on_platform).any(|t| self.tagged(t));
        let choose = |only_tagged: bool, limit: f64| {
            self.tracks(on_platform)
                .filter(|t| !only_tagged || self.tagged(t))
                .map(|t| (t, near(&t.line, p)))
                .filter(|(_, n)| n.d < limit)
                .min_by(|a, b| a.1.d.total_cmp(&b.1.d))
        };
        if on_platform {
            choose(tagged, 2. * NEAR)
        } else {
            choose(true, 2. * NEAR).or_else(|| choose(false, NEAR))
        }
    }
    fn edge(&self) -> Option<Edge> {
        if !self.spans.is_empty() {
            let mut rest = self.spans.clone();
            let mut next = rest
                .iter()
                .position(|s| {
                    !rest.iter().any(|o| (o.a != s.a || o.b != s.b || o.name != s.name) && (o.b - s.a).len() < 1.)
                })
                .or(Some(0));
            let mut chain = vec![];
            while let Some(i) = next {
                let s = rest.remove(i);
                chain.push(s);
                next = rest.iter().position(|o| (o.a - s.b).len() < 1.);
            }
            let mut points: Vec<Point> = vec![];
            let mut sectors = vec![];
            let mut s = 0.;
            for span in chain.into_iter().chain(rest) {
                let ends = [span.a, span.b];
                let line = if span.line.len() >= 2 { &span.line[..] } else { &ends };
                if let Some(&p) = points.last() {
                    s += (line[0] - p).len();
                }
                let s0 = s;
                for pair in line.windows(2) {
                    s += (pair[1] - pair[0]).len();
                }
                points.extend_from_slice(line);
                sectors.push(Sector { name: span.name.clone(), s0, s1: s });
            }
            return Edge::new(points, sectors, false);
        }
        if let [m] = &self.marks[..] {
            let (track, n) = self.closest(m.xy, false)?;
            let half = (track.line[n.i + 1] - track.line[n.i]).unit() * 25.;
            return Edge::new(
                vec![m.xy - half, m.xy + half],
                vec![Sector { name: m.name.clone(), s0: 0., s1: 50. }],
                false,
            );
        }
        let mut marks = self.marks.clone();
        let mid = marks.iter().fold(Point::default(), |p, m| p + m.xy) * (1. / marks.len().max(1) as f64);
        let end = marks.iter().min_by(|a, b| (b.xy - mid).len().total_cmp(&(a.xy - mid).len()))?.xy;
        marks.sort_by(|a, b| (a.xy - end).len().total_cmp(&(b.xy - end).len()));
        let n = marks.len();
        let mut points = vec![marks[0].xy + (marks[0].xy - marks[1].xy) * 0.5];
        points.extend(marks.iter().map(|m| m.xy));
        points.push(marks[n - 1].xy + (marks[n - 1].xy - marks[n - 2].xy) * 0.5);
        let acc = lengths(&points);
        let sectors = marks
            .iter()
            .enumerate()
            .map(|(i, m)| Sector {
                name: m.name.clone(),
                s0: if i == 0 { 0. } else { (acc[i] + acc[i + 1]) / 2. },
                s1: if i + 1 == n { acc[i + 2] } else { (acc[i + 1] + acc[i + 2]) / 2. },
            })
            .collect();
        Edge::new(points, sectors, false)
    }
    // Without sectors, a train can be drawn on the track beside the walkway. Never route to it.
    fn approximate(&self) -> Option<Edge> {
        if !self.approx || self.nodes.len() < 2 {
            return None;
        }
        let line = &self.closest(self.stop?, true)?.0.line;
        let acc = lengths(line);
        let (mut lo, mut hi) = (f64::INFINITY, f64::NEG_INFINITY);
        for &node in self.nodes {
            let s = along(line, &acc, node);
            lo = lo.min(s);
            hi = hi.max(s);
        }
        if hi - lo < 20. {
            return None;
        }
        let mut points = vec![at(line, &acc, &[], lo)];
        points.extend(line.iter().zip(&acc).filter_map(|(&p, &s)| (s > lo && s < hi).then_some(p)));
        points.push(at(line, &acc, &[], hi));
        Edge::new(points, vec![Sector { name: String::new(), s0: 0., s1: hi - lo }], true)
    }

    fn layout(&self) -> Option<Value> {
        let edge = self.edge().or_else(|| self.approximate())?;
        let line = &edge.points;
        let acc = lengths(line);
        let tracks: Vec<_> = self
            .tracks(true)
            .map(|t| (t, line.iter().map(|&p| near(&t.line, p).d).fold(f64::INFINITY, f64::min)))
            .collect();
        let mut used: Vec<_> =
            tracks.iter().filter_map(|&(t, d)| (self.tagged(t) && d < NEAR * 2.).then_some(t)).collect();
        if used.is_empty() {
            if let Some(&(t, _)) = tracks.iter().filter(|(_, d)| *d < NEAR).min_by(|a, b| a.1.total_cmp(&b.1)) {
                used.push(t);
            }
        }
        let narrow = used.iter().any(|t| t.kind.as_deref() == Some("narrow_gauge"));
        let offsets: Vec<_> = line
            .iter()
            .enumerate()
            .map(|(i, &p)| {
                let best = used.iter().map(|t| near(&t.line, p)).min_by(|a, b| a.d.total_cmp(&b.d))?;
                if best.end || best.d > NEAR * 2. {
                    return None;
                }
                let n = (line[(i + 1).min(line.len() - 1)] - line[i.saturating_sub(1)]).unit().normal();
                Some(n * (best.q - p).dot(n))
            })
            .collect();
        let count = offsets.iter().flatten().count();
        let mean = offsets.iter().flatten().fold(Point::default(), |a, &b| a + b) * (1. / count.max(1) as f64);
        let off: Vec<_> = offsets.into_iter().map(|o| o.unwrap_or(mean)).collect();
        let side = if mean.len() > 0.3 {
            mean.unit() * -1.
        } else {
            let k = crate::geo::seg_at(&acc, acc.last()? / 2.);
            (line[k] - line[k - 1]).unit().normal()
        };
        let point = |s| at(line, &acc, &off, s);
        let sectors: Vec<_> = edge
            .sectors
            .iter()
            .filter(|_| !edge.approx)
            .map(|s| {
                json!({
                    "name": s.name, "s0": s.s0, "s1": s.s1, "a": point(s.s0), "b": point(s.s1),
                    "mid": point((s.s0 + s.s1) / 2.)
                })
            })
            .collect();
        let mut cars = self.cars(&edge, &acc)?;
        cars.sort_by(|a, b| a.1.total_cmp(&b.1));
        let mut placed = Vec::with_capacity(cars.len());
        for (i, &(idx, s0, s1)) in cars.iter().enumerate() {
            let coach = self.coaches.get(idx);
            let kind = coach.map(|c| c.kind);
            let nose_a = i == 0 || kind == Some(Kind::Loco);
            let nose_b = i + 1 == cars.len() || kind == Some(Kind::Loco);
            // A rounded end and a driving cab are distinct for the detailed mesh.
            let cab = matches!(kind, None | Some(Kind::Loco | Kind::Coach | Kind::Other));
            let cab_b = cab
                && nose_b
                && (cars.len() > 1 || kind == Some(Kind::Loco) || coach.is_none_or(|c| c.number.is_none()));
            let mut doors = vec![];
            if !matches!(kind, Some(Kind::Loco | Kind::Luggage | Kind::Other)) {
                let a = if nose_a { 4.4 } else { 2.9 };
                let b = if nose_b { 4.4 } else { 2.9 };
                let positions = if s1 - s0 > a + b + 2. { vec![s0 + a, s1 - b] } else { vec![(s0 + s1) / 2.] };
                for s in positions {
                    let inside = point(s);
                    let sector = edge.sectors.iter().find(|x| !edge.approx && x.s0 <= s && s <= x.s1).map(|x| &x.name);
                    doors.push(json!({"s": s, "inside": inside, "xy": inside + side * 2.6, "sector": sector}));
                }
            }
            placed.push(json!({
                "idx": idx, "s0": s0, "s1": s1, "a": point(s0), "b": point(s1),
                "noseA": nose_a, "noseB": nose_b, "cabA": cab && nose_a, "cabB": cab_b, "doors": doors
            }));
        }
        Some(json!({
            "kind": "train", "level": self.level, "side": side, "sectors": sectors, "cars": placed,
            "guessed": edge.approx || count == 0, "approx": edge.approx, "narrow": narrow
        }))
    }

    fn cars(&self, edge: &Edge, acc: &[f64]) -> Option<Vec<(usize, f64, f64)>> {
        let lo = edge.sectors.first()?.s0;
        let hi = edge.sectors.last()?.s1;
        let mut total = 0.;
        let mut pairs = vec![];
        let mut cars = vec![];
        for (i, c) in self.coaches.iter().enumerate() {
            let start = total;
            total += length(c.kind, c.len);
            if let Some((a, b)) = edge.range(&c.sectors) {
                pairs.push(((start + total) / 2., (a + b) / 2.));
            }
            cars.push((i, start, total));
        }
        if !pairs.is_empty() {
            // Fit both directions to the published sectors, translating the whole consist as one.
            let n = pairs.len() as f64;
            let u = pairs.iter().map(|p| p.0).sum::<f64>() / n;
            let v = pairs.iter().map(|p| p.1).sum::<f64>() / n;
            let cov = pairs.iter().map(|p| (p.0 - u) * (p.1 - v)).sum::<f64>();
            let sign = if cov < 0. { -1. } else { 1. };
            let mut start = if edge.approx { (lo + hi - total) / 2. } else { v - sign * u };
            let end = start + sign * total;
            if total <= hi - lo {
                start += (lo - start.min(end)).max(0.) - (start.max(end) - hi).max(0.);
            }
            for (_, a, b) in &mut cars {
                let (p, q) = (start + sign * *a, start + sign * *b);
                *a = p.min(q);
                *b = p.max(q);
            }
            return Some(cars);
        }
        let Some((mut a, mut b)) = (if self.whole { Some((lo, hi)) } else { edge.range(&self.sectors) }) else {
            return Some(vec![]);
        };
        if edge.approx {
            let mid = (a + b) / 2.;
            let cap = if self.around.is_some() && self.max_len.is_some() { f64::INFINITY } else { 160. };
            let half = ((b - a) / 2. - 6.).clamp(10., cap);
            a = mid - half;
            b = mid + half;
        }
        if let (Some(p), Some(limit)) = (self.around, self.max_len.filter(|&m| m > 0. && m < b - a)) {
            let half = limit / 2.;
            let center = along(&edge.points, acc, p).max(a + half).min(b - half);
            a = center - half;
            b = center + half;
        }
        let n = (((b - a) / COACH_M).round() as usize).max(2);
        if n > 1000 {
            return None;
        }
        let len = (b - a) / n as f64;
        Some((0..n).map(|i| (1000 + i, a + i as f64 * len, a + (i + 1) as f64 * len)).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(question: Value) -> Value {
        let result = crate::answer(&json!({"formation": question}).to_string());
        let mut response: Value = serde_json::from_str(&result).unwrap();
        assert!(response.get("is").is_some(), "{response}");
        response["is"].take()
    }

    #[test]
    fn split_requires_distinct_destinations_and_a_through_ride() {
        let mut legs = json!([
            {"rail":true,"stay":false,"from":"a","to":"b","station":"Bern","headsign":"Zürich HB | Domodossola (I)"},
            {"rail":true,"stay":true,"from":"b","to":"c","station":"Spiez","headsign":" Zu\u{308}rich  HB "}
        ]);
        let read = |legs: &Value| ask(json!({"split":legs}));
        assert_eq!(read(&legs), json!({"next":1,"at":"Spiez","destination":"Zu\u{308}rich  HB"}));
        legs[1]["stay"] = json!(false);
        assert_eq!(read(&legs), Value::Null);
        legs[1]["stay"] = json!(true);
        legs[1]["headsign"] = json!("Domodossola");
        assert_eq!(read(&legs)["next"], 1);
        legs[0]["headsign"] = json!("Domodossola | Domodossola (I)");
        assert_eq!(read(&legs), Value::Null);
    }

    #[test]
    fn turn_and_unit_identity_survive_reordering() {
        let vehicles = json!([
            {"position":2,"evn":"unit","typeCode":"B","toUic":"x","stops":[{"uic":"x","sectors":"A"}]},
            {"position":1,"evn":"unit","typeCode":"B","toUic":"x","stops":[{"uic":"x","sectors":"B"}]},
            {"position":3,"evn":"unit","typeCode":"B","fromUic":"x","stops":[{"uic":"x","sectors":"D"}]},
            {"position":2,"evn":"unit","typeCode":"B","fromUic":"x","stops":[{"uic":"x","sectors":"C"}]},
            {"position":2,"evn":"unit","typeCode":"B","fromUic":"x","stops":[{"uic":"x","sectors":"C"}]}
        ]);
        let at = |arriving| ask(json!({"at":{"formation":{"vehicles":vehicles},"uic":"x","arriving":arriving}}));
        let a = at(true);
        assert_eq!(a["sectors"], json!(["A", "B"]));
        assert_eq!(a["coaches"][0]["id"], "unit/B");
        assert_eq!(a["coaches"][1]["id"], "unit/B#1");
        let b = at(false);
        assert_eq!(b["sectors"], json!(["C", "D"]));
        assert_eq!(b["coaches"].as_array().unwrap().len(), 2);
        assert_eq!(b["coaches"][0]["id"], "unit/B");
    }

    #[test]
    fn through_coach_must_reach_the_stop_within_its_run() {
        let at = ask(json!({"at":{"uic":"a","toUic":"c","formation":{
            "stops":[{"uic":"a"},{"uic":"b"},{"uic":"c"}],
            "vehicles":[
                {"position":1,"shortKind":"2","number":2,"toUic":"b","stops":[{"uic":"a","sectors":"A"},{"uic":"c"}]},
                {"position":2,"shortKind":"1","number":3,"status":"Deklassiert","wheelchairSpaces":1,
                 "stops":[{"uic":"a","sectors":"C–B"},{"uic":"c"}]},
                {"position":3,"seatsFirst":4294967295u32,"seatsSecond":4,"restaurantPlaces":9,
                 "lengthM":40,"stops":[{"uic":"a","sectors":"D"}]}
            ]
        }}}));
        let cars = &at["coaches"];
        assert_eq!(cars[0]["reaches"], false);
        assert_eq!(cars[2]["kind"], "coach");
        assert_eq!(cars[2]["len"], 26.5);
        assert_eq!(
            ask(json!({"picks":{"coaches":cars,"cls":2,"wheelchair":true}})),
            json!({"picks":[1],"missing":null})
        );
        let cars: Vec<Coach> = serde_json::from_value(cars.clone()).unwrap();
        let off = [cars[1].clone(), cars[0].clone()];
        let fit = fits(&cars, Some(&off), 2, true).ok().unwrap();
        assert_eq!((fit.len(), fit[0].on, fit[0].off, fit[0].id.as_str()), (1, 1, Some(0), "no:3"));
        assert_eq!(fits(&cars, Some(&[]), 2, false).err(), Some(Missing::Unmatched));
    }

    #[test]
    fn trip_split_excludes_straddling_sectors_and_unknown_branches() {
        let formation = json!({"stops":[{"uic":"12","goals":[
            {"fromPosition":1,"toPosition":1,"destination":"Chur"},
            {"fromPosition":2,"toPosition":2,"destination":"Brig"}]}, {"uic":"13"}],
            "vehicles":[
            {"position":1,"evn":"3","seatsSecond":5,"stops":[{"uic":"12","sectors":"AB"},{"uic":"13"}]},
            {"position":2,"evn":"4","seatsSecond":6,"bike":true,"stops":[{"uic":"12","sectors":"B,C"},{"uic":"13"}]}]});
        let at = |section: &str| ask(json!({"at":{"uic":"12","toUic":"13","section":section,"formation":formation}}));
        let known = at("Brig (I)");
        assert_eq!(known["coaches"][1]["bike"], true);
        assert_eq!(ask(json!({"section":known["coaches"]})), json!(["C"]));
        let unknown = at("Basel");
        assert_eq!(
            ask(json!({"picks":{"coaches":unknown["coaches"],"cls":2,"wheelchair":false}}))["missing"],
            "portion"
        );
        let coaches = |at: &Value| serde_json::from_value::<Vec<Coach>>(at["coaches"].clone()).unwrap();
        assert_eq!(boardable(&coaches(&unknown), true, None), None);
        assert_eq!(boardable(&coaches(&known), true, Some(Missing::Class)), Some(vec![1]));
    }

    #[test]
    fn current_operator_and_sector_contract() {
        assert_eq!(ask(json!({"evu":"OeBB"})), "OeBB");
        assert_eq!(ask(json!({"evu":"ÖBB / SBB"})), Value::Null);
        assert_eq!(ask(json!({"sectors":"d–b,AB"})), json!(["A", "B", "C", "D"]));
        for retired in [json!({"published":{"at":0}}), json!({"merge":{}}), json!({"at":{"uic":"12","trip":[]}})] {
            assert!(serde_json::from_value::<Question>(retired).is_err());
        }
    }
}
