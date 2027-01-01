//! Precomputed Contraction Hierarchy (CH) with Lazy Memoized Top-Down DAG lower-bound evaluation.
//!
//! Built once during `kante client` packing over the station minimum-travel-time + footpath graph
//! (taking the minimum across all footpath modes at `CH_SPEED` up to `CH_MAX_WALK`).
//! Vertices are renumbered by contraction rank `r = rank[orig_station]` (`0..n`), so every upward edge
//! `(u -> w)` satisfies `w > u` strictly.
//!
//! At query time (`ChWork`):
//! 1. `init_egress`: runs one tiny backward upward Dijkstra on `bwd_*` from the egress stations (~300–600 pops, ~0.04 ms).
//! 2. `query(orig_station)`: runs an iterative memoized post-order DFS over the forward upward DAG `fwd_*`
//!    (`D(u) = min(B[u], min_{(u->w)} (w_cost + D(w)))`) with ZERO heap operations and O(1) cached hits.

use kante_core::time::Secs;
use kante_core::{Footpaths, StopIdx};
use std::cmp::Reverse;
use std::collections::BinaryHeap;

const INF: Secs = Secs::MAX;

/// Walk speed (m/s) baked into the precomputed CH footpaths (`4.75 km/h`, exact within 0–1 s for default `1.306 m/s`,
/// and strictly admissible for every `walk_speed <= CH_SPEED` and `max_walk <= CH_MAX_WALK`).
pub const CH_SPEED: f32 = 1.32;
pub const CH_MAX_WALK: Secs = 1500;

/// Compact rank-ordered Contraction Hierarchy over stations.
#[derive(Clone, Default)]
pub struct ChGraph {
    pub ch_speed: f32,
    pub ch_max_walk: Secs,
    pub fp_hashes: [u64; 3],
    /// `rank[orig_station] = rank_id` (`0..n`).
    pub rank: Vec<u32>,
    /// Forward upward CSR (`u -> w` with `w > u`), sorted by `w` within each row.
    pub fwd_off: Vec<u32>,
    pub fwd_to: Vec<u32>,
    pub fwd_w: Vec<Secs>,
    /// Backward upward CSR (`v -> w` with `w > v`, representing original path `w -> ... -> v`), sorted by `w`.
    pub bwd_off: Vec<u32>,
    pub bwd_to: Vec<u32>,
    pub bwd_w: Vec<Secs>,
}

/// Fast deterministic O(1) fingerprint of a `Footpaths` table so CH is only used with tables baked into it.
pub fn fp_fingerprint(fp: &Footpaths) -> u64 {
    let mix = |h: u64, v: u64| (h ^ v).wrapping_mul(0x9e37_79b9_7f4a_7c15).rotate_left(27);
    let mut h = mix(0x517c_c1b7_2722_0a95, fp.off.len() as u64);
    h = mix(h, fp.edges.len() as u64);
    if !fp.off.is_empty() {
        h = mix(h, fp.off[0] as u64);
        h = mix(h, fp.off[fp.off.len() / 2] as u64);
        h = mix(h, *fp.off.last().unwrap() as u64);
    }
    let n = fp.edges.len();
    if n > 0 {
        let step = (n / 16).max(1);
        let mut i = 0;
        while i < n {
            let e = fp.edges[i];
            h = mix(h, ((e.to as u64) << 32) | ((e.var_m as u64) << 16) | e.fix_s as u64);
            i += step;
        }
        let e = fp.edges[n - 1];
        h = mix(h, ((e.to as u64) << 32) | ((e.var_m as u64) << 16) | e.fix_s as u64);
    }
    if h == 0 { 1 } else { h }
}

impl ChGraph {
    #[inline]
    pub fn is_valid(&self) -> bool {
        !self.rank.is_empty() && self.ch_speed > 0.0
    }

    #[inline]
    pub fn matches(&self, speed: f32, max_walk: Secs, fp: Option<&Footpaths>) -> bool {
        if !self.is_valid() || speed > self.ch_speed || max_walk > self.ch_max_walk {
            return false;
        }
        match fp {
            None => true,
            Some(f) if f.edges.is_empty() => true,
            Some(f) => {
                let h = fp_fingerprint(f);
                self.fp_hashes.contains(&h)
            }
        }
    }

