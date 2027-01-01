//! Laying timetable patterns onto OpenStreetMap rails, tram tracks, roads, ferries and aerialways.
use anyhow::Result;
use kante_core::{
    flat::Arr,
    geo::{BBox, LatLon},
    util::Fnv,
    PatternIdx, StopIdx, Timetable,
};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Mutex};
macro_rules! cdef { ($v:vis $t:ty; $($n:ident = $e:expr),+ $(,)?) => { $($v const $n: $t = $e;)+ }; }
pub const SHAPES_SCHEMA: &str = "shapes-v1";
pub const NONE: u32 = u32::MAX;
pub use matcher::{HOP_LINE, HOP_NET, HOP_STRAIGHT};
#[derive(Serialize, Deserialize, Default)]
pub struct Shapes {
    pub timetable: u64,
    pub pattern_shape: Arr<u32>,
    pub shape_off: Arr<u32>,
    pub shape_hops: Arr<u32>,
    pub relation: Arr<i64>,
    pub hop_off: Arr<u32>,
    pub pts: Arr<LatLon>,
    pub hop_kind: Arr<u8>,
    #[serde(skip)]
    pub hop_m: Arr<f32>,
    /// Where the lines are loaded in blocks (in a browser), in place of `hop_off` and `pts`.
    #[serde(skip)]
    pub lazy: Option<Lazy>,
}

/// The lines of `BLOCK` hops: where each ends in the points.
pub type Block = (Vec<u32>, Vec<LatLon>);
pub const BLOCK: usize = 64;

#[inline(always)]
fn put_varu32(out: &mut Vec<u8>, mut v: u32) {
    while v >= 0x80 {
        out.push((v as u8) | 0x80);
        v >>= 7;
    }
    out.push(v as u8);
}

#[inline(always)]
fn put_vari32(out: &mut Vec<u8>, v: i32) {
    put_varu32(out, ((v << 1) ^ (v >> 31)) as u32);
}

#[inline(always)]
fn get_varu32(d: &[u8], at: &mut usize) -> Result<u32> {
    let i = *at;
    if i < d.len() {
        let b0 = d[i];
        if b0 < 0x80 {
            *at = i + 1;
            return Ok(b0 as u32);
        }
        if i + 1 < d.len() {
            let b1 = d[i + 1];
            if b1 < 0x80 {
                *at = i + 2;
                return Ok(((b0 & 0x7f) as u32) | ((b1 as u32) << 7));
            }
        }
    }
    let (mut val, mut shift) = (0u32, 0u32);
    loop {
        anyhow::ensure!(*at < d.len(), "shape block truncated");
        let b = d[*at];
        *at += 1;
        val |= ((b & 0x7f) as u32) << shift;
        if b < 0x80 {
            return Ok(val);
        }
        shift += 7;
        anyhow::ensure!(shift < 32, "shape block varint overflow");
    }
}

#[inline(always)]
fn get_vari32(d: &[u8], at: &mut usize) -> Result<i32> {
    let u = get_varu32(d, at)?;
    Ok(((u >> 1) as i32) ^ -((u & 1) as i32))
}

/// Encode a `Block` with an index of per-hop byte lengths so `LazyBlock` decodes ONLY the requested hops.
pub fn encode_block((ends, pts): &Block) -> Vec<u8> {
    let n_hops = ends.len();
    let mut hop_bufs: Vec<Vec<u8>> = Vec::with_capacity(n_hops);
    let mut prev_end = 0usize;
    let mut total_body = 0usize;
    for &e in ends {
        let e = e as usize;
        let slice = &pts[prev_end..e];
        prev_end = e;
        let mut hb = Vec::with_capacity(slice.len() * 4 + 4);
        put_varu32(&mut hb, slice.len() as u32);
        let (mut llat, mut llon) = (0i32, 0i32);
        for p in slice {
            put_vari32(&mut hb, p.lat.wrapping_sub(llat));
            put_vari32(&mut hb, p.lon.wrapping_sub(llon));
            (llat, llon) = (p.lat, p.lon);
        }
        total_body += hb.len();
        hop_bufs.push(hb);
    }
    let mut out = Vec::with_capacity(n_hops * 2 + total_body + 8);
    put_varu32(&mut out, n_hops as u32);
    for hb in &hop_bufs {
        put_varu32(&mut out, hb.len() as u32);
    }
    for hb in hop_bufs {
        out.extend_from_slice(&hb);
    }
    out
}

fn decode_hop_slice(slice: &[u8]) -> Result<Box<[LatLon]>> {
    let mut at = 0usize;
    let n_pts = get_varu32(slice, &mut at)? as usize;
    let mut pts = Vec::with_capacity(n_pts);
    let (mut llat, mut llon) = (0i32, 0i32);
    for _ in 0..n_pts {
        llat = llat.wrapping_add(get_vari32(slice, &mut at)?);
        llon = llon.wrapping_add(get_vari32(slice, &mut at)?);
        pts.push(LatLon { lat: llat, lon: llon });
    }
    Ok(pts.into_boxed_slice())
}

/// Inflated shape block supporting O(1) lazy per-hop decoding (decodes only hops actually drawn).
pub struct DecodedBlock {
    buf: Box<[u8]>,
    offs: Box<[u32]>,
    hops: Box<[std::sync::OnceLock<Box<[LatLon]>>]>,
}

impl DecodedBlock {
    pub fn parse(buf: Vec<u8>) -> Result<Self> {
        let mut at = 0usize;
        let n_hops = get_varu32(&buf, &mut at)? as usize;
        let mut lens = Vec::with_capacity(n_hops);
        for _ in 0..n_hops {
            lens.push(get_varu32(&buf, &mut at)?);
        }
        let mut offs = Vec::with_capacity(n_hops + 1);
        let mut cur = at as u32;
        offs.push(cur);
        for l in lens {
            cur = cur.checked_add(l).ok_or_else(|| anyhow::anyhow!("shape block offset overflow"))?;
            offs.push(cur);
        }
        anyhow::ensure!(cur as usize == buf.len(), "shape block length mismatch");
        let hops = std::iter::repeat_with(std::sync::OnceLock::new).take(n_hops).collect::<Vec<_>>().into_boxed_slice();
        Ok(Self { buf: buf.into_boxed_slice(), offs: offs.into_boxed_slice(), hops })
    }
    pub fn from_block((ends, pts): Block) -> Self {
        let n_hops = ends.len();
        let mut hops = Vec::with_capacity(n_hops);
        let mut prev = 0usize;
        for e in ends {
            let e = e as usize;
            let cell = std::sync::OnceLock::new();
            let _ = cell.set(pts[prev..e].to_vec().into_boxed_slice());
            hops.push(cell);
            prev = e;
        }
        Self { buf: Box::default(), offs: Box::default(), hops: hops.into_boxed_slice() }
    }
    #[inline]
    pub fn hop(&self, i: usize) -> &[LatLon] {
        let Some(slot) = self.hops.get(i) else { return &[] };
        slot.get_or_init(|| {
            let a = self.offs[i] as usize;
            let b = self.offs[i + 1] as usize;
            decode_hop_slice(&self.buf[a..b]).unwrap_or_default()
        })
        .as_ref()
    }
}

