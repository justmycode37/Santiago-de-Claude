//! Lower bounds on the time still needed to reach the destination, for
//! target pruning in the journey search (`plan.rs`): a label at stop `s` at
//! time `t` is dropped when `t + lb(s) ≥ best`, `best` being the best
//! arrival found so far with that many rides. Without them the search only
//! knows `min_egress` and explores everything it reaches before `best`.
//!
//! # The bound
//!
//! `lb(s)` is the distance from the station of `s` to the destination in a
//! *minimum travel time* graph over stations, with the egress times as
//! sources. Its edges, each a lower bound on what the search can spend
//! between stops of the two stations:
//!
//! - **hops**: for every consecutive pair of a pattern, the minimum over its
//!   trips of `arr[i+1] − max(arr[i], dep[i])`. Riding from `i` to `j`
//!   telescopes to at most `arr[j] − dep[i]` (boarded at `i`) and at most
//!   `arr[j] − arr[i]` (seated through `i`), so a path of hops never costs
//!   more than the ride. Built once in [`Graph::new`].
//! - **in-seat continuations**: last stop of a trip → first stop of the trip
//!   it continues as, weight 0 (the search follows a continuation only when
//!   its scheduled departure is not before the scheduled arrival).
//! - **guaranteed connections between two named trips** (`Timetable::guarantees`):
//!   A's stop → B's stop, weight 0 (no walk; B leaves at or after A arrives).
//!   The other rows walk the footpath between their stops, which the footpath
//!   edges cover.
//! - **footpaths** between stations: `ceil(walk_secs(min var_m, min fix_s))`
//!   over the footpaths between their stops at the query's speed, left out
//!   above `max_walk` as the search does. Cached per footpath set.
//! - **live hops**: per snapshot, every live trip's hop with its live times
//!   where that is shorter than the scheduled minimum ([`LiveFold`]): a trip
//!   that left late and makes up time is covered.
//!
//! Moving between stops of one station costs 0. Transfer margins, waiting,
//! mode filters and the walk profile only add time. Being *at* a stop covers
//! both label kinds: a `ride` label leaves it by egress, a change or a
//! footpath, a `ready` label by boarding; either way the rest of the journey
//! is a path of the graph, so `t + lb(s)` never exceeds its arrival.
//!
//! **Times that run backwards.** With live data the search can step back in
//! time: it stays seated into a continuation whose live departure is before
//! the live arrival of the trip feeding it (the feeder is late and the feed
//! has no delay, or a smaller one, for the continuation; or the continuation
//! runs early), because `follow` compares scheduled times only; or a trip's
//! live times decrease from one served stop to the next. Such a step has
//! negative length, so no bound of this kind covers a journey that takes
//! one: those count as 0 here, and a journey that relies on one may be
//! pruned. Every other journey is unaffected.
//!
//! # Cost
//!
//! The distance search is a backward Dijkstra over incoming edges (radix
//! heap) and runs lazily: a check settles nodes only until it is decided,
//! the frontier of the unfinished search being itself a valid bound. Nothing
//! is done before the first journey is found, and the search may settle only
//! `BUDGET_BASE + BUDGET_PER_CALL` × (checks so far) nodes, so a query
//! whose labels cannot be pruned does not pay for a search of the whole
//! network.

use crate::{Query, Router};
use kante_core::flat::Arr;
use kante_core::time::Secs;
use kante_core::timetable::GuaranteeScope;
use kante_core::{walk_secs, Footpaths, LiveView, StopIdx, Timetable, TripIdx};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::borrow::Cow;
use std::sync::atomic::{AtomicU64, Ordering};

const INF: Secs = Secs::MAX;
/// Graph nodes are stations.
type Node = u32;

/// Number of ALT landmarks stored per station in `RaptorIndex::lm`.
pub const LM_K: usize = 8;

/// Quantization step (seconds) for [`LmRow`] `u16` distances (`floor(d / 4)`,
/// covering up to `65,534 * 4 = 262,136 s` ≈ 72.8 h before saturation).
const LM_UNIT: Secs = 4;

/// Reference walking speed (m/s) used to include prebuilt footpath sets in the
/// ALT landmark base graph so all normal query speeds (`<= 3.0 m/s`) keep every
/// landmark admissible.
const ALT_WALK_SPEED_MPS: f32 = 3.0;

/// The distance search may settle `BUDGET_BASE` nodes, and `BUDGET_PER_CALL`
/// more per bound check (a proxy for the work of the journey search).
const BUDGET_BASE: f64 = 200.0;
const BUDGET_PER_CALL: f64 = 1.0;

/// Distinguishes routers, so data derived from a snapshot or a footpath set
/// is only used with the graph it was computed against.
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

pub(crate) fn next_graph_id() -> u64 {
    NEXT_ID.fetch_add(1, Ordering::Relaxed)
}

/// One station's 4-second-resolution (`floor(d / 4)`) distances to and from the
/// [`LM_K`] ALT landmarks (`u16::MAX` = unreachable or `>= 262,140 s`, ~72.8 h).
/// Interleaved in 32 bytes so `alt_lb(v)` touches a single cache line.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct LmRow {
    /// Shortest time `v -> L_i` in the base graph.
    pub to: [u16; LM_K],
    /// Shortest time `L_i -> v` in the base graph.
    pub from: [u16; LM_K],
}
kante_core::flat_struct!(LmRow: [u16; LM_K], [u16; LM_K]);

impl Default for LmRow {
    fn default() -> Self {
        LmRow { to: [u16::MAX; LM_K], from: [u16::MAX; LM_K] }
    }
}

/// Precomputed station-level footpath graph stored in `raptorindex.bin` and
/// read in place (0 MB heap), together with exact per-landmark speed ceilings
/// proving ALT admissibility.
#[derive(Clone, Serialize, Deserialize)]
pub struct MappedWalks {
    pub fp_off_len: u64,
    pub fp_to_len: u64,
    pub fp_hash: u64,
    pub off: Arr<u32>,
    pub from: Arr<u32>,
    pub w: Arr<[u16; 2]>,
    pub max_speed_to: [f32; LM_K],
    pub max_speed_from: [f32; LM_K],
}

impl MappedWalks {
    pub fn array_bytes(&self) -> usize {
        self.off.len() * 4 + self.from.len() * 4 + self.w.len() * 4
    }

    pub fn heap_bytes(&self) -> usize {
        self.off.heap_bytes() + self.from.heap_bytes() + self.w.heap_bytes()
    }
}

/// Fast full-content fingerprint of a [`Footpaths`] set so runtime queries can
/// bind to a prebuilt [`MappedWalks`] entry without copying it to the heap.
pub(crate) fn fp_fingerprint(fp: &Footpaths) -> u64 {
    const K: u64 = 0x517cc1b727220a95;
    let mut h: u64 = 0xcbf29ce484222325;
    let mix = |h: &mut u64, v: u64| {
        *h = (*h ^ v).wrapping_mul(K);
        *h ^= *h >> 32;
    };
    mix(&mut h, fp.off.len() as u64);
    mix(&mut h, fp.to.len() as u64);
    for &x in fp.off.as_slice() {
        mix(&mut h, x as u64);
    }
    for i in 0..fp.to.len() {
        let packed = ((fp.to[i] as u64) << 32) | ((fp.var_m[i] as u64) << 16) | (fp.fix_s[i] as u64);
        mix(&mut h, packed);
    }
    h
}

/// CSR of incoming edges `(from, weight)` per node, from sorted `(to, from, weight)`.
fn csr<W: Copy>(n: usize, edges: &[(Node, Node, W)]) -> (Vec<u32>, Vec<Node>, Vec<W>) {
    let mut off = vec![0u32; n + 1];
    for &(v, _, _) in edges {
        off[v as usize + 1] += 1;
    }
    for i in 0..n {
        off[i + 1] += off[i];
    }
    (off, edges.iter().map(|e| e.1).collect(), edges.iter().map(|e| e.2).collect())
}

type WalkCsr = (Vec<u32>, Vec<Node>, Vec<[u16; 2]>);

/// Build the station-level incoming footpath CSR `(off, from, w)` for `fp`.
fn build_walk_csr(st: &[Node], n_stations: usize, fp: &Footpaths) -> WalkCsr {
    let n_stops = st.len();
    let mut edges: Vec<(Node, Node, [u16; 2])> = Vec::new();
    for s in 0..fp.off.len().saturating_sub(1).min(n_stops) {
        for e in fp.off[s] as usize..fp.off[s + 1] as usize {
            let t = fp.to[e] as usize;
            if t < n_stops && st[s] != st[t] {
                edges.push((st[t], st[s], [fp.var_m[e], fp.fix_s[e]]));
            }
        }
    }
    // Sequential sort: at runtime this may run inside `fp.derived`'s `OnceLock`
    // initialiser, where a rayon worker waiting for parallel sort tasks could
    // steal another query that blocks on this very lock.
    edges.sort_unstable();
    edges.dedup_by(|b, a| {
        let same = a.0 == b.0 && a.1 == b.1;
        if same {
            a.2 = [a.2[0].min(b.2[0]), a.2[1].min(b.2[1])];
        }
        same
    });
    csr(n_stations, &edges)
}

