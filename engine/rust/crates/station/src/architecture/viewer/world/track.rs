use super::*;

fn runs([a, b]: Segment, mut visit: impl FnMut(Point, Point, Point, Point)) {
    let d = sub(b, a);
    let n = (len(d) / 2.).ceil().clamp(1., 2000.) as usize;
    let normal = left(unit(d));
    for i in 0..n {
        let f = |t| add(a, d, (i as f64 + t) / n as f64);
        visit(f(0.), f(1.), f(0.5), normal)
    }
}
impl World {
    fn stroke(&self, m: &mut Mesh, a: V, b: V, c: u32, wide: f64) {
        if self.strokes {
            m.use_group("rails");
            m.wide_line(a, b, c, wide)
        }
    }
    pub(super) fn rails(&self, m: &mut Mesh, l: &Level, s: &Storey, pov: bool, stretch: f64) {
        let ceiling = l.z + 4.1f64.max(s.height + 0.3);
        let near = |pt: Point, r| l.tracks.iter().any(|t| t.windows(2).any(|v| distance(pt, [v[0], v[1]]) < r));
        let floor = |pt| l.slabs.iter().any(|a| covers(&a.rings, pt));
        for t in self.solid.tracks.iter().filter(|t| t.level == l.id && self.visible(&t.line)) {
            let tram = t.kind.as_deref() == Some("tram");
            let under = l.id < 0. && !tram;
            let g = if tram || t.kind.as_deref() == Some("narrow_gauge") { 0.5 } else { 0.72 };
            let z = t.z * stretch;
            for ab in t.line.windows(2) {
                let (a, b) = (ab[0], ab[1]);
                let n = left(unit(sub(b, a)));
                if !tram && pov {
                    let side = |p0: Point, t: f64| p(add(p0, n, t), z);
                    let w = if under { 4.5 } else { 1.6 };
                    concrete(m, [side(a, -w), side(b, -w), side(b, w), side(a, w)], self.c("bed"))
                } else if !tram {
                    m.use_group("body");
                    m.beam(p(a, z), p(b, z), 3., 0., self.c("track"))
                }
                for sign in [-1., 1.] {
                    m.use_group("body");
                    let (a, b) = (p(add(a, n, g * sign), z), p(add(b, n, g * sign), z));
                    if pov {
                        let high = if tram { 0.03 } else { 0.17 };
                        m.beam(a, b, 0.07, high, self.c("steel"));
                        self.stroke(m, up(a, high), up(b, high), self.c("steel"), 0.07)
                    } else {
                        let lift = if tram { 0.04 } else { 0.15 };
                        if m.compact {
                            line(m, up(a, lift / STRETCH), up(b, lift / STRETCH), self.c("rail"))
                        } else if self.strokes {
                            self.stroke(m, up(a, lift), up(b, lift), self.c("rail"), 0.14)
                        } else {
                            m.beam(up(a, lift), up(b, lift), 0.14, 0., self.c("rail"))
                        }
                    }
                }
                if under && pov {
                    m.use_group("ceilings");
                    m.mat = 3.;
                    let pt = |a, t| p(add(a, n, t), ceiling);
                    m.panel(
                        [pt(a, 4.5), pt(b, 4.5), pt(b, -4.5), pt(a, -4.5)],
                        self.c("ceil"),
                        [[0., 0.], [len(sub(b, a)) / 2.4, 0.], [len(sub(b, a)) / 2.4, 3.75], [0., 3.75]],
                    );
                    runs([a, b], |a, b, mid, n| {
                        for s in [-1., 1.] {
                            let pt = add(mid, n, s * 4.6);
                            if !floor(pt)
                                && !near(pt, 1.8)
                                && !l
                                    .slabs
                                    .iter()
                                    .filter_map(|a| a.rings.first())
                                    .any(|r| edges(r).any(|ab| distance(pt, ab) < 1.2))
                            {
                                let (a, b) = (add(a, n, s * 4.5), add(b, n, s * 4.5));
                                concrete(m, [p(a, z), p(b, z), p(b, ceiling), p(a, ceiling)], self.c("bed"))
                            }
                        }
                    })
                }
            }
        }
        if !pov || !l.track {
            return;
        }
        for r in l.shown().filter_map(|s| s.rings.first()) {
            for ab in edges(r) {
                runs(ab, |a, b, mid, n| {
                    if l.id < 0. && near(mid, 4.5) {
                        m.use_group("body");
                        wall(m, [a, b], l.z + s.height, ceiling, self.c("eyeWall"), 1.)
                    }
                    if !near(mid, 3.2) {
                        return;
                    }
                    for side in [1.2, -1.2] {
                        if !floor(add(mid, n, side)) {
                            continue;
                        }
                        m.use_group("body");
                        m.mat = 7.;
                        let [a, b] = [a, b].map(|v| p(add(v, n, side), l.z + 0.02));
                        m.beam(a, b, 0.12, 0., 0xf4f4f0);
                        self.stroke(m, a, b, 0xf4f4f0, 0.12);
                        break;
                    }
                })
            }
        }
    }
}
