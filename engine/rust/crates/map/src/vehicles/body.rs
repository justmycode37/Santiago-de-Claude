//! All heights and widths stay in metres until the last projection. The hulls
//! used by picking come from these same faces, even for a cut or tilted train.
use super::*;

pub(super) struct Shape<'a> {
    pub depth: f64,
    pub under: bool,
    pub points: Vec<Vec2>,
    pub ink: Ink,
    /// A picture instead, whose first corners the points are.
    pub art: Option<&'a str>,
}

pub(super) struct Builder<'a, 'r> {
    pub view: &'a View,
    pub row: &'r Row,
    /// How high it stands, and each car's two ends where that is known.
    pub z: f64,
    pub heights: &'a [[f64; 2]],
    pub alpha: f32,
    /// The part being built is in a tunnel.
    pub under: bool,
    pub dark: bool,
    /// It is drawn as the operator's own.
    pub art: bool,
    pub target: &'a mut Target,
    pub spots: &'a mut Vec<Vec2>,
    pub shapes: &'a mut Vec<Shape<'r>>,
}

fn shade(mut c: Ink, light: f32) -> Ink {
    for n in &mut c[..3] {
        *n = if light <= 1. { *n as f32 * light } else { *n as f32 + (255 - *n) as f32 * (light - 1.) }.round() as u8
    }
    c
}

fn width(make: &Make, view: &View, scale: f64) -> f64 {
    let w = make.width.clamp(0.5, 12.);
    let lane = if make.road {
        3.3
    } else if w >= 2.8 {
        4.
    } else {
        w + 0.4
    };
    let minimum = 5. + ((view.camera.zoom - 15.) * 1.5).clamp(0., 3.);
    w.max(lane.min(minimum / scale)).max(2.5 / scale)
}

