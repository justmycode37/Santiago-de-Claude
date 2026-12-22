//! Per-station lower bounds on time to destination for target pruning in `plan.rs`.
//! Lazy backward Dijkstra (radix heap) over a minimum-travel-time station graph
//! (scheduled hops, in-seat continuations, cached footpath minimums, and live faster hops).

use crate::{Query, Router, MAX_VIA};
use kante_core::time::Secs;
use kante_core::{Footpaths, LiveView, StopIdx, Timetable, TripIdx};
use rayon::prelude::*;
use std::borrow::Cow;
use std::sync::atomic::{AtomicU64, Ordering};

const INF: Secs = Secs::MAX;
type Node = u32;
const BUDGET_BASE: f64 = 200.0;
const BUDGET_PER_CALL: f64 = 1.0;

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
struct Csr<W> { off: Vec<u32>, from: Vec<Node>, w: Vec<W> }

impl<W: Copy> Csr<W> {
    fn build(n: usize, edges: &[(Node, Node, W)]) -> Self {
        let mut off = vec![0u32; n + 1];
        for &(v, _, _) in edges { off[v as usize + 1] += 1; }
        for i in 0..n { off[i + 1] += off[i]; }
        Csr { off, from: edges.iter().map(|e| e.1).collect(), w: edges.iter().map(|e| e.2).collect() }
    }

    #[inline(always)]
    fn for_each(&self, v: Node, mut f: impl FnMut(Node, W)) {
        let vi = v as usize;
        for e in self.off[vi] as usize..self.off[vi + 1] as usize { f(self.from[e], self.w[e]); }
    }
}

impl Csr<Secs> {
    fn weight(&self, u: Node, v: Node) -> Secs {
        let r = self.off[v as usize] as usize..self.off[v as usize + 1] as usize;
        self.from[r.clone()].binary_search(&u).map_or(INF, |i| self.w[r.start + i])
    }
}

pub(crate) struct Graph { id: u64, st: Vec<Node>, csr: Csr<Secs> }

impl Graph {
    pub(crate) fn new(tt: &Timetable) -> Graph {
        let st: Vec<Node> = tt.stops.iter().map(|s| s.station).collect();
        let mut edges: Vec<(Node, Node, Secs)> = (0..tt.patterns.len())
            .into_par_iter()
            .flat_map_iter(|p| {
                let pat = &tt.patterns[p];
                let n = pat.n_stops as usize;
                let stops = &tt.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + n];
                let mut w = vec![INF; n.saturating_sub(1)];
                for t in 0..pat.n_trips {
                    let row = tt.trip_times(pat.trips_off + t).rel;
                    for i in 0..n.saturating_sub(1) { w[i] = w[i].min((row[2 * i + 2] - row[2 * i].max(row[2 * i + 1])).max(0)); }
                }
                let st = &st;
                (0..n.saturating_sub(1))
                    .filter(move |&i| pat.n_trips > 0 && st[stops[i] as usize] != st[stops[i + 1] as usize])
                    .map(move |i| (st[stops[i + 1] as usize], st[stops[i] as usize], w[i]))
            })
            .collect();
        for c in &tt.continuations {
            let (pa, pb) = (&tt.patterns[tt.trips[c.from as usize].pattern as usize], &tt.patterns[tt.trips[c.to as usize].pattern as usize]);
            if pa.n_stops == 0 || pb.n_stops < 2 { continue; }
            let u = st[tt.pattern_stops[pa.stops_off as usize + pa.n_stops as usize - 1] as usize];
            let v = st[tt.pattern_stops[pb.stops_off as usize] as usize];
            if u != v { edges.push((v, u, 0)); }
        }
        edges.par_sort_unstable();
        edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
        Graph { id: NEXT_ID.fetch_add(1, Ordering::Relaxed), st, csr: Csr::build(tt.stations.len(), &edges) }
    }

    fn nodes(&self) -> usize { self.csr.off.len() - 1 }
    pub(crate) fn prepare(&self, fp: &Footpaths) {
        if fp.off.len() == self.st.len() + 1 { Walks::get(self, fp); }
    }
    pub(crate) fn heap_bytes(&self) -> usize { 4 * (self.st.len() + self.csr.off.len() + self.csr.from.len() + self.csr.w.len()) }
}

