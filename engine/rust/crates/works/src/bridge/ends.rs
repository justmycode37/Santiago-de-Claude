//! Where a bridge begins and ends: how its road goes over into the ground's own, its abutments, and the bank behind one whose way
//! lies on none.
use super::deck::{Drawn, Edge, Top, WIDENS};
use super::file::Way;
use super::joints::End;
use super::mesh::{Corner, Layer, Maker, BODY, EARTH, LAID};
use crate::line::Line;
use crate::{cross, right, smooth, through, upto, UP};
use glam::{DVec2, DVec3, Vec2Swizzles as _, Vec3Swizzles as _};
use rustc_hash::FxHashSet;

/// Metres a parapet goes on beyond the deck's end, on the walls beside its road; and beside a path, which fades into the land
/// sooner.
const BEYOND: f64 = 4.;
const SHORTLY: f64 = 2.;
/// Metres that lies on the deck's own end, and above it: the two only side by side would each be rounded to the mesh's step
/// (2.7 cm), and the end's wall would show between them as a fine line across the road.
pub const LAPS: f64 = 0.3;
const CLEARS: f64 = 0.01;
/// Metres beside a road from which on that is a pavement, not only the deck's rim.
const PAVED: f64 = 0.9;
/// Metres the land may be off for a bank to be told from a wall. On coarser land the wall round a tunnel's mouth is spread over ten
/// metres, and no steeper than a bank.
pub const TELLING: f64 = 1.;

/// A slip road that runs out beside a carriageway there (`lanes`).
#[derive(Clone)]
pub struct RestLane {
    /// Metres of the line that are not the survey's; the last ones of those along which it has no parapet on the carriageway's side,
    /// along which that side lies on the carriageway, and along which it has no line there.
    pub long: f64,
    pub wall: f64,
    pub over: f64,
    pub tip: f64,
    /// That side is its right one, as the line runs.
    pub is_right: bool,
    /// The carriageway's pieces.
    pub onto: FxHashSet<usize>,
}
/// A line as high as it is drawn, and how it lies at its ends.
#[derive(Clone)]
pub struct Rest {
    pub line: Line,
    /// The first and the last end is on the land, or a bank covers it, and what runs there goes on on that.
    pub lands: [bool; 2],
    /// … or it is far above it, and nothing goes on.
    pub hangs: [bool; 2],
    /// Metres the walls to its left and its right, as the line runs, stay as high as the deck behind each end: as far as what they
    /// hold goes on there.
    pub walls: [DVec2; 2],
    pub lanes: [Option<RestLane>; 2],
    /// Metres the line begins before the survey's.
    pub start: f64,
}
impl Rest {
    pub fn new(line: Line) -> Self {
        let walls = [DVec2::splat(BEYOND); 2];
        Self { line, lands: [false; 2], hangs: [false; 2], walls, lanes: [None, None], start: 0. }
    }
    /// Where it stands on its own: a lane beside a carriageway is held by what holds that.
    pub fn free(&self) -> [f64; 2] {
        let long = |e: usize| self.lanes[e].as_ref().map_or(0., |l| l.long);
        [long(0), long(0).max(self.line.length() - long(1))]
    }
    /// Whether a side lies on a carriageway so many metres along a line that is this one there: then it has no edge. Less than none:
    /// its left one; more: its right one.
    /// - `line`: whether its line has ended there, too: that goes on to the carriageway's
    pub fn open(&self, s: f64, whole: f64, line: bool) -> i32 {
        for (e, lane) in self.lanes.iter().enumerate() {
            let Some(lane) = lane else { continue };
            if (if e == 0 { s } else { whole - s }) < (if line { lane.tip } else { lane.over }) + 0.01 {
                return if lane.is_right { 1 } else { -1 };
            }
        }
        0
    }
}

/// The part of a deck that is drawn over the land because that is higher there (`apron`): a place every metre from its end inwards,
/// and how far it reaches to both sides.
pub struct Cover {
    rows: Vec<crate::line::Spot>,
    reach: f64,
}
impl Cover {
    fn new(line: &Line, e: usize, long: f64) -> Self {
        Self { rows: through(0., long, 1.).map(|s| line.from(e, s)).collect(), reach: long + line.widest() }
    }
    fn is_near(&self, p: DVec3, far: f64) -> bool {
        p.xy().distance(self.rows[0].p.xy()) < self.reach + far
    }
    fn holds(&self, p: DVec3) -> bool {
        self.rows.iter().any(|r| {
            let v = (p - r.p).xy();
            let x = cross(v, r.d);
            v.dot(r.d).abs() < 0.6 && x > -r.sides.x && x < r.sides.y && (p.z - r.p.z).abs() < 1.
        })
    }
}

