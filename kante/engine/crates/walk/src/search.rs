//! Shortest-path searches on `Net`: bounded Dijkstra (`many_to_many*`, `hours_within`)
//! and A* (`route`, `route_between`) over pooled generation-stamped paged scratch.

use crate::net::{Arc, CostTable, Net, NO_NODE};
use crate::WalkCost;
use kante_core::*;

pub(crate) struct Heap {
    v: Vec<u64>,
}

impl Heap {
    #[inline]
    fn push(&mut self, key: f32, node: u32) {
        let x = (key.to_bits() as u64) << 32 | node as u64;
        let mut i = self.v.len();
        self.v.push(x);
        while i > 0 {
            let p = (i - 1) / 4;
            if self.v[p] <= x { break; }
            self.v[i] = self.v[p];
            i = p;
        }
        self.v[i] = x;
    }
    #[inline]
    fn pop(&mut self) -> Option<(f32, u32)> {
        let top = *self.v.first()?;
        let x = self.v.pop().unwrap();
        let n = self.v.len();
        if n > 0 {
            let mut i = 0;
            loop {
                let c0 = 4 * i + 1;
                if c0 >= n { break; }
                let mut m = c0;
                for c in c0 + 1..(c0 + 4).min(n) {
                    if self.v[c] < self.v[m] { m = c; }
                }
                if self.v[m] >= x { break; }
                self.v[i] = self.v[m];
                i = m;
            }
            self.v[i] = x;
        }
        Some((f32::from_bits((top >> 32) as u32), top as u32))
    }
}

const S_STAMP: usize = 0;
const S_DIST: usize = 1;
const S_VAR: usize = 2;
const S_FIX: usize = 3;
const S_PARC: usize = 4;
const S_PNODE: usize = 5;
const S_MARK: usize = 6;
const S_H: usize = 7;

const SEED_FWD: u32 = u32::MAX;
const SEED_BACK: u32 = u32::MAX - 1;
const PAGE_BITS: u32 = 10;
const PAGE: usize = 1 << PAGE_BITS;
const MAX_PAGES: usize = 2048;
const KEEP_PAGES: usize = 256;
const MAX_SOURCES: usize = 1 << 16;
static ZERO: [u32; 8] = [0; 8];

pub(crate) struct Pages {
    dir: Vec<u32>,
    pool: Vec<[u32; 8]>,
    slot_page: Vec<u32>,
    slot_used: Vec<u32>,
    gen: u32,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_WALK }>,
}