#[inline]
fn tighten_speed(lim: &mut f32, d_a: u16, d_b: u16, var_m: u16, fix_s: u16) {
    if *lim <= 0.0 || d_b == u16::MAX {
        return;
    }
    if d_a == u16::MAX {
        *lim = 0.0;
        return;
    }
    let need = (d_a as i32 - d_b as i32) * LM_UNIT + (LM_UNIT - 1);
    if need > fix_s as i32 {
        if var_m == 0 {
            *lim = 0.0;
        } else {
            let cap = (var_m as f32 / (need - fix_s as i32) as f32) * 0.9999;
            if cap < *lim {
                *lim = cap;
            }
        }
    }
}

/// Verify every footpath edge `(a -> b, var_m, fix_s)` against `lm` and compute
/// the maximum walking speed at which each landmark remains strictly admissible.
/// When `in_base` is true, this footpath set was included in the ALT base graph
/// at [`ALT_WALK_SPEED_MPS`], guaranteeing admissibility at least up to that speed.
fn walk_alt_max_speeds(lm: &[LmRow], off: &[u32], from: &[Node], w: &[[u16; 2]], in_base: bool) -> ([f32; LM_K], [f32; LM_K]) {
    if lm.is_empty() {
        return ([0.0; LM_K], [0.0; LM_K]);
    }
    let mut mt = [f32::INFINITY; LM_K];
    let mut mf = [f32::INFINITY; LM_K];
    for b in 0..off.len().saturating_sub(1).min(lm.len()) {
        let lb = &lm[b];
        for e in off[b] as usize..off[b + 1] as usize {
            let Some(la) = lm.get(from[e] as usize) else { continue };
            let [var_m, fix_s] = w[e];
            for i in 0..LM_K {
                // lm_to: d(a, L_i) - d(b, L_i) <= ceil(var_m / speed + fix_s)
                tighten_speed(&mut mt[i], la.to[i], lb.to[i], var_m, fix_s);
                // lm_from: d(L_i, b) - d(L_i, a) <= ceil(var_m / speed + fix_s)
                tighten_speed(&mut mf[i], lb.from[i], la.from[i], var_m, fix_s);
            }
        }
    }
    if in_base {
        for i in 0..LM_K {
            mt[i] = mt[i].max(ALT_WALK_SPEED_MPS);
            mf[i] = mf[i].max(ALT_WALK_SPEED_MPS);
        }
    }
    (mt, mf)
}

/// Full single-source Dijkstra over a station CSR (`off[u]..off[u+1]` -> `(nbr[e], wt[e])`).
fn dijkstra_full(off: &[u32], nbr: &[Node], wt: &[Secs], src: Node) -> Vec<Secs> {
    let n = off.len().saturating_sub(1);
    let mut dist = vec![INF; n];
    if (src as usize) >= n {
        return dist;
    }
    let mut heap = Radix::default();
    dist[src as usize] = 0;
    heap.push(0, src);
    while let Some((d, u)) = heap.pop() {
        let d = d as Secs;
        if d != dist[u as usize] {
            continue;
        }
        for e in off[u as usize] as usize..off[u as usize + 1] as usize {
            let v = nbr[e];
            let nd = d.saturating_add(wt[e]);
            if nd < dist[v as usize] {
                dist[v as usize] = nd;
                heap.push(nd as u32, v);
            }
        }
    }
    dist
}

/// Build `LM_K` farthest-point ALT landmarks on `G_transit ∪ G_walks(ALT_WALK_SPEED_MPS)`.
fn build_landmarks(n_stations: usize, in_off: &[u32], in_from: &[Node], in_w: &[Secs], walk_csrs: &[WalkCsr]) -> Vec<LmRow> {
    if n_stations == 0 {
        return Vec::new();
    }
    // Build merged incoming edges (to, from, weight) from transit + all prebuilt footpath sets.
    let mut in_edges: Vec<(Node, Node, Secs)> = Vec::with_capacity(
        in_from.len() + walk_csrs.iter().map(|c| c.1.len()).sum::<usize>(),
    );
    for to in 0..n_stations {
        for e in in_off[to] as usize..in_off[to + 1] as usize {
            in_edges.push((to as Node, in_from[e], in_w[e]));
        }
    }
    for (woff, wfrom, ww) in walk_csrs {
        for to in 0..n_stations.min(woff.len().saturating_sub(1)) {
            for e in woff[to] as usize..woff[to + 1] as usize {
                let [var_m, fix_s] = ww[e];
                let w = walk_secs(var_m as f32, fix_s as f32, ALT_WALK_SPEED_MPS).floor().max(0.0) as Secs;
                in_edges.push((to as Node, wfrom[e], w));
            }
        }
    }
    in_edges.par_sort_unstable();
    in_edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
    let (b_off, b_nbr, b_wt) = csr(n_stations, &in_edges);

    // Forward adjacency list `(from, to, weight)` for `d(L_i -> v)`.
    let mut fwd_edges: Vec<(Node, Node, Secs)> = in_edges.iter().map(|&(to, from, w)| (from, to, w)).collect();
    fwd_edges.par_sort_unstable();
    let (f_off, f_nbr, f_wt) = csr(n_stations, &fwd_edges);
    drop((in_edges, fwd_edges));

    // Seed: highest total-degree station (deterministic tie-break by lowest index -> Zürich HB on CH/k×).
    let mut seed: Node = 0;
    let mut best_deg = 0usize;
    for v in 0..n_stations {
        let deg = (b_off[v + 1] - b_off[v]) as usize + (f_off[v + 1] - f_off[v]) as usize;
        if deg > best_deg {
            best_deg = deg;
            seed = v as Node;
        }
    }
    if best_deg == 0 {
        return vec![LmRow::default(); n_stations];
    }

    // First landmark: farthest station inside `seed`'s strongly connected component
    // (`d0_to < INF && d0_from < INF`), avoiding one-way dead-end terminals.
    let (d0_to, d0_from) = rayon::join(|| dijkstra_full(&b_off, &b_nbr, &b_wt, seed), || dijkstra_full(&f_off, &f_nbr, &f_wt, seed));
    let mut cur = seed;
    let mut best_d = 0;
    for v in 0..n_stations {
        if d0_to[v] < INF && d0_from[v] < INF {
            let d = d0_to[v].max(d0_from[v]);
            if d > best_d {
                best_d = d;
                cur = v as Node;
            }
        }
    }

    let mut lm = vec![LmRow::default(); n_stations];
    let mut min_dist = vec![INF; n_stations];
    let mut picked = [Node::MAX; LM_K];
    for i in 0..LM_K {
        if picked[..i].contains(&cur) {
            break;
        }
        picked[i] = cur;
        let (d_to, d_from) = rayon::join(|| dijkstra_full(&b_off, &b_nbr, &b_wt, cur), || dijkstra_full(&f_off, &f_nbr, &f_wt, cur));
        let mut next_lm = cur;
        let mut next_best = 0;
        for v in 0..n_stations {
            let dt = d_to[v];
            let df = d_from[v];
            if dt < INF {
                let q = dt / LM_UNIT;
                if q < u16::MAX as Secs {
                    lm[v].to[i] = q as u16;
                }
            }
            if df < INF {
                let q = df / LM_UNIT;
                if q < u16::MAX as Secs {
                    lm[v].from[i] = q as u16;
                }
            }
            if d0_to[v] < INF && d0_from[v] < INF {
                let dv = dt.max(df);
                if dv < min_dist[v] {
                    min_dist[v] = dv;
                }
                if min_dist[v] < INF && min_dist[v] > next_best {
                    next_best = min_dist[v];
                    next_lm = v as Node;
                }
            }
        }
        if next_best == 0 {
            break;
        }
        cur = next_lm;
    }
    lm
}

