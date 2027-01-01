//! The forms of trees, as if of clay: four plump crowns of two or three lumps on a short trunk, two rounded cones, two bushes.
//! Smooth all over: each point's way up is the surface's own, not that of its triangles. All forms of one fineness have the
//! same triangles and only their points differ, so the trees of a square, of all kinds, are drawn at once.
use glam::{Vec2, Vec3};
use std::f32::consts::{PI, TAU};
use std::ops::Range;

pub const LEAFY: Range<usize> = 0..4;
pub const FIRS: Range<usize> = 4..6;
pub const BUSHES: Range<usize> = 6..8;
pub const FORMS: usize = 8;

/// A fir in widths of its crown (its half): its height, how high the middle of its lower ball is, and the size of both balls.
const HIGH: f32 = 4.2;
const LOW: f32 = 0.42;
const CONE: [[f32; 2]; 2] = [[1., 0.27], [0.92, 0.35]];
/// How far a crown reaches at most, in its widths.
pub const BULGE: f32 = 1.2;

/// Sides round the crown; its rings, degrees from its foot (0) to its tip (180); sides of the trunk.
pub struct Fineness {
    sides: usize,
    rings: &'static [f32],
    trunk: usize,
}
/// From near to far. The uppermost ring is close to the tip, or few triangles would make a point of it.
pub const FINENESSES: [Fineness; 3] = [
    Fineness { sides: 16, rings: &[26., 52., 78., 105., 131., 157.], trunk: 6 },
    Fineness { sides: 12, rings: &[38., 76., 116., 152.], trunk: 5 },
    Fineness { sides: 10, rings: &[52., 97., 148.], trunk: 3 },
];

#[derive(Clone, Copy, Debug)]
pub struct Point {
    /// To the east and north in widths of the crown (its half), and up in heights of the tree, from the ground.
    pub at: Vec3,
    pub up: Vec3,
    pub is_trunk: bool,
}
pub struct Mesh {
    /// One form after the other.
    pub points: Vec<Point>,
    /// So many each form has.
    pub each: usize,
    pub triangles: Vec<u16>,
}

impl Fineness {
    /// Of one form.
    pub fn points(&self) -> usize {
        self.sides * self.rings.len() + 2 + self.trunk * 2
    }
    pub fn mesh(&self) -> Mesh {
        let Self { sides, rings, trunk } = *self;
        let mut points = vec![];
        let point = |at, up, is_trunk| Point { at, up, is_trunk };
        for f in 0..FORMS {
            points.push(point(crown(f, 0., 0.), -Vec3::Z, false));
            for (r, t) in rings.iter().map(|d| d.to_radians()).enumerate() {
                for s in 0..sides {
                    // (each ring is turned by half a side)
                    let a = (s as f32 + ((r + 1) % 2) as f32 * 0.5) / sides as f32 * TAU;
                    let d = 0.01;
                    let round = crown(f, t, a + d) - crown(f, t, a - d);
                    let up = round.cross(crown(f, t + d, a) - crown(f, t - d, a)).normalize();
                    points.push(point(crown(f, t, a), up, false));
                }
            }
            points.push(point(crown(f, PI, 0.), Vec3::Z, false));
            // (short and thick, wider at its foot and sunk into the ground; the others have theirs inside)
            let (has, foot) = if LEAFY.contains(&f) { (1., -0.08) } else { (0., 0.3) };
            for s in 0..trunk {
                let side = Vec2::from_angle(s as f32 / trunk as f32 * TAU);
                points.push(point((side * 0.23 * has).extend(foot), side.extend(0.), true));
                points.push(point((side * 0.15 * has).extend(0.3), side.extend(0.), true));
            }
        }
        let point = |r: usize, s: usize| 1 + (r - 1) * sides + s % sides;
        let (last, tip) = (rings.len(), 1 + rings.len() * sides);
        let mut triangles = vec![];
        for s in 0..sides {
            triangles.push([0, point(1, s + 1), point(1, s)]);
            for r in 1..last {
                let k = r % 2;
                triangles.push([point(r, s), point(r, s + 1), point(r + 1, s + k)]);
                triangles.push([point(r, s + 1), point(r + 1, s + 1 + k), point(r + 1, s + k)]);
            }
            triangles.push([point(last, s), point(last, s + 1), tip]);
        }
        for s in 0..trunk {
            let [a, b] = [s, (s + 1) % trunk].map(|s| tip + 1 + s * 2);
            triangles.extend([[a, b, a + 1], [b, b + 1, a + 1]]);
        }
        let triangles = triangles.into_iter().flatten().map(|i| i as u16).collect();
        Mesh { each: points.len() / FORMS, points, triangles }
    }
}