    pub fn heap_bytes(&self) -> usize {
        4 * (self.rank.capacity()
            + self.fwd_off.capacity()
            + self.fwd_to.capacity()
            + self.fwd_w.capacity()
            + self.bwd_off.capacity()
            + self.bwd_to.capacity()
            + self.bwd_w.capacity())
    }

    /// Build a Contraction Hierarchy from the reverse transit CSR (`v -> u, w` meaning original edge `u -> v`)
    /// plus up to 3 `Footpaths` tables (taking minimum footpath cost at `ch_speed` up to `ch_max_walk`).
    #[allow(clippy::too_many_arguments)]
    pub fn build(
        n_nodes: usize,
        rev_off: &[u32],
        rev_from: &[u32],
        rev_w: &[Secs],
        st: &[u32],
        fps: &[&Footpaths],
        ch_speed: f32,
        ch_max_walk: Secs,
    ) -> ChGraph {
        if n_nodes == 0 {
            return ChGraph::default();
        }
        let mut fp_hashes = [0u64; 3];
        for (slot, &fp) in fp_hashes.iter_mut().zip(fps.iter()) {
            *slot = fp_fingerprint(fp);
        }
        let mut raw_edges: Vec<(u32, u32, Secs)> = Vec::with_capacity(rev_from.len() * 2);
        for v in 0..n_nodes {
            for e in rev_off[v] as usize..rev_off[v + 1] as usize {
                let u = rev_from[e];
                if u as usize != v && (u as usize) < n_nodes {
                    raw_edges.push((u, v as u32, rev_w[e].max(0)));
                }
            }
        }
        let n_stops = st.len();
        for &fp in fps {
            let lim = fp.off.len().saturating_sub(1).min(n_stops);
            for s in 0..lim {
                let su = st[s];
                if su as usize >= n_nodes {
                    continue;
                }
                for e in fp.row(s as StopIdx) {
                    let t = e.to as usize;
                    if t >= n_stops || e.fix_s as Secs > ch_max_walk {
                        continue;
                    }
                    let tv = st[t];
                    if su == tv || tv as usize >= n_nodes {
                        continue;
                    }
                    let c = crate::plan::ceil_walk_secs(e.var_m, e.fix_s, ch_speed);
                    if c <= ch_max_walk {
                        raw_edges.push((su, tv, c));
                    }
                }
            }
        }
        raw_edges.sort_unstable();
        raw_edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);

