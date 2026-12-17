//! Laying timetable patterns onto OpenStreetMap rails, tram tracks, roads, ferries and aerialways.

pub mod net;
use anyhow::Result;
use kante_core::flat::Arr;
use kante_core::geo::{BBox, LatLon};
use kante_core::util::Fnv;
use kante_core::{PatternIdx, StopIdx, Timetable};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;

pub const SHAPES_SCHEMA: &str = "shapes-v1";
pub const NONE: u32 = u32::MAX;
pub use matcher::{HOP_LINE, HOP_NET, HOP_STRAIGHT};

#[derive(Serialize, Deserialize, Default)]
pub struct Shapes {
    pub timetable: u64, pub pattern_shape: Arr<u32>, pub shape_off: Arr<u32>, pub shape_hops: Arr<u32>,
    pub relation: Arr<i64>, pub hop_off: Arr<u32>, pub pts: Arr<LatLon>, pub hop_kind: Arr<u8>,
    #[serde(skip)] pub hop_m: Arr<f32>,
}

pub fn fingerprint(tt: &Timetable) -> u64 {
    let mut h = Fnv(tt.stops_fingerprint() ^ 0x9e37_79b9_7f4a_7c15);
    h.mix(tt.patterns.len() as u64);
    for p in &tt.patterns {
        h.mix(p.line as u64);
        h.mix(p.n_stops as u64);
    }
    for &s in &tt.pattern_stops { h.mix(s as u64); }
    for l in &tt.lines {
        h.mix(l.mode as u64);
        h.bytes(l.name.as_bytes());
    }
    h.0
}

pub struct Piece { pub pts: Vec<LatLon>, pub at: Vec<u32>, pub straight: bool }

impl Shapes {
    pub fn is_empty(&self) -> bool { self.hop_kind.is_empty() }
    pub fn measure(&mut self) { self.hop_m = (0..self.hop_kind.len() as u32).map(|h| kante_core::geo::polyline::length_m(self.hop(h))).collect(); }
    pub fn piece_len(&self, p: PatternIdx, from: usize, to: usize) -> Option<f32> {
        let hops = self.hops_of(self.shape_of(p)?);
        if from >= to || to > hops.len() || self.hop_m.len() != self.hop_kind.len() { return None; }
        let mut m = 0.0;
        for &h in &hops[from..to] {
            if self.hop_kind[h as usize] == HOP_STRAIGHT { return None; }
            m += self.hop_m[h as usize];
        }
        Some(m)
    }
    pub fn shape_of(&self, p: PatternIdx) -> Option<u32> { self.pattern_shape.get(p as usize).copied().filter(|&s| s != NONE) }
    fn hops_of(&self, s: u32) -> &[u32] { &self.shape_hops[self.shape_off[s as usize] as usize..self.shape_off[s as usize + 1] as usize] }
    pub fn hop(&self, h: u32) -> &[LatLon] { &self.pts[self.hop_off[h as usize] as usize..self.hop_off[h as usize + 1] as usize] }
    pub fn anchor(&self, p: PatternIdx, pos: usize) -> Option<LatLon> {
        let hops = self.hops_of(self.shape_of(p)?);
        if pos < hops.len() { self.hop(hops[pos]).first().copied() } else if pos == hops.len() && pos > 0 { self.hop(hops[pos - 1]).last().copied() } else { None }
    }
    pub fn piece(&self, p: PatternIdx, from: usize, to: usize) -> Option<Piece> {
        let hops = self.hops_of(self.shape_of(p)?);
        if from >= to || to > hops.len() { return None; }
        let (mut pts, mut at, mut straight) = (Vec::new(), Vec::with_capacity(to - from + 1), false);
        for &h in &hops[from..to] {
            let q = self.hop(h);
            if pts.is_empty() { at.push(0); }
            let skip = usize::from(!pts.is_empty() && pts.last() == q.first());
            pts.extend_from_slice(&q[skip..]);
            at.push(pts.len() as u32 - 1);
            straight |= self.hop_kind[h as usize] == HOP_STRAIGHT;
        }
        Some(Piece { pts, at, straight })
    }
    pub fn relation_of(&self, p: PatternIdx) -> i64 { self.shape_of(p).map_or(0, |s| self.relation[s as usize]) }
    fn hop_box(&self, h: u32) -> BBox {
        let mut b = BBox::empty();
        for q in self.hop(h) { b.extend(q); }
        b
    }
    pub fn pattern_boxes(&self) -> Vec<BBox> {
        let boxes: Vec<BBox> = (0..self.hop_kind.len() as u32).map(|h| self.hop_box(h)).collect();
        self.pattern_shape.iter().map(|&s| {
            let mut b = BBox::empty();
            if s != NONE {
                for &h in self.hops_of(s) {
                    b.extend(&boxes[h as usize].min);
                    b.extend(&boxes[h as usize].max);
                }
            }
            b
        }).collect()
    }
    pub fn hop_boxes(&self, tt: &Timetable) -> (Vec<BBox>, Vec<u32>) {
        let boxes = (0..self.hop_kind.len() as u32).map(|h| self.hop_box(h)).collect();
        let mut of = vec![NONE; tt.pattern_stops.len()];
        for (pi, pat) in tt.patterns.iter().enumerate() {
            let Some(s) = self.shape_of(pi as PatternIdx) else { continue };
            let hops = self.hops_of(s);
            if hops.len() + 1 == pat.n_stops as usize { of[pat.stops_off as usize..pat.stops_off as usize + hops.len()].copy_from_slice(hops); }
        }
        (boxes, of)
    }
    pub fn hop_on_network(&self, p: PatternIdx, pos: usize) -> bool {
        self.shape_of(p).and_then(|s| self.hops_of(s).get(pos).copied()).is_some_and(|h| self.hop_kind[h as usize] != HOP_STRAIGHT)
    }
    pub fn borrow(&self, tt: &Timetable, mode: Option<kante_core::Mode>, line: &str, a: StopIdx, b: StopIdx) -> Option<(PatternIdx, usize)> {
        let (want, mut best) = (net::norm_ref(line), None::<(bool, PatternIdx, usize)>);
        for &(p, pos) in tt.stop_patterns(a) {
            let (pos, st) = (pos as usize, tt.pattern_stops(p));
            if st.get(pos + 1) != Some(&b) || !self.hop_on_network(p, pos) { continue; }
            let l = &tt.lines[tt.patterns[p as usize].line as usize];
            if Some(l.mode) != mode { continue; }
            let own = !want.is_empty() && net::norm_ref(&l.name) == want;
            if best.is_none_or(|x| own && !x.0) { best = Some((own, p, pos)); }
        }
        best.map(|x| (x.1, x.2))
    }
}