pub struct LazyBlock {
    raw: Mutex<Option<(Box<[u8]>, fn(&[u8]) -> Result<DecodedBlock>)>>,
    ready: std::sync::OnceLock<Option<DecodedBlock>>,
}
impl LazyBlock {
    pub fn ready(block: Block) -> Self {
        let ready = std::sync::OnceLock::new();
        let _ = ready.set(Some(DecodedBlock::from_block(block)));
        Self { raw: Mutex::new(None), ready }
    }
    pub fn raw(bytes: Box<[u8]>, decode: fn(&[u8]) -> Result<DecodedBlock>) -> Self {
        Self { raw: Mutex::new(Some((bytes, decode))), ready: std::sync::OnceLock::new() }
    }
    #[inline]
    pub fn get(&self) -> Option<&DecodedBlock> {
        self.ready
            .get_or_init(|| {
                let (bytes, decode) = self.raw.lock().unwrap().take()?;
                decode(&bytes).ok()
            })
            .as_ref()
    }
}
pub struct Lazy {
    pub ground: std::sync::Arc<kante_core::Ground>,
    pub blocks: Vec<Option<LazyBlock>>,
}
impl Lazy {
    fn hop(&self, h: usize) -> &[LatLon] {
        let Some(db) = self.blocks[h / BLOCK].as_ref().and_then(LazyBlock::get) else {
            self.ground.want(format!("shapes/{}", h / BLOCK));
            return &[];
        };
        db.hop(h % BLOCK)
    }
}
pub fn fingerprint(tt: &Timetable) -> u64 {
    let mut h = Fnv(tt.stops_fingerprint() ^ 0x9e37_79b9_7f4a_7c15);
    h.mix(tt.patterns.len() as u64);
    for p in &tt.patterns {
        h.mix(p.line as u64);
        h.mix(p.n_stops as u64);
    }
    for &s in &tt.pattern_stops {
        h.mix(s as u64);
    }
    for l in &tt.lines {
        h.mix(l.mode as u64);
        h.bytes(l.name.as_bytes());
    }
    h.0
}
pub struct Piece {
    pub pts: Vec<LatLon>,
    pub at: Vec<u32>,
    pub straight: bool,
}
impl Shapes {
    pub fn is_empty(&self) -> bool {
        self.hop_kind.is_empty()
    }
    pub fn measure(&mut self) {
        self.hop_m =
            (0..self.hop_kind.len() as u32).map(|h| kante_core::geo::polyline::length_m(self.hop(h))).collect();
    }
    pub fn shape_of(&self, p: PatternIdx) -> Option<u32> {
        self.pattern_shape.get(p as usize).copied().filter(|&s| s != NONE)
    }
    fn hops_of(&self, s: u32) -> &[u32] {
        &self.shape_hops[self.shape_off[s as usize] as usize..self.shape_off[s as usize + 1] as usize]
    }
    /// Collect unloaded `shapes/{block}` indices needed to draw `pattern` from stop `from` to `to`.
    pub fn missing_blocks(&self, pattern: PatternIdx, from: usize, to: usize, out: &mut Vec<usize>) {
        let Some(lazy) = &self.lazy else { return };
        let Some(shape) = self.shape_of(pattern) else { return };
        let hops = self.hops_of(shape);
        let end = to.min(hops.len());
        for &h in &hops[from.min(end)..end] {
            let b = h as usize / BLOCK;
            if lazy.blocks.get(b).is_some_and(Option::is_none) {
                out.push(b);
            }
        }
    }
    pub fn blocks(&self) -> impl Iterator<Item = Block> + '_ {
        let n = self.hop_kind.len();
        (0..n).step_by(BLOCK).map(move |a| {
            let (b, from) = ((a + BLOCK).min(n), self.hop_off[a]);
            (
                (a..b).map(|h| self.hop_off[h + 1] - from).collect(),
                self.pts[from as usize..self.hop_off[b] as usize].to_vec(),
            )
        })
    }
    /// Reorder unique hops by `(mode_tier, morton(midpoint))` so rides along the same mode and
    /// corridor share tiny shape blocks and delta-encode tightly in `base.bin`.
    pub fn reorder_for_client(&self, tt: &Timetable) -> Shapes {
        let n_hops = self.hop_kind.len();
        if n_hops == 0 {
            return Shapes {
                timetable: self.timetable,
                pattern_shape: self.pattern_shape.clone(),
                shape_off: self.shape_off.clone(),
                shape_hops: self.shape_hops.clone(),
                relation: self.relation.clone(),
                hop_off: self.hop_off.clone(),
                pts: self.pts.clone(),
                hop_kind: self.hop_kind.clone(),
                hop_m: self.hop_m.clone(),
                lazy: None,
            };
        }
        let mut tier = vec![2u8; n_hops];
        for (p, &s) in self.pattern_shape.iter().enumerate() {
            if s == NONE {
                continue;
            }
            let mode = tt.lines[tt.patterns[p].line as usize].mode;
            let t = match mode {
                kante_core::Mode::Rail | kante_core::Mode::RackRail | kante_core::Mode::Metro => 0u8,
                kante_core::Mode::Tram
                | kante_core::Mode::Boat
                | kante_core::Mode::Funicular
                | kante_core::Mode::Cableway
                | kante_core::Mode::Lift => 1u8,
                _ => 2u8,
            };
            for &h in self.hops_of(s) {
                let slot = &mut tier[h as usize];
                if t < *slot {
                    *slot = t;
                }
            }
        }
        fn part1by1(mut n: u32) -> u32 {
            n &= 0xFFFF;
            n = (n | (n << 8)) & 0x00FF_00FF;
            n = (n | (n << 4)) & 0x0F0F_0F0F;
            n = (n | (n << 2)) & 0x3333_3333;
            (n | (n << 1)) & 0x5555_5555
        }
        let morton = |h: usize| -> u32 {
            let pts = &self.pts[self.hop_off[h] as usize..self.hop_off[h + 1] as usize];
            let p = if pts.is_empty() { LatLon::NONE } else { pts[pts.len() / 2] };
            let y = ((p.lat - 440_000_000).clamp(0, 120_000_000) / 1832) as u32;
            let x = ((p.lon - 40_000_000).clamp(0, 160_000_000) / 2442) as u32;
            part1by1(x) | (part1by1(y) << 1)
        };
        let mut keys: Vec<(u8, u32, u32)> = (0..n_hops).map(|h| (tier[h], morton(h), h as u32)).collect();
        keys.sort_unstable();
        let mut remap = vec![0u32; n_hops];
        let mut hop_off = Vec::with_capacity(n_hops + 1);
        let mut pts = Vec::with_capacity(self.pts.len());
        let mut hop_kind = Vec::with_capacity(n_hops);
        let mut hop_m = Vec::with_capacity(self.hop_m.len());
        hop_off.push(0u32);
        for (new_h, &(_, _, old_h)) in keys.iter().enumerate() {
            let old = old_h as usize;
            remap[old] = new_h as u32;
            pts.extend_from_slice(&self.pts[self.hop_off[old] as usize..self.hop_off[old + 1] as usize]);
            hop_off.push(pts.len() as u32);
            hop_kind.push(self.hop_kind[old]);
            if !self.hop_m.is_empty() {
                hop_m.push(self.hop_m[old]);
            }
        }
        let shape_hops: Vec<u32> = self.shape_hops.iter().map(|&h| remap[h as usize]).collect();
        Shapes {
            timetable: self.timetable,
            pattern_shape: self.pattern_shape.clone(),
            shape_off: self.shape_off.clone(),
            shape_hops: shape_hops.into(),
            relation: self.relation.clone(),
            hop_off: hop_off.into(),
            pts: pts.into(),
            hop_kind: hop_kind.into(),
            hop_m: hop_m.into(),
            lazy: None,
        }
    }
    pub fn hop(&self, h: u32) -> &[LatLon] {
        if let Some(l) = &self.lazy {
            return l.hop(h as usize);
        }
        &self.pts[self.hop_off[h as usize] as usize..self.hop_off[h as usize + 1] as usize]
    }
    pub fn relation_of(&self, p: PatternIdx) -> i64 {
        self.shape_of(p).map_or(0, |s| self.relation[s as usize])
    }
    pub fn piece_len(&self, p: PatternIdx, from: usize, to: usize) -> Option<f32> {
        let hops = self.hops_of(self.shape_of(p)?);
        if from >= to || to > hops.len() || self.hop_m.len() != self.hop_kind.len() {
            return None;
        }
        hops[from..to]
            .iter()
            .try_fold(0.0, |m, &h| (self.hop_kind[h as usize] != HOP_STRAIGHT).then(|| m + self.hop_m[h as usize]))
    }
    pub fn anchor(&self, p: PatternIdx, pos: usize) -> Option<LatLon> {
        let hops = self.hops_of(self.shape_of(p)?);
        if pos < hops.len() {
            self.hop(hops[pos]).first().copied()
        } else if pos == hops.len() && pos > 0 {
            self.hop(hops[pos - 1]).last().copied()
        } else {
            None
        }
    }
    pub fn piece(&self, p: PatternIdx, from: usize, to: usize) -> Option<Piece> {
        let hops = self.hops_of(self.shape_of(p)?);
        if from >= to || to > hops.len() {
            return None;
        }
        // Visiting a missing hop requests its block. Collect all missing blocks in one round.
        let mut missing = false;
        for &h in &hops[from..to] {
            missing |= self.hop(h).is_empty();
        }
        if missing {
            return None;
        }
        let (mut pts, mut at, mut straight) = (Vec::new(), vec![0u32], false);
        for &h in &hops[from..to] {
            let q = self.hop(h);
            pts.extend_from_slice(&q[usize::from(!pts.is_empty() && pts.last() == q.first())..]);
            at.push(pts.len() as u32 - 1);
            straight |= self.hop_kind[h as usize] == HOP_STRAIGHT;
        }
        Some(Piece { pts, at, straight })
    }
    fn all_hop_boxes(&self) -> Vec<BBox> {
        (0..self.hop_kind.len() as u32)
            .map(|h| {
                let mut b = BBox::empty();
                for q in self.hop(h) {
                    b.extend(q);
                }
                b
            })
            .collect()
    }
    pub fn pattern_boxes(&self) -> Vec<BBox> {
        let boxes = self.all_hop_boxes();
        self.pattern_shape
            .iter()
            .map(|&s| {
                let mut b = BBox::empty();
                if s != NONE {
                    for &h in self.hops_of(s) {
                        for q in [&boxes[h as usize].min, &boxes[h as usize].max] {
                            b.extend(q);
                        }
                    }
                }
                b
            })
            .collect()
    }
    pub fn hop_boxes(&self, tt: &Timetable) -> (Vec<BBox>, Vec<u32>) {
        let (boxes, mut of) = (self.all_hop_boxes(), vec![NONE; tt.pattern_stops.len()]);
        for (pi, pat) in tt.patterns.iter().enumerate() {
            if let Some(hops) =
                self.shape_of(pi as PatternIdx).map(|s| self.hops_of(s)).filter(|h| h.len() + 1 == pat.n_stops as usize)
            {
                of[pat.stops_off as usize..pat.stops_off as usize + hops.len()].copy_from_slice(hops);
            }
        }
        (boxes, of)
    }
    pub fn hop_on_network(&self, p: PatternIdx, pos: usize) -> bool {
        self.shape_of(p)
            .and_then(|s| self.hops_of(s).get(pos).copied())
            .is_some_and(|h| self.hop_kind[h as usize] != HOP_STRAIGHT)
    }
    pub fn borrow(
        &self,
        tt: &Timetable,
        mode: Option<kante_core::Mode>,
        line: &str,
        a: StopIdx,
        b: StopIdx,
    ) -> Option<(PatternIdx, usize)> {
        let (want, mut best) = (net::norm_ref(line), None::<(bool, PatternIdx, usize)>);
        for &(p, pos) in tt.stop_patterns(a) {
            let (pos, l) = (pos as usize, &tt.lines[tt.patterns[p as usize].line as usize]);
            if tt.pattern_stops(p).get(pos + 1) != Some(&b) || Some(l.mode) != mode || !self.hop_on_network(p, pos) {
                continue;
            }
            let own = !want.is_empty() && net::norm_ref(&l.name) == want;
            if best.is_none_or(|x| own && !x.0) {
                best = Some((own, p, pos));
            }
        }
        best.map(|x| (x.1, x.2))
    }
}

/// Google's encoded polyline (precision 5: ~1 m), latitude first.
pub fn encode(pts: impl IntoIterator<Item = LatLon>) -> String {
    kante_core::geo::polyline::encode(
        pts.into_iter().map(|q| ((q.lat as f64 / 100.0).round() as i32, (q.lon as f64 / 100.0).round() as i32)),
    )
}
#[derive(Default, Debug)]
pub struct BuildStats {
    pub patterns: usize,
    pub laid_out: usize,
    pub shapes: usize,
    pub with_relation: usize,
    pub hops: [usize; 3],
    pub unique_hops: usize,
    pub points: usize,
    pub straight_off_map: usize,
    pub straight_other: usize,
    pub straight_m: f64,
    pub all_m: f64,
    pub snap_p50: f32,
    pub snap_p95: f32,
    pub samples: Vec<String>,
}
pub struct Input {
    pub timetable: u64,
    pub stops: Vec<(LatLon, String, kante_core::Precision, String)>,
    pub group_of: Vec<u32>,
    pub groups: Vec<(kante_core::Mode, String, Vec<StopIdx>)>,
}
impl Input {
    pub fn of(tt: &Timetable) -> Input {
        let (mut index, mut group_of, mut groups) = (FxHashMap::default(), vec![NONE; tt.patterns.len()], Vec::new());
        for p in 0..tt.patterns.len() as PatternIdx {
            let (line, ps) = (&tt.lines[tt.patterns[p as usize].line as usize], tt.pattern_stops(p));
            if matcher::profile(line.mode).is_none() || ps.len() < 2 {
                continue;
            }
            group_of[p as usize] =
                *index.entry((line.mode as u8, net::norm_ref(&line.name), ps)).or_insert_with(|| {
                    groups.push((line.mode, line.name.clone(), ps.to_vec()));
                    groups.len() as u32 - 1
                });
        }
        let stops = tt
            .stops
            .iter()
            .map(|s| (s.pos, s.label.clone(), s.precision, tt.stations[s.station as usize].name.clone()))
            .collect();
        Input { timetable: fingerprint(tt), stops, group_of, groups }
    }
}
fn pool_hop(out: &mut Shapes, pool_ix: &mut FxHashMap<(Vec<LatLon>, u8), u32>, q: &[LatLon], kind: u8) -> u32 {
    let next = pool_ix.len() as u32;
    *pool_ix.entry((q.to_vec(), kind)).or_insert_with_key(|(q, _)| {
        out.pts.extend_from_slice(q);
        out.hop_off.push(out.pts.len() as u32);
        out.hop_kind.push(kind);
        next
    })
}
pub fn build(tt: &Timetable, pbfs: &[PathBuf], threads: usize) -> Result<(Shapes, BuildStats)> {
    build_input(Input::of(tt), pbfs, threads)
}
pub fn build_input(input: Input, pbfs: &[PathBuf], threads: usize) -> Result<(Shapes, BuildStats)> {
    let (t0, net, Input { timetable, stops, group_of, groups }) = (std::time::Instant::now(), net::load(pbfs)?, input);
    eprintln!("   {} patterns, {} to lay out", group_of.len(), groups.len());
    let (pool, scratches) = (
        rayon::ThreadPoolBuilder::new().num_threads(threads.max(1)).build()?,
        Mutex::new(Vec::<matcher::Scratch>::new()),
    );
    let mut out = Shapes { timetable, shape_off: vec![0].into(), hop_off: vec![0].into(), ..Default::default() };
    let mut st = BuildStats { patterns: group_of.len(), shapes: groups.len(), ..Default::default() };
    let (mut snaps, mut pool_ix) = (Vec::new(), FxHashMap::default());
    const CHUNK: usize = 4096;
    for (c, chunk) in groups.chunks(CHUNK).enumerate() {
        let results: Vec<matcher::Matched> = pool.install(|| {
            use rayon::prelude::*;
            chunk
                .par_iter()
                .map(|(mode, line, stop_ix)| {
                    let mut s = scratches.lock().unwrap().pop().unwrap_or_else(|| matcher::Scratch::new(&net));
                    let prof = matcher::profile(*mode).expect("laid-out modes have a profile");
                    let ins: Vec<_> = stop_ix
                        .iter()
                        .map(|&i| matcher::StopIn {
                            pos: stops[i as usize].0,
                            label: &stops[i as usize].1,
                            precision: stops[i as usize].2,
                        })
                        .collect();
                    let rel = matcher::pick_relation(&net, &prof, &net::norm_ref(line), &ins).map(|r| r.0);
                    let m = matcher::match_pattern(&net, &prof, &mut s, &ins, rel);
                    scratches.lock().unwrap().push(s);
                    m
                })
                .collect()
        });
        for (k, m) in results.iter().enumerate() {
            let (mode, line, stop_ix) = &groups[c * CHUNK + k];
            let ll: Vec<LatLon> = m.pts.iter().map(|q| LatLon::from_xy(q[0], q[1])).collect();
            for (h, &kind) in m.hops.iter().enumerate() {
                let (a, b) = (m.at[h] as usize, m.at[h + 1] as usize);
                let len: f64 = m.pts[a..=b].windows(2).map(|w| net::dist(w[0], w[1]) as f64).sum();
                (st.hops[kind as usize], st.all_m) = (st.hops[kind as usize] + 1, st.all_m + len);
                if kind == HOP_STRAIGHT {
                    st.straight_m += len;
                    if m.off_map[h] || m.off_map[h + 1] {
                        st.straight_off_map += 1;
                    } else {
                        st.straight_other += 1;
                        if st.samples.len() < 40 && st.straight_other % 97 == 1 {
                            let (sa, sb) = (&stops[stop_ix[h] as usize], &stops[stop_ix[h + 1] as usize]);
                            st.samples.push(format!(
                                "{} {} {} ({:.5},{:.5}) -> {} ({:.5},{:.5}) {:.0} m",
                                mode.as_str(),
                                line,
                                sa.3,
                                sa.0.lat_deg(),
                                sa.0.lon_deg(),
                                sb.3,
                                sb.0.lat_deg(),
                                sb.0.lon_deg(),
                                sa.0.dist_m(&sb.0)
                            ));
                        }
                    }
                }
                let id = pool_hop(&mut out, &mut pool_ix, &ll[a..=b], kind);
                out.shape_hops.push(id);
            }
            out.shape_off.push(out.shape_hops.len() as u32);
            out.relation.push(m.relation);
            st.with_relation += usize::from(m.relation != 0);
            snaps.extend(
                m.snap_m
                    .iter()
                    .zip(stop_ix)
                    .filter(|&(&d, &i)| stops[i as usize].2 == kante_core::Precision::Edge && d.is_finite())
                    .map(|(&d, _)| d),
            );
        }
        let done = (c * CHUNK + chunk.len()) as u64;
        if done / 20000 != (c * CHUNK) as u64 / 20000 {
            eprintln!("   {done} of {} laid out ({:.0}s)", groups.len(), t0.elapsed().as_secs_f32());
        }
    }
    drop(scratches);
    (st.unique_hops, st.points, out.pattern_shape) = (out.hop_kind.len(), out.pts.len(), group_of.into());
    st.laid_out = out.pattern_shape.iter().filter(|&&s| s != NONE).count();
    snaps.sort_by(f32::total_cmp);
    if !snaps.is_empty() {
        (st.snap_p50, st.snap_p95) = (snaps[snaps.len() / 2], snaps[snaps.len() * 95 / 100]);
    }
    Ok((out, st))
}