        let mut fwd: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n_nodes];
        let mut bwd: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n_nodes];
        for &(u, v, w) in &raw_edges {
            fwd[u as usize].push((v, w));
        }
        // Exact 2-hop transitive reduction: drop any edge `(u -> v, w)` dominated by `u -> m -> v`
        // with `w(u, m) + w(m, v) < w`, or equal weight with both hops strictly positive (acyclic by weight).
        // Eliminates dense city footpath cliques before contraction while preserving 100% exact distances.
        {
            let mut mark = vec![(INF, u32::MAX); n_nodes];
            let mut drop_flag = vec![false; n_nodes];
            let mut reduced: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n_nodes];
            for u in 0..n_nodes {
                let row = &fwd[u];
                if row.len() <= 1 {
                    reduced[u] = row.clone();
                    continue;
                }
                let u_tag = u as u32;
                let mut max_w = 0;
                for &(v, w) in row {
                    mark[v as usize] = (w, u_tag);
                    drop_flag[v as usize] = false;
                    if w > max_w {
                        max_w = w;
                    }
                }
                for &(m, w_um) in row {
                    if w_um > max_w {
                        continue;
                    }
                    for &(v, w_mv) in &fwd[m as usize] {
                        if v != u_tag && mark[v as usize].1 == u_tag && !drop_flag[v as usize] {
                            let w_uv = mark[v as usize].0;
                            let via = w_um.saturating_add(w_mv);
                            if via < w_uv || (via == w_uv && w_um > 0 && w_mv > 0) {
                                drop_flag[v as usize] = true;
                            }
                        }
                    }
                }
                let out = &mut reduced[u];
                out.reserve(row.len());
                for &(v, w) in row {
                    if !drop_flag[v as usize] {
                        out.push((v, w));
                    }
                }
            }
            fwd = reduced;
        }
        for (u, row) in fwd.iter().enumerate() {
            for &(v, w) in row {
                bwd[v as usize].push((u as u32, w));
            }
        }

        let mut contracted = vec![false; n_nodes];
        let mut rank = vec![0u32; n_nodes];
        let mut level = vec![0u32; n_nodes];
        let mut cn = vec![0u32; n_nodes];
        let mut raw_up_fwd: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n_nodes];
        let mut raw_up_bwd: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n_nodes];

        struct WitWork {
            stamp: u32,
            dist: Vec<(Secs, u32)>,
            heap: BinaryHeap<Reverse<(Secs, u32, u8)>>,
        }
        let mut wit = WitWork { stamp: 0, dist: vec![(INF, 0); n_nodes], heap: BinaryHeap::with_capacity(128) };

        let collect_shortcuts = |v: usize,
                                 fwd: &[Vec<(u32, Secs)>],
                                 bwd: &[Vec<(u32, Secs)>],
                                 wit: &mut WitWork,
                                 pop_limit: usize,
                                 out: &mut Vec<(u32, u32, Secs)>| {
            out.clear();
            let ins = &bwd[v];
            let outs = &fwd[v];
            if ins.is_empty() || outs.is_empty() {
                return;
            }
            let max_out = outs.iter().map(|&(_, w)| w).max().unwrap_or(0);
            for &(u, w_uv) in ins {
                let cap = w_uv.saturating_add(max_out);
                // Bounded witness Dijkstra from `u` avoiding `v`.
                wit.stamp = wit.stamp.wrapping_add(1);
                if wit.stamp == 0 {
                    wit.dist.fill((INF, 0));
                    wit.stamp = 1;
                }
                let st = wit.stamp;
                wit.heap.clear();
                wit.dist[u as usize] = (0, st);
                wit.heap.push(Reverse((0, u, 0)));
                let mut settled = 0usize;
                while let Some(Reverse((d, x, hops))) = wit.heap.pop() {
                    if d > cap {
                        break;
                    }
                    let ex = wit.dist[x as usize];
                    if ex.1 == st && d > ex.0 {
                        continue;
                    }
                    settled += 1;
                    if settled > pop_limit {
                        break;
                    }
                    if hops >= 4 {
                        continue;
                    }
                    for &(y, wy) in &fwd[x as usize] {
                        if y as usize == v {
                            continue;
                        }
                        let nd = d.saturating_add(wy);
                        if nd <= cap {
                            let ey = &mut wit.dist[y as usize];
                            if ey.1 != st || nd < ey.0 {
                                *ey = (nd, st);
                                wit.heap.push(Reverse((nd, y, hops + 1)));
                            }
                        }
                    }
                }
                for &(x, w_vx) in outs {
                    if x == u {
                        continue;
                    }
                    let cand = w_uv.saturating_add(w_vx);
                    let ex = wit.dist[x as usize];
                    if ex.1 != st || ex.0 > cand {
                        out.push((u, x, cand));
                    }
                }
            }
        };

        let mut sc_buf: Vec<(u32, u32, Secs)> = Vec::with_capacity(64);
        let priority = |v: usize,
                        fwd: &[Vec<(u32, Secs)>],
                        bwd: &[Vec<(u32, Secs)>],
                        level: &[u32],
                        cn: &[u32],
                        wit: &mut WitWork,
                        sc_buf: &mut Vec<(u32, u32, Secs)>|
         -> i32 {
            let deg = (fwd[v].len() + bwd[v].len()) as i32;
            if fwd[v].is_empty() || bwd[v].is_empty() {
                return -8 * deg + 2 * level[v] as i32;
            }
            collect_shortcuts(v, fwd, bwd, wit, 16, sc_buf);
            let ed = sc_buf.len() as i32 - deg;
            8 * ed + 4 * cn[v] as i32 + 2 * level[v] as i32 + deg
        };

        let mut pq: BinaryHeap<Reverse<(i32, u32)>> = BinaryHeap::with_capacity(n_nodes);
        for v in 0..n_nodes {
            let k = priority(v, &fwd, &bwd, &level, &cn, &mut wit, &mut sc_buf);
            pq.push(Reverse((k, v as u32)));
        }

        let mut next_rank = 0u32;
        let mut requeues = 0usize;
        while let Some(Reverse((old_k, v_u32))) = pq.pop() {
            let v = v_u32 as usize;
            if contracted[v] {
                continue;
            }
            let new_k = priority(v, &fwd, &bwd, &level, &cn, &mut wit, &mut sc_buf);
            if new_k > old_k && requeues < 64 && pq.peek().is_some_and(|&Reverse((top, _))| new_k > top) {
                pq.push(Reverse((new_k, v_u32)));
                requeues += 1;
                continue;
            }
            requeues = 0;

            // Final exact witness check with higher pop limit for sparse hubs.
            let deg = fwd[v].len() + bwd[v].len();
            let pop_lim = if deg > 8 { 64 } else { 32 };
            collect_shortcuts(v, &fwd, &bwd, &mut wit, pop_lim, &mut sc_buf);

            rank[v] = next_rank;
            next_rank += 1;
            contracted[v] = true;

            let outs = std::mem::take(&mut fwd[v]);
            let ins = std::mem::take(&mut bwd[v]);
            let lv_next = level[v] + 1;

            for &(x, _) in &outs {
                let row = &mut bwd[x as usize];
                if let Some(pos) = row.iter().position(|&(u, _)| u == v_u32) {
                    row.swap_remove(pos);
                }
                cn[x as usize] += 1;
                level[x as usize] = level[x as usize].max(lv_next);
            }
            for &(u, _) in &ins {
                let row = &mut fwd[u as usize];
                if let Some(pos) = row.iter().position(|&(x, _)| x == v_u32) {
                    row.swap_remove(pos);
                }
                cn[u as usize] += 1;
                level[u as usize] = level[u as usize].max(lv_next);
            }

            raw_up_fwd[v] = outs;
            raw_up_bwd[v] = ins;

            for &(u, x, w) in &sc_buf {
                let frow = &mut fwd[u as usize];
                match frow.iter_mut().find(|e| e.0 == x) {
                    Some(e) => {
                        if w < e.1 {
                            e.1 = w;
                            if let Some(be) = bwd[x as usize].iter_mut().find(|e| e.0 == u) {
                                be.1 = w;
                            }
                        }
                    }
                    None => {
                        frow.push((x, w));
                        bwd[x as usize].push((u, w));
                    }
                }
            }
        }

        // Renumber into rank-ordered CSRs (target ranks strictly > source rank, sorted ascending).
        let mut order = vec![0usize; n_nodes];
        for (orig, &r) in rank.iter().enumerate() {
            order[r as usize] = orig;
        }
        let build_csr = |raw: &[Vec<(u32, Secs)>]| -> (Vec<u32>, Vec<u32>, Vec<Secs>) {
            let total: usize = raw.iter().map(Vec::len).sum();
            let mut off = Vec::with_capacity(n_nodes + 1);
            let mut to = Vec::with_capacity(total);
            let mut w = Vec::with_capacity(total);
            let mut tmp: Vec<(u32, Secs)> = Vec::new();
            off.push(0);
            for (r, &orig) in order.iter().enumerate() {
                tmp.clear();
                for &(nb, wt) in &raw[orig] {
                    let nr = rank[nb as usize];
                    debug_assert!(nr > r as u32);
                    tmp.push((nr, wt));
                }
                tmp.sort_unstable_by_key(|e| e.0);
                for &(nr, wt) in &tmp {
                    to.push(nr);
                    w.push(wt);
                }
                off.push(to.len() as u32);
            }
            (off, to, w)
        };
        let (fwd_off, fwd_to, fwd_w) = build_csr(&raw_up_fwd);
        let (bwd_off, bwd_to, bwd_w) = build_csr(&raw_up_bwd);

        ChGraph { ch_speed, ch_max_walk, fp_hashes, rank, fwd_off, fwd_to, fwd_w, bwd_off, bwd_to, bwd_w }
    }
}