/// Google's encoded polyline (precision 5: ~1 m), latitude first.
pub fn encode(pts: impl IntoIterator<Item = LatLon>) -> String {
    kante_core::geo::polyline::encode(pts.into_iter().map(|q| ((q.lat as f64 / 100.0).round() as i32, (q.lon as f64 / 100.0).round() as i32)))
}

#[derive(Default, Debug)]
pub struct BuildStats {
    pub patterns: usize, pub laid_out: usize, pub shapes: usize, pub with_relation: usize,
    pub hops: [usize; 3], pub unique_hops: usize, pub points: usize, pub straight_off_map: usize,
    pub straight_other: usize, pub straight_m: f64, pub all_m: f64, pub snap_p50: f32, pub snap_p95: f32, pub samples: Vec<String>,
}

pub struct Input {
    pub timetable: u64, pub stops: Vec<(LatLon, String, kante_core::Precision, String)>,
    pub group_of: Vec<u32>, pub groups: Vec<(kante_core::Mode, String, Vec<StopIdx>)>,
}

impl Input {
    pub fn of(tt: &Timetable) -> Input {
        let (mut index, mut group_of, mut groups) = (FxHashMap::default(), vec![NONE; tt.patterns.len()], Vec::new());
        for p in 0..tt.patterns.len() as PatternIdx {
            let (line, ps) = (&tt.lines[tt.patterns[p as usize].line as usize], tt.pattern_stops(p));
            if matcher::profile(line.mode).is_none() || ps.len() < 2 { continue; }
            group_of[p as usize] = *index.entry((line.mode as u8, net::norm_ref(&line.name), ps)).or_insert_with(|| {
                groups.push((line.mode, line.name.clone(), ps.to_vec()));
                groups.len() as u32 - 1
            });
        }
        let stops = tt.stops.iter().map(|s| (s.pos, s.label.clone(), s.precision, tt.stations[s.station as usize].name.clone())).collect();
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

pub fn build(tt: &Timetable, pbfs: &[PathBuf], threads: usize) -> Result<(Shapes, BuildStats)> { build_input(Input::of(tt), pbfs, threads) }

pub fn build_input(input: Input, pbfs: &[PathBuf], threads: usize) -> Result<(Shapes, BuildStats)> {
    let (t0, net) = (std::time::Instant::now(), net::load(pbfs)?);
    let Input { timetable, stops, group_of, groups } = input;
    eprintln!("   {} patterns, {} to lay out", group_of.len(), groups.len());
    let pool = rayon::ThreadPoolBuilder::new().num_threads(threads.max(1)).build()?;
    let scratches: Mutex<Vec<matcher::Scratch>> = Mutex::new(Vec::new());
    let mut out = Shapes { timetable, shape_off: vec![0].into(), hop_off: vec![0].into(), ..Default::default() };
    let mut st = BuildStats { patterns: group_of.len(), shapes: groups.len(), ..Default::default() };
    let (mut snaps, mut pool_ix) = (Vec::new(), FxHashMap::default());
    const CHUNK: usize = 4096;
    for (c, chunk) in groups.chunks(CHUNK).enumerate() {
        let results: Vec<(matcher::Matched, Vec<bool>)> = pool.install(|| {
            use rayon::prelude::*;
            chunk.par_iter().map(|(mode, line, stop_ix)| {
                let mut s = scratches.lock().unwrap().pop().unwrap_or_else(|| matcher::Scratch::new(&net));
                let prof = matcher::profile(*mode).expect("laid-out modes have a profile");
                let ins: Vec<matcher::StopIn> = stop_ix.iter().map(|&i| matcher::StopIn { pos: stops[i as usize].0, label: &stops[i as usize].1, precision: stops[i as usize].2 }).collect();
                let rel = matcher::pick_relation(&net, &prof, &net::norm_ref(line), &ins).map(|r| r.0);
                let m = matcher::match_pattern(&net, &prof, &mut s, &ins, rel);
                let own = ins.iter().map(|s| s.precision == kante_core::Precision::Edge).collect();
                scratches.lock().unwrap().push(s);
                (m, own)
            }).collect()
        });
        for (k, (m, own)) in results.iter().enumerate() {
            let (mode, line, stop_ix) = &groups[c * CHUNK + k];
            let ll: Vec<LatLon> = m.pts.iter().map(|q| LatLon::from_xy(q[0], q[1])).collect();
            for (h, &kind) in m.hops.iter().enumerate() {
                let (a, b) = (m.at[h] as usize, m.at[h + 1] as usize);
                let len: f64 = m.pts[a..=b].windows(2).map(|w| net::dist(w[0], w[1]) as f64).sum();
                st.hops[kind as usize] += 1;
                st.all_m += len;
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
                                mode.as_str(), line, sa.3, sa.0.lat_deg(), sa.0.lon_deg(),
                                sb.3, sb.0.lat_deg(), sb.0.lon_deg(), sa.0.dist_m(&sb.0)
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
            snaps.extend(m.snap_m.iter().zip(own).filter(|(&d, &o)| o && d.is_finite()).map(|(&d, _)| d));
        }
        let done = (c * CHUNK + chunk.len()) as u64;
        if done / 20000 != (c * CHUNK) as u64 / 20000 { eprintln!("   {done} of {} laid out ({:.0}s)", groups.len(), t0.elapsed().as_secs_f32()); }
    }
    drop(scratches);
    (st.unique_hops, st.points, out.pattern_shape) = (out.hop_kind.len(), out.pts.len(), group_of.into());
    st.laid_out = out.pattern_shape.iter().filter(|&&s| s != NONE).count();
    snaps.sort_by(f32::total_cmp);
    if !snaps.is_empty() { (st.snap_p50, st.snap_p95) = (snaps[snaps.len() / 2], snaps[snaps.len() * 95 / 100]); }
    Ok((out, st))
}

/// HMM / Viterbi map matcher laying a stop sequence onto the directed edge network.
pub mod matcher {
    use crate::net::*;
    use kante_core::geo::LatLon;
    use kante_core::{Mode, Precision, Stop};
    use std::cmp::Reverse;
    use std::collections::BinaryHeap;

    pub const ON_LINE: f32 = 0.4;
    pub const ON_MODE: f32 = 0.85;
    pub const HOP_NET: u8 = 0;
    pub const HOP_LINE: u8 = 1;
    pub const HOP_STRAIGHT: u8 = 2;

    pub struct Profile {
        pub speed: [f32; NCLASS], pub wrong_way: f32, pub penal: f32, pub radius: f32, pub radius_far: f32,
        pub max_cands: usize, pub snap_cost: f32, pub vmax: f32, pub v_typ: f32, pub max_turn_cos: f32,
        pub reversal: f32, pub rel_kinds: u8, pub tracks: bool, pub cover_r: f32, pub gap: f32,
    }

    #[allow(clippy::too_many_arguments)]
    fn mk_profile(
        speeds: &[(u8, f32)], wrong_way: f32, penal: f32, radius: f32, radius_far: f32, max_cands: usize, snap_cost: f32,
        vmax: f32, v_typ: f32, max_turn_cos: f32, reversal: f32, rel_kinds: u8, tracks: bool, cover_r: f32, gap: f32,
    ) -> Profile {
        let mut speed = [0f32; NCLASS];
        for &(c, v) in speeds { speed[c as usize] = v; }
        Profile { speed, wrong_way, penal, radius, radius_far, max_cands, snap_cost, vmax, v_typ, max_turn_cos, reversal, rel_kinds, tracks, cover_r, gap }
    }

    pub fn profile(mode: Mode) -> Option<Profile> {
        let tc = |deg: f32| deg.to_radians().cos();
        Some(match mode {
            Mode::Bus | Mode::OnDemand => mk_profile(
                &[
                    (MOTORWAY, 25.0), (TRUNK, 22.0), (PRIMARY, 15.0), (SECONDARY, 13.5), (TERTIARY, 12.0),
                    (UNCLASSIFIED, 9.0), (RESIDENTIAL, 6.5), (LIVING, 3.0), (SERVICE, 4.0), (BUSWAY, 12.0), (TRACK, 3.0),
                ],
                20.0, 3.0, 70.0, 250.0, 8, 0.5, 25.0, 8.0, tc(165.0), 300.0, RK_BUS, false, 40.0, 600.0,
            ),
            Mode::Rail | Mode::RackRail => mk_profile(
                &[(RAIL, 30.0), (NARROW, 25.0), (LIGHT, 15.0), (TRAM, 4.0), (SUBWAY, 4.0), (FUNI, 3.0)],
                1.0, 3.0, 120.0, 400.0, 12, 0.2, 45.0, 20.0, tc(100.0), 300.0, RK_TRAIN | RK_SUBWAY, true, 100.0, 900.0,
            ),
            Mode::Tram => mk_profile(
                &[(TRAM, 10.0), (LIGHT, 10.0), (NARROW, 8.0), (SUBWAY, 8.0), (RAIL, 4.0)],
                4.0, 3.0, 60.0, 200.0, 8, 0.4, 20.0, 7.0, tc(120.0), 600.0, RK_TRAM | RK_SUBWAY, false, 40.0, 600.0,
            ),
            Mode::Metro => mk_profile(
                &[(SUBWAY, 12.0), (LIGHT, 10.0), (RAIL, 8.0), (NARROW, 8.0), (TRAM, 5.0), (FUNI, 5.0)],
                1.0, 3.0, 120.0, 300.0, 8, 0.2, 20.0, 10.0, tc(120.0), 300.0, RK_SUBWAY | RK_TRAIN, true, 80.0, 600.0,
            ),
            Mode::Funicular => mk_profile(
                &[(FUNI, 5.0), (RAIL, 3.0), (NARROW, 3.0), (LIGHT, 3.0), (AERIAL, 2.0)],
                1.0, 3.0, 120.0, 300.0, 6, 0.1, 12.0, 5.0, tc(120.0), 0.0, RK_FUNI | RK_TRAIN, false, 80.0, 300.0,
            ),
            Mode::Boat => mk_profile(&[(FERRY, 8.0)], 1.0, 1.0, 800.0, 1500.0, 8, 0.02, 12.0, 6.0, -1.0, 0.0, RK_FERRY, false, 600.0, 600.0),
            Mode::Cableway => mk_profile(&[(AERIAL, 6.0)], 1.0, 1.0, 150.0, 400.0, 6, 0.1, 12.0, 6.0, tc(120.0), 0.0, RK_AERIAL, false, 150.0, 120.0),
            Mode::Lift | Mode::Other => return None,
        })
    }

    pub struct StopIn<'a> { pub pos: LatLon, pub label: &'a str, pub precision: Precision }
    impl<'a> StopIn<'a> { pub fn of(s: &'a Stop) -> Self { StopIn { pos: s.pos, label: &s.label, precision: s.precision } } }

    pub struct Matched { pub pts: Vec<[f32; 2]>, pub at: Vec<u32>, pub hops: Vec<u8>, pub relation: i64, pub snap_m: Vec<f32>, pub off_map: Vec<bool> }
    #[derive(Clone, Copy)]
    struct Cand { edge: u32, dir: u8, off: f32, pt: [f32; 2], emis: f32, d: f32 }
    const NONE: u32 = u32::MAX;
    const SEED: u32 = u32::MAX - 1;
    const MARGIN: f32 = 1000.0;
    const SEARCH_MARGIN: f32 = 600.0;
    const MAX_POPS: u32 = 3_000_000;
    const PAGE_BITS: usize = 10;
    const PAGE: usize = 1 << PAGE_BITS;
    const KEEP_PAGES: usize = 256;

    #[derive(Clone, Copy, Default)]
    struct EdgeState { dist: f32, len_m: f32, prev: u32, stamp: u32, tgt: u32, src: u16 }
    static ZERO_STATE: EdgeState = EdgeState { dist: 0.0, len_m: 0.0, prev: 0, stamp: 0, tgt: 0, src: 0 };

    pub struct Scratch { pages: Vec<Option<Box<[EdgeState; PAGE]>>>, used: Vec<u32>, live_pages: Vec<usize>, cur: u32, way_line: Vec<u64>, way_line_set: Vec<u32> }
    impl Scratch {
        pub fn new(net: &Net) -> Self {
            let np = (net.n_edges() * 2).div_ceil(PAGE);
            Scratch { pages: vec![None; np], used: vec![0; np], live_pages: Vec::new(), cur: 0, way_line: vec![0u64; net.way_track.len().div_ceil(64).max(1)], way_line_set: Vec::new() }
        }
        fn set_way_line(&mut self, net: &Net, relation: Option<u32>) {
            for &w in &self.way_line_set { self.way_line[(w >> 6) as usize] = 0; }
            self.way_line_set.clear();
            if let Some(ri) = relation {
                for &w in &net.rel_mem[net.rel_mem_off[ri as usize] as usize..net.rel_mem_off[ri as usize + 1] as usize] {
                    let (wi, bit) = ((w >> 6) as usize, 1u64 << (w & 63));
                    if self.way_line[wi] & bit == 0 {
                        self.way_line[wi] |= bit;
                        self.way_line_set.push(w);
                    }
                }
            }
        }
        #[inline] fn has_way_line(&self, w: u32) -> bool { !self.way_line_set.is_empty() && (self.way_line[(w >> 6) as usize] >> (w & 63)) & 1 != 0 }
        fn next_round(&mut self) -> u32 {
            if self.live_pages.len() > KEEP_PAGES {
                let (cur, pages, used, mut kept) = (self.cur, &mut self.pages, &self.used, 0usize);
                self.live_pages.retain(|&pi| {
                    let keep = used[pi] == cur && kept < KEEP_PAGES;
                    if keep { kept += 1; } else { pages[pi] = None; }
                    keep
                });
            }
            self.cur = self.cur.wrapping_add(1);
            if self.cur == 0 {
                for &pi in &self.live_pages { (self.pages[pi], self.used[pi]) = (None, 0); }
                self.live_pages.clear();
                self.cur = 1;
            }
            self.cur
        }
        #[inline] fn get(&self, du: usize) -> &EdgeState { self.pages[du >> PAGE_BITS].as_ref().map_or(&ZERO_STATE, |p| &p[du & (PAGE - 1)]) }
        #[inline] fn get_mut(&mut self, du: usize) -> &mut EdgeState {
            let pi = du >> PAGE_BITS;
            self.used[pi] = self.cur;
            let slot = self.pages[pi].get_or_insert_with(|| {
                self.live_pages.push(pi);
                Box::new([ZERO_STATE; PAGE])
            });
            &mut slot[du & (PAGE - 1)]
        }
    }
    struct Ctx<'a> { net: &'a Net, p: &'a Profile }
    impl<'a> Ctx<'a> {
        #[inline]
        fn cost(&self, s: &Scratch, de: u32) -> f32 {
            let (e, fl) = ((de >> 1) as usize, self.net.e_flags[(de >> 1) as usize]);
            let sp = self.p.speed[self.net.e_class[e] as usize];
            let (allow, wrong) = if de & 1 == 0 { (fl & F_FWD, fl & F_FWD_WRONG) } else { (fl & F_BWD, fl & F_BWD_WRONG) };
            if sp <= 0.0 || allow == 0 { return f32::INFINITY; }
            let mut t = self.net.e_len[e] / sp;
            if wrong != 0 { t *= self.p.wrong_way; }
            if fl & F_PENAL != 0 { t *= self.p.penal; }
            let w = self.net.e_way[e];
            if s.has_way_line(w) { t *= ON_LINE; } else if self.net.way_kinds[w as usize] & self.p.rel_kinds != 0 { t *= ON_MODE; }
            t
        }
        #[inline]
        fn turn_ok_with(&self, from: u32, h1: [f32; 2], to: u32) -> bool {
            if from >> 1 == to >> 1 {
                let e = (from >> 1) as usize;
                if !(self.net.ea[e] == self.net.eb[e] && from == to) { return false; }
            }
            if self.p.max_turn_cos <= -1.0 { return true; }
            let h2 = self.net.de_heading(to, false);
            h1[0] * h2[0] + h1[1] * h2[1] >= self.p.max_turn_cos
        }
    }
    fn candidates(ctx: &Ctx, s: &Scratch, st: &StopIn) -> Vec<Cand> {
        let (net, p, at) = (ctx.net, ctx.p, xy(&st.pos));
        let r = if st.precision == Precision::Edge { p.radius } else { p.radius_far };
        let mut best: Vec<(u32, u32, f32, f32)> = Vec::new();
        net.grid.around(at, r, |e, seg| {
            let eu = e as usize;
            if p.speed[net.e_class[eu] as usize] <= 0.0 { return; }
            let g = net.geom(eu);
            let (d, t) = project(at, g[seg as usize], g[seg as usize + 1]);
            if d > r { return; }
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
            let (pt, off, mut de) = ([a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])], net.offset_of(eu, seg as usize, t), d);
            if !label.is_empty() {
                let tr = net.way_track[net.e_way[eu] as usize];
                if tr != NO_TRACK { de = if net.tracks[tr as usize] == label { de * 0.3 } else { de + 15.0 }; }
            }
            for dir in 0..2u8 {
                if ctx.cost(s, e << 1 | dir as u32).is_finite() { out.push(Cand { edge: e, dir, off, pt, emis: de * p.snap_cost, d }); }
            }
        }
        out.push(Cand { edge: NONE, dir: 0, off: 0.0, pt: at, emis: 0.0, d: f32::NAN });
        out
    }

    #[derive(Clone)]
    enum Via { Start, Path { from: u16, des: Vec<u32> }, Direct { from: u16 }, Straight { from: u16 } }

    pub fn pick_relation(net: &Net, p: &Profile, line_ref: &str, stops: &[StopIn]) -> Option<(u32, usize)> {
        if line_ref.is_empty() || stops.len() < 2 { return None; }
        let (mut per_stop, mut rels) = (Vec::with_capacity(stops.len()), Vec::new());
        for st in stops {
            let (at, r, mut v) = (xy(&st.pos), if st.precision == Precision::Edge { p.cover_r } else { p.cover_r * 3.0 }, Vec::new());
            net.grid.around(at, r, |e, seg| {
                let (eu, w) = (e as usize, net.e_way[e as usize] as usize);
                if net.way_kinds[w] & p.rel_kinds == 0 { return; }
                let g = net.geom(eu);
                if project(at, g[seg as usize], g[seg as usize + 1]).0 > r { return; }
                for &(ri, pos) in &net.way_rel[net.way_rel_off[w] as usize..net.way_rel_off[w + 1] as usize] {
                    let rel = &net.rels[ri as usize];
                    if rel.kind & p.rel_kinds != 0 && rel.line_ref == line_ref && !v.contains(&(ri, pos)) { v.push((ri, pos)); }
                }
            });
            for &(ri, _) in &v { if !rels.contains(&ri) { rels.push(ri); } }
            per_stop.push(v);
        }
        let mut best: Option<(u32, f32, usize)> = None;
        for &ri in &rels {
            let ordered = |rev: bool| -> usize {
                let (mut done, mut top) = (Vec::<(u32, usize)>::new(), 0);
                let mut step = |v: &[(u32, u32)]| {
                    let here: Vec<_> = v.iter().filter(|x| x.0 == ri).map(|&(_, pos)| (pos, 1 + done.iter().filter(|d| d.0 <= pos).map(|d| d.1).max().unwrap_or(0))).collect();
                    for h in here {
                        top = top.max(h.1);
                        done.push(h);
                    }
                };
                if rev { per_stop.iter().rev().for_each(|v| step(v)); } else { per_stop.iter().for_each(|v| step(v)); }
                top
            };
            let (f, b) = (ordered(false), ordered(true));
            let score = (f as f32).max(b as f32 * 0.95);
            if best.is_none_or(|x| score > x.1) { best = Some((ri, score, f.max(b))); }
        }
        let (ri, _, n) = best?;
        (n >= ((stops.len() as f32) * 0.6).ceil().max(2.0) as usize).then_some((ri, n))
    }

    pub fn match_pattern(net: &Net, p: &Profile, s: &mut Scratch, stops: &[StopIn], relation: Option<u32>) -> Matched {
        s.set_way_line(net, relation);
        let (ctx, n) = (Ctx { net, p }, stops.len());
        let cands: Vec<Vec<Cand>> = stops.iter().map(|st| candidates(&ctx, s, st)).collect();
        let (mut v, mut via, mut turned) = (cands[0].iter().map(|c| c.emis).collect::<Vec<_>>(), vec![vec![Via::Start; cands[0].len()]], Vec::with_capacity(n));
        for k in 0..n - 1 {
            let (ca, cb) = (&cands[k], &cands[k + 1]);
            let (mut tv, mut tback) = (v.clone(), vec![u16::MAX; ca.len()]);
            if k > 0 {
                for (i, c) in ca.iter().enumerate() {
                    if c.edge == NONE { continue; }
                    if let Some(j) = ca.iter().position(|o| o.edge == c.edge && o.dir != c.dir && o.off == c.off) {
                        if v[j] + p.reversal < tv[i] { (tv[i], tback[i]) = (v[j] + p.reversal, j as u16); }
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
            let from = match &via[k][chosen[k]] { Via::Path { from, .. } | Via::Direct { from } | Via::Straight { from } => *from as usize, Via::Start => 0 };
            leave[k - 1] = from;
            let tb = turned[k - 1][from];
            chosen[k - 1] = if tb != u16::MAX { tb as usize } else { from };
        }
        let (mut pts, mut at, mut hops) = (vec![cands[0][chosen[0]].pt], vec![0u32], Vec::with_capacity(n.saturating_sub(1)));
        let push = |pts: &mut Vec<[f32; 2]>, q: [f32; 2]| if pts.last().is_none_or(|l| dist(*l, q) > 0.01) { pts.push(q); };
        for k in 1..n {
            let (a, b) = (&cands[k - 1][leave[k - 1]], &cands[k][chosen[k]]);
            let kind = match &via[k][chosen[k]] {
                Via::Path { des, .. } => {
                    let (mut part, ea, eb) = (Vec::new(), a.edge as usize, b.edge as usize);
                    net.cut(ea, a.off, if a.dir == 0 { net.e_len[ea] } else { 0.0 }, &mut part);
                    let on_line = |e: usize| relation.is_some() && s.has_way_line(net.e_way[e]);
                    let (a_part, b_part) = (if a.dir == 0 { net.e_len[ea] - a.off } else { a.off }, if b.dir == 0 { b.off } else { net.e_len[eb] - b.off });
                    let (mut m, mut line_m) = (a_part + b_part, if on_line(ea) { a_part } else { 0.0 } + if on_line(eb) { b_part } else { 0.0 });
                    for &de in des.iter().skip(1) {
                        let (e, g) = ((de >> 1) as usize, net.geom((de >> 1) as usize));
                        if de & 1 == 0 { part.extend_from_slice(g); } else { part.extend(g.iter().rev()); }
                        m += net.e_len[e];
                        if on_line(e) { line_m += net.e_len[e]; }
                    }
                    net.cut(eb, if b.dir == 0 { 0.0 } else { net.e_len[eb] }, b.off, &mut part);
                    part.into_iter().for_each(|q| push(&mut pts, q));
                    if relation.is_some() && m > 0.0 && line_m >= 0.6 * m { HOP_LINE } else { HOP_NET }
                }
                Via::Direct { .. } => {
                    let mut part = Vec::new();
                    net.cut(a.edge as usize, a.off, b.off, &mut part);
                    part.into_iter().for_each(|q| push(&mut pts, q));
                    if relation.is_some() && s.has_way_line(net.e_way[a.edge as usize]) { HOP_LINE } else { HOP_NET }
                }
                Via::Straight { .. } | Via::Start => {
                    push(&mut pts, a.pt);
                    push(&mut pts, b.pt);
                    HOP_STRAIGHT
                }
            };
            push(&mut pts, b.pt);
            at.push(pts.len() as u32 - 1);
            hops.push(kind);
        }
        let (snap_m, off_map) = ((0..n).map(|k| cands[k][chosen[k]].d).collect(), cands.iter().map(|c| c.len() == 1).collect());
        let (pts, at) = simplify_hops(&pts, &at, 1.0);
        Matched { pts, at, hops, relation: relation.map_or(0, |r| net.rels[r as usize].id), snap_m, off_map }
    }
    fn hop(ctx: &Ctx, s: &mut Scratch, ca: &[Cand], va: &[f32], cb: &[Cand], straight: f32) -> (Vec<f32>, Vec<Via>) {
        let (net, p, nb, cur) = (ctx.net, ctx.p, cb.len(), s.next_round());
        let (mut best, mut how, mut pred, mut pred_src) = (vec![f32::INFINITY; nb], vec![Via::Start; nb], vec![NONE; nb], vec![0u16; nb]);
        let (vmin, max_len) = (va.iter().copied().fold(f32::INFINITY, f32::min), 5.0 * straight + 6000.0);
        for (j, b) in cb.iter().enumerate() {
            for (i, a) in ca.iter().enumerate() {
                if !va[i].is_finite() { continue; }
                if a.edge == NONE || b.edge == NONE {
                    let c = va[i] + p.gap + dist(a.pt, b.pt) / p.v_typ;
                    if c < best[j] { (best[j], how[j]) = (c, Via::Straight { from: i as u16 }); }
                } else if a.edge == b.edge && a.dir == b.dir {
                    let ahead = if a.dir == 0 { b.off - a.off } else { a.off - b.off };
                    if ahead >= 0.0 && ahead <= max_len {
                        let c = va[i] + ctx.cost(s, a.edge << 1 | a.dir as u32) * ahead / net.e_len[a.edge as usize].max(0.01);
                        if c < best[j] { (best[j], how[j]) = (c, Via::Direct { from: i as u16 }); }
                    }
                }
            }
        }
        let has_seed = ca.iter().enumerate().any(|(i, a)| a.edge != NONE && va[i].is_finite() && va[i] <= vmin + MARGIN && ctx.cost(s, a.edge << 1 | a.dir as u32).is_finite());
        let tgt_list: Vec<_> = if has_seed {
            cb.iter().enumerate().filter(|(_, b)| b.edge != NONE).map(|(j, b)| {
                let len = net.e_len[b.edge as usize].max(0.01);
                (b.edge << 1 | b.dir as u32, j as u16, (if b.dir == 0 { b.off / len } else { (len - b.off) / len }).clamp(0.0, 1.0))
            }).collect()
        } else { Vec::new() };
        if tgt_list.is_empty() { return (best.iter().zip(cb).map(|(b, c)| b + c.emis).collect(), how); }
        for &(de, _, _) in &tgt_list { s.get_mut(de as usize).tgt = cur; }
        let inv = 1.0 / cb.len() as f32;
        let goal = cb.iter().fold([0.0f32; 2], |c, b| [c[0] + b.pt[0] * inv, c[1] + b.pt[1] * inv]);
        let goal_r = cb.iter().map(|b| dist(b.pt, goal)).fold(0.0, f32::max);
        let min_per_m = (if s.way_line_set.is_empty() { ON_MODE } else { ON_LINE }) / p.speed.iter().copied().fold(0.0f32, f32::max).max(1.0);
        let dist_to_goal = |de: u32| (dist(net.node_xy[net.de_nodes(de).1 as usize], goal) - goal_r).max(0.0);
        let budget = vmin + (3.0 * straight + 3000.0) / p.v_typ + SEARCH_MARGIN;
        let mut bound = best.iter().zip(cb).map(|(b, c)| b + c.emis).fold(f32::INFINITY, f32::min) + SEARCH_MARGIN;
        let mut heap: BinaryHeap<Reverse<(u32, u32, u32)>> = BinaryHeap::new();
        for (i, a) in ca.iter().enumerate() {
            if a.edge == NONE || !va[i].is_finite() || va[i] > vmin + MARGIN { continue; }
            let de = a.edge << 1 | a.dir as u32;
            let c = ctx.cost(s, de);
            if !c.is_finite() { continue; }
            let len = net.e_len[a.edge as usize].max(0.01);
            let rest = (if a.dir == 0 { (len - a.off) / len } else { a.off / len }).clamp(0.0, 1.0);
            let (seed_len, d_goal) = (len * rest, dist_to_goal(de));
            let (g, f) = (va[i] + c * rest, va[i] + c * rest + d_goal * min_per_m);
            if seed_len + d_goal > max_len || g > budget || f >= bound { continue; }
            let st = s.get_mut(de as usize);
            if st.stamp != cur || g < st.dist {
                (st.stamp, st.dist, st.len_m, st.prev, st.src) = (cur, g, seed_len, SEED, i as u16);
                heap.push(Reverse((f.to_bits(), g.to_bits(), de)));
            }
        }
        let (check_turn, mut pops) = (p.max_turn_cos > -1.0, 0u32);
        while let Some(Reverse((fb, gb, de))) = heap.pop() {
            let (f, g) = (f32::from_bits(fb), f32::from_bits(gb));
            if f >= bound { break; }
            let du_state = *s.get(de as usize);
            if g > du_state.dist || g > budget { continue; }
            pops += 1;
            if pops > MAX_POPS { break; }
            let (_, end) = net.de_nodes(de);
            let h1 = if check_turn { net.de_heading(de, true) } else { [0.0, 0.0] };
            for &out in net.leaving(end) {
                if !ctx.turn_ok_with(de, h1, out) { continue; }
                let c = ctx.cost(s, out);
                if !c.is_finite() { continue; }
                let (ou, out_len) = (out as usize, net.e_len[(out >> 1) as usize]);
                if s.get(ou).tgt == cur {
                    for &(tde, j, frac) in &tgt_list {
                        if tde == out && du_state.len_m + out_len * frac <= max_len {
                            let (cand, j) = (g + c * frac, j as usize);
                            if cand < best[j] {
                                (best[j], pred[j], pred_src[j]) = (cand, de, du_state.src);
                                how[j] = Via::Path { from: du_state.src, des: Vec::new() };
                                bound = bound.min(cand + cb[j].emis + SEARCH_MARGIN);
                            }
                        }
                    }
                }
                let (nlen, d_goal) = (du_state.len_m + out_len, dist_to_goal(out));
                let (ng, nf) = (g + c, g + c + d_goal * min_per_m);
                if nlen + d_goal > max_len || ng > budget || nf >= bound { continue; }
                let ost = s.get_mut(ou);
                if ost.stamp != cur || ng < ost.dist {
                    (ost.stamp, ost.dist, ost.len_m, ost.prev, ost.src) = (cur, ng, nlen, de, du_state.src);
                    heap.push(Reverse((nf.to_bits(), ng.to_bits(), out)));
                }
            }
        }
        for j in 0..nb {
            if let Via::Path { from, .. } = how[j] {
                let (mut des, mut de) = (Vec::new(), pred[j]);
                while de != SEED && de != NONE {
                    des.push(de);
                    let pv = s.get(de as usize).prev;
                    if pv == SEED { break; }
                    de = pv;
                }
                des.reverse();
                debug_assert_eq!(from, pred_src[j]);
                how[j] = Via::Path { from, des };
            }
        }
        (best.iter().zip(cb).map(|(b, c)| b + c.emis).collect(), how)
    }
    fn simplify_hops(pts: &[[f32; 2]], at: &[u32], tol: f32) -> (Vec<[f32; 2]>, Vec<u32>) {
        let (mut out, mut new_at) = (vec![pts[0]], vec![0u32]);
        for w in at.windows(2) {
            let (a, b) = (w[0] as usize, w[1] as usize);
            if b > a {
                let seg = &pts[a..=b];
                let mut keep = vec![false; seg.len()];
                (keep[0], keep[seg.len() - 1]) = (true, true);
                let mut stack = vec![(0usize, seg.len() - 1)];
                while let Some((i, j)) = stack.pop() {
                    if j <= i + 1 { continue; }
                    let (mut worst, mut wi) = (0.0, i);
                    for m in i + 1..j {
                        let d = project(seg[m], seg[i], seg[j]).0;
                        if d > worst { (worst, wi) = (d, m); }
                    }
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
        candidates(&ctx, &s, st).iter().filter(|c| c.edge != NONE).map(|c| (c.edge, c.dir, c.d, net.e_class[c.edge as usize], net.way_track[net.e_way[c.edge as usize] as usize])).collect()
    }
}

#[cfg(test)]
mod tests {
    use crate::matcher::*;
    use crate::net::*;
    use kante_core::geo::LatLon;
    use kante_core::{Mode, Precision};

    const BOTH: u8 = F_FWD | F_BWD;
    fn stop(x: f32, y: f32, label: &'static str) -> (LatLon, &'static str) { (LatLon::from_xy(x, y), label) }
    fn off_line(m: &Matched, y: f32) -> f32 { m.pts.iter().map(|q| (q[1] - y).abs()).fold(0.0, f32::max) }
    fn run(net: &Net, mode: Mode, line: &str, stops: &[(LatLon, &'static str)]) -> Matched {
        let p = profile(mode).unwrap();
        let st: Vec<StopIn> = stops.iter().map(|(pos, l)| StopIn { pos: *pos, label: l, precision: Precision::Edge }).collect();
        let rel = pick_relation(net, &p, &norm_ref(line), &st).map(|r| r.0);
        match_pattern(net, &p, &mut Scratch::new(net), &st, rel)
    }

    #[test]
    fn matching_relations_detours_and_pool() {
        let (ox, oy) = (1000.0, 1000.0);
        let pts = [[ox, oy], [ox + 1000.0, oy], [ox + 2000.0, oy], [ox + 3000.0, oy], [ox, oy + 4.5], [ox + 1000.0, oy + 4.5], [ox + 2000.0, oy + 4.5], [ox + 3000.0, oy + 4.5]];
        let net = from_parts(&pts, &[(RAIL, BOTH, "", vec![0, 1, 2, 3]), (RAIL, BOTH, "", vec![4, 5, 6, 7]), (RAIL, BOTH, "", vec![1, 6]), (RAIL, BOTH, "", vec![5, 2])], &[(RK_TRAIN, "S1", vec![0])]);
        let m = run(&net, Mode::Rail, "S1", &[stop(ox + 100.0, oy - 3.0, ""), stop(ox + 1500.0, oy + 2.6, ""), stop(ox + 2900.0, oy - 3.0, "")]);
        assert!(m.hops == [HOP_LINE, HOP_LINE] && off_line(&m, oy) < 0.01);
        let net = from_parts(
            &[[ox, oy], [ox + 1000.0, oy], [ox + 2000.0, oy + 100.0], [ox + 2000.0, oy - 100.0]],
            &[(RAIL, BOTH, "", vec![0, 1]), (RAIL, BOTH, "", vec![1, 2]), (RAIL, BOTH, "", vec![1, 3])],
            &[],
        );
        let (a, b) = (stop(ox + 1900.0, oy + 95.0, ""), stop(ox + 1900.0, oy - 95.0, ""));
        assert_eq!(run(&net, Mode::Rail, "", &[a, b]).hops, vec![HOP_STRAIGHT]);
        let m = run(&net, Mode::Rail, "", &[a, stop(ox + 300.0, oy + 3.0, ""), b]);
        assert!(m.hops == [HOP_NET, HOP_NET] && m.pts.iter().any(|q| q[0] < ox + 400.0));
        let pts = [[ox, oy], [ox + 500.0, oy], [ox + 1000.0, oy], [ox, oy + 30.0], [ox + 500.0, oy + 30.0], [ox + 1000.0, oy + 30.0]];
        let fwd_only = classify([("highway", "secondary"), ("oneway", "yes")].into_iter(), 0).0[0].1;
        assert_eq!(fwd_only, F_FWD | F_BWD | F_BWD_WRONG);
        let net = from_parts(&pts, &[(SECONDARY, fwd_only, "", vec![0, 1, 2]), (SECONDARY, fwd_only, "", vec![5, 4, 3]), (SECONDARY, BOTH, "", vec![0, 3]), (SECONDARY, BOTH, "", vec![2, 5])], &[]);
        assert!(off_line(&run(&net, Mode::Bus, "", &[stop(ox + 50.0, oy - 5.0, ""), stop(ox + 500.0, oy + 16.0, ""), stop(ox + 950.0, oy - 5.0, "")]), oy) < 0.01);
        assert!(off_line(&run(&net, Mode::Bus, "", &[stop(ox + 950.0, oy + 35.0, ""), stop(ox + 50.0, oy + 35.0, "")]), oy + 30.0) < 0.01);
        assert!(run(&net, Mode::Bus, "", &[stop(ox + 950.0, oy - 5.0, ""), stop(ox + 50.0, oy - 5.0, "")]).pts.iter().any(|q| (q[1] - (oy + 30.0)).abs() < 0.01));
        let (mut pts, mut ways) = (Vec::new(), Vec::new());
        for (k, tr) in ["1", "2", "3", "4"].iter().enumerate() {
            let y = oy + k as f32 * 5.0;
            pts.extend([[ox, y], [ox + 2000.0, y]]);
            ways.push((RAIL, BOTH, *tr, vec![2 * k, 2 * k + 1]));
        }
        assert!(off_line(&run(&from_parts(&pts, &ways, &[]), Mode::Rail, "", &[stop(ox + 500.0, oy + 13.0, "3"), stop(ox + 1500.0, oy + 13.0, "3")]), oy + 10.0) < 0.01);
        let pts = [[ox, oy], [ox + 400.0, oy], [ox + 800.0, oy], [ox + 800.0, oy + 40.0], [ox + 400.0, oy + 40.0], [ox, oy + 40.0]];
        let ways = [
            (TERTIARY, F_FWD, "", vec![0, 1]), (TERTIARY, F_FWD, "", vec![1, 2]), (TERTIARY, BOTH, "", vec![2, 3]),
            (TERTIARY, F_FWD, "", vec![3, 4]), (TERTIARY, F_FWD, "", vec![4, 5]), (TERTIARY, BOTH, "", vec![5, 0]),
        ];
        let net = from_parts(&pts, &ways, &[(RK_BUS, "7", vec![0, 1, 2]), (RK_BUS, "7", vec![3, 4, 5])]);
        let (p, st) = (profile(Mode::Bus).unwrap(), |x: f32, y: f32| StopIn { pos: LatLon::from_xy(x, y), label: "", precision: Precision::Edge });
        let back = [st(ox + 700.0, oy + 44.0), st(ox + 400.0, oy + 44.0), st(ox + 100.0, oy + 44.0)];
        let fwd = [st(ox + 100.0, oy - 4.0), st(ox + 400.0, oy - 4.0), st(ox + 700.0, oy - 4.0)];
        assert_eq!(
            (pick_relation(&net, &p, "7", &fwd).map(|r| r.0), pick_relation(&net, &p, "7", &back).map(|r| r.0), pick_relation(&net, &p, "8", &back)),
            (Some(0), Some(1), None)
        );
        assert_eq!(pick_relation(&from_parts(&pts, &ways, &[(RK_BUS, "9", vec![0, 1, 2])]), &p, "9", &[st(ox + 700.0, oy - 4.0), st(ox + 100.0, oy - 4.0)]).map(|r| r.1), Some(2));
        let line_net = from_parts(&[[ox, oy], [ox + 3000.0, oy]], &[(RAIL, BOTH, "", vec![0, 1])], &[]);
        let m = run(
            &line_net, Mode::Rail, "",
            &[stop(ox + 100.0, oy, ""), stop(ox + 1000.0, oy, ""), stop(ox + 2000.0, oy + 3000.0, ""), stop(ox + 2900.0, oy, ""), stop(ox + 2950.0, oy, "")],
        );
        assert_eq!((m.hops, m.at.len()), (vec![HOP_NET, HOP_STRAIGHT, HOP_STRAIGHT, HOP_NET], 5));
        assert_eq!((norm_ref("IC 1"), norm_ref("S 3"), norm_track("07"), norm_track("3a"), norm_track("0")), (norm_ref("ic1"), "S3".into(), "7".into(), "3A".into(), "0".into()));
        assert_eq!(crate::encode([LatLon::from_deg(38.5, -120.2), LatLon::from_deg(40.7, -120.95), LatLon::from_deg(43.252, -126.453)]), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
        let hnet = from_parts(&[[1000.0, 1000.0], [1000.0, 1000.0], [1100.0, 1000.0], [1100.0, 1000.0], [1100.0, 1000.0]], &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])], &[]);
        assert_eq!(
            (hnet.geom(0).len(), hnet.de_heading(0, false), hnet.de_heading(0, true), hnet.de_heading(1, false), hnet.de_heading(1, true)),
            (5, [1.0, 0.0], [1.0, 0.0], [-1.0, 0.0], [-1.0, 0.0])
        );
        let loop_net = from_parts(
            &[
                [ox, oy], [ox, oy + 3000.0], [ox - 1500.0, oy + 5000.0], [ox + 500.0, oy + 6200.0],
                [ox + 2500.0, oy + 5000.0], [ox + 1000.0, oy + 3000.0], [ox + 1000.0, oy],
            ],
            &[(RAIL, BOTH, "", vec![0, 1, 2]), (RAIL, BOTH, "", vec![2, 3, 4]), (RAIL, BOTH, "", vec![4, 5, 6])],
            &[(RK_TRAIN, "RE1", vec![0, 1, 2])],
        );
        assert_eq!(run(&loop_net, Mode::Rail, "RE1", &[stop(ox, oy + 100.0, ""), stop(ox + 1000.0, oy + 100.0, "")]).hops, vec![HOP_STRAIGHT]);
        let curve_net = from_parts(
            &[[ox, oy], [ox + 400.0, oy + 1100.0], [ox + 1000.0, oy + 1600.0], [ox + 1600.0, oy + 1100.0], [ox + 2000.0, oy]],
            &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])],
            &[(RK_TRAIN, "RE1", vec![0])],
        );
        let m = run(&curve_net, Mode::Rail, "RE1", &[stop(ox, oy, ""), stop(ox + 2000.0, oy, "")]);
        let len_m: f32 = m.pts.windows(2).map(|w| dist(w[0], w[1])).sum();
        assert!(m.hops == [HOP_LINE] && len_m > 3500.0 && len_m < 5000.0);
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
        assert!((sh.piece_len(0, 0, 2).unwrap() - way).abs() < 0.01 && (sh.piece_len(0, 1, 2).unwrap() - sh.hop(1)[0].dist_m(&sh.hop(1)[1])).abs() < 0.01);
        sh.hop_kind[1] = crate::HOP_STRAIGHT;
        assert!(sh.piece_len(0, 0, 2).is_none() && sh.piece_len(0, 0, 1).is_some());
        let (a, b, mut out, mut ix) = (p(46.94, 7.44), p(46.95, 7.45), crate::Shapes { hop_off: vec![0].into(), ..Default::default() }, Default::default());
        let (net, straight) = (crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET), crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_STRAIGHT));
        assert_eq!(crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET), net);
        assert!(net != straight && (out.hop_kind[net as usize], out.hop_kind[straight as usize]) == (HOP_NET, HOP_STRAIGHT) && out.hop_off == vec![0, 2, 4]);
    }
}
