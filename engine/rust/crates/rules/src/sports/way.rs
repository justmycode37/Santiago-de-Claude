//! Ways through an area: the quickest at each difficulty, and the area in which one is looked for.
use super::area::Area;
use super::trip::counted;
use super::network::{Found, Request, Step};
use super::wire::{Leg, LegKind, Ll, Pace, Route, Sport};

/// How ways are found in one area now.
pub(super) struct Routing<'a> {
    pub sport: Sport,
    pub area: &'a Area,
    pub pace: Pace,
    /// The waits at its lifts (`Request::waits`).
    pub waits: &'a [Option<f64>],
}

impl Routing<'_> {
    pub(super) fn request(&self, down: bool) -> Request<'_> {
        let climb = (self.sport == Sport::Mtb).then_some(self.pace.climb);
        Request { area: self.area, kmh: self.pace.kmh, climb, no_down: down, waits: self.waits }
    }
    /// A harder way is only offered when it is a minute quicker than the easier one before it, and harder than it.
    pub(super) fn options(&self, from: Ll, to: Ll, down: bool) -> Vec<Route> {
        let mut out: Vec<Route> = vec![];
        for r in self.request(down).routes(from, to).into_iter().map(|f| build(self.area, self.sport, f)) {
            let is_worth = out.last().is_none_or(|last| {
                let harder = if self.sport == Sport::Ski { r.hardest != last.hardest } else { r.hardest > last.hardest };
                harder && r.seconds < last.seconds - 60.
            });
            if is_worth {
                out.push(Route { counted: counted(self.sport, r.seconds, down), ..r });
            }
        }
        out
    }
}

fn join(leg: &mut Leg, o: Leg) {
    leg.metres += o.metres;
    leg.seconds += o.seconds;
    leg.up += o.up;
    leg.down += o.down;
    leg.line.extend(o.line.into_iter().skip(1));
}

/// The edges on one lift or way are one step, and so are steps of the same kind and name after each other.
pub(super) fn build(area: &Area, sport: Sport, found: Found) -> Route {
    let mut hardest = i32::from(sport == Sport::Ski);
    let mut legs: Vec<Leg> = vec![];
    let mut last = None;
    for e in &found.edges {
        let leg = leg(area, e, sport, &mut hardest);
        match legs.last_mut() {
            Some(before) if last == Some(e.f) || e.j => join(before, leg),
            _ => legs.push(leg),
        }
        last = Some(e.f);
    }
    let mut merged: Vec<Leg> = vec![];
    for l in legs {
        match merged.last_mut() {
            Some(p) if l.kind != LegKind::Walk && !l.name.is_empty() && same(p, &l) => join(p, l),
            _ => merged.push(l),
        }
    }
    let sum = |of: fn(&Leg) -> f64| merged.iter().map(of).sum();
    let (metres, up, down) = (sum(|l| l.metres), sum(|l| l.up), sum(|l| l.down));
    Route { seconds: found.seconds, counted: 0., metres, up, down, hardest, legs: merged }
}
fn same(a: &Leg, b: &Leg) -> bool {
    (a.kind, &a.name, &a.lift, a.grade) == (b.kind, &b.name, &b.lift, b.grade)
}
fn leg(area: &Area, e: &Step, sport: Sport, hardest: &mut i32) -> Leg {
    let (up, down) = (e.dz.max(0.), (-e.dz).max(0.));
    let mut leg = Leg {
        kind: LegKind::Walk,
        name: String::new(),
        lift: None,
        grade: None,
        metres: e.m,
        seconds: e.s,
        up,
        down,
        line: vec![e.a, e.b],
    };
    let Ok(f) = usize::try_from(e.f) else { return leg };
    if let Some(l) = area.lifts.get(f) {
        (leg.kind, leg.name, leg.lift, leg.line) = (LegKind::Lift, l.name.clone(), Some(l.kind.clone()), l.line.clone());
        if e.rev {
            leg.line.reverse();
        }
    } else {
        let w = &area.ways[f - area.lifts.len()];
        *hardest = w.counted(sport).max(*hardest);
        (leg.kind, leg.name, leg.grade) = (LegKind::Way, w.name.clone(), w.grade);
    }
    leg
}

/// The first of the areas with a way from the start, those that hold it alone. Without one the first of them, or the nearest. None: an area that
/// could not be read holds the start, or none was read.
pub(super) struct Picked<'a> {
    pub area: &'a Area,
    pub from: Option<Ll>,
    pub routes: Vec<Route>,
}
pub(super) fn pick<'a>(
    near: &[&'a Area],
    lost: &[super::wire::Bounds],
    start: Option<Ll>,
    you: Option<Ll>,
    route: impl Fn(&Area, Ll) -> Vec<Route>,
) -> Option<Picked<'a>> {
    let holds = |b: &super::wire::Bounds| start.or(you).is_some_and(|p| b.holds(p, super::area::REACH_M));
    let holding: Vec<_> = near.iter().copied().filter(|a| holds(&a.bounds)).collect();
    let from = start.or(you.filter(|_| !holding.is_empty()));
    if let Some(from) = from {
        for area in &holding {
            let routes = route(area, from);
            if !routes.is_empty() {
                return Some(Picked { area, from: Some(from), routes });
            }
        }
    }
    if lost.iter().any(holds) {
        return None;
    }
    let area = holding.first().or(near.first()).copied()?;
    Some(Picked { area, from, routes: vec![] })
}
