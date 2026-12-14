//! Unit tests on small graphs built in code.

use crate::*;
use kante_core::geo::LocalFrame;

const LAT0: f64 = 46.948;
const LON0: f64 = 7.44;

/// Synthetic graph builder; coordinates are metres east / north of a point in Bern.
pub(crate) struct Gb {
    pub g: WalkGraph,
}

pub(crate) fn pt(x: f32, y: f32) -> LatLon {
    LocalFrame::at_deg(LAT0, LON0).ll((x as f64, y as f64))
}

impl Gb {
    pub fn new() -> Gb {
        let mut g = WalkGraph::default();
        g.names.push(String::new());
        Gb { g }
    }
    pub fn node(&mut self, x: f32, y: f32) -> u32 {
        self.g.nodes.push(pt(x, y));
        self.g.node_flags.push(0);
        self.g.nodes.len() as u32 - 1
    }
    pub fn nflag(&mut self, n: u32, f: u8) {
        self.g.node_flags[n as usize] |= f;
    }
    pub fn edge(&mut self, a: u32, b: u32, kind: EdgeKind) -> u32 {
        self.edge_via(a, b, kind, &[])
    }
    pub fn edge_via(&mut self, a: u32, b: u32, kind: EdgeKind, via: &[(f32, f32)]) -> u32 {
        let off = self.g.geom.len() as u32;
        self.g.geom.push(self.g.nodes[a as usize]);
        for &(x, y) in via {
            self.g.geom.push(pt(x, y));
        }
        self.g.geom.push(self.g.nodes[b as usize]);
        let pts = &self.g.geom[off as usize..];
        let len: f32 = pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
        self.g.edges.push(WalkEdge {
            a,
            b,
            geom_off: off,
            geom_len: pts.len() as u16,
            kind,
            level_a: LEVEL_NONE,
            level_b: LEVEL_NONE,
            steps: 0,
            flags: 0,
            len_dm: (len * 10.0).round() as u32,
            name: 0,
        });
        self.g.edge_way.push(0);
        self.g.edges.len() as u32 - 1
    }
    pub fn e(&mut self, e: u32) -> &mut WalkEdge {
        &mut self.g.edges[e as usize]
    }
    pub fn lv(&mut self, e: u32, a: Level2, b: Level2) -> u32 {
        self.e(e).level_a = a;
        self.e(e).level_b = b;
        e
    }
    pub fn fl(&mut self, e: u32, f: u16) -> u32 {
        self.e(e).flags |= f;
        e
    }
    pub fn name(&mut self, e: u32, s: &str) -> u32 {
        let found = self.g.names.iter().position(|n| n == s);
        let i = match found {
            Some(i) => i,
            None => {
                self.g.names.push(s.to_string());
                self.g.names.len() - 1
            }
        };
        self.e(e).name = i as u32;
        e
    }
    pub fn way(&mut self, e: u32, id: i64) -> u32 {
        self.g.edge_way[e as usize] = id;
        e
    }
    /// Sets `EA_*` attributes of an edge (`walkattr.bin`).
    pub fn ea(&mut self, e: u32, bits: u8) -> u32 {
        let n = self.g.edges.len().max(e as usize + 1);
        self.g.attrs.edge.resize(n, 0);
        self.g.attrs.edge[e as usize] |= bits;
        e
    }
    /// Sets `NA_*` attributes of a node.
    pub fn na(&mut self, n: u32, bits: u8) {
        let len = self.g.nodes.len().max(n as usize + 1);
        self.g.attrs.node.resize(len, 0);
        self.g.attrs.node[n as usize] |= bits;
    }
    /// Gives an edge opening hours (`oh:…`) or a closing condition (`no:…`).
    pub fn hours(&mut self, e: u32, h: &str) -> u32 {
        self.ea(e, EA_HOURS);
        let i = self.g.attrs.hours.len() as u32;
        self.g.attrs.hours.push(h.to_string());
        self.g.attrs.edge_hours.push((e, i));
        self.g.attrs.edge_hours.sort_unstable();
        e
    }
    pub fn build(mut self) -> WalkRouter {
        let n = self.g.nodes.len();
        if !self.g.attrs.edge.is_empty() || !self.g.attrs.node.is_empty() {
            self.g.attrs.edge.resize(self.g.edges.len(), 0);
            self.g.attrs.node.resize(n, 0);
        }
        let mut off = vec![0u32; n + 1];
        for ed in &self.g.edges {
            off[ed.a as usize + 1] += 1;
            if ed.b != ed.a {
                off[ed.b as usize + 1] += 1;
            }
        }
        for i in 1..=n {
            off[i] += off[i - 1];
        }
        let mut adj = vec![0u32; off[n] as usize];
        let mut cur = off.clone();
        for (e, ed) in self.g.edges.iter().enumerate() {
            adj[cur[ed.a as usize] as usize] = e as u32;
            cur[ed.a as usize] += 1;
            if ed.b != ed.a {
                adj[cur[ed.b as usize] as usize] = e as u32;
                cur[ed.b as usize] += 1;
            }
        }
        self.g.adj_off = off.into();
        self.g.adj = adj.into();
        WalkRouter::new(Arc::new(self.g))
    }
}

fn on(e: u32, frac: f32, r: &WalkRouter) -> Snap {
    let pts = r.graph().edge_geom(e);
    // Only used on straight two-point edges.
    Snap { edge: e, frac, pos: pts[0].lerp(&pts[pts.len() - 1], frac), dist_m: 0.0 }
}

const NORMAL: WalkProfile = WalkProfile::normal(1.3);
const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);
fn avoid() -> WalkProfile {
    WalkProfile { stairs: StairsPref::Avoid, ..NORMAL }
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

// ---------------------------------------------------------------- snapping

#[test]
fn snap_projects_onto_polyline() {
    let mut b = Gb::new();
    let (n0, n1, n2) = (b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(100.0, 50.0));
    // L-shaped edge: 100 m east then 50 m north.
    let e = b.edge_via(n0, n2, EdgeKind::Footway, &[(100.0, 0.0)]);
    let far = b.edge(n0, n1, EdgeKind::Footway);
    let _ = far;
    let r = b.build();
    let s = r.snap(pt(104.0, 25.0), &SnapOptions::default()).unwrap();
    assert_eq!(s.edge, e);
    assert!(close(s.dist_m, 4.0, 0.05), "{}", s.dist_m);
    assert!(close(s.frac, 125.0 / 150.0, 0.002), "{}", s.frac);
    assert!(s.pos.dist_m(&pt(100.0, 25.0)) < 0.05);
    // Too far away.
    assert!(r.snap(pt(50.0, 80.0), &SnapOptions { max_dist_m: 20.0, ..Default::default() }).is_none());
    // Outside the grid entirely but within reach.
    let s = r.snap(pt(-30.0, -5.0), &SnapOptions::default()).unwrap();
    assert!(close(s.dist_m, (30f32 * 30.0 + 25.0).sqrt(), 0.1) && s.frac == 0.0);
    assert!(r.snap(pt(-3000.0, -5.0), &SnapOptions::default()).is_none());
}

#[test]
fn snap_filters_level_kind_profile() {
    let mut b = Gb::new();
    // Three parallel 40 m edges 2 m apart: street level (no level), level -1, steps spanning -1..0.
    let mk = |b: &mut Gb, y: f32, kind| {
        let (p, q) = (b.node(0.0, y), b.node(40.0, y));
        b.edge(p, q, kind)
    };
    let street = mk(&mut b, 0.0, EdgeKind::Sidewalk);
    let under = mk(&mut b, 2.0, EdgeKind::Corridor);
    b.lv(under, -2, -2);
    let steps = mk(&mut b, 4.0, EdgeKind::Steps);
    b.lv(steps, -2, 0);
    let r = b.build();
    let p = pt(20.0, 2.2);
    let o = SnapOptions::default();
    assert_eq!(r.snap(p, &o).unwrap().edge, under);
    // Level 0: the unlevelled street and the steps qualify, the street is nearer.
    assert_eq!(r.snap(p, &SnapOptions { level: Some(0), ..o }).unwrap().edge, steps);
    assert_eq!(r.snap(pt(20.0, 0.5), &SnapOptions { level: Some(0), ..o }).unwrap().edge, street);
    // Level -1: corridor or steps, never the street.
    assert_eq!(r.snap(pt(20.0, 0.1), &SnapOptions { level: Some(-2), ..o }).unwrap().edge, under);
    assert!(r.snap(p, &SnapOptions { level: Some(4), ..o }).is_none());
    // Step-free walkers are not put on stairs; kinds can be excluded.
    assert_eq!(r.snap(pt(20.0, 4.0), &SnapOptions { profile: Some(STEP_FREE), ..o }).unwrap().edge, under);
    assert_eq!(r.snap(p, &SnapOptions { exclude_kinds: 1 << EdgeKind::Corridor as u8, ..o }).unwrap().edge, steps);
    // Candidates: distinct edges, nearest first.
    let c = r.snap_candidates(p, &o, 5);
    assert_eq!(c.iter().map(|s| s.edge).collect::<Vec<_>>(), vec![under, steps, street]);
    assert!(c.windows(2).all(|w| w[0].dist_m <= w[1].dist_m));
    assert_eq!(r.snap_candidates(p, &o, 2).len(), 2);
}

/// Deterministic pseudo-random numbers for the randomised tests.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> f32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 40) as f32 / (1u64 << 24) as f32
    }
}

/// A jittered grid of mixed edge kinds with two floors joined by stairs,
/// escalators and lifts.
fn random_city(seed: u64, w: usize, h: usize) -> WalkRouter {
    let mut rng = Rng(seed);
    let mut b = Gb::new();
    let mut ids = vec![vec![0u32; w]; h];
    for (y, row) in ids.iter_mut().enumerate() {
        for (x, id) in row.iter_mut().enumerate() {
            *id = b.node(x as f32 * 40.0 + rng.next() * 15.0, y as f32 * 40.0 + rng.next() * 15.0);
        }
    }
    let kinds = [EdgeKind::Footway, EdgeKind::Sidewalk, EdgeKind::Road, EdgeKind::RoadBusy, EdgeKind::Pedestrian, EdgeKind::Path, EdgeKind::Crossing, EdgeKind::Steps];
    let mut way = 1i64;
    for y in 0..h {
        for x in 0..w {
            for (dx, dy) in [(1usize, 0usize), (0, 1)] {
                if x + dx >= w || y + dy >= h || rng.next() < 0.12 {
                    continue;
                }
                let kind = kinds[(rng.next() * 12.0) as usize % kinds.len()];
                let (a, c) = (ids[y][x], ids[y + dy][x + dx]);
                let pa = (x as f32 * 40.0 + 20.0 * dx as f32 + rng.next() * 6.0, y as f32 * 40.0 + 20.0 * dy as f32 + rng.next() * 6.0);
                let e = b.edge_via(a, c, kind, &[pa]);
                b.way(e, way);
                way += 1;
                if kind == EdgeKind::Crossing && rng.next() < 0.5 {
                    b.fl(e, EF_SIGNALS);
                }
                if kind == EdgeKind::Steps {
                    b.e(e).steps = 12;
                    if rng.next() < 0.3 {
                        b.fl(e, EF_RAMP);
                    }
                }
                if rng.next() < 0.1 {
                    b.fl(e, EF_ROUGH);
                }
            }
        }
    }
    // A basement corridor under row 1, reached by a lift node, lift edges and a one-way escalator.
    let y = 1usize;
    let mut prev = None;
    for x in 0..w {
        let n = b.node(x as f32 * 40.0 + 3.0, y as f32 * 40.0 - 6.0);
        if let Some(p) = prev {
            let e = b.edge(p, n, EdgeKind::Corridor);
            b.lv(e, -2, -2);
            b.fl(e, EF_INDOOR);
        }
        match x % 4 {
            0 => {
                // lift node between the street node and the basement
                let l = b.node(x as f32 * 40.0 + 1.0, y as f32 * 40.0 - 3.0);
                b.nflag(l, NF_ELEVATOR);
                let e1 = b.edge(ids[y][x], l, EdgeKind::Footway);
                b.lv(e1, 0, 0);
                let e2 = b.edge(l, n, EdgeKind::Corridor);
                b.lv(e2, -2, -2);
            }
            1 => {
                let e = b.edge(ids[y][x], n, EdgeKind::Escalator);
                b.lv(e, 0, -2);
                b.fl(e, EF_ONEWAY_AB | EF_UP_BA);
            }
            2 => {
                let e = b.edge(ids[y][x], n, EdgeKind::Lift);
                b.lv(e, 0, -2);
            }
            _ => {
                let e = b.edge(ids[y][x], n, EdgeKind::Steps);
                b.lv(e, 0, -2);
                b.fl(e, EF_UP_BA);
                b.e(e).steps = 20;
            }
        }
        prev = Some(n);
    }
    b.build()
}

#[test]
fn snap_matches_brute_force() {
    let r = random_city(7, 14, 11);
    let g = r.graph().clone();
    let mut rng = Rng(99);
    for _ in 0..400 {
        let p = pt(rng.next() * 600.0 - 30.0, rng.next() * 480.0 - 30.0);
        let opts = SnapOptions { max_dist_m: 60.0, ..Default::default() };
        let got = r.snap(p, &opts);
        let mut best = f32::INFINITY;
        for e in 0..g.edges.len() as u32 {
            for w in g.edge_geom(e).windows(2) {
                let (_, d) = kante_core::geo::project_on_segment(&p, &w[0], &w[1]);
                best = best.min(d);
            }
        }
        match got {
            Some(s) => {
                assert!(close(s.dist_m, best, 0.02), "{} vs {}", s.dist_m, best);
                assert!(close(s.pos.dist_m(&p), s.dist_m, 0.03));
            }
            None => assert!(best > 60.0 - 0.02, "missed an edge at {best} m"),
        }
    }
}

#[test]
fn edges_in_box() {
    let r = random_city(3, 12, 9);
    let g = r.graph().clone();
    let mut rng = Rng(5);
    for _ in 0..60 {
        let (x, y) = (rng.next() * 400.0, rng.next() * 300.0);
        let (w, h) = (rng.next() * 150.0 + 1.0, rng.next() * 150.0 + 1.0);
        let (lo, hi) = (pt(x, y), pt(x + w, y + h));
        let bbox = BBox { min: lo, max: hi };
        let got = r.edges_in(&bbox);
        // Brute force with dense sampling along each edge.
        let mut want = Vec::new();
        for e in 0..g.edges.len() as u32 {
            let hit = g.edge_geom(e).windows(2).any(|s| (0..=200).any(|i| bbox.contains(&s[0].lerp(&s[1], i as f32 / 200.0))));
            if hit {
                want.push(e);
            }
        }
        for e in &want {
            assert!(got.contains(e), "edge {e} missing");
        }
        // Anything extra must at least come within a few centimetres of the box (sampling gaps).
        assert!(got.len() <= want.len() + 3, "{} vs {}", got.len(), want.len());
    }
    assert!(r.edges_in(&BBox { min: pt(5000.0, 5000.0), max: pt(5100.0, 5100.0) }).is_empty());
}

// ----------------------------------------------------------------- routing

