//! Reconstruct a quiet light field without changing the measured surface.
//! At a tile boundary only the common edge participates, so the adjacent
//! tiles agree on the normal and on which samples belong to a wall.
use super::{edges, pack, Point, Way, MAX};
const SIDE: usize = 96;
const N: usize = SIDE + 1;
const STEP: f32 = 32767. / SIDE as f32;
const FROM: f32 = 1.6;

fn squared([x, y]: Way) -> f32 {
    x * x + y * y
}
fn ease(a: f32, b: f32, x: f32) -> f32 {
    let t = ((x - a) / (b - a)).clamp(0., 1.);
    t * t * (3. - 2. * t)
}
fn share(drop: f32, given: f32, below: f32, steep: f32) -> u8 {
    if drop <= FROM {
        return 0;
    }
    (ease(FROM, 3., drop - given)
        * ease(0.05, 0.25, below / drop)
        * (1. - ease(0.55, 0.85, 1. / (1. + steep * steep).sqrt()))
        * 3.)
        .round() as u8
}

pub(super) fn even(line: &[(f32, Way)], len: f32) -> Vec<Way> {
    let reach = 6. / len.max(1.);
    let mut first = 0;
    line.iter()
        .map(|&(at, own)| {
            while at - line[first].0 > reach {
                first += 1
            }
            let mut sum = [0.; 2];
            let mut total = 0.;
            for j in first..line.len() {
                let (s, way) = line[j];
                if s - at >= reach {
                    break;
                }
                let span = line[(j + 1).min(line.len() - 1)].0 - line[j.saturating_sub(1)].0;
                let weight = (1. - (s - at).abs() / reach) * span;
                for k in 0..2 {
                    sum[k] += way[k] * weight
                }
                total += weight;
            }
            if total <= 0. {
                return own;
            }
            let way = sum.map(|v| v / total);
            let up = (1. - squared(way)).max(0.).sqrt();
            let t = ease(0., 0.18, 0.643 - up);
            std::array::from_fn(|k| own[k] + (way[k] - own[k]) * t)
        })
        .collect()
}
fn along(line: &[(f32, f32)], len: f32) -> Vec<u8> {
    const COUNT: usize = 192;
    let step = len / COUNT as f32;
    let low = line.iter().map(|p| p.1).fold(f32::INFINITY, f32::min);
    let high = line.iter().map(|p| p.1).fold(f32::NEG_INFINITY, f32::max);
    if line.len() < 2 || high - low <= FROM {
        return vec![0; line.len()];
    }
    let mut k = 0;
    let h: [f32; COUNT + 1] = std::array::from_fn(|i| {
        let t = i as f32 / COUNT as f32;
        while k + 2 < line.len() && line[k + 1].0 < t {
            k += 1
        }
        let ((a, x), (b, y)) = (line[k], line[k + 1]);
        x + (y - x) * ((t - a) / (b - a).max(1e-9)).clamp(0., 1.)
    });
    let cells = |m: f32| (m / step).round().clamp(1., 4096.) as usize;
    let slope = |i: usize, r: usize| {
        let mean =
            |i: usize| (0..=2 * r).map(|j| h[(i + j).saturating_sub(r).min(COUNT)]).sum::<f32>() / (2 * r + 1) as f32;
        let (a, b) = (i.saturating_sub(1), (i + 1).min(COUNT));
        (mean(b) - mean(a)) / ((b - a) as f32 * step)
    };
    let r = cells(2.5);
    let window = |i: usize| h[i.saturating_sub(r)..=(i + r).min(COUNT)].iter().copied();
    line.iter()
        .map(|&(s, own)| {
            let t = s.clamp(0., 1.) * COUNT as f32;
            let i = (t as usize).min(COUNT - 1);
            let f = t - i as f32;
            let between = |v: &dyn Fn(usize) -> f32| v(i) * (1. - f) + v(i + 1) * f;
            let top = between(&|j| window(j).fold(f32::NEG_INFINITY, f32::max));
            let drop = top - between(&|j| window(j).fold(f32::INFINITY, f32::min));
            share(
                drop,
                2. * r as f32 * step * between(&|j| slope(j, cells(6.))).abs().min(3.),
                top - own,
                between(&|j| slope(j, cells(1.))).abs(),
            )
        })
        .collect()
}

