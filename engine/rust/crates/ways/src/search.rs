use super::*;

/// The station router's min-heap. Equally fast walks must keep the same bay,
/// even when several platform nodes are zero seconds from the origin.
/// Only swap on a strict improvement, preferring the left child on a tie.
/// Using an arc id as a secondary key changes the chosen boarding point.
#[derive(Default)]
struct Queue(Vec<(f64, usize)>);

impl Queue {
    fn push(&mut self, cost: f64, id: usize) {
        let q = &mut self.0;
        let mut i = q.len();
        q.push((cost, id));
        while i > 0 {
            let parent = (i - 1) / 2;
            if q[parent].0 <= cost {
                break;
            }
            q.swap(i, parent);
            i = parent;
        }
    }

    fn pop(&mut self) -> Option<(f64, usize)> {
        let q = &mut self.0;
        q.first()?;
        let first = q.swap_remove(0);
        let mut i = 0;
        while 2 * i + 1 < q.len() {
            let mut child = 2 * i + 1;
            if child + 1 < q.len() && q[child + 1].0 < q[child].0 {
                child += 1;
            }
            if q[i].0 <= q[child].0 {
                break;
            }
            q.swap(i, child);
            i = child;
        }
        Some(first)
    }
}

/// Cost steers the search. Only elapsed seconds are charged to the change.
#[derive(Default, Clone, Copy)]
struct Price {
    cost: f64,
    time: f64,
}
impl Edge {
    fn price(&self, p: &Prefs, back: bool) -> Price {
        let kmh = p.walk_kmh.filter(|&v| v > 0.).unwrap_or(4.7);
        let speed = kmh / 3.6;
        let (rise, g) = if back { (-self.rise, -self.slope) } else { (self.rise, self.slope) };
        let h = rise.abs();
        let time = match self.kind {
            Walk | Ramp => self.len / (speed * (-3.5 * ((g + 0.05).abs() - 0.05)).exp().clamp(0.3, 1.15)),
            Stairs if h < 0.05 => self.len / speed,
            Stairs => h / ((if rise >= 0. { 0.34 } else { 0.45 }) * kmh / 4.7) + (self.len - h * 1.7).max(0.) / speed,
            Escalator => self.len.max(h * 1.73).hypot(h) / 0.6,
            Elevator => 2. + h,
        };
        let effort = match self.kind {
            Walk | Ramp if g > 0.02 => 0.5 * g * self.len,
            Stairs => h * if rise >= 0. { 2. } else { 0.8 } + if p.fewer() { 2. * time } else { 0. },
            _ => 0.,
        };
        Price { cost: time + effort, time }
    }
}

// Use the same scaled sum of squares on every target. Different native
// hypot implementations can change a following step by a metre when
// subtracting two cumulative distances leaves exactly half a metre.
fn slope_length(flat: f64, rise: f64) -> f64 {
    let scale = flat.max(rise.abs());
    if scale == 0. {
        return 0.;
    }
    let (x, y) = (flat / scale, rise / scale);
    scale * (x * x + y * y).sqrt()
}

