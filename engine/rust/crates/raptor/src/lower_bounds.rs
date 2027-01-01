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
const BUDGET_BASE: f64 = 8_000.0;
const BUDGET_PER_CALL: f64 = 4.0;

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

/// Precomputed deduped station-level reverse footpath CSR for `fp_normal` (eliminates cold `Walks::new`).
#[derive(Clone)]
pub struct PrecomputedWalks {
    pub off: Vec<u32>,
    pub from: Vec<u32>,
    pub var_m: Vec<u16>,
    pub fix_s: Vec<u16>,
}

/// Precomputed minimum-travel-time station graph, pattern time spans, optional CH, and optional reverse walks.
#[derive(Clone)]
pub struct PrecomputedBounds {
    pub csr_off: Vec<u32>,
    pub csr_from: Vec<u32>,
    pub csr_w: Vec<Secs>,
    pub pat_span: Vec<(Secs, Secs)>,
    pub ch: Option<crate::ch::ChGraph>,
    pub walks: Option<PrecomputedWalks>,
}

/// `stops`: a station's stops; `conts`: the patterns whose trips run on as one of a pattern's.
pub(crate) struct Graph {
    id: u64,
    pub(crate) st: Vec<Node>,
    csr: Csr<Secs>,
    stops: Csr<()>,
    conts: Csr<()>,
    pub(crate) ch: Option<crate::ch::ChGraph>,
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
            ch: None,
        }
    }

    pub(crate) fn from_precomputed(
        tt: &Timetable,
        csr_off: Vec<u32>,
        csr_from: Vec<Node>,
        csr_w: Vec<Secs>,
        ch: Option<crate::ch::ChGraph>,
    ) -> Graph {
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
            ch: ch.filter(|c| c.is_valid() && c.rank.len() == n_st),
        }
    }

    pub(crate) fn conts_of(&self, p: PatternIdx, mut f: impl FnMut(PatternIdx)) {
        self.conts.for_each(p, |a, ()| f(a));
    }

    #[inline(always)]
    pub(crate) fn stops_of(&self, v: Node, mut f: impl FnMut(StopIdx)) {
        self.stops.for_each(v, |s, ()| f(s));
    }

    pub(crate) fn walks<'a>(&self, fp: &'a Footpaths) -> Cow<'a, Walks> {
        Walks::get(self, fp)
    }

    pub(crate) fn export_csr(&self) -> (Vec<u32>, Vec<Node>, Vec<Secs>) {
        (self.csr.off.clone(), self.csr.from.clone(), self.csr.w.clone())
    }

    pub(crate) fn export_ch(&self) -> Option<crate::ch::ChGraph> {
        self.ch.clone()
    }

    pub(crate) fn export_walks(&self, fp: &Footpaths) -> Option<PrecomputedWalks> {
        if fp.off.len() != self.st.len() + 1 {
            return None;
        }
        let w = Walks::new(self, fp);
        let (mut var_m, mut fix_s) = (Vec::with_capacity(w.csr.w.len()), Vec::with_capacity(w.csr.w.len()));
        for &(vm, fs) in &w.csr.w {
            var_m.push(vm);
            fix_s.push(fs);
        }
        Some(PrecomputedWalks { off: w.csr.off, from: w.csr.from, var_m, fix_s })
    }

    pub(crate) fn attach_walks(&self, fp: &Footpaths, pw: PrecomputedWalks) {
        if pw.off.len() != self.nodes() + 1
            || pw.from.len() != pw.var_m.len()
            || pw.from.len() != pw.fix_s.len()
            || pw.off.last().copied().unwrap_or(0) as usize != pw.from.len()
        {
            return;
        }
        let w: Vec<(u16, u16)> = pw.var_m.into_iter().zip(pw.fix_s).collect();
        let walks = Walks {
            id: self.id,
            shape: (fp.edges.len(), fp.off.len()),
            csr: Csr { off: pw.off, from: pw.from, w },
        };
        let _ = fp.derived.get_or_init(|| Box::new(walks));
    }

    pub(crate) fn build_ch(&self, fps: &[&Footpaths]) -> crate::ch::ChGraph {
        crate::ch::ChGraph::build(
            self.nodes(),
            &self.csr.off,
            &self.csr.from,
            &self.csr.w,
            &self.st,
            fps,
            crate::ch::CH_SPEED,
            crate::ch::CH_MAX_WALK,
        )
    }

    pub(crate) fn nodes(&self) -> usize {
        self.csr.off.len() - 1
    }

    /// Mark into `dst_bits` every station `u` that has a footpath in `fp` to any station `v` set in `src_bits`.
    pub(crate) fn expand_reverse_walks(&self, fp: &Footpaths, src_bits: &[u64], dst_bits: &mut [u64]) {
        if fp.off.len() != self.st.len() + 1 {
            return;
        }
        let walks = Walks::get(self, fp);
        for (wi, &word) in src_bits.iter().enumerate() {
            let mut w = word;
            while w != 0 {
                let tz = w.trailing_zeros() as usize;
                w &= w - 1;
                let v = ((wi << 6) | tz) as Node;
                if (v as usize) < self.nodes() {
                    walks.csr.for_each(v, |u, _| {
                        dst_bits[u as usize >> 6] |= 1u64 << (u & 63);
                    });
                }
            }
        }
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
            + self.ch.as_ref().map_or(0, crate::ch::ChGraph::heap_bytes)
    }
}

