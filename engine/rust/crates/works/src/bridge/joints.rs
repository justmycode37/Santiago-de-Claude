//! How the decks of roads meet, so that they read as one surface: each end at which another deck goes on either goes on in
//! that one's end, and both have the same edge there, or it comes to the side of a deck that goes through, and opens into it
//! like the mouth of a road: cut at that one's edge, with its sides led round into it.
use super::ends::Rest;
use super::file::{place, Way, Ways};
use super::index::BESIDE_RAILS;
use super::lanes::Lane;
use super::Base;
use crate::line::{way, Line};
use crate::{cross, right, smooth, through, upto};
use glam::{DVec2, DVec3, Vec2Swizzles as _, Vec3Swizzles as _};
use rustc_hash::FxHashMap;
use std::cell::RefCell;
use std::rc::Rc;

/// A deck: its middle line, how far its slab reaches to each side, and metres its top is drawn below the survey's height.
/// `rest`: the same line as it comes to the land, for the mesh.
#[derive(Clone)]
pub struct Deck {
    pub line: Line,
    pub half: f64,
    pub sink: f64,
    pub rest: Rest,
    /// Metres from what runs on it to its edges, to its left and its right: those are part of `half`.
    pub rims: DVec2,
    /// Where it is cut at its two ends, and which way that is out of it: as far as that it goes on in the one that follows. (Of
    /// `drawn` only.)
    cuts: [Option<[DVec2; 2]>; 2],
}
impl Deck {
    pub fn new(line: Line, half: f64, sink: f64, rest: Rest, rims: DVec2) -> Self {
        Self { line, half, sink, rest, rims, cuts: [None; 2] }
    }
    /// Metres from its middle to the edge of what runs on it.
    fn road(&self) -> f64 {
        self.half - (self.rims.x + self.rims.y) / 2.
    }
}
/// An end of a piece.
pub type Tip = (usize, usize);

/// An end that lies on another deck's: the place, the direction across which it is cut (out of the deck), and metres to its left
/// and right edge there, as its line runs, and of those the `rims` beside its road, over so many metres. Along the cut they are
/// `bent` times as long, for that may lie aslant: the same for all that meet there, or one would see between them.
#[derive(Clone, Copy)]
pub struct On {
    pub at: DVec3,
    pub out: DVec2,
    pub sides: DVec2,
    pub rims: DVec2,
    pub bent: f64,
    pub over: f64,
}
#[derive(Clone)]
pub enum End {
    On(On),
    Mouth(Rc<Mouth>),
}
/// The last part of a deck: its two edges, from where the deck is still as wide as ever to the other one's edge, and a strip over
/// that one's own edge, from a little before it to a little further in.
pub struct Mouth {
    /// Metres from the end at which it begins, and at which it lies in the other one.
    pub from: f64,
    cut: f64,
    pub left: Vec<DVec3>,
    pub right: Vec<DVec3>,
    pub edge: Vec<DVec3>,
    pub lip: Vec<DVec3>,
    /// Where the other one's edge bends away between the two corners, as from a road that forks: its own last edge, straight from
    /// one to the other. What lies between the two is its own, too.
    pub gap: Option<Vec<DVec3>>,
    /// It goes over a pavement or a shoulder up to the road beside that.
    pub is_over: bool,
    /// The sides of the road itself, where it has wide pavements of its own: led round into the other one's as if it had none,
    /// `KERB` beside it. What is painted along them would else be drawn across faces that get wider, in teeth.
    pub road: Option<[Vec<DVec3>; 2]>,
}

/// Metres from the middle of the edge to the end of the round, where they meet at a right angle.
const ROUND: f64 = 4.;
/// As far as this beyond its end a deck still reaches one it is to join.
const REACH: f64 = 4.;
/// Metres two of them may lie on each other where they go on: those no map has reach 3 m onto the next.
const ONTO: f64 = 6.5;
/// Metres it goes in over the other one: past the line that is painted along that one's edge.
pub const LIP: f64 = 1.3;
/// Metres the decks that end at one place lie below the survey's height there.
const SINK: f64 = 0.05;
/// Metres it lies above the other one there: at one height they would flicker. (More than the largest step of a mesh, 5.7 cm.)
pub const ABOVE: f64 = 0.06;
/// Metres before its end at which a deck opens into another one, at the most: one that runs along inside it for longer lies
/// beside it, or on it.
const FAR: f64 = 40.;
/// Metres of height two decks may differ where the one opens into the other: what drives there keeps to the survey's height.
const STEP: f64 = 0.5;
/// Metres within which two of unlike width come to the same one, at the least; and for each metre that an edge moves to its side.
const EVENS: f64 = 6.;
const SLANT: f64 = 2.5;
/// Metres of a rim that lie between two roads where one opens into the other: the rest of a wide pavement or shoulder ends
/// there; and metres of it from which on it is led over that.
pub const KERB: f64 = 0.5;
const NARROWEST: f64 = 0.9;
/// Metres beside an edge the index knows of a deck.
const NEAR: f64 = BESIDE_RAILS;

/// Where a deck begins, or ends, and which way it goes from there.
#[derive(Clone, Copy)]
pub struct Inward {
    pub at: DVec2,
    pub d: DVec2,
}
type Known = Rc<(Deck, [Inward; 2])>;
pub struct Joints<'a> {
    pub base: &'a Base<'a>,
    decks: RefCell<FxHashMap<usize, Known>>,
    partners: RefCell<FxHashMap<usize, Option<Tip>>>,
    mouths: RefCell<FxHashMap<usize, Option<Rc<Mouth>>>>,
    free: RefCell<FxHashMap<usize, Option<Rc<Mouth>>>>,
    pub(super) lanes: RefCell<FxHashMap<usize, Option<Rc<Lane>>>>,
}