/// Build the precomputed lower-bound station graph, ALT landmarks, and mapped
/// station-level footpath graphs for `raptorindex.bin`.
pub(crate) fn build_graph_and_landmarks(
    tt: &Timetable,
    fps: &[&Footpaths],
) -> (Vec<u32>, Vec<u32>, Vec<u32>, Vec<Secs>, Vec<LmRow>, Vec<MappedWalks>) {
    let st: Vec<Node> = tt.stops.iter().map(|s| s.station).collect();
    let n_stations = tt.stations.len();
    let mut edges: Vec<(Node, Node, Secs)> = (0..tt.patterns.len())
        .into_par_iter()
        .flat_map_iter(|p| {
            let pat = &tt.patterns[p];
            let n = pat.n_stops as usize;
            let stops = &tt.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + n];
            let mut w = vec![INF; n.saturating_sub(1)];
            for t in 0..pat.n_trips {
                // (differences of times: those from the trip's start are as good)
                let row = tt.trip_times(pat.trips_off + t).rel;
                for i in 0..n.saturating_sub(1) {
                    w[i] = w[i].min((row[2 * i + 2] - row[2 * i].max(row[2 * i + 1])).max(0));
                }
            }
            let st = &st;
            (0..n.saturating_sub(1))
                .filter(move |&i| pat.n_trips > 0 && st[stops[i] as usize] != st[stops[i + 1] as usize])
                .map(move |i| (st[stops[i + 1] as usize], st[stops[i] as usize], w[i]))
        })
        .collect();
    for c in &tt.continuations {
        let (pa, pb) = (&tt.patterns[tt.trips[c.from as usize].pattern as usize], &tt.patterns[tt.trips[c.to as usize].pattern as usize]);
        if pa.n_stops == 0 || pb.n_stops < 2 {
            continue;
        }
        let u = st[tt.pattern_stops[pa.stops_off as usize + pa.n_stops as usize - 1] as usize];
        let v = st[tt.pattern_stops[pb.stops_off as usize] as usize];
        if u != v {
            edges.push((v, u, 0));
        }
    }
    for g in tt.guarantees.iter() {
        let (u, v) = (st[g.from_stop as usize], st[g.to_stop as usize]);
        if g.from_scope == GuaranteeScope::Trip && g.to_scope == GuaranteeScope::Trip && u != v {
            edges.push((v, u, 0));
        }
    }
    edges.par_sort_unstable();
    edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
    let (off, from, w) = csr(n_stations, &edges);
    drop(edges);

    // Deduplicate valid footpath sets by shape + content hash and build station CSRs.
    let mut keys: Vec<(u64, u64, u64)> = Vec::new();
    let mut unique_fps: Vec<&Footpaths> = Vec::new();
    for &fp in fps {
        if fp.off.len() != st.len() + 1 {
            continue;
        }
        let key = (fp.off.len() as u64, fp.to.len() as u64, fp_fingerprint(fp));
        if !keys.contains(&key) {
            keys.push(key);
            unique_fps.push(fp);
        }
    }
    let walk_csrs: Vec<WalkCsr> = unique_fps.par_iter().map(|fp| build_walk_csr(&st, n_stations, fp)).collect();

    let lm = build_landmarks(n_stations, &off, &from, &w, &walk_csrs);

    let lb_walks: Vec<MappedWalks> = keys
        .into_iter()
        .zip(walk_csrs)
        .map(|((fp_off_len, fp_to_len, fp_hash), (woff, wfrom, ww))| {
            let (max_speed_to, max_speed_from) = walk_alt_max_speeds(&lm, &woff, &wfrom, &ww, true);
            MappedWalks {
                fp_off_len,
                fp_to_len,
                fp_hash,
                off: woff.into(),
                from: wfrom.into(),
                w: ww.into(),
                max_speed_to,
                max_speed_from,
            }
        })
        .collect();

    (st, off, from, w, lm, lb_walks)
}

#[inline]
fn graph_nodes(rt: &Router) -> usize {
    rt.ix.lb_off.len().saturating_sub(1)
}

#[inline]
fn graph_weight(rt: &Router, u: Node, v: Node) -> Secs {
    let r = rt.ix.lb_off[v as usize] as usize..rt.ix.lb_off[v as usize + 1] as usize;
    rt.ix.lb_from[r.clone()].binary_search(&u).map_or(INF, |i| rt.ix.lb_w[r.start + i])
}

/// See [`Router::prepare_footpaths`].
pub(crate) fn prepare(rt: &Router, fp: &Footpaths) {
    if fp.off.len() == rt.ix.lb_stop_st.len() + 1 {
        let _ = get_walks(rt, fp);
    }
}

/// Cached inside [`Footpaths::derived`]: either a 16-byte binding to a mapped
/// [`MappedWalks`] inside `raptorindex.bin` (0 MB heap!) or an owned fallback.
enum CachedWalks {
    Mapped { id: u64, shape: (usize, usize), idx: usize },
    Owned { id: u64, mw: MappedWalks },
}

fn find_mapped_walks(rt: &Router, fp: &Footpaths) -> Option<usize> {
    let (off_len, to_len) = (fp.off.len() as u64, fp.to.len() as u64);
    if !rt.ix.lb_walks.iter().any(|mw| mw.fp_off_len == off_len && mw.fp_to_len == to_len) {
        return None;
    }
    let hash = fp_fingerprint(fp);
    rt.ix.lb_walks.iter().position(|mw| mw.fp_off_len == off_len && mw.fp_to_len == to_len && mw.fp_hash == hash)
}

fn build_owned_walks(rt: &Router, fp: &Footpaths) -> MappedWalks {
    let (off, from, w) = build_walk_csr(&rt.ix.lb_stop_st, graph_nodes(rt), fp);
    let (max_speed_to, max_speed_from) = walk_alt_max_speeds(&rt.ix.lm, &off, &from, &w, false);
    MappedWalks {
        fp_off_len: fp.off.len() as u64,
        fp_to_len: fp.to.len() as u64,
        fp_hash: 0,
        off: off.into(),
        from: from.into(),
        w: w.into(),
        max_speed_to,
        max_speed_from,
    }
}

fn get_walks<'a>(rt: &'a Router, fp: &'a Footpaths) -> Cow<'a, MappedWalks> {
    let shape = (fp.to.len(), fp.off.len());
    let cached = fp.derived.get_or_init(|| match find_mapped_walks(rt, fp) {
        Some(idx) => Box::new(CachedWalks::Mapped { id: rt.lb_id, shape, idx }),
        None => Box::new(CachedWalks::Owned { id: rt.lb_id, mw: build_owned_walks(rt, fp) }),
    });
    match cached.downcast_ref::<CachedWalks>() {
        Some(CachedWalks::Mapped { id, shape: s, idx }) if *id == rt.lb_id && *s == shape && *idx < rt.ix.lb_walks.len() => Cow::Borrowed(&rt.ix.lb_walks[*idx]),
        Some(CachedWalks::Owned { id, mw }) if *id == rt.lb_id && (mw.fp_to_len as usize, mw.fp_off_len as usize) == shape => Cow::Borrowed(mw),
        _ => match find_mapped_walks(rt, fp) {
            Some(idx) => Cow::Borrowed(&rt.ix.lb_walks[idx]),
            None => Cow::Owned(build_owned_walks(rt, fp)),
        },
    }
}

/// Live hops shorter than the scheduled minimum, as extra incoming edges,
/// plus exact per-landmark additive slack keeping ALT landmarks admissible.
#[derive(Clone)]
pub(crate) struct LiveFold {
    id: u64,
    off: Vec<u32>,
    from: Vec<Node>,
    w: Vec<Secs>,
    alt_ok_to: u8,
    alt_ok_from: u8,
    slack_to: [Secs; LM_K],
    slack_from: [Secs; LM_K],
}

impl LiveFold {
    /// `None` if the view cannot list its trips.
    fn new(rt: &Router, live: &dyn LiveView) -> Option<LiveFold> {
        let tt = &*rt.tt;
        let st = &*rt.ix.lb_stop_st;
        let mut edges: Vec<(Node, Node, Secs)> = Vec::new();
        let listed = live.for_each_trip(&mut |_, t: TripIdx, l| {
            let Some(trip) = tt.trips.get(t as usize) else { return };
            let pat = &tt.patterns[trip.pattern as usize];
            let n = pat.n_stops as usize;
            // (differences of times: those from the trip's start are as good)
            let row = tt.trip_times(t).rel;
            let stops = &tt.pattern_stops[pat.stops_off as usize..][..n];
            // Hops between the stops the trip serves: the search neither
            // boards nor alights at a skipped stop, and the times the feed
            // (or nobody) gave it there say nothing about the ride past it.
            let mut prev: Option<usize> = None;
            for i in 0..n {
                if l.skipped.get(i).copied().unwrap_or(false) {
                    continue;
                }
                if let Some(p) = prev {
                    let at = (row[2 * p] + l.arr_delay_at(p)).max(row[2 * p + 1] + l.dep_delay_at(p));
                    let h = (row[2 * i] + l.arr_delay_at(i) - at).max(0);
                    let (a, b) = (st[stops[p] as usize], st[stops[i] as usize]);
                    if a != b && h < graph_weight(rt, a, b) {
                        edges.push((b, a, h));
                    }
                }
                prev = Some(i);
            }
        });
        if !listed {
            return None;
        }
        edges.sort_unstable();
        edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);

        // Compute exact per-landmark additive slack over every live shortcut `a -> b`:
        // any simple path `v ~> t` traverses each shortcut at most once, so summing
        // `max(0, min(w0(a,b), 4*(q_a - q_b) + 3) - h)` keeps every landmark admissible
        // instead of killing it on a single faster live hop.
        let lm = &*rt.ix.lm;
        let mut alt_ok_to: u8 = if lm.is_empty() { 0 } else { ((1u32 << LM_K) - 1) as u8 };
        let mut alt_ok_from: u8 = alt_ok_to;
        let mut slack_to = [0 as Secs; LM_K];
        let mut slack_from = [0 as Secs; LM_K];
        if !lm.is_empty() {
            let add_slack = |ok: &mut u8, slack: &mut [Secs; LM_K], i: usize, d_hi: u16, d_lo: u16, w0: Secs, h: Secs| {
                let bit = 1u8 << i;
                if (*ok & bit) == 0 || d_lo == u16::MAX {
                    return;
                }
                if d_hi == u16::MAX {
                    *ok &= !bit;
                    return;
                }
                let diff = ((d_hi as Secs - d_lo as Secs) * LM_UNIT + (LM_UNIT - 1)).min(w0);
                if diff > h {
                    slack[i] = slack[i].saturating_add(diff - h);
                    if slack[i] == INF {
                        *ok &= !bit;
                    }
                }
            };
            for &(b, a, h) in &edges {
                let (la, lb) = (&lm[a as usize], &lm[b as usize]);
                let w0 = graph_weight(rt, a, b);
                for i in 0..LM_K {
                    add_slack(&mut alt_ok_to, &mut slack_to, i, la.to[i], lb.to[i], w0, h);
                    add_slack(&mut alt_ok_from, &mut slack_from, i, lb.from[i], la.from[i], w0, h);
                }
            }
        }

