//! Smaller forms of the kept Terrarium heights (`kante_elevation::mercator::MercStore`, 4 bytes a pixel and 20 a block
//! of 8 × 8 with any kept), measured on a walk graph: bytes, and how much each edge's slopes change against those of
//! the heights as kept.
//!
//! The pixels are those the graph's walks read (the step's own collecting pass, the tiles alone: a region's own
//! build); their heights come from the stores given, the first that has a pixel (the three-country build's
//! `raw/de/dem/terrain.bin` and `raw/at/dem/terrain.bin`). The forms, each kept a 512-pixel tile at a time (a tile's
//! part read whole):
//!
//! - **q**: heights in steps of 0.5 m, each the difference from the one before it in the tile (zigzag varint), the
//!   blocks' masks as now (8 bytes) and their places as differences (varint), 8 bytes a tile for where it is;
//! - **q+deflate**: the same, each tile's part deflated;
//! - **plane+q**: a block whose kept heights lie within 0.25 m of a plane keeps the plane (its height at the
//!   block's middle in 0.1 m, its two grades in 0.005 m a pixel; no mask: any pixel of it is read from the plane),
//!   the others as in q — the flat country's coarser grid;
//! - **plane+q+deflate**.
//!
//! `cargo run --release -p kante-elevation --example kept_size -- BUILT_DIR STORE [STORE …]`
use kante_core::*;
use kante_elevation::dem::Terrain;
use kante_elevation::mercator::{Collect, MercGrid, MercStore, MERC_SCHEMA};
use rayon::prelude::*;
use std::io::Write;

/// Heights of the pixels `keys` (ascending), read as a store reads them.
struct Kv<'a> {
    grid: MercGrid,
    keys: &'a [u64],
    vals: &'a [f32],
}

impl Terrain for Kv<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        pts.par_iter().map(|p| self.grid.height(p, |c, r| self.keys.binary_search(&self.grid.key(c, r)).map_or(f32::NAN, |i| self.vals[i]))).collect()
    }
}

fn put(out: &mut Vec<u8>, mut v: u64) {
    while v >= 0x80 {
        out.push(v as u8 | 0x80);
        v >>= 7;
    }
    out.push(v as u8);
}

fn zz(v: i64) -> u64 {
    ((v << 1) ^ (v >> 63)) as u64
}

const Q: f32 = 0.5;
const PLANE_TOL: f32 = 0.25;

/// A plane through a block's kept heights (x, y the pixel in the block less 3.5), quantised, when all lie within
/// [`PLANE_TOL`] of it: (height at the middle in 0.1 m, grades in 0.005 m a pixel).
fn plane(px: &[(f32, f32, f32)]) -> Option<(i64, i64, i64)> {
    let n = px.len() as f64;
    let (mut sx, mut sy, mut sz, mut sxx, mut syy, mut sxy, mut sxz, mut syz) = (0f64, 0f64, 0f64, 0f64, 0f64, 0f64, 0f64, 0f64);
    for &(x, y, z) in px {
        let (x, y, z) = (x as f64, y as f64, z as f64);
        sx += x;
        sy += y;
        sz += z;
        sxx += x * x;
        syy += y * y;
        sxy += x * y;
        sxz += x * z;
        syz += y * z;
    }
    // least squares, a little ridge so that one pixel or a line of them has a flat plane
    let m = [[n, sx, sy], [sx, sxx + 1e-6, sxy], [sy, sxy, syy + 1e-6]];
    let r = [sz, sxz, syz];
    let det = |m: [[f64; 3]; 3]| m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
    let d = det(m);
    if d.abs() < 1e-12 {
        return None;
    }
    let col = |i: usize| {
        let mut k = m;
        for j in 0..3 {
            k[j][i] = r[j];
        }
        det(k) / d
    };
    let (a, b, c) = ((col(0) * 10.0).round() as i64, (col(1) * 200.0).round() as i64, (col(2) * 200.0).round() as i64);
    px.iter().all(|&(x, y, z)| (at(a, b, c, x, y) - z).abs() <= PLANE_TOL).then_some((a, b, c))
}

fn at(a: i64, b: i64, c: i64, x: f32, y: f32) -> f32 {
    a as f32 * 0.1 + b as f32 * 0.005 * x + c as f32 * 0.005 * y
}

fn deflated(b: &[u8]) -> usize {
    let mut z = flate2::write::DeflateEncoder::new(Vec::new(), flate2::Compression::best());
    z.write_all(b).unwrap();
    z.finish().unwrap().len()
}

/// Per form: its bytes, and its heights of the pixels.
struct Form {
    name: &'static str,
    bytes: usize,
    deflated: usize,
    vals: Vec<f32>,
    planes: usize,
}