/// Reusable scratch for Lazy Memoized Top-Down CH queries (pooled across queries).
#[derive(Default)]
pub(crate) struct ChWork {
    stamp: u32,
    b_dist: Vec<(Secs, u32)>,
    d_dist: Vec<(Secs, u32)>,
    heap: BinaryHeap<Reverse<(Secs, u32)>>,
    dfs_stack: Vec<(u32, bool)>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_BOUNDS }>,
}

pub(crate) static CH_WORK: kante_core::pool::Pool<ChWork> = kante_core::pool::Pool::new(ChWork::default);

impl ChWork {
    pub(crate) fn init_egress(&mut self, ch: &ChGraph, st: &[u32], egress: &[(StopIdx, Secs)]) {
        let n = ch.rank.len();
        if self.b_dist.len() < n {
            self.b_dist.resize(n, (INF, 0));
            self.d_dist.resize(n, (INF, 0));
        }
        self.stamp = self.stamp.wrapping_add(1);
        if self.stamp == 0 {
            self.b_dist.fill((INF, 0));
            self.d_dist.fill((INF, 0));
            self.stamp = 1;
        }
        let stamp = self.stamp;
        self.heap.clear();
        for &(s, secs) in egress {
            if secs >= 0 {
                if let Some(&orig) = st.get(s as usize) {
                    let r = ch.rank[orig as usize];
                    let e = &mut self.b_dist[r as usize];
                    if e.1 != stamp || secs < e.0 {
                        *e = (secs, stamp);
                        self.heap.push(Reverse((secs, r)));
                    }
                }
            }
        }
        let (bwd_off, bwd_to, bwd_w) = (&ch.bwd_off, &ch.bwd_to, &ch.bwd_w);
        while let Some(Reverse((d, r))) = self.heap.pop() {
            let er = self.b_dist[r as usize];
            if d > er.0 {
                continue;
            }
            let lo = bwd_off[r as usize] as usize;
            let hi = bwd_off[r as usize + 1] as usize;
            for idx in lo..hi {
                let w = bwd_to[idx];
                let nd = d.saturating_add(bwd_w[idx]);
                let ew = &mut self.b_dist[w as usize];
                if ew.1 != stamp || nd < ew.0 {
                    *ew = (nd, stamp);
                    self.heap.push(Reverse((nd, w)));
                }
            }
        }
    }

