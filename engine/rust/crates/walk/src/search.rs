//! Shortest-path searches on `Net`: bounded Dijkstra (`one_to_many`, `many_to_many*`)
//! and A* (`route`, `route_between`) over pooled generation-stamped paged scratch.
use crate::{
    net::{Arc, CostTable, Net, NO_NODE},
    WalkCost,
};
use kante_core::*;

pub(crate) struct Heap {
    v: Vec<u64>,
}
impl Heap {
    #[inline]
    fn push(&mut self, key: f32, node: u32) {
        let (x, mut i) = ((key.to_bits() as u64) << 32 | node as u64, self.v.len());
        self.v.push(x);
        while i > 0 {
            let p = (i - 1) / 4;
            if self.v[p] <= x {
                break;
            }
            self.v[i] = self.v[p];
            i = p;
        }
        self.v[i] = x;
    }
    #[inline]
    fn pop(&mut self) -> Option<(f32, u32)> {
        let top = *self.v.first()?;
        let (x, n) = (self.v.pop().unwrap(), self.v.len());
        if n > 0 {
            let mut i = 0;
            while 4 * i + 1 < n {
                let (c0, mut m) = (4 * i + 1, 4 * i + 1);
                for c in c0 + 1..(c0 + 4).min(n) {
                    if self.v[c] < self.v[m] {
                        m = c;
                    }
                }
                if self.v[m] >= x {
                    break;
                }
                self.v[i] = self.v[m];
                i = m;
            }
            self.v[i] = x;
        }
        Some((f32::from_bits((top >> 32) as u32), top as u32))
    }
}

cdef!(usize; S_STAMP = 0, S_DIST = 1, S_VAR = 2, S_FIX = 3, S_PARC = 4, S_PNODE = 5, S_MARK = 6, S_H = 7,
    PAGE = 1 << PAGE_BITS, MAX_PAGES = 2048, KEEP_PAGES = 256, MAX_SOURCES = 1 << 16);
cdef!(u32; SEED_FWD = u32::MAX, SEED_BACK = u32::MAX - 1, PAGE_BITS = 10);
static ZERO: [u32; 8] = [0; 8];

pub(crate) struct Pages {
    dir: Vec<u32>,
    pool: Vec<[u32; 8]>,
    slot_page: Vec<u32>,
    slot_used: Vec<u32>,
    gen: u32,
}
impl Pages {
    fn fit(&mut self, states: usize) {
        let n = states.div_ceil(PAGE);
        if self.dir.len() < n {
            self.dir.resize(n, NO_NODE);
        }
    }
    fn clear(&mut self) {
        for &p in &self.slot_page {
            self.dir[p as usize] = NO_NODE;
        }
        (self.slot_page, self.slot_used, self.pool) = (Vec::new(), Vec::new(), Vec::new());
    }
    fn start(&mut self, gen: u32) {
        if self.slot_page.len() > KEEP_PAGES {
            let (prev, mut dst) = (self.gen, 0usize);
            for src in 0..self.slot_page.len() {
                let p = self.slot_page[src] as usize;
                if self.slot_used[src] == prev {
                    if dst != src {
                        self.pool.copy_within((src << PAGE_BITS)..(src + 1) << PAGE_BITS, dst << PAGE_BITS);
                        (self.slot_page[dst], self.slot_used[dst], self.dir[p]) = (p as u32, prev, dst as u32);
                    }
                    dst += 1;
                } else {
                    self.dir[p] = NO_NODE;
                }
            }
            self.slot_page.truncate(dst);
            self.slot_used.truncate(dst);
            self.pool.truncate(dst << PAGE_BITS);
            let cap = dst.max(KEEP_PAGES) << PAGE_BITS;
            if self.pool.capacity() > cap * 2 {
                self.pool.shrink_to(cap);
            }
        }
        self.gen = gen;
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let slot = self.slot_page.len() as u32;
        self.slot_page.push(p as u32);
        self.slot_used.push(self.gen);
        self.pool.resize(self.pool.len() + PAGE, [0u32; 8]);
        self.dir[p] = slot;
        slot
    }
}
impl std::ops::Index<usize> for Pages {
    type Output = [u32; 8];
    #[inline]
    fn index(&self, i: usize) -> &[u32; 8] {
        let slot = self.dir[i >> PAGE_BITS];
        if slot == NO_NODE {
            &ZERO
        } else {
            &self.pool[(slot as usize) << PAGE_BITS | (i & (PAGE - 1))]
        }
    }
}
impl std::ops::IndexMut<usize> for Pages {
    #[inline]
    fn index_mut(&mut self, i: usize) -> &mut [u32; 8] {
        let p = i >> PAGE_BITS;
        let slot = if self.dir[p] == NO_NODE { self.alloc_page(p) } else { self.dir[p] };
        self.slot_used[slot as usize] = self.gen;
        &mut self.pool[(slot as usize) << PAGE_BITS | (i & (PAGE - 1))]
    }
}