        let (off, from, w) = csr(graph_nodes(rt), &edges);
        Some(LiveFold { id: rt.lb_id, off, from, w, alt_ok_to, alt_ok_from, slack_to, slack_from })
    }

    /// Cached in the snapshot when it has a slot for it.
    fn get<'l>(rt: &Router, lv: &'l dyn LiveView) -> Option<Cow<'l, LiveFold>> {
        if let Some(d) = crate::live_cache::derived_slot(lv) {
            match d.fold.get_or_init(|| LiveFold::new(rt, lv)) {
                Some(f) if f.id == rt.lb_id => return Some(Cow::Borrowed(f)),
                None => return None,
                _ => {}
            }
        }
        LiveFold::new(rt, lv).map(Cow::Owned)
    }
}

/// Monotone priority queue (radix heap): a pushed key is never below the
/// last key returned by `peek`.
struct Radix {
    last: u32,
    len: usize,
    b: [Vec<(u32, Node)>; 33],
}

impl Default for Radix {
    fn default() -> Self {
        Radix { last: 0, len: 0, b: std::array::from_fn(|_| Vec::new()) }
    }
}

impl Radix {
    fn clear(&mut self) {
        self.last = 0;
        self.len = 0;
        for b in &mut self.b {
            b.clear();
        }
    }
    #[inline]
    fn bucket(&self, k: u32) -> usize {
        32 - (k ^ self.last).leading_zeros() as usize
    }
    #[inline]
    fn push(&mut self, k: u32, v: Node) {
        debug_assert!(k >= self.last);
        let i = self.bucket(k);
        self.b[i].push((k, v));
        self.len += 1;
    }
    /// The smallest key.
    fn peek(&mut self) -> Option<u32> {
        if self.len == 0 {
            return None;
        }
        if self.b[0].is_empty() {
            let i = (1..33).find(|&i| !self.b[i].is_empty()).unwrap();
            let mut items = std::mem::take(&mut self.b[i]);
            self.last = items.iter().map(|x| x.0).min().unwrap();
            for &(k, v) in &items {
                let j = self.bucket(k);
                self.b[j].push((k, v));
            }
            items.clear();
            self.b[i] = items;
        }
        Some(self.last)
    }
    fn pop(&mut self) -> Option<(u32, Node)> {
        self.peek()?;
        self.len -= 1;
        self.b[0].pop()
    }
}

/// Per-search working memory of the distance search: a query-anchored 64k flat window
/// (`<= 512 kB`, constant in `k`) with 4 kB paged fallback so it scales with settled
/// stations rather than the whole network.
/// Each entry is `(tentative distance, stamp)` for the backward Dijkstra:
/// `stamp == st` is tentative, `stamp == st + 1` is settled, `< st` is unvisited.
#[derive(Default)]
struct Work {
    stamp: u32,
    dist: crate::plan::Paged<(Secs, u32), 9, { 1 << 16 }, 256, true>,
    heap: Radix,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_BOUNDS }>,
}

impl Work {
    fn start(&mut self, n_nodes: usize, anchor: usize) -> u32 {
        let reset = self.dist.ensure(n_nodes, anchor, (INF, 0));
        self.dist.trim();
        if reset || self.stamp >= u32::MAX - 2 {
            self.dist.fill((INF, 0));
            self.stamp = 2;
        } else {
            self.stamp += 2;
        }
        self.heap.clear();
        let bytes = self.heap_bytes();
        self.kept.set(bytes);
        self.stamp
    }

    fn finish(&mut self) {
        self.dist.trim();
        self.heap.clear();
        let bytes = self.heap_bytes();
        self.kept.set(bytes);
    }

    fn heap_bytes(&self) -> usize {
        self.dist.heap_bytes() + self.heap.b.iter().map(|v| v.capacity() * std::mem::size_of::<(u32, Node)>()).sum::<usize>()
    }
}

/// Working memory of the distance searches running at once ([`kante_core::pool`]).
static WORK: kante_core::pool::Pool<Work> = kante_core::pool::Pool::new(Work::default);

#[derive(PartialEq, Eq)]
enum State {
    Off,
    Idle,
    Running,
}

/// The lower bounds of one query, computed on demand.
pub(crate) struct TargetBounds<'a> {
    state: State,
    rt: &'a Router,
    lb_stop_st: &'a [u32],
    lb_off: &'a [u32],
    lb_from: &'a [u32],
    lb_w: &'a [Secs],
    lm: &'a [LmRow],
    q: &'a Query<'a>,
    live: Option<&'a dyn LiveView>,
    fp: Option<&'a Footpaths>,
    walks: Option<Cow<'a, MappedWalks>>,
    fold: Option<Cow<'a, LiveFold>>,
    speed: f32,
    /// Nodes the distance search may still settle.
    budget: f64,
    w: Option<Box<Work>>,
    /// Bitmasks of ALT landmarks provably admissible for this query's footpaths, speed, live data and egress.
    alt_mask_to: u8,
    alt_mask_from: u8,
    alt_tgt_to: [Secs; LM_K],
    alt_tgt_from: [Secs; LM_K],
}

impl<'a> TargetBounds<'a> {
    /// `live` and `fp`: what the search uses (`None` when it plans without).
    pub(crate) fn new(rt: &'a Router, q: &'a Query<'a>, live: Option<&'a dyn LiveView>, fp: Option<&'a Footpaths>, speed: f32) -> Self {
        let on = rt.target_bounds.load(Ordering::Relaxed);
        let ix = &rt.ix;
        TargetBounds {
            state: if on { State::Idle } else { State::Off },
            rt,
            lb_stop_st: ix.lb_stop_st.as_slice(),
            lb_off: ix.lb_off.as_slice(),
            lb_from: ix.lb_from.as_slice(),
            lb_w: ix.lb_w.as_slice(),
            lm: ix.lm.as_slice(),
            q,
            live,
            fp,
            walks: None,
            fold: None,
            speed,
            budget: BUDGET_BASE,
            w: None,
            alt_mask_to: 0,
            alt_mask_from: 0,
            alt_tgt_to: [0; LM_K],
            alt_tgt_from: [0; LM_K],
        }
    }

    fn start(&mut self) {
        let ix = &self.rt.ix;
        if let Some(lv) = self.live {
            let Some(fold) = LiveFold::get(self.rt, lv) else {
                self.state = State::Off;
                return;
            };
            self.fold = Some(fold);
        }
        self.walks = self.fp.map(|f| get_walks(self.rt, f));
        let n = graph_nodes(self.rt);
        let anchor = self.q.egress.first().and_then(|&(s, _)| ix.lb_stop_st.get(s as usize).copied()).unwrap_or(0) as usize;
        let mut w = WORK.take();
        let st = w.start(n, anchor);

        // Compute provably admissible ALT landmark masks and target offsets over `q.egress`.
        let mut mask_to: u8 = if ix.lm.len() == n && n > 0 { ((1u32 << LM_K) - 1) as u8 } else { 0 };
        let mut mask_from: u8 = mask_to;
        if mask_to != 0 {
            if let Some(wk) = &self.walks {
                for i in 0..LM_K {
                    if self.speed > wk.max_speed_to[i] {
                        mask_to &= !(1u8 << i);
                    }
                    if self.speed > wk.max_speed_from[i] {
                        mask_from &= !(1u8 << i);
                    }
                }
            }
            if let Some(fl) = &self.fold {
                mask_to &= fl.alt_ok_to;
                mask_from &= fl.alt_ok_from;
            }
        }
        let mut tgt_to = [Secs::MIN; LM_K];
        let mut tgt_from = [Secs::MAX; LM_K];
        let mut any_egress = false;

        for &(s, secs) in self.q.egress {
            if (s as usize) < ix.lb_stop_st.len() && secs >= 0 {
                any_egress = true;
                let v = ix.lb_stop_st[s as usize];
                let e = w.dist.get_mut(v, (INF, 0));
                if e.1 < st || secs < e.0 {
                    *e = (secs, st);
                    w.heap.push(secs as u32, v);
                }
                if (mask_to | mask_from) != 0 {
                    let row = &ix.lm[v as usize];
                    for i in 0..LM_K {
                        let bit = 1u8 << i;
                        if (mask_to & bit) != 0 {
                            let d = row.to[i];
                            if d == u16::MAX {
                                mask_to &= !bit;
                            } else {
                                tgt_to[i] = tgt_to[i].max((d as Secs * LM_UNIT + (LM_UNIT - 1)).saturating_sub(secs));
                            }
                        }
                        if (mask_from & bit) != 0 {
                            let d = row.from[i];
                            if d == u16::MAX {
                                mask_from &= !bit;
                            } else {
                                tgt_from[i] = tgt_from[i].min((d as Secs * LM_UNIT).saturating_add(secs));
                            }
                        }
                    }
                }
            }
        }
        if !any_egress {
            mask_to = 0;
            mask_from = 0;
        } else {
            let fl = self.fold.as_deref();
            for i in 0..LM_K {
                let bit = 1u8 << i;
                if (mask_to & bit) != 0 {
                    if let Some(fl) = fl {
                        tgt_to[i] = tgt_to[i].saturating_add(fl.slack_to[i]);
                    }
                }
                if (mask_from & bit) != 0 {
                    let sub = (LM_UNIT - 1).saturating_add(fl.map_or(0, |f| f.slack_from[i]));
                    tgt_from[i] = tgt_from[i].saturating_sub(sub);
                }
            }
        }
        self.alt_mask_to = mask_to;
        self.alt_mask_from = mask_from;
        self.alt_tgt_to = tgt_to;
        self.alt_tgt_from = tgt_from;
        self.w = Some(w);
        self.state = State::Running;
    }