fn forms(grid: MercGrid, keys: &[u64], vals: &[f32]) -> Vec<Form> {
    let t = grid.tile;
    // the pixels by tile, in the order of their keys within it (blocks row by row, as in the store)
    let tiles_across = grid.width() / t as u64;
    let tile_of = |k: u64| {
        let (c, r) = grid.unkey(k);
        (r / t) as u64 * tiles_across + (c / t) as u64
    };
    let mut order: Vec<u32> = (0..keys.len() as u32).collect();
    order.par_sort_by_key(|&i| (tile_of(keys[i as usize]), keys[i as usize]));
    let mut q = Form { name: "q", bytes: 0, deflated: 0, vals: vec![f32::NAN; keys.len()], planes: 0 };
    let mut p = Form { name: "plane+q", bytes: 0, deflated: 0, vals: vec![f32::NAN; keys.len()], planes: 0 };
    let (mut sq, mut sp) = (Vec::new(), Vec::new());
    let mut i = 0;
    while i < order.len() {
        let tile = tile_of(keys[order[i] as usize]);
        let end = i + order[i..].partition_point(|&j| tile_of(keys[j as usize]) == tile);
        sq.clear();
        sp.clear();
        let (mut last_q, mut last_a, mut last_block) = (0i64, 0i64, 0u64);
        let mut j = i;
        while j < end {
            let k0 = keys[order[j] as usize];
            let bend = j + order[j..end].partition_point(|&x| keys[x as usize] >> 6 == k0 >> 6);
            let (c0, r0) = grid.unkey(k0);
            let block = ((r0 % t) / 8 * (t / 8) + (c0 % t) / 8) as u64;
            let mut mask = 0u64;
            let mut px = Vec::with_capacity(bend - j);
            for &x in &order[j..bend] {
                let k = keys[x as usize];
                mask |= 1 << (k & 63);
                let (c, r) = grid.unkey(k);
                px.push(((c % 8) as f32 - 3.5, (r % 8) as f32 - 3.5, vals[x as usize]));
            }
            // q
            put(&mut sq, block - last_block);
            sq.extend(mask.to_le_bytes());
            let mut qs = Vec::with_capacity(px.len());
            for (&x, &(_, _, z)) in order[j..bend].iter().zip(&px) {
                let v = (z / Q).round() as i64;
                put(&mut sq, zz(v - last_q));
                last_q = v;
                q.vals[x as usize] = v as f32 * Q;
                qs.push(v);
            }
            // plane+q
            match plane(&px) {
                Some((a, b, c)) => {
                    put(&mut sp, (block - last_block) << 1 | 1);
                    put(&mut sp, zz(a - last_a));
                    put(&mut sp, zz(b));
                    put(&mut sp, zz(c));
                    last_a = a;
                    for (&x, &(px_x, px_y, _)) in order[j..bend].iter().zip(&px) {
                        p.vals[x as usize] = at(a, b, c, px_x, px_y);
                    }
                    p.planes += 1;
                }
                None => {
                    put(&mut sp, (block - last_block) << 1);
                    sp.extend(mask.to_le_bytes());
                    let mut lq = (last_a as f32 * 0.1 / Q).round() as i64;
                    for (&x, &v) in order[j..bend].iter().zip(&qs) {
                        put(&mut sp, zz(v - lq));
                        lq = v;
                        p.vals[x as usize] = v as f32 * Q;
                    }
                    last_a = (lq as f32 * Q * 10.0).round() as i64;
                }
            }
            last_block = block;
            j = bend;
        }
        // where the tile is: its number and where its part starts
        q.bytes += 8 + sq.len();
        p.bytes += 8 + sp.len();
        q.deflated += 8 + deflated(&sq);
        p.deflated += 8 + deflated(&sp);
        i = end;
    }
    vec![q, p]
}

