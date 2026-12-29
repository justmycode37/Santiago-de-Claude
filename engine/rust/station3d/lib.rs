//! Standalone Bern overview experiment, built directly with rustc by the web comparison.
//! Trusted test data only. One Wasm instance owns its scratch space. Copy the returned
//! floats before calling again. No station data, camera or theme is cached across builds.
mod triangles;
use std::cell::RefCell;
use std::collections::HashMap;
use triangles::{caps, Point};

type V = [f32; 3];
type Colour = [f64; 3];

fn normal([a, b, c]: [V; 3]) -> Colour {
    let [x, y, z] = std::array::from_fn(|i| c[i] as f64 - b[i] as f64);
    let [u, v, w] = std::array::from_fn(|i| a[i] as f64 - b[i] as f64);
    let n = [y * w - z * v, z * u - x * w, x * v - y * u];
    let len = n.iter().map(|a| a * a).sum::<f64>().sqrt();
    if len == 0. {
        [0.; 3]
    } else {
        n.map(|x| x / len)
    }
}

#[derive(Default)]
struct Batch {
    pos: Vec<V>,
    normals: Vec<V>,
    uv: Vec<[f32; 2]>,
    colours: Vec<V>,
}

impl Batch {
    fn prism(&mut self, rings: &[Vec<Point>], base: f64, depth: f64, cap: Colour, side: Colour) {
        let faces = caps(rings);
        let first = self.pos.len();
        for height in [0., depth] {
            for mut face in faces.iter().copied() {
                if height == 0. {
                    face.reverse();
                }
                for [x, y] in face {
                    self.pos.push([x as f32, y as f32, height as f32]);
                    self.uv.push([x as f32, y as f32]);
                }
            }
        }
        for r in rings {
            for j in (0..r.len()).rev() {
                let (a, b) = (r[j], r[(j + r.len() - 1) % r.len()]);
                let u = usize::from((a[1] - b[1]).abs() >= (a[0] - b[0]).abs());
                for (p, z) in [(a, 0.), (b, 0.), (a, depth), (b, 0.), (b, depth), (a, depth)] {
                    self.pos.push([p[0] as f32, p[1] as f32, z as f32]);
                    self.uv.push([p[u] as f32, (1. - z) as f32]);
                }
            }
        }
        // Three computes flat normals on the float buffer before rotating from XY to XZ.
        for tri in self.pos[first..].chunks_exact_mut(3) {
            let [nx, ny, nz] = normal([tri[0], tri[1], tri[2]]).map(|x| x as f32);
            let colour = if nz.abs() > 0.5 { cap } else { side };
            for p in tri {
                *p = [p[0], (base + p[2] as f64) as f32, -p[1]];
                self.normals.push([nx, nz, -ny]);
                self.colours.push(colour.map(|x| x as f32));
            }
        }
    }

    // Like edgesOf, weld to 0.1 mm, emit creases in encounter order then open edges.
    fn outline(&self) -> Vec<V> {
        let mut seen = HashMap::<_, usize>::new();
        let mut pending: Vec<Option<([V; 2], Colour)>> = Vec::new();
        let mut lines = Vec::new();
        for tri in self.pos.chunks_exact(3) {
            let t = [tri[0], tri[1], tri[2]];
            let n = normal(t);
            let k = t.map(|p| p.map(|x| (x as f64 * 1e4 + 0.5).floor() as i32));
            if k[0] == k[1] || k[1] == k[2] || k[2] == k[0] {
                continue;
            }
            for i in 0..3 {
                let j = (i + 1) % 3;
                if let Some(&ix) = seen.get(&(k[j], k[i])) {
                    let slot = &mut pending[ix];
                    if let Some((_, m)) = slot.take() {
                        if n.iter().zip(m).map(|(x, y)| x * y).sum::<f64>() <= 40f64.to_radians().cos() {
                            lines.extend([t[i], t[j]]);
                        }
                        continue;
                    }
                }
                seen.entry((k[i], k[j])).or_insert_with(|| {
                    pending.push(Some(([t[i], t[j]], n)));
                    pending.len() - 1
                });
            }
        }
        for (line, _) in pending.into_iter().flatten() {
            lines.extend(line);
        }
        lines
    }