struct Scratch {
    net: u64,
    gen: u32,
    st: Pages,
    heap: Heap,
    table: CostTable,
    table_for: Option<(WalkProfile, bool)>,
    targets: Vec<[u32; 4]>,
}
impl Scratch {
    fn begin(&mut self, net: &Net, profile: &WalkProfile, walked: bool) {
        if self.net != net.id {
            self.st.clear();
            (self.gen, self.net) = (0, net.id);
        }
        self.st.fit(net.n as usize);
        if self.gen >= u32::MAX - 2 || self.st.slot_page.len() > MAX_PAGES {
            self.st.clear();
            self.gen = 0;
        }
        self.gen += 1;
        self.st.start(self.gen);
        self.heap.v.clear();
        if self.table_for != Some((*profile, walked)) {
            self.table.fill_mode(profile, walked);
            self.table_for = Some((*profile, walked));
        }
    }
}

static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(|| Scratch {
    net: u64::MAX,
    gen: 0,
    st: Pages { dir: Vec::new(), pool: Vec::new(), slot_page: Vec::new(), slot_used: Vec::new(), gen: 0 },
    heap: Heap { v: Vec::new() },
    table: CostTable::new(),
    table_for: None,
    targets: Vec::new(),
});

fn bound_slack(p: &WalkProfile) -> f32 {
    if p.wheelchair {
        2.0
    } else if p.stairs == StairsPref::Avoid {
        1.5
    } else {
        1.3
    }
}
fn search_bound(froms: &[(Snap, f32, f32)], profile: &WalkProfile, max_time_s: f32, walked: bool) -> f32 {
    let speed = profile.speed_mps.max(0.05);
    max_time_s * if walked { 1.0 } else { bound_slack(profile) }
        + froms.iter().map(|f| f.1 / speed + f.2).fold(0.0, f32::max)
}
#[inline]
fn same_edge_arc(g: &WalkGraph, net: &Net, f: &Snap, t: &Snap) -> Option<(u32, f32)> {
    if f.edge != t.edge {
        return None;
    }
    let (fs, ft, src) = (f.frac.clamp(0.0, 1.0), t.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge));
    let (arc, scale) = if ft >= fs { (src.fwd, ft - fs) } else { (src.back, fs - ft) };
    (arc != NO_NODE).then_some((arc, scale))
}
#[inline(always)]
fn step_arc(t: &CostTable, a: &Arc, d: f32, turn: f32) -> Option<(f32, f32, f32)> {
    if a.head_block & t.head_mask != 0 {
        return None;
    }
    let (c, sh) = (a.cls as usize, a.share as f32);
    let nd = d + a.len_m * t.gen_m[c] + sh * t.gen_c[c] + turn;
    (!nd.is_nan()).then_some((nd, a.len_m * t.var_m[c], a.len_m * t.fix_m[c] + sh * t.fix_c[c]))
}
#[allow(clippy::too_many_arguments)]
fn seed_with(
    g: &WalkGraph,
    net: &Net,
    s: &mut Scratch,
    from: &Snap,
    h: impl Fn(u32) -> f32,
    h_slot: impl Fn(f32) -> u32,
    turn: impl Fn(bool) -> f32,
    gen0: f32,
    var0: f32,
    tag: u32,
) -> bool {
    if from.edge as usize >= g.edges.len() {
        return false;
    }
    let (f, ea, gen) = (from.frac.clamp(0.0, 1.0), net.edge_arcs(g, from.edge), s.gen);
    for (arc, scale, mark) in [(ea.fwd, 1.0 - f, SEED_FWD), (ea.back, f, SEED_BACK)] {
        if arc == NO_NODE {
            continue;
        }
        let a = &net.arcs[arc as usize];
        if !s.table.through(a) {
            continue;
        }
        let (gc, var, fix) = s.table.arc(a, scale);
        if !gc.is_finite() {
            continue;
        }
        let (gc, var) = (gc + gen0 + turn(mark == SEED_FWD), var + var0);
        let st = &mut s.st[a.head as usize];
        if st[S_STAMP] != gen || gc < f32::from_bits(st[S_DIST]) {
            let hv = h(a.head);
            (st[S_STAMP], st[S_DIST], st[S_VAR], st[S_FIX], st[S_PARC], st[S_PNODE], st[S_H]) =
                (gen, gc.to_bits(), var.to_bits(), fix.to_bits(), tag, mark, h_slot(hv));
            s.heap.push(gc + hv, a.head);
        }
    }
    true
}