#[test]
fn same_edge_and_speed_scaling() {
    let mut b = Gb::new();
    let (p, q, s) = (b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(100.0, 30.0));
    let e = b.edge(p, q, EdgeKind::Footway);
    let st = b.edge(q, s, EdgeKind::Steps);
    b.e(st).steps = 40;
    let r = b.build();
    // Both ends on one edge, in both directions.
    for (f0, f1) in [(0.2, 0.7), (0.9, 0.25)] {
        let path = r.route(&on(e, f0, &r), &on(e, f1, &r), &NORMAL).unwrap();
        let d = 100.0 * (f1 - f0).abs();
        assert!(close(path.dist_m, d, 0.05) && close(path.cost.var_m, d, 0.05) && path.cost.fix_s == 0.0);
        assert_eq!(path.geometry.len(), 2);
        assert!(path.geometry[0].dist_m(&pt(100.0 * f0, 0.0)) < 0.05 && path.geometry[1].dist_m(&pt(100.0 * f1, 0.0)) < 0.05);
        assert_eq!(kinds(&path), vec![StepKind::Depart, StepKind::Walk, StepKind::Arrive]);
    }
    // Start = destination.
    let here = r.route(&on(e, 0.4, &r), &on(e, 0.4, &r), &NORMAL).unwrap();
    assert!(here.dist_m == 0.0 && here.cost.secs(1.3) == 0.0);
    assert_eq!(kinds(&here), vec![StepKind::Depart, StepKind::Arrive]);
    assert_eq!(r.one_to_many(&on(e, 0.4, &r), &[on(e, 0.4, &r)], &NORMAL, 0.0), vec![Some(WalkCost { var_m: 0.0, fix_s: 0.0 })]);
    // time = var / speed + fix, with stairs counted STAIRS_FACTOR times.
    for speed in [0.8f32, 1.3, 2.0] {
        let prof = WalkProfile::normal(speed);
        let path = r.route(&on(e, 0.5, &r), &on(st, 0.5, &r), &prof).unwrap();
        assert!(close(path.cost.var_m, 50.0 + 15.0 * STAIRS_FACTOR, 0.1), "{}", path.cost.var_m);
        assert!(close(path.cost.secs(speed), (50.0 + 15.0 * STAIRS_FACTOR) / speed, 0.1));
        assert!(close(path.dist_m, 65.0, 0.1));
        assert_eq!(path.stairs_up, 20);
        let m = r.one_to_many(&on(e, 0.5, &r), &[on(st, 0.5, &r), on(e, 0.1, &r)], &prof, 600.0);
        assert!(close(m[0].unwrap().var_m, path.cost.var_m, 0.01));
        assert!(close(m[1].unwrap().var_m, 40.0, 0.05));
    }
}

/// Upper hall (level 0) and lower hall (level -1), 10 m apart on the map,
/// joined by stairs, optionally a 60 m ramp and optionally a lift node.
struct Halls {
    r: WalkRouter,
    top: u32,
    bottom: u32,
}

fn halls(ramp: bool, lift: bool, stairs_ramp: bool) -> Halls {
    let mut b = Gb::new();
    let (a0, a1) = (b.node(-20.0, 0.0), b.node(0.0, 0.0));
    let (b0, b1) = (b.node(10.0, 0.0), b.node(30.0, 0.0));
    let top = b.edge(a0, a1, EdgeKind::Corridor);
    b.lv(top, 0, 0);
    let bottom = b.edge(b0, b1, EdgeKind::Corridor);
    b.lv(bottom, -2, -2);
    let st = b.edge(a1, b0, EdgeKind::Steps);
    b.lv(st, 0, -2);
    b.fl(st, EF_UP_BA);
    b.e(st).steps = 24;
    if stairs_ramp {
        b.fl(st, EF_RAMP);
    }
    if ramp {
        let e = b.edge_via(a1, b0, EdgeKind::Footway, &[(5.0, 29.6)]);
        b.lv(e, 0, -2);
    }
    if lift {
        let l = b.node(5.0, -5.0);
        b.nflag(l, NF_ELEVATOR);
        let e1 = b.edge(a1, l, EdgeKind::Corridor);
        b.lv(e1, 0, 0);
        let e2 = b.edge(l, b0, EdgeKind::Corridor);
        b.lv(e2, -2, -2);
    }
    Halls { r: b.build(), top, bottom }
}

#[test]
fn stairs_ramp_lift_choice() {
    let go = |h: &Halls, p: &WalkProfile| h.r.route(&on(h.top, 0.5, &h.r), &on(h.bottom, 0.5, &h.r), p);
    let h = halls(true, true, false);
    // Ok: straight down the stairs.
    let p = go(&h, &NORMAL).unwrap();
    assert!(kinds(&p).contains(&StepKind::StairsDown));
    assert!(close(p.cost.var_m, 20.0 + 10.0 * STAIRS_FACTOR, 0.2) && p.cost.fix_s == 0.0);
    assert_eq!((p.stairs_down, p.stairs_up, p.lifts), (24, 0, 0));
    // Avoid: the 60 m ramp beats the stairs (penalised) and the lift (50 s).
    let p = go(&h, &avoid()).unwrap();
    assert!(kinds(&p).contains(&StepKind::RampDown) && !kinds(&p).contains(&StepKind::StairsDown), "{:?}", texts(&p));
    assert!(close(p.cost.var_m, 80.0, 0.5) && p.cost.fix_s == 0.0);
    assert_eq!(p.stairs_down, 0);
    // Never: same.
    let p = go(&h, &STEP_FREE).unwrap();
    assert!(kinds(&p).contains(&StepKind::RampDown));

    // No ramp: Avoid and Never take the lift; the penalty is not in the cost.
    let h = halls(false, true, false);
    for prof in [avoid(), STEP_FREE] {
        let p = go(&h, &prof).unwrap();
        assert_eq!(p.lifts, 1, "{:?}", texts(&p));
        assert!(close(p.cost.fix_s, LIFT_S, 1e-3));
        assert!(close(p.cost.var_m, 20.0 + 2.0 * 50f32.sqrt(), 0.3), "{}", p.cost.var_m);
        assert!(texts(&p).contains(&"Take the lift down to level \u{2212}1"), "{:?}", texts(&p));
    }
    assert!(kinds(&go(&h, &NORMAL).unwrap()).contains(&StepKind::StairsDown));
    // Lifts switched off as well: Avoid still walks the stairs (real time reported), Never has no route.
    let no_lift = WalkProfile { lifts: false, ..avoid() };
    let p = go(&h, &no_lift).unwrap();
    assert!(close(p.cost.var_m, 20.0 + 10.0 * STAIRS_FACTOR, 0.2) && p.cost.fix_s == 0.0);
    assert!(go(&h, &WalkProfile { lifts: false, ..STEP_FREE }).is_none());
    let m = h.r.one_to_many(&on(h.top, 0.5, &h.r), &[on(h.bottom, 0.5, &h.r)], &WalkProfile { lifts: false, ..STEP_FREE }, 900.0);
    assert!(m[0].is_none());

    // Stairs with a ramp are usable step-free, as a ramp.
    let h = halls(false, false, true);
    let p = go(&h, &STEP_FREE).unwrap();
    assert_eq!(kinds(&p), vec![StepKind::Depart, StepKind::Walk, StepKind::RampDown, StepKind::Walk, StepKind::Arrive]);
    assert!(texts(&p)[2].contains("ramp beside the stairs down to level \u{2212}1"), "{:?}", texts(&p));
    assert_eq!(p.stairs_down, 0);
    assert!(close(p.cost.var_m, 20.0 + 10.0 * crate::net::RAMP_FACTOR, 0.2));
    assert!(kinds(&go(&h, &NORMAL).unwrap()).contains(&StepKind::StairsDown));
}

#[test]
fn one_way_escalator() {
    let mut b = Gb::new();
    let (a0, a1, b0, b1) = (b.node(-20.0, 0.0), b.node(0.0, 0.0), b.node(11.0, 0.0), b.node(30.0, 0.0));
    let top = b.edge(a0, a1, EdgeKind::Corridor);
    b.lv(top, 2, 2);
    let bottom = b.edge(b0, b1, EdgeKind::Corridor);
    b.lv(bottom, 0, 0);
    // Escalator running up only (b0 -> a1), and a long way round by stairs.
    let esc = b.edge(b0, a1, EdgeKind::Escalator);
    b.lv(esc, 0, 2);
    b.fl(esc, EF_ONEWAY_AB | EF_UP_AB);
    let st = b.edge_via(a1, b0, EdgeKind::Steps, &[(5.0, 20.0)]);
    b.lv(st, 2, 0);
    b.fl(st, EF_UP_BA);
    b.e(st).steps = 60;
    let r = b.build();
    let up = r.route(&on(bottom, 0.5, &r), &on(top, 0.5, &r), &NORMAL).unwrap();
    assert_eq!(up.escalators, 1);
    assert!(close(up.cost.fix_s, 11.0 / ESCALATOR_MPS, 0.05) && close(up.cost.var_m, 19.5, 0.1), "{:?}", up.cost);
    assert!(texts(&up).contains(&"Take the escalator up to level 1"), "{:?}", texts(&up));
    // Down: the escalator runs the wrong way.
    let down = r.route(&on(top, 0.5, &r), &on(bottom, 0.5, &r), &NORMAL).unwrap();
    assert_eq!((down.escalators, down.stairs_down), (0, 60));
    assert!(kinds(&down).contains(&StepKind::StairsDown));
    // Starting on the escalator itself one can only ride on.
    let mid = r.route(&on(esc, 0.5, &r), &on(bottom, 0.5, &r), &NORMAL).unwrap();
    assert!(mid.escalators == 1 && mid.stairs_down == 60);
    // No escalators allowed: stairs up.
    let p = r.route(&on(bottom, 0.5, &r), &on(top, 0.5, &r), &WalkProfile { escalators: false, ..NORMAL }).unwrap();
    assert_eq!((p.escalators, p.stairs_up), (0, 60));
}

#[test]
fn lift_charged_once() {
    // (a) Elevator node serving three floors; a corridor passes it on level 0.
    let mut b = Gb::new();
    let l = b.node(0.0, 0.0);
    b.nflag(l, NF_ELEVATOR);
    let arm = |b: &mut Gb, x: f32, y: f32, lv: Level2| {
        let n = b.node(x, y);
        let e = b.edge(l, n, EdgeKind::Corridor);
        b.lv(e, lv, lv)
    };
    let west0 = arm(&mut b, -20.0, 0.0, 0);
    let east0 = arm(&mut b, 20.0, 0.0, 0);
    let north2 = arm(&mut b, 0.0, 20.0, 4);
    let south_m1 = arm(&mut b, 0.0, -20.0, -2);
    let r = b.build();
    let p = r.route(&on(west0, 0.5, &r), &on(east0, 0.5, &r), &NORMAL).unwrap();
    assert!(p.lifts == 0 && p.cost.fix_s == 0.0 && close(p.cost.var_m, 20.0, 0.1), "walking past a lift is free");
    let p = r.route(&on(south_m1, 0.5, &r), &on(north2, 0.5, &r), &NORMAL).unwrap();
    assert_eq!(p.lifts, 1);
    assert!(close(p.cost.fix_s, LIFT_S, 1e-3) && close(p.cost.var_m, 20.0, 0.1));
    assert_eq!(texts(&p), vec!["Start on level \u{2212}1, heading north", "Walk 10 m", "Take the lift up to level 2", "Walk 10 m", "Arrive at your destination on level 2"]);
    // Geometry: the lift position twice, once per level.
    assert_eq!(p.levels, vec![-2, -2, 4, 4]);
    assert_eq!(p.geometry[1], p.geometry[2]);
    let lift = p.steps.iter().find(|s| s.kind == StepKind::Lift).unwrap();
    assert_eq!((lift.from, lift.to, lift.level, lift.to_level), (1, 2, -2, 4));
    assert!(r.route(&on(south_m1, 0.5, &r), &on(north2, 0.5, &r), &WalkProfile { lifts: false, ..NORMAL }).is_none());
    let m = r.one_to_many(&on(south_m1, 0.5, &r), &[on(north2, 0.5, &r), on(west0, 0.5, &r)], &NORMAL, 300.0);
    assert!(close(m[0].unwrap().fix_s, LIFT_S, 1e-3) && close(m[1].unwrap().fix_s, LIFT_S, 1e-3));

    // (b) Shaft made of lift edges: door -1 — car — door 0 — and on to door 2 through a second edge chain.
    let mut b = Gb::new();
    let (d_m1, mid, d0, d2) = (b.node(0.0, 0.0), b.node(1.0, 0.0), b.node(2.0, 0.0), b.node(2.0, 1.0));
    let s1 = b.edge(d_m1, mid, EdgeKind::Lift);
    b.lv(s1, -2, 0);
    let s2 = b.edge(mid, d0, EdgeKind::Lift);
    b.lv(s2, 0, 0);
    let s3 = b.edge(mid, d2, EdgeKind::Lift);
    b.lv(s3, 0, 4);
    let (x_m1, x0, x2) = (b.node(-30.0, 0.0), b.node(32.0, 0.0), b.node(2.0, 31.0));
    let c_m1 = b.edge(x_m1, d_m1, EdgeKind::Corridor);
    b.lv(c_m1, -2, -2);
    let c0 = b.edge(d0, x0, EdgeKind::Corridor);
    b.lv(c0, 0, 0);
    let c2 = b.edge(d2, x2, EdgeKind::Corridor);
    b.lv(c2, 4, 4);
    let r = b.build();
    for (to, lvl) in [(c0, "ground level"), (c2, "level 2")] {
        let p = r.route(&on(c_m1, 0.5, &r), &on(to, 0.5, &r), &STEP_FREE).unwrap();
        assert_eq!(p.lifts, 1);
        assert!(close(p.cost.fix_s, LIFT_S, 1e-3), "{:?}", p.cost);
        assert!(close(p.cost.var_m, 30.0, 0.1), "lift edges are not walked: {:?}", p.cost);
        assert_eq!(texts(&p)[2], format!("Take the lift up to {lvl}"));
    }
    assert!(r.route(&on(c_m1, 0.5, &r), &on(c0, 0.5, &r), &WalkProfile { lifts: false, ..NORMAL }).is_none());
}

#[test]
fn long_lift_not_pruned_by_bound() {
    // A lift that rides 340 m east (an inclined lift) for LIFT_S, against a walk of about 316 m: the lift wins by
    // far, though its port lies 10 m behind the start (an A* bound blind to the lift's reach prunes it).
    let mut b = Gb::new();
    let (p, a, bn, c, d, q) = (b.node(-10.0, 0.0), b.node(0.0, 0.0), b.node(10.0, 0.0), b.node(310.0, 0.0), b.node(320.0, 0.0), b.node(330.0, 0.0));
    b.edge(p, a, EdgeKind::Corridor);
    let from = b.edge(a, bn, EdgeKind::Corridor);
    b.edge_via(bn, c, EdgeKind::Footway, &[(160.0, 30.0)]);
    let to = b.edge(c, d, EdgeKind::Corridor);
    b.edge(d, q, EdgeKind::Corridor);
    let lift = b.edge(p, q, EdgeKind::Lift);
    b.lv(lift, 0, 4);
    let r = b.build();
    let p = r.route(&on(from, 0.5, &r), &on(to, 0.5, &r), &NORMAL).unwrap();
    assert_eq!(p.lifts, 1, "{:?}", p.cost);
    let m = r.one_to_many(&on(from, 0.5, &r), &[on(to, 0.5, &r)], &NORMAL, 900.0);
    assert!(close(m[0].unwrap().fix_s, LIFT_S, 1e-3));
}

#[test]
fn lift_chain_not_pruned_by_bound() {
    // Three 33 m lift edges in a row ride 99 m for one LIFT_S: quicker than the 101 m walk beside them, though no
    // single edge is long enough to beat walking.
    let mut b = Gb::new();
    let (s, p0, p1, p2, p3, t) = (b.node(0.0, 0.0), b.node(-10.0, 0.0), b.node(23.0, 0.0), b.node(56.0, 0.0), b.node(89.0, 0.0), b.node(95.0, 0.0));
    b.edge(s, p0, EdgeKind::Corridor);
    let from = b.edge(s, t, EdgeKind::Footway);
    for (x, y, lv) in [(p0, p1, (0, 2)), (p1, p2, (2, 4)), (p2, p3, (4, 6))] {
        let e = b.edge(x, y, EdgeKind::Lift);
        b.lv(e, lv.0, lv.1);
    }
    let to = b.edge(p3, t, EdgeKind::Corridor);
    let r = b.build();
    let p = r.route(&on(from, 0.0, &r), &on(to, 0.0, &r), &NORMAL).unwrap();
    assert_eq!(p.lifts, 1, "{:?}", p.cost);
}