fn raster(points: &[Point], corners: &[u32], scale: f32) -> Option<Vec<f32>> {
    let mut field = vec![f32::NAN; N * N];
    for tri in corners.as_chunks::<3>().0 {
        let [a, b, c] = [tri[0], tri[1], tri[2]].map(|i| points[i as usize]);
        let [[ax, ay], [bx, by], [cx, cy]] = [a, b, c].map(|p| [p.x as f32 / STEP, p.y as f32 / STEP]);
        let area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay);
        if area.abs() <= 1e-9 {
            continue;
        }
        let x0 = ax.min(bx).min(cx).ceil() as usize;
        let x1 = (ax.max(bx).max(cx) as usize).min(SIDE);
        let y0 = ay.min(by).min(cy).ceil() as usize;
        let y1 = (ay.max(by).max(cy) as usize).min(SIDE);
        for y in y0..=y1 {
            for x in x0..=x1 {
                let (u, v) = (x as f32, y as f32);
                let j = ((u - ax) * (cy - ay) - (cx - ax) * (v - ay)) / area;
                let k = ((bx - ax) * (v - ay) - (u - ax) * (by - ay)) / area;
                if j >= -1e-3 && k >= -1e-3 && j + k <= 1.002 {
                    field[y * N + x] = (a.h as f32 * (1. - j - k) + b.h as f32 * j + c.h as f32 * k) * scale
                }
            }
        }
    }
    if field[0].is_nan() {
        return None;
    }
    for i in 1..field.len() {
        if field[i].is_nan() {
            field[i] = field[i - 1]
        }
    }
    Some(field)
}
fn smooth(field: &mut [f32], [dx, dy]: Way, m: f32) {
    for (stride, across, cell) in [(1, N, dx), (N, 1, dy)] {
        let reach = (m / cell).round().clamp(1., 8.) as usize;
        for l in 0..N {
            for _ in 0..2 {
                let line: [f32; N] = std::array::from_fn(|i| {
                    (0..=2 * reach)
                        .map(|j| field[l * across + (i + j).saturating_sub(reach).min(SIDE) * stride])
                        .sum::<f32>()
                        / (2 * reach + 1) as f32
                });
                for i in 0..N {
                    field[l * across + i * stride] = line[i]
                }
            }
        }
    }
}
fn spread(field: &[f32], [dx, dy]: Way) -> Vec<f32> {
    let mut low = field.to_vec();
    let mut high = low.clone();
    for (stride, across, cell) in [(1, N, dx), (N, 1, dy)] {
        let r = (25. / cell).round().clamp(1., 16.) as usize;
        for l in 0..N {
            let line: [(f32, f32); N] = std::array::from_fn(|i| {
                let mut a = f32::INFINITY;
                let mut b = f32::NEG_INFINITY;
                for j in (i.saturating_sub(r)..=(i + r).min(SIDE)).step_by(2) {
                    let k = l * across + j * stride;
                    a = a.min(low[k]);
                    b = b.max(high[k]);
                }
                (a, b)
            });
            for (i, (a, b)) in line.into_iter().enumerate() {
                low[l * across + i * stride] = a;
                high[l * across + i * stride] = b;
            }
        }
    }
    high.iter().zip(low).map(|(a, b)| a - b).collect()
}