#[derive(Clone)]
pub(crate) struct Walks {
    id: u64,
    shape: (usize, usize),
    csr: Csr<(u16, u16)>,
}

impl Walks {
    #[inline(always)]
    pub(crate) fn for_each_rev(&self, v: Node, f: impl FnMut(Node, (u16, u16))) {
        self.csr.for_each(v, f);
    }
    fn new(g: &Graph, fp: &Footpaths) -> Walks {
        let (n_stops, n_nodes) = (g.st.len(), g.nodes());
        let lim = fp.off.len().saturating_sub(1).min(n_stops);
        // O(V + E) counting sort into per-target-station buckets, then tiny in-bucket sort+dedup.
        let mut off = vec![0u32; n_nodes + 1];
        for s in 0..lim {
            let su = g.st[s];
            for e in fp.row(s as StopIdx) {
                let t = e.to as usize;
                if t < n_stops {
                    let tv = g.st[t];
                    if su != tv {
                        off[tv as usize + 1] += 1;
                    }
                }
            }
        }
        for i in 0..n_nodes {
            off[i + 1] += off[i];
        }
        let total = off[n_nodes] as usize;
        let mut buf: Vec<(Node, u16, u16)> = vec![(0, 0, 0); total];
        let mut fill = off.clone();
        for s in 0..lim {
            let su = g.st[s];
            for e in fp.row(s as StopIdx) {
                let t = e.to as usize;
                if t < n_stops {
                    let tv = g.st[t];
                    if su != tv {
                        let p = fill[tv as usize] as usize;
                        buf[p] = (su, e.var_m, e.fix_s);
                        fill[tv as usize] = (p + 1) as u32;
                    }
                }
            }
        }
        let mut out_off = Vec::with_capacity(n_nodes + 1);
        let mut from = Vec::with_capacity(total);
        let mut w = Vec::with_capacity(total);
        out_off.push(0u32);
        for v in 0..n_nodes {
            let slice = &mut buf[off[v] as usize..off[v + 1] as usize];
            if slice.len() > 1 {
                slice.sort_unstable_by_key(|x| x.0);
            }
            let mut i = 0;
            while i < slice.len() {
                let (u, mut vm, mut fs) = slice[i];
                i += 1;
                while i < slice.len() && slice[i].0 == u {
                    vm = vm.min(slice[i].1);
                    fs = fs.min(slice[i].2);
                    i += 1;
                }
                from.push(u);
                w.push((vm, fs));
            }
            out_off.push(from.len() as u32);
        }
        Walks {
            id: g.id,
            shape: (fp.edges.len(), fp.off.len()),
            csr: Csr { off: out_off, from, w },
        }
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
    /// Non-cancelled faster hops deduplicated per `(b, a, 2h_bucket)`:
    /// `(min_secs, min_dep_unix, min_arr_unix, max_arr_unix)`.
    normal: Csr<(Secs, i64, i64, i64)>,
    /// All faster hops including cancelled trips (for `onboard` queries only).
    onboard: Csr<Secs>,
}

impl LiveFold {
    fn new(tt: &Timetable, g: &Graph, live: &dyn LiveView) -> Option<LiveFold> {
        let mut raw_norm: Vec<(Node, Node, i64, Secs, i64, i64)> = Vec::new();
        let mut ob_edges: Vec<(Node, Node, Secs)> = Vec::new();
        let listed = live.for_each_trip(&mut |date, t: TripIdx, l| {
            let Some(trip) = tt.trips.get(t as usize) else { return };
            let pat = &tt.patterns[trip.pattern as usize];
            let (n, tt_times) = (pat.n_stops as usize, tt.trip_times(t));
            let (row, start) = (tt_times.rel, tt_times.start);
            let stops = &tt.pattern_stops[pat.stops_off as usize..][..n];
            let mut prev: Option<usize> = None;
            for i in 0..n {
                if l.is_stop_skipped(i) {
                    continue;
                }
                if let Some(p) = prev {
                    let at = (row[2 * p] + l.arr_delay_at(p)).max(row[2 * p + 1] + l.dep_delay_at(p));
                    let arr_i = row[2 * i] + l.arr_delay_at(i);
                    let h = (arr_i - at).max(0);
                    let (a, b) = (g.st[stops[p] as usize], g.st[stops[i] as usize]);
                    if a != b && h < g.csr.weight(a, b) {
                        ob_edges.push((b, a, h));
                        if !l.cancelled {
                            let dep_unix = kante_core::time::to_unix(date, start + at);
                            let arr_unix = kante_core::time::to_unix(date, start + arr_i);
                            raw_norm.push((b, a, arr_unix.div_euclid(7200), h, dep_unix, arr_unix));
                        }
                    }
                }
                prev = Some(i);
            }
        });
        if !listed {
            return None;
        }
        // Merge duplicate hops on the same `(b, a)` within the same 2-hour arrival bucket so
        // `for_each_in` never scans hundreds of identical-edge trips per station.
        raw_norm.sort_unstable_by(|x, y| x.0.cmp(&y.0).then(x.1.cmp(&y.1)).then(x.2.cmp(&y.2)));
        let mut norm_edges: Vec<(Node, Node, (Secs, i64, i64, i64))> = Vec::with_capacity(raw_norm.len());
        let mut i = 0;
        while i < raw_norm.len() {
            let (b, a, buck, mut min_h, mut min_dep, mut min_arr) = raw_norm[i];
            let mut max_arr = min_arr;
            i += 1;
            while i < raw_norm.len() && raw_norm[i].0 == b && raw_norm[i].1 == a && raw_norm[i].2 == buck {
                let (_, _, _, h, dep_u, arr_u) = raw_norm[i];
                min_h = min_h.min(h);
                min_dep = min_dep.min(dep_u);
                min_arr = min_arr.min(arr_u);
                max_arr = max_arr.max(arr_u);
                i += 1;
            }
            norm_edges.push((b, a, (min_h, min_dep, min_arr, max_arr)));
        }
        ob_edges.sort_unstable();
        ob_edges.dedup_by(|b, a| a.0 == b.0 && a.1 == b.1);
        Some(LiveFold {
            id: g.id,
            normal: Csr::build(g.nodes(), &norm_edges),
            onboard: Csr::build(g.nodes(), &ob_edges),
        })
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
    dist: Vec<(Secs, u32)>,
    heap: Radix,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_BOUNDS }>,
}

impl Work {
    fn start(&mut self, n_nodes: usize, _anchor: usize) -> u32 {
        if self.dist.len() < n_nodes {
            self.dist.resize(n_nodes, (INF, 0));
        }
        if self.stamp >= u32::MAX - 2 {
            self.dist.fill((INF, 0));
            self.stamp = 2;
        } else {
            self.stamp += 2;
        }
        self.finish();
        self.stamp
    }
    fn finish(&mut self) {
        self.heap.clear();
        let bytes = self.dist.capacity() * std::mem::size_of::<(Secs, u32)>()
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
    has_via: bool,
    has_live_fold: bool,
    day_start_unix: i64,
    q_min_unix: i64,
    q_max_unix: i64,
    lb_max_unix: i64,
    w: Option<Box<Work>>,
    ch_w: Option<Box<crate::ch::ChWork>>,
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
        let day_start_unix = kante_core::time::service_day_start_unix(q.date);
        let q_min_unix = day_start_unix + q.from as i64;
        let q_max_unix = q.max_arr.map_or(i64::MAX, |m| day_start_unix + m as i64);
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
            has_via: !q.via.is_empty(),
            has_live_fold: false,
            day_start_unix,
            q_min_unix,
            q_max_unix,
            lb_max_unix: i64::MAX,
            w: None,
            ch_w: None,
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

    fn start(&mut self, lb_max_unix: i64) {
        let g = &self.rt.lb_graph;
        if let Some(lv) = self.live {
            let Some(fold) = LiveFold::get(&self.rt.tt, g, lv) else {
                self.enabled = false;
                return;
            };
            self.has_live_fold = !fold.normal.w.is_empty();
            self.fold = Some(fold);
        }
        // Fast O(1)-amortized CH path for static plain non-onboard queries matching the baked CH footpaths.
        if !self.has_via && self.q.onboard.is_none() && !self.has_live_fold {
            if let Some(ch) = g.ch.as_ref().filter(|c| c.matches(self.speed, self.q.max_walk, self.fp)) {
                let mut cw = crate::ch::CH_WORK.take();
                cw.init_egress(ch, &g.st, self.q.egress);
                self.ch_w = Some(cw);
                return;
            }
        }
        self.walks = self.fp.map(|f| Walks::get(g, f));
        let (vias, n) = (&self.q.via[..self.q.via.len().min(MAX_VIA)], g.nodes());
        let places = ((vias.len() + 1) * n) as Node;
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
        self.seed_work(lb_max_unix);
    }

    fn seed_work(&mut self, lb_max_unix: i64) {
        let g = &self.rt.lb_graph;
        let (vias, n) = (&self.q.via[..self.q.via.len().min(MAX_VIA)], g.nodes());
        let (last, places) = ((vias.len() * n) as Node, ((vias.len() + 1) * n) as Node);
        let (base, ends) = match self.goal {
            Some(j) => ((j * n) as Node, vias[j].arrive),
            None => (last, self.q.egress),
        };
        let anchor = (base + ends.first().and_then(|&(s, _)| g.st.get(s as usize).copied()).unwrap_or(0)) as usize;
        // Reuse existing `Work` when reseeding, or take one from the pool (plain queries only).
        let mut w = self.w.take().unwrap_or_else(|| if vias.is_empty() { WORK.take() } else { Box::default() });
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
                let e = &mut w.dist[v as usize];
                if e.1 < st || secs < e.0 {
                    *e = (secs, st);
                    w.heap.push(secs as u32, v);
                }
            }
        }
        self.lb_max_unix = lb_max_unix;
        self.budget = self.budget.max(BUDGET_BASE);
        self.w = Some(w);
    }

