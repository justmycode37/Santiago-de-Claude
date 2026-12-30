use super::{Reader, Writer};

// A regular drape has one lowered copy of each border. Coordinates are
// Mercator metres, rows run south, and heights are supplied by the DEM cache.
fn size(input: &mut Reader) -> Option<usize> {
    input.count(253).filter(|&n| n > 0)
}
fn border(g: usize, edge: usize, i: usize) -> (usize, usize) {
    match edge {
        0 => (0, i),
        1 => (i, g),
        2 => (g, i),
        _ => (i, 0),
    }
}

pub(super) fn vertices(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let g = size(input)?;
    let n = g + 1;
    let [west, north, east, south] = input.doubles()?;
    let dx = (east - west) / g as f64;
    let dy = (north - south) / g as f64;
    if !(dx > 0. && dy > 0.) {
        return None;
    }
    let z: Vec<_> = (0..n * n).map(|_| input.finite()).collect::<Option<_>>()?;
    let hi = z.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    let lo = z.iter().copied().fold(f64::INFINITY, f64::min);
    let skirt = (dx * 0.6).max((east - west) * 0.08).max((hi - lo) * 0.05 + 10.);
    let mut put = |r: usize, c: usize, drop: f64| {
        let (l, b, t, j) = (c.saturating_sub(1), (c + 1).min(g), r.saturating_sub(1), (r + 1).min(g));
        let gx = (z[r * n + b] - z[r * n + l]) / (dx * (b - l) as f64);
        let gy = (z[t * n + c] - z[j * n + c]) / (dy * (j - t) as f64);
        let length = (gx * gx + gy * gy + 1.).sqrt();
        for v in [
            west + dx * c as f64,
            north - dy * r as f64,
            z[r * n + c] - drop,
            c as f64 / g as f64,
            r as f64 / g as f64,
            -gx / length,
            -gy / length,
            1. / length,
        ] {
            out.f32(v as f32);
        }
    };
    for r in 0..n {
        for c in 0..n {
            put(r, c, 0.);
        }
    }
    for edge in 0..4 {
        for i in 0..n {
            let (r, c) = border(g, edge, i);
            put(r, c, skirt);
        }
    }
    Some(())
}

pub(super) fn indices(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let g = size(input)?;
    let n = g + 1;
    let mut quad = |a, b, c, d| {
        for i in [a, c, b, b, c, d] {
            out.u16(i as u16);
        }
    };
    for r in 0..g {
        for c in 0..g {
            let i = r * n + c;
            quad(i, i + 1, i + n, i + n + 1);
        }
    }
    for e in 0..4 {
        for i in 0..g {
            let (r, c) = border(g, e, i);
            let (s, d) = border(g, e, i + 1);
            let base = n * n + e * n + i;
            quad(r * n + c, s * n + d, base, base + 1);
        }
    }
    Some(())
}

type Bounds = [i32; 4];

// Both deck lookup and irregular terrain interpolation use contiguous cell
// ranges. Stable ids keep ties deterministic when surfaces coincide.
fn index(rects: &[Bounds], [x, y, w, h]: Bounds, base: u32, limit: usize, out: &mut Writer) -> Option<()> {
    let cols = usize::try_from(w).ok()?;
    let cells = cols.checked_mul(usize::try_from(h).ok()?)?;
    if cells == 0 || cells > 8_000_000 {
        return None;
    }
    let mut at = vec![0u32; cells + 1];
    let mut n = 0usize;
    let each = |&[a, b, c, d]: &Bounds, f: &mut dyn FnMut(usize)| {
        for row in b..=d {
            for col in a..=c {
                f((row - y) as usize * cols + (col - x) as usize);
            }
        }
    };
    for r @ &[a, b, c, d] in rects {
        if c < a || d < b {
            continue;
        }
        n = n.checked_add(((c - a + 1) as usize).checked_mul((d - b + 1) as usize)?)?;
        if n > limit {
            return None;
        }
        each(r, &mut |cell| at[cell + 1] += 1);
    }
    for i in 1..at.len() {
        at[i] += at[i - 1];
    }
    out.u32(n as u32);
    for &v in &at {
        out.u32(v);
    }
    let mut ids = vec![0; n];
    for (i, r) in rects.iter().enumerate() {
        each(r, &mut |cell| {
            ids[at[cell] as usize] = base + i as u32;
            at[cell] += 1;
        });
    }
    for v in ids {
        out.u32(v);
    }
    Some(())
}

