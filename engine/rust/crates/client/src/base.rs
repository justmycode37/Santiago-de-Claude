//! The timetable of the whole country, and what of the map is needed before any part of it is.
use anyhow::{ensure, Result};
#[cfg(not(target_arch = "wasm32"))]
use anyhow::Context;
#[cfg(not(target_arch = "wasm32"))]
use kante_answer::file::put;
use kante_answer::file::{get, InV4, OutV4};
use kante_core::ground::Cell;
use kante_core::*;
use kante_raptor::{ChGraph, PrecomputedBounds, PrecomputedWalks};
use kante_search::{near::NearCatalog, shards};
use kante_shapes::Shapes;
use serde::{Deserialize, Serialize};

/// `lifts`: of the whole walking network. `trips`: `Timetable::trips_fingerprint`.
#[derive(Serialize, Deserialize)]
pub struct Map {
    pub cells: Vec<Cell>,
    pub lifts: (f32, Vec<f32>),
    pub hours_str: flat::Strs,
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub trips: u64,
    pub near: Option<NearCatalog>,
    pub text: Option<shards::Catalog>,
}

pub struct Base {
    pub map: Map,
    pub tt: Timetable,
    pub bounds: PrecomputedBounds,
    pub links: kante_answer::state::StopLinks,
    pub paths: Footpaths,
    pub shapes: Shapes,
}
/// The file `base`, and of which release it is.
pub fn read(data: &[u8]) -> Result<(u64, Base)> {
    kante_answer::file::read_v4(data, 0, |r| {
        Ok(Base {
            map: get(r)?,
            tt: get_timetable(r)?,
            bounds: get_bounds(r)?,
            links: get_links(r)?,
            paths: get_footpaths(r)?,
            shapes: get_shapes(r)?,
        })
    })
}

#[cfg(not(target_arch = "wasm32"))]
fn put_min_steps(w: &mut OutV4, v: impl ExactSizeIterator<Item = i32>) -> Result<()> {
    w.put_u32(u32::try_from(v.len()).context("column too long")?)?;
    let mut last = 0i32;
    for x in v {
        let d = x.wrapping_sub(last);
        last = x;
        if d % 60 == 0 {
            let m = d / 60;
            let zz = ((m << 1) ^ (m >> 31)) as u32;
            w.put_u64(u64::from(zz) << 1)?;
        } else {
            let zz = ((d << 1) ^ (d >> 31)) as u32;
            w.put_u64((u64::from(zz) << 1) | 1)?;
        }
    }
    Ok(())
}

fn get_min_steps(r: &mut InV4, len: usize, mut each: impl FnMut(usize, i32)) -> Result<()> {
    let n = r.get_u32()? as usize;
    ensure!(n == len, "columns of different lengths");
    let mut last = 0i32;
    for i in 0..n {
        let u = r.get_u64()?;
        let zz = (u >> 1) as u32;
        let v = ((zz >> 1) as i32) ^ -((zz & 1) as i32);
        let d = if u & 1 == 0 { v.wrapping_mul(60) } else { v };
        last = last.wrapping_add(d);
        each(i, last);
    }
    Ok(())
}

fn get_min_vec(r: &mut InV4) -> Result<Vec<i32>> {
    let n = r.get_u32()? as usize;
    let mut out = Vec::with_capacity(n);
    let mut last = 0i32;
    for _ in 0..n {
        let u = r.get_u64()?;
        let zz = (u >> 1) as u32;
        let v = ((zz >> 1) as i32) ^ -((zz & 1) as i32);
        let d = if u & 1 == 0 { v.wrapping_mul(60) } else { v };
        last = last.wrapping_add(d);
        out.push(last);
    }
    Ok(out)
}