pub(crate) fn one_to_many(
    g: &WalkGraph,
    net: &Net,
    from: &Snap,
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<Option<WalkCost>> {
    many_to_many(g, net, &[(*from, 0.0, 0.0)], targets, profile, max_time_s)
}
pub(crate) fn many_to_many(
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<Option<WalkCost>> {
    let speed = profile.speed_mps.max(0.05);
    many_to_many_raw(g, net, froms, targets, profile, max_time_s)
        .into_iter()
        .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_time_s + 1e-3).map(|r| r.1))
        .collect()
}
pub(crate) fn many_to_many_raw(
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    many_to_many_mode(g, net, froms, targets, profile, max_time_s, false)
}
pub(crate) fn many_to_many_mode(
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    let mut out = vec![None; targets.len()];
    if targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 || froms.len() >= MAX_SOURCES {
        return out;
    }
    SCRATCH.with(|s| {
        s.begin(net, profile, walked);
        let (speed, gen, mut any) = (profile.speed_mps.max(0.05), s.gen, false);
        for (i, (f, var0, pen)) in froms.iter().enumerate() {
            any |=
                seed_with(g, net, s, f, |_| 0.0, |_| i as u32, |_| 0.0, var0 / speed + pen, *var0, NO_NODE - i as u32);
        }
        if !any {
            return;
        }
        let (bound, mut tends, mut remaining) =
            (search_bound(froms, profile, max_time_s, walked), std::mem::take(&mut s.targets), 0u32);
        tends.clear();
        for t in targets {
            let mut te = if (t.edge as usize) < g.edges.len() {
                let ea = net.edge_arcs(g, t.edge);
                [ea.ia, ea.ib, ea.fwd, ea.back]
            } else {
                [NO_NODE; 4]
            };
            for k in 0..2 {
                let (node, arc) = (te[k], &mut te[k + 2]);
                if *arc != NO_NODE
                    && (!s.table.usable[net.arcs[*arc as usize].cls as usize]
                        || net.arcs[*arc as usize].head_block & s.table.dir_mask != 0)
                {
                    *arc = NO_NODE;
                }
                if *arc != NO_NODE && s.st[node as usize][S_MARK] != gen {
                    (s.st[node as usize][S_MARK], remaining) = (gen, remaining + 1);
                }
            }
            tends.push(te);
        }
        let (t, st, heap) = (&s.table, &mut s.st, &mut s.heap);
        while let Some((d, u)) = heap.pop() {
            let su = st[u as usize];
            if d > f32::from_bits(su[S_DIST]) {
                continue;
            }
            if d > bound || remaining == 0 {
                break;
            }
            if st[u as usize][S_MARK] == gen {
                (st[u as usize][S_MARK], remaining) = (0, remaining - 1);
            }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            for a in &net.arcs[net.out(u)] {
                let Some((nd, dvar, dfix)) = step_arc(t, a, d, 0.0) else { continue };
                if nd > bound {
                    continue;
                }
                let sv = &mut st[a.head as usize];
                if sv[S_STAMP] != gen || nd < f32::from_bits(sv[S_DIST]) {
                    (sv[S_STAMP], sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_H]) =
                        (gen, nd.to_bits(), (var + dvar).to_bits(), (fix + dfix).to_bits(), su[S_H]);
                    heap.push(nd, a.head);
                }
            }
        }
        for (i, (tg, &[ia, ib, fwd, back])) in targets.iter().zip(&tends).enumerate() {
            if ia == NO_NODE {
                continue;
            }
            let (ft, mut best) = (tg.frac.clamp(0.0, 1.0), (f32::INFINITY, 0f32, 0f32, 0usize));
            for (arc, node, scale) in [(fwd, ia, ft), (back, ib, 1.0 - ft)] {
                if arc == NO_NODE {
                    continue;
                }
                let (gc, var, fix) = t.arc(&net.arcs[arc as usize], scale);
                if !gc.is_finite() {
                    continue;
                }
                let sn = &st[node as usize];
                let d = f32::from_bits(sn[S_DIST]);
                if sn[S_STAMP] == gen && d <= bound && d + gc < best.0 {
                    best = (d + gc, f32::from_bits(sn[S_VAR]) + var, f32::from_bits(sn[S_FIX]) + fix, sn[S_H] as usize);
                }
            }
            for (k, (from, var0, pen)) in froms.iter().enumerate() {
                if let Some((arc, scale)) = same_edge_arc(g, net, from, tg) {
                    let (gc, var, fix) = t.arc(&net.arcs[arc as usize], scale);
                    if gc + var0 / speed + pen < best.0 {
                        best = (gc + var0 / speed + pen, var + var0, fix, k);
                    }
                }
            }
            if best.0.is_finite() {
                out[i] = Some((best.3, WalkCost { var_m: best.1, fix_s: best.2 }, best.0));
            }
        }
        s.targets = tends;
    });
    out
}

