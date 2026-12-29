//! #785. Native layout for the Bern experiment. Only the benchmark build links this.
//! Keep original point IDs (including closing vertices) for MeshData.area. The Swift
//! triangulator visits the first CCW vertex first and resumes at the bridge itself.
#[allow(dead_code)]
#[path = "triangles.rs"]
mod triangles;
use std::ffi::c_void;
use triangles::{bridge, ear, turn, Point};

type V = [f32; 4]; // SIMD3<Float> has 16-byte stride too
type Ring = Vec<Point>;

fn ccw(r: &[Point]) -> bool {
    r.iter().zip(r.iter().cycle().skip(1)).map(|(a, b)| a[0] * b[1] - b[0] * a[1]).sum::<f64>() > 0.
}

fn faces(rings: &[Ring]) -> Vec<[u32; 3]> {
    let mut offset = 0;
    let mut lists = rings.iter().enumerate().map(|(n, r)| {
        let mut ids: Vec<_> = (offset..offset + r.len() as u32).collect();
        offset += r.len() as u32;
        if ccw(r) != (n == 0) {
            ids.reverse();
        }
        let base = offset - r.len() as u32;
        let point = |i: u32| r[(i - base) as usize];
        let close = |a: Point, b: Point| (a[0] - b[0]).abs() + (a[1] - b[1]).abs() < 1e-6;
        ids.dedup_by(|a, b| close(point(*a), point(*b)));
        if close(point(ids[0]), point(*ids.last().unwrap())) {
            ids.pop();
        }
        assert!(ids.len() >= 3);
        let mut pts: Ring = ids.iter().map(|&id| point(id)).collect();
        if n != 0 {
            let left = (0..pts.len()).min_by(|&a, &b| pts[a].partial_cmp(&pts[b]).unwrap()).unwrap();
            pts.rotate_left(left);
            ids.rotate_left(left);
        }
        (pts, ids)
    });
    let (mut r, mut ids) = lists.next().unwrap();
    let mut holes: Vec<_> = lists.collect();
    holes.sort_by(|a, b| a.0[0][0].total_cmp(&b.0[0][0]));
    for (mut h, mut keys) in holes {
        let at = bridge(&r, h[0]);
        r.rotate_left(at);
        ids.rotate_left(at);
        h.extend([h[0], r[0]]);
        keys.extend([keys[0], ids[0]]);
        r.splice(1..1, h);
        ids.splice(1..1, keys);
    }
    let mut out = Vec::with_capacity(r.len() - 2);
    let mut i = 0;
    let mut skipped = 0;
    while r.len() > 2 {
        let prev = (i + r.len() - 1) % r.len();
        let next = (i + 1) % r.len();
        let flat = turn(r[prev], r[i], r[next]).abs() < 1e-12;
        if flat || ear(&r, i, true) {
            if !flat {
                out.push([ids[prev], ids[i], ids[next]]);
            }
            r.remove(i);
            ids.remove(i);
            i = (i + 1) % r.len();
            skipped = 0;
        } else {
            i = next;
            skipped += 1;
            assert!(skipped < r.len(), "invalid Bern ring");
        }
    }
    out
}

#[derive(Default)]
struct Mesh {
    positions: Vec<V>,
    normals: Vec<V>,
    colours: Vec<V>,
    extra: Vec<[f32; 2]>,
    uv: Vec<[f32; 2]>,
    indices: Vec<u32>,
}
impl Mesh {
    fn point(&mut self, p: V, n: V, c: V, solid: bool) {
        self.positions.push(p);
        self.normals.push(n);
        self.colours.push(c);
        self.extra.push([p[1], if solid { 1. } else { 0. }]);
        self.uv.push([0.; 2]);
    }
    fn line(&mut self, a: V, b: V, c: V) {
        let i = self.positions.len() as u32;
        for p in [a, b] {
            self.point(p, [0., 1., 0., 0.], c, false);
        }
        self.indices.extend([i, i + 1]);
    }
}

#[derive(Default)]
struct World {
    body: Mesh,
    lines: Mesh,
}

fn direction(a: V, b: V) -> [f32; 2] {
    let x = b[0] - a[0];
    let z = b[2] - a[2];
    let l = x.hypot(z);
    if l < 1e-6 {
        [0.; 2]
    } else {
        [x / l, z / l]
    }
}

