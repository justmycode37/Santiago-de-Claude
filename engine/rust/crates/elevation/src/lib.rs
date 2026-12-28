//! Slopes of the walking network (`kante_core::Slopes`) from a Swiss LV95 terrain model.
//! Ground outdoor edges are sampled every `SAMPLE_M` (1-2-1 smoothed, clamped to `±MAX_GRADE`),
//! bridge/tunnel spans interpolate between ground anchors, outdoor stairs climb their end delta
//! as effort (`STAIRS_EFFORT_PER_M`), and indoor/other-floor ways stay flat.
use dem::{wgs84_to_lv95, Terrain};
use kante_core::{geo::polyline, *};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
pub const SAMPLE_M: f32 = 10.0;
pub const MAX_GRADE: f32 = 0.35;
#[derive(Clone, Copy, Debug, Default)]
pub struct SlopeStats {
    pub ground: usize,
    pub spans: usize,
    pub spans_unanchored: usize,
    pub stairs: usize,
    pub no_height: usize,
    pub clamped: usize,
    pub climb_m: f64,
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum Class {
    Flat,
    Ground,
    Span,
    Stairs,
}
fn class_of(ed: &WalkEdge) -> Class {
    let (on_ground, outdoor) =
        (ed.level_a == ed.level_b && matches!(ed.level_a, LEVEL_NONE | 0), ed.flags & EF_INDOOR == 0);
    match ed.kind {
        EdgeKind::Footway
        | EdgeKind::Sidewalk
        | EdgeKind::Crossing
        | EdgeKind::Path
        | EdgeKind::Pedestrian
        | EdgeKind::Road
        | EdgeKind::RoadBusy
            if outdoor && on_ground =>
        {
            if ed.flags & (EF_BRIDGE | EF_TUNNEL) != 0 {
                Class::Span
            } else {
                Class::Ground
            }
        }
        EdgeKind::Steps
            if outdoor
                && ed.flags & (EF_BRIDGE | EF_TUNNEL) == 0
                && ed.level_a == LEVEL_NONE
                && ed.level_b == LEVEL_NONE =>
        {
            Class::Stairs
        }
        _ => Class::Flat,
    }
}
#[inline]
fn dm(x: f32) -> u16 {
    (x * 10.0).round().clamp(0.0, 65_535.0) as u16
}
fn finish(f: [f32; 3], b: [f32; 3], up: f32, down: f32) -> EdgeSlope {
    EdgeSlope {
        up_dm: dm(up),
        down_dm: dm(down),
        time_dm: [dm(f[0]), dm(b[0])],
        effort_dm: [dm(f[1]), dm(b[1])],
        steep_dm: [dm(f[2]), dm(b[2])],
    }
}
fn acc(a: &mut [f32; 3], run: f32, g: f32) {
    *a = [a[0] + run * (slope_time_factor(g) - 1.0), a[1] + run * slope_effort(g), a[2] + run * slope_steep(g)];
}
fn profile(h: &[f32], run: f32, clamped: &mut usize) -> EdgeSlope {
    if run < 0.05 {
        return EdgeSlope::default();
    }
    let (mut fwd, mut back, mut up, mut down) = ([0f32; 3], [0f32; 3], 0f32, 0f32);
    for w in h.windows(2) {
        let mut g = (w[1] - w[0]) / run;
        if g.abs() > MAX_GRADE {
            *clamped += 1;
            g = g.clamp(-MAX_GRADE, MAX_GRADE);
        }
        let dh = g * run;
        if dh > 0.0 {
            up += dh;
        } else {
            down -= dh;
        }
        acc(&mut fwd, run, g);
        acc(&mut back, run, -g);
    }
    finish(fwd, back, up, down)
}
fn sort_dedup<T: Ord>(v: &mut Vec<T>) {
    v.sort_unstable();
    v.dedup();
}

/// Computes `EdgeSlope` for every edge of `g`.
pub fn build(g: &WalkGraph, terrain: &dyn Terrain) -> (Vec<EdgeSlope>, SlopeStats) {
    let (mut st, classes) = (SlopeStats::default(), g.edges.iter().map(class_of).collect::<Vec<_>>());
    let pts: Vec<(f64, f64)> = g.nodes.par_iter().map(wgs84_to_lv95).collect();
    let mut hn = terrain.heights(&pts);
    drop(pts);
    st.no_height = hn.iter().filter(|h| !h.is_finite()).count();
    let mut anchor = vec![false; g.nodes.len()];
    for (e, ed) in g.edges.iter().enumerate() {
        if matches!(classes[e], Class::Ground | Class::Stairs) {
            (anchor[ed.a as usize], anchor[ed.b as usize]) = (true, true);
        }
    }
    let span_ok = interpolate_spans(g, &classes, &anchor, &mut hn);
    let ground: Vec<u32> = (0..g.edges.len() as u32).filter(|&e| classes[e as usize] == Class::Ground).collect();
    (st.ground, st.climb_m) = (ground.len(), 0.0);
    let mut out = vec![EdgeSlope::default(); g.edges.len()];
    for chunk in ground.chunks(400_000) {
        let (mut plan, mut sample_pts) = (Vec::with_capacity(chunk.len()), Vec::new());
        for &e in chunk {
            let (pts, cum) = (g.edge_geom(e), polyline::cum_m(g.edge_geom(e)));
            let len = cum.last().copied().unwrap_or(0.0);
            let steps = ((len / SAMPLE_M).ceil() as usize).max(1);
            plan.push((len, steps, sample_pts.len()));
            sample_pts.extend(
                (1..steps).map(|k| wgs84_to_lv95(&polyline::point_at(pts, &cum, len * k as f32 / steps as f32))),
            );
        }
        let hs = terrain.heights(&sample_pts);
        let res: Vec<(EdgeSlope, usize)> = chunk
            .par_iter()
            .zip(&plan)
            .map(|(&e, &(len, steps, off))| {
                let (ed, mut c) = (&g.edges[e as usize], 0usize);
                let (ha, hb) = (hn[ed.a as usize], hn[ed.b as usize]);
                if !(ha.is_finite() && hb.is_finite()) || len < 0.05 {
                    return (EdgeSlope::default(), 0);
                }
                let mut h: Vec<f32> = (0..=steps)
                    .map(|k| {
                        if k == 0 {
                            ha
                        } else if k == steps {
                            hb
                        } else if hs[off + k - 1].is_finite() {
                            hs[off + k - 1]
                        } else {
                            ha + (hb - ha) * (k as f32 / steps as f32)
                        }
                    })
                    .collect();
                if h.len() > 2 {
                    let raw = h.clone();
                    for k in 1..h.len() - 1 {
                        h[k] = 0.25 * raw[k - 1] + 0.5 * raw[k] + 0.25 * raw[k + 1];
                    }
                }
                (profile(&h, len / steps as f32, &mut c), c)
            })
            .collect();
        for (&e, (s, c)) in chunk.iter().zip(res) {
            (out[e as usize], st.clamped) = (s, st.clamped + c);
        }
    }
    for (e, ed) in g.edges.iter().enumerate() {
        let ((ha, hb), len) = ((hn[ed.a as usize], hn[ed.b as usize]), g.edge_len_m(e as u32));
        match classes[e] {
            Class::Span => {
                st.spans += 1;
                if !span_ok[e] {
                    st.spans_unanchored += 1;
                } else if ha.is_finite() && hb.is_finite() && len >= 0.05 {
                    let mut c = 0usize;
                    out[e] = profile(&[ha, hb], len, &mut c);
                    st.clamped += c;
                }
            }
            Class::Stairs => {
                st.stairs += 1;
                if !(ha.is_finite() && hb.is_finite()) {
                    continue;
                }
                let mut rise = (hb - ha).abs().min(len.max(0.5));
                if ed.steps > 0 {
                    rise = rise.min(ed.steps as f32 * 0.2);
                }
                let up_ab = if ed.flags & EF_UP_AB != 0 {
                    true
                } else if ed.flags & EF_UP_BA != 0 {
                    false
                } else {
                    hb >= ha
                };
                let (eff, stp) =
                    (rise * STAIRS_EFFORT_PER_M, if len >= 0.5 { len * slope_steep(rise / len) } else { 0.0 });
                out[e] = if up_ab {
                    finish([0.0, eff, stp], [0.0, 0.0, stp], rise, 0.0)
                } else {
                    finish([0.0, 0.0, stp], [0.0, eff, stp], 0.0, rise)
                };
            }
            _ => {}
        }
    }
    st.climb_m =
        out.iter().zip(&classes).filter(|(_, c)| **c == Class::Ground).map(|(s, _)| s.up_dm as f64 * 0.1).sum();
    (out, st)
}
fn interpolate_spans(g: &WalkGraph, classes: &[Class], anchor: &[bool], hn: &mut [f32]) -> Vec<bool> {
    let (mut dsu, mut comp) = (Dsu::new(g.nodes.len()), FxHashMap::<u32, Vec<u32>>::default());
    let spans: Vec<u32> = (0..g.edges.len() as u32).filter(|&e| classes[e as usize] == Class::Span).collect();
    for &e in &spans {
        dsu.union(g.edges[e as usize].a, g.edges[e as usize].b);
    }
    for &e in &spans {
        comp.entry(dsu.find(g.edges[e as usize].a)).or_default().extend([g.edges[e as usize].a, g.edges[e as usize].b]);
    }
    let (mut anchored_root, mut new_h) = (FxHashSet::default(), Vec::new());
    for (root, mut nodes) in comp {
        sort_dedup(&mut nodes);
        let anchors: Vec<u32> =
            nodes.iter().copied().filter(|&v| anchor[v as usize] && hn[v as usize].is_finite()).collect();
        if anchors.is_empty() {
            for &v in &nodes {
                if !anchor[v as usize] {
                    hn[v as usize] = f32::NAN;
                }
            }
            continue;
        }
        anchored_root.insert(root);
        let inner: Vec<u32> = nodes.iter().copied().filter(|&v| !anchor[v as usize]).collect();
        if inner.is_empty() {
            continue;
        }
        if anchors.len() > 16 || nodes.len() > 20_000 {
            let m = anchors.iter().map(|&v| hn[v as usize]).sum::<f32>() / anchors.len() as f32;
            new_h.extend(inner.iter().map(|&v| (v, m)));
            continue;
        }
        let local: FxHashMap<u32, usize> = nodes.iter().enumerate().map(|(i, &v)| (v, i)).collect();
        let (mut sum_w, mut sum_wh) = (vec![0f64; nodes.len()], vec![0f64; nodes.len()]);
        for &a in &anchors {
            let ha = hn[a as usize] as f64;
            for (i, d) in span_dijkstra(g, classes, &local, nodes.len(), a).into_iter().enumerate() {
                if d.is_finite() {
                    let w = 1.0 / d.max(0.01) as f64;
                    (sum_w[i], sum_wh[i]) = (sum_w[i] + w, sum_wh[i] + w * ha);
                }
            }
        }
        new_h.extend(inner.iter().map(|&v| {
            let i = local[&v];
            (v, if sum_w[i] > 0.0 { (sum_wh[i] / sum_w[i]) as f32 } else { f32::NAN })
        }));
    }
    for (v, h) in new_h {
        hn[v as usize] = h;
    }
    g.edges
        .iter()
        .enumerate()
        .map(|(e, ed)| classes[e] == Class::Span && anchored_root.contains(&dsu.find(ed.a)))
        .collect()
}
fn span_dijkstra(g: &WalkGraph, classes: &[Class], local: &FxHashMap<u32, usize>, len: usize, src: u32) -> Vec<f32> {
    use std::{cmp::Reverse, collections::BinaryHeap};
    let (mut dist, mut heap) = (vec![f32::INFINITY; len], BinaryHeap::from([Reverse((0u32, src))]));
    dist[local[&src]] = 0.0;
    while let Some(Reverse((dcm, u))) = heap.pop() {
        let d = dcm as f32 * 0.01;
        if d > dist[local[&u]] + 1e-3 {
            continue;
        }
        for &e in g.incident(u) {
            if classes[e as usize] != Class::Span {
                continue;
            }
            let v = g.edges[e as usize].other(u);
            let Some(&iv) = local.get(&v) else { continue };
            let nd = d + g.edge_len_m(e);
            if nd + 1e-3 < dist[iv] {
                dist[iv] = nd;
                heap.push(Reverse(((nd * 100.0) as u32, v)));
            }
        }
    }
    dist
}

/// Tiled GeoTIFF terrain model in Swiss LV95 (local file or HTTP range reader).
pub mod dem {
    use anyhow::{bail, ensure, Context, Result};
    use kante_core::LatLon;
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use serde::{Deserialize, Serialize};
    use std::{
        fs::File,
        io::{BufReader, Read, Seek},
        path::{Path, PathBuf},
        sync::atomic::{AtomicUsize, Ordering},
    };
    use tiff::{
        decoder::{Decoder, DecodingResult},
        tags::Tag,
    };

