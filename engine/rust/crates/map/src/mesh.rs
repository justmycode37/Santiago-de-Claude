//! Areas and lines as triangles. A line's width is not in them: its corners know which way they go out, and the shader
//! takes them as far as the look of this frame says.
use crate::style::{Corners, Ends};
use crate::tile::Spot;

/// A corner as the graphics chip gets it (shaders/map.slang, `GroundVertex`).
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    pub place: [i16; 2],
    /// Half widths, `FARTHEST` of them to 1.
    out: [i16; 2],
    across: [i16; 2],
    pub look: u16,
    /// Units of the tile along the line; `AREA` for an area.
    along: u16,
}
const FARTHEST: f32 = 4.;
const AREA: u16 = u16::MAX;
/// The shader has the count from one end of a line in 16 bits: a longer one begins anew.
const LONGEST: f32 = 60_000.;

#[derive(Default)]
pub struct Mesh {
    pub vertices: Vec<Vertex>,
    pub indices: Vec<u32>,
    cutter: Cutter,
}
#[derive(Default)]
struct Cutter(earcut::Earcut<f32>, Vec<u32>);

fn unit(v: f32) -> i16 {
    v.round().clamp(-32768., 32767.) as i16
}
fn share(v: f32) -> i16 {
    (v / FARTHEST * 32767.).round().clamp(-32767., 32767.) as i16
}
fn add(a: Spot, b: Spot) -> Spot {
    [a[0] + b[0], a[1] + b[1]]
}
fn times(a: Spot, s: f32) -> Spot {
    [a[0] * s, a[1] * s]
}
fn dot(a: Spot, b: Spot) -> f32 {
    a[0] * b[0] + a[1] * b[1]
}

/// Twice the area; above 0 where the ring goes round as the outer ones of a tile do.
fn area(ring: &[Spot]) -> f32 {
    let Some(&last) = ring.last() else { return 0. };
    let mut out = 0.;
    let mut a = last;
    for &b in ring {
        out += (a[0] - b[0]) * (a[1] + b[1]);
        a = b;
    }
    out
}

impl Mesh {
    pub fn area(&mut self, rings: &[Vec<Spot>], look: u16) {
        let rings: Vec<_> = rings.iter().map(|r| (area(r), r)).filter(|(a, r)| *a != 0. && r.len() > 2).collect();
        let Some(outer) = rings.first().map(|(a, _)| a.signum()) else { return };
        for part in rings.chunk_by(|_, (next, _)| next.signum() != outer) {
            let first = self.vertices.len() as u32;
            let mut holes: Vec<u32> = vec![];
            let mut points = vec![];
            for (i, (_, ring)) in part.iter().enumerate() {
                if i > 0 {
                    holes.push(points.len() as u32);
                }
                points.extend_from_slice(ring);
            }
            let Cutter(cutter, corners) = &mut self.cutter;
            corners.clear();
            cutter.earcut(points.iter().copied(), &holes, corners);
            self.indices.extend(corners.iter().map(|i| first + i));
            self.vertices.extend(points.iter().map(|p| Vertex {
                place: [unit(p[0]), unit(p[1])],
                out: [0; 2],
                across: [0; 2],
                look,
                along: AREA,
            }));
        }
    }

    /// A round dot, as wide as its look says a line is.
    pub fn dot(&mut self, at: Spot, look: u16) {
        let mut pen = Pen { mesh: self, look, along: 0., last: None };
        for way in [[1., 0.], [-1., 0.]] {
            pen.end(at, way, [0., 1.], Ends::Round);
        }
    }