    fn write(&self, level: Option<i32>, out: &mut Vec<f32>) {
        let lines = self.outline();
        // A room batch spans levels. Only a slab batch gets a level tag on its mesh.
        out.extend([
            if level.is_some() { 1. } else { 0. },
            level.unwrap_or_default() as f32,
            self.pos.len() as f32,
            lines.len() as f32,
        ]);
        out.extend_from_slice(self.pos.as_flattened());
        out.extend_from_slice(self.normals.as_flattened());
        out.extend_from_slice(self.uv.as_flattened());
        out.extend_from_slice(self.colours.as_flattened());
        out.extend_from_slice(lines.as_flattened());
    }
}

fn mix(a: Colour, b: Colour, t: f64) -> Colour {
    std::array::from_fn(|i| a[i] + (b[i] - a[i]) * t)
}

fn build(input: &[f64], out: &mut Vec<f32>) {
    // Input is the adapter's bbox, stretch, seven linear colours, level IDs, and
    // closed features (level, elevation, kind, height, length-prefixed rings).
    let mut data = input.iter().copied();
    let mut read = || data.next().unwrap();
    let [x0, y0, x1, y1, stretch] = std::array::from_fn(|_| read());
    let [top, deep, room, shop, service, food, toilets]: [Colour; 7] =
        std::array::from_fn(|_| std::array::from_fn(|_| read()));
    let levels: Vec<_> = (0..read() as usize).map(|_| read()).collect();
    let street = levels.iter().position(|&l| l == 0.).unwrap();
    let mut batches: Vec<(Option<i32>, Batch)> = Vec::new();
    for _ in 0..read() as usize {
        let level = read();
        let z = read() * stretch;
        let kind = read() as usize;
        let height = read();
        let mut rings = Vec::new();
        for hole in 0..read() as usize {
            let mut points: Vec<_> =
                (0..read() as usize).map(|_| [read() - (x0 + x1) / 2., read() - (y0 + y1) / 2.]).collect();
            points.dedup();
            assert_eq!(points.first(), points.last());
            points.pop();
            let area: f64 =
                points.iter().zip(points.iter().cycle().skip(1)).map(|(a, b)| a[0] * b[1] - b[0] * a[1]).sum();
            if (area > 0.) == (hole == 0) {
                points[1..].reverse();
            }
            rings.push(points);
        }
        let tag = (kind == 0).then_some(level as i32);
        if batches.last().is_none_or(|b| b.0 != tag) {
            batches.push((tag, Batch::default()));
        }
        let batch = &mut batches.last_mut().unwrap().1;
        if kind == 0 {
            let i = levels.iter().position(|&l| l == level).unwrap();
            let c = mix(top, deep, street.saturating_sub(i) as f64 / street as f64);
            batch.prism(&rings, z - 0.4, 0.4, c, c.map(|x| x * 0.62));
        } else {
            let c = mix(room, [room, shop, service, food, toilets][kind - 1], 0.22);
            batch.prism(&rings, z + 0.02, height.min(1.6), c, c);
        }
    }
    assert!(data.next().is_none());
    out.clear();
    out.push(0.);
    for (level, batch) in batches {
        batch.write(level, out);
    }
    out[0] = out.len() as f32;
}

thread_local! {
    static INPUT: RefCell<Vec<f64>> = const { RefCell::new(Vec::new()) };
    static OUTPUT: RefCell<Vec<f32>> = const { RefCell::new(Vec::new()) };
}

#[no_mangle]
pub extern "C" fn reserve(n: usize) -> *mut f64 {
    INPUT.with_borrow_mut(|v| {
        v.resize(n, 0.);
        v.as_mut_ptr()
    })
}

#[no_mangle]
pub extern "C" fn geometry() -> *const f32 {
    INPUT.with_borrow(|input| {
        OUTPUT.with_borrow_mut(|out| {
            build(input, out);
            out.as_ptr()
        })
    })
}