/// `xs` sorted: its value at quantile `f`.
fn quant(xs: &[f32], f: f64) -> f32 {
    if xs.is_empty() {
        return 0.0;
    }
    xs[((xs.len() - 1) as f64 * f).round() as usize]
}

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let built = std::path::PathBuf::from(&a[1]);
    let stores: Vec<MercStore> = a[2..].iter().map(|p| io::load(std::path::Path::new(p), MERC_SCHEMA)).collect::<anyhow::Result<_>>()?;
    let g: WalkGraph = io::load(&built.join("walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    let grid = stores[0].grid;
    let c = Collect::new(grid);
    kante_elevation::build(&g, &c);
    let mut keys = c.keys.into_inner().unwrap();
    keys.par_sort_unstable();
    keys.dedup();
    let found: Vec<Option<f32>> = keys
        .par_iter()
        .map(|&k| {
            let (c, r) = grid.unkey(k);
            stores.iter().find_map(|s| s.get(c, r))
        })
        .collect();
    let missing = found.iter().filter(|v| v.is_none()).count();
    let (keys, vals): (Vec<u64>, Vec<f32>) = keys.iter().zip(&found).filter_map(|(&k, v)| v.map(|v| (k, v))).unzip();
    drop(found);
    let mut blocks: Vec<u64> = keys.iter().map(|k| k >> 6).collect();
    blocks.dedup();
    let now = 4 * keys.len() + 20 * blocks.len();
    let reference = kante_elevation::build(&g, &Kv { grid, keys: &keys, vals: &vals }).0;
    let flat = EdgeSlope::default();
    println!(
        "{}: {} edges ({} with a slope), {} pixels in {} blocks ({} not in the stores); as kept: {:.1} MB",
        built.display(),
        g.edges.len(),
        reference.iter().filter(|s| **s != flat).count(),
        keys.len(),
        blocks.len(),
        missing,
        now as f64 / 1e6
    );
    for f in forms(grid, &keys, &vals) {
        let err: Vec<f32> = vals.par_iter().zip(&f.vals).map(|(a, b)| (a - b).abs()).collect();
        let rms = (err.iter().map(|e| (*e as f64).powi(2)).sum::<f64>() / err.len().max(1) as f64).sqrt();
        let max = err.iter().cloned().fold(0f32, f32::max);
        let out = kante_elevation::build(&g, &Kv { grid, keys: &keys, vals: &f.vals }).0;
        // the edges with a slope in either
        let sloped: Vec<usize> = (0..g.edges.len()).filter(|&e| reference[e] != flat || out[e] != flat).collect();
        let changed = sloped.iter().filter(|&&e| out[e] != reference[e]).count();
        let d = |f: &dyn Fn(&EdgeSlope) -> u16| -> Vec<f32> {
            let mut v: Vec<f32> = sloped.iter().map(|&e| (f(&out[e]) as f32 - f(&reference[e]) as f32).abs() / 10.0).collect();
            v.par_sort_unstable_by(|a, b| a.total_cmp(b));
            v
        };
        let up = d(&|s| s.up_dm);
        let time = d(&|s| s.time_dm[0]);
        // the grade's change: climb and descent changed, over the edge's length
        let mut grade: Vec<f32> = sloped
            .iter()
            .filter(|&&e| g.edges[e].len_m() >= 20.0)
            .map(|&e| {
                let (o, r) = (&out[e], &reference[e]);
                ((o.up_dm as f32 - r.up_dm as f32).abs() + (o.down_dm as f32 - r.down_dm as f32).abs()) / 10.0 / g.edges[e].len_m() * 100.0
            })
            .collect();
        grade.par_sort_unstable_by(|a, b| a.total_cmp(b));
        let sum = |s: &[EdgeSlope], f: &dyn Fn(&EdgeSlope) -> u16| sloped.iter().map(|&e| f(&s[e]) as f64).sum::<f64>();
        let climb = (sum(&out, &|s| s.up_dm) / sum(&reference, &|s| s.up_dm).max(1.0) - 1.0) * 100.0;
        let extra = (sum(&out, &|s| s.time_dm[0]) / sum(&reference, &|s| s.time_dm[0]).max(1.0) - 1.0) * 100.0;
        for (name, bytes) in [(f.name.to_string(), f.bytes), (format!("{}+deflate", f.name), f.deflated)] {
            println!("  {name:<16} {:>8.1} MB ({:.0} % of now)", bytes as f64 / 1e6, bytes as f64 / now as f64 * 100.0);
        }
        println!(
            "    heights: rms {:.3} m, max {:.2} m{}; edges changed {:.1} %; climb |Δ| p90 {:.1} p99 {:.1} max {:.1} m; time |Δ| p99 {:.1} max {:.1} m; grade |Δ| (≥ 20 m) median {:.2} p90 {:.2} p99 {:.2} %; Σ climb {:+.2} %, Σ extra time {:+.2} %",
            rms,
            max,
            if f.planes > 0 { format!(" ({} of the {} blocks planes)", f.planes, blocks.len()) } else { String::new() },
            changed as f64 / sloped.len().max(1) as f64 * 100.0,
            quant(&up, 0.9),
            quant(&up, 0.99),
            quant(&up, 1.0),
            quant(&time, 0.99),
            quant(&time, 1.0),
            quant(&grade, 0.5),
            quant(&grade, 0.9),
            quant(&grade, 0.99),
            climb,
            extra
        );
    }
    Ok(())
}