impl World {
    fn prism(&mut self, rings: &[Ring], base: f32, height: f32, top: V, side: V, line: V) {
        let flat: Vec<Ring> = rings.iter().map(|r| r.iter().map(|p| p.map(|x| x as f32 as f64)).collect()).collect();
        let triangles = faces(&flat);
        let vertex = |p: Point, y| [p[0] as f32, y, -(p[1] as f32), 0.];
        let high = base + height;
        for (y, n, c) in [(high, 1., top), (base, -1., side)] {
            let start = self.body.positions.len() as u32;
            for &p in flat.iter().flatten() {
                self.body.point(vertex(p, y), [0., n, 0., 0.], c, true);
            }
            for &[a, b, c] in &triangles {
                let tri = if n > 0. { [a, b, c] } else { [a, c, b] };
                self.body.indices.extend(tri.map(|i| start + i));
            }
        }
        for (hole, ring) in rings.iter().enumerate() {
            let forward = ccw(ring) == (hole == 0);
            let len = ring.len();
            let at = |i: usize| ring[if forward { i % len } else { len - 1 - i % len }];
            for i in 0..len {
                let a = vertex(at(i), base);
                let b = vertex(at(i + 1), base);
                let c = vertex(at(i + 1), high);
                let d = vertex(at(i), high);
                let (dx, dz) = (b[0] - a[0], b[2] - a[2]);
                let x = -dz * (high - base) * 2.;
                // MeshData.quad adds two SIMD cross products. The first fuses
                // dz*dx with the rounded -dx*dz, visible on long, thin walls.
                let y = dz.mul_add(dx, -dx * dz);
                let z = dx * (high - base) * 2.;
                let length = (x * x + y * y + z * z).sqrt();
                if length >= 1e-9 {
                    let start = self.body.positions.len() as u32;
                    let normal = [x / length, y / length, z / length, 0.];
                    for p in [a, b, c, d] {
                        self.body.point(p, normal, side, true);
                    }
                    self.body.indices.extend([0, 1, 2, 0, 2, 3].map(|i| i + start));
                }
                // Swift emits lines even at repeated closing points.
                self.lines.line(d, c, line);
                let [dx, dz] = direction(a, b);
                let [ex, ez] = direction(b, vertex(at(i + 2), base));
                if dx * ex + dz * ez < 0.766 {
                    self.lines.line(b, c, line);
                }
            }
        }
    }
}

// Same decoded inputs as StationWorld.make. There are no triangles or precomputed colours per
// feature in the input. This is deliberately bounded to Bern's complete or lower-floor slice.
fn build(input: &[f64]) -> Option<World> {
    if !input.iter().all(|v| v.is_finite()) {
        return None;
    }
    let mut data = input.iter().copied();
    let mut read = || data.next().unwrap();
    let [cx, cy, stretch] = std::array::from_fn(|_| read());
    let [top, deep, room, mut line]: [V; 4] = std::array::from_fn(|_| std::array::from_fn(|_| read() as f32));
    line[3] = 0.35;
    if read() != 8. {
        return None;
    }
    let levels: [f64; 8] = std::array::from_fn(|_| read());
    let street = levels.iter().position(|&v| v == 0.)?;
    let mut world = World::default();
    let count = read() as usize;
    if !(1..=122).contains(&count) {
        return None;
    }
    for _ in 0..count {
        let kind = read();
        let level = read();
        let z = (read() * stretch) as f32;
        let height = read().min(1.6) as f32;
        let n = read() as usize;
        if !(1..=20).contains(&n) {
            return None;
        }
        let mut rings = Vec::with_capacity(n);
        for _ in 0..n {
            let m = read() as usize;
            if !(3..=256).contains(&m) {
                return None;
            }
            let ring: Ring = (0..m).map(|_| [read(), read()]).collect();
            rings.push(ring);
        }
        let (base, h, colour, dim) = if kind == 0. {
            let i = levels.iter().position(|&v| v == level)?;
            let t = street.saturating_sub(i) as f32 / street.max(1) as f32;
            (z - 0.4, 0.4, std::array::from_fn(|k| top[k] + (deep[k] - top[k]) * t), 0.62)
        } else if kind == 1. {
            (z + 0.02, height, room, 0.85)
        } else {
            return None;
        };
        let mut side = colour;
        for v in &mut side[..3] {
            *v *= dim;
        }
        // Winding of side walls is evaluated in the original coordinate system in Swift.
        for r in &mut rings {
            let winding = ccw(r);
            for p in r.iter_mut() {
                p[0] -= cx;
                p[1] -= cy;
            }
            assert_eq!(winding, ccw(r));
        }
        world.prism(&rings, base, h, colour, side, line);
    }
    data.next().is_none().then_some(world)
}