#[cfg(not(target_arch = "wasm32"))]
pub fn put_timetable(w: &mut OutV4, tt: &Timetable) -> Result<()> {
    let mut rest = tt.clone();
    (rest.trips, rest.trip_times, rest.times) = Default::default();
    (rest.strings, rest.stop_patterns) = Default::default();
    (rest.patterns, rest.pattern_stops, rest.pattern_flags) = Default::default();
    (rest.stop_pattern_off, rest.continuations, rest.official_transfers) = Default::default();
    put(w, &rest)?;
    // Patterns, stops, flags, offsets, continuations, official transfers (columnar varints instead of bincode).
    w.put_steps(tt.patterns.iter().map(|p| p.line as i32))?;
    w.put_u32_steps(tt.patterns.iter().map(|p| p.stops_off))?;
    for p in &tt.patterns {
        w.put_u32(u32::from(p.n_stops))?;
    }
    w.put_u32_steps(tt.patterns.iter().map(|p| p.trips_off))?;
    for p in &tt.patterns {
        w.put_u32(p.n_trips)?;
    }
    w.put_steps(tt.pattern_stops.iter().map(|&s| s as i32))?;
    w.put_u32(u32::try_from(tt.pattern_flags.len()).context("pattern_flags too long")?)?;
    w.put_bytes(&tt.pattern_flags)?;
    w.put_u32_steps(tt.stop_pattern_off.iter().copied())?;
    w.put_steps(tt.continuations.iter().map(|c| c.from as i32))?;
    w.put_steps(tt.continuations.iter().map(|c| c.to as i32))?;
    w.put_steps(tt.continuations.iter().map(|c| c.service as i32))?;
    w.put_steps(tt.official_transfers.iter().map(|o| o.from as i32))?;
    w.put_steps(tt.official_transfers.iter().map(|o| o.to as i32))?;
    for o in &tt.official_transfers {
        w.put_u32(u32::from(o.secs))?;
    }
    // The words of the trips without their ids, in the order they are first used in.
    let (mut words, mut at) = (vec![""], rustc_hash::FxHashMap::<&str, u32>::from_iter([("", 0)]));
    let mut of = |i: StrIdx| {
        let s = tt.str(i);
        *at.entry(s).or_insert_with(|| {
            words.push(s);
            words.len() as u32 - 1
        }) as i32
    };
    let (heads, names): (Vec<i32>, Vec<i32>) = tt.trips.iter().map(|t| (of(t.headsign), of(t.short_name))).unzip();
    put(w, &words)?;
    w.put_steps(tt.trips.iter().map(|t| t.service as i32))?;
    for col in [heads, names] {
        w.put_steps(col.into_iter())?;
    }
    w.put_steps(tt.trips.iter().map(|t| i32::from(t.headway_s) << 8 | i32::from(t.flags)))?;
    w.put_steps(tt.trip_times.iter().map(|t| t.off as i32))?;
    put_min_steps(w, tt.trip_times.iter().map(|t| t.start))?;
    put_min_steps(w, tt.times.iter().copied())?;
    let ids = trip_ids::TripIds::encode((0..tt.trips.len() as u32).map(|t| tt.str(tt.trips[t as usize].gtfs_id)));
    put(w, &(&ids.templates, &ids.literal))?;
    for col in [&ids.keys, &ids.numbers] {
        w.put_steps(col.iter().map(|&v| i32::from(v)))?;
    }
    Ok(())
}

