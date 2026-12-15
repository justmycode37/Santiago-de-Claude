//! Trips of two feeds that are the same journey.
//!
//! **Trains by number.** Two rail trips with the same train number (digits only, zeros in front dropped) that call
//! at two or more of the same stations at the same times, give or take [`RAIL_TOL`], on a common day. Feeds cut a
//! train where they like (the Swiss feed at the border, DELFI where the operator changes): the two need not begin
//! or end together, only overlap.
//!
//! **Everything else by time.** Two trips of the same mode that call at two or more of the same stations within
//! [`TIME_TOL`], in the same order, on a common day. Lines that run side by side do that too, so the two must also
//! be the same line by name, or share most of their way ([`time_guard`]). Trains come here only when one of the
//! two has no number.
//!
//! **One shared call.** A train one feed cuts where the other does not call (the Swiss feed's EC ends at Bregenz;
//! DELFI gives it as Zürich to St. Margrethen and St. Margrethen to Lindau, and the second shares Bregenz alone with
//! the Swiss trip) is a pair on one call when one of the two ends or begins there ([`ONE_TOL`]). Such a pair only
//! ever gives the end of one to the other ([`super::cut`]: an end within the other's run).
//!
//! **Twice in one feed.** DELFI has some trains from two operators: the same number, calls and times. The later
//! one loses the days both run (the one that names more platforms is kept).
//!
//! A feed may count a run past midnight to the day before (25:10) where the other counts it to the day itself
//! (01:10): times are compared a day apart as well, and the pair remembers by how much.

use super::{any_day, days_of, shift_days, FeedCtx, Tk, RAIL, UNUSABLE};
use crate::assemble::Builder;
use kante_core::FeedIdx;
use rayon::prelude::*;
use rustc_hash::FxHashMap;

/// How far the times of the same train may be apart in two feeds (they are not always of the same day's planning).
pub(crate) const RAIL_TOL: i32 = 600;
/// … at a single shared call (see [`check`]).
pub(crate) const ONE_TOL: i32 = 120;
/// … of a train a feed has twice.
const TWIN_TOL: i32 = 60;
/// The time rule's tolerance (kante/docs/JOIN.md, "Which trips are the same journey": two minutes).
pub(crate) const TIME_TOL: i32 = 120;
const DAY: i32 = 86_400;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Rule {
    Number,
    Time,
}

/// Two trips that are the same journey where they overlap.
#[derive(Clone, Debug)]
pub(crate) struct Pair {
    /// Of the earlier feed (of the same feed: the one that is kept).
    pub a: Tk,
    pub b: Tk,
    /// `b`'s times are `a`'s plus `k` days: the run `a` counts to day `d`, `b` counts to day `d - k`.
    pub k: i8,
    /// The calls they share: positions in `a` and in `b`, rising in both.
    pub m: Vec<(u16, u16)>,
    /// How far apart their times are at those calls, summed (seconds).
    pub dev: u32,
    pub rule: Rule,
}

/// What looking for the same journeys in two feeds counted.
#[derive(Clone, Debug, Default)]
pub struct PairStats {
    /// Pairs of rail trips with the same number in two feeds.
    pub number_candidates: u64,
    /// … that share fewer than two calls at the same time.
    pub number_not_aligned: u64,
    /// … that never run on the same day.
    pub number_no_common_day: u64,
    /// Pairs of trips at the same station at the same time, twice.
    pub time_candidates: u64,
    pub time_not_aligned: u64,
    pub time_no_common_day: u64,
    /// … accepted: the same line by name.
    pub time_same_line: u64,
    /// … accepted: other names, but most of the way together.
    pub time_by_stretch: u64,
    /// … turned down: other names and too little in common (lines side by side).
    pub time_other_line: u64,
}

impl PairStats {
    fn add(&mut self, o: &PairStats) {
        self.number_candidates += o.number_candidates;
        self.number_not_aligned += o.number_not_aligned;
        self.number_no_common_day += o.number_no_common_day;
        self.time_candidates += o.time_candidates;
        self.time_not_aligned += o.time_not_aligned;
        self.time_no_common_day += o.time_no_common_day;
        self.time_same_line += o.time_same_line;
        self.time_by_stretch += o.time_by_stretch;
        self.time_other_line += o.time_other_line;
    }
}

