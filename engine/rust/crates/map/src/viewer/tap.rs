//! What of a station by itself is under a finger.
use super::trip::{Point, Role};
use super::Viewer;
use glam::{DVec2, DVec3, DVec4};
use serde_json::{json, Value};

/// Half as wide as a coach is, and how high over its floor, metres.
const HALF: f64 = 1.48;
const HIGH: f64 = 3.7;

fn is_in(ring: &[Point], [x, y]: Point) -> bool {
    let before = ring.iter().cycle().skip(ring.len().saturating_sub(1));
    let crosses =
        |(a, b): &(&Point, &Point)| (a[1] > y) != (b[1] > y) && x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0];
    ring.iter().zip(before).filter(crosses).count() % 2 == 1
}
/// How far along a ray a box begins, by its middle, its axes and half of what it measures.
fn box_on(from: DVec3, ray: DVec3, middle: DVec3, axes: [DVec3; 3], half: [f64; 3]) -> Option<f64> {
    let (mut near, mut far) = (0f64, f64::INFINITY);
    for (axis, half) in axes.into_iter().zip(half) {
        let (at, by) = ((from - middle).dot(axis), ray.dot(axis));
        if by.abs() < 1e-9 {
            if at.abs() > half {
                return None;
            }
            continue;
        }
        let [a, b] = [(-half - at) / by, (half - at) / by];
        (near, far) = (near.max(a.min(b)), far.min(a.max(b)));
    }
    (near <= far).then_some(near)
}

impl Viewer {
    /// The coach of the train one gets on, or else the platforms and the place on a floor. What is over what is shown is not
    /// there.
    pub fn tap(&self, at: DVec2) -> Option<Value> {
        let (scene, (to, size)) = (self.scene.as_ref()?, self.seen?);
        let from = self.walk.view.eye;
        let on = to.inverse() * DVec4::new(at.x / size.x * 2. - 1., 1. - at.y / size.y * 2., 0.5, 1.);
        let ray = (on.truncate() / on.w - from).normalize();
        let [east, north] = scene.head.centre;
        let is_there = |p: DVec3| {
            let away = |c: &kante_station::architecture::viewer::camera::CutPiece| {
                let [a, b, p] = [DVec3::from(c.a), DVec3::from(c.b), p].map(|p| DVec2::new(p.x, p.z));
                let k = ((p - a).dot(b - a) / (b - a).length_squared().max(1e-9)).clamp(0., 1.);
                p.distance(a.lerp(b, k)) < c.r
            };
            p.y < self.walk.cut.top && (scene.eye || !self.chip.cut.pieces.iter().any(|c| p.y > c.y && away(c)))
        };
        let floors = scene.head.areas.iter().filter_map(|a| {
            let high = scene.height(a.level) * scene.stretch;
            let far = (high - from.y) / ray.y;
            let p = from + ray * far;
            let xy = [p.x + east, north - p.z];
            let is_on = far > 0. && far.is_finite() && a.kind != "other" && is_in(&a.ring, xy);
            (is_on && !a.holes.iter().any(|h| is_in(h, xy)) && is_there(p)).then_some((far, a, xy))
        });
        let floors: Vec<_> = floors.collect();
        let nearest = |is_platform: bool| {
            let of = floors.iter().filter(|(_, a, _)| !is_platform || a.kind == "platform" && !a.refs.is_empty());
            of.min_by(|a, b| a.0.total_cmp(&b.0))
        };
        let (place, platform) = (nearest(false), nearest(true));

        let boards = self.trains.iter().filter(|v| v.role == Role::Board && !v.usual);
        let cars = boards.flat_map(|v| v.layout.cars.iter().filter(|c| c.coach.is_some()).map(move |c| (v, c)));
        let coach = cars.filter_map(|(v, c)| {
            let z = scene.height(v.layout.level);
            let [a, b] = [c.a, c.b].map(|p| scene.at(p, z, HIGH / 2.));
            let along = (b - a).try_normalize()?;
            let axes = [along, DVec3::Y, along.cross(DVec3::Y)];
            let far = box_on(from, ray, (a + b) / 2., axes, [a.distance(b) / 2., HIGH / 2., HALF])?;
            is_there(from + ray * far).then_some((far, c.idx))
        });
        let coach = coach.min_by(|a, b| a.0.total_cmp(&b.0));
        if let Some((_, idx)) = coach.filter(|c| platform.is_none_or(|p| c.0 <= p.0 + 0.5)) {
            return Some(json!({"coach": idx}));
        }
        let (_, area, xy) = place?;
        Some(json!({"at": xy, "level": area.level, "platforms": platform.map_or(&[][..], |p| &p.1.refs)}))
    }
}