impl Pages {
    fn fit(&mut self, states: usize) {
        let n = states.div_ceil(PAGE);
        if self.dir.len() < n { self.dir.resize(n, NO_NODE); }
    }
    fn clear(&mut self) {
        for &p in &self.slot_page { self.dir[p as usize] = NO_NODE; }
        self.slot_page.clear();
        self.slot_used.clear();
        self.pool.clear();
        self.pool.shrink_to(0);
        self.kept.set(0);
    }
    fn start(&mut self, gen: u32) {
        if self.slot_page.len() > KEEP_PAGES {
            let (prev, mut dst) = (self.gen, 0usize);
            for src in 0..self.slot_page.len() {
                let p = self.slot_page[src] as usize;
                if self.slot_used[src] == prev {
                    if dst != src {
                        let s0 = src << PAGE_BITS;
                        self.pool.copy_within(s0..s0 + PAGE, dst << PAGE_BITS);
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
            let keep_cap = dst.max(KEEP_PAGES) << PAGE_BITS;
            if self.pool.capacity() > keep_cap * 2 { self.pool.shrink_to(keep_cap); }
            self.kept.set(self.pool.len() * 32);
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
        self.kept.set(self.pool.len() * 32);
        slot
    }
}

impl std::ops::Index<usize> for Pages {
    type Output = [u32; 8];
    #[inline]
    fn index(&self, i: usize) -> &[u32; 8] {
        let slot = self.dir[i >> PAGE_BITS];
        if slot == NO_NODE { &ZERO } else { &self.pool[(slot as usize) << PAGE_BITS | (i & (PAGE - 1))] }
    }
}

impl std::ops::IndexMut<usize> for Pages {
    #[inline]
    fn index_mut(&mut self, i: usize) -> &mut [u32; 8] {
        let p = i >> PAGE_BITS;
        let mut slot = self.dir[p];
        if slot == NO_NODE { slot = self.alloc_page(p); }
        self.slot_used[slot as usize] = self.gen;
        &mut self.pool[(slot as usize) << PAGE_BITS | (i & (PAGE - 1))]
    }
}

#[derive(Clone, Copy)]
struct TargetEnds { ia: u32, ib: u32, fwd: u32, back: u32 }

struct Scratch {
    net: u64,
    gen: u32,
    st: Pages,
    heap: Heap,
    table: CostTable,
    table_for: Option<(WalkProfile, bool)>,
    targets: Vec<TargetEnds>,
}

impl Scratch {
    fn begin(&mut self, net: &Net, profile: &WalkProfile, walked: bool) {
        if self.net != net.id {
            self.st.clear();
            self.gen = 0;
            self.table.clear_time();
            self.net = net.id;
        }
        self.st.fit(net.ns as usize);
        if self.gen >= u32::MAX - 2 || self.st.slot_page.len() > MAX_PAGES {
            self.st.clear();
            self.gen = 0;
        }
        self.gen += 1;
        self.st.start(self.gen);
        self.heap.v.clear();
        let key = WalkProfile { at: None, ..*profile };
        if self.table_for != Some((key, walked)) {
            if walked { self.table.fill_walked(profile); } else { self.table.fill(profile); }
            self.table_for = Some((key, walked));
        }
        self.table.set_time(net, profile.at);
    }
}

static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(|| Scratch {
    net: u64::MAX, gen: 0,
    st: Pages { dir: Vec::new(), pool: Vec::new(), slot_page: Vec::new(), slot_used: Vec::new(), gen: 0, kept: Default::default() },
    heap: Heap { v: Vec::new() }, table: CostTable::new(), table_for: None, targets: Vec::new(),
});

fn bound_slack(p: &WalkProfile) -> f32 {
    let base = if p.wheelchair { 2.0 } else if p.stairs == StairsPref::Avoid { 1.5 } else { 1.3 };
    base + match (p.hills, p.wheelchair) {
        (HillsPref::Ignore, _) => 0.0,
        (HillsPref::Normal, false) => 0.3,
        (HillsPref::Normal, true) | (HillsPref::Avoid, _) => 1.0,
    }
}

#[inline]
#[allow(clippy::too_many_arguments)]
fn relax(st: &mut Pages, n: u32, state: u32, node: u32, gen: u32, nd: f32, var: f32, fix: f32, parc: u32, pnode: u32) -> bool {
    let s = &mut st[state as usize];
    if s[S_STAMP] != gen || nd < f32::from_bits(s[S_DIST]) {
        (s[S_STAMP], s[S_DIST], s[S_VAR], s[S_FIX], s[S_PARC], s[S_PNODE]) = (gen, nd.to_bits(), var.to_bits(), fix.to_bits(), parc, pnode);
        if state >= n { s[S_MARK] = node; }
        true
    } else {
        false
    }
}

#[inline]
fn node_of(st: &Pages, n: u32, state: u32) -> u32 {
    if state < n { state } else { st[state as usize][S_MARK] }
}

#[inline]
fn leave(net: &Net, t: &CostTable, state: u32, node: u32, i: usize) -> Option<f32> {
    if state < net.n { return Some(0.0); }
    let j = net.jun.of(node)?;
    t.trans(net.jun.units(j, (state - net.jun.base[j]) as usize, i))
}

#[inline]
fn seed_tag(i: usize) -> u32 { NO_NODE - i as u32 }

#[inline]
fn dominated(net: &Net, st: &mut Pages, gen: u32, node: u32, d: f32) -> bool {
    let Some(j) = net.jun.of(node) else { return false };
    let b = &mut st[node as usize];
    if b[S_PARC] != gen {
        (b[S_PARC], b[S_PNODE]) = (gen, d.to_bits());
        return false;
    }
    let max = net.jun.max[j];
    max != crate::net::TRANS_BLOCKED && d > f32::from_bits(b[S_PNODE]) + max as f32 * crate::net::TRANS_UNIT_S
}

#[allow(clippy::too_many_arguments)]
fn seed_with(g: &WalkGraph, net: &Net, s: &mut Scratch, from: &Snap, h: impl Fn(u32) -> f32, turn: impl Fn(bool) -> f32, gen0: f32, var0: f32, tag: u32) -> bool {
    if from.edge as usize >= g.edges.len() { return false; }
    let (f, ea, gen) = (from.frac.clamp(0.0, 1.0), net.edge_arcs(g, from.edge), s.gen);
    for (arc, scale, mark) in [(ea.fwd, 1.0 - f, SEED_FWD), (ea.back, f, SEED_BACK)] {
        if arc == NO_NODE { continue; }
        let a = &net.arcs[arc as usize];
        if !s.table.through(a) { continue; }
        let (gc, var, fix) = s.table.arc(g, net, a, scale);
        if !gc.is_finite() { continue; }
        let (gc, var) = (gc + gen0 + turn(mark == SEED_FWD), var + var0);
        if relax(&mut s.st, net.n, a.state, a.head, gen, gc, var, fix, tag, mark) {
            s.heap.push(gc + h(a.head), a.state);
        }
    }
    true
}

pub(crate) fn hours_within(g: &WalkGraph, net: &Net, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<u32> {
    let mut out = Vec::new();
    if !net.has_hours() || targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 { return out; }
    for e in froms.iter().map(|f| f.0.edge).chain(targets.iter().map(|t| t.edge)) {
        if (e as usize) < g.edges.len() { out.extend(net.hours_of(e)); }
    }
    SCRATCH.with(|s| {
        s.begin(net, profile, false);
        let (gen, speed, extra) = (s.gen, profile.speed_mps.max(0.05), if net.jun.is_empty() { 0.0 } else { crate::net::TRANS_SLACK_S });
        let bound = max_time_s * bound_slack(profile) + extra + froms.iter().map(|f| f.1 / speed + f.2).fold(0.0, f32::max);
        for (f, _, _) in froms {
            if f.edge as usize >= g.edges.len() { continue; }
            let ea = net.edge_arcs(g, f.edge);
            for v in [ea.ia, ea.ib].into_iter().filter(|&v| v != NO_NODE) {
                let sv = &mut s.st[v as usize];
                if sv[S_STAMP] != gen {
                    (sv[S_STAMP], sv[S_DIST]) = (gen, 0.0f32.to_bits());
                    s.heap.push(0.0, v);
                }
            }
        }
        let (t, st, heap) = (&s.table, &mut s.st, &mut s.heap);
        while let Some((d, u)) = heap.pop() {
            if d > bound { break; }
            if d > f32::from_bits(st[u as usize][S_DIST]) { continue; }
            for a in &net.arcs[net.out(u)] {
                if a.head_block & crate::net::ARC_HOURS != 0 { out.extend(net.hours_of(a.edge())); }
                let gm = t.gen_m[crate::net::gen_index(a)];
                if !gm.is_finite() { continue; }
                let nd = d + a.len_m * gm + a.share as f32 * t.gen_c[a.cls as usize];
                if nd <= bound {
                    let sv = &mut st[a.head as usize];
                    if sv[S_STAMP] != gen || nd < f32::from_bits(sv[S_DIST]) {
                        (sv[S_STAMP], sv[S_DIST]) = (gen, nd.to_bits());
                        heap.push(nd, a.head);
                    }
                }
            }
        }
    });
    out.sort_unstable();
    out.dedup();
    out
}

pub(crate) fn one_to_many(g: &WalkGraph, net: &Net, from: &Snap, targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<WalkCost>> {
    many_to_many(g, net, &[(*from, 0.0, 0.0)], targets, profile, max_time_s)
}

pub(crate) fn many_to_many(g: &WalkGraph, net: &Net, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<WalkCost>> {
    let speed = profile.speed_mps.max(0.05);
    many_to_many_raw(g, net, froms, targets, profile, max_time_s)
        .into_iter()
        .map(|r| r.filter(|r| walk_secs(r.1.var_m, r.1.fix_s, speed) <= max_time_s + 1e-3).map(|r| r.1))
        .collect()
}

pub(crate) fn many_to_many_raw(g: &WalkGraph, net: &Net, froms: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_time_s: f32) -> Vec<Option<(usize, WalkCost, f32)>> {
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
    if targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 || froms.len() >= MAX_SOURCES { return out; }
    SCRATCH.with(|s| {
        s.begin(net, profile, walked);
        let (speed, gen, n, mut any) = (profile.speed_mps.max(0.05), s.gen, net.n, false);
        for (i, (f, var0, pen)) in froms.iter().enumerate() {
            any |= seed_with(g, net, s, f, |_| 0.0, |_| 0.0, var0 / speed + pen, *var0, seed_tag(i));
            if (f.edge as usize) < g.edges.len() {
                let src = net.edge_arcs(g, f.edge);
                for arc in [src.fwd, src.back].into_iter().filter(|&a| a != NO_NODE) {
                    let st = net.arcs[arc as usize].state as usize;
                    if s.st[st][S_STAMP] == gen && s.st[st][S_PARC] == seed_tag(i) { s.st[st][S_H] = i as u32; }
                }
            }
        }
        if !any { return; }
        let slack = if walked { 1.0 } else { bound_slack(profile) };
        let extra = if walked || net.jun.is_empty() { 0.0 } else { crate::net::TRANS_SLACK_S };
        let bound = max_time_s * slack + extra + froms.iter().map(|f| f.1 / speed + f.2).fold(0.0, f32::max);

        let mut tends = std::mem::take(&mut s.targets);
        tends.clear();
        let mut remaining = 0u32;
        for t in targets {
            if t.edge as usize >= g.edges.len() {
                tends.push(TargetEnds { ia: NO_NODE, ib: NO_NODE, fwd: NO_NODE, back: NO_NODE });
                continue;
            }
            let ea = net.edge_arcs(g, t.edge);
            let mut te = TargetEnds { ia: ea.ia, ib: ea.ib, fwd: ea.fwd, back: ea.back };
            for (arc, node) in [(&mut te.fwd, ea.ia), (&mut te.back, ea.ib)] {
                if *arc != NO_NODE && (!s.table.usable[net.arcs[*arc as usize].cls as usize] || net.arcs[*arc as usize].head_block & s.table.dir_mask != 0) {
                    *arc = NO_NODE;
                }
                if *arc != NO_NODE && s.st[node as usize][S_MARK] != gen {
                    s.st[node as usize][S_MARK] = gen;
                    remaining += 1;
                }
            }
            tends.push(te);
        }

        let (t, st, heap) = (&s.table, &mut s.st, &mut s.heap);
        let mut deadline = f32::NEG_INFINITY;
        while let Some((d, u)) = heap.pop() {
            let su = st[u as usize];
            if d > f32::from_bits(su[S_DIST]) { continue; }
            if d > bound || (remaining == 0 && d > deadline) { break; }
            let v = node_of(st, n, u);
            if st[v as usize][S_MARK] == gen && (u >= n || u == v) {
                st[v as usize][S_MARK] = 0;
                remaining -= 1;
                let sl = net.jun.of(v).map_or(0.0, |j| if net.jun.max[j] == crate::net::TRANS_BLOCKED { f32::INFINITY } else { net.jun.max[j] as f32 * crate::net::TRANS_UNIT_S });
                deadline = deadline.max(d + sl);
            }
            if dominated(net, st, gen, v, d) { continue; }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            let row = (u >= n).then(|| net.jun.row(v, u)).flatten();
            for (i, a) in net.arcs[net.out(v)].iter().enumerate() {
                if a.head_block & t.head_mask != 0 { continue; }
                let Some(tc) = row.map_or(Some(0.0), |row| t.trans(net.jun.units_row(row, i))) else { continue };
                let (c, sh) = (a.cls as usize, a.share as f32);
                let (sg, sv_s) = t.slope_costs(g, a);
                let nd = d + tc + a.len_m * t.gen_per_m(net, a) + sh * t.gen_c[c] + sg;
                if nd.is_nan() || nd > bound { continue; }
                let sv = &mut st[a.state as usize];
                if sv[S_STAMP] != gen || nd < f32::from_bits(sv[S_DIST]) {
                    sv[S_STAMP] = gen;
                    sv[S_DIST] = nd.to_bits();
                    sv[S_VAR] = (var + a.len_m * t.var_m[c] + sv_s).to_bits();
                    sv[S_FIX] = (fix + a.len_m * t.fix_m[c] + sh * t.fix_c[c]).to_bits();
                    sv[S_H] = su[S_H];
                    if a.state >= n { sv[S_MARK] = a.head; }
                    heap.push(nd, a.state);
                }
            }
        }

        for (i, (tg, te)) in targets.iter().zip(&tends).enumerate() {
            if te.ia == NO_NODE { continue; }
            let (ft, mut best) = (tg.frac.clamp(0.0, 1.0), (f32::INFINITY, 0f32, 0f32, 0usize));
            for (arc, node, scale) in [(te.fwd, te.ia, ft), (te.back, te.ib, 1.0 - ft)] {
                if arc == NO_NODE { continue; }
                let (gc, var, fix) = t.arc(g, net, &net.arcs[arc as usize], scale);
                if !gc.is_finite() { continue; }
                let slot = arc as usize - net.out(node).start;
                for state in net.states_of(node) {
                    let sn = &st[state as usize];
                    if sn[S_STAMP] != gen { continue; }
                    let d = f32::from_bits(sn[S_DIST]);
                    if d > bound { continue; }
                    let Some(tc) = leave(net, t, state, node, slot) else { continue };
                    if d + tc + gc < best.0 {
                        best = (d + tc + gc, f32::from_bits(sn[S_VAR]) + var, f32::from_bits(sn[S_FIX]) + fix, sn[S_H] as usize);
                    }
                }
            }
            for (k, (from, var0, pen)) in froms.iter().enumerate().filter(|(_, f)| f.0.edge == tg.edge) {
                let (fs, src) = (from.frac.clamp(0.0, 1.0), net.edge_arcs(g, from.edge));
                let (arc, scale) = if ft >= fs { (src.fwd, ft - fs) } else { (src.back, fs - ft) };
                if arc != NO_NODE {
                    let (gc, var, fix) = t.arc(g, net, &net.arcs[arc as usize], scale);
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
    pub end_node: u32,
    pub closed_m: f32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Heading {
    pub at: LatLon,
    pub deg: f32,
}

pub const TURN_BACK_S: f32 = 60.0;
pub const TURN_BACK_NEAR_M: f32 = 25.0;
pub const TURN_BACK_FROM_DEG: f32 = 100.0;
pub const TURN_BACK_FULL_DEG: f32 = 145.0;

#[derive(Clone, Copy)]
struct TurnFrame {
    frame: LocalFrame,
    ux: f32,
    uy: f32,
}

impl TurnFrame {
    fn new(h: &Heading) -> Option<TurnFrame> {
        h.deg.is_finite().then(|| {
            let r = h.deg.to_radians();
            TurnFrame { frame: LocalFrame::new(h.at), ux: r.sin(), uy: r.cos() }
        })
    }
    #[inline]
    fn place(&self, lat: i32, lon: i32) -> (f32, f32) {
        let (dx, dy) = self.frame.xy32(LatLon { lat, lon });
        (dx * self.ux + dy * self.uy, dx * dx + dy * dy)
    }
    #[inline]
    fn near(p: (f32, f32)) -> bool { p.1 < TURN_BACK_NEAR_M * TURN_BACK_NEAR_M }
    #[inline]
    fn cost(tail: (f32, f32), head: (f32, f32)) -> f32 {
        if !Self::near(tail) || Self::near(head) { return 0.0; }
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
    let froms: Vec<_> = froms.iter().enumerate().filter(|(_, f)| (f.0.edge as usize) < g.edges.len()).take(MAX_SOURCES).collect();
    let tos: Vec<_> = tos.iter().enumerate().filter(|(_, t)| (t.0.edge as usize) < g.edges.len()).collect();
    if tos.is_empty() || froms.is_empty() { return None; }
    SCRATCH.with(|s| {
        s.begin(net, profile, walked);
        let (gen, n, speed) = (s.gen, net.n, profile.speed_mps.max(0.05));
        let off = |f: &(Snap, f32, f32)| f.1 / speed + f.2;
        let frame = if walked { None } else { heading.and_then(TurnFrame::new) };
        let place = |f: &TurnFrame, node: u32| {
            let p = &g.nodes[net.orig_node(node) as usize];
            f.place(p.lat, p.lon)
        };
        let turn_along = |from: &Snap, toward: f32| -> f32 {
            let Some(fr) = frame.as_ref() else { return 0.0 };
            let (f0, toward, step) = (from.frac.clamp(0.0, 1.0), toward.clamp(0.0, 1.0), (TURN_BACK_NEAR_M + from.dist_m + 5.0) / g.edge_len_m(from.edge).max(0.1));
            let f1 = if (toward - f0).abs() <= step { toward } else { f0 + step.copysign(toward - f0) };
            let p = crate::path::point_on_edge(g, from.edge, f1);
            TurnFrame::cost((0.0, 0.0), fr.place(p.lat, p.lon))
        };

        let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let rate = if walked || !crate::net::rules::is_on(crate::net::rules::FAVOURED) { plain } else { plain * crate::net::rules::favoured_mult() };
        let (n0, slack) = (net.lift_from, net.lift_slack_m + 1.0);
        let (rate_l, save) = if profile.lifts {
            (rate.min(LIFT_S / slack), net.lift_reach_m.iter().map(|r| (rate * r - LIFT_S).max(0.0)).sum::<f32>())
        } else {
            (rate, 0.0)
        };
        let m = LocalFrame::new(g.nodes[g.edges[tos[0].1 .0.edge as usize].a as usize]);
        let (kx, ky) = (m.kx as f32, m.ky as f32);
        let tpos: Vec<(i32, i32)> = tos.iter().map(|(_, t)| { let p = crate::path::point_on_edge(g, t.0.edge, t.0.frac); (p.lat, p.lon) }).collect();
        let h = |node: u32| -> f32 {
            let p = &g.nodes[net.orig_node(node) as usize];
            let d = tpos.iter().map(|&(tlat, tlon)| ((p.lon - tlon) as f32 * kx).powi(2) + ((p.lat - tlat) as f32 * ky).powi(2)).fold(f32::INFINITY, f32::min).sqrt();
            let d = if node >= n0 { (d - slack).max(0.0) } else { d };
            (rate_l * d).max(rate * d - save)
        };

        let mut fins = Vec::new();
        for (k, (_, t)) in tos.iter().enumerate() {
            let (ft, dst) = (t.0.frac.clamp(0.0, 1.0), net.edge_arcs(g, t.0.edge));
            let tp = frame.as_ref().map(|f| f.place(tpos[k].0, tpos[k].1));
            let turn = |node: u32| frame.as_ref().zip(tp).map_or(0.0, |(f, tp)| TurnFrame::cost(place(f, node), tp));
            for (arc, node, scale, fwd) in [(dst.fwd, dst.ia, ft, true), (dst.back, dst.ib, 1.0 - ft, false)] {
                if arc != NO_NODE {
                    let c = s.table.arc(g, net, &net.arcs[arc as usize], scale).0 + off(t) + turn(node);
                    if c.is_finite() { fins.push((node, arc as usize - net.out(node).start, k, c, fwd)); }
                }
            }
        }
        for f in &fins { s.st[f.0 as usize][S_MARK] = gen; }

        let mut best = (f32::INFINITY, 0u8, 0usize, 0usize, NO_NODE);
        for &(i, f) in &froms {
            for (k, (_, t)) in tos.iter().enumerate() {
                if f.0.edge != t.0.edge { continue; }
                let (fs, ft, src) = (f.0.frac.clamp(0.0, 1.0), t.0.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.0.edge));
                let (arc, scale) = if ft >= fs { (src.fwd, ft - fs) } else { (src.back, fs - ft) };
                if arc != NO_NODE {
                    let gc = s.table.arc(g, net, &net.arcs[arc as usize], scale).0;
                    let c = gc + off(f) + off(t) + turn_along(&f.0, ft);
                    if gc.is_finite() && c < best.0 { best = (c, 0, i, k, NO_NODE); }
                }
            }
        }
        let h_far = |node: u32| -> f32 {
            let p = &g.nodes[net.orig_node(node) as usize];
            plain * tpos.iter().map(|&(tlat, tlon)| ((p.lon - tlon) as f32 * kx).powi(2) + ((p.lat - tlat) as f32 * ky).powi(2)).fold(0f32, f32::max).sqrt()
        };
        let (mut any, mut cap) = (false, 0f32);
        for &(i, f) in &froms {
            any |= seed_with(g, net, s, &f.0, h, |fwd| turn_along(&f.0, if fwd { 1.0 } else { 0.0 }), off(f), f.1, seed_tag(i));
            let src = net.edge_arcs(g, f.0.edge);
            for arc in [src.fwd, src.back].into_iter().filter(|&a| a != NO_NODE) {
                let a = &net.arcs[arc as usize];
                if s.st[a.state as usize][S_STAMP] == gen { s.st[a.state as usize][S_H] = h(a.head).to_bits(); }
            }
            cap = cap.max(h_far(src.ia).max(h_far(src.ib)) * 4.0 + 1800.0 + off(f) + if frame.is_some() { TURN_BACK_S } else { 0.0 });
        }
        if !any && !best.0.is_finite() { return None; }

        let (t, st, heap) = (&s.table, &mut s.st, &mut s.heap);
        while let Some((key, u)) = heap.pop() {
            if key >= best.0 || key > cap { break; }
            let su = st[u as usize];
            let d = f32::from_bits(su[S_DIST]);
            if key > d + f32::from_bits(su[S_H]) { continue; }
            let v = node_of(st, n, u);
            let row = (u >= n).then(|| net.jun.row(v, u)).flatten();
            if st[v as usize][S_MARK] == gen {
                for &(node, slot, k, c, fwd) in &fins {
                    if node == v {
                        let Some(tc) = row.map_or(Some(0.0), |row| t.trans(net.jun.units_row(row, slot))) else { continue };
                        if d + tc + c < best.0 { best = (d + tc + c, if fwd { 1 } else { 2 }, 0, k, u); }
                    }
                }
            }
            if dominated(net, st, gen, v, d) { continue; }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            let r = net.out(v);
            let base = r.start;
            let from_here = frame.as_ref().map(|f| (f, place(f, v))).filter(|(_, p)| TurnFrame::near(*p));
            for (i, a) in net.arcs[r].iter().enumerate() {
                if a.head_block & t.head_mask != 0 { continue; }
                let Some(tc) = row.map_or(Some(0.0), |row| t.trans(net.jun.units_row(row, i))) else { continue };
                let (c, sh) = (a.cls as usize, a.share as f32);
                let turn = from_here.map_or(0.0, |(f, p)| TurnFrame::cost(p, place(f, a.head)));
                let (sg, sv_s) = t.slope_costs(g, a);
                let nd = d + tc + a.len_m * t.gen_per_m(net, a) + sh * t.gen_c[c] + sg + turn;
                if nd.is_nan() || nd >= best.0 { continue; }
                let sv = &mut st[a.state as usize];
                let fresh = sv[S_STAMP] != gen;
                if fresh || nd < f32::from_bits(sv[S_DIST]) {
                    if fresh {
                        sv[S_STAMP] = gen;
                        sv[S_H] = h(a.head).to_bits();
                    }
                    sv[S_DIST] = nd.to_bits();
                    sv[S_VAR] = (var + a.len_m * t.var_m[c] + sv_s).to_bits();
                    sv[S_FIX] = (fix + a.len_m * t.fix_m[c] + sh * t.fix_c[c]).to_bits();
                    sv[S_PARC] = (base + i) as u32;
                    sv[S_PNODE] = u;
                    if a.state >= n { sv[S_MARK] = a.head; }
                    heap.push(nd + f32::from_bits(sv[S_H]), a.state);
                }
            }
        }
        if !best.0.is_finite() { return None; }

        let leg_of = |arc: &Arc, f0: f32, f1: f32, end_node: u32| -> Leg {
            let (_, var_m, fix_s) = t.arc(g, net, arc, (f1 - f0).abs());
            let len_m = arc.len_m * (f1 - f0).abs();
            Leg { edge: arc.edge(), f0, f1, cls: arc.cls, len_m, var_m, fix_s, end_node, closed_m: if t.is_closed(net, arc) { len_m } else { 0.0 } }
        };
        let (target, to) = (tos[best.3].0, &tos[best.3].1 .0);
        let (ft, dst, mut legs) = (to.frac.clamp(0.0, 1.0), net.edge_arcs(g, to.edge), Vec::new());
        if best.1 == 0 {
            let f = &froms.iter().find(|(i, _)| *i == best.2).unwrap().1 .0;
            let (fs, src) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge));
            legs.push(leg_of(&net.arcs[(if ft >= fs { src.fwd } else { src.back }) as usize], fs, ft, NO_NODE));
            return Some((best.2, target, legs, best.0));
        }
        legs.push(if best.1 == 1 { leg_of(&net.arcs[dst.fwd as usize], 0.0, ft, NO_NODE) } else { leg_of(&net.arcs[dst.back as usize], 1.0, ft, NO_NODE) });
        let (mut state, mut guard) = (best.4, 0usize);
        let source = loop {
            let (parc, pnode) = (st[state as usize][S_PARC], st[state as usize][S_PNODE]);
            if parc > NO_NODE - MAX_SOURCES as u32 {
                let i = (NO_NODE - parc) as usize;
                let f = &froms.iter().find(|(k, _)| *k == i).unwrap().1 .0;
                let (fs, src, ed) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge), &g.edges[f.edge as usize]);
                legs.push(if pnode == SEED_FWD { leg_of(&net.arcs[src.fwd as usize], fs, 1.0, ed.b) } else { leg_of(&net.arcs[src.back as usize], fs, 0.0, ed.a) });
                break i;
            }
            let arc = &net.arcs[parc as usize];
            let (f0, f1) = if arc.rev() { (1.0, 0.0) } else { (0.0, 1.0) };
            legs.push(leg_of(arc, f0, f1, net.orig_node(arc.head)));
            state = pnode;
            guard += 1;
            if guard > net.ns as usize { return None; }
        };
        legs.reverse();
        if legs.len() > 1 {
            let (keep_first, keep_last) = ((legs[0].f0 - legs[0].f1).abs() > 1e-6, (legs[legs.len() - 1].f0 - legs[legs.len() - 1].f1).abs() > 1e-6);
            if !keep_last && legs.len() > 1 { legs.pop(); }
            if !keep_first && legs.len() > 1 { legs.remove(0); }
        }
        Some((source, target, legs, best.0))
    })
}

#[cfg(test)]
mod tests {
    use crate::kerb::{apply as kerb_apply, KerbPiece};
    use crate::*;
    use kante_core::geo::LocalFrame;
    use kante_core::util::build_csr;
    use std::sync::Arc;

    const NORMAL: WalkProfile = WalkProfile::normal(1.3);
    const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);
    fn avoid() -> WalkProfile { WalkProfile { stairs: StairsPref::Avoid, ..NORMAL } }
    fn pt(x: f32, y: f32) -> LatLon { LocalFrame::at_deg(46.948, 7.44).ll((x as f64, y as f64)) }
    fn close(a: f32, b: f32, tol: f32) -> bool { (a - b).abs() <= tol }
    fn texts(p: &WalkPath) -> Vec<&str> { p.steps.iter().map(|s| s.text.as_str()).collect() }
    fn kinds(p: &WalkPath) -> Vec<StepKind> { p.steps.iter().map(|s| s.kind).collect() }
    fn edges_of(r: &WalkRouter, a: &Snap, b: &Snap, p: &WalkProfile) -> Vec<u32> { r.route_edges(a, b, p).unwrap().into_iter().map(|x| x.0).collect() }
    fn on(e: u32, frac: f32, r: &WalkRouter) -> Snap {
        let pts = r.graph().edge_geom(e);
        Snap { edge: e, frac, pos: pts[0].lerp(&pts[pts.len() - 1], frac), dist_m: 0.0 }
    }

    struct Gb { g: WalkGraph }
    impl Gb {
        fn new() -> Gb { Gb { g: WalkGraph { names: [""].into_iter().collect(), ..Default::default() } } }
        fn node(&mut self, x: f32, y: f32) -> u32 { self.g.nodes.push(pt(x, y)); self.g.node_flags.push(0); self.g.nodes.len() as u32 - 1 }
        fn nodes(&mut self, xy: &[(f32, f32)]) -> Vec<u32> { xy.iter().map(|&(x, y)| self.node(x, y)).collect() }
        fn nflag(&mut self, n: u32, f: u8) { self.g.node_flags[n as usize] |= f; }
        fn edge(&mut self, a: u32, b: u32, kind: EdgeKind) -> u32 { self.edge_via(a, b, kind, &[]) }
        fn edge_via(&mut self, a: u32, b: u32, kind: EdgeKind, via: &[(f32, f32)]) -> u32 {
            let off = self.g.geom.len() as u32;
            self.g.geom.push(self.g.nodes[a as usize]);
            for &(x, y) in via { self.g.geom.push(pt(x, y)); }
            self.g.geom.push(self.g.nodes[b as usize]);
            let len: f32 = self.g.geom[off as usize..].windows(2).map(|w| w[0].dist_m(&w[1])).sum();
            let (len_dm, ov) = WalkEdge::pack_len_dm((len * 10.0).round() as u32);
            let ei = self.g.edges.len() as u32;
            if let Some(dm) = ov { self.g.long_edge_len_dm.push([ei, dm]); }
            self.g.edges.push(WalkEdge { a, b, geom_off: off, name: 0, flags: 0, len_dm, kind, level_a: LEVEL_NONE, level_b: LEVEL_NONE, steps: 0 });
            self.g.edge_way.push(0);
            ei
        }
        fn e(&mut self, e: u32) -> &mut WalkEdge { &mut self.g.edges[e as usize] }
        fn lv(&mut self, e: u32, a: Level2, b: Level2) -> u32 { (self.e(e).level_a, self.e(e).level_b) = (a, b); e }
        fn fl(&mut self, e: u32, f: u16) -> u32 { self.e(e).flags |= f; e }
        fn way(&mut self, e: u32, id: i64) -> u32 { self.g.edge_way[e as usize] = id as u32; e }
        fn name(&mut self, e: u32, s: &str) -> u32 {
            let found = self.g.names.iter().position(|n| n == s);
            let i = found.unwrap_or_else(|| { self.g.names.push(s); self.g.names.len() - 1 });
            self.e(e).name = i as u32;
            e
        }
        fn ea(&mut self, e: u32, bits: u8) -> u32 {
            self.g.attrs.edge.resize(self.g.edges.len().max(e as usize + 1), 0);
            self.g.attrs.edge[e as usize] |= bits;
            e
        }
        fn na(&mut self, n: u32, bits: u8) {
            self.g.attrs.node.resize(self.g.nodes.len().max(n as usize + 1), 0);
            self.g.attrs.node[n as usize] |= bits;
        }
        fn hours(&mut self, e: u32, h: &str) -> u32 {
            self.ea(e, EA_HOURS);
            let i = self.g.attrs.hours.len() as u32;
            self.g.attrs.hours.push(h);
            self.g.attrs.edge_hours.push([e, i]);
            self.g.attrs.edge_hours.to_mut().sort_unstable();
            e
        }
        fn build(mut self) -> WalkRouter {
            let n = self.g.nodes.len();
            if !self.g.attrs.edge.is_empty() || !self.g.attrs.node.is_empty() {
                self.g.attrs.edge.resize(self.g.edges.len(), 0);
                self.g.attrs.node.resize(n, 0);
            }
            let (off, adj) = build_csr(n, self.g.edges.iter().map(|e| (e.a, e.b)));
            (self.g.adj_off, self.g.adj) = (off.into(), adj.into());
            WalkRouter::new(Arc::new(self.g))
        }
    }

    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> f32 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            (self.0 >> 40) as f32 / (1u64 << 24) as f32
        }
        fn pick(&mut self, g: &WalkGraph) -> Snap {
            let e = (self.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
            Snap { edge: e, frac: self.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
        }
    }

    fn random_city(seed: u64, w: usize, h: usize) -> WalkRouter {
        let (mut rng, mut b) = (Rng(seed), Gb::new());
        let ids: Vec<Vec<u32>> = (0..h).map(|y| (0..w).map(|x| b.node(x as f32 * 40.0 + rng.next() * 15.0, y as f32 * 40.0 + rng.next() * 15.0)).collect()).collect();
        let ks = [EdgeKind::Footway, EdgeKind::Sidewalk, EdgeKind::Road, EdgeKind::RoadBusy, EdgeKind::Pedestrian, EdgeKind::Path, EdgeKind::Crossing, EdgeKind::Steps];
        let mut way = 1i64;
        for y in 0..h {
            for x in 0..w {
                for (dx, dy) in [(1, 0), (0, 1)] {
                    if x + dx >= w || y + dy >= h || rng.next() < 0.12 { continue; }
                    let kind = ks[(rng.next() * 12.0) as usize % ks.len()];
                    let mid = (
                        x as f32 * 40.0 + 20.0 * dx as f32 + rng.next() * 6.0,
                        y as f32 * 40.0 + 20.0 * dy as f32 + rng.next() * 6.0,
                    );
                    let e = b.edge_via(ids[y][x], ids[y + dy][x + dx], kind, &[mid]);
                    b.way(e, way);
                    way += 1;
                    if kind == EdgeKind::Crossing && rng.next() < 0.5 { b.fl(e, EF_SIGNALS); }
                    if kind == EdgeKind::Steps {
                        b.e(e).steps = 12;
                        if rng.next() < 0.3 { b.fl(e, EF_RAMP); }
                    }
                    if rng.next() < 0.1 { b.fl(e, EF_ROUGH); }
                }
            }
        }
        let mut prev = None;
        for (x, &top_n) in ids[1].iter().enumerate() {
            let n = b.node(x as f32 * 40.0 + 3.0, 40.0 - 6.0);
            if let Some(p) = prev {
                let e = b.edge(p, n, EdgeKind::Corridor);
                b.lv(e, -2, -2);
                b.fl(e, EF_INDOOR);
            }
            match x % 4 {
                0 => {
                    let l = b.node(x as f32 * 40.0 + 1.0, 40.0 - 3.0);
                    b.nflag(l, NF_ELEVATOR);
                    let e1 = b.edge(top_n, l, EdgeKind::Footway);
                    b.lv(e1, 0, 0);
                    let e2 = b.edge(l, n, EdgeKind::Corridor);
                    b.lv(e2, -2, -2);
                }
                1 => {
                    let e = b.edge(top_n, n, EdgeKind::Escalator);
                    b.lv(e, 0, -2);
                    b.fl(e, EF_ONEWAY_AB | EF_UP_BA);
                }
                2 => {
                    let e = b.edge(top_n, n, EdgeKind::Lift);
                    b.lv(e, 0, -2);
                }
                _ => {
                    let e = b.edge(top_n, n, EdgeKind::Steps);
                    b.lv(e, 0, -2);
                    b.fl(e, EF_UP_BA);
                    b.e(e).steps = 20;
                }
            }
            prev = Some(n);
        }
        b.build()
    }

    fn halls(ramp: bool, lift: bool, stairs_ramp: bool) -> (WalkRouter, u32, u32) {
        let mut b = Gb::new();
        let n = b.nodes(&[(-20.0, 0.0), (0.0, 0.0), (10.0, 0.0), (30.0, 0.0)]);
        let (top, bot) = (b.edge(n[0], n[1], EdgeKind::Corridor), b.edge(n[2], n[3], EdgeKind::Corridor));
        b.lv(top, 0, 0);
        b.lv(bot, -2, -2);
        let st = b.edge(n[1], n[2], EdgeKind::Steps);
        b.lv(st, 0, -2);
        b.fl(st, EF_UP_BA | if stairs_ramp { EF_RAMP } else { 0 });
        b.e(st).steps = 24;
        if ramp {
            let e = b.edge_via(n[1], n[2], EdgeKind::Footway, &[(5.0, 29.6)]);
            b.lv(e, 0, -2);
        }
        if lift {
            let l = b.node(5.0, -5.0);
            b.nflag(l, NF_ELEVATOR);
            let e1 = b.edge(n[1], l, EdgeKind::Corridor);
            b.lv(e1, 0, 0);
            let e2 = b.edge(l, n[2], EdgeKind::Corridor);
            b.lv(e2, -2, -2);
        }
        (b.build(), top, bot)
    }

    const HILL: EdgeSlope = EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 0], effort_dm: [400, 0], steep_dm: [50, 50] };

    fn hill_world(up: EdgeSlope, detour: f32) -> (WalkRouter, u32, u32, [u32; 2]) {
        let mut b = Gb::new();
        let n = b.nodes(&[(-20.0, 0.0), (0.0, 0.0), (150.0, 0.0), (300.0, 0.0), (320.0, 0.0)]);
        let (s, h1, h2) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Footway), b.edge(n[2], n[3], EdgeKind::Footway));
        let m = b.node(150.0, -((detour / 2.0).powi(2) - 150f32.powi(2)).max(1.0).sqrt());
        b.edge(n[1], m, EdgeKind::Footway);
        b.edge(m, n[3], EdgeKind::Footway);
        let e = b.edge(n[3], n[4], EdgeKind::Footway);
        let mut sl = vec![EdgeSlope::default(); b.g.edges.len()];
        sl[h1 as usize] = up;
        sl[h2 as usize] = EdgeSlope {
            up_dm: up.down_dm,
            down_dm: up.up_dm,
            time_dm: [up.time_dm[1], up.time_dm[0]],
            effort_dm: [up.effort_dm[1], up.effort_dm[0]],
            steep_dm: [up.steep_dm[1], up.steep_dm[0]],
        };
        b.g.slopes = Slopes::from_edges(&sl);
        (b.build(), s, e, [h1, h2])
    }

    fn over_hill(p: &WalkPath, r: &WalkRouter, hill: [u32; 2]) -> bool {
        let mid = r.graph().nodes[r.graph().edges[hill[0] as usize].b as usize];
        p.geometry.iter().any(|q| q.dist_m(&mid) < 1.0)
    }

    struct Crossing { r: WalkRouter, from: Snap, to: Snap, zebra: u32, over_road: u32, road: (u32, u32) }
    fn crossing_world(node_flag: u8, node_attr: u8) -> Crossing {
        let mut b = Gb::new();
        let (w, x, e) = (b.node(-100.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0));
        let (r1, r2) = (b.edge(w, x, EdgeKind::RoadBusy), b.edge(x, e, EdgeKind::RoadBusy));
        b.ea(r1, RC_PRIMARY);
        b.ea(r2, RC_PRIMARY);
        b.nflag(x, node_flag);
        if node_attr != 0 { b.na(x, node_attr); }
        let mut side = |y: f32| {
            let ns = b.nodes(&[(-50.0, y), (0.0, y), (15.0, y), (60.0, y)]);
            let first = b.edge(ns[0], ns[1], EdgeKind::Sidewalk);
            b.edge(ns[1], ns[2], EdgeKind::Sidewalk); b.edge(ns[2], ns[3], EdgeKind::Sidewalk);
            (first, ns[1], ns[2])
        };
        let ((north, nx, n15), (south, sx, s15)) = (side(8.0), side(-8.0));
        let over_road = b.edge(nx, x, EdgeKind::Footway);
        b.edge(x, sx, EdgeKind::Footway);
        let zebra = b.edge(n15, s15, EdgeKind::Crossing);
        b.fl(zebra, EF_MARKED);
        let r = b.build();
        let (from, to) = (on(north, 0.4, &r), on(south, 0.4, &r));
        Crossing { r, from, to, zebra, over_road, road: (r1, r2) }
    }

    #[test]
    fn grid_raster_and_snapping() {
        // Raster on row boundary and zero-length segment on corner.
        let gr = crate::net::index::Grid { lat0: 0, lon0: 0, kx: 1.0, ky: 1.0, cell: 10.0, inv: 0.1, nx: 10, ny: 10, off: Vec::new().into(), items: Vec::new().into() };
        let mut out = Vec::new();
        gr.raster(&[LatLon { lat: 20, lon: 15 }, LatLon { lat: 20, lon: 25 }], &mut out);
        for (cx, cy) in [(1, 1), (2, 1), (1, 2), (2, 2)] { assert!(out.contains(&((cy * gr.nx + cx) as u32))); }
        out.clear();
        gr.raster(&[LatLon { lat: 20, lon: 20 }, LatLon { lat: 20, lon: 20 }], &mut out);
        assert!(out.contains(&(2 * gr.nx as u32 + 2)));

        // Polyline projection & out-of-grid reach.
        let mut b = Gb::new();
        let (n0, n1, n2) = (b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(100.0, 50.0));
        let e = b.edge_via(n0, n2, EdgeKind::Footway, &[(100.0, 0.0)]);
        let _ = b.edge(n0, n1, EdgeKind::Footway);
        let r = b.build();
        let s = r.snap(pt(104.0, 25.0), &SnapOptions::default()).unwrap();
        assert!(s.edge == e && close(s.dist_m, 4.0, 0.05) && close(s.frac, 125.0 / 150.0, 0.002) && s.pos.dist_m(&pt(100.0, 25.0)) < 0.05);
        assert!(r.snap(pt(50.0, 80.0), &SnapOptions { max_dist_m: 20.0, ..Default::default() }).is_none());
        let s = r.snap(pt(-30.0, -5.0), &SnapOptions::default()).unwrap();
        assert!(close(s.dist_m, 925f32.sqrt(), 0.1) && s.frac == 0.0);
        assert!(r.snap(pt(-3000.0, -5.0), &SnapOptions::default()).is_none());

        // Level / kind / profile filters + candidates ordering.
        let mut b = Gb::new();
        let mut mk = |y: f32, kind| { let (p, q) = (b.node(0.0, y), b.node(40.0, y)); b.edge(p, q, kind) };
        let (street, under, steps) = (mk(0.0, EdgeKind::Sidewalk), mk(2.0, EdgeKind::Corridor), mk(4.0, EdgeKind::Steps));
        b.lv(under, -2, -2); b.lv(steps, -2, 0);
        let (r, p, o) = (b.build(), pt(20.0, 2.2), SnapOptions::default());
        assert_eq!(r.snap(p, &o).unwrap().edge, under);
        assert_eq!(r.snap(p, &SnapOptions { level: Some(0), ..o }).unwrap().edge, steps);
        assert_eq!(r.snap(pt(20.0, 0.5), &SnapOptions { level: Some(0), ..o }).unwrap().edge, street);
        assert_eq!(r.snap(pt(20.0, 0.1), &SnapOptions { level: Some(-2), ..o }).unwrap().edge, under);
        assert!(r.snap(p, &SnapOptions { level: Some(4), ..o }).is_none());
        assert_eq!(r.snap(pt(20.0, 4.0), &SnapOptions { profile: Some(STEP_FREE), ..o }).unwrap().edge, under);
        assert_eq!(r.snap(p, &SnapOptions { exclude_kinds: 1 << EdgeKind::Corridor as u8, ..o }).unwrap().edge, steps);
        let c = r.snap_candidates(p, &o, 5);
        assert_eq!(c.iter().map(|s| s.edge).collect::<Vec<_>>(), vec![under, steps, street]);
        assert!(c.windows(2).all(|w| w[0].dist_m <= w[1].dist_m) && r.snap_candidates(p, &o, 2).len() == 2);

        // Tied-distance snaps order by ascending edge id, and Arc size stays 20 bytes.
        assert_eq!(std::mem::size_of::<crate::net::Arc>(), 20);
        let mut b = Gb::new();
        let ctr = b.node(0.0, 0.0);
        let es: Vec<u32> = [(0.0, 120.0), (120.0, 0.0), (-120.0, 0.0), (100.0, 100.0)].map(|(x, y)| { let n = b.node(x, y); b.edge(ctr, n, EdgeKind::Footway) }).into();
        let cands = b.build().snap_candidates(pt(0.0, -10.0), &SnapOptions { max_dist_m: 80.0, ..Default::default() }, 4);
        assert_eq!(cands.iter().map(|s| s.edge).collect::<Vec<_>>(), es);
        assert!(cands.windows(2).all(|w| w[0].dist_m == w[1].dist_m));
    }

    #[test]
    fn snap_and_box_match_brute_force() {
        let r = random_city(7, 14, 11);
        let (g, mut rng) = (r.graph().clone(), Rng(99));
        for _ in 0..400 {
            let p = pt(rng.next() * 600.0 - 30.0, rng.next() * 480.0 - 30.0);
            let best = (0..g.edges.len() as u32)
                .flat_map(|e| g.edge_geom(e).windows(2).map(|w| kante_core::geo::project_on_segment(&p, &w[0], &w[1]).1).collect::<Vec<_>>())
                .fold(f32::INFINITY, f32::min);
            match r.snap(p, &SnapOptions { max_dist_m: 60.0, ..Default::default() }) {
                Some(s) => assert!(close(s.dist_m, best, 0.02) && close(s.pos.dist_m(&p), s.dist_m, 0.03)),
                None => assert!(best > 60.0 - 0.02),
            }
        }
        let r = random_city(3, 12, 9);
        let (g, mut rng) = (r.graph().clone(), Rng(5));
        for _ in 0..60 {
            let (x, y, w, h) = (rng.next() * 400.0, rng.next() * 300.0, rng.next() * 150.0 + 1.0, rng.next() * 150.0 + 1.0);
            let bbox = BBox { min: pt(x, y), max: pt(x + w, y + h) };
            let got = r.edges_in(&bbox);
            let want: Vec<u32> = (0..g.edges.len() as u32).filter(|&e| g.edge_geom(e).windows(2).any(|s| (0..=200).any(|i| bbox.contains(&s[0].lerp(&s[1], i as f32 / 200.0))))).collect();
            for e in &want { assert!(got.contains(e)); }
            assert!(got.len() <= want.len() + 3);
        }
        assert!(r.edges_in(&BBox { min: pt(5000.0, 5000.0), max: pt(5100.0, 5100.0) }).is_empty());
    }

    #[test]
    fn routing_basics_vertical_and_lifts() {
        // Same-edge, zero-length, speed scaling.
        let mut b = Gb::new();
        let (p, q, s) = (b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(100.0, 30.0));
        let (e, st) = (b.edge(p, q, EdgeKind::Footway), b.edge(q, s, EdgeKind::Steps));
        b.e(st).steps = 40;
        let r = b.build();
        for (f0, f1) in [(0.2, 0.7), (0.9, 0.25)] {
            let path = r.route(&on(e, f0, &r), &on(e, f1, &r), &NORMAL).unwrap();
            let d = 100.0 * (f1 - f0).abs();
            assert!(close(path.dist_m, d, 0.05) && close(path.cost.var_m, d, 0.05) && path.cost.fix_s == 0.0 && path.geometry.len() == 2);
            assert!(path.geometry[0].dist_m(&pt(100.0 * f0, 0.0)) < 0.05 && path.geometry[1].dist_m(&pt(100.0 * f1, 0.0)) < 0.05);
            assert_eq!(kinds(&path), vec![StepKind::Depart, StepKind::Walk, StepKind::Arrive]);
        }
        let here = r.route(&on(e, 0.4, &r), &on(e, 0.4, &r), &NORMAL).unwrap();
        assert!(here.dist_m == 0.0 && here.cost.secs(1.3) == 0.0 && kinds(&here) == vec![StepKind::Depart, StepKind::Arrive]);
        assert_eq!(r.one_to_many(&on(e, 0.4, &r), &[on(e, 0.4, &r)], &NORMAL, 0.0), vec![Some(WalkCost::default())]);
        for speed in [0.8f32, 1.3, 2.0] {
            let prof = WalkProfile::normal(speed);
            let path = r.route(&on(e, 0.5, &r), &on(st, 0.5, &r), &prof).unwrap();
            assert!(
                close(path.cost.var_m, 50.0 + 15.0 * STAIRS_FACTOR, 0.1)
                    && close(path.cost.secs(speed), (50.0 + 15.0 * STAIRS_FACTOR) / speed, 0.1)
                    && close(path.dist_m, 65.0, 0.1)
                    && path.stairs_up == 20
            );
            let m = r.one_to_many(&on(e, 0.5, &r), &[on(st, 0.5, &r), on(e, 0.1, &r)], &prof, 600.0);
            assert!(close(m[0].unwrap().var_m, path.cost.var_m, 0.01) && close(m[1].unwrap().var_m, 40.0, 0.05));
        }

        // Stairs / ramp / lift preference matrix.
        let go = |(r, top, bot): &(WalkRouter, u32, u32), prof: &WalkProfile| r.route(&on(*top, 0.5, r), &on(*bot, 0.5, r), prof);
        let h = halls(true, true, false);
        let p = go(&h, &NORMAL).unwrap();
        assert!(
            kinds(&p).contains(&StepKind::StairsDown)
                && close(p.cost.var_m, 20.0 + 10.0 * STAIRS_FACTOR, 0.2)
                && p.cost.fix_s == 0.0
                && (p.stairs_down, p.stairs_up, p.lifts) == (24, 0, 0)
        );
        let p = go(&h, &avoid()).unwrap();
        assert!(kinds(&p).contains(&StepKind::RampDown) && !kinds(&p).contains(&StepKind::StairsDown) && close(p.cost.var_m, 80.0, 0.5) && p.cost.fix_s == 0.0 && p.stairs_down == 0);
        assert!(kinds(&go(&h, &STEP_FREE).unwrap()).contains(&StepKind::RampDown));
        let h = halls(false, true, false);
        for prof in [avoid(), STEP_FREE] {
            let p = go(&h, &prof).unwrap();
            assert!(p.lifts == 1 && close(p.cost.fix_s, LIFT_S, 1e-3) && close(p.cost.var_m, 20.0 + 2.0 * 50f32.sqrt(), 0.3) && texts(&p).contains(&"Take the lift down to level \u{2212}1"));
        }
        assert!(kinds(&go(&h, &NORMAL).unwrap()).contains(&StepKind::StairsDown));
        let p = go(&h, &WalkProfile { lifts: false, ..avoid() }).unwrap();
        assert!(close(p.cost.var_m, 20.0 + 10.0 * STAIRS_FACTOR, 0.2) && p.cost.fix_s == 0.0);
        assert!(go(&h, &WalkProfile { lifts: false, ..STEP_FREE }).is_none());
        assert!(h.0.one_to_many(&on(h.1, 0.5, &h.0), &[on(h.2, 0.5, &h.0)], &WalkProfile { lifts: false, ..STEP_FREE }, 900.0)[0].is_none());
        let h = halls(false, false, true);
        let p = go(&h, &STEP_FREE).unwrap();
        assert_eq!(kinds(&p), vec![StepKind::Depart, StepKind::Walk, StepKind::RampDown, StepKind::Walk, StepKind::Arrive]);
        assert!(texts(&p)[2].contains("ramp beside the stairs down to level \u{2212}1") && p.stairs_down == 0 && close(p.cost.var_m, 20.0 + 10.0 * crate::net::RAMP_FACTOR, 0.2));
        assert!(kinds(&go(&h, &NORMAL).unwrap()).contains(&StepKind::StairsDown));

        // One-way escalator.
        let mut b = Gb::new();
        let n = b.nodes(&[(-20.0, 0.0), (0.0, 0.0), (11.0, 0.0), (30.0, 0.0)]);
        let (top, bot) = (b.edge(n[0], n[1], EdgeKind::Corridor), b.edge(n[2], n[3], EdgeKind::Corridor));
        b.lv(top, 2, 2);
        b.lv(bot, 0, 0);
        let esc = b.edge(n[2], n[1], EdgeKind::Escalator);
        b.lv(esc, 0, 2);
        b.fl(esc, EF_ONEWAY_AB | EF_UP_AB);
        let st = b.edge_via(n[1], n[2], EdgeKind::Steps, &[(5.0, 20.0)]);
        b.lv(st, 2, 0);
        b.fl(st, EF_UP_BA);
        b.e(st).steps = 60;
        let r = b.build();
        let up = r.route(&on(bot, 0.5, &r), &on(top, 0.5, &r), &NORMAL).unwrap();
        assert!(up.escalators == 1 && close(up.cost.fix_s, 11.0 / ESCALATOR_MPS, 0.05) && close(up.cost.var_m, 19.5, 0.1) && texts(&up).contains(&"Take the escalator up to level 1"));
        let down = r.route(&on(top, 0.5, &r), &on(bot, 0.5, &r), &NORMAL).unwrap();
        assert!((down.escalators, down.stairs_down) == (0, 60) && kinds(&down).contains(&StepKind::StairsDown));
        let mid = r.route(&on(esc, 0.5, &r), &on(bot, 0.5, &r), &NORMAL).unwrap();
        assert!(mid.escalators == 1 && mid.stairs_down == 60);
        let no_esc = r.route(&on(bot, 0.5, &r), &on(top, 0.5, &r), &WalkProfile { escalators: false, ..NORMAL }).unwrap();
        assert_eq!((no_esc.escalators, no_esc.stairs_up), (0, 60));

        // Lift node & lift shaft charged once, long lift & chain not pruned, reach is extent.
        let mut b = Gb::new();
        let l = b.node(0.0, 0.0); b.nflag(l, NF_ELEVATOR);
        let mut arm = |x, y, lv| {
            let nd = b.node(x, y);
            let e = b.edge(l, nd, EdgeKind::Corridor);
            b.lv(e, lv, lv)
        };
        let (w0, e0, n2, sm1) = (arm(-20.0, 0.0, 0), arm(20.0, 0.0, 0), arm(0.0, 20.0, 4), arm(0.0, -20.0, -2));
        let r = b.build();
        let p = r.route(&on(w0, 0.5, &r), &on(e0, 0.5, &r), &NORMAL).unwrap();
        assert!(p.lifts == 0 && p.cost.fix_s == 0.0 && close(p.cost.var_m, 20.0, 0.1));
        let p = r.route(&on(sm1, 0.5, &r), &on(n2, 0.5, &r), &NORMAL).unwrap();
        assert!(p.lifts == 1 && close(p.cost.fix_s, LIFT_S, 1e-3) && close(p.cost.var_m, 20.0, 0.1) && p.levels == vec![-2, -2, 4, 4] && p.geometry[1] == p.geometry[2]);
        assert_eq!(texts(&p), vec!["Start on level \u{2212}1, heading north", "Walk 10 m", "Take the lift up to level 2", "Walk 10 m", "Arrive at your destination on level 2"]);
        let lf = p.steps.iter().find(|s| s.kind == StepKind::Lift).unwrap();
        assert_eq!((lf.from, lf.to, lf.level, lf.to_level), (1, 2, -2, 4));
        assert!(r.route(&on(sm1, 0.5, &r), &on(n2, 0.5, &r), &WalkProfile { lifts: false, ..NORMAL }).is_none());
        let m = r.one_to_many(&on(sm1, 0.5, &r), &[on(n2, 0.5, &r), on(w0, 0.5, &r)], &NORMAL, 300.0);
        assert!(close(m[0].unwrap().fix_s, LIFT_S, 1e-3) && close(m[1].unwrap().fix_s, LIFT_S, 1e-3));

        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (1.0, 0.0), (2.0, 0.0), (2.0, 1.0), (-30.0, 0.0), (32.0, 0.0), (2.0, 31.0)]);
        for (a, c, la, lb) in [(0, 1, -2, 0), (1, 2, 0, 0), (1, 3, 0, 4)] { let e = b.edge(n[a], n[c], EdgeKind::Lift); b.lv(e, la, lb); }
        let (cm1, c0, c2) = (b.edge(n[4], n[0], EdgeKind::Corridor), b.edge(n[2], n[5], EdgeKind::Corridor), b.edge(n[3], n[6], EdgeKind::Corridor));
        b.lv(cm1, -2, -2);
        b.lv(c0, 0, 0);
        b.lv(c2, 4, 4);
        let r = b.build();
        for (to, lvl) in [(c0, "ground level"), (c2, "level 2")] {
            let p = r.route(&on(cm1, 0.5, &r), &on(to, 0.5, &r), &STEP_FREE).unwrap();
            assert!(p.lifts == 1 && close(p.cost.fix_s, LIFT_S, 1e-3) && close(p.cost.var_m, 30.0, 0.1) && texts(&p)[2] == format!("Take the lift up to {lvl}"));
        }
        assert!(r.route(&on(cm1, 0.5, &r), &on(c0, 0.5, &r), &WalkProfile { lifts: false, ..NORMAL }).is_none());

        let mut b = Gb::new();
        let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (10.0, 0.0), (310.0, 0.0), (320.0, 0.0), (330.0, 0.0)]);
        b.edge(n[0], n[1], EdgeKind::Corridor);
        let from = b.edge(n[1], n[2], EdgeKind::Corridor);
        b.edge_via(n[2], n[3], EdgeKind::Footway, &[(160.0, 30.0)]);
        let to = b.edge(n[3], n[4], EdgeKind::Corridor);
        b.edge(n[4], n[5], EdgeKind::Corridor);
        let lf = b.edge(n[0], n[5], EdgeKind::Lift); b.lv(lf, 0, 4);
        let r = b.build();
        assert_eq!(r.route(&on(from, 0.5, &r), &on(to, 0.5, &r), &NORMAL).unwrap().lifts, 1);
        assert!(close(r.one_to_many(&on(from, 0.5, &r), &[on(to, 0.5, &r)], &NORMAL, 900.0)[0].unwrap().fix_s, LIFT_S, 1e-3));

        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (-10.0, 0.0), (23.0, 0.0), (56.0, 0.0), (89.0, 0.0), (95.0, 0.0)]);
        b.edge(n[0], n[1], EdgeKind::Corridor);
        let from = b.edge(n[0], n[5], EdgeKind::Footway);
        for (a, c, la, lb) in [(1, 2, 0, 2), (2, 3, 2, 4), (3, 4, 4, 6)] { let e = b.edge(n[a], n[c], EdgeKind::Lift); b.lv(e, la, lb); }
        let to = b.edge(n[4], n[5], EdgeKind::Corridor);
        let r = b.build();
        assert_eq!(r.route(&on(from, 0.0, &r), &on(to, 0.0, &r), &NORMAL).unwrap().lifts, 1);

        let mut b = Gb::new();
        let doors: Vec<u32> = (0..8).map(|i| b.node((i % 2) as f32 * 2.0, (i / 2) as f32 * 0.7)).collect();
        for i in 0..8 { for j in i + 1..8 { let e = b.edge(doors[i], doors[j], EdgeKind::Lift); b.lv(e, i as Level2, j as Level2); } }
        let r = b.build();
        assert!(r.net.lift_reach_m.is_empty() && r.net.lift_slack_m < 3.0);
    }

    #[test]
    fn barriers_crossings_and_geometry_cut() {
        // Wheelchair barrier, rough surface, and stair-landing crumbs.
        let mut b = Gb::new();
        let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (50.0, 0.0), (100.0, 0.0), (110.0, 0.0)]);
        b.nflag(n[2], NF_NO_WHEELCHAIR);
        let start = b.edge(n[0], n[1], EdgeKind::Footway);
        let before = b.edge(n[1], n[2], EdgeKind::Footway);
        let after = b.edge(n[2], n[3], EdgeKind::Footway);
        let end = b.edge(n[3], n[4], EdgeKind::Footway);
        let detour = b.edge_via(n[1], n[3], EdgeKind::Footway, &[(50.0, 62.45)]);
        let r = b.build();
        let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
        assert!(close(r.route(&s, &t, &NORMAL).unwrap().dist_m, 120.0, 0.2) && close(r.route(&s, &t, &STEP_FREE).unwrap().dist_m, 180.0, 0.5));
        for (edge, want) in [(before, 35.0), (after, 195.0)] {
            let x = on(edge, 0.5, &r);
            assert!(close(r.route(&s, &x, &STEP_FREE).unwrap().dist_m, want, 0.5) && close(r.route(&x, &s, &STEP_FREE).unwrap().dist_m, want, 0.5));
            assert!(close(r.one_to_many(&s, &[x], &STEP_FREE, 900.0)[0].unwrap().var_m, want, 0.5) && close(r.one_to_many(&x, &[s], &STEP_FREE, 900.0)[0].unwrap().var_m, want, 0.5));
        }
        let c = r.components(&STEP_FREE);
        assert!(c[before as usize] == c[after as usize] && c[before as usize] == c[start as usize]);
        let mut g = (**r.graph()).clone(); g.edges[detour as usize].flags |= EF_WHEELCHAIR_NO;
        let r2 = WalkRouter::new(Arc::new(g));
        assert!(r2.route(&s, &t, &STEP_FREE).is_none() && r2.route(&s, &t, &NORMAL).is_some());
        assert!(r2.snap(pt(50.0, 60.0), &SnapOptions { profile: Some(STEP_FREE), max_dist_m: 10.0, ..Default::default() }).is_none());

        let mut b = Gb::new();
        let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (100.0, 0.0), (110.0, 0.0)]);
        let (start, rough, end) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Path), b.edge(n[2], n[3], EdgeKind::Footway));
        b.fl(rough, EF_ROUGH); b.edge_via(n[1], n[2], EdgeKind::Footway, &[(50.0, 40.0)]);
        let r = b.build();
        let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
        assert!(close(r.route(&s, &t, &NORMAL).unwrap().dist_m, 120.0, 0.2));
        let p = r.route(&s, &t, &STEP_FREE).unwrap();
        assert!(p.dist_m > 140.0 && close(p.cost.var_m, p.dist_m, 0.01));

        // Step-free snap skips stair landings, keeps isolated small pieces.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (200.0, 0.0), (205.0, 0.0), (211.0, 0.0), (216.0, 0.0), (416.0, 0.0), (0.0, 300.0), (30.0, 300.0)]);
        let (low, landing, high, alone) = (
            b.edge(n[0], n[1], EdgeKind::Footway),
            { b.edge(n[1], n[2], EdgeKind::Steps); b.edge(n[2], n[3], EdgeKind::Footway) },
            { b.edge(n[3], n[4], EdgeKind::Steps); b.edge(n[4], n[5], EdgeKind::Footway) },
            b.edge(n[6], n[7], EdgeKind::Footway),
        );
        let (r, at, o) = (b.build(), pt(208.0, 1.0), SnapOptions { max_dist_m: 50.0, ..Default::default() });
        assert!(r.snap(at, &o).unwrap().edge == landing && r.snap(at, &SnapOptions { profile: Some(NORMAL), ..o }).unwrap().edge == landing);
        for prof in [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }] {
            let s = r.snap(at, &SnapOptions { profile: Some(prof), ..o }).unwrap();
            assert!((s.edge == low || s.edge == high) && r.snap_candidates(at, &SnapOptions { profile: Some(prof), ..o }, 8).iter().all(|c| c.edge != landing));
        }
        assert_eq!(r.snap(pt(15.0, 301.0), &SnapOptions { profile: Some(STEP_FREE), ..o }).unwrap().edge, alone);

        // Split crossing wait charged once + unmarked/marked/signalled.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, -30.0), (0.0, 0.0), (0.0, 6.0), (0.0, 12.0), (0.0, 42.0), (-50.0, 6.0), (50.0, 6.0)]);
        let south = b.edge(n[0], n[1], EdgeKind::Sidewalk);
        let x1 = b.edge(n[1], n[2], EdgeKind::Crossing);
        let x2 = b.edge(n[2], n[3], EdgeKind::Crossing);
        let north = b.edge(n[3], n[4], EdgeKind::Sidewalk);
        let (rw, re) = (b.edge(n[5], n[2], EdgeKind::Road), b.edge(n[2], n[6], EdgeKind::Road));
        b.way(x1, 77);
        b.way(x2, 77);
        b.fl(x1, EF_SIGNALS);
        b.name(rw, "Bubenbergplatz");
        b.name(re, "Bubenbergplatz");
        let r = b.build();
        let p = r.route(&on(south, 0.5, &r), &on(north, 0.5, &r), &NORMAL).unwrap();
        assert!(close(p.cost.fix_s, CROSSING_SIGNAL_S, 0.01) && close(p.cost.var_m, 42.0, 0.1));
        assert_eq!(texts(&p), vec!["Head north", "Walk 15 m", "Cross Bubenbergplatz at the traffic lights", "Walk 15 m", "Arrive at your destination"]);
        assert!(p.steps[2].kind == StepKind::Cross && p.steps[2].name == "Bubenbergplatz" && close(p.steps[2].cost.fix_s, CROSSING_SIGNAL_S, 0.01));
        assert!(close(r.route(&on(south, 0.5, &r), &on(re, 0.5, &r), &NORMAL).unwrap().cost.fix_s, CROSSING_SIGNAL_S / 2.0, 0.01));
        assert!(close(r.one_to_many(&on(south, 0.5, &r), &[on(north, 0.5, &r)], &NORMAL, 300.0)[0].unwrap().fix_s, CROSSING_SIGNAL_S, 0.01));
        for (flags, wait, how) in [
            (0u16, CROSSING_UNMARKED_S, "Cross the street"),
            (EF_MARKED, CROSSING_MARKED_S, "Cross the street at the zebra crossing"),
            (EF_SIGNALS, CROSSING_SIGNAL_S, "Cross the street at the traffic lights"),
        ] {
            let mut b = Gb::new();
            let n = b.nodes(&[(0.0, 0.0), (30.0, 0.0), (40.0, 0.0), (70.0, 0.0)]);
            let (s, x, t) = (b.edge(n[0], n[1], EdgeKind::Sidewalk), b.edge(n[1], n[2], EdgeKind::Crossing), b.edge(n[2], n[3], EdgeKind::Sidewalk));
            b.fl(x, flags);
            let r = b.build();
            let p = r.route(&on(s, 0.0, &r), &on(t, 1.0, &r), &NORMAL).unwrap();
            assert!(close(p.cost.fix_s, wait, 0.01) && texts(&p)[2] == how);
        }

        // Geometry cut inside bent edges (forward and reversed).
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (60.0, 0.0), (60.0, 80.0), (100.0, 80.0)]);
        let (e0, e1, e2) = (b.edge_via(n[0], n[1], EdgeKind::Footway, &[(30.0, 10.0)]), b.edge_via(n[2], n[1], EdgeKind::Footway, &[(70.0, 40.0)]), b.edge(n[2], n[3], EdgeKind::Footway));
        let r = b.build();
        let (s, t) = (r.snap(pt(15.0, 6.0), &SnapOptions::default()).unwrap(), r.snap(pt(90.0, 81.0), &SnapOptions::default()).unwrap());
        assert_eq!((s.edge, t.edge), (e0, e2));
        let p = r.route(&s, &t, &NORMAL).unwrap();
        assert!(p.geometry.len() == 6 && p.geometry[0] == s.pos && p.geometry[5] == t.pos);
        for (idx, xy) in [(1, (30.0, 10.0)), (2, (60.0, 0.0)), (3, (70.0, 40.0)), (4, (60.0, 80.0))] {
            assert!(p.geometry[idx].dist_m(&pt(xy.0, xy.1)) < 0.02);
        }
        let g = r.graph();
        assert!(close(p.dist_m, g.edge_len_m(e0) * (1.0 - s.frac) + g.edge_len_m(e1) + g.edge_len_m(e2) * t.frac, 0.05));
        let q = r.route(&t, &s, &NORMAL).unwrap();
        let mut rev = q.geometry.clone(); rev.reverse();
        assert!(rev == p.geometry && close(q.dist_m, p.dist_m, 0.01));
    }

    #[test]
    fn random_consistency_concurrency_and_mmap_index() {
        // one_to_many == route + invariants + concurrency.
        let r = random_city(42, 16, 12);
        let (g, mut rng) = (r.graph().clone(), Rng(1234));
        let profiles = [NORMAL, WalkProfile::normal(0.9), avoid(), STEP_FREE, WalkProfile { lifts: false, escalators: false, ..NORMAL }];
        let (mut some, mut none) = (0, 0);
        for round in 0..12 {
            let (prof, from) = (profiles[round % profiles.len()], rng.pick(&g));
            let targets: Vec<Snap> = (0..60).map(|_| rng.pick(&g)).chain([from, Snap { frac: 1.0 - from.frac, ..from }]).collect();
            for (t, m) in targets.iter().zip(r.one_to_many(&from, &targets, &prof, 240.0)) {
                match (m, r.route(&from, t, &prof)) {
                    (Some(c), Some(p)) => { assert!(close(c.var_m, p.cost.var_m, 0.05) && close(c.fix_s, p.cost.fix_s, 0.05) && c.secs(prof.speed_mps) <= 240.01); some += 1; }
                    (None, Some(p)) => { assert!(p.cost.secs(prof.speed_mps) > 239.99); none += 1; }
                    (None, None) => none += 1,
                    (Some(c), None) => panic!("one_to_many found {c:?} but route did not"),
                }
            }
        }
        assert!(some > 150 && none > 20);

        // Route cost = sum of steps, geometry continuous.
        let (r, mut rng, mut n) = (random_city(11, 14, 10), Rng(77), 0);
        for i in 0..300 {
            let prof = if i % 3 == 0 { STEP_FREE } else { NORMAL };
            let o = SnapOptions { profile: Some(prof), exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() };
            let (Some(s), Some(t)) = (r.snap(pt(rng.next() * 520.0, rng.next() * 360.0), &o), r.snap(pt(rng.next() * 520.0, rng.next() * 360.0), &o)) else { continue };
            let Some(p) = r.route(&s, &t, &prof) else { continue };
            n += 1;
            let drawn: f32 = p.geometry.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
            assert!(
                p.geometry.len() == p.levels.len()
                    && p.geometry[0].dist_m(&s.pos) < 0.05
                    && p.geometry.last().unwrap().dist_m(&t.pos) < 0.05
                    && close(drawn, p.dist_m, 0.5 + p.dist_m * 0.002)
            );
            let (mut var, mut fix, mut dist, mut at) = (0.0, 0.0, 0.0, 0u32);
            for st in &p.steps {
                assert!((st.from == at || (st.from == st.to && st.from <= at + 1)) && st.to >= st.from);
                at = st.to;
                var += st.cost.var_m;
                fix += st.cost.fix_s;
                dist += st.dist_m;
            }
            assert!(at as usize == p.geometry.len() - 1 && close(var, p.cost.var_m, 0.05) && close(fix, p.cost.fix_s, 0.05) && close(dist, p.dist_m, 0.05));
            assert!(p.steps.first().unwrap().kind == StepKind::Depart && p.steps.last().unwrap().kind == StepKind::Arrive);
        }
        assert!(n > 200);

        // Concurrent queries.
        let r = Arc::new(random_city(5, 14, 10));
        let o = SnapOptions { exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() };
        let (s, targets) = (r.snap(pt(100.0, 100.0), &o).unwrap(), (0..40).filter_map(|i| r.snap(pt(13.0 * i as f32, 9.0 * i as f32), &o)).collect::<Vec<_>>());
        let want = r.one_to_many(&s, &targets, &NORMAL, 500.0);
        std::thread::scope(|sc| {
            for _ in 0..8 {
                sc.spawn(|| for _ in 0..50 {
                    assert_eq!(r.one_to_many(&s, &targets, &NORMAL, 500.0), want);
                    for (t, w) in targets.iter().zip(&want).take(5) {
                        assert_eq!(r.route(&s, t, &NORMAL).map(|p| p.cost.var_m.round()), w.map(|c| c.var_m.round()));
                    }
                });
            }
        });

        // Multi-source / multi-target agreement and bound slack with source offset.
        let r = random_city(7, 12, 10);
        let (g, mut rng, mut checked) = (r.graph().clone(), Rng(99), 0);
        for _ in 0..8 {
            let (a, b, targets) = (rng.pick(&g), rng.pick(&g), (0..30).map(|_| rng.pick(&g)).collect::<Vec<_>>());
            let one = r.one_to_many(&a, &targets, &NORMAL, 3600.0);
            let shifted = r.many_to_many(&[(a, 12.0, 0.0)], &targets, &NORMAL, 3600.0);
            let steered = r.many_to_many(&[(b, 0.0, 100_000.0), (a, 0.0, 0.0)], &targets, &NORMAL, 3600.0);
            for k in 0..targets.len() {
                match (one[k], shifted[k], steered[k]) {
                    (Some(o), Some(s), Some(t)) => {
                        assert!(
                            close(s.var_m, o.var_m + 12.0, 0.05)
                                && close(s.fix_s, o.fix_s, 0.05)
                                && close(t.var_m, o.var_m, 0.05)
                                && close(t.fix_s, o.fix_s, 0.05)
                        );
                        checked += 1;
                    }
                    (None, _, None) => {}
                    x => panic!("{x:?}"),
                }
            }
        }
        assert!(checked > 100);

        let (r, mut rng, mut checked) = (random_city(11, 12, 10), Rng(5), 0);
        let g = r.graph().clone();
        for round in 0..10 {
            let prof = if round % 2 == 0 { NORMAL } else { avoid() };
            let froms: Vec<_> = (0..4).map(|k| (rng.pick(&g), 7.0 * k as f32, if k == 2 { 20.0 } else { 0.0 })).collect();
            let targets: Vec<_> = (0..20).map(|_| rng.pick(&g)).collect();
            for ((t, m), w) in targets.iter().zip(r.many_to_many(&froms, &targets, &prof, 3600.0)).zip(r.many_to_many_raw(&froms, &targets, &prof, 3600.0)) {
                match (m, r.route_between(&froms, &[(*t, 0.0, 0.0)], &prof)) {
                    (Some(c), Some((i, _, p, gen))) => {
                        let (j, cj, gj) = w.unwrap();
                        assert!(
                            close(c.var_m, p.cost.var_m + froms[i].1, 0.05)
                                && close(c.fix_s, p.cost.fix_s, 0.05)
                                && close(gj, gen, 0.05)
                                && close(cj.var_m, c.var_m, 0.05)
                                && (j == i || close(gj, gen, 0.01))
                        );
                        checked += 1;
                    }
                    (None, None) => {}
                    (a, b) => panic!("{a:?} vs {:?}", b.map(|x| x.0)),
                }
            }
        }
        assert!(checked > 100);

        let (r, mut rng, mut checked) = (random_city(12, 12, 10), Rng(9), 0);
        let g = r.graph().clone();
        for round in 0..40 {
            let prof = if round % 2 == 0 { NORMAL } else { avoid() };
            let froms: Vec<_> = (0..3).map(|k| (rng.pick(&g), 5.0 * k as f32, 0.0)).collect();
            let tos: Vec<_> = (0..4).map(|k| (rng.pick(&g), 9.0 * k as f32, if k == 1 { 30.0 } else { 0.0 })).collect();
            let each: Vec<_> = tos.iter().map(|t| r.route_between(&froms, std::slice::from_ref(t), &prof).map(|x| x.3)).collect();
            let best = each.iter().flatten().copied().fold(f32::INFINITY, f32::min);
            match r.route_between(&froms, &tos, &prof) {
                Some((_, j, _, c)) => { assert!(close(c, best, 0.05) && close(each[j].unwrap(), c, 0.05)); checked += 1; }
                None => assert!(best.is_infinite()),
            }
        }
        assert!(checked > 20);

        let (r, mut rng, mut checked) = (random_city(13, 12, 10), Rng(21), 0);
        let g = r.graph().clone();
        for round in 0..20 {
            let (prof, from, targets) = (if round % 2 == 0 { NORMAL } else { avoid() }, rng.pick(&g), (0..40).map(|_| rng.pick(&g)).collect::<Vec<_>>());
            for max in [60.0, 200.0, 600.0] {
                for (p, q) in r.one_to_many(&from, &targets, &prof, max).into_iter().zip(r.many_to_many_raw(&[(from, 80.0, 0.0)], &targets, &prof, max)) {
                    if let Some(p) = p { assert!(close(q.unwrap().1.var_m, p.var_m + 80.0, 0.05)); checked += 1; }
                }
            }
        }
        assert!(checked > 50);

        // In-place WalkIndex roundtrip.
        let r = random_city(7, 14, 10);
        let g = r.graph().clone();
        let dir = std::env::temp_dir().join(format!("kante-walkindex-test-{}", std::process::id()));
        let p = dir.join("walkindex.bin");
        kante_core::io::save(&p, WALKINDEX_SCHEMA, &WalkRouter::index(&g)).unwrap();
        let r2 = WalkRouter::with_index(g.clone(), kante_core::io::load(&p, WALKINDEX_SCHEMA).unwrap()).unwrap();
        let (mut rng, mut found) = (Rng(99), 0);
        for round in 0..40 {
            let (prof, a, b) = ([NORMAL, STEP_FREE, avoid()][round % 3], rng.pick(&g), rng.pick(&g));
            let (x, y) = (r.route(&a, &b, &prof), r2.route(&a, &b, &prof));
            assert_eq!(format!("{x:?}"), format!("{y:?}"));
            found += usize::from(x.is_some());
            let opts = SnapOptions { max_dist_m: 200.0, profile: Some(prof), ..Default::default() };
            assert_eq!(format!("{:?}", r.snap_candidates(g.edge_geom(a.edge)[0], &opts, 5)), format!("{:?}", r2.snap_candidates(g.edge_geom(a.edge)[0], &opts, 5)));
        }
        assert!(found > 20);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn instructions_and_level_joins() {
        // Full station walk + reverse.
        let mut b = Gb::new();
        let n = b.nodes(&[
            (0.0, 0.0), (120.0, 0.0), (120.0, 5.0), (120.0, 10.0), (120.0, 13.0), (120.0, 30.0),
            (120.0, 40.0), (300.0, 40.0), (300.0, 52.0), (300.0, 55.0), (360.0, 55.0),
            (60.0, 5.0), (180.0, 5.0), (100.0, 40.0), (320.0, 40.0), (240.0, 55.0),
        ]);
        let street = b.edge(n[0], n[1], EdgeKind::Sidewalk);
        b.name(street, "Neuengasse");
        for (i, (p, q)) in [(1, 2), (2, 3)].into_iter().enumerate() {
            let x = b.edge(n[p], n[q], EdgeKind::Crossing);
            b.fl(x, if i == 0 { EF_SIGNALS } else { 0 });
            b.way(x, 500);
        }
        for (p, q) in [(11, 2), (2, 12)] {
            let e = b.edge(n[p], n[q], EdgeKind::RoadBusy);
            b.name(e, "Bubenbergplatz");
        }
        b.edge(n[3], n[4], EdgeKind::Footway);
        b.nflag(n[4], NF_ENTRANCE);
        let hall = b.edge(n[4], n[5], EdgeKind::Corridor);
        b.lv(hall, 0, 0);
        b.fl(hall, EF_INDOOR);
        let st = b.edge(n[6], n[5], EdgeKind::Steps);
        b.lv(st, -2, 0);
        b.fl(st, EF_INDOOR | EF_UP_AB);
        b.e(st).steps = 24;
        let tun = b.edge(n[6], n[7], EdgeKind::Footway);
        b.lv(tun, -2, -2);
        b.fl(tun, EF_INDOOR | EF_TUNNEL);
        b.name(tun, "Christoffelunterführung");
        for (p, q) in [(13, 6), (7, 14)] {
            let e = b.edge(n[p], n[q], EdgeKind::Footway);
            b.lv(e, -2, -2);
            b.fl(e, EF_INDOOR | EF_TUNNEL);
        }
        let esc = b.edge(n[7], n[8], EdgeKind::Escalator);
        b.lv(esc, -2, 0);
        b.fl(esc, EF_ONEWAY_AB | EF_UP_AB | EF_INDOOR);
        let link = b.edge(n[8], n[9], EdgeKind::Footway);
        b.lv(link, 0, 0);
        let plat = b.edge(n[9], n[10], EdgeKind::Platform);
        b.lv(plat, 0, 0);
        let pw = b.edge(n[15], n[9], EdgeKind::Platform);
        b.lv(pw, 0, 0);
        let r = b.build();
        let p = r.route(&on(street, 0.0, &r), &on(plat, 1.0, &r), &NORMAL).unwrap();
        assert_eq!(texts(&p), vec![
            "Head east", "Walk 120 m along Neuengasse", "Turn left and cross Bubenbergplatz at the traffic lights",
            "Go through the entrance into the building", "Walk 17 m", "Take the stairs down to level \u{2212}1 (24 steps)",
            "Turn right and walk 180 m through Christoffelunterführung", "Turn left and take the escalator up to ground level",
            "Turn right and walk 60 m along the platform", "Arrive at your destination",
        ]);
        assert_eq!(kinds(&p), vec![
            StepKind::Depart, StepKind::Walk, StepKind::Cross, StepKind::Enter, StepKind::Walk,
            StepKind::StairsDown, StepKind::Walk, StepKind::EscalatorUp, StepKind::Platform, StepKind::Arrive,
        ]);
        assert!(
            (p.stairs_down, p.stairs_up, p.escalators, p.lifts) == (24, 0, 1, 0)
                && p.steps[1].name == "Neuengasse"
                && close(p.steps[1].dist_m, 120.0, 0.1)
                && p.steps[1].level == LEVEL_NONE
        );
        assert!((p.steps[5].level, p.steps[5].to_level) == (0, -2) && close(p.steps[5].cost.var_m, 10.0 * STAIRS_FACTOR, 0.1));
        assert_eq!((p.steps[6].level, p.steps[6].to_level, p.steps[6].name.as_str()), (-2, -2, "Christoffelunterführung"));
        assert!(close(p.steps[7].dist_m, 15.0, 0.1) && close(p.steps[2].dist_m, 13.0, 0.1) && close(p.cost.fix_s, CROSSING_SIGNAL_S + 12.0 / ESCALATOR_MPS, 0.05));
        assert!(p.levels.first() == Some(&LEVEL_NONE) && p.levels.last() == Some(&0) && p.levels.contains(&-2));
        assert!(r.route(&on(street, 0.0, &r), &on(plat, 1.0, &r), &STEP_FREE).is_none());
        let tun_s = r.snap(pt(200.0, 40.0), &SnapOptions { level: Some(-2), ..Default::default() }).unwrap();
        assert_eq!(texts(&r.route(&tun_s, &on(street, 0.0, &r), &NORMAL).unwrap()), vec![
            "Start on level \u{2212}1, heading west", "Walk 80 m through Christoffelunterführung",
            "Turn left and take the stairs up to ground level (24 steps)", "Walk 17 m", "Exit the building",
            "Cross Bubenbergplatz at the traffic lights", "Turn right and walk 120 m along Neuengasse", "Arrive at your destination",
        ]);

        // Merge gentle bends & unnamed gap + formatting helpers.
        let mut b = Gb::new();
        let xs = [(0.0, 0.0), (30.0, 0.0), (60.0, 4.0), (65.0, 4.0), (95.0, 2.0), (125.0, 2.0), (125.0, 62.0)];
        let n = b.nodes(&xs);
        let (mut first, mut last) = (0, 0);
        for i in 0..6 {
            let e = b.edge(n[i], n[i + 1], EdgeKind::Footway);
            if i == 0 { first = e; } last = e;
            if i < 5 && i != 2 { b.name(e, "Aarbergergasse"); } else if i == 5 { b.name(e, "Speichergasse"); }
            if i > 0 { let s = b.node(xs[i].0, xs[i].1 - 25.0); b.edge(n[i], s, EdgeKind::Footway); }
        }
        let r = b.build();
        assert_eq!(texts(&r.route(&on(first, 0.0, &r), &on(last, 1.0, &r), &NORMAL).unwrap()), vec![
            "Head east", "Walk 130 m along Aarbergergasse", "Turn left and walk 60 m along Speichergasse", "Arrive at your destination",
        ]);
        assert_eq!((steps::fmt_level(-3), steps::fmt_level(1), steps::fmt_level(4)), ("\u{2212}1.5".into(), "0.5".into(), "2".into()));
        assert_eq!((steps::fmt_dist(0.3), steps::fmt_dist(17.4), steps::fmt_dist(63.0), steps::fmt_dist(287.0)), ("1 m".into(), "17 m".into(), "65 m".into(), "290 m".into()));

        // Ramp & split stair flights.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (20.0, 0.0), (26.0, 0.0), (28.0, 0.0), (34.0, 0.0), (54.0, 0.0), (94.0, 0.0), (114.0, 0.0)]);
        let (a, f1, land, f2) = (b.edge(n[0], n[1], EdgeKind::Corridor), b.edge(n[1], n[2], EdgeKind::Steps), b.edge(n[2], n[3], EdgeKind::Footway), b.edge(n[3], n[4], EdgeKind::Steps));
        let (c, ramp, d) = (b.edge(n[4], n[5], EdgeKind::Corridor), b.edge(n[5], n[6], EdgeKind::Footway), b.edge(n[6], n[7], EdgeKind::Corridor));
        for (e, la, lb) in [(a, 0, 0), (f1, 0, 1), (land, 1, 1), (f2, 1, 2), (c, 2, 2), (ramp, 2, 4), (d, 4, 4)] { b.lv(e, la, lb); }
        for f in [f1, f2] { b.e(f).steps = 9; b.fl(f, EF_UP_AB); }
        let r = b.build();
        let p = r.route(&on(a, 0.0, &r), &on(d, 1.0, &r), &NORMAL).unwrap();
        assert_eq!(p.stairs_up, 18);
        assert_eq!(texts(&p), vec![
            "Head east", "Walk 20 m", "Take the stairs up to level 1 (18 steps)",
            "Walk 20 m", "Take the ramp up to level 2 (40 m)", "Walk 20 m", "Arrive at your destination on level 2",
        ]);
        let q = r.route(&on(d, 1.0, &r), &on(a, 0.0, &r), &NORMAL).unwrap();
        assert!(
            q.stairs_down == 18
                && kinds(&q)[2] == StepKind::RampDown
                && texts(&q)[2] == "Take the ramp down to level 1 (40 m)"
                && texts(&q)[4] == "Take the stairs down to ground level (18 steps)"
        );

        // Open area + unmapped level jump + single-level stairs.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (80.0, 40.0), (80.0, 70.0), (80.0, 100.0), (80.0, 110.0), (80.0, 140.0), (120.0, 0.0)]);
        let street = b.edge(n[0], n[1], EdgeKind::Sidewalk);
        b.name(street, "Neuengasse");
        for (p, q, nm) in [(1, 2, true), (2, 3, true), (2, 8, false)] {
            let e = b.edge(n[p], n[q], EdgeKind::Pedestrian);
            b.fl(e, EF_AREA);
            b.way(e, 900);
            if nm { b.name(e, "Bahnhofplatz"); }
        }
        let up = b.edge(n[3], n[4], EdgeKind::Corridor);
        let lo = b.edge(n[4], n[5], EdgeKind::Corridor);
        let st = b.edge(n[5], n[6], EdgeKind::Steps);
        let out = b.edge(n[6], n[7], EdgeKind::Footway);
        b.lv(up, -2, -2);
        b.fl(up, EF_INDOOR | EF_TUNNEL);
        b.lv(lo, -4, -4);
        b.fl(lo, EF_INDOOR | EF_TUNNEL);
        b.lv(st, -4, -4);
        b.fl(st, EF_UP_AB | EF_INDOOR);
        b.e(st).steps = 30;
        let r = b.build();
        let p = r.route(&on(street, 0.0, &r), &on(out, 1.0, &r), &NORMAL).unwrap();
        assert_eq!((p.stairs_up, p.unmapped_level_changes), (30, 1));
        assert_eq!(texts(&p), vec![
            "Head east", "Walk 40 m along Neuengasse", "Walk 80 m across Bahnhofplatz",
            "Walk 30 m through the underpass", "Go down to level \u{2212}2 (stairs or lift not mapped)",
            "Walk 30 m through the underpass", "Take the stairs up (30 steps)", "Walk 30 m", "Arrive at your destination",
        ]);
        let j = p.steps.iter().find(|s| s.text.starts_with("Go down")).unwrap();
        assert!(
            (j.kind, j.level, j.to_level, j.dist_m) == (StepKind::Walk, -2, -4, 0.0)
                && p.geometry[j.from as usize] == p.geometry[j.to as usize]
                && (p.levels[j.from as usize], p.levels[j.to as usize]) == (-2, -4)
        );

        // Short platform folding & crossing named from kerb.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (3.0, 0.0), (43.0, 0.0), (43.0, 6.0), (43.0, 36.0), (83.0, 0.0)]);
        let (plat, road, road2) = (b.edge(n[0], n[1], EdgeKind::Platform), b.edge(n[1], n[2], EdgeKind::Road), b.edge(n[2], n[5], EdgeKind::Road));
        let (x, far) = (b.edge(n[2], n[3], EdgeKind::Crossing), b.edge(n[3], n[4], EdgeKind::Sidewalk));
        b.name(plat, "Bern Bahnhof");
        b.name(road, "Bubenbergplatz");
        b.name(road2, "Bubenbergplatz");
        b.fl(x, EF_MARKED);
        let r = b.build();
        let p = r.route(&on(plat, 0.0, &r), &on(far, 1.0, &r), &NORMAL).unwrap();
        assert!(close(p.cost.fix_s, CROSSING_MARKED_S, 0.01));
        assert_eq!(texts(&p), vec!["Head east", "Walk 45 m along Bubenbergplatz", "Turn left and cross Bubenbergplatz at the zebra crossing", "Walk 30 m", "Arrive at your destination"]);
        let mut g2 = (**r.graph()).clone(); g2.edges[road as usize].name = 0;
        let r2 = WalkRouter::new(Arc::new(g2));
        assert_eq!(texts(&r2.route(&on(plat, 0.0, &r2), &on(road, 1.0, &r2), &NORMAL).unwrap()), vec!["Head east", "Walk 45 m along the road", "Arrive at your destination"]);
        let q = r.route(&on(far, 1.0, &r), &on(plat, 0.0, &r), &NORMAL).unwrap();
        assert_eq!(texts(&q), vec!["Head south", "Walk 30 m", "Cross Bubenbergplatz at the zebra crossing", "Turn right and walk 45 m along Bubenbergplatz", "Arrive at your destination"]);
        assert!(close(q.steps.iter().map(|s| s.dist_m).sum(), q.dist_m, 0.1));

        // Short end-walk folding, repeated-name Continue, untagged lift target, hall vs square.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (2.0, 0.0), (42.0, 0.0), (42.0, 40.0), (42.0, 40.0), (42.0, 70.0), (42.0, 76.0), (82.0, 0.0)]);
        let first = b.edge(n[0], n[1], EdgeKind::Sidewalk);
        let a = b.edge(n[1], n[2], EdgeKind::Corridor);
        let c = b.edge(n[2], n[3], EdgeKind::Corridor);
        let spur = b.edge(n[2], n[7], EdgeKind::Corridor);
        b.edge(n[3], n[4], EdgeKind::Lift);
        let (st2, plat) = (b.edge(n[4], n[5], EdgeKind::Footway), b.edge(n[5], n[6], EdgeKind::Platform));
        b.name(first, "Kurzgasse");
        b.name(st2, "Obere Gasse");
        b.nflag(n[3], NF_ELEVATOR);
        b.nflag(n[4], NF_ELEVATOR);
        b.fl(spur, EF_INDOOR);
        for e in [a, c] {
            b.name(e, "Passage");
            b.fl(e, EF_INDOOR);
        }
        let r = b.build();
        let p = r.route(&on(first, 0.0, &r), &on(plat, 1.0, &r), &NORMAL).unwrap();
        assert!(
            p.lifts == 1
                && close(p.steps.iter().map(|s| s.cost.var_m).sum(), p.cost.var_m, 0.1)
                && close(p.steps[0].dist_m, 2.0, 0.1)
                && p.steps[0].to > 0
                && p.steps[1].from == p.steps[0].to
        );
        assert_eq!(texts(&p), vec![
            "Head east", "Enter the building", "Walk 40 m through Passage", "Turn left and continue for 40 m",
            "Take the lift to Obere Gasse", "Walk 30 m along Obere Gasse", "Walk 6 m along the platform", "Arrive at your destination",
        ]);
        let mut g = (**r.graph()).clone();
        for e in [a, c, spur] { (g.edges[e as usize].level_a, g.edges[e as usize].level_b) = (-2, -2); }
        let r2 = WalkRouter::new(Arc::new(g));
        assert!(texts(&r2.route(&on(first, 0.0, &r2), &on(plat, 1.0, &r2), &NORMAL).unwrap()).contains(&"Take the lift up to ground level"));
        assert!(texts(&r2.route(&on(plat, 1.0, &r2), &on(a, 0.5, &r2), &NORMAL).unwrap()).contains(&"Take the lift down to level \u{2212}1"));
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (30.0, 0.0), (60.0, 0.0)]);
        let (hall, out) = (b.edge(n[0], n[1], EdgeKind::Pedestrian), b.edge(n[1], n[2], EdgeKind::Pedestrian));
        b.fl(hall, EF_AREA | EF_COVERED);
        b.fl(out, EF_AREA);
        b.way(hall, 1);
        b.way(out, 2);
        let r = b.build();
        assert_eq!(texts(&r.route(&on(hall, 0.0, &r), &on(hall, 1.0, &r), &NORMAL).unwrap())[1], "Walk 30 m across the hall");
        assert_eq!(texts(&r.route(&on(out, 0.0, &r), &on(out, 1.0, &r), &NORMAL).unwrap())[1], "Walk 30 m across the square");

        // Glued floors (with & without ramp) and floor-join edge cases.
        let glued = |ramp: bool| {
            let mut b = Gb::new();
            let n = b.nodes(&[(0.0, 0.0), (40.0, 0.0), (80.0, 0.0)]);
            let (u, pl) = (b.edge(n[0], n[1], EdgeKind::Corridor), b.edge(n[1], n[2], EdgeKind::Platform));
            b.lv(u, -2, -2);
            b.fl(u, EF_INDOOR | EF_TUNNEL);
            b.lv(pl, 0, 0);
            if ramp {
                let (c, d) = (b.node(0.0, 10.0), b.node(40.0, 10.0));
                let s = b.edge(n[0], c, EdgeKind::Corridor);
                b.lv(s, -2, -2);
                b.fl(s, EF_INDOOR | EF_TUNNEL);
                let up = b.edge(c, d, EdgeKind::Footway);
                b.lv(up, -2, 0);
                let bk = b.edge(d, n[2], EdgeKind::Platform);
                b.lv(bk, 0, 0);
            }
            (b.build(), u, pl)
        };
        let (r, under, plat) = glued(true);
        assert!(r.level_joins().len() == 1 && (r.level_joins()[0].kind, &r.level_joins()[0].levels) == (LevelJoinKind::Levels, &vec![-2, 0]));
        let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));
        let p = r.route(&s, &t, &NORMAL).unwrap();
        assert_eq!(texts(&p), vec![
            "Start on level \u{2212}1, heading east", "Walk 20 m through the underpass",
            "Go up to ground level (stairs or lift not mapped)", "Walk 20 m along the platform", "Arrive at your destination",
        ]);
        assert!(
            (p.unmapped_level_changes, p.stairs_up, p.lifts) == (1, 0, 0)
                && close(p.dist_m, 40.0, 0.2)
                && close(p.cost.var_m, 40.0 + 2.0 * crate::net::JUMP_M_PER_HALF_LEVEL * STAIRS_FACTOR, 0.2)
        );
        let m = r.one_to_many(&s, &[t], &NORMAL, 600.0)[0].unwrap();
        assert!(close(m.var_m, p.cost.var_m, 0.2) && close(m.fix_s, p.cost.fix_s, 0.1));
        for prof in [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }] {
            for (x, y) in [(s, t), (t, s)] {
                let q = r.route(&x, &y, &prof).unwrap();
                assert!(q.unmapped_level_changes == 0 && close(q.dist_m, 131.2, 1.0));
                assert!(q.steps.iter().any(|st| matches!(st.kind, StepKind::RampUp | StepKind::RampDown)) && texts(&q).iter().all(|x| !x.contains("not mapped")));
            }
        }
        assert_eq!(r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes, 0);
        let (r, under, plat) = glued(false);
        let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));
        assert!(r.route(&s, &t, &STEP_FREE).is_none() && r.route(&t, &s, &STEP_FREE).is_none() && r.one_to_many(&s, &[t], &STEP_FREE, 900.0) == vec![None]);
        let c = r.components(&STEP_FREE);
        assert_ne!(c[under as usize], c[plat as usize]);
        assert!(
            texts(&r.route(&t, &s, &NORMAL).unwrap()).contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)")
                && r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes == 1
        );

        // Car-park ramp, bridge-to-approach vs bridge-to-tunnel, street-over-tunnel vs arcade.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (40.0, 0.0), (80.0, 0.0)]);
        let (lo, hi) = (b.edge(n[0], n[1], EdgeKind::Road), b.edge(n[1], n[2], EdgeKind::Road));
        b.lv(lo, -4, -4);
        b.lv(hi, -2, -2);
        let r = b.build();
        assert!(r.level_joins().is_empty() && close(r.route(&on(lo, 0.5, &r), &on(hi, 0.5, &r), &STEP_FREE).unwrap().dist_m, 40.0, 0.2));

        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (80.0, 40.0), (40.0, 40.0), (120.0, 40.0)]);
        let (approach, bridge, tunnel) = (b.edge(n[0], n[1], EdgeKind::Path), b.edge(n[1], n[2], EdgeKind::Path), b.edge(n[2], n[3], EdgeKind::Footway));
        b.lv(bridge, 2, 2);
        b.fl(bridge, EF_BRIDGE);
        b.lv(tunnel, -2, -2);
        b.fl(tunnel, EF_TUNNEL);
        b.way(tunnel, 7);
        for (p, q) in [(4, 3), (3, 5)] {
            let e = b.edge(n[p], n[q], EdgeKind::Sidewalk);
            b.way(e, 8);
        }
        let r = b.build();
        assert!(r.level_joins().iter().map(|j| j.node).collect::<Vec<_>>() == vec![n[2]] && r.route(&on(approach, 0.0, &r), &on(bridge, 1.0, &r), &STEP_FREE).is_some());
        let c = r.components(&STEP_FREE);
        assert_eq!(c[tunnel as usize], c[tunnel as usize + 1]);

        let x_graph = |flags: u16| {
            let mut b = Gb::new();
            let n = b.nodes(&[(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (40.0, 20.0), (40.0, -20.0)]);
            let t0 = b.edge(n[0], n[1], EdgeKind::Corridor);
            let t1 = b.edge(n[1], n[2], EdgeKind::Corridor);
            for e in [t0, t1] {
                b.lv(e, -2, -2);
                b.fl(e, flags);
                b.way(e, 5);
            }
            let (cross, foot) = (b.edge(n[3], n[1], EdgeKind::Crossing), b.edge(n[1], n[4], EdgeKind::Footway));
            (b.build(), t0, cross, foot)
        };
        let (r, tun, cross, foot) = x_graph(EF_TUNNEL);
        assert!(r.level_joins().len() == 1 && r.level_joins()[0].kind == LevelJoinKind::StreetOverTunnel && r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &STEP_FREE).is_none());
        let over = r.route(&on(cross, 0.0, &r), &on(foot, 1.0, &r), &STEP_FREE).unwrap();
        assert!(close(over.dist_m, 40.0, 0.2) && over.unmapped_level_changes == 0);
        assert!(texts(&r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &NORMAL).unwrap()).contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)"));
        assert!(texts(&r.route(&on(tun, 0.0, &r), &on(cross, 0.0, &r), &NORMAL).unwrap()).contains(&"Go up to ground level (stairs or lift not mapped)"));
        let (r, tun, cross, _) = x_graph(EF_TUNNEL | EF_COVERED);
        assert!(r.level_joins().is_empty() && r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &STEP_FREE).is_some());
    }

    #[test]
    fn hills_and_backwards_search() {
        let (r, s, e, hill) = hill_world(HILL, 330.0);
        let (from, to, ignore) = (on(s, 0.0, &r), on(e, 1.0, &r), WalkProfile { hills: HillsPref::Ignore, ..NORMAL });
        let p = r.route(&from, &to, &ignore).unwrap();
        assert!(over_hill(&p, &r, hill) && close(p.cost.var_m, 350.0, 0.5) && close(p.climb_m, 12.0, 0.1) && close(p.descent_m, 12.0, 0.1));
        let p = r.route(&from, &to, &NORMAL).unwrap();
        assert!(!over_hill(&p, &r, hill) && p.climb_m == 0.0 && close(p.cost.var_m, 370.0, 1.0));
        let p = r.route(&to, &from, &ignore).unwrap();
        assert!(over_hill(&p, &r, hill) && close(p.cost.var_m, 350.0, 0.5));
        assert!(close(r.one_to_many(&from, &[to], &NORMAL, 900.0)[0].unwrap().var_m, 370.0, 1.0) && close(r.one_to_many(&from, &[to], &ignore, 900.0)[0].unwrap().var_m, 350.0, 0.5));

        let (r, s, e, hill) = hill_world(HILL, 400.0);
        let (from, to, avoid_h) = (on(s, 0.0, &r), on(e, 1.0, &r), WalkProfile { hills: HillsPref::Avoid, ..NORMAL });
        assert!(over_hill(&r.route(&from, &to, &NORMAL).unwrap(), &r, hill) && !over_hill(&r.route(&from, &to, &avoid_h).unwrap(), &r, hill));
        assert!(over_hill(&r.route(&from, &to, &STEP_FREE).unwrap(), &r, hill) && !over_hill(&r.route(&from, &to, &WalkProfile { hills: HillsPref::Avoid, ..STEP_FREE }).unwrap(), &r, hill));
        let (r2, s2, e2, hill2) = hill_world(EdgeSlope { steep_dm: [600, 600], ..HILL }, 400.0);
        let (f2, t2) = (on(s2, 0.0, &r2), on(e2, 1.0, &r2));
        assert!(over_hill(&r2.route(&f2, &t2, &NORMAL).unwrap(), &r2, hill2) && !over_hill(&r2.route(&f2, &t2, &STEP_FREE).unwrap(), &r2, hill2));
        assert!(over_hill(&r2.route(&f2, &t2, &WalkProfile { hills: HillsPref::Ignore, ..STEP_FREE }).unwrap(), &r2, hill2));
        assert!(close(r.one_to_many(&from, &[to], &avoid_h, 900.0)[0].unwrap().var_m, 440.0, 2.0));

        // No slopes -> flat.
        let (r, s, e, _) = hill_world(HILL, 330.0);
        let mut g = (**r.graph()).clone(); g.slopes = Slopes::empty();
        let r = WalkRouter::new(Arc::new(g));
        let p = r.route(&on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL).unwrap();
        assert!(close(p.cost.var_m, 340.0, 0.5) && p.climb_m == 0.0);

        // Backwards search times slopes & escalators as walked.
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (150.0, 0.0), (300.0, 0.0)]);
        let (up, flat) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Footway));
        b.g.slopes = Slopes::from_edges(&[EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 20], effort_dm: [400, 0], steep_dm: [0, 0] }, EdgeSlope::default()]);
        let r = b.build();
        let (a, z) = (on(up, 0.0, &r), on(flat, 1.0, &r));
        let fwd = r.one_to_many(&a, &[z], &ignore, 900.0)[0].unwrap();
        let back = r.one_to_many(&z, &[a], &WalkProfile { backwards: true, ..ignore }, 900.0)[0].unwrap();
        let down = r.one_to_many(&z, &[a], &ignore, 900.0)[0].unwrap();
        assert!(close(fwd.var_m, back.var_m, 0.1) && close(fwd.var_m, 310.0, 0.1) && close(down.var_m, 302.0, 0.1));

        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (50.0, 0.0), (80.0, 0.0), (130.0, 0.0)]);
        let (stop, esc, dest) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Escalator), b.edge(n[2], n[3], EdgeKind::Footway));
        b.fl(esc, EF_ONEWAY_AB | EF_UP_AB);
        let r = b.build();
        let (s, d, bk) = (on(stop, 0.5, &r), on(dest, 0.5, &r), WalkProfile { backwards: true, ..NORMAL });
        let (fwd, back) = (r.one_to_many(&s, &[d], &NORMAL, 900.0)[0].unwrap(), r.one_to_many(&d, &[s], &bk, 900.0)[0].unwrap());
        assert!(r.one_to_many(&d, &[s], &NORMAL, 900.0)[0].is_none() && r.one_to_many(&s, &[d], &bk, 900.0)[0].is_none());
        assert!(close(back.var_m, fwd.var_m, 0.1) && close(back.fix_s, fwd.fix_s, 0.1) && r.route(&s, &d, &NORMAL).is_some() && r.route(&d, &s, &NORMAL).is_none());
    }

    #[test]
    fn route_choice_attrs_transitions_hours_and_heading() {
        // Separate sidewalk, car-only aisle, busy crossing, crossing=no, turns, network reset.
        let mk_sep = |sw: bool| {
            let mut b = Gb::new();
            let n = b.nodes(&[(-20.0, 0.0), (0.0, 0.0), (100.0, 0.0), (120.0, 0.0)]);
            let (s, rd, e) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Road), b.edge(n[2], n[3], EdgeKind::Footway));
            b.ea(rd, EA_SIDEWALK_SEPARATE | RC_SECONDARY);
            let side = if sw {
                let (s0, s1) = (b.node(0.0, 6.0), b.node(100.0, 6.0));
                b.edge(n[1], s0, EdgeKind::Footway);
                let sd = b.edge(s0, s1, EdgeKind::Sidewalk);
                b.edge(s1, n[2], EdgeKind::Footway);
                sd
            } else { u32::MAX };
            (b.build(), s, rd, e, side)
        };
        let (r, s, rd, e, side) = mk_sep(true);
        let es = edges_of(&r, &on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL);
        assert!(es.contains(&side) && !es.contains(&rd) && close(r.route(&on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL).unwrap().cost.var_m, 152.0, 0.5));
        let (r2, s2, rd2, e2, _) = mk_sep(false);
        assert!(edges_of(&r2, &on(s2, 0.0, &r2), &on(e2, 1.0, &r2), &NORMAL).contains(&rd2));
        assert!(r2.quickest_many(&[(on(s2, 0.0, &r2), 0.0, 0.0)], &[on(e2, 1.0, &r2)], &NORMAL, 140.0 / 1.3 + 1.0)[0].is_some_and(|(_, c)| close(c.var_m, 140.0, 0.5)));

        let c = crossing_world(0, 0);
        let es = edges_of(&c.r, &c.from, &c.to, &NORMAL);
        assert!(es.contains(&c.zebra) && !es.contains(&c.over_road) && close(c.r.many_to_many_raw(&[(c.from, 0.0, 0.0)], &[c.to], &NORMAL, 900.0)[0].unwrap().1.var_m, 106.0, 0.5));
        assert!(close(c.r.quickest_between(&[(c.from, 0.0, 0.0)], &[(c.to, 0.0, 0.0)], &NORMAL).unwrap().2.cost.var_m, 76.0, 0.5));
        let cm = crossing_world(NF_CROSSING, 0);
        let es = edges_of(&cm.r, &cm.from, &cm.to, &NORMAL);
        assert!(es.contains(&cm.over_road) && !es.contains(&cm.zebra));

        let cn = crossing_world(NF_CROSSING, NA_CROSSING_NO);
        assert!(
            close(cn.r.quickest_between(&[(cn.from, 0.0, 0.0)], &[(cn.to, 0.0, 0.0)], &NORMAL).unwrap().2.cost.var_m, 106.0, 0.5)
                && edges_of(&cn.r, &cn.from, &cn.to, &NORMAL).contains(&cn.zebra)
        );
        assert!(
            cn.r.route(&on(cn.road.0, 0.5, &cn.r), &on(cn.road.1, 0.5, &cn.r), &NORMAL).is_some()
                && cn.r.route(&on(cn.road.0, 0.5, &cn.r), &on(cn.over_road, 0.5, &cn.r), &NORMAL).is_some()
        );
        let mut g = (**crossing_world(0, NA_CROSSING_NO).r.graph()).clone();
        for e in g.edges.iter_mut() { if e.kind == EdgeKind::Footway { e.kind = EdgeKind::Crossing; } }
        assert!(close(WalkRouter::new(Arc::new(g)).quickest_between(&[(cn.from, 0.0, 0.0)], &[(cn.to, 0.0, 0.0)], &NORMAL).unwrap().2.cost.var_m, 106.0, 0.5));
        for _ in 0..3 {
            assert!(close(c.r.quickest_between(&[(c.from, 0.0, 0.0)], &[(c.to, 0.0, 0.0)], &NORMAL).unwrap().2.cost.var_m, 76.0, 0.5));
            assert!(close(cn.r.quickest_between(&[(cn.from, 0.0, 0.0)], &[(cn.to, 0.0, 0.0)], &NORMAL).unwrap().2.cost.var_m, 106.0, 0.5));
        }

        // Fewer turns + symmetric backwards cost.
        let mut b = Gb::new();
        let n: [[u32; 3]; 3] = std::array::from_fn(|i| std::array::from_fn(|j| b.node(j as f32 * 50.0, i as f32 * 50.0)));
        let (mut first, mut last) = (0, 0);
        for i in 0..3 {
            for j in 0..3 {
                if j < 2 { let e = b.edge(n[i][j], n[i][j + 1], EdgeKind::Sidewalk); if i == 0 && j == 0 { first = e; } }
                if i < 2 { let e = b.edge(n[i][j], n[i + 1][j], EdgeKind::Sidewalk); if i == 1 && j == 2 { last = e; } }
            }
        }
        let r = b.build();
        let (s, t) = (on(first, 0.0, &r), on(last, 1.0, &r));
        let p = r.route(&s, &t, &NORMAL).unwrap();
        let mid = r.graph().nodes[n[1][1] as usize];
        assert!(close(p.cost.var_m, 200.0, 0.5) && p.geometry.iter().all(|q| q.dist_m(&mid) > 1.0));
        let gen = r.route_between(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL).unwrap().3;
        assert!(close(gen, r.many_to_many_raw(&[(s, 0.0, 0.0)], &[t], &NORMAL, 900.0)[0].unwrap().2, 0.01));
        assert!(close(gen, r.many_to_many_raw(&[(t, 0.0, 0.0)], &[s], &WalkProfile { backwards: true, ..NORMAL }, 900.0)[0].unwrap().2, 0.01));

        // Parking aisle penalty.
        let mut b = Gb::new();
        let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (100.0, 0.0), (110.0, 0.0), (0.0, 5.0), (100.0, 5.0)]);
        let (s, aisle, e) = (b.edge(n[0], n[1], EdgeKind::Sidewalk), b.edge(n[1], n[2], EdgeKind::Road), b.edge(n[2], n[3], EdgeKind::Sidewalk));
        b.edge(n[1], n[4], EdgeKind::Sidewalk);
        let side = b.edge(n[4], n[5], EdgeKind::Sidewalk);
        b.edge(n[5], n[2], EdgeKind::Sidewalk);
        b.ea(aisle, EA_CAR_ONLY | RC_SERVICE);
        let r = b.build();
        let es = edges_of(&r, &on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL);
        assert!(es.contains(&side) && !es.contains(&aisle));

        // Opening hours: detour when closed, closed_m when forced, closed_ways caching, hours_within.
        let at = |m: u16| Some(WalkTime { month: 11, mday: 24, wday: 1, minute: m });
        let (night, day) = (WalkProfile { at: at(23 * 60), ..NORMAL }, WalkProfile { at: at(12 * 60), ..NORMAL });
        let mk_h = |round: bool| {
            let mut b = Gb::new();
            let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (100.0, 0.0), (110.0, 0.0)]);
            let (s, p, e) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Footway), b.edge(n[2], n[3], EdgeKind::Footway));
            b.hours(p, "oh:Mo-Su 06:00-22:00");
            if round {
                let m = b.node(50.0, 56.0);
                b.edge(n[1], m, EdgeKind::Footway);
                b.edge(m, n[2], EdgeKind::Footway);
            }
            (b.build(), s, p, e)
        };
        let (r, s, p, e) = mk_h(true);
        assert!(!edges_of(&r, &on(s, 0.0, &r), &on(e, 1.0, &r), &night).contains(&p));
        assert!(edges_of(&r, &on(s, 0.0, &r), &on(e, 1.0, &r), &day).contains(&p) && edges_of(&r, &on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL).contains(&p));
        assert_eq!(r.route(&on(s, 0.0, &r), &on(e, 1.0, &r), &day).unwrap().closed_m, 0.0);
        assert!(r.closed_ways(None).is_empty() && r.closed_ways(at(12 * 60)).is_empty() && r.closed_ways(at(9 * 60)) == r.closed_ways(at(12 * 60)));
        assert!(r.closed_ways(at(23 * 60)).len() == 1 && r.closed_ways(at(23 * 60)) == r.closed_ways(at(3 * 60)) && Arc::ptr_eq(&r.closed_ways(at(3 * 60)), &r.closed_ways(at(3 * 60))));
        let (r, s, _, e) = mk_h(false);
        assert!(close(r.route(&on(s, 0.0, &r), &on(e, 1.0, &r), &night).unwrap().closed_m, 100.0, 0.5));

        let mut b = Gb::new();
        let n = b.nodes(&[(-10.0, 0.0), (0.0, 0.0), (100.0, 0.0), (3000.0, 0.0), (3100.0, 0.0), (3110.0, 0.0)]);
        let (s, near, end) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[1], n[2], EdgeKind::Footway), b.edge(n[2], n[3], EdgeKind::Footway));
        let (far, last) = (b.edge(n[3], n[4], EdgeKind::Footway), b.edge(n[4], n[5], EdgeKind::Footway));
        b.hours(near, "oh:Mo-Su 06:00-22:00");
        b.hours(far, "oh:Mo-Su 08:00-20:00");
        let r = b.build();
        let (far_h, both) = (r.closed_ways(at(7 * 60)).to_vec(), r.closed_ways(at(23 * 60)).to_vec());
        let near_h: Vec<u32> = both.iter().copied().filter(|h| !far_h.contains(h)).collect();
        let s0 = on(s, 0.0, &r);
        assert_eq!((far_h.len(), both.len()), (1, 2));
        assert_eq!(r.hours_within(&[(s0, 0.0, 0.0)], &[on(end, 0.1, &r)], &NORMAL, 120.0), near_h);
        assert_eq!(r.hours_within(&[(s0, 0.0, 0.0)], &[on(last, 1.0, &r)], &NORMAL, 6000.0), both);
        assert!(r.hours_within(&[(s0, 0.0, 0.0)], &[], &NORMAL, 6000.0).is_empty());
        let at7 = r.many_to_many(&[(s0, 0.0, 0.0)], &[on(end, 0.1, &r)], &WalkProfile { at: at(7 * 60), ..NORMAL }, 120.0);
        let at12 = r.many_to_many(&[(s0, 0.0, 0.0)], &[on(end, 0.1, &r)], &WalkProfile { at: at(12 * 60), ..NORMAL }, 120.0);
        assert_eq!(format!("{at7:?}"), format!("{at12:?}"));

        // Heading turn-back (around block, same edge, bending street).
        let mut b = Gb::new();
        let n = b.nodes(&[(0.0, 0.0), (0.0, 100.0), (60.0, 0.0), (60.0, 100.0)]);
        let (west, _, _, east) = (b.edge(n[0], n[1], EdgeKind::Footway), b.edge(n[0], n[2], EdgeKind::Footway), b.edge(n[1], n[3], EdgeKind::Footway), b.edge(n[2], n[3], EdgeKind::Footway));
        let r = b.build();
        let corner = r.graph().nodes[n[1] as usize];
        for (y, h, want) in [
            (40.0, None, (false, 150.0)), (40.0, Some(180.0), (false, 150.0)), (40.0, Some(0.0), (true, 170.0)),
            (40.0, Some(25.0), (true, 170.0)), (40.0, Some(90.0), (false, 150.0)), (5.0, Some(0.0), (false, 115.0)),
        ] {
            let hd = h.map(|deg| Heading { at: pt(0.0, 50.0), deg });
            let p = r.route_between_heading(&[(on(west, 0.5, &r), 0.0, 0.0)], &[(on(east, y / 100.0, &r), 0.0, 0.0)], &NORMAL, hd.as_ref()).unwrap().2;
            assert_eq!((p.geometry.iter().any(|q| q.dist_m(&corner) < 1.0), p.dist_m.round()), want);
        }
        assert_eq!(r.quickest_between(&[(on(west, 0.5, &r), 0.0, 0.0)], &[(on(east, 0.4, &r), 0.0, 0.0)], &NORMAL).unwrap().2.dist_m.round(), 150.0);

        let mut b = Gb::new();
        let (s0, s1) = (b.node(0.0, 0.0), b.node(0.0, 100.0));
        let way = b.edge(s0, s1, EdgeKind::Footway);
        let r = b.build();
        let (s, h) = (on(way, 0.5, &r), Heading { at: pt(0.0, 50.0), deg: 0.0 });
        let gens = |f| {
            let t = on(way, f, &r);
            let (_, _, p, g1) = r.route_between_heading(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL, Some(&h)).unwrap();
            let (_, _, _, g0) = r.route_between(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL).unwrap();
            (p.dist_m.round(), g1 - g0)
        };
        assert!(gens(0.1).0 == 40.0 && close(gens(0.1).1, TURN_BACK_S, 0.5) && gens(0.3).0 == 20.0 && close(gens(0.3).1, 0.0, 0.01) && close(gens(0.9).1, 0.0, 0.01));

        let mut b = Gb::new();
        let (j, k) = (b.node(0.0, 0.0), b.node(40.0, 20.0));
        let (bend, short) = (b.edge_via(j, k, EdgeKind::Footway, &[(0.0, 100.0), (40.0, 100.0)]), b.edge_via(j, k, EdgeKind::Footway, &[(20.0, -15.0)]));
        let r = b.build();
        let (s, t) = (r.snap_at(bend, 50.0 / 220.0), r.snap_at(short, 1.0));
        for (hd, want) in [(None, 115.0), (Some(Heading { at: pt(0.0, 50.0), deg: 0.0 }), 170.0), (Some(Heading { at: pt(0.0, 50.0), deg: 180.0 }), 115.0)] {
            assert_eq!(r.route_between_heading(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL, hd.as_ref()).unwrap().2.dist_m.round(), want);
        }
    }

    #[test]
    fn kerb_offsets_and_edge_cases() {
        let fr = LocalFrame::at_deg(47.2, 8.72);
        let kpt = |x: f64, y: f64| fr.ll((x, y));
        let kxy = |p: LatLon| fr.xy(p);
        let near = |a: (f64, f64), b: (f64, f64)| (a.0 - b.0).hypot(a.1 - b.1) < 0.05;
        let road = |v0, v1, len_m| KerbPiece { v0, v1, left_m: 2.5, right_m: 2.5, pref: 0, fixed: false, cross_end: false, len_m };
        let run = |g: &mut [LatLon], pieces: &[KerbPiece], pinned: &[u32]| kerb_apply(g, pieces, 1, g.len() as u32 - 2, pinned);

        let mut g = vec![kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(50.0, 0.0), kpt(100.0, 0.0), kpt(100.0, -4.0)];
        assert!(run(&mut g, &[road(0, 2, 100.0)], &[]) && near(kxy(g[0]), (0.0, -4.0)) && near(kxy(g[4]), (100.0, -4.0)));
        for (k, x) in [(1, 0.0), (2, 50.0), (3, 100.0)] { assert!(near(kxy(g[k]), (x, -2.5))); }

        let mut g = vec![kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(100.0, 0.0), kpt(200.0, 0.0), kpt(200.0, 4.0)];
        assert!(run(&mut g, &[KerbPiece { pref: 1, left_m: 3.5, ..road(0, 2, 200.0) }], &[]) && near(kxy(g[2]), (100.0, 3.5)));

        let mut g = vec![kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(90.0, 0.0), kpt(100.0, 0.0), kpt(110.0, 0.0), kpt(200.0, 0.0), kpt(200.0, 4.0)];
        let (a, b) = (KerbPiece { cross_end: true, pref: -1, ..road(0, 2, 100.0) }, KerbPiece { pref: 1, ..road(2, 4, 100.0) });
        assert!(run(&mut g, &[a, b], &[]) && near(kxy(g[2]), (90.0, -2.5)) && near(kxy(g[3]), (100.0, 0.0)) && near(kxy(g[4]), (110.0, 2.5)));

        let mut g = vec![kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(100.0, 0.0), kpt(200.0, 0.0), kpt(200.0, 4.0)];
        assert!(run(&mut g, &[KerbPiece { v1: 1, ..a }, KerbPiece { v0: 1, v1: 2, ..b }], &[]));
        let ys: Vec<f64> = g[1..4].iter().map(|p| kxy(*p).1).collect();
        assert!(ys.iter().all(|y| y.abs() > 2.0 && y.signum() == ys[0].signum()));

        for pref in [1i8, -1] {
            let mut g = vec![kpt(0.0, 0.0), kpt(0.0, 0.0), kpt(100.0, 0.0), kpt(100.0, 0.0)];
            assert!(run(&mut g, &[KerbPiece { pref, ..road(0, 1, 100.0) }], &[]) && near(kxy(g[1]), (0.0, 2.5 * pref as f64)) && near(kxy(g[2]), (100.0, 2.5 * pref as f64)));
        }

        let bk = (50.0 - 50.0 * 35f64.to_radians().cos(), 50.0 * 35f64.to_radians().sin());
        let mut g = vec![kpt(0.0, 0.0), kpt(0.0, 0.0), kpt(50.0, 0.0), kpt(bk.0, bk.1), kpt(bk.0, bk.1)];
        assert!(run(&mut g, &[road(0, 2, 100.0)], &[]) && ((kxy(g[2]).0 - 50.0).hypot(kxy(g[2]).1) - 5.0).abs() < 0.05);

        let mut g = vec![kpt(0.0, 0.0), kpt(0.0, 0.0), kpt(50.0, 0.0), kpt(50.0, 0.0), kpt(50.0, 50.0), kpt(50.0, 50.0)];
        assert!(run(&mut g, &[road(0, 3, 100.0)], &[]) && near(kxy(g[2]), kxy(g[3])) && near(kxy(g[2]), (47.5, 2.5)));

        let mut g = vec![kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(100.0, 0.0), kpt(200.0, 0.0), kpt(200.0, -4.0)];
        assert!(
            run(&mut g, &[road(0, 1, 100.0), KerbPiece { fixed: true, ..road(1, 2, 100.0) }], &[])
                && near(kxy(g[1]), (0.0, -2.5))
                && near(kxy(g[2]), (100.0, 0.0))
                && near(kxy(g[3]), (200.0, 0.0))
        );

        let mut g = vec![kpt(0.0, 0.0), kpt(0.0, 0.0), kpt(50.0, 0.0), kpt(50.0, 50.0), kpt(50.0, 50.0)];
        assert!(run(&mut g, &[road(0, 2, 100.0)], &[]) && near(kxy(g[2]), (47.5, 2.5)));

        let mut g = vec![kpt(0.0, -1.8), kpt(0.0, 0.0), kpt(100.0, 0.0), kpt(100.0, -5.0)];
        assert!(run(&mut g, &[KerbPiece { right_m: 3.5, ..road(0, 1, 100.0) }], &[]) && near(kxy(g[1]), (0.0, -1.8)) && near(kxy(g[2]), (100.0, -3.5)));
        assert!(!run(&mut [kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(6.0, 0.0), kpt(6.0, -4.0)], &[road(0, 1, 6.0)], &[]));
        assert!(!run(&mut [kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(60.0, 0.0), kpt(60.0, -4.0)], &[KerbPiece { fixed: true, ..road(0, 1, 60.0) }], &[]));
        assert!(!run(&mut [kpt(0.0, -4.0), kpt(0.0, 0.0), kpt(60.0, 0.0), kpt(60.0, -4.0)], &[road(0, 1, 60.0)], &[1, 2]));

        let mut g = vec![kpt(0.0, 0.0), kpt(0.0, 0.0), kpt(40.0, 0.0), kpt(40.0, 2.0), kpt(0.0, 2.0), kpt(0.0, 2.0)];
        assert!(run(&mut g, &[road(0, 3, 82.0)], &[]) && kxy(g[2]).0 < 40.0 && near(kxy(g[2]), kxy(g[3])));
        let pts = [(0.0, 0.0), (0.0, 0.0), (20.0, 0.0), (20.0, 1.0), (19.0, 1.0), (19.0, -19.0), (19.0, -19.0)];
        let mut g: Vec<LatLon> = pts.iter().map(|&(x, y)| kpt(x, y)).collect();
        run(&mut g, &[road(0, 4, 42.0)], &[]);
        for k in 1..5 {
            let ((a, b), (o0, o1)) = ((kxy(g[k]), kxy(g[k + 1])), (pts[k], pts[k + 1]));
            assert!((b.0 - a.0) * (o1.0 - o0.0) + (b.1 - a.1) * (o1.1 - o0.1) >= -1e-6);
        }
    }
}