/// The cut at the end of a deck: the place, the direction out of it, metres to its edges there, to the left and the right as it
/// runs out, of those its rims, and metres before it from which on it comes to that.
struct Cut {
    at: DVec3,
    out: DVec2,
    sides: DVec2,
    rims: DVec2,
    over: f64,
}
/// Left and right as a deck runs out at this end, from those of its line; or the other way round.
fn turned(s: DVec2, e: usize) -> DVec2 {
    if e == 1 {
        s
    } else {
        s.yx()
    }
}
/// How many times as long a cut is as the deck is wide that runs in this direction.
fn bent(cut: DVec2, d: DVec2) -> f64 {
    (1. / cut.dot(d).max(0.3)).min(1.5)
}

impl<'a> Joints<'a> {
    pub fn new(base: &'a Base<'a>) -> Self {
        Self {
            base,
            decks: RefCell::default(),
            partners: RefCell::default(),
            mouths: RefCell::default(),
            free: RefCell::default(),
            lanes: RefCell::default(),
        }
    }
    fn look(&self, i: usize) -> Known {
        if let Some(k) = self.decks.borrow().get(&i) {
            return k.clone();
        }
        let deck = self.base.deck_of(i);
        let ends = [0, 1].map(|e| {
            let (a, b) = (deck.line.tip(e), deck.line.from(e, 5_f64.min(deck.line.length())).p);
            let d = (b - a).xy();
            Inward { at: a.xy(), d: if d.length() > 0.01 { d.normalize() } else { DVec2::X } }
        });
        let out = Rc::new((deck, ends));
        self.decks.borrow_mut().insert(i, out.clone());
        out
    }
    pub fn length(&self, i: usize) -> f64 {
        self.look(i).0.line.length()
    }
    pub fn deck(&self, i: usize) -> Deck {
        self.look(i).0.clone()
    }
    fn half(&self, i: usize) -> f64 {
        self.look(i).0.half
    }
    /// The same with its edges as they are drawn: where another one goes on both are as wide as each other, and get there within
    /// some metres.
    /// - `most`: metres of the rims beside its road that count
    pub fn drawn(&self, i: usize, most: f64) -> Deck {
        let mut d = self.deck(i);
        let less = (d.rims - most).max(DVec2::ZERO);
        if less != DVec2::ZERO {
            d.line = Line::new(&d.line.points, &d.line.sides.iter().map(|s| *s - less).collect::<Vec<_>>());
        }
        for e in 0..2 {
            let straight = self.partner(i, e);
            let Some(n) = straight.or_else(|| self.partner_within(i, e, 0.35)) else { continue };
            let c = self.cut(i, e, Some(n));
            d.cuts[e] = Some([c.at.xy(), c.out]);
            if straight.is_some() {
                d.line.widen(turned(c.sides - (c.rims - most).max(DVec2::ZERO), e), c.over, e == 1);
            }
        }
        d
    }

