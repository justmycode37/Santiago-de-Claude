//! Who carries what: for every pair of trips that are the same journey, which feed's trip is kept on which
//! stretch and day, and what becomes of the rest.
//!
//! **The winner of a stretch.** The Swiss feed's trip, wherever it runs: its trips are never touched. Between two
//! other feeds, the feed that owns the country the stretch is in (a hop belongs to the country it leaves; where
//! neither feed owns that, to the one it enters; where neither owns either, to the earlier feed).
//!
//! **The loser** keeps the days the winner does not run and the stretches the winner does not cover: per group of
//! days it is cut into *pieces* (each a trip of its own, with an id of its own and an alias from the feed's id), and
//! the stretches it lost are aliases on the trips that carry them. Times are never mixed: every call of the
//! timetable is one feed's.
//!
//! **One ride.** Where a kept piece meets the trip that carries on, an in-seat continuation ties them, on the days
//! both hold. A continuation leads from the last stop of a trip to the first stop of another, so a pair is cut only
//! where that is so: at each end of what the two share, one of them begins (or ends) there. A pair that is not like
//! that (two trains that share a stretch in the middle of both) is left as it is and counted
//! ([`Decided::unclean`]).
//!
//! **An end within the other's run.** Feeds cut a train in different places, and one may call where the other does
//! not: the Swiss feed's EC runs Zürich to Bregenz without a call at St. Margrethen, DELFI's first part runs Zürich to
//! St. Margrethen. What the two share ends at St. Gallen, where neither ends. For trains with the same number the end
//! of the losing trip beyond what they share is the winner's too when the winner runs through that time and the
//! stations lie on its way ([`spans`]): the trip is not cut there, it is gone to its end, and the call the winner
//! does not make goes with it. Journeys found by their times (buses mostly) have no number that says they are one:
//! there the end is the winner's only when every call of it is at a place the winner calls at beyond what they share
//! ([`SAME_PLACE_M`]). That is the bus two feeds end at two stops of one station ("Bregenz, Bahnhof" and "Bregenz
//! Bahnhof", a minute apart) or have a few minutes apart at its first stops. Two buses that come from two villages
//! and run the last stops together stay two.
//!
//! **The loser's platforms.** A trip that wins abroad often does not say where it stops there: the Swiss feed's
//! train calls at "München Hbf", and DELFI's copy of it, which is gone, said "Gleis 12". The calls two trips share
//! on a stretch one of them lost are remembered with the stretch, and the platform the loser names goes with the
//! winner's call ([`Resolver::platforms`], `Timetable::call_stops`): only where the winner names none, the loser's
//! feed is the country's own and the winner's is not. The trip's own stop stays what it is.
//!
//! **More than one winner.** A trip may lose stretches to several trips (the Swiss feed's to the border, Austria's
//! beyond). They are applied in order: the Swiss feed first, then by feed, then the one that shares more calls. A
//! stretch already given away is not given again; the cover that wanted it is dropped for those days as a whole.

use super::pairs::{common_days, Pair, Rule};
use super::stations::SAME_PLACE_M;
use super::{and_days, any_day, days_of, or_into, shift_days, FeedCtx, Tk};
use crate::assemble::{Added, Builder, DaySet, Ends, Piece};
use crate::FeedKind;
use kante_core::*;
use rustc_hash::FxHashMap;
use std::collections::BTreeMap;