pub fn get_timetable(r: &mut InV4) -> Result<Timetable> {
    let mut tt: Timetable = get(r)?;
    let mut patterns = r.get_vec(|line| Pattern {
        line: line as u32,
        stops_off: 0,
        n_stops: 0,
        trips_off: 0,
        n_trips: 0,
    })?;
    let n_pat = patterns.len();
    r.get_steps(n_pat, |i, v| patterns[i].stops_off = v as u32)?;
    for p in &mut patterns {
        p.n_stops = r.get_u32()? as u16;
    }
    r.get_steps(n_pat, |i, v| patterns[i].trips_off = v as u32)?;
    for p in &mut patterns {
        p.n_trips = r.get_u32()?;
    }
    tt.patterns = patterns;
    tt.pattern_stops = r.get_vec(|s| s as StopIdx)?.into();
    let n_pf = r.get_u32()? as usize;
    let mut pf = vec![0u8; n_pf];
    r.get_bytes(&mut pf)?;
    tt.pattern_flags = pf.into();
    tt.stop_pattern_off = r.get_vec(|v| v as u32)?.into();
    let mut conts = r.get_vec(|from| Continuation { from: from as TripIdx, to: 0, service: 0 })?;
    let n_cont = conts.len();
    r.get_steps(n_cont, |i, v| conts[i].to = v as TripIdx)?;
    r.get_steps(n_cont, |i, v| conts[i].service = v as ServiceIdx)?;
    tt.continuations = conts.into();
    let mut off_tr = r.get_vec(|from| OfficialTransfer { from: from as StopIdx, to: 0, secs: 0 })?;
    let n_ot = off_tr.len();
    r.get_steps(n_ot, |i, v| off_tr[i].to = v as StopIdx)?;
    for o in &mut off_tr {
        o.secs = r.get_u32()? as u16;
    }
    tt.official_transfers = off_tr;
    tt.strings = get::<Vec<String>>(r)?.into();
    let none = Trip {
        pattern: 0,
        service: 0,
        headsign: 0,
        short_name: 0,
        gtfs_id: 0,
        sjyid: 0,
        headway_s: 0,
        flags: 0,
        pad: 0,
    };
    let mut trips = r.get_vec(|service| Trip { service: service as u32, ..none })?;
    let n = trips.len();
    r.get_steps(n, |i, v| trips[i].headsign = v as u32)?;
    r.get_steps(n, |i, v| trips[i].short_name = v as u32)?;
    r.get_steps(n, |i, v| (trips[i].headway_s, trips[i].flags) = ((v >> 8) as u16, v as u8))?;
    let mut times = r.get_vec(|off| TripTimes { off: off as u32, start: 0 })?;
    ensure!(times.len() == n, "times cut short");
    get_min_steps(r, n, |i, v| times[i].start = v)?;
    tt.times = get_min_vec(r)?.into();
    let (templates, literal) = get(r)?;
    let (keys, numbers) = (r.get_vec(|v| v as u16)?, r.get_vec(|v| v as u16)?);
    ensure!(keys.len() == n && numbers.len() == n, "ids cut short");
    tt.ids =
        Some(std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys: keys.into(), numbers: numbers.into() }));
    let mut cursor = tt.stop_pattern_off.to_vec();
    tt.stop_patterns = vec![(0, 0); tt.pattern_stops.len()];
    for (p, pat) in tt.patterns.iter().enumerate() {
        for t in &mut trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize] {
            t.pattern = p as u32;
        }
        for i in 0..pat.n_stops {
            let at = &mut cursor[tt.pattern_stops[pat.stops_off as usize + i as usize] as usize];
            tt.stop_patterns[*at as usize] = (p as u32, i);
            *at += 1;
        }
    }
    (tt.trips, tt.trip_times) = (trips.into(), times.into());
    Ok(tt)
}

#[cfg(not(target_arch = "wasm32"))]
fn put_ch_csr(w: &mut OutV4, off: &[u32], to: &[u32], wt: &[time::Secs]) -> Result<()> {
    w.put_u32_steps(off.iter().copied())?;
    w.put_u32(to.len() as u32)?;
    for (r, row) in off.windows(2).enumerate() {
        let mut last = r as u32;
        for &nb in &to[row[0] as usize..row[1] as usize] {
            w.put_u32(nb - last)?;
            last = nb;
        }
    }
    for &x in wt {
        w.put_u32(x as u32)?;
    }
    Ok(())
}

fn get_ch_csr(r: &mut InV4) -> Result<(Vec<u32>, Vec<u32>, Vec<time::Secs>)> {
    let off: Vec<u32> = r.get_vec(|v| v as u32)?;
    let n_edges = r.get_u32()? as usize;
    ensure!(off.last().copied().unwrap_or(0) as usize == n_edges, "ch csr length mismatch");
    let mut to = Vec::with_capacity(n_edges);
    for (row_idx, row) in off.windows(2).enumerate() {
        let mut last = row_idx as u32;
        for _ in row[0]..row[1] {
            last = last.wrapping_add(r.get_u32()?);
            to.push(last);
        }
    }
    let mut wt = Vec::with_capacity(n_edges);
    for _ in 0..n_edges {
        wt.push(r.get_u32()? as time::Secs);
    }
    Ok((off, to, wt))
}