/// While a feed's stations are being joined: stations of it that may be a station that is there (a train station
/// close by), as (the station there, the feed's). Two trains with the same number that call at such two at the
/// same time ([`SOFT_TOL`]) count as calling at the same station, which is how the two stations are found to be
/// one ([`super::stations::by_calls`]).
///
/// Once all stations are joined: stations of different feeds that lie on each other without being one (the bus
/// stop in front of a station in one feed, a bay of the station in the other; a bus station one feed has as two):
/// [`super::stations::near_other_feed`], both ways round. A call at one is then a call at the other for telling
/// where two journeys begin and end together.
pub(crate) type Soft = rustc_hash::FxHashSet<(u32, u32)>;

/// "The same time" at two stations that are only close to each other: the next station down the line is two
/// minutes away.
pub(crate) const SOFT_TOL: i32 = 45;

/// The calls two trips share at the same times: `sa`, `sb` their stations, `ta`, `tb` their running times and
/// starts. `None` when fewer than two.
#[cfg(test)]
pub(crate) fn align(sa: &[u32], ta: (&[i32], i32), sb: &[u32], tb: (&[i32], i32), tol: i32) -> Option<(i8, Vec<(u16, u16)>, u32)> {
    align_by(sa, ta, sb, tb, tol, None, 2)
}

/// [`align`], with stations that may be the same one (`soft`), and `None` when fewer than `min` are shared.
pub(crate) fn align_by(sa: &[u32], ta: (&[i32], i32), sb: &[u32], tb: (&[i32], i32), tol: i32, soft: Option<&Soft>, min: usize) -> Option<(i8, Vec<(u16, u16)>, u32)> {
    let ((ra, a0), (rb, b0)) = (ta, tb);
    let mut m: Vec<(u16, u16)> = Vec::new();
    let mut k: Option<i32> = None;
    let mut dev = 0u32;
    let mut next = 0usize;
    for (j, &s) in sb.iter().enumerate() {
        // the station itself first, then one that may be it
        'call: for exact in [true, false] {
            if !exact && soft.is_none() {
                break;
            }
            for i in next..sa.len() {
                let tol = if exact {
                    if sa[i] != s {
                        continue;
                    }
                    tol
                } else if sa[i] != s && soft.is_some_and(|near| near.contains(&(sa[i], s))) {
                    SOFT_TOL.min(tol)
                } else {
                    continue;
                };
                // arrival against arrival, departure against departure: the closer of the two (a feed may give a
                // stop one time where the other gives the wait)
                let d_arr = (b0 + rb[2 * j]) - (a0 + ra[2 * i]);
                let d_dep = (b0 + rb[2 * j + 1]) - (a0 + ra[2 * i + 1]);
                let kk = k.unwrap_or_else(|| (d_dep as f64 / DAY as f64).round() as i32);
                let off = (d_arr - kk * DAY).abs().min((d_dep - kk * DAY).abs());
                if (-1..=1).contains(&kk) && off <= tol {
                    k = Some(kk);
                    m.push((i as u16, j as u16));
                    dev += off as u32;
                    next = i + 1;
                    break 'call;
                }
            }
        }
    }
    if m.len() < min.max(1) {
        return None;
    }
    Some((k.unwrap_or(0) as i8, m, dev))
}

/// The days both run the journey, as `a` counts them.
pub(crate) fn common_days(b: &Builder, feeds: &[FeedCtx], p: &Pair) -> Vec<u64> {
    let other = shift_days(days_of(b, feeds, p.b), p.k as i32, b.n_days);
    days_of(b, feeds, p.a).iter().zip(&other).map(|(x, y)| x & y).collect()
}

fn line_key(name: &str) -> String {
    name.chars().filter(|c| c.is_alphanumeric()).flat_map(|c| c.to_lowercase()).collect()
}

/// Whether two trips the time rule found are one journey and not two lines side by side: the same line by name,
/// or at least four calls together that are most of the shorter one's.
fn time_guard(feeds: &[FeedCtx], p: &Pair, st: &mut PairStats) -> bool {
    let (na, nb) = (line_key(feeds[p.a.feed as usize].line_name(p.a.row)), line_key(feeds[p.b.feed as usize].line_name(p.b.row)));
    if !na.is_empty() && na == nb {
        st.time_same_line += 1;
        return true;
    }
    let shorter = feeds[p.a.feed as usize].stations(p.a.row).len().min(feeds[p.b.feed as usize].stations(p.b.row).len());
    if p.m.len() >= 4 && p.m.len() * 10 >= shorter * 6 {
        st.time_by_stretch += 1;
        return true;
    }
    st.time_other_line += 1;
    false
}