#[derive(Serialize)]
pub struct Segment {
    pub kind: Kind,
    pub edge: usize,
    pub len: f64,
    pub hlen: f64,
    pub time: f64,
    pub dz: f64,
    pub l0: f64,
    pub l1: f64,
    pub outdoor: bool,
    pub warn: bool,
}
impl Segment {
    pub(super) fn kind(&self) -> Kind {
        self.kind
    }
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Route {
    pub pts: Vec<Point>,
    /// Graph metres at each point, shared by instructions and the drawn walk.
    pub dists: Vec<f64>,
    pub nodes: Vec<usize>,
    pub segs: Vec<Segment>,
    pub src_cand: End,
    pub dst_cand: End,
    pub seconds: u32,
    pub length: u32,
    pub used: u8,
    pub relaxed: Vec<&'static str>,
    pub closures: Vec<Value>,
    pub incomplete: bool,
    pub through: bool,
    /// Useful for drawing a warning, but cannot replace a journey's walk.
    pub blocked: bool,
    /// How it is walked and drawn (`walk`), where the caller gave the floors. Lengths,
    /// times and words stay those of the graph.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shape: Option<Shape>,
    #[serde(skip)]
    cost: f64,
}
#[derive(Clone, Copy)]
struct Arc {
    from: usize,
    to: usize,
    edge: Option<usize>,
    start: f64,
    end: f64,
    src: usize,
    dst: usize,
}
impl Arc {
    fn backward(self) -> bool {
        self.end < self.start
    }
    fn fraction(self) -> f64 {
        (self.end - self.start).abs()
    }
    fn heading(self, e: &Edge) -> f64 {
        if self.fraction() * e.len < 0.3 {
            f64::NAN
        } else if self.backward() {
            e.heading + std::f64::consts::PI
        } else {
            e.heading
        }
    }
}
/// Directed edges 2*i and 2*i+1 belong to the station. Only the links to
/// endpoints, including fractional edges and direct walks, belong to the query.
struct Search<'a> {
    g: &'a Station,
    p: &'a Prefs,
    src: &'a [End],
    dst: &'a [End],
    extra: Vec<Arc>,
    out: Vec<Vec<usize>>,
    inc: Vec<Vec<usize>>,
}
impl Station {
    fn edge(&self, i: usize) -> &Edge {
        self.edges[i].as_ref().expect("only valid edges supply arcs and endpoints")
    }
}
impl<'a> Search<'a> {
    fn new(g: &'a Station, p: &'a Prefs, src: &'a [End], dst: &'a [End]) -> Self {
        let n = g.nodes.len();
        let mut q = Self { g, p, src, dst, extra: vec![], out: vec![vec![]; n + 2], inc: vec![vec![]; n + 2] };
        let mut add = |from, to, edge, start, end, src, dst| {
            let id = 2 * g.edges.len() + q.extra.len();
            q.extra.push(Arc { from, to, edge, start, end, src, dst });
            q.out[from].push(id);
            q.inc[to].push(id);
        };
        for (i, c) in src.iter().enumerate() {
            if let Some(v) = c.node {
                add(n, v, None, 0., 0., i, 0);
            }
            if let Some(e) = c.edge {
                let edge = g.edge(e);
                add(n, edge.b, Some(e), c.s, 1., i, 0);
                if !edge.oneway {
                    add(n, edge.a, Some(e), c.s, 0., i, 0);
                }
            }
        }
        for (j, c) in dst.iter().enumerate() {
            if let Some(v) = c.node {
                add(v, n + 1, None, 0., 0., 0, j);
            }
            if let Some(e) = c.edge {
                let edge = g.edge(e);
                add(edge.a, n + 1, Some(e), 0., c.s, 0, j);
                if !edge.oneway {
                    add(edge.b, n + 1, Some(e), 1., c.s, 0, j);
                }
                for (i, a) in src.iter().enumerate() {
                    if a.edge == Some(e) && (c.s >= a.s || !edge.oneway) {
                        add(n, n + 1, Some(e), a.s, c.s, i, j);
                    }
                }
            }
        }
        q
    }
    fn arc(&self, id: usize) -> Arc {
        if id / 2 >= self.g.edges.len() {
            return self.extra[id - 2 * self.g.edges.len()];
        }
        let e = self.g.edge(id / 2);
        let (from, to, start, end) = if id.is_multiple_of(2) { (e.a, e.b, 0., 1.) } else { (e.b, e.a, 1., 0.) };
        Arc { from, to, start, end, edge: Some(id / 2), src: 0, dst: 0 }
    }
    fn turn(&self, prev: Option<Arc>, next: Arc) -> Price {
        let Some(i) = next.edge else { return Price::default() };
        let e = self.g.edge(i);
        let before = prev.and_then(|a| a.edge.map(|j| (a, self.g.edge(j))));
        let enter = e.run != Walk && before.is_none_or(|(_, b)| b.run != e.run);
        let time = match e.run {
            Elevator if enter => 30.,
            Escalator if enter => 2.,
            _ => 0.,
        };
        let mut cost = time;
        if enter {
            if e.rise.abs() > 0.5 || e.kind == Elevator || e.run != e.kind {
                cost += 5.;
            }
            if e.run == Stairs && self.p.fewer() {
                cost += 90.;
            }
        }
        let new = e.entry & !before.map_or(0, |(_, b)| b.entry) & self.p.active();
        for (bit, penalty) in [(1, 10000.), (2, 8000.), (4, 5000.), (8, 3000.)] {
            if new & bit != 0 {
                cost += penalty;
            }
        }
        if let Some((a, b)) = before {
            if b.kind != Elevator && e.kind != Elevator {
                let angle = (next.heading(e) - a.heading(b)).to_degrees().rem_euclid(360.);
                cost += 3. * (angle.min(360. - angle) - 40.).max(0.) / 140.;
                if b.kind == Walk && e.kind == Walk && b.outdoor != e.outdoor {
                    cost += 2.;
                }
            }
        }
        Price { cost, time }
    }
    fn price(&self, a: Arc) -> Price {
        let Some(i) = a.edge else { return Price::default() };
        let p = self.g.edge(i).price(self.p, a.backward());
        Price { cost: p.cost * a.fraction(), time: p.time * a.fraction() }
    }

