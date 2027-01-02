//! A journey as the engine planned it, with what was heard of it since: which steps it has and where each lies.
//! When each begins and ends is in `rows`.
use super::pb::{self, Kind as LegKind, StopCall};
use super::*;
use crate::follow::wire::WalkedPiece;
use crate::geo::{decode_at, encode_at, FINE};
use crate::tracking::projection::{Mode, Step as Line};
use crate::tracking::Piece;
use base64::{engine::general_purpose::STANDARD, Engine};
use kante_line::LineMode;
use kante_ways::{Quay, Revision};
use prost::Message;
use std::collections::HashMap;

/// A journey as the app keeps it (kante.v1, base64), and what only the phone knows of it. The rules lay it out by this alone.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Told {
    /// `Journey` as the engine planned it, or as the rules wrote it since.
    pub(crate) journey: String,
    ways: Vec<WayTold>,
    vias: Vec<Wish>,
    edges: Vec<Edges>,
    /// How many seconds they want to keep free at a change, and how fast they walk (m/s).
    margin_s: f64,
    pace: f64,
    /// What the start and the destination are called, where a via may be one of them.
    origin: Option<String>,
    destination: Option<String>,
}
/// What came of asking for the walk of a step once more. The later ones count, and those that lead elsewhere by now do not.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(default)]
struct WayTold {
    step: usize,
    /// What the row said (`ends`) when it was asked for.
    ends: String,
    /// The engine's `Walk`. Without it and without `lines`: there was no answer.
    walk: Option<String>,
    /// A way that the phone has worked out by itself, through a station.
    lines: Vec<OwnLine>,
    /// It goes by the station's own model.
    station: bool,
    /// It is from where they were on the way: what was behind them then (`take`).
    walked: Option<Vec<WalkedPiece>>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct OwnLine {
    points: Vec<Place>,
    levels: Vec<Option<f64>>,
    metres: Option<f64>,
    seconds: Option<f64>,
    /// No way is known, or none before and after these points.
    approximate: bool,
    approx_to: Option<usize>,
    approx_from: Option<usize>,
    /// There are stairs or lifts on it.
    climbs: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Wish {
    place: End,
    stay_s: f64,
}
/// The platforms of the stop where a ride is boarded, as the phone's own map has them: the one it leaves from, and the others.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(default)]
pub(super) struct Edges {
    ride: usize,
    pub(super) own: Option<Place>,
    pub(super) others: Vec<Place>,
}

fn message<M: Message + Default>(words: &str) -> Result<M, String> {
    let bytes = STANDARD.decode(words).ok();
    bytes.and_then(|b| M::decode(&*b).ok()).ok_or_else(|| "not the engine's message".into())
}
fn place(c: Option<pb::Coord>) -> Option<Place> {
    c.map(|c| Place { lat: f64::from(c.lat_e7) / 1e7, lon: f64::from(c.lon_e7) / 1e7 })
}
fn point(p: Place) -> Point {
    Point { lat: p.lat, lon: p.lon }
}
fn metres(line: &[Place]) -> f64 {
    line.windows(2).map(|p| dist_km(p[0], p[1]) * 1000.).sum()
}

// ---- Where a walk leads ----

/// A platform, as far as it says whether another one is meant.
#[derive(Serialize, Deserialize, Default, Clone, PartialEq)]
#[serde(default)]
struct Platform {
    label: String,
    station: String,
    id: String,
    sloid: String,
    sectors: String,
    level: Option<f64>,
    /// Only an actual edge position.
    edge: Option<Point>,
    at: Option<Point>,
}
impl Platform {
    fn of(c: &StopCall) -> Self {
        let Some(q) = c.quay.as_ref() else { return Self::default() };
        let at = place(q.pos).map(point);
        Self {
            label: q.label.clone(),
            station: q.station_id.clone(),
            id: q.id.clone(),
            sloid: q.sloid.clone(),
            sectors: q.sectors.clone().unwrap_or_default(),
            level: q.level.map(f64::from),
            edge: at.clone().filter(|_| q.precision == EDGE),
            at,
        }
    }
    fn revision(&self, was: &Self) -> Revision {
        let quay = |p: &Self| Quay {
            label: p.label.clone(),
            station_id: p.station.clone(),
            id: p.id.clone(),
            sloid: p.sloid.clone(),
            sectors: p.sectors.clone(),
            level: p.level,
            pos: p.edge.as_ref().map(|p| [p.lat, p.lon]),
        };
        quay(self).revision(&quay(was))
    }
}
/// `QuayPrecision`
const EDGE: i32 = 1;
const EDGE_AT_STATION: i32 = 2;
const STATION: i32 = 3;
/// The floor of a platform that is known for itself.
fn floor(c: &StopCall) -> f64 {
    let known = |q: &&pb::Quay| q.precision == EDGE || q.precision == EDGE_AT_STATION && !q.label.is_empty();
    c.quay.as_ref().filter(known).and_then(|q| q.level).map_or(0., f64::from)
}

/// The rides at both ends of a walk, by their platforms, and how many seconds there are for a change.
#[derive(Serialize, Deserialize, Default, Clone, PartialEq)]
#[serde(default)]
struct Ends {
    from: Option<Platform>,
    to: Option<Platform>,
    room: Option<i64>,
}
/// How a walk that led from and to the platforms of `was` stands now.
#[derive(Default)]
struct Expired {
    is: bool,
    /// It is to or from a platform of another name.
    platform: bool,
    /// It leads there all the same, but to another platform at the same place: there may be a better way.
    asks: bool,
}
impl Ends {
    /// It in JSON up to `room`, which comes last.
    fn open(&self) -> String {
        let all = serde_json::to_string(&Self { room: None, ..self.clone() }).unwrap();
        all.strip_suffix("null}").unwrap().into()
    }
    /// Between two platforms the directions go by their names, too. Elsewhere only the place counts, and what is behind them on their way does not.
    fn expired(&self, was: &Self, change: bool, walked: bool) -> Expired {
        let mut out = Expired::default();
        for (now, was, boards) in [(&self.from, &was.from, false), (&self.to, &was.to, true)] {
            let Some((now, was)) = now.as_ref().zip(was.as_ref()) else { continue };
            let revision = now.revision(was);
            if revision == Revision::Same {
                continue;
            }
            let platform = revision == Revision::Platform;
            let put = now.at.is_some() && now.at == was.at && now.level == was.level;
            out.platform |= platform;
            out.is |= match (put, walked) {
                (true, false) => change,
                (true, true) => boards && platform,
                (false, walked) => boards || !walked,
            };
            out.asks |= boards || !walked;
        }
        out.platform &= out.is;
        out
    }
}

// ---- Rides ----

/// The way of a leg, with the place of its calls in it, and the calls after which it goes straight (by `seq`).
pub(super) struct Way {
    pub(super) points: Vec<Place>,
    pub(super) at: HashMap<u32, usize>,
    pub(super) straight: Vec<u32>,
}
pub(super) struct RideLeg {
    pub(super) plan: pb::RideLeg,
    /// The trip as it was heard last, and when (Unix s).
    pub(super) heard: Option<(pb::Trip, f64)>,
    pub(super) asked: Option<f64>,
}
pub(super) struct Ride {
    /// The first of its legs in the journey.
    pub(super) first: usize,
    pub(super) legs: Vec<RideLeg>,
    /// Where it stops, by what was heard last.
    pub(super) stops: Vec<StopCall>,
    pub(super) indices: Vec<Index>,
    /// Where each of the stops is from: of which leg, the live trip or else the plan, and which of its calls.
    pub(super) sources: Vec<(bool, usize, usize)>,
    /// As it was planned.
    was: [StopCall; 2],
    pub(super) cancelled: bool,
    pub(super) skips: [bool; 2],
    pub(super) edges: Option<Edges>,
}
fn evidence(c: &StopCall) -> Call {
    Call { seq: c.seq, arr: c.arr, aimed_arr: c.aimed_arr, dep: c.dep, aimed_dep: c.aimed_dep, skipped: c.skipped }
}
fn timed(mut c: StopCall, by: &Stop) -> StopCall {
    (c.arr, c.aimed_arr, c.dep, c.aimed_dep) = (by.arr, by.aimed_arr, by.dep, by.aimed_dep);
    c
}
impl Ride {
    fn new(part: &Part, legs: Vec<RideLeg>, said: &pb::Said, edges: Option<Edges>) -> Self {
        let calls: Vec<Vec<_>> = legs.iter().map(|l| l.plan.calls().cloned().collect()).collect();
        let mut stops: Vec<_> = part.stops.iter().map(|s| timed(calls[s.leg][s.call].clone(), s)).collect();
        let was = [stops[0].clone(), stops[stops.len() - 1].clone()];
        let mut sources: Vec<_> = part.stops.iter().map(|s| (false, s.leg, s.call)).collect();
        let mut indices = part.indices.clone();
        let seq = |c: &Option<StopCall>| c.as_ref().map_or(0, |c| c.seq);
        for (n, l) in legs.iter().enumerate() {
            let Some((trip, _)) = &l.heard else { continue };
            let merge = Update {
                stops: stops.iter().map(evidence).collect(),
                indices,
                leg: n,
                count: legs.len(),
                first: seq(&l.plan.from),
                last: seq(&l.plan.to),
                calls: trip.calls.iter().map(evidence).collect(),
            }
            .update();
            let is = |s: &Stop| s.old.map_or_else(|| trip.calls[s.call].clone(), |k| stops[k].clone());
            stops = merge.stops.iter().map(|s| timed(is(s), s)).collect();
            sources = merge.stops.iter().map(|s| s.old.map_or((true, n, s.call), |k| sources[k])).collect();
            indices = merge.indices;
        }
        let word = said.rides.iter().find(|r| r.first_leg as usize == part.first);
        // (nobody has said anything of another vehicle than planned yet)
        let cancelled = word.map_or_else(
            || legs.iter().any(|l| l.heard.as_ref().map_or(l.plan.cancelled, |h| h.0.cancelled)),
            |r| r.cancelled,
        );
        let out = |s: &Option<pb::SaidStop>| s.as_ref().is_some_and(|s| s.left_out);
        let [from, to] = word
            .map_or_else(|| [stops[0].skipped, stops[stops.len() - 1].skipped], |r| [out(&r.board), out(&r.alight)]);
        let skips = [!cancelled && from, !cancelled && !from && to];
        Self { first: part.first, legs, stops, indices, sources, was, cancelled, skips, edges }
    }
    pub(super) fn from(&self) -> &StopCall {
        &self.stops[0]
    }
    pub(super) fn to(&self) -> &StopCall {
        &self.stops[self.stops.len() - 1]
    }
    /// The way of leg `n`: the live trip's where it has one, else the plan's.
    pub(super) fn leg_way(&self, n: usize) -> Option<Way> {
        let leg = &self.legs[n];
        let ends = (leg.plan.from.as_ref()?.seq, leg.plan.to.as_ref()?.seq);
        let stops: Vec<_> = self.indices.iter().filter(|x| x.leg == n).map(|x| x.seq).collect();
        let part = |seqs: Vec<u32>, way: &str, path_at: &[u32], straight: &[u32]| {
            let path = decode_at(way, FINE);
            let (path_at, straight_hops, points) = (path_at.to_vec(), straight.to_vec(), path.len());
            let (calls, (from, to), stops) = (seqs.clone(), ends, stops.clone());
            let cut = Cut { calls, from, to, path_at, straight_hops, points, stops }.cut()?;
            let (first, track) = (cut.first, cut.track?);
            Some(Way {
                points: path[track.first..=track.last].to_vec(),
                at: track.path_at.iter().enumerate().map(|(k, &at)| (seqs[first + k], at)).collect(),
                straight: track.straight_hops.iter().map(|k| seqs[first + k]).collect(),
            })
        };
        let all = |c: &mut dyn Iterator<Item = &StopCall>| c.map(|c| c.seq).collect();
        let live = |t: &pb::Trip| part(all(&mut t.calls.iter()), &t.path, &t.path_at, &t.straight_hops);
        let (plan, live) = (&leg.plan, leg.heard.as_ref().and_then(|(t, _)| live(t)));
        live.or_else(|| part(all(&mut plan.calls()), &plan.path, &plan.path_at, &plan.straight_hops))
    }
    /// From boarding to getting off, with the place of each stop in it. None where a leg has no way.
    fn way(&self) -> Option<(Vec<Place>, Vec<usize>)> {
        let (mut path, mut at) = (Vec::new(), vec![None; self.stops.len()]);
        for n in 0..self.legs.len() {
            let Way { points: way, at: known, .. } = self.leg_way(n)?;
            let skip = usize::from(path.last() == way.first());
            let base = path.len() - skip;
            path.extend(&way[skip..]);
            for x in self.indices.iter().filter(|x| x.leg == n) {
                at[x.stop] = at[x.stop].or_else(|| Some(base + known.get(&x.seq)?));
            }
        }
        Some((path, at.into_iter().collect::<Option<_>>()?))
    }
    /// It begins and ends where it stops. Without a way it goes straight from stop to stop: one whose place is not known counts as where the last one is.
    fn line(&self) -> Drawn {
        let known: Vec<_> = self.stops.iter().map(|c| c.quay.as_ref().and_then(|q| place(q.pos))).collect();
        let mut last = known.iter().flatten().next().copied();
        let stops: Vec<_> = known
            .into_iter()
            .filter_map(|p| {
                last = p.or(last);
                last
            })
            .collect();
        let way = self.way().filter(|_| !stops.is_empty());
        let has_way = way.is_some();
        let (points, stop_at) = match way {
            Some((way, at)) => (
                std::iter::once(stops[0]).chain(way).chain(stops.last().copied()).collect(),
                at.iter().map(|k| k + 1).collect(),
            ),
            None => (stops, (0..self.stops.len()).collect()),
        };
        Drawn { points, stop_at, has_way, ..Default::default() }
    }
    fn mode(&self) -> Mode {
        let line = self.legs[0].plan.line.clone().unwrap_or_default();
        let shown =
            kante_line::Line { mode: line.mode, category: line.category, name: line.name, ..Default::default() };
        match shown.show().mode {
            LineMode::Train => Mode::Train,
            _ => Mode::Local,
        }
    }
}

// ---- Lines ----

/// One way of a step on foot.
struct Path {
    points: Vec<Place>,
    levels: Vec<Option<f64>>,
    /// The part of it that is a mapped way. None: none is.
    mapped: Option<(usize, usize)>,
    metres: Option<f64>,
    seconds: Option<f64>,
    climbs: bool,
}
impl Path {
    fn straight(a: Option<Place>, b: Option<Place>) -> Self {
        let points = a.into_iter().chain(b).collect();
        Self { points, levels: vec![], mapped: None, metres: None, seconds: None, climbs: false }
    }
    /// The engine's walk along its line. None: it has no line.
    fn of(w: &pb::Walk) -> Option<Self> {
        let points = decode_at(&w.geometry, FINE);
        let last = points.len().checked_sub(1).filter(|&n| n > 0)?;
        let given: Vec<_> = w.levels.iter().map(|f| f.level.map(f64::from)).collect();
        let mut levels = if given.is_empty() { vec![None; points.len()] } else { given.clone() };
        let to = w.approx_start.filter(|&n| n > 0).map_or(0, |n| (n as usize).min(last));
        let from = w.approx_end.map_or(last, |n| (n as usize).min(last));
        let inside: Vec<_> = given.iter().enumerate().filter(|(k, _)| (to..=from).contains(k)).collect();
        let floors: Vec<_> = inside.into_iter().filter_map(|(_, l)| *l).collect();
        let level = |l: Option<f32>| l.map(f64::from);
        let mut climbs = false;
        for s in &w.steps {
            let (a, b) = (s.from as usize, s.to as usize);
            climbs |= a >= to && b <= from && s.to_level.is_some_and(|l| l != s.level.unwrap_or_default());
            let known = |k: usize| levels.get(k).copied().flatten();
            let (start, end) = (level(s.level).or(known(a)).unwrap_or_default(), level(s.to_level).or(known(b)));
            // (stairs, escalators, lifts and ramps)
            let Some(end) = end.filter(|&e| (4..=10).contains(&s.kind) && e != start && a <= b.min(last)) else {
                continue;
            };
            let flight = &points[a..=b.min(last)];
            let all = metres(flight);
            for k in 0..flight.len() {
                let share = if all > 0. { metres(&flight[..=k]) / all } else { 0. };
                if let Some(l) = levels.get_mut(a + k) {
                    *l = Some(if k + 1 == flight.len() { end } else { start + share * (end - start) });
                }
            }
        }
        climbs |= floors.iter().any(|f| f != &floors[0]);
        let guessed = (to > 0 || from < last) && (from <= to || !climbs && metres(&points[to..=from]) < 0.5);
        let features = w.stairs_up + w.stairs_down + w.lifts + w.escalators;
        if levels.iter().all(Option::is_none) {
            levels.clear();
        }
        Some(Self {
            points,
            levels,
            mapped: (!w.approximate && !guessed).then_some((to, from)),
            metres: Some(f64::from(w.distance_m)),
            seconds: Some(f64::from(w.duration_s)),
            climbs: climbs || features > 0,
        })
    }
    fn own(l: &OwnLine) -> Self {
        let last = l.points.len().saturating_sub(1);
        let to = l.approx_to.filter(|&n| n < last).unwrap_or(0);
        let from = l.approx_from.filter(|&n| n >= to && n <= last).unwrap_or(last);
        Self {
            points: l.points.clone(),
            levels: l.levels.clone(),
            mapped: (!l.approximate).then_some((to, from)),
            metres: l.metres,
            seconds: l.seconds,
            climbs: l.climbs,
        }
    }
}
/// A line as it is drawn.
#[derive(Default)]
pub(super) struct Drawn {
    points: Vec<Place>,
    /// Of a ride: the place of each stop in it, and that it goes the vehicle's way.
    stop_at: Vec<usize>,
    has_way: bool,
    /// Of a walk: where each of its ways begins. Those behind them are not among them.
    breaks: Vec<usize>,
    walked: usize,
    guesses: Vec<[usize; 2]>,
    levels: Vec<Option<f64>>,
}
impl Drawn {
    fn walk(walked: &[WalkedPiece], paths: &[Path]) -> Self {
        let mut out = Self::default();
        let mut add = |points: &[Place], levels: &[Option<f64>], mapped: Option<(usize, usize)>| {
            let (base, last) = (out.points.len(), points.len().saturating_sub(1));
            out.points.extend(points);
            let given = levels.len() == points.len();
            out.levels.extend((0..points.len()).map(|k| levels.get(k).copied().flatten().filter(|_| given)));
            let (a, b) = mapped.unwrap_or((last, last));
            out.guesses.extend([[0, a], [b, last]].iter().filter(|g| g[1] > g[0]).map(|g| g.map(|k| base + k)));
            base
        };
        for w in walked {
            let levels: Vec<_> = w.levels.iter().map(|&l| Some(l)).collect();
            add(&w.points, &levels, (!w.guess).then_some((0, w.points.len().saturating_sub(1))));
        }
        let breaks = paths.iter().map(|p| add(&p.points, &p.levels, p.mapped)).collect();
        out.breaks = breaks;
        out.walked = walked.iter().map(|w| w.points.len()).sum();
        if out.levels.iter().all(Option::is_none) {
            out.levels.clear();
        }
        out
    }
    /// It as positions are matched to it, `start` km into the journey.
    fn measured(&self, mode: Mode, start: f64) -> Line {
        let mut km = 0.;
        let mut before = None;
        let points: Vec<_> = self
            .points
            .iter()
            .map(|&p| {
                km += before.replace(p).map_or(0., |b| dist_km(b, p));
                [p.lat, p.lon, km]
            })
            .collect();
        let at = |k: usize| points.get(k).or(points.last()).map_or(0., |p| p[2]);
        Line {
            start,
            walked: self.walked,
            guesses: self.guesses.iter().map(|g| g.map(at)).collect(),
            mode,
            levels: self.levels.clone(),
            stops: self.stop_at.iter().map(|&k| at(k)).collect(),
            points,
        }
    }
    /// It leads somewhere, and by a way that is known.
    pub(super) fn is_line(&self) -> bool {
        self.points.len() > self.walked + 1
    }
    pub(super) fn shown(&self) -> Shape {
        Shape {
            path: encode_at(&self.points, FINE),
            stop_at: self.stop_at.clone(),
            has_way: self.has_way,
            breaks: self.breaks.clone(),
            walked: self.walked,
        }
    }
}
/// Where a step lies, to be drawn. `path`: an encoded polyline of 1e-7 degrees.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Shape {
    path: String,
    /// Of a ride: the place of each stop in it. Without a way the vehicle's path is not known, and it goes straight from stop to stop.
    stop_at: Vec<usize>,
    has_way: bool,
    /// Of a walk: so many points of it are behind them (`take`), and where each of its ways begins after that.
    walked: usize,
    breaks: Vec<usize>,
}

// ---- Steps ----

/// A step as it lies there, whatever the clock says.
pub(super) struct Row {
    pub(super) is: Step,
    /// The legs of the journey it is made of.
    pub(super) legs: Vec<usize>,
    pub(super) drawn: Drawn,
    pub(super) foot: Option<Walking>,
}
/// How it is walked.
#[derive(Default)]
pub(super) struct Walking {
    pub(super) walk_s: Option<f64>,
    pub(super) minutes: i32,
    pub(super) wait_s: f64,
    /// By the plan: when it begins and ends, and how long it takes.
    pub(super) dep: Option<f64>,
    pub(super) arr: Option<f64>,
    pub(super) engine_s: Option<f64>,
    pub(super) stations: Vec<String>,
    /// Which of the ways told it goes by: none, by the one it was planned with. `lost`: that led elsewhere, and there is no other yet.
    pub(super) way: Option<usize>,
    pub(super) lost: bool,
    /// Where it begins and leads to. Its line may end a little beside.
    pub(super) places: [Option<Place>; 2],
    /// Its way is the engine's, or the station's own.
    pub(super) routed: bool,
    pub(super) indoor: bool,
    /// Its time is reckoned from the distance. `new_way`: a platform changed, and the way to it is not known.
    pub(super) estimated: bool,
    pub(super) new_way: bool,
    pub(super) unknown: bool,
    pub(super) metres: Option<f64>,
    pub(super) climbs: bool,
    /// Some of its line is a mapped way.
    pub(super) mapped: bool,
    /// It is from where they were, and this is left of it.
    pub(super) walked: bool,
    pub(super) pieces: Vec<Piece>,
    /// Where it leads now, written down but for the seconds there are for a change. Those there were when its way was asked for. `again`: it is to be asked for whatever there is now.
    ends: String,
    room_then: Option<i64>,
    pub(super) again: bool,
}
impl Walking {
    /// With so many seconds for the change, it is as it was asked for.
    pub(super) fn asks(&self, room: Option<f64>) -> (String, bool) {
        let room = room.map(|s| s.round() as i64).filter(|_| !self.walked && !self.indoor);
        (self.ends_in(room), self.again || room != self.room_then)
    }
    fn ends_in(&self, room: Option<i64>) -> String {
        let room = room.map_or_else(|| "null".into(), |s| s.to_string());
        format!("{}{room}}}", self.ends)
    }
}

/// A way is a third longer than its straight line.
const STRAIGHT: f64 = 1.35;
/// Where the engine had no way either it takes so much longer than that, and to or from a stop so many seconds more (its GUESSED and ACCESS_BUFFER_S).
const CAREFUL: f64 = 1.25;
const STOP_S: f64 = 30.;

pub(crate) struct Trip {
    pub(super) parts: Vec<ShownPart>,
    pub(super) rides: Vec<Ride>,
    pub(super) rows: Vec<Row>,
    pub(crate) lines: Vec<Line>,
    pub(super) vias: Vec<Via>,
    pub(super) places: Vec<End>,
    pub(super) said: pb::Said,
    /// `JourneySaid` by the place of the vehicle they are in, where the engine on the phone says that.
    pub(super) by_own: Option<Vec<u8>>,
    pub(super) changes: Vec<Option<Assessment>>,
    pub(super) margin_s: f64,
    pub(super) origin: Option<String>,
    pub(super) destination: Option<String>,
    /// As it was planned: when it begins and ends.
    pub(crate) dep: f64,
    pub(super) arr: f64,
}

/// What a journey is made of by what was heard of it.
pub(super) struct Made {
    pub(super) parts: Vec<Part>,
    pub(super) rides: Vec<Ride>,
    said: pb::Said,
    pub(super) by_own: Option<Vec<u8>>,
    /// As it was planned.
    pub(super) arrival: f64,
}
impl Made {
    /// `own`: by the place of the vehicle they are in, which knows better.
    pub(super) fn of(record: &Record, edges: &[Edges], own: Option<&OwnTimes>) -> Result<Self, String> {
        let journey = &record.journey;
        let mut heard: HashMap<_, _> = record.heard.iter().map(|h| (h.trip.key(), (h.trip.clone(), h.at))).collect();
        let mut by_own = None;
        if let Some((trip, words)) = own.and_then(|own| record.corrected(own)) {
            heard.entry(trip.key()).and_modify(|h| h.0 = trip);
            by_own = record.said_by(words);
        }
        let said = match by_own.as_ref().or(record.said.as_ref()) {
            Some(said) => pb::Said::decode(&**said).map_err(|_| "not the engine's message")?,
            None => pb::Said::default(),
        };
        let legs = journey.legs.iter().map(input).collect();
        let Assembly { mut parts, arrival } = Plan { arr: journey.arr.into(), legs }.parts();
        // (after another vehicle than planned nobody waits for the time of the planned one, and nothing is said of it until the engine has been asked)
        let mut swapped = false;
        for p in &mut parts {
            if p.ride.is_some() {
                swapped = said.leave > 0 && !said.rides.iter().any(|r| r.first_leg as usize == p.first);
            } else if swapped {
                p.wait_s = 0.;
            }
        }
        let mut rides = Vec::new();
        for p in parts.iter().filter(|p| p.ride.is_some()) {
            let legs = journey.legs[p.first..=p.last].iter().filter_map(pb::Leg::ride).map(|r| {
                let known = heard.get(&r.key());
                let trip = known.filter(|h| !h.0.calls.is_empty());
                RideLeg { plan: r.clone(), heard: trip.cloned(), asked: known.map(|h| h.1).filter(|&t| t > 0.) }
            });
            let edges = edges.iter().find(|e| e.ride == rides.len()).cloned();
            rides.push(Ride::new(p, legs.collect(), &said, edges));
        }
        Ok(Self { parts, rides, said, by_own, arrival })
    }
}

impl Told {
    /// Without the journey, which is read by itself, and how it stands by that.
    pub(crate) fn opened(mut self) -> Result<(Self, Record, Trip), String> {
        let record = Record::read(&std::mem::take(&mut self.journey))?;
        let trip = self.clone().read(&record, None)?;
        Ok((self, record, trip))
    }
    /// By what was heard of it, and by the place of the vehicle they are in.
    pub(crate) fn read(self, record: &Record, own: Option<&OwnTimes>) -> Result<Trip, String> {
        let journey = &record.journey;
        let Made { parts, rides, said, by_own, arrival } = Made::of(record, &self.edges, own)?;
        let vias: Vec<_> = self
            .vias
            .iter()
            .map(|v| Via { station: v.place.id.clone(), stay_s: v.stay_s, point: v.place.point.clone() })
            .collect();
        // (where a stop is left out, the via there stays where it was)
        let station = |c: &StopCall| Station { id: station(c).into(), skipped: false };
        let sections = parts.iter().map(|p| match p.ride {
            Some(n) => Section { stops: rides[n].stops.iter().map(station).collect(), walk: None },
            None => {
                let walk = input(&journey.legs[p.first]).walk.map(|w| Foot { wait_s: p.wait_s, ..w });
                Section { walk, ..Default::default() }
            }
        });
        let layout = Layout { parts: sections.collect(), vias: vias.clone() }.build();
        let mut ways = HashMap::<usize, Vec<Routed>>::new();
        for (n, w) in self.ways.into_iter().enumerate() {
            ways.entry(w.step).or_default().push(Routed::read(n, w)?);
        }
        let none = vec![];
        let mut rows = Vec::new();
        for (i, is) in layout.into_iter().enumerate() {
            let (legs, drawn, foot);
            if let Some(n) = is.ride {
                legs = (rides[n].first..rides[n].first + rides[n].legs.len()).collect();
                (drawn, foot) = (rides[n].line(), None);
            } else if is.kind == Kind::Arrive {
                (legs, drawn, foot) = (vec![], Drawn::default(), None);
            } else {
                legs = is.walks.iter().map(|&k| parts[k].first).collect::<Vec<_>>();
                let walks = legs.iter().filter_map(|&k| match &journey.legs[k].kind {
                    Some(LegKind::Walk(w)) => Some(w),
                    _ => None,
                });
                let mut walk = OnFoot { is: &is, walks: walks.collect(), rides: &rides, pace: self.pace }
                    .walking(ways.get(&i).unwrap_or(&none));
                walk.1.wait_s = is.walks.first().map_or(0., |&k| parts[k].wait_s);
                (drawn, foot) = (walk.0, Some(walk.1));
            }
            rows.push(Row { is, legs, drawn, foot });
        }
        let mut start = 0.;
        let lines = rows.iter().map(|r| {
            let line = r.drawn.measured(r.is.ride.map_or(Mode::Foot, |n| rides[n].mode()), start);
            start += line.points.last().map_or(0., |p| p[2]);
            line
        });
        let lines = lines.collect();
        let is_told = |n: usize| said.rides.iter().any(|r| r.first_leg as usize == rides[n].first);
        let change = |n: usize| said.changes.get(n).filter(|c| c.level != 0 && is_told(n) && is_told(n + 1));
        let changes = (0..rides.len().saturating_sub(1)).map(|n| change(n).map(assessment)).collect();
        let mut trip = Trip {
            parts: parts.iter().map(|p| ShownPart::of(p, &rides)).collect(),
            rides,
            rows,
            lines,
            vias,
            places: self.vias.into_iter().map(|v| v.place).collect(),
            changes,
            margin_s: self.margin_s,
            origin: self.origin,
            destination: self.destination,
            dep: journey.dep.into(),
            arr: arrival,
            said,
            by_own,
        };
        trip.note_rooms();
        Ok(trip)
    }
}
impl Trip {
    pub(crate) fn keys(&self) -> impl Iterator<Item = String> + '_ {
        self.rides.iter().flat_map(|r| &r.legs).map(|l| l.plan.key())
    }
    /// Nothing of it is missing in what the engine answered.
    pub(crate) fn is_whole_by(&self, answer: &Answer, now: f64) -> bool {
        answer.is_whole(&self.rides, now)
    }
    /// The times of this vehicle by its place are worth another look at the journey.
    pub(crate) fn is_news(&self, own: &OwnTimes) -> bool {
        let leg = self.rides.iter().flat_map(|r| &r.legs).find(|l| l.plan.key() == own.id);
        leg.and_then(|l| l.heard.as_ref()).is_some_and(|h| own.is_news(&h.0.calls))
    }
    /// The ride of this step goes by `words` (a `Trip`), which was asked for at this time, in place of the vehicle planned. False: it is none for it.
    pub(crate) fn swap(&self, record: &mut Record, step: usize, words: &[u8], at: f64) -> bool {
        let ride = self.rows.get(step).and_then(|r| r.is.ride);
        ride.is_some_and(|n| record.swap(&self.rides[n], words, at))
    }
    pub(crate) fn walks_to_a_ride(&self, step: usize) -> bool {
        self.rows.get(step).is_some_and(|r| r.is.ride.is_none() && !r.is.final_walk && r.is.next_ride.is_some())
    }
    /// Where the walk of a step leads now, for a way from where they are.
    pub(crate) fn ends(&self, step: usize) -> String {
        let foot = self.rows.get(step).and_then(|r| r.foot.as_ref());
        foot.map_or_else(String::new, |f| f.ends_in(None))
    }
    /// Of each change as it was planned, how many seconds there were for it.
    fn note_rooms(&mut self) {
        for i in 0..self.rows.len() {
            let Some((from, next)) = self.rows[i].is.from.zip(self.rows[i].is.next) else { continue };
            let (arr, dep) = (arrival(&self.rides[from].was[1]), departure(&self.rides[next].was[0]));
            let room = self.room(i, arr, dep).map(|s| s.round() as i64);
            let Some(foot) = self.rows[i].foot.as_mut().filter(|f| !f.walked && !f.indoor) else { continue };
            foot.room_then = foot.room_then.or(room);
        }
    }
}
pub(super) fn arrival(c: &StopCall) -> Option<f64> {
    c.arr.or(c.aimed_arr).map(f64::from)
}
pub(super) fn departure(c: &StopCall) -> Option<f64> {
    c.dep.or(c.aimed_dep).map(f64::from)
}
pub(super) fn station(c: &StopCall) -> &str {
    c.quay.as_ref().map_or("", |q| &q.station_id)
}
pub(super) fn stands(c: &StopCall) -> Option<Place> {
    c.quay.as_ref().and_then(|q| place(q.pos))
}
fn assessment(c: &pb::SaidChange) -> Assessment {
    let walk = c.station_walk.as_ref();
    Assessment {
        spare_s: c.spare_s.map(f64::from),
        tight_over_s: c.tight_over_s.map(f64::from),
        missed_over_s: c.missed_over_s.map(f64::from),
        station_spare: walk.map(|w| w.spare_s.into()),
        station_walk: walk.map(|w| w.duration_s.into()),
        level: c.level,
    }
}
/// A leg as it is put together by.
fn input(l: &pb::Leg) -> Leg {
    match &l.kind {
        Some(LegKind::Ride(r)) => Leg {
            calls: r.calls().map(evidence).collect(),
            through: r.stay_on_board,
            cancelled: r.cancelled,
            walk: None,
        },
        Some(LegKind::Walk(w)) => {
            let end = |p: &Option<pb::WalkPoint>| p.as_ref().and_then(|p| place(p.pos)).map(point);
            let station =
                w.to.as_ref().and_then(|p| p.quay.as_ref()).map_or_else(String::new, |q| q.station_id.clone());
            let walk = Foot {
                kind: w.kind,
                dep: w.dep.into(),
                arr: w.arr.into(),
                duration_s: w.duration_s.into(),
                distance_m: w.distance_m.into(),
                wait_s: 0.,
                door: w.door.is_some(),
                directions: !w.steps.is_empty(),
                from: end(&w.from),
                to: end(&w.to),
                station,
            };
            Leg { walk: Some(walk), ..Default::default() }
        }
        None => Leg::default(),
    }
}