/// A stretch of a trip another trip carries.
#[derive(Clone, Debug)]
pub(crate) struct Cover {
    /// The stretch in the losing trip: positions, both included.
    pub from: u16,
    pub to: u16,
    pub winner: Tk,
    /// The same stretch in the winner.
    pub wfrom: u16,
    pub wto: u16,
    /// The winner counts the run to the loser's day plus `k`.
    pub k: i8,
    /// The days it holds, as the loser counts them.
    pub days: Vec<u64>,
    /// The calls the two share on the stretch: (the loser's position, the winner's).
    pub calls: Vec<(u16, u16)>,
    /// Calls the two share on the stretch, and how far their times are apart.
    shared: u16,
    dev: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Seg {
    /// The trip runs this stretch itself: `piece` is its number among the feed's pieces, `NONE` when the stretch
    /// is the whole trip (kept under its own id).
    Kept { from: u16, to: u16, piece: u32 },
    /// Cover `cover` of the trip carries it.
    Lost { from: u16, to: u16, cover: u32 },
}

impl Seg {
    fn ends(&self) -> (u16, u16) {
        match *self {
            Seg::Kept { from, to, .. } | Seg::Lost { from, to, .. } => (from, to),
        }
    }
}

/// What a trip is on a set of its days.
#[derive(Clone, Debug)]
pub(crate) struct Group {
    pub days: Vec<u64>,
    /// The whole trip, in order.
    pub segs: Vec<Seg>,
}

#[derive(Clone, Debug, Default)]
pub(crate) struct Cut {
    pub covers: Vec<Cover>,
    pub groups: Vec<Group>,
}

/// Counts of pairs, by rule, pair of feeds and mode.
pub(crate) type ByPair = BTreeMap<(Rule, FeedIdx, FeedIdx, u8), u64>;

#[derive(Default)]
pub(crate) struct Decided {
    pub cuts: FxHashMap<Tk, Cut>,
    /// Per feed: the pieces of its cut trips, and the days each runs.
    pub pieces: Vec<Vec<(Piece, Vec<u64>)>>,
    /// Per feed: the trips that stay whole on fewer days (trip row → days). A cut trip that is not here does not
    /// run whole any more.
    pub whole: Vec<FxHashMap<u32, Vec<u64>>>,
    /// Pairs that became covers.
    pub joined: ByPair,
    /// Pairs left as they are: the two do not begin or end where what they share does.
    pub unclean: ByPair,
    pub unclean_examples: Vec<String>,
    /// Covers dropped on some days because a stretch was already another trip's.
    pub conflicts: u64,
    /// Trips with more covers than are looked at.
    pub too_many_covers: u64,
    /// Ends of a trip beyond what a pair shares that went to the other trip ([`spans`]).
    pub ends_given: u64,
}

/// More covers of one trip than this are not looked at (the days are grouped by which of them hold).
const MAX_COVERS: usize = 24;

/// A trip as [`spans`] looks at it: its stations, and its running times and start.
type Run<'a> = (&'a [u32], (&'a [i32], i32));

/// How much later a call may be than the run that is to span it.
const SPAN_TOL: i32 = 120;

/// Whether trip `w` runs through the calls of `l` before (`start`) or after the call the two share at
/// `shared` (the position in `w`, in `l`), and past them: every such station lies between the two calls of `w`
/// around its time (the way by it is no more than half as long again, and 5 km). `shift`: what to add to `l`'s
/// times to have them as `w` counts. The calls of `w` that span them.
///
/// `at_calls` (journeys found by their times): every such call of `l` is instead at a place `w` calls at on that
/// side of what they share ([`SAME_PLACE_M`]), whatever the time; the calls of `w` from the first (to the last)
/// that is at one of them.
fn spans(b: &Builder, w: Run, l: Run, shift: i32, shared: (u16, u16), start: bool, at_calls: bool) -> Option<(u16, u16)> {
    let ((sw, (rw, w0)), (sl, (rl, l0))) = (w, l);
    let (iw, il) = (shared.0 as usize, shared.1 as usize);
    let pos = |st: u32| Some(b.stations[st as usize].pos).filter(|p| !p.is_none());
    if at_calls {
        let (of_l, of_w) = if start { (0..il, 0..iw + 1) } else { (il + 1..sl.len(), iw..sw.len()) };
        let at = |i: usize, j: usize| sw[i] == sl[j] || matches!((pos(sw[i]), pos(sl[j])), (Some(p), Some(q)) if p.dist_m(&q) <= SAME_PLACE_M);
        if !of_l.clone().all(|j| of_w.clone().any(|i| at(i, j))) {
            return None;
        }
        let mut reached = of_w.filter(|&i| of_l.clone().any(|j| at(i, j)));
        return if start { reached.next().map(|i| (i as u16, iw as u16)) } else { reached.last().map(|i| (iw as u16, i as u16)) };
    }
    let on_the_way = |u: usize, v: usize, s: u32| -> bool {
        let (Some(pu), Some(pv), Some(ps)) = (pos(sw[u]), pos(sw[v]), pos(s)) else { return false };
        pu.dist_m(&ps) + ps.dist_m(&pv) <= 1.5 * pu.dist_m(&pv) + 5000.0
    };
    if start {
        // the last call of `w` that leaves no later than `l` begins
        let first = l0 + rl[1] + shift;
        let from = (0..=iw).rev().find(|&i| w0 + rw[2 * i + 1] <= first + SPAN_TOL)?;
        for j in 0..il {
            let t = l0 + rl[2 * j + 1] + shift;
            let u = (from..iw).rev().find(|&i| w0 + rw[2 * i + 1] <= t + SPAN_TOL).unwrap_or(from);
            if u == iw || !on_the_way(u, u + 1, sl[j]) {
                return None;
            }
        }
        Some((from as u16, iw as u16))
    } else {
        let last = l0 + rl[2 * (sl.len() - 1)] + shift;
        let to = (iw..sw.len()).find(|&i| w0 + rw[2 * i] >= last - SPAN_TOL)?;
        for j in il + 1..sl.len() {
            let t = l0 + rl[2 * j] + shift;
            let v = (iw + 1..=to).find(|&i| w0 + rw[2 * i] >= t - SPAN_TOL).unwrap_or(to);
            if v == iw || !on_the_way(v - 1, v, sl[j]) {
                return None;
            }
        }
        Some((iw as u16, to as u16))
    }
}

pub(crate) fn decide(b: &Builder, feeds: &[FeedCtx], pairs: &[Pair], country: &dyn Fn(u32) -> [u8; 2]) -> Decided {
    let mut d = Decided { pieces: feeds.iter().map(|_| Vec::new()).collect(), whole: feeds.iter().map(|_| FxHashMap::default()).collect(), ..Default::default() };
    let mut covers: FxHashMap<Tk, Vec<Cover>> = FxHashMap::default();
    for p in pairs {
        let (fa, fb) = (&feeds[p.a.feed as usize], &feeds[p.b.feed as usize]);
        let (sa, sb) = (fa.stations(p.a.row), fb.stations(p.b.row));
        let key = (p.rule, p.a.feed, p.b.feed, fa.trips.mode[p.a.row as usize]);
        let (first, last) = (p.m[0], p.m[p.m.len() - 1]);
        // a wins a hop from a station in `c1` to one in `c2`
        let wins = |c1: [u8; 2], c2: [u8; 2]| -> bool {
            if fa.kind == FeedKind::Swiss || fa.owns(c1) {
                true
            } else if fb.owns(c1) {
                false
            } else {
                fa.owns(c2) || !fb.owns(c2)
            }
        };
        // an end only one of the two has beyond what they share, within the other's run: (a is the one that
        // runs through, its calls that span it)
        let beyond = |start: bool| -> Option<(bool, (u16, u16))> {
            let at_calls = p.rule != Rule::Number;
            let (ra, rb) = ((sa, fa.times(p.a.row)), (sb, fb.times(p.b.row)));
            let shared = if start { first } else { last };
            let hops = |s: &[u32], at: u16| if start { 0..at as usize } else { at as usize..s.len() - 1 };
            let shift = p.k as i32 * 86_400;
            if hops(sb, shared.1).all(|h| wins(country(sb[h]), country(sb[h + 1]))) {
                if let Some(w) = spans(b, ra, rb, -shift, shared, start, at_calls) {
                    return Some((true, w));
                }
            }
            if hops(sa, shared.0).all(|h| !wins(country(sa[h]), country(sa[h + 1]))) {
                return spans(b, rb, ra, shift, (shared.1, shared.0), start, at_calls).map(|w| (false, w));
            }
            None
        };
        let begin = if first.0 == 0 || first.1 == 0 { Ok(None) } else { beyond(true).map(Some).ok_or(()) };
        let end = if last.0 as usize == sa.len() - 1 || last.1 as usize == sb.len() - 1 { Ok(None) } else { beyond(false).map(Some).ok_or(()) };
        if p.m.len() == 1 && !matches!((&begin, &end), (Ok(Some(_)), Ok(None)) | (Ok(None), Ok(Some(_)))) {
            // one shared call and no end to give: two parts of a train, each feed's own
            continue;
        }
        let (Ok(begin), Ok(end)) = (begin, end) else {
            let n = d.unclean.entry(key).or_default();
            *n += 1;
            // a few of each kind, with where each begins and ends beside what the two share: [end] shared .. shared [end]
            if *n <= 4 {
                let name = |st: u32| b.stations[st as usize].name.as_str();
                let ends = |s: &[u32], f: u16, l: u16| {
                    let before = if f > 0 { format!("[{}] ", name(s[0])) } else { String::new() };
                    let after = if (l as usize) < s.len() - 1 { format!(" [{}]", name(s[s.len() - 1])) } else { String::new() };
                    format!("{} calls: {before}{} .. {}{after}", s.len(), name(s[f as usize]), name(s[l as usize]))
                };
                d.unclean_examples.push(format!(
                    "{} {} {}:{} ({}) and {}:{} ({})",
                    if p.rule == Rule::Number { "number" } else { "time" },
                    fa.line_name(p.a.row),
                    fa.id,
                    fa.raw_id(p.a.row),
                    ends(sa, first.0, last.0),
                    fb.id,
                    fb.raw_id(p.b.row),
                    ends(sb, first.1, last.1)
                ));
            }
            continue;
        };
        *d.joined.entry(key).or_default() += 1;
        d.ends_given += begin.is_some() as u64 + end.is_some() as u64;
        // the winner of every hop between two shared calls
        let a_wins = |i: usize| wins(country(sa[p.m[i].0 as usize]), country(sa[p.m[i + 1].0 as usize]));
        let days_a = common_days(b, feeds, p);
        let days_b = shift_days(&days_a, -(p.k as i32), b.n_days);
        let dev = p.dev / p.m.len() as u32;
        let cover = |w: bool, x: (u16, u16), y: (u16, u16), shared: u16| {
            if w {
                Cover { from: x.1, to: y.1, winner: p.a, wfrom: x.0, wto: y.0, k: p.k, days: days_b.clone(), calls: Vec::new(), shared, dev }
            } else {
                Cover { from: x.0, to: y.0, winner: p.b, wfrom: x.1, wto: y.1, k: -p.k, days: days_a.clone(), calls: Vec::new(), shared, dev }
            }
        };
        let mut runs: Vec<(bool, Cover)> = Vec::new();
        let mut i = 0;
        while i + 1 < p.m.len() {
            let w = a_wins(i);
            let mut j = i + 1;
            while j + 1 < p.m.len() && a_wins(j) == w {
                j += 1;
            }
            // hops i..j are one winner's: calls m[i] to m[j]
            runs.push((w, cover(w, p.m[i], p.m[j], (j - i + 1) as u16)));
            i = j;
        }
        // the ends given: the cover beside it reaches to the end, or a cover of its own does
        if let Some((w, (wfrom, wto))) = begin {
            match runs.first_mut() {
                Some((rw, c)) if *rw == w => (c.from, c.wfrom) = (0, wfrom),
                _ => runs.insert(0, (w, cover(w, if w { (wfrom, 0) } else { (0, wfrom) }, if w { (wto, first.1) } else { (first.0, wto) }, 1))),
            }
        }
        if let Some((w, (wfrom, wto))) = end {
            let (la, lb) = (sa.len() as u16 - 1, sb.len() as u16 - 1);
            match runs.last_mut() {
                Some((rw, c)) if *rw == w => (c.to, c.wto) = (if w { lb } else { la }, wto),
                _ => runs.push((w, cover(w, if w { (wfrom, last.1) } else { (last.0, wfrom) }, if w { (wto, lb) } else { (la, wto) }, 1))),
            }
        }
        for (w, mut c) in runs {
            c.calls = p.m.iter().map(|&(ia, ib)| if w { (ib, ia) } else { (ia, ib) }).filter(|&(l, _)| c.from <= l && l <= c.to).collect();
            covers.entry(if w { p.b } else { p.a }).or_default().push(c);
        }
    }

    let mut losers: Vec<Tk> = covers.keys().copied().collect();
    losers.sort_unstable();
    let mut piece_of: FxHashMap<(Tk, u16, u16), u32> = FxHashMap::default();
    for t in losers {
        let mut cs = covers.remove(&t).expect("a key");
        // (the trip's twin in its own feed before all: what is left of the trip is what is left of the twin)
        cs.sort_by_key(|c| (c.winner.feed != t.feed, c.winner.feed, std::cmp::Reverse(c.shared), c.dev, c.winner.row, c.from));
        if cs.len() > MAX_COVERS {
            d.too_many_covers += 1;
            cs.truncate(MAX_COVERS);
        }
        let n_calls = feeds[t.feed as usize].stations(t.row).len();
        let all = days_of(b, feeds, t);
        // the trip's days by which covers hold
        let mut by_sig: BTreeMap<u32, Vec<u64>> = BTreeMap::new();
        for (w, &word) in all.iter().enumerate() {
            let mut x = word;
            while x != 0 {
                let bit = x.trailing_zeros();
                x &= x - 1;
                let sig = cs.iter().enumerate().fold(0u32, |s, (i, c)| s | ((c.days[w] >> bit & 1) as u32) << i);
                by_sig.entry(sig).or_insert_with(|| vec![0; all.len()])[w] |= 1 << bit;
            }
        }
        // … and by what that makes of the trip
        let mut by_owner: BTreeMap<Vec<u32>, Vec<u64>> = BTreeMap::new();
        for (sig, days) in by_sig {
            let mut owner = vec![NONE; n_calls - 1];
            let mut applied: Vec<u32> = Vec::new();
            for (i, c) in cs.iter().enumerate().filter(|(i, _)| sig >> i & 1 != 0) {
                let hops = c.from as usize..c.to as usize;
                if owner[hops.clone()].iter().all(|&o| o == NONE) {
                    owner[hops].fill(i as u32);
                    applied.push(i as u32);
                } else {
                    d.conflicts += 1;
                }
            }
            or_into(by_owner.entry(applied).or_insert_with(|| vec![0; all.len()]), &days);
        }
        if by_owner.len() == 1 && by_owner.contains_key(&Vec::new()) {
            continue;
        }
        let mut cut = Cut { covers: cs, groups: Vec::new() };
        for (applied, days) in by_owner {
            let mut owner = vec![NONE; n_calls - 1];
            for &i in &applied {
                owner[cut.covers[i as usize].from as usize..cut.covers[i as usize].to as usize].fill(i);
            }
            let mut segs = Vec::new();
            let mut h = 0;
            while h < owner.len() {
                let mut e = h + 1;
                while e < owner.len() && owner[e] == owner[h] {
                    e += 1;
                }
                let (from, to) = (h as u16, e as u16);
                if owner[h] != NONE {
                    segs.push(Seg::Lost { from, to, cover: owner[h] });
                } else if (h, e) == (0, owner.len()) {
                    d.whole[t.feed as usize].insert(t.row, days.clone());
                    segs.push(Seg::Kept { from, to, piece: NONE });
                } else {
                    let pieces = &mut d.pieces[t.feed as usize];
                    let piece = *piece_of.entry((t, from, to)).or_insert_with(|| {
                        pieces.push((Piece { src: t.row, from, to }, vec![0; all.len()]));
                        pieces.len() as u32 - 1
                    });
                    or_into(&mut pieces[piece as usize].1, &days);
                    segs.push(Seg::Kept { from, to, piece });
                }
                h = e;
            }
            cut.groups.push(Group { days, segs });
        }
        d.cuts.insert(t, cut);
    }
    d
}

/// The trips of the timetable that stand for trip rows and their pieces, once every feed's trips are in.
pub(crate) struct Resolver<'a> {
    pub decided: &'a Decided,
    pub feeds: &'a [FeedCtx<'a>],
    pub added: &'a [Added],
    /// The services' days as they were when the feeds' own services were all in.
    pub bits: Vec<u64>,
    pub words: usize,
    pub n_days: u32,
}