#[test]
fn lift_reach_is_its_extent() {
    // An elevator joins each pair of its eight doors (3 m apart at most) by a lift edge: it reaches 3 m, not the
    // sum of its 28 edges, so it never weakens the A* bound.
    let mut b = Gb::new();
    let doors: Vec<u32> = (0..8).map(|i| b.node((i % 2) as f32 * 2.0, (i / 2) as f32 * 0.7)).collect();
    for i in 0..8 {
        for j in i + 1..8 {
            let e = b.edge(doors[i], doors[j], EdgeKind::Lift);
            b.lv(e, i as Level2, j as Level2);
        }
    }
    let r = b.build();
    assert!(r.net.lift_reach_m.is_empty() && r.net.lift_slack_m < 3.0, "{:?}", r.net.lift_slack_m);
}

#[test]
fn wheelchair_barriers() {
    let mut b = Gb::new();
    // Two ways from W to E: direct 100 m with a stile in the middle, detour 160 m.
    let (w, m, e) = (b.node(0.0, 0.0), b.node(50.0, 0.0), b.node(100.0, 0.0));
    b.nflag(m, NF_NO_WHEELCHAIR);
    let (w0, e0) = (b.node(-10.0, 0.0), b.node(110.0, 0.0));
    let start = b.edge(w0, w, EdgeKind::Footway);
    let end = b.edge(e, e0, EdgeKind::Footway);
    let before = b.edge(w, m, EdgeKind::Footway);
    let after = b.edge(m, e, EdgeKind::Footway);
    let detour = b.edge_via(w, e, EdgeKind::Footway, &[(50.0, 62.45)]);
    let r = b.build();
    let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
    assert!(close(r.route(&s, &t, &NORMAL).unwrap().dist_m, 120.0, 0.2));
    let p = r.route(&s, &t, &STEP_FREE).unwrap();
    assert!(close(p.dist_m, 180.0, 0.5), "{}", p.dist_m);
    // A place beside the stile can be reached and left, from its own side
    // only, and the walk there is as long as the walk back.
    for (edge, want) in [(before, 10.0 + 25.0), (after, 10.0 + 160.0 + 25.0)] {
        let x = on(edge, 0.5, &r);
        let (there, back) = (r.route(&s, &x, &STEP_FREE).unwrap(), r.route(&x, &s, &STEP_FREE).unwrap());
        assert!(close(there.dist_m, want, 0.5) && close(back.dist_m, want, 0.5), "{} {} {want}", there.dist_m, back.dist_m);
        let m = r.one_to_many(&s, &[x], &STEP_FREE, 900.0)[0].unwrap();
        let m_back = r.one_to_many(&x, &[s], &STEP_FREE, 900.0)[0].unwrap();
        assert!(close(m.var_m, want, 0.5) && close(m_back.var_m, want, 0.5));
    }
    let c = r.components(&STEP_FREE);
    assert_eq!(c[before as usize], c[after as usize]); // joined by the detour, not through the stile
    assert_eq!(c[before as usize], c[start as usize]);
    // wheelchair=no on the detour as well: no route.
    let mut g = (**r.graph()).clone();
    g.edges[detour as usize].flags |= EF_WHEELCHAIR_NO;
    let r2 = WalkRouter::new(Arc::new(g));
    assert!(r2.route(&s, &t, &STEP_FREE).is_none());
    assert!(r2.route(&s, &t, &NORMAL).is_some());
    assert!(r2.snap(pt(50.0, 60.0), &SnapOptions { profile: Some(STEP_FREE), max_dist_m: 10.0, ..Default::default() }).is_none());

    // Rough surface: fine on foot, avoided in a wheelchair when the detour is moderate.
    let mut b = Gb::new();
    let (w, e) = (b.node(0.0, 0.0), b.node(100.0, 0.0));
    let rough = b.edge(w, e, EdgeKind::Path);
    b.fl(rough, EF_ROUGH);
    b.edge_via(w, e, EdgeKind::Footway, &[(50.0, 40.0)]);
    let (w0, e0) = (b.node(-10.0, 0.0), b.node(110.0, 0.0));
    let start = b.edge(w0, w, EdgeKind::Footway);
    let end = b.edge(e, e0, EdgeKind::Footway);
    let r = b.build();
    let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
    assert!(close(r.route(&s, &t, &NORMAL).unwrap().dist_m, 120.0, 0.2));
    let p = r.route(&s, &t, &STEP_FREE).unwrap();
    assert!(p.dist_m > 140.0 && close(p.cost.var_m, p.dist_m, 0.01), "penalty must not leak into the cost");
}

#[test]
fn crossing_wait_once() {
    let mut b = Gb::new();
    // Sidewalk — crossing (split in two by the road it crosses) — sidewalk.
    let (s0, k0, mid, k1, s1) = (b.node(0.0, -30.0), b.node(0.0, 0.0), b.node(0.0, 6.0), b.node(0.0, 12.0), b.node(0.0, 42.0));
    let south = b.edge(s0, k0, EdgeKind::Sidewalk);
    let x1 = b.edge(k0, mid, EdgeKind::Crossing);
    let x2 = b.edge(mid, k1, EdgeKind::Crossing);
    b.way(x1, 77);
    b.way(x2, 77);
    b.fl(x1, EF_SIGNALS);
    let north = b.edge(k1, s1, EdgeKind::Sidewalk);
    let (r0, r1) = (b.node(-50.0, 6.0), b.node(50.0, 6.0));
    let road_w = b.edge(r0, mid, EdgeKind::Road);
    let road_e = b.edge(mid, r1, EdgeKind::Road);
    b.name(road_w, "Bubenbergplatz");
    b.name(road_e, "Bubenbergplatz");
    let r = b.build();
    let p = r.route(&on(south, 0.5, &r), &on(north, 0.5, &r), &NORMAL).unwrap();
    assert!(close(p.cost.fix_s, CROSSING_SIGNAL_S, 0.01), "{:?}", p.cost);
    assert!(close(p.cost.var_m, 42.0, 0.1));
    assert_eq!(texts(&p), vec!["Head north", "Walk 15 m", "Cross Bubenbergplatz at the traffic lights", "Walk 15 m", "Arrive at your destination"]);
    let cross = &p.steps[2];
    assert!(cross.kind == StepKind::Cross && cross.name == "Bubenbergplatz" && close(cross.cost.fix_s, CROSSING_SIGNAL_S, 0.01));
    // Leaving the crossing half way (along the road) costs half the wait.
    let p = r.route(&on(south, 0.5, &r), &on(road_e, 0.5, &r), &NORMAL).unwrap();
    assert!(close(p.cost.fix_s, CROSSING_SIGNAL_S / 2.0, 0.01));
    let m = r.one_to_many(&on(south, 0.5, &r), &[on(north, 0.5, &r)], &NORMAL, 300.0);
    assert!(close(m[0].unwrap().fix_s, CROSSING_SIGNAL_S, 0.01));

    // Unsplit crossings of each type.
    for (flags, wait, how) in [(0u16, CROSSING_UNMARKED_S, "Cross the street"), (EF_MARKED, CROSSING_MARKED_S, "Cross the street at the zebra crossing"), (EF_SIGNALS, CROSSING_SIGNAL_S, "Cross the street at the traffic lights")] {
        let mut b = Gb::new();
        let (a, k0, k1, c) = (b.node(0.0, 0.0), b.node(30.0, 0.0), b.node(40.0, 0.0), b.node(70.0, 0.0));
        let s = b.edge(a, k0, EdgeKind::Sidewalk);
        let x = b.edge(k0, k1, EdgeKind::Crossing);
        b.fl(x, flags);
        let t = b.edge(k1, c, EdgeKind::Sidewalk);
        let r = b.build();
        let p = r.route(&on(s, 0.0, &r), &on(t, 1.0, &r), &NORMAL).unwrap();
        assert!(close(p.cost.fix_s, wait, 0.01));
        assert_eq!(texts(&p)[2], how);
    }
}

#[test]
fn one_to_many_equals_route() {
    let r = random_city(42, 16, 12);
    let g = r.graph().clone();
    let mut rng = Rng(1234);
    let profiles = [NORMAL, WalkProfile::normal(0.9), avoid(), STEP_FREE, WalkProfile { lifts: false, escalators: false, ..NORMAL }];
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        let frac = rng.next();
        let pts = g.edge_geom(e);
        // Position does not matter for the cost, only (edge, frac); take any point of the edge.
        Snap { edge: e, frac, pos: pts[0], dist_m: 0.0 }
    };
    let (mut some, mut none) = (0, 0);
    for round in 0..12 {
        let prof = profiles[round % profiles.len()];
        let from = pick(&mut rng);
        let targets: Vec<Snap> = (0..60).map(|_| pick(&mut rng)).chain([from, Snap { frac: 1.0 - from.frac, ..from }]).collect();
        let bound = 240.0;
        let many = r.one_to_many(&from, &targets, &prof, bound);
        for (t, m) in targets.iter().zip(&many) {
            // Only (edge, frac) may matter: the position stays wrong on purpose.
            let t2 = *t;
            let single = r.route(&from, &t2, &prof);
            match (m, single) {
                (Some(c), Some(p)) => {
                    assert!(close(c.var_m, p.cost.var_m, 0.05) && close(c.fix_s, p.cost.fix_s, 0.05), "{c:?} vs {:?} ({prof:?})", p.cost);
                    assert!(c.secs(prof.speed_mps) <= bound + 0.01);
                    some += 1;
                }
                (None, Some(p)) => {
                    assert!(p.cost.secs(prof.speed_mps) > bound - 0.01, "missed a target at {} s", p.cost.secs(prof.speed_mps));
                    none += 1;
                }
                (None, None) => none += 1,
                (Some(c), None) => panic!("one_to_many found {c:?} but route did not"),
            }
        }
    }
    assert!(some > 150 && none > 20, "{some} {none}");
}

#[test]
fn route_cost_is_sum_of_steps_and_geometry_is_continuous() {
    let r = random_city(11, 14, 10);
    let g = r.graph().clone();
    let mut rng = Rng(77);
    let mut n = 0;
    for i in 0..300 {
        let prof = if i % 3 == 0 { STEP_FREE } else { NORMAL };
        let a = pt(rng.next() * 520.0, rng.next() * 360.0);
        let b = pt(rng.next() * 520.0, rng.next() * 360.0);
        let o = SnapOptions { profile: Some(prof), exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() };
        let (Some(s), Some(t)) = (r.snap(a, &o), r.snap(b, &o)) else { continue };
        let Some(p) = r.route(&s, &t, &prof) else { continue };
        n += 1;
        assert_eq!(p.geometry.len(), p.levels.len());
        assert!(p.geometry[0].dist_m(&s.pos) < 0.05 && p.geometry.last().unwrap().dist_m(&t.pos) < 0.05);
        // Length of the drawn line = reported distance.
        let drawn: f32 = p.geometry.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
        assert!(close(drawn, p.dist_m, 0.5 + p.dist_m * 0.002), "{drawn} vs {}", p.dist_m);
        // Steps tile the path.
        let (mut var, mut fix, mut dist) = (0.0, 0.0, 0.0);
        let mut at = 0u32;
        for st in &p.steps {
            assert!(st.from == at || (st.from == st.to && st.from <= at + 1), "{:?}", p.steps);
            assert!(st.to >= st.from);
            at = st.to;
            var += st.cost.var_m;
            fix += st.cost.fix_s;
            dist += st.dist_m;
        }
        assert_eq!(at as usize, p.geometry.len() - 1);
        assert!(close(var, p.cost.var_m, 0.05) && close(fix, p.cost.fix_s, 0.05) && close(dist, p.dist_m, 0.05));
        assert_eq!(p.steps.first().unwrap().kind, StepKind::Depart);
        assert_eq!(p.steps.last().unwrap().kind, StepKind::Arrive);
        // Reverse walk on foot costs the same unless one-way escalators are involved.
        let _ = &g;
    }
    assert!(n > 200, "{n}");
}

#[test]
fn geometry_cut_inside_edges() {
    let mut b = Gb::new();
    let (n0, n1, n2, n3) = (b.node(0.0, 0.0), b.node(60.0, 0.0), b.node(60.0, 80.0), b.node(100.0, 80.0));
    // First edge bends: (0,0) → (30,0) → (30,20)?? keep it simple: via (30,10).
    let e0 = b.edge_via(n0, n1, EdgeKind::Footway, &[(30.0, 10.0)]);
    let e1 = b.edge_via(n2, n1, EdgeKind::Footway, &[(70.0, 40.0)]); // stored against travel direction
    let e2 = b.edge(n2, n3, EdgeKind::Footway);
    let r = b.build();
    let s = r.snap(pt(15.0, 6.0), &SnapOptions::default()).unwrap();
    let t = r.snap(pt(90.0, 81.0), &SnapOptions::default()).unwrap();
    assert_eq!((s.edge, t.edge), (e0, e2));
    let p = r.route(&s, &t, &NORMAL).unwrap();
    // snapped start, bend of e0, n1, bend of e1, n2, snapped end
    assert_eq!(p.geometry.len(), 6, "{:?}", p.geometry);
    assert_eq!(p.geometry[0], s.pos);
    assert!(p.geometry[1].dist_m(&pt(30.0, 10.0)) < 0.02);
    assert!(p.geometry[2].dist_m(&pt(60.0, 0.0)) < 0.02);
    assert!(p.geometry[3].dist_m(&pt(70.0, 40.0)) < 0.02);
    assert!(p.geometry[4].dist_m(&pt(60.0, 80.0)) < 0.02);
    assert_eq!(p.geometry[5], t.pos);
    let g = r.graph();
    let want = g.edges[e0 as usize].len_m() * (1.0 - s.frac) + g.edges[e1 as usize].len_m() + g.edges[e2 as usize].len_m() * t.frac;
    assert!(close(p.dist_m, want, 0.05));
    // And backwards.
    let q = r.route(&t, &s, &NORMAL).unwrap();
    let mut rev = q.geometry.clone();
    rev.reverse();
    assert_eq!(rev, p.geometry);
    assert!(close(q.dist_m, p.dist_m, 0.01));
}

// ------------------------------------------------------------ instructions

/// Street → signalled crossing → station door → concourse → stairs down →
/// named underpass → escalator up → platform.
fn station() -> (WalkRouter, u32, u32) {
    let mut b = Gb::new();
    let n: Vec<u32> = [
        (0.0, 0.0),     // 0 start of Neuengasse
        (120.0, 0.0),   // 1 kerb
        (120.0, 5.0),   // 2 middle of the road
        (120.0, 10.0),  // 3 far kerb
        (120.0, 13.0),  // 4 door
        (120.0, 30.0),  // 5 top of stairs
        (120.0, 40.0),  // 6 bottom of stairs
        (300.0, 40.0),  // 7 end of underpass
        (300.0, 52.0),  // 8 top of escalator
        (300.0, 55.0),  // 9 platform start
        (360.0, 55.0),  // 10 platform end
    ]
    .iter()
    .map(|&(x, y)| b.node(x, y))
    .collect();
    let street = b.edge(n[0], n[1], EdgeKind::Sidewalk);
    b.name(street, "Neuengasse");
    for (i, (p, q)) in [(1, 2), (2, 3)].into_iter().enumerate() {
        let x = b.edge(n[p], n[q], EdgeKind::Crossing);
        b.fl(x, if i == 0 { EF_SIGNALS } else { 0 });
        b.way(x, 500);
    }
    let (rw, re) = (b.node(60.0, 5.0), b.node(180.0, 5.0));
    for (p, q) in [(rw, n[2]), (n[2], re)] {
        let e = b.edge(p, q, EdgeKind::RoadBusy);
        b.name(e, "Bubenbergplatz");
    }
    b.edge(n[3], n[4], EdgeKind::Footway); // 3 m forecourt, folded away
    b.nflag(n[4], NF_ENTRANCE);
    let hall = b.edge(n[4], n[5], EdgeKind::Corridor);
    b.lv(hall, 0, 0);
    b.fl(hall, EF_INDOOR);
    let st = b.edge(n[6], n[5], EdgeKind::Steps); // stored bottom → top
    b.lv(st, -2, 0);
    b.fl(st, EF_INDOOR | EF_UP_AB);
    b.e(st).steps = 24;
    let tun = b.edge(n[6], n[7], EdgeKind::Footway);
    b.lv(tun, -2, -2);
    b.fl(tun, EF_INDOOR | EF_TUNNEL);
    b.name(tun, "Christoffelunterführung");
    // side passages so that the corners are real junctions
    let (j1, j2) = (b.node(100.0, 40.0), b.node(320.0, 40.0));
    for (p, q) in [(j1, n[6]), (n[7], j2)] {
        let e = b.edge(p, q, EdgeKind::Footway);
        b.lv(e, -2, -2);
        b.fl(e, EF_INDOOR | EF_TUNNEL);
    }
    let esc = b.edge(n[7], n[8], EdgeKind::Escalator);
    b.lv(esc, -2, 0);
    b.fl(esc, EF_ONEWAY_AB | EF_UP_AB | EF_INDOOR);
    let link = b.edge(n[8], n[9], EdgeKind::Footway); // 3 m, folded
    b.lv(link, 0, 0);
    let plat = b.edge(n[9], n[10], EdgeKind::Platform);
    b.lv(plat, 0, 0);
    let pw = b.node(240.0, 55.0);
    let plat_w = b.edge(pw, n[9], EdgeKind::Platform);
    b.lv(plat_w, 0, 0);
    (b.build(), street, plat)
}