fn bloom(stations: &[u32]) -> u64 {
    stations.iter().fold(0u64, |b, &s| b | 1 << ((s as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) >> 58))
}

/// `one`: a single shared call will do when one of the two ends (or begins) there and the other does not begin
/// (end) there, within [`ONE_TOL`]: the train one feed cuts where the other does not call.
#[allow(clippy::too_many_arguments)]
fn check(b: &Builder, feeds: &[FeedCtx], x: Tk, y: Tk, tol: i32, rule: Rule, soft: Option<&Soft>, one: bool, st: &mut PairStats) -> Option<Pair> {
    let (fa, fb) = (&feeds[x.feed as usize], &feeds[y.feed as usize]);
    let (sa, sb) = (fa.stations(x.row), fb.stations(y.row));
    let found = align_by(sa, fa.times(x.row), sb, fb.times(y.row), tol, soft, if one { 1 } else { 2 }).filter(|(_, m, dev)| {
        if m.len() > 1 {
            return true;
        }
        let ((i, j), (la, lb)) = ((m[0].0 as usize, m[0].1 as usize), (sa.len() - 1, sb.len() - 1));
        *dev <= ONE_TOL as u32 && ((i == la && j != 0) || (i == 0 && j != lb) || (j == lb && i != 0) || (j == 0 && i != la))
    });
    let Some((k, m, dev)) = found else {
        match rule {
            Rule::Number => st.number_not_aligned += 1,
            Rule::Time => st.time_not_aligned += 1,
        }
        return None;
    };
    let p = Pair { a: x, b: y, k, m, dev, rule };
    if !any_day(&common_days(b, feeds, &p)) {
        match rule {
            Rule::Number => st.number_no_common_day += 1,
            Rule::Time => st.time_no_common_day += 1,
        }
        return None;
    }
    if rule == Rule::Time && !time_guard(feeds, &p, st) {
        return None;
    }
    Some(p)
}