#[cfg(not(target_arch = "wasm32"))]
pub fn put_bounds(w: &mut OutV4, b: &PrecomputedBounds) -> Result<()> {
    w.put_u32_steps(b.csr_off.iter().copied())?;
    w.put_u32(b.csr_from.len() as u32)?;
    for row in b.csr_off.windows(2) {
        let mut last = 0u32;
        for &u in &b.csr_from[row[0] as usize..row[1] as usize] {
            w.put_u32(u.wrapping_sub(last))?;
            last = u;
        }
    }
    w.put_steps(b.csr_w.iter().copied())?;
    w.put_steps(b.pat_span.iter().map(|s| s.0))?;
    w.put_steps(b.pat_span.iter().map(|s| s.1.wrapping_sub(s.0)))?;
    match &b.ch {
        Some(ch) if ch.is_valid() => {
            w.put_u8(1)?;
            w.put_f32_le(ch.ch_speed)?;
            w.put_i32(ch.ch_max_walk)?;
            for &h in &ch.fp_hashes {
                w.put_u64_le(h)?;
            }
            w.put_u32(ch.rank.len() as u32)?;
            if ch.rank.len() <= u16::MAX as usize {
                for &rk in &ch.rank {
                    w.put_u16_le(rk as u16)?;
                }
            } else {
                for &rk in &ch.rank {
                    w.put_u32(rk)?;
                }
            }
            put_ch_csr(w, &ch.fwd_off, &ch.fwd_to, &ch.fwd_w)?;
            put_ch_csr(w, &ch.bwd_off, &ch.bwd_to, &ch.bwd_w)?;
        }
        _ => w.put_u8(0)?,
    }
    match &b.walks {
        Some(pw) => {
            w.put_u8(1)?;
            w.put_u32_steps(pw.off.iter().copied())?;
            w.put_u32(pw.from.len() as u32)?;
            for row in pw.off.windows(2) {
                let mut last = 0u32;
                for &u in &pw.from[row[0] as usize..row[1] as usize] {
                    w.put_u32(u.wrapping_sub(last))?;
                    last = u;
                }
            }
            w.put_steps(pw.var_m.iter().map(|&v| i32::from(v)))?;
            w.put_steps(pw.fix_s.iter().map(|&v| i32::from(v)))?;
        }
        None => w.put_u8(0)?,
    }
    Ok(())
}

pub fn get_bounds(r: &mut InV4) -> Result<PrecomputedBounds> {
    let csr_off: Vec<u32> = r.get_vec(|v| v as u32)?;
    let n_edges = r.get_u32()? as usize;
    ensure!(csr_off.last().copied().unwrap_or(0) as usize == n_edges, "bounds csr length mismatch");
    let mut csr_from = Vec::with_capacity(n_edges);
    for row in csr_off.windows(2) {
        let mut last = 0u32;
        for _ in row[0]..row[1] {
            last = last.wrapping_add(r.get_u32()?);
            csr_from.push(last);
        }
    }
    let csr_w: Vec<time::Secs> = r.get_vec(|v| v)?;
    let mut pat_span: Vec<(time::Secs, time::Secs)> = r.get_vec(|lo| (lo, 0))?;
    let n_pat = pat_span.len();
    r.get_steps(n_pat, |i, d| pat_span[i].1 = pat_span[i].0.wrapping_add(d))?;
    let ch = if r.get_u8()? != 0 {
        let ch_speed = r.get_f32_le()?;
        let ch_max_walk = r.get_i32()?;
        let fp_hashes = [r.get_u64_le()?, r.get_u64_le()?, r.get_u64_le()?];
        let n_rank = r.get_u32()? as usize;
        let mut rank = Vec::with_capacity(n_rank);
        if n_rank <= u16::MAX as usize {
            for _ in 0..n_rank {
                rank.push(r.get_u16_le()? as u32);
            }
        } else {
            for _ in 0..n_rank {
                rank.push(r.get_u32()?);
            }
        }
        let (fwd_off, fwd_to, fwd_w) = get_ch_csr(r)?;
        let (bwd_off, bwd_to, bwd_w) = get_ch_csr(r)?;
        Some(ChGraph { ch_speed, ch_max_walk, fp_hashes, rank, fwd_off, fwd_to, fwd_w, bwd_off, bwd_to, bwd_w })
    } else {
        None
    };
    let walks = if r.get_u8()? != 0 {
        let off: Vec<u32> = r.get_vec(|v| v as u32)?;
        let n_edges = r.get_u32()? as usize;
        ensure!(off.last().copied().unwrap_or(0) as usize == n_edges, "walks csr length mismatch");
        let mut from = Vec::with_capacity(n_edges);
        for row in off.windows(2) {
            let mut last = 0u32;
            for _ in row[0]..row[1] {
                last = last.wrapping_add(r.get_u32()?);
                from.push(last);
            }
        }
        let var_m: Vec<u16> = r.get_vec(|v| v as u16)?;
        let fix_s: Vec<u16> = r.get_vec(|v| v as u16)?;
        ensure!(var_m.len() == n_edges && fix_s.len() == n_edges, "walks weights length mismatch");
        Some(PrecomputedWalks { off, from, var_m, fix_s })
    } else {
        None
    };
    Ok(PrecomputedBounds { csr_off, csr_from, csr_w, pat_span, ch, walks })
}

