use super::*;
fn strip(label: &str) -> String {
    let s = label.trim().to_uppercase();
    for word in
        ["GLEIS", "GL.", "GL", "KANTE", "QUAI", "VOIE", "BINARIO", "STEG", "PERRON", "PLATFORM", "TRACK", "BAY", "PIER"]
    {
        if let Some(rest) = s.strip_prefix(word).filter(|r| r.chars().any(|c| c.is_ascii_alphanumeric())) {
            return rest.trim().into();
        }
    }
    s
}
pub(super) fn key(label: &str) -> String {
    let s = strip(label);
    let n = s.bytes().take_while(u8::is_ascii_digit).count();
    if n > 0 {
        s[..n].into()
    } else {
        s.chars().filter(char::is_ascii_alphanumeric).collect()
    }
}
fn includes(spec: &str, name: &str) -> bool {
    let mut s = spec.trim();
    for word in ["SEKTOREN", "SEKTOR", "SECTORS", "SECTOR", "SECT.", "SECT"] {
        if let Some(rest) = s.strip_prefix(word) {
            s = rest;
            break;
        }
    }
    let chars: Vec<_> = s.chars().filter(|c| !c.is_whitespace() && !matches!(c, ',' | '/')).collect();
    let Some(c) = name.chars().next().filter(|_| name.len() == 1) else { return false };
    match chars.as_slice() {
        [a, '-' | '–' | '—', b] => a.min(b) <= &c && &c <= a.max(b),
        _ => chars.iter().all(char::is_ascii_uppercase) && chars.contains(&c),
    }
}

#[derive(Default, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct End {
    pub node: Option<usize>,
    pub edge: Option<usize>,
    pub s: f64,
    pub point: Point,
    pub dist: f64,
    pub stop: Option<usize>,
    pub entrance: Option<usize>,
    pub on_platform: bool,
    pub closed_stop: bool,
    pub closed_entrance: bool,
    pub sectors: Option<Vec<String>>,
    pub at: bool,
}

impl Station {
    pub(super) fn node(&self, n: usize) -> End {
        End { node: Some(n), point: self.nodes[n], ..Default::default() }
    }
    pub(super) fn platform_nodes(&self, s: &Value) -> Vec<usize> {
        let mut nodes = vec![];
        for n in list(&s["nodes"]).iter().filter_map(index).filter(|&n| n < self.nodes.len()) {
            if !nodes.contains(&n) {
                nodes.push(n);
            }
        }
        if !nodes.is_empty() {
            return nodes;
        }
        let k = key(&label(&s["ref"]));
        let home = index(&s["node"]).filter(|&n| n < self.nodes.len());
        if let Some(l) = s["level"].as_f64().or_else(|| home.map(|n| self.nodes[n][2])) {
            let areas: Vec<_> = self
                .platforms
                .iter()
                .filter(|a| (a.level - l).abs() < 0.3 && !k.is_empty() && a.refs.contains(&k))
                .collect();
            if !areas.is_empty() {
                for (n, &p) in self.nodes.iter().enumerate() {
                    if home.is_none_or(|h| self.components[h] == self.components[n])
                        && areas.iter().any(|a| a.contains(p))
                    {
                        nodes.push(n);
                    }
                }
            }
        }
        if let Some(n) = home.filter(|n| !nodes.contains(n)) {
            nodes.insert(0, n);
        }
        nodes
    }