    pub fn line(&mut self, points: &[Spot], closed: bool, ends: Ends, corners: Corners, look: u16) {
        let mut line: Vec<Spot> = Vec::with_capacity(points.len());
        for &p in points {
            if line.last() != Some(&p) {
                line.push(p);
            }
        }
        if closed {
            while line.len() > 1 && line.first() == line.last() {
                line.pop();
            }
        }
        if line.len() < 2 + usize::from(closed) {
            return;
        }
        let n = line.len();
        let count = if closed { n } else { n - 1 };
        // Which way each piece goes, and its right hand.
        let ways: Vec<(Spot, f32)> = (0..count)
            .map(|i| {
                let (a, b) = (line[i], line[(i + 1) % n]);
                let d = [b[0] - a[0], b[1] - a[1]];
                let long = dot(d, d).sqrt();
                (times(d, 1. / long), long)
            })
            .collect();
        let right = |i: usize| [-ways[i].0[1], ways[i].0[0]];
        let mut pen = Pen { mesh: self, look, along: 0., last: None };

        // How the corner between two pieces is made: both share it, or each has an end of its own and a wedge between.
        let shared = |a: Spot, b: Spot| {
            let sum = add(a, b);
            let long = dot(sum, sum).sqrt();
            if long < 1e-3 {
                return None;
            }
            let middle = times(sum, 1. / long);
            let miter = 1. / dot(middle, b);
            let most = if corners == Corners::Miter { 2. } else { 1.05 };
            (miter <= most).then(|| times(middle, miter))
        };
        if closed {
            match shared(right(count - 1), right(0)) {
                Some(out) => pen.pair(line[0], out),
                None => pen.pair(line[0], right(0)),
            }
        } else {
            pen.end(line[0], times(ways[0].0, -1.), right(0), ends);
            pen.pair(line[0], right(0));
        }
        for i in 0..count {
            pen.along += ways[i].1;
            let at = line[(i + 1) % n];
            if !closed && i + 1 == count {
                pen.pair(at, right(i));
                pen.end(at, ways[i].0, right(i), ends);
                break;
            }
            let next = (i + 1) % count;
            match shared(right(i), right(next)) {
                Some(out) => {
                    pen.pair(at, out);
                    if pen.along > LONGEST {
                        pen.along = 0.;
                        pen.last = None;
                        pen.pair(at, out);
                    }
                }
                None => {
                    pen.pair(at, right(i));
                    pen.wedge(at, right(i), right(next), corners);
                    pen.last = None;
                    if i + 1 < count {
                        pen.pair(at, right(next));
                    }
                }
            }
        }
    }
}

struct Pen<'a> {
    mesh: &'a mut Mesh,
    look: u16,
    along: f32,
    /// The two corners the next piece goes on from.
    last: Option<u32>,
}