    fn piece(&self, i: usize) -> &super::file::Piece {
        &self.base.index.file.pieces[i]
    }
    pub fn is_on(&self, i: usize, e: usize) -> bool {
        self.piece(i).goes_on[e]
    }
    /// The other roads' decks within so many metres of a deck's end, at its height.
    pub fn beside(&self, i: usize, e: usize, room: f64) -> Vec<usize> {
        let p = self.base.index.file.tip(i, e);
        let mut out = vec![];
        self.base.index.each(place(p), DVec2::ZERO, room, false, |s| {
            let near = (s.height - f64::from(p.z) / 100.).abs() < 1.2;
            if s.piece != i && near && self.piece(s.piece).way.is_road() {
                out.push(s.piece);
            }
        });
        out
    }
    /// Which way a deck goes from its end, and that end's place.
    pub fn inward(&self, i: usize, e: usize) -> Inward {
        self.look(i).1[e]
    }
    /// The end that goes on from this one most nearly straight.
    fn next(&self, i: usize, e: usize, limit: f64) -> Option<Tip> {
        let me = self.inward(i, e);
        let (mut best, mut least) = (None, limit);
        for j in self.beside(i, e, 1.) {
            for f in (0..2).filter(|f| self.is_on(j, *f)) {
                let it = self.inward(j, f);
                let c = it.d.dot(me.d);
                if it.at.distance(me.at) < 1. && c < least {
                    (best, least) = (Some((j, f)), c);
                }
            }
        }
        best
    }
    /// The same, if that one has none that is straighter.
    pub fn partner(&self, i: usize, e: usize) -> Option<Tip> {
        self.partner_within(i, e, -0.35)
    }
    fn partner_within(&self, i: usize, e: usize, limit: f64) -> Option<Tip> {
        if !self.is_on(i, e) {
            return None;
        }
        let key = i * 4 + e * 2 + usize::from(limit > 0.);
        if let Some(k) = self.partners.borrow().get(&key) {
            return *k;
        }
        let out = self.next(i, e, limit).filter(|n| self.next(n.0, n.1, limit) == Some((i, e)));
        self.partners.borrow_mut().insert(key, out);
        out
    }
    /// Whether it lies on a wider slab with others: where it got narrower one would see that, and it has another colour.
    fn is_on_body(&self, i: usize) -> bool {
        self.piece(i).body.is_some()
    }
    /// Two that go on in each other have one road there, and beside it the same rims, each for itself: a wide pavement of the one
    /// is none of the other's road.
    fn cut(&self, i: usize, e: usize, n: Option<Tip>) -> Cut {
        let (mine, me) = (self.look(i), self.inward(i, e));
        let mine = &mine.0;
        let (a, down, own) = (mine.line.tip(e), DVec3::Z * SINK, turned(mine.rims, e));
        let Some((j, f)) = n else {
            return Cut { at: a - down, out: -me.d, sides: own + mine.road(), rims: own, over: EVENS };
        };
        let other = self.look(j);
        let other = &other.0;
        let (mut road, mut rims) = (mine.road(), own);
        match (self.is_on_body(i), self.is_on_body(j)) {
            // (that one runs out the other way: its left is on this one's right)
            (false, false) => {
                (road, rims) = ((mine.road() + other.road()) / 2., (own + turned(other.rims, 1 - f)) / 2.);
            }
            // (a road on a slab stays as it is: where it got narrower one would see that, and where it got wider it would hang over
            // the slab's edge)
            (true, false) => {}
            (false, true) => {
                road = other.road();
                rims = self.slab(j, f, i).map_or(rims, |edges| (edges - road).max(DVec2::ZERO));
            }
            (true, true) => road = mine.road().max(other.road()),
        }
        let sides = rims + road;
        let more = (sides - own - mine.road()).abs();
        Cut {
            at: (a + other.line.tip(f)) / 2. - down,
            out: (self.inward(j, f).d - me.d).normalize_or(DVec2::X),
            sides,
            rims,
            over: EVENS.max(more.max_element() * SLANT),
        }
    }
    /// Metres from the middle of a road to the edges of the slab it lies on, where that ends with it, to the left and the right as
    /// one comes onto it there. None: that goes on, or has others beside this one, or others than `n` come to the joint, too: a rim
    /// as wide as the slab's would lie between them and this one's road.
    fn slab(&self, i: usize, e: usize, n: usize) -> Option<DVec2> {
        let file = &self.base.index.file;
        let body = self.piece(i).body?;
        let r = file.bodies[body].points.clone();
        if r.len() < 2 || self.beside(i, e, 1.).iter().any(|k| *k != n) {
            return None;
        }
        let me = self.inward(i, e);
        let spine = |k: usize| self.base.frame.metres(place(file.spines[k]));
        for (k, after) in [(r.start, r.start + 1), (r.end - 1, r.end - 2)] {
            let p = spine(k);
            let (v, x) = (p - me.at, (p - me.at).dot(right(me.d)));
            if v.dot(me.d).abs() >= 2. || way(spine(after) - p).dot(me.d) <= 0.9 {
                continue;
            }
            let given = file.sides[k].as_dvec2() / 100.;
            let s = if k == r.start { given } else { given.yx() };
            let sides = DVec2::new(s.x - x, s.y + x);
            if sides.min_element() <= 0. {
                return None;
            }
            // (rails in it are part of it, and so is what it goes on in at its other end)
            let onward = self.partner(i, 1 - e).map(|n| n.0);
            let mut is_alone = true;
            self.base.index.each(self.base.frame.degrees(me.at), DVec2::ZERO, sides.max_element(), false, |q| {
                let o = self.piece(q.piece);
                if q.piece != i && Some(q.piece) != onward && o.body == Some(body) && o.way != Way::Tram {
                    is_alone = false;
                }
            });
            return is_alone.then_some(sides);
        }
        None
    }
    /// The slab on which the road of a deck that lies on none goes on from this end, what goes on there, and which way that runs.
    pub fn slab_after(&self, i: usize, e: usize) -> Option<(usize, usize, DVec2)> {
        if self.is_on_body(i) || !self.piece(i).way.is_road() || !self.is_on(i, e) {
            return None;
        }
        let n = self.partner(i, e).or_else(|| self.corner(i, e))?;
        let b = self.piece(n.0).body?;
        (self.base.index.file.bodies[b].points.len() > 1).then(|| (b, n.0, self.inward(n.0, n.1).d))
    }
    /// Where an end lies on the cut of a wider deck that goes on beside it: metres its middle is to the right there, seen in the
    /// direction in which that one runs out.
    fn aside(&self, i: usize, e: usize, j: usize, f: usize) -> Option<f64> {
        let (me, it, h, w) = (self.inward(i, e), self.inward(j, f), self.half(i), self.half(j));
        // (by decimetres, and of two alike the first one: so there is always one that is the widest)
        let rank = |w: f64, k: usize| ((w * 10.).round() as i64, -(k as i64));
        if !self.is_on(j, f) || it.d.dot(me.d) >= -0.9 || rank(w, j) <= rank(h, i) {
            return None;
        }
        let v = me.at - it.at;
        let m = v.dot(-right(it.d));
        // (metres it reaches onto the other one; less than none: short of it)
        let onto = v.dot(it.d);
        let shared = w.min(m + h) - (-w).max(m - h);
        if onto <= -REACH || onto >= ONTO.min(self.length(i) - 1.) || shared <= h.min(1.5) {
            return None;
        }
        // (what is cut off lies on that one: its middle too, or there would be a hole)
        let n = self.partner(j, f);
        let c = self.cut(j, f, n);
        let back = onto.max((c.at.xy() - me.at).dot(c.out));
        if back <= 0.5 {
            return Some(m);
        }
        let decks: Vec<_> = std::iter::once(j).chain(n.map(|n| n.0)).map(|k| self.deck(k)).collect();
        let others = parts(&decks, me.at, 15.);
        let mine = self.look(i);
        let whole = upto(0., back, 0.5).all(|s| inside(mine.0.line.from(e, s).p.xy(), &others).deep > 0.);
        whole.then_some(m)
    }
    /// The end of a wider deck in which this one goes on, though its middle is not that one's: a carriageway of a road, a lane that
    /// begins.
    fn wider(&self, i: usize, e: usize) -> Option<Tip> {
        if !self.is_on(i, e) {
            return None;
        }
        let (mut best, mut least) = (None, f64::INFINITY);
        for j in self.beside(i, e, NEAR) {
            for f in 0..2 {
                let Some(m) = self.aside(i, e, j, f) else { continue };
                let bad = m.abs() - self.half(j);
                if bad < least && self.is_cut_across(j, f) {
                    (best, least) = (Some((j, f)), bad);
                }
            }
        }
        best
    }
    /// Whether an end is cut as `cut` says: not if it opens into another one, meets one at a corner, or has a part of a wider one's
    /// itself.
    fn is_cut_across(&self, i: usize, e: usize) -> bool {
        self.partner(i, e).is_some()
            || self.lane(i, e).is_none()
                && self.opening(i, e).is_none()
                && self.corner(i, e).is_none()
                && self.wider(i, e).is_none()
    }