#[repr(C)]
pub struct View {
    vertices: usize,
    indices: usize,
    positions: *const c_void,
    normals: *const c_void,
    colours: *const c_void,
    extra: *const c_void,
    uv: *const c_void,
    elements: *const c_void,
}
impl Mesh {
    fn view(&self) -> View {
        View {
            vertices: self.positions.len(),
            indices: self.indices.len(),
            positions: self.positions.as_ptr().cast(),
            normals: self.normals.as_ptr().cast(),
            colours: self.colours.as_ptr().cast(),
            extra: self.extra.as_ptr().cast(),
            uv: self.uv.as_ptr().cast(),
            elements: self.indices.as_ptr().cast(),
        }
    }
}

/// # Safety
/// len must be writable. The returned file is static and read-only.
#[no_mangle]
pub unsafe extern "C" fn kante_bern_fixture(solid: bool, len: *mut usize) -> *const u8 {
    let file: &[u8] = if solid {
        include_bytes!("../../../data/stations3d/bern.solid.js")
    } else {
        include_bytes!("../../../data/stations3d/bern.js")
    };
    unsafe {
        len.write(file.len());
    }
    file.as_ptr()
}

/// # Safety
/// input must name len doubles and both views must be writable. Their fields
/// are borrowed until the caller releases the returned owner exactly once.
#[no_mangle]
pub unsafe extern "C" fn kante_bern_build(
    input: *const f64,
    len: usize,
    body: *mut View,
    lines: *mut View,
) -> *mut c_void {
    if input.is_null() || body.is_null() || lines.is_null() || !(32..=8192).contains(&len) {
        return std::ptr::null_mut();
    }
    let input = unsafe { std::slice::from_raw_parts(input, len) };
    let Ok(Some(world)) = std::panic::catch_unwind(|| build(input)) else {
        return std::ptr::null_mut();
    };
    let owner = Box::new(world);
    unsafe {
        body.write(owner.body.view());
        lines.write(owner.lines.view());
    }
    Box::into_raw(owner).cast()
}

/// # Safety
/// owner must come from a successful kante_bern_build and be released only once.
#[no_mangle]
pub unsafe extern "C" fn kante_bern_free(owner: *mut c_void) {
    unsafe {
        drop(Box::from_raw(owner.cast::<World>()));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::MaybeUninit;

    #[test]
    fn long_diagonal_matches_the_simd_normal_on_berns_lowest_slab() {
        let mut w = World::default();
        let ring = vec![[215.925, 48.775], [139.915, 128.065], [139.915, 48.775]];
        w.prism(&[ring], -19.1, 0.4, [0.; 4], [0.; 4], [0.; 4]);
        // Two triangle faces precede the first wall.
        let y = w.body.normals[6][1];
        assert!((y + 2.7366348e-6).abs() <= 1e-6, "{y}");
    }

    #[test]
    fn closed_rings_keep_their_ids_and_hole() {
        let rings = [
            vec![[0., 0.], [4., 0.], [4., 4.], [0., 4.], [0., 0.]],
            vec![[1., 1.], [3., 1.], [3., 3.], [1., 3.], [1., 1.]],
        ];
        let flat: Vec<_> = rings.iter().flatten().collect();
        let triangles = faces(&rings);
        assert_eq!(triangles.len(), 8);
        let mut area = 0.;
        for tri in triangles {
            let [a, b, c] = tri.map(|i| *flat[i as usize]);
            assert!(turn(a, b, c) > 0.);
            area += turn(a, b, c) * 0.5;
        }
        assert_eq!(area, 12.);
    }

    #[test]
    fn buffers_last_until_free_and_bad_input_returns_no_owner() {
        let mut input = vec![0.; 19];
        input[2] = 2.2;
        input
            .extend([8., -2., -1., 0., 1., 2., 3., 4., 5., 1., 0., 0., 0., 0., 1., 4., 0., 0., 1., 0., 0., 1., 0., 0.]);
        let (mut body, mut lines) = (MaybeUninit::uninit(), MaybeUninit::uninit());
        unsafe {
            let owner = kante_bern_build(input.as_ptr(), input.len(), body.as_mut_ptr(), lines.as_mut_ptr());
            assert!(!owner.is_null());
            let mesh = body.assume_init_ref();
            assert_eq!((mesh.vertices, mesh.indices), (20, 24));
            assert_eq!(mesh.positions.cast::<V>().read(), [0.; 4]);
            assert_eq!(lines.assume_init_ref().vertices, 16);
            input[0] = f64::NAN;
            assert!(kante_bern_build(input.as_ptr(), input.len(), body.as_mut_ptr(), lines.as_mut_ptr()).is_null());
            kante_bern_free(owner);
        }
    }
}
