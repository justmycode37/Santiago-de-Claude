//! Ear clipping for Bern's closed rings. Based on Station3D/Model/View/Triangulation.swift.
//! Match the starting vertex and traversal of Three.js 0.170 so that even diagonals compare.
//! At most a few hundred points per slab here. Fail on a stuck ring instead of filling holes.
pub type Point = [f64; 2];

pub(super) fn turn([x, y]: Point, [u, v]: Point, [a, b]: Point) -> f64 {
    (u - x) * (b - v) - (v - y) * (a - u)
}

fn inside(p: Point, a: Point, b: Point, c: Point) -> bool {
    [a, b, c].into_iter().zip([b, c, a]).all(|([x, y], [u, v])| (x - p[0]) * (v - p[1]) >= (u - p[0]) * (y - p[1]))
}

fn neighbours(r: &[Point], i: usize) -> [Point; 3] {
    [r[(i + r.len() - 1) % r.len()], r[i], r[(i + 1) % r.len()]]
}

// Join at the visible corner immediately to the left of the hole.
pub(super) fn bridge(r: &[Point], h: Point) -> usize {
    let [x, y] = h;
    let mut left = f64::NEG_INFINITY;
    let mut hit = None;
    for i in 0..r.len() {
        let j = (i + 1) % r.len();
        let [ax, ay] = r[i];
        let [bx, by] = r[j];
        if ay >= y && y >= by && ay != by {
            let q = ax + (y - ay) * (bx - ax) / (by - ay);
            if q <= x && q > left {
                left = q;
                hit = Some(if ax < bx { i } else { j });
            }
        }
    }
    let start = hit.expect("hole outside slab");
    let m = r[start];
    let (a, c) = if y < m[1] { (h, [left, y]) } else { ([left, y], h) };
    let mut best = start;
    let mut slope = f64::INFINITY;
    for offset in 0..r.len() {
        let i = (start + offset) % r.len();
        let [prev, p, next] = neighbours(r, i);
        if p[0] < m[0] || p[0] >= x || !inside(p, a, m, c) {
            continue;
        }
        let visible = if turn(prev, p, next) > 0. {
            turn(p, h, next) <= 0. && turn(p, prev, h) <= 0.
        } else {
            turn(p, h, prev) > 0. || turn(p, next, h) > 0.
        };
        let angle = (y - p[1]).abs() / (x - p[0]);
        if visible && (angle < slope || (angle == slope && p[0] > r[best][0])) {
            best = i;
            slope = angle;
        }
    }
    best
}

pub(super) fn ear(r: &[Point], i: usize, skip_twins: bool) -> bool {
    let [a, b, c] = neighbours(r, i);
    if turn(a, b, c) <= 0. {
        return false;
    }
    let min_x = a[0].min(b[0]).min(c[0]);
    let max_x = a[0].max(b[0]).max(c[0]);
    let min_y = a[1].min(b[1]).min(c[1]);
    let max_y = a[1].max(b[1]).max(c[1]);
    for offset in 2..r.len() - 1 {
        let j = (i + offset) % r.len();
        let [x, y] = r[j];
        if skip_twins && [a, b, c].contains(&r[j]) {
            continue;
        }
        if x >= min_x && x <= max_x && y >= min_y && y <= max_y && inside(r[j], a, b, c) {
            let [u, v, w] = neighbours(r, j);
            if turn(u, v, w) <= 0. {
                return false;
            }
        }
    }
    true
}

pub fn caps(rings: &[Vec<Point>]) -> Vec<[Point; 3]> {
    // Extrusion uses clockwise outlines and counterclockwise holes. Clip in reverse.
    let mut r: Vec<_> = rings[0].iter().rev().copied().collect();
    let mut i = r.len() - 1;
    let mut holes: Vec<_> = rings[1..]
        .iter()
        .map(|hole| {
            let mut h: Vec<_> = hole.iter().rev().copied().collect();
            let left = (0..h.len()).min_by(|&a, &b| h[a].partial_cmp(&h[b]).unwrap()).unwrap();
            h.rotate_left(left);
            h
        })
        .collect();
    holes.sort_by(|a, b| a[0][0].total_cmp(&b[0][0]));
    for mut h in holes {
        r.rotate_left(i);
        let at = bridge(&r, h[0]);
        h.extend([h[0], r[at]]);
        i = at + 1;
        r.splice(i..i, h);
    }
    let mut faces = Vec::with_capacity(r.len() - 2);
    while r.len() > 2 {
        let end = i;
        while !ear(&r, i, false) {
            i = (i + 1) % r.len();
            assert_ne!(i, end, "could not triangulate Bern polygon");
        }
        faces.push(neighbours(&r, i));
        r.remove(i);
        i = (i + 1) % r.len();
    }
    faces
}
