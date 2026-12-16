//! Cross-feed and intra-feed duplicate journey matching:
//! - Trains by number: matching rail train number + >=2 aligned calls within [`RAIL_TOL`] on a common day (or 1 end call within [`ONE_TOL`]); intra-feed twins within [`TWIN_TOL`] keep the one with more platforms.
//! - Everything else by time: same mode + >=2 aligned calls within [`TIME_TOL`] + common day + same line or >=4 calls / >=60% of shorter trip ([`time_guard`]).
//! - Compares across day shifts `-1..=1` for past-midnight operating-day conventions (25:10 vs 01:10).

use super::{any_day, days_of, shift_days, FeedCtx, Tk, RAIL, UNUSABLE};
use crate::import::Builder;
use kante_core::FeedIdx;
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};

/// Alignment tolerances (s): rail number match, single shared end call, intra-feed twin, time match, soft-station match.
pub(crate) const RAIL_TOL: i32 = 600;
pub(crate) const ONE_TOL: i32 = 120;
const TWIN_TOL: i32 = 60;
pub(crate) const TIME_TOL: i32 = 120;
pub(crate) const SOFT_TOL: i32 = 45;
const DAY: i32 = 86_400;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Rule { Number, Time }

/// Matched journey pair (`a` earlier feed or kept twin; `b`'s times = `a`'s + `k` days; `m`: rising call pairs; `dev`: summed |dt|).
#[derive(Clone, Debug)]
pub(crate) struct Pair { pub a: Tk, pub b: Tk, pub k: i8, pub m: Vec<(u16, u16)>, pub dev: u32, pub rule: Rule }

/// Candidate/rejection counters for number-based and time-based journey matching.
#[derive(Clone, Debug, Default)]
pub struct PairStats {
    pub number_candidates: u64, pub number_not_aligned: u64, pub number_no_common_day: u64,
    pub time_candidates: u64, pub time_not_aligned: u64, pub time_no_common_day: u64,
    pub time_same_line: u64, pub time_by_stretch: u64, pub time_other_line: u64,
}
impl PairStats {
    fn add(&mut self, o: &PairStats) {
        self.number_candidates += o.number_candidates; self.number_not_aligned += o.number_not_aligned; self.number_no_common_day += o.number_no_common_day;
        self.time_candidates += o.time_candidates; self.time_not_aligned += o.time_not_aligned; self.time_no_common_day += o.time_no_common_day;
        self.time_same_line += o.time_same_line; self.time_by_stretch += o.time_by_stretch; self.time_other_line += o.time_other_line;
    }
}

/// Soft station equivalence pairs `(a, b)` (nearby rail stations during station join, or cross-feed stations within `SAME_PLACE_M`).
pub(crate) type Soft = FxHashSet<(u32, u32)>;

/// Greedily aligns calls of two trips within `tol` (or `SOFT_TOL.min(tol)` for `soft` pairs); returns `(day_shift, pairs, dev)` if `>= min`.
pub(crate) fn align_by(sa: &[u32], ta: (&[i32], i32), sb: &[u32], tb: (&[i32], i32), tol: i32, soft: Option<&Soft>, min: usize) -> Option<(i8, Vec<(u16, u16)>, u32)> {
    let ((ra, a0), (rb, b0)) = (ta, tb);
    let (mut m, mut k, mut dev, mut next) = (Vec::new(), None, 0u32, 0usize);
    for (j, &s) in sb.iter().enumerate() {
        'call: for exact in [true, false] {
            if !exact && soft.is_none() { break; }
            let start = next;
            for i in start..sa.len() {
                let tol = if exact && sa[i] == s { tol }
                    else if !exact && sa[i] != s && soft.is_some_and(|near| near.contains(&(sa[i], s))) { SOFT_TOL.min(tol) }
                    else { continue };
                // Compare arrival-to-arrival and departure-to-departure, taking the closer (dwell-time differences).
                let (d_arr, d_dep) = ((b0 + rb[2 * j]) - (a0 + ra[2 * i]), (b0 + rb[2 * j + 1]) - (a0 + ra[2 * i + 1]));
                let kk = k.unwrap_or_else(|| (d_dep as f64 / DAY as f64).round() as i32);
                let off = (d_arr - kk * DAY).abs().min((d_dep - kk * DAY).abs());
                if (-1..=1).contains(&kk) && off <= tol {
                    (k, dev, next) = (Some(kk), dev + off as u32, i + 1);
                    m.push((i as u16, j as u16));
                    break 'call;
                }
            }
        }
    }
    (m.len() >= min.max(1)).then(|| (k.unwrap_or(0) as i8, m, dev))
}