/// A trip of the timetable, the days meant (as that trip counts them), and how many days later that is than the
/// trip that was asked about counts.
type Found = (TripIdx, Vec<u64>, i32);

const MAX_DEPTH: u32 = 4;

impl<'a> Resolver<'a> {
    pub fn new(b: &Builder, decided: &'a Decided, feeds: &'a [FeedCtx<'a>], added: &'a [Added]) -> Resolver<'a> {
        Resolver { decided, feeds, added, bits: b.bits.clone(), words: b.words, n_days: b.n_days }
    }

    fn days(&self, t: Tk) -> &[u64] {
        let s = self.feeds[t.feed as usize].service(t.row) as usize;
        &self.bits[s * self.words..(s + 1) * self.words]
    }

    fn last(&self, t: Tk) -> u16 {
        self.feeds[t.feed as usize].stations(t.row).len() as u16 - 1
    }

    fn kept(&self, t: Tk, piece: u32) -> TripIdx {
        match piece {
            NONE => self.added[t.feed as usize].final_of_src[t.row as usize],
            p => self.added[t.feed as usize].final_of_piece[p as usize],
        }
    }

    /// What begins (`start`) or ends at call `pos` of trip row `t` on `days` and stands for `t` from (to) there.
    fn at(&self, t: Tk, pos: u16, days: &[u64], start: bool, depth: u32, out: &mut Vec<Found>) {
        let Some(cut) = self.decided.cuts.get(&t) else {
            let trip = self.added[t.feed as usize].final_of_src[t.row as usize];
            let here = if start { pos == 0 } else { pos == self.last(t) };
            let d = and_days(days, self.days(t));
            if here && trip != NONE && any_day(&d) {
                out.push((trip, d, 0));
            }
            return;
        };
        for g in &cut.groups {
            let d = and_days(days, &g.days);
            if !any_day(&d) {
                continue;
            }
            let Some(seg) = g.segs.iter().find(|s| if start { s.ends().0 == pos } else { s.ends().1 == pos }) else { continue };
            match *seg {
                Seg::Kept { piece, .. } => {
                    let trip = self.kept(t, piece);
                    if trip != NONE {
                        out.push((trip, d, 0));
                    }
                }
                Seg::Lost { cover, .. } if depth < MAX_DEPTH => {
                    let c = &cut.covers[cover as usize];
                    let mut inner = Vec::new();
                    self.at(c.winner, if start { c.wfrom } else { c.wto }, &shift_days(&d, c.k as i32, self.n_days), start, depth + 1, &mut inner);
                    out.extend(inner.into_iter().map(|(trip, days, k)| (trip, days, k + c.k as i32)));
                }
                Seg::Lost { .. } => {}
            }
        }
    }