    fn snap(&self, p: Point, level: Option<f64>, closed: &[bool], platform: Option<&str>) -> Option<End> {
        let mut best: [Option<(f64, End)>; 4] = Default::default();
        for (i, e) in self.edges.iter().enumerate() {
            let Some(e) = e else { continue };
            if closed[i] || e.kind == Elevator {
                continue;
            }
            let (a, b) = (self.nodes[e.a], self.nodes[e.b]);
            let walk = e.kind == Walk;
            if let Some(k) = platform {
                if (a[2] - level.unwrap_or(0.)).abs() >= 0.3
                    || if k.is_empty() {
                        !walk
                    } else {
                        !e.platform.is_some_and(|i| self.platforms[i].refs.iter().any(|r| r == k))
                    }
                {
                    continue;
                }
            }
            let s = project(a, b, p);
            let q = along(a, b, s);
            let d = distance(p, q);
            let z = q[2].abs();
            let street = walk && e.outdoor && z <= 0.6 && e.platform.is_none();
            let penalty = if let Some(l) = level {
                let diff = (l - q[2]).abs();
                (if diff > 0.26 { 30. * diff } else { 0. }) + if walk { 0. } else { 3. }
            } else if street {
                0.
            } else if walk && (e.outdoor || z < 0.26) {
                if e.platform.is_some() {
                    6.
                } else if e.outdoor {
                    15. + 10. * z
                } else {
                    3.
                }
            } else {
                25. + 10. * z + if walk { 0. } else { 8. }
            };
            let score = d + penalty + if self.components[e.a] != self.main { 50. } else { 0. };
            for (j, ok) in [true, street, walk && e.outdoor, walk].into_iter().enumerate() {
                let rank = if j == 0 { score } else { d };
                if ok && best[j].as_ref().is_none_or(|(r, _)| rank < *r) {
                    best[j] = Some((rank, End { edge: Some(i), s, point: q, dist: d, ..Default::default() }));
                }
            }
        }
        let (_, hit) = best[0].take()?;
        if platform.is_none() && hit.dist > 25. {
            return Some(best.into_iter().flatten().next().map_or(hit, |(_, e)| e));
        }
        Some(hit)
    }
    pub(super) fn sectors(&self, k: &str) -> Vec<&Value> {
        self.sectors
            .iter()
            .filter(|s| {
                key(&label(&s["ref"])) == k
                    && (point(&s["xy"]).is_some() || index(&s["node"]).is_some_and(|n| n < self.nodes.len()))
            })
            .collect()
    }
    pub(super) fn aim(&self, k: &str, spec: &str, level: f64, closed: &[bool]) -> Option<End> {
        let chosen: Vec<_> =
            self.sectors(k).into_iter().filter(|s| includes(spec, &label(&s["name"]).to_uppercase())).collect();
        let names = Some(chosen.iter().map(|s| label(&s["name"])).collect());
        let first = chosen.first()?;
        if let Some(n) = index(&first["node"]).filter(|&n| chosen.len() == 1 && n < self.nodes.len()) {
            return Some(End { sectors: names, ..self.node(n) });
        }
        let at = |s: &Value| point(&s["xy"]).or_else(|| self.nodes.get(index(&s["node"])?).copied());
        let p = along(at(first)?, at(chosen.last()?)?, 0.5);
        for filter in [k, ""] {
            if let Some(hit) = self.snap(p, Some(level), closed, Some(filter)).filter(|e| e.dist <= 25.) {
                return Some(End { sectors: names, dist: 0., ..hit });
            }
        }
        None
    }

    /// Project onto an open edge without matching nearby boarding points.
    pub fn snap_to_graph(&self, position: &Value, day: &str) -> Option<End> {
        self.position(position, &self.closed(day))
    }

    fn position(&self, p: &Value, closed: &[bool]) -> Option<End> {
        self.snap(point(&p["xy"])?, p["level"].as_f64(), closed, None)
    }

