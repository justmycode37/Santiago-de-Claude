//! Shortest-path searches on `Net`: bounded Dijkstra (`many_to_many*`, `hours_within`)
//! and A* (`route`, `route_between`) over pooled generation-stamped paged scratch.
use crate::{
    net::{Arc, CostTable, JunRow, Net, NO_NODE, TRANS_BLOCKED, TRANS_SLACK_S, TRANS_UNIT_S},
    WalkCost, COMPACT,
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
    PAGE = 1 << PAGE_BITS, MAX_SOURCES = 1 << 16);
cdef!(u32; SEED_FWD = u32::MAX, SEED_BACK = u32::MAX - 1);
/// A page has 32 bytes for each state: 32 KB, or 2 KB.
const PAGE_BITS: u32 = if COMPACT { 6 } else { 10 };
/// 64 and 8 MB, or 4 and 1 MB.
const MAX_PAGES: usize = 2048;
const KEEP_PAGES: usize = if COMPACT { 512 } else { 256 };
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
        if self.dir.len() < n {
            self.dir.resize(n, NO_NODE);
        }
    }
    fn clear(&mut self) {
        for &p in &self.slot_page {
            self.dir[p as usize] = NO_NODE;
        }
        (self.slot_page, self.slot_used, self.pool) = (Vec::new(), Vec::new(), Vec::new());
        self.kept.set(0);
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
        if COMPACT && self.pool.capacity() < self.pool.len() + PAGE {
            // (not twice as much, as a `Vec` would by itself)
            self.pool.reserve_exact((self.pool.len() / 4).max(16 * PAGE));
        }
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
    whole: Whole,
    small: Small,
    heap: Heap,
    table: CostTable,
    table_net: u64,
    table_for: Option<(WalkProfile, bool)>,
    targets: Vec<[u32; 4]>,
}
impl Scratch {
    fn begin(&mut self, net: &Net, profile: &WalkProfile, walked: bool) {
        if self.net != net.id {
            self.whole.st.clear();
            (self.whole.gen, self.net) = (0, net.id);
        }
        self.whole.st.fit(net.ns as usize);
        if self.whole.gen >= u32::MAX - 2 || self.whole.st.slot_page.len() > MAX_PAGES {
            self.whole.st.clear();
            self.whole.gen = 0;
        }
        self.whole.gen += 1;
        self.whole.st.start(self.whole.gen);
        self.prepare(net, profile, walked);
    }
    fn prepare(&mut self, net: &Net, profile: &WalkProfile, walked: bool) {
        if std::mem::replace(&mut self.table_net, net.id) != net.id {
            // (which ways are closed is remembered by their numbers in this network)
            self.table.set_time(None);
        }
        self.heap.v.clear();
        let key = WalkProfile { at: None, ..*profile };
        if self.table_for != Some((key, walked)) {
            self.table.fill_mode(profile, walked);
            self.table_for = Some((key, walked));
        }
        self.table.set_time(profile.at);
    }
}
static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(|| Scratch {
    net: u64::MAX,
    whole: Whole {
        st: Pages {
            dir: Vec::new(),
            pool: Vec::new(),
            slot_page: Vec::new(),
            slot_used: Vec::new(),
            gen: 0,
            kept: Default::default(),
        },
        gen: 0,
    },
    small: Small::new(),
    heap: Heap { v: Vec::new() },
    table: CostTable::new(),
    table_net: u64::MAX,
    table_for: None,
    targets: Vec::new(),
});
fn bound_slack(p: &WalkProfile) -> f32 {
    let base = if p.wheelchair {
        2.0
    } else if p.stairs == StairsPref::Avoid {
        1.5
    } else {
        1.3
    };
    base + match (p.hills, p.wheelchair) {
        (HillsPref::Ignore, _) => 0.0,
        (HillsPref::Normal, false) => 0.3,
        _ => 1.0,
    }
}
fn search_bound(net: &Net, froms: &[(Snap, f32, f32)], profile: &WalkProfile, max_time_s: f32, walked: bool) -> f32 {
    let speed = profile.speed_mps.max(0.05);
    max_time_s * if walked { 1.0 } else { bound_slack(profile) }
        + if walked || net.jun.is_empty() { 0.0 } else { TRANS_SLACK_S }
        + froms.iter().map(|f| f.1 / speed + f.2).fold(0.0, f32::max)
}
#[inline]
fn node_of(st: &Pages, n: u32, state: u32) -> u32 {
    if state < n {
        state
    } else {
        st[state as usize][S_MARK]
    }
}
#[inline]
fn leave(net: &Net, t: &CostTable, state: u32, node: u32, i: usize) -> Option<f32> {
    if state < net.n {
        return Some(0.0);
    }
    t.trans(net.jun.units_row(net.jun.row(node, state)?, i))
}
#[inline]
fn dominated(net: &Net, st: &mut Pages, gen: u32, node: u32, d: f32) -> bool {
    let Some(j) = net.jun.of(node) else { return false };
    let b = &mut st[node as usize];
    if b[S_PARC] != gen {
        (b[S_PARC], b[S_PNODE]) = (gen, d.to_bits());
        return false;
    }
    net.jun.max[j] != TRANS_BLOCKED && d > f32::from_bits(b[S_PNODE]) + net.jun.max[j] as f32 * TRANS_UNIT_S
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
#[allow(clippy::too_many_arguments)]
fn step_arc(
    g: &WalkGraph,
    net: &Net,
    t: &CostTable,
    row: Option<JunRow>,
    i: usize,
    a: &Arc,
    d: f32,
    turn: f32,
) -> Option<(f32, f32, f32)> {
    if a.head_block & t.head_mask != 0 {
        return None;
    }
    let tc = row.map_or(Some(0.0), |row| t.trans(net.jun.units_row(row, i)))?;
    let (c, sh, (sg, sv_s)) = (a.cls as usize, a.share as f32, t.slope_costs(g, a));
    let nd = d + tc + a.len_m * t.gen_per_m(net, a) + sh * t.gen_c[c] + sg + turn;
    (!nd.is_nan()).then_some((nd, a.len_m * t.var_m[c] + sv_s, a.len_m * t.fix_m[c] + sh * t.fix_c[c]))
}
/// Both ways out of a place on a way: the arc, what the rest of it costs, and which of the two it is.
#[inline]
fn seeds<'a>(g: &WalkGraph, net: &'a Net, table: &CostTable, from: &Snap) -> [Option<Seed<'a>>; 2] {
    let (f, ea) = (from.frac.clamp(0.0, 1.0), net.edge_arcs(g, from.edge));
    [(ea.fwd, 1.0 - f, SEED_FWD), (ea.back, f, SEED_BACK)].map(|(arc, scale, mark)| {
        let a = (arc != NO_NODE).then(|| &net.arcs[arc as usize]).filter(|a| table.through(a))?;
        let (gc, var, fix) = table.arc(g, net, a, scale);
        gc.is_finite().then_some((a, gc, var, fix, mark))
    })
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
    let gen = s.whole.gen;
    for (a, gc, var, fix, mark) in seeds(g, net, &s.table, from).into_iter().flatten() {
        let (gc, var) = (gc + gen0 + turn(mark == SEED_FWD), var + var0);
        let st = &mut s.whole.st[a.state as usize];
        if st[S_STAMP] != gen || gc < f32::from_bits(st[S_DIST]) {
            let hv = h(a.head);
            (st[S_STAMP], st[S_DIST], st[S_VAR], st[S_FIX], st[S_PARC], st[S_PNODE], st[S_H]) =
                (gen, gc.to_bits(), var.to_bits(), fix.to_bits(), tag, mark, h_slot(hv));
            if a.state >= net.n {
                st[S_MARK] = a.head;
            }
            s.heap.push(gc + hv, a.state);
        }
    }
    true
}
pub(crate) fn hours_within(
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<u32> {
    let mut out = Vec::new();
    if net.part.is_some() {
        return (0..net.hours_str.len() as u32).collect();
    }
    if !net.has_hours() || targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 {
        return out;
    }
    for e in froms.iter().map(|f| f.0.edge).chain(targets.iter().map(|t| t.edge)) {
        if (e as usize) < g.edges.len() {
            out.extend(net.hours_of(e));
        }
    }
    SCRATCH.with(|s| {
        s.begin(net, profile, false);
        let (gen, bound) = (s.whole.gen, search_bound(net, froms, profile, max_time_s, false));
        let (t, st, heap) = (&s.table, &mut s.whole.st, &mut s.heap);
        for v in froms
            .iter()
            .filter(|f| (f.0.edge as usize) < g.edges.len())
            .flat_map(|f| [net.edge_arcs(g, f.0.edge).ia, net.edge_arcs(g, f.0.edge).ib])
            .filter(|&v| v != NO_NODE)
        {
            let sv = &mut st[v as usize];
            if sv[S_STAMP] != gen {
                (sv[S_STAMP], sv[S_DIST]) = (gen, 0.0f32.to_bits());
                heap.push(0.0, v);
            }
        }
        while let Some((d, u)) = heap.pop() {
            if d > bound {
                break;
            }
            if d > f32::from_bits(st[u as usize][S_DIST]) {
                continue;
            }
            for a in &net.arcs[net.out(u)] {
                if a.head_block & crate::net::ARC_HOURS != 0 {
                    out.extend(net.hours_of(a.edge()));
                }
                let gm = t.gen_m[crate::net::gen_index(a)];
                let nd = d + a.len_m * gm + a.share as f32 * t.gen_c[a.cls as usize];
                if gm.is_finite() && nd <= bound {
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
/// What a search from many places knows of a state: the cost, how far and how long that is, and which place it is from.
#[derive(Clone, Copy)]
struct Found {
    d: f32,
    var: f32,
    fix: f32,
    by: u32,
}
/// Where it keeps that. Both kinds find the same.
trait Known {
    fn of(s: &mut Scratch) -> (&mut Self, &mut Heap, &CostTable);
    fn get(&self, state: u32) -> Option<Found>;
    /// If it is the first or a better one: whether it was.
    fn put(&mut self, net: &Net, state: u32, head: u32, f: Found) -> bool;
    fn node_of(&self, net: &Net, state: u32) -> u32;
    /// A target is at `node`; whether that is new.
    fn want(&mut self, node: u32) -> bool;
    /// Whether one was there that had not been reached.
    fn reached(&mut self, node: u32) -> bool;
    fn dominated(&mut self, net: &Net, node: u32, d: f32) -> bool;
}
/// As the search for one route has it, 32 bytes for a state.
struct Whole {
    st: Pages,
    gen: u32,
}
impl Known for Whole {
    fn of(s: &mut Scratch) -> (&mut Self, &mut Heap, &CostTable) {
        (&mut s.whole, &mut s.heap, &s.table)
    }
    #[inline]
    fn get(&self, state: u32) -> Option<Found> {
        let s = &self.st[state as usize];
        (s[S_STAMP] == self.gen).then(|| Found {
            d: f32::from_bits(s[S_DIST]),
            var: f32::from_bits(s[S_VAR]),
            fix: f32::from_bits(s[S_FIX]),
            by: s[S_H],
        })
    }
    #[inline]
    fn put(&mut self, net: &Net, state: u32, head: u32, f: Found) -> bool {
        let s = &mut self.st[state as usize];
        let is_better = s[S_STAMP] != self.gen || f.d < f32::from_bits(s[S_DIST]);
        if is_better {
            (s[S_STAMP], s[S_DIST], s[S_VAR], s[S_FIX], s[S_H]) =
                (self.gen, f.d.to_bits(), f.var.to_bits(), f.fix.to_bits(), f.by);
            if state >= net.n {
                s[S_MARK] = head;
            }
        }
        is_better
    }
    #[inline]
    fn node_of(&self, net: &Net, state: u32) -> u32 {
        node_of(&self.st, net.n, state)
    }
    #[inline]
    fn want(&mut self, node: u32) -> bool {
        std::mem::replace(&mut self.st[node as usize][S_MARK], self.gen) != self.gen
    }
    #[inline]
    fn reached(&mut self, node: u32) -> bool {
        let is = self.st[node as usize][S_MARK] == self.gen;
        if is {
            self.st[node as usize][S_MARK] = 0;
        }
        is
    }
    #[inline]
    fn dominated(&mut self, net: &Net, node: u32, d: f32) -> bool {
        dominated(net, &mut self.st, self.gen, node, d)
    }
}

/// An array of which a search touches some: pages of 64, nothing (zeros) where there is none. They lie in blocks, so that nothing is
/// copied when there are more of them.
struct Sheets<T> {
    dir: Vec<u32>,
    blocks: Vec<Box<[T; SHEETS_BLOCK]>>,
    pages: Vec<u32>,
}
const SHEET: usize = 64;
const SHEETS_BLOCK: usize = 64 * SHEET;
impl<T: Copy + Default> Sheets<T> {
    const fn new() -> Self {
        Sheets { dir: Vec::new(), blocks: Vec::new(), pages: Vec::new() }
    }
    /// Empty again, for `n` of them; `keep` blocks stay for the next search.
    fn clear(&mut self, n: usize, keep: usize) {
        for p in self.pages.drain(..) {
            self.dir[p as usize] = NO_NODE;
        }
        self.dir.resize(n.div_ceil(SHEET), NO_NODE);
        self.blocks.truncate(keep);
        self.pages.shrink_to(keep.saturating_mul(SHEETS_BLOCK / SHEET));
    }
    #[inline]
    fn get(&self, i: usize) -> T {
        match self.dir[i / SHEET] {
            NO_NODE => T::default(),
            at => self.blocks[at as usize * SHEET / SHEETS_BLOCK][at as usize * SHEET % SHEETS_BLOCK + i % SHEET],
        }
    }
    #[inline]
    fn at(&mut self, i: usize) -> &mut T {
        let mut at = self.dir[i / SHEET];
        if at == NO_NODE {
            at = self.page(i / SHEET);
        }
        &mut self.blocks[at as usize * SHEET / SHEETS_BLOCK][at as usize * SHEET % SHEETS_BLOCK + i % SHEET]
    }
    #[cold]
    #[inline(never)]
    fn page(&mut self, p: usize) -> u32 {
        let at = self.pages.len();
        let (block, from) = (at * SHEET / SHEETS_BLOCK, at * SHEET % SHEETS_BLOCK);
        if block == self.blocks.len() {
            let new: Box<[T]> = vec![T::default(); SHEETS_BLOCK].into();
            self.blocks.push(new.try_into().unwrap_or_else(|_| unreachable!()));
        }
        self.blocks[block][from..from + SHEET].fill(T::default());
        self.pages.push(p as u32);
        self.dir[p] = at as u32;
        at as u32
    }
    fn bytes(&self) -> usize {
        self.blocks.len() * size_of::<[T; SHEETS_BLOCK]>()
    }
}
/// 16 bytes for a state: cost, how far, how long, and `SEEN`, `WANTED` and the place it is from.
struct Small {
    st: Sheets<[u32; 4]>,
    /// For each junction what it was first reached with, as `f32::to_bits` with the sign set (0: not yet).
    first: Sheets<u32>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_WALK }>,
}
cdef!(u32; SEEN = 1 << 31, WANTED = 1 << 30, SIGN = 1 << 31);
impl Small {
    const fn new() -> Self {
        Small { st: Sheets::new(), first: Sheets::new(), kept: kante_core::mem::Kept::new() }
    }
    fn begin(&mut self, net: &Net) {
        self.st.clear(net.ns as usize, usize::MAX);
        self.first.clear(net.jun.len(), usize::MAX);
    }
    /// What a large search needed goes at once.
    fn end(&mut self) {
        self.kept.set(self.st.bytes() + self.first.bytes());
        self.st.clear(0, 8);
        self.first.clear(0, 4);
        self.kept.set(self.st.bytes() + self.first.bytes());
    }
}
impl Known for Small {
    fn of(s: &mut Scratch) -> (&mut Self, &mut Heap, &CostTable) {
        (&mut s.small, &mut s.heap, &s.table)
    }
    #[inline]
    fn get(&self, state: u32) -> Option<Found> {
        let [d, var, fix, of] = self.st.get(state as usize);
        (of & SEEN != 0).then(|| Found {
            d: f32::from_bits(d),
            var: f32::from_bits(var),
            fix: f32::from_bits(fix),
            by: of & (MAX_SOURCES as u32 - 1),
        })
    }
    #[inline]
    fn put(&mut self, _: &Net, state: u32, _: u32, f: Found) -> bool {
        let s = self.st.at(state as usize);
        let is_better = s[3] & SEEN == 0 || f.d < f32::from_bits(s[0]);
        if is_better {
            *s = [f.d.to_bits(), f.var.to_bits(), f.fix.to_bits(), s[3] & WANTED | SEEN | f.by];
        }
        is_better
    }
    #[inline]
    fn node_of(&self, net: &Net, state: u32) -> u32 {
        state.checked_sub(net.n).map_or(state, |i| net.heads[i as usize])
    }
    #[inline]
    fn want(&mut self, node: u32) -> bool {
        let s = self.st.at(node as usize);
        s[3] & WANTED == 0 && {
            s[3] |= WANTED;
            true
        }
    }
    #[inline]
    fn reached(&mut self, node: u32) -> bool {
        self.st.get(node as usize)[3] & WANTED != 0 && {
            self.st.at(node as usize)[3] &= !WANTED;
            true
        }
    }
    #[inline]
    fn dominated(&mut self, net: &Net, node: u32, d: f32) -> bool {
        let Some(j) = net.jun.of(node) else { return false };
        let first = self.first.at(j);
        if *first == 0 {
            *first = d.to_bits() | SIGN;
            return false;
        }
        net.jun.max[j] != TRANS_BLOCKED && d > f32::from_bits(*first & !SIGN) + net.jun.max[j] as f32 * TRANS_UNIT_S
    }
}

/// Searches across a large town are not all made at once on a phone: each needs megabytes, and it has two fast cores.
struct Turn(bool);
static LARGE: (std::sync::Mutex<usize>, std::sync::Condvar) = (std::sync::Mutex::new(0), std::sync::Condvar::new());
impl Turn {
    fn wait(is_large: bool) -> Turn {
        if is_large {
            // (who has one waits for nobody)
            let mut n = LARGE.0.lock().unwrap_or_else(|e| e.into_inner());
            while *n >= 2 {
                n = LARGE.1.wait(n).unwrap_or_else(|e| e.into_inner());
            }
            *n += 1;
        }
        Turn(is_large)
    }
}
impl Drop for Turn {
    fn drop(&mut self) {
        if self.0 {
            *LARGE.0.lock().unwrap_or_else(|e| e.into_inner()) -= 1;
            LARGE.1.notify_one();
        }
    }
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
    if targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 || froms.len() >= MAX_SOURCES {
        return vec![None; targets.len()];
    }
    if COMPACT && net.has_heads() {
        let _turn = Turn::wait(net.ns > 150_000 && max_time_s > 900.0);
        SCRATCH.with(|s| {
            s.prepare(net, profile, walked);
            s.small.begin(net);
            let out = many_to_many_in::<Small>(s, g, net, froms, targets, profile, max_time_s, walked);
            s.small.end();
            out
        })
    } else {
        SCRATCH.with(|s| {
            s.begin(net, profile, walked);
            many_to_many_in::<Whole>(s, g, net, froms, targets, profile, max_time_s, walked)
        })
    }
}
#[allow(clippy::too_many_arguments)]
fn many_to_many_in<K: Known>(
    s: &mut Scratch,
    g: &WalkGraph,
    net: &Net,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    let mut out = vec![None; targets.len()];
    let (speed, n) = (profile.speed_mps.max(0.05), net.n);
    let (mut tends, mut remaining) = (std::mem::take(&mut s.targets), 0u32);
    let (st, heap, t) = K::of(s);
    let mut any = false;
    for (i, (f, var0, pen)) in froms.iter().enumerate().filter(|(_, f)| (f.0.edge as usize) < g.edges.len()) {
        any = true;
        for (a, gc, var, fix, _) in seeds(g, net, t, f).into_iter().flatten() {
            let d = gc + (var0 / speed + pen);
            if st.put(net, a.state, a.head, Found { d, var: var + var0, fix, by: i as u32 }) {
                heap.push(d, a.state);
            }
        }
    }
    if any {
        let bound = search_bound(net, froms, profile, max_time_s, walked);
        tends.clear();
        for tg in targets {
            let mut te = if (tg.edge as usize) < g.edges.len() {
                let ea = net.edge_arcs(g, tg.edge);
                [ea.ia, ea.ib, ea.fwd, ea.back]
            } else {
                [NO_NODE; 4]
            };
            for k in 0..2 {
                let (node, arc) = (te[k], &mut te[k + 2]);
                if *arc != NO_NODE
                    && (!t.usable[net.arcs[*arc as usize].cls as usize]
                        || net.arcs[*arc as usize].head_block & t.dir_mask != 0)
                {
                    *arc = NO_NODE;
                }
                if *arc != NO_NODE && st.want(node) {
                    remaining += 1;
                }
            }
            tends.push(te);
        }
        let mut deadline = f32::NEG_INFINITY;
        while let Some((d, u)) = heap.pop() {
            let Some(su) = st.get(u).filter(|su| d <= su.d) else { continue };
            if d > bound || (remaining == 0 && d > deadline) {
                break;
            }
            let v = st.node_of(net, u);
            net.pass(g, v);
            if st.reached(v) {
                remaining -= 1;
                let sl = net.jun.of(v).map_or(0.0, |j| {
                    if net.jun.max[j] == TRANS_BLOCKED {
                        f32::INFINITY
                    } else {
                        net.jun.max[j] as f32 * TRANS_UNIT_S
                    }
                });
                deadline = deadline.max(d + sl);
            }
            if st.dominated(net, v, d) {
                continue;
            }
            let row = (u >= n).then(|| net.jun.row(v, u)).flatten();
            for (i, a) in net.arcs[net.out(v)].iter().enumerate() {
                let Some((nd, dvar, dfix)) = step_arc(g, net, t, row, i, a, d, 0.0) else { continue };
                if nd <= bound
                    && st.put(net, a.state, a.head, Found { d: nd, var: su.var + dvar, fix: su.fix + dfix, by: su.by })
                {
                    heap.push(nd, a.state);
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
                let (gc, var, fix) = t.arc(g, net, &net.arcs[arc as usize], scale);
                if !gc.is_finite() {
                    continue;
                }
                let slot = arc as usize - net.out(node).start;
                for state in net.states_of(node) {
                    let Some(Found { d, var: v0, fix: f0, by }) = st.get(state).filter(|f| f.d <= bound) else {
                        continue;
                    };
                    let Some(tc) = leave(net, t, state, node, slot) else { continue };
                    if d + tc + gc < best.0 {
                        best = (d + tc + gc, v0 + var, f0 + fix, by as usize);
                    }
                }
            }
            for (k, (from, var0, pen)) in froms.iter().enumerate() {
                if let Some((arc, scale)) = same_edge_arc(g, net, from, tg) {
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
    }
    s.targets = tends;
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
        let ((gen, n, speed), frame) = (
            (s.whole.gen, net.n, profile.speed_mps.max(0.05)),
            if walked { None } else { heading.and_then(TurnFrame::new) },
        );
        let off = |f: &(Snap, f32, f32)| f.1 / speed + f.2;
        let place = |f: &TurnFrame, node: u32| {
            f.place(g.nodes[net.orig_node(node) as usize].lat, g.nodes[net.orig_node(node) as usize].lon)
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
        let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let rate = if walked || !crate::net::rules::is_on(crate::net::rules::FAVOURED) {
            plain
        } else {
            plain * crate::net::rules::favoured_mult()
        };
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
                let c = s.table.arc(g, net, &net.arcs[arc as usize], scale).0 + off(t) + turn;
                if c.is_finite() {
                    fins.push((node, arc as usize - net.out(node).start, k, c, fwd));
                }
            }
        }
        for f in &fins {
            s.whole.st[f.0 as usize][S_MARK] = gen;
        }
        let mut best = (f32::INFINITY, 0u8, 0usize, 0usize, NO_NODE);
        for &(i, f) in &froms {
            for (k, (_, t)) in tos.iter().enumerate() {
                if let Some((arc, scale)) = same_edge_arc(g, net, &f.0, &t.0) {
                    let gc = s.table.arc(g, net, &net.arcs[arc as usize], scale).0;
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
            let far = plain * dist_to(src.ia, 0.0, f32::max).max(dist_to(src.ib, 0.0, f32::max));
            cap = cap.max(far * 4.0 + 1800.0 + off(f) + if frame.is_some() { TURN_BACK_S } else { 0.0 });
        }
        if !any && !best.0.is_finite() {
            return None;
        }
        let (t, st, heap) = (&s.table, &mut s.whole.st, &mut s.heap);
        while let Some((key, u)) = heap.pop() {
            if key >= best.0 || key > cap {
                break;
            }
            let (su, v) = (st[u as usize], node_of(st, n, u));
            let (d, row) = (f32::from_bits(su[S_DIST]), (u >= n).then(|| net.jun.row(v, u)).flatten());
            if key > d + f32::from_bits(su[S_H]) {
                continue;
            }
            net.pass(g, v);
            if st[v as usize][S_MARK] == gen {
                for &(node, slot, k, c, fwd) in &fins {
                    if node == v {
                        let Some(tc) = row.map_or(Some(0.0), |row| t.trans(net.jun.units_row(row, slot))) else {
                            continue;
                        };
                        if d + tc + c < best.0 {
                            best = (d + tc + c, if fwd { 1 } else { 2 }, 0, k, u);
                        }
                    }
                }
            }
            if dominated(net, st, gen, v, d) {
                continue;
            }
            let ((var, fix, r), from_here) = (
                (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]), net.out(v)),
                frame.as_ref().map(|f| (f, place(f, v))).filter(|(_, p)| TurnFrame::near(*p)),
            );
            for (i, a) in net.arcs[r.clone()].iter().enumerate() {
                let turn = from_here.map_or(0.0, |(f, p)| TurnFrame::cost(p, place(f, a.head)));
                let Some((nd, dvar, dfix)) = step_arc(g, net, t, row, i, a, d, turn) else { continue };
                if nd >= best.0 {
                    continue;
                }
                let sv = &mut st[a.state as usize];
                let fresh = sv[S_STAMP] != gen;
                if fresh || nd < f32::from_bits(sv[S_DIST]) {
                    if fresh {
                        (sv[S_STAMP], sv[S_H]) = (gen, h(a.head).to_bits());
                    }
                    (sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_PARC], sv[S_PNODE]) =
                        (nd.to_bits(), (var + dvar).to_bits(), (fix + dfix).to_bits(), (r.start + i) as u32, u);
                    if a.state >= n {
                        sv[S_MARK] = a.head;
                    }
                    heap.push(nd + f32::from_bits(sv[S_H]), a.state);
                }
            }
        }
        if !best.0.is_finite() {
            return None;
        }
        let leg_of = |arc: &Arc, f0: f32, f1: f32, end_node: u32| -> Leg {
            let ((_, var_m, fix_s), len_m) = (t.arc(g, net, arc, (f1 - f0).abs()), arc.len_m * (f1 - f0).abs());
            Leg {
                edge: arc.edge(),
                f0,
                f1,
                cls: arc.cls,
                len_m,
                var_m,
                fix_s,
                end_node,
                closed_m: if t.is_closed(net, arc) { len_m } else { 0.0 },
            }
        };
        let (target, to) = (tos[best.3].0, &tos[best.3].1 .0);
        let (ft, dst, mut legs) = (to.frac.clamp(0.0, 1.0), net.edge_arcs(g, to.edge), Vec::new());
        if best.1 == 0 {
            let f = &froms.iter().find(|(i, _)| *i == best.2).unwrap().1 .0;
            let (fs, src) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge));
            legs.push(leg_of(&net.arcs[(if ft >= fs { src.fwd } else { src.back }) as usize], fs, ft, NO_NODE));
            return Some((best.2, target, legs, best.0));
        }
        let (tarc, tf0) = if best.1 == 1 { (dst.fwd, 0.0) } else { (dst.back, 1.0) };
        legs.push(leg_of(&net.arcs[tarc as usize], tf0, ft, NO_NODE));
        let (mut state, mut guard) = (best.4, 0usize);
        let source = loop {
            let (parc, pnode) = (st[state as usize][S_PARC], st[state as usize][S_PNODE]);
            if parc > NO_NODE - MAX_SOURCES as u32 {
                let i = (NO_NODE - parc) as usize;
                let f = &froms.iter().find(|(k, _)| *k == i).unwrap().1 .0;
                let (fs, src, ed) = (f.frac.clamp(0.0, 1.0), net.edge_arcs(g, f.edge), &g.edges[f.edge as usize]);
                let (sarc, sf1, en) = if pnode == SEED_FWD { (src.fwd, 1.0, ed.b) } else { (src.back, 0.0, ed.a) };
                legs.push(leg_of(&net.arcs[sarc as usize], fs, sf1, en));
                break i;
            }
            let arc = &net.arcs[parc as usize];
            let (f0, f1) = if arc.rev() { (1.0, 0.0) } else { (0.0, 1.0) };
            legs.push(leg_of(arc, f0, f1, net.orig_node(arc.head)));
            (state, guard) = (pnode, guard + 1);
            if guard > net.ns as usize {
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
    use crate::{
        kerb::{apply as kerb_apply, KerbPiece},
        *,
    };
    use kante_core::{geo::LocalFrame, util::build_csr};
    use std::sync::Arc;
    use EdgeKind::*;
    use StepKind as SK;
    const NORMAL: WalkProfile = WalkProfile::normal(1.3);
    const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);
    const N0: Level2 = LEVEL_NONE;
    const HILL: EdgeSlope =
        EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 0], effort_dm: [400, 0], steep_dm: [50, 50] };
    type ESpec<'a> = (usize, usize, EdgeKind, (Level2, Level2), u16, u8, &'a str);
    fn e(a: usize, b: usize, k: EdgeKind) -> ESpec<'static> {
        (a, b, k, (N0, N0), 0, 0, "")
    }
    fn el(a: usize, b: usize, k: EdgeKind, la: Level2, lb: Level2) -> ESpec<'static> {
        (a, b, k, (la, lb), 0, 0, "")
    }
    fn ef(a: usize, b: usize, k: EdgeKind, fl: u16) -> ESpec<'static> {
        (a, b, k, (N0, N0), fl, 0, "")
    }
    fn en<'a>(a: usize, b: usize, k: EdgeKind, nm: &'a str) -> ESpec<'a> {
        (a, b, k, (N0, N0), 0, 0, nm)
    }
    fn elf(a: usize, b: usize, k: EdgeKind, la: Level2, lb: Level2, fl: u16) -> ESpec<'static> {
        (a, b, k, (la, lb), fl, 0, "")
    }
    fn avoid() -> WalkProfile {
        WalkProfile { stairs: StairsPref::Avoid, ..NORMAL }
    }
    fn pt(x: f32, y: f32) -> LatLon {
        LocalFrame::at_deg(46.948, 7.44).ll((x as f64, y as f64))
    }
    fn close(a: f32, b: f32, tol: f32) -> bool {
        (a - b).abs() <= tol
    }
    fn texts(p: &WalkPath) -> Vec<&str> {
        p.steps.iter().map(|s| s.text.as_str()).collect()
    }
    fn kinds(p: &WalkPath) -> Vec<StepKind> {
        p.steps.iter().map(|s| s.kind).collect()
    }
    fn edges_of(r: &WalkRouter, a: &Snap, b: &Snap, p: &WalkProfile) -> Vec<u32> {
        r.route_edges(a, b, p).unwrap().into_iter().map(|x| x.0).collect()
    }
    fn on(e: u32, frac: f32, r: &WalkRouter) -> Snap {
        let pts = r.graph().edge_geom(e);
        Snap { edge: e, frac, pos: pts[0].lerp(&pts[pts.len() - 1], frac), dist_m: 0.0 }
    }
    fn rt(r: &WalkRouter, a: u32, fa: f32, b: u32, fb: f32, p: &WalkProfile) -> WalkPath {
        r.route(&on(a, fa, r), &on(b, fb, r), p).unwrap()
    }
    fn rt0(r: &WalkRouter, a: u32, b: u32, p: &WalkProfile) -> WalkPath {
        rt(r, a, 0., b, 1., p)
    }
    fn rt5(r: &WalkRouter, a: u32, b: u32, p: &WalkProfile) -> WalkPath {
        rt(r, a, 0.5, b, 0.5, p)
    }
    fn eo(r: &WalkRouter, a: u32, b: u32, p: &WalkProfile) -> Vec<u32> {
        edges_of(r, &on(a, 0., r), &on(b, 1., r), p)
    }
    fn o2m(r: &WalkRouter, a: Snap, b: Snap, p: &WalkProfile) -> Option<WalkCost> {
        r.one_to_many(&a, &[b], p, 900.)[0]
    }
    fn rbh(r: &WalkRouter, s: Snap, t: Snap, h: Option<&Heading>) -> (WalkPath, f32) {
        let (_, _, p, g) = r.route_between_heading(&[(s, 0., 0.)], &[(t, 0., 0.)], &NORMAL, h).unwrap();
        (p, g)
    }
    fn qb(r: &WalkRouter, s: Snap, t: Snap) -> WalkPath {
        r.quickest_between(&[(s, 0., 0.)], &[(t, 0., 0.)], &NORMAL).unwrap().2
    }
    struct Gb {
        g: WalkGraph,
    }
    impl Gb {
        fn new() -> Gb {
            Gb { g: WalkGraph { names: [""].into_iter().collect(), ..Default::default() } }
        }
        fn node(&mut self, x: f32, y: f32) -> u32 {
            self.g.nodes.push(pt(x, y));
            self.g.node_flags.push(0);
            self.g.nodes.len() as u32 - 1
        }
        fn nodes(&mut self, xy: &[(f32, f32)]) -> Vec<u32> {
            xy.iter().map(|&(x, y)| self.node(x, y)).collect()
        }
        fn nflag(&mut self, n: u32, f: u8) {
            self.g.node_flags[n as usize] |= f;
        }
        fn edge_via(&mut self, a: u32, b: u32, kind: EdgeKind, via: &[(f32, f32)]) -> u32 {
            let off = self.g.geom.len() as u32;
            self.g.geom.extend(
                std::iter::once(self.g.nodes[a as usize])
                    .chain(via.iter().map(|&(x, y)| pt(x, y)))
                    .chain(std::iter::once(self.g.nodes[b as usize])),
            );
            let len: f32 = self.g.geom[off as usize..].windows(2).map(|w| w[0].dist_m(&w[1])).sum();
            let ((len_dm, ov), ei) = (WalkEdge::pack_len_dm((len * 10.0).round() as u32), self.g.edges.len() as u32);
            if let Some(dm) = ov {
                self.g.long_edge_len_dm.push([ei, dm]);
            }
            self.g.edges.push(WalkEdge {
                a,
                b,
                geom_off: off,
                name: 0,
                flags: 0,
                len_dm,
                kind,
                level_a: N0,
                level_b: N0,
                steps: 0,
            });
            self.g.edge_way.push(0);
            ei
        }
        #[allow(clippy::too_many_arguments)]
        fn add(
            &mut self,
            a: u32,
            b: u32,
            kind: EdgeKind,
            lv: (Level2, Level2),
            flags: u16,
            steps: u8,
            name: &str,
        ) -> u32 {
            let e = self.edge_via(a, b, kind, &[]);
            let ed = &mut self.g.edges[e as usize];
            (ed.level_a, ed.level_b, ed.flags, ed.steps) = (lv.0, lv.1, flags, steps);
            if !name.is_empty() {
                self.name(e, name);
            }
            e
        }
        fn from_spec(xy: &[(f32, f32)], specs: &[ESpec]) -> (Gb, Vec<u32>, Vec<u32>) {
            let mut b = Gb::new();
            let n = b.nodes(xy);
            let es = specs.iter().map(|&(a, c, k, lv, fl, st, nm)| b.add(n[a], n[c], k, lv, fl, st, nm)).collect();
            (b, n, es)
        }
        fn build_spec(xy: &[(f32, f32)], specs: &[ESpec]) -> (WalkRouter, Vec<u32>, Vec<u32>) {
            let (b, n, es) = Self::from_spec(xy, specs);
            (b.build(), n, es)
        }
        fn chain(&mut self, xy: &[(f32, f32)], kind: EdgeKind) -> (Vec<u32>, Vec<u32>) {
            let ns = self.nodes(xy);
            let es = ns.windows(2).map(|w| self.edge_via(w[0], w[1], kind, &[])).collect();
            (ns, es)
        }
        fn ways(&mut self, es: &[u32], id: u32) {
            for &e in es {
                self.g.edge_way[e as usize] = id;
            }
        }
        fn name(&mut self, e: u32, s: &str) {
            let found = self.g.names.iter().position(|n| n == s);
            let i = found.unwrap_or_else(|| {
                self.g.names.push(s);
                self.g.names.len() - 1
            });
            self.g.edges[e as usize].name = i as u32;
        }
        fn set_bit(v: &mut kante_core::flat::Arr<u8>, i: usize, bits: u8) {
            if v.len() <= i {
                v.resize(i + 1, 0);
            }
            v[i] |= bits;
        }
        fn ea(&mut self, e: u32, bits: u8) {
            Self::set_bit(&mut self.g.attrs.edge, e as usize, bits);
        }
        fn na(&mut self, n: u32, bits: u8) {
            Self::set_bit(&mut self.g.attrs.node, n as usize, bits);
        }
        fn hours(&mut self, e: u32, h: &str) {
            self.ea(e, EA_HOURS);
            let i = self.g.attrs.hours.len() as u32;
            self.g.attrs.hours.push(h);
            self.g.attrs.edge_hours.push([e, i]);
            self.g.attrs.edge_hours.to_mut().sort_unstable();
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
            for (l, s) in [(true, 13), (false, 7), (true, 17)] {
                self.0 ^= if l { self.0 << s } else { self.0 >> s };
            }
            (self.0 >> 40) as f32 / (1u64 << 24) as f32
        }
        fn pick(&mut self, g: &WalkGraph) -> Snap {
            let e = (self.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
            Snap { edge: e, frac: self.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
        }
    }
    fn random_city(seed: u64, w: usize, h: usize) -> WalkRouter {
        let ((mut rng, mut b, mut way), ks) =
            ((Rng(seed), Gb::new(), 1u32), [Footway, Sidewalk, Road, RoadBusy, Pedestrian, Path, Crossing, Steps]);
        let ids: Vec<Vec<u32>> = (0..h)
            .map(|y| {
                (0..w).map(|x| b.node(x as f32 * 40. + rng.next() * 15., y as f32 * 40. + rng.next() * 15.)).collect()
            })
            .collect();
        for (y, x) in (0..h).flat_map(|y| (0..w).map(move |x| (y, x))) {
            for (dx, dy) in [(1, 0), (0, 1)] {
                if x + dx >= w || y + dy >= h || rng.next() < 0.12 {
                    continue;
                }
                let (kind, dx, dy) = (ks[(rng.next() * 12.) as usize % ks.len()], dx as f32, dy as f32);
                let mid = (x as f32 * 40. + 20. * dx + rng.next() * 6., y as f32 * 40. + 20. * dy + rng.next() * 6.);
                let e = b.edge_via(ids[y][x], ids[y + dy as usize][x + dx as usize], kind, &[mid]);
                b.ways(&[e], way);
                way += 1;
                let ed = &mut b.g.edges[e as usize];
                if kind == Crossing && rng.next() < 0.5 {
                    ed.flags |= EF_SIGNALS;
                }
                if kind == Steps {
                    (ed.steps, ed.flags) = (12, ed.flags | if rng.next() < 0.3 { EF_RAMP } else { 0 });
                }
                if rng.next() < 0.1 {
                    ed.flags |= EF_ROUGH;
                }
            }
        }
        let mut prev = None;
        for (x, &top_n) in ids[1].iter().enumerate() {
            let n = b.node(x as f32 * 40. + 3., 34.);
            if let Some(p) = prev {
                b.add(p, n, Corridor, (-2, -2), EF_INDOOR, 0, "");
            }
            match x % 4 {
                0 => {
                    let l = b.node(x as f32 * 40. + 1., 37.);
                    b.nflag(l, NF_ELEVATOR);
                    b.add(top_n, l, Footway, (0, 0), 0, 0, "");
                    b.add(l, n, Corridor, (-2, -2), 0, 0, "");
                }
                1 => {
                    b.add(top_n, n, Escalator, (0, -2), EF_ONEWAY_AB | EF_UP_BA, 0, "");
                }
                2 => {
                    b.add(top_n, n, Lift, (0, -2), 0, 0, "");
                }
                _ => {
                    b.add(top_n, n, Steps, (0, -2), EF_UP_BA, 20, "");
                }
            }
            prev = Some(n);
        }
        b.build()
    }
    fn hill_world(up: EdgeSlope, detour: f32) -> (WalkRouter, u32, u32, u32) {
        let mut b = Gb::new();
        let (n, es) = b.chain(&[(-20., 0.), (0., 0.), (150., 0.), (300., 0.), (320., 0.)], Footway);
        let m = b.node(150., -((detour / 2.).powi(2) - 150f32.powi(2)).max(1.).sqrt());
        for (a, c) in [(n[1], m), (m, n[3])] {
            b.edge_via(a, c, Footway, &[]);
        }
        let mut sl = vec![EdgeSlope::default(); b.g.edges.len()];
        (sl[es[1] as usize], sl[es[2] as usize]) = (
            up,
            EdgeSlope {
                up_dm: up.down_dm,
                down_dm: up.up_dm,
                time_dm: [up.time_dm[1], up.time_dm[0]],
                effort_dm: [up.effort_dm[1], up.effort_dm[0]],
                steep_dm: [up.steep_dm[1], up.steep_dm[0]],
            },
        );
        b.g.slopes = Slopes::from_edges(&sl);
        (b.build(), es[0], es[3], es[1])
    }
    fn over_hill(p: &WalkPath, r: &WalkRouter, hill: u32) -> bool {
        p.geometry.iter().any(|q| q.dist_m(&r.graph().nodes[r.graph().edges[hill as usize].b as usize]) < 1.)
    }
    /// What a phone's searches find in 16 bytes for a state is what the others find in 32.
    #[test]
    fn small_and_whole_searches_find_the_same() {
        let mut rng = Rng(77);
        let mut found = 0;
        for round in 0..40 {
            let r = random_city(round as u64 + 100, 14, 11);
            let (g, net) = (&r.graph, &r.net);
            assert!(net.has_heads() || net.jun.is_empty());
            let targets: Vec<Snap> = (0..60).map(|_| rng.pick(g)).collect();
            let froms: Vec<_> = (0..1 + round % 4).map(|k| (rng.pick(g), 9. * k as f32, 5. * (k % 3) as f32)).collect();
            for (profile, walked, within) in
                [(NORMAL, false, 900.), (STEP_FREE, false, 300.), (NORMAL, true, 200.), (STEP_FREE, true, 2000.)]
            {
                let (a, b) = super::SCRATCH.with(|s| {
                    s.begin(net, &profile, walked);
                    let a =
                        super::many_to_many_in::<super::Whole>(s, g, net, &froms, &targets, &profile, within, walked);
                    s.prepare(net, &profile, walked);
                    s.small.begin(net);
                    let b =
                        super::many_to_many_in::<super::Small>(s, g, net, &froms, &targets, &profile, within, walked);
                    s.small.end();
                    (a, b)
                });
                found += a.iter().flatten().count();
                assert_eq!(format!("{a:?}"), format!("{b:?}"), "round {round}");
            }
        }
        assert!(found > 2000, "only {found} walks");
    }
    #[test]
    fn sheets_are_empty_after_a_search() {
        let mut s = super::Sheets::<u32>::new();
        for keep in [usize::MAX, 1, 0] {
            s.clear(100_000, usize::MAX);
            assert!((0..100_000).all(|i| s.get(i) == 0));
            (0..100_000).step_by(7).for_each(|i| *s.at(i) = i as u32 + 1);
            assert!((0..100_000).all(|i| s.get(i) == if i % 7 == 0 { i as u32 + 1 } else { 0 }));
            s.clear(0, keep);
            assert!(s.blocks.len() <= keep);
        }
    }
    #[test]
    fn grid_raster_and_snapping() {
        let gr = crate::net::index::Grid {
            lat0: 0,
            lon0: 0,
            kx: 1.,
            ky: 1.,
            cell: 10.,
            inv: 0.1,
            nx: 10,
            ny: 10,
            off: Vec::new().into(),
            items: Vec::new().into(),
            blocks: Vec::new(),
        };
        let mut out = Vec::new();
        gr.raster(&[LatLon { lat: 20, lon: 15 }, LatLon { lat: 20, lon: 25 }], &mut out);
        assert!([(1, 1), (2, 1), (1, 2), (2, 2)].iter().all(|&(cx, cy)| out.contains(&((cy * gr.nx + cx) as u32))));
        out.clear();
        gr.raster(&[LatLon { lat: 20, lon: 20 }, LatLon { lat: 20, lon: 20 }], &mut out);
        assert!(out.contains(&(2 * gr.nx as u32 + 2)));
        let mut b = Gb::new();
        let n = b.nodes(&[(0., 0.), (100., 0.), (100., 50.)]);
        let e0 = b.edge_via(n[0], n[2], Footway, &[(100., 0.)]);
        b.edge_via(n[0], n[1], Footway, &[]);
        let r = b.build();
        let (s, s2) = (
            r.snap(pt(104., 25.), &SnapOptions::default()).unwrap(),
            r.snap(pt(-30., -5.), &SnapOptions::default()).unwrap(),
        );
        assert!(
            s.edge == e0
                && close(s.dist_m, 4., 0.05)
                && close(s.frac, 125. / 150., 0.002)
                && s.pos.dist_m(&pt(100., 25.)) < 0.05
                && r.snap(pt(50., 80.), &SnapOptions { max_dist_m: 20., ..Default::default() }).is_none()
                && close(s2.dist_m, 925f32.sqrt(), 0.1)
                && s2.frac == 0.
                && r.snap(pt(-3000., -5.), &SnapOptions::default()).is_none()
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (40., 0.), (0., 2.), (40., 2.), (0., 4.), (40., 4.)],
            &[e(0, 1, Sidewalk), el(2, 3, Corridor, -2, -2), el(4, 5, Steps, -2, 0)],
        );
        let (p, o) = (pt(20., 2.2), SnapOptions::default());
        for (q, opts, want) in [
            (p, o, Some(es[1])),
            (p, SnapOptions { level: Some(0), ..o }, Some(es[2])),
            (pt(20., 0.5), SnapOptions { level: Some(0), ..o }, Some(es[0])),
            (pt(20., 0.1), SnapOptions { level: Some(-2), ..o }, Some(es[1])),
            (p, SnapOptions { level: Some(4), ..o }, None),
            (pt(20., 4.), SnapOptions { profile: Some(STEP_FREE), ..o }, Some(es[1])),
            (p, SnapOptions { exclude_kinds: 1 << Corridor as u8, ..o }, Some(es[2])),
        ] {
            assert_eq!(r.snap(q, &opts).map(|s| s.edge), want);
        }
        let c = r.snap_candidates(p, &o, 5);
        assert!(
            c.iter().map(|s| s.edge).collect::<Vec<_>>() == vec![es[1], es[2], es[0]]
                && c.windows(2).all(|w| w[0].dist_m <= w[1].dist_m)
                && r.snap_candidates(p, &o, 2).len() == 2
                && std::mem::size_of::<crate::net::Arc>() == 20
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (0., 120.), (120., 0.), (-120., 0.), (100., 100.)],
            &[e(0, 1, Footway), e(0, 2, Footway), e(0, 3, Footway), e(0, 4, Footway)],
        );
        let cands = r.snap_candidates(pt(0., -10.), &SnapOptions { max_dist_m: 80., ..Default::default() }, 4);
        assert!(
            cands.iter().map(|s| s.edge).collect::<Vec<_>>() == es
                && cands.windows(2).all(|w| w[0].dist_m == w[1].dist_m)
        );
    }
    #[test]
    fn snap_and_box_match_brute_force() {
        let r = random_city(7, 14, 11);
        let (g, mut rng) = (r.graph().clone(), Rng(99));
        for _ in 0..400 {
            let p = pt(rng.next() * 600. - 30., rng.next() * 480. - 30.);
            let best = (0..g.edges.len() as u32)
                .flat_map(|e| {
                    g.edge_geom(e)
                        .windows(2)
                        .map(|w| kante_core::geo::project_on_segment(&p, &w[0], &w[1]).1)
                        .collect::<Vec<_>>()
                })
                .fold(f32::INFINITY, f32::min);
            match r.snap(p, &SnapOptions { max_dist_m: 60., ..Default::default() }) {
                Some(s) => assert!(close(s.dist_m, best, 0.02) && close(s.pos.dist_m(&p), s.dist_m, 0.03)),
                None => assert!(best > 60. - 0.02),
            }
        }
        let r = random_city(3, 12, 9);
        let (g, mut rng) = (r.graph().clone(), Rng(5));
        for _ in 0..60 {
            let (x, y, w, h) = (rng.next() * 400., rng.next() * 300., rng.next() * 150. + 1., rng.next() * 150. + 1.);
            let bbox = BBox { min: pt(x, y), max: pt(x + w, y + h) };
            let got = r.edges_in(&bbox);
            let want: Vec<u32> = (0..g.edges.len() as u32)
                .filter(|&e| {
                    g.edge_geom(e)
                        .windows(2)
                        .any(|s| (0..=200).any(|i| bbox.contains(&s[0].lerp(&s[1], i as f32 / 200.))))
                })
                .collect();
            assert!(want.iter().all(|e| got.contains(e)) && got.len() <= want.len() + 3);
        }
        assert!(r.edges_in(&BBox { min: pt(5000., 5000.), max: pt(5100., 5100.) }).is_empty());
    }
    #[test]
    fn routing_basics_vertical_and_lifts() {
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (100., 0.), (100., 30.)],
            &[e(0, 1, Footway), (1, 2, Steps, (N0, N0), 0, 40, "")],
        );
        for (f0, f1) in [(0.2, 0.7), (0.9, 0.25)] {
            let (p, d) = (rt(&r, es[0], f0, es[0], f1, &NORMAL), 100. * (f1 - f0).abs());
            assert!(
                close(p.dist_m, d, 0.05)
                    && close(p.cost.var_m, d, 0.05)
                    && p.cost.fix_s == 0.
                    && p.geometry.len() == 2
                    && p.geometry[0].dist_m(&pt(100. * f0, 0.)) < 0.05
                    && p.geometry[1].dist_m(&pt(100. * f1, 0.)) < 0.05
                    && kinds(&p) == vec![SK::Depart, SK::Walk, SK::Arrive]
            );
        }
        let here = rt(&r, es[0], 0.4, es[0], 0.4, &NORMAL);
        assert!(
            here.dist_m == 0.
                && here.cost.secs(1.3) == 0.
                && kinds(&here) == vec![SK::Depart, SK::Arrive]
                && r.one_to_many(&on(es[0], 0.4, &r), &[on(es[0], 0.4, &r)], &NORMAL, 0.)
                    == vec![Some(WalkCost::default())]
        );
        for speed in [0.8f32, 1.3, 2.0] {
            let (prof, want) = (WalkProfile::normal(speed), 50. + 15. * STAIRS_FACTOR);
            let (p, m) = (
                rt(&r, es[0], 0.5, es[1], 0.5, &prof),
                r.one_to_many(&on(es[0], 0.5, &r), &[on(es[1], 0.5, &r), on(es[0], 0.1, &r)], &prof, 600.),
            );
            assert!(
                close(p.cost.var_m, want, 0.1)
                    && close(p.cost.secs(speed), want / speed, 0.1)
                    && close(p.dist_m, 65., 0.1)
                    && p.stairs_up == 20
                    && close(m[0].unwrap().var_m, p.cost.var_m, 0.01)
                    && close(m[1].unwrap().var_m, 40., 0.05)
            );
        }
        let halls = |ramp: bool, lift: bool, sr: bool| {
            let (mut b, n, es) = Gb::from_spec(
                &[(-20., 0.), (0., 0.), (10., 0.), (30., 0.)],
                &[
                    el(0, 1, Corridor, 0, 0),
                    el(2, 3, Corridor, -2, -2),
                    (1, 2, Steps, (0, -2), EF_UP_BA | if sr { EF_RAMP } else { 0 }, 24, ""),
                ],
            );
            if ramp {
                let e = b.edge_via(n[1], n[2], Footway, &[(5., 29.6)]);
                (b.g.edges[e as usize].level_a, b.g.edges[e as usize].level_b) = (0, -2);
            }
            if lift {
                let l = b.node(5., -5.);
                b.nflag(l, NF_ELEVATOR);
                for (x, y, lv) in [(n[1], l, (0, 0)), (l, n[2], (-2, -2))] {
                    b.add(x, y, Corridor, lv, 0, 0, "");
                }
            }
            (b.build(), es[0], es[1])
        };
        let go = |(r, a, b): &(WalkRouter, u32, u32), p: &WalkProfile| r.route(&on(*a, 0.5, r), &on(*b, 0.5, r), p);
        let h = halls(true, true, false);
        let (p0, p1) = (go(&h, &NORMAL).unwrap(), go(&h, &avoid()).unwrap());
        assert!(
            kinds(&p0).contains(&SK::StairsDown)
                && close(p0.cost.var_m, 20. + 10. * STAIRS_FACTOR, 0.2)
                && p0.cost.fix_s == 0.
                && (p0.stairs_down, p0.stairs_up, p0.lifts) == (24, 0, 0)
                && kinds(&p1).contains(&SK::RampDown)
                && !kinds(&p1).contains(&SK::StairsDown)
                && close(p1.cost.var_m, 80., 0.5)
                && p1.cost.fix_s == 0.
                && p1.stairs_down == 0
                && kinds(&go(&h, &STEP_FREE).unwrap()).contains(&SK::RampDown)
        );
        let h = halls(false, true, false);
        for prof in [avoid(), STEP_FREE] {
            let p = go(&h, &prof).unwrap();
            assert!(
                p.lifts == 1
                    && close(p.cost.fix_s, LIFT_S, 1e-3)
                    && close(p.cost.var_m, 20. + 2. * 50f32.sqrt(), 0.3)
                    && texts(&p).contains(&"Take the lift down to level \u{2212}1")
            );
        }
        let (no_l, p) =
            (WalkProfile { lifts: false, ..STEP_FREE }, go(&h, &WalkProfile { lifts: false, ..avoid() }).unwrap());
        assert!(
            kinds(&go(&h, &NORMAL).unwrap()).contains(&SK::StairsDown)
                && close(p.cost.var_m, 20. + 10. * STAIRS_FACTOR, 0.2)
                && p.cost.fix_s == 0.
                && go(&h, &no_l).is_none()
                && o2m(&h.0, on(h.1, 0.5, &h.0), on(h.2, 0.5, &h.0), &no_l).is_none()
        );
        let h = halls(false, false, true);
        let p = go(&h, &STEP_FREE).unwrap();
        assert!(
            kinds(&p) == vec![SK::Depart, SK::Walk, SK::RampDown, SK::Walk, SK::Arrive]
                && p.stairs_down == 0
                && texts(&p)[2].contains("ramp beside the stairs down to level \u{2212}1")
                && close(p.cost.var_m, 20. + 10. * crate::net::RAMP_FACTOR, 0.2)
                && kinds(&go(&h, &NORMAL).unwrap()).contains(&SK::StairsDown)
        );
        let (mut b, n, es) = Gb::from_spec(
            &[(-20., 0.), (0., 0.), (11., 0.), (30., 0.)],
            &[el(0, 1, Corridor, 2, 2), el(2, 3, Corridor, 0, 0), elf(2, 1, Escalator, 0, 2, EF_ONEWAY_AB | EF_UP_AB)],
        );
        let st = b.edge_via(n[1], n[2], Steps, &[(5., 20.)]);
        (
            b.g.edges[st as usize].level_a,
            b.g.edges[st as usize].level_b,
            b.g.edges[st as usize].flags,
            b.g.edges[st as usize].steps,
        ) = (2, 0, EF_UP_BA, 60);
        let r = b.build();
        let (up, dn, mid, no_esc) = (
            rt5(&r, es[1], es[0], &NORMAL),
            rt5(&r, es[0], es[1], &NORMAL),
            rt5(&r, es[2], es[1], &NORMAL),
            rt5(&r, es[1], es[0], &WalkProfile { escalators: false, ..NORMAL }),
        );
        assert!(
            up.escalators == 1
                && close(up.cost.fix_s, 11. / ESCALATOR_MPS, 0.05)
                && close(up.cost.var_m, 19.5, 0.1)
                && texts(&up).contains(&"Take the escalator up to level 1")
                && (dn.escalators, dn.stairs_down) == (0, 60)
                && kinds(&dn).contains(&SK::StairsDown)
                && (mid.escalators, mid.stairs_down) == (1, 60)
                && (no_esc.escalators, no_esc.stairs_up) == (0, 60)
        );
        let (mut b, n, arms) = Gb::from_spec(
            &[(0., 0.), (-20., 0.), (20., 0.), (0., 20.), (0., -20.)],
            &[el(0, 1, Corridor, 0, 0), el(0, 2, Corridor, 0, 0), el(0, 3, Corridor, 4, 4), el(0, 4, Corridor, -2, -2)],
        );
        b.nflag(n[0], NF_ELEVATOR);
        let r = b.build();
        let (p0, p) = (rt5(&r, arms[0], arms[1], &NORMAL), rt5(&r, arms[3], arms[2], &NORMAL));
        let (lf, m) = (
            p.steps.iter().find(|s| s.kind == SK::Lift).unwrap(),
            r.one_to_many(&on(arms[3], 0.5, &r), &[on(arms[2], 0.5, &r), on(arms[0], 0.5, &r)], &NORMAL, 300.),
        );
        assert!(
            p0.lifts == 0
                && p0.cost.fix_s == 0.
                && close(p0.cost.var_m, 20., 0.1)
                && p.lifts == 1
                && close(p.cost.fix_s, LIFT_S, 1e-3)
                && close(p.cost.var_m, 20., 0.1)
                && p.levels == vec![-2, -2, 4, 4]
                && p.geometry[1] == p.geometry[2]
                && (lf.from, lf.to, lf.level, lf.to_level) == (1, 2, -2, 4)
                && close(m[0].unwrap().fix_s, LIFT_S, 1e-3)
                && close(m[1].unwrap().fix_s, LIFT_S, 1e-3)
                && r.route(&on(arms[3], 0.5, &r), &on(arms[2], 0.5, &r), &WalkProfile { lifts: false, ..NORMAL })
                    .is_none()
        );
        assert_eq!(
            texts(&p),
            vec![
                "Start on level \u{2212}1, heading north",
                "Walk 10 m",
                "Take the lift up to level 2",
                "Walk 10 m",
                "Arrive at your destination on level 2"
            ]
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (1., 0.), (2., 0.), (2., 1.), (-30., 0.), (32., 0.), (2., 31.)],
            &[
                el(0, 1, Lift, -2, 0),
                el(1, 2, Lift, 0, 0),
                el(1, 3, Lift, 0, 4),
                el(4, 0, Corridor, -2, -2),
                el(2, 5, Corridor, 0, 0),
                el(3, 6, Corridor, 4, 4),
            ],
        );
        for (to, lvl) in [(es[4], "ground level"), (es[5], "level 2")] {
            let p = rt5(&r, es[3], to, &STEP_FREE);
            assert!(
                p.lifts == 1
                    && close(p.cost.fix_s, LIFT_S, 1e-3)
                    && close(p.cost.var_m, 30., 0.1)
                    && texts(&p)[2] == format!("Take the lift up to {lvl}")
            );
        }
        assert!(r.route(&on(es[3], 0.5, &r), &on(es[4], 0.5, &r), &WalkProfile { lifts: false, ..NORMAL }).is_none());
        let (mut b, n, es) = Gb::from_spec(
            &[(-10., 0.), (0., 0.), (10., 0.), (310., 0.), (320., 0.), (330., 0.)],
            &[e(0, 1, Corridor), e(1, 2, Corridor), e(3, 4, Corridor), e(4, 5, Corridor), el(0, 5, Lift, 0, 4)],
        );
        b.edge_via(n[2], n[3], Footway, &[(160., 30.)]);
        let r = b.build();
        assert!(
            rt5(&r, es[1], es[2], &NORMAL).lifts == 1
                && close(o2m(&r, on(es[1], 0.5, &r), on(es[2], 0.5, &r), &NORMAL).unwrap().fix_s, LIFT_S, 1e-3)
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (-10., 0.), (23., 0.), (56., 0.), (89., 0.), (95., 0.)],
            &[
                e(0, 1, Corridor),
                e(0, 5, Footway),
                el(1, 2, Lift, 0, 2),
                el(2, 3, Lift, 2, 4),
                el(3, 4, Lift, 4, 6),
                e(4, 5, Corridor),
            ],
        );
        let mut b = Gb::new();
        let doors: Vec<u32> = (0..8).map(|i| b.node((i % 2) as f32 * 2., (i / 2) as f32 * 0.7)).collect();
        for i in 0..8 {
            for j in i + 1..8 {
                b.add(doors[i], doors[j], Lift, (i as Level2, j as Level2), 0, 0, "");
            }
        }
        let r8 = b.build();
        assert!(
            rt(&r, es[1], 0., es[5], 0., &NORMAL).lifts == 1
                && r8.net.lift_reach_m.is_empty()
                && r8.net.lift_slack_m < 3.0
        );
    }
    #[test]
    fn barriers_crossings_and_geometry_cut() {
        let mut b = Gb::new();
        let (n, es) = b.chain(&[(-10., 0.), (0., 0.), (50., 0.), (100., 0.), (110., 0.)], Footway);
        b.nflag(n[2], NF_NO_WHEELCHAIR);
        let detour = b.edge_via(n[1], n[3], Footway, &[(50., 62.45)]);
        let r = b.build();
        let (s, t) = (on(es[0], 0., &r), on(es[3], 1., &r));
        assert!(
            close(r.route(&s, &t, &NORMAL).unwrap().dist_m, 120., 0.2)
                && close(r.route(&s, &t, &STEP_FREE).unwrap().dist_m, 180., 0.5)
        );
        for (edge, want) in [(es[1], 35.), (es[2], 195.)] {
            let x = on(edge, 0.5, &r);
            assert!(
                close(r.route(&s, &x, &STEP_FREE).unwrap().dist_m, want, 0.5)
                    && close(r.route(&x, &s, &STEP_FREE).unwrap().dist_m, want, 0.5)
                    && close(o2m(&r, s, x, &STEP_FREE).unwrap().var_m, want, 0.5)
                    && close(o2m(&r, x, s, &STEP_FREE).unwrap().var_m, want, 0.5)
            );
        }
        let (c, mut g) = (r.components(&STEP_FREE), (**r.graph()).clone());
        g.edges[detour as usize].flags |= EF_WHEELCHAIR_NO;
        let r2 = WalkRouter::new(Arc::new(g));
        assert!(
            c[es[1] as usize] == c[es[2] as usize]
                && c[es[1] as usize] == c[es[0] as usize]
                && r2.route(&s, &t, &STEP_FREE).is_none()
                && r2.route(&s, &t, &NORMAL).is_some()
                && r2
                    .snap(
                        pt(50., 60.),
                        &SnapOptions { profile: Some(STEP_FREE), max_dist_m: 10., ..Default::default() }
                    )
                    .is_none()
        );
        let (mut b, n, es) = Gb::from_spec(
            &[(-10., 0.), (0., 0.), (100., 0.), (110., 0.)],
            &[e(0, 1, Footway), ef(1, 2, Path, EF_ROUGH), e(2, 3, Footway)],
        );
        b.edge_via(n[1], n[2], Footway, &[(50., 40.)]);
        let r = b.build();
        let p = rt0(&r, es[0], es[2], &STEP_FREE);
        assert!(
            close(rt0(&r, es[0], es[2], &NORMAL).dist_m, 120., 0.2)
                && p.dist_m > 140.
                && close(p.cost.var_m, p.dist_m, 0.01)
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (200., 0.), (205., 0.), (211., 0.), (216., 0.), (416., 0.), (0., 300.), (30., 300.)],
            &[e(0, 1, Footway), e(1, 2, Steps), e(2, 3, Footway), e(3, 4, Steps), e(4, 5, Footway), e(6, 7, Footway)],
        );
        let (at, o) = (pt(208., 1.), SnapOptions { max_dist_m: 50., ..Default::default() });
        assert!(
            r.snap(at, &o).unwrap().edge == es[2]
                && r.snap(at, &SnapOptions { profile: Some(NORMAL), ..o }).unwrap().edge == es[2]
        );
        for prof in
            [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }]
        {
            let po = SnapOptions { profile: Some(prof), ..o };
            let s = r.snap(at, &po).unwrap();
            assert!(
                (s.edge == es[0] || s.edge == es[4]) && r.snap_candidates(at, &po, 8).iter().all(|c| c.edge != es[2])
            );
        }
        assert_eq!(r.snap(pt(15., 301.), &SnapOptions { profile: Some(STEP_FREE), ..o }).unwrap().edge, es[5]);
        let (mut b, _, es) = Gb::from_spec(
            &[(0., -30.), (0., 0.), (0., 6.), (0., 12.), (0., 42.), (-50., 6.), (50., 6.)],
            &[
                e(0, 1, Sidewalk),
                ef(1, 2, Crossing, EF_SIGNALS),
                e(2, 3, Crossing),
                e(3, 4, Sidewalk),
                en(5, 2, Road, "Bubenbergplatz"),
                en(2, 6, Road, "Bubenbergplatz"),
            ],
        );
        b.ways(&[es[1], es[2]], 77);
        let r = b.build();
        let p = rt(&r, es[0], 0.5, es[3], 0.5, &NORMAL);
        assert!(
            close(p.cost.fix_s, CROSSING_SIGNAL_S, 0.01)
                && close(p.cost.var_m, 42., 0.1)
                && p.steps[2].kind == SK::Cross
                && p.steps[2].name == "Bubenbergplatz"
                && close(p.steps[2].cost.fix_s, CROSSING_SIGNAL_S, 0.01)
                && close(rt(&r, es[0], 0.5, es[5], 0.5, &NORMAL).cost.fix_s, CROSSING_SIGNAL_S / 2., 0.01)
                && close(
                    o2m(&r, on(es[0], 0.5, &r), on(es[3], 0.5, &r), &NORMAL).unwrap().fix_s,
                    CROSSING_SIGNAL_S,
                    0.01
                )
        );
        assert_eq!(
            texts(&p),
            vec![
                "Head north",
                "Walk 15 m",
                "Cross Bubenbergplatz at the traffic lights",
                "Walk 15 m",
                "Arrive at your destination"
            ]
        );
        for (flags, wait, how) in [
            (0u16, CROSSING_UNMARKED_S, "Cross the street"),
            (EF_MARKED, CROSSING_MARKED_S, "Cross the street at the zebra crossing"),
            (EF_SIGNALS, CROSSING_SIGNAL_S, "Cross the street at the traffic lights"),
        ] {
            let (r, _, es) = Gb::build_spec(
                &[(0., 0.), (30., 0.), (40., 0.), (70., 0.)],
                &[e(0, 1, Sidewalk), ef(1, 2, Crossing, flags), e(2, 3, Sidewalk)],
            );
            let p = rt0(&r, es[0], es[2], &NORMAL);
            assert!(close(p.cost.fix_s, wait, 0.01) && texts(&p)[2] == how);
        }
        let mut b = Gb::new();
        let n = b.nodes(&[(0., 0.), (60., 0.), (60., 80.), (100., 80.)]);
        let (e0, e1, e2) = (
            b.edge_via(n[0], n[1], Footway, &[(30., 10.)]),
            b.edge_via(n[2], n[1], Footway, &[(70., 40.)]),
            b.edge_via(n[2], n[3], Footway, &[]),
        );
        let r = b.build();
        let (s, t) = (
            r.snap(pt(15., 6.), &SnapOptions::default()).unwrap(),
            r.snap(pt(90., 81.), &SnapOptions::default()).unwrap(),
        );
        let (p, mut q, g) = (r.route(&s, &t, &NORMAL).unwrap(), r.route(&t, &s, &NORMAL).unwrap(), r.graph());
        q.geometry.reverse();
        assert!(
            (s.edge, t.edge) == (e0, e2)
                && p.geometry.len() == 6
                && p.geometry[0] == s.pos
                && p.geometry[5] == t.pos
                && q.geometry == p.geometry
                && close(q.dist_m, p.dist_m, 0.01)
                && [(1, (30., 10.)), (2, (60., 0.)), (3, (70., 40.)), (4, (60., 80.))]
                    .iter()
                    .all(|&(i, xy)| p.geometry[i].dist_m(&pt(xy.0, xy.1)) < 0.02)
                && close(
                    p.dist_m,
                    g.edge_len_m(e0) * (1. - s.frac) + g.edge_len_m(e1) + g.edge_len_m(e2) * t.frac,
                    0.05
                )
        );
    }
    #[test]
    fn random_consistency_concurrency_and_mmap_index() {
        let r = Arc::new(random_city(42, 16, 12));
        let ((g, mut rng), profiles, (mut some, mut none)) = (
            (r.graph().clone(), Rng(1234)),
            [
                NORMAL,
                WalkProfile::normal(0.9),
                avoid(),
                STEP_FREE,
                WalkProfile { lifts: false, escalators: false, ..NORMAL },
            ],
            (0, 0),
        );
        for round in 0..12 {
            let (prof, from) = (profiles[round % profiles.len()], rng.pick(&g));
            let targets: Vec<Snap> =
                (0..60).map(|_| rng.pick(&g)).chain([from, Snap { frac: 1. - from.frac, ..from }]).collect();
            for (t, m) in targets.iter().zip(r.one_to_many(&from, &targets, &prof, 240.)) {
                let rt = r.route(&from, t, &prof);
                if let Some(c) = m {
                    let p = rt.expect("one_to_many found route");
                    assert!(
                        close(c.var_m, p.cost.var_m, 0.05)
                            && close(c.fix_s, p.cost.fix_s, 0.05)
                            && c.secs(prof.speed_mps) <= 240.01
                    );
                    some += 1;
                } else {
                    assert!(rt.is_none_or(|p| p.cost.secs(prof.speed_mps) > 239.99));
                    none += 1;
                }
            }
        }
        let mut n = 0;
        for i in 0..300 {
            let prof = if i % 3 == 0 { STEP_FREE } else { NORMAL };
            let o = SnapOptions { profile: Some(prof), exclude_kinds: 1 << Lift as u8, ..Default::default() };
            let (Some(s), Some(t)) = (
                r.snap(pt(rng.next() * 520., rng.next() * 360.), &o),
                r.snap(pt(rng.next() * 520., rng.next() * 360.), &o),
            ) else {
                continue;
            };
            let Some(p) = r.route(&s, &t, &prof) else { continue };
            n += 1;
            let (drawn, (mut var, mut fix, mut dist, mut at)) =
                (p.geometry.windows(2).map(|w| w[0].dist_m(&w[1])).sum::<f32>(), (0., 0., 0., 0u32));
            for st in &p.steps {
                assert!((st.from == at || (st.from == st.to && st.from <= at + 1)) && st.to >= st.from);
                (at, var, fix, dist) = (st.to, var + st.cost.var_m, fix + st.cost.fix_s, dist + st.dist_m);
            }
            assert!(
                p.geometry.len() == p.levels.len()
                    && p.geometry[0].dist_m(&s.pos) < 0.05
                    && p.geometry.last().unwrap().dist_m(&t.pos) < 0.05
                    && close(drawn, p.dist_m, 0.5 + p.dist_m * 0.002)
                    && at as usize == p.geometry.len() - 1
                    && close(var, p.cost.var_m, 0.05)
                    && close(fix, p.cost.fix_s, 0.05)
                    && close(dist, p.dist_m, 0.05)
                    && p.steps.first().unwrap().kind == SK::Depart
                    && p.steps.last().unwrap().kind == SK::Arrive
            );
        }
        assert!(some > 150 && none > 20 && n > 200);
        let o = SnapOptions { exclude_kinds: 1 << Lift as u8, ..Default::default() };
        let (s, targets) = (
            r.snap(pt(100., 100.), &o).unwrap(),
            (0..40).filter_map(|i| r.snap(pt(13. * i as f32, 9. * i as f32), &o)).collect::<Vec<_>>(),
        );
        let want = r.one_to_many(&s, &targets, &NORMAL, 500.);
        std::thread::scope(|sc| {
            for _ in 0..8 {
                sc.spawn(|| {
                    for _ in 0..50 {
                        assert_eq!(r.one_to_many(&s, &targets, &NORMAL, 500.), want);
                        for (t, w) in targets.iter().zip(&want).take(5) {
                            assert_eq!(
                                r.route(&s, t, &NORMAL).map(|p| p.cost.var_m.round()),
                                w.map(|c| c.var_m.round())
                            );
                        }
                    }
                });
            }
        });
        let mut cs = [0usize; 4];
        for round in 0..10 {
            let (prof, a, b) = (if round % 2 == 0 { NORMAL } else { avoid() }, rng.pick(&g), rng.pick(&g));
            let targets: Vec<Snap> = (0..25).map(|_| rng.pick(&g)).collect();
            let (one, shifted, steered) = (
                r.one_to_many(&a, &targets, &NORMAL, 3600.),
                r.many_to_many(&[(a, 12., 0.)], &targets, &NORMAL, 3600.),
                r.many_to_many(&[(b, 0., 100_000.), (a, 0., 0.)], &targets, &NORMAL, 3600.),
            );
            for k in 0..targets.len() {
                if let (Some(o), Some(s), Some(t)) = (one[k], shifted[k], steered[k]) {
                    assert!(
                        close(s.var_m, o.var_m + 12., 0.05)
                            && close(s.fix_s, o.fix_s, 0.05)
                            && close(t.var_m, o.var_m, 0.05)
                            && close(t.fix_s, o.fix_s, 0.05)
                    );
                    cs[0] += 1;
                } else {
                    assert!(one[k].is_none() && steered[k].is_none());
                }
            }
            let froms: Vec<_> = (0..4).map(|k| (rng.pick(&g), 7. * k as f32, if k == 2 { 20. } else { 0. })).collect();
            for ((t, m), w) in targets
                .iter()
                .zip(r.many_to_many(&froms, &targets, &prof, 3600.))
                .zip(r.many_to_many_raw(&froms, &targets, &prof, 3600.))
            {
                let rb = r.route_between(&froms, &[(*t, 0., 0.)], &prof);
                if let (Some(c), Some((i, _, p, gen))) = (m, rb.as_ref()) {
                    let (j, cj, gj) = w.unwrap();
                    assert!(
                        close(c.var_m, p.cost.var_m + froms[*i].1, 0.05)
                            && close(c.fix_s, p.cost.fix_s, 0.05)
                            && close(gj, *gen, 0.05)
                            && close(cj.var_m, c.var_m, 0.05)
                            && (j == *i || close(gj, *gen, 0.01))
                    );
                    cs[1] += 1;
                } else {
                    assert!(m.is_none() && rb.is_none());
                }
            }
            for _ in 0..4 {
                let (f3, tos): (Vec<_>, Vec<_>) = (
                    (0..3).map(|k| (rng.pick(&g), 5. * k as f32, 0.)).collect(),
                    (0..4).map(|k| (rng.pick(&g), 9. * k as f32, if k == 1 { 30. } else { 0. })).collect(),
                );
                let each: Vec<_> =
                    tos.iter().map(|t| r.route_between(&f3, std::slice::from_ref(t), &prof).map(|x| x.3)).collect();
                let best = each.iter().flatten().copied().fold(f32::INFINITY, f32::min);
                if let Some((_, j, _, c)) = r.route_between(&f3, &tos, &prof) {
                    assert!(close(c, best, 0.05) && close(each[j].unwrap(), c, 0.05));
                    cs[2] += 1;
                } else {
                    assert!(best.is_infinite());
                }
            }
            for max in [60., 200., 600.] {
                for (p, q) in r
                    .one_to_many(&a, &targets, &prof, max)
                    .into_iter()
                    .zip(r.many_to_many_raw(&[(a, 80., 0.)], &targets, &prof, max))
                    .filter(|(p, _)| p.is_some())
                {
                    assert!(close(q.unwrap().1.var_m, p.unwrap().var_m + 80., 0.05));
                    cs[3] += 1;
                }
            }
        }
        assert!(cs[0] > 100 && cs[1] > 100 && cs[2] > 20 && cs[3] > 50);
        let dir = std::env::temp_dir().join(format!("kante-walkindex-test-{}", std::process::id()));
        let p = dir.join("walkindex.bin");
        kante_core::io::save(&p, WALKINDEX_SCHEMA, &WalkRouter::index(&g)).unwrap();
        let (r2, mut found) =
            (WalkRouter::with_index(g.clone(), kante_core::io::load(&p, WALKINDEX_SCHEMA).unwrap()).unwrap(), 0);
        for round in 0..40 {
            let (prof, a, b) = ([NORMAL, STEP_FREE, avoid()][round % 3], rng.pick(&g), rng.pick(&g));
            let (x, y) = (r.route(&a, &b, &prof), r2.route(&a, &b, &prof));
            assert_eq!(format!("{x:?}"), format!("{y:?}"));
            found += usize::from(x.is_some());
            let opts = SnapOptions { max_dist_m: 200., profile: Some(prof), ..Default::default() };
            assert_eq!(
                format!("{:?}", r.snap_candidates(g.edge_geom(a.edge)[0], &opts, 5)),
                format!("{:?}", r2.snap_candidates(g.edge_geom(a.edge)[0], &opts, 5))
            );
        }
        assert!(found > 20);
        let _ = std::fs::remove_dir_all(&dir);
    }
    #[test]
    fn instructions_and_level_joins() {
        let (mut b, n, es) = Gb::from_spec(
            &[
                (0., 0.),
                (120., 0.),
                (120., 5.),
                (120., 10.),
                (120., 13.),
                (120., 30.),
                (120., 40.),
                (300., 40.),
                (300., 52.),
                (300., 55.),
                (360., 55.),
                (60., 5.),
                (180., 5.),
                (100., 40.),
                (320., 40.),
                (240., 55.),
            ],
            &[
                en(0, 1, Sidewalk, "Neuengasse"),
                ef(1, 2, Crossing, EF_SIGNALS),
                e(2, 3, Crossing),
                en(11, 2, RoadBusy, "Bubenbergplatz"),
                en(2, 12, RoadBusy, "Bubenbergplatz"),
                e(3, 4, Footway),
                elf(4, 5, Corridor, 0, 0, EF_INDOOR),
                (6, 5, Steps, (-2, 0), EF_INDOOR | EF_UP_AB, 24, ""),
                (6, 7, Footway, (-2, -2), EF_INDOOR | EF_TUNNEL, 0, "Christoffelunterführung"),
                elf(13, 6, Footway, -2, -2, EF_INDOOR | EF_TUNNEL),
                elf(7, 14, Footway, -2, -2, EF_INDOOR | EF_TUNNEL),
                elf(7, 8, Escalator, -2, 0, EF_ONEWAY_AB | EF_UP_AB | EF_INDOOR),
                el(8, 9, Footway, 0, 0),
                el(9, 10, Platform, 0, 0),
                el(15, 9, Platform, 0, 0),
            ],
        );
        b.ways(&[es[1], es[2]], 500);
        b.nflag(n[4], NF_ENTRANCE);
        let (r, street, plat) = (b.build(), es[0], es[13]);
        let p = rt(&r, street, 0., plat, 1., &NORMAL);
        assert_eq!(
            texts(&p),
            vec![
                "Head east",
                "Walk 120 m along Neuengasse",
                "Turn left and cross Bubenbergplatz at the traffic lights",
                "Go through the entrance into the building",
                "Walk 17 m",
                "Take the stairs down to level \u{2212}1 (24 steps)",
                "Turn right and walk 180 m through Christoffelunterführung",
                "Turn left and take the escalator up to ground level",
                "Turn right and walk 60 m along the platform",
                "Arrive at your destination"
            ]
        );
        assert!(
            kinds(&p)
                == vec![
                    SK::Depart,
                    SK::Walk,
                    SK::Cross,
                    SK::Enter,
                    SK::Walk,
                    SK::StairsDown,
                    SK::Walk,
                    SK::EscalatorUp,
                    SK::Platform,
                    SK::Arrive
                ]
                && (p.stairs_down, p.stairs_up, p.escalators, p.lifts) == (24, 0, 1, 0)
                && p.steps[1].name == "Neuengasse"
                && close(p.steps[1].dist_m, 120., 0.1)
                && p.steps[1].level == N0
                && (p.steps[5].level, p.steps[5].to_level) == (0, -2)
                && close(p.steps[5].cost.var_m, 10. * STAIRS_FACTOR, 0.1)
                && (p.steps[6].level, p.steps[6].to_level, p.steps[6].name.as_str())
                    == (-2, -2, "Christoffelunterführung")
                && close(p.steps[7].dist_m, 15., 0.1)
                && close(p.steps[2].dist_m, 13., 0.1)
                && close(p.cost.fix_s, CROSSING_SIGNAL_S + 12. / ESCALATOR_MPS, 0.05)
                && p.levels.first() == Some(&N0)
                && p.levels.last() == Some(&0)
                && p.levels.contains(&-2)
                && r.route(&on(street, 0., &r), &on(plat, 1., &r), &STEP_FREE).is_none()
        );
        let tun_s = r.snap(pt(200., 40.), &SnapOptions { level: Some(-2), ..Default::default() }).unwrap();
        assert_eq!(
            texts(&r.route(&tun_s, &on(street, 0., &r), &NORMAL).unwrap()),
            vec![
                "Start on level \u{2212}1, heading west",
                "Walk 80 m through Christoffelunterführung",
                "Turn left and take the stairs up to ground level (24 steps)",
                "Walk 17 m",
                "Exit the building",
                "Cross Bubenbergplatz at the traffic lights",
                "Turn right and walk 120 m along Neuengasse",
                "Arrive at your destination"
            ]
        );
        let (mut b, xs) = (Gb::new(), [(0., 0.), (30., 0.), (60., 4.), (65., 4.), (95., 2.), (125., 2.), (125., 62.)]);
        let (n, es) = b.chain(&xs, Footway);
        for (i, &e) in es.iter().enumerate() {
            if i < 5 && i != 2 {
                b.name(e, "Aarbergergasse");
            } else if i == 5 {
                b.name(e, "Speichergasse");
            }
            if i > 0 {
                let s = b.node(xs[i].0, xs[i].1 - 25.);
                b.edge_via(n[i], s, Footway, &[]);
            }
        }
        let r = b.build();
        assert_eq!(
            texts(&rt(&r, es[0], 0., es[5], 1., &NORMAL)),
            vec![
                "Head east",
                "Walk 130 m along Aarbergergasse",
                "Turn left and walk 60 m along Speichergasse",
                "Arrive at your destination"
            ]
        );
        assert_eq!(
            (steps::fmt_level(-3), steps::fmt_level(1), steps::fmt_level(4)),
            ("\u{2212}1.5".into(), "0.5".into(), "2".into())
        );
        assert_eq!(
            (steps::fmt_dist(0.3), steps::fmt_dist(17.4), steps::fmt_dist(63.), steps::fmt_dist(287.)),
            ("1 m".into(), "17 m".into(), "65 m".into(), "290 m".into())
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (20., 0.), (26., 0.), (28., 0.), (34., 0.), (54., 0.), (94., 0.), (114., 0.)],
            &[
                el(0, 1, Corridor, 0, 0),
                (1, 2, Steps, (0, 1), EF_UP_AB, 9, ""),
                el(2, 3, Footway, 1, 1),
                (3, 4, Steps, (1, 2), EF_UP_AB, 9, ""),
                el(4, 5, Corridor, 2, 2),
                el(5, 6, Footway, 2, 4),
                el(6, 7, Corridor, 4, 4),
            ],
        );
        let (p, q) = (rt0(&r, es[0], es[6], &NORMAL), rt(&r, es[6], 1., es[0], 0., &NORMAL));
        assert_eq!(
            texts(&p),
            vec![
                "Head east",
                "Walk 20 m",
                "Take the stairs up to level 1 (18 steps)",
                "Walk 20 m",
                "Take the ramp up to level 2 (40 m)",
                "Walk 20 m",
                "Arrive at your destination on level 2"
            ]
        );
        assert!(
            (p.stairs_up, q.stairs_down, kinds(&q)[2]) == (18, 18, SK::RampDown)
                && texts(&q)[2] == "Take the ramp down to level 1 (40 m)"
                && texts(&q)[4] == "Take the stairs down to ground level (18 steps)"
        );
        let (mut b, _, es) = Gb::from_spec(
            &[
                (0., 0.),
                (40., 0.),
                (80., 0.),
                (80., 40.),
                (80., 70.),
                (80., 100.),
                (80., 110.),
                (80., 140.),
                (120., 0.),
            ],
            &[
                en(0, 1, Sidewalk, "Neuengasse"),
                (1, 2, Pedestrian, (N0, N0), EF_AREA, 0, "Bahnhofplatz"),
                (2, 3, Pedestrian, (N0, N0), EF_AREA, 0, "Bahnhofplatz"),
                ef(2, 8, Pedestrian, EF_AREA),
                elf(3, 4, Corridor, -2, -2, EF_INDOOR | EF_TUNNEL),
                elf(4, 5, Corridor, -4, -4, EF_INDOOR | EF_TUNNEL),
                (5, 6, Steps, (-4, -4), EF_UP_AB | EF_INDOOR, 30, ""),
                e(6, 7, Footway),
            ],
        );
        b.ways(&es[1..4], 900);
        let p = rt0(&b.build(), es[0], es[7], &NORMAL);
        let j = p.steps.iter().find(|s| s.text.starts_with("Go down")).unwrap();
        assert!(
            (p.stairs_up, p.unmapped_level_changes) == (30, 1)
                && (j.kind, j.level, j.to_level, j.dist_m) == (SK::Walk, -2, -4, 0.)
                && p.geometry[j.from as usize] == p.geometry[j.to as usize]
                && (p.levels[j.from as usize], p.levels[j.to as usize]) == (-2, -4)
        );
        assert_eq!(
            texts(&p),
            vec![
                "Head east",
                "Walk 40 m along Neuengasse",
                "Walk 80 m across Bahnhofplatz",
                "Walk 30 m through the underpass",
                "Go down to level \u{2212}2 (stairs or lift not mapped)",
                "Walk 30 m through the underpass",
                "Take the stairs up (30 steps)",
                "Walk 30 m",
                "Arrive at your destination"
            ]
        );
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (3., 0.), (43., 0.), (43., 6.), (43., 36.), (83., 0.)],
            &[
                en(0, 1, Platform, "Bern Bahnhof"),
                en(1, 2, Road, "Bubenbergplatz"),
                en(2, 5, Road, "Bubenbergplatz"),
                ef(2, 3, Crossing, EF_MARKED),
                e(3, 4, Sidewalk),
            ],
        );
        let (p, q) = (rt0(&r, es[0], es[4], &NORMAL), rt(&r, es[4], 1., es[0], 0., &NORMAL));
        assert!(
            close(p.cost.fix_s, CROSSING_MARKED_S, 0.01)
                && close(q.steps.iter().map(|s| s.dist_m).sum(), q.dist_m, 0.1)
        );
        assert_eq!(
            texts(&p),
            vec![
                "Head east",
                "Walk 45 m along Bubenbergplatz",
                "Turn left and cross Bubenbergplatz at the zebra crossing",
                "Walk 30 m",
                "Arrive at your destination"
            ]
        );
        assert_eq!(
            texts(&q),
            vec![
                "Head south",
                "Walk 30 m",
                "Cross Bubenbergplatz at the zebra crossing",
                "Turn right and walk 45 m along Bubenbergplatz",
                "Arrive at your destination"
            ]
        );
        let mut g2 = (**r.graph()).clone();
        g2.edges[es[1] as usize].name = 0;
        assert_eq!(
            texts(&rt0(&WalkRouter::new(Arc::new(g2)), es[0], es[1], &NORMAL)),
            vec!["Head east", "Walk 45 m along the road", "Arrive at your destination"]
        );
        let (mut b, n, es) = Gb::from_spec(
            &[(0., 0.), (2., 0.), (42., 0.), (42., 40.), (42., 40.), (42., 70.), (42., 76.), (82., 0.)],
            &[
                en(0, 1, Sidewalk, "Kurzgasse"),
                (1, 2, Corridor, (N0, N0), EF_INDOOR, 0, "Passage"),
                (2, 3, Corridor, (N0, N0), EF_INDOOR, 0, "Passage"),
                ef(2, 7, Corridor, EF_INDOOR),
                e(3, 4, Lift),
                en(4, 5, Footway, "Obere Gasse"),
                e(5, 6, Platform),
            ],
        );
        b.nflag(n[3], NF_ELEVATOR);
        b.nflag(n[4], NF_ELEVATOR);
        let r = b.build();
        let p = rt0(&r, es[0], es[6], &NORMAL);
        assert!(
            p.lifts == 1
                && close(p.steps.iter().map(|s| s.cost.var_m).sum(), p.cost.var_m, 0.1)
                && close(p.steps[0].dist_m, 2., 0.1)
                && p.steps[0].to > 0
                && p.steps[1].from == p.steps[0].to
        );
        assert_eq!(
            texts(&p),
            vec![
                "Head east",
                "Enter the building",
                "Walk 40 m through Passage",
                "Turn left and continue for 40 m",
                "Take the lift to Obere Gasse",
                "Walk 30 m along Obere Gasse",
                "Walk 6 m along the platform",
                "Arrive at your destination"
            ]
        );
        let mut g = (**r.graph()).clone();
        for e in [es[1], es[2], es[3]] {
            (g.edges[e as usize].level_a, g.edges[e as usize].level_b) = (-2, -2);
        }
        let r2 = WalkRouter::new(Arc::new(g));
        assert!(
            texts(&rt0(&r2, es[0], es[6], &NORMAL)).contains(&"Take the lift up to ground level")
                && texts(&rt(&r2, es[6], 1., es[1], 0.5, &NORMAL)).contains(&"Take the lift down to level \u{2212}1")
        );
        let (mut b, _, es) = Gb::from_spec(
            &[(0., 0.), (30., 0.), (60., 0.)],
            &[ef(0, 1, Pedestrian, EF_AREA | EF_COVERED), ef(1, 2, Pedestrian, EF_AREA)],
        );
        for (i, &e) in es.iter().enumerate() {
            b.ways(&[e], i as u32 + 1);
        }
        let r = b.build();
        assert_eq!(
            (texts(&rt0(&r, es[0], es[0], &NORMAL))[1], texts(&rt0(&r, es[1], es[1], &NORMAL))[1]),
            ("Walk 30 m across the hall", "Walk 30 m across the square")
        );
        let glued = |ramp: bool| {
            let (mut b, n, es) = Gb::from_spec(
                &[(0., 0.), (40., 0.), (80., 0.)],
                &[elf(0, 1, Corridor, -2, -2, EF_INDOOR | EF_TUNNEL), el(1, 2, Platform, 0, 0)],
            );
            if ramp {
                let (c, d) = (b.node(0., 10.), b.node(40., 10.));
                for (x, y, k, lv, fl) in [
                    (n[0], c, Corridor, (-2, -2), EF_INDOOR | EF_TUNNEL),
                    (c, d, Footway, (-2, 0), 0),
                    (d, n[2], Platform, (0, 0), 0),
                ] {
                    b.add(x, y, k, lv, fl, 0, "");
                }
            }
            (b.build(), es[0], es[1])
        };
        let (r, under, plat) = glued(true);
        let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));
        let (p, m) = (r.route(&s, &t, &NORMAL).unwrap(), o2m(&r, s, t, &NORMAL).unwrap());
        assert_eq!(
            texts(&p),
            vec![
                "Start on level \u{2212}1, heading east",
                "Walk 20 m through the underpass",
                "Go up to ground level (stairs or lift not mapped)",
                "Walk 20 m along the platform",
                "Arrive at your destination"
            ]
        );
        assert!(
            r.level_joins().len() == 1
                && (r.level_joins()[0].kind, &r.level_joins()[0].levels) == (LevelJoinKind::Levels, &vec![-2, 0])
                && (p.unmapped_level_changes, p.stairs_up, p.lifts) == (1, 0, 0)
                && close(p.dist_m, 40., 0.2)
                && close(p.cost.var_m, 40. + 2. * crate::net::JUMP_M_PER_HALF_LEVEL * STAIRS_FACTOR, 0.2)
                && close(m.var_m, p.cost.var_m, 0.2)
                && close(m.fix_s, p.cost.fix_s, 0.1)
                && r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes == 0
        );
        for (prof, (x, y)) in
            [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }]
                .into_iter()
                .flat_map(|prof| [(s, t), (t, s)].into_iter().map(move |xy| (prof, xy)))
        {
            let q = r.route(&x, &y, &prof).unwrap();
            assert!(
                q.unmapped_level_changes == 0
                    && close(q.dist_m, 131.2, 1.)
                    && q.steps.iter().any(|st| matches!(st.kind, SK::RampUp | SK::RampDown))
                    && texts(&q).iter().all(|x| !x.contains("not mapped"))
            );
        }
        let (r, under, plat) = glued(false);
        let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));
        assert!(
            r.route(&s, &t, &STEP_FREE).is_none()
                && r.route(&t, &s, &STEP_FREE).is_none()
                && o2m(&r, s, t, &STEP_FREE).is_none()
                && r.components(&STEP_FREE)[under as usize] != r.components(&STEP_FREE)[plat as usize]
                && texts(&r.route(&t, &s, &NORMAL).unwrap())
                    .contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)")
                && r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes == 1
        );
        let (r, _, es) =
            Gb::build_spec(&[(0., 0.), (40., 0.), (80., 0.)], &[el(0, 1, Road, -4, -4), el(1, 2, Road, -2, -2)]);
        assert!(r.level_joins().is_empty() && close(rt(&r, es[0], 0.5, es[1], 0.5, &STEP_FREE).dist_m, 40., 0.2));
        let (mut b, n, es) = Gb::from_spec(
            &[(0., 0.), (40., 0.), (80., 0.), (80., 40.), (40., 40.), (120., 40.)],
            &[
                e(0, 1, Path),
                elf(1, 2, Path, 2, 2, EF_BRIDGE),
                elf(2, 3, Footway, -2, -2, EF_TUNNEL),
                e(4, 3, Sidewalk),
                e(3, 5, Sidewalk),
            ],
        );
        b.ways(&[es[2]], 7);
        b.ways(&[es[3], es[4]], 8);
        let r = b.build();
        assert!(
            r.level_joins().iter().map(|j| j.node).collect::<Vec<_>>() == vec![n[2]]
                && r.route(&on(es[0], 0., &r), &on(es[1], 1., &r), &STEP_FREE).is_some()
                && r.components(&STEP_FREE)[es[2] as usize] == r.components(&STEP_FREE)[es[3] as usize]
        );
        let x_graph = |fl: u16| {
            let (mut b, _, es) = Gb::from_spec(
                &[(0., 0.), (40., 0.), (80., 0.), (40., 20.), (40., -20.)],
                &[
                    elf(0, 1, Corridor, -2, -2, fl),
                    elf(1, 2, Corridor, -2, -2, fl),
                    e(3, 1, Crossing),
                    e(1, 4, Footway),
                ],
            );
            b.ways(&[es[0], es[1]], 5);
            (b.build(), es[0], es[2], es[3])
        };
        let (r, tun, cross, foot) = x_graph(EF_TUNNEL);
        let over = rt(&r, cross, 0., foot, 1., &STEP_FREE);
        assert!(
            r.level_joins().len() == 1
                && r.level_joins()[0].kind == LevelJoinKind::StreetOverTunnel
                && r.route(&on(cross, 0., &r), &on(tun, 0., &r), &STEP_FREE).is_none()
                && close(over.dist_m, 40., 0.2)
                && over.unmapped_level_changes == 0
                && texts(&rt(&r, cross, 0., tun, 0., &NORMAL))
                    .contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)")
                && texts(&rt(&r, tun, 0., cross, 0., &NORMAL))
                    .contains(&"Go up to ground level (stairs or lift not mapped)")
        );
        let (r, tun, cross, _) = x_graph(EF_TUNNEL | EF_COVERED);
        assert!(r.level_joins().is_empty() && r.route(&on(cross, 0., &r), &on(tun, 0., &r), &STEP_FREE).is_some());
    }
    #[test]
    fn hills_and_backwards_search() {
        let (ignore, avoid_h) =
            (WalkProfile { hills: HillsPref::Ignore, ..NORMAL }, WalkProfile { hills: HillsPref::Avoid, ..NORMAL });
        let (r, s, e0, hill) = hill_world(HILL, 330.);
        let (from, to) = (on(s, 0., &r), on(e0, 1., &r));
        let (p0, p1, pb) = (
            r.route(&from, &to, &ignore).unwrap(),
            r.route(&from, &to, &NORMAL).unwrap(),
            r.route(&to, &from, &ignore).unwrap(),
        );
        assert!(
            over_hill(&p0, &r, hill)
                && close(p0.cost.var_m, 350., 0.5)
                && close(p0.climb_m, 12., 0.1)
                && close(p0.descent_m, 12., 0.1)
                && !over_hill(&p1, &r, hill)
                && p1.climb_m == 0.
                && close(p1.cost.var_m, 370., 1.)
                && over_hill(&pb, &r, hill)
                && close(pb.cost.var_m, 350., 0.5)
                && close(o2m(&r, from, to, &NORMAL).unwrap().var_m, 370., 1.)
                && close(o2m(&r, from, to, &ignore).unwrap().var_m, 350., 0.5)
        );
        for (slope, prof, want_hill) in [
            (HILL, NORMAL, true),
            (HILL, avoid_h, false),
            (HILL, STEP_FREE, true),
            (HILL, WalkProfile { hills: HillsPref::Avoid, ..STEP_FREE }, false),
            (EdgeSlope { steep_dm: [600, 600], ..HILL }, NORMAL, true),
            (EdgeSlope { steep_dm: [600, 600], ..HILL }, STEP_FREE, false),
            (EdgeSlope { steep_dm: [600, 600], ..HILL }, WalkProfile { hills: HillsPref::Ignore, ..STEP_FREE }, true),
        ] {
            let (r, s, e0, hill) = hill_world(slope, 400.);
            assert_eq!(over_hill(&rt0(&r, s, e0, &prof), &r, hill), want_hill);
        }
        let ((r, s, e0, _), (r0, s0, e1, _)) = (hill_world(HILL, 400.), hill_world(HILL, 330.));
        let mut g = (**r0.graph()).clone();
        g.slopes = Slopes::empty();
        let p = rt0(&WalkRouter::new(Arc::new(g)), s0, e1, &NORMAL);
        assert!(
            close(o2m(&r, on(s, 0., &r), on(e0, 1., &r), &avoid_h).unwrap().var_m, 440., 2.)
                && close(p.cost.var_m, 340., 0.5)
                && p.climb_m == 0.
        );
        let mut b = Gb::new();
        let (_, es) = b.chain(&[(0., 0.), (150., 0.), (300., 0.)], Footway);
        b.g.slopes = Slopes::from_edges(&[
            EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 20], effort_dm: [400, 0], steep_dm: [0, 0] },
            EdgeSlope::default(),
        ]);
        let r = b.build();
        let (a, z) = (on(es[0], 0., &r), on(es[1], 1., &r));
        let (fwd, back, down) = (
            o2m(&r, a, z, &ignore).unwrap(),
            o2m(&r, z, a, &WalkProfile { backwards: true, ..ignore }).unwrap(),
            o2m(&r, z, a, &ignore).unwrap(),
        );
        assert!(close(fwd.var_m, back.var_m, 0.1) && close(fwd.var_m, 310., 0.1) && close(down.var_m, 302., 0.1));
        let (r, _, es) = Gb::build_spec(
            &[(0., 0.), (50., 0.), (80., 0.), (130., 0.)],
            &[e(0, 1, Footway), ef(1, 2, Escalator, EF_ONEWAY_AB | EF_UP_AB), e(2, 3, Footway)],
        );
        let (s, d, bk) = (on(es[0], 0.5, &r), on(es[2], 0.5, &r), WalkProfile { backwards: true, ..NORMAL });
        let (fwd, back) = (o2m(&r, s, d, &NORMAL).unwrap(), o2m(&r, d, s, &bk).unwrap());
        assert!(
            o2m(&r, d, s, &NORMAL).is_none()
                && o2m(&r, s, d, &bk).is_none()
                && close(back.var_m, fwd.var_m, 0.1)
                && close(back.fix_s, fwd.fix_s, 0.1)
                && r.route(&s, &d, &NORMAL).is_some()
                && r.route(&d, &s, &NORMAL).is_none()
        );
    }
    #[test]
    fn route_choice_attrs_transitions_hours_and_heading() {
        let mk_sep = |sw: bool| {
            let (mut b, n, es) = Gb::from_spec(
                &[(-20., 0.), (0., 0.), (100., 0.), (120., 0.)],
                &[e(0, 1, Footway), e(1, 2, Road), e(2, 3, Footway)],
            );
            b.ea(es[1], EA_SIDEWALK_SEPARATE | RC_SECONDARY);
            let side = if sw {
                let (sn, se) = b.chain(&[(0., 6.), (100., 6.)], Sidewalk);
                for (x, y) in [(n[1], sn[0]), (sn[1], n[2])] {
                    b.edge_via(x, y, Footway, &[]);
                }
                se[0]
            } else {
                u32::MAX
            };
            (b.build(), es[0], es[1], es[2], side)
        };
        let ((r, s0, rd, e0, side), (r2, s2, rd2, e2, _)) = (mk_sep(true), mk_sep(false));
        let es = eo(&r, s0, e0, &NORMAL);
        assert!(
            es.contains(&side)
                && !es.contains(&rd)
                && close(rt0(&r, s0, e0, &NORMAL).cost.var_m, 152., 0.5)
                && eo(&r2, s2, e2, &NORMAL).contains(&rd2)
                && r2.quickest_many(&[(on(s2, 0., &r2), 0., 0.)], &[on(e2, 1., &r2)], &NORMAL, 140. / 1.3 + 1.)[0]
                    .is_some_and(|(_, c)| close(c.var_m, 140., 0.5))
        );
        let cw = |nf: u8, na: u8| {
            let mut b = Gb::new();
            let (rn, re) = b.chain(&[(-100., 0.), (0., 0.), (100., 0.)], RoadBusy);
            for &e in &re {
                b.ea(e, RC_PRIMARY);
            }
            b.nflag(rn[1], nf);
            if na != 0 {
                b.na(rn[1], na);
            }
            let ((nn, ne), (sn, se)) = (
                b.chain(&[(-50., 8.), (0., 8.), (15., 8.), (60., 8.)], Sidewalk),
                b.chain(&[(-50., -8.), (0., -8.), (15., -8.), (60., -8.)], Sidewalk),
            );
            let over = b.edge_via(nn[1], rn[1], Footway, &[]);
            b.edge_via(rn[1], sn[1], Footway, &[]);
            let zebra = b.add(nn[2], sn[2], Crossing, (N0, N0), EF_MARKED, 0, "");
            let r = b.build();
            (on(ne[0], 0.4, &r), on(se[0], 0.4, &r), r, zebra, over, (re[0], re[1]))
        };
        let (c, cm, cn) = (cw(0, 0), cw(NF_CROSSING, 0), cw(NF_CROSSING, NA_CROSSING_NO));
        let (es, esm) = (edges_of(&c.2, &c.0, &c.1, &NORMAL), edges_of(&cm.2, &cm.0, &cm.1, &NORMAL));
        assert!(
            es.contains(&c.3)
                && !es.contains(&c.4)
                && esm.contains(&cm.4)
                && !esm.contains(&cm.3)
                && close(c.2.many_to_many_raw(&[(c.0, 0., 0.)], &[c.1], &NORMAL, 900.)[0].unwrap().1.var_m, 106., 0.5)
                && close(qb(&c.2, c.0, c.1).cost.var_m, 76., 0.5)
                && close(qb(&cn.2, cn.0, cn.1).cost.var_m, 106., 0.5)
                && edges_of(&cn.2, &cn.0, &cn.1, &NORMAL).contains(&cn.3)
                && cn.2.route(&on(cn.5 .0, 0.5, &cn.2), &on(cn.5 .1, 0.5, &cn.2), &NORMAL).is_some()
                && cn.2.route(&on(cn.5 .0, 0.5, &cn.2), &on(cn.4, 0.5, &cn.2), &NORMAL).is_some()
        );
        let mut g = (**cw(0, NA_CROSSING_NO).2.graph()).clone();
        for ed in g.edges.iter_mut() {
            if ed.kind == Footway {
                ed.kind = Crossing;
            }
        }
        assert!(close(qb(&WalkRouter::new(Arc::new(g)), cn.0, cn.1).cost.var_m, 106., 0.5));
        for _ in 0..3 {
            assert!(
                close(qb(&c.2, c.0, c.1).cost.var_m, 76., 0.5) && close(qb(&cn.2, cn.0, cn.1).cost.var_m, 106., 0.5)
            );
        }
        let (r, n, es) = Gb::build_spec(
            &[
                (0., 0.),
                (50., 0.),
                (100., 0.),
                (0., 50.),
                (50., 50.),
                (100., 50.),
                (0., 100.),
                (50., 100.),
                (100., 100.),
            ],
            &[
                e(0, 1, Sidewalk),
                e(1, 2, Sidewalk),
                e(3, 4, Sidewalk),
                e(4, 5, Sidewalk),
                e(6, 7, Sidewalk),
                e(7, 8, Sidewalk),
                e(0, 3, Sidewalk),
                e(1, 4, Sidewalk),
                e(2, 5, Sidewalk),
                e(3, 6, Sidewalk),
                e(4, 7, Sidewalk),
                e(5, 8, Sidewalk),
            ],
        );
        let (s, t) = (on(es[0], 0., &r), on(es[11], 1., &r));
        let (p, gen) =
            (r.route(&s, &t, &NORMAL).unwrap(), r.route_between(&[(s, 0., 0.)], &[(t, 0., 0.)], &NORMAL).unwrap().3);
        assert!(
            close(p.cost.var_m, 200., 0.5)
                && p.geometry.iter().all(|q| q.dist_m(&r.graph().nodes[n[4] as usize]) > 1.)
                && close(gen, r.many_to_many_raw(&[(s, 0., 0.)], &[t], &NORMAL, 900.)[0].unwrap().2, 0.01)
                && close(
                    gen,
                    r.many_to_many_raw(&[(t, 0., 0.)], &[s], &WalkProfile { backwards: true, ..NORMAL }, 900.)[0]
                        .unwrap()
                        .2,
                    0.01
                )
        );
        let (mut b, _, es) = Gb::from_spec(
            &[(-10., 0.), (0., 0.), (100., 0.), (110., 0.), (0., 5.), (100., 5.)],
            &[
                e(0, 1, Sidewalk),
                e(1, 2, Road),
                e(2, 3, Sidewalk),
                e(1, 4, Sidewalk),
                e(4, 5, Sidewalk),
                e(5, 2, Sidewalk),
            ],
        );
        b.ea(es[1], EA_CAR_ONLY | RC_SERVICE);
        let pe = eo(&b.build(), es[0], es[2], &NORMAL);
        assert!(pe.contains(&es[4]) && !pe.contains(&es[1]));
        let at = |m: u16| Some(WalkTime { month: 11, mday: 24, wday: 1, minute: m });
        let (night, day) = (WalkProfile { at: at(23 * 60), ..NORMAL }, WalkProfile { at: at(12 * 60), ..NORMAL });
        let mk_h = |round: bool| {
            let mut b = Gb::new();
            let (n, es) = b.chain(&[(-10., 0.), (0., 0.), (100., 0.), (110., 0.)], Footway);
            b.hours(es[1], "oh:Mo-Su 06:00-22:00");
            if round {
                let m = b.node(50., 56.);
                for (x, y) in [(n[1], m), (m, n[2])] {
                    b.edge_via(x, y, Footway, &[]);
                }
            }
            (b.build(), es[0], es[1], es[2])
        };
        let ((r, s0, p, e0), (r1, s1, _, e1)) = (mk_h(true), mk_h(false));
        assert!(
            !eo(&r, s0, e0, &night).contains(&p)
                && eo(&r, s0, e0, &day).contains(&p)
                && eo(&r, s0, e0, &NORMAL).contains(&p)
                && rt0(&r, s0, e0, &day).closed_m == 0.
                && r.closed_ways(None).is_empty()
                && r.closed_ways(at(12 * 60)).is_empty()
                && r.closed_ways(at(9 * 60)) == r.closed_ways(at(12 * 60))
                && r.closed_ways(at(23 * 60)).len() == 1
                && r.closed_ways(at(23 * 60)) == r.closed_ways(at(3 * 60))
                && Arc::ptr_eq(&r.closed_ways(at(3 * 60)), &r.closed_ways(at(3 * 60)))
                && close(rt0(&r1, s1, e1, &night).closed_m, 100., 0.5)
        );
        let mut b = Gb::new();
        let (_, es) = b.chain(&[(-10., 0.), (0., 0.), (100., 0.), (3000., 0.), (3100., 0.), (3110., 0.)], Footway);
        b.hours(es[1], "oh:Mo-Su 06:00-22:00");
        b.hours(es[3], "oh:Mo-Su 08:00-20:00");
        let r = b.build();
        let (far_h, both, s0) =
            (r.closed_ways(at(7 * 60)).to_vec(), r.closed_ways(at(23 * 60)).to_vec(), on(es[0], 0., &r));
        let near_h: Vec<u32> = both.iter().copied().filter(|h| !far_h.contains(h)).collect();
        assert!(
            (far_h.len(), both.len()) == (1, 2)
                && r.hours_within(&[(s0, 0., 0.)], &[on(es[2], 0.1, &r)], &NORMAL, 120.) == near_h
                && r.hours_within(&[(s0, 0., 0.)], &[on(es[4], 1., &r)], &NORMAL, 6000.) == both
                && r.hours_within(&[(s0, 0., 0.)], &[], &NORMAL, 6000.).is_empty()
        );
        assert_eq!(
            format!(
                "{:?}",
                r.many_to_many(&[(s0, 0., 0.)], &[on(es[2], 0.1, &r)], &WalkProfile { at: at(7 * 60), ..NORMAL }, 120.)
            ),
            format!(
                "{:?}",
                r.many_to_many(
                    &[(s0, 0., 0.)],
                    &[on(es[2], 0.1, &r)],
                    &WalkProfile { at: at(12 * 60), ..NORMAL },
                    120.
                )
            )
        );
        let hd = |deg| Heading { at: pt(0., 50.), deg };
        let (r, n, es) = Gb::build_spec(
            &[(0., 0.), (0., 100.), (60., 0.), (60., 100.)],
            &[e(0, 1, Footway), e(0, 2, Footway), e(1, 3, Footway), e(2, 3, Footway)],
        );
        let corner = r.graph().nodes[n[1] as usize];
        for (y, h, want) in [
            (40., None, (false, 150.)),
            (40., Some(180.), (false, 150.)),
            (40., Some(0.), (true, 170.)),
            (40., Some(25.), (true, 170.)),
            (40., Some(90.), (false, 150.)),
            (5., Some(0.), (false, 115.)),
        ] {
            let (p, _) = rbh(&r, on(es[0], 0.5, &r), on(es[3], y / 100., &r), h.map(hd).as_ref());
            assert_eq!((p.geometry.iter().any(|q| q.dist_m(&corner) < 1.), p.dist_m.round()), want);
        }
        assert_eq!(qb(&r, on(es[0], 0.5, &r), on(es[3], 0.4, &r)).dist_m.round(), 150.);
        let (r, _, es) = Gb::build_spec(&[(0., 0.), (0., 100.)], &[e(0, 1, Footway)]);
        let s = on(es[0], 0.5, &r);
        let gens = |f| {
            let ((p, g1), (_, g0)) = (rbh(&r, s, on(es[0], f, &r), Some(&hd(0.))), rbh(&r, s, on(es[0], f, &r), None));
            (p.dist_m.round(), g1 - g0)
        };
        assert!(
            gens(0.1).0 == 40.
                && close(gens(0.1).1, TURN_BACK_S, 0.5)
                && gens(0.3).0 == 20.
                && close(gens(0.3).1, 0., 0.01)
                && close(gens(0.9).1, 0., 0.01)
        );
        let mut b = Gb::new();
        let (j, k) = (b.node(0., 0.), b.node(40., 20.));
        let (bend, short) =
            (b.edge_via(j, k, Footway, &[(0., 100.), (40., 100.)]), b.edge_via(j, k, Footway, &[(20., -15.)]));
        let r = b.build();
        let (s, t) = (r.snap_at(bend, 50. / 220.), r.snap_at(short, 1.));
        for (h, want) in [(None, 115.), (Some(hd(0.)), 170.), (Some(hd(180.)), 115.)] {
            assert_eq!(rbh(&r, s, t, h.as_ref()).0.dist_m.round(), want);
        }
    }
    #[test]
    fn kerb_offsets_and_edge_cases() {
        let fr = LocalFrame::at_deg(47.2, 8.72);
        let (kxy, near) = (|p: LatLon| fr.xy(p), |a: (f64, f64), b: (f64, f64)| (a.0 - b.0).hypot(a.1 - b.1) < 0.05);
        let road = |v0, v1, len_m| KerbPiece {
            v0,
            v1,
            left_m: 2.5,
            right_m: 2.5,
            pref: 0,
            fixed: false,
            cross_end: false,
            len_m,
        };
        let run = |pts: &[(f64, f64)], pieces: &[KerbPiece], pinned: &[u32]| {
            let mut g: Vec<LatLon> = pts.iter().map(|&xy| fr.ll(xy)).collect();
            let end = g.len() as u32 - 2;
            (kerb_apply(&mut g, pieces, 1, end, pinned), g)
        };
        let (a, b) =
            (KerbPiece { cross_end: true, pref: -1, ..road(0, 2, 100.) }, KerbPiece { pref: 1, ..road(2, 4, 100.) });
        type KerbCase<'a> = (&'a [(f64, f64)], &'a [KerbPiece], &'a [u32], bool, &'a [(usize, (f64, f64))]);
        let cases: &[KerbCase] = &[
            (
                &[(0., -4.), (0., 0.), (50., 0.), (100., 0.), (100., -4.)],
                &[road(0, 2, 100.)],
                &[],
                true,
                &[(0, (0., -4.)), (1, (0., -2.5)), (2, (50., -2.5)), (3, (100., -2.5)), (4, (100., -4.))],
            ),
            (
                &[(0., -4.), (0., 0.), (100., 0.), (200., 0.), (200., 4.)],
                &[KerbPiece { pref: 1, left_m: 3.5, ..road(0, 2, 200.) }],
                &[],
                true,
                &[(2, (100., 3.5))],
            ),
            (
                &[(0., -4.), (0., 0.), (90., 0.), (100., 0.), (110., 0.), (200., 0.), (200., 4.)],
                &[a, b],
                &[],
                true,
                &[(2, (90., -2.5)), (3, (100., 0.)), (4, (110., 2.5))],
            ),
            (
                &[(0., 0.), (0., 0.), (100., 0.), (100., 0.)],
                &[KerbPiece { pref: 1, ..road(0, 1, 100.) }],
                &[],
                true,
                &[(1, (0., 2.5)), (2, (100., 2.5))],
            ),
            (
                &[(0., 0.), (0., 0.), (100., 0.), (100., 0.)],
                &[KerbPiece { pref: -1, ..road(0, 1, 100.) }],
                &[],
                true,
                &[(1, (0., -2.5)), (2, (100., -2.5))],
            ),
            (
                &[(0., -4.), (0., 0.), (100., 0.), (200., 0.), (200., -4.)],
                &[road(0, 1, 100.), KerbPiece { fixed: true, ..road(1, 2, 100.) }],
                &[],
                true,
                &[(1, (0., -2.5)), (2, (100., 0.)), (3, (200., 0.))],
            ),
            (
                &[(0., 0.), (0., 0.), (50., 0.), (50., 50.), (50., 50.)],
                &[road(0, 2, 100.)],
                &[],
                true,
                &[(2, (47.5, 2.5))],
            ),
            (
                &[(0., -1.8), (0., 0.), (100., 0.), (100., -5.)],
                &[KerbPiece { right_m: 3.5, ..road(0, 1, 100.) }],
                &[],
                true,
                &[(1, (0., -1.8)), (2, (100., -3.5))],
            ),
            (&[(0., -4.), (0., 0.), (6., 0.), (6., -4.)], &[road(0, 1, 6.)], &[], false, &[]),
            (
                &[(0., -4.), (0., 0.), (60., 0.), (60., -4.)],
                &[KerbPiece { fixed: true, ..road(0, 1, 60.) }],
                &[],
                false,
                &[],
            ),
            (&[(0., -4.), (0., 0.), (60., 0.), (60., -4.)], &[road(0, 1, 60.)], &[1, 2], false, &[]),
        ];
        for &(pts, pcs, pin, want_ok, checks) in cases {
            let (ok, g) = run(pts, pcs, pin);
            assert!(ok == want_ok && checks.iter().all(|&(idx, xy)| near(kxy(g[idx]), xy)));
        }
        let (ok, g) = run(
            &[(0., -4.), (0., 0.), (100., 0.), (200., 0.), (200., 4.)],
            &[KerbPiece { v1: 1, ..a }, KerbPiece { v0: 1, v1: 2, ..b }],
            &[],
        );
        let ys: Vec<f64> = g[1..4].iter().map(|p| kxy(*p).1).collect();
        let bk = (50. - 50. * 35f64.to_radians().cos(), 50. * 35f64.to_radians().sin());
        let ((ok2, g2), (ok3, g3), (ok4, g4)) = (
            run(&[(0., 0.), (0., 0.), (50., 0.), bk, bk], &[road(0, 2, 100.)], &[]),
            run(&[(0., 0.), (0., 0.), (50., 0.), (50., 0.), (50., 50.), (50., 50.)], &[road(0, 3, 100.)], &[]),
            run(&[(0., 0.), (0., 0.), (40., 0.), (40., 2.), (0., 2.), (0., 2.)], &[road(0, 3, 82.)], &[]),
        );
        let pts = [(0., 0.), (0., 0.), (20., 0.), (20., 1.), (19., 1.), (19., -19.), (19., -19.)];
        let (_, g5) = run(&pts, &[road(0, 4, 42.)], &[]);
        assert!(
            ok && ys.iter().all(|y| y.abs() > 2. && y.signum() == ys[0].signum())
                && ok2
                && ((kxy(g2[2]).0 - 50.).hypot(kxy(g2[2]).1) - 5.).abs() < 0.05
                && ok3
                && near(kxy(g3[2]), kxy(g3[3]))
                && near(kxy(g3[2]), (47.5, 2.5))
                && ok4
                && kxy(g4[2]).0 < 40.
                && near(kxy(g4[2]), kxy(g4[3]))
                && (1..5).all(|k| {
                    let ((p, q), (o0, o1)) = ((kxy(g5[k]), kxy(g5[k + 1])), (pts[k], pts[k + 1]));
                    (q.0 - p.0) * (o1.0 - o0.0) + (q.1 - p.1) * (o1.1 - o0.1) >= -1e-6
                })
        );
    }
}

type Seed<'a> = (&'a Arc, f32, f32, f32, u32);