    /// Exact minimum travel time from `orig_station` to `egress` in the CH graph (O(1) cached, zero heap).
    #[inline]
    pub(crate) fn query(&mut self, ch: &ChGraph, orig_station: u32) -> Secs {
        let r0 = ch.rank[orig_station as usize];
        let stamp = self.stamp;
        let cached = self.d_dist[r0 as usize];
        if cached.1 == stamp {
            return cached.0;
        }
        self.query_slow(ch, r0, stamp)
    }

    #[cold]
    fn query_slow(&mut self, ch: &ChGraph, r0: u32, stamp: u32) -> Secs {
        let (fwd_off, fwd_to, fwd_w) = (&ch.fwd_off, &ch.fwd_to, &ch.fwd_w);
        self.dfs_stack.clear();
        self.dfs_stack.push((r0, false));
        while let Some((u, expanded)) = self.dfs_stack.pop() {
            let ui = u as usize;
            if self.d_dist[ui].1 == stamp {
                continue;
            }
            let lo = fwd_off[ui] as usize;
            let hi = fwd_off[ui + 1] as usize;
            if !expanded {
                let mut any_uncomputed = false;
                for idx in lo..hi {
                    if self.d_dist[fwd_to[idx] as usize].1 != stamp {
                        if !any_uncomputed {
                            self.dfs_stack.push((u, true));
                            any_uncomputed = true;
                        }
                        self.dfs_stack.push((fwd_to[idx], false));
                    }
                }
                if !any_uncomputed {
                    let mut best = if self.b_dist[ui].1 == stamp { self.b_dist[ui].0 } else { INF };
                    for idx in lo..hi {
                        let dw = self.d_dist[fwd_to[idx] as usize].0;
                        if dw < INF {
                            best = best.min(dw.saturating_add(fwd_w[idx]));
                        }
                    }
                    self.d_dist[ui] = (best, stamp);
                }
            } else {
                let mut best = if self.b_dist[ui].1 == stamp { self.b_dist[ui].0 } else { INF };
                for idx in lo..hi {
                    let dw = self.d_dist[fwd_to[idx] as usize].0;
                    if dw < INF {
                        best = best.min(dw.saturating_add(fwd_w[idx]));
                    }
                }
                self.d_dist[ui] = (best, stamp);
            }
        }
        self.d_dist[r0 as usize].0
    }