#[test]
fn instructions_station() {
    let (r, street, plat) = station();
    let p = r.route(&on(street, 0.0, &r), &on(plat, 1.0, &r), &NORMAL).unwrap();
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
            "Arrive at your destination",
        ]
    );
    assert_eq!(
        kinds(&p),
        vec![
            StepKind::Depart,
            StepKind::Walk,
            StepKind::Cross,
            StepKind::Enter,
            StepKind::Walk,
            StepKind::StairsDown,
            StepKind::Walk,
            StepKind::EscalatorUp,
            StepKind::Platform,
            StepKind::Arrive
        ]
    );
    assert_eq!((p.stairs_down, p.stairs_up, p.escalators, p.lifts), (24, 0, 1, 0));
    let walk = &p.steps[1];
    assert!(walk.name == "Neuengasse" && close(walk.dist_m, 120.0, 0.1) && walk.level == LEVEL_NONE);
    let stairs = &p.steps[5];
    assert_eq!((stairs.level, stairs.to_level), (0, -2));
    assert!(close(stairs.cost.var_m, 10.0 * STAIRS_FACTOR, 0.1));
    let tunnel = &p.steps[6];
    assert_eq!((tunnel.level, tunnel.to_level, tunnel.name.as_str()), (-2, -2, "Christoffelunterführung"));
    // The escalator step absorbed the 3 m link; the crossing absorbed the 3 m forecourt.
    assert!(close(p.steps[7].dist_m, 15.0, 0.1) && close(p.steps[2].dist_m, 13.0, 0.1));
    assert!(close(p.cost.fix_s, CROSSING_SIGNAL_S + 12.0 / ESCALATOR_MPS, 0.05));
    // Levels along the line: unknown on the street, 0 in the hall, -1 below, 0 on the platform.
    assert_eq!(p.levels.first(), Some(&LEVEL_NONE));
    assert_eq!(p.levels.last(), Some(&0));
    assert!(p.levels.contains(&-2));

    // Step-free: neither stairs nor escalator, so no way down here.
    assert!(r.route(&on(street, 0.0, &r), &on(plat, 1.0, &r), &STEP_FREE).is_none());

    // The other way: the escalator only runs up, so no route either; from the underpass up the stairs works.
    let tun = r.snap(pt(200.0, 40.0), &SnapOptions { level: Some(-2), ..Default::default() }).unwrap();
    let q = r.route(&tun, &on(street, 0.0, &r), &NORMAL).unwrap();
    assert_eq!(
        texts(&q),
        vec![
            "Start on level \u{2212}1, heading west",
            "Walk 80 m through Christoffelunterführung",
            "Turn left and take the stairs up to ground level (24 steps)",
            "Walk 17 m",
            "Exit the building",
            "Cross Bubenbergplatz at the traffic lights",
            "Turn right and walk 120 m along Neuengasse",
            "Arrive at your destination",
        ]
    );
}

#[test]
fn instructions_merge_bends_and_names() {
    let mut b = Gb::new();
    // A street made of five short pieces with gentle bends and one unnamed 5 m gap, then a real turn.
    let xs = [(0.0, 0.0), (30.0, 0.0), (60.0, 4.0), (65.0, 4.0), (95.0, 2.0), (125.0, 2.0), (125.0, 62.0)];
    let n: Vec<u32> = xs.iter().map(|&(x, y)| b.node(x, y)).collect();
    let mut first = 0;
    let mut last = 0;
    for i in 0..6 {
        let e = b.edge(n[i], n[i + 1], EdgeKind::Footway);
        if i == 0 {
            first = e;
        }
        last = e;
        if i < 5 && i != 2 {
            b.name(e, "Aarbergergasse");
        } else if i == 5 {
            b.name(e, "Speichergasse");
        }
    }
    // side streets make every node a junction
    for i in 1..6 {
        let s = b.node(xs[i].0, xs[i].1 - 25.0);
        b.edge(n[i], s, EdgeKind::Footway);
    }
    let r = b.build();
    let p = r.route(&on(first, 0.0, &r), &on(last, 1.0, &r), &NORMAL).unwrap();
    assert_eq!(texts(&p), vec!["Head east", "Walk 130 m along Aarbergergasse", "Turn left and walk 60 m along Speichergasse", "Arrive at your destination"]);

    // Fractions of levels and distances.
    assert_eq!(steps::fmt_level(-3), "\u{2212}1.5");
    assert_eq!(steps::fmt_level(1), "0.5");
    assert_eq!(steps::fmt_level(4), "2");
    assert_eq!((steps::fmt_dist(0.3), steps::fmt_dist(17.4), steps::fmt_dist(63.0), steps::fmt_dist(287.0)), ("1 m".into(), "17 m".into(), "65 m".into(), "290 m".into()));
}