#[cfg(not(target_arch = "wasm32"))]
fn put_dist_cm(w: &mut OutV4, d: f32) -> Result<()> {
    let q = (d * 100.0).round();
    if d.is_finite() && (0.0..=65534.0).contains(&q) {
        w.put_u32(q as u32)
    } else {
        w.put_u32(65535)?;
        w.put_f32_le(d)
    }
}
fn get_dist_cm(r: &mut InV4) -> Result<f32> {
    let q = r.get_u32()?;
    if q == 65535 {
        r.get_f32_le()
    } else {
        Ok(q as f32 * 0.01)
    }
}

/// Where the boarding points join the walking network. Columnar delta-coded & quantized for speed & size.
#[cfg(not(target_arch = "wasm32"))]
pub fn put_links(w: &mut OutV4, l: &LinkData, stop_edges: &[u32]) -> Result<()> {
    let links = &l.links;
    ensure!(stop_edges.len() == links.len(), "stop_edges length mismatch");
    w.put_u32(links.len() as u32)?;
    let mut matched_idx = Vec::with_capacity(links.len());
    for (i, x) in links.iter().enumerate() {
        w.put_u8(x.matched as u8)?;
        if x.matched != LinkMatch::None {
            matched_idx.push(i);
        }
    }
    w.put_steps(matched_idx.iter().map(|&i| stop_edges[i] as i32))?;
    w.put_steps(matched_idx.iter().map(|&i| links[i].snap_pos.lat))?;
    w.put_steps(matched_idx.iter().map(|&i| links[i].snap_pos.lon))?;
    for &i in &matched_idx {
        w.put_u16_le((links[i].snap_frac.clamp(0.0, 1.0) * 65535.0).round() as u16)?;
    }
    for &i in &matched_idx {
        put_dist_cm(w, links[i].snap_dist_m)?;
    }
    for &i in &matched_idx {
        w.put_u8(links[i].level as u8)?;
    }
    for &i in &matched_idx {
        w.put_u8(links[i].osm_type)?;
    }
    for &i in &matched_idx {
        w.put_u8(links[i].side_side)?;
    }
    for &i in &matched_idx {
        w.put_u8(links[i].side_ref_kind)?;
    }
    for &i in &matched_idx {
        let x = &links[i];
        if x.side_side <= 7 {
            w.put_u32(x.side_street)?;
            w.put_u32(x.side_place)?;
            put_dist_cm(w, x.side_dist_m)?;
            w.put_i32(i32::from(x.side_line_bearing))?;
        }
    }
    put(w, &l.side_strings)
}
pub fn get_links(r: &mut InV4) -> Result<kante_answer::state::StopLinks> {
    let n = r.get_u32()? as usize;
    let mut links = Vec::with_capacity(n);
    let mut matched_idx = Vec::with_capacity(n);
    for i in 0..n {
        let matched = match r.get_u8()? {
            0 => LinkMatch::None,
            1 => LinkMatch::Sloid,
            2 => LinkMatch::Label,
            3 => LinkMatch::Nearest,
            _ => anyhow::bail!("bad link match kind"),
        };
        if matched != LinkMatch::None {
            matched_idx.push(i);
        }
        links.push(FlatStopLink {
            osm_id: 0,
            snap_edge: u32::MAX,
            snap_frac: 0.0,
            snap_pos: LatLon::NONE,
            snap_dist_m: 0.0,
            side_street: 0,
            side_place: 0,
            side_dist_m: 0.0,
            side_line_bearing: 0,
            matched,
            level: LEVEL_NONE,
            osm_type: 0,
            side_side: u8::MAX,
            side_ref_kind: u8::MAX,
            pad: 0,
        });
    }
    let m = matched_idx.len();
    r.get_steps(m, |k, v| links[matched_idx[k]].snap_edge = v as u32)?;
    r.get_steps(m, |k, v| links[matched_idx[k]].snap_pos.lat = v)?;
    r.get_steps(m, |k, v| links[matched_idx[k]].snap_pos.lon = v)?;
    for &i in &matched_idx {
        links[i].snap_frac = r.get_u16_le()? as f32 / 65535.0;
    }
    for &i in &matched_idx {
        links[i].snap_dist_m = get_dist_cm(r)?;
    }
    for &i in &matched_idx {
        links[i].level = r.get_u8()? as Level2;
    }
    for &i in &matched_idx {
        links[i].osm_type = r.get_u8()?;
    }
    for &i in &matched_idx {
        links[i].side_side = r.get_u8()?;
    }
    for &i in &matched_idx {
        links[i].side_ref_kind = r.get_u8()?;
    }
    for &i in &matched_idx {
        if links[i].side_side <= 7 {
            links[i].side_street = r.get_u32()?;
            links[i].side_place = r.get_u32()?;
            links[i].side_dist_m = get_dist_cm(r)?;
            links[i].side_line_bearing = r.get_i32()? as i16;
        }
    }
    Ok(kante_answer::state::StopLinks { links: links.into(), side_strings: get(r)? })
}