    /// O(1) ALT landmark lower bound on `min_k (dist(v -> t_k) + egr_k)` from a single 32-byte row.
    #[inline]
    fn alt_lb(&self, v: Node) -> Secs {
        if (self.alt_mask_to | self.alt_mask_from) == 0 {
            return 0;
        }
        let row = &self.lm[v as usize];
        let mut h: Secs = 0;
        let mut mt = self.alt_mask_to;
        while mt != 0 {
            let i = mt.trailing_zeros() as usize;
            mt &= mt - 1;
            if row.to[i] != u16::MAX {
                h = h.max((row.to[i] as Secs * LM_UNIT).saturating_sub(self.alt_tgt_to[i]));
            }
        }
        let mut mf = self.alt_mask_from;
        while mf != 0 {
            let i = mf.trailing_zeros() as usize;
            mf &= mf - 1;
            if row.from[i] != u16::MAX {
                h = h.max(self.alt_tgt_from[i].saturating_sub(row.from[i] as Secs * LM_UNIT));
            }
        }
        h
    }

    /// Can a label at `s` at time `t` be dropped because it cannot lead to an
    /// arrival before `best`?
    #[inline]
    pub(crate) fn prune(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if self.state == State::Off {
            return false;
        }
        self.budget += BUDGET_PER_CALL;
        best != INF && self.prune_slow(s, t, best)
    }

    // Not one boolean expression: the counters below exist only in tests and with the stats feature.
    #[allow(clippy::needless_bool)]
    fn prune_slow(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if self.state == State::Idle {
            self.start();
            if self.state == State::Off {
                return false;
            }
        }
        // Distances saturate at `INF`: beyond that nothing can be concluded.
        if best as i64 - t as i64 >= INF as i64 {
            return false;
        }
        let need = best - t;
        let Some(&v) = self.lb_stop_st.get(s as usize) else {
            return false;
        };
        if self.lb(v, need) < need {
            return false;
        }
        #[cfg(feature = "stats")]
        crate::plan::stats::add(19, 1);
        #[cfg(test)]
        PRUNED.fetch_add(1, Ordering::Relaxed);
        true
    }

    /// A lower bound on the distance from `v`: exact, or at least `need`, or
    /// the frontier / ALT bound once the budget is spent.
    fn lb(&mut self, v: Node, need: Secs) -> Secs {
        {
            let w = self.w.as_deref().unwrap();
            let cur_v = w.dist.get(v);
            if cur_v.1 == w.stamp + 1 {
                return cur_v.0;
            }
            if w.heap.len == 0 {
                return INF;
            }
            // The radix heap is monotone (`peek() >= last`), so if `last >= need` the
            // unfinished frontier already proves `dist(v) >= need` without touching `lm[v]`.
            let frontier = w.heap.last as Secs;
            if frontier >= need {
                return frontier;
            }
        }
        // Only touch `lm[v]` when `v` is unsettled and the Dijkstra frontier has not reached `need`.
        let alt = self.alt_lb(v);
        if alt >= need {
            return alt;
        }
        let (lb_off, lb_from, lb_w, walks, fold, speed, max_walk) =
            (self.lb_off, self.lb_from, self.lb_w, self.walks.as_deref(), self.fold.as_deref(), self.speed, self.q.max_walk);
        let w = self.w.as_deref_mut().unwrap();
        let st = w.stamp;
        let done_st = st + 1;
        #[cfg(feature = "stats")]
        let t0 = std::time::Instant::now();
        let r = loop {
            let Some(k) = w.heap.peek() else { break INF };
            let k = k as Secs;
            if k >= need || self.budget < 0.0 {
                break k.max(alt);
            }
            self.budget -= 1.0;
            let x = w.heap.pop().unwrap().1;
            {
                let ex = w.dist.get_mut(x, (INF, 0));
                if ex.1 == done_st || ex.0 != k {
                    continue;
                }
                ex.1 = done_st;
            }
            #[cfg(feature = "stats")]
            crate::plan::stats::add(20, 1);
            for_each_in(lb_off, lb_from, lb_w, fold, walks, speed, max_walk, x, |u, c| {
                let nd = k.saturating_add(c);
                if nd == INF {
                    return;
                }
                let e = w.dist.get_mut(u, (INF, 0));
                if e.1 < st || (e.1 == st && nd < e.0) {
                    *e = (nd, st);
                    w.heap.push(nd as u32, u);
                }
            });
            if x == v {
                break k;
            }
        };
        #[cfg(feature = "stats")]
        crate::plan::stats::add(21, t0.elapsed().as_nanos() as u64);
        r
    }
}

impl Drop for TargetBounds<'_> {
    fn drop(&mut self) {
        if let Some(mut w) = self.w.take() {
            w.finish();
            WORK.give(w);
        }
    }
}

/// Every edge `u → v` of the graph with its weight.
#[inline]
#[allow(clippy::too_many_arguments)]
fn for_each_in(
    lb_off: &[u32],
    lb_from: &[u32],
    lb_w: &[Secs],
    fold: Option<&LiveFold>,
    walks: Option<&MappedWalks>,
    speed: f32,
    max_walk: Secs,
    v: Node,
    mut f: impl FnMut(Node, Secs),
) {
    let vi = v as usize;
    for e in lb_off[vi] as usize..lb_off[vi + 1] as usize {
        f(lb_from[e], lb_w[e]);
    }
    if let Some(l) = fold {
        for e in l.off[vi] as usize..l.off[vi + 1] as usize {
            f(l.from[e], l.w[e]);
        }
    }
    if let Some(wk) = walks {
        let (off, from, w) = (wk.off.as_slice(), wk.from.as_slice(), wk.w.as_slice());
        for e in off[vi] as usize..off[vi + 1] as usize {
            let [var, fix] = w[e];
            let wt = crate::plan::ceil_walk_secs(var, fix, speed);
            if wt <= max_walk {
                f(from[e], wt);
            }
        }
    }
}

/// Test hook: how often a label was pruned.
#[cfg(test)]
pub(crate) static PRUNED: AtomicU64 = AtomicU64::new(0);