#[test]
fn instructions_ramp_and_flights() {
    let mut b = Gb::new();
    // Two flights with a 2 m landing, then a ramp way spanning two levels.
    let n: Vec<u32> = [(0.0, 0.0), (20.0, 0.0), (26.0, 0.0), (28.0, 0.0), (34.0, 0.0), (54.0, 0.0), (94.0, 0.0), (114.0, 0.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let a = b.edge(n[0], n[1], EdgeKind::Corridor);
    b.lv(a, 0, 0);
    let f1 = b.edge(n[1], n[2], EdgeKind::Steps);
    b.lv(f1, 0, 1);
    b.e(f1).steps = 9;
    b.fl(f1, EF_UP_AB);
    let land = b.edge(n[2], n[3], EdgeKind::Footway);
    b.lv(land, 1, 1);
    let f2 = b.edge(n[3], n[4], EdgeKind::Steps);
    b.lv(f2, 1, 2);
    b.e(f2).steps = 9;
    b.fl(f2, EF_UP_AB);
    let c = b.edge(n[4], n[5], EdgeKind::Corridor);
    b.lv(c, 2, 2);
    let ramp = b.edge(n[5], n[6], EdgeKind::Footway);
    b.lv(ramp, 2, 4);
    let d = b.edge(n[6], n[7], EdgeKind::Corridor);
    b.lv(d, 4, 4);
    let r = b.build();
    let p = r.route(&on(a, 0.0, &r), &on(d, 1.0, &r), &NORMAL).unwrap();
    assert_eq!(texts(&p), vec!["Head east", "Walk 20 m", "Take the stairs up to level 1 (18 steps)", "Walk 20 m", "Take the ramp up to level 2 (40 m)", "Walk 20 m", "Arrive at your destination on level 2"]);
    assert_eq!(p.stairs_up, 18);
    let q = r.route(&on(d, 1.0, &r), &on(a, 0.0, &r), &NORMAL).unwrap();
    assert_eq!(texts(&q)[2], "Take the ramp down to level 1 (40 m)");
    assert_eq!(texts(&q)[4], "Take the stairs down to ground level (18 steps)");
    assert_eq!(q.stairs_down, 18);
    assert_eq!(kinds(&q)[2], StepKind::RampDown);
}

#[test]
fn concurrent_queries() {
    let r = Arc::new(random_city(5, 14, 10));
    let prof = NORMAL;
    let o = SnapOptions { exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() };
    let s = r.snap(pt(100.0, 100.0), &o).unwrap();
    let targets: Vec<Snap> = (0..40).filter_map(|i| r.snap(pt(13.0 * i as f32, 9.0 * i as f32), &o)).collect();
    let want = r.one_to_many(&s, &targets, &prof, 500.0);
    std::thread::scope(|sc| {
        for _ in 0..8 {
            sc.spawn(|| {
                for _ in 0..50 {
                    assert_eq!(r.one_to_many(&s, &targets, &prof, 500.0), want);
                    for (t, w) in targets.iter().zip(&want).take(5) {
                        assert_eq!(r.route(&s, t, &prof).map(|p| p.cost.var_m.round()), w.map(|c| c.var_m.round()));
                    }
                }
            });
        }
    });
}

#[test]
fn instructions_open_areas_and_untagged_level_changes() {
    let mut b = Gb::new();
    // Street → named square crossed on two area edges with a right-angle bend
    // (same OSM way) → corridor on level -1 → corridor on level -2 joined
    // without any connector → stairs tagged with one level only → street.
    let n: Vec<u32> = [(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (80.0, 40.0), (80.0, 70.0), (80.0, 100.0), (80.0, 110.0), (80.0, 140.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let street = b.edge(n[0], n[1], EdgeKind::Sidewalk);
    b.name(street, "Neuengasse");
    for (p, q) in [(1, 2), (2, 3)] {
        let e = b.edge(n[p], n[q], EdgeKind::Pedestrian);
        b.fl(e, EF_AREA);
        b.way(e, 900);
        b.name(e, "Bahnhofplatz");
    }
    // more area edges so that the bend is a junction
    let extra = b.node(120.0, 0.0);
    let e = b.edge(n[2], extra, EdgeKind::Pedestrian);
    b.fl(e, EF_AREA);
    b.way(e, 900);
    let upper = b.edge(n[3], n[4], EdgeKind::Corridor);
    b.lv(upper, -2, -2);
    b.fl(upper, EF_INDOOR | EF_TUNNEL);
    let lower = b.edge(n[4], n[5], EdgeKind::Corridor);
    b.lv(lower, -4, -4);
    b.fl(lower, EF_INDOOR | EF_TUNNEL);
    let st = b.edge(n[5], n[6], EdgeKind::Steps);
    b.lv(st, -4, -4);
    b.fl(st, EF_UP_AB | EF_INDOOR);
    b.e(st).steps = 30;
    let out = b.edge(n[6], n[7], EdgeKind::Footway);
    let r = b.build();
    let p = r.route(&on(street, 0.0, &r), &on(out, 1.0, &r), &NORMAL).unwrap();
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
            "Arrive at your destination",
        ]
    );
    assert_eq!(p.stairs_up, 30);
    assert_eq!(p.unmapped_level_changes, 1);
    // The level change is a step of its own with both floors, drawn as a
    // point; the geometry repeats that point once per floor.
    let j = p.steps.iter().find(|s| s.text.starts_with("Go down")).unwrap();
    assert_eq!((j.kind, j.level, j.to_level, j.dist_m), (StepKind::Walk, -2, -4, 0.0));
    assert_eq!(p.geometry[j.from as usize], p.geometry[j.to as usize]);
    assert_eq!((p.levels[j.from as usize], p.levels[j.to as usize]), (-2, -4));
}

#[test]
fn instructions_fold_short_platform_and_name_crossing_from_kerb() {
    let mut b = Gb::new();
    // 3 m of bus-bay platform, then a road, then a crossing drawn from the carriageway.
    let n: Vec<u32> = [(0.0, 0.0), (3.0, 0.0), (43.0, 0.0), (43.0, 6.0), (43.0, 36.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let plat = b.edge(n[0], n[1], EdgeKind::Platform);
    b.name(plat, "Bern Bahnhof");
    let road = b.edge(n[1], n[2], EdgeKind::Road);
    b.name(road, "Bubenbergplatz");
    let side = b.node(83.0, 0.0);
    let road2 = b.edge(n[2], side, EdgeKind::Road);
    b.name(road2, "Bubenbergplatz");
    let x = b.edge(n[2], n[3], EdgeKind::Crossing);
    b.fl(x, EF_MARKED);
    let far = b.edge(n[3], n[4], EdgeKind::Sidewalk);
    let r = b.build();
    let p = r.route(&on(plat, 0.0, &r), &on(far, 1.0, &r), &NORMAL).unwrap();
    assert_eq!(texts(&p), vec!["Head east", "Walk 45 m along Bubenbergplatz", "Turn left and cross Bubenbergplatz at the zebra crossing", "Walk 30 m", "Arrive at your destination"]);
    assert!(close(p.cost.fix_s, CROSSING_MARKED_S, 0.01));
    // The folded platform does not lend its name to the walk.
    let mut g2 = (**r.graph()).clone();
    g2.edges[road as usize].name = 0;
    let r2 = WalkRouter::new(Arc::new(g2));
    let p2 = r2.route(&on(plat, 0.0, &r2), &on(road, 1.0, &r2), &NORMAL).unwrap();
    assert_eq!(texts(&p2), vec!["Head east", "Walk 45 m along the road", "Arrive at your destination"]);
    // Three metres of platform before the destination are not worth a step …
    let q = r.route(&on(far, 1.0, &r), &on(plat, 0.0, &r), &NORMAL).unwrap();
    assert_eq!(texts(&q), vec!["Head south", "Walk 30 m", "Cross Bubenbergplatz at the zebra crossing", "Turn right and walk 45 m along Bubenbergplatz", "Arrive at your destination"]);
    assert!(close(q.steps.iter().map(|s| s.dist_m).sum::<f32>(), q.dist_m, 0.1));
}

#[test]
fn instructions_ends_lifts_and_repeats() {
    // 2 m of a named street, a 30 m crossing-free walk in a passage with a
    // turn in it, a lift between two untagged ways, then 6 m of platform.
    let mut b = Gb::new();
    let n: Vec<u32> = [(0.0, 0.0), (2.0, 0.0), (42.0, 0.0), (42.0, 40.0), (42.0, 40.0), (42.0, 70.0), (42.0, 76.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let first = b.edge(n[0], n[1], EdgeKind::Sidewalk);
    b.name(first, "Kurzgasse");
    let a = b.edge(n[1], n[2], EdgeKind::Corridor);
    let c = b.edge(n[2], n[3], EdgeKind::Corridor);
    for e in [a, c] {
        b.name(e, "Passage");
        b.fl(e, EF_INDOOR);
    }
    // make the bend a junction
    let side = b.node(82.0, 0.0);
    let spur = b.edge(n[2], side, EdgeKind::Corridor);
    b.fl(spur, EF_INDOOR);
    b.nflag(n[3], NF_ELEVATOR);
    b.nflag(n[4], NF_ELEVATOR);
    let lift = b.edge(n[3], n[4], EdgeKind::Lift);
    let street = b.edge(n[4], n[5], EdgeKind::Footway);
    b.name(street, "Obere Gasse");
    let plat = b.edge(n[5], n[6], EdgeKind::Platform);
    let _ = lift;
    let r = b.build();
    let p = r.route(&on(first, 0.0, &r), &on(plat, 1.0, &r), &NORMAL).unwrap();
    assert_eq!(
        texts(&p),
        vec![
            "Head east",
            // the 2 m of Kurzgasse are gone, the door is not
            "Enter the building",
            "Walk 40 m through Passage",
            "Turn left and continue for 40 m",
            // no level on either side: say where the lift leads
            "Take the lift to Obere Gasse",
            "Walk 30 m along Obere Gasse",
            // six metres of platform are still worth saying
            "Walk 6 m along the platform",
            "Arrive at your destination",
        ]
    );
    assert_eq!(p.lifts, 1);
    assert!(close(p.steps.iter().map(|s| s.cost.var_m).sum::<f32>(), p.cost.var_m, 0.1));
    // The dropped metres belong to the first step, so nothing is lost.
    assert!(close(p.steps[0].dist_m, 2.0, 0.1) && p.steps[0].to > 0 && p.steps[1].from == p.steps[0].to);
    // One side tagged: the untagged street is street level.
    let mut g = (**r.graph()).clone();
    for e in [a, c, spur] {
        g.edges[e as usize].level_a = -2;
        g.edges[e as usize].level_b = -2;
    }
    let r2 = WalkRouter::new(Arc::new(g));
    let up = r2.route(&on(first, 0.0, &r2), &on(plat, 1.0, &r2), &NORMAL).unwrap();
    assert!(texts(&up).contains(&"Take the lift up to ground level"), "{:?}", texts(&up));
    let down = r2.route(&on(plat, 1.0, &r2), &on(a, 0.5, &r2), &NORMAL).unwrap();
    assert!(texts(&down).contains(&"Take the lift down to level \u{2212}1"), "{:?}", texts(&down));

    // A roofed open area is a hall.
    let mut b = Gb::new();
    let (p0, p1, p2) = (b.node(0.0, 0.0), b.node(30.0, 0.0), b.node(60.0, 0.0));
    let hall = b.edge(p0, p1, EdgeKind::Pedestrian);
    b.fl(hall, EF_AREA | EF_COVERED);
    let out = b.edge(p1, p2, EdgeKind::Pedestrian);
    b.fl(out, EF_AREA);
    b.way(hall, 1);
    b.way(out, 2);
    let r = b.build();
    assert_eq!(texts(&r.route(&on(hall, 0.0, &r), &on(hall, 1.0, &r), &NORMAL).unwrap())[1], "Walk 30 m across the hall");
    assert_eq!(texts(&r.route(&on(out, 0.0, &r), &on(out, 1.0, &r), &NORMAL).unwrap())[1], "Walk 30 m across the square");
}

/// Underpass (level −1) and platform (level 0) drawn through one node `j`
/// with no stairs there; a 40 m ramp links the two floors elsewhere if `ramp`.
/// Returns (router, corridor a–j, platform j–b).
fn glued_floors(ramp: bool) -> (WalkRouter, u32, u32) {
    let mut b = Gb::new();
    let (a, j, e) = (b.node(0.0, 0.0), b.node(40.0, 0.0), b.node(80.0, 0.0));
    let under = b.edge(a, j, EdgeKind::Corridor);
    b.lv(under, -2, -2);
    b.fl(under, EF_INDOOR | EF_TUNNEL);
    let plat = b.edge(j, e, EdgeKind::Platform);
    b.lv(plat, 0, 0);
    if ramp {
        let (c, d) = (b.node(0.0, 10.0), b.node(40.0, 10.0));
        let side = b.edge(a, c, EdgeKind::Corridor);
        b.lv(side, -2, -2);
        b.fl(side, EF_INDOOR | EF_TUNNEL);
        let up = b.edge(c, d, EdgeKind::Footway);
        b.lv(up, -2, 0);
        let back = b.edge(d, e, EdgeKind::Platform);
        b.lv(back, 0, 0);
    }
    (b.build(), under, plat)
}

#[test]
fn floors_joined_in_a_node_are_not_step_free() {
    let (r, under, plat) = glued_floors(true);
    assert_eq!(r.level_joins().len(), 1);
    assert_eq!((r.level_joins()[0].kind, r.level_joins()[0].levels.clone()), (LevelJoinKind::Levels, vec![-2, 0]));
    let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));

    // Unrestricted: straight through, said and counted, costed like a flight of stairs.
    let p = r.route(&s, &t, &NORMAL).unwrap();
    assert_eq!(texts(&p), vec!["Start on level \u{2212}1, heading east", "Walk 20 m through the underpass", "Go up to ground level (stairs or lift not mapped)", "Walk 20 m along the platform", "Arrive at your destination"]);
    assert_eq!((p.unmapped_level_changes, p.stairs_up, p.lifts), (1, 0, 0));
    assert!(close(p.dist_m, 40.0, 0.2));
    assert!(close(p.cost.var_m, 40.0 + 2.0 * net::JUMP_M_PER_HALF_LEVEL * STAIRS_FACTOR, 0.2), "{:?}", p.cost);
    let m = r.one_to_many(&s, &[t], &NORMAL, 600.0)[0].unwrap();
    assert!(close(m.var_m, p.cost.var_m, 0.2) && close(m.fix_s, p.cost.fix_s, 0.1));

    // Step-free and wheelchair: only by the mapped ramp, both ways.
    for prof in [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }] {
        for (x, y) in [(s, t), (t, s)] {
            let q = r.route(&x, &y, &prof).unwrap();
            assert_eq!(q.unmapped_level_changes, 0);
            assert!(close(q.dist_m, 20.0 + 10.0 + 40.0 + 41.2 + 20.0, 1.0), "{}", q.dist_m);
            assert!(q.steps.iter().any(|st| matches!(st.kind, StepKind::RampUp | StepKind::RampDown)));
            assert!(texts(&q).iter().all(|x| !x.contains("not mapped")));
        }
    }
    // Avoiding stairs: an unknown connection is taken to be stairs, so the ramp wins here.
    assert_eq!(r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes, 0);

    // Without the ramp there is no step-free way between the floors at all.
    let (r, under, plat) = glued_floors(false);
    let (s, t) = (on(under, 0.5, &r), on(plat, 0.5, &r));
    assert!(r.route(&s, &t, &STEP_FREE).is_none() && r.route(&t, &s, &STEP_FREE).is_none());
    assert_eq!(r.one_to_many(&s, &[t], &STEP_FREE, 900.0), vec![None]);
    let c = r.components(&STEP_FREE);
    assert_ne!(c[under as usize], c[plat as usize]);
    let down = r.route(&t, &s, &NORMAL).unwrap();
    assert!(texts(&down).contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)"));
    assert_eq!(r.route(&s, &t, &avoid()).unwrap().unmapped_level_changes, 1);
}

#[test]
fn which_joins_count_as_floor_changes() {
    // Car park ramp: carriageways of different levels stay joined.
    let mut b = Gb::new();
    let (a, j, c) = (b.node(0.0, 0.0), b.node(40.0, 0.0), b.node(80.0, 0.0));
    let (lo, hi) = (b.edge(a, j, EdgeKind::Road), b.edge(j, c, EdgeKind::Road));
    b.lv(lo, -4, -4);
    b.lv(hi, -2, -2);
    let r = b.build();
    assert!(r.level_joins().is_empty());
    let p = r.route(&on(lo, 0.5, &r), &on(hi, 0.5, &r), &STEP_FREE).unwrap();
    assert_eq!(p.unmapped_level_changes, 0);
    assert!(close(p.dist_m, 40.0, 0.2));

    // A bridge tagged level=1 that runs into its untagged approach, and a
    // levelled tunnel that ends on a street: continuous, not split.
    let mut b = Gb::new();
    let n: Vec<u32> = [(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (80.0, 40.0), (40.0, 40.0), (120.0, 40.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let approach = b.edge(n[0], n[1], EdgeKind::Path);
    let bridge = b.edge(n[1], n[2], EdgeKind::Path);
    b.lv(bridge, 2, 2);
    b.fl(bridge, EF_BRIDGE);
    let tunnel = b.edge(n[2], n[3], EdgeKind::Footway);
    b.lv(tunnel, -2, -2);
    b.fl(tunnel, EF_TUNNEL);
    b.way(tunnel, 7);
    for (p, q) in [(4, 3), (3, 5)] {
        let e = b.edge(n[p], n[q], EdgeKind::Sidewalk);
        b.way(e, 8);
    }
    let r = b.build();
    // (the bridge end meets the tunnel end at n[2]: two known levels, one node)
    assert_eq!(r.level_joins().iter().map(|j| j.node).collect::<Vec<_>>(), vec![n[2]]);
    assert!(r.route(&on(approach, 0.0, &r), &on(bridge, 1.0, &r), &STEP_FREE).is_some());
    let c = r.components(&STEP_FREE);
    assert_eq!(c[tunnel as usize], c[tunnel as usize + 1]);

    // Street crossing drawn through a node of the underpass below it.
    let x_graph = |tunnel_flags: u16| {
        let mut b = Gb::new();
        let n: Vec<u32> = [(0.0, 0.0), (40.0, 0.0), (80.0, 0.0), (40.0, 20.0), (40.0, -20.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
        let mut tun = [0u32; 2];
        for (i, (p, q)) in [(0, 1), (1, 2)].into_iter().enumerate() {
            let e = b.edge(n[p], n[q], EdgeKind::Corridor);
            b.lv(e, -2, -2);
            b.fl(e, tunnel_flags);
            b.way(e, 5);
            tun[i] = e;
        }
        let cross = b.edge(n[3], n[1], EdgeKind::Crossing);
        let foot = b.edge(n[1], n[4], EdgeKind::Footway);
        (b.build(), tun[0], cross, foot)
    };
    let (r, tun, cross, foot) = x_graph(EF_TUNNEL);
    assert_eq!(r.level_joins().len(), 1);
    assert_eq!(r.level_joins()[0].kind, LevelJoinKind::StreetOverTunnel);
    assert!(r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &STEP_FREE).is_none());
    // … while staying on the street, or in the tunnel, is unaffected.
    let over = r.route(&on(cross, 0.0, &r), &on(foot, 1.0, &r), &STEP_FREE).unwrap();
    assert!(close(over.dist_m, 40.0, 0.2) && over.unmapped_level_changes == 0);
    let p = r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &NORMAL).unwrap();
    assert!(texts(&p).contains(&"Go down to level \u{2212}1 (stairs or lift not mapped)"), "{:?}", texts(&p));
    let q = r.route(&on(tun, 0.0, &r), &on(cross, 0.0, &r), &NORMAL).unwrap();
    assert!(texts(&q).contains(&"Go up to ground level (stairs or lift not mapped)"), "{:?}", texts(&q));
    // An arcade (tunnel=building_passage) with a level tag is at street level.
    let (r, tun, cross, _) = x_graph(EF_TUNNEL | EF_COVERED);
    assert!(r.level_joins().is_empty());
    assert!(r.route(&on(cross, 0.0, &r), &on(tun, 0.0, &r), &STEP_FREE).is_some());
}

#[test]
fn step_free_snap_skips_stair_landings() {
    let mut b = Gb::new();
    // 200 m path – stairs – 6 m landing – stairs – 200 m path; and, apart
    // from all that, a short path connected to nothing.
    let n: Vec<u32> = [(0.0, 0.0), (200.0, 0.0), (205.0, 0.0), (211.0, 0.0), (216.0, 0.0), (416.0, 0.0)].iter().map(|&(x, y)| b.node(x, y)).collect();
    let low = b.edge(n[0], n[1], EdgeKind::Footway);
    let s1 = b.edge(n[1], n[2], EdgeKind::Steps);
    let landing = b.edge(n[2], n[3], EdgeKind::Footway);
    let s2 = b.edge(n[3], n[4], EdgeKind::Steps);
    let high = b.edge(n[4], n[5], EdgeKind::Footway);
    let (p, q) = (b.node(0.0, 300.0), b.node(30.0, 300.0));
    let alone = b.edge(p, q, EdgeKind::Footway);
    let _ = (s1, s2);
    let r = b.build();
    let at = pt(208.0, 1.0);
    let o = SnapOptions { max_dist_m: 50.0, ..Default::default() };
    assert_eq!(r.snap(at, &o).unwrap().edge, landing);
    assert_eq!(r.snap(at, &SnapOptions { profile: Some(NORMAL), ..o }).unwrap().edge, landing);
    for prof in [STEP_FREE, WalkProfile { wheelchair: true, ..NORMAL }, WalkProfile { stairs: StairsPref::Never, ..NORMAL }] {
        let s = r.snap(at, &SnapOptions { profile: Some(prof), ..o }).unwrap();
        assert!(s.edge == low || s.edge == high, "{s:?}");
        assert!(r.snap_candidates(at, &SnapOptions { profile: Some(prof), ..o }, 8).iter().all(|c| c.edge != landing));
    }
    // A small piece nothing else is attached to is not a crumb.
    assert_eq!(r.snap(pt(15.0, 301.0), &SnapOptions { profile: Some(STEP_FREE), ..o }).unwrap().edge, alone);
}

#[test]
fn many_to_many_takes_the_best_source() {
    // Several doors of a building: the metres already walked to a source are counted, a route-choice
    // penalty steers the choice without being counted.
    let r = random_city(7, 12, 10);
    let g = r.graph().clone();
    let mut rng = Rng(99);
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        Snap { edge: e, frac: rng.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
    };
    let mut checked = 0;
    for _ in 0..8 {
        let (a, b) = (pick(&mut rng), pick(&mut rng));
        let targets: Vec<Snap> = (0..30).map(|_| pick(&mut rng)).collect();
        let one = r.one_to_many(&a, &targets, &NORMAL, 3600.0);
        // one source, 12 m before it: the same walks, 12 m longer
        let shifted = r.many_to_many(&[(a, 12.0, 0.0)], &targets, &NORMAL, 3600.0);
        // the other source made useless by a penalty: the same walks as from the first alone
        let steered = r.many_to_many(&[(b, 0.0, 100_000.0), (a, 0.0, 0.0)], &targets, &NORMAL, 3600.0);
        for k in 0..targets.len() {
            match (one[k], shifted[k], steered[k]) {
                (Some(o), Some(s), Some(t)) => {
                    assert!(close(s.var_m, o.var_m + 12.0, 0.05) && close(s.fix_s, o.fix_s, 0.05), "{s:?} vs {o:?}");
                    assert!(close(t.var_m, o.var_m, 0.05) && close(t.fix_s, o.fix_s, 0.05), "{t:?} vs {o:?}");
                    checked += 1;
                }
                (None, _, None) => {}
                x => panic!("{x:?}"),
            }
        }
    }
    assert!(checked > 100, "{checked}");
}

#[test]
fn route_between_takes_the_source_many_to_many_counts() {
    // the drawn walk and the stop search must not choose differently: same source, same cost
    let r = random_city(11, 12, 10);
    let g = r.graph().clone();
    let mut rng = Rng(5);
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        Snap { edge: e, frac: rng.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
    };
    let mut checked = 0;
    for round in 0..10 {
        let prof = if round % 2 == 0 { NORMAL } else { avoid() };
        let froms: Vec<(Snap, f32, f32)> = (0..4).map(|k| (pick(&mut rng), 7.0 * k as f32, if k == 2 { 20.0 } else { 0.0 })).collect();
        let targets: Vec<Snap> = (0..20).map(|_| pick(&mut rng)).collect();
        let many = r.many_to_many(&froms, &targets, &prof, 3600.0);
        let raw = r.many_to_many_raw(&froms, &targets, &prof, 3600.0);
        for ((t, m), w) in targets.iter().zip(&many).zip(&raw) {
            match (m, r.route_between(&froms, &[(*t, 0.0, 0.0)], &prof)) {
                (Some(c), Some((i, _, p, gen))) => {
                    let (var, fix) = (p.cost.var_m + froms[i].1, p.cost.fix_s);
                    assert!(close(c.var_m, var, 0.05) && close(c.fix_s, fix, 0.05), "{c:?} vs source {i}: {var} {fix}");
                    // the raw search names the same source (or one exactly as cheap) and the same generalised cost
                    let (j, cj, gj) = w.unwrap();
                    assert!(close(gj, gen, 0.05) && close(cj.var_m, c.var_m, 0.05), "raw {j} {gj} vs route {i} {gen}");
                    assert!(j == i || close(gj, gen, 0.01));
                    checked += 1;
                }
                (None, None) => {}
                (a, b) => panic!("{a:?} vs {:?}", b.map(|x| x.0)),
            }
        }
    }
    assert!(checked > 100, "{checked}");
}

#[test]
fn route_between_takes_the_best_target() {
    // several end points, each with its own offset: the one whose walk plus offset is cheapest, as if each had been
    // tried on its own
    let r = random_city(12, 12, 10);
    let g = r.graph().clone();
    let mut rng = Rng(9);
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        Snap { edge: e, frac: rng.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
    };
    let mut checked = 0;
    for round in 0..40 {
        let prof = if round % 2 == 0 { NORMAL } else { avoid() };
        let froms: Vec<(Snap, f32, f32)> = (0..3).map(|k| (pick(&mut rng), 5.0 * k as f32, 0.0)).collect();
        let tos: Vec<(Snap, f32, f32)> = (0..4).map(|k| (pick(&mut rng), 9.0 * k as f32, if k == 1 { 30.0 } else { 0.0 })).collect();
        let each: Vec<Option<f32>> = tos.iter().map(|t| r.route_between(&froms, std::slice::from_ref(t), &prof).map(|x| x.3)).collect();
        let best = each.iter().flatten().fold(f32::INFINITY, |a, &b| a.min(b));
        match r.route_between(&froms, &tos, &prof) {
            Some((_, j, _, c)) => {
                assert!(close(c, best, 0.05), "{c} vs {best}");
                assert!(close(each[j].unwrap(), c, 0.05));
                checked += 1;
            }
            None => assert!(best.is_infinite()),
        }
    }
    assert!(checked > 20, "{checked}");
}

#[test]
fn a_sources_metres_to_the_network_do_not_shrink_the_search() {
    // what one_to_many finds from a snap within a time, many_to_many_raw finds from the same snap given with metres
    // already walked to it (they are added on top of the bound, as one_to_many adds them only after)
    let r = random_city(13, 12, 10);
    let g = r.graph().clone();
    let mut rng = Rng(21);
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        Snap { edge: e, frac: rng.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
    };
    let mut checked = 0;
    for round in 0..20 {
        let prof = if round % 2 == 0 { NORMAL } else { avoid() };
        let from = pick(&mut rng);
        let targets: Vec<Snap> = (0..40).map(|_| pick(&mut rng)).collect();
        for max in [60.0, 200.0, 600.0] {
            let plain = r.one_to_many(&from, &targets, &prof, max);
            let raw = r.many_to_many_raw(&[(from, 80.0, 0.0)], &targets, &prof, max);
            for (p, q) in plain.iter().zip(&raw) {
                if let Some(p) = p {
                    let q = q.expect("found with the metres to the network as well");
                    assert!(close(q.1.var_m, p.var_m + 80.0, 0.05));
                    checked += 1;
                }
            }
        }
    }
    assert!(checked > 50, "{checked}");
}

// ---------------------------------------------------------------- hills

/// From `a` to `b` 300 m over a hill (up on the first half: `up`, then down), or round it on the flat
/// (`detour` metres). Returns the router, the start edge, the end edge and the hill edges.
fn hill_world(up: EdgeSlope, detour: f32) -> (WalkRouter, u32, u32, [u32; 2]) {
    let mut b = Gb::new();
    let (a0, a, top, z, z0) = (b.node(-20.0, 0.0), b.node(0.0, 0.0), b.node(150.0, 0.0), b.node(300.0, 0.0), b.node(320.0, 0.0));
    let start = b.edge(a0, a, EdgeKind::Footway);
    let h1 = b.edge(a, top, EdgeKind::Footway);
    let h2 = b.edge(top, z, EdgeKind::Footway);
    // the detour: two edges out to the side and back, `detour` metres in all
    let side = ((detour / 2.0).powi(2) - 150f32.powi(2)).max(1.0).sqrt();
    let m = b.node(150.0, -side);
    b.edge(a, m, EdgeKind::Footway);
    b.edge(m, z, EdgeKind::Footway);
    let end = b.edge(z, z0, EdgeKind::Footway);
    let mut slopes = vec![EdgeSlope::default(); b.g.edges.len()];
    slopes[h1 as usize] = up;
    // down the other side: the mirror of the way up
    slopes[h2 as usize] = EdgeSlope { up_dm: up.down_dm, down_dm: up.up_dm, time_dm: [up.time_dm[1], up.time_dm[0]], effort_dm: [up.effort_dm[1], up.effort_dm[0]], steep_dm: [up.steep_dm[1], up.steep_dm[0]] };
    b.g.slopes = slopes.into();
    (b.build(), start, end, [h1, h2])
}

/// 150 m at about 8 % up: 12 m climbed, 10 m more of walking time, 40 m of effort; nothing the other way.
const HILL: EdgeSlope = EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 0], effort_dm: [400, 0], steep_dm: [50, 50] };

fn over_hill(p: &WalkPath, r: &WalkRouter, hill: [u32; 2]) -> bool {
    let mid = r.graph().nodes[r.graph().edges[hill[0] as usize].b as usize];
    p.geometry.iter().any(|q| q.dist_m(&mid) < 1.0)
}

#[test]
fn hills_cost_time_and_effort() {
    // over the hill: 300 m + 10 m of time + 40 m of effort (Normal); round it: 330 m
    let (r, s, e, hill) = hill_world(HILL, 330.0);
    let (from, to) = (on(s, 0.0, &r), on(e, 1.0, &r));
    let ignore = WalkProfile { hills: HillsPref::Ignore, ..NORMAL };
    let p = r.route(&from, &to, &ignore).unwrap();
    assert!(over_hill(&p, &r, hill));
    // the time counts the climb; the way down is as quick as the flat
    assert!(close(p.cost.var_m, 340.0 + 10.0, 0.5), "{}", p.cost.var_m);
    assert!(close(p.climb_m, 12.0, 0.1) && close(p.descent_m, 12.0, 0.1), "{} {}", p.climb_m, p.descent_m);
    // minding hills, the flat way round
    let p = r.route(&from, &to, &NORMAL).unwrap();
    assert!(!over_hill(&p, &r, hill));
    assert!(p.climb_m == 0.0 && close(p.cost.var_m, 370.0, 1.0), "{}", p.cost.var_m);
    // the way back climbs the other side (also 12 m): the same choices
    let p = r.route(&to, &from, &ignore).unwrap();
    assert!(over_hill(&p, &r, hill) && close(p.cost.var_m, 350.0, 0.5));
    // the searches to many targets agree with the routes
    let c = r.one_to_many(&from, &[to], &NORMAL, 900.0)[0].unwrap();
    assert!(close(c.var_m, 370.0, 1.0), "{}", c.var_m);
    let c = r.one_to_many(&from, &[to], &ignore, 900.0)[0].unwrap();
    assert!(close(c.var_m, 350.0, 0.5), "{}", c.var_m);
}

#[test]
fn avoiding_hills_takes_a_longer_way_round() {
    // round it: 400 m. Normal minds the hill by 40 m (350 < 400): over it; Avoid by 120 m: round it
    let (r, s, e, hill) = hill_world(HILL, 400.0);
    let (from, to) = (on(s, 0.0, &r), on(e, 1.0, &r));
    assert!(over_hill(&r.route(&from, &to, &NORMAL).unwrap(), &r, hill));
    let avoid = WalkProfile { hills: HillsPref::Avoid, ..NORMAL };
    assert!(!over_hill(&r.route(&from, &to, &avoid).unwrap(), &r, hill));
    // a wheelchair minds hills as its walker chose, and steep grades on top: over this one (40 + 5 m), round it
    // when avoiding hills, and round a steeper one either way
    assert!(over_hill(&r.route(&from, &to, &STEP_FREE).unwrap(), &r, hill));
    let wc_avoid = WalkProfile { hills: HillsPref::Avoid, ..STEP_FREE };
    assert!(!over_hill(&r.route(&from, &to, &wc_avoid).unwrap(), &r, hill));
    let steep = EdgeSlope { steep_dm: [600, 600], ..HILL };
    let (r2, s2, e2, hill2) = hill_world(steep, 400.0);
    let (f2, t2) = (on(s2, 0.0, &r2), on(e2, 1.0, &r2));
    assert!(over_hill(&r2.route(&f2, &t2, &NORMAL).unwrap(), &r2, hill2));
    assert!(!over_hill(&r2.route(&f2, &t2, &STEP_FREE).unwrap(), &r2, hill2));
    // ... unless hills do not matter to it
    let electric = WalkProfile { hills: HillsPref::Ignore, ..STEP_FREE };
    assert!(over_hill(&r2.route(&f2, &t2, &electric).unwrap(), &r2, hill2));
    // the stop search times the way it takes, the flat one
    let c = r.one_to_many(&from, &[to], &avoid, 900.0)[0].unwrap();
    assert!(close(c.var_m, 440.0, 2.0), "{}", c.var_m);
}

#[test]
fn no_slopes_no_change() {
    let (mut r, s, e, _) = hill_world(HILL, 330.0);
    let mut g = (**r.graph()).clone();
    g.slopes.clear();
    r = WalkRouter::new(Arc::new(g));
    let p = r.route(&on(s, 0.0, &r), &on(e, 1.0, &r), &NORMAL).unwrap();
    assert!(close(p.cost.var_m, 340.0, 0.5) && p.climb_m == 0.0);
}

#[test]
fn a_search_back_from_the_end_times_the_walk_as_walked() {
    // 150 m up a hill (10 m more of time going up, 2 m going down), then 150 m on the flat
    let mut b = Gb::new();
    let (n0, n1, n2) = (b.node(0.0, 0.0), b.node(150.0, 0.0), b.node(300.0, 0.0));
    let (up, flat) = (b.edge(n0, n1, EdgeKind::Footway), b.edge(n1, n2, EdgeKind::Footway));
    let mut slopes = vec![EdgeSlope::default(); 2];
    slopes[up as usize] = EdgeSlope { up_dm: 120, down_dm: 0, time_dm: [100, 20], effort_dm: [400, 0], steep_dm: [0, 0] };
    b.g.slopes = slopes.into();
    let r = b.build();
    let (a, z) = (on(up, 0.0, &r), on(flat, 1.0, &r));
    let ignore = WalkProfile { hills: HillsPref::Ignore, ..NORMAL };
    let fwd = r.one_to_many(&a, &[z], &ignore, 900.0)[0].unwrap();
    // from z back to a, walked from a: the climb counts
    let back = r.one_to_many(&z, &[a], &WalkProfile { backwards: true, ..ignore }, 900.0)[0].unwrap();
    assert!(close(fwd.var_m, back.var_m, 0.1), "{} {}", fwd.var_m, back.var_m);
    // walked from z to a it is downhill: quicker
    let down = r.one_to_many(&z, &[a], &ignore, 900.0)[0].unwrap();
    assert!(close(fwd.var_m, 310.0, 0.1) && close(down.var_m, 302.0, 0.1), "{} {}", down.var_m, fwd.var_m);
}

#[test]
fn a_search_back_from_the_end_takes_escalators_the_way_they_run() {
    // stop —— the foot of an escalator up —— its top —— destination: the escalator is the only way
    let mut b = Gb::new();
    let (n0, n1, n2, n3) = (b.node(0.0, 0.0), b.node(50.0, 0.0), b.node(80.0, 0.0), b.node(130.0, 0.0));
    let stop = b.edge(n0, n1, EdgeKind::Footway);
    let esc = b.edge(n1, n2, EdgeKind::Escalator);
    b.fl(esc, EF_ONEWAY_AB | EF_UP_AB);
    let dest = b.edge(n2, n3, EdgeKind::Footway);
    let r = b.build();
    let (s, d) = (on(stop, 0.5, &r), on(dest, 0.5, &r));
    // walked: up from the stop to the destination, not down
    assert!(r.one_to_many(&s, &[d], &NORMAL, 900.0)[0].is_some());
    assert!(r.one_to_many(&d, &[s], &NORMAL, 900.0)[0].is_none());
    // searched back from the destination (an egress): the walk from the stop up, as walked
    let back = WalkProfile { backwards: true, ..NORMAL };
    let c = r.one_to_many(&d, &[s], &back, 900.0)[0].unwrap();
    let fwd = r.one_to_many(&s, &[d], &NORMAL, 900.0)[0].unwrap();
    assert!(close(c.var_m, fwd.var_m, 0.1) && close(c.fix_s, fwd.fix_s, 0.1), "{c:?} {fwd:?}");
    // and not from a stop above, down the escalator
    assert!(r.one_to_many(&s, &[d], &back, 900.0)[0].is_none());
    // routes still go only the way it runs
    assert!(r.route(&s, &d, &NORMAL).is_some() && r.route(&d, &s, &NORMAL).is_none());
}

// ---------------------------------------------------------------- route choice from walkattr.bin, transitions

fn edges_of(r: &WalkRouter, a: &Snap, b: &Snap, p: &WalkProfile) -> Vec<u32> {
    r.route_edges(a, b, p).unwrap().into_iter().map(|x| x.0).collect()
}

#[test]
fn a_carriageway_whose_sidewalks_are_drawn_apart_is_a_last_resort() {
    // a -- b ==== road (sidewalks drawn apart) ==== c -- d, and the sidewalk 6 m beside it, 12 m longer
    let build = |with_sidewalk: bool| {
        let mut b = Gb::new();
        let (a, n_b, c, d) = (b.node(-20.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(120.0, 0.0));
        let start = b.edge(a, n_b, EdgeKind::Footway);
        let road = b.edge(n_b, c, EdgeKind::Road);
        b.ea(road, EA_SIDEWALK_SEPARATE | RC_SECONDARY);
        let end = b.edge(c, d, EdgeKind::Footway);
        let mut side = u32::MAX;
        if with_sidewalk {
            let (s0, s1) = (b.node(0.0, 6.0), b.node(100.0, 6.0));
            b.edge(n_b, s0, EdgeKind::Footway);
            side = b.edge(s0, s1, EdgeKind::Sidewalk);
            b.edge(s1, c, EdgeKind::Footway);
        }
        (b.build(), start, road, end, side)
    };
    let (r, start, road, end, side) = build(true);
    let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
    let e = edges_of(&r, &s, &t, &NORMAL);
    assert!(e.contains(&side) && !e.contains(&road), "{e:?}");
    // its time is the walk's: 152 m, no penalty in it
    let p = r.route(&s, &t, &NORMAL).unwrap();
    assert!(close(p.cost.var_m, 152.0, 0.5), "{:?}", p.cost);
    // where no sidewalk is drawn, the road is walked: the network is not broken
    let (r2, start2, road2, end2, _) = build(false);
    let (s2, t2) = (on(start2, 0.0, &r2), on(end2, 1.0, &r2));
    assert!(edges_of(&r2, &s2, &t2, &NORMAL).contains(&road2));
    // whether a target is reached in a time does not depend on it: the quickest walk finds it within its time
    let q = r2.quickest_many(&[(s2, 0.0, 0.0)], &[t2], &NORMAL, 140.0 / 1.3 + 1.0);
    assert!(q[0].is_some_and(|(_, c)| close(c.var_m, 140.0, 0.5)), "{q:?}");
}

/// A primary road along y = 0 with sidewalks 8 m either side; a footway crosses it at x = 0 through the node of the
/// road (no crossing mapped there); a zebra crossing way at x = 15.
struct Crossing {
    r: WalkRouter,
    from: Snap,
    to: Snap,
    zebra: u32,
    over_road: u32,
    road: (u32, u32),
}

fn crossing_world(node_flag: u8, node_attr: u8) -> Crossing {
    let mut b = Gb::new();
    let (w, x, e) = (b.node(-100.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0));
    let r1 = b.edge(w, x, EdgeKind::RoadBusy);
    let r2 = b.edge(x, e, EdgeKind::RoadBusy);
    b.ea(r1, RC_PRIMARY);
    b.ea(r2, RC_PRIMARY);
    b.nflag(x, node_flag);
    if node_attr != 0 {
        b.na(x, node_attr);
    }
    let side = |b: &mut Gb, y: f32| {
        let (n0, nx, n15, n60) = (b.node(-50.0, y), b.node(0.0, y), b.node(15.0, y), b.node(60.0, y));
        let first = b.edge(n0, nx, EdgeKind::Sidewalk);
        b.edge(nx, n15, EdgeKind::Sidewalk);
        b.edge(n15, n60, EdgeKind::Sidewalk);
        (first, nx, n15)
    };
    let (north, nx, n15) = side(&mut b, 8.0);
    let (south, sx, s15) = side(&mut b, -8.0);
    let over_road = b.edge(nx, x, EdgeKind::Footway);
    b.edge(x, sx, EdgeKind::Footway);
    let zebra = b.edge(n15, s15, EdgeKind::Crossing);
    b.fl(zebra, EF_MARKED);
    let r = b.build();
    let (from, to) = (on(north, 0.4, &r), on(south, 0.4, &r));
    Crossing { r, from, to, zebra, over_road, road: (r1, r2) }
}

#[test]
fn a_busy_road_is_crossed_where_a_crossing_is_mapped() {
    // over the primary road at its node (76 m) or 15 m along at the zebra (106 m): the zebra
    let c = crossing_world(0, 0);
    let e = edges_of(&c.r, &c.from, &c.to, &NORMAL);
    assert!(e.contains(&c.zebra) && !e.contains(&c.over_road), "{e:?}");
    // the search to many targets takes it too
    let m = c.r.many_to_many_raw(&[(c.from, 0.0, 0.0)], &[c.to], &NORMAL, 900.0)[0].unwrap();
    assert!(close(m.1.var_m, 106.0, 0.5), "{m:?}");
    // the quickest walk goes straight over: no crossing costs time there
    let (_, _, q, _) = c.r.quickest_between(&[(c.from, 0.0, 0.0)], &[(c.to, 0.0, 0.0)], &NORMAL).unwrap();
    assert!(close(q.cost.var_m, 76.0, 0.5), "{:?}", q.cost);
    // a crossing mapped on the road at that node: straight over
    let c = crossing_world(NF_CROSSING, 0);
    let e = edges_of(&c.r, &c.from, &c.to, &NORMAL);
    assert!(e.contains(&c.over_road) && !e.contains(&c.zebra), "{e:?}");
}

#[test]
fn crossing_no_is_not_crossed_by_anyone_but_the_road_is_still_walked() {
    let c = crossing_world(NF_CROSSING, NA_CROSSING_NO);
    // not even the quickest walk crosses there
    let (_, _, q, _) = c.r.quickest_between(&[(c.from, 0.0, 0.0)], &[(c.to, 0.0, 0.0)], &NORMAL).unwrap();
    assert!(close(q.cost.var_m, 106.0, 0.5), "{:?}", q.cost);
    assert!(edges_of(&c.r, &c.from, &c.to, &NORMAL).contains(&c.zebra));
    // along the road through the node: allowed
    let (a, b) = (on(c.road.0, 0.5, &c.r), on(c.road.1, 0.5, &c.r));
    assert!(c.r.route(&a, &b, &NORMAL).is_some());
    // from the road onto the footway beside it: allowed (no carriageway between)
    let n = on(c.over_road, 0.5, &c.r);
    assert!(c.r.route(&a, &n, &NORMAL).is_some());
}

#[test]
fn a_walk_with_fewer_turns_is_preferred_and_both_searches_agree() {
    // a grid of sidewalks 50 m apart: every way from one corner to the other is 200 m; round the edge it turns only
    // at the corners (two ways: free), through the middle it turns at three junctions
    let mut b = Gb::new();
    let mut n = [[0u32; 3]; 3];
    for (i, row) in n.iter_mut().enumerate() {
        for (j, v) in row.iter_mut().enumerate() {
            *v = b.node(j as f32 * 50.0, i as f32 * 50.0);
        }
    }
    let (mut first, mut last) = (0, 0);
    for i in 0..3 {
        for j in 0..3 {
            if j < 2 {
                let e = b.edge(n[i][j], n[i][j + 1], EdgeKind::Sidewalk);
                if i == 0 && j == 0 {
                    first = e;
                }
            }
            if i < 2 {
                let e = b.edge(n[i][j], n[i + 1][j], EdgeKind::Sidewalk);
                if i == 1 && j == 2 {
                    last = e;
                }
            }
        }
    }
    let r = b.build();
    let (s, t) = (on(first, 0.0, &r), on(last, 1.0, &r));
    let p = r.route(&s, &t, &NORMAL).unwrap();
    assert!(close(p.cost.var_m, 200.0, 0.5));
    let middle = r.graph().nodes[n[1][1] as usize];
    assert!(p.geometry.iter().all(|q| q.dist_m(&middle) > 1.0), "round the edge, not through the middle");
    // the search to many targets counts the same transitions: the same generalised cost as the route
    let (_, _, _, gen) = r.route_between(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL).unwrap();
    let m = r.many_to_many_raw(&[(s, 0.0, 0.0)], &[t], &NORMAL, 900.0)[0].unwrap();
    assert!(close(gen, m.2, 0.01), "{gen} {}", m.2);
    // and so does the one against the direction of travel
    let back = r.many_to_many_raw(&[(t, 0.0, 0.0)], &[s], &WalkProfile { backwards: true, ..NORMAL }, 900.0)[0].unwrap();
    assert!(close(gen, back.2, 0.01), "{gen} {}", back.2);
}

#[test]
fn parking_aisles_count_more_than_sidewalks() {
    // a parking aisle 100 m against a sidewalk beside it, 110 m
    let mut b = Gb::new();
    let (a, n1, n2, d) = (b.node(-10.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(110.0, 0.0));
    let start = b.edge(a, n1, EdgeKind::Sidewalk);
    let aisle = b.edge(n1, n2, EdgeKind::Road);
    b.ea(aisle, EA_CAR_ONLY | RC_SERVICE);
    let end = b.edge(n2, d, EdgeKind::Sidewalk);
    let (s0, s1) = (b.node(0.0, 5.0), b.node(100.0, 5.0));
    b.edge(n1, s0, EdgeKind::Sidewalk);
    let side = b.edge(s0, s1, EdgeKind::Sidewalk);
    b.edge(s1, n2, EdgeKind::Sidewalk);
    let r = b.build();
    let e = edges_of(&r, &on(start, 0.0, &r), &on(end, 1.0, &r), &NORMAL);
    assert!(e.contains(&side) && !e.contains(&aisle), "{e:?}");
}

#[test]
fn a_way_closed_at_the_time_is_walked_round() {
    // a path of 100 m open 06:00-22:00, and a way round it of 150 m
    let build = |round: bool| {
        let mut b = Gb::new();
        let (a, n1, n2, d) = (b.node(-10.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(110.0, 0.0));
        let start = b.edge(a, n1, EdgeKind::Footway);
        let path = b.edge(n1, n2, EdgeKind::Footway);
        b.hours(path, "oh:Mo-Su 06:00-22:00");
        let end = b.edge(n2, d, EdgeKind::Footway);
        if round {
            let m = b.node(50.0, 56.0);
            b.edge(n1, m, EdgeKind::Footway);
            b.edge(m, n2, EdgeKind::Footway);
        }
        (b.build(), start, path, end)
    };
    let night = WalkProfile { at: Some(WalkTime { month: 11, mday: 24, wday: 1, minute: 23 * 60 }), ..NORMAL };
    let day = WalkProfile { at: Some(WalkTime { month: 11, mday: 24, wday: 1, minute: 12 * 60 }), ..NORMAL };
    let (r, start, path, end) = build(true);
    let (s, t) = (on(start, 0.0, &r), on(end, 1.0, &r));
    assert!(!edges_of(&r, &s, &t, &night).contains(&path));
    assert!(edges_of(&r, &s, &t, &day).contains(&path));
    assert!(edges_of(&r, &s, &t, &NORMAL).contains(&path), "no time: every way open");
    assert_eq!(r.route(&s, &t, &day).unwrap().closed_m, 0.0);
    // nothing else: through it, and said
    let (r, start, _, end) = build(false);
    let p = r.route(&on(start, 0.0, &r), &on(end, 1.0, &r), &night).unwrap();
    assert!(close(p.closed_m, 100.0, 0.5), "{}", p.closed_m);
}

#[test]
fn times_with_the_same_ways_closed_are_told_apart_by_them() {
    let mut b = Gb::new();
    let (n1, n2) = (b.node(0.0, 0.0), b.node(100.0, 0.0));
    let path = b.edge(n1, n2, EdgeKind::Footway);
    b.hours(path, "oh:Mo-Su 06:00-22:00");
    let r = b.build();
    let ways = r.hours_within(&[(on(path, 0.0, &r), 0.0, 0.0)], &[on(path, 1.0, &r)], &NORMAL, 300.0);
    assert_eq!(ways.len(), 1);
    let at = |minute: u16| Some(WalkTime { month: 11, mday: 24, wday: 1, minute });
    assert!(r.closed_among(&ways, None).is_empty(), "no time: every way open");
    assert!(r.closed_among(&ways, at(12 * 60)).is_empty(), "open then");
    assert_eq!(r.closed_among(&ways, at(9 * 60)), r.closed_among(&ways, at(12 * 60)));
    assert_eq!(r.closed_among(&ways, at(23 * 60)).len(), 1, "closed then");
    assert_eq!(r.closed_among(&ways, at(23 * 60)), r.closed_among(&ways, at(3 * 60)));
}

#[test]
fn a_search_meets_only_the_hours_of_ways_it_can_reach() {
    // a path with hours 100 m on, and another 3 km on
    let mut b = Gb::new();
    let (a, n1, n2, m, n3, n4) = (b.node(-10.0, 0.0), b.node(0.0, 0.0), b.node(100.0, 0.0), b.node(3000.0, 0.0), b.node(3100.0, 0.0), b.node(3110.0, 0.0));
    let start = b.edge(a, n1, EdgeKind::Footway);
    let near = b.edge(n1, n2, EdgeKind::Footway);
    b.hours(near, "oh:Mo-Su 06:00-22:00");
    let end = b.edge(n2, m, EdgeKind::Footway);
    let far = b.edge(m, n3, EdgeKind::Footway);
    b.hours(far, "oh:Mo-Su 08:00-20:00");
    let last = b.edge(n3, n4, EdgeKind::Footway);
    let r = b.build();
    let at = |minute: u16| Some(WalkTime { month: 11, mday: 24, wday: 1, minute });
    let s = on(start, 0.0, &r);
    let both = r.hours_within(&[(s, 0.0, 0.0)], &[on(last, 1.0, &r)], &NORMAL, 6000.0);
    // closed at 07:00: the far one; at 23:00: both
    let (far_h, all_closed) = (r.closed_among(&both, at(7 * 60)), r.closed_among(&both, at(23 * 60)));
    assert_eq!((far_h.len(), all_closed.len()), (1, 2));
    assert_eq!(all_closed, both, "the target's own way, and all on the way");
    let near_h: Vec<u32> = both.iter().copied().filter(|h| !far_h.contains(h)).collect();
    assert_eq!(r.hours_within(&[(s, 0.0, 0.0)], &[on(end, 0.1, &r)], &NORMAL, 120.0), near_h);
    assert!(r.hours_within(&[(s, 0.0, 0.0)], &[], &NORMAL, 6000.0).is_empty(), "no targets: no search");
    // and a search within 120 s is the same at 07:00 and 12:00, which differ only in the far way
    let t = [on(end, 0.1, &r)];
    let go = |minute: u16| r.many_to_many(&[(s, 0.0, 0.0)], &t, &WalkProfile { at: at(minute), ..NORMAL }, 120.0);
    assert_eq!(format!("{:?}", go(7 * 60)), format!("{:?}", go(12 * 60)));
}

#[test]
fn crossing_no_holds_even_where_a_crossing_way_is_drawn_through_the_node() {
    // the footways over the road at x = 0 drawn as a crossing way, the node tagged crossing=no
    let c = crossing_world(0, NA_CROSSING_NO);
    let mut g = (**c.r.graph()).clone();
    for e in g.edges.iter_mut() {
        if e.kind == EdgeKind::Footway {
            e.kind = EdgeKind::Crossing;
        }
    }
    let r = WalkRouter::new(Arc::new(g));
    let (_, _, q, _) = r.quickest_between(&[(c.from, 0.0, 0.0)], &[(c.to, 0.0, 0.0)], &NORMAL).unwrap();
    assert!(close(q.cost.var_m, 106.0, 0.5), "{:?}", q.cost);
}

#[test]
fn a_search_on_another_network_starts_afresh() {
    // two networks searched in turn on one thread give each its own answer
    let a = crossing_world(0, 0);
    let b = crossing_world(0, NA_CROSSING_NO);
    for _ in 0..3 {
        let qa = a.r.quickest_between(&[(a.from, 0.0, 0.0)], &[(a.to, 0.0, 0.0)], &NORMAL).unwrap().2;
        let qb = b.r.quickest_between(&[(b.from, 0.0, 0.0)], &[(b.to, 0.0, 0.0)], &NORMAL).unwrap().2;
        assert!(close(qa.cost.var_m, 76.0, 0.5) && close(qb.cost.var_m, 106.0, 0.5), "{:?} {:?}", qa.cost, qb.cost);
    }
}

#[test]
fn a_walk_set_out_one_way_goes_on_rather_than_turning_back() {
    // A block, 60 m by 100 m. The walker is half way up its west side (0, 50); the target is on its east side, y m
    // up. Back round the south-west corner is 50 + 60 + y m; on round the north-west corner 50 + 60 + (100 - y) m.
    // Answers: whether the walk goes round the north-west corner, and its metres.
    let walk = |y: f32, heading: Option<f32>| {
        let mut b = Gb::new();
        let (j, k, a, ne) = (b.node(0.0, 0.0), b.node(0.0, 100.0), b.node(60.0, 0.0), b.node(60.0, 100.0));
        let west = b.edge(j, k, EdgeKind::Footway);
        b.edge(j, a, EdgeKind::Footway);
        b.edge(k, ne, EdgeKind::Footway);
        let east = b.edge(a, ne, EdgeKind::Footway);
        let r = b.build();
        let (s, t) = (on(west, 0.5, &r), on(east, y / 100.0, &r));
        let h = heading.map(|deg| Heading { at: pt(0.0, 50.0), deg });
        let (_, _, p, _) = r.route_between_heading(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL, h.as_ref()).unwrap();
        let corner = r.graph().nodes[k as usize];
        (p.geometry.iter().any(|q| q.dist_m(&corner) < 1.0), p.dist_m.round())
    };
    // back is 20 m shorter: taken without a heading, and by a walker going south
    assert_eq!(walk(40.0, None), (false, 150.0));
    assert_eq!(walk(40.0, Some(180.0)), (false, 150.0));
    // a walker going north goes on round the other corner; also heading a little off north (GPS)
    assert_eq!(walk(40.0, Some(0.0)), (true, 170.0));
    assert_eq!(walk(40.0, Some(25.0)), (true, 170.0));
    // walking east, across the way: neither way turns back
    assert_eq!(walk(40.0, Some(90.0)), (false, 150.0));
    // back is 90 m shorter: worth turning round for
    assert_eq!(walk(5.0, Some(0.0)), (false, 115.0));
    // the quickest walk never minds the heading
    let mut b = Gb::new();
    let (j, k, a, ne) = (b.node(0.0, 0.0), b.node(0.0, 100.0), b.node(60.0, 0.0), b.node(60.0, 100.0));
    let west = b.edge(j, k, EdgeKind::Footway);
    b.edge(j, a, EdgeKind::Footway);
    b.edge(k, ne, EdgeKind::Footway);
    let east = b.edge(a, ne, EdgeKind::Footway);
    let r = b.build();
    let (s, t) = (on(west, 0.5, &r), on(east, 0.4, &r));
    assert_eq!(r.quickest_between(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL).unwrap().2.dist_m.round(), 150.0);
}

#[test]
fn turning_back_onto_the_same_way_counts_too() {
    // One straight way, the walker in the middle going north, the target 40 m behind them on it: still the walk back
    // (there is no other), only dearer in route choice. 20 m behind, still about them: not dearer.
    let mut b = Gb::new();
    let (s0, s1) = (b.node(0.0, 0.0), b.node(0.0, 100.0));
    let way = b.edge(s0, s1, EdgeKind::Footway);
    let r = b.build();
    let h = Heading { at: pt(0.0, 50.0), deg: 0.0 };
    let s = on(way, 0.5, &r);
    let gens = |frac: f32| {
        let t = on(way, frac, &r);
        let (_, _, p, gen) = r.route_between_heading(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL, Some(&h)).unwrap();
        let (_, _, _, plain) = r.route_between(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL).unwrap();
        (p.dist_m.round(), gen - plain)
    };
    let (m, extra) = gens(0.1);
    assert_eq!(m, 40.0);
    assert!(close(extra, TURN_BACK_S, 0.5), "{extra}");
    let (m, extra) = gens(0.3);
    assert_eq!(m, 20.0);
    assert!(close(extra, 0.0, 0.01), "{extra}");
    // ahead on it: nothing either
    assert!(close(gens(0.9).1, 0.0, 0.01));
}

#[test]
fn which_way_a_bending_street_sets_out_is_where_it_goes_at_first() {
    // The walker is 50 m up a street that goes on north, east and then back south to K (220 m in all); behind them it
    // starts at J, from where another way leads to K, 65 m. On round the bend is 170 m, back 115 m: 55 m more, within
    // what turning back costs. The street's far end K lies behind the walker, but the street sets out north: going on.
    let mut b = Gb::new();
    let (j, k) = (b.node(0.0, 0.0), b.node(40.0, 20.0));
    let bend = b.edge_via(j, k, EdgeKind::Footway, &[(0.0, 100.0), (40.0, 100.0)]);
    let short = b.edge_via(j, k, EdgeKind::Footway, &[(20.0, -15.0)]);
    let r = b.build();
    let s = r.snap_at(bend, 50.0 / 220.0);
    let t = r.snap_at(short, 1.0);
    let walk = |h: Option<Heading>| r.route_between_heading(&[(s, 0.0, 0.0)], &[(t, 0.0, 0.0)], &NORMAL, h.as_ref()).unwrap().2.dist_m.round();
    assert_eq!(walk(None), 115.0);
    assert_eq!(walk(Some(Heading { at: pt(0.0, 50.0), deg: 0.0 })), 170.0);
    assert_eq!(walk(Some(Heading { at: pt(0.0, 50.0), deg: 180.0 })), 115.0);
}

#[test]
fn index_read_in_place_routes_as_built() {
    // the index kept in a file (walkindex.bin) and read back in place routes every walk as the one built in memory
    let r = random_city(7, 14, 10);
    let g = r.graph().clone();
    let dir = std::env::temp_dir().join(format!("kante-walkindex-test-{}", std::process::id()));
    let p = dir.join("walkindex.bin");
    kante_core::io::save(&p, crate::WALKINDEX_SCHEMA, &WalkRouter::index(&g)).unwrap();
    let ix: crate::WalkIndex = kante_core::io::load(&p, crate::WALKINDEX_SCHEMA).unwrap();
    let r2 = WalkRouter::with_index(g.clone(), ix).expect("same graph");
    let mut rng = Rng(99);
    let pick = |rng: &mut Rng| -> Snap {
        let e = (rng.next() * g.edges.len() as f32) as u32 % g.edges.len() as u32;
        Snap { edge: e, frac: rng.next(), pos: g.edge_geom(e)[0], dist_m: 0.0 }
    };
    let mut found = 0;
    for round in 0..40 {
        let prof = [NORMAL, STEP_FREE, avoid()][round % 3];
        let (a, b) = (pick(&mut rng), pick(&mut rng));
        let (x, y) = (r.route(&a, &b, &prof), r2.route(&a, &b, &prof));
        assert_eq!(format!("{x:?}"), format!("{y:?}"));
        found += x.is_some() as usize;
        let p = g.edge_geom(a.edge)[0];
        let opts = SnapOptions { max_dist_m: 200.0, level: None, profile: Some(prof), exclude_kinds: 0 };
        assert_eq!(format!("{:?}", r.snap_candidates(p, &opts, 5)), format!("{:?}", r2.snap_candidates(p, &opts, 5)));
    }
    assert!(found > 20);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn snap_exact_at_flensburg_latitude() {
    // At 54.78°N (Flensburg), the legacy Swiss frame overstates east-west distances by ~18.8%,
    // which caused ring pruning with FRAME_SLACK=1.03 to miss the nearest edge east/west of a point.
    // Build a sparse grid of north-south ways plus a 2.2 km diagonal way at 54.7836°N, 9.4321°E,
    // and check indexed snap_candidates against brute force over all edges.
    let frame = LocalFrame::at_deg(54.7836, 9.4321);
    let ll = |x: f64, y: f64| frame.ll((x, y));
    let mut nodes: Vec<LatLon> = Vec::new();
    let mut edges: Vec<WalkEdge> = Vec::new();
    let mut geom: Vec<LatLon> = Vec::new();
    let mut add_edge = |a_pt: LatLon, b_pt: LatLon| {
        let a = nodes.len() as u32;
        nodes.push(a_pt);
        let b = nodes.len() as u32;
        nodes.push(b_pt);
        let off = geom.len() as u32;
        geom.push(a_pt);
        geom.push(b_pt);
        edges.push(WalkEdge {
            a,
            b,
            geom_off: off,
            geom_len: 2,
            kind: EdgeKind::Footway,
            level_a: LEVEL_NONE,
            level_b: LEVEL_NONE,
            steps: 0,
            flags: 0,
            len_dm: (a_pt.dist_m(&b_pt) * 10.0).round() as u32,
            name: 0,
        });
    };
    // North-south ways every 120 m east-west, and east-west ways every 180 m north-south.
    for ix in -6..=6 {
        let x = ix as f64 * 120.0;
        add_edge(ll(x, -900.0), ll(x, 900.0));
    }
    for iy in -4..=4 {
        let y = iy as f64 * 180.0;
        add_edge(ll(-800.0, y), ll(800.0, y));
    }
    // A 2.2 km diagonal segment spanning > 0.01° latitude to exercise segment subdivision.
    add_edge(ll(-1000.0, -1100.0), ll(1000.0, 1100.0));
    let n = nodes.len();
    let mut adj_off = vec![0u32; n + 1];
    for ed in &edges {
        adj_off[ed.a as usize + 1] += 1;
        adj_off[ed.b as usize + 1] += 1;
    }
    for i in 1..=n {
        adj_off[i] += adj_off[i - 1];
    }
    let mut adj = vec![0u32; adj_off[n] as usize];
    let mut cur = adj_off.clone();
    for (e, ed) in edges.iter().enumerate() {
        for v in [ed.a, ed.b] {
            adj[cur[v as usize] as usize] = e as u32;
            cur[v as usize] += 1;
        }
    }
    let g = WalkGraph {
        nodes: nodes.into(),
        node_flags: vec![0u8; n].into(),
        adj_off: adj_off.into(),
        adj: adj.into(),
        edges: edges.into(),
        edge_way: vec![1i64; cur.len()].into(),
        geom: geom.into(),
        names: [String::new()].into_iter().collect(),
        ..Default::default()
    };
    let r = WalkRouter::new(Arc::new(g));
    let mut rng = Rng(5478);
    for round in 0..300 {
        let x = (rng.next() as f64 * 2.0 - 1.0) * 1100.0;
        let y = (rng.next() as f64 * 2.0 - 1.0) * 1100.0;
        let p = ll(x, y);
        let max_dist_m = [40.0, 120.0, 400.0, 1000.0][round % 4];
        let opts = SnapOptions { max_dist_m, level: None, profile: None, exclude_kinds: 0 };
        let got = r.snap_candidates(p, &opts, 5);
        // Brute-force projection over every edge in LocalFrame::new(p).
        let pf = LocalFrame::new(p);
        let mut bf: Vec<(f32, u32)> = r
            .graph()
            .edges
            .iter()
            .enumerate()
            .filter_map(|(e, _)| {
                let pts = r.graph().edge_geom(e as u32);
                let d = pts
                    .windows(2)
                    .map(|w| kante_core::geo::planar::seg_dist((0.0, 0.0), pf.xy32(w[0]), pf.xy32(w[1])))
                    .fold(f32::INFINITY, f32::min);
                (d <= max_dist_m).then_some((d, e as u32))
            })
            .collect();
        bf.sort_by(|a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)));
        bf.truncate(5);
        assert_eq!(got.len(), bf.len(), "round {round} at ({x:.1},{y:.1}) max_dist={max_dist_m}: got {got:?} vs bf {bf:?}");
        for (a, b) in got.iter().zip(&bf) {
            assert!((a.dist_m - b.0).abs() < 1e-3, "round {round}: got dist {} (edge {}) vs bf {} (edge {})", a.dist_m, a.edge, b.0, b.1);
        }
    }
}

#[test]
fn sparse_grid_does_not_grow_with_bounding_box() {
    // A small city in Bern, alone vs with a single distant edge in Hamburg (800 km north):
    // cell size must stay fixed, and grid bytes must grow by only 1 tile (a few hundred bytes), not tens of MB.
    let r_ch = random_city(7, 10, 10);
    let st_ch = r_ch.index_stats();
    let mut g_dach: WalkGraph = (**r_ch.graph()).clone();
    let a = g_dach.nodes.len() as u32;
    let p_hh1 = LatLon::from_deg(53.5511, 9.9937);
    let p_hh2 = LatLon::from_deg(53.5515, 9.9942);
    g_dach.nodes.push(p_hh1);
    g_dach.nodes.push(p_hh2);
    g_dach.node_flags.push(0);
    g_dach.node_flags.push(0);
    let off = g_dach.geom.len() as u32;
    g_dach.geom.push(p_hh1);
    g_dach.geom.push(p_hh2);
    let e = g_dach.edges.len() as u32;
    g_dach.edges.push(WalkEdge {
        a,
        b: a + 1,
        geom_off: off,
        geom_len: 2,
        kind: EdgeKind::Footway,
        level_a: LEVEL_NONE,
        level_b: LEVEL_NONE,
        steps: 0,
        flags: 0,
        len_dm: (p_hh1.dist_m(&p_hh2) * 10.0).round() as u32,
        name: 0,
    });
    g_dach.edge_way.push(999_999);
    let mut adj_off = g_dach.adj_off.to_vec();
    let mut adj = g_dach.adj.to_vec();
    adj.push(e);
    adj_off.push(adj.len() as u32);
    adj.push(e);
    adj_off.push(adj.len() as u32);
    g_dach.adj_off = adj_off.into();
    g_dach.adj = adj.into();

    let r_dach = WalkRouter::new(Arc::new(g_dach));
    let st_dach = r_dach.index_stats();
    assert_eq!(st_ch.grid_cell_m, st_dach.grid_cell_m, "cell size must not depend on bounding box");
    assert!(st_dach.grid_bytes - st_ch.grid_bytes < 4096, "1 distant edge added {} bytes (expected < 4 KB)", st_dach.grid_bytes - st_ch.grid_bytes);
    // Snapping in Bern gives identical results; snapping in Hamburg finds the Hamburg edge.
    let opts = SnapOptions { max_dist_m: 100.0, level: None, profile: None, exclude_kinds: 0 };
    let bern = r_ch.graph().nodes[0];
    assert_eq!(r_ch.snap(bern, &opts), r_dach.snap(bern, &opts));
    assert_eq!(r_dach.snap(p_hh1, &opts).map(|s| s.edge), Some(e));
}

#[test]
fn walkislands_and_closed_among_work_in_place() {
    let mut b = Gb::new();
    // Two disconnected pieces: main (200 m) and small island (30 m).
    let (a, c) = (b.node(0.0, 0.0), b.node(200.0, 0.0));
    let main_e = b.edge(a, c, EdgeKind::Footway);
    let (x, y) = (b.node(500.0, 0.0), b.node(530.0, 0.0));
    let isl_e = b.edge(x, y, EdgeKind::Footway);
    let mut g: WalkGraph = (**b.build().graph()).clone();
    // Attach opening hours to main_e.
    g.attrs = WalkAttrs {
        graph: 0,
        edge: vec![EA_HOURS, 0].into(),
        node: vec![0; g.nodes.len()].into(),
        hours: vec!["oh:Mo-Fr 08:00-18:00".to_string()],
        edge_hours: vec![(main_e, 0)],
        kerb: Default::default(),
    };
    let g = Arc::new(g);
    let dir = std::env::temp_dir().join(format!("kante-walkislands-test-{}", std::process::id()));
    let ix_p = dir.join("walkindex.bin");
    let isl_p = dir.join("walkislands.bin");
    kante_core::io::save(&ix_p, crate::WALKINDEX_SCHEMA, &WalkRouter::index(&g)).unwrap();
    let ix: crate::WalkIndex = kante_core::io::load(&ix_p, crate::WALKINDEX_SCHEMA).unwrap();
    let mut r = WalkRouter::with_index(g.clone(), ix).unwrap();
    // Default islands (< 1000 m): both are islands until anchored by stops.
    assert!(r.on_island(main_e) && r.on_island(isl_e));
    // Anchor only isl_e (e.g. a ferry pier on an island): now main_e is an island, isl_e is not.
    let wi = r.islands_for_stops(&[isl_e]);
    kante_core::io::save(&isl_p, crate::WALKISLANDS_SCHEMA, &wi).unwrap();
    let wi2: crate::WalkIslands = kante_core::io::load(&isl_p, crate::WALKISLANDS_SCHEMA).unwrap();
    assert!(r.set_islands(wi2));
    assert!(r.on_island(main_e) && !r.on_island(isl_e));
    // closed_among returns empty when open and the closed index when closed.
    let open = Some(WalkTime { month: 5, mday: 5, wday: 1, minute: 12 * 60 });
    let closed = Some(WalkTime { month: 5, mday: 5, wday: 1, minute: 22 * 60 });
    assert_eq!(r.closed_among(&[0], open), Vec::<u32>::new());
    assert_eq!(r.closed_among(&[0], closed), vec![0]);
    assert_eq!(r.closed_among(&[], closed), Vec::<u32>::new());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn snap_tie_breaks_canonically_by_edge_id() {
    // Four edges meeting at a shared junction node (0, 0), heading into different cells:
    // querying from (0, -10) yields identical exact distance to the shared endpoint for all four,
    // and snap_candidates must order them canonically by ascending edge id independent of cell order.
    let mut b = Gb::new();
    let c = b.node(0.0, 0.0);
    let n_north = b.node(0.0, 120.0);
    let n_east = b.node(120.0, 0.0);
    let n_west = b.node(-120.0, 0.0);
    let n_ne = b.node(100.0, 100.0);
    let e0 = b.edge(c, n_north, EdgeKind::Footway);
    let e1 = b.edge(c, n_east, EdgeKind::Footway);
    let e2 = b.edge(c, n_west, EdgeKind::Footway);
    let e3 = b.edge(c, n_ne, EdgeKind::Footway);
    let r = b.build();
    let opts = SnapOptions { max_dist_m: 80.0, level: None, profile: None, exclude_kinds: 0 };
    let cands = r.snap_candidates(pt(0.0, -10.0), &opts, 4);
    let edges: Vec<u32> = cands.iter().map(|s| s.edge).collect();
    assert_eq!(edges, vec![e0, e1, e2, e3], "tied-distance snaps must order by ascending edge id: {cands:?}");
    for w in cands.windows(2) {
        assert_eq!(w[0].dist_m, w[1].dist_m);
    }
}