    /// The trips that carry the calls `from..=to` of trip row `t` on `days`: each with the stretch of it that
    /// does (positions in that trip), its days (as it counts them) and how many days later it counts the run than
    /// `t` does.
    fn holders(&self, t: Tk, from: u16, to: u16, days: &[u64], depth: u32, k: i32, out: &mut Vec<(TripIdx, u16, u16, Vec<u64>, i32)>) {
        let Some(cut) = self.decided.cuts.get(&t) else {
            let trip = self.added[t.feed as usize].final_of_src[t.row as usize];
            let d = and_days(days, self.days(t));
            if trip != NONE && any_day(&d) {
                out.push((trip, from, to, d, k));
            }
            return;
        };
        for g in &cut.groups {
            let d = and_days(days, &g.days);
            if !any_day(&d) {
                continue;
            }
            for seg in &g.segs {
                let (s0, s1) = seg.ends();
                if s1 <= from || s0 >= to {
                    continue;
                }
                match *seg {
                    Seg::Kept { piece, .. } => {
                        let trip = self.kept(t, piece);
                        if trip != NONE {
                            out.push((trip, from.max(s0) - s0, to.min(s1) - s0, d.clone(), k));
                        }
                    }
                    Seg::Lost { cover, .. } if depth < MAX_DEPTH => {
                        let c = &cut.covers[cover as usize];
                        self.holders(c.winner, c.wfrom, c.wto, &shift_days(&d, c.k as i32, self.n_days), depth + 1, k + c.k as i32, out);
                    }
                    Seg::Lost { .. } => {}
                }
            }
        }
    }

