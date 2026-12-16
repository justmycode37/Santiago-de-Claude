//! Building outlines and their mapped entrances, for walks that start in or
//! end at a building (`kante-link::doors` turns them into [`kante_core::Doors`]).
//!
//! A building is a closed way with `building=*` (not `no`, `roof`,
//! `construction`), or an outer ring of a multipolygon relation with
//! `building=*`; the relation's inner rings are its courtyards (a point in a
//! courtyard is not in the building). A way that is part of two building
//! relations (a wall two buildings share) belongs to both. An entrance is a
//! node with `entrance=*` or `door=*` (not `no`) on a building's outline or
//! courtyard; it belongs to the first building that has it. Three more passes
//! over the PBF file, separate from the walking network's (about 3 s
//! nationally on 32 cores).

use crate::area::assemble_rings;
use crate::pbf::{dedup_i64_file, door_kind_from_u8, for_each_node_pos, write_i64s, PbfSet, Section, TempFile};
use crate::read::Lookup;
use anyhow::{Context, Result};
use kante_core::geo::{in_ring_deg, BBox, LatLon};
use kante_core::walk::*;
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::cmp::Reverse;
use std::collections::{btree_map::Entry, BTreeMap, BinaryHeap};
use std::fs::File;
use std::io::{BufReader, BufWriter, Read, Write};
use std::sync::atomic::{AtomicU64, Ordering};

/// An entrance as mapped: on the outline of `building` (index into the buildings).
#[derive(Clone, Debug)]
pub struct EntranceRaw {
    pub pos: LatLon,
    pub building: u32,
    pub kind: DoorKind,
    /// `DOOR_WC_*`.
    pub wheelchair: u8,
    /// `addr:street` + `addr:housenumber`, or empty.
    pub addr: String,
}

/// A building: its outline and its courtyards, rings stored open.
#[derive(Clone, Debug, Default)]
pub struct BuildingRaw {
    pub outer: Vec<LatLon>,
    pub holes: Vec<Vec<LatLon>>,
}

#[derive(Clone, Debug, Default)]
pub struct BuildingsRaw {
    pub buildings: Vec<BuildingRaw>,
    pub entrances: Vec<EntranceRaw>,
}

impl BuildingsRaw {
    pub fn len(&self) -> usize {
        self.buildings.len()
    }
    pub fn is_empty(&self) -> bool {
        self.buildings.is_empty()
    }
    /// The outline of building `b`.
    #[inline]
    pub fn ring_of(&self, b: u32) -> &[LatLon] {
        &self.buildings[b as usize].outer
    }
}

fn is_building(v: &str) -> bool {
    !v.is_empty() && !matches!(v, "no" | "roof" | "construction" | "proposed" | "demolished")
}

/// `entrance=*` / `door=*` (+ `access`) → the kind of door, None if it is not one.
pub fn door_kind(entrance: &str, door: &str, access: &str) -> Option<DoorKind> {
    if (entrance.is_empty() && door.is_empty()) || entrance == "no" || door == "no" {
        return None;
    }
    let k = match entrance {
        "main" => DoorKind::Main,
        "shop" => DoorKind::Shop,
        "home" => DoorKind::Home,
        "staircase" => DoorKind::Staircase,
        "service" => DoorKind::Service,
        "exit" => DoorKind::Exit,
        "emergency" => DoorKind::Emergency,
        "garage" => DoorKind::Garage,
        "private" => DoorKind::Private,
        _ => DoorKind::Yes,
    };
    if matches!(access, "private" | "no") && k != DoorKind::Main {
        return Some(DoorKind::Private);
    }
    Some(k)
}

/// A way of a building: a closed building way (`rel == 0`), or a member of building relation `rel`.
#[derive(Clone, Debug)]
pub struct Piece {
    pub way: i64,
    pub rel: i64,
    pub inner: bool,
    pub refs: Vec<i64>,
}

/// An entrance node: (node id, position, kind, wheelchair, address).
pub type EntranceNode = (i64, LatLon, DoorKind, u8, String);

