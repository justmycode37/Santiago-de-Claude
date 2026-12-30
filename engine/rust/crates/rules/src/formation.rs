//! Train formation at a stop, the portion to board and the position of its coaches on a platform.
//! Adapters supply timetable identifiers, local station geometry in metres and walk costs.
mod fleet;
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
    Picks { coaches: Vec<Coach>, cls: u8, wheelchair: bool, alight: Option<Vec<String>> },
    Layout(Platform),
    Pick(Vec<Candidate>),
    Walk(Vec<Option<Walk>>),
    Chain(Chain),
    Nearest { coaches: Option<Vec<Coach>>, section: bool, missing: Option<String> },
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Fleet(q) => q.answer(),
            Self::Evu(name) => json!(evu(&name)),
            Self::Sectors(text) => json!(sectors(&text)),
            Self::Destination(text) => json!(destination(&text)),
            Self::Split(legs) => split(&legs),
            Self::At(at) => at.coaches(),
            Self::Section(coaches) => json!(exclusive(&coaches)),
            Self::Picks { coaches, cls, wheelchair, alight } => picks(&coaches, cls, wheelchair, alight.as_deref()),
            Self::Layout(model) => model.layout().unwrap_or(Value::Null),
            Self::Pick(candidates) => json!(pick(&candidates)),
            Self::Walk(walks) => {
                let best = walks
                    .iter()
                    .enumerate()
                    .filter_map(|(i, w)| {
                        let w = w.as_ref()?;
                        Some((i, w.seconds + if w.relaxed { 100_000. } else { 0. }))
                    })
                    .min_by(|a, b| a.1.total_cmp(&b.1));
                best.map_or(Value::Null, |(i, rank)| json!({"index":i,"rank":rank}))
            }
            Self::Chain(chain) => json!(chain.path()),
            Self::Nearest { coaches, section, missing } => {
                let list = coaches.as_deref().unwrap_or_default();
                let known = list.iter().any(|c| c.reaches == Some(true));
                if (section && !known)
                    || (coaches.is_some() && matches!(missing.as_deref(), Some("portion" | "unmatched")))
                {
                    return Value::Null;
                }
                let indices: Vec<_> = list
                    .iter()
                    .enumerate()
                    .filter_map(|(i, c)| {
                        (c.open() && c.reaches != Some(false) && (!known || c.reaches == Some(true))).then_some(i)
                    })
                    .collect();
                json!({"indices":indices, "maxLen":4. * COACH_M})
            }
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