/// Service days on which both trips of `p` run, in `p.a`'s operating-day frame.
pub(crate) fn common_days(b: &Builder, feeds: &[FeedCtx], p: &Pair) -> Vec<u64> {
    let other = shift_days(days_of(b, feeds, p.b), p.k as i32, b.n_days);
    days_of(b, feeds, p.a).iter().zip(&other).map(|(x, y)| x & y).collect()
}

fn line_key(name: &str) -> String { name.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect() }

/// Rejects parallel lines matched by time unless line names agree or overlap is >=4 calls and >=60% of the shorter trip.
fn time_guard(feeds: &[FeedCtx], p: &Pair, st: &mut PairStats) -> bool {
    let (fa, fb) = (&feeds[p.a.feed as usize], &feeds[p.b.feed as usize]);
    let (na, nb) = (line_key(fa.line_name(p.a.row)), line_key(fb.line_name(p.b.row)));
    if !na.is_empty() && na == nb { st.time_same_line += 1; return true; }
    let shorter = fa.stations(p.a.row).len().min(fb.stations(p.b.row).len());
    if p.m.len() >= 4 && p.m.len() * 10 >= shorter * 6 { st.time_by_stretch += 1; return true; }
    st.time_other_line += 1;
    false
}

fn bloom(stations: &[u32]) -> u64 { stations.iter().fold(0u64, |b, &s| b | 1 << ((s as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) >> 58)) }

/// Validates a candidate pair (`one`: allow a single shared end call within [`ONE_TOL`]).
#[allow(clippy::too_many_arguments)]
fn check(b: &Builder, feeds: &[FeedCtx], x: Tk, y: Tk, tol: i32, rule: Rule, soft: Option<&Soft>, one: bool, st: &mut PairStats) -> Option<Pair> {
    let (fa, fb) = (&feeds[x.feed as usize], &feeds[y.feed as usize]);
    let (sa, sb) = (fa.stations(x.row), fb.stations(y.row));
    let found = align_by(sa, fa.times(x.row), sb, fb.times(y.row), tol, soft, if one { 1 } else { 2 }).filter(|(_, m, dev)| {
        if m.len() > 1 { return true; }
        let ((i, j), (la, lb)) = ((m[0].0 as usize, m[0].1 as usize), (sa.len() - 1, sb.len() - 1));
        *dev <= ONE_TOL as u32 && ((i == la && j != 0) || (i == 0 && j != lb) || (j == lb && i != 0) || (j == 0 && i != la))
    });
    let Some((k, m, dev)) = found else {
        *(if rule == Rule::Number { &mut st.number_not_aligned } else { &mut st.time_not_aligned }) += 1;
        return None;
    };
    let p = Pair { a: x, b: y, k, m, dev, rule };
    if !any_day(&common_days(b, feeds, &p)) {
        *(if rule == Rule::Number { &mut st.number_no_common_day } else { &mut st.time_no_common_day }) += 1;
        return None;
    }
    (rule != Rule::Time || time_guard(feeds, &p, st)).then_some(p)
}