    pub(crate) fn init_forward_iter(
        &mut self,
        ch: &ChGraph,
        st: &[u32],
        sources: impl IntoIterator<Item = (StopIdx, Secs)>,
    ) {
        let n = ch.rank.len();
        if self.b_dist.len() < n {
            self.b_dist.resize(n, (INF, 0));
            self.d_dist.resize(n, (INF, 0));
        }
        self.stamp = self.stamp.wrapping_add(1);
        if self.stamp == 0 {
            self.b_dist.fill((INF, 0));
            self.d_dist.fill((INF, 0));
            self.stamp = 1;
        }
        let stamp = self.stamp;
        self.heap.clear();
        for (s, secs) in sources {
            if secs >= 0 {
                if let Some(&orig) = st.get(s as usize) {
                    let r = ch.rank[orig as usize];
                    let e = &mut self.b_dist[r as usize];
                    if e.1 != stamp || secs < e.0 {
                        *e = (secs, stamp);
                        self.heap.push(Reverse((secs, r)));
                    }
                }
            }
        }
        let (fwd_off, fwd_to, fwd_w) = (&ch.fwd_off, &ch.fwd_to, &ch.fwd_w);
        while let Some(Reverse((d, r))) = self.heap.pop() {
            let er = self.b_dist[r as usize];
            if d > er.0 {
                continue;
            }
            let lo = fwd_off[r as usize] as usize;
            let hi = fwd_off[r as usize + 1] as usize;
            for idx in lo..hi {
                let w = fwd_to[idx];
                let nd = d.saturating_add(fwd_w[idx]);
                let ew = &mut self.b_dist[w as usize];
                if ew.1 != stamp || nd < ew.0 {
                    *ew = (nd, stamp);
                    self.heap.push(Reverse((nd, w)));
                }
            }
        }
    }

    /// Exact minimum travel time from `access` to `orig_station` in the CH graph (O(1) cached, zero heap).
    #[inline]
    pub(crate) fn query_from_access(&mut self, ch: &ChGraph, orig_station: u32) -> Secs {
        let r0 = ch.rank[orig_station as usize];
        let stamp = self.stamp;
        let cached = self.d_dist[r0 as usize];
        if cached.1 == stamp {
            return cached.0;
        }
        self.query_from_access_slow(ch, r0, stamp)
    }

    #[cold]
    fn query_from_access_slow(&mut self, ch: &ChGraph, r0: u32, stamp: u32) -> Secs {
        let (bwd_off, bwd_to, bwd_w) = (&ch.bwd_off, &ch.bwd_to, &ch.bwd_w);
        self.dfs_stack.clear();
        self.dfs_stack.push((r0, false));
        while let Some((u, expanded)) = self.dfs_stack.pop() {
            let ui = u as usize;
            if self.d_dist[ui].1 == stamp {
                continue;
            }
            let lo = bwd_off[ui] as usize;
            let hi = bwd_off[ui + 1] as usize;
            if !expanded {
                let mut any_uncomputed = false;
                for idx in lo..hi {
                    if self.d_dist[bwd_to[idx] as usize].1 != stamp {
                        if !any_uncomputed {
                            self.dfs_stack.push((u, true));
                            any_uncomputed = true;
                        }
                        self.dfs_stack.push((bwd_to[idx], false));
                    }
                }
                if !any_uncomputed {
                    let mut best = if self.b_dist[ui].1 == stamp { self.b_dist[ui].0 } else { INF };
                    for idx in lo..hi {
                        let dw = self.d_dist[bwd_to[idx] as usize].0;
                        if dw < INF {
                            best = best.min(dw.saturating_add(bwd_w[idx]));
                        }
                    }
                    self.d_dist[ui] = (best, stamp);
                }
            } else {
                let mut best = if self.b_dist[ui].1 == stamp { self.b_dist[ui].0 } else { INF };
                for idx in lo..hi {
                    let dw = self.d_dist[bwd_to[idx] as usize].0;
                    if dw < INF {
                        best = best.min(dw.saturating_add(bwd_w[idx]));
                    }
                }
                self.d_dist[ui] = (best, stamp);
            }
        }
        self.d_dist[r0 as usize].0
    }