/// The surface of a crown.
/// - `t`: 0 its foot … π its tip. `a`: round it
fn crown(form: usize, t: f32, a: f32) -> Vec3 {
    let round = Vec2::from_angle(a);
    let d = (round * t.sin()).extend(-t.cos());
    if FIRS.contains(&form) {
        // A rounded cone: what a large ball near the ground and a small one at the tip have between them. Few points are
        // enough, for each lies where the surface looks its way.
        let [foot, tip] = CONE[form - FIRS.start];
        let is_tip = d.z > (foot - tip) / (HIGH - tip - LOW);
        let ball = if is_tip { tip } else { foot };
        let wide = t.sin() * ball * (1. + 0.035 * (2. * a + form as f32).sin());
        let up = if is_tip {
            1. - (1. - d.z) * ball / HIGH
        } else {
            (LOW + d.z * ball * if d.z < 0. { 0.5 } else { 1. }) / HIGH
        };
        return (round * wide).extend(up);
    }
    if BUSHES.contains(&form) {
        let bump = if form == 6 { 0.07 } else { 0.05 };
        let r = t.sin() * (1. + bump * ((form - 4) as f32 * a + 1.).sin() * t.sin());
        let up = if d.z < 0. { d.z * 0.12 } else { d.z * (1. - 0.06 * (3. * a).sin() * t.sin()) };
        return (round * r).extend(up);
    }
    // Lumps pressed into each other: as far as the furthest of them reaches, with a soft fold between two.
    let lumps: &[([f32; 3], f32)] = match form {
        0 => &[([0.; 3], 1.), ([0.30, 0.12, 0.42], 0.74), ([-0.34, -0.2, 0.16], 0.78)],
        1 => &[([0.; 3], 1.), ([-0.18, 0.3, 0.48], 0.72)],
        2 => &[([0.; 3], 0.98), ([0.40, -0.1, 0.05], 0.72), ([-0.16, 0.2, 0.5], 0.7)],
        _ => &[([0.; 3], 1.), ([0.1, -0.12, 0.4], 0.8)],
    };
    let reach = |(c, r): &([f32; 3], f32)| {
        let c = Vec3::from(*c);
        let b = d.dot(c);
        (b + (b * b - c.length_squared() + r * r).max(0.).sqrt()).powi(9)
    };
    // (heavier below than above)
    let low = 1. - 0.1 * d.z;
    let p = d * lumps.iter().map(reach).sum::<f32>().powf(1. / 9.) * Vec3::new(low, low, 1.) * 0.95;
    p.truncate().extend(0.25 + (p.z + 0.95) / (0.95 + 1.22) * 0.75)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustc_hash::FxHashMap;

    #[test]
    fn the_forms_are_whole_and_smooth() {
        for (n, fine) in FINENESSES.iter().enumerate() {
            let m = fine.mesh();
            let crown = 2 * fine.sides * fine.rings.len();
            assert_eq!(m.triangles.len(), (crown + 2 * fine.trunk) * 3);
            assert!(
                m.points.len() == m.each * FORMS
                    && m.each == fine.points()
                    && m.triangles.iter().all(|i| usize::from(*i) < m.each)
            );
            // (they are looked up in a block of the shader's, that has room for so many)
            assert!(m.points.len() <= 1024);
            let mut edges: FxHashMap<[u16; 2], u32> = FxHashMap::default();
            let triangles = &m.triangles.as_chunks::<3>().0[..crown];
            triangles.iter().for_each(|[a, b, c]| {
                [[*a, *b], [*b, *c], [*c, *a]].into_iter().for_each(|e| *edges.entry(e).or_default() += 1)
            });
            assert!(edges.iter().all(|([a, b], n)| *n == 1 && edges.get(&[*b, *a]) == Some(&1)));
            for (f, p) in m.points.chunks(m.each).enumerate() {
                let body = &p[..fine.sides * fine.rings.len() + 2];
                assert!(
                    body.iter().all(|p| (p.up.length() - 1.).abs() < 1e-3
                        && p.at.truncate().length() < BULGE
                        && (-0.15..1.08).contains(&p.at.z)),
                    "{n} {f}"
                );
                // (reaching as high and as wide as the tree is)
                let most = |of: fn(&Point) -> f32| body.iter().map(of).fold(0., f32::max);
                assert!(most(|p| p.at.z) > 0.9 && most(|p| p.at.truncate().length()) > 0.75, "{n} {f}");
                // Each triangle looks where its points' ways up do: outwards.
                for t in triangles {
                    let [a, b, c] = t.map(|i| p[usize::from(i)]);
                    assert!((b.at - a.at).cross(c.at - a.at).dot(a.up + b.up + c.up) > 0., "{n} {f} {t:?}");
                }
            }
        }
    }
}