    /// One backward Dijkstra for every sector. Forward searches stop at the first destination.
    fn run(&self, closed: &[bool], reverse: bool) -> Vec<Route> {
        let n = self.g.nodes.len();
        let count = 2 * self.g.edges.len() + self.extra.len();
        let mut dist = vec![f64::INFINITY; count];
        let mut link = vec![usize::MAX; count];
        let mut queue = Queue::default();
        let open = |a: Arc| a.edge.is_none_or(|e| !closed.get(e).copied().unwrap_or(false));
        for &id in if reverse { &self.inc[n + 1] } else { &self.out[n] } {
            let a = self.arc(id);
            if !open(a) {
                continue;
            }
            let d = self.price(a).cost + if reverse { 0. } else { self.turn(None, a).cost };
            dist[id] = d;
            queue.push(d, id);
        }
        while let Some((d, id)) = queue.pop() {
            if d > dist[id] {
                continue;
            }
            let a = self.arc(id);
            let v = if reverse { a.from } else { a.to };
            if v >= n {
                if reverse {
                    continue;
                }
                return vec![self.trace(id, d, &link, false)];
            }
            let (base, extra) = if reverse { (&self.g.incoming, &self.inc) } else { (&self.g.outgoing, &self.out) };
            for &j in base[v].iter().chain(&extra[v]) {
                let b = self.arc(j);
                if !open(b) || b.edge.is_some() && a.edge == b.edge && a.backward() != b.backward() {
                    continue;
                }
                let turn = if reverse { self.turn(Some(b), a) } else { self.turn(Some(a), b) };
                let nd = d + turn.cost + self.price(b).cost;
                if nd < dist[j] {
                    dist[j] = nd;
                    link[j] = id;
                    queue.push(nd, j);
                }
            }
        }
        if !reverse {
            return vec![];
        }
        let mut best = vec![(f64::INFINITY, 0); self.src.len()];
        for &id in &self.out[n] {
            let a = self.arc(id);
            let d = dist[id] + self.turn(None, a).cost;
            if d < best[a.src].0 {
                best[a.src] = (d, id);
            }
        }
        best.into_iter().filter(|(d, _)| d.is_finite()).map(|(d, id)| self.trace(id, d, &link, true)).collect()
    }
    fn trace(&self, mut id: usize, cost: f64, link: &[usize], reverse: bool) -> Route {
        let mut arcs = vec![];
        while id != usize::MAX {
            arcs.push(self.arc(id));
            id = link[id];
        }
        if !reverse {
            arcs.reverse();
        }
        let src_cand = self.src[arcs[0].src].clone();
        let dst_cand = self.dst[arcs.last().unwrap().dst].clone();
        let mut pts = vec![src_cand.point];
        let mut nodes = vec![];
        let mut segs: Vec<Segment> = vec![];
        let (mut used, mut pending, mut prev) = (0, 0., None);
        for a in arcs {
            if a.to < self.g.nodes.len() && nodes.last() != Some(&a.to) {
                nodes.push(a.to);
            }
            pending += self.turn(prev, a).time + self.price(a).time;
            prev = Some(a);
            let Some(edge) = a.edge else { continue };
            let e = self.g.edge(edge);
            let warn = e.mask & self.p.active();
            used |= warn;
            let p = *pts.last().unwrap();
            let q = if a.to < self.g.nodes.len() { self.g.nodes[a.to] } else { dst_cand.point };
            if (0..3).all(|i| (p[i] - q[i]).abs() < 1e-6) {
                continue;
            }
            let dz = self.g.z(q[2]) - self.g.z(p[2]);
            let flat = e.len * a.fraction();
            let len = match e.kind {
                Elevator => 0.,
                Walk if dz.abs() < 0.05 => flat,
                _ => slope_length(flat, dz),
            };
            segs.push(Segment {
                kind: e.kind,
                edge,
                len,
                hlen: distance(p, q),
                time: pending,
                dz,
                l0: p[2],
                l1: q[2],
                outdoor: e.outdoor,
                warn: warn != 0,
            });
            pending = 0.;
            pts.push(q);
        }
        if let Some(last) = segs.last_mut() {
            last.time += pending;
        }
        let seconds = segs.iter().map(|s| s.time).sum::<f64>().round() as u32;
        let mut metres = 0.;
        let mut dists = Vec::with_capacity(pts.len());
        dists.push(0.);
        for s in &segs {
            metres += s.len;
            dists.push((metres * 100.).round() / 100.);
        }
        let length = metres.round() as u32;
        let mut relaxed = vec![];
        if used != 0 && self.p.wheelchair {
            relaxed.push("wheelchair");
        }
        if used & 3 != 0 && self.p.active() & 1 != 0 {
            relaxed.push("stepFree");
        }
        if used & 2 != 0 {
            relaxed.push("noEscalators");
        }
        Route {
            src_cand,
            dst_cand,
            pts,
            dists,
            nodes,
            segs,
            used,
            cost,
            seconds,
            length,
            relaxed,
            closures: vec![],
            incomplete: false,
            through: false,
            blocked: false,
            shape: None,
        }
    }
    fn closest(&self, closed: &[bool]) -> Option<usize> {
        let n = self.g.nodes.len();
        let mut seen = vec![false; n + 2];
        let mut queue = vec![n];
        while let Some(v) = queue.pop() {
            for &id in self.g.outgoing.get(v).into_iter().flatten().chain(&self.out[v]) {
                let a = self.arc(id);
                if a.to < n && !seen[a.to] && a.edge.is_none_or(|i| !closed[i]) {
                    seen[a.to] = true;
                    queue.push(a.to);
                }
            }
        }
        let target = self.dst[0].point;
        let score = |p: Point| distance(p, target) + 15. * (p[2] - target[2]).abs();
        (0..n).filter(|&i| seen[i]).min_by(|&a, &b| score(self.g.nodes[a]).total_cmp(&score(self.g.nodes[b])))
    }
}