    /// How it opens into those that go through there.
    fn opening(&self, i: usize, e: usize) -> Option<Rc<Mouth>> {
        if let Some(k) = self.mouths.borrow().get(&(i * 2 + e)) {
            return k.clone();
        }
        let mut out = self.freely(i, e);
        // (where both ends open and there is no room for both rounds, they share what lies between the two cuts)
        let lane = self.lane(i, 1 - e).map(|l| (l.from, l.from));
        let other = lane.or_else(|| self.freely(i, 1 - e).map(|m| (m.from, m.cut)));
        let long = self.length(i) - 1.;
        if let (Some(a), Some((from, cut))) = (&out, other) {
            if a.from + from > long {
                let rest = long - a.cut - cut.max(0.);
                let room = a.cut + rest / 2.;
                out = (rest > 0.).then(|| self.mouth(i, e, &self.goes_through(i, e), room)).flatten().map(Rc::new);
            }
        }
        self.mouths.borrow_mut().insert(i * 2 + e, out.clone());
        out
    }
    /// The same, if its other end did not.
    fn freely(&self, i: usize, e: usize) -> Option<Rc<Mouth>> {
        if let Some(k) = self.free.borrow().get(&(i * 2 + e)) {
            return k.clone();
        }
        let decks = if self.is_on(i, e) { self.goes_through(i, e) } else { vec![] };
        let room = FAR.min(self.length(i) - 1.);
        let out = (!decks.is_empty()).then(|| self.mouth(i, e, &decks, room)).flatten().map(Rc::new);
        self.free.borrow_mut().insert(i * 2 + e, out.clone());
        out
    }
    /// The decks that go through at an end, or near it.
    fn goes_through(&self, i: usize, e: usize) -> Vec<usize> {
        let (me, body) = (self.inward(i, e), self.piece(i).body);
        // None that comes to an end near it, and none it lies beside on one slab.
        let through = |j: usize| j != i && (body.is_none() || self.piece(j).body != body);
        let ends = |j: usize| {
            (0..2)
                .any(|f| self.is_on(j, f) && self.inward(j, f).at.distance(me.at) < 12. && self.partner(j, f).is_none())
        };
        let mut out: Vec<usize> = self.beside(i, e, REACH).into_iter().filter(|j| through(*j) && !ends(*j)).collect();
        for j in out.clone() {
            for (k, f) in (0..2).filter_map(|f| self.partner(j, f)) {
                // (what goes through comes onto its slab right here: it ends on that, as any other there, and not beside it)
                if !through(k) && k != i && self.inward(k, f).at.distance(me.at) < 1. {
                    return vec![];
                }
                if through(k) && !out.contains(&k) {
                    out.push(k);
                }
            }
        }
        out
    }
    /// The one it meets at a corner, if neither opens into another one there.
    fn corner(&self, i: usize, e: usize) -> Option<Tip> {
        let n = self.partner_within(i, e, 0.35)?;
        let free = |i, e| self.lane(i, e).is_none() && self.opening(i, e).is_none();
        (free(i, e) && free(n.0, n.1)).then_some(n)
    }