#[derive(Clone, Copy, Debug)]
pub(crate) struct Leg {
    pub edge: u32,
    pub f0: f32,
    pub f1: f32,
    pub cls: u8,
    pub len_m: f32,
    pub var_m: f32,
    pub fix_s: f32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Heading {
    pub at: LatLon,
    pub deg: f32,
}
cdef!(pub f32; TURN_BACK_S = 60.0, TURN_BACK_NEAR_M = 25.0, TURN_BACK_FROM_DEG = 100.0, TURN_BACK_FULL_DEG = 145.0);

#[derive(Clone, Copy)]
struct TurnFrame {
    frame: LocalFrame,
    ux: f32,
    uy: f32,
}
impl TurnFrame {
    fn new(h: &Heading) -> Option<TurnFrame> {
        h.deg.is_finite().then(|| TurnFrame {
            frame: LocalFrame::new(h.at),
            ux: h.deg.to_radians().sin(),
            uy: h.deg.to_radians().cos(),
        })
    }
    #[inline]
    fn place(&self, lat: i32, lon: i32) -> (f32, f32) {
        let (dx, dy) = self.frame.xy32(LatLon { lat, lon });
        (dx * self.ux + dy * self.uy, dx * dx + dy * dy)
    }
    #[inline]
    fn near(p: (f32, f32)) -> bool {
        p.1 < TURN_BACK_NEAR_M * TURN_BACK_NEAR_M
    }
    #[inline]
    fn cost(tail: (f32, f32), head: (f32, f32)) -> f32 {
        if !Self::near(tail) || Self::near(head) {
            return 0.0;
        }
        let (c0, c1) = (TURN_BACK_FROM_DEG.to_radians().cos(), TURN_BACK_FULL_DEG.to_radians().cos());
        TURN_BACK_S * ((c0 - head.0 / head.1.sqrt()) / (c0 - c1)).clamp(0.0, 1.0)
    }
}

pub(crate) fn route(g: &WalkGraph, net: &Net, from: &Snap, to: &Snap, profile: &WalkProfile) -> Option<Vec<Leg>> {
    route_between(g, net, &[(*from, 0.0, 0.0)], &[(*to, 0.0, 0.0)], profile, false, None).map(|r| r.2)
}
pub(crate) fn route_between(
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    tos: &[(Snap, f32, f32)],
    profile: &WalkProfile,
    walked: bool,
    heading: Option<&Heading>,
) -> Option<(usize, usize, Vec<Leg>, f32)> {
    debug_assert!(!profile.backwards, "routes run in the direction of travel");
    let profile = &WalkProfile { backwards: false, ..*profile };
    let froms: Vec<_> =
        froms.iter().enumerate().filter(|(_, f)| (f.0.edge as usize) < g.edges.len()).take(MAX_SOURCES).collect();
    let tos: Vec<_> = tos.iter().enumerate().filter(|(_, t)| (t.0.edge as usize) < g.edges.len()).collect();
    if tos.is_empty() || froms.is_empty() {
        return None;
    }
    SCRATCH.with(|s| {
        s.begin(net, profile, walked);
        let ((gen, speed), frame) =
            ((s.gen, profile.speed_mps.max(0.05)), if walked { None } else { heading.and_then(TurnFrame::new) });
        let off = |f: &(Snap, f32, f32)| f.1 / speed + f.2;
        let place = |f: &TurnFrame, node: u32| {
            let p = g.nodes[net.orig_node(node) as usize];
            f.place(p.lat, p.lon)
        };
        let turn_along = |from: &Snap, toward: f32| -> f32 {
            let Some(fr) = frame.as_ref() else { return 0.0 };
            let (f0, toward, step) = (
                from.frac.clamp(0.0, 1.0),
                toward.clamp(0.0, 1.0),
                (TURN_BACK_NEAR_M + from.dist_m + 5.0) / g.edge_len_m(from.edge).max(0.1),
            );
            let p = crate::path::point_on_edge(
                g,
                from.edge,
                if (toward - f0).abs() <= step { toward } else { f0 + step.copysign(toward - f0) },
            );
            TurnFrame::cost((0.0, 0.0), fr.place(p.lat, p.lon))
        };
        let rate = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let (n0, slack) = (net.lift_from, net.lift_slack_m + 1.0);
        let (rate_l, save) = if profile.lifts {
            (rate.min(LIFT_S / slack), net.lift_reach_m.iter().map(|r| (rate * r - LIFT_S).max(0.0)).sum::<f32>())
        } else {
            (rate, 0.0)
        };
        let m = LocalFrame::new(g.nodes[g.edges[tos[0].1 .0.edge as usize].a as usize]);
        let ((kx, ky), tpos) = (
            (m.kx as f32, m.ky as f32),
            tos.iter().map(|(_, t)| crate::path::point_on_edge(g, t.0.edge, t.0.frac)).collect::<Vec<_>>(),
        );
        let dist_to = |node: u32, init: f32, fold: fn(f32, f32) -> f32| {
            let p = &g.nodes[net.orig_node(node) as usize];
            tpos.iter()
                .map(|tp| ((p.lon - tp.lon) as f32 * kx).powi(2) + ((p.lat - tp.lat) as f32 * ky).powi(2))
                .fold(init, fold)
                .sqrt()
        };
        let h = |node: u32| -> f32 {
            let d = dist_to(node, f32::INFINITY, f32::min);
            let d = if node >= n0 { (d - slack).max(0.0) } else { d };
            (rate_l * d).max(rate * d - save)
        };
        let mut fins = Vec::new();
        for (k, (_, t)) in tos.iter().enumerate() {
            let ((ft, dst), tp) = (
                (t.0.frac.clamp(0.0, 1.0), net.edge_arcs(g, t.0.edge)),
                frame.as_ref().map(|f| f.place(tpos[k].lat, tpos[k].lon)),
            );
            for (arc, node, scale, fwd) in [(dst.fwd, dst.ia, ft, true), (dst.back, dst.ib, 1.0 - ft, false)] {
                if arc == NO_NODE {
                    continue;
                }
                let turn = frame.as_ref().zip(tp).map_or(0.0, |(f, tp)| TurnFrame::cost(place(f, node), tp));
                let c = s.table.arc(&net.arcs[arc as usize], scale).0 + off(t) + turn;
                if c.is_finite() {
                    fins.push((node, k, c, fwd));
                }
            }
        }
        for f in &fins {
            s.st[f.0 as usize][S_MARK] = gen;
        }
        let mut best = (f32::INFINITY, 0u8, 0usize, 0usize, NO_NODE);
        for &(i, f) in &froms {
            for (k, (_, t)) in tos.iter().enumerate() {
                if let Some((arc, scale)) = same_edge_arc(g, net, &f.0, &t.0) {
                    let gc = s.table.arc(&net.arcs[arc as usize], scale).0;
                    let c = gc + off(f) + off(t) + turn_along(&f.0, t.0.frac.clamp(0.0, 1.0));
                    if gc.is_finite() && c < best.0 {
                        best = (c, 0, i, k, NO_NODE);
                    }
                }
            }
        }
        let (mut any, mut cap) = (false, 0f32);
        for &(i, f) in &froms {
            any |= seed_with(
                g,
                net,
                s,
                &f.0,
                h,
                f32::to_bits,
                |fwd| turn_along(&f.0, if fwd { 1.0 } else { 0.0 }),
                off(f),
                f.1,
                NO_NODE - i as u32,
            );
            let src = net.edge_arcs(g, f.0.edge);
            let far = rate * dist_to(src.ia, 0.0, f32::max).max(dist_to(src.ib, 0.0, f32::max));
            cap = cap.max(far * 4.0 + 1800.0 + off(f) + if frame.is_some() { TURN_BACK_S } else { 0.0 });
        }
        if !any && !best.0.is_finite() {
            return None;
        }
        let (t, st, heap) = (&s.table, &mut s.st, &mut s.heap);
        while let Some((key, u)) = heap.pop() {
            if key >= best.0 || key > cap {
                break;
            }
            let su = st[u as usize];
            let d = f32::from_bits(su[S_DIST]);
            if key > d + f32::from_bits(su[S_H]) {
                continue;
            }
            if su[S_MARK] == gen {
                for &(node, k, c, fwd) in &fins {
                    if node == u && d + c < best.0 {
                        best = (d + c, if fwd { 1 } else { 2 }, 0, k, u);
                    }
                }
            }
            let ((var, fix, r), from_here) = (
                (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]), net.out(u)),
                frame.as_ref().map(|f| (f, place(f, u))).filter(|(_, p)| TurnFrame::near(*p)),
            );
            for (i, a) in net.arcs[r.clone()].iter().enumerate() {
                let turn = from_here.map_or(0.0, |(f, p)| TurnFrame::cost(p, place(f, a.head)));
                let Some((nd, dvar, dfix)) = step_arc(t, a, d, turn) else { continue };
                if nd >= best.0 {
                    continue;
                }
                let sv = &mut st[a.head as usize];
                let fresh = sv[S_STAMP] != gen;
                if fresh || nd < f32::from_bits(sv[S_DIST]) {
                    if fresh {
                        (sv[S_STAMP], sv[S_H]) = (gen, h(a.head).to_bits());
                    }
                    (sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_PARC], sv[S_PNODE]) =
                        (nd.to_bits(), (var + dvar).to_bits(), (fix + dfix).to_bits(), (r.start + i) as u32, u);
                    heap.push(nd + f32::from_bits(sv[S_H]), a.head);
                }
            }
        }
        if !best.0.is_finite() {
            return None;
        }
        let leg_of = |arc: &Arc, f0: f32, f1: f32| -> Leg {
            let ((_, var_m, fix_s), len_m) = (t.arc(arc, (f1 - f0).abs()), arc.len_m * (f1 - f0).abs());
            Leg { edge: arc.edge(), f0, f1, cls: arc.cls, len_m, var_m, fix_s }
        };
        let (target, to) = (tos[best.3].0, &tos[best.3].1 .0);
        let (ft, dst, mut legs) = (to.frac.clamp(0.0, 1.0), net.edge_arcs(g, to.edge), Vec::new());
        if best.1 == 0 {
            let f = &froms.iter().find(|(i, _)| *i == best.2).unwrap().1 .0;
            let (fs, src) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge));
            legs.push(leg_of(&net.arcs[(if ft >= fs { src.fwd } else { src.back }) as usize], fs, ft));
            return Some((best.2, target, legs, best.0));
        }
        let (tarc, tf0) = if best.1 == 1 { (dst.fwd, 0.0) } else { (dst.back, 1.0) };
        legs.push(leg_of(&net.arcs[tarc as usize], tf0, ft));
        let (mut state, mut guard) = (best.4, 0usize);
        let source = loop {
            let (parc, pnode) = (st[state as usize][S_PARC], st[state as usize][S_PNODE]);
            if parc > NO_NODE - MAX_SOURCES as u32 {
                let i = (NO_NODE - parc) as usize;
                let f = &froms.iter().find(|(k, _)| *k == i).unwrap().1 .0;
                let (fs, src) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge));
                let (sarc, sf1) = if pnode == SEED_FWD { (src.fwd, 1.0) } else { (src.back, 0.0) };
                legs.push(leg_of(&net.arcs[sarc as usize], fs, sf1));
                break i;
            }
            let arc = &net.arcs[parc as usize];
            let (f0, f1) = if arc.rev() { (1.0, 0.0) } else { (0.0, 1.0) };
            legs.push(leg_of(arc, f0, f1));
            (state, guard) = (pnode, guard + 1);
            if guard > net.n as usize {
                return None;
            }
        };
        legs.reverse();
        if legs.len() > 1 && (legs[legs.len() - 1].f0 - legs[legs.len() - 1].f1).abs() <= 1e-6 {
            legs.pop();
        }
        if legs.len() > 1 && (legs[0].f0 - legs[0].f1).abs() <= 1e-6 {
            legs.remove(0);
        }
        Some((source, target, legs, best.0))
    })
}