pub(super) fn grid(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let shift = input.count(30)?;
    let count = input.count(2_000_000)?;
    if count == 0 || input.0.len() != count * 16 {
        return None;
    }
    let mut read = || Some([input.i32()? >> shift, input.i32()? >> shift]);
    let mut rects = Vec::with_capacity(count);
    let (mut x, mut y, mut x1, mut y1) = (i32::MAX, i32::MAX, i32::MIN, i32::MIN);
    for _ in 0..count {
        let [a, b] = read()?;
        x = x.min(a);
        y = y.min(b);
        rects.push([a, b, 0, 0]);
    }
    for r in &mut rects {
        let [c, d] = read()?;
        x1 = x1.max(c);
        y1 = y1.max(d);
        if c < r[0] || d < r[1] || c.abs_diff(r[0]) >= 64 || d.abs_diff(r[1]) >= 64 {
            *r = [0, 0, -1, -1];
        } else {
            r[2] = c;
            r[3] = d;
        }
    }
    let bounds = [x, y, x1.checked_sub(x)?.checked_add(1)?, y1.checked_sub(y)?.checked_add(1)?];
    for v in bounds {
        out.i32(v);
    }
    index(&rects, bounds, 0, 16_000_000, out)
}

pub(super) fn land(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let n = input.count(10_000_000)?;
    let first = input.count(100_000_000)?;
    let count = input.count(4_000_000)?;
    let short = input.u32()? != 0;
    let points = input.take(n * 8)?;
    if input.0.len() != count * 3 * if short { 2 } else { 4 } {
        return None;
    }
    let side = ((count as f64).sqrt() / 3.) as i32;
    let side = side.clamp(4, 64);
    let mut rects = Vec::with_capacity(count);
    for _ in 0..count {
        let mut r = [side, side, 0, 0];
        for _ in 0..3 {
            let id = if short { input.u16()? as usize } else { input.u32()? as usize };
            if id >= n {
                return None;
            }
            let mut p = Reader(&points[id * 8..]);
            for k in 0..2 {
                let v = ((p.u16()? as i32 * side) >> 15).min(side - 1);
                r[k] = r[k].min(v);
                r[k + 2] = r[k + 2].max(v);
            }
        }
        rects.push(r);
    }
    out.i32(side);
    index(&rects, [0, 0, side, side], first as u32, 4_000_000, out)
}

// Quantized mesh 1.0. The three delta streams are independent. A zero
// high-water code introduces the next point, every other code looks back.
pub(super) struct Quantized {
    pub low: f32,
    pub high: f32,
    sky: [f32; 3],
    pub positions: Vec<[u16; 3]>,
    pub corners: Vec<u32>,
    pub normals: Vec<[f32; 3]>,
}
pub(super) fn decode(input: &mut Reader) -> Option<Quantized> {
    let [x, y, z] = [input.f64()?, input.f64()?, input.f64()?];
    let (lo, hi) = (input.f32()?, input.f32()?);
    input.take(56)?;
    let n = input.count((1 << 20) - 1)?;
    if !(n >= 3 && lo >= -1000. && hi <= 10_000. && hi >= lo && input.0.len() >= 6 * n) {
        return None;
    }
    let len = (x * x + y * y + z * z).sqrt();
    let sky = if len.is_finite() && len > 1. { [x / len, y / len, z / len].map(|v| v as f32) } else { [0., 0., 1.] };
    let mut positions = vec![[0; 3]; n];
    for axis in 0..3 {
        let mut value = 0;
        for p in &mut positions {
            let d = input.u16()? as i32;
            value += (d >> 1) ^ -(d & 1);
            if !(0..32768).contains(&value) {
                return None;
            }
            p[axis] = value as u16;
        }
    }
    let wide = n > 65536;
    if wide && n % 2 == 1 {
        input.take(2)?;
    }
    let count = input.count(500_000)? * 3;
    if count == 0 {
        return None;
    }
    let mut corners = Vec::with_capacity(count);
    let mut next = 0u32;
    for _ in 0..count {
        let code = if wide { input.u32()? } else { input.u16()? as u32 };
        let id = next.checked_sub(code)?;
        if id as usize >= n {
            return None;
        }
        if code == 0 {
            next += 1
        }
        corners.push(id);
    }
    for _ in 0..4 {
        let size = (input.u32()? as usize).checked_mul(if wide { 4 } else { 2 })?;
        input.take(size)?;
    }
    let mut normals = &[][..];
    while input.0.len() >= 5 {
        let kind = input.take(1)?[0];
        let length = input.u32()? as usize;
        let Some(bytes) = input.take(length) else { break };
        if kind == 1 && length == n * 2 {
            normals = bytes;
        }
    }
    input.0 = &[];
    let normals = normals
        .as_chunks::<2>()
        .0
        .iter()
        .map(|pair| {
            let mut x = pair[0] as f32 / 255. * 2. - 1.;
            let mut y = pair[1] as f32 / 255. * 2. - 1.;
            let z = 1. - x.abs() - y.abs();
            if z < 0. {
                (x, y) = ((1. - y.abs()).copysign(x), (1. - x.abs()).copysign(y));
            }
            let len = (x * x + y * y + z * z).sqrt();
            [x / len, y / len, z / len]
        })
        .collect();
    Some(Quantized { low: lo, high: hi, sky, positions, corners, normals })
}

