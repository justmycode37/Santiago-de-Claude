//! Per-station lower bounds on time to destination for target pruning in `plan.rs`.
//! Lazy backward Dijkstra (radix heap) over a minimum-travel-time station graph
//! (scheduled hops, in-seat continuations, cached footpath minimums, and live faster hops).
//! With vias the graph is layered as the search is: a node is a station in a layer (vias behind it), then one per via
//! place, so a bound counts the vias still to come and their stays.

use crate::{Query, Router, Via, MAX_RIDES, MAX_VIA};
use kante_core::time::Secs;
use kante_core::{Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx};
use rayon::prelude::*;
use std::borrow::Cow;
use std::sync::atomic::{AtomicU64, Ordering};

const INF: Secs = Secs::MAX;
type Node = u32;
const BUDGET_BASE: f64 = 200.0;
const BUDGET_PER_CALL: f64 = 1.0;

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
struct Csr<W> {
    off: Vec<u32>,
    from: Vec<Node>,
    w: Vec<W>,
}

impl<W: Copy> Csr<W> {
    fn build(n: usize, edges: &[(Node, Node, W)]) -> Self {
        let mut off = vec![0u32; n + 1];
        for &(v, _, _) in edges {
            off[v as usize + 1] += 1;
        }
        for i in 0..n {
            off[i + 1] += off[i];
        }
        Csr { off, from: edges.iter().map(|e| e.1).collect(), w: edges.iter().map(|e| e.2).collect() }
    }

    #[inline(always)]
    fn for_each(&self, v: Node, mut f: impl FnMut(Node, W)) {
        let vi = v as usize;
        for e in self.off[vi] as usize..self.off[vi + 1] as usize {
            f(self.from[e], self.w[e]);
        }
    }
}

impl Csr<Secs> {
    fn weight(&self, u: Node, v: Node) -> Secs {
        let r = self.off[v as usize] as usize..self.off[v as usize + 1] as usize;
        self.from[r.clone()].binary_search(&u).map_or(INF, |i| self.w[r.start + i])
    }
}

/// Precomputed minimum-travel-time station graph and pattern time spans, to skip scanning all trips at startup.
#[derive(Clone)]
pub struct PrecomputedBounds {
    pub csr_off: Vec<u32>,
    pub csr_from: Vec<u32>,
    pub csr_w: Vec<Secs>,
    pub pat_span: Vec<(Secs, Secs)>,
}