/// OSM vehicle network (rails, tram tracks, bus roads, ferries, aerialways) and PTv2 route relations.
pub mod net {
    use anyhow::{Context, Result};
    use kante_core::geo::{planar, LatLon};
    use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::path::PathBuf;
    cdef!(pub u8;
        MOTORWAY = 0, TRUNK = 1, PRIMARY = 2, SECONDARY = 3, TERTIARY = 4, UNCLASSIFIED = 5, RESIDENTIAL = 6,
        LIVING = 7, SERVICE = 8, BUSWAY = 9, TRACK = 10, RAIL = 11, NARROW = 12, LIGHT = 13, TRAM = 14,
        SUBWAY = 15, FUNI = 16, FERRY = 17, AERIAL = 18,
        F_FWD = 1, F_BWD = 2, F_FWD_WRONG = 4, F_BWD_WRONG = 8, F_PENAL = 16,
        RK_BUS = 1, RK_TRAM = 2, RK_TRAIN = 4, RK_SUBWAY = 8, RK_FERRY = 16, RK_FUNI = 32, RK_AERIAL = 64,
    );
    pub const NCLASS: usize = 19;
    pub const NO_TRACK: u32 = u32::MAX;
    pub fn route_kind(route: &str) -> u8 {
        match route {
            "bus" | "trolleybus" | "coach" | "share_taxi" | "minibus" => RK_BUS,
            "tram" => RK_TRAM,
            "train" => RK_TRAIN,
            "subway" | "light_rail" | "monorail" => RK_SUBWAY,
            "ferry" => RK_FERRY,
            "funicular" => RK_FUNI,
            "aerialway" | "gondola" | "cable_car" | "chair_lift" => RK_AERIAL,
            _ => 0,
        }
    }
    pub fn norm_ref(s: &str) -> String {
        s.chars().filter(|c| !c.is_whitespace() && *c != '-' && *c != '_').flat_map(char::to_uppercase).collect()
    }
    pub fn norm_track(s: &str) -> String {
        let t = s.trim().trim_start_matches('0');
        let t = if t.is_empty() && !s.trim().is_empty() { "0" } else { t };
        t.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_uppercase).collect()
    }
    pub struct RouteRel {
        pub id: i64,
        pub kind: u8,
        pub line_ref: String,
    }
    pub struct Net {
        pub node_xy: Vec<[f32; 2]>,
        pub ea: Vec<u32>,
        pub eb: Vec<u32>,
        pub e_len: Vec<f32>,
        pub e_class: Vec<u8>,
        pub e_flags: Vec<u8>,
        pub e_way: Vec<u32>,
        pub e_geom: Vec<u32>,
        pub pts: Vec<[f32; 2]>,
        pub adj_off: Vec<u32>,
        pub adj: Vec<u32>,
        pub way_track: Vec<u32>,
        pub tracks: Vec<String>,
        pub way_kinds: Vec<u8>,
        pub rels: Vec<RouteRel>,
        pub rel_mem_off: Vec<u32>,
        pub rel_mem: Vec<u32>,
        pub way_rel_off: Vec<u32>,
        pub way_rel: Vec<(u32, u32)>,
        pub grid: Grid,
    }
    pub struct Grid {
        pub x0: f32,
        pub y0: f32,
        pub cell: f32,
        pub nx: usize,
        pub ny: usize,
        pub off: Vec<u32>,
        pub items: Vec<(u32, u32)>,
    }
    fn build_csr<T: Copy + Default>(
        n: usize,
        each: impl Fn(&mut dyn FnMut(usize, T)),
        what: &str,
    ) -> Result<(Vec<u32>, Vec<T>)> {
        let mut off = vec![0u32; n + 1];
        each(&mut |k, _| off[k + 1] += 1);
        for i in 0..n {
            off[i + 1] = off[i + 1].checked_add(off[i]).with_context(|| format!("{what} exceeds u32::MAX"))?;
        }
        let (mut fill, mut items) = (off.clone(), vec![T::default(); off[n] as usize]);
        each(&mut |k, v| {
            (items[fill[k] as usize], fill[k]) = (v, fill[k] + 1);
        });
        Ok((off, items))
    }
    impl Grid {
        pub fn build(ne: usize, e_geom: &[u32], pts: &[[f32; 2]]) -> Grid {
            let cell = 100.0;
            if ne == 0 || pts.is_empty() {
                return Grid { x0: 0.0, y0: 0.0, cell, nx: 0, ny: 0, off: vec![0], items: Vec::new() };
            }
            let (x0, y0, x1, y1) = pts.iter().fold((f32::MAX, f32::MAX, f32::MIN, f32::MIN), |b, p| {
                (b.0.min(p[0]), b.1.min(p[1]), b.2.max(p[0]), b.3.max(p[1]))
            });
            let (nx, ny) = (((x1 - x0) / cell) as usize + 1, ((y1 - y0) / cell) as usize + 1);
            let (off, items) = build_csr(
                nx * ny,
                |f| {
                    let c = |v: f32, v0: f32, n: usize| (((v - v0) / cell).floor().max(0.0) as usize).min(n - 1);
                    for e in 0..ne {
                        for (s, w) in pts[e_geom[e] as usize..e_geom[e + 1] as usize].windows(2).enumerate() {
                            for y in c(w[0][1].min(w[1][1]), y0, ny)..=c(w[0][1].max(w[1][1]), y0, ny) {
                                for x in c(w[0][0].min(w[1][0]), x0, nx)..=c(w[0][0].max(w[1][0]), x0, nx) {
                                    f(y * nx + x, (e as u32, s as u32));
                                }
                            }
                        }
                    }
                },
                "shapes grid items",
            )
            .expect("shapes grid items exceed u32::MAX");
            Grid { x0, y0, cell, nx, ny, off, items }
        }
        #[inline]
        pub fn cx(&self, x: f32) -> usize {
            (((x - self.x0) / self.cell).floor().max(0.0) as usize).min(self.nx - 1)
        }
        #[inline]
        pub fn cy(&self, y: f32) -> usize {
            (((y - self.y0) / self.cell).floor().max(0.0) as usize).min(self.ny - 1)
        }
        pub fn around(&self, p: [f32; 2], r: f32, mut f: impl FnMut(u32, u32)) {
            if self.nx == 0 {
                return;
            }
            for y in self.cy(p[1] - r)..=self.cy(p[1] + r) {
                for x in self.cx(p[0] - r)..=self.cx(p[0] + r) {
                    let c = y * self.nx + x;
                    for &(e, s) in &self.items[self.off[c] as usize..self.off[c + 1] as usize] {
                        f(e, s);
                    }
                }
            }
        }
    }
    #[inline]
    pub fn project(p: [f32; 2], a: [f32; 2], b: [f32; 2]) -> (f32, f32) {
        let (t, _, d) = planar::project(p.into(), a.into(), b.into());
        (d, t)
    }
    #[inline]
    pub fn dist(a: [f32; 2], b: [f32; 2]) -> f32 {
        planar::dist(a.into(), b.into())
    }
    pub fn xy(p: &LatLon) -> [f32; 2] {
        [p.xy().0, p.xy().1]
    }
    impl Net {
        pub fn n_edges(&self) -> usize {
            self.ea.len()
        }
        #[inline]
        pub fn geom(&self, e: usize) -> &[[f32; 2]] {
            &self.pts[self.e_geom[e] as usize..self.e_geom[e + 1] as usize]
        }
        #[inline]
        pub fn leaving(&self, n: u32) -> &[u32] {
            &self.adj[self.adj_off[n as usize] as usize..self.adj_off[n as usize + 1] as usize]
        }
        #[inline]
        pub fn de_nodes(&self, de: u32) -> (u32, u32) {
            let e = (de >> 1) as usize;
            if de & 1 == 0 {
                (self.ea[e], self.eb[e])
            } else {
                (self.eb[e], self.ea[e])
            }
        }
        pub fn de_heading(&self, de: u32, at_end: bool) -> [f32; 2] {
            let g = self.geom((de >> 1) as usize);
            let (n, end) = (g.len(), if (de & 1 == 0) == at_end { g.len() - 1 } else { 0 });
            let other = |k: usize| if end == 0 { k } else { n - 1 - k };
            let k = (1..n).find(|&k| g[other(k)] != g[end]).unwrap_or(1);
            let (p, q) = if at_end { (g[other(k)], g[end]) } else { (g[end], g[other(k)]) };
            let (dx, dy) = (q[0] - p[0], q[1] - p[1]);
            let l = (dx * dx + dy * dy).sqrt().max(1e-6);
            [dx / l, dy / l]
        }
        pub fn offset_of(&self, e: usize, seg: usize, t: f32) -> f32 {
            let g = self.geom(e);
            (0..seg).map(|k| dist(g[k], g[k + 1])).sum::<f32>() + t * dist(g[seg], g[seg + 1])
        }
        pub fn cut(&self, e: usize, from: f32, to: f32, out: &mut Vec<[f32; 2]>) {
            let (g, lo, hi, mut acc, mut part) = (self.geom(e), from.min(to), from.max(to), 0.0f32, Vec::new());
            let lerp = |a: [f32; 2], b: [f32; 2], m: f32, acc: f32, l: f32| {
                let t = if l > 0.0 { ((m - acc) / l).clamp(0.0, 1.0) } else { 0.0 };
                [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]
            };
            for (k, w) in g.windows(2).enumerate() {
                let (l, last) = (dist(w[0], w[1]), k + 2 == g.len());
                if part.is_empty() && (acc + l >= lo || last) {
                    part.push(lerp(w[0], w[1], lo, acc, l));
                }
                if acc + l > lo && acc + l < hi && !last {
                    part.push(w[1]);
                }
                if acc + l >= hi || last {
                    part.push(lerp(w[0], w[1], hi, acc, l));
                    break;
                }
                acc += l;
            }
            if from > to {
                part.reverse();
            }
            out.extend(part);
        }
    }
    fn for_each_block<T: Send>(
        pbfs: &[PathBuf],
        f: impl Fn(usize, &PrimitiveBlock) -> Vec<T> + Sync + Send,
    ) -> Result<Vec<T>> {
        let mut out = Vec::new();
        for (fi, pbf) in pbfs.iter().enumerate() {
            let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
            let res: Result<Vec<Vec<T>>> = reader
                .par_bridge()
                .map(|b| {
                    Ok(match b?.decode()? {
                        BlobDecode::OsmData(blk) => f(fi, &blk),
                        _ => Vec::new(),
                    })
                })
                .collect();
            out.extend(res?.into_iter().flatten());
        }
        Ok(out)
    }
    struct RelRaw {
        id: i64,
        kind: u8,
        line_ref: String,
        ways: Vec<i64>,
    }
    pub(crate) struct WayRec {
        pub id: i64,
        pub class: u8,
        pub flags: u8,
        pub track: String,
        pub refs: Vec<i64>,
    }
    mod way_tags {
        kante_core::osm_tags! {
            pub struct WayTags<'a> {
                highway: "highway", railway: "railway", route: "route", aerialway: "aerialway", oneway: "oneway",
                junction: "junction", access: "access", vehicle: "vehicle", motor_vehicle: "motor_vehicle",
                bus: "bus", psv: "psv", service: "service", track: "railway:track_ref", area: "area",
                r_oneway: "railway:oneway", t_oneway: "oneway:tram", constr: "construction", c_rail: "construction:railway",
                ow_bus: "oneway:bus", ow_psv: "oneway:psv", bw: "busway", bw_l: "busway:left", bw_r: "busway:right", bw_b: "busway:both",
                lb_b: "lanes:bus:backward", lp_b: "lanes:psv:backward", bb: "bus:backward", pb: "psv:backward",
            }
        }
    }
    pub(crate) fn classify<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>, kinds: u8) -> (Vec<(u8, u8)>, String) {
        let (t, mut out, both) = (way_tags::WayTags::collect(tags), Vec::new(), F_FWD | F_BWD);
        if t.area == "yes" {
            return (out, String::new());
        }
        let constr = if !t.c_rail.is_empty() { t.c_rail } else { t.constr };
        let (railway, rebuilt) =
            if t.railway == "construction" && !constr.is_empty() { (constr, true) } else { (t.railway, false) };
        let rail_class = match railway {
            "rail" => Some(RAIL),
            "narrow_gauge" => Some(NARROW),
            "light_rail" | "monorail" => Some(LIGHT),
            "tram" => Some(TRAM),
            "subway" => Some(SUBWAY),
            "funicular" => Some(FUNI),
            _ => None,
        };
        if let Some(c) = rail_class {
            let mut f = both | if matches!(t.service, "yard" | "siding" | "spur") || rebuilt { F_PENAL } else { 0 };
            if c == TRAM {
                match [t.t_oneway, t.r_oneway, t.oneway].into_iter().find(|s| !s.is_empty()).unwrap_or("") {
                    "yes" | "true" | "1" => f |= F_BWD_WRONG,
                    "-1" | "reverse" => f |= F_FWD_WRONG,
                    _ => {}
                }
            }
            out.push((c, f));
        }
        if t.route == "ferry" {
            out.push((FERRY, both));
        }
        if matches!(t.aerialway, "cable_car" | "gondola" | "mixed_lift" | "chair_lift" | "funicular") {
            out.push((AERIAL, both));
        }
        let yes = |v: &str| matches!(v, "yes" | "designated" | "official" | "permissive");
        let bus_ok = yes(t.bus) || yes(t.psv) || kinds & RK_BUS != 0;
        let road_class = match t.highway {
            "motorway" | "motorway_link" => Some(MOTORWAY),
            "trunk" | "trunk_link" => Some(TRUNK),
            "primary" | "primary_link" => Some(PRIMARY),
            "secondary" | "secondary_link" => Some(SECONDARY),
            "tertiary" | "tertiary_link" => Some(TERTIARY),
            "unclassified" | "road" => Some(UNCLASSIFIED),
            "residential" => Some(RESIDENTIAL),
            "living_street" => Some(LIVING),
            "service" => Some(SERVICE),
            "busway" | "bus_guideway" => Some(BUSWAY),
            "pedestrian" if bus_ok => Some(LIVING),
            "track" | "path" | "footway" | "cycleway" if bus_ok => Some(TRACK),
            _ => None,
        };
        if let Some(c) = road_class {
            let no = |v: &str| matches!(v, "no" | "private");
            let restricted = !bus_ok && (no(t.access) || no(t.vehicle) || no(t.motor_vehicle) || t.bus == "no");
            let roundabout = matches!(t.junction, "roundabout" | "circular");
            let contra = t.ow_bus == "no"
                || t.ow_psv == "no"
                || !t.lb_b.is_empty()
                || !t.lp_b.is_empty()
                || [t.bw, t.bw_l, t.bw_r, t.bw_b].iter().any(|&v| matches!(v, "opposite_lane" | "opposite"))
                || [t.bb, t.pb].iter().any(|&v| matches!(v, "yes" | "designated"));
            let dir = match t.oneway {
                "yes" | "true" | "1" => 1,
                "-1" | "reverse" => -1,
                "no" | "false" | "0" => 0,
                _ => i32::from(t.highway == "motorway" || roundabout),
            };
            let strict = c == MOTORWAY || roundabout;
            let mut f = match (dir, contra && !strict, strict) {
                (0, _, _) | (_, true, _) => both,
                (1, _, true) => F_FWD,
                (1, _, false) => both | F_BWD_WRONG,
                (_, _, true) => F_BWD,
                (_, _, false) => both | F_FWD_WRONG,
            };
            if restricted || (c == SERVICE && matches!(t.service, "parking_aisle" | "driveway" | "drive-through")) {
                f |= F_PENAL;
            }
            out.push((c, f));
        }
        (out, if rail_class.is_some() { norm_track(t.track.split(';').next().unwrap_or("")) } else { String::new() })
    }
    pub(crate) fn first_file_ways(mut v: Vec<(usize, WayRec)>) -> Vec<WayRec> {
        v.sort_unstable_by(|a, b| a.1.id.cmp(&b.1.id).then(a.0.cmp(&b.0)).then(a.1.class.cmp(&b.1.class)));
        let (mut out, mut first) = (Vec::with_capacity(v.len()), (i64::MIN, 0usize));
        for (f, w) in v {
            if w.id != first.0 {
                first = (w.id, f);
            } else if f != first.1 || out.last().is_some_and(|l: &WayRec| l.class == w.class) {
                continue;
            }
            out.push(w);
        }
        out
    }
    pub(crate) fn first_file_pos(n: usize, found: impl IntoIterator<Item = (u32, [f32; 2])>) -> Vec<[f32; 2]> {
        let mut pos = vec![[f32::NAN; 2]; n];
        for (i, p) in found {
            if pos[i as usize][0].is_nan() {
                pos[i as usize] = p;
            }
        }
        pos
    }
    fn assemble_net(
        pos: &[[f32; 2]],
        ways: &[(u8, u8, String, Vec<u32>)],
        rels: Vec<(RouteRel, Vec<u32>)>,
    ) -> Result<Net> {
        let mut uses = vec![0u8; pos.len()];
        for (_, _, _, wi) in ways {
            for &i in wi.iter().chain([&wi[0], wi.last().unwrap()]) {
                uses[i as usize] = uses[i as usize].saturating_add(1);
            }
        }
        let (mut node_of, mut node_xy) = (vec![u32::MAX; pos.len()], Vec::new());
        let (mut ea, mut eb, mut e_len, mut e_class, mut e_flags, mut e_way) =
            (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new());
        let (mut e_geom, mut pts, mut tracks, mut track_ix) =
            (vec![0u32], Vec::new(), Vec::new(), FxHashMap::default());
        let way_track: Vec<u32> = ways
            .iter()
            .map(|(_, _, tr, _)| {
                if tr.is_empty() {
                    NO_TRACK
                } else {
                    *track_ix.entry(tr.as_str()).or_insert_with(|| {
                        tracks.push(tr.clone());
                        tracks.len() as u32 - 1
                    })
                }
            })
            .collect();
        let mut emit = |s: u32, t: u32, len: f32, class: u8, flags: u8, wn: u32, chain: &[[f32; 2]]| -> Result<()> {
            let mut junc = |i: u32| {
                if node_of[i as usize] == u32::MAX {
                    node_of[i as usize] = node_xy.len() as u32;
                    node_xy.push(pos[i as usize]);
                }
                node_of[i as usize]
            };
            ea.push(junc(s));
            eb.push(junc(t));
            e_len.push(len);
            e_class.push(class);
            e_flags.push(flags);
            e_way.push(wn);
            pts.extend_from_slice(chain);
            e_geom.push(u32::try_from(pts.len()).context("shapes geometry points exceed u32::MAX")?);
            Ok(())
        };
        for (wn, (class, flags, _, wi)) in ways.iter().enumerate() {
            let (mut start, mut chain, mut len) = (None, Vec::new(), 0.0f32);
            for (k, &i) in wi.iter().enumerate() {
                let p = pos[i as usize];
                if p[0].is_nan() {
                    if let (Some(s), true) = (start, chain.len() >= 2) {
                        emit(s, wi[k - 1], len, *class, *flags, wn as u32, &chain)?;
                    }
                    (start, len) = (None, 0.0);
                    chain.clear();
                    continue;
                }
                if let Some(&q) = chain.last() {
                    len += dist(q, p);
                }
                start.get_or_insert(i);
                chain.push(p);
                if chain.len() >= 2 && (uses[i as usize] >= 2 || k + 1 == wi.len()) {
                    let s = start.unwrap();
                    if s != i || len > 0.0 {
                        emit(s, i, len.max(0.01), *class, *flags, wn as u32, &chain)?;
                    }
                    (start, len) = (Some(i), 0.0);
                    chain.clear();
                    chain.push(p);
                }
            }
        }
        let (ne, nn, nw) = (ea.len(), node_xy.len(), ways.len());
        anyhow::ensure!(
            ne < (u32::MAX / 2) as usize && nn < u32::MAX as usize && pts.len() <= u32::MAX as usize,
            "shapes network exceeds u32 limits"
        );
        let (adj_off, adj) = build_csr(
            nn,
            |f| {
                for e in 0..ne {
                    f(ea[e] as usize, (e as u32) << 1);
                    f(eb[e] as usize, (e as u32) << 1 | 1);
                }
            },
            "shapes adj",
        )?;
        let (mut out_rels, mut rel_mem_off, mut rel_mem, mut way_kinds) =
            (Vec::with_capacity(rels.len()), vec![0u32], Vec::new(), vec![0u8; nw]);
        for (r, members) in rels {
            for &w in &members {
                way_kinds[w as usize] |= r.kind;
            }
            rel_mem.extend(members);
            rel_mem_off.push(u32::try_from(rel_mem.len()).context("shapes rel_mem exceeds u32::MAX")?);
            out_rels.push(r);
        }
        let (way_rel_off, way_rel) = build_csr(
            nw,
            |f| {
                for ri in 0..out_rels.len() {
                    for (p, &w) in rel_mem[rel_mem_off[ri] as usize..rel_mem_off[ri + 1] as usize].iter().enumerate() {
                        f(w as usize, (ri as u32, p as u32));
                    }
                }
            },
            "shapes way_rel",
        )?;
        let grid = Grid::build(ne, &e_geom, &pts);
        Ok(Net {
            node_xy,
            ea,
            eb,
            e_len,
            e_class,
            e_flags,
            e_way,
            e_geom,
            pts,
            adj_off,
            adj,
            way_track,
            tracks,
            way_kinds,
            rels: out_rels,
            rel_mem_off,
            rel_mem,
            way_rel_off,
            way_rel,
            grid,
        })
    }
    pub fn load(pbfs: &[PathBuf]) -> Result<Net> {
        let t0 = std::time::Instant::now();
        let mut rels: Vec<RelRaw> = for_each_block(pbfs, |_, block| {
            block
                .groups()
                .flat_map(|g| g.relations())
                .filter_map(|r| {
                    let (mut ty, mut route, mut rf) = ("", "", "");
                    for (k, val) in r.tags() {
                        match k {
                            "type" => ty = val,
                            "route" => route = val,
                            "ref" => rf = val,
                            _ => {}
                        }
                    }
                    let kind = if ty == "route" { route_kind(route) } else { 0 };
                    if kind == 0 {
                        return None;
                    }
                    let ways: Vec<i64> = r
                        .members()
                        .filter(|m| {
                            m.member_type == RelMemberType::Way && !m.role().unwrap_or("").starts_with("platform")
                        })
                        .map(|m| m.member_id)
                        .collect();
                    (!ways.is_empty()).then(|| RelRaw { id: r.id(), kind, line_ref: norm_ref(rf), ways })
                })
                .collect()
        })?;
        rels.sort_by_key(|r| r.id);
        rels.dedup_by_key(|r| r.id);
        let mut member_kinds: Vec<(i64, u8)> =
            rels.iter().flat_map(|r| r.ways.iter().map(move |&w| (w, r.kind))).collect();
        member_kinds.sort_unstable();
        member_kinds.dedup();
        let kinds_of = |id: i64| {
            member_kinds[member_kinds.partition_point(|x| x.0 < id)..]
                .iter()
                .take_while(|x| x.0 == id)
                .fold(0, |a, x| a | x.1)
        };
        eprintln!("   {} route relations ({:.1}s)", rels.len(), t0.elapsed().as_secs_f32());
        let ways = first_file_ways(for_each_block(pbfs, |fi, block| {
            let mut v = Vec::new();
            for w in block.groups().flat_map(|g| g.ways()) {
                let (cls, track) = classify(w.tags(), kinds_of(w.id()));
                let refs: Vec<i64> = if cls.is_empty() { continue } else { w.refs().collect() };
                if refs.len() >= 2 {
                    for (class, flags) in cls {
                        v.push((fi, WayRec { id: w.id(), class, flags, track: track.clone(), refs: refs.clone() }));
                    }
                }
            }
            v
        })?);
        drop(member_kinds);
        anyhow::ensure!(ways.len() < u32::MAX as usize, "shapes network has {} ways, exceeding u32::MAX", ways.len());
        eprintln!("   {} way records ({:.1}s)", ways.len(), t0.elapsed().as_secs_f32());
        let mut ids: Vec<i64> = ways.iter().flat_map(|w| w.refs.iter().copied()).collect();
        ids.par_sort_unstable();
        ids.dedup();
        let (n, ids_ref) = (ids.len(), &ids);
        anyhow::ensure!(n < u32::MAX as usize, "shapes network has {n} unique OSM nodes, exceeding u32::MAX");
        let found = for_each_block(pbfs, |_, block| {
            let mut v = Vec::new();
            let mut add = |id: i64, lat: f64, lon: f64| {
                if let Ok(i) = ids_ref.binary_search(&id) {
                    v.push((i as u32, xy(&LatLon::from_deg(lat, lon))));
                }
            };
            for g in block.groups() {
                for nd in g.dense_nodes() {
                    add(nd.id(), nd.lat(), nd.lon());
                }
                for nd in g.nodes() {
                    add(nd.id(), nd.lat(), nd.lon());
                }
            }
            v
        })?;
        let pos = first_file_pos(n, found);
        eprintln!("   {} nodes ({:.1}s)", n, t0.elapsed().as_secs_f32());
        let way_ids: Vec<i64> = ways.iter().map(|w| w.id).collect();
        let norm_ways: Vec<_> = ways
            .into_par_iter()
            .map(|w| (w.class, w.flags, w.track, w.refs.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect()))
            .collect();
        drop(ids);
        let norm_rels: Vec<_> = rels
            .into_iter()
            .map(|r| {
                let mem = r
                    .ways
                    .into_iter()
                    .flat_map(|w| {
                        let i = way_ids.partition_point(|&x| x < w);
                        way_ids[i..]
                            .iter()
                            .enumerate()
                            .take_while(move |(_, &wid)| wid == w)
                            .map(move |(j, _)| (i + j) as u32)
                    })
                    .collect();
                (RouteRel { id: r.id, kind: r.kind, line_ref: r.line_ref }, mem)
            })
            .collect();
        let net = assemble_net(&pos, &norm_ways, norm_rels)?;
        eprintln!(
            "   network: {} junctions, {} edges, {} points, {} route relations; {:.1}s",
            net.node_xy.len(),
            net.ea.len(),
            net.pts.len(),
            net.rels.len(),
            t0.elapsed().as_secs_f32()
        );
        Ok(net)
    }

    #[cfg(test)]
    pub fn from_parts(
        points: &[[f32; 2]],
        ways: &[(u8, u8, &str, Vec<usize>)],
        rels: &[(u8, &str, Vec<usize>)],
    ) -> Net {
        let norm_ways: Vec<_> = ways
            .iter()
            .map(|(c, f, tr, idx)| (*c, *f, norm_track(tr), idx.iter().map(|&i| i as u32).collect()))
            .collect();
        let norm_rels: Vec<_> = rels
            .iter()
            .enumerate()
            .map(|(ri, (k, rf, ws))| {
                (
                    RouteRel { id: ri as i64 + 1, kind: *k, line_ref: norm_ref(rf) },
                    ws.iter().map(|&w| w as u32).collect(),
                )
            })
            .collect();
        assemble_net(points, &norm_ways, norm_rels).unwrap()
    }
}

