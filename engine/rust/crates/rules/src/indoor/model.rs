use super::Particle;
use serde::Deserialize;

pub(super) const STAIRS: u8 = 1;
pub(super) const ESCALATOR: u8 = 2;
pub(super) const ELEVATOR: u8 = 3;
pub(super) const RAMP: u8 = 4;
pub(super) type Place = (usize, f64);
pub(super) type Turn = (usize, i8);

#[derive(Clone, Deserialize)]
pub(super) struct Graph {
    pub levels: Vec<[f64; 3]>, // level id, elevation, elevation uncertainty
    pub nodes: Vec<(f64, f64, f64, usize)>,
    pub edges: Vec<(usize, usize, u8, bool, bool, f64, f64)>,
    /// The platforms along each edge.
    #[serde(default)]
    pub refs: Vec<Vec<String>>,
}

#[derive(Clone, Copy)]
pub(super) struct Position {
    pub x: f64,
    pub y: f64,
    pub z: f64,
    pub li: usize,
}

pub(super) struct Edge {
    pub a: usize,
    pub b: usize,
    pub kind: u8,
    pub oneway: bool,
    pub indoor: bool,
    pub len: f64,
    pub bearing: f64,
}

impl Edge {
    pub fn heading(&self, d: i8) -> f64 {
        if d > 0 {
            self.bearing
        } else {
            (self.bearing + 180.) % 360.
        }
    }

    pub fn end(&self, d: i8) -> usize {
        if d > 0 {
            self.b
        } else {
            self.a
        }
    }
}

pub(super) struct Model {
    pub levels: Vec<[f64; 3]>,
    pub nodes: Vec<Position>,
    pub edges: Vec<Edge>,
    pub out: Vec<Vec<Turn>>,
    pub cumulative: Vec<f64>,
    refs: Vec<Vec<String>>,
}

/// So near a platform's ways (m) a place is on it.
const BESIDE: f64 = 6.;

impl Model {
    pub fn new(graph: Graph) -> Option<Self> {
        let levels = graph.levels;
        let nodes: Vec<_> = graph.nodes.into_iter().map(|(x, y, z, li)| Position { x, y, z, li }).collect();
        if nodes.iter().any(|p| p.li >= levels.len()) {
            return None;
        }
        let mut out = vec![Vec::new(); nodes.len()];
        let mut edges = Vec::with_capacity(graph.edges.len());
        let mut cumulative = Vec::with_capacity(graph.edges.len());
        let mut sum = 0.;
        for (a, b, kind, oneway, indoor, len, bearing) in graph.edges {
            if a >= nodes.len() || b >= nodes.len() || len <= 0. || kind > 4 {
                return None;
            }
            let e = edges.len();
            out[a].push((e, 1));
            if !oneway {
                out[b].push((e, -1));
            }
            edges.push(Edge { a, b, kind, oneway, indoor, len, bearing });
            sum += len;
            if !sum.is_finite() {
                return None;
            }
            cumulative.push(sum);
        }
        Some(Self { levels, nodes, edges, out, cumulative, refs: graph.refs })
    }

    /// The floor a level belongs to.
    pub fn floor(&self, level: f64) -> usize {
        super::survey::floor(&self.levels, level)
    }

    /// The whole platform a place lies on, a guess every metre or so of its ways: who got off a train is
    /// somewhere along it, and nobody knows where. Empty: it lies on none.
    pub fn platform(&self, x: f64, y: f64, li: usize) -> Vec<Place> {
        let on = |e: usize| {
            let level = |n: usize| self.nodes[n].li == li;
            (level(self.edges[e].a) && level(self.edges[e].b)).then(|| self.refs.get(e)).flatten()
        };
        // (they are sorted by how near they are)
        let near = self.near(x, y, Some(li), BESIDE).into_iter().filter_map(|(e, _)| on(e));
        let Some(own) = near.into_iter().find(|r| !r.is_empty()) else { return vec![] };
        (0..self.edges.len())
            .filter(|&e| on(e).is_some_and(|r| r.iter().any(|k| own.contains(k))))
            .flat_map(|e| {
                let (len, n) = (self.edges[e].len, self.edges[e].len.round().max(1.));
                (0..n as usize).map(move |i| (e, len * (i as f64 + 0.5) / n))
            })
            .collect()
    }

    pub fn position(&self, e: usize, s: f64) -> Position {
        let edge = &self.edges[e];
        let t = (s / edge.len).clamp(0., 1.);
        let (a, b) = (self.nodes[edge.a], self.nodes[edge.b]);
        Position {
            x: a.x + (b.x - a.x) * t,
            y: a.y + (b.y - a.y) * t,
            z: a.z + (b.z - a.z) * t,
            li: if t < 0.5 { a.li } else { b.li },
        }
    }

    pub fn at(&self, p: &Particle) -> Position {
        self.position(p.e, p.s)
    }

    /// A station has few edges relative to its particles. Project once per edge
    /// and preserve the original 10 m grid visitation order for equidistant hits.
    pub fn near(&self, x: f64, y: f64, floor: Option<usize>, radius: f64) -> Vec<Place> {
        let mut hits = Vec::new();
        let cell = |v: f64| (v / 10.).floor() as i64;
        for (i, e) in self.edges.iter().enumerate() {
            let (a, b) = (self.nodes[e.a], self.nodes[e.b]);
            if floor.is_some_and(|f| f != a.li && f != b.li) {
                continue;
            }
            if x + radius < a.x.min(b.x)
                || x - radius > a.x.max(b.x)
                || y + radius < a.y.min(b.y)
                || y - radius > a.y.max(b.y)
            {
                continue;
            }
            let (dx, dy) = (b.x - a.x, b.y - a.y);
            let len2 = dx * dx + dy * dy;
            let t = if len2 == 0. { 0. } else { (((x - a.x) * dx + (y - a.y) * dy) / len2).clamp(0., 1.) };
            let d = (a.x + dx * t - x).hypot(a.y + dy * t - y);
            if d <= radius {
                let order = (
                    floor.unwrap_or(a.li.min(b.li)),
                    cell((x - radius).max(a.x.min(b.x))),
                    cell((y - radius).max(a.y.min(b.y))),
                    i,
                );
                hits.push((d, order, (i, t * e.len)));
            }
        }
        hits.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
        hits.into_iter().map(|hit| hit.2).collect()
    }
}