    /// The decks that go on from an end almost straight, as wide there as this one: their parapets go on, too.
    pub fn followers(&self, i: usize, e: usize) -> Vec<usize> {
        if !self.is_on(i, e) {
            return vec![];
        }
        let (own, me) = (self.piece(i).way, self.inward(i, e));
        let straight = |n: Tip| me.d.dot(self.inward(n.0, n.1).d) < -0.97;
        if !own.is_road() {
            // (a track or a path: those of its kind that begin where it ends; after a switch there are two)
            let (p, rail) = (self.base.index.file.tip(i, e), Ways::RAILS.has(own));
            let mut near = vec![];
            self.base.index.each(place(p), DVec2::ZERO, 1., false, |s| {
                let other = self.piece(s.piece).way;
                let alike = !other.is_road() && Ways::RAILS.has(other) == rail;
                if s.piece != i && alike && (s.height - f64::from(p.z) / 100.).abs() < 1.2 {
                    near.push(s.piece);
                }
            });
            let ends =
                |j: usize, f: usize| self.is_on(j, f) && self.inward(j, f).at.distance(me.at) < 1. && straight((j, f));
            near.retain(|j| (0..2).any(|f| ends(*j, f)));
            return near;
        }
        if self.lane(i, e).is_some() {
            return vec![];
        }
        if let Some(n) = self.partner(i, e) {
            return if straight(n) { vec![n.0] } else { vec![] };
        }
        if self.opening(i, e).is_some() || self.corner(i, e).is_some() {
            return vec![];
        }
        if let Some(w) = self.wider(i, e) {
            return if straight(w) { vec![w.0] } else { vec![] };
        }
        let begins = |j: usize, f: usize| {
            self.aside(j, f, i, e).is_some() && self.wider(j, f) == Some((i, e)) && straight((j, f))
        };
        self.beside(i, e, NEAR).into_iter().filter(|j| (0..2).any(|f| begins(*j, f))).collect()
    }
    /// The same for a slab with these on it, at its end there, which looks that way: what goes on from those of them that end
    /// there, too, and what begins beside that on the next slab. (Not what runs along beside this one before it lies on that.)
    /// - `on`: the pieces on each slab
    pub fn followers_of(&self, all: &[usize], end: DVec2, out: DVec2, on: &FxHashMap<usize, Vec<usize>>) -> Vec<usize> {
        let body = all.first().and_then(|i| self.piece(*i).body);
        let mut next = vec![];
        for (i, e) in all.iter().flat_map(|i| [(*i, 0), (*i, 1)]) {
            let me = self.inward(i, e);
            if self.is_on(i, e) && me.d.dot(out) < -0.9 && (me.at - end).dot(out) > -1.5 {
                next.extend(self.followers(i, e).into_iter().filter(|j| self.piece(*j).body != body));
            }
        }
        let mut bodies: Vec<usize> = next.iter().filter_map(|i| self.piece(*i).body).collect();
        bodies.sort_unstable();
        bodies.dedup();
        for j in bodies.iter().filter_map(|b| on.get(b)).flatten().copied() {
            if !next.contains(&j) && self.look(j).0.line.points.iter().all(|p| (p.xy() - end).dot(out) > -2.) {
                next.push(j);
            }
        }
        next
    }

    pub fn end(&self, i: usize, e: usize) -> Option<End> {
        if !self.is_on(i, e) || !self.piece(i).way.is_road() {
            return None;
        }
        let me = self.inward(i, e);
        let on = |n: Option<Tip>| {
            let c = self.cut(i, e, n);
            let (sides, rims) = (turned(c.sides, e), turned(c.rims, e));
            Some(End::On(On { at: c.at, out: c.out, sides, rims, bent: bent(c.out, -me.d), over: c.over }))
        };
        if let Some(n) = self.partner(i, e) {
            return on(Some(n));
        }
        // (that one is in its line already: `led`)
        if self.lane(i, e).is_some() {
            return None;
        }
        if let Some(m) = self.opening(i, e) {
            return Some(End::Mouth(m));
        }
        if let Some(n) = self.corner(i, e) {
            return on(Some(n));
        }
        if let Some((w, m)) = self.wider(i, e).and_then(|w| Some((w, self.aside(i, e, w.0, w.1)?))) {
            return match self.share(i, e, w, m) {
                Some(end) => Some(End::On(end)),
                None => on(None),
            };
        }
        // The wider one itself.
        let near = self.beside(i, e, NEAR);
        let is_wider = |j: usize, f: usize| self.aside(j, f, i, e).is_some() && self.wider(j, f) == Some((i, e));
        near.into_iter().any(|j| is_wider(j, 0) || is_wider(j, 1)).then(|| on(None)).flatten()
    }
    /// One of several that share the width of a wider one: each has its part of that one's cut, up to the next one's.
    /// - `m`: `aside`
    fn share(&self, i: usize, e: usize, w: Tip, m: f64) -> Option<On> {
        let (mine, me, n) = (self.look(i), self.inward(i, e), self.partner(w.0, w.1));
        let mine = &mine.0;
        let c = self.cut(w.0, w.1, n);
        let across = right(c.out);
        let x = (me.at - c.at.xy()).dot(across);
        let (mut low, mut up) = (-c.sides.x, c.sides.y);
        if self.is_on_body(i) {
            (low, up) = (low.min(x - mine.half), up.max(x + mine.half));
        }
        if n.is_some() {
            low = low.max((x - mine.half).min(c.sides.y - 1.));
            up = up.min((x + mine.half).max(1. - c.sides.x));
        } else {
            for (k, g) in self.beside(w.0, w.1, NEAR).into_iter().filter(|k| *k != i).flat_map(|k| [(k, 0), (k, 1)]) {
                if self.wider(k, g) != Some(w) {
                    continue;
                }
                let Some(y) = self.aside(k, g, w.0, w.1).filter(|y| *y != m) else { continue };
                let h = self.half(k);
                if y < m {
                    low = low.max((y + h + m - mine.half) / 2.);
                } else {
                    up = up.min((y - h + m + mine.half) / 2.);
                }
            }
        }
        if up - low <= 0.8 {
            return None;
        }
        // (it is cut across that one's direction: a little wider there than across its own; and its line may run the other way)
        let bent = bent(c.out, me.d);
        let (l, r) = ((x - low) / bent, (up - x) / bent);
        // (at that one's edge it has that one's rim, as far as there is room for one beside its road)
        let mut rims = turned(mine.rims, 1 - e);
        if low < 0.01 - c.sides.x {
            rims.x = c.rims.x.min(rims.x.max(l - mine.road()));
        }
        if up > c.sides.y - 0.01 {
            rims.y = c.rims.y.min(rims.y.max(r - mine.road()));
        }
        Some(On {
            at: c.at + (across * x).extend(0.),
            out: -c.out,
            sides: turned(DVec2::new(l, r), 1 - e),
            rims: turned(rims, 1 - e),
            bent,
            over: 15.,
        })
    }

