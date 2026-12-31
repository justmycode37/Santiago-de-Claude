//! Which coach to take, and by which doors, on trains that follow each other with only a change between.
//! One choice for the whole ride: the walks to the first train, at every change and from the last one, added up.
use super::doors::{self, Walk};
use super::{get, Model};
use crate::formation::berth::Train as Placed;
use crate::formation::{boardable, fits, sectors, sectors_of, Call, Coach, Fit, Formation, Missing, Point, COACH_M};
use kante_ways::Prefs;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::Arc;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Rides {
    cls: u8,
    #[serde(default)]
    prefs: Wishes,
    trains: Vec<Train>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Wishes {
    day: String,
    step_free: bool,
    wheelchair: bool,
    fewer_stairs: bool,
    no_escalators: bool,
    walk_kmh: Option<f64>,
}
impl Wishes {
    fn prefs(self) -> Prefs {
        let Self { day, step_free, wheelchair, fewer_stairs, no_escalators, walk_kmh } = self;
        // (a door is a place in the train: never one of another platform near it)
        Prefs { day, step_free, wheelchair, fewer_stairs, no_escalators, walk_kmh, timed: true }
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Train {
    /// As the engine has it. Without it only the nearest door can be found.
    formation: Option<Formation>,
    /// Where the part of the train goes that you need, when it divides on the way.
    section: Option<String>,
    /// One trip from end to end, so that a coach is the same at both.
    through: bool,
    board: End,
    alight: End,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct End {
    /// The opened station.
    station: Option<u64>,
    uic: String,
    r#ref: String,
    /// The sectors the timetable gives the train there: "A-D".
    #[serde(default)]
    sectors: String,
    /// Where the walk to the train starts, or the walk from it goes.
    walk: Option<Place>,
}
/// A place in the station, or beside it. Coordinates are in its metres.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize, Serialize)]
#[serde(default)]
struct Place {
    stop: Option<Platform>,
    entrance: Option<String>,
    #[cfg_attr(feature = "bindings", schemars(with = "Option<Vec<f64>>"))]
    xy: Option<Point>,
    level: Option<f64>,
    /// What signs and the timetable call the floor.
    number: Option<f64>,
    /// A bay without a name: the nearest of this stop, no further than so many metres.
    uic: Option<String>,
    tolerance: Option<f64>,
    outside: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Serialize)]
struct Platform {
    uic: Option<String>,
    r#ref: String,
    sector: Option<String>,
    #[cfg_attr(feature = "bindings", schemars(with = "Option<Vec<f64>>"))]
    at: Option<Point>,
}

impl End {
    fn walk(&self) -> Value {
        let Some(p) = &self.walk else { return Value::Null };
        let mut place = json!(p);
        // A bare position is outside of the station: who comes from there right at a door goes through it.
        let named = p.stop.is_some() || p.entrance.is_some() || p.tolerance.is_some();
        if p.xy.is_some() && !named && p.level.is_none() && p.number.is_none() {
            place["outside"] = true.into();
        }
        place
    }
}

/// What to say of a train where you get on (the nearest door if no coach is known to be right) and where you get off
/// (nothing if it may be another coach there).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Plans {
    board: Option<Plan>,
    alight: Option<Plan>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Serialize)]
struct Plan {
    coach: Option<String>,
    missing: Option<Missing>,
    /// The walks the choice weighed.
    weighed: Vec<Side>,
    board: Option<At>,
    alight: Option<At>,
    nearest: Option<Nearest>,
    /// How the train was laid for the nearest door, where its coaches are not known.
    lay: Option<Lay>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "lowercase")]
enum Side {
    In,
    Out,
}
/// Not a coach of your class but the nearest door of the train: of its coaches ("formation"), over the timetable's
/// "sectors", or of four coaches where the way reaches the platform ("arrival").
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "lowercase")]
enum Nearest {
    Formation,
    Sectors,
    Arrival,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Serialize)]