/// Buildings from their ways (node ids resolved by `pos`, `LatLon::NONE` if missing) and the entrance nodes.
pub fn assemble(mut pieces: Vec<Piece>, pos: impl Fn(i64) -> LatLon, entrances: Vec<EntranceNode>, bbox: Option<&BBox>) -> BuildingsRaw {
    pieces.sort_by_key(|p| (p.rel, p.way, p.inner));
    pieces.dedup_by_key(|p| (p.rel, p.way, p.inner));
    let entrance_ids: FxHashSet<i64> = entrances.iter().map(|e| e.0).collect();
    let mut out = BuildingsRaw::default();
    let mut node_bld: FxHashMap<i64, u32> = FxHashMap::default();
    let ok = |r: &[i64]| r.len() >= 3 && r.iter().all(|&i| !pos(i).is_none());
    let mut add = |out: &mut BuildingsRaw, outer: Vec<i64>, holes: Vec<Vec<i64>>| {
        let ring: Vec<LatLon> = outer.iter().map(|&i| pos(i)).collect();
        if let Some(b) = bbox {
            if !ring.iter().any(|p| b.contains(p)) {
                return;
            }
        }
        let b = out.buildings.len() as u32;
        for &i in outer.iter().chain(holes.iter().flatten()) {
            if entrance_ids.contains(&i) {
                node_bld.entry(i).or_insert(b);
            }
        }
        out.buildings.push(BuildingRaw { outer: ring, holes: holes.iter().map(|h| h.iter().map(|&i| pos(i)).collect()).collect() });
    };
    let mut k = 0;
    while k < pieces.len() {
        let rel = pieces[k].rel;
        let mut end = k + 1;
        while rel != 0 && end < pieces.len() && pieces[end].rel == rel {
            end += 1;
        }
        if rel == 0 {
            let r = pieces[k].refs[..pieces[k].refs.len() - 1].to_vec();
            if ok(&r) {
                add(&mut out, r, Vec::new());
            }
        } else {
            let _ = mp_rings(&pieces[k..end], &pos, |o, mine| { add(&mut out, o, mine); Ok(()) });
        }
        k = end;
    }
    let mut ents = entrances;
    ents.sort_by_key(|e| e.0);
    ents.dedup_by_key(|e| e.0);
    for (id, p, kind, wheelchair, addr) in ents {
        if let Some(&b) = node_bld.get(&id) {
            out.entrances.push(EntranceRaw { pos: p, building: b, kind, wheelchair, addr });
        }
    }
    out
}

fn mp_rings(pieces: &[Piece], pos: &impl Fn(i64) -> LatLon, mut emit: impl FnMut(Vec<i64>, Vec<Vec<i64>>) -> Result<()>) -> Result<()> {
    let rings = |inner: bool| -> Vec<Vec<i64>> {
        // assemble_rings works on u32 node handles: number the ids of this relation
        let ps: Vec<&Piece> = pieces.iter().filter(|p| p.inner == inner).collect();
        let mut ids: Vec<i64> = ps.iter().flat_map(|p| p.refs.iter().copied()).collect();
        ids.sort_unstable();
        ids.dedup();
        let parts: Vec<Vec<u32>> = ps.iter().map(|p| p.refs.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect()).collect();
        let slices: Vec<&[u32]> = parts.iter().map(Vec::as_slice).collect();
        assemble_rings(&slices).into_iter().map(|r| r.into_iter().map(|i| ids[i as usize]).collect::<Vec<i64>>()).filter(|r| r.len() >= 3 && r.iter().all(|&i| !pos(i).is_none())).collect()
    };
    let mut inners = rings(true);
    for o in rings(false) {
        let ring: Vec<LatLon> = o.iter().map(|&i| pos(i)).collect();
        let (mine, rest): (Vec<_>, Vec<_>) = inners.into_iter().partition(|h| in_ring_deg(pos(h[0]), &ring));
        inners = rest;
        emit(o, mine)?;
    }
    Ok(())
}

type RelMembers = FxHashMap<i64, Vec<(i64, bool)>>;
type BuildingWay<'a> = (bool, Vec<i64>, &'a [(i64, bool)]);

/// Classifies a PBF way as a standalone building (if closed and not an outer MP member) and/or MP member pieces.
fn classify_building_way<'a>(w: &osmpbf::Way, member_of: &'a RelMembers, keep_refs: impl FnOnce(&[i64]) -> bool) -> Option<BuildingWay<'a>> {
    let rels = member_of.get(&w.id()).map(Vec::as_slice).unwrap_or(&[]);
    let bld = w.tags().any(|(k, v)| k == "building" && is_building(v));
    if !bld && rels.is_empty() { return None; }
    let refs: Vec<i64> = w.refs().collect();
    if refs.len() < 2 || !keep_refs(&refs) { return None; }
    let standalone = bld && refs.len() >= 4 && refs.first() == refs.last() && rels.iter().all(|r| r.1);
    Some((standalone, refs, rels))
}