#[cfg(test)]
mod tests {
    //! Differential tests: the journeys must not depend on the bounds.
    use super::PRUNED;
    use crate::testutil::*;
    use crate::*;
    use kante_core::time::{Date, Secs, DAY};
    use kante_core::*;
    use std::sync::atomic::Ordering;
    use std::sync::Arc;

    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0
        }
        fn below(&mut self, n: u64) -> u64 {
            self.next() % n
        }
        fn range(&mut self, lo: i32, hi: i32) -> i32 {
            lo + self.below((hi - lo + 1) as u64) as i32
        }
    }

    /// A random network with express variants, round-the-clock patterns and
    /// in-seat continuations (to the same and to other stops), plus three
    /// footpath sets: crow-fly, one-way with fixed costs, none.
    fn world(seed: u64) -> (Router, Vec<Footpaths>) {
        let mut rng = Rng(seed.wrapping_mul(6364136223846793005).wrapping_add(11));
        let mut b = Builder::new();
        let n_stops = rng.range(15, 70) as usize;
        let stops: Vec<_> = (0..n_stops).map(|i| b.stop_at(&format!("S{i}"), rng.below(6000) as f32, rng.below(6000) as f32)).collect();
        let lines = [b.line("bus", Mode::Bus), b.line("rail", Mode::Rail), b.line("tram", Mode::Tram)];
        let alt = [b.service(&[0, 1, 2, 4, 5, 6, 7]), b.service(&[3, 4, 5]), b.service(&[2, 3])];
        // (declaration id, pattern stops, times) of every trip, for continuations.
        let mut decl: Vec<(usize, Vec<StopIdx>, Vec<(Secs, Secs)>)> = Vec::new();
        for _ in 0..rng.range(10, 40) {
            let len = rng.range(2, 10) as usize;
            let mut seq = Vec::new();
            while seq.len() < len {
                let s = stops[rng.below(n_stops as u64) as usize];
                if !seq.contains(&s) {
                    seq.push(s);
                }
            }
            let flags: Vec<u8> = (0..len)
                .map(|_| match rng.below(14) {
                    0 => FLAG_NO_PICKUP,
                    1 => FLAG_NO_DROPOFF,
                    _ => 0,
                })
                .collect();
            let p = b.pattern_flags(lines[rng.below(3) as usize], &seq, &flags);
            let mut offs = vec![(0, rng.range(0, 1) * 60)];
            for i in 1..len {
                let arr = offs[i - 1].1 + rng.range(1, 25) * 60;
                offs.push((arr, arr + rng.range(0, 3) * 30));
            }
            let mut t = rng.range(3 * 60, 9 * 60) * 60;
            let headway = rng.range(5, 70) * 60;
            let until = if rng.below(4) == 0 { rng.range(28, 34) } else { rng.range(18, 27) } * 3600;
            let fast = rng.below(3) == 0;
            while t < until {
                let service = if rng.below(4) == 0 { alt[rng.below(3) as usize] } else { 0 };
                let f = if fast && rng.below(3) == 0 { 0.7 } else { 1.0 };
                let times: Vec<_> = offs.iter().map(|&(a, d)| (t + (a as f32 * f) as Secs, t + (d as f32 * f) as Secs)).collect();
                let id = b.trip_on(p, service, &times);
                decl.push((id, seq.clone(), times));
                t += headway;
            }
        }
        for _ in 0..decl.len() / 4 {
            let a = rng.below(decl.len() as u64) as usize;
            let arr = decl[a].2.last().unwrap().0;
            let cands: Vec<usize> = (0..decl.len()).filter(|&j| j != a && (0..=3 * 3600).contains(&(decl[j].2[0].1 - arr))).collect();
            if cands.is_empty() {
                continue;
            }
            // Mostly where A ends (a through-running vehicle), sometimes elsewhere.
            let same: Vec<usize> = cands.iter().copied().filter(|&j| decl[j].1[0] == *decl[a].1.last().unwrap()).collect();
            let pick = if !same.is_empty() && rng.below(3) > 0 { same[rng.below(same.len() as u64) as usize] } else { cands[rng.below(cands.len() as u64) as usize] };
            let service = if rng.below(5) == 0 { alt[rng.below(3) as usize] } else { NONE };
            b.continuation(decl[a].0, decl[pick].0, service);
        }
        let tt = b.build().tt;
        let n = tt.stops.len();
        let crow = crowfly_footpaths(&tt, rng.range(300, 1500) as f32, 1.3);
        let mut list = Vec::new();
        for _ in 0..n * 2 {
            let (x, y) = (rng.below(n as u64) as StopIdx, rng.below(n as u64) as StopIdx);
            if x != y && !list.iter().any(|&(a, b, _, _)| a == x && b == y) {
                list.push((x, y, rng.range(0, 900) as u16, rng.range(0, 120) as u16));
            }
        }
        let oneway = footpaths(n, &list);
        (Router::new(Arc::new(tt)), vec![crow, oneway, footpaths(n, &[])])
    }

    /// Live times of `trip` on `date` at position `i`: (arrival, departure).
    fn live_at(tt: &Timetable, live: &TestLive, date: Date, trip: TripIdx, i: usize) -> (Secs, Secs) {
        let l = live.map.get(&(date, trip));
        (tt.arr(trip, i) + l.map_or(0, |l| l.arr_delay_at(i)), tt.dep(trip, i) + l.map_or(0, |l| l.dep_delay_at(i)))
    }

    /// Delays of every kind (late, early, catching up, falling behind,
    /// skipped stops, cancellations) but no time running backwards: live
    /// hops are not negative and a continuation does not leave before the
    /// trip feeding it arrives (it is delayed instead).
    fn overlay(tt: &Timetable, rng: &mut Rng, date: Date) -> TestLive {
        let mut live = TestLive::default();
        for t in 0..tt.trips.len() as TripIdx {
            let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
            for d in date - 1..=date + 1 {
                let r = rng.below(12);
                if r >= 6 {
                    continue;
                }
                let mut l = TripLive { observed_pos: -1, ..Default::default() };
                match r {
                    0 => l.cancelled = true,
                    1 => {
                        l.skipped = vec![false; n];
                        l.skipped[rng.below(n as u64) as usize] = true;
                    }
                    _ => {
                        // A random walk, kept so that the vehicle never arrives before it left.
                        let mut x = rng.range(-5, 25) * 60;
                        let mut last = Secs::MIN;
                        for i in 0..n {
                            let a = (tt.arr(t, i) + x).max(last) - tt.arr(t, i);
                            let dep = (a + rng.range(-1, 3) * 60).max(a.min(0));
                            l.arr_delay.push(a);
                            l.dep_delay.push(dep);
                            last = (tt.arr(t, i) + a).max(tt.dep(t, i) + dep);
                            x = a + rng.range(-8, 6) * 60;
                        }
                        // A skipped stop in a delayed trip, with whatever
                        // times: the search does not read them.
                        if n > 2 && rng.below(3) == 0 {
                            let i = rng.range(1, n as i32 - 2) as usize;
                            l.skipped = vec![false; n];
                            l.skipped[i] = true;
                            let junk = [0, l.arr_delay[i], rng.range(-30, 60) * 60][rng.below(3) as usize];
                            (l.arr_delay[i], l.dep_delay[i]) = (junk, junk);
                        }
                    }
                }
                live.map.insert((d, t), l);
            }
        }
        for _ in 0..20 {
            let mut changed = false;
            for c in tt.continuations.clone() {
                let (na, nb) = (tt.pattern_stops(tt.trips[c.from as usize].pattern).len(), tt.pattern_stops(tt.trips[c.to as usize].pattern).len());
                for d in date - 4..=date + 4 {
                    for dd in [-1, 0, 1] {
                        if !(0..=3 * 3600).contains(&(tt.dep(c.to, 0) + dd * DAY - tt.arr(c.from, na - 1))) {
                            continue;
                        }
                        let arr = live_at(tt, &live, d, c.from, na - 1).0;
                        let (a0, d0) = live_at(tt, &live, d + dd, c.to, 0);
                        let deficit = arr - (a0.max(d0) + dd * DAY);
                        if deficit > 0 {
                            let l = live.map.entry((d + dd, c.to)).or_insert_with(|| TripLive { observed_pos: -1, ..Default::default() });
                            l.arr_delay.resize(nb, 0);
                            l.dep_delay.resize(nb, 0);
                            for i in 0..nb {
                                l.arr_delay[i] += deficit;
                                l.dep_delay[i] += deficit;
                            }
                            changed = true;
                        }
                    }
                }
            }
            if !changed {
                return live;
            }
        }
        // Continuations in a loop kept pushing each other: no live data then.
        TestLive::default()
    }

    fn query<'a>(rng: &mut Rng, tt: &Timetable, fp: &'a Footpaths, acc: &'a mut Vec<(StopIdx, Secs)>, egr: &'a mut Vec<(StopIdx, Secs)>, date: Date) -> Query<'a> {
        let n = tt.stops.len() as u64;
        for _ in 0..rng.range(1, 3) {
            acc.push((rng.below(n) as StopIdx, rng.range(0, 8) * 45));
        }
        for _ in 0..rng.range(1, 3) {
            egr.push((rng.below(n) as StopIdx, rng.range(0, 10) * 45));
        }
        let from = match rng.below(4) {
            0 => rng.range(0, 3 * 3600),
            1 => rng.range(21 * 3600, 25 * 3600),
            _ => rng.range(5 * 3600, 21 * 3600),
        };
        let mut q = Query::new(date, from, acc, egr, fp);
        q.window = [0, 0, 1800, 3600, 7200][rng.below(5) as usize];
        q.max_transfers = rng.range(0, 6) as u8;
        q.transfer_margin = rng.range(-3, 3).max(0) * 60;
        q.walk_speed = [0.8, 1.3, 1.8][rng.below(3) as usize];
        q.max_walk = [200, 600, 900, 3000][rng.below(4) as usize];
        if rng.below(6) == 0 {
            q.modes = Mode::Bus.bit() | Mode::Rail.bit();
        }
        if rng.below(4) == 0 {
            // Arrive-by: the target is finite before the first journey is found.
            q.max_arr = Some(from + rng.range(10, 240) * 60);
        }
        q
    }

    /// What the engine guarantees not to depend on the order of the search:
    /// of two options that tie, either may be named, and an earliest-arrival
    /// search may report another departure for the same arrival.
    fn key(q: &Query, js: &[Journey]) -> Vec<(Secs, Secs, u8)> {
        let plain = q.window == 0 && q.onboard.is_none();
        js.iter().map(|j| (if plain { 0 } else { j.dep }, j.arr, j.transfers)).collect()
    }

    /// Plans with and without bounds; returns (journeys, whether they are identical leg by leg).
    fn same(rt: &Router, q: &Query, what: &str) -> (usize, bool) {
        rt.set_target_bounds(false);
        let off = rt.plan(q);
        rt.set_target_bounds(true);
        let on = rt.plan(q);
        assert_eq!(key(q, &on), key(q, &off), "{what}: bounds change the result\n{on:#?}\n{off:#?}");
        (on.len(), on == off)
    }

    #[test]
    fn bounds_do_not_change_results() {
        let before = PRUNED.load(Ordering::Relaxed);
        let (mut journeys, mut queries, mut identical) = (0, 0, 0);
        for seed in 1..=200 {
            let (rt, fps) = world(seed);
            let tt = rt.timetable().clone();
            let mut rng = Rng(seed * 7919 + 1);
            let date = D0 + rng.range(2, 6);
            let mut live = overlay(&tt, &mut rng, date);
            if rng.below(2) == 0 {
                live.index(&tt);
            }
            for i in 0..30 {
                let fp = &fps[rng.below(fps.len() as u64) as usize];
                let (mut acc, mut egr) = (Vec::new(), Vec::new());
                let mut q = query(&mut rng, &tt, fp, &mut acc, &mut egr, date);
                if rng.below(2) == 0 {
                    q.live = Some(&live);
                }
                if rng.below(5) == 0 {
                    let trip = rng.below(tt.trips.len() as u64) as TripIdx;
                    let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
                    let ob = Onboard { trip, date: date + rng.range(-1, 1), next_pos: rng.range(1, n as i32 - 1) as u16 };
                    q.onboard = Some(ob);
                    q.from = tt.arr(trip, 0) + (ob.date - date) * DAY + rng.range(0, 30) * 60;
                }
                let (n, ident) = same(&rt, &q, &format!("seed {seed} query {i}"));
                journeys += n;
                identical += ident as usize;
                queries += 1;
            }
        }
        let pruned = PRUNED.load(Ordering::Relaxed) - before;
        println!("{queries} queries, {journeys} journeys, {identical} identical leg by leg, {pruned} labels pruned by the bounds");
        assert!(journeys > 3000, "too few journeys to mean anything: {journeys}");
        assert!(pruned > 10_000, "the bounds hardly prune: {pruned}");
    }

    /// Two ways from O to D: 07:30 by C (O → W) and then A (W → …), and a
    /// later direct bus at 07:45 that arrives at `bus_arr`. The bus sets the
    /// target first; the 07:30 journey is only found if the bound at W does
    /// not over-estimate.
    fn two_ways(bus_arr: Secs, build: impl FnOnce(&mut Builder, StopIdx, StopIdx) -> Vec<usize>) -> (Router, Vec<TripIdx>, StopIdx, StopIdx) {
        let mut b = Builder::new();
        let (o, w, d) = (b.stop("O"), b.stop("W"), b.stop("D"));
        let bus = b.line("bus", Mode::Bus);
        let pc = b.pattern(bus, &[o, w]);
        b.trip(pc, &[hm(7, 30), hm(7, 40)]);
        let pb = b.pattern(bus, &[o, d]);
        b.trip(pb, &[hm(7, 45), bus_arr]);
        let ids = build(&mut b, w, d);
        let built = b.build();
        let trips = ids.iter().map(|&i| built.trips[i]).collect();
        (Router::new(Arc::new(built.tt)), trips, o, d)
    }

    /// Plan O → D leaving 07:25–07:55 with and without bounds; the 07:30
    /// departure must arrive at `arr`.
    fn check_two_ways(rt: &Router, o: StopIdx, d: StopIdx, live: Option<&dyn LiveView>, arr: Secs) {
        let fp = footpaths(rt.timetable().stops.len(), &[]);
        let (acc, egr) = ([(o, 0)], [(d, 0)]);
        let mut q = Query::new(D0 + 3, hm(7, 25), &acc, &egr, &fp);
        q.window = 1800;
        q.live = live;
        same(rt, &q, "two ways");
        let js = rt.plan(&q);
        assert!(js.iter().any(|j| j.dep == hm(7, 30) && j.arr == arr), "07:30 journey missing: {js:#?}");
    }

    #[test]
    fn continuation_to_another_stop() {
        // A: W 07:45 → Y 07:50, continues as B: Z 07:50 → D 07:55. Y and Z are far apart.
        let (rt, _, o, d) = two_ways(hm(7, 58), |b, w, d| {
            let (y, z) = (b.stop("Y"), b.stop("Z"));
            let rail = b.line("rail", Mode::Rail);
            let pa = b.pattern(rail, &[w, y]);
            let a = b.trip(pa, &[hm(7, 45), hm(7, 50)]);
            let pb = b.pattern(rail, &[z, d]);
            let c = b.trip(pb, &[hm(7, 50), hm(7, 55)]);
            b.continuation(a, c, NONE);
            vec![a, c]
        });
        check_two_ways(&rt, o, d, None, hm(7, 55));
    }

    #[test]
    fn dwell_before_departure() {
        // A: P 07:30 → W arr 07:40 dep 07:50 → D 08:00: boarding at W costs 10 min, not 20.
        let (rt, _, o, d) = two_ways(hm(8, 1), |b, w, d| {
            let p = b.stop("P");
            let rail = b.line("rail", Mode::Rail);
            let pa = b.pattern(rail, &[p, w, d]);
            vec![b.trip_on(pa, 0, &[(hm(7, 30), hm(7, 30)), (hm(7, 40), hm(7, 50)), (hm(8, 0), hm(8, 0))])]
        });
        check_two_ways(&rt, o, d, None, hm(8, 0));
    }

    #[test]
    fn live_hop_faster_than_scheduled() {
        // A: W 07:40 → D 08:00 scheduled; live it arrives at W on time, leaves
        // at 07:45 and reaches D at 07:55: 10 min from its live departure.
        let (rt, trips, o, d) = two_ways(hm(7, 56), |b, w, d| {
            let rail = b.line("rail", Mode::Rail);
            let pa = b.pattern(rail, &[w, d]);
            vec![b.trip(pa, &[hm(7, 40), hm(8, 0)])]
        });
        let mut live = TestLive::default();
        let l = live.map.entry((D0 + 3, trips[0])).or_default();
        (l.arr_delay, l.dep_delay, l.observed_pos) = (vec![0, -300], vec![300, -300], -1);
        check_two_ways(&rt, o, d, Some(&live), hm(7, 55));
        // A view that cannot list its trips: planned without bounds, same result.
        check_two_ways(&rt, o, d, Some(&GlobalOnly(&live)), hm(7, 55));
    }

    #[test]
    fn skipped_stop_in_a_delayed_trip() {
        // A: W 07:28 → M 07:38 → D 07:48. Live it leaves W at 07:43, skips M
        // and reaches D at 07:50: 7 min from W, less than the scheduled hops
        // through M allow. The times at M (none, or the delay carried on
        // from W) must not enter the bound: the traveller is ready at W at
        // 07:42 and the bus sets the target to 07:51.
        for at_m in [0, 900] {
            let (rt, trips, o, d) = two_ways(hm(7, 51), |b, w, d| {
                let m = b.stop("M");
                let rail = b.line("rail", Mode::Rail);
                let pa = b.pattern(rail, &[w, m, d]);
                vec![b.trip(pa, &[hm(7, 28), hm(7, 38), hm(7, 48)])]
            });
            let mut live = TestLive::default();
            let l = live.map.entry((D0 + 3, trips[0])).or_default();
            (l.arr_delay, l.dep_delay, l.skipped, l.observed_pos) = (vec![900, at_m, 120], vec![900, at_m, 120], vec![false, true, false], -1);
            check_two_ways(&rt, o, d, Some(&live), hm(7, 50));
        }
    }

    #[test]
    fn saturated_distances_decide_nothing() {
        // Asked for the day after, the trips run at negative times, and the
        // walk from D takes almost all of `Secs`: the arrival is still a
        // valid time, but the distance from W is not. A: W 07:45 → D 07:50.
        let (rt, _, o, d) = two_ways(hm(8, 0), |b, w, d| {
            let rail = b.line("rail", Mode::Rail);
            let pa = b.pattern(rail, &[w, d]);
            vec![b.trip(pa, &[hm(7, 45), hm(7, 50)])]
        });
        let fp = footpaths(rt.timetable().stops.len(), &[]);
        let far = Secs::MAX - 100;
        let (acc, egr) = ([(o, 0)], [(d, far)]);
        let mut q = Query::new(D0 + 4, hm(7, 25) - DAY, &acc, &egr, &fp);
        q.window = 1800;
        q.max_arr = Some(hm(7, 50) - DAY + far);
        same(&rt, &q, "saturated");
        assert_eq!(rt.plan(&q).iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(7, 30) - DAY, hm(7, 50) - DAY + far)]);
    }

    #[test]
    fn footpaths_of_one_station_pair() {
        // A: W 07:45 → Y2 07:50; walk Y2 → Z2 (1 min); B: Z2 07:52 → D 07:56.
        // Y and Y2 form one station, Z and Z2 another; Y → Z takes 10 min.
        let mut b = Builder::new();
        let (o, w, d, y, y2, z, z2) = (b.stop("O"), b.stop("W"), b.stop("D"), b.stop("Y"), b.stop("Y2"), b.stop("Z"), b.stop("Z2"));
        let bus = b.line("bus", Mode::Bus);
        let pc = b.pattern(bus, &[o, w]);
        b.trip(pc, &[hm(7, 30), hm(7, 40)]);
        let pd = b.pattern(bus, &[o, d]);
        b.trip(pd, &[hm(7, 45), hm(7, 58)]);
        let pa = b.pattern(bus, &[w, y2]);
        b.trip(pa, &[hm(7, 45), hm(7, 50)]);
        let pb = b.pattern(bus, &[z2, d]);
        b.trip(pb, &[hm(7, 52), hm(7, 56)]);
        let mut tt = b.build().tt;
        tt.stops.to_mut()[y2 as usize].station = y;
        tt.stops.to_mut()[z2 as usize].station = z;
        let rt = Router::new(Arc::new(tt));
        let fp = footpaths(rt.timetable().stops.len(), &[(y, z, 0, 600), (y2, z2, 0, 60)]);
        let (acc, egr) = ([(o, 0)], [(d, 0)]);
        let mut q = Query::new(D0 + 3, hm(7, 25), &acc, &egr, &fp);
        q.window = 1800;
        q.transfer_margin = 0;
        same(&rt, &q, "station pair");
        assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == hm(7, 56)), "{:#?}", rt.plan(&q));
    }

    #[test]
    fn footpath_between_stations() {
        // A: W 07:40 → Y 07:45; walk Y → Z (one way, 2 min); B: Z 07:47 → D
        // 07:51. With no margin the bound at W is exact: the bus at 07:52 must
        // not make it prune.
        let (rt, _, o, d) = two_ways(hm(7, 52), |b, w, d| {
            let y = b.stop("Y");
            let z = b.stop_at("Z", 50_000.0, 0.0);
            let rail = b.line("rail", Mode::Rail);
            let pa = b.pattern(rail, &[w, y]);
            let a = b.trip(pa, &[hm(7, 40), hm(7, 45)]);
            let pb = b.pattern(rail, &[z, d]);
            vec![a, b.trip(pb, &[hm(7, 47), hm(7, 51)])]
        });
        let n = rt.timetable().stops.len();
        let fp = footpaths(n, &[(3, 4, 0, 120)]);
        let (acc, egr) = ([(o, 0)], [(d, 0)]);
        let mut q = Query::new(D0 + 3, hm(7, 25), &acc, &egr, &fp);
        q.window = 1800;
        q.transfer_margin = 0;
        same(&rt, &q, "footpath");
        assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == hm(7, 51)));
    }

    #[test]
    fn mapped_lb_graph_walks_and_alt_landmarks() {
        // Long chain of 25 stations (each hop 5 min = 300 s -> total 120 min) plus a footpath bridge.
        let mut b = Builder::new();
        let stops: Vec<StopIdx> = (0..25).map(|i| b.stop_at(&format!("S{i}"), i as f32 * 4000.0, 0.0)).collect();
        let rail = b.line("IC", Mode::Rail);
        let fwd = b.pattern(rail, &stops);
        let rev_stops: Vec<StopIdx> = stops.iter().copied().rev().collect();
        let rev = b.pattern(rail, &rev_stops);
        for dep_h in [7, 8, 9] {
            let times: Vec<Secs> = (0..25).map(|i| hm(dep_h, 0) + i as Secs * 300).collect();
            b.trip(fwd, &times);
            b.trip(rev, &times);
        }
        let built = b.build();
        let tt = Arc::new(built.tt);
        let fp = footpaths(tt.stops.len(), &[(5, 6, 300, 30), (6, 5, 300, 30)]);

        // Build index WITH prebuilt footpaths, save, and reload mapped in place.
        let ix = Router::index_with_footpaths(&tt, &[&fp]);
        let dir = std::env::temp_dir().join(format!("kante-lb-mapped-{}", std::process::id()));
        let path = dir.join("raptorindex.bin");
        io::save(&path, crate::RAPTORINDEX_SCHEMA, &ix).unwrap();
        let mapped: crate::RaptorIndex = io::load(&path, crate::RAPTORINDEX_SCHEMA).unwrap();
        assert_eq!(mapped.heap_bytes(), 0, "mapped raptorindex must hold 0 bytes on heap");
        assert_eq!(mapped.lb_heap_bytes(), 0, "mapped lb_graph/lm/walks must hold 0 bytes on heap");
        assert_eq!(mapped.lb_walks.len(), 1);
        assert!(mapped.lb_off.is_mapped() && mapped.lm.is_mapped() && mapped.lb_walks[0].off.is_mapped());

        let rt = Router::with_index(tt.clone(), mapped).expect("index matches");
        assert_eq!(rt.target_bounds_bytes(), 0);

        // Verify ALT landmark gives a tight lower bound (~7200 s) on S0 -> S24 at normal walk speed.
        let (acc, egr) = ([(stops[0], 0)], [(stops[24], 0)]);
        let mut q = Query::new(D0 + 3, hm(7, 0), &acc, &egr, &fp);
        q.window = 3600;
        let mut tb = super::TargetBounds::new(&rt, &q, None, Some(&fp), q.walk_speed);
        tb.start();
        assert!(matches!(tb.walks, Some(std::borrow::Cow::Borrowed(mw)) if mw.off.is_mapped()), "prebuilt footpaths must bind to MappedWalks");
        let h = tb.alt_lb(rt.index_ref().lb_stop_st[stops[0] as usize]);
        assert!((6000..=7200).contains(&h), "expected tight admissible ALT bound in [6000, 7200], got {h}");

        // Wormhole footpath (S0 -> S24 in 60 s) must automatically disable violated landmarks without overestimating.
        let worm = footpaths(tt.stops.len(), &[(stops[0], stops[24], 0, 60)]);
        let mut qw = Query::new(D0 + 3, hm(7, 0), &acc, &egr, &worm);
        qw.window = 3600;
        same(&rt, &qw, "alt wormhole");
        same(&rt, &q, "alt normal");

        drop(tb);
        drop(rt);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn alt_4s_long_chain_live_slack_scc_and_fast_walk() {
        // 25-station bidirectional chain where each hop is 1 h (total 24 h = 86,400 s > 18.2 h u16 1 s cap),
        // plus a one-way dead-end spur off S12 (must not be picked as a main-SCC landmark).
        let mut b = Builder::new();
        let stops: Vec<StopIdx> = (0..25).map(|i| b.stop_at(&format!("C{i}"), i as f32 * 40_000.0, 0.0)).collect();
        let dead = b.stop_at("DEAD", 500_000.0, 500_000.0);
        let rail = b.line("EC", Mode::Rail);
        let fwd = b.pattern(rail, &stops);
        let rev = b.pattern(rail, &stops.iter().copied().rev().collect::<Vec<_>>());
        let spur = b.pattern(rail, &[stops[12], dead]);
        let fwd_t = b.trip(fwd, &(0..25).map(|i| hm(6, 0) + i as Secs * 3600).collect::<Vec<_>>());
        b.trip(rev, &(0..25).map(|i| hm(6, 0) + i as Secs * 3600).collect::<Vec<_>>());
        b.trip(spur, &[hm(12, 0), hm(30, 0)]);
        let built = b.build();
        let tt = Arc::new(built.tt);
        let fp = footpaths(tt.stops.len(), &[(stops[4], stops[5], 300, 10), (stops[5], stops[4], 300, 10)]);
        let ix = Router::index_with_footpaths(&tt, &[&fp]);
        let rt = Router::with_index(tt.clone(), ix).expect("index matches");

        // 1. Long >18.2 h chain must not saturate LmRow and must stay active at walk_speed = 3.0 m/s.
        let (acc, egr) = ([(stops[0], 0)], [(stops[24], 0)]);
        let mut q = Query::new(D0 + 3, hm(5, 30), &acc, &egr, &fp);
        q.window = 3600;
        q.walk_speed = 3.0;
        let mut tb = super::TargetBounds::new(&rt, &q, None, Some(&fp), q.walk_speed);
        tb.start();
        assert_ne!(tb.alt_mask_to | tb.alt_mask_from, 0, "ALT landmarks must remain active at 3.0 m/s");
        let h_long = tb.alt_lb(rt.index_ref().lb_stop_st[stops[0] as usize]);
        // Footpath bridge S4<->S5 is 110 s at 3.0 m/s vs 3600 s rail -> shortest base path is 23*3600 + 110 = 82,910 s.
        assert!((82_800..=82_910).contains(&h_long), "expected tight unsaturated 24h ALT bound, got {h_long}");
        // Dead-end spur must not have been chosen as a landmark (distance to/from dead == 0 would mark it).
        let dead_st = rt.index_ref().lb_stop_st[dead as usize] as usize;
        assert!(rt.index_ref().lm[dead_st].to.iter().all(|&d| d != 0), "one-way dead-end must not be a landmark");
        drop(tb);
        same(&rt, &q, "alt 24h 3.0 m/s");

        // 2. Live shortcut (one hop 600 s faster) must subtract exact additive slack instead of killing landmarks.
        let mut live = TestLive::default();
        let trip_id = built.trips[fwd_t];
        let mut ad = vec![0; 25];
        let mut dd = vec![0; 25];
        for i in 11..25 {
            ad[i] = -600;
            dd[i] = -600;
        }
        live.map.insert((D0 + 3, trip_id), TripLive { arr_delay: ad, dep_delay: dd, observed_pos: -1, ..Default::default() });
        q.live = Some(&live);
        let mut tb_live = super::TargetBounds::new(&rt, &q, Some(&live), Some(&fp), q.walk_speed);
        tb_live.start();
        assert_ne!(tb_live.alt_mask_to | tb_live.alt_mask_from, 0, "live shortcut must use slack instead of killing all landmarks");
        let h_live = tb_live.alt_lb(rt.index_ref().lb_stop_st[stops[0] as usize]);
        // True shortest with 600 s live shortcut is 82,310 s; bound must be admissible (<= 82,310) and still tight (> 80,000).
        assert!((80_000..=82_310).contains(&h_live), "expected tight admissible live ALT bound, got {h_live}");
        drop(tb_live);
        same(&rt, &q, "alt 24h live slack");
    }
}