    pub(crate) fn finish(&mut self) {
        self.heap.clear();
        self.dfs_stack.clear();
        let bytes = (self.b_dist.capacity() + self.d_dist.capacity()) * std::mem::size_of::<(Secs, u32)>()
            + self.heap.capacity() * std::mem::size_of::<Reverse<(Secs, u32)>>()
            + self.dfs_stack.capacity() * std::mem::size_of::<(u32, bool)>();
        self.kept.set(bytes);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dijkstra_rev(n: usize, rev_off: &[u32], rev_from: &[u32], rev_w: &[Secs], egress: &[(u32, Secs)]) -> Vec<Secs> {
        let mut dist = vec![INF; n];
        let mut heap = BinaryHeap::new();
        for &(v, s) in egress {
            if s < dist[v as usize] {
                dist[v as usize] = s;
                heap.push(Reverse((s, v)));
            }
        }
        while let Some(Reverse((d, x))) = heap.pop() {
            if d > dist[x as usize] {
                continue;
            }
            for e in rev_off[x as usize] as usize..rev_off[x as usize + 1] as usize {
                let u = rev_from[e];
                let nd = d.saturating_add(rev_w[e]);
                if nd < dist[u as usize] {
                    dist[u as usize] = nd;
                    heap.push(Reverse((nd, u)));
                }
            }
        }
        dist
    }

    fn dijkstra_fwd(n: usize, rev_off: &[u32], rev_from: &[u32], rev_w: &[Secs], access: &[(u32, Secs)]) -> Vec<Secs> {
        let mut fwd: Vec<Vec<(u32, Secs)>> = vec![Vec::new(); n];
        for v in 0..n {
            for e in rev_off[v] as usize..rev_off[v + 1] as usize {
                fwd[rev_from[e] as usize].push((v as u32, rev_w[e]));
            }
        }
        let mut dist = vec![INF; n];
        let mut heap = BinaryHeap::new();
        for &(u, s) in access {
            if s < dist[u as usize] {
                dist[u as usize] = s;
                heap.push(Reverse((s, u)));
            }
        }
        while let Some(Reverse((d, x))) = heap.pop() {
            if d > dist[x as usize] {
                continue;
            }
            for &(v, w) in &fwd[x as usize] {
                let nd = d.saturating_add(w);
                if nd < dist[v as usize] {
                    dist[v as usize] = nd;
                    heap.push(Reverse((nd, v)));
                }
            }
        }
        dist
    }

    #[test]
    fn ch_matches_dijkstra_on_random_directed_graphs() {
        let mut rng = 0x1234_5678_9abc_def0u64;
        let mut next = || {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            rng
        };
        for trial in 0..8 {
            let n = 120 + (next() as usize % 150);
            let m = n * 4;
            let mut edges = Vec::with_capacity(m);
            for _ in 0..m {
                let u = (next() as usize % n) as u32;
                let v = (next() as usize % n) as u32;
                if u != v {
                    let w = if next() % 12 == 0 { 0 } else { (next() % 900) as Secs };
                    edges.push((v, u, w));
                }
            }
            edges.sort_unstable();
            edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
            let mut rev_off = vec![0u32; n + 1];
            for &(v, _, _) in &edges {
                rev_off[v as usize + 1] += 1;
            }
            for i in 0..n {
                rev_off[i + 1] += rev_off[i];
            }
            let rev_from: Vec<u32> = edges.iter().map(|e| e.1).collect();
            let rev_w: Vec<Secs> = edges.iter().map(|e| e.2).collect();
            let st: Vec<u32> = (0..n as u32).collect();
            let ch = ChGraph::build(n, &rev_off, &rev_from, &rev_w, &st, &[], CH_SPEED, CH_MAX_WALK);
            let mut work = ChWork::default();
            for q in 0..10 {
                let k = 1 + (next() as usize % 5);
                let egress: Vec<(u32, Secs)> =
                    (0..k).map(|_| ((next() as usize % n) as u32, (next() % 300) as Secs)).collect();
                let truth = dijkstra_rev(n, &rev_off, &rev_from, &rev_w, &egress);
                work.init_egress(&ch, &st, &egress);
                for u in 0..n as u32 {
                    let got = work.query(&ch, u);
                    assert_eq!(got, truth[u as usize], "trial={trial} q={q} u={u}");
                }
                let truth_fwd = dijkstra_fwd(n, &rev_off, &rev_from, &rev_w, &egress);
                work.init_forward_iter(&ch, &st, egress.iter().copied());
                for v in 0..n as u32 {
                    let got = work.query_from_access(&ch, v);
                    assert_eq!(got, truth_fwd[v as usize], "fwd trial={trial} q={q} v={v}");
                }
            }
        }
    }
}
