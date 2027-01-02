//! Vehicles on the survey's tracks for a host that keeps nothing of their ways: it hands over the encoded paths of an
//! answer and gets what the record of the shared fleet takes (`vehicle_map::fleet`), with handles of lines that stay
//! here. The vehicle somebody sits in is laid on the same tracks for its own rules (`own`).
//!
//! Which platform track each has, and what was laid before, is the session's: one for all maps of a host. Another
//! survey needs another session.
use super::geometry::{Line, Point};
use super::profile::Profile;
use super::survey::{Graph, Platforms};
use super::ways::{Laid, Session, StopTimes, Vehicle, Way};
use crate::geo::{encode, Line as Measured, Place};
use crate::own::hop::{Hop, HopWay, Laid as Points, Survey};
use crate::own::motion::Mode;
use crate::own::wire::Trip;
use crate::vehicle_map::{body, run};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::hash_map::DefaultHasher;
use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// From so many hops, and paths, on those go that the last questions did not tell of.
const MOST_HOPS: usize = 1000;
const MOST_PATHS: usize = 2000;
const QUESTIONS: i64 = 8;

/// The survey as it is shipped, in Base64, and which track each platform has. `session`: the one from before, where the
/// same survey was let go of in between.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(super) struct Files {
    pub rails: String,
    pub platforms: Option<String>,
    /// How fast trains may go on them. Without it they run as on most lines.
    pub speeds: Option<String>,
    pub session: Option<u32>,
}
/// All that a host keeps of it. `id` and `platforms` are to be released, the session may stay.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(super) struct Tracks {
    pub id: u32,
    pub session: u32,
    pub platforms: Option<u32>,
}
/// The vehicles of an answer.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(super) struct Answer {
    pub id: u32,
    pub session: u32,
    pub platforms: Option<u32>,
    pub rows: Vec<Row>,
}
/// What a host with a generated client asks. The others ask more (`Request`), and keep more themselves.
#[cfg(feature = "bindings")]
#[derive(schemars::JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
enum Action {
    Load(Files),
    Place(Answer),
    Release(u32),
}
#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Action),"actions":{
        // (parts of the fleet's records, which go into those as they are)
        "load":schema_for!(Option<Tracks>),"place":schema_for!(Value),"release":schema_for!(bool)
    }})
}