/// `stops`: a station's stops; `conts`: the patterns whose trips run on as one of a pattern's.
pub(crate) struct Graph {
    id: u64,
    st: Vec<Node>,
    csr: Csr<Secs>,
    stops: Csr<()>,
    conts: Csr<()>,
}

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
        let mut conts: Vec<(Node, Node, ())> = Vec::new();
        for c in &tt.continuations {
            let (pa, pb) = (
                &tt.patterns[tt.trips[c.from as usize].pattern as usize],
                &tt.patterns[tt.trips[c.to as usize].pattern as usize],
            );
            if pa.n_stops == 0 || pb.n_stops < 2 {
                continue;
            }
            conts.push((tt.trips[c.to as usize].pattern, tt.trips[c.from as usize].pattern, ()));
            let u = st[tt.pattern_stops[pa.stops_off as usize + pa.n_stops as usize - 1] as usize];
            let v = st[tt.pattern_stops[pb.stops_off as usize] as usize];
            if u != v {
                edges.push((v, u, 0));
            }
        }
        edges.par_sort_unstable();
        edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
        conts.sort_unstable();
        conts.dedup();
        let mut stops: Vec<(Node, Node, ())> = st.iter().enumerate().map(|(s, &v)| (v, s as Node, ())).collect();
        stops.sort_unstable();
        Graph {
            id: NEXT_ID.fetch_add(1, Ordering::Relaxed),
            st,
            csr: Csr::build(tt.stations.len(), &edges),
            stops: Csr::build(tt.stations.len(), &stops),
            conts: Csr::build(tt.patterns.len(), &conts),
        }
    }

    pub(crate) fn from_precomputed(tt: &Timetable, csr_off: Vec<u32>, csr_from: Vec<Node>, csr_w: Vec<Secs>) -> Graph {
        let st: Vec<Node> = tt.stops.iter().map(|s| s.station).collect();
        let mut conts: Vec<(Node, Node, ())> = Vec::with_capacity(tt.continuations.len());
        for c in &tt.continuations {
            let (pa, pb) = (
                &tt.patterns[tt.trips[c.from as usize].pattern as usize],
                &tt.patterns[tt.trips[c.to as usize].pattern as usize],
            );
            if pa.n_stops == 0 || pb.n_stops < 2 {
                continue;
            }
            conts.push((tt.trips[c.to as usize].pattern, tt.trips[c.from as usize].pattern, ()));
        }
        conts.sort_unstable();
        conts.dedup();
        // Build station -> stops CSR directly in O(stops) without sorting!
        let n_st = tt.stations.len();
        let mut stop_off = vec![0u32; n_st + 1];
        for &v in &st {
            stop_off[v as usize + 1] += 1;
        }
        for i in 0..n_st {
            stop_off[i + 1] += stop_off[i];
        }
        let mut fill = stop_off.clone();
        let mut stop_from = vec![0u32; st.len()];
        for (s, &v) in st.iter().enumerate() {
            let at = &mut fill[v as usize];
            stop_from[*at as usize] = s as Node;
            *at += 1;
        }
        let n_stops = st.len();
        Graph {
            id: NEXT_ID.fetch_add(1, Ordering::Relaxed),
            st,
            csr: Csr { off: csr_off, from: csr_from, w: csr_w },
            stops: Csr { off: stop_off, from: stop_from, w: vec![(); n_stops] },
            conts: Csr::build(tt.patterns.len(), &conts),
        }
    }

    pub(crate) fn export_csr(&self) -> (Vec<u32>, Vec<Node>, Vec<Secs>) {
        (self.csr.off.clone(), self.csr.from.clone(), self.csr.w.clone())
    }

    fn nodes(&self) -> usize {
        self.csr.off.len() - 1
    }

    /// Modes only restrict boarding. Trace incoming continuations through any number
    /// of patterns, ignoring calendars and times to err on the safe side.
    pub(crate) fn can_arrive(&self, tt: &Timetable, egress: &[(StopIdx, Secs)], modes: u16) -> bool {
        let allowed = |p: PatternIdx| tt.lines[tt.patterns[p as usize].line as usize].mode.bit() & modes != 0;
        let mut incoming = Vec::new();
        for &(s, _) in egress {
            let Some(stop) = tt.stops.get(s as usize) else { continue };
            // A quick positive answer. Check the patterns themselves before ruling a stop out.
            if stop.modes & modes != 0 {
                return true;
            }
            for &(p, _) in tt.stop_patterns(s) {
                if allowed(p) {
                    return true;
                }
                self.conts.for_each(p, |a, ()| incoming.push(a));
            }
        }
        let mut seen = rustc_hash::FxHashSet::default();
        while let Some(p) = incoming.pop() {
            if allowed(p) {
                return true;
            }
            if seen.insert(p) {
                self.conts.for_each(p, |a, ()| incoming.push(a));
            }
        }
        false
    }

    pub(crate) fn prepare(&self, fp: &Footpaths) {
        if fp.off.len() == self.st.len() + 1 {
            Walks::get(self, fp);
        }
    }
    pub(crate) fn heap_bytes(&self) -> usize {
        let own = |c: &Csr<()>| c.off.len() + c.from.len();
        4 * (self.st.len()
            + self.csr.off.len()
            + self.csr.from.len()
            + self.csr.w.len()
            + own(&self.stops)
            + own(&self.conts))
    }
}

#[derive(Clone)]
struct Walks {
    id: u64,
    shape: (usize, usize),
    csr: Csr<(u16, u16)>,
}