impl Builder<'_, '_> {
    pub fn build(&mut self, h: &mut History, dt: f32, pending: &mut bool) -> f32 {
        let r = self.row;
        let [start, end] = r.seen.unwrap_or([0, r.cars.len()]);
        let m = &r.make;
        let mut joint = None;
        let mut lift = 0f32;
        for (was, goal) in [(&mut h.tunnel, &r.tunnel), (&mut h.gone, &r.hidden)] {
            if was.len() != r.cars.len() {
                *was = (0..r.cars.len()).map(|i| f32::from(goal.get(i) == Some(&true))).collect()
            }
        }
        let mut along = 0.;
        for (i, &[a, b]) in r.cars.iter().enumerate().take(end) {
            let rear = along;
            along += m.parts.get(i).copied().unwrap_or_default() + m.gap;
            let mut ease = |was: &mut f32, goal: Option<&bool>| {
                let goal = f32::from(goal == Some(&true));
                *was += (goal - *was).clamp(-dt / 0.35, dt / 0.35);
                *pending |= (*was - goal).abs() > 0.001;
                *was
            };
            let shut = ease(&mut h.tunnel[i], r.tunnel.get(i));
            self.under = shut > 0.5;
            let there = 1. - ease(&mut h.gone[i], r.hidden.get(i));
            if i < start || there <= 0. {
                joint = None;
                continue;
            }
            let [mut za, mut zb] = self.heights.get(i).copied().unwrap_or([self.z; 2]);
            if m.hangs {
                za = za.max(zb);
                zb = za
            }
            let (p, q) = (self.view.local(a, za), self.view.local(b, zb));
            let Some((mid, depth)) = self.view.project((p + q) * 0.5) else { continue };
            let scale = self.view.scale / depth;
            let dir = q - p;
            let len = dir.truncate().length();
            if len < 0.01 || len > 500. || distance(mid, self.view.screen) as f64 > 100. + (len + 12.) * scale {
                continue;
            }
            let side = dir.truncate().perp().normalize().extend(0.);
            let model = m.looks.get(i);
            let (nose, tip, high) = match r.mode {
                3 | 10 => (0.45_f64, 0.90, 3.1),
                2 | 4 => (1.1, 0.80, 3.4),
                5 => (2., 0.35, 3.),
                7 | 9 => (0.3, 0.85, 2.7),
                _ => (2.6, 0.70, 4.1),
            };
            let wider = width(m, self.view, scale) / m.width.max(0.5);
            let w = model.map_or(m.width, |l| l.width).clamp(0.5, 12.) * wider;
            let roof = DVec3::Z * model.map_or(high, |l| l.height).clamp(0.2, 15.) * wider.min(2.);
            let half = side * (w * 0.5);
            let taper = nose.min(len * 0.35) / len;
            let rear_cab = i == start && m.cabs == 2;
            let front_cab = i + 1 == end;
            let back = if rear_cab { taper } else { 0. };
            let front = if front_cab { 1. - taper } else { 1. };
            let x = p + dir * back;
            let y = p + dir * front;
            let mut outline = Vec::with_capacity(8);
            if rear_cab {
                outline.extend([p + half * tip, p - half * tip])
            }
            outline.extend([x - half, y - half]);
            if front_cab {
                outline.extend([q - half * tip, q + half * tip])
            }
            outline.extend([y + half, x + half]);
            let tint = model.and_then(|l| l.colour).unwrap_or(r.colors[if self.dark { 3 } else { 0 }]);
            let ink = color(tint, self.alpha * there * (1. - 0.5 * shut));
            let glass = color(if self.dark { 0x92b3cc } else { 0x223449 }, ink[3] as f32 / 255.);
            let Some((at, _)) = self.view.project((x + y) * 0.5 + roof) else { continue };
            self.spots.push(at);
            lift = lift.max((w * scale * 0.5) as f32);
            if let Some(last) = joint {
                if p.distance(last) < 4. {
                    let h = half * 0.83;
                    self.face(&[last - h, p - h, p + h, last + h], roof * 0.8, depth, shade(ink, 0.5), true);
                }
            }
            joint = model.map_or(m.gap > 0., |l| l.joined).then_some(q);
            let own = model.filter(|_| self.art);
            if own.is_some() {
                // (many are as light as the map: a little shade sets them off)
                let edge = (0.8 / scale).max(w * 0.03);
                let wide: Vec<_> =
                    outline.iter().map(|v| *v + (*v - (x + y) * 0.5).normalize_or_zero() * edge).collect();
                self.face(&wide, DVec3::ZERO, depth, color(0, 0.3 * ink[3] as f32 / 255.), false);
            }
            // Draw only walls facing the eye. Perspective near the edge of
            // the screen can expose a wall even directly above the map.
            for (&u, &v) in outline.iter().zip(outline.iter().cycle().skip(1)) {
                let wall = [u, v, v + roof, u + roof];
                let Some(poly) = self.project(&wall, DVec3::ZERO) else { continue };
                if (poly[1] - poly[0]).perp_dot(poly[2] - poly[1]) <= 0. {
                    continue;
                }
                self.emit(poly, depth, shade(ink, 0.72), true);
                if u.distance(v) > len * 0.4 && scale > 1. {
                    let s = (v - u) * 0.05;
                    self.face(&[u + s, v - s, v - s + roof * 0.3, u + s + roof * 0.3], roof * 0.45, depth, glass, false)
                }
            }
            if let Some(look) = own {
                self.face(&outline, roof, depth, [0; 4], true);
                // (a funicular's steps are built for its slope: its front is always the upper end)
                let climbs = (q.z - p.z).abs() > 0.05;
                let turned = if m.faces_up && climbs { q.z < p.z } else { look.turned };
                let along = dir * (0.5 + fleet::ROOM / len) * if turned { -1. } else { 1. };
                let right = half * ((w * 0.5 + fleet::ROOM * wider) / (w * 0.5)) * if turned { -1. } else { 1. };
                let middle = (p + q) * 0.5;
                let corners = [middle - along - right, middle + along - right, middle - along + right];
                if let Some(points) = self.project(&corners, roof) {
                    self.shapes.push(Shape { points, depth, under: self.under, ink, art: Some(&look.model) })
                }
                continue;
            }
            self.face(&outline, roof, depth, shade(ink, 0.55), true);
            let centre = (p + q) * 0.5;
            for v in &mut outline {
                *v -= (*v - centre).normalize_or_zero() * (0.5 / scale).min(w * 0.1);
                *v -= side * (*v - centre).dot(side).signum() * (0.7 / scale).min(w * 0.18)
            }
            self.face(&outline, roof, depth, ink, false);
            if scale * w < 4. {
                continue;
            }
            for at in [rear_cab.then_some(back), front_cab.then_some(front)].into_iter().flatten() {
                let edge = p + dir * at;
                let offset = dir * (0.45 / len).min(0.09) * if at > 0.5 { -1. } else { 1. };
                let h = half * 0.67;
                self.face(&[edge - h, edge + h, edge + h + offset, edge - h + offset], roof, depth, glass, false);
            }
            if scale * w >= 9. {
                let panel = (y - x) * 0.16;
                for t in [0.2, 0.63] {
                    let a = x + (y - x) * t;
                    let h = half * 0.6;
                    self.face(&[a - h, a + h, a + panel + h, a + panel - h], roof, depth, shade(ink, 1.24), false);
                }
                for &door in &m.doors {
                    if !(rear..rear + len).contains(&door) {
                        continue;
                    }
                    let at = p + dir * ((door - rear) / len) + half;
                    let a = dir * (0.5 / len);
                    self.face(&[at - a, at + a, at + a - half * 0.35, at - a - half * 0.35], roof, depth, glass, false)
                }
            }
        }
        if self.spots.iter().any(|&p| distance(p, self.view.screen) == 0.) {
            self.spots.retain(|&p| distance(p, self.view.screen) == 0.);
        }
        lift
    }
    fn project(&self, points: &[DVec3], z: DVec3) -> Option<Vec<Vec2>> {
        points.iter().map(|p| self.view.project(*p + z).map(|x| x.0)).collect()
    }
    fn face(&mut self, points: &[DVec3], z: DVec3, depth: f64, ink: Ink, hit: bool) {
        if let Some(poly) = self.project(points, z) {
            self.emit(poly, depth, ink, hit)
        }
    }
    fn emit(&mut self, points: Vec<Vec2>, depth: f64, ink: Ink, hit: bool) {
        if hit {
            self.target.hull(points.clone())
        }
        if ink[3] > 0 {
            self.shapes.push(Shape { points, depth, under: self.under, ink, art: None })
        }
    }
}