/// A hop as an answer tells of it, by the names of the fleet's record. The id is the trip; one with a `#` before it is
/// another one in every answer. `t`: when the answer was right.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(super) struct Row {
    id: String,
    mode: i32,
    from: Place,
    to: Place,
    point: Option<Place>,
    dep: f64,
    arr: f64,
    t: Option<f64>,
    behind: Option<Path>,
    way: Option<Path>,
    onward: Option<Next>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Next {
    dep: f64,
    way: Option<Path>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Path {
    /// As the engine encoded it, or its points where the host has it from elsewhere.
    path: Option<String>,
    points: Option<Vec<Place>>,
    #[serde(default)]
    start: f64,
    #[serde(default = "whole")]
    end: f64,
}
fn whole() -> f64 {
    1.
}
impl Path {
    fn of(w: &HopWay) -> Option<Self> {
        let path = Some(w.path.as_ref()?.text().to_owned());
        Some(Self { path, points: None, start: w.start, end: w.end })
    }
    fn way(&self) -> Option<Way> {
        let text = self.path.clone().or_else(|| self.points.as_deref().map(encode))?;
        let points = self.points.as_ref().map(|p| p.iter().map(|&p| point(p)).collect());
        let line = points.map(|pts| Line { pts, ..Line::default() });
        Some(Way { text, start: self.start, end: self.end, line, fixed: false })
    }
}
fn point(p: Place) -> Point {
    Point(p.lon, p.lat)
}
/// As a number that JSON holds everywhere.
fn number(x: impl Hash) -> u64 {
    let mut h = DefaultHasher::new();
    x.hash(&mut h);
    h.finish() >> 12
}

/// All that a hop's tracks follow from.
#[derive(PartialEq, Eq, Hash)]
struct Name {
    mode: i32,
    texts: [Option<String>; 3],
    spans: [[u64; 2]; 3],
    stops: [[u64; 2]; 2],
    sides: [usize; 2],
    start: Option<[u64; 2]>,
    reported: bool,
}
#[derive(Default)]
pub(super) struct Kept {
    hops: HashMap<Name, (Placed, i64)>,
    /// How fast trains may go along a track, by its shape: the same one is ahead of a train, under it and behind it.
    limits: HashMap<u64, (Limits, i64)>,
}
type Limits = Option<Arc<Vec<u8>>>;
#[derive(Clone)]
struct Placed {
    /// Behind, now and next.
    ways: [Option<Track>; 3],
    point: Option<Place>,
}

/// A way as it is laid.
#[derive(Clone)]
struct Track {
    key: u64,
    start: f64,
    end: f64,
    line: Arc<Measured>,
    /// The tracks before it and beyond its end, and how many metres of them there are up to a buffer.
    tail: Option<Arc<Measured>>,
    lead: Option<Arc<Measured>>,
    /// Of these three, for each point whether what leads to it is in a tunnel (1), on a bridge (2) or neither (0).
    levels: [Option<Arc<[u8]>>; 3],
    before: Option<f64>,
    after: Option<f64>,
    sides: [Option<Place>; 2],
    limits: Limits,
    shape: Option<u64>,
    handles: Option<[Option<usize>; 3]>,
}
#[derive(Serialize)]
struct Reference {
    id: Option<usize>,
    start: f64,
    end: f64,
    before: Option<f64>,
    after: Option<f64>,
    tail: Option<usize>,
    lead: Option<usize>,
    key: u64,
    laid: Option<[u64; 2]>,
    sides: Option<[Option<Place>; 2]>,
}
impl Track {
    fn new(text: &str, span: [f64; 2], laid: Laid) -> Self {
        let places = |pts: Vec<Point>| pts.into_iter().map(Point::geo).collect::<Vec<_>>();
        let extra = |pts| Some(places(pts)).filter(|p| p.len() > 1).map(|p| Arc::new(Measured::new(p)));
        let line = Arc::new(Measured { points: places(laid.line.pts), cum: laid.line.cum });
        let sides = [laid.side_from, laid.side_to].map(|p| p.map(Point::geo));
        let mut track = Self {
            key: number(text),
            start: span[0],
            end: span[1],
            line,
            tail: None,
            lead: None,
            levels: [laid.line.tunnel.map(Into::into), None, None],
            before: None,
            after: None,
            sides,
            limits: None,
            shape: None,
            handles: None,
        };
        if let Some(b) = laid.beyond {
            (track.tail, track.lead, track.before, track.after) = (extra(b.start), extra(b.end), b.before, b.after);
            for (own, there) in track.levels[1..].iter_mut().zip(b.levels) {
                *own = there.map(Into::into)
            }
        }
        track.shaped()
    }
    fn limited(&self, g: &Graph) -> Limits {
        let pts = self.line.points.iter().map(|&p| point(p)).collect();
        let line = Line { pts, cum: self.line.cum.clone(), tunnel: None };
        let (_, limits) = Profile::survey(line, g, g.speeds.as_ref()?, run::STEP)?;
        limits.iter().any(|&v| v > 0).then(|| limits.into())
    }
    /// A number for where it lies, by the centimetre.
    fn shaped(mut self) -> Self {
        let cm = |p: &Place| [p.lat, p.lon].map(|v| (v * 1e7).round() as i64);
        let lines = [Some(&self.line), self.tail.as_ref(), self.lead.as_ref()];
        let lines = lines.map(|l| l.map(|l| l.points.iter().map(cm).collect::<Vec<_>>()));
        self.shape = Some(number((lines, self.sides.map(|s| s.as_ref().map(cm)))));
        self
    }
    fn reference(&mut self) -> Reference {
        let lines = [Some(&self.line), self.tail.as_ref(), self.lead.as_ref()];
        let oldest = body::oldest();
        let handles = self.handles.filter(|ids| ids.iter().flatten().all(|&id| id >= oldest)).unwrap_or_else(|| {
            let known = |k: usize| self.levels[k].as_deref().map(<[u8]>::to_vec);
            [0, 1, 2].map(|k| lines[k].map(|l| body::register(l.clone(), known(k), self.limits.clone())))
        });
        self.handles = Some(handles);
        let [id, tail, lead] = handles;
        Reference {
            id,
            start: self.start,
            end: self.end,
            before: self.before,
            after: self.after,
            tail,
            lead,
            key: self.key,
            laid: self.shape.map(|s| [0, s]),
            sides: self.shape.map(|_| self.sides),
        }
    }

    /// The same for the fleet itself.
    fn way(&mut self) -> Option<body::Way> {
        let key = Some(self.key);
        let Reference { id, tail, lead, start, end, before, after, .. } = self.reference();
        body::Way::handled([id, tail, lead], [start, end], [before, after], key, self.shape, self.sides)
    }

    fn survey(&self) -> Survey {
        let points = |l: &Arc<Measured>| Points(l.points.clone());
        let own = Measured::new(self.line.points.clone()).cum;
        let is_own = own.iter().zip(&self.line.cum).all(|(a, b)| (a - b).abs() <= 1e-6);
        // (0: in the middle of that line)
        let mut side = vec![0.];
        for p in self.sides {
            side.extend(p.map_or(vec![0.], |p| vec![1., p.lat, p.lon]))
        }
        let [levels, tail_levels, lead_levels] = self.levels.each_ref().map(|l| l.as_deref().map(<[u8]>::to_vec));
        Survey {
            points: points(&self.line),
            levels,
            tail_levels,
            lead_levels,
            cum: (!is_own).then(|| self.line.cum.clone()),
            rope: None,
            tail: self.tail.as_ref().map(points),
            lead: self.lead.as_ref().map(points),
            before: self.before,
            after: self.after,
            side: Some(side),
            passes: false,
            limits: self.limits.clone(),
        }
    }
    /// The way of a hop that has its survey, or else as it was sent.
    fn measured(w: &HopWay) -> Option<Self> {
        let path = w.path.as_ref()?;
        let mut track = Self {
            key: number(path.text()),
            start: w.start,
            end: w.end,
            line: path.line(),
            tail: None,
            lead: None,
            levels: [None, None, None],
            before: None,
            after: None,
            sides: [None; 2],
            limits: None,
            shape: None,
            handles: None,
        };
        let Some(s) = &w.survey else { return Some(track).filter(|t| t.line.points.len() > 1) };
        let line = |p: &Points| Arc::new(Measured::new(p.0.clone()));
        track.line = match &s.cum {
            Some(cum) if cum.len() == s.points.0.len() => {
                Arc::new(Measured { points: s.points.0.clone(), cum: cum.clone() })
            }
            _ => line(&s.points),
        };
        (track.tail, track.lead) = (s.tail.as_ref().map(line), s.lead.as_ref().map(line));
        track.levels = [&s.levels, &s.tail_levels, &s.lead_levels].map(|l| l.as_deref().map(Into::into));
        (track.before, track.after) = (s.before, s.after);
        track.limits.clone_from(&s.limits);
        let mut rest = s.side.iter().flatten().skip(1).copied();
        let mut spot = || (rest.next()? == 1.).then(|| Some(Place { lat: rest.next()?, lon: rest.next()? }))?;
        track.sides = [spot(), spot()];
        Some(track.shaped()).filter(|t| t.line.points.len() > 1)
    }
}

fn lock(session: &Mutex<Session>) -> MutexGuard<'_, Session> {
    session.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Each on its tracks; none: it has no way that could be laid. The session is let go of between two of them: the vehicle
/// somebody sits in does not wait for all of a city. `berths`: the session that knows who is at which platform track,
/// where it is another one.
fn lay(
    session: &Mutex<Session>,
    berths: Option<&Mutex<Session>>,
    g: &Graph,
    platforms: Option<&Platforms>,
    rows: &[Row],
) -> Vec<Option<Placed>> {
    let none = Platforms::default();
    let ways: Vec<_> = rows
        .iter()
        .map(|r| {
            let of = |p: &Option<Path>| p.as_ref().and_then(Path::way);
            let now = if r.from == r.to { None } else { of(&r.way) };
            [of(&r.behind), now, r.onward.as_ref().and_then(|o| of(&o.way))]
        })
        .collect();
    let times: Vec<_> = rows
        .iter()
        .zip(&ways)
        .map(|(r, ways)| StopTimes {
            trip: if r.id.starts_with('#') { String::new() } else { r.id.clone() },
            mode: r.mode,
            from: point(r.from),
            to: point(r.to),
            standing: r.from == r.to,
            dep: r.dep,
            arr: r.arr,
            t: r.t,
            next: r.onward.as_ref().map(|o| o.dep),
            paths: ways.iter().map(|w| w.as_ref().map(|w| w.text.clone())).collect(),
            sides: [0; 2],
        })
        .collect();
    let (chosen, turn) = {
        let mut s = lock(session);
        s.turn += 1;
        let turn = s.turn;
        if s.placed.hops.len() > MOST_HOPS {
            s.placed.hops.retain(|_, (_, used)| *used >= turn - QUESTIONS)
        }
        if s.placed.limits.len() > MOST_PATHS {
            s.placed.limits.retain(|_, (_, used)| *used >= turn - QUESTIONS)
        }
        if s.count() > MOST_PATHS {
            s.keep(turn - QUESTIONS, None);
        }
        let mut chosen = s.assign(&times, platforms.filter(|_| berths.is_none()), turn);
        drop(s);
        if let Some(b) = berths {
            for (a, there) in chosen.iter_mut().zip(lock(b).assign(&times, platforms, 0)) {
                a.sides = there.sides
            }
        }
        (chosen, turn)
    };
    let place = |((r, [behind, way, onward]), a): ((&Row, [Option<Way>; 3]), super::ways::Assignment)| {
        let standing = r.from == r.to;
        // (one that drives where nobody knows is where the answer has it)
        if !matches!(r.mode, 1 | 2 | 4 | 6 | 8)
            || if standing { behind.is_none() && onward.is_none() } else { way.is_none() }
        {
            return None;
        }
        let bits = |p: Place| [p.lat.to_bits(), p.lon.to_bits()];
        let all = [&behind, &way, &onward];
        let name = Name {
            mode: r.mode,
            texts: all.map(|w| w.as_ref().map(|w| w.text.clone())),
            spans: all.map(|w| w.as_ref().map_or([0; 2], |w| [w.start.to_bits(), w.end.to_bits()])),
            stops: [bits(r.from), bits(r.to)],
            sides: a.sides,
            start: a.starts[usize::from(behind.is_none())].map(|p| bits(p.geo())),
            reported: r.point.is_some(),
        };
        let mut s = lock(session);
        if let Some((placed, used)) = s.placed.hops.get_mut(&name) {
            *used = turn;
            // (their handles are looked after here, so that they hold for the next one too)
            placed.ways.iter_mut().flatten().for_each(|t| {
                t.reference();
            });
            return Some(placed.clone());
        }
        let v = Vehicle {
            mode: r.mode,
            from: point(r.from),
            to: point(r.to),
            standing,
            point: r.point.map(point),
            behind,
            way,
            onward,
            sides: a.sides,
        };
        let out = s.vehicle(g, platforms.unwrap_or(&none), &v, turn);
        let mut ways = [(&v.behind, out.behind), (&v.way, out.way), (&v.onward, out.onward)]
            .map(|(w, laid)| Some(Track::new(&w.as_ref()?.text, [w.as_ref()?.start, w.as_ref()?.end], laid?)));
        ways.iter_mut().flatten().for_each(|t| {
            if let Some(shape) = t.shape.filter(|_| r.mode == 1 && g.speeds.is_some()) {
                let known = s.placed.limits.entry(shape).or_insert_with(|| (t.limited(g), turn));
                known.1 = turn;
                t.limits.clone_from(&known.0)
            }
            t.reference();
        });
        let placed = Placed { ways, point: out.point.map(Point::geo) };
        s.placed.hops.insert(name, (placed.clone(), turn));
        Some(placed)
    };
    rows.iter().zip(ways).zip(chosen).map(place).collect()
}

/// `rows`: as many as were given, null for those that stay as they were sent. `oldest`: handles before it hold no more.
pub(super) fn place(session: &Mutex<Session>, g: &Graph, platforms: Option<&Platforms>, rows: &[Row]) -> Option<Value> {
    let placed: Vec<_> = lay(session, None, g, platforms, rows)
        .into_iter()
        .map(|p| {
            let Placed { ways, point } = p?;
            let [behind, way, onward] = ways.map(|t| t.map(|mut t| t.reference()));
            Some(json!({"behind":behind,"way":way,"onward":onward,"point":point}))
        })
        .collect();
    Some(json!({"oldest":body::oldest(),"rows":placed}))
}

/// `berths`: as for `lay`, for a host that keeps those apart because it lays all anew with each tile of the survey.
pub(super) fn own(
    session: &Mutex<Session>,
    berths: Option<&Mutex<Session>>,
    g: &Graph,
    platforms: Option<&Platforms>,
    mut rides: Vec<Trip>,
    linked: bool,
) -> Option<Vec<Hop>> {
    let rows: Vec<_> = (0..rides.len())
        .map(|k| {
            let Trip { id, hop: v } = &rides[k];
            let (mut behind, mut onward) = (v.behind.as_ref(), v.onward.as_ref().map(|o| (o.dep, &o.way)));
            if linked {
                behind = k.checked_sub(1).map(|k| &rides[k].hop.way);
                onward = rides.get(k + 1).map(|n| (n.hop.dep, &n.hop.way))
            }
            Row {
                id: id.clone(),
                mode: match v.mode {
                    Mode::Rail => 1,
                    Mode::Tram => 2,
                    Mode::Metro => 4,
                    Mode::Funicular => 6,
                    Mode::Rack => 8,
                    _ => 0,
                },
                from: v.from,
                to: v.to,
                point: None,
                dep: v.dep,
                arr: v.arr,
                t: None,
                behind: behind.and_then(Path::of),
                way: Path::of(&v.way),
                onward: onward.map(|(dep, w)| Next { dep, way: Path::of(w) }),
            }
        })
        .collect();
    for (Trip { hop: v, .. }, placed) in rides.iter_mut().zip(lay(session, berths, g, platforms, &rows)) {
        let Some(Placed { ways: [behind, way, onward], .. }) = placed else { continue };
        let put = |w: &mut HopWay, t: Option<Track>| {
            if let Some(t) = t.filter(|_| w.path.is_some()) {
                w.survey = Some(t.survey())
            }
        };
        put(&mut v.way, way);
        if let Some(w) = v.behind.as_mut() {
            put(w, behind)
        }
        if let Some(o) = v.onward.as_mut() {
            put(&mut o.way, onward)
        }
    }
    Some(rides.into_iter().map(|r| r.hop).collect())
}

/// A hop from one process to another: `t`: when the answer was right; `point`: where it was then, if that was measured.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Going {
    pub id: String,
    pub mode: i32,
    pub hop: Hop,
    pub t: Option<f64>,
    pub point: Option<Place>,
}
impl Going {
    fn row(&self) -> Row {
        let v = &self.hop;
        Row {
            id: self.id.clone(),
            mode: self.mode,
            from: v.from,
            to: v.to,
            point: self.point,
            dep: v.dep,
            arr: v.arr,
            t: self.t,
            behind: v.behind.as_ref().and_then(Path::of),
            way: Path::of(&v.way),
            onward: v.onward.as_ref().map(|o| Next { dep: o.dep, way: Path::of(&o.way) }),
        }
    }
    /// - Returns: whether it has any.
    fn take(&mut self, placed: Option<Placed>) -> bool {
        let Some(Placed { ways: [behind, way, onward], point }) = placed else { return false };
        let put = |w: Option<&mut HopWay>, t: Option<Track>| {
            if let Some((w, t)) = w.zip(t).filter(|(w, _)| w.path.is_some()) {
                w.survey = Some(t.survey())
            }
        };
        put(Some(&mut self.hop.way), way);
        put(self.hop.behind.as_mut(), behind);
        put(self.hop.onward.as_mut().map(|o| &mut o.way), onward);
        self.point = point.or(self.point);
        true
    }
}
/// The tracks of the country, for whoever lays vehicles on them (`vehicle_map::lines`).
pub struct Rails {
    graph: Graph,
    platforms: Option<Platforms>,
    session: Mutex<Session>,
}
impl Rails {
    /// The survey as it is shipped, which track each platform has, and how fast trains may go; the last two may lack.
    pub fn read(rails: &[u8], platforms: Option<&[u8]>, speeds: Option<&[u8]>) -> Option<Self> {
        let mut graph = Graph::read(&[rails])?;
        // (a survey in tiles has them in itself)
        graph.speeds = speeds.and_then(|f| super::survey::limits(f, graph.count())).or(graph.speeds);
        let platforms = platforms.and_then(|f| Platforms::read(f, Some(graph.count()), Some(graph.ids.len())));
        Some(Self { graph, platforms, session: Mutex::default() })
    }
    /// Each with the survey of its ways; whether it has any.
    pub fn lay(&self, rides: &mut [Going]) -> Vec<bool> {
        let rows: Vec<_> = rides.iter().map(Going::row).collect();
        let placed = lay(&self.session, None, &self.graph, self.platforms.as_ref(), &rows);
        rides.iter_mut().zip(placed).map(|(r, placed)| r.take(placed)).collect()
    }
    /// The same of a ride of one vehicle, whose hops follow each other.
    pub fn follow(&self, id: &str, hops: Vec<Hop>) -> Vec<Hop> {
        let rides = hops.into_iter().map(|hop| Trip { id: id.into(), hop }).collect();
        own(&self.session, None, &self.graph, self.platforms.as_ref(), rides, true).unwrap_or_default()
    }
}