    /// Update time window for reusing the same `TargetBounds` across multiple intervals sharing the same egress.
    pub(crate) fn set_time_window(&mut self, from: Secs, max_arr: Option<Secs>) {
        let new_min = self.day_start_unix + from as i64;
        let new_max = max_arr.map_or(i64::MAX, |m| self.day_start_unix + m as i64);
        let need_reseed = self.q.onboard.is_none()
            && self.has_live_fold
            && self.w.is_some()
            && (new_min < self.q_min_unix || new_max > self.lb_max_unix);
        self.q_min_unix = self.q_min_unix.min(new_min);
        self.q_max_unix = new_max;
        if need_reseed {
            let bumped = if new_max == i64::MAX { i64::MAX } else { new_max.saturating_add(7200) };
            self.seed_work(bumped.max(self.lb_max_unix));
        }
    }

    /// Whether this `TargetBounds` can answer static lower bounds via the O(1)-amortized precomputed CH.
    #[inline]
    pub(crate) fn has_fast_ch(&self) -> bool {
        self.enabled
            && !self.has_via
            && self.q.onboard.is_none()
            && self.live.is_none()
            && self.rt.lb_graph.ch.as_ref().is_some_and(|c| c.matches(self.speed, self.q.max_walk, self.fp))
    }

    /// Query admissible lower bound from stop `s` to egress (at most `need`), for heuristic A* ordering.
    #[inline]
    pub(crate) fn lb_val(&mut self, s: StopIdx, need: Secs, best_ref: Secs) -> Secs {
        if !self.enabled {
            return 0;
        }
        if let Some(cw) = self.ch_w.as_deref_mut() {
            let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return 0 };
            return cw.query(self.rt.lb_graph.ch.as_ref().unwrap(), v);
        }
        let cap_u = (self.day_start_unix + best_ref as i64).min(self.q_max_unix);
        if self.w.is_none() {
            let init_max_u = if self.q.onboard.is_none() {
                cap_u.saturating_add(7200).min(self.q_max_unix)
            } else {
                i64::MAX
            };
            self.start(init_max_u);
            if !self.enabled {
                return 0;
            }
            if let Some(cw) = self.ch_w.as_deref_mut() {
                let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return 0 };
                return cw.query(self.rt.lb_graph.ch.as_ref().unwrap(), v);
            }
        } else if self.q.onboard.is_none() && self.has_live_fold && cap_u > self.lb_max_unix {
            let new_max_u = cap_u.saturating_add(7200).min(self.q_max_unix);
            self.seed_work(new_max_u);
        }
        let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return 0 };
        self.lb(v, need)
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
        if let Some(cw) = self.ch_w.as_deref_mut() {
            if best as i64 - t as i64 >= INF as i64 {
                return false;
            }
            let need = best - t;
            let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return false };
            if cw.query(self.rt.lb_graph.ch.as_ref().unwrap(), v) < need {
                return false;
            }
            #[cfg(feature = "stats")]
            crate::plan::stats::add(19, 1);
            #[cfg(test)]
            PRUNED.fetch_add(1, Ordering::Relaxed);
            return true;
        }
        let cap_u = (self.day_start_unix + best as i64).min(self.q_max_unix);
        if self.w.is_none() {
            let init_max_u = if self.q.onboard.is_none() {
                cap_u.saturating_add(7200).min(self.q_max_unix)
            } else {
                i64::MAX
            };
            self.start(init_max_u);
            if !self.enabled {
                return false;
            }
            if let Some(cw) = self.ch_w.as_deref_mut() {
                if best as i64 - t as i64 >= INF as i64 {
                    return false;
                }
                let need = best - t;
                let Some(&v) = self.rt.lb_graph.st.get(s as usize) else { return false };
                if cw.query(self.rt.lb_graph.ch.as_ref().unwrap(), v) < need {
                    return false;
                }
                #[cfg(feature = "stats")]
                crate::plan::stats::add(19, 1);
                #[cfg(test)]
                PRUNED.fetch_add(1, Ordering::Relaxed);
                return true;
            }
        } else if self.q.onboard.is_none() && self.has_live_fold && cap_u > self.lb_max_unix {
            let new_max_u = cap_u.saturating_add(7200).min(self.q_max_unix);
            self.seed_work(new_max_u);
        }
        if best as i64 - t as i64 >= INF as i64 {
            return false;
        }
        let need = best - t;
        let g = &self.rt.lb_graph;
        let v = if !self.has_via {
            let Some(&v) = g.st.get(s as usize) else { return false };
            v
        } else {
            let su = s as usize;
            let (st_i, base) = (su % g.st.len(), su / g.st.len() * g.nodes());
            let Some(&v) = g.st.get(st_i) else { return false };
            base as Node + v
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

    fn lb(&mut self, v: Node, need: Secs) -> Secs {
        {
            let w = self.w.as_deref().unwrap();
            let cur_v = w.dist[v as usize];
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
        let time_range = self.q.onboard.is_none().then_some((self.q_min_unix, self.lb_max_unix));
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
                let ex = &mut w.dist[x as usize];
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
                let e = &mut w.dist[u as usize];
                if e.1 < st || (e.1 == st && nd < e.0) {
                    *e = (nd, st);
                    w.heap.push(nd as u32, u);
                }
            };
            if via_in.is_empty() {
                for_each_in(rt, fold, time_range, k, walks, speed, max_walk, x, &mut relax);
            } else {
                if x < places {
                    let at = x % n;
                    for_each_in(rt, fold, time_range, k, walks, speed, max_walk, at, |u, c| relax(x - at + u, c));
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
#[allow(clippy::too_many_arguments)]
fn for_each_in(
    rt: &Router,
    fold: Option<&LiveFold>,
    time_range: Option<(i64, i64)>,
    k: Secs,
    walks: Option<&Walks>,
    speed: f32,
    max_walk: Secs,
    x: Node,
    mut relax: impl FnMut(Node, Secs),
) {
    rt.lb_graph.csr.for_each(x, &mut relax);
    if let Some(l) = fold {
        match time_range {
            Some((t_min, t_max)) => l.normal.for_each(x, |u, (h, min_dep_u, min_arr_u, max_arr_u)| {
                if max_arr_u >= t_min
                    && min_dep_u <= t_max
                    && (t_max == i64::MAX || min_arr_u + k as i64 <= t_max)
                {
                    relax(u, h);
                }
            }),
            None => l.onboard.for_each(x, &mut relax),
        }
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
        if let Some(mut cw) = self.ch_w.take() {
            cw.finish();
            crate::ch::CH_WORK.give(cw);
        }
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

/// Run backward Dijkstra from `egress` up to `cap`, returning the settled lower bound for every `(stop, acc_s)`
/// in `origins` (`>= cap` means proven unreachable within `cap`). When `early_min` is true, tightens `cap`
/// dynamically to the best `acc_s + lb` found so far so we stop as soon as the global minimum is proven!
#[allow(clippy::too_many_arguments)]
pub(crate) fn bounds_to(
    rt: &Router,
    footpaths: &Footpaths,
    egress: &[(StopIdx, Secs)],
    walk_speed: f32,
    max_walk: Secs,
    live: Option<&dyn LiveView>,
    time_range: Option<(i64, i64)>,
    origins: &[(StopIdx, Secs)],
    mut cap: Secs,
    early_min: bool,
) -> (Secs, Vec<Secs>) {
    if origins.is_empty() || egress.is_empty() || cap <= 0 {
        return (INF, vec![INF; origins.len()]);
    }
    let g = &rt.lb_graph;
    let fold = match live {
        Some(lv) => match LiveFold::get(&rt.tt, g, lv) {
            Some(f) => Some(f),
            None => {
                // Unknown live view without trip enumeration: fall back to safe 0 lower bound.
                let min_acc = origins.iter().map(|&(_, a)| a.max(0)).min().unwrap_or(0);
                return (min_acc, origins.iter().map(|&(_, a)| a.max(0)).collect());
            }
        },
        None => None,
    };
    let fp = (footpaths.off.len() == g.st.len() + 1).then_some(footpaths);
    let speed = if walk_speed.is_finite() && walk_speed > 0.05 { walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    if fold.as_deref().is_none_or(|f| f.normal.w.is_empty()) {
        if let Some(ch) = g.ch.as_ref().filter(|c| c.matches(speed, max_walk, fp)) {
            let mut cw = crate::ch::CH_WORK.take();
            cw.init_egress(ch, &g.st, egress);
            let mut min_total = INF;
            let out: Vec<Secs> = origins
                .iter()
                .map(|&(s, a)| {
                    let Some(&v) = g.st.get(s as usize) else { return INF };
                    let tot = a.max(0).saturating_add(cw.query(ch, v));
                    if tot < min_total {
                        min_total = tot;
                    }
                    tot
                })
                .collect();
            cw.finish();
            crate::ch::CH_WORK.give(cw);
            return (min_total, out);
        }
    }
    let walks = fp.map(|f| Walks::get(g, f));
    let anchor = egress.first().and_then(|&(s, _)| g.st.get(s as usize).copied()).unwrap_or(0) as usize;
    let mut w = WORK.take();
    let st = w.start(g.nodes(), anchor);
    let done_st = st + 1;
    for &(s, secs) in egress {
        if let Some(&v) = g.st.get(s as usize).filter(|_| secs >= 0) {
            let e = &mut w.dist[v as usize];
            if e.1 < st || secs < e.0 {
                *e = (secs, st);
                w.heap.push(secs as u32, v);
            }
        }
    }
    // Map each origin station to its minimum `acc_s` for fast early-min tightening.
    let mut origin_min: rustc_hash::FxHashMap<Node, Secs> = rustc_hash::FxHashMap::default();
    if early_min {
        for &(s, a) in origins {
            if let Some(&v) = g.st.get(s as usize) {
                let entry = origin_min.entry(v).or_insert(INF);
                *entry = (*entry).min(a.max(0));
            }
        }
    }
    let mut min_total = INF;
    while let Some(k) = w.heap.peek() {
        let k = k as Secs;
        if k >= cap {
            break;
        }
        let x = w.heap.pop().unwrap().1;
        {
            let ex = &mut w.dist[x as usize];
            if ex.1 == done_st || ex.0 != k {
                continue;
            }
            ex.1 = done_st;
        }
        if early_min {
            if let Some(&acc) = origin_min.get(&x) {
                let tot = acc.saturating_add(k);
                if tot < min_total {
                    min_total = tot;
                    cap = cap.min(tot);
                }
            }
        }
        let mut relax = |u: Node, c: Secs| {
            let nd = k.saturating_add(c);
            if nd < cap {
                let e = &mut w.dist[u as usize];
                if e.1 < st || (e.1 == st && nd < e.0) {
                    *e = (nd, st);
                    w.heap.push(nd as u32, u);
                }
            }
        };
        for_each_in(rt, fold.as_deref(), time_range, k, walks.as_deref(), speed, max_walk, x, &mut relax);
    }
    let out: Vec<Secs> = origins
        .iter()
        .map(|&(s, a)| {
            let Some(&v) = g.st.get(s as usize) else { return INF };
            let d = w.dist[v as usize];
            let lb = if d.1 == done_st { d.0 } else { cap };
            let tot = a.max(0).saturating_add(lb);
            if !early_min && tot < min_total {
                min_total = tot;
            }
            tot
        })
        .collect();
    w.finish();
    WORK.give(w);
    (min_total, out)
}

/// Exact live-aware interval feasibility check: runs ONE backward Dijkstra from `egress` up to
/// `max_dur_all + 1` over the unified static + window-live graph `[min_ia, max_cap]`, then checks
/// BOTH `acc + lb <= md` (duration) AND `acc + lb <= cap_arr - ia` (arrival) for every interval.
/// Returns `(surviving_interval_indices, surviving_origin_mask)`.
#[allow(clippy::too_many_arguments)]
pub(crate) fn filter_intervals(
    rt: &Router,
    footpaths: &Footpaths,
    egress: &[(StopIdx, Secs)],
    walk_speed: f32,
    max_walk: Secs,
    live: Option<&dyn LiveView>,
    date: kante_core::time::Date,
    origins: &[(StopIdx, Secs)],
    intervals: &[(Secs, Secs, Secs, Option<Secs>)],
) -> (Vec<usize>, Vec<bool>) {
    if origins.is_empty() || egress.is_empty() || intervals.is_empty() {
        return (Vec::new(), vec![false; origins.len()]);
    }
    let max_dur_all = intervals.iter().map(|&(_, _, md, _)| md).max().unwrap_or(-1);
    if max_dur_all < 0 {
        return (Vec::new(), vec![false; origins.len()]);
    }
    if max_dur_all == INF {
        return ((0..intervals.len()).collect(), vec![true; origins.len()]);
    }
    let g = &rt.lb_graph;
    let fold = match live {
        Some(lv) => match LiveFold::get(&rt.tt, g, lv) {
            Some(f) => Some(f),
            None => return ((0..intervals.len()).collect(), vec![true; origins.len()]),
        },
        None => None,
    };
    let fp = (footpaths.off.len() == g.st.len() + 1).then_some(footpaths);
    let speed = if walk_speed.is_finite() && walk_speed > 0.05 { walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    let origin_lbs: Vec<Secs> = if fold.as_deref().is_none_or(|f| f.normal.w.is_empty())
        && g.ch.as_ref().is_some_and(|c| c.matches(speed, max_walk, fp))
    {
        let ch = g.ch.as_ref().unwrap();
        let mut cw = crate::ch::CH_WORK.take();
        cw.init_egress(ch, &g.st, egress);
        let lbs: Vec<Secs> = origins
            .iter()
            .map(|&(s, _)| g.st.get(s as usize).map_or(INF, |&v| cw.query(ch, v)))
            .collect();
        cw.finish();
        crate::ch::CH_WORK.give(cw);
        lbs
    } else {
        let day_start = kante_core::time::service_day_start_unix(date);
        let min_ia_u = day_start + intervals.iter().map(|&(ia, ..)| ia).min().unwrap_or(0) as i64;
        let max_cap_u = if intervals.iter().any(|iv| iv.3.is_none()) {
            i64::MAX
        } else {
            day_start + intervals.iter().filter_map(|iv| iv.3).max().unwrap_or(0) as i64
        };
        let time_range = Some((min_ia_u, max_cap_u));
        let cap = max_dur_all.saturating_add(1);
        let walks = fp.map(|f| Walks::get(g, f));
        let anchor = egress.first().and_then(|&(s, _)| g.st.get(s as usize).copied()).unwrap_or(0) as usize;
        let mut w = WORK.take();
        let st = w.start(g.nodes(), anchor);
        let done_st = st + 1;
        for &(s, secs) in egress {
            if let Some(&v) = g.st.get(s as usize).filter(|_| secs >= 0) {
                let e = &mut w.dist[v as usize];
                if e.1 < st || secs < e.0 {
                    *e = (secs, st);
                    w.heap.push(secs as u32, v);
                }
            }
        }
        while let Some(k) = w.heap.peek() {
            let k = k as Secs;
            if k >= cap {
                break;
            }
            let x = w.heap.pop().unwrap().1;
            {
                let ex = &mut w.dist[x as usize];
                if ex.1 == done_st || ex.0 != k {
                    continue;
                }
                ex.1 = done_st;
            }
            let mut relax = |u: Node, c: Secs| {
                let nd = k.saturating_add(c);
                if nd < cap {
                    let e = &mut w.dist[u as usize];
                    if e.1 < st || (e.1 == st && nd < e.0) {
                        *e = (nd, st);
                        w.heap.push(nd as u32, u);
                    }
                }
            };
            for_each_in(rt, fold.as_deref(), time_range, k, walks.as_deref(), speed, max_walk, x, &mut relax);
        }
        let frontier = if w.heap.len == 0 { INF } else { w.heap.last as Secs };
        let lbs: Vec<Secs> = origins
            .iter()
            .map(|&(s, _)| {
                let Some(&v) = g.st.get(s as usize) else { return INF };
                let d = w.dist[v as usize];
                if d.1 == done_st { d.0 } else { frontier }
            })
            .collect();
        w.finish();
        WORK.give(w);
        lbs
    };
    let mut orig_ok = vec![false; origins.len()];
    let mut kept_ivs = Vec::new();
    for (iv_i, &(ia, _ib, md, cap_arr)) in intervals.iter().enumerate() {
        if md < 0 {
            continue;
        }
        let lim = cap_arr.map_or(md, |c| md.min(c.saturating_sub(ia)));
        let mut any = false;
        for (oi, (&(_, a), &lb)) in origins.iter().zip(&origin_lbs).enumerate() {
            if a.max(0).saturating_add(lb) <= lim {
                any = true;
                orig_ok[oi] = true;
            }
        }
        if any {
            kept_ivs.push(iv_i);
        }
    }
    (kept_ivs, orig_ok)
}