    /// Metres beside a deck's road, to its left and its right, if that is wide enough for a piece to come over it to the road.
    pub fn has_rims(wide: DVec2) -> bool {
        wide.max_element() - KERB > NARROWEST
    }
    /// Whether a piece comes over such a rim to the road at this end of it.
    pub fn crosses(&self, i: usize, e: usize) -> bool {
        matches!(self.end(i, e), Some(End::Mouth(m)) if m.is_over)
    }

    /// - `through`: the pieces it opens into
    fn mouth(&self, i: usize, e: usize, through: &[usize], room: f64) -> Option<Mouth> {
        let mine = self.look(i);
        let decks: Vec<_> = through.iter().map(|j| self.drawn(*j, f64::INFINITY)).collect();
        let roads: Vec<_> = through.iter().map(|j| self.drawn(*j, KERB)).collect();
        let beside: Vec<_> = self.beside(i, e, REACH).into_iter().map(|j| self.deck(j)).collect();
        // (each has points of its own where it gets wider)
        let is_wide = decks.iter().zip(&roads).any(|(d, r)| {
            let wide = |s: &f64| (d.line.at(*s).sides - r.line.at(*s).sides).max_element() > NARROWEST;
            d.line.along.iter().chain(&r.line.along).any(wide)
        });
        let opening = Opening { mine: &mine.0, e, beside: &beside, room };
        // (over a pavement up to the road beside that; one too short to come up to its height before it goes on to its end as it is,
        // or it would stop metres before the road)
        if let Some(m) = is_wide.then(|| opening.make(&roads, Some(&decks))).flatten() {
            return Some(m);
        }
        let m = opening.make(&decks, None)?;
        if is_wide {
            let (l, r) = (m.left[m.left.len() - 1].xy(), m.right[m.right.len() - 1].xy());
            let near = parts(&roads, l, room + 15.);
            if inside(l, &near).deep.max(inside(r, &near).deep) < -1.5 {
                return None;
            }
        }
        Some(m)
    }
}

/// Metres that the sides of a road, led round at the road beside the rim, have come away from it at the rim's edge, at the most.
pub fn corner(rim: f64) -> f64 {
    let far = ROUND * 1.5;
    let t = 1. - ((rim - KERB).clamp(0., far) / far).sqrt();
    super::lanes::NARROW.max(far * t * t)
}

/// A straight part of a deck, as `inside` asks for it a hundred times: only those near the end that is looked at. Its line is the
/// middle between its two edges, and it may get wider along it.
struct Part {
    from: DVec2,
    along: DVec2,
    long2: f64,
    low: f64,
    up: f64,
    half: f64,
    more: f64,
    is_first: bool,
    is_last: bool,
    cuts: [Option<[DVec2; 2]>; 2],
}
fn parts(decks: &[Deck], p: DVec2, far: f64) -> Vec<Part> {
    let mut out = vec![];
    for d in decks {
        let last = d.line.points.len() - 1;
        for k in 1..=last {
            let (a, b, s, w) = (d.line.points[k - 1], d.line.points[k], d.line.sides[k - 1], d.line.sides[k]);
            let (half, across) = ((s.x + s.y) / 2., right(way((b - a).xy())));
            let from = a.xy() + across * ((s.y - s.x) / 2.);
            let along = b.xy() + across * ((w.y - w.x) / 2.) - from;
            let long2 = along.length_squared().max(1e-6);
            let t = ((p - from).dot(along) / long2).clamp(0., 1.);
            if (from + along * t).distance(p) < far {
                out.push(Part {
                    from,
                    along,
                    long2,
                    low: a.z - d.sink,
                    up: b.z - a.z,
                    half,
                    more: (w.x + w.y) / 2. - half,
                    is_first: k == 1,
                    is_last: k == last,
                    cuts: [d.cuts[0].filter(|_| k == 1), d.cuts[1].filter(|_| k == last)],
                });
            }
        }
    }
    out
}
/// Metres a place lies inside the edge of one of these decks, which way that one's middle is, and its top there.
#[derive(Clone, Copy)]
struct Inside {
    deep: f64,
    to: DVec2,
    top: f64,
}
fn inside(p: DVec2, parts: &[Part]) -> Inside {
    let mut best = Inside { deep: f64::NEG_INFINITY, to: DVec2::X, top: 0. };
    for s in parts {
        let a = (p - s.from).dot(s.along) / s.long2;
        let t = a.clamp(0., 1.);
        let v = s.from + s.along * t - p;
        let l = v.length();
        let (mut deep, long) = (s.half + s.more * t - l, s.long2.sqrt());
        let aside = -right(s.along) / long;
        let mut to = if l > 0.01 { v / l } else { aside };
        // (past its end it is as wide as there, up to the cut; without one it is round)
        if let Some([at, out]) = s.cuts[usize::from(a >= 0.)].filter(|_| a != t) {
            let x = cross(p - s.from, s.along) / long;
            let (side, left) = (s.half + s.more * t - x.abs(), (at - p).dot(out));
            deep = side.min(left);
            to = if left < side { -out } else { aside * if x < 0. { -1. } else { 1. } };
        }
        if deep > best.deep {
            best = Inside { deep, to, top: s.low + s.up * t };
        }
    }
    best
}
/// Whether one of these decks lies there. (`inside` takes them to be round at their ends: half their width further than they go.)
fn is_over(p: DVec2, parts: &[Part]) -> bool {
    parts.iter().any(|s| {
        let long = s.long2.sqrt();
        let a = (p - s.from).dot(s.along) / long;
        let t = (a / long).clamp(0., 1.);
        (!s.is_first || a > -0.3)
            && (!s.is_last || a < long + 0.3)
            && (s.from + s.along * t).distance(p) < s.half + s.more * t
    })
}