/// The ways that hops of one map lie on. The same way is the same line in every answer: then nothing is measured again.
#[derive(Default)]
pub struct Drawn(HashMap<u64, (Option<Track>, u64)>, u64);
impl Drawn {
    /// Another answer begins: what the last few did not need goes.
    pub fn turn(&mut self) {
        self.1 += 1;
        let from = self.1.saturating_sub(4);
        self.0.retain(|_, (_, used)| *used >= from)
    }
    /// The ways of a hop on the lines that were laid for it, or else as they were sent: behind, now and next.
    pub fn ways(&mut self, v: &Hop) -> [Option<body::Way>; 3] {
        let behind = v.behind.as_ref().filter(|w| w.end >= 1.).and_then(|w| self.way(w));
        let now = if v.stands() { None } else { self.way(&v.way) };
        [behind, now, v.onward.as_ref().filter(|o| o.way.start <= 0.).and_then(|o| self.way(&o.way))]
    }
    fn way(&mut self, w: &HopWay) -> Option<body::Way> {
        let path = w.path.as_ref()?;
        let places = |l: &Points| l.0.iter().map(|p| [p.lat.to_bits(), p.lon.to_bits()]).collect::<Vec<_>>();
        let laid =
            w.survey.as_ref().map(|s| (places(&s.points), s.tail.as_ref().map(places), s.lead.as_ref().map(places)));
        let name = number((path.text(), [w.start, w.end].map(f64::to_bits), laid));
        let turn = self.1;
        let (track, used) = self.0.entry(name).or_insert_with(|| (Track::measured(w), turn));
        *used = turn;
        let mut way = track.as_mut()?.way()?;
        if path.is_guessed() {
            way.key = None
        }
        Some(way)
    }
}

pub fn ridden(v: &Hop) -> Option<Value> {
    v.way.survey.as_ref()?;
    let way = Track::measured(&v.way)?.reference();
    let behind = v.behind.as_ref().filter(|w| w.end >= 1.).and_then(Track::measured).map(|mut t| t.reference());
    let onward = v.onward.as_ref().filter(|o| o.way.start <= 0.).and_then(|o| {
        let way = Track::measured(&o.way)?.reference();
        Some(json!({"to":o.to,"seq":o.seq,"dep":o.dep,"arr":o.arr,"way":way}))
    });
    Some(json!({
        "oldest":body::oldest(),"from":v.from,"to":v.to,"seq":v.seq,"dep":v.dep,"arr":v.arr,
        "way":way,"behind":behind,"goesOn":onward.is_some(),"onward":onward,
        "marks":[v.marks.from,v.marks.to,v.marks.onward]
    }))
}