pub fn put_footpaths(w: &mut OutV4, f: &Footpaths) -> Result<()> {
    w.put_u32_steps(f.off.iter().copied())?;
    w.put_steps(f.edges.iter().map(|e| e.to as i32))?;
    w.put_steps(f.edges.iter().map(|e| i32::from(e.var_m)))?;
    w.put_steps(f.edges.iter().map(|e| i32::from(e.fix_s)))
}
pub fn get_footpaths(r: &mut InV4) -> Result<Footpaths> {
    let off: Vec<u32> = r.get_vec(|v| v as u32)?;
    let mut edges = r.get_vec(|to| FootpathEdge { to: to as u32, var_m: 0, fix_s: 0 })?;
    let n = edges.len();
    ensure!(off.last().copied().unwrap_or(0) as usize == n, "footpaths length mismatch");
    r.get_steps(n, |i, v| edges[i].var_m = v as u16)?;
    r.get_steps(n, |i, v| edges[i].fix_s = v as u16)?;
    Ok(Footpaths { off: off.into(), edges: edges.into(), ..Default::default() })
}

/// The lines the vehicles run along, without their points (`kante_shapes::Block`).
#[cfg(not(target_arch = "wasm32"))]
pub fn put_shapes(w: &mut OutV4, s: &Shapes) -> Result<()> {
    for col in [&s.pattern_shape, &s.shape_off, &s.shape_hops] {
        w.put_steps(col.iter().map(|&v| v as i32))?;
    }
    put(w, &(&s.relation, &s.hop_kind))?;
    w.put_u32(s.hop_m.len() as u32)?;
    for &m in s.hop_m.iter() {
        w.put_u32((m.max(0.0) * 10.0).round() as u32)?;
    }
    Ok(())
}
pub fn get_shapes(r: &mut InV4) -> Result<Shapes> {
    let mut col = || Ok::<_, anyhow::Error>(flat::Arr::from(r.get_vec(|v| v as u32)?));
    let (pattern_shape, shape_off, shape_hops) = (col()?, col()?, col()?);
    let (relation, hop_kind) = get(r)?;
    let n_hm = r.get_u32()? as usize;
    let mut hm = Vec::with_capacity(n_hm);
    for _ in 0..n_hm {
        hm.push(r.get_u32()? as f32 * 0.1);
    }
    Ok(Shapes { pattern_shape, shape_off, shape_hops, relation, hop_kind, hop_m: hm.into(), ..Default::default() })
}

/// The base unpacked in a file, on a phone: its large arrays are read where they lie, which takes none of the app's own memory.
#[cfg(not(target_arch = "wasm32"))]
pub mod kept {
    use super::*;
    use anyhow::Context;
    use std::io::Read;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