/// Every pair of trips of two feeds that are the same journey. `later`: only pairs whose later feed is this one
/// (while that feed's stations are being joined to those of the feeds before it), and then `soft`: which of its
/// stations may be which station there, for trains by number. Without `later`, `soft` is for both rules.
pub(crate) fn find(b: &Builder, feeds: &[FeedCtx], later: Option<FeedIdx>, soft: Option<&Soft>, stats: &mut PairStats) -> Vec<Pair> {
    let wanted = |fa: FeedIdx, fb: FeedIdx| fa < fb && later.is_none_or(|l| fb == l);
    let mut out: Vec<Pair> = Vec::new();

    // ---- trains by number
    let mut numbered: Vec<(u64, Tk)> = Vec::new();
    for f in feeds {
        numbered.extend(f.trips.num.iter().enumerate().filter(|(_, &n)| n != 0).map(|(row, &n)| (n, Tk { feed: f.idx, row: row as u32 })));
    }
    numbered.par_sort_unstable();
    let mut groups: Vec<&[(u64, Tk)]> = Vec::new();
    let mut i = 0;
    while i < numbered.len() {
        let mut j = i + 1;
        while j < numbered.len() && numbered[j].0 == numbered[i].0 {
            j += 1;
        }
        // (sorted by feed within a number: more than one feed when the first and the last differ)
        if numbered[i].1.feed != numbered[j - 1].1.feed {
            groups.push(&numbered[i..j]);
        }
        i = j;
    }
    let found: Vec<(Vec<Pair>, PairStats)> = groups
        .par_iter()
        .map(|g| {
            let mut st = PairStats::default();
            let mut pairs = Vec::new();
            let blooms: Vec<u64> = g.iter().map(|&(_, t)| bloom(feeds[t.feed as usize].stations(t.row))).collect();
            for (xi, &(_, x)) in g.iter().enumerate() {
                for (yi, &(_, y)) in g.iter().enumerate().skip(xi + 1) {
                    if !wanted(x.feed, y.feed) || (soft.is_none() && blooms[xi] & blooms[yi] == 0) {
                        continue;
                    }
                    st.number_candidates += 1;
                    pairs.extend(check(b, feeds, x, y, RAIL_TOL, Rule::Number, soft, later.is_none(), &mut st));
                }
            }
            (pairs, st)
        })
        .collect();
    for (pairs, st) in found {
        out.extend(pairs);
        stats.add(&st);
    }
    // ---- a train one feed has twice (DELFI takes it from two operators): the same number, calls and times
    if later.is_none() {
        let mut i = 0;
        while i < numbered.len() {
            let mut j = i + 1;
            while j < numbered.len() && numbered[j].0 == numbered[i].0 && numbered[j].1.feed == numbered[i].1.feed {
                j += 1;
            }
            let f = &feeds[numbered[i].1.feed as usize];
            if j - i > 1 && f.kind != crate::FeedKind::Swiss {
                let mut same: FxHashMap<(i32, usize, u32), Vec<Tk>> = FxHashMap::default();
                for &(_, t) in &numbered[i..j] {
                    let s = f.stations(t.row);
                    same.entry((f.times(t.row).1, s.len(), s[0])).or_default().push(t);
                }
                let mut twins: Vec<Vec<Tk>> = same.into_values().filter(|v| v.len() > 1).collect();
                twins.sort_unstable();
                for mut v in twins {
                    // the one that names more platforms is the one kept
                    v.sort_by_key(|t| (std::cmp::Reverse(f.platforms(t.row)), *t));
                    for (xi, &x) in v.iter().enumerate() {
                        for &y in &v[xi + 1..] {
                            let n = f.stations(x.row).len();
                            if f.stations(x.row) == f.stations(y.row) {
                                out.extend(check(b, feeds, x, y, TWIN_TOL, Rule::Number, None, false, &mut PairStats::default()).filter(|p| p.m.len() == n));
                            }
                        }
                    }
                }
            }
            i = j;
        }
    }
    let by_number: rustc_hash::FxHashSet<(Tk, Tk)> = out.iter().map(|p| (p.a, p.b)).collect();

    // ---- everything else by time: only at stations two feeds call at
    let n_st = feeds.iter().flat_map(|f| f.station_of_row.iter().copied().filter(|&s| s != kante_core::NONE)).max().map_or(0, |m| m as usize + 1);
    let mut mask = vec![0u32; n_st];
    for f in feeds {
        let bit = 1u32 << (f.idx as u32).min(31);
        for (row, &m) in f.trips.mode.iter().enumerate() {
            if m != UNUSABLE {
                for &s in f.stations(row as u32) {
                    mask[s as usize] |= bit;
                }
            }
        }
    }
    let shared = |s: u32| {
        let m = mask[s as usize];
        m.count_ones() >= 2 && later.is_none_or(|l| m & (1 << (l as u32).min(31)) != 0)
    };
    // (station, feed, time of day, row, position)
    let mut calls: Vec<(u32, FeedIdx, i32, u32)> = Vec::new();
    for f in feeds {
        for (row, &m) in f.trips.mode.iter().enumerate() {
            if m == UNUSABLE {
                continue;
            }
            let (rel, start) = f.times(row as u32);
            for (pos, &s) in f.stations(row as u32).iter().enumerate() {
                if shared(s) {
                    calls.push((s, f.idx, (start + rel[2 * pos + 1]).rem_euclid(DAY), row as u32));
                }
            }
        }
    }
    calls.par_sort_unstable();
    let mut blocks: Vec<&[(u32, FeedIdx, i32, u32)]> = Vec::new();
    let mut i = 0;
    while i < calls.len() {
        let mut j = i + 1;
        while j < calls.len() && calls[j].0 == calls[i].0 {
            j += 1;
        }
        blocks.push(&calls[i..j]);
        i = j;
    }
    let meets: Vec<Vec<(Tk, Tk)>> = blocks
        .par_iter()
        .map(|blk| {
            let mut out: Vec<(Tk, Tk)> = Vec::new();
            // the block's calls feed by feed, each sorted by time
            let mut parts: Vec<&[(u32, FeedIdx, i32, u32)]> = Vec::new();
            let mut i = 0;
            while i < blk.len() {
                let mut j = i + 1;
                while j < blk.len() && blk[j].1 == blk[i].1 {
                    j += 1;
                }
                parts.push(&blk[i..j]);
                i = j;
            }
            for (pi, pa) in parts.iter().enumerate() {
                for pb in &parts[pi + 1..] {
                    let (fa, fb) = (pa[0].1, pb[0].1);
                    if !wanted(fa, fb) {
                        continue;
                    }
                    let (ia, ib) = (&feeds[fa as usize].trips, &feeds[fb as usize].trips);
                    for &(_, _, t, ra) in pa.iter() {
                        let ma = ia.mode[ra as usize];
                        for shift in [-DAY, 0, DAY] {
                            let (lo, hi) = (t + shift - TIME_TOL, t + shift + TIME_TOL);
                            if hi < 0 || lo >= DAY {
                                continue;
                            }
                            let from = pb.partition_point(|c| c.2 < lo);
                            for &(_, _, _, rb) in pb[from..].iter().take_while(|c| c.2 <= hi) {
                                if ib.mode[rb as usize] != ma {
                                    continue;
                                }
                                // trains with numbers are the number rule's
                                if ma == RAIL && ia.num[ra as usize] != 0 && ib.num[rb as usize] != 0 {
                                    continue;
                                }
                                out.push((Tk { feed: fa, row: ra }, Tk { feed: fb, row: rb }));
                            }
                        }
                    }
                }
            }
            out
        })
        .collect();
    let mut count: FxHashMap<(Tk, Tk), u8> = FxHashMap::default();
    for v in meets {
        for key in v {
            let c = count.entry(key).or_insert(0);
            *c = c.saturating_add(1);
        }
    }
    let mut twice: Vec<(Tk, Tk)> = count.into_iter().filter(|&(key, n)| n >= 2 && !by_number.contains(&key)).map(|(key, _)| key).collect();
    twice.par_sort_unstable();
    let found: Vec<(Option<Pair>, PairStats)> = twice
        .par_iter()
        .map(|&(x, y)| {
            let mut st = PairStats { time_candidates: 1, ..Default::default() };
            (check(b, feeds, x, y, TIME_TOL, Rule::Time, if later.is_none() { soft } else { None }, false, &mut st), st)
        })
        .collect();
    for (pair, st) in found {
        out.extend(pair);
        stats.add(&st);
    }
    out.par_sort_unstable_by_key(|p| (p.a, p.b));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn alignment() {
        // a: stations 1 2 3 4, b: 3 4 5 (same times at 3 and 4)
        let ra = [0, 0, 600, 660, 1200, 1260, 1800, 1800];
        let rb = [0, 0, 540, 600, 1200, 1200];
        let (k, m, dev) = align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_260), 120).unwrap();
        assert_eq!((k, m, dev), (0, vec![(2, 0), (3, 1)], 0));
        // the same run counted to the day before by b
        let (k, m, _) = align(&[1, 2, 3, 4], (&ra, 600), &[3, 4, 5], (&rb, 1860 + DAY), 120).unwrap();
        assert_eq!((k, m.len()), (1, 2));
        // five minutes apart: not for the time rule, fine for trains by number
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_560), TIME_TOL).is_none());
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[3, 4, 5], (&rb, 37_560), RAIL_TOL).is_some());
        // one shared call is a connection, not a duplicate
        assert!(align(&[1, 2, 3], (&ra[..6], 0), &[3, 5, 6], (&rb, 1200), 120).is_none());
        // the other way round is not the same journey
        assert!(align(&[1, 2, 3, 4], (&ra, 36_000), &[4, 3], (&rb[..4], 37_260), 3600).is_none());
    }

    #[test]
    fn one_place_two_stations() {
        // a: 1 2 3; b: 9 2 3, where 9 is the bay in front of station 1
        let r = [0, 0, 600, 660, 1200, 1200];
        let near: Soft = [(1, 9), (9, 1)].into_iter().collect();
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&r, 0), 120, None, 2).unwrap().1, vec![(1, 1), (2, 2)]);
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&r, 0), 120, Some(&near), 2).unwrap().1, vec![(0, 0), (1, 1), (2, 2)]);
        // … only at the same time: a minute apart it is the stop before
        assert_eq!(align_by(&[1, 2, 3], (&r, 0), &[9, 2, 3], (&[0, 0, 660, 720, 1260, 1260], -60), 120, Some(&near), 2).unwrap().1, vec![(1, 1), (2, 2)]);
        // the station itself comes before one that is only near: b calls at 2 where a calls at 1 and 2 in the same minute
        let near: Soft = [(1, 2), (2, 1)].into_iter().collect();
        let ra = [0, 0, 0, 0, 600, 600];
        assert_eq!(align_by(&[1, 2, 3], (&ra, 0), &[2, 3], (&[0, 0, 600, 600], 0), 120, Some(&near), 2).unwrap().1, vec![(1, 0), (2, 1)]);
    }
}