/// An answer for a walk.
struct Routed {
    /// Which of the ways told.
    n: usize,
    ends: Ends,
    /// None: nobody had a way.
    paths: Option<Vec<Path>>,
    /// The engine reckons with a straight line too.
    approximate: bool,
    station: bool,
    walked: Option<Vec<WalkedPiece>>,
}
impl Routed {
    fn read(n: usize, w: WayTold) -> Result<Self, String> {
        let ends = serde_json::from_str(&w.ends).map_err(|_| "not the ends of a walk")?;
        let walk: Option<pb::Walk> = w.walk.as_deref().map(message).transpose()?;
        let paths = match &walk {
            Some(walk) => {
                // (one without a line has its time all the same)
                let bare = || {
                    let end = |p: &Option<pb::WalkPoint>| p.as_ref().and_then(|p| place(p.pos));
                    Path {
                        metres: Some(walk.distance_m.into()),
                        seconds: Some(walk.duration_s.into()),
                        ..Path::straight(end(&walk.from), end(&walk.to))
                    }
                };
                Some(vec![Path::of(walk).unwrap_or_else(bare)])
            }
            None => (!w.lines.is_empty()).then(|| w.lines.iter().map(Path::own).collect()),
        };
        let approximate = walk.is_some_and(|w| w.approximate);
        Ok(Self { n, ends, paths, approximate, station: w.station, walked: w.walked })
    }
    fn is_walked(&self) -> bool {
        self.walked.is_some()
    }
}