    /// Heights in metres at LV95 `(east, north)` points, `NaN` where unavailable.
    pub trait Terrain: Sync {
        fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32>;
    }

    /// WGS84 -> Swiss LV95 (east, north), swisstopo approximate formulas (~1 m).
    pub fn wgs84_to_lv95(p: &LatLon) -> (f64, f64) {
        let (phi, lam) = ((p.lat_deg() * 3600.0 - 169_028.66) / 10_000.0, (p.lon_deg() * 3600.0 - 26_782.5) / 10_000.0);
        let e =
            2_600_072.37 + 211_455.93 * lam - 10_938.51 * lam * phi - 0.36 * lam * phi * phi - 44.54 * lam * lam * lam;
        let n = 1_200_147.07 + 308_807.95 * phi + 3_745.25 * lam * lam + 76.63 * phi * phi - 194.56 * lam * lam * phi
            + 119.79 * phi * phi * phi;
        (e, n)
    }
    #[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
    pub struct Grid {
        pub e0: f64,
        pub n0: f64,
        pub px: f64,
        pub width: u32,
        pub height: u32,
        pub tile_w: u32,
        pub tile_h: u32,
    }
    impl Grid {
        #[inline]
        fn inside(&self, (e, n): (f64, f64)) -> Option<(f64, f64)> {
            let (x, y) = ((e - self.e0) / self.px - 0.5, (self.n0 - n) / self.px - 0.5);
            (x > -1.0 && y > -1.0 && x < self.width as f64 && y < self.height as f64).then_some((x, y))
        }
        fn tiles_across(&self) -> u32 {
            self.width.div_ceil(self.tile_w)
        }
        pub fn tiles(&self) -> u32 {
            self.tiles_across() * self.height.div_ceil(self.tile_h)
        }
        pub(crate) fn tile_of(&self, col: u32, row: u32) -> u32 {
            (row / self.tile_h) * self.tiles_across() + col / self.tile_w
        }
        fn corners(&self, x: f64, y: f64) -> [(u32, u32); 4] {
            let cl = |v: f64, max: u32| (v.max(0.0) as u32).min(max - 1);
            let ((c0, r0), (c1, r1)) = (
                (cl(x.floor(), self.width), cl(y.floor(), self.height)),
                (cl(x.floor() + 1.0, self.width), cl(y.floor() + 1.0, self.height)),
            );
            [(c0, r0), (c1, r0), (c0, r1), (c1, r1)]
        }
        pub fn pixels_at(&self, p: (f64, f64)) -> Option<[(u32, u32); 4]> {
            self.inside(p).map(|(x, y)| self.corners(x, y))
        }
        pub fn height(&self, p: (f64, f64), value: impl Fn(u32, u32) -> f32) -> f32 {
            let Some((x, y)) = self.inside(p) else { return f32::NAN };
            let (fx, fy) = ((x - x.floor()).clamp(0.0, 1.0) as f32, (y - y.floor()).clamp(0.0, 1.0) as f32);
            let (mut s, mut ws) = (0f32, 0f32);
            for ((c, r), w) in
                self.corners(x, y).into_iter().zip([(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy])
            {
                let h = value(c, r);
                if h.is_finite() && (-500.0..9000.0).contains(&h) {
                    (s, ws) = (s + h * w, ws + w);
                }
            }
            if ws > 1e-6 {
                s / ws
            } else {
                f32::NAN
            }
        }
    }
    #[derive(Clone, Debug)]
    pub enum Source {
        File(PathBuf),
        Url(String, u64),
    }
    trait ReadSeek: Read + Seek + Send {}
    impl<T: Read + Seek + Send> ReadSeek for T {}
    pub struct Dem {
        src: Source,
        pub grid: Grid,
        len: u64,
        failed: AtomicUsize,
    }
    pub struct Tile {
        pub w: u32,
        pub v: Vec<f32>,
    }
    impl Dem {
        pub fn open(path: &Path) -> Result<Dem> {
            let len = std::fs::metadata(path).with_context(|| format!("{}", path.display()))?.len();
            Dem::open_source(Source::File(path.to_path_buf()), len)
        }
        pub fn open_url(url: &str) -> Result<Dem> {
            let len = crate::http::Ranges::open(url)?.len();
            Dem::open_source(Source::Url(url.to_string(), len), len)
        }
        fn open_source(src: Source, len: u64) -> Result<Dem> {
            let mut d = decoder(&src)?;
            let ((width, height), (tile_w, tile_h)) = (d.dimensions()?, d.chunk_dimensions());
            let scale = d.get_tag_f64_vec(Tag::ModelPixelScaleTag).context("no pixel scale (not a GeoTIFF)")?;
            let tie = d.get_tag_f64_vec(Tag::ModelTiepointTag).context("no tie point (not a GeoTIFF)")?;
            ensure!(
                scale.len() >= 2 && tie.len() >= 6 && scale[0] > 0.0 && (scale[0] - scale[1]).abs() <= 1e-9,
                "unexpected georeferencing: scale {scale:?}, tie point {tie:?}"
            );
            ensure!(tie[0] == 0.0 && tie[1] == 0.0, "tie point not at the corner pixel: {tie:?}");
            ensure!(
                (2_000_000.0..3_000_000.0).contains(&tie[3]) && (1_000_000.0..2_000_000.0).contains(&tie[4]),
                "not in Swiss LV95: tie point {tie:?}"
            );
            ensure!(width > 0 && height > 0 && tile_w > 0 && tile_h > 0, "an empty image");
            ensure!(tile_w != width || height <= tile_h, "a striped TIFF: tiles needed");
            match d.colortype()? {
                tiff::ColorType::Gray(32) => {}
                c => bail!("heights as {c:?}, not 32-bit floats"),
            }
            let grid = Grid { e0: tie[3], n0: tie[4], px: scale[0], width, height, tile_w, tile_h };
            match d.read_chunk(grid.tiles() - 1) {
                Ok(DecodingResult::F32(_)) => Ok(Dem { src, grid, len, failed: AtomicUsize::new(0) }),
                Ok(_) => bail!("heights not as 32-bit floats"),
                Err(e) => bail!("its last tile cannot be read ({e}): cut short?"),
            }
        }
        pub fn identity(&self) -> String {
            let g = &self.grid;
            format!("{} × {} pixels of {} m from LV95 {} {}, {} bytes", g.width, g.height, g.px, g.e0, g.n0, self.len)
        }
        pub fn source(&self) -> &Source {
            &self.src
        }
        pub fn failed_tiles(&self) -> usize {
            self.failed.load(Ordering::Relaxed)
        }
        pub fn read_tiles(&self, tiles: &[u32]) -> Vec<(u32, Option<Tile>)> {
            let out: Vec<_> = tiles
                .par_iter()
                .with_min_len(8)
                .map_init(
                    || decoder(&self.src).ok(),
                    |d, &t| {
                        (
                            t,
                            d.as_mut().and_then(|d| {
                                let (w, _) = d.chunk_data_dimensions(t);
                                match d.read_chunk(t) {
                                    Ok(DecodingResult::F32(v)) => Some(Tile { w, v }),
                                    _ => None,
                                }
                            }),
                        )
                    },
                )
                .collect();
            self.failed.fetch_add(out.iter().filter(|t| t.1.is_none()).count(), Ordering::Relaxed);
            out
        }
    }
    fn decoder(src: &Source) -> Result<Decoder<Box<dyn ReadSeek>>> {
        let r: Box<dyn ReadSeek> = match src {
            Source::File(path) => {
                Box::new(BufReader::new(File::open(path).with_context(|| format!("{}", path.display()))?))
            }
            Source::Url(url, _) => Box::new(crate::http::Ranges::open(url)?),
        };
        Decoder::new(r).context("not a TIFF")
    }
    impl Terrain for Dem {
        fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32> {
            let (g, mut out) = (&self.grid, vec![f32::NAN; pts.len()]);
            let mut by_band: Vec<(u32, u32)> = pts
                .iter()
                .enumerate()
                .filter_map(|(i, &p)| {
                    g.inside(p).map(|(_, y)| ((y.floor().max(0.0) as u32).min(g.height - 1) / g.tile_h, i as u32))
                })
                .collect();
            by_band.sort_unstable();
            let (mut cache, mut k) = (FxHashMap::<u32, Tile>::default(), 0);
            while k < by_band.len() {
                let band = by_band[k].0;
                let end = by_band[k..].iter().position(|b| b.0 != band).map_or(by_band.len(), |p| k + p);
                let idx: Vec<u32> = by_band[k..end].iter().map(|b| b.1).collect();
                let mut need: Vec<u32> = idx
                    .iter()
                    .filter_map(|&i| g.pixels_at(pts[i as usize]))
                    .flatten()
                    .map(|(c, r)| g.tile_of(c, r))
                    .collect();
                crate::sort_dedup(&mut need);
                need.retain(|t| !cache.contains_key(t));
                for (t, tile) in self.read_tiles(&need) {
                    cache.insert(t, tile.unwrap_or(Tile { w: 0, v: Vec::new() }));
                }
                let value = |col, row| {
                    cache
                        .get(&g.tile_of(col, row))
                        .and_then(|t| t.v.get(((row % g.tile_h) * t.w + col % g.tile_w) as usize).copied())
                        .unwrap_or(f32::NAN)
                };
                for (&i, h) in
                    idx.iter().zip(idx.par_iter().map(|&i| g.height(pts[i as usize], value)).collect::<Vec<_>>())
                {
                    out[i as usize] = h;
                }
                cache.retain(|t, _| t / g.tiles_across() > band);
                k = end;
            }
            out
        }
    }
}

/// Sparse block-masked cache of DEM pixels read by the walking network (`terrain-v1`).
pub mod store {
    use crate::dem::{Dem, Grid, Terrain};
    use anyhow::Result;
    use kante_core::{flat::Arr, WalkGraph};
    use rayon::prelude::*;
    use serde::{Deserialize, Serialize};
    use std::sync::Mutex;
    pub const TERRAIN_SCHEMA: &str = "terrain-v1";
    const B: u32 = 8;
    const TILES_AT_ONCE: usize = 512;
    #[derive(Default, Serialize, Deserialize)]
    pub struct Store {
        pub source: String,
        pub grid: Grid,
        blocks: Arr<u32>,
        masks: Arr<u64>,
        first: Arr<u32>,
        values: Arr<f32>,
    }
    #[inline]
    pub(crate) fn key(g: &Grid, col: u32, row: u32) -> u64 {
        ((row / B) as u64 * g.width.div_ceil(B) as u64 + (col / B) as u64) << 6 | ((row % B) * B + col % B) as u64
    }
    #[inline]
    pub(crate) fn unkey(g: &Grid, k: u64) -> (u32, u32) {
        let (across, b, bit) = (g.width.div_ceil(B) as u64, k >> 6, (k & 63) as u32);
        (((b % across) as u32) * B + bit % B, ((b / across) as u32) * B + bit / B)
    }
    impl Store {
        pub fn len(&self) -> usize {
            self.values.len()
        }
        pub fn is_empty(&self) -> bool {
            self.values.is_empty()
        }
        #[inline]
        fn get_key(&self, k: u64) -> Option<f32> {
            let i = self.blocks.binary_search(&((k >> 6) as u32)).ok()?;
            let (m, bit) = (self.masks[i], k & 63);
            (m >> bit & 1 == 1)
                .then(|| self.values[self.first[i] as usize + (m & ((1u64 << bit) - 1)).count_ones() as usize])
        }
        #[inline]
        pub fn get(&self, col: u32, row: u32) -> Option<f32> {
            self.get_key(key(&self.grid, col, row))
        }
        pub(crate) fn from_keys(source: String, grid: Grid, keys: impl Iterator<Item = (u64, f32)>) -> Store {
            let mut s = Store { source, grid, ..Default::default() };
            for (k, v) in keys {
                let b = (k >> 6) as u32;
                if s.blocks.last() != Some(&b) {
                    s.blocks.push(b);
                    s.masks.push(0);
                    s.first.push(s.values.len() as u32);
                }
                *s.masks.last_mut().expect("pushed") |= 1 << (k & 63);
                s.values.push(v);
            }
            s
        }
    }
    impl Terrain for Store {
        fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32> {
            pts.par_iter().map(|&p| self.grid.height(p, |c, r| self.get(c, r).unwrap_or(f32::NAN))).collect()
        }
    }
    fn par_dedup(v: &mut Vec<u64>) {
        v.par_sort_unstable();
        v.dedup();
    }
    struct Collect<'a> {
        grid: &'a Grid,
        keys: Mutex<Vec<u64>>,
    }
    impl Terrain for Collect<'_> {
        fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32> {
            let g = self.grid;
            let mut k: Vec<u64> = pts
                .par_iter()
                .filter_map(|&p| g.pixels_at(p))
                .flat_map_iter(|px| px.map(|(c, r)| key(g, c, r)))
                .collect();
            par_dedup(&mut k);
            self.keys.lock().unwrap_or_else(|e| e.into_inner()).extend(k);
            vec![f32::NAN; pts.len()]
        }
    }
    pub fn needed(g: &WalkGraph, grid: &Grid) -> Vec<u64> {
        let c = Collect { grid, keys: Mutex::new(Vec::new()) };
        crate::build(g, &c);
        let mut k = c.keys.into_inner().unwrap_or_else(|e| e.into_inner());
        par_dedup(&mut k);
        k
    }
    pub struct Made {
        pub store: Store,
        pub kept: usize,
        pub read: usize,
        pub tiles: usize,
        pub missing: usize,
        pub changed: bool,
    }
    pub fn make(keys: &[u64], old: Option<&Store>, dem: Option<&Dem>) -> Result<Made> {
        let old = old.filter(|o| dem.is_none_or(|d| o.source == d.identity() && o.grid == d.grid));
        let Some(grid) = dem.map(|d| d.grid).or(old.map(|o| o.grid)) else {
            anyhow::bail!("no terrain model, and no heights kept from one")
        };
        let source = dem.map(|d| d.identity()).or(old.map(|o| o.source.clone())).unwrap_or_default();
        let (mut values, mut have) = (vec![f32::NAN; keys.len()], vec![false; keys.len()]);
        if let Some(o) = old {
            values.par_iter_mut().zip(have.par_iter_mut()).zip(keys.par_iter()).for_each(|((v, h), &k)| {
                if let Some(x) = o.get_key(k) {
                    (*v, *h) = (x, true);
                }
            });
        }
        let kept = have.iter().filter(|h| **h).count();
        let mut by_tile: Vec<(u32, u32)> = (0..keys.len() as u32)
            .into_par_iter()
            .filter(|&i| !have[i as usize])
            .map(|i| {
                let (c, r) = unkey(&grid, keys[i as usize]);
                (grid.tile_of(c, r), i)
            })
            .collect();
        by_tile.par_sort_unstable();
        let mut tiles: Vec<u32> = by_tile.iter().map(|t| t.0).collect();
        tiles.dedup();
        let mut read = 0;
        if let Some(d) = dem {
            let mut at = 0;
            for batch in tiles.chunks(TILES_AT_ONCE) {
                for (t, tile) in d.read_tiles(batch) {
                    let end = at + by_tile[at..].partition_point(|x| x.0 == t);
                    if let Some(tile) = tile {
                        for &(_, i) in &by_tile[at..end] {
                            let (c, r) = unkey(&grid, keys[i as usize]);
                            if let Some(&v) = tile.v.get(((r % grid.tile_h) * tile.w + c % grid.tile_w) as usize) {
                                (values[i as usize], have[i as usize], read) = (v, true, read + 1);
                            }
                        }
                    }
                    at = end;
                }
            }
        }
        let (missing, changed) = (keys.len() - kept - read, read > 0 || old.is_none_or(|o| o.len() != kept));
        let store = Store::from_keys(
            source,
            grid,
            keys.iter().zip(values.iter().zip(&have)).filter(|(_, (_, h))| **h).map(|(&k, (&v, _))| (k, v)),
        );
        Ok(Made { store, kept, read, tiles: tiles.len(), missing, changed })
    }
}