/// Finds all duplicate journey pairs across feeds (`later`: restrict `b.feed == later` during station join; `soft`: soft station matches).
pub(crate) fn find(b: &Builder, feeds: &[FeedCtx], later: Option<FeedIdx>, soft: Option<&Soft>, stats: &mut PairStats) -> Vec<Pair> {
    let (wanted, mut out) = (|fa: FeedIdx, fb: FeedIdx| fa < fb && later.is_none_or(|l| fb == l), Vec::new());

    // 1. Trains by number across feeds.
    let mut numbered: Vec<(u64, Tk)> = feeds.iter()
        .flat_map(|f| f.trips.num.iter().enumerate().filter(|(_, &n)| n != 0).map(move |(row, &n)| (n, Tk { feed: f.idx, row: row as u32 })))
        .collect();
    numbered.par_sort_unstable();
    let groups: Vec<&[(u64, Tk)]> = numbered.chunk_by(|a, b| a.0 == b.0).filter(|g| g[0].1.feed != g[g.len() - 1].1.feed).collect();
    let found: Vec<(Vec<Pair>, PairStats)> = groups.par_iter().map(|g| {
        let (mut st, mut pairs, blooms) = (PairStats::default(), Vec::new(), g.iter().map(|&(_, t)| bloom(feeds[t.feed as usize].stations(t.row))).collect::<Vec<_>>());
        for (xi, &(_, x)) in g.iter().enumerate() {
            for (yi, &(_, y)) in g.iter().enumerate().skip(xi + 1) {
                if !wanted(x.feed, y.feed) || (soft.is_none() && blooms[xi] & blooms[yi] == 0) { continue; }
                st.number_candidates += 1;
                pairs.extend(check(b, feeds, x, y, RAIL_TOL, Rule::Number, soft, later.is_none(), &mut st));
            }
        }
        (pairs, st)
    }).collect();
    for (pairs, st) in found { out.extend(pairs); stats.add(&st); }

    // 2. Intra-feed duplicate trains (e.g. DELFI two-operator duplicates): keep the one with more platforms.
    if later.is_none() {
        for g in numbered.chunk_by(|a, b| a.0 == b.0 && a.1.feed == b.1.feed) {
            let f = &feeds[g[0].1.feed as usize];
            if g.len() <= 1 || f.kind == crate::FeedKind::Swiss { continue; }
            let mut same: FxHashMap<(i32, usize, u32), Vec<Tk>> = FxHashMap::default();
            for &(_, t) in g { let s = f.stations(t.row); same.entry((f.times(t.row).1, s.len(), s[0])).or_default().push(t); }
            let mut twins: Vec<Vec<Tk>> = same.into_values().filter(|v| v.len() > 1).collect();
            twins.sort_unstable();
            for mut v in twins {
                v.sort_by_key(|t| (std::cmp::Reverse(f.platforms(t.row)), *t));
                for (xi, &x) in v.iter().enumerate() {
                    let n = f.stations(x.row).len();
                    for &y in v[xi + 1..].iter().filter(|&&y| f.stations(x.row) == f.stations(y.row)) {
                        out.extend(check(b, feeds, x, y, TWIN_TOL, Rule::Number, None, false, &mut PairStats::default()).filter(|p| p.m.len() == n));
                    }
                }
            }
        }
    }
    let by_number: FxHashSet<(Tk, Tk)> = out.iter().map(|p| (p.a, p.b)).collect();

    // 3. Everything else by time at stations visited by >=2 feeds.
    let n_st = feeds.iter().flat_map(|f| f.station_of_row.iter().copied().filter(|&s| s != kante_core::NONE)).max().map_or(0, |m| m as usize + 1);
    let mut mask = vec![0u32; n_st];
    for f in feeds {
        let bit = 1u32 << (f.idx as u32).min(31);
        for (row, _) in f.trips.mode.iter().enumerate().filter(|(_, &m)| m != UNUSABLE) {
            for &s in f.stations(row as u32) { mask[s as usize] |= bit; }
        }
    }
    let shared = |s: u32| mask[s as usize].count_ones() >= 2 && later.is_none_or(|l| mask[s as usize] & (1 << (l as u32).min(31)) != 0);
    let mut calls: Vec<(u32, FeedIdx, i32, u32)> = Vec::new();
    for f in feeds {
        for (row, _) in f.trips.mode.iter().enumerate().filter(|(_, &m)| m != UNUSABLE) {
            let (rel, start) = f.times(row as u32);
            for (pos, &s) in f.stations(row as u32).iter().enumerate().filter(|&(_, &s)| shared(s)) {
                calls.push((s, f.idx, (start + rel[2 * pos + 1]).rem_euclid(DAY), row as u32));
            }
        }
    }
    calls.par_sort_unstable();
    let blocks: Vec<&[(u32, FeedIdx, i32, u32)]> = calls.chunk_by(|a, b| a.0 == b.0).collect();
    let meets: Vec<Vec<(Tk, Tk)>> = blocks.par_iter().map(|blk| {
        let (mut out, parts) = (Vec::new(), blk.chunk_by(|a, b| a.1 == b.1).collect::<Vec<_>>());
        for (pi, pa) in parts.iter().enumerate() {
            for pb in &parts[pi + 1..] {
                let (fa, fb) = (pa[0].1, pb[0].1);
                if !wanted(fa, fb) { continue; }
                let (ia, ib) = (&feeds[fa as usize].trips, &feeds[fb as usize].trips);
                for &(_, _, t, ra) in pa.iter() {
                    let ma = ia.mode[ra as usize];
                    for shift in [-DAY, 0, DAY] {
                        let (lo, hi) = (t + shift - TIME_TOL, t + shift + TIME_TOL);
                        if hi < 0 || lo >= DAY { continue; }
                        for &(_, _, _, rb) in pb[pb.partition_point(|c| c.2 < lo)..].iter().take_while(|c| c.2 <= hi) {
                            if ib.mode[rb as usize] == ma && !(ma == RAIL && ia.num[ra as usize] != 0 && ib.num[rb as usize] != 0) {
                                out.push((Tk { feed: fa, row: ra }, Tk { feed: fb, row: rb }));
                            }
                        }
                    }
                }
            }
        }
        out
    }).collect();
    let mut count: FxHashMap<(Tk, Tk), u8> = FxHashMap::default();
    for key in meets.into_iter().flatten() { let c = count.entry(key).or_insert(0); *c = c.saturating_add(1); }
    let mut twice: Vec<(Tk, Tk)> = count.into_iter().filter(|&(key, n)| n >= 2 && !by_number.contains(&key)).map(|(k, _)| k).collect();
    twice.par_sort_unstable();
    let found: Vec<(Option<Pair>, PairStats)> = twice.par_iter().map(|&(x, y)| {
        let mut st = PairStats { time_candidates: 1, ..Default::default() };
        (check(b, feeds, x, y, TIME_TOL, Rule::Time, if later.is_none() { soft } else { None }, false, &mut st), st)
    }).collect();
    for (pair, st) in found { out.extend(pair); stats.add(&st); }
    out.par_sort_unstable_by_key(|p| (p.a, p.b));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn alignment_and_soft_stations() {
        let align = |sa, ta, sb, tb, tol| align_by(sa, ta, sb, tb, tol, None, 2);
        let (ra, rb) = ([0, 0, 600, 660, 1200, 1260, 1800, 1800], [0, 0, 540, 600, 1200, 1200]);
        assert_eq!(align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_260), 120), Some((0, vec![(2, 0), (3, 1)], 0)));
        assert_eq!(align(&[1, 2, 3, 4], (&ra, 600), &[3, 4, 5], (&rb, 1860 + DAY), 120).map(|(k, m, _)| (k, m.len())), Some((1, 2)));
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_560), TIME_TOL).is_none());
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_560), RAIL_TOL).is_some());
        assert!(align(&[1, 2, 3], (&ra[..6], 0), &[3, 5, 6], (&rb, 1200), 120).is_none());
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[4, 3], (&rb[..4], 37_260), 3600).is_none());
        // Soft station match (within SOFT_TOL only; exact station beats soft).
        let (r, near): (_, Soft) = ([0, 0, 600, 660, 1200, 1200], [(1, 9), (9, 1)].into_iter().collect());
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&r, 0), 120, None, 2).unwrap().1, [(1, 1), (2, 2)]);
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&r, 0), 120, Some(&near), 2).unwrap().1, [(0, 0), (1, 1), (2, 2)]);
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&[0, 0, 660, 720, 1260, 1260], -60), 120, Some(&near), 2).unwrap().1, [(1, 1), (2, 2)]);
        let near: Soft = [(1, 2), (2, 1)].into_iter().collect();
        assert_eq!(align_by(&[1, 2, 3], (&[0, 0, 0, 0, 600, 600], 0), &[2, 3], (&[0, 0, 600, 600], 0), 120, Some(&near), 2).unwrap().1, [(1, 0), (2, 1)]);
    }
}