/// Multipolygon building relations: way_id -> [(rel_id, inner)], first file wins per relation.
fn read_building_rels(pbfs: &PbfSet) -> Result<RelMembers> {
    let rel_chunks = pbfs.for_each_block(Section::Relations, |block| {
        let mut out = Vec::new();
        for g in block.groups() {
            for r in g.relations() {
                let (mut mp, mut bld) = (false, false);
                for (k, v) in r.tags() {
                    match k {
                        "type" => mp = v == "multipolygon",
                        "building" => bld = is_building(v),
                        _ => {}
                    }
                }
                if mp && bld {
                    let ms: Vec<(i64, bool)> = r.members().filter(|m| m.member_type == osmpbf::RelMemberType::Way).map(|m| (m.member_id, m.role().unwrap_or("") == "inner")).collect();
                    if !ms.is_empty() { out.push((r.id(), ms)); }
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    let mut seen: FxHashSet<i64> = FxHashSet::default();
    let mut member_of: RelMembers = FxHashMap::default();
    for (r, ms) in rel_chunks.into_iter().flatten() {
        if seen.insert(r) {
            for (w, inner) in ms { member_of.entry(w).or_default().push((r, inner)); }
        }
    }
    Ok(member_of)
}

/// Buildings whose outlines come near any of `boxes` (for outdoor-square obstacles in `kante-osm`),
/// avoiding loading all buildings of a country into RAM.
pub fn import_buildings_near_boxes(pbfs: &PbfSet, boxes: &[BBox], bbox: Option<&BBox>) -> Result<BuildingsRaw> {
    if boxes.is_empty() { return Ok(BuildingsRaw::default()); }
    // Cell grid matching Obstacles::new (5000 × 1e-7° ≈ 38 × 55 m), padded by 4 cells (~200 m)
    // so every building whose bounding box shares a cell with any open square has at least one
    // vertex inside `cells`.
    const CELL: i32 = 5000;
    const PAD: i32 = 4;
    let mut cells: FxHashSet<(i32, i32)> = FxHashSet::default();
    for b in boxes {
        for cx in b.min.lon.div_euclid(CELL) - PAD..=b.max.lon.div_euclid(CELL) + PAD {
            for cy in b.min.lat.div_euclid(CELL) - PAD..=b.max.lat.div_euclid(CELL) + PAD { cells.insert((cx, cy)); }
        }
    }
    // 1. Nodes inside `cells` (only a tiny fraction of the map around outdoor squares).
    let mut near_nodes: Vec<(i64, LatLon)> = Vec::new();
    pbfs.for_each_batch(Section::Nodes, |_, b| { for v in b { near_nodes.extend(v); } Ok(()) }, |block| {
        let mut out = Vec::new();
        for_each_node_pos(block, |id, lat, lon| if cells.contains(&(lon.div_euclid(CELL), lat.div_euclid(CELL))) { out.push((id, LatLon { lat, lon })); });
        (!out.is_empty()).then_some(out)
    })?;
    if near_nodes.is_empty() { return Ok(BuildingsRaw::default()); }
    // First file wins on duplicate node ids (matching read.rs).
    near_nodes.sort_by_key(|x| x.0);
    near_nodes.dedup_by_key(|x| x.0);
    let near_ids: Vec<i64> = near_nodes.iter().map(|x| x.0).collect();

    // 2. Building multipolygon relations (first file wins on a shared relation id).
    let member_of = read_building_rels(pbfs)?;
    // 3. Building ways that touch at least one node in `near_ids` (plus all members of any
    // building relation that touches one).
    let (mut pieces, mut hit_rels): (Vec<Piece>, FxHashSet<i64>) = Default::default();
    pbfs.for_each_batch(Section::Ways, |_, b| { for (ps, rs) in b { pieces.extend(ps); hit_rels.extend(rs); } Ok(()) }, |block| {
        let (mut out, mut rs) = (Vec::new(), Vec::new());
        for g in block.groups() {
            for w in g.ways() {
                if let Some((standalone, refs, rels)) = classify_building_way(&w, &member_of, |rs| rs.iter().any(|id| near_ids.binary_search(id).is_ok())) {
                    if standalone { out.push(Piece { way: w.id(), rel: 0, inner: false, refs: refs.clone() }); }
                    for &(rel, inner) in rels { rs.push(rel); out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() }); }
                }
            }
        }
        (!out.is_empty()).then_some((out, rs))
    })?;

    // Complete any hit multipolygon building whose other member ways lay outside `near_ids`.
    if !hit_rels.is_empty() {
        let have: FxHashSet<(i64, i64, bool)> = pieces.iter().map(|p| (p.rel, p.way, p.inner)).collect();
        let mut need: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
        for (&w, rs) in &member_of {
            for &(rel, inner) in rs { if hit_rels.contains(&rel) && !have.contains(&(rel, w, inner)) { need.entry(w).or_default().push((rel, inner)); } }
        }
        if !need.is_empty() {
            pbfs.for_each_batch(Section::Ways, |_, b| { for ps in b { pieces.extend(ps); } Ok(()) }, |block| {
                let mut out = Vec::new();
                for g in block.groups() {
                    for w in g.ways() {
                        if let Some(rs) = need.get(&w.id()) {
                            let refs: Vec<i64> = w.refs().collect();
                            if refs.len() >= 2 { for &(rel, inner) in rs { out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() }); } }
                        }
                    }
                }
                (!out.is_empty()).then_some(out)
            })?;
        }
    }

    // 4. Resolve any vertices of kept buildings that fell just outside the padded cell set.
    let mut missing: Vec<i64> = pieces.iter().flat_map(|p| p.refs.iter().copied()).filter(|id| near_ids.binary_search(id).is_err()).collect();
    missing.par_sort_unstable();
    missing.dedup();
    if !missing.is_empty() {
        let extra: Vec<AtomicU64> = (0..missing.len()).map(|_| AtomicU64::new(u64::MAX)).collect();
        pbfs.for_each_batch(Section::Nodes, |_, _: Vec<()>| Ok(()), |block| {
            let mut lk = Lookup::new(&missing);
            for_each_node_pos(block, |id, lat, lon| if let Some(i) = lk.find(id) {
                let _ = extra[i].compare_exchange(u64::MAX, ((lat as u32 as u64) << 32) | lon as u32 as u64, Ordering::Relaxed, Ordering::Relaxed);
            });
            None
        })?;
        for (id, a) in missing.into_iter().zip(extra) {
            let v = a.into_inner();
            if v != u64::MAX { near_nodes.push((id, LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 })); }
        }
        near_nodes.sort_unstable_by_key(|x| x.0);
    }
    Ok(assemble(pieces, |id| near_nodes.binary_search_by_key(&id, |x| x.0).map_or(LatLon::NONE, |i| near_nodes[i].1), Vec::new(), bbox))
}