#[derive(Clone)]
struct Walks { id: u64, shape: (usize, usize), csr: Csr<(u16, u16)> }

impl Walks {
    fn new(g: &Graph, fp: &Footpaths) -> Walks {
        let n_stops = g.st.len();
        let mut edges: Vec<(Node, Node, (u16, u16))> = Vec::new();
        for s in 0..fp.off.len().saturating_sub(1).min(n_stops) {
            for e in fp.row(s as StopIdx) {
                let t = e.to as usize;
                if t < n_stops && g.st[s] != g.st[t] { edges.push((g.st[t], g.st[s], (e.var_m, e.fix_s))); }
            }
        }
        // Serial sort inside OnceLock init avoids rayon work-stealing deadlock.
        edges.sort_unstable();
        edges.dedup_by(|b, a| {
            let same = a.0 == b.0 && a.1 == b.1;
            if same { a.2 = (a.2 .0.min(b.2 .0), a.2 .1.min(b.2 .1)); }
            same
        });
        Walks { id: g.id, shape: (fp.edges.len(), fp.off.len()), csr: Csr::build(g.nodes(), &edges) }
    }

    fn get<'f>(g: &Graph, fp: &'f Footpaths) -> Cow<'f, Walks> {
        let shape = (fp.edges.len(), fp.off.len());
        match fp.derived.get_or_init(|| Box::new(Walks::new(g, fp))).downcast_ref::<Walks>() {
            Some(w) if w.id == g.id && w.shape == shape => Cow::Borrowed(w),
            _ => Cow::Owned(Walks::new(g, fp)),
        }
    }
}

#[derive(Clone)]
pub(crate) struct LiveFold { id: u64, csr: Csr<Secs> }

impl LiveFold {
    fn new(tt: &Timetable, g: &Graph, live: &dyn LiveView) -> Option<LiveFold> {
        let mut edges: Vec<(Node, Node, Secs)> = Vec::new();
        let listed = live.for_each_trip(&mut |_, t: TripIdx, l| {
            let Some(trip) = tt.trips.get(t as usize) else { return };
            let pat = &tt.patterns[trip.pattern as usize];
            let (n, row) = (pat.n_stops as usize, tt.trip_times(t).rel);
            let stops = &tt.pattern_stops[pat.stops_off as usize..][..n];
            let mut prev: Option<usize> = None;
            for i in 0..n {
                if l.is_stop_skipped(i) { continue; }
                if let Some(p) = prev {
                    let at = (row[2 * p] + l.arr_delay_at(p)).max(row[2 * p + 1] + l.dep_delay_at(p));
                    let h = (row[2 * i] + l.arr_delay_at(i) - at).max(0);
                    let (a, b) = (g.st[stops[p] as usize], g.st[stops[i] as usize]);
                    if a != b && h < g.csr.weight(a, b) { edges.push((b, a, h)); }
                }
                prev = Some(i);
            }
        });
        if !listed { return None; }
        edges.sort_unstable();
        edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
        Some(LiveFold { id: g.id, csr: Csr::build(g.nodes(), &edges) })
    }

    fn get<'l>(tt: &Timetable, g: &Graph, lv: &'l dyn LiveView) -> Option<Cow<'l, LiveFold>> {
        if let Some(slot) = lv.derived() {
            match slot.get_or_init(|| Box::new(LiveFold::new(tt, g, lv))).downcast_ref::<Option<LiveFold>>() {
                Some(Some(f)) if f.id == g.id => return Some(Cow::Borrowed(f)),
                Some(None) => return None,
                _ => {}
            }
        }
        LiveFold::new(tt, g, lv).map(Cow::Owned)
    }
}

struct Radix { last: u32, len: usize, b: [Vec<(u32, Node)>; 33] }