    /// The in-seat continuations at the cuts: `(from, to, the days as `from` counts them)`.
    pub fn continuations(&self) -> Vec<(TripIdx, TripIdx, Vec<u64>)> {
        let mut keys: Vec<Tk> = self.decided.cuts.keys().copied().collect();
        keys.sort_unstable();
        let mut out = Vec::new();
        let (mut before, mut after): (Vec<Found>, Vec<Found>) = (Vec::new(), Vec::new());
        for t in keys {
            let cut = &self.decided.cuts[&t];
            for g in &cut.groups {
                for w in g.segs.windows(2) {
                    before.clear();
                    after.clear();
                    for (seg, start, found) in [(&w[0], false, &mut before), (&w[1], true, &mut after)] {
                        match *seg {
                            Seg::Kept { piece, .. } => {
                                let trip = self.kept(t, piece);
                                if trip != NONE {
                                    found.push((trip, g.days.clone(), 0));
                                }
                            }
                            Seg::Lost { cover, .. } => {
                                let c = &cut.covers[cover as usize];
                                let mut inner = Vec::new();
                                self.at(c.winner, if start { c.wfrom } else { c.wto }, &shift_days(&g.days, c.k as i32, self.n_days), start, 1, &mut inner);
                                found.extend(inner.into_iter().map(|(trip, days, k)| (trip, days, k + c.k as i32)));
                            }
                        }
                    }
                    for (ta, da, ka) in &before {
                        for (tb, db, kb) in &after {
                            if ta == tb {
                                continue;
                            }
                            // both as the cut trip counts the days, then as `from` does
                            let common = and_days(&shift_days(da, -ka, self.n_days), &shift_days(db, -kb, self.n_days));
                            if any_day(&common) {
                                out.push((*ta, *tb, shift_days(&common, *ka, self.n_days)));
                            }
                        }
                    }
                }
            }
        }
        out
    }