// ---------------------------------------------------------------- spatially tiled building stream

/// Spatial tiling parameters for streaming buildings into bounded-memory `doors` tiles.
#[derive(Clone, Copy, Debug)]
pub struct TileSpec {
    /// Tile size `(dlat, dlon)` in `1e-7` degrees (`None` = single whole tile `(0, 0)`).
    pub size: Option<(i32, i32)>,
    /// Overlap padding `(pad_lat, pad_lon)` in `1e-7` degrees (default ≈ 555 m × 640–760 m).
    pub pad: (i32, i32),
}

impl Default for TileSpec {
    // 1.0° lat × 1.5° lon (~111 km × ~105 km at 50°N), with > 550 m overlap in every direction.
    fn default() -> Self { TileSpec { size: Some((10_000_000, 15_000_000)), pad: (50_000, 100_000) } }
}

impl TileSpec {
    /// Single whole tile (no spatial splitting).
    pub fn whole() -> Self { TileSpec { size: None, pad: (0, 0) } }
    /// Reads `KANTE_DOOR_TILE_DEG` if set (`0` = single tile; e.g. `0.5` = 0.5° × 0.75° tiles).
    pub fn from_env() -> Self {
        let Ok(d) = std::env::var("KANTE_DOOR_TILE_DEG").ok().and_then(|v| v.trim().parse::<f64>().ok()).ok_or(()) else { return Self::default() };
        if d <= 0.0 || !d.is_finite() { return Self::whole(); }
        TileSpec { size: Some(((d * 1e7).round().max(100_000.0) as i32, (d * 1.5 * 1e7).round().max(100_000.0) as i32)), pad: (50_000, 100_000) }
    }
    #[inline]
    pub fn owner_of(&self, p: LatLon) -> (i32, i32) {
        self.size.map_or((0, 0), |(dlat, dlon)| (p.lon.div_euclid(dlon), p.lat.div_euclid(dlat)))
    }
    /// Tiles whose padded bounding box intersects `bb`.
    pub fn touched_by(&self, bb: &BBox, out: &mut Vec<(i32, i32)>) {
        out.clear();
        let Some((dlat, dlon)) = self.size else { out.push((0, 0)); return; };
        let (pl, pn) = self.pad;
        for tx in bb.min.lon.saturating_sub(pn).div_euclid(dlon)..=bb.max.lon.saturating_add(pn).div_euclid(dlon) {
            for ty in bb.min.lat.saturating_sub(pl).div_euclid(dlat)..=bb.max.lat.saturating_add(pl).div_euclid(dlat) { out.push((tx, ty)); }
        }
    }
}

/// One mapped entrance stored in a [`TileRecord`].
#[derive(Clone, Debug)]
pub struct TileEntrance { pub pos: LatLon, pub kind: DoorKind, pub wheelchair: u8, pub addr: String }

/// One building record in a spatial tile (owned, or overlap context from a neighbouring tile).
#[derive(Clone, Debug)]
pub struct TileRecord { pub owned: bool, pub seq: u32, pub origin: LatLon, pub packed_ring: Vec<[i16; 2]>, pub entrances: Vec<TileEntrance> }

/// Buildings extracted from PBFs and spilled into per-tile temporary files.
pub struct BuildingTiles {
    pub spec: TileSpec,
    pub total_owned: usize,
    pub total_entrances: usize,
    tiles: BTreeMap<(i32, i32), (TempFile, usize, usize)>,
}

type OpenTile = (TempFile, BufWriter<File>, usize, usize);

struct TileSpiller {
    spec: TileSpec,
    open: BTreeMap<(i32, i32), OpenTile>,
    touched: Vec<(i32, i32)>,
    total_owned: usize,
    total_entrances: usize,
}