impl Default for Radix {
    fn default() -> Self { Radix { last: 0, len: 0, b: std::array::from_fn(|_| Vec::new()) } }
}

impl Radix {
    fn clear(&mut self) {
        (self.last, self.len) = (0, 0);
        for b in &mut self.b { b.clear(); }
    }
    #[inline]
    fn bucket(&self, k: u32) -> usize { 32 - (k ^ self.last).leading_zeros() as usize }
    #[inline]
    fn push(&mut self, k: u32, v: Node) {
        debug_assert!(k >= self.last);
        let i = self.bucket(k);
        self.b[i].push((k, v));
        self.len += 1;
    }
    fn peek(&mut self) -> Option<u32> {
        if self.len == 0 { return None; }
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
        if reset || self.stamp >= u32::MAX - 2 {
            self.dist.fill((INF, 0));
            self.stamp = 2;
        } else {
            self.stamp += 2;
        }
        self.finish();
        self.stamp
    }
    fn finish(&mut self) {
        self.dist.trim();
        self.heap.clear();
        let bytes = self.dist.heap_bytes() + self.heap.b.iter().map(|v| v.capacity() * std::mem::size_of::<(u32, Node)>()).sum::<usize>();
        self.kept.set(bytes);
    }
}

static WORK: kante_core::pool::Pool<Work> = kante_core::pool::Pool::new(Work::default);

pub(crate) struct TargetBounds<'a> {
    enabled: bool, rt: &'a Router, q: &'a Query<'a>, live: Option<&'a dyn LiveView>, fp: Option<&'a Footpaths>,
    walks: Option<Cow<'a, Walks>>, fold: Option<Cow<'a, LiveFold>>, speed: f32, budget: f64, w: Option<Box<Work>>,
    via_in: Vec<Vec<(Node, Secs)>>, via_out: rustc_hash::FxHashMap<Node, [Secs; MAX_VIA]>,
}

impl<'a> TargetBounds<'a> {
    pub(crate) fn new(rt: &'a Router, q: &'a Query<'a>, live: Option<&'a dyn LiveView>, fp: Option<&'a Footpaths>, speed: f32) -> Self {
        TargetBounds {
            enabled: rt.target_bounds.load(Ordering::Relaxed),
            rt, q, live, fp, walks: None, fold: None, speed, budget: BUDGET_BASE, w: None,
            via_in: Vec::new(), via_out: Default::default(),
        }
    }

    fn start(&mut self) {
        let g = &self.rt.lb_graph;
        if let Some(lv) = self.live {
            let Some(fold) = LiveFold::get(&self.rt.tt, g, lv) else {
                self.enabled = false;
                return;
            };
            self.fold = Some(fold);
        }
        self.walks = self.fp.map(|f| Walks::get(g, f));
        for (j, v) in self.q.via.iter().take(MAX_VIA).enumerate() {
            let ok = |&&(s, secs): &&(u32, Secs)| (s as usize) < g.st.len() && secs >= 0;
            self.via_in.push(v.arrive.iter().filter(ok).map(|&(s, secs)| (g.st[s as usize], secs)).collect());
            for &(s, secs) in v.leave.iter().filter(ok) {
                let e = &mut self.via_out.entry(g.st[s as usize]).or_insert([INF; MAX_VIA])[j];
                *e = (*e).min(secs);
            }
        }
        let n = g.nodes() + MAX_VIA;
        let anchor = self.q.egress.first().and_then(|&(s, _)| g.st.get(s as usize).copied()).unwrap_or(0) as usize;
        let mut w = WORK.take();
        let st = w.start(n, anchor);
        let last = self.q.via.iter().take(MAX_VIA).enumerate().next_back().and_then(|(j, v)| Some(((g.nodes() + j) as Node, v.to_dest?)));
        let srcs = self.q.egress.iter().filter(|&&(s, _)| (s as usize) < g.st.len()).map(|&(s, secs)| (g.st[s as usize], secs)).chain(last);
        for (v, secs) in srcs {
            if secs >= 0 {
                let e = w.dist.get_mut(v, (INF, 0));
                if e.1 < st || secs < e.0 {
                    *e = (secs, st);
                    w.heap.push(secs as u32, v);
                }
            }
        }
        self.w = Some(w);
    }