    /// The stops the cut trips name at the calls another trip carries for them: `(that trip, the call's position
    /// in it, the cut trip's feed, its stop row there, the days as that trip counts them)`. Only where the trip
    /// that carries the call is a whole trip of its feed (the Swiss feed's all are): a piece has positions of its
    /// own.
    pub fn platforms(&self) -> Vec<(TripIdx, u16, FeedIdx, u32, Vec<u64>)> {
        let mut keys: Vec<Tk> = self.decided.cuts.keys().copied().collect();
        keys.sort_unstable();
        let mut out = Vec::new();
        for t in keys {
            let cut = &self.decided.cuts[&t];
            for g in &cut.groups {
                for seg in &g.segs {
                    let Seg::Lost { cover, .. } = *seg else { continue };
                    let c = &cut.covers[cover as usize];
                    let trip = self.added[c.winner.feed as usize].final_of_src[c.winner.row as usize];
                    if trip == NONE || self.decided.cuts.contains_key(&c.winner) {
                        continue;
                    }
                    let days = shift_days(&g.days, c.k as i32, self.n_days);
                    out.extend(c.calls.iter().map(|&(l, w)| (trip, w, t.feed, self.feeds[t.feed as usize].stop_row(t.row, l), days.clone())));
                }
            }
        }
        out
    }