impl TileSpiller {
    fn new(spec: TileSpec) -> Self { Self { spec, open: BTreeMap::new(), touched: Vec::new(), total_owned: 0, total_entrances: 0 } }
    fn emit(&mut self, seq: u32, outer: &[LatLon], packed_ring: &[[i16; 2]], ents: &[TileEntrance]) -> Result<()> {
        let (origin, mut bb) = (outer[0], BBox::empty());
        for p in outer { bb.extend(p); }
        let owner = self.spec.owner_of(origin);
        self.spec.touched_by(&bb, &mut self.touched);
        if !self.touched.contains(&owner) { self.touched.push(owner); }
        self.total_owned += 1;
        self.total_entrances += ents.len();
        for &tk in &self.touched {
            let owned = tk == owner;
            let e = match self.open.entry(tk) {
                Entry::Occupied(o) => o.into_mut(),
                Entry::Vacant(v) => {
                    let (tmp, f) = TempFile::new(&format!("tile_{}_{}", tk.0, tk.1))?;
                    v.insert((tmp, BufWriter::with_capacity(64 << 10, f), 0, 0))
                }
            };
            write_tile_record(&mut e.1, owned, seq, origin, packed_ring, if owned { ents } else { &[] })?;
            if owned { e.2 += 1; }
            e.3 += 1;
        }
        Ok(())
    }
    fn finish(self, keep_empty: bool) -> Result<BuildingTiles> {
        let mut tiles = BTreeMap::new();
        for (tk, (tmp, mut w, n_owned, n_total)) in self.open {
            w.flush()?;
            if keep_empty || n_owned > 0 {
                tiles.insert(tk, (tmp, n_owned, n_total));
            }
        }
        Ok(BuildingTiles { spec: self.spec, total_owned: self.total_owned, total_entrances: self.total_entrances, tiles })
    }
}

impl BuildingTiles {
    pub fn tile_keys(&self) -> Vec<(i32, i32)> {
        self.tiles.keys().copied().collect()
    }
    /// Reads all records of tile `key` and immediately unlinks its temporary file.
    pub fn take_tile(&mut self, key: (i32, i32)) -> Result<Vec<TileRecord>> {
        let Some((tmp, _, n_total)) = self.tiles.remove(&key) else { return Ok(Vec::new()) };
        let mut r = BufReader::with_capacity(1 << 20, File::open(tmp.path())?);
        (0..n_total).map(|_| read_tile_record(&mut r)).collect()
    }
    /// Spills an in-memory [`BuildingsRaw`] into spatial tiles according to `spec` (for tests).
    pub fn from_raw(raw: &BuildingsRaw, spec: TileSpec) -> Result<Self> {
        let mut by_bld: Vec<Vec<TileEntrance>> = vec![Vec::new(); raw.buildings.len()];
        for e in &raw.entrances {
            if let Some(v) = by_bld.get_mut(e.building as usize) {
                v.push(TileEntrance { pos: e.pos, kind: e.kind, wheelchair: e.wheelchair, addr: e.addr.clone() });
            }
        }
        let mut sp = TileSpiller::new(spec);
        for (bi, bl) in raw.buildings.iter().enumerate() {
            let rings: Vec<&[LatLon]> = std::iter::once(bl.outer.as_slice()).chain(bl.holes.iter().map(Vec::as_slice)).collect();
            let Some(packed) = Doors::pack_rings(bl.outer[0], &rings).filter(|r| r.len() <= u16::MAX as usize) else { continue };
            sp.emit(sp.total_owned as u32, &bl.outer, &packed, &by_bld[bi])?;
        }
        sp.finish(true)
    }
}

fn write_tile_record(w: &mut impl Write, owned: bool, seq: u32, origin: LatLon, ring: &[[i16; 2]], ents: &[TileEntrance]) -> Result<()> {
    let mut h = [0u8; 15];
    h[0] = owned as u8;
    h[1..5].copy_from_slice(&seq.to_le_bytes());
    h[5..9].copy_from_slice(&origin.lat.to_le_bytes());
    h[9..13].copy_from_slice(&origin.lon.to_le_bytes());
    h[13..15].copy_from_slice(&u16::try_from(ring.len()).context("packed_ring exceeds u16::MAX")?.to_le_bytes());
    w.write_all(&h)?;
    for &[a, b] in ring { w.write_all(&a.to_le_bytes())?; w.write_all(&b.to_le_bytes())?; }
    w.write_all(&u16::try_from(ents.len()).context("entrances exceeds u16::MAX")?.to_le_bytes())?;
    for e in ents {
        let alen = u16::try_from(e.addr.len()).unwrap_or(u16::MAX);
        let mut eh = [0u8; 12];
        eh[0..4].copy_from_slice(&e.pos.lat.to_le_bytes());
        eh[4..8].copy_from_slice(&e.pos.lon.to_le_bytes());
        eh[8] = e.kind as u8;
        eh[9] = e.wheelchair;
        eh[10..12].copy_from_slice(&alen.to_le_bytes());
        w.write_all(&eh)?;
        w.write_all(&e.addr.as_bytes()[..alen as usize])?;
    }
    Ok(())
}