struct At {
    /// The coach by its place in the train.
    idx: u32,
    door: Option<Door>,
    seconds: Option<u32>,
}
impl At {
    fn new(idx: usize, door: Option<&Value>, seconds: Option<u32>) -> Self {
        Self { idx: idx as u32, door: door.and_then(|d| Door::deserialize(d).ok()), seconds }
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Serialize)]
struct Door {
    /// Metres along the track.
    s: f64,
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<f64>"))]
    xy: Point,
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<f64>"))]
    inside: Point,
    sector: Option<String>,
}

/// The way to or from a coach by its best door.
#[derive(Clone)]
struct Way {
    door: Value,
    seconds: u32,
    rank: f64,
}
/// For each coach in question; nothing at all where no walk is known.
type Ways = Option<Vec<Option<Way>>>;
fn ranks(side: &Ways) -> Option<Costs> {
    Some(side.as_ref()?.iter().map(|w| Some(w.as_ref()?.rank)).collect())
}

fn stop(end: &End, door: &Door) -> Value {
    json!({"stop":{"uic":end.uic,"ref":end.r#ref,"at":door.xy,"sector":door.sector}})
}

/// A train at a platform whose place there is known.
struct Berth<'a> {
    model: Arc<Model>,
    end: &'a End,
    layout: Value,
}
impl<'a> Berth<'a> {
    fn new(end: &'a End, coaches: Option<Vec<Coach>>, lay: &Lay) -> Option<Self> {
        let model = get(end.station?)?;
        let Lay { sectors, around, max_len } = lay.clone();
        let train = Placed { r#ref: end.r#ref.clone(), coaches, sectors, approx: false, around, max_len };
        let layout = model.berths.train(train).filter(|l| l["guessed"] != true)?;
        Some(Self { model, end, layout })
    }
    fn cars(&self) -> Vec<usize> {
        let cars = self.layout["cars"].as_array().into_iter().flatten();
        cars.filter_map(|c| Some(c["idx"].as_u64()? as usize)).collect()
    }
    fn doors(&self, idx: usize) -> &[Value] {
        let mut cars = self.layout["cars"].as_array().into_iter().flatten();
        cars.find(|c| c["idx"] == idx).and_then(|c| c["doors"].as_array()).map_or(&[], Vec::as_slice)
    }
    /// As an end of a walk: the doors of these coaches.
    fn place(&self, coaches: &[usize], exact: bool) -> Value {
        let doors: Vec<_> = coaches.iter().map(|&c| self.doors(c)).collect();
        json!({"stop":{"uic":self.end.uic,"ref":self.end.r#ref},"doors":doors,"exact":exact})
    }
    fn way(&self, idx: usize, door: usize, w: &Walk) -> Way {
        Way { door: self.doors(idx)[door].clone(), seconds: w.seconds, rank: w.rank }
    }
    fn side(&self, coaches: &[usize], walk: &Value, on: bool, prefs: &Prefs) -> Ways {
        if walk.is_null() {
            return None;
        }
        let (train, graph) = (self.place(coaches, false), &self.model.graph);
        let walks: Vec<_> = if on {
            doors::walks(graph, walk, &train, prefs).swap_remove(0)
        } else {
            doors::walks(graph, &train, walk, prefs).into_iter().map(|mut row| row.swap_remove(0)).collect()
        };
        let way = |(&c, w): (&usize, &Option<Walk>)| w.as_ref().map(|w| self.way(c, if on { w.to } else { w.from }, w));
        Some(coaches.iter().zip(&walks).map(way).collect())
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Lay {
    sectors: Vec<String>,
    #[cfg_attr(feature = "bindings", schemars(with = "Option<Vec<f64>>"))]
    around: Option<Point>,
    max_len: Option<f64>,
}

/// A train with what is known of its coaches.
struct Stage<'a> {
    train: &'a Train,
    on: Option<Vec<Coach>>,
    fits: Result<Vec<Fit>, Option<Missing>>,
    board: Option<Berth<'a>>,
    alight: Option<Berth<'a>>,
    /// The coaches are known where you get off, too.
    whole: bool,
}
impl<'a> Stage<'a> {
    fn new(t: &'a Train, cls: u8, wheelchair: bool) -> Self {
        let coaches = |uic: &str, to: Option<&str>, arriving: bool, section: &Option<String>| {
            let to_uic = to.map(str::to_owned);
            let call = Call { uic: uic.into(), arriving, to_uic, section: section.clone() };
            Some(call.coaches(t.formation.as_ref()?)).filter(|c| sectors_of(c))
        };
        let goal = Some(t.alight.uic.as_str()).filter(|uic| !uic.is_empty());
        let on = coaches(&t.board.uic, goal, false, &t.section);
        let off = if t.through { coaches(&t.alight.uic, None, true, &None) } else { None };
        let fits = on.as_ref().ok_or(None).and_then(|on| fits(on, off.as_deref(), cls, wheelchair).map_err(Some));
        let berth = |end, list: &Option<Vec<Coach>>| {
            Berth::new(end, Some(list.clone().filter(|_| fits.is_ok())?), &Lay::default())
        };
        let (board, alight, whole) = (berth(&t.board, &on), berth(&t.alight, &off), off.is_some());
        Self { train: t, on, fits, board, alight, whole }
    }
    fn on(&self) -> Vec<usize> {
        self.fits.iter().flatten().map(|f| f.on).collect()
    }
    fn off(&self) -> Vec<usize> {
        self.fits.iter().flatten().filter_map(|f| f.off).collect()
    }
    fn plan(&self, pick: usize, board: Option<&Way>, alight: Option<&Way>, weighed: [bool; 2]) -> Plan {
        let Ok(fits) = &self.fits else { return Plan::default() };
        // (without a walk there: the first door)
        let at = |berth: &Option<Berth>, idx: usize, way: Option<&Way>| {
            let first = || berth.as_ref()?.doors(idx).first();
            At::new(idx, way.map(|w| &w.door).or_else(first), way.map(|w| w.seconds))
        };
        let fit = &fits[pick];
        Plan {
            coach: Some(fit.id.clone()),
            weighed: said(weighed),
            board: Some(at(&self.board, fit.on, board)),
            alight: fit.off.map(|idx| at(&self.alight, idx, alight)),
            ..Plan::default()
        }
    }

    /// This train alone, boarded from `walk`.
    fn alone(&self, walk: &Value, prefs: &Prefs) -> Option<Plan> {
        if let Err(missing) = self.fits {
            return Some(Plan { missing: Some(missing?), ..Plan::default() });
        }
        let on = self.board.as_ref().and_then(|b| b.side(&self.on(), walk, true, prefs));
        let off = self.alight.as_ref().and_then(|b| b.side(&self.off(), &self.train.alight.walk(), false, prefs));
        let weighed = [on.is_some(), off.is_some()];
        let Some(i) = pick(self.on().len(), ranks(&on), ranks(&off)) else {
            return Some(Plan { missing: Some(Missing::Unreachable), weighed: said(weighed), ..Plan::default() });
        };
        let way = |side: &'_ Ways| side.as_ref().and_then(|s| s[i].clone());
        Some(self.plan(i, way(&on).as_ref(), way(&off).as_ref(), weighed))
    }

    /// Where no coach has a place for you: the door of the train nearest the way.
    fn nearest(&self, walk: &Value, missing: Option<Missing>, prefs: &Prefs) -> Option<Plan> {
        let end = &self.train.board;
        let list = self.on.as_deref();
        let open = boardable(list.unwrap_or_default(), self.train.section.is_some(), list.and(missing))?;
        if walk.is_null() {
            return None;
        }
        let model = get(end.station?)?;
        let mut lay = Lay { sectors: sectors(&end.sectors), ..Lay::default() };
        let nearest = if list.is_some() {
            lay = Lay::default();
            Nearest::Formation
        } else if !lay.sectors.is_empty() {
            Nearest::Sectors
        } else {
            let platform = json!({"stop":{"uic":end.uic,"ref":end.r#ref}});
            let way = model.graph.route(walk, &platform, prefs).ok();
            let around = way.and_then(|r| r.pts.last().map(|p| Point(p[0], p[1])));
            lay = Lay { sectors: model.berths.sectors(&end.r#ref), around, max_len: Some(4. * COACH_M) };
            Nearest::Arrival
        };
        let berth = Berth::new(end, self.on.clone(), &lay)?;
        let mut cars = berth.cars();
        cars.retain(|i| list.is_none() || open.contains(i));
        let row = doors::walks(&model.graph, walk, &berth.place(&cars, true), prefs).swap_remove(0);
        let all = cars.iter().zip(&row).filter_map(|(&idx, w)| Some((idx, w.as_ref()?)));
        let (idx, w) = all.min_by(|a, b| a.1.rank.total_cmp(&b.1.rank))?;
        Some(Plan {
            coach: list.map(|l| l[idx].id().to_owned()),
            missing,
            weighed: vec![Side::In],
            board: Some(At::new(idx, Some(&berth.doors(idx)[w.to]), Some(w.seconds))),
            nearest: Some(nearest),
            lay: list.is_none().then_some(lay),
            ..Plan::default()
        })
    }
}
fn said(weighed: [bool; 2]) -> Vec<Side> {
    [Side::In, Side::Out].into_iter().zip(weighed).filter_map(|(s, on)| on.then_some(s)).collect()
}

/// A change from train to train: the trains, and the walks from each coach in question to each.
struct Change {
    walks: Vec<Vec<Option<[Way; 2]>>>,
}
impl Change {
    fn new(a: &Stage, b: &Stage, prefs: &Prefs) -> Option<Self> {
        let (from, to) = (a.alight.as_ref()?, b.board.as_ref()?);
        if from.end.station != to.end.station {
            return None;
        }
        let (off, on) = (a.off(), b.on());
        let walks = doors::walks(&from.model.graph, &from.place(&off, false), &to.place(&on, false), prefs);
        let pair = |i: usize, j: usize, w: &Walk| [from.way(off[i], w.from, w), to.way(on[j], w.to, w)];
        let row = |(i, row): (usize, &Vec<Option<Walk>>)| {
            row.iter().enumerate().map(|(j, w)| Some(pair(i, j, w.as_ref()?))).collect()
        };
        Some(Self { walks: walks.iter().enumerate().map(row).collect() })
    }
    fn ranks(&self) -> Vec<Costs> {
        self.walks.iter().map(|row| row.iter().map(|w| Some(w.as_ref()?[0].rank)).collect()).collect()
    }
}

impl Rides {
    /// For each train.
    pub fn plans(self) -> Vec<Plans> {
        let prefs = self.prefs.prefs();
        let stages: Vec<_> = self.trains.iter().map(|t| Stage::new(t, self.cls, prefs.wheelchair)).collect();
        let row = row(&stages, &prefs);
        let mut plans: Vec<Option<Plan>> = vec![];
        let mut out = vec![];
        for (k, s) in stages.iter().enumerate() {
            // From the door of the train before, where its coach is known.
            let before = k.checked_sub(1).and_then(|j| {
                let end = &stages[j].train.alight;
                let same = end.station.is_some() && end.station == s.train.board.station;
                let door = plans[j].as_ref().filter(|_| same)?.alight.as_ref()?.door.as_ref()?;
                Some(stop(end, door))
            });
            let walk = before.unwrap_or_else(|| s.train.board.walk());
            let plan = match &row {
                Some(row) => Some(row[k].clone()),
                None => s.alone(&walk, &prefs),
            };
            let door = plan.as_ref().and_then(|p| p.board.as_ref()?.door.as_ref()).is_some();
            let missing = plan.as_ref().and_then(|p| p.missing);
            let nearest = if door { None } else { s.nearest(&walk, missing, &prefs) };
            let alight = plan.clone().filter(|_| s.train.through);
            out.push(Plans { board: nearest.or_else(|| plan.clone()), alight });
            plans.push(plan);
        }
        out
    }
}

/// The coaches of all trains together, if they are known at every end.
fn row(s: &[Stage], prefs: &Prefs) -> Option<Vec<Plan>> {
    if s.len() < 2 || s.iter().any(|s| s.fits.is_err() || !s.whole) {
        return None;
    }
    let (head, tail) = (s.first()?, s.last()?);
    let first = head.board.as_ref().and_then(|b| b.side(&head.on(), &head.train.board.walk(), true, prefs));
    let last = tail.alight.as_ref().and_then(|b| b.side(&tail.off(), &tail.train.alight.walk(), false, prefs));
    let changes: Vec<_> = s.windows(2).map(|w| Change::new(&w[0], &w[1], prefs)).collect();
    let path = Chain {
        counts: s.iter().map(|s| s.on().len()).collect(),
        first: ranks(&first),
        last: ranks(&last),
        changes: changes.iter().map(|c| Some(c.as_ref()?.ranks())).collect(),
    }
    .path()?;
    let plan = |k: usize| {
        let (at, end) = (path[k], s.len() - 1);
        let hop = |k: usize| changes[k].as_ref().and_then(|c| c.walks[path[k]][path[k + 1]].as_ref());
        let outer = |side: &'_ Ways| side.as_ref().and_then(|s| s[at].clone());
        let on = if k == 0 { outer(&first) } else { hop(k - 1).map(|w| w[1].clone()) };
        let off = if k == end { outer(&last) } else { hop(k).map(|w| w[0].clone()) };
        let weighed = [
            if k == 0 { first.is_some() } else { changes[k - 1].is_some() },
            if k == end { last.is_some() } else { changes[k].is_some() },
        ];
        s[k].plan(at, on.as_ref(), off.as_ref(), weighed)
    };
    Some((0..s.len()).map(plan).collect())
}

type Costs = Vec<Option<f64>>;

/// The coach with the shortest walk in plus out. A side that was not weighed does not count. A coach without a walk on
/// a side that was cannot be taken. Ties: the shorter walk in, then the order given.
fn pick(count: usize, on: Option<Costs>, off: Option<Costs>) -> Option<usize> {
    let cost = |side: &Option<Costs>, i: usize| side.as_ref().map_or(Some(0.), |s| s[i]);
    let mut best = None;
    let (mut cheapest, mut walk_in) = (f64::INFINITY, f64::INFINITY);
    for i in 0..count {
        let (Some(a), Some(b)) = (cost(&on, i), cost(&off, i)) else { continue };
        if a + b < cheapest - 0.5 || ((a + b - cheapest).abs() <= 0.5 && a < walk_in) {
            (best, cheapest, walk_in) = (Some(i), a + b, a);
        }
    }
    best
}

/// What each walk costs, by the places of the coaches in question.
struct Chain {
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

#[test]
fn walks_that_are_not_known_do_not_count_and_missing_ones_rule_out() {
    let side = |costs: &[f64]| Some(costs.iter().map(|&c| Some(c).filter(|c| c.is_finite())).collect());
    let none = f64::INFINITY;
    assert_eq!(pick(2, side(&[10., 20.]), side(&[none, none])), None);
    assert_eq!(pick(2, side(&[10., 20.]), side(&[none, 5.])), Some(1));
    assert_eq!(pick(2, side(&[10., 9.]), side(&[1., 2.4])), Some(1));
    assert_eq!(pick(2, None, None), Some(0));
    let path = |counts: &[usize], first, changes| Chain { counts: counts.into(), first, last: None, changes }.path();
    let hops = vec![Some(vec![vec![None, Some(11.)], vec![Some(1.), Some(8.)]]), None];
    assert_eq!(path(&[2, 2, 1], side(&[3., 5.]), hops), Some(vec![1, 0, 0]));
    assert_eq!(path(&[1, 1], None, vec![Some(vec![vec![None]])]), None);
}