    pub fn resolve(&self, ep: &Value, day: &str) -> Vec<End> {
        self.ends(ep, day, &self.closed(day))
    }
    pub(super) fn ends(&self, ep: &Value, day: &str, closed: &[bool]) -> Vec<End> {
        let node = |s: &Value| index(&s["node"]).filter(|&i| i < self.nodes.len());
        let at = |s: &Value| self.position(s, closed);
        let mut out = vec![];
        let mut seen = std::collections::HashSet::new();
        let mut add_stop = |i: usize, out: &mut Vec<End>| {
            let s = &self.stops[i];
            let ns = &self.stop_nodes[i];
            let mut add = |hit: End| {
                out.push(End {
                    stop: Some(i),
                    closed_stop: active(&s["closed"], day),
                    on_platform: ns.len() > 1,
                    dist: 0.,
                    ..hit
                })
            };
            if ns.is_empty() {
                if let Some(hit) = at(s) {
                    add(hit);
                }
            }
            for &n in ns {
                if seen.insert(n) {
                    add(self.node(n));
                }
            }
        };
        if ep["stop"].is_object() {
            let st = &ep["stop"];
            let uic = label(&st["uic"]);
            let name = strip(&label(&st["ref"]));
            let k = key(&name);
            let mut pool: Vec<_> =
                self.stops.iter().enumerate().filter(|(_, s)| uic.is_empty() || label(&s["uic"]) == uic).collect();
            if pool.is_empty() && !k.is_empty() {
                pool = self.stops.iter().enumerate().collect();
            }
            let numeric = k.chars().all(|c| c.is_ascii_digit());
            for &(i, s) in &pool {
                if k.is_empty() || key(&label(&s["ref"])) == k {
                    add_stop(i, &mut out);
                }
            }
            if out.is_empty() && !numeric {
                for (i, s) in pool {
                    let r = key(&label(&s["ref"]));
                    if !r.chars().all(|c| c.is_ascii_digit()) && (r.starts_with(&k) || k.starts_with(&r)) {
                        add_stop(i, &mut out);
                    }
                }
            }
            if out.iter().any(|c| !c.closed_stop) {
                out.retain(|c| !c.closed_stop);
            }
            if let Some(first) = out.first().filter(|_| !k.is_empty()) {
                let l = self.stops[first.stop.unwrap()]["level"].as_f64().unwrap_or(first.point[2]);
                let sector = st["sector"].as_str().filter(|s| !s.is_empty()).map(str::to_uppercase);
                let spec =
                    sector.as_deref().unwrap_or_else(|| name.trim_start_matches(|c: char| c.is_ascii_digit())).trim();
                let aim = if numeric && !spec.is_empty() { self.aim(&k, spec, l, closed) } else { None };
                let hit =
                    point(&st["at"]).and_then(|p| self.snap(p, Some(l), closed, Some(&k))).filter(|h| h.dist <= 9.);
                if let Some(mut c) = hit.or_else(|| aim.clone()) {
                    c.at = c.sectors.is_none();
                    if c.at {
                        c.sectors = sector.map(|s| vec![s]).or_else(|| aim?.sectors);
                    }
                    c.stop = first.stop;
                    c.closed_stop = first.closed_stop;
                    c.dist = 0.;
                    return vec![c];
                }
            }
            if !out.is_empty() {
                return out;
            }
        }
        if let Some(n) = node(ep) {
            return vec![self.node(n)];
        }
        if let Some(i) = index(&ep["edge"]).filter(|&i| i < self.edges.len() && !closed[i]) {
            let Some(e) = &self.edges[i] else { return vec![] };
            if let Some(s) = ep["s"].as_f64().filter(|s| (0.0..=1.0).contains(s)) {
                return vec![End {
                    edge: Some(i),
                    s,
                    point: along(self.nodes[e.a], self.nodes[e.b], s),
                    ..Default::default()
                }];
            }
        }
        if let Some(want) = ep["entrance"].as_str() {
            let want = want.trim().to_lowercase();
            let exact = self.entrances.iter().any(|s| label(&s["name"]).trim().to_lowercase() == want);
            for (i, s) in self.entrances.iter().enumerate() {
                let name = label(&s["name"]).trim().to_lowercase();
                if name == want || !exact && !want.is_empty() && name.contains(&want) {
                    if let Some(c) = node(s).map(|n| self.node(n)).or_else(|| at(s)) {
                        out.push(End { entrance: Some(i), closed_entrance: active(&s["closed"], day), dist: 0., ..c });
                    }
                }
            }
            if out.iter().any(|c| !c.closed_entrance) {
                out.retain(|c| !c.closed_entrance);
            }
        } else if let Some(p) = point(&ep["xy"]) {
            let near = self
                .stops
                .iter()
                .enumerate()
                .filter(|(_, s)| label(&s["ref"]).is_empty())
                .filter_map(|(i, s)| Some((i, distance(point(&s["at"])?, p))))
                .filter(|(_, d)| *d <= 3.)
                .min_by(|a, b| a.1.total_cmp(&b.1));
            if let Some((i, _)) = near {
                add_stop(i, &mut out);
            } else {
                out.extend(at(ep));
            }
        }
        out
    }
}

#[test]
fn sector_ranges_lists_and_prefixes() {
    for name in ["A", "B", "C", "D"] {
        assert!(includes("A-D", name));
    }
    assert!(!includes("A-D", "E"));
    assert!(includes("SEKTOR B", "B") && includes("BC", "C") && !includes("BC", "A"));
    assert_eq!(key("7 B"), "7");
    assert_eq!(key("K1"), "K1");
}