    /// The aliases of the cut trips: `(the trip's feed and row, the trip that stands for it, from, to, days, how
    /// many days later that trip counts the run)`; days `None`: whenever that trip runs (a piece of the trip itself,
    /// which counts the days as the trip does).
    pub fn aliases(&self) -> Vec<(Tk, TripIdx, u16, u16, Option<Vec<u64>>, i8)> {
        let mut keys: Vec<Tk> = self.decided.cuts.keys().copied().collect();
        keys.sort_unstable();
        let mut out = Vec::new();
        for t in keys {
            let cut = &self.decided.cuts[&t];
            let mut held: BTreeMap<(TripIdx, u16, u16, i32), Vec<u64>> = BTreeMap::new();
            let mut own: Vec<TripIdx> = Vec::new();
            for g in &cut.groups {
                for seg in &g.segs {
                    match *seg {
                        Seg::Kept { piece: NONE, .. } => {}
                        Seg::Kept { piece, .. } => own.push(self.kept(t, piece)),
                        Seg::Lost { cover, .. } => {
                            let c = &cut.covers[cover as usize];
                            let mut found = Vec::new();
                            self.holders(c.winner, c.wfrom, c.wto, &shift_days(&g.days, c.k as i32, self.n_days), 1, c.k as i32, &mut found);
                            for (trip, from, to, days, k) in found {
                                or_into(held.entry((trip, from, to, k)).or_insert_with(|| vec![0; self.words]), &days);
                            }
                        }
                    }
                }
            }
            own.sort_unstable();
            own.dedup();
            out.extend(own.into_iter().filter(|&p| p != NONE).map(|p| (t, p, 0, TripAlias::WHOLE, None, 0)));
            // (a run is joined within a day or two of where each feed puts it: `pairs` tries -1, 0 and 1 a pair)
            out.extend(held.into_iter().map(|((trip, from, to, k), days)| (t, trip, from, to, Some(days), k.clamp(i8::MIN as i32, i8::MAX as i32) as i8)));
        }
        out
    }
}

/// A feed's trip rows as what stands for them ([`Ends`]): for what the feed itself says of its trips' ends (its
/// continuations, its blocks).
pub(crate) struct FeedEnds<'a> {
    pub res: &'a Resolver<'a>,
    pub feed: FeedIdx,
}

impl FeedEnds<'_> {
    fn of(&self, row: u32, start: bool, out: &mut Vec<(TripIdx, DaySet)>) {
        let t = Tk { feed: self.feed, row };
        if !self.res.decided.cuts.contains_key(&t) {
            let trip = self.res.added[self.feed as usize].final_of_src[row as usize];
            if trip != NONE {
                out.push((trip, None));
            }
            return;
        }
        let mut found = Vec::new();
        let pos = if start { 0 } else { self.res.last(t) };
        self.res.at(t, pos, self.res.days(t), start, 0, &mut found);
        out.extend(found.into_iter().map(|(trip, days, _)| (trip, Some(days))));
    }
}

impl Ends for FeedEnds<'_> {
    fn starts(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>) {
        self.of(row, true, out)
    }
    fn ends(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>) {
        self.of(row, false, out)
    }
}
