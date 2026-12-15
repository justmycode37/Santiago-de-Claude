//! Stretch ownership, cutting losing trips into pieces, continuations, call-stop platforms, and aliases.

use super::pairs::{common_days, Pair, Rule};
use super::stations::SAME_PLACE_M;
use super::{and_days, any_day, days_of, or_into, shift_days, FeedCtx, Tk};
use crate::import::{Added, Builder, DaySet, Piece};
use crate::FeedKind;
use kante_core::*;
use rustc_hash::FxHashMap;
use std::collections::BTreeMap;

#[derive(Clone, Debug)]
pub(crate) struct Cover {
    pub from: u16,
    pub to: u16,
    pub winner: Tk,
    pub wfrom: u16,
    pub wto: u16,
    pub k: i8,
    pub days: Vec<u64>,
    pub calls: Vec<(u16, u16)>,
    shared: u16,
    dev: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Seg {
    Kept { from: u16, to: u16, piece: u32 },
    Lost { from: u16, to: u16, cover: u32 },
}

impl Seg {
    fn ends(&self) -> (u16, u16) {
        match *self {
            Seg::Kept { from, to, .. } | Seg::Lost { from, to, .. } => (from, to),
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) struct Group {
    pub days: Vec<u64>,
    pub segs: Vec<Seg>,
}

#[derive(Clone, Debug, Default)]
pub(crate) struct Cut {
    pub covers: Vec<Cover>,
    pub groups: Vec<Group>,
}

pub(crate) type ByPair = BTreeMap<(Rule, FeedIdx, FeedIdx, u8), u64>;

#[derive(Default)]
pub(crate) struct Decided {
    pub cuts: FxHashMap<Tk, Cut>,
    pub pieces: Vec<Vec<(Piece, Vec<u64>)>>,
    pub whole: Vec<FxHashMap<u32, Vec<u64>>>,
    pub joined: ByPair,
    pub unclean: ByPair,
    pub unclean_examples: Vec<String>,
    pub conflicts: u64,
    pub too_many_covers: u64,
    pub ends_given: u64,
}

const MAX_COVERS: usize = 24;
const SPAN_TOL: i32 = 120;
const MAX_DEPTH: u32 = 4;

type Run<'a> = (&'a [u32], (&'a [i32], i32));
type Found = (TripIdx, Vec<u64>, i32);
pub(crate) type Alias = (Tk, TripIdx, u16, u16, Option<Vec<u64>>, i8);

/// Whether winner `w` spans loser `l`'s overhanging start/end beyond `shared`.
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
        return if start { reached.next().map(|i| (i as u16, iw as u16)) } else { reached.next_back().map(|i| (iw as u16, i as u16)) };
    }
    let on_the_way = |u: usize, v: usize, s: u32| -> bool {
        let (Some(pu), Some(pv), Some(ps)) = (pos(sw[u]), pos(sw[v]), pos(s)) else { return false };
        pu.dist_m(&ps) + ps.dist_m(&pv) <= 1.5 * pu.dist_m(&pv) + 5000.0
    };
    if start {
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
        let wins = |c1: [u8; 2], c2: [u8; 2]| if fa.kind == FeedKind::Swiss || fa.owns(c1) { true } else if fb.owns(c1) { false } else { fa.owns(c2) || !fb.owns(c2) };
        let beyond = |start: bool| -> Option<(bool, (u16, u16))> {
            let (at_calls, (ra, rb)) = (p.rule != Rule::Number, ((sa, fa.times(p.a.row)), (sb, fb.times(p.b.row))));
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
            continue;
        }
        let (Ok(begin), Ok(end)) = (begin, end) else {
            let n = d.unclean.entry(key).or_default();
            *n += 1;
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
                    fa.line_name(p.a.row), fa.id, fa.raw_id(p.a.row), ends(sa, first.0, last.0),
                    fb.id, fb.raw_id(p.b.row), ends(sb, first.1, last.1)
                ));
            }
            continue;
        };
        *d.joined.entry(key).or_default() += 1;
        d.ends_given += begin.is_some() as u64 + end.is_some() as u64;
        let a_wins = |i: usize| wins(country(sa[p.m[i].0 as usize]), country(sa[p.m[i + 1].0 as usize]));
        let days_a = common_days(b, feeds, p);
        let days_b = shift_days(&days_a, -(p.k as i32), b.n_days);
        let dev = p.dev / p.m.len() as u32;
        let cover = |w: bool, x: (u16, u16), y: (u16, u16), shared: u16| if w {
            Cover { from: x.1, to: y.1, winner: p.a, wfrom: x.0, wto: y.0, k: p.k, days: days_b.clone(), calls: Vec::new(), shared, dev }
        } else {
            Cover { from: x.0, to: y.0, winner: p.b, wfrom: x.1, wto: y.1, k: -p.k, days: days_a.clone(), calls: Vec::new(), shared, dev }
        };
        let (mut runs, mut i) = (Vec::new(), 0);
        while i + 1 < p.m.len() {
            let w = a_wins(i);
            let mut j = i + 1;
            while j + 1 < p.m.len() && a_wins(j) == w {
                j += 1;
            }
            runs.push((w, cover(w, p.m[i], p.m[j], (j - i + 1) as u16)));
            i = j;
        }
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
        cs.sort_by_key(|c| (c.winner.feed != t.feed, c.winner.feed, std::cmp::Reverse(c.shared), c.dev, c.winner.row, c.from));
        if cs.len() > MAX_COVERS {
            d.too_many_covers += 1;
            cs.truncate(MAX_COVERS);
        }
        let (n_calls, all) = (feeds[t.feed as usize].stations(t.row).len(), days_of(b, feeds, t));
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
        let mut by_owner: BTreeMap<Vec<u32>, Vec<u64>> = BTreeMap::new();
        for (sig, days) in by_sig {
            let (mut owner, mut applied) = (vec![NONE; n_calls - 1], Vec::new());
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
            let (mut segs, mut h) = (Vec::new(), 0);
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

pub(crate) struct Resolver<'a> {
    pub decided: &'a Decided,
    pub feeds: &'a [FeedCtx<'a>],
    pub added: &'a [Added],
    pub bits: Vec<u64>,
    pub words: usize,
    pub n_days: u32,
}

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
    fn sorted_keys(&self) -> Vec<Tk> {
        let mut keys: Vec<Tk> = self.decided.cuts.keys().copied().collect();
        keys.sort_unstable();
        keys
    }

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

    fn holders(&self, t: Tk, (from, to): (u16, u16), days: &[u64], depth: u32, k: i32, out: &mut Vec<(TripIdx, u16, u16, Vec<u64>, i32)>) {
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
                        self.holders(c.winner, (c.wfrom, c.wto), &shift_days(&d, c.k as i32, self.n_days), depth + 1, k + c.k as i32, out);
                    }
                    Seg::Lost { .. } => {}
                }
            }
        }
    }

    pub fn continuations(&self) -> Vec<(TripIdx, TripIdx, Vec<u64>)> {
        let (mut out, mut before, mut after) = (Vec::new(), Vec::new(), Vec::new());
        for t in self.sorted_keys() {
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
                            if ta != tb {
                                let common = and_days(&shift_days(da, -ka, self.n_days), &shift_days(db, -kb, self.n_days));
                                if any_day(&common) {
                                    out.push((*ta, *tb, shift_days(&common, *ka, self.n_days)));
                                }
                            }
                        }
                    }
                }
            }
        }
        out
    }

    pub fn platforms(&self) -> Vec<(TripIdx, u16, FeedIdx, u32, Vec<u64>)> {
        let mut out = Vec::new();
        for t in self.sorted_keys() {
            let cut = &self.decided.cuts[&t];
            for g in &cut.groups {
                for &seg in &g.segs {
                    let Seg::Lost { cover, .. } = seg else { continue };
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

    pub fn aliases(&self) -> Vec<Alias> {
        let mut out = Vec::new();
        for t in self.sorted_keys() {
            let cut = &self.decided.cuts[&t];
            let mut held: BTreeMap<(TripIdx, u16, u16, i32), Vec<u64>> = BTreeMap::new();
            let mut own = Vec::new();
            for g in &cut.groups {
                for &seg in &g.segs {
                    match seg {
                        Seg::Kept { piece: NONE, .. } => {}
                        Seg::Kept { piece, .. } => own.push(self.kept(t, piece)),
                        Seg::Lost { cover, .. } => {
                            let c = &cut.covers[cover as usize];
                            let mut found = Vec::new();
                            self.holders(c.winner, (c.wfrom, c.wto), &shift_days(&g.days, c.k as i32, self.n_days), 1, c.k as i32, &mut found);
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
            out.extend(held.into_iter().map(|((trip, from, to, k), days)| (t, trip, from, to, Some(days), k.clamp(i8::MIN as i32, i8::MAX as i32) as i8)));
        }
        out
    }
}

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
        self.res.at(t, if start { 0 } else { self.res.last(t) }, self.res.days(t), start, 0, &mut found);
        out.extend(found.into_iter().map(|(trip, days, _)| (trip, Some(days))));
    }
    pub fn starts(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>) {
        self.of(row, true, out)
    }
    pub fn ends(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>) {
        self.of(row, false, out)
    }
}