fn read_tile_record(r: &mut impl Read) -> Result<TileRecord> {
    let mut h = [0u8; 15];
    r.read_exact(&mut h)?;
    let origin = LatLon { lat: i32::from_le_bytes(h[5..9].try_into().unwrap()), lon: i32::from_le_bytes(h[9..13].try_into().unwrap()) };
    let rlen = u16::from_le_bytes(h[13..15].try_into().unwrap()) as usize;
    let mut rbuf = vec![0u8; rlen * 4];
    r.read_exact(&mut rbuf)?;
    let packed_ring = rbuf.as_chunks::<4>().0.iter().map(|c| [i16::from_le_bytes([c[0], c[1]]), i16::from_le_bytes([c[2], c[3]])]).collect();
    let mut eb = [0u8; 2];
    r.read_exact(&mut eb)?;
    let elen = u16::from_le_bytes(eb) as usize;
    let mut entrances = Vec::with_capacity(elen);
    for _ in 0..elen {
        let mut eh = [0u8; 12];
        r.read_exact(&mut eh)?;
        let mut ab = vec![0u8; u16::from_le_bytes(eh[10..12].try_into().unwrap()) as usize];
        r.read_exact(&mut ab)?;
        entrances.push(TileEntrance {
            pos: LatLon { lat: i32::from_le_bytes(eh[0..4].try_into().unwrap()), lon: i32::from_le_bytes(eh[4..8].try_into().unwrap()) },
            kind: door_kind_from_u8(eh[8]),
            wheelchair: eh[9],
            addr: String::from_utf8(ab).unwrap_or_default(),
        });
    }
    Ok(TileRecord { owned: h[0] != 0, seq: u32::from_le_bytes(h[1..5].try_into().unwrap()), origin, packed_ring, entrances })
}

fn write_way_piece(w: &mut impl Write, way_id: i64, refs: &[i64]) -> Result<()> {
    w.write_all(&way_id.to_le_bytes())?;
    w.write_all(&u32::try_from(refs.len()).context("building way refs exceed u32::MAX")?.to_le_bytes())?;
    write_i64s(w, refs)
}

fn read_way_piece(r: &mut impl Read, out: &mut Vec<i64>) -> Result<Option<i64>> {
    let mut h = [0u8; 12];
    let mut filled = 0;
    while filled < 12 {
        let n = r.read(&mut h[filled..12])?;
        if n == 0 {
            if filled == 0 {
                return Ok(None);
            }
            anyhow::bail!("truncated building way piece file");
        }
        filled += n;
    }
    let n = u32::from_le_bytes(h[8..12].try_into().unwrap()) as usize;
    let mut buf = vec![0u8; n * 8];
    r.read_exact(&mut buf)?;
    out.clear();
    out.extend(buf.as_chunks::<8>().0.iter().copied().map(i64::from_le_bytes));
    Ok(Some(i64::from_le_bytes(h[0..8].try_into().unwrap())))
}