/// Metres the land may be higher than a deck's end so many metres behind that, for a hump or a bank right behind it.
fn hump(s: f64) -> f64 {
    1. + 0.15 * s.max(0.)
}
/// Whether the land goes up there as no road does, so many metres behind a deck's end: it is over the deck, by more than a hump or a
/// bank right behind it is, and steep. A tunnel begins there, or a rock face or a wall stands there.
/// - `over`: metres the land is higher than the deck's end
/// - `rise`: metres it goes up from a place `run` metres before; none: there is none, the deck ends there
fn is_front(over: f64, s: f64, rise: Option<f64>, run: f64) -> bool {
    over > hump(s) && rise.is_none_or(|r| r > 1.2 * run)
}

/// A place across a way (-1…1), and metres behind the deck's end at which it stops there.
type Stop = (f64, f64);
/// Of places across a way only those at which the line of its stops bends by more than 5 cm, these, and where that line comes past
/// the row from which on there is any of it: each is a column of the mesh.
fn bends(all: &[Stop], across: &[f64], asked: f64) -> Vec<Stop> {
    // (where it would stop there, on a straight line between two others)
    let between = |a: Stop, b: Stop, t: f64| if a.1 == b.1 { a.1 } else { a.1 + (b.1 - a.1) * (t - a.0) / (b.0 - a.0) };
    let (mut out, mut i) = (vec![all[0]], 0);
    while i < all.len() - 1 {
        let mut j = i + 1;
        let is_straight = |j: usize| {
            all[i..=j].iter().all(|p| {
                let s = between(all[i], all[j + 1], p.0);
                p.1 == s || (p.1 - s).abs() < 0.05
            })
        };
        while j + 1 < all.len() && is_straight(j) {
            j += 1;
        }
        out.push(all[j]);
        i = j;
    }
    for &t in across {
        let Some(k) = out.iter().position(|p| p.0 > t - 1e-6).filter(|k| *k > 0 && out[*k].0 > t + 1e-6) else {
            continue;
        };
        let s = between(out[k - 1], out[k], t);
        if out[k - 1].1 == out[k].1 || s.is_finite() {
            out.insert(k, (t, s));
        }
    }
    for k in (1..out.len()).rev() {
        let (a, b) = (out[k - 1], out[k]);
        if a.1.is_finite() && b.1.is_finite() && a.1.min(b.1) < asked && a.1.max(b.1) > asked + 0.05 {
            out.insert(k, (a.0 + (b.0 - a.0) * (asked - a.1) / (b.1 - a.1), asked));
        }
    }
    out
}

/// A place of what goes on behind a deck's end.
struct Spot {
    q: DVec2,
    /// Metres to the right of the middle; the deck's height there; the middle of what is painted on it, and how far that reaches.
    x: f64,
    deck: f64,
    middle: f64,
    paint: f64,
}