/// A step on foot, to be laid out.
struct OnFoot<'a> {
    is: &'a Step,
    walks: Vec<&'a pb::Walk>,
    rides: &'a [Ride],
    pace: f64,
}
impl OnFoot<'_> {
    fn ends(&self, was: bool) -> Ends {
        let at = |n: Option<usize>, k: usize| {
            n.map(|n| &self.rides[n]).map(|r| {
                Platform::of(match (was, k) {
                    (true, k) => &r.was[k],
                    (_, 0) => r.from(),
                    _ => r.to(),
                })
            })
        };
        Ends { from: at(self.is.prev_ride, 1), to: at(self.is.next_ride, 0), room: None }
    }
    /// Where it begins and ends now.
    fn places(&self) -> [Option<Place>; 2] {
        let change = self.is.kind == Kind::Change;
        // (one that leads to another stop keeps its place there)
        let beside = |p: Option<&Option<pb::WalkPoint>>, c: &StopCall| {
            let quay = p.and_then(|p| p.as_ref()?.quay.as_ref());
            change || quay.is_none_or(|q| q.station_id == station(c))
        };
        let of = |p: Option<&Option<pb::WalkPoint>>| p.and_then(|p| place(p.as_ref()?.pos));
        let (first, last) = (self.walks.first().map(|w| &w.from), self.walks.last().map(|w| &w.to));
        let off = self.is.prev_ride.map(|n| self.rides[n].to()).filter(|c| beside(first, c));
        let on = self.is.next_ride.map(|n| self.rides[n].from()).filter(|c| beside(last, c));
        [off.and_then(stands).or_else(|| of(first)), on.and_then(stands).or_else(|| of(last))]
    }
    /// As it was planned: the engine's ways, and straight lines where it has none.
    fn planned(&self, [a, b]: [Option<Place>; 2]) -> (Vec<Path>, bool) {
        let n = self.walks.len();
        let mut routed = n > 0;
        let of = |p: &Option<pb::WalkPoint>| p.as_ref().and_then(|p| place(p.pos));
        let mut path = |(k, w): (usize, &&pb::Walk)| {
            let straight = || {
                let (from, to) = (of(&w.from), of(&w.to));
                Path::straight(if k == 0 { a } else { from }, if k + 1 == n { b } else { to })
            };
            let known = if w.approximate { None } else { Path::of(w) };
            routed &= known.is_some();
            let path = known.unwrap_or_else(straight);
            Path { metres: Some(w.distance_m.into()), seconds: Some(w.duration_s.into()), ..path }
        };
        if n > 0 {
            let paths = self.walks.iter().enumerate().map(&mut path).collect();
            return (paths, routed);
        }
        let rides = self.is.from.zip(self.is.next).map(|(a, b)| (self.rides[a].to(), self.rides[b].from()));
        let is_apart = a.zip(b).is_some_and(|(a, b)| dist_km(a, b) > 0.015);
        let is_apart = is_apart || rides.is_some_and(|(a, b)| floor(a) != floor(b));
        (if is_apart { vec![Path::straight(a, b)] } else { vec![] }, false)
    }
    fn walking(&self, ways: &[Routed]) -> (Drawn, Walking) {
        let change = self.is.kind == Kind::Change;
        let (was, now) = (self.ends(true), self.ends(false));
        let [a, b] = self.places();
        let fits = |w: &&Routed| !now.expired(&w.ends, change, w.is_walked()).is;
        let moved = now.expired(&was, change, false);
        let good = ways.iter().rev().filter(|w| w.paths.is_some()).find(fits);
        let latest = ways.iter().rev().find(|w| w.paths.is_some());
        let has_failed = ways.iter().rev().take_while(|w| w.paths.is_none()).any(|w| fits(&w));
        let is_new = change && moved.platform;
        let engine_s = (!self.walks.is_empty()).then(|| self.walks.iter().map(|w| f64::from(w.duration_s)).sum());
        let mut out = Walking {
            minutes: self.is.minutes,
            dep: self.walks.first().map(|w| w.dep.into()),
            arr: self.walks.last().map(|w| w.arr.into()),
            walk_s: engine_s,
            engine_s,
            stations: self
                .walks
                .iter()
                .map(|w| w.to.as_ref().and_then(|p| p.quay.as_ref()).map_or_else(String::new, |q| q.station_id.clone()))
                .collect(),
            ends: now.open(),
            again: has_failed,
            places: [a, b],
            ..Default::default()
        };
        let careful = self.walks.iter().any(|w| w.approximate);
        let (paths, walked);
        if let Some(way) = good {
            self.timed(way, &mut out);
            (out.indoor, out.walked) = (way.station, way.is_walked());
            out.way = Some(way.n);
            out.room_then = way.ends.room.filter(|_| !out.walked && !out.indoor);
            out.routed = !way.approximate;
            out.estimated |= way.approximate;
            out.again |= out.estimated && !way.approximate && !out.walked;
            out.again |= now.expired(&way.ends, change, out.walked).asks;
            out.new_way = is_new && (way.approximate || out.estimated) && !way.station;
            out.unknown = out.estimated && !way.station;
            (paths, walked) = (way.paths.as_deref().unwrap_or_default(), way.walked.as_deref().unwrap_or_default());
            if out.walked {
                out.places[0] = paths.first().and_then(|p| p.points.first().copied()).or(a);
            }
            let drawn = self.draw(walked, paths, [a, b], &mut out);
            return (drawn, out);
        }
        if !moved.is {
            let paths;
            (paths, out.routed) = self.planned([a, b]);
            out.again |= moved.asks;
            out.unknown = careful;
            out.metres = careful.then(|| self.walks.iter().map(|w| f64::from(w.distance_m)).sum());
            let drawn = self.draw(&[], &paths, [a, b], &mut out);
            return (drawn, out);
        }
        // Another platform, and no way to it yet: a straight line.
        let before =
            latest.and_then(|w| w.is_walked().then(|| w.paths.as_ref()?.first()?.points.first().copied()).flatten());
        let a = before.or(a);
        (out.lost, out.places) = (true, [a, b]);
        let calls = [self.is.prev_ride.map(|n| self.rides[n].to()), self.is.next_ride.map(|n| self.rides[n].from())];
        // (every platform of a station is at its place, where nothing more is known)
        let is_vague = calls.iter().flatten().any(|c| c.quay.as_ref().is_some_and(|q| q.precision == STATION));
        let [from, to] = calls.map(|c| c.map_or(0., floor));
        let same = a.is_some() && a == b && from == to && !is_vague;
        if same {
            // (it is the same platform after all: there is nothing to walk)
            (out.walk_s, out.minutes, out.again, out.lost) = (Some(0.), 0, false, false);
            return (self.draw(&[], &[], [a, b], &mut out), out);
        }
        if let Some(way) = latest {
            self.timed(way, &mut out);
        }
        (out.again, out.unknown, out.new_way) = (true, true, is_new);
        let far = a.zip(b).map_or(0., |(a, b)| metres(&[a, b])) * STRAIGHT;
        if has_failed && far > 0. {
            out.estimated = true;
            let at_stop = careful && !change && (self.is.prev_ride.is_some() || self.is.next_ride.is_some());
            let took =
                far * if careful { CAREFUL } else { 1. } / self.pace.max(0.1) + if at_stop { STOP_S } else { 0. };
            (out.walk_s, out.metres) = (Some(took), Some(far));
            out.minutes = (WalkTime { distance_m: far, duration_s: took }.shown() / 60.).round() as i32;
        } else {
            out.metres = (!is_new).then(|| self.walks.iter().map(|w| f64::from(w.distance_m)).sum());
        }
        let walked = latest.and_then(|w| w.walked.as_deref()).unwrap_or_default();
        let drawn = self.draw(walked, &[Path::straight(a, b)], [a, b], &mut out);
        (drawn, out)
    }
    /// How long its ways take. One without a time of its own goes by its length.
    fn timed(&self, way: &Routed, out: &mut Walking) {
        let paths = way.paths.as_deref().unwrap_or_default();
        let far = |p: &Path| p.metres.unwrap_or_else(|| metres(&p.points) * STRAIGHT);
        let took: f64 = paths.iter().map(|p| p.seconds.unwrap_or_else(|| far(p) / self.pace.max(0.1))).sum();
        out.walk_s = Some(took.round());
        out.estimated = paths.iter().any(|p| p.seconds.is_none());
        let all = WalkTime { distance_m: paths.iter().map(far).sum(), duration_s: took };
        out.minutes = (all.shown() / 60.).round() as i32;
    }
    fn draw(&self, walked: &[WalkedPiece], paths: &[Path], [a, b]: [Option<Place>; 2], out: &mut Walking) -> Drawn {
        out.climbs = paths.iter().any(|p| p.climbs);
        out.mapped = !paths.is_empty() && paths.iter().all(|p| p.mapped.is_some());
        if !walked.is_empty() {
            out.walked = true;
        }
        if out.walked {
            let piece = |p: &Path| Piece {
                km: metres(&p.points) / 1000.,
                metres: p.metres,
                seconds: p.seconds.filter(|_| out.routed),
                straight: p.mapped.is_none(),
            };
            out.pieces = paths.iter().map(piece).collect();
        }
        let mut drawn = Drawn::walk(walked, paths);
        if drawn.points.is_empty() && self.is.kind == Kind::Change {
            drawn.points.extend(b.or(a));
        }
        drawn
    }
}