/// Where a side comes to the other deck's edge, and how far before that the round begins and beyond it it ends.
struct Side {
    cut: f64,
    round: f64,
    end: DVec2,
}
struct Opening<'a> {
    mine: &'a Deck,
    e: usize,
    beside: &'a [Deck],
    room: f64,
}
impl Opening<'_> {
    /// So many metres from the end (less than none: beyond it), `x` to the right as the deck runs out.
    fn place(&self, s: f64, x: f64) -> DVec3 {
        let at = self.mine.line.from(self.e, s.max(0.));
        let d = if self.e == 0 { -at.d } else { at.d };
        (at.p.xy() + right(d) * x + d * (-s).max(0.)).extend(at.p.z - self.mine.sink)
    }
    fn side(&self, x: f64, others: &[Part]) -> Option<Side> {
        let deep = |s: f64| inside(self.place(s, x).xy(), others).deep;
        // (its line may end past that one's middle, or even past its other edge)
        let before = through(0., self.room.min(6.), 0.25).find(|s| deep(*s) > 0.);
        let mut c = before.or_else(|| through(0., -REACH - 1., -0.25).find(|s| deep(*s) > 0.))?;
        while c + 0.25 < self.room && deep(c + 0.25) > 0. {
            c += 0.25;
        }
        // (it never comes out of it)
        if c + 0.25 >= self.room {
            return None;
        }
        // (to the centimetre)
        let (mut a, mut b) = (c, c + 0.25);
        for _ in 0..5 {
            let m = (a + b) / 2.;
            if deep(m) > 0. {
                a = m;
            } else {
                b = m;
            }
        }
        let cut = (a + b) / 2.;
        let q = self.place(cut, x).xy();
        let v = q - self.place(cut + 0.5, x).xy();
        if v.length() <= 0.01 {
            return None;
        }
        let d = v.normalize();
        let mut along = right(inside(q, others).to);
        // (along the edge, away from this deck)
        if along.dot(right(d) * x) < 0. {
            along = -along;
        }
        // The corner between this side and that edge: a wide one is all but straight already.
        let open = (-d.dot(along)).clamp(-1., 1.).acos();
        let round = (ROUND * 1.5).min(ROUND / (open / 2.).tan().max(0.2)).min((self.room - cut).max(0.));
        let mut end = q + along * round;
        for _ in 0..3 {
            let i = inside(end, others);
            end -= i.to * i.deep;
        }
        Some(Side { cut, round, end })
    }
    /// - `wide`: the same decks with the rims it goes over. None: it ends at their edges.
    fn make(&self, decks: &[Deck], wide: Option<&[Deck]>) -> Option<Mouth> {
        let (mine, room, tip) = (self.mine, self.room, self.mine.line.tip(self.e).xy());
        let others = parts(decks, tip, room + 15.);
        let (l, r) = (self.side(-mine.half, &others)?, self.side(mine.half, &others)?);
        // (its own road between two wide rims)
        let lane = mine.road() + KERB;
        let sides =
            (mine.half - lane > 0.6).then(|| Some([self.side(-lane, &others)?, self.side(lane, &others)?])).flatten();
        let all = || [&l, &r].into_iter().chain(sides.iter().flatten());
        let round = all().map(|s| s.cut + s.round).fold(0., f64::max);
        // Where it goes over a rim it is above that from its edge on: it comes to that height before it.
        let (mut from, mut start) = (round, round);
        if let Some(wide) = wide {
            let rims = parts(wide, tip, room + 15.);
            let (a, b) = (self.side(-mine.half, &rims)?, self.side(mine.half, &rims)?);
            if (a.cut - l.cut).max(b.cut - r.cut) <= NARROWEST {
                return None;
            }
            let rim = a.cut.max(b.cut) + 0.1;
            let p = self.place(round.max(rim), 0.);
            let off = (inside(p.xy(), &others).top - p.z).abs();
            from = (round.max(rim) + (off * 14.).max(0.9)).min(room);
            start = round.max(rim).min(from - (off * 5.).max(0.3));
            if start < rim {
                return None;
            }
        }
        // What is cut off has the other one under it, all along its middle and near its height: else there would be a hole, or what
        // drives there would float.
        // (its line may end up to 2 m past that one's other edge; or up to 6 m, if there it lies on others)
        let (least, near) = (l.cut.min(r.cut), parts(self.beside, tip, 15.));
        let lies = |s: f64, on: &[Part]| {
            let p = self.place(s, 0.);
            is_over(p.xy(), on) && (inside(p.xy(), on).top - p.z).abs() < STEP
        };
        let first = through(0., least.clamp(0., 6.), 0.25)
            .find(|s| is_over(self.place(*s, 0.).xy(), &others))
            .unwrap_or(f64::INFINITY);
        if least > 0. && first > 2. && !(first <= 6. && upto(0., first, 0.25).all(|s| lies(s, &near))) {
            return None;
        }
        let end = self.place(least, 0.);
        if (inside(end.xy(), &others).top - end.z).abs() >= STEP
            || least > 0. && !upto(first, least, 0.5).all(|s| lies(s, &others))
        {
            return None;
        }
        let long = start - all().map(|s| s.cut + s.round).fold(f64::INFINITY, f64::min);
        let straight = ((long / 4.).ceil() as usize).max(1);
        let before = if wide.is_none() { 0 } else { (((from - start) / 4.).ceil() as usize).max(1) };
        let outline = |c: &Side, x: f64| {
            let a = c.cut + c.round;
            let (p, q) = (self.place(a, x), self.place(c.cut, x));
            let part = |k: usize, n: usize| k as f64 / n as f64;
            let mut line: Vec<DVec3> =
                (0..before).map(|k| self.place(from + (start - from) * part(k, before), x)).collect();
            line.extend((0..=straight).map(|k| self.place(start + (a - start) * part(k, straight), x)));
            line.extend((1..=4).map(|k| {
                let t = part(k, 4);
                let m = p.xy() * (1. - t) * (1. - t) + q.xy() * 2. * t * (1. - t) + c.end * t * t;
                m.extend(p.z + (q.z - p.z) * t)
            }));
            line
        };
        // It comes to the other one's height on the way.
        let n = before + straight + 4;
        let level = if wide.is_none() { n } else { before };
        let fit = |mut line: Vec<DVec3>| {
            for (k, p) in line.iter_mut().enumerate().skip(1) {
                p.z += (inside(p.xy(), &others).top + ABOVE - p.z) * smooth(k as f64 / level as f64);
            }
            line
        };
        let (left, right) = (fit(outline(&l, -mine.half)), fit(outline(&r, mine.half)));
        let road = sides.map(|[a, b]| [fit(outline(&a, -lane)), fit(outline(&b, lane))]);
        // (always inside its rims, the left one on the left: where there is no room for that it has none of its own)
        let road = road.filter(|[a, b]| {
            (0..=n).all(|k| {
                let across = way((right[k] - left[k]).xy());
                let [x, y, z] = [a[k], b[k], right[k]].map(|p| (p - left[k]).xy().dot(across));
                x > 0.2 && y > x + 2. * NARROWEST && z > y + 0.2
            })
        });
        let across = right[n] - left[n];
        let long2 = across.xy().length_squared().max(0.01);
        let steps = ((across.length() / 3.).ceil() as usize).clamp(2, 12);
        // (between its own road's corners it goes over the line along the other one's edge; beside them that goes on, up to its own
        // two)
        let mut places: Vec<f64> = (0..=steps).map(|k| k as f64 / steps as f64).collect();
        let mut opens = [0., 1.];
        if let Some(r) = &road {
            opens = [&r[0], &r[1]].map(|r| (r[n] - left[n]).xy().dot(across.xy()) / long2);
            let near = 0.05 / long2.sqrt();
            places.retain(|p| *p == 0. || *p == 1. || opens.iter().all(|e| (p - e).abs() > near * 6.));
            places.extend([opens[0] - near, opens[0], opens[1], opens[1] + near]);
            places.sort_by(f64::total_cmp);
        }
        let bulge = |p: f64| {
            if p < opens[0] {
                p / opens[0]
            } else if p > opens[1] {
                (p - opens[1]) / (1. - opens[1])
            } else {
                (p - opens[0]) / (opens[1] - opens[0])
            }
        };
        // Straight from one corner to the other; and where that lies outside of the other one, for its edge bends away there.
        let own: Vec<_> = places.iter().map(|p| left[n] + across * *p).collect();
        let short: Vec<_> = own.iter().map(|p| inside(p.xy(), &others).deep < -0.5).collect();
        // Along the other one's edge, so many metres inside it. (A ring's bulges out between the two corners.)
        let strip = |deep: &dyn Fn(usize) -> f64| -> Vec<DVec3> {
            let one = |(k, p): (usize, &DVec3)| {
                let mut q = p.xy();
                for _ in 0..2 {
                    let i = inside(q, &others);
                    q += i.to * (deep(k) - i.deep);
                }
                q.extend(inside(q, &others).top + ABOVE)
            };
            own.iter().enumerate().map(one).collect()
        };
        // (in the corner of two that bend it goes in further, or that would stay open)
        let edge = strip(&|k| -0.5 * (bulge(places[k]) * std::f64::consts::PI).sin());
        let lip = strip(&|k| match places[k] {
            _ if short[k] => 2. * LIP,
            p if p < opens[0] || p > opens[1] => KERB / 2.,
            _ => LIP,
        });
        let gap =
            short.contains(&true).then(|| (0..own.len()).map(|k| if short[k] { own[k] } else { edge[k] }).collect());
        Some(Mouth { from, cut: l.cut.max(r.cut), left, right, edge, lip, gap, is_over: wide.is_some(), road })
    }
}