impl Pen<'_> {
    fn corner(&mut self, at: Spot, out: Spot, across: Spot) -> u32 {
        self.mesh.vertices.push(Vertex {
            place: [unit(at[0]), unit(at[1])],
            out: out.map(share),
            across: across.map(share),
            look: self.look,
            along: self.along.clamp(0., f32::from(AREA - 1)) as u16,
        });
        self.mesh.vertices.len() as u32 - 1
    }
    /// Both sides of the line at a point of it, and the piece from the last ones to here.
    fn pair(&mut self, at: Spot, out: Spot) {
        let a = self.corner(at, out, [0., 1.]);
        let b = self.corner(at, times(out, -1.), [0., -1.]);
        if let Some(last) = self.last {
            self.mesh.indices.extend([last, last + 1, a, a, last + 1, b]);
        }
        self.last = Some(a);
    }
    fn end(&mut self, at: Spot, way: Spot, right: Spot, ends: Ends) {
        // (how far out along the line counts for a round end alone)
        let far = match ends {
            Ends::Butt => return,
            Ends::Round => 1.,
            Ends::Square => 0.,
        };
        let left = times(right, -1.);
        let a = self.corner(at, right, [0., 1.]);
        let b = self.corner(at, left, [0., -1.]);
        let c = self.corner(at, add(right, way), [far, 1.]);
        let d = self.corner(at, add(left, way), [far, -1.]);
        self.mesh.indices.extend([a, b, c, c, b, d]);
    }
    /// What is missing on the outer side of a sharp corner.
    fn wedge(&mut self, at: Spot, from: Spot, to: Spot, corners: Corners) {
        // Turning right, the left side is the outer one.
        let turn = from[0] * to[1] - from[1] * to[0];
        let side = if turn > 0. { -1. } else { 1. };
        let (from, to) = (times(from, side), times(to, side));
        let middle = self.corner(at, [0.; 2], [0.; 2]);
        if corners != Corners::Round {
            let a = self.corner(at, from, [0., 1.]);
            let b = self.corner(at, to, [0., 1.]);
            self.mesh.indices.extend([middle, a, b]);
            return;
        }
        let angle = dot(from, to).clamp(-1., 1.).acos() * if side < 0. { 1. } else { -1. };
        let steps = (angle.abs() / std::f32::consts::FRAC_PI_4).ceil().max(1.);
        let step = angle / steps;
        // (corners that much further out: between two of them the round edge still lies inside)
        let far = 1. / (step / 2.).cos();
        let mut last = None;
        for i in 0..=steps as u32 {
            let (sin, cos) = (step * i as f32).sin_cos();
            let out = times([from[0] * cos - from[1] * sin, from[0] * sin + from[1] * cos], far);
            let corner = self.corner(at, out, out);
            if let Some(last) = last {
                self.mesh.indices.extend([middle, last, corner]);
            }
            last = Some(corner);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The area its triangles cover, where a line is `wide` units wide.
    fn covered(m: &Mesh, wide: f32) -> f32 {
        let at = |i: u32| {
            let v = m.vertices[i as usize];
            let out = v.out.map(|o| f32::from(o) / 32767. * FARTHEST * wide / 2.);
            [f32::from(v.place[0]) + out[0], f32::from(v.place[1]) + out[1]]
        };
        m.indices
            .as_chunks::<3>()
            .0
            .iter()
            .map(|t| {
                let [a, b, c] = [at(t[0]), at(t[1]), at(t[2])];
                ((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])).abs() / 2.
            })
            .sum()
    }

    #[test]
    fn an_area_with_a_hole() {
        let mut m = Mesh::default();
        let outer = vec![[0., 0.], [100., 0.], [100., 100.], [0., 100.]];
        let hole = vec![[10., 10.], [10., 20.], [20., 20.], [20., 10.]];
        let other = vec![[200., 0.], [210., 0.], [210., 10.], [200., 10.]];
        m.area(&[outer, hole, other], 3);
        assert_eq!(covered(&m, 0.), 10_000. - 100. + 100.);
        assert!(m.vertices.iter().all(|v| v.look == 3 && v.along == AREA));
    }

    #[test]
    fn a_straight_line_and_its_ends() {
        for (ends, more) in [(Ends::Butt, 0.), (Ends::Square, 100.), (Ends::Round, 100.)] {
            let mut m = Mesh::default();
            m.line(&[[0., 0.], [50., 0.], [50., 0.], [100., 0.]], false, ends, Corners::Miter, 0);
            assert!((covered(&m, 10.) - 1000. - more).abs() < 1., "{ends:?}");
        }
    }

    #[test]
    fn corners_leave_no_gap_and_no_spike() {
        // A right angle: the outer corner is there with a miter and cut off with a bevel.
        let corner = [[0., 0.], [100., 0.], [100., 100.]];
        let mut m = Mesh::default();
        m.line(&corner, false, Ends::Butt, Corners::Miter, 0);
        assert!((covered(&m, 10.) - 2000.).abs() < 1.);
        let mut bevel = Mesh::default();
        bevel.line(&corner, false, Ends::Butt, Corners::Bevel, 0);
        assert!((covered(&bevel, 10.) - 2012.5).abs() < 1.);
        // Straight back again: no corner goes further out than the line is wide.
        let mut back = Mesh::default();
        back.line(&[[0., 0.], [100., 0.], [0., 1.]], false, Ends::Butt, Corners::Miter, 0);
        assert!(back.vertices.iter().all(|v| dot(v.out.map(f32::from), v.out.map(f32::from)).sqrt() < 32767. / 1.9));
    }

    #[test]
    fn a_ring_closes() {
        let mut m = Mesh::default();
        let ring = [[0., 0.], [100., 0.], [100., 100.], [0., 100.], [0., 0.]];
        m.line(&ring, true, Ends::Round, Corners::Miter, 0);
        assert!((covered(&m, 10.) - 4000.).abs() < 1.);
    }
}