/// Streams all buildings and mapped entrances from `pbfs` into per-tile temporary files
/// without holding `BuildingsRaw` in RAM (peak memory ≈ 4.3 GB on all of DACH).
pub fn extract_building_tiles(pbfs: &PbfSet, bbox: Option<&BBox>, spec: TileSpec) -> Result<BuildingTiles> {
    // ---- 1. relations: multipolygon buildings (small: ~70k in all of DACH; first file wins)
    let member_of = read_building_rels(pbfs)?;
    // ---- 2. ways: spill rel==0 building ways per file; keep rel!=0 pieces (~200k) in RAM
    let n_files = pbfs.files.len();
    let (mut way_tmps, mut way_writers) = (Vec::with_capacity(n_files), Vec::with_capacity(n_files));
    let (mut file_sorted, mut last_way) = (vec![true; n_files], vec![i64::MIN; n_files]);
    for fi in 0..n_files {
        let (t, f) = TempFile::new(&format!("bldw{fi}"))?;
        way_tmps.push(t);
        way_writers.push(BufWriter::with_capacity(2 << 20, f));
    }
    let (refs_tmp, refs_file) = TempFile::new("bldrefs")?;
    let (mut refs_w, mut total_refs, mut mp_pieces) = (BufWriter::with_capacity(4 << 20, refs_file), 0usize, Vec::new());
    type WayBatch = (Vec<(i64, Vec<i64>)>, Vec<Piece>);
    pbfs.for_each_batch(Section::Ways, |fi, batch: Vec<WayBatch>| {
        let w = &mut way_writers[fi];
        for (standalone, mp) in batch {
            for (wid, refs) in standalone {
                if wid < last_way[fi] { file_sorted[fi] = false; }
                last_way[fi] = wid;
                write_way_piece(w, wid, &refs)?;
                write_i64s(&mut refs_w, &refs)?;
                total_refs += refs.len();
            }
            for p in mp { write_i64s(&mut refs_w, &p.refs)?; total_refs += p.refs.len(); mp_pieces.push(p); }
        }
        Ok(())
    }, |block| {
        let (mut standalone, mut mp) = (Vec::new(), Vec::new());
        for g in block.groups() {
            for w in g.ways() {
                if let Some((is_std, refs, rels)) = classify_building_way(&w, &member_of, |_| true) {
                    if is_std { standalone.push((w.id(), refs.clone())); }
                    for &(rel, inner) in rels { mp.push(Piece { way: w.id(), rel, inner, refs: refs.clone() }); }
                }
            }
        }
        (!standalone.is_empty() || !mp.is_empty()).then_some((standalone, mp))
    })?;
    drop(member_of);
    for mut w in way_writers { w.flush()?; }
    refs_w.flush()?;
    drop(refs_w);

    // If any input PBF was unsorted, sort its standalone building ways file by way_id.
    for fi in 0..n_files {
        if !file_sorted[fi] {
            let mut items: Vec<(i64, Vec<i64>)> = Vec::new();
            {
                let mut r = BufReader::with_capacity(2 << 20, File::open(way_tmps[fi].path())?);
                let mut tmp_refs = Vec::new();
                while let Some(wid) = read_way_piece(&mut r, &mut tmp_refs)? {
                    items.push((wid, tmp_refs.clone()));
                }
            }
            items.sort_by_key(|x| x.0);
            items.dedup_by_key(|x| x.0);
            let mut w = BufWriter::with_capacity(2 << 20, File::create(way_tmps[fi].path())?);
            for (wid, refs) in items {
                write_way_piece(&mut w, wid, &refs)?;
            }
            w.flush()?;
        }
    }

    // ---- 3. unique referenced node ids (bucketed dedup on disk above 25 M refs)
    let ids = dedup_i64_file(refs_tmp.path(), total_refs)?;
    drop(refs_tmp);

    // ---- 4. one node pass: resolve coordinates and collect mapped entrances
    let coords: Vec<AtomicU64> = (0..ids.len()).into_par_iter().map(|_| AtomicU64::new(u64::MAX)).collect();
    let mut entrances: Vec<EntranceNode> = Vec::new();
    pbfs.for_each_batch(
        Section::Nodes,
        |_, b: Vec<Vec<EntranceNode>>| {
            for e in b {
                entrances.extend(e);
            }
            Ok(())
        },
        |block| {
            fn one<'a>(id: i64, lat: i32, lon: i32, tags: impl Iterator<Item = (&'a str, &'a str)>, lk: &mut Lookup, coords: &[AtomicU64], ents: &mut Vec<EntranceNode>) {
                let Some(i) = lk.find(id) else { return };
                // First file wins on a shared node id (matching read.rs).
                if coords[i].compare_exchange(u64::MAX, ((lat as u32 as u64) << 32) | lon as u32 as u64, Ordering::Relaxed, Ordering::Relaxed).is_err() {
                    return;
                }
                let (mut entrance, mut door, mut access, mut wc, mut street, mut number) = ("", "", "", "", "", "");
                for (k, v) in tags {
                    match k {
                        "entrance" => entrance = v,
                        "door" => door = v,
                        "access" => access = v,
                        "wheelchair" => wc = v,
                        "addr:street" | "addr:place" if street.is_empty() => street = v,
                        "addr:housenumber" => number = v,
                        _ => {}
                    }
                }
                if let Some(kind) = door_kind(entrance, door, access) {
                    let w = match wc {
                        "yes" | "designated" => DOOR_WC_YES,
                        "no" => DOOR_WC_NO,
                        "limited" => DOOR_WC_LIMITED,
                        _ => DOOR_WC_UNKNOWN,
                    };
                    let addr = [street, number].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" ");
                    ents.push((id, LatLon { lat, lon }, kind, w, addr));
                }
            }
            let mut ents = Vec::new();
            let mut lk = Lookup::new(&ids);
            for g in block.groups() {
                for n in g.dense_nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags(), &mut lk, &coords, &mut ents);
                }
                for n in g.nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags(), &mut lk, &coords, &mut ents);
                }
            }
            (!ents.is_empty()).then_some(ents)
        },
    )?;
    entrances.sort_by_key(|e| e.0);
    entrances.dedup_by_key(|e| e.0);
    let entrance_idx: FxHashMap<i64, u32> = entrances.iter().enumerate().map(|(i, e)| (e.0, i as u32)).collect();
    let mut entrance_claimed = vec![false; entrances.len()];
    let pos_of = |id: i64| {
        ids.binary_search(&id)
            .ok()
            .map(|i| coords[i].load(Ordering::Relaxed))
            .filter(|&v| v != u64::MAX)
            .map_or(LatLon::NONE, |v| LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 })
    };

    // ---- 5. assemble in exact (rel, way, inner) order and spill into spatial tiles
    let mut sp = TileSpiller::new(spec);
    let mut raw_seq = 0u32;
    let mut claimed_ents = Vec::new();
    let mut emit_building = |outer_ids: &[i64], hole_ids: &[Vec<i64>]| -> Result<()> {
        if outer_ids.len() < 3 {
            return Ok(());
        }
        let mut outer = Vec::with_capacity(outer_ids.len());
        for &id in outer_ids {
            let p = pos_of(id);
            if p.is_none() {
                return Ok(());
            }
            outer.push(p);
        }
        if bbox.is_some_and(|b| !outer.iter().any(|p| b.contains(p))) {
            return Ok(());
        }
        let holes: Vec<Vec<LatLon>> = hole_ids.iter().map(|h| h.iter().map(|&id| pos_of(id)).collect()).collect();
        // Claim mapped entrances in exact assemble() order BEFORE pack_rings filtering.
        let seq = raw_seq;
        raw_seq = raw_seq.checked_add(1).context("building count exceeds u32::MAX")?;
        claimed_ents.clear();
        for &id in outer_ids.iter().chain(hole_ids.iter().flatten()) {
            if let Some(&ei) = entrance_idx.get(&id) {
                if !entrance_claimed[ei as usize] {
                    entrance_claimed[ei as usize] = true;
                    claimed_ents.push(ei);
                }
            }
        }
        claimed_ents.sort_unstable();
        let rings: Vec<&[LatLon]> = std::iter::once(outer.as_slice()).chain(holes.iter().map(Vec::as_slice)).collect();
        let Some(packed) = Doors::pack_rings(outer[0], &rings).filter(|r| r.len() <= u16::MAX as usize && claimed_ents.len() <= u16::MAX as usize) else {
            return Ok(());
        };
        let ents: Vec<TileEntrance> = claimed_ents
            .iter()
            .map(|&ei| {
                let (_, pos, kind, wheelchair, ref addr) = entrances[ei as usize];
                TileEntrance { pos, kind, wheelchair, addr: addr.clone() }
            })
            .collect();
        sp.emit(seq, &outer, &packed, &ents)
    };

    // 5a. k-way merge of standalone building ways (rel == 0) in ascending way_id order (first file wins)
    {
        let (mut readers, mut cur_refs, mut heap) = (Vec::with_capacity(n_files), vec![Vec::new(); n_files], BinaryHeap::new());
        for fi in 0..n_files {
            let mut r = BufReader::with_capacity(1 << 20, File::open(way_tmps[fi].path())?);
            if let Some(wid) = read_way_piece(&mut r, &mut cur_refs[fi])? { heap.push(Reverse((wid, fi))); }
            readers.push(r);
        }
        let (mut prev_wid, mut cur_way) = (i64::MIN, Vec::new());
        while let Some(Reverse((wid, fi))) = heap.pop() {
            std::mem::swap(&mut cur_way, &mut cur_refs[fi]);
            if let Some(next_wid) = read_way_piece(&mut readers[fi], &mut cur_refs[fi])? { heap.push(Reverse((next_wid, fi))); }
            if wid != prev_wid {
                prev_wid = wid;
                if cur_way.len() >= 4 { emit_building(&cur_way[..cur_way.len() - 1], &[])?; }
            }
        }
    }
    drop(way_tmps);

    // 5b. multipolygon buildings (rel > 0) in exact (rel, way, inner) order
    mp_pieces.sort_by_key(|p| (p.rel, p.way, p.inner));
    mp_pieces.dedup_by_key(|p| (p.rel, p.way, p.inner));
    let mut k = 0;
    while k < mp_pieces.len() {
        let mut end = k + 1;
        while end < mp_pieces.len() && mp_pieces[end].rel == mp_pieces[k].rel { end += 1; }
        mp_rings(&mp_pieces[k..end], &pos_of, |o, mine| emit_building(&o, &mine))?;
        k = end;
    }
    sp.finish(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn door_kinds() {
        assert_eq!(door_kind("main", "", ""), Some(DoorKind::Main));
        assert_eq!(door_kind("", "hinged", ""), Some(DoorKind::Yes));
        assert_eq!(door_kind("yes", "", "private"), Some(DoorKind::Private));
        assert_eq!(door_kind("main", "", "private"), Some(DoorKind::Main));
        assert_eq!(door_kind("no", "", ""), None);
        assert_eq!(door_kind("", "", ""), None);
    }

    // nodes on a 1e-4 degree grid: id = 100 * x + y
    fn at(id: i64) -> LatLon {
        LatLon { lat: 469_000_000 + (id % 100) as i32 * 1000, lon: 74_000_000 + (id / 100) as i32 * 1000 }
    }
    fn piece(way: i64, rel: i64, inner: bool, refs: &[i64]) -> Piece {
        Piece { way, rel, inner, refs: refs.to_vec() }
    }

    #[test]
    fn a_courtyard_is_not_in_the_building() {
        // outer 0..10 × 0..10, courtyard 4..6 × 4..6, a door on the courtyard wall
        let b = assemble(
            vec![piece(1, 7, false, &[0, 1000, 1010, 10, 0]), piece(2, 7, true, &[404, 604, 606, 406, 404])],
            at,
            vec![(604, at(604), DoorKind::Yes, 0, String::new())],
            None,
        );
        assert_eq!(b.len(), 1);
        assert_eq!(b.buildings[0].holes.len(), 1);
        assert_eq!(b.entrances.len(), 1, "a door on the courtyard wall belongs to the building");
    }

    #[test]
    fn a_wall_shared_by_two_buildings_belongs_to_both() {
        // two relations sharing way 3 (x = 5); each closes its ring with it
        let b = assemble(
            vec![
                piece(1, 7, false, &[500, 0, 10, 510]),
                piece(3, 7, false, &[510, 500]),
                piece(2, 8, false, &[500, 1000, 1010, 510]),
                piece(3, 8, false, &[510, 500]),
            ],
            at,
            vec![(500, at(500), DoorKind::Main, 0, String::new())],
            None,
        );
        assert_eq!(b.len(), 2, "both buildings close");
        assert_eq!(b.entrances.len(), 1, "the shared corner's door goes to one of them");
    }
}