#[cfg(test)]
mod tests {
    use crate::*;
    use kante_core::*;
    use std::sync::Arc;

    const NORMAL: WalkProfile = WalkProfile::normal(1.3);
    const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);

    fn pt(x: f32, y: f32) -> LatLon {
        LatLon::from_xy(x, y)
    }

    struct Gb {
        g: WalkGraph,
    }
    impl Gb {
        fn new() -> Self {
            Gb { g: WalkGraph { names: [""].into_iter().collect(), ..Default::default() } }
        }
        fn node(&mut self, x: f32, y: f32) -> u32 {
            let id = self.g.nodes.len() as u32;
            self.g.nodes.push(pt(x, y));
            self.g.node_flags.push(0);
            id
        }
        fn nflag(&mut self, n: u32, f: u8) {
            self.g.node_flags[n as usize] |= f;
        }
        #[allow(clippy::too_many_arguments)]
        fn edge(&mut self, a: u32, b: u32, kind: EdgeKind, la: Level2, lb: Level2, flags: u16, steps: u8) -> u32 {
            let (pa, pb) = (self.g.nodes[a as usize], self.g.nodes[b as usize]);
            let geom_off = self.g.geom.len() as u32;
            self.g.geom.push(pa);
            self.g.geom.push(pb);
            let len_dm = (pa.dist_m(&pb) * 10.0).round().max(1.0) as u32;
            let (packed, ov) = WalkEdge::pack_len_dm(len_dm);
            let id = self.g.edges.len() as u32;
            if let Some(dm) = ov {
                self.g.long_edge_len_dm.push([id, dm]);
            }
            self.g.edges.push(WalkEdge {
                a,
                b,
                geom_off,
                name: 0,
                flags,
                len_dm: packed,
                kind,
                level_a: la,
                level_b: lb,
                steps,
            });
            self.g.edge_way.push(0);
            id
        }
        fn build(self) -> WalkRouter {
            WalkRouter::new(Arc::new(self.g))
        }
    }

    #[test]
    fn snapping_routing_step_free_lifts_and_barriers() {
        let mut b = Gb::new();
        let n0 = b.node(0.0, 0.0);
        let n1 = b.node(100.0, 0.0);
        let n2 = b.node(200.0, 0.0);
        let n3 = b.node(100.0, 80.0);
        let n4 = b.node(200.0, 80.0);
        let e0 = b.edge(n0, n1, EdgeKind::Footway, 0, 0, 0, 0);
        let _stairs = b.edge(n1, n2, EdgeKind::Steps, 0, 2, EF_UP_AB, 20);
        let _detour1 = b.edge(n1, n3, EdgeKind::Footway, 0, 0, 0, 0);
        let _lift = b.edge(n3, n4, EdgeKind::Lift, 0, 2, 0, 0);
        let e_end = b.edge(n4, n2, EdgeKind::Footway, 2, 2, 0, 0);
        let r = b.build();

        let s0 = r.snap(pt(5.0, 2.0), &SnapOptions::default()).unwrap();
        let s2 = r.snap(pt(200.0, 40.0), &SnapOptions::default()).unwrap();
        assert_eq!((s0.edge, s2.edge), (e0, e_end));

        let p_norm = r.route(&r.snap_at(e0, 0.0), &r.snap_at(e_end, 1.0), &NORMAL).unwrap();
        assert_eq!((p_norm.stairs_up, p_norm.lifts), (20, 0));
        assert!((p_norm.dist_m - 200.0).abs() < 2.0);
        assert!(p_norm.geometry.len() >= 3);

        let p_sf = r.route(&r.snap_at(e0, 0.0), &r.snap_at(e_end, 1.0), &STEP_FREE).unwrap();
        assert_eq!((p_sf.stairs_up, p_sf.lifts), (0, 1));
        assert!(p_sf.cost.fix_s >= LIFT_S - 0.1);

        let costs = r.one_to_many(&r.snap_at(e0, 0.0), &[r.snap_at(e_end, 1.0)], &NORMAL, 600.0);
        assert!((costs[0].unwrap().secs(NORMAL.speed_mps) - p_norm.cost.secs(NORMAL.speed_mps)).abs() < 0.2);

        // Wheelchair barrier on node blocks step-free routing.
        let mut b2 = Gb::new();
        let a = b2.node(0.0, 0.0);
        let mid = b2.node(50.0, 0.0);
        let c = b2.node(100.0, 0.0);
        b2.nflag(mid, NF_NO_WHEELCHAIR);
        let ea = b2.edge(a, mid, EdgeKind::Footway, 0, 0, 0, 0);
        let eb = b2.edge(mid, c, EdgeKind::Footway, 0, 0, 0, 0);
        let r2 = b2.build();
        assert!(r2.route(&r2.snap_at(ea, 0.0), &r2.snap_at(eb, 1.0), &NORMAL).is_some());
        assert!(r2.route(&r2.snap_at(ea, 0.0), &r2.snap_at(eb, 1.0), &STEP_FREE).is_none());
    }

    #[test]
    fn heading_backwards_and_index_roundtrip() {
        let mut b = Gb::new();
        let n0 = b.node(0.0, 0.0);
        let n1 = b.node(100.0, 0.0);
        let n2 = b.node(-100.0, 0.0);
        let e_east = b.edge(n0, n1, EdgeKind::Footway, 0, 0, EF_ONEWAY_AB, 0);
        let e_west = b.edge(n0, n2, EdgeKind::Footway, 0, 0, 0, 0);
        let r = b.build();

        // One-way forward vs backwards search.
        let fwd = r.one_to_many(&r.snap_at(e_east, 0.0), &[r.snap_at(e_east, 1.0)], &NORMAL, 300.0);
        let rev = r.one_to_many(&r.snap_at(e_east, 1.0), &[r.snap_at(e_east, 0.0)], &NORMAL, 300.0);
        let back = r.one_to_many(
            &r.snap_at(e_east, 1.0),
            &[r.snap_at(e_east, 0.0)],
            &WalkProfile { backwards: true, ..NORMAL },
            300.0,
        );
        assert!(fwd[0].is_some() && rev[0].is_none() && back[0].is_some());

        // Heading east penalizes turning west.
        let h_east = Heading { at: pt(0.0, 0.0), deg: 90.0 };
        let (_, _, _, s_east) = r
            .route_between_heading(
                &[(r.snap_at(e_east, 0.0), 0.0, 0.0)],
                &[(r.snap_at(e_east, 1.0), 0.0, 0.0)],
                &NORMAL,
                Some(&h_east),
            )
            .unwrap();
        let (_, _, _, s_west) = r
            .route_between_heading(
                &[(r.snap_at(e_west, 0.0), 0.0, 0.0)],
                &[(r.snap_at(e_west, 1.0), 0.0, 0.0)],
                &NORMAL,
                Some(&h_east),
            )
            .unwrap();
        assert!(s_west > s_east + 30.0);

        // WalkIndex serialization & mmap roundtrip.
        let path = std::env::temp_dir().join(format!("kante-walkindex-test-{}.bin", std::process::id()));
        let ix = WalkRouter::index(r.graph());
        io::save(&path, WALKINDEX_SCHEMA, &ix).unwrap();
        let loaded: WalkIndex = io::load(&path, WALKINDEX_SCHEMA).unwrap();
        let r2 = WalkRouter::with_index(r.graph().clone(), loaded).unwrap();
        assert_eq!(
            r2.route(&r2.snap_at(e_east, 0.0), &r2.snap_at(e_east, 1.0), &NORMAL).unwrap().dist_m,
            r.route(&r.snap_at(e_east, 0.0), &r.snap_at(e_east, 1.0), &NORMAL).unwrap().dist_m
        );
        let _ = std::fs::remove_file(&path);
    }
}