fn wall(field: &[f32], [dx, dy]: Way, [u, v]: Way, own: f32, g: Way, steep: f32) -> u8 {
    if steep <= 0.62 {
        return 0;
    }
    let radius = 2.5f32.max(dx).max(dy);
    let (mut low, mut high) = (own, own);
    for y in (v - radius / dy).ceil() as usize..=((v + radius / dy) as usize).min(SIDE) {
        let away = (y as f32 - v) * dy;
        let wide = (radius * radius - away * away).max(0.).sqrt() / dx;
        for x in (u - wide).ceil() as usize..=((u + wide) as usize).min(SIDE) {
            low = low.min(field[y * N + x]);
            high = high.max(field[y * N + x]);
        }
    }
    share(high - low, 2. * radius * squared(g).sqrt().min(3.), high - own, steep)
}
pub(super) fn calm(points: &mut [Point], corners: &[u32], range: f32, wide: f64, tall: f64) {
    let near = wide.max(tall) / (SIDE as f64) < 7.;
    if wide <= 0.
        || tall <= 0.
        || !wide.is_finite()
        || !tall.is_finite()
        || range as f64 <= if near { 1.5 } else { wide.min(tall) / 40. }
    {
        return;
    }
    let scale = range / 65535.;
    let Some(mut field) = raster(points, corners, scale) else { return };
    let cell = [wide as f32 / SIDE as f32, tall as f32 / SIDE as f32];
    let [dx, dy] = cell;
    let height = if near { spread(&field, cell) } else { Vec::new() };
    let walls = height.iter().any(|&v| v > FROM);
    let original = if walls { field.clone() } else { Vec::new() };
    let mut crisp = original.clone();
    if walls {
        smooth(&mut crisp, cell, 1.)
    }
    smooth(&mut field, cell, 6.);
    let mut broad = if near { field.clone() } else { Vec::new() };
    if near {
        smooth(&mut broad, cell, 20.)
    }
    let soft = 0.6 * ((12. - dx.max(dy)) / 8.).clamp(0., 1.);
    let slope = |f: &[f32], x: usize, y: usize| {
        let (w, e, n, s) = (x.saturating_sub(1), (x + 1).min(SIDE), y.saturating_sub(1), (y + 1).min(SIDE));
        [(f[y * N + e] - f[y * N + w]) / ((e - w) as f32 * dx), (f[n * N + x] - f[s * N + x]) / ((s - n) as f32 * dy)]
    };
    for p in points.iter_mut().filter(|p| p.x > 0 && p.x < MAX && p.y > 0 && p.y < MAX) {
        let (u, v) = (p.x as f32 / STEP, p.y as f32 / STEP);
        let (x, y) = ((u as usize).min(SIDE - 1), (v as usize).min(SIDE - 1));
        let (fx, fy) = (u - x as f32, v - y as f32);
        let lie = |f: &[f32]| -> Way {
            let row = |j| {
                let (a, b) = (slope(f, x, j), slope(f, x + 1, j));
                [a[0] * (1. - fx) + b[0] * fx, a[1] * (1. - fx) + b[1] * fx]
            };
            let (a, b) = (row(y), row(y + 1));
            std::array::from_fn(|i| a[i] * (1. - fy) + b[i] * fy)
        };
        let mut g = lie(&field);
        let mut way = p.way();
        let part = if walls && height[y * N + x] > FROM {
            wall(&original, cell, [u, v], p.h as f32 * scale, g, squared(lie(&crisp)).sqrt())
        } else {
            0
        };
        if near {
            let k = ((10. - height[y * N + x]) / 5.).clamp(0., 1.);
            if k > 0. {
                let quiet = lie(&broad);
                for i in 0..2 {
                    g[i] += (quiet[i] - g[i]) * k
                }
                let len = (1. + squared(g)).sqrt();
                for i in 0..2 {
                    way[i] = way[i] * (1. - k) - g[i] / len * k
                }
            }
        }
        let up = 1. / (1. + squared(g)).sqrt();
        let much = ease(0., 0.18, 0.643 - up).max(soft * ((0.998 - up) / 0.03).clamp(0., 1.));
        for i in 0..2 {
            way[i] = way[i] * (1. - much) - g[i] * up * much
        }
        let len = squared(way).sqrt().max(1.);
        p.lean = pack(way.map(|v| v / len), part);
    }
    if !near {
        return;
    }
    for (edge, line) in edges(points).into_iter().enumerate() {
        let len = if edge < 2 { wide } else { tall } as f32;
        let at = |i: usize| points[i].along(edge) as f32 / 32767.;
        let ways = even(&line.iter().map(|&i| (at(i), points[i].way())).collect::<Vec<_>>(), len);
        let walls = along(&line.iter().map(|&i| (at(i), points[i].h as f32 * scale)).collect::<Vec<_>>(), len);
        for ((i, way), part) in line.into_iter().zip(ways).zip(walls) {
            if !matches!(points[i].along(edge), 0 | MAX) {
                points[i].lean = pack(way, part)
            }
        }
    }
}