pub(super) fn quantized(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let mesh = decode(input)?;
    out.f32(mesh.low);
    out.f32(mesh.high);
    out.u32(mesh.positions.len() as u32);
    for v in mesh.sky {
        out.f32(v)
    }
    for axis in 0..3 {
        for p in &mesh.positions {
            out.u16(p[axis]);
        }
    }
    out.u32(mesh.corners.len() as u32);
    for c in mesh.corners {
        out.u32(c)
    }
    out.u32(mesh.normals.len() as u32);
    for [x, y, z] in mesh.normals {
        for v in [x, y, z, 0.] {
            out.f32(v)
        }
    }
    Some(())
}

pub(super) fn terrarium(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let width = input.count(8192)?;
    let max = input.u32()? as usize;
    if width < 2 || max < 2 || input.0.len() != width * width * 4 {
        return None;
    }
    let mut size = width;
    while size > max && size % 2 == 0 {
        size /= 2;
    }
    let factor = width / size;
    let mut row = vec![0.; size];
    out.u32(size as u32);
    for _ in 0..size {
        row.fill(0.);
        for _ in 0..factor {
            for sum in &mut row {
                for _ in 0..factor {
                    let pixel = input.u32()?;
                    let h = (pixel & 0xffffff) as f64 / 256. - 32768.;
                    if pixel >> 24 != 255 || !(-11500.0..=9000.).contains(&h) {
                        return None;
                    }
                    *sum += h;
                }
            }
        }
        for &sum in &row {
            out.f32((sum / (factor * factor) as f64) as f32);
        }
    }
    Some(())
}

// Return only tile coordinates. The host knows the active style's templates,
// credentials policy, and whether warming is allowed on the current network.
pub(super) fn drape(zoom: f64, position: [f64; 2], bearing: f64, sources: Vec<[f64; 3]>) -> serde_json::Value {
    let mut tiles = Vec::new();
    let mut area = Vec::new();
    let (sin, cos) = bearing.to_radians().sin_cos();
    let ax = (2. * sin + 0.5).floor() as i32;
    let ay = (-2. * cos + 0.5).floor() as i32;
    let tile = |z: i32| {
        let n = 1 << z;
        position.map(|p| ((p * n as f64).floor() as i32).clamp(0, n - 1))
    };
    for (i, [min, max, width]) in sources.into_iter().enumerate() {
        if width <= 0. || zoom < 12. {
            continue;
        }
        let z = max.min((zoom + (512. / width).log2()).floor() - 1.) as i32;
        if z < min as i32 || !(0..=30).contains(&z) {
            continue;
        }
        let [x, y] = tile(z);
        area.push((i, z, x, y));
        let mut add = |z: i32, [x, y]: [i32; 2]| {
            let n = 1 << z;
            if y >= 0 && y < n {
                tiles.push((i, z, x.rem_euclid(n), y));
            }
        };
        if min <= 5. && z > 5 {
            add(5, tile(5));
        }
        for i in x - 1..=x + 1 {
            for j in y - 1..=y + 1 {
                add(z, [i, j]);
            }
        }
        if z > 0 && z > min as i32 {
            for i in (x - 1 + ax.min(0)) >> 1..=(x + 1 + ax.max(0)) >> 1 {
                for j in (y - 1 + ay.min(0)) >> 1..=(y + 1 + ay.max(0)) >> 1 {
                    add(z - 1, [i, j]);
                }
            }
        }
    }
    serde_json::json!({"tiles":tiles,"area":area,"ahead":[ax,ay]})
}