fn sectors(text: &str) -> Vec<String> {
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

const COACH_M: f64 = 26.5;
fn length(kind: Kind, metres: f64) -> f64 {
    if metres > 8. && metres < 40. {
        metres
    } else if kind == Kind::Loco {
        18.5
    } else {
        COACH_M
    }
}

#[derive(Default, Deserialize, Serialize)]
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

#[derive(Default, Deserialize)]
#[serde(default)]
struct Stop {
    uic: String,
    goals: Vec<Goal>,
    sectors: String,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Formation {
    stops: Vec<Stop>,
    vehicles: Vec<Vehicle>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct At {
    uic: String,
    to_uic: Option<String>,
    #[serde(default)]
    arriving: bool,
    section: Option<String>,
    formation: Formation,
}

impl At {
    fn coaches(&self) -> Value {
        let mut list = self.engine_coaches(&self.formation);
        if list.is_empty() {
            return Value::Null;
        }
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
        let sectors: BTreeSet<_> = list.iter().flat_map(|c| &c.sectors).collect();
        json!({"coaches":list,"sectors":sectors})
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

fn picks(coaches: &[Coach], cls: u8, wheelchair: bool, alight: Option<&[String]>) -> Value {
    let missing = |s| json!({"picks":[],"missing":s,"matches":[]});
    let mut pool: Vec<_> = coaches.iter().enumerate().filter(|(_, c)| c.open() && !c.sectors.is_empty()).collect();
    if pool.iter().any(|(_, c)| c.reaches == Some(true)) {
        pool.retain(|(_, c)| c.reaches == Some(true));
    } else if coaches.iter().any(|c| c.reaches == Some(false))
        || coaches.iter().filter_map(|c| c.goes_to.as_deref()).collect::<BTreeSet<_>>().len() > 1
    {
        return missing("portion");
    }
    pool.retain(|(_, c)| c.cls == Some(cls) || c.cls == Some(12) || (cls == 2 && c.declassed));
    if pool.is_empty() {
        return missing("class");
    }
    if wheelchair {
        pool.retain(|(_, c)| c.wheelchair);
        if pool.is_empty() {
            return missing("wheelchair");
        }
    }
    let matches: Vec<_> = pool
        .iter()
        .filter_map(|(i, c)| {
            let ia = match alight {
                Some(ids) => ids.iter().position(|id| *id == c.id)? as i64,
                None => -1,
            };
            Some(json!({"i":i,"ia":ia,"id":c.id}))
        })
        .collect();
    if matches.is_empty() {
        return missing("unmatched");
    }
    json!({"picks":pool.iter().map(|(i,_)|i).collect::<Vec<_>>(), "missing":null, "matches":matches})
}

// A missing side has no cost. A missing walk on a measured side is unreachable.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Candidate {
    id: String,
    in_s: Option<f64>,
    out_s: Option<f64>,
}
fn pick(candidates: &[Candidate]) -> Option<&str> {
    let weigh_in = candidates.iter().any(|c| c.in_s.is_some());
    let weigh_out = candidates.iter().any(|c| c.out_s.is_some());
    let mut best = None;
    let (mut cost, mut walk_in) = (f64::INFINITY, f64::INFINITY);
    for c in candidates {
        let (a, b) = (c.in_s.unwrap_or_default(), c.out_s.unwrap_or_default());
        // Negative values encode an infinite walk, which JSON cannot represent.
        if (weigh_in && c.in_s.is_none()) || (weigh_out && c.out_s.is_none()) || a < 0. || b < 0. {
            continue;
        }
        if a + b < cost - 0.5 || ((a + b - cost).abs() <= 0.5 && a < walk_in) {
            best = Some(c.id.as_str());
            cost = a + b;
            walk_in = a;
        }
    }
    best
}

#[derive(Deserialize)]
pub struct Walk {
    seconds: f64,
    relaxed: bool,
}

type Costs = Vec<Option<f64>>;
#[derive(Deserialize)]
pub struct Chain {
    counts: Vec<usize>,
    first: Option<Costs>,
    last: Option<Costs>,
    changes: Vec<Option<Vec<Costs>>>,
}

impl Chain {
    fn path(&self) -> Option<Vec<usize>> {
        let &first = self.counts.first()?;
        if self.counts.len() != self.changes.len() + 1
            || self.counts.iter().any(|&n| n == 0 || n > 1000)
            || (self.first.is_none() && self.last.is_none() && self.changes.iter().all(Option::is_none))
        {
            return None;
        }
        let cost =
            |side: Option<&Costs>, i: usize| side.map_or(0., |v| v.get(i).copied().flatten().unwrap_or(f64::INFINITY));
        let mut dp: Vec<_> = (0..first).map(|i| cost(self.first.as_ref(), i)).collect();
        let mut previous = vec![];
        for (m, &n) in self.changes.iter().zip(&self.counts[1..]) {
            let mut back = vec![0; n];
            let mut next = vec![f64::INFINITY; n];
            for (i, &c) in dp.iter().enumerate() {
                let row = match m {
                    Some(matrix) => Some(matrix.get(i)?),
                    None => None,
                };
                for j in 0..n {
                    let total = c + cost(row, j);
                    if total < next[j] {
                        next[j] = total;
                        back[j] = i;
                    }
                }
            }
            dp = next;
            previous.push(back);
        }
        let (mut idx, _) = dp
            .iter()
            .enumerate()
            .map(|(i, c)| (i, c + cost(self.last.as_ref(), i)))
            .filter(|(_, c)| c.is_finite())
            .min_by(|a, b| a.1.total_cmp(&b.1))?;
        let mut path = vec![idx];
        for back in previous.iter().rev() {
            idx = back[idx];
            path.push(idx);
        }
        path.reverse();
        Some(path)
    }
}

// Station geometry. Only spans, signs and stop nodes of the requested platform cross the bridge.
#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq)]
struct Point(f64, f64);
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

#[derive(Deserialize)]
struct Track {
    tagged: bool,
    level: f64,
    kind: Option<String>,
    line: Vec<Point>,
}
#[derive(Deserialize)]
struct Span {
    name: String,
    a: Point,
    b: Point,
    line: Option<Vec<Point>>,
}
#[derive(Deserialize)]
struct Mark {
    name: String,
    xy: Point,
}
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Platform {
    level: f64,
    tracks: Vec<Track>,
    spans: Vec<Span>,
    marks: Vec<Mark>,
    stop: Option<Point>,
    nodes: Vec<Point>,
    coaches: Vec<Coach>,
    sectors: Vec<String>,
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
impl Platform {
    fn tracks(&self, same_level: bool) -> impl Iterator<Item = &Track> {
        self.tracks.iter().filter(move |t| {
            t.line.len() >= 2
                && t.kind.as_deref() != Some("tram")
                && (!same_level || (t.level + 0.5).floor() == (self.level + 0.5).floor())
        })
    }
    fn closest(&self, p: Point, on_platform: bool) -> Option<(&Track, Near)> {
        let tagged = self.tracks(on_platform).any(|t| t.tagged);
        let choose = |only_tagged: bool, limit: f64| {
            self.tracks(on_platform)
                .filter(|t| !only_tagged || t.tagged)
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
            let mut rest: Vec<_> = self.spans.iter().collect();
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
                let line = span.line.as_deref().filter(|l| l.len() >= 2).unwrap_or(&ends);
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
        let mut marks: Vec<_> = self.marks.iter().collect();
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
        for &node in &self.nodes {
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
        let mut used: Vec<_> = tracks.iter().filter_map(|&(t, d)| (t.tagged && d < NEAR * 2.).then_some(t)).collect();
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
            "edge": line, "acc": acc, "off": off, "side": side, "sectors": sectors, "cars": placed,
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
        let Some((mut a, mut b)) = edge.range(&self.sectors) else {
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
        let pick = ask(json!({"picks":{"coaches":cars,"cls":2,"wheelchair":true,"alight":["no:3","no:2"]}}));
        assert_eq!(pick["matches"], json!([{"i":1,"ia":0,"id":"no:3"}]));
        assert_eq!(
            ask(json!({"picks":{"coaches":cars,"cls":2,"wheelchair":false,"alight":[]}}))["missing"],
            "unmatched"
        );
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
        assert_eq!(ask(json!({"nearest":{"coaches":unknown["coaches"],"section":true}})), Value::Null);
    }

    #[test]
    fn reversed_train_keeps_coach_indices_and_door_sides() {
        let layout = ask(json!({"layout":{
            "spans":[{"name":"B","a":[50,0],"b":[100,0]},{"name":"A","a":[0,0],"b":[50,0]}],
            "tracks":[{"line":[[-10,2],[110,2]],"level":0,"kind":"narrow_gauge","tagged":true}],
            "coaches":[{"kind":"loco","sectors":["B"]},{"kind":"coach","sectors":["Sektor A"]}]
        }}));
        assert_eq!(layout["narrow"], true);
        assert_eq!(layout["guessed"], false);
        let cars = &layout["cars"];
        assert_eq!(cars[0]["idx"], 1);
        assert_eq!(cars[0]["s1"], cars[1]["s0"]);
        assert_eq!(cars[1]["doors"], json!([]));
        assert_eq!(cars[0]["doors"][0]["sector"], "A");
        assert!(cars[0]["doors"][0]["xy"][1].as_f64().unwrap() < 0.);
    }

    #[test]
    fn drawing_without_sectors_is_bounded_and_never_trusted_for_routing() {
        let platform = json!({"stop":[20,2],"nodes":[[0,2],[500,2]],"tracks":[
            {"tagged":true,"level":0,"line":[[0,0],[500,0]]}
        ]});
        assert!(ask(json!({"layout":platform})).is_null());
        let mut approximate = platform;
        approximate["approx"] = json!(true);
        approximate["around"] = json!([485, 1]);
        approximate["maxLen"] = json!(106);
        let layout = ask(json!({"layout":approximate}));
        assert_eq!(layout["guessed"], true);
        assert_eq!(layout["sectors"], json!([]));
        assert_eq!(layout["cars"][0]["idx"], 1000);
        assert_eq!(layout["cars"][3]["s1"], 494.);
    }

    #[test]
    fn walking_costs_distinguish_unmeasured_and_unreachable() {
        assert_eq!(ask(json!({"pick":[{"id":"a","inS":10,"outS":-1},{"id":"b","inS":20}]})), Value::Null);
        assert_eq!(ask(json!({"pick":[{"id":"a","inS":10,"outS":1},{"id":"b","inS":9,"outS":2.4}]})), "b");
        assert_eq!(ask(json!({"walk":[null,{"seconds":2,"relaxed":true},{"seconds":5,"relaxed":false}]}))["index"], 2);
        assert_eq!(
            ask(json!({"chain":{"counts":[2,2,1],"first":[3,5],"changes":[[[null,11],[1,8]],null]}})),
            json!([1, 0, 0])
        );
        assert!(ask(json!({"chain":{"counts":[1,1],"changes":[[[null]]]}})).is_null());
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
