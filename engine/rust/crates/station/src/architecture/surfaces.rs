//! Triangulate once with even/odd wells. Clip each convex fragment against each
//! connector independently, so overlapping openings never fill each other in.
use super::*;
use lyon_tessellation::{
    math::point, path::Path, BuffersBuilder, FillOptions, FillTessellator, FillVertex, VertexBuffers,
};

/// Packed XY triples (counterclockwise) and oriented, clipped edges for vertical fascias.
/// A contiguous float array keeps the JSON adapters from allocating a class per vertex.
#[derive(Serialize, Default)]
pub(super) struct Face {
    pub(super) triangles: Vec<f64>,
    pub(super) sides: Vec<f64>,
}

struct Cut {
    corners: [Point; 4],
    rect: [f64; 4],
}
impl Cut {
    fn new([x, y, u, v, r]: Hole) -> Self {
        let l = (u - x).hypot(v - y);
        let d = if l > 1e-6 { [(u - x) / l, (v - y) / l] } else { [1., 0.] };
        let n = [-d[1], d[0]];
        let a = add([x, y], d, -r * 0.5);
        let b = add([u, v], d, r * 0.5);
        let corners = [add(a, n, -r), add(b, n, -r), add(b, n, r), add(a, n, r)];
        Self { rect: bounds(&corners), corners }
    }
    fn touches(&self, [left, bottom, right, top]: [f64; 4]) -> bool {
        self.rect[0] <= right && self.rect[1] <= top && self.rect[2] >= left && self.rect[3] >= bottom
    }

    /// Keep each strip outside one half plane; only the inside fragment
    /// needs testing against the next plane. The final inside is the opening.
    fn subtract(&self, mut input: Line, result: &mut Vec<Line>) {
        if !self.touches(bounds(&input)) {
            result.push(input);
            return;
        }
        for [a, b] in edges(&self.corners) {
            let d = sub(b, a);
            let side = |p| cross(d, sub(p, a));
            let mut outside = Vec::new();
            let mut inside = Vec::new();
            for [p, q] in edges(&input) {
                let s = side(p);
                let t = side(q);
                if s < 0. {
                    outside.push(p)
                } else {
                    inside.push(p)
                }
                if (s < 0.) != (t < 0.) {
                    let hit = add(p, sub(q, p), s / (s - t));
                    inside.push(hit);
                    outside.push(hit);
                }
            }
            if outside.len() >= 3 {
                result.push(outside)
            }
            if inside.len() < 3 {
                break;
            }
            input = inside;
        }
    }

    fn interval(&self, a: Point, b: Point) -> Option<(f64, f64)> {
        if !self.touches(bounds(&[a, b])) {
            return None;
        }
        let (mut lo, mut hi) = (0f64, 1f64);
        for [p, q] in edges(&self.corners) {
            let d = sub(q, p);
            let s = cross(d, sub(a, p));
            let t = cross(d, sub(b, p));
            if s < 0. && t < 0. {
                return None;
            }
            if s < 0. {
                lo = lo.max(s / (s - t))
            }
            if t < 0. {
                hi = hi.min(s / (s - t))
            }
        }
        (hi > lo).then_some((lo, hi))
    }
}

impl Face {
    pub(super) fn new(rings: &[Line], holes: &[Hole], sides: bool) -> Self {
        let Some(outer) = rings.first().filter(|r| r.len() >= 3) else { return Self::default() };
        let bbox = bounds(outer);
        let cuts = holes.iter().copied().map(Cut::new).filter(|c| c.touches(bbox)).collect::<Vec<_>>();
        let mut path = Path::builder();
        let mut source = Vec::new();
        let mut face = Self::default();
        for (i, ring) in rings.iter().enumerate().filter(|(_, r)| r.len() >= 3) {
            let local = |p: Point| point(p[0] as f32, p[1] as f32);
            source.extend_from_slice(ring);
            let first = path.begin(local(ring[0]));
            debug_assert_eq!(first.to_usize(), source.len() - ring.len());
            for &p in &ring[1..] {
                path.line_to(local(p));
            }
            path.close();
            // A closed Lyon subpath repeats its first endpoint before the next ring.
            source.push(ring[0]);
            if !sides {
                continue;
            }
            let reverse = (edges(ring).map(|[a, b]| cross(a, b)).sum::<f64>() > 0.) != (i == 0);
            for [a, b] in edges(ring) {
                let (a, b) = if reverse { (b, a) } else { (a, b) };
                let d = sub(b, a);
                let mut gaps: Vec<_> = cuts.iter().filter_map(|cut| cut.interval(a, b)).collect();
                gaps.sort_by(|a, b| a.0.total_cmp(&b.0));
                let mut start = 0f64;
                for (s, t) in gaps.into_iter().chain([(1., 1.)]) {
                    if (s - start) * len(d) > 1e-5 {
                        for p in [add(a, d, start), add(a, d, s)] {
                            face.sides.extend(p)
                        }
                    }
                    start = start.max(t);
                }
            }
        }
        let mut mesh: VertexBuffers<Point, u32> = VertexBuffers::new();
        let mut tess = FillTessellator::new();
        // Preserve measured coordinates exactly. Only an intersection introduced by the
        // tessellator has no corresponding input point.
        let mut output = BuffersBuilder::new(&mut mesh, |v: FillVertex| {
            v.as_endpoint_id()
                .map_or_else(|| [v.position().x as f64, v.position().y as f64], |id| source[id.to_usize()])
        });
        let path = path.build();
        if tess.tessellate_with_ids(path.id_iter(), &path, None, &FillOptions::default(), &mut output).is_err() {
            return Self::default();
        }
        for t in mesh.indices.as_chunks::<3>().0 {
            let p = [mesh.vertices[t[0] as usize], mesh.vertices[t[1] as usize], mesh.vertices[t[2] as usize]];
            let box_ = bounds(&p);
            let mut relevant = cuts.iter().filter(|cut| cut.touches(box_)).peekable();
            if relevant.peek().is_none() {
                face.triangle(p[0], p[1], p[2]);
                continue;
            }
            let mut pieces = vec![p.to_vec()];
            let mut next = vec![];
            for cut in relevant {
                for piece in pieces.drain(..) {
                    cut.subtract(piece, &mut next)
                }
                std::mem::swap(&mut pieces, &mut next);
            }
            for piece in pieces {
                for edge in piece[1..].windows(2) {
                    face.triangle(piece[0], edge[0], edge[1])
                }
            }
        }
        face
    }

    fn triangle(&mut self, a: Point, b: Point, c: Point) {
        let area = cross(sub(b, a), sub(c, a));
        if area.abs() < 1e-9 {
            return;
        }
        for p in if area > 0. { [a, b, c] } else { [a, c, b] } {
            self.triangles.extend(p)
        }
    }
}