/// Seekable HTTP range reader with small LRU block cache for cloud-optimised GeoTIFFs.
pub mod http {
    use anyhow::{bail, Context, Result};
    use std::{
        io::{Read, Seek, SeekFrom},
        sync::OnceLock,
        time::Duration,
    };
    pub(crate) const BLOCK: u64 = 1 << 20;
    const KEEP: usize = 8;
    const TRIES: u32 = 4;
    fn agent() -> &'static ureq::Agent {
        static A: OnceLock<ureq::Agent> = OnceLock::new();
        A.get_or_init(|| {
            ureq::Agent::new_with_config(
                ureq::Agent::config_builder()
                    .user_agent("kante-prototype/0.1")
                    .http_status_as_error(false)
                    .max_redirects(5)
                    .timeout_connect(Some(Duration::from_secs(15)))
                    .timeout_global(Some(Duration::from_secs(120)))
                    .build(),
            )
        })
    }
    fn range(url: &str, from: u64, to: u64) -> Result<(Vec<u8>, u64)> {
        let mut last = None;
        for k in 0..TRIES {
            if k > 0 {
                std::thread::sleep(Duration::from_secs(1 << k));
            }
            let resp = match agent().get(url).header("Range", format!("bytes={}-{}", from, to - 1)).call() {
                Ok(r) => r,
                Err(e) => {
                    last = Some(anyhow::anyhow!("{url}: {e}"));
                    continue;
                }
            };
            let status = resp.status().as_u16();
            if status != 206 {
                last = Some(anyhow::anyhow!("{url}: status {status} to a range request"));
                if (500..600).contains(&status) || status == 429 {
                    continue;
                }
                break;
            }
            let cr = resp.headers().get("content-range").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
            let total = cr.rsplit('/').next().and_then(|t| t.trim().parse::<u64>().ok());
            let start =
                cr.strip_prefix("bytes ").and_then(|s| s.split('-').next()).and_then(|s| s.trim().parse::<u64>().ok());
            let (Some(total), Some(start)) = (total, start) else { bail!("{url}: no usable Content-Range ({cr:?})") };
            if start != from {
                bail!("{url}: asked for bytes from {from}, got from {start}");
            }
            match resp.into_body().with_config().limit(BLOCK + 1).read_to_vec() {
                Ok(v) if v.len() as u64 == to.min(total) - from => return Ok((v, total)),
                Ok(v) => {
                    last =
                        Some(anyhow::anyhow!("{url}: {} bytes where {} were asked for", v.len(), to.min(total) - from))
                }
                Err(e) => last = Some(anyhow::anyhow!("{url}: {e}")),
            }
        }
        Err(last.unwrap_or_else(|| anyhow::anyhow!("{url}: no answer")))
    }
    pub struct Ranges {
        url: String,
        len: u64,
        pos: u64,
        blocks: Vec<(u64, Vec<u8>)>,
    }
    impl Ranges {
        pub fn open(url: &str) -> Result<Ranges> {
            let (first, len) = range(url, 0, BLOCK).with_context(|| format!("{url}: cannot be read in ranges"))?;
            Ok(Ranges { url: url.to_string(), len, pos: 0, blocks: vec![(0, first)] })
        }
        pub fn len(&self) -> u64 {
            self.len
        }
        pub fn is_empty(&self) -> bool {
            self.len == 0
        }
        fn block(&mut self, b: u64) -> std::io::Result<&[u8]> {
            if let Some(i) = self.blocks.iter().position(|x| x.0 == b) {
                let x = self.blocks.remove(i);
                self.blocks.push(x);
            } else {
                let from = b * BLOCK;
                let (v, len) = range(&self.url, from, (from + BLOCK).min(self.len))
                    .map_err(|e| std::io::Error::other(format!("{e:#}")))?;
                if len != self.len {
                    return Err(std::io::Error::other(format!(
                        "{}: the file changed while it was read ({} bytes, then {len})",
                        self.url, self.len
                    )));
                }
                if self.blocks.len() >= KEEP {
                    self.blocks.remove(0);
                }
                self.blocks.push((b, v));
            }
            Ok(&self.blocks.last().expect("just pushed").1)
        }
    }
    impl Read for Ranges {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            if self.pos >= self.len || buf.is_empty() {
                return Ok(0);
            }
            let (b, at) = (self.pos / BLOCK, (self.pos % BLOCK) as usize);
            let block = self.block(b)?;
            let n = (block.len() - at).min(buf.len());
            buf[..n].copy_from_slice(&block[at..at + n]);
            self.pos += n as u64;
            Ok(n)
        }
    }
    impl Seek for Ranges {
        fn seek(&mut self, to: SeekFrom) -> std::io::Result<u64> {
            let p = match to {
                SeekFrom::Start(p) => Some(p),
                SeekFrom::End(d) => self.len.checked_add_signed(d),
                SeekFrom::Current(d) => self.pos.checked_add_signed(d),
            };
            self.pos =
                p.ok_or_else(|| std::io::Error::new(std::io::ErrorKind::InvalidInput, "seek before the start"))?;
            Ok(self.pos)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        dem::{Grid, Terrain},
        http::{Ranges, BLOCK},
        store::{key, unkey, Store},
    };
    use kante_core::{geo::LocalFrame, util::build_csr};
    use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
    fn pt(x: f32, y: f32) -> LatLon {
        LocalFrame::at_deg(46.948, 7.44).ll((x as f64, y as f64))
    }
    fn near(a: f32, b: f32, tol: f32) -> bool {
        (a - b).abs() <= tol
    }
    struct Fn(fn(f64, f64) -> f32);
    impl Terrain for Fn {
        fn heights(&self, pts: &[(f64, f64)]) -> Vec<f32> {
            let (e0, n0) = wgs84_to_lv95(&pt(0.0, 0.0));
            pts.iter().map(|&(e, n)| (self.0)(e - e0, n - n0)).collect()
        }
    }
    fn run_graph(
        pts: &[(f32, f32)],
        edges: &[(usize, usize, EdgeKind, u16)],
        f: fn(f64, f64) -> f32,
    ) -> (Vec<EdgeSlope>, SlopeStats) {
        let mut g = WalkGraph {
            names: [""].into_iter().collect(),
            node_flags: vec![0; pts.len()].into(),
            ..Default::default()
        };
        for &(x, y) in pts {
            g.nodes.push(pt(x, y));
        }
        for &(a, b, kind, flags) in edges {
            let (a, b, off) = (a as u32, b as u32, g.geom.len() as u32);
            g.geom.extend([g.nodes[a as usize], g.nodes[b as usize]]);
            let (len_dm, ov) =
                WalkEdge::pack_len_dm((g.nodes[a as usize].dist_m(&g.nodes[b as usize]) * 10.0).round() as u32);
            if let Some(dm) = ov {
                g.long_edge_len_dm.push([g.edges.len() as u32, dm]);
            }
            g.edges.push(WalkEdge {
                a,
                b,
                geom_off: off,
                name: 0,
                flags,
                len_dm,
                kind,
                level_a: LEVEL_NONE,
                level_b: LEVEL_NONE,
                steps: 0,
            });
            g.edge_way.push(0);
        }
        let (off, adj) = build_csr(g.nodes.len(), g.edges.iter().map(|e| (e.a, e.b)));
        (g.adj_off, g.adj) = (off.into(), adj.into());
        build(&g, &Fn(f))
    }
    #[test]
    fn lv95_and_store_roundtrip() {
        let (e, n) =
            wgs84_to_lv95(&LatLon::from_deg(46.0 + 2.0 / 60.0 + 38.87 / 3600.0, 8.0 + 43.0 / 60.0 + 49.79 / 3600.0));
        assert!((e - 2_699_999.76).abs() < 1.5 && (n - 1_099_999.97).abs() < 1.5, "{e} {n}");
        let grid = Grid { e0: 2_600_000.0, n0: 1_200_000.0, px: 10.0, width: 100, height: 50, tile_w: 16, tile_h: 16 };
        let (px, full) = ([(0, 0), (7, 0), (8, 0), (0, 7), (99, 49), (63, 20), (64, 20)], |c: u32, r: u32| {
            c as f32 * 1000.0 + r as f32
        });
        let mut keys: Vec<_> = px.iter().map(|&(c, r)| (key(&grid, c, r), full(c, r))).collect();
        keys.sort_by_key(|k| k.0);
        let s = Store::from_keys("m".into(), grid, keys.into_iter());
        assert_eq!((s.len(), s.get(1, 0), s.get(9, 49)), (px.len(), None, None));
        for &(c, r) in &px {
            assert_eq!((unkey(&grid, key(&grid, c, r)), s.get(c, r)), ((c, r), Some(full(c, r))), "{c} {r}");
        }
        let q = (2_600_000.0 + 10.0 * 7.6, 1_200_000.0 - 10.0 * 0.4);
        let mut k2: Vec<_> = grid.pixels_at(q).unwrap().iter().map(|&(c, r)| (key(&grid, c, r), full(c, r))).collect();
        k2.sort_by_key(|k| k.0);
        k2.dedup();
        assert_eq!(
            Store::from_keys("m".into(), grid, k2.into_iter()).heights(&[q])[0].to_bits(),
            grid.height(q, full).to_bits()
        );
    }
    #[test]
    fn http_ranges_read_and_seek() {
        let body: Vec<u8> = (0..(BLOCK as usize * 2 + 1000)).map(|i| (i * 7 % 251) as u8).collect();
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let (url, srv_body) = (format!("http://127.0.0.1:{}/dem.tif", l.local_addr().unwrap().port()), body.clone());
        std::thread::spawn(move || {
            for mut s in l.incoming().flatten() {
                let (mut r, mut range, mut line) = (BufReader::new(s.try_clone().unwrap()), None, String::new());
                while r.read_line(&mut line).unwrap_or(0) > 0 && line != "\r\n" {
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("range: bytes=") {
                        let (a, b) = v.trim().split_once('-').unwrap();
                        range = Some((a.parse::<usize>().unwrap(), b.parse::<usize>().unwrap()));
                    }
                    line.clear();
                }
                let (a, b) = range.unwrap();
                let (end, part) = (b.min(srv_body.len() - 1), &srv_body[a..=b.min(srv_body.len() - 1)]);
                let head = format!("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {a}-{end}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", srv_body.len(), part.len());
                let _ = s.write_all(head.as_bytes()).and_then(|_| s.write_all(part));
            }
        });
        let (mut r, mut buf, mut rest) = (Ranges::open(&url).unwrap(), vec![0u8; 30], Vec::new());
        assert_eq!(r.len(), body.len() as u64);
        r.seek(SeekFrom::Start(BLOCK - 10)).unwrap();
        r.read_exact(&mut buf).unwrap();
        r.seek(SeekFrom::End(-5)).unwrap();
        r.read_to_end(&mut rest).unwrap();
        assert_eq!((&buf[..], &rest[..]), (&body[BLOCK as usize - 10..BLOCK as usize + 20], &body[body.len() - 5..]));
    }
    #[test]
    fn ground_flat_indoor_and_even_ramp() {
        let (sl, st) = run_graph(&[(0., 0.), (0., 200.)], &[(0, 1, EdgeKind::Road, 0)], |_, n| 500.0 + 0.1 * n as f32);
        let x = sl[0];
        assert!(
            st.ground == 1
                && near(x.up_dm as f32 / 10.0, 20.0, 0.5)
                && x.down_dm <= 2
                && near(x.time_dm[0] as f32 / 10.0, 25.6, 1.0)
                && near(x.effort_dm[0] as f32 / 10.0, 80.0, 3.0)
                && x.time_dm[1] < x.time_dm[0] / 4
                && x.effort_dm[1] < 30
                && x.steep_dm[0] > 0
                && x.steep_dm[0] == x.steep_dm[1]
                && slopes_fingerprint(&Slopes::from_edges(&sl)) != 0,
            "{x:?}"
        );
        assert_eq!(
            run_graph(&[(0., 0.), (150., 40.)], &[(0, 1, EdgeKind::Footway, 0)], |_, _| 540.0).0[0],
            EdgeSlope::default()
        );
        assert_eq!(
            run_graph(
                &[(0., 0.), (0., 100.)],
                &[(0, 1, EdgeKind::Corridor, EF_INDOOR), (0, 1, EdgeKind::Platform, 0)],
                |_, n| 500.0 + 0.1 * n as f32
            )
            .0,
            [EdgeSlope::default(); 2]
        );
        let x = run_graph(&[(0., 0.), (0., 11.)], &[(0, 1, EdgeKind::Footway, 0)], |_, n| 500.0 + 0.06 * n as f32).0[0];
        assert!(x.steep_dm == [0, 0] && near(x.up_dm as f32 / 10.0, 0.66, 0.1), "{x:?}");
    }
    #[test]
    fn bridge_tunnel_and_stairs() {
        let span = |xs: [f32; 5], k, fl, f| {
            run_graph(&xs.map(|x| (x, 0.)), &[(0, 1, k, 0), (1, 2, k, fl), (2, 3, k, fl), (3, 4, k, 0)], f)
        };
        let (sl, st) = span([-120., -60., 0., 60., 120.], EdgeKind::Sidewalk, EF_BRIDGE, |x, _| {
            if x.abs() < 50.0 {
                470.0
            } else {
                500.0
            }
        });
        assert_eq!((st.spans, st.spans_unanchored, sl[1], sl[2]), (2, 0, EdgeSlope::default(), EdgeSlope::default()));
        let (sl, _) = span([-100., 0., 100., 200., 300.], EdgeKind::Footway, EF_TUNNEL, |x, _| {
            if x <= 0.5 {
                500.0
            } else if x >= 199.5 {
                510.0
            } else {
                580.0
            }
        });
        for t in [1, 2] {
            assert!(near(sl[t].up_dm as f32 / 10.0, 5.0, 0.3) && sl[t].down_dm == 0, "{:?}", sl[t]);
        }
        let (sl, st) = run_graph(
            &[(0., -50.), (0., 0.), (0., 12.), (0., 60.)],
            &[(0, 1, EdgeKind::Footway, 0), (1, 2, EdgeKind::Steps, EF_UP_AB), (2, 3, EdgeKind::Footway, 0)],
            |_, n| {
                if n < 0.0 {
                    500.0
                } else if n > 12.0 {
                    506.0
                } else {
                    500.0 + 0.5 * n as f32
                }
            },
        );
        let x = sl[1];
        assert!(
            st.stairs == 1
                && near(x.up_dm as f32 / 10.0, 6.0, 0.3)
                && x.time_dm == [0, 0]
                && near(x.effort_dm[0] as f32 / 10.0, 6.0 * STAIRS_EFFORT_PER_M, 2.0)
                && x.effort_dm[1] == 0,
            "{x:?}"
        );
    }
}