// One notice can cover the platform and its approach. Keep both facts,
// but report the same blocked passage only once across consecutive edges.
fn same_closure(a: &Value, b: &Value) -> bool {
    if a["note"].is_string() {
        let endpoint = |c: &Value| matches!(c["what"].as_str(), Some("stop" | "entrance"));
        a["note"] == b["note"]
            && if endpoint(a) || endpoint(b) {
                a["what"] == b["what"] && a["ref"] == b["ref"] && a["name"] == b["name"]
            } else {
                true
            }
    } else {
        ["what", "kind", "name", "ref", "until", "note"].iter().all(|&field| a[field] == b[field])
    }
}

impl Station {
    pub fn route(&self, from: &Value, to: &Value, p: &Prefs) -> Result<Route, &'static str> {
        let mask = self.closed(&p.day);
        let resolve = |ep: &Value| {
            let mut ends = self.ends(ep, &p.day, &mask);
            if p.timed {
                ends.retain(|e| self.proves(ep, e));
            }
            if !ends.is_empty() {
                return Ok(ends);
            }
            Err(if !ep["stop"].is_null() {
                "unknown-stop"
            } else if !ep["entrance"].is_null() {
                "unknown-entrance"
            } else if !ep["node"].is_null() {
                "unknown-node"
            } else {
                "unknown-position"
            })
        };
        let src = resolve(from)?;
        let dst = resolve(to)?;
        let mut closures = vec![];
        let mut add = |fact: Value| {
            if !closures.iter().any(|c| same_closure(c, &fact)) {
                closures.push(fact);
            }
        };
        for c in [&src[0], &dst[0]] {
            if c.closed_stop {
                add(closure("stop", &self.stops[c.stop.unwrap()]));
            }
            if c.closed_entrance {
                add(closure("entrance", &self.entrances[c.entrance.unwrap()]));
            }
        }
        let q = Search::new(self, p, &src, &dst);
        let mut route = q.run(&[], false).pop().ok_or("not-connected")?;
        for s in &route.segs {
            if !mask[s.edge] {
                continue;
            }
            for (c, edges) in &self.closures {
                if edges.contains(&s.edge) && active(c, &p.day) {
                    add(c.clone());
                }
            }
        }
        if route.segs.iter().any(|s| mask[s.edge]) {
            if let Some(open) = q.run(&mask, false).pop() {
                route = open;
            } else if let Some(n) = q.closest(&mask).filter(|&n| !src.iter().any(|c| c.node == Some(n))) {
                route = Search::new(self, p, &src, &[self.node(n)]).run(&mask, false).pop().ok_or("closed")?;
                route.dst_cand = dst[0].clone();
                route.incomplete = true;
            } else {
                route.through = true;
            }
        }
        route.blocked =
            route.incomplete || route.through || [&src[0], &dst[0]].iter().any(|c| c.closed_stop || c.closed_entrance);
        route.closures = closures;
        Ok(route)
    }
    pub fn sector_times(&self, from: &Value, to: &Value, p: &Prefs) -> Option<Value> {
        let k = crate::platform_key(&label(&from["stop"]["ref"]));
        let mask = self.closed(&p.day);
        let base = self.ends(&json!({"stop":{"uic":from["stop"]["uic"],"ref":k}}), &p.day, &mask);
        let l = base.first()?.point[2];
        let src: Vec<_> = self
            .sectors(&k)
            .into_iter()
            .filter_map(|s| self.aim(&k, &label(&s["name"]).to_uppercase(), l, &mask))
            .collect();
        if src.is_empty() {
            return None;
        }
        let dst = self.ends(to, &p.day, &mask);
        let routes = Search::new(self, p, &src, &dst).run(&mask, true);
        let best = routes.iter().reduce(|a, b| {
            if b.cost < a.cost - 1e-6 || (b.cost - a.cost).abs() <= 1e-6 && b.seconds < a.seconds {
                b
            } else {
                a
            }
        })?;
        let sectors: Vec<_> = routes
            .iter()
            .map(|r| {
                let mut s = json!({"name":r.src_cand.sectors.as_ref().unwrap()[0],"seconds":r.seconds,"length":r.length,
                "via":r.segs.iter().find(|s|s.kind!=Walk).map(|s|s.kind)});
                if r.used != 0 {
                    s["warn"] = true.into();
                }
                s
            })
            .collect();
        let times = routes.iter().map(|r| r.seconds);
        Some(
            json!({"best":best.src_cand.sectors.as_ref()?[0],"sectors":sectors,"spreadSeconds":times.clone().max()?-times.min()?}),
        )
    }
}