impl Maker<'_> {
    /// Metres before an end from which on the land is higher than the deck: a bank covers the last ones, or the land's model has a
    /// hump there.
    fn sunk(&self, line: &Line, e: usize) -> f64 {
        let mut from = 0.;
        for s in through(1., 20_f64.min(line.length() / 2.), 1.) {
            if self.base.clear(line.from(e, s).p) < -0.06 {
                from = s;
            } else if s > from + 6. {
                break;
            }
        }
        from
    }
    /// Metres before an end from which on something else is drawn over the land and would lie on this one, too: the slab it is on,
    /// which is lower and goes under the land sooner; under rails their road.
    fn covered(&self, line: &Line, e: usize) -> f64 {
        let near: Vec<_> = self.covers.iter().filter(|c| c.is_near(line.tip(e), 6.)).collect();
        let mut from = 0.;
        for s in through(0., line.length(), 0.5) {
            let p = line.from(e, s).p;
            if near.iter().any(|c| c.holds(p)) {
                from = s + 0.5;
            } else if near.is_empty() || s > from + 6. {
                break;
            }
        }
        from.min(line.length())
    }

    /// What runs on the deck goes on a little on the land and fades there into the ground's own picture of it: so one becomes the
    /// other without a cut, whichever is a little wider, whiter or further to the side.
    /// - `fades`: false: another deck goes on there; then it is only drawn over what covers it before that
    /// - `over`: metres it lies on the deck's own end
    pub fn apron(&mut self, d: &Drawn, e: usize, top: &Top, fades: bool, over: f64) {
        let tone = top.tone;
        if !self.base.whole {
            return;
        }
        // Where the land is higher than the deck before its end already, it is on that from there on.
        let sunk = if fades { self.sunk(&d.line, e) } else { 0. };
        let from = sunk.max(self.covered(&d.line, e));
        if !fades && from <= 0. {
            return;
        }
        let whole = d.line.length();
        let begin = from.max(over.min(whole / 2.));
        if begin > 0. {
            self.covers.push(Cover::new(&d.line, e, begin));
        }
        let back = whole.min(8.);
        let (at, before, sign) = (d.line.from(e, 0.), d.line.from(e, back), if e == 0 { -1. } else { 1. });
        let is_short = tone == Way::Path as u8 || tone == Way::Stairs as u8 || tone == BODY;
        // (it goes on in the bend it comes in)
        let (out, was) = (at.d * sign, before.d * sign);
        let turn = (cross(was, out).atan2(was.dot(out)) / back.max(4.)).clamp(-0.02, 0.02);
        let turned = |s: DVec2| if e == 0 { s.yx() } else { s };
        let rims = turned(top.margins);
        // How far it reaches to both sides, the middle of what is painted on it and how far that reaches, so many metres before the
        // deck's end: as that has it there.
        let wide = |s: f64, a: DVec2| {
            let sides = turned(a);
            let w = sides - rims;
            let half = ((w.x + w.y) / 2.).max(0.1);
            let is_narrower = top.painted > 0. && top.painted < top.width - 0.1;
            let less = (half.min(top.painted / 2.) - half) * (1. - smooth(s / WIDENS.min(whole / 3.)));
            (sides, (w.x - w.y) / 2., half + if is_narrower { less } else { 0. })
        };
        let (sides, middle, paint) = wide(0., at.sides);
        // Up to 3 m behind the end it goes straight to the land, over what has fallen away there (`bank`).
        let reach = 3.;
        let behind: &[(f64, f64)] = if !fades {
            &[(0., 1.)]
        } else if is_short {
            &[(0., 1.), (1., 1.), (2., 0.6), (3., 0.)]
        } else {
            &[(0., 1.), (1., 1.), (2., 1.), (3., 1.), (4.6, 0.75), (6.6, 0.3), (9., 0.)]
        };
        let columns: Vec<(f64, f64)> = upto(-begin, 0., 1.25).map(|s| (s, 1.)).chain(behind.iter().copied()).collect();
        let on = |s: f64| {
            let a = turn * s;
            let (go, along) = (DVec2::from_angle(a / 2.).rotate(out), DVec2::from_angle(a).rotate(out));
            (at.p.xy() + go * s, right(along))
        };
        // A place of it so many metres behind the deck's end (before it: less than none), to its left (up to -1: its edge there) or its
        // right (up to 1).
        let spot = |s: f64, t: f64| {
            if s >= 0. {
                let ((p, side), x) = (on(s), t * if t < 0. { sides.x } else { sides.y });
                return Spot { q: p + side * x, x, deck: at.p.z, middle, paint };
            }
            let a = d.line.from(e, -s);
            let (sides, middle, paint) = wide(-s, a.sides);
            let x = t * if t < 0. { sides.x } else { sides.y };
            Spot { q: a.p.xy() + right(a.d) * sign * x, x, deck: a.p.z, middle, paint }
        };
        // (on the deck's own end nobody asks for the land)
        let asked = if from > 0. { -begin } else { 0. };
        // (a wide pavement beside the road ends sooner than that, softly from its outer edge on: the ground's picture has none, and its
        // corners would lie on that as a white sheet)
        let paved =
            [(rims.x, sides.x), (rims.y, sides.y)]
                .map(|(rim, side)| if rim > PAVED { (side - rim + 0.3) / side } else { 1. });
        let mut across = if sides.x + sides.y > 4.5 { vec![-1., 0., 1.] } else { vec![-1., 1.] };
        across.extend([-paved[0], paved[1]].into_iter().filter(|t| t.abs() < 1.));
        across.sort_by(f64::total_cmp);
        let is_there = |t: f64, s: f64, over: f64| {
            let edge = paved[usize::from(t >= 0.)];
            if edge >= 1. || s <= 0. || t.abs() <= edge {
                return 1.;
            }
            // (what is held by a wall over fallen land stays, or one would look in behind that)
            1. - (t.abs() - edge) / (1. - edge) * (s / 3.).min(1.) * (1. - (over - 0.1) / 0.3).clamp(0., 1.)
        };
        let known: Vec<Vec<Option<f64>>> =
            columns
                .iter()
                .map(|c| {
                    if c.0 < asked {
                        vec![]
                    } else {
                        across.iter().map(|t| self.base.ground(spot(c.0, *t).q)).collect()
                    }
                })
                .collect();
        let rows: Vec<f64> = columns.iter().map(|c| c.0).collect();
        let kind = Way::ALL.get(usize::from(tone)).copied();
        let front = self.front(&rows, &known, &across, asked, kind, sides.x + sides.y, &spot);
        let is_mouth = front.as_ref().is_some_and(|f| f.1);
        let mut stops: Option<Vec<f64>> = None;
        if let Some((places, _)) = front {
            (across, stops) = (places.iter().map(|p| p.0).collect(), Some(places.iter().map(|p| p.1).collect()));
        }
        let goal = on(reach);
        let middling = self.base.ground(goal.0).unwrap_or(at.p.z);
        // (a road is as high at its edges as in its middle, also where the land beside it has fallen away: the walls hold it there,
        // `abutment`)
        let goals: Vec<(f64, f64)> = across
            .iter()
            .map(|t| {
                let q = goal.0 + goal.1 * (t * if *t < 0. { sides.x } else { sides.y });
                let g = self.base.ground(q).unwrap_or(at.p.z) + 0.05;
                (g, (middling + 0.05 - g).max(0.))
            })
            .collect();
        // The lines along its edges end soon, for the ground has its own from there on, and at a crossroads none; and so does the rim
        // of its slab. Only where a wall holds the road they go on as far as that.
        let is_lined = (Way::Motorway as u8..=Way::Lane as u8).contains(&tone);
        let n = across.len();
        let (mut held, mut last): ([f64; 2], Vec<Option<usize>>) = ([0.; 2], vec![]);
        self.layer = Layer::Laid;
        for (k, &(s, there)) in columns.iter().enumerate() {
            // A place of this row, or where it stops before that; none: there is nothing of it at all.
            struct Place {
                p: DVec3,
                s: f64,
                land: f64,
                beside: f64,
                paint: f64,
            }
            let place = |c: usize| {
                let stop = stops.as_ref().map(|all| all[c]);
                if stop.is_some_and(|x| x < asked) {
                    return None;
                }
                let s = stop.map_or(s, |x| s.min(x));
                let a = spot(s, across[c]);
                let beside = (a.x + a.middle) * sign;
                let at = |z: f64, land: f64| Some(Place { p: a.q.extend(z), s, land, beside, paint: a.paint });
                if s < asked {
                    return at(a.deck + CLEARS, a.deck);
                }
                // (right at a front the land may be the hill's already)
                let steady = match stop {
                    Some(x) if s >= x => self.base.ground(spot(s - 0.5, across[c]).q).unwrap_or(a.deck) + 0.3,
                    _ => f64::INFINITY,
                };
                // (before a tunnel it goes into the hill, not up on that: on coarse land the wall round the mouth begins some metres before
                // its front)
                let most = if is_mouth { a.deck + hump(s) } else { f64::INFINITY };
                let own = if stop.is_none() { known[k][c] } else { self.base.ground(a.q) };
                let land = steady.min(most).min(own.unwrap_or(a.deck)) + 0.05;
                if s < 0. {
                    return at((a.deck + CLEARS).max(land), land);
                }
                // (what is held by a short wall comes down behind that)
                let falls = if is_short { 1. - (s - SHORTLY) } else { 1. - (s - BEYOND) / 5. };
                let goal = goals[c].0 + goals[c].1 * falls.clamp(0., 1.);
                // (the deck's own end is level, and then it is as the land is)
                let z = if s == 0. && from == 0. {
                    a.deck + if begin > 0. { CLEARS } else { 0. }
                } else {
                    (a.deck + (a.deck.min(goal) - a.deck) * (s / reach).min(1.)).max(land)
                };
                at(z, land)
            };
            let row: Vec<_> = (0..n).map(place).collect();
            if (0. ..=BEYOND).contains(&s) {
                for (held, r) in held.iter_mut().zip([&row[0], &row[n - 1]]) {
                    if *held >= s - 1. && r.as_ref().is_some_and(|r| r.p.z - r.land > 0.25) {
                        *held = s;
                    }
                }
            }
            let mut now: Vec<Option<usize>> = vec![];
            for (c, r) in row.iter().enumerate() {
                let Some(r) = r else {
                    now.push(None);
                    continue;
                };
                // (where it stops before this row it may have done so before the last one, too)
                if k > 0 && stops.as_ref().is_some_and(|x| x[c] <= columns[k - 1].0) {
                    now.push(last[c]);
                    continue;
                }
                let lined = |held: f64| {
                    if r.s >= 0. && (is_lined || tone == BODY) {
                        (1. - (r.s - held) / 1.5).max(0.)
                    } else {
                        1.
                    }
                };
                let (left, right) = (lined(held[0]), lined(held[1]));
                let line = (left + right) / 2. + (right - left) / 2. * across[c];
                let share = if r.s < s && k > 0 {
                    let (was, before) = columns[k - 1];
                    before + (there - before) * (r.s - was) / (s - was)
                } else {
                    there
                };
                let much = share * is_there(across[c], r.s, r.p.z - r.land);
                let (n, high) = if is_lined { (DVec3::new(1. - line, 0., 1.), much) } else { (UP, much * line) };
                now.push(Some(self.put(Corner::new(r.p, n, tone | LAID, high).of(r.beside, r.paint))));
            }
            for c in 0..if k > 0 { n - 1 } else { 0 } {
                if let (Some(a), Some(b), Some(d), Some(f)) = (last[c], last[c + 1], now[c], now[c + 1]) {
                    if a != d || b != f {
                        self.quad([a, b, d, f]);
                    }
                }
            }
            last = now;
        }
        self.layer = Layer::Solid;
    }

    /// Where what goes on behind a deck's end stops, since a tunnel begins there or a rock face or a wall is in its way (`is_front`):
    /// right before that, however askew it stands; beside a slope or a wall along the way, before those.
    /// - `rows`: metres behind the deck's end; `known`: the land there at the places `across`; `asked`: from which row on
    /// - `kind`: none: a slab, on which several may run
    /// - Returns: places across it, close to each other, and metres behind the end at which it stops there (less than `asked`: there is
    ///   none of it at all), and whether that is a tunnel's own front; nothing: it goes on
    #[allow(clippy::too_many_arguments)]
    fn front(
        &self,
        rows: &[f64],
        known: &[Vec<Option<f64>>],
        across: &[f64],
        asked: f64,
        kind: Option<Way>,
        wide: f64,
        spot: &dyn Fn(f64, f64) -> Spot,
    ) -> Option<(Vec<Stop>, bool)> {
        // (none: nobody knows the land there)
        let over = |s: f64, t: f64| {
            let a = spot(s, t);
            self.base.ground(a.q).map(|g| g - a.deck)
        };
        let first = rows.iter().position(|s| *s >= asked).unwrap_or(0);
        let parts = ((wide / 1.2).ceil() as usize).max(4) / 2 * 2;
        let (last, z) = (rows[rows.len() - 1], spot(0., 0.).deck);
        // A tunnel's own front, on land of any level, as askew as it stands: asked for at the way's middle and 1.5 m to both sides of it.
        let portal = self.tunnel_mouth(kind, z, last, &|s| spot(s, 0.).q).map(|s| {
            let t = (3. / wide).min(0.8);
            let at = |t: f64| {
                let s = self.tunnel_mouth(kind, z, last + 4., &|s| spot(s, t).q)?;
                Some((spot(s.max(0.), t).x, s))
            };
            let slope = at(-t).zip(at(t)).map_or(0., |(a, b)| (b.1 - a.1) / (b.0 - a.0));
            (s, slope)
        });
        let up_to = |t: f64| portal.map_or(f64::INFINITY, |(s, slope)| s + slope * spot(s.max(0.), t).x);
        // (on land that may be off by a metre a wall is no steeper than a bank, and a slope beside the way is not where it seems)
        let is_rough = self.base.rough >= TELLING;
        if portal.is_some() && is_rough {
            return Some((bends(&[-1., 0., 1.].map(|t| (t, up_to(t))), across, asked), true));
        }
        // … Not before the deck's end: there a bank covers it, whose land is only so high as it is over that end.
        let is_unclear = |s: f64| s > 0. && is_rough;
        let is_there = |k: usize| {
            let s = rows[k];
            let up: Vec<f64> =
                across.iter().zip(&known[k]).map(|(t, land)| land.map_or(0., |l| l - spot(s, *t).deck)).collect();
            let least = up.iter().copied().fold(f64::INFINITY, f64::min);
            (0..across.len()).any(|c| {
                if !is_front(up[c], s, None, 0.) {
                    return false;
                }
                // (at one edge only: that is a slope beside the way)
                if k == first || least < up[c] / 2. {
                    return true;
                }
                let (own, run) = (known[k][c].unwrap_or(0.), s - rows[k - 1]);
                is_front(up[c], s, Some(own - known[k - 1][c].unwrap_or(own)), run) || is_unclear(s)
            })
        };
        if portal.is_none() && !(first..rows.len()).any(is_there) {
            return None;
        }
        // Where it stops there; none: right where it begins.
        let stop = |t: f64| {
            let Some(here) = over(asked, t) else { return Some(f64::INFINITY) };
            if here > 1. {
                return None;
            }
            let (mut s, mut was) = (asked, vec![here]);
            while s < last {
                s += 0.25;
                let Some(now) = over(s, t) else { return Some(f64::INFINITY) };
                let back = was.len().min(4);
                let (low, run) = (was[was.len() - back], back as f64 / 4.);
                let beside = || (if t == 0. { now } else { over(s, 0.).unwrap_or(now) }) < now / 2.;
                if is_front(now, s, None, 0.) && (is_front(now, s, Some(now - low), run) || beside() || is_unclear(s)) {
                    // (its foot)
                    let (mut a, mut b) = (s - run, s);
                    for _ in 0..6 {
                        let m = (a + b) / 2.;
                        if over(m, t).unwrap_or(now) < low + 0.3 {
                            a = m;
                        } else {
                            b = m;
                        }
                    }
                    return Some(asked.max(a - 0.3));
                }
                was.push(now);
            }
            Some(f64::INFINITY)
        };
        let mut places: Vec<Stop> = vec![];
        for k in 0..=parts {
            let t = k as f64 / parts as f64 * 2. - 1.;
            let s = stop(t);
            // (between a place where it stops at once and one where it does not, it begins at the front itself)
            if let Some(l) = places.last().copied().filter(|l| (l.1 < asked) != s.is_none()) {
                let (mut free, mut gone) = if s.is_none() { (l.0, t) } else { (t, l.0) };
                for _ in 0..6 {
                    let m = (free + gone) / 2.;
                    if over(asked, m).unwrap_or(0.) <= 1. {
                        free = m;
                    } else {
                        gone = m;
                    }
                }
                if let Some(s) = Some(free).filter(|f| *f != t && *f != l.0).and_then(&stop) {
                    places.push((free, s));
                }
            }
            places.push((t, s.unwrap_or(f64::NEG_INFINITY)));
        }
        if portal.is_some() {
            // (right up to it; a slope or a wall beside the way may end a part of it before that)
            for p in &mut places {
                let most = up_to(p.0);
                if p.1 > most - 1.5 {
                    p.1 = most;
                }
            }
            return Some((bends(&places, across, asked), true));
        }
        // Beside a front it goes no further than that: on a slope or another road there it went on past the tunnel.
        let stood: Vec<(f64, f64)> =
            places.iter().filter(|p| p.1.is_finite()).map(|p| (spot(p.1.max(0.), p.0).x, p.1)).collect();
        if !stood.is_empty() && places.iter().any(|p| p.0.abs() < 1e-9 && p.1 < f64::INFINITY) {
            let pairs = stood.iter().enumerate().flat_map(|(i, a)| stood[..i].iter().map(move |b| (*a, *b)));
            let mut slopes: Vec<f64> =
                pairs.filter(|(a, b)| (b.0 - a.0).abs() > 1.).map(|(a, b)| (a.1 - b.1) / (a.0 - b.0)).collect();
            slopes.sort_by(f64::total_cmp);
            let slope = slopes.get(slopes.len() / 2).copied().unwrap_or(0.);
            let mut begins: Vec<f64> = stood.iter().map(|s| s.1 - slope * s.0).collect();
            begins.sort_by(f64::total_cmp);
            let begin = begins[begins.len() / 2];
            for p in places.iter_mut().filter(|p| p.1 > asked) {
                p.1 = p.1.min(asked.max(begin + slope * spot(0., p.0).x + 0.3));
            }
        }
        Some((bends(&places, across, asked), false))
    }

    /// How far the walls behind a slab's ends go on: beside a road or a track that runs there within 2 m of its edge as far as beside
    /// any.
    pub fn walls_at(&self, line: &Line, pieces: &[usize]) -> [DVec2; 2] {
        let file = &self.base.index.file;
        [0, 1].map(|e| {
            let a = line.from(e, 0.);
            let mut out = DVec2::splat(SHORTLY);
            for p in pieces.iter().map(|i| &file.pieces[*i]).filter(|p| !p.way.is_walked()) {
                let half = p.width / 2.;
                for k in [p.points.start, p.points.end - 1] {
                    let v = (self.point(k) - a.p).xy();
                    let x = v.dot(right(a.d));
                    if v.dot(a.d).abs() < 6. {
                        if half - x > a.sides.x - 2. {
                            out.x = BEYOND;
                        }
                        if half + x > a.sides.y - 2. {
                            out.y = BEYOND;
                        }
                    }
                }
            }
            out
        })
    }
    /// The deck's end rests on a block with a wall to what is below, and two that hold the ground at its sides, as far as that falls
    /// away there: as high as the road under the parapets, then down to the land.
    /// - `line`: as the deck was drawn; `level`: metres its walls stay that high to its left and its right (`Rest::walls`)
    /// - `block`: false: only the walls beside its road, for it has others below
    pub fn abutment(&mut self, line: &Line, e: usize, thick: f64, level: DVec2, block: bool) {
        #[derive(Clone, Copy)]
        struct Foot {
            p: DVec3,
            floor: f64,
            out: DVec3,
        }
        let (base, sign) = (self.base, if e == 0 { 1. } else { -1. });
        // A place under its left or its right edge, and how far below its top the land is there.
        let edge = |s: f64, is_right: bool| {
            let a = line.from(e, s.max(0.));
            let side = right(a.d) * if is_right { 1. } else { -1. };
            let q = a.p.xy() + a.d * s.min(0.) * sign + side * (if is_right { a.sides.y } else { a.sides.x } - 0.12);
            Foot { p: q.extend(a.p.z), floor: base.ground(q).unwrap_or(a.p.z).min(a.p.z), out: side.extend(0.) }
        };
        let high = |f: &Foot| f.p.z - f.floor;
        let reach = 12_f64.min(line.length() * 0.3);
        let steps = through(0.75, reach, 0.75);
        let front = steps.filter(|_| block).find(|s| high(&edge(*s, false)).max(high(&edge(*s, true))) > thick + 1.2);
        if front.is_none() && block {
            return;
        }
        let front = front.unwrap_or(0.);
        let (l, r) = (edge(front, false), edge(front, true));
        let look = line.from(e, front).d.extend(0.) * sign;
        let down = |x: &Foot| x.p.xy().extend(x.floor - 1.5);
        let lid = UP * 0.3;
        if block {
            self.face([l.p - lid, r.p - lid, down(&l), down(&r)], look, [high(&l), high(&r), -1.5, -1.5]);
        }
        for is_right in [false, true] {
            let (near, end) = (edge(front, is_right), edge(0., is_right));
            if block {
                let p = [end.p - lid, near.p - lid, down(&end), down(&near)];
                self.face(p, near.out, [high(&end), high(&near), -1.5, -1.5]);
            }
            // Further on it holds the bank beside the road. (That is too little to be seen from afar.)
            if !base.whole || high(&end) <= 0.5 {
                continue;
            }
            let mut far = 1.;
            while far < 6. && high(&edge(-far, is_right)) > 0.25 {
                far += 1.;
            }
            let (thick, level) = (near.out * 0.35, if is_right { level.y } else { level.x });
            // (it ends where it has come down to the land: on to `far` in one slope it stood free on the way)
            let comes_to = |s: f64| end.p.z - (s - level).max(0.) * 0.9;
            if far > level {
                let there = |s: &f64| comes_to(*s) <= edge(-s, is_right).floor + 0.15;
                far = through(level + 0.25, far, 0.25).find(there).unwrap_or(far);
            }
            let (mut a, mut p) = (end, end.p);
            for s in [level, far].into_iter().filter(|s| *s == far || far > level) {
                let o = edge(-s, is_right);
                let top = o.p.xy().extend(o.p.z.min((o.floor + 0.15).max(comes_to(s))));
                let up = [p.z - a.floor, top.z - o.floor, -1.5, -1.5];
                self.face([p, top, down(&a), down(&o)], end.out, up);
                self.face([p - thick, top - thick, down(&a) - thick, down(&o) - thick], -end.out, up);
                self.face([p, top, p - thick, top - thick], UP, [2.; 4]);
                (a, p) = (o, top);
            }
            let up = p.z - a.floor;
            self.face([p, p - thick, down(&a), down(&a) - thick], -look, [up, up, -1.5, -1.5]);
        }
    }

    /// Where the foot of a bank is that begins here and goes down this way; none: there is no room for it.
    /// - `own`: its own pieces, if others may be in the way
    fn foot(&self, p: DVec3, out: DVec2, own: Option<&FxHashSet<usize>>) -> Option<DVec3> {
        let (mut x, mut z) = (0., p.z);
        for k in 0..4 {
            z = self.base.ground(p.xy() + out * x)?.min(p.z);
            let far = (p.z - z) * SLOPE;
            x = f64::min(30., if k == 0 { far } else { (x + far) / 2. });
        }
        let mut is_free = true;
        for t in through(1., x + 1., 2.5).filter(|_| x > 1.) {
            let Some(own) = own.filter(|_| is_free) else { break };
            self.base.index.each(self.base.frame.degrees(p.xy() + out * t), DVec2::ZERO, 0.5, false, |s| {
                is_free &= own.contains(&s.piece) || s.height >= p.z - 0.5 || s.height <= z - 2.;
            });
        }
        is_free.then(|| (p.xy() + out * (x + 0.4)).extend(p.z - (x + 0.4) / SLOPE))
    }
    /// The slope of a bank under a row of places, or a wall where there is no room for one.
    fn bank(&mut self, top: &[Edge], own: Option<&FxHashSet<usize>>) {
        let first = self.corners.len();
        for e in top {
            let foot = self.foot(e.p, e.out, own);
            let low = foot.unwrap_or_else(|| e.p.xy().extend(self.base.ground(e.p.xy()).unwrap_or(e.p.z) - 1.5));
            let (n, tone, high) = match foot {
                None => (e.out.extend(0.), BODY, -1.5),
                Some(_) => (e.out.extend(SLOPE).normalize(), EARTH, 0.),
            };
            self.put(Corner::new(e.p, n, tone, e.p.z - low.z));
            self.put(Corner::new(low, n, tone, high));
        }
        self.rows(first, top.len(), 2, &[(0, 1)]);
    }

    /// A deck that ends high above the land, and nothing the survey has goes on: it lies on a bank there, not cut off in the air.
    pub fn cone(&mut self, line: &Line, e: usize) {
        let at = line.from(e, 0.);
        let out = at.d * if e == 0 { -1. } else { 1. };
        let (side, sides, high) = (right(out), if e == 0 { at.sides.yx() } else { at.sides }, self.base.clear(at.p));
        if high <= 0.3 || high >= 14. {
            return;
        }
        let l = at.p - (side * sides.x).extend(0.12);
        let r = at.p + (side * sides.y).extend(-0.12);
        let n = if self.base.whole { 8 } else { 4 };
        let one = |k: i32| {
            let t = f64::from(k) / f64::from(n);
            let a = (t - 0.5) * std::f64::consts::PI;
            Edge { p: l + (r - l) * t, out: out * a.cos() + side * a.sin() }
        };
        self.bank(&(0..=n).map(one).collect::<Vec<_>>(), None);
    }

    /// The way behind an abutment, up on a bank: a road on top, closed, its sides sloping to the land, or upright where something is in
    /// the way.
    pub fn ramp(&mut self, rest: &Rest, goes_on: [bool; 2], top: &Top, ends: [Option<End>; 2]) {
        let mut rest = rest.clone();
        self.thin(&mut rest.line);
        let one = if self.base.whole { 4. } else { 12. };
        rest.line.add(upto(one, rest.line.length(), one));
        let d = self.deck(&rest, goes_on, top, None, 0.4, ends, false, true);
        for e in (0..2).filter(|e| rest.lands[*e]) {
            self.apron(&d, e, top, true, LAPS);
        }
        let mut own = FxHashSet::default();
        for p in [d.line.first(), d.line.last()] {
            self.base.index.each(self.base.frame.degrees(p.xy()), DVec2::ZERO, 2., false, |s| {
                own.insert(s.piece);
            });
        }
        for edge in [&d.left, &d.right] {
            let edge: Vec<_> = edge.iter().map(|e| Edge { p: e.p - UP * 0.12, out: e.out }).collect();
            self.bank(&edge, Some(&own));
        }
        for e in (0..2).filter(|e| rest.hangs[*e]) {
            self.cone(&d.line, e);
        }
    }
}
/// Steepest that ground lies by itself: so many metres out for each down.
const SLOPE: f64 = 1.5;