impl Walks {
    fn new(g: &Graph, fp: &Footpaths) -> Walks {
        let n_stops = g.st.len();
        let mut edges: Vec<(Node, Node, (u16, u16))> = Vec::new();
        for s in 0..fp.off.len().saturating_sub(1).min(n_stops) {
            for e in fp.row(s as StopIdx) {
                let t = e.to as usize;
                if t < n_stops && g.st[s] != g.st[t] {
                    edges.push((g.st[t], g.st[s], (e.var_m, e.fix_s)));
                }
            }
        }
        // Serial sort inside OnceLock init avoids rayon work-stealing deadlock.
        edges.sort_unstable();
        edges.dedup_by(|b, a| {
            let same = a.0 == b.0 && a.1 == b.1;
            if same {
                a.2 = (a.2 .0.min(b.2 .0), a.2 .1.min(b.2 .1));
            }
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
pub(crate) struct LiveFold {
    id: u64,
    csr: Csr<Secs>,
}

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
                if l.is_stop_skipped(i) {
                    continue;
                }
                if let Some(p) = prev {
                    let at = (row[2 * p] + l.arr_delay_at(p)).max(row[2 * p + 1] + l.dep_delay_at(p));
                    let h = (row[2 * i] + l.arr_delay_at(i) - at).max(0);
                    let (a, b) = (g.st[stops[p] as usize], g.st[stops[i] as usize]);
                    if a != b && h < g.csr.weight(a, b) {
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
        (self.last, self.len) = (0, 0);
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
        let bytes = self.dist.heap_bytes()
            + self.heap.b.iter().map(|v| v.capacity() * std::mem::size_of::<(u32, Node)>()).sum::<usize>();
        self.kept.set(bytes);
    }
}

static WORK: kante_core::pool::Pool<Work> = kante_core::pool::Pool::new(Work::default);

pub(crate) struct TargetBounds<'a> {
    enabled: bool,
    rt: &'a Router,
    q: &'a Query<'a>,
    live: Option<&'a dyn LiveView>,
    fp: Option<&'a Footpaths>,
    walks: Option<Cow<'a, Walks>>,
    fold: Option<Cow<'a, LiveFold>>,
    speed: f32,
    budget: f64,
    w: Option<Box<Work>>,
    via_in: rustc_hash::FxHashMap<Node, Vec<(Node, Secs)>>,
    /// `Some(j)`: bounds to the place of via `j` from its layer, instead of to the destination.
    goal: Option<usize>,
}

impl<'a> TargetBounds<'a> {
    pub(crate) fn new(
        rt: &'a Router,
        q: &'a Query<'a>,
        live: Option<&'a dyn LiveView>,
        fp: Option<&'a Footpaths>,
        speed: f32,
    ) -> Self {
        TargetBounds {
            enabled: rt.target_bounds.load(Ordering::Relaxed),
            rt,
            q,
            live,
            fp,
            walks: None,
            fold: None,
            speed,
            budget: BUDGET_BASE,
            w: None,
            via_in: Default::default(),
            goal: None,
        }
    }

    /// Lower bounds on the time from a stop in layer `j` to the place of via `j` (its walks from `arrive` stops included).
    pub(crate) fn to_via(
        rt: &'a Router,
        q: &'a Query<'a>,
        live: Option<&'a dyn LiveView>,
        fp: Option<&'a Footpaths>,
        speed: f32,
        j: usize,
    ) -> Self {
        let mut b = Self::new(rt, q, live, fp, speed);
        b.goal = Some(j);
        b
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
        let (vias, n) = (&self.q.via[..self.q.via.len().min(MAX_VIA)], g.nodes());
        let (last, places) = ((vias.len() * n) as Node, ((vias.len() + 1) * n) as Node);
        for (j, v) in vias.iter().enumerate() {
            let ok = |&&(s, secs): &&(u32, Secs)| (s as usize) < g.st.len() && secs >= 0;
            let (lay, place, stay) = ((j * n) as Node, places + j as Node, v.stay.max(0));
            if self.goal.is_some_and(|g| g != j) {
                continue;
            }
            // Towards a via's place, only the walks into it: the search stays in the via's layer.
            if self.goal.is_none() {
                for &s in v.stops.iter().filter(|&&s| (s as usize) < g.st.len()) {
                    let u = lay + g.st[s as usize];
                    self.via_in.entry(u + n as Node).or_default().push((u, stay));
                }
                for &(s, secs) in v.leave.iter().filter(ok) {
                    self.via_in
                        .entry(lay + n as Node + g.st[s as usize])
                        .or_default()
                        .push((place, secs.saturating_add(stay)));
                }
            }
            self.via_in
                .entry(place)
                .or_default()
                .extend(v.arrive.iter().filter(ok).map(|&(s, secs)| (lay + g.st[s as usize], secs)));
        }
        let (base, ends) = match self.goal {
            Some(j) => ((j * n) as Node, vias[j].arrive),
            None => (last, self.q.egress),
        };
        let anchor = (base + ends.first().and_then(|&(s, _)| g.st.get(s as usize).copied()).unwrap_or(0)) as usize;
        // As in `plan`: what a via search needs is not kept, so that the pool stays as plain ones left it.
        let mut w = if vias.is_empty() { WORK.take() } else { Box::default() };
        let st = w.start(places as usize + vias.len(), anchor);
        let walk = vias.last().and_then(|v| {
            Some((places + vias.len() as Node - 1, v.to_dest.filter(|&d| d >= 0)?.saturating_add(v.stay.max(0))))
        });
        let (egress, walk) = match self.goal {
            Some(j) => (&[][..], Some((places + j as Node, 0))),
            None => (self.q.egress, walk),
        };
        let srcs = egress
            .iter()
            .filter(|&&(s, _)| (s as usize) < g.st.len())
            .map(|&(s, secs)| (last + g.st[s as usize], secs))
            .chain(walk);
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

    /// Whether stop `s` (in a via search: layer × stops + stop) at `t` cannot reach the destination before `best`.
    #[inline]
    pub(crate) fn prune(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if !self.enabled {
            return false;
        }
        self.budget += BUDGET_PER_CALL;
        best != INF && (best <= t || self.prune_slow(s, t, best))
    }

    #[allow(clippy::needless_bool)]
    fn prune_slow(&mut self, s: StopIdx, t: Secs, best: Secs) -> bool {
        if self.w.is_none() {
            self.start();
            if !self.enabled {
                return false;
            }
        }
        if best as i64 - t as i64 >= INF as i64 {
            return false;
        }
        let need = best - t;
        let (g, mut s, mut base) = (&self.rt.lb_graph, s as usize, 0);
        if !self.q.via.is_empty() {
            (s, base) = (s % g.st.len(), s / g.st.len() * g.nodes());
        }
        let Some(v) = g.st.get(s).map(|v| base as Node + v) else { return false };
        if self.lb(v, need) < need {
            return false;
        }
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
            if cur_v.1 == w.stamp + 1 {
                return cur_v.0;
            }
            if w.heap.len == 0 {
                return INF;
            }
            if w.heap.last as Secs >= need {
                return w.heap.last as Secs;
            }
        }
        let (rt, walks, fold, speed, max_walk) =
            (self.rt, self.walks.as_deref(), self.fold.as_deref(), self.speed, self.q.max_walk);
        let (via_in, n) = (&self.via_in, rt.lb_graph.nodes() as Node);
        let places = (self.q.via.len().min(MAX_VIA) as Node + 1) * n;
        let w = self.w.as_deref_mut().unwrap();
        let (st, done_st) = (w.stamp, w.stamp + 1);
        #[cfg(feature = "stats")]
        let t0 = std::time::Instant::now();
        let r = loop {
            let Some(k) = w.heap.peek() else { break INF };
            let k = k as Secs;
            if k >= need || self.budget < 0.0 {
                break k;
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
            let mut relax = |u: Node, c: Secs| {
                let nd = k.saturating_add(c);
                if nd == INF {
                    return;
                }
                let e = w.dist.get_mut(u, (INF, 0));
                if e.1 < st || (e.1 == st && nd < e.0) {
                    *e = (nd, st);
                    w.heap.push(nd as u32, u);
                }
            };
            if via_in.is_empty() {
                for_each_in(rt, fold, walks, speed, max_walk, x, &mut relax);
            } else {
                if x < places {
                    let at = x % n;
                    for_each_in(rt, fold, walks, speed, max_walk, at, |u, c| relax(x - at + u, c));
                }
                for &(u, c) in via_in.get(&x).into_iter().flatten() {
                    relax(u, c);
                }
            }
            if x == v {
                break k;
            }
        };
        #[cfg(feature = "stats")]
        crate::plan::stats::add(21, t0.elapsed().as_nanos() as u64);
        r
    }
}

#[inline(always)]
fn for_each_in(
    rt: &Router,
    fold: Option<&LiveFold>,
    walks: Option<&Walks>,
    speed: f32,
    max_walk: Secs,
    x: Node,
    mut relax: impl FnMut(Node, Secs),
) {
    rt.lb_graph.csr.for_each(x, &mut relax);
    if let Some(l) = fold {
        l.csr.for_each(x, &mut relax);
    }
    if let Some(wk) = walks {
        wk.csr.for_each(x, |u, (var, fix)| {
            if fix as Secs <= max_walk {
                let c = crate::plan::ceil_walk_secs(var, fix, speed);
                if c <= max_walk {
                    relax(u, c);
                }
            }
        });
    }
}

impl Drop for TargetBounds<'_> {
    fn drop(&mut self) {
        if let Some(mut w) = self.w.take() {
            if self.q.via.is_empty() {
                w.finish();
                WORK.give(w);
            }
        }
    }
}

/// Fewest rides still needed to the destination, per via layer and station: once there, and before boarding there.
/// Days, modes, stop flags and walk limits are left out, so it never counts too many.
pub struct RideBounds(Vec<[u8; 2]>);

const NO_WAY: u8 = u8::MAX;

impl RideBounds {
    pub(crate) fn new(rt: &Router, fp: &Footpaths, egress: &[(StopIdx, Secs)], vias: &[Via]) -> RideBounds {
        let (tt, g, n) = (&rt.tt, &rt.lb_graph, rt.lb_graph.nodes());
        let walks = (fp.off.len() == g.st.len() + 1).then(|| Walks::get(g, fp));
        let at = |s: StopIdx| g.st.get(s as usize).map(|&v| v as usize);
        let mut left = vec![[NO_WAY; 2]; n * (vias.len() + 1)];
        let (mut done, mut trips) = (vec![0u16; tt.patterns.len()], Vec::new());
        for lay in (0..=vias.len()).rev() {
            let (own, next) = left[lay * n..].split_at_mut(n);
            let mut todo: [Vec<Node>; MAX_RIDES + 1] = std::array::from_fn(|_| Vec::new());
            let reach = |own: &mut [[u8; 2]], todo: &mut [Vec<Node>], v: usize, m: u8| {
                if m < own[v][0] && (m as usize) < todo.len() {
                    own[v][0] = m;
                    todo[m as usize].push(v as Node);
                }
            };
            let board = |own: &mut [[u8; 2]], todo: &mut [Vec<Node>], v: usize, m: u8| {
                if m >= own[v][1] {
                    return;
                }
                own[v][1] = m;
                reach(own, todo, v, m);
                if let Some(w) = &walks {
                    w.csr.for_each(v as Node, |u, _| reach(own, todo, u as usize, m));
                }
            };
            match vias.get(lay) {
                None => {
                    for v in egress.iter().filter_map(|e| at(e.0)) {
                        reach(own, &mut todo, v, 0);
                    }
                }
                Some(via) => {
                    for v in via.stops.iter().filter_map(|&s| at(s)) {
                        let [there, boarding] = next[v];
                        board(own, &mut todo, v, boarding);
                        // Without a stay the ride there may be the ride on.
                        reach(
                            own,
                            &mut todo,
                            v,
                            if via.stay <= 0 && boarding != NO_WAY { there.min(boarding - 1) } else { there },
                        );
                    }
                    let on = via.leave.iter().filter_map(|l| at(l.0)).map(|v| next[v][1]).min().unwrap_or(NO_WAY);
                    let on = if lay + 1 == vias.len() && via.to_dest.is_some() { 0 } else { on };
                    for v in via.arrive.iter().filter_map(|a| at(a.0)) {
                        reach(own, &mut todo, v, on);
                    }
                }
            }
            done.fill(0);
            for m in 0..MAX_RIDES {
                while let Some(v) = todo[m].pop() {
                    if own[v as usize][0] as usize != m {
                        continue;
                    }
                    g.stops.for_each(v, |s, ()| trips.extend_from_slice(tt.stop_patterns(s)));
                    while let Some((p, pos)) = trips.pop() {
                        let from = done[p as usize];
                        if pos > from {
                            done[p as usize] = pos;
                            for &s in &tt.pattern_stops(p)[from as usize..pos as usize] {
                                board(own, &mut todo, g.st[s as usize] as usize, m as u8 + 1);
                            }
                        }
                        // Also from its first stop: a trip running on as this one passes it.
                        if from == 0 {
                            g.conts.for_each(p, |a, ()| trips.push((a, tt.patterns[a as usize].n_stops)));
                        }
                    }
                }
            }
        }
        RideBounds(left)
    }

    /// `s`: a stop, as in [`TargetBounds::prune`].
    #[inline]
    pub(crate) fn left(&self, rt: &Router, s: StopIdx, boarding: bool) -> usize {
        let (g, s) = (&rt.lb_graph, s as usize);
        self.0[s / g.st.len() * g.nodes() + g.st[s % g.st.len()] as usize][boarding as usize] as usize
    }
}

#[cfg(test)]
pub(crate) static PRUNED: AtomicU64 = AtomicU64::new(0);