    /// One more with every change to how any of it is laid out, and to what `read` above makes of the file `base`.
    const LAYOUT: u32 = 6;
    type Ids<'a> = (
        &'a Vec<(String, String)>,
        &'a std::collections::BTreeMap<u32, String>,
        &'a flat::Arr<u16>,
        &'a flat::Arr<u16>,
    );
    type ChSer<'a> = (
        f32,
        time::Secs,
        [u64; 3],
        &'a Vec<u32>,
        &'a Vec<u32>,
        &'a Vec<u32>,
        &'a Vec<time::Secs>,
        &'a Vec<u32>,
        &'a Vec<u32>,
        &'a Vec<time::Secs>,
    );
    type ChOwn = (
        f32,
        time::Secs,
        [u64; 3],
        Vec<u32>,
        Vec<u32>,
        Vec<u32>,
        Vec<time::Secs>,
        Vec<u32>,
        Vec<u32>,
        Vec<time::Secs>,
    );

    fn schema(path: &Path, release: u64) -> String {
        let what = path.file_stem().unwrap_or_default().to_string_lossy();
        format!("app-{what}-{}-{LAYOUT}-{release:016x}", crate::FORMAT)
    }
    /// Every other content has another one.
    fn sum(path: &Path) -> Result<u64> {
        let (mut file, mut block) = (std::fs::File::open(path)?, Vec::with_capacity(1 << 20));
        let (mut lanes, mut len) = ([1u64, 2, 3, 4], 0u64);
        let mix = |h: u64, w: u64| (h ^ w).rotate_left(23).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        loop {
            block.clear();
            let n = file.by_ref().take(1 << 20).read_to_end(&mut block)?;
            block.resize(n.next_multiple_of(32), 0);
            for words in block.as_chunks::<32>().0 {
                for (h, w) in lanes.iter_mut().zip(words.as_chunks::<8>().0) {
                    *h = mix(*h, u64::from_le_bytes(*w));
                }
            }
            len += n as u64;
            if n < 1 << 20 {
                return Ok(lanes.into_iter().fold(len, mix));
            }
        }
    }
    /// Checked as a whole before anything in it is believed: what is mapped is read as it lies there.
    fn load<T: serde::de::DeserializeOwned>(path: &Path, release: u64) -> Result<T> {
        let known = std::fs::read(path.with_extension("sum"))?;
        ensure!(known == sum(path)?.to_le_bytes(), "damaged");
        io::load(path, &schema(path, release))
    }
    pub fn write(path: &Path, release: u64, b: &Base) -> Result<()> {
        let ids = b.tt.ids.as_ref().map(|i| (&i.templates, &i.literal, &i.keys, &i.numbers));
        let ids: Option<Ids> = ids;
        let ch: Option<ChSer> = b.bounds.ch.as_ref().map(|c| {
            (
                c.ch_speed,
                c.ch_max_walk,
                c.fp_hashes,
                &c.rank,
                &c.fwd_off,
                &c.fwd_to,
                &c.fwd_w,
                &c.bwd_off,
                &c.bwd_to,
                &c.bwd_w,
            )
        });
        let walks = b.bounds.walks.as_ref().map(|w| (&w.off, &w.from, &w.var_m, &w.fix_s));
        let bounds = (&b.bounds.csr_off, &b.bounds.csr_from, &b.bounds.csr_w, &b.bounds.pat_span, ch, walks);
        save(
            path,
            release,
            &(
                &b.map,
                &b.tt,
                bounds,
                ids,
                (&b.links.links, &b.links.side_strings),
                &b.paths,
                (&b.shapes, &b.shapes.hop_m),
            ),
        )
    }
    /// Under a name of its own until it is whole and on the disk: what another engine has mapped is never written to.
    fn save<T: Serialize>(path: &Path, release: u64, value: &T) -> Result<()> {
        static TIMES: AtomicU32 = AtomicU32::new(0);
        let folder = path.parent().context("no folder")?;
        let (mine, n) = (format!("{}-", std::process::id()), TIMES.fetch_add(1, Relaxed));
        let left = |f: &PathBuf| f.extension().is_some_and(|x| x == "part" || x == "tmp");
        // (of an app that ended while it wrote)
        for f in std::fs::read_dir(folder).into_iter().flatten().flatten().map(|f| f.path()).filter(left) {
            if !f.file_name().is_some_and(|n| n.to_string_lossy().starts_with(&mine)) {
                let _ = std::fs::remove_file(f);
            }
        }
        let part = folder.join(format!("{mine}{n}.part"));
        let write = || -> Result<()> {
            io::save(&part, &schema(path, release), value)?;
            std::fs::File::options().write(true).open(&part)?.sync_all()?;
            let sum = sum(&part)?;
            std::fs::rename(&part, path)?;
            Ok(std::fs::write(path.with_extension("sum"), sum.to_le_bytes())?)
        };
        // (half of one on a full disk would only take what is left of it)
        write().inspect_err(|_| {
            for f in [part.with_extension("tmp"), part.clone()] {
                let _ = std::fs::remove_file(f);
            }
        })
    }
    pub fn read(path: &Path, release: u64) -> Result<Base> {
        type Kept = (
            Map,
            Timetable,
            (
                Vec<u32>,
                Vec<u32>,
                Vec<time::Secs>,
                Vec<(time::Secs, time::Secs)>,
                Option<ChOwn>,
                Option<(Vec<u32>, Vec<u32>, Vec<u16>, Vec<u16>)>,
            ),
            Option<(Vec<(String, String)>, std::collections::BTreeMap<u32, String>, flat::Arr<u16>, flat::Arr<u16>)>,
            (flat::Arr<FlatStopLink>, flat::Strs),
            Footpaths,
            (Shapes, flat::Arr<f32>),
        );
        let (
            map,
            mut tt,
            (csr_off, csr_from, csr_w, pat_span, ch_own, walks_own),
            ids,
            (links, side_strings),
            paths,
            (mut shapes, hop_m),
        ): Kept = load(path, release)?;
        let ch = ch_own.map(
            |(ch_speed, ch_max_walk, fp_hashes, rank, fwd_off, fwd_to, fwd_w, bwd_off, bwd_to, bwd_w)| ChGraph {
                ch_speed,
                ch_max_walk,
                fp_hashes,
                rank,
                fwd_off,
                fwd_to,
                fwd_w,
                bwd_off,
                bwd_to,
                bwd_w,
            },
        );
        let walks = walks_own.map(|(off, from, var_m, fix_s)| PrecomputedWalks { off, from, var_m, fix_s });
        let bounds = PrecomputedBounds { csr_off, csr_from, csr_w, pat_span, ch, walks };
        shapes.hop_m = hop_m;
        tt.ids = ids.map(|(templates, literal, keys, numbers)| {
            std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys, numbers })
        });
        Ok(Base { map, tt, bounds, links: kante_answer::state::StopLinks { links, side_strings }, paths, shapes })
    }
    /// The same for the walks between stops that only some questions need.
    pub fn footpaths(path: &Path, release: u64, f: Footpaths) -> Footpaths {
        let read = || load(path, release);
        read().or_else(|_| save(path, release, &f).and_then(|()| read())).unwrap_or(f)
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn walks(to: u32) -> Footpaths {
            let edges = vec![FootpathEdge { to, var_m: 70, fix_s: 9 }; 2];
            Footpaths { off: vec![0, 1, 2].into(), edges: edges.into(), ..Default::default() }
        }
        fn first(f: &Footpaths) -> (bool, u32, usize) {
            (f.edges.is_mapped(), f.edges[0].to, f.edges.len())
        }

        #[test]
        fn what_is_damaged_or_another_file_is_made_anew() {
            let folder = std::env::temp_dir().join(format!("kante-kept-{}", std::process::id()));
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join("1-0.part"), "of an app that ended").unwrap();
            let (few, free) = (folder.join("few.kept"), folder.join("step-free.kept"));
            let one = footpaths(&few, 7, walks(1));
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!folder.join("1-0.part").exists());
            // What is there is used, whatever else is offered.
            assert_eq!(first(&footpaths(&few, 7, walks(2))), (true, 1, 2));
            // One byte of it.
            let mut bytes = std::fs::read(&few).unwrap();
            let at = bytes.windows(4).position(|w| w == [1, 0, 0, 0]).unwrap();
            std::fs::remove_file(&few).unwrap();
            bytes[at] = 5;
            std::fs::write(&few, &bytes).unwrap();
            assert_eq!(first(&footpaths(&few, 7, walks(3))), (true, 3, 2));
            // Another release; another file under its name.
            assert_eq!(first(&footpaths(&few, 8, walks(4))), (true, 4, 2));
            footpaths(&free, 8, walks(6));
            for x in ["kept", "sum"] {
                std::fs::rename(free.with_extension(x), few.with_extension(x)).unwrap();
            }
            assert_eq!(first(&footpaths(&few, 8, walks(4))), (true, 4, 2));
            // The one that was open all the time.
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!std::fs::read_dir(&folder).unwrap().flatten().any(|f| f.path().extension().unwrap() == "part"));
            std::fs::remove_dir_all(folder).unwrap();
        }
    }
}