/// HMM / Viterbi map matcher laying a stop sequence onto the directed edge network.
pub mod matcher {
    use crate::net::*;
    use kante_core::{geo::LatLon, Mode, Precision, Stop};
    use std::{cmp::Reverse, collections::BinaryHeap};
    cdef!(pub f32; ON_LINE = 0.4, ON_MODE = 0.85);
    cdef!(pub u8; HOP_NET = 0, HOP_LINE = 1, HOP_STRAIGHT = 2);
    cdef!(u32; NONE = u32::MAX, SEED = u32::MAX - 1, MAX_POPS = 3_000_000);
    cdef!(f32; MARGIN = 1000.0, SEARCH_MARGIN = 600.0);
    cdef!(usize; PAGE_BITS = 10, PAGE = 1 << PAGE_BITS, KEEP_PAGES = 256);
    pub struct Profile {
        pub speed: [f32; NCLASS],
        pub wrong_way: f32,
        pub penal: f32,
        pub radius: f32,
        pub radius_far: f32,
        pub max_cands: usize,
        pub snap_cost: f32,
        pub vmax: f32,
        pub v_typ: f32,
        pub max_turn_cos: f32,
        pub reversal: f32,
        pub rel_kinds: u8,
        pub tracks: bool,
        pub cover_r: f32,
        pub gap: f32,
    }
    fn mk_profile(
        speeds: &[(u8, f32)],
        (wrong_way, penal, radius, radius_far, max_cands, snap_cost): (f32, f32, f32, f32, usize, f32),
        (vmax, v_typ, max_turn_cos, reversal, rel_kinds, tracks, cover_r, gap): (
            f32,
            f32,
            f32,
            f32,
            u8,
            bool,
            f32,
            f32,
        ),
    ) -> Profile {
        let mut speed = [0f32; NCLASS];
        for &(c, v) in speeds {
            speed[c as usize] = v;
        }
        Profile {
            speed,
            wrong_way,
            penal,
            radius,
            radius_far,
            max_cands,
            snap_cost,
            vmax,
            v_typ,
            max_turn_cos,
            reversal,
            rel_kinds,
            tracks,
            cover_r,
            gap,
        }
    }
    pub fn profile(mode: Mode) -> Option<Profile> {
        let tc = |deg: f32| deg.to_radians().cos();
        Some(match mode {
            Mode::Bus | Mode::OnDemand => mk_profile(
                &[
                    (MOTORWAY, 25.),
                    (TRUNK, 22.),
                    (PRIMARY, 15.),
                    (SECONDARY, 13.5),
                    (TERTIARY, 12.),
                    (UNCLASSIFIED, 9.),
                    (RESIDENTIAL, 6.5),
                    (LIVING, 3.),
                    (SERVICE, 4.),
                    (BUSWAY, 12.),
                    (TRACK, 3.),
                ],
                (20., 3., 70., 250., 8, 0.5),
                (25., 8., tc(165.), 300., RK_BUS, false, 40., 600.),
            ),
            Mode::Rail | Mode::RackRail => mk_profile(
                &[(RAIL, 30.), (NARROW, 25.), (LIGHT, 15.), (TRAM, 4.), (SUBWAY, 4.), (FUNI, 3.)],
                (1., 3., 120., 400., 12, 0.2),
                (45., 20., tc(100.), 300., RK_TRAIN | RK_SUBWAY, true, 100., 900.),
            ),
            Mode::Tram => mk_profile(
                &[(TRAM, 10.), (LIGHT, 10.), (NARROW, 8.), (SUBWAY, 8.), (RAIL, 4.)],
                (4., 3., 60., 200., 8, 0.4),
                (20., 7., tc(120.), 600., RK_TRAM | RK_SUBWAY, false, 40., 600.),
            ),
            Mode::Metro => mk_profile(
                &[(SUBWAY, 12.), (LIGHT, 10.), (RAIL, 8.), (NARROW, 8.), (TRAM, 5.), (FUNI, 5.)],
                (1., 3., 120., 300., 8, 0.2),
                (20., 10., tc(120.), 300., RK_SUBWAY | RK_TRAIN, true, 80., 600.),
            ),
            Mode::Funicular => mk_profile(
                &[(FUNI, 5.), (RAIL, 3.), (NARROW, 3.), (LIGHT, 3.), (AERIAL, 2.)],
                (1., 3., 120., 300., 6, 0.1),
                (12., 5., tc(120.), 0., RK_FUNI | RK_TRAIN, false, 80., 300.),
            ),
            Mode::Boat => mk_profile(
                &[(FERRY, 8.)],
                (1., 1., 800., 1500., 8, 0.02),
                (12., 6., -1., 0., RK_FERRY, false, 600., 600.),
            ),
            Mode::Cableway => mk_profile(
                &[(AERIAL, 6.)],
                (1., 1., 150., 400., 6, 0.1),
                (12., 6., tc(120.), 0., RK_AERIAL, false, 150., 120.),
            ),
            Mode::Lift | Mode::Other => return None,
        })
    }
    pub struct StopIn<'a> {
        pub pos: LatLon,
        pub label: &'a str,
        pub precision: Precision,
    }
    impl<'a> StopIn<'a> {
        pub fn of(s: &'a Stop) -> Self {
            StopIn { pos: s.pos, label: &s.label, precision: s.precision }
        }
    }
    pub struct Matched {
        pub pts: Vec<[f32; 2]>,
        pub at: Vec<u32>,
        pub hops: Vec<u8>,
        pub relation: i64,
        pub snap_m: Vec<f32>,
        pub off_map: Vec<bool>,
    }
    #[derive(Clone, Copy)]
    struct Cand {
        edge: u32,
        dir: u8,
        off: f32,
        pt: [f32; 2],
        emis: f32,
        d: f32,
    }
    impl Cand {
        #[inline]
        fn de(self) -> u32 {
            self.edge << 1 | self.dir as u32
        }
        #[inline]
        fn rem(self, len: f32) -> f32 {
            if self.dir == 0 {
                len - self.off
            } else {
                self.off
            }
        }
        #[inline]
        fn lead(self, len: f32) -> f32 {
            if self.dir == 0 {
                self.off
            } else {
                len - self.off
            }
        }
    }
    #[derive(Clone, Copy, Default)]
    struct EdgeState {
        dist: f32,
        len_m: f32,
        prev: u32,
        stamp: u32,
        tgt: u32,
        src: u16,
    }
    static ZERO_STATE: EdgeState = EdgeState { dist: 0.0, len_m: 0.0, prev: 0, stamp: 0, tgt: 0, src: 0 };
    pub struct Scratch {
        pages: Vec<Option<Box<[EdgeState; PAGE]>>>,
        used: Vec<u32>,
        live_pages: Vec<usize>,
        cur: u32,
        way_line: Vec<u64>,
        way_line_set: Vec<u32>,
    }
    impl Scratch {
        pub fn new(net: &Net) -> Self {
            let np = (net.n_edges() * 2).div_ceil(PAGE);
            Scratch {
                pages: vec![None; np],
                used: vec![0; np],
                live_pages: Vec::new(),
                cur: 0,
                way_line: vec![0u64; net.way_track.len().div_ceil(64).max(1)],
                way_line_set: Vec::new(),
            }
        }
        fn set_way_line(&mut self, net: &Net, relation: Option<u32>) {
            for &w in &self.way_line_set {
                self.way_line[(w >> 6) as usize] = 0;
            }
            self.way_line_set.clear();
            if let Some(ri) = relation {
                for &w in &net.rel_mem[net.rel_mem_off[ri as usize] as usize..net.rel_mem_off[ri as usize + 1] as usize]
                {
                    let (wi, bit) = ((w >> 6) as usize, 1u64 << (w & 63));
                    if self.way_line[wi] & bit == 0 {
                        self.way_line[wi] |= bit;
                        self.way_line_set.push(w);
                    }
                }
            }
        }
        #[inline]
        fn has_way_line(&self, w: u32) -> bool {
            !self.way_line_set.is_empty() && (self.way_line[(w >> 6) as usize] >> (w & 63)) & 1 != 0
        }
        fn next_round(&mut self) -> u32 {
            if self.live_pages.len() > KEEP_PAGES {
                let (cur, pages, used, mut kept) = (self.cur, &mut self.pages, &self.used, 0usize);
                self.live_pages.retain(|&pi| {
                    let keep = used[pi] == cur && kept < KEEP_PAGES;
                    if keep {
                        kept += 1;
                    } else {
                        pages[pi] = None;
                    }
                    keep
                });
            }
            self.cur = self.cur.wrapping_add(1);
            if self.cur == 0 {
                for &pi in &self.live_pages {
                    (self.pages[pi], self.used[pi]) = (None, 0);
                }
                self.live_pages.clear();
                self.cur = 1;
            }
            self.cur
        }
        #[inline]
        fn get(&self, du: usize) -> &EdgeState {
            self.pages[du >> PAGE_BITS].as_ref().map_or(&ZERO_STATE, |p| &p[du & (PAGE - 1)])
        }
        #[inline]
        fn get_mut(&mut self, du: usize) -> &mut EdgeState {
            let pi = du >> PAGE_BITS;
            self.used[pi] = self.cur;
            let slot = self.pages[pi].get_or_insert_with(|| {
                self.live_pages.push(pi);
                Box::new([ZERO_STATE; PAGE])
            });
            &mut slot[du & (PAGE - 1)]
        }
        #[inline]
        fn relax(
            &mut self,
            heap: &mut BinaryHeap<Reverse<(u32, u32, u32)>>,
            cur: u32,
            de: u32,
            (g, f, len_m): (f32, f32, f32),
            (prev, src): (u32, u16),
        ) {
            let st = self.get_mut(de as usize);
            if st.stamp != cur || g < st.dist {
                (st.stamp, st.dist, st.len_m, st.prev, st.src) = (cur, g, len_m, prev, src);
                heap.push(Reverse((f.to_bits(), g.to_bits(), de)));
            }
        }
    }
    struct Ctx<'a> {
        net: &'a Net,
        p: &'a Profile,
    }
    impl<'a> Ctx<'a> {
        #[inline]
        fn cost(&self, s: &Scratch, de: u32) -> f32 {
            let (e, fl) = ((de >> 1) as usize, self.net.e_flags[(de >> 1) as usize]);
            let sp = self.p.speed[self.net.e_class[e] as usize];
            let (allow, wrong) =
                if de & 1 == 0 { (fl & F_FWD, fl & F_FWD_WRONG) } else { (fl & F_BWD, fl & F_BWD_WRONG) };
            if sp <= 0.0 || allow == 0 {
                return f32::INFINITY;
            }
            let mut t = self.net.e_len[e] / sp;
            if wrong != 0 {
                t *= self.p.wrong_way;
            }
            if fl & F_PENAL != 0 {
                t *= self.p.penal;
            }
            let w = self.net.e_way[e];
            if s.has_way_line(w) {
                t *= ON_LINE;
            } else if self.net.way_kinds[w as usize] & self.p.rel_kinds != 0 {
                t *= ON_MODE;
            }
            t
        }
        #[inline]
        fn turn_ok_with(&self, from: u32, h1: [f32; 2], to: u32) -> bool {
            if from >> 1 == to >> 1
                && !(self.net.ea[(from >> 1) as usize] == self.net.eb[(from >> 1) as usize] && from == to)
            {
                return false;
            }
            if self.p.max_turn_cos <= -1.0 {
                return true;
            }
            let h2 = self.net.de_heading(to, false);
            h1[0] * h2[0] + h1[1] * h2[1] >= self.p.max_turn_cos
        }
    }
    fn candidates(ctx: &Ctx, s: &Scratch, st: &StopIn) -> Vec<Cand> {
        let (net, p, at) = (ctx.net, ctx.p, xy(&st.pos));
        let (r, mut best) =
            (if st.precision == Precision::Edge { p.radius } else { p.radius_far }, Vec::<(u32, u32, f32, f32)>::new());
        net.grid.around(at, r, |e, seg| {
            let eu = e as usize;
            if p.speed[net.e_class[eu] as usize] <= 0.0 {
                return;
            }
            let g = net.geom(eu);
            let (d, t) = project(at, g[seg as usize], g[seg as usize + 1]);
            if d > r {
                return;
            }
            match best.iter_mut().find(|b| b.0 == e) {
                Some(b) if d < b.3 => *b = (e, seg, t, d),
                Some(_) => {}
                None => best.push((e, seg, t, d)),
            }
        });
        best.sort_by(|a, b| a.3.total_cmp(&b.3).then(a.0.cmp(&b.0)));
        best.truncate(p.max_cands);
        let label = if p.tracks && !st.label.is_empty() { norm_track(st.label) } else { String::new() };
        let mut out = Vec::new();
        for (e, seg, t, d) in best {
            let (eu, g) = (e as usize, net.geom(e as usize));
            let (a, b) = (g[seg as usize], g[seg as usize + 1]);
            let (pt, off, mut de) =
                ([a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])], net.offset_of(eu, seg as usize, t), d);
            if !label.is_empty() {
                let tr = net.way_track[net.e_way[eu] as usize];
                if tr != NO_TRACK {
                    de = if net.tracks[tr as usize] == label { de * 0.3 } else { de + 15.0 };
                }
            }
            for dir in 0..2u8 {
                if ctx.cost(s, e << 1 | dir as u32).is_finite() {
                    out.push(Cand { edge: e, dir, off, pt, emis: de * p.snap_cost, d });
                }
            }
        }
        out.push(Cand { edge: NONE, dir: 0, off: 0.0, pt: at, emis: 0.0, d: f32::NAN });
        out
    }
    #[derive(Clone)]
    enum Via {
        Start,
        Path { from: u16, des: Vec<u32> },
        Direct { from: u16 },
        Straight { from: u16 },
    }
    pub fn pick_relation(net: &Net, p: &Profile, line_ref: &str, stops: &[StopIn]) -> Option<(u32, usize)> {
        if line_ref.is_empty() || stops.len() < 2 {
            return None;
        }
        let (mut per_stop, mut rels) = (Vec::with_capacity(stops.len()), Vec::new());
        for st in stops {
            let (at, r, mut v) =
                (xy(&st.pos), if st.precision == Precision::Edge { p.cover_r } else { p.cover_r * 3.0 }, Vec::new());
            net.grid.around(at, r, |e, seg| {
                let (eu, w) = (e as usize, net.e_way[e as usize] as usize);
                if net.way_kinds[w] & p.rel_kinds == 0
                    || project(at, net.geom(eu)[seg as usize], net.geom(eu)[seg as usize + 1]).0 > r
                {
                    return;
                }
                for &(ri, pos) in &net.way_rel[net.way_rel_off[w] as usize..net.way_rel_off[w + 1] as usize] {
                    let rel = &net.rels[ri as usize];
                    if rel.kind & p.rel_kinds != 0 && rel.line_ref == line_ref && !v.contains(&(ri, pos)) {
                        v.push((ri, pos));
                    }
                }
            });
            for &(ri, _) in &v {
                if !rels.contains(&ri) {
                    rels.push(ri);
                }
            }
            per_stop.push(v);
        }
        let mut best: Option<(u32, f32, usize)> = None;
        for &ri in &rels {
            let ordered = |rev: bool| -> usize {
                let (mut done, mut top) = (Vec::<(u32, usize)>::new(), 0);
                let mut step = |v: &[(u32, u32)]| {
                    let here: Vec<_> = v
                        .iter()
                        .filter(|x| x.0 == ri)
                        .map(|&(_, pos)| (pos, 1 + done.iter().filter(|d| d.0 <= pos).map(|d| d.1).max().unwrap_or(0)))
                        .collect();
                    for h in here {
                        top = top.max(h.1);
                        done.push(h);
                    }
                };
                if rev {
                    per_stop.iter().rev().for_each(|v| step(v));
                } else {
                    per_stop.iter().for_each(|v| step(v));
                }
                top
            };
            let (f, b) = (ordered(false), ordered(true));
            let score = (f as f32).max(b as f32 * 0.95);
            if best.is_none_or(|x| score > x.1) {
                best = Some((ri, score, f.max(b)));
            }
        }
        let (ri, _, n) = best?;
        (n >= ((stops.len() as f32) * 0.6).ceil().max(2.0) as usize).then_some((ri, n))
    }
    pub fn match_pattern(net: &Net, p: &Profile, s: &mut Scratch, stops: &[StopIn], relation: Option<u32>) -> Matched {
        s.set_way_line(net, relation);
        let (ctx, n) = (Ctx { net, p }, stops.len());
        let cands: Vec<Vec<Cand>> = stops.iter().map(|st| candidates(&ctx, s, st)).collect();
        let (mut v, mut via, mut turned) = (
            cands[0].iter().map(|c| c.emis).collect::<Vec<_>>(),
            vec![vec![Via::Start; cands[0].len()]],
            Vec::with_capacity(n),
        );
        for k in 0..n - 1 {
            let (ca, cb) = (&cands[k], &cands[k + 1]);
            let (mut tv, mut tback) = (v.clone(), vec![u16::MAX; ca.len()]);
            if k > 0 {
                for (i, c) in ca.iter().enumerate().filter(|(_, c)| c.edge != NONE) {
                    if let Some(j) = ca
                        .iter()
                        .position(|o| o.edge == c.edge && o.dir != c.dir && o.off == c.off)
                        .filter(|&j| v[j] + p.reversal < tv[i])
                    {
                        (tv[i], tback[i]) = (v[j] + p.reversal, j as u16);
                    }
                }
            }
            turned.push(tback);
            let (nv, nvia) = hop(&ctx, s, ca, &tv, cb, stops[k].pos.dist_m(&stops[k + 1].pos));
            v = nv;
            via.push(nvia);
        }
        turned.push(vec![u16::MAX; cands[n - 1].len()]);
        let (mut chosen, mut leave) = (vec![0usize; n], vec![0usize; n]);
        chosen[n - 1] = (0..v.len()).min_by(|&a, &b| v[a].total_cmp(&v[b])).unwrap_or(0);
        for k in (1..n).rev() {
            let from = match &via[k][chosen[k]] {
                Via::Path { from, .. } | Via::Direct { from } | Via::Straight { from } => *from as usize,
                Via::Start => 0,
            };
            let tb = turned[k - 1][from];
            (leave[k - 1], chosen[k - 1]) = (from, if tb != u16::MAX { tb as usize } else { from });
        }
        let (mut pts, mut at, mut hops) =
            (vec![cands[0][chosen[0]].pt], vec![0u32], Vec::with_capacity(n.saturating_sub(1)));
        let push = |pts: &mut Vec<[f32; 2]>, q: [f32; 2]| {
            if pts.last().is_none_or(|l| dist(*l, q) > 0.01) {
                pts.push(q);
            }
        };
        for k in 1..n {
            let (a, b, mut part) = (&cands[k - 1][leave[k - 1]], &cands[k][chosen[k]], Vec::new());
            let kind = match &via[k][chosen[k]] {
                Via::Path { des, .. } => {
                    let (ea, eb) = (a.edge as usize, b.edge as usize);
                    net.cut(ea, a.off, if a.dir == 0 { net.e_len[ea] } else { 0.0 }, &mut part);
                    let on_line = |e: usize| relation.is_some() && s.has_way_line(net.e_way[e]);
                    let (ap, bp) = (a.rem(net.e_len[ea]), b.lead(net.e_len[eb]));
                    let (mut m, mut line_m) =
                        (ap + bp, if on_line(ea) { ap } else { 0.0 } + if on_line(eb) { bp } else { 0.0 });
                    for &de in des.iter().skip(1) {
                        let (e, g) = ((de >> 1) as usize, net.geom((de >> 1) as usize));
                        if de & 1 == 0 {
                            part.extend_from_slice(g);
                        } else {
                            part.extend(g.iter().rev());
                        }
                        m += net.e_len[e];
                        if on_line(e) {
                            line_m += net.e_len[e];
                        }
                    }
                    net.cut(eb, if b.dir == 0 { 0.0 } else { net.e_len[eb] }, b.off, &mut part);
                    part.into_iter().for_each(|q| push(&mut pts, q));
                    if relation.is_some() && m > 0.0 && line_m >= 0.6 * m {
                        HOP_LINE
                    } else {
                        HOP_NET
                    }
                }
                Via::Direct { .. } => {
                    net.cut(a.edge as usize, a.off, b.off, &mut part);
                    part.into_iter().for_each(|q| push(&mut pts, q));
                    if relation.is_some() && s.has_way_line(net.e_way[a.edge as usize]) {
                        HOP_LINE
                    } else {
                        HOP_NET
                    }
                }
                Via::Straight { .. } | Via::Start => {
                    push(&mut pts, a.pt);
                    HOP_STRAIGHT
                }
            };
            push(&mut pts, b.pt);
            at.push(pts.len() as u32 - 1);
            hops.push(kind);
        }
        let (snap_m, off_map) =
            ((0..n).map(|k| cands[k][chosen[k]].d).collect(), cands.iter().map(|c| c.len() == 1).collect());
        let (pts, at) = simplify_hops(&pts, &at, 1.0);
        Matched { pts, at, hops, relation: relation.map_or(0, |r| net.rels[r as usize].id), snap_m, off_map }
    }
    fn hop(ctx: &Ctx, s: &mut Scratch, ca: &[Cand], va: &[f32], cb: &[Cand], straight: f32) -> (Vec<f32>, Vec<Via>) {
        let (net, p, nb, cur) = (ctx.net, ctx.p, cb.len(), s.next_round());
        let (mut best, mut how, mut pred) = (vec![f32::INFINITY; nb], vec![Via::Start; nb], vec![NONE; nb]);
        let (vmin, max_len) = (va.iter().copied().fold(f32::INFINITY, f32::min), 5.0 * straight + 6000.0);
        for (j, b) in cb.iter().enumerate() {
            for (i, a) in ca.iter().enumerate().filter(|&(i, _)| va[i].is_finite()) {
                if a.edge == NONE || b.edge == NONE {
                    let c = va[i] + p.gap + dist(a.pt, b.pt) / p.v_typ;
                    if c < best[j] {
                        (best[j], how[j]) = (c, Via::Straight { from: i as u16 });
                    }
                } else if a.edge == b.edge && a.dir == b.dir {
                    let ahead = if a.dir == 0 { b.off - a.off } else { a.off - b.off };
                    if ahead >= 0.0 && ahead <= max_len {
                        let c = va[i] + ctx.cost(s, a.de()) * ahead / net.e_len[a.edge as usize].max(0.01);
                        if c < best[j] {
                            (best[j], how[j]) = (c, Via::Direct { from: i as u16 });
                        }
                    }
                }
            }
        }
        let finish = |best: &[f32]| best.iter().zip(cb).map(|(b, c)| b + c.emis).collect::<Vec<_>>();
        let has_seed = ca.iter().enumerate().any(|(i, a)| {
            a.edge != NONE && va[i].is_finite() && va[i] <= vmin + MARGIN && ctx.cost(s, a.de()).is_finite()
        });
        let tgt_list: Vec<_> = if has_seed {
            cb.iter()
                .enumerate()
                .filter(|(_, b)| b.edge != NONE)
                .map(|(j, b)| {
                    let len = net.e_len[b.edge as usize].max(0.01);
                    (b.de(), j as u16, (b.lead(len) / len).clamp(0.0, 1.0))
                })
                .collect()
        } else {
            Vec::new()
        };
        if tgt_list.is_empty() {
            return (finish(&best), how);
        }
        for &(de, _, _) in &tgt_list {
            s.get_mut(de as usize).tgt = cur;
        }
        let sum = cb.iter().fold([0.0f32; 2], |c, b| [c[0] + b.pt[0], c[1] + b.pt[1]]);
        let goal = [sum[0] / cb.len() as f32, sum[1] / cb.len() as f32];
        let goal_r = cb.iter().map(|b| dist(b.pt, goal)).fold(0.0, f32::max);
        let min_per_m = (if s.way_line_set.is_empty() { ON_MODE } else { ON_LINE })
            / p.speed.iter().copied().fold(0.0f32, f32::max).max(1.0);
        let dist_to_goal = |de: u32| (dist(net.node_xy[net.de_nodes(de).1 as usize], goal) - goal_r).max(0.0);
        let budget = vmin + (3.0 * straight + 3000.0) / p.v_typ + SEARCH_MARGIN;
        let (mut bound, mut heap) =
            (finish(&best).into_iter().fold(f32::INFINITY, f32::min) + SEARCH_MARGIN, BinaryHeap::new());
        for (i, a) in
            ca.iter().enumerate().filter(|&(i, a)| a.edge != NONE && va[i].is_finite() && va[i] <= vmin + MARGIN)
        {
            let (de, c, len) = (a.de(), ctx.cost(s, a.de()), net.e_len[a.edge as usize].max(0.01));
            if !c.is_finite() {
                continue;
            }
            let (rest, d_goal) = ((a.rem(len) / len).clamp(0.0, 1.0), dist_to_goal(de));
            let (seed_len, g) = (len * rest, va[i] + c * rest);
            let f = g + d_goal * min_per_m;
            if seed_len + d_goal <= max_len && g <= budget && f < bound {
                s.relax(&mut heap, cur, de, (g, f, seed_len), (SEED, i as u16));
            }
        }
        let (check_turn, mut pops) = (p.max_turn_cos > -1.0, 0u32);
        while let Some(Reverse((fb, gb, de))) = heap.pop() {
            let (f, g) = (f32::from_bits(fb), f32::from_bits(gb));
            if f >= bound {
                break;
            }
            let du_state = *s.get(de as usize);
            if g > du_state.dist || g > budget {
                continue;
            }
            pops += 1;
            if pops > MAX_POPS {
                break;
            }
            let h1 = if check_turn { net.de_heading(de, true) } else { [0.0, 0.0] };
            for &out in net.leaving(net.de_nodes(de).1) {
                let c = if ctx.turn_ok_with(de, h1, out) { ctx.cost(s, out) } else { f32::INFINITY };
                if !c.is_finite() {
                    continue;
                }
                let (ou, out_len) = (out as usize, net.e_len[(out >> 1) as usize]);
                if s.get(ou).tgt == cur {
                    for &(tde, j, frac) in &tgt_list {
                        if tde == out && du_state.len_m + out_len * frac <= max_len && g + c * frac < best[j as usize] {
                            let (cand, j) = (g + c * frac, j as usize);
                            (best[j], pred[j], how[j]) = (cand, de, Via::Path { from: du_state.src, des: Vec::new() });
                            bound = bound.min(cand + cb[j].emis + SEARCH_MARGIN);
                        }
                    }
                }
                let (nlen, d_goal) = (du_state.len_m + out_len, dist_to_goal(out));
                let (ng, nf) = (g + c, g + c + d_goal * min_per_m);
                if nlen + d_goal <= max_len && ng <= budget && nf < bound {
                    s.relax(&mut heap, cur, out, (ng, nf, nlen), (de, du_state.src));
                }
            }
        }
        for j in 0..nb {
            if let Via::Path { from, .. } = how[j] {
                let (mut des, mut de) = (Vec::new(), pred[j]);
                while de != SEED && de != NONE {
                    des.push(de);
                    de = s.get(de as usize).prev;
                }
                des.reverse();
                how[j] = Via::Path { from, des };
            }
        }
        (finish(&best), how)
    }
    pub(crate) fn simplify_hops(pts: &[[f32; 2]], at: &[u32], tol: f32) -> (Vec<[f32; 2]>, Vec<u32>) {
        let (mut out, mut new_at) = (vec![pts[0]], vec![0u32]);
        for w in at.windows(2) {
            let (a, b) = (w[0] as usize, w[1] as usize);
            if b > a {
                let (seg, mut keep) = (&pts[a..=b], vec![false; b - a + 1]);
                (keep[0], keep[b - a]) = (true, true);
                let mut stack = vec![(0usize, b - a)];
                while let Some((i, j)) = stack.pop() {
                    if j <= i + 1 {
                        continue;
                    }
                    // the first of equally far points
                    let (wi, worst) = (i + 1..j)
                        .map(|m| (m, project(seg[m], seg[i], seg[j]).0))
                        .fold((i, 0.0), |w, x| if x.1 > w.1 { x } else { w });
                    if worst > tol {
                        keep[wi] = true;
                        stack.extend([(i, wi), (wi, j)]);
                    }
                }
                out.extend(seg.iter().enumerate().skip(1).filter(|&(m, _)| keep[m]).map(|(_, &q)| q));
            }
            new_at.push(out.len() as u32 - 1);
        }
        (out, new_at)
    }
    pub fn debug_candidates(net: &Net, p: &Profile, st: &StopIn) -> Vec<(u32, u8, f32, u8, u32)> {
        let (s, ctx) = (Scratch::new(net), Ctx { net, p });
        candidates(&ctx, &s, st)
            .iter()
            .filter(|c| c.edge != NONE)
            .map(|c| {
                (c.edge, c.dir, c.d, net.e_class[c.edge as usize], net.way_track[net.e_way[c.edge as usize] as usize])
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use crate::{matcher::*, net::*};
    use kante_core::{geo::LatLon, Mode, Precision};
    const BOTH: u8 = F_FWD | F_BWD;
    fn stop(x: f32, y: f32, label: &'static str) -> (LatLon, &'static str) {
        (LatLon::from_xy(x, y), label)
    }
    fn off_line(m: &Matched, y: f32) -> f32 {
        m.pts.iter().map(|q| (q[1] - y).abs()).fold(0.0, f32::max)
    }
    fn run(net: &Net, mode: Mode, line: &str, stops: &[(LatLon, &'static str)]) -> Matched {
        let p = profile(mode).unwrap();
        let st: Vec<StopIn> =
            stops.iter().map(|(pos, l)| StopIn { pos: *pos, label: l, precision: Precision::Edge }).collect();
        match_pattern(net, &p, &mut Scratch::new(net), &st, pick_relation(net, &p, &norm_ref(line), &st).map(|r| r.0))
    }
    #[test]
    fn ways_and_nodes_from_the_first_file() {
        let way = |id, class, refs: &[i64]| WayRec { id, class, flags: 0, track: String::new(), refs: refs.to_vec() };
        let recs = || {
            vec![
                (1, way(10, 1, &[1, 2])),
                (1, way(10, 2, &[1, 2])),
                (1, way(5, 1, &[2, 4])),
                (0, way(10, 1, &[1, 2, 3])),
                (0, way(10, 1, &[1, 2, 3])),
                (0, way(7, 3, &[3, 5])),
            ]
        };
        let got = |v| first_file_ways(v).into_iter().map(|w| (w.id, w.class, w.refs)).collect::<Vec<_>>();
        let (want, mut r) = (vec![(5, 1, vec![2, 4]), (7, 3, vec![3, 5]), (10, 1, vec![1, 2, 3])], recs());
        r.reverse();
        assert_eq!((got(recs()), got(r)), (want.clone(), want));
        let pos = first_file_pos(3, [(1, [1., 1.]), (2, [2., 2.]), (1, [9., 9.])]);
        assert!(pos[1] == [1., 1.] && pos[2] == [2., 2.] && pos[0][0].is_nan());
    }
    #[test]
    fn simplifying_keeps_the_first_of_equally_far_points() {
        assert_eq!(
            simplify_hops(&[[0., 0.], [10., 1.5], [20., 1.5], [30., 0.]], &[0, 3], 1.0).0,
            [[0., 0.], [10., 1.5], [30., 0.]]
        );
    }
    #[test]
    fn matching_relations_detours_and_pool() {
        let (ox, oy) = (1000.0, 1000.0);
        let pts = [
            [ox, oy],
            [ox + 1000., oy],
            [ox + 2000., oy],
            [ox + 3000., oy],
            [ox, oy + 4.5],
            [ox + 1000., oy + 4.5],
            [ox + 2000., oy + 4.5],
            [ox + 3000., oy + 4.5],
        ];
        let net = from_parts(
            &pts,
            &[
                (RAIL, BOTH, "", vec![0, 1, 2, 3]),
                (RAIL, BOTH, "", vec![4, 5, 6, 7]),
                (RAIL, BOTH, "", vec![1, 6]),
                (RAIL, BOTH, "", vec![5, 2]),
            ],
            &[(RK_TRAIN, "S1", vec![0])],
        );
        let m = run(
            &net,
            Mode::Rail,
            "S1",
            &[stop(ox + 100., oy - 3., ""), stop(ox + 1500., oy + 2.6, ""), stop(ox + 2900., oy - 3., "")],
        );
        assert!(m.hops == [HOP_LINE, HOP_LINE] && off_line(&m, oy) < 0.01);
        let net = from_parts(
            &[[ox, oy], [ox + 1000., oy], [ox + 2000., oy + 100.], [ox + 2000., oy - 100.]],
            &[(RAIL, BOTH, "", vec![0, 1]), (RAIL, BOTH, "", vec![1, 2]), (RAIL, BOTH, "", vec![1, 3])],
            &[],
        );
        let (a, b) = (stop(ox + 1900., oy + 95., ""), stop(ox + 1900., oy - 95., ""));
        let m = run(&net, Mode::Rail, "", &[a, stop(ox + 300., oy + 3., ""), b]);
        assert!(
            run(&net, Mode::Rail, "", &[a, b]).hops == [HOP_STRAIGHT]
                && m.hops == [HOP_NET, HOP_NET]
                && m.pts.iter().any(|q| q[0] < ox + 400.)
        );
        let fwd_only = classify([("highway", "secondary"), ("oneway", "yes")].into_iter(), 0).0[0].1;
        assert_eq!(fwd_only, F_FWD | F_BWD | F_BWD_WRONG);
        let net = from_parts(
            &[
                [ox, oy],
                [ox + 500., oy],
                [ox + 1000., oy],
                [ox, oy + 30.],
                [ox + 500., oy + 30.],
                [ox + 1000., oy + 30.],
            ],
            &[
                (SECONDARY, fwd_only, "", vec![0, 1, 2]),
                (SECONDARY, fwd_only, "", vec![5, 4, 3]),
                (SECONDARY, BOTH, "", vec![0, 3]),
                (SECONDARY, BOTH, "", vec![2, 5]),
            ],
            &[],
        );
        assert!(
            off_line(
                &run(
                    &net,
                    Mode::Bus,
                    "",
                    &[stop(ox + 50., oy - 5., ""), stop(ox + 500., oy + 16., ""), stop(ox + 950., oy - 5., "")]
                ),
                oy
            ) < 0.01
                && off_line(
                    &run(&net, Mode::Bus, "", &[stop(ox + 950., oy + 35., ""), stop(ox + 50., oy + 35., "")]),
                    oy + 30.
                ) < 0.01
                && run(&net, Mode::Bus, "", &[stop(ox + 950., oy - 5., ""), stop(ox + 50., oy - 5., "")])
                    .pts
                    .iter()
                    .any(|q| (q[1] - (oy + 30.)).abs() < 0.01)
        );
        let (mut pts, mut ways) = (Vec::new(), Vec::new());
        for (k, tr) in ["1", "2", "3", "4"].iter().enumerate() {
            pts.extend([[ox, oy + k as f32 * 5.], [ox + 2000., oy + k as f32 * 5.]]);
            ways.push((RAIL, BOTH, *tr, vec![2 * k, 2 * k + 1]));
        }
        assert!(
            off_line(
                &run(
                    &from_parts(&pts, &ways, &[]),
                    Mode::Rail,
                    "",
                    &[stop(ox + 500., oy + 13., "3"), stop(ox + 1500., oy + 13., "3")]
                ),
                oy + 10.
            ) < 0.01
        );
        let pts =
            [[ox, oy], [ox + 400., oy], [ox + 800., oy], [ox + 800., oy + 40.], [ox + 400., oy + 40.], [ox, oy + 40.]];
        let ways = [
            (TERTIARY, F_FWD, "", vec![0, 1]),
            (TERTIARY, F_FWD, "", vec![1, 2]),
            (TERTIARY, BOTH, "", vec![2, 3]),
            (TERTIARY, F_FWD, "", vec![3, 4]),
            (TERTIARY, F_FWD, "", vec![4, 5]),
            (TERTIARY, BOTH, "", vec![5, 0]),
        ];
        let net = from_parts(&pts, &ways, &[(RK_BUS, "7", vec![0, 1, 2]), (RK_BUS, "7", vec![3, 4, 5])]);
        let (p, st) = (profile(Mode::Bus).unwrap(), |x: f32, y: f32| StopIn {
            pos: LatLon::from_xy(x, y),
            label: "",
            precision: Precision::Edge,
        });
        let back = [st(ox + 700., oy + 44.), st(ox + 400., oy + 44.), st(ox + 100., oy + 44.)];
        let fwd = [st(ox + 100., oy - 4.), st(ox + 400., oy - 4.), st(ox + 700., oy - 4.)];
        assert_eq!(
            (
                pick_relation(&net, &p, "7", &fwd).map(|r| r.0),
                pick_relation(&net, &p, "7", &back).map(|r| r.0),
                pick_relation(&net, &p, "8", &back),
                pick_relation(
                    &from_parts(&pts, &ways, &[(RK_BUS, "9", vec![0, 1, 2])]),
                    &p,
                    "9",
                    &[st(ox + 700., oy - 4.), st(ox + 100., oy - 4.)]
                )
                .map(|r| r.1)
            ),
            (Some(0), Some(1), None, Some(2))
        );
        let m = run(
            &from_parts(&[[ox, oy], [ox + 3000., oy]], &[(RAIL, BOTH, "", vec![0, 1])], &[]),
            Mode::Rail,
            "",
            &[
                stop(ox + 100., oy, ""),
                stop(ox + 1000., oy, ""),
                stop(ox + 2000., oy + 3000., ""),
                stop(ox + 2900., oy, ""),
                stop(ox + 2950., oy, ""),
            ],
        );
        assert_eq!((m.hops, m.at.len()), (vec![HOP_NET, HOP_STRAIGHT, HOP_STRAIGHT, HOP_NET], 5));
        assert_eq!(
            (norm_ref("IC 1"), norm_ref("S 3"), norm_track("07"), norm_track("3a"), norm_track("0")),
            (norm_ref("ic1"), "S3".into(), "7".into(), "3A".into(), "0".into())
        );
        assert_eq!(
            crate::encode([
                LatLon::from_deg(38.5, -120.2),
                LatLon::from_deg(40.7, -120.95),
                LatLon::from_deg(43.252, -126.453)
            ]),
            "_p~iF~ps|U_ulLnnqC_mqNvxq`@"
        );
        let hnet = from_parts(
            &[[1000., 1000.], [1000., 1000.], [1100., 1000.], [1100., 1000.], [1100., 1000.]],
            &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])],
            &[],
        );
        assert_eq!(
            (
                hnet.geom(0).len(),
                hnet.de_heading(0, false),
                hnet.de_heading(0, true),
                hnet.de_heading(1, false),
                hnet.de_heading(1, true)
            ),
            (5, [1., 0.], [1., 0.], [-1., 0.], [-1., 0.])
        );
        let loop_pts = [
            [ox, oy],
            [ox, oy + 3000.],
            [ox - 1500., oy + 5000.],
            [ox + 500., oy + 6200.],
            [ox + 2500., oy + 5000.],
            [ox + 1000., oy + 3000.],
            [ox + 1000., oy],
        ];
        let loop_net = from_parts(
            &loop_pts,
            &[(RAIL, BOTH, "", vec![0, 1, 2]), (RAIL, BOTH, "", vec![2, 3, 4]), (RAIL, BOTH, "", vec![4, 5, 6])],
            &[(RK_TRAIN, "RE1", vec![0, 1, 2])],
        );
        let curve_net = from_parts(
            &[[ox, oy], [ox + 400., oy + 1100.], [ox + 1000., oy + 1600.], [ox + 1600., oy + 1100.], [ox + 2000., oy]],
            &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])],
            &[(RK_TRAIN, "RE1", vec![0])],
        );
        let m = run(&curve_net, Mode::Rail, "RE1", &[stop(ox, oy, ""), stop(ox + 2000., oy, "")]);
        let len_m: f32 = m.pts.windows(2).map(|w| dist(w[0], w[1])).sum();
        assert!(
            run(&loop_net, Mode::Rail, "RE1", &[stop(ox, oy + 100., ""), stop(ox + 1000., oy + 100., "")]).hops
                == [HOP_STRAIGHT]
                && m.hops == [HOP_LINE]
                && len_m > 3500.
                && len_m < 5000.
        );
        let p = LatLon::from_deg;
        let mut sh = crate::Shapes {
            pattern_shape: vec![0].into(),
            shape_off: vec![0, 2].into(),
            shape_hops: vec![0, 1].into(),
            relation: vec![0].into(),
            hop_off: vec![0, 3, 5].into(),
            pts: vec![p(46.94, 7.44), p(46.941, 7.441), p(46.942, 7.441), p(46.942, 7.441), p(46.95, 7.45)].into(),
            hop_kind: vec![crate::HOP_NET, crate::HOP_LINE].into(),
            ..Default::default()
        };
        assert_eq!(sh.piece_len(0, 0, 2), None);
        sh.measure();
        let way: f32 = sh.piece(0, 0, 2).unwrap().pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
        assert!(
            (sh.piece_len(0, 0, 2).unwrap() - way).abs() < 0.01
                && (sh.piece_len(0, 1, 2).unwrap() - sh.hop(1)[0].dist_m(&sh.hop(1)[1])).abs() < 0.01
        );
        sh.hop_kind[1] = crate::HOP_STRAIGHT;
        assert!(sh.piece_len(0, 0, 2).is_none() && sh.piece_len(0, 0, 1).is_some());
        let (a, b, mut out, mut ix) = (
            p(46.94, 7.44),
            p(46.95, 7.45),
            crate::Shapes { hop_off: vec![0].into(), ..Default::default() },
            Default::default(),
        );
        let (net, straight) = (
            crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET),
            crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_STRAIGHT),
        );
        assert!(
            crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET) == net
                && net != straight
                && (out.hop_kind[net as usize], out.hop_kind[straight as usize]) == (HOP_NET, HOP_STRAIGHT)
                && out.hop_off == vec![0, 2, 4]
        );
    }
}