    #[inline]
    pub(crate) fn prune(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if !self.enabled { return false; }
        self.budget += BUDGET_PER_CALL;
        best != INF && self.prune_slow(s, t, best)
    }

    #[allow(clippy::needless_bool)]
    fn prune_slow(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if self.w.is_none() {
            self.start();
            if !self.enabled { return false; }
        }
        if best as i64 - t as i64 >= INF as i64 { return false; }
        let need = best - t;
        let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return false };
        if self.lb(v, need) < need { return false; }
        #[cfg(feature = "stats")]
        crate::plan::stats::add(19, 1);
        #[cfg(test)]
        PRUNED.fetch_add(1, Ordering::Relaxed);
        true
    }

    fn lb(&mut self, v: Node, need: Secs) -> Secs {
        {
            let w = self.w.as_deref().unwrap();
            let cur_v = w.dist.get(v);
            if cur_v.1 == w.stamp + 1 { return cur_v.0; }
            if w.heap.len == 0 { return INF; }
            if w.heap.last as Secs >= need { return w.heap.last as Secs; }
        }
        let (rt, walks, fold, speed, max_walk) = (self.rt, self.walks.as_deref(), self.fold.as_deref(), self.speed, self.q.max_walk);
        let (via_in, via_out, n) = (&self.via_in, &self.via_out, rt.lb_graph.nodes());
        let w = self.w.as_deref_mut().unwrap();
        let (st, done_st) = (w.stamp, w.stamp + 1);
        #[cfg(feature = "stats")]
        let t0 = std::time::Instant::now();
        let r = loop {
            let Some(k) = w.heap.peek() else { break INF };
            let k = k as Secs;
            if k >= need || self.budget < 0.0 { break k; }
            self.budget -= 1.0;
            let x = w.heap.pop().unwrap().1;
            {
                let ex = w.dist.get_mut(x, (INF, 0));
                if ex.1 == done_st || ex.0 != k { continue; }
                ex.1 = done_st;
            }
            #[cfg(feature = "stats")]
            crate::plan::stats::add(20, 1);
            let mut relax = |u: Node, c: Secs| {
                let nd = k.saturating_add(c);
                if nd == INF { return; }
                let e = w.dist.get_mut(u, (INF, 0));
                if e.1 < st || (e.1 == st && nd < e.0) {
                    *e = (nd, st);
                    w.heap.push(nd as u32, u);
                }
            };
            if via_in.is_empty() {
                for_each_in(rt, fold, walks, speed, max_walk, x, &mut relax);
            } else if let Some(j) = (x as usize).checked_sub(n) {
                for &(u, c) in &via_in[j] { relax(u, c); }
            } else {
                for_each_in(rt, fold, walks, speed, max_walk, x, &mut relax);
                if let Some(ws) = via_out.get(&x) {
                    for (j, &c) in ws.iter().enumerate() {
                        if c != INF { relax((n + j) as Node, c); }
                    }
                }
            }
            if x == v { break k; }
        };
        #[cfg(feature = "stats")]
        crate::plan::stats::add(21, t0.elapsed().as_nanos() as u64);
        r
    }
}

#[inline(always)]
fn for_each_in(rt: &Router, fold: Option<&LiveFold>, walks: Option<&Walks>, speed: f32, max_walk: Secs, x: Node, mut relax: impl FnMut(Node, Secs)) {
    rt.lb_graph.csr.for_each(x, &mut relax);
    if let Some(l) = fold { l.csr.for_each(x, &mut relax); }
    if let Some(wk) = walks {
        wk.csr.for_each(x, |u, (var, fix)| {
            if fix as Secs <= max_walk {
                let c = crate::plan::ceil_walk_secs(var, fix, speed);
                if c <= max_walk { relax(u, c); }
            }
        });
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

#[cfg(test)]
pub(crate) static PRUNED: AtomicU64 = AtomicU64::new(0);
