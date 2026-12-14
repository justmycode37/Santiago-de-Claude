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
use crate::pbf::{dedup_i64_file, write_i64s, PbfSet, Section, TempFile};
use crate::read::Lookup;
use anyhow::{Context, Result};
use kante_core::geo::{in_ring_deg, BBox, LatLon};
use kante_core::walk::*;
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::cmp::Reverse;
use std::collections::{BTreeMap, BinaryHeap};
use std::fs::File;
use std::io::{BufReader, BufWriter, Read, Write};
use std::path::Path;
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
            let rings = |inner: bool| -> Vec<Vec<i64>> {
                // assemble_rings works on u32 node handles: number the ids of this relation
                let ps: Vec<&Piece> = pieces[k..end].iter().filter(|p| p.inner == inner).collect();
                let mut ids: Vec<i64> = ps.iter().flat_map(|p| p.refs.iter().copied()).collect();
                ids.sort_unstable();
                ids.dedup();
                let parts: Vec<Vec<u32>> = ps.iter().map(|p| p.refs.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect()).collect();
                let slices: Vec<&[u32]> = parts.iter().map(|p| p.as_slice()).collect();
                assemble_rings(&slices).into_iter().map(|r| r.into_iter().map(|i| ids[i as usize]).collect::<Vec<i64>>()).filter(|r| ok(r)).collect()
            };
            let outers = rings(false);
            let mut inners = rings(true);
            for o in outers {
                let ring: Vec<LatLon> = o.iter().map(|&i| pos(i)).collect();
                let (mine, rest): (Vec<Vec<i64>>, Vec<Vec<i64>>) = inners.into_iter().partition(|h| in_ring_deg(pos(h[0]), &ring));
                inners = rest;
                add(&mut out, o, mine);
            }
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

/// The buildings of the extracts `pbfs` (an object in two of them is kept once: [`assemble`] merges the pieces by id).
pub fn import_buildings<P: AsRef<Path>>(pbfs: &[P], bbox: Option<&BBox>) -> Result<BuildingsRaw> {
    import_buildings_set(&PbfSet::open(pbfs)?, bbox)
}

pub fn import_buildings_set(pbfs: &PbfSet, bbox: Option<&BBox>) -> Result<BuildingsRaw> {
    // ---- relations: the member ways of multipolygon buildings, (way, relation, inner)
    let rel_chunks = pbfs.for_each_block(Section::Relations, |block| {
        let mut out: Vec<(i64, i64, bool)> = Vec::new();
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
                if !(mp && bld) {
                    continue;
                }
                for m in r.members() {
                    if m.member_type == osmpbf::RelMemberType::Way {
                        out.push((m.member_id, r.id(), m.role().unwrap_or("") == "inner"));
                    }
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    // a way can be a member of several building relations (a shared wall): of each one
    let mut member_of: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
    for (w, r, inner) in rel_chunks.into_iter().flatten() {
        member_of.entry(w).or_default().push((r, inner));
    }

    // ---- ways: closed building ways and the members of building relations
    let way_chunks = pbfs.for_each_block(Section::Ways, |block| {
        let mut out: Vec<Piece> = Vec::new();
        for g in block.groups() {
            for w in g.ways() {
                let rels = member_of.get(&w.id());
                let bld = w.tags().any(|(k, v)| k == "building" && is_building(v));
                if !bld && rels.is_none() {
                    continue;
                }
                let refs: Vec<i64> = w.refs().collect();
                if refs.len() < 2 {
                    continue;
                }
                if bld && refs.len() >= 4 && refs.first() == refs.last() && rels.is_none_or(|rs| rs.iter().all(|r| r.1)) {
                    // a building of its own (also when it is the courtyard of another one)
                    out.push(Piece { way: w.id(), rel: 0, inner: false, refs: refs.clone() });
                }
                for &(rel, inner) in rels.map(|v| v.as_slice()).unwrap_or(&[]) {
                    out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() });
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    let pieces: Vec<Piece> = way_chunks.into_iter().flatten().collect();
    let mut ids: Vec<i64> = pieces.iter().flat_map(|p| p.refs.iter().copied()).collect();
    ids.par_sort_unstable();
    ids.dedup();

    // ---- nodes: coordinates of the outlines, and the entrances on them
    let coords: Vec<AtomicU64> = (0..ids.len()).into_par_iter().map(|_| AtomicU64::new(u64::MAX)).collect();
    let mut entrances: Vec<EntranceNode> = Vec::new();
    pbfs.for_each_batch(
        Section::Nodes,
        |_, batch| {
            for ents in batch {
                entrances.extend(ents);
            }
            Ok(())
        },
        |block| {
            let mut ents: Vec<EntranceNode> = Vec::new();
            let mut lk = Lookup::new(&ids);
            let mut one = |id: i64, lat: i32, lon: i32, tags: &mut dyn Iterator<Item = (&str, &str)>| {
                let Some(i) = lk.find(id) else { return }; // an entrance on no building outline is no use here
                coords[i].store(((lat as u32 as u64) << 32) | lon as u32 as u64, Ordering::Relaxed);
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
                    let addr = [street, number].iter().filter(|s| !s.is_empty()).copied().collect::<Vec<_>>().join(" ");
                    ents.push((id, LatLon { lat, lon }, kind, w, addr));
                }
            };
            for g in block.groups() {
                for n in g.dense_nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
                }
                for n in g.nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
                }
            }
            (!ents.is_empty()).then_some(ents)
        },
    )?;
    let pos = |id: i64| match ids.binary_search(&id) {
        Ok(i) => {
            let v = coords[i].load(Ordering::Relaxed);
            if v == u64::MAX {
                LatLon::NONE
            } else {
                LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 }
            }
        }
        Err(_) => LatLon::NONE,
    };
    Ok(assemble(pieces, pos, entrances, bbox))
}

/// Buildings whose outlines come near any of `boxes` (for outdoor-square obstacles in `kante-osm`),
/// avoiding loading all buildings of a country into RAM.
pub fn import_buildings_near_boxes(pbfs: &PbfSet, boxes: &[BBox], bbox: Option<&BBox>) -> Result<BuildingsRaw> {
    if boxes.is_empty() {
        return Ok(BuildingsRaw::default());
    }
    // Cell grid matching Obstacles::new (5000 × 1e-7° ≈ 38 × 55 m), padded by 4 cells (~200 m)
    // so every building whose bounding box shares a cell with any open square has at least one
    // vertex inside `cells`.
    const CELL: i32 = 5000;
    const PAD: i32 = 4;
    let mut cells: FxHashSet<(i32, i32)> = FxHashSet::default();
    for b in boxes {
        let x0 = b.min.lon.div_euclid(CELL) - PAD;
        let x1 = b.max.lon.div_euclid(CELL) + PAD;
        let y0 = b.min.lat.div_euclid(CELL) - PAD;
        let y1 = b.max.lat.div_euclid(CELL) + PAD;
        for cx in x0..=x1 {
            for cy in y0..=y1 {
                cells.insert((cx, cy));
            }
        }
    }

    // 1. Nodes inside `cells` (only a tiny fraction of the map around outdoor squares).
    let mut near_nodes: Vec<(i64, LatLon)> = Vec::new();
    pbfs.for_each_batch(
        Section::Nodes,
        |_, batch| {
            for v in batch {
                near_nodes.extend(v);
            }
            Ok(())
        },
        |block| {
            let mut out: Vec<(i64, LatLon)> = Vec::new();
            for g in block.groups() {
                for n in g.dense_nodes() {
                    let (lat, lon) = (n.decimicro_lat(), n.decimicro_lon());
                    if cells.contains(&(lon.div_euclid(CELL), lat.div_euclid(CELL))) {
                        out.push((n.id(), LatLon { lat, lon }));
                    }
                }
                for n in g.nodes() {
                    let (lat, lon) = (n.decimicro_lat(), n.decimicro_lon());
                    if cells.contains(&(lon.div_euclid(CELL), lat.div_euclid(CELL))) {
                        out.push((n.id(), LatLon { lat, lon }));
                    }
                }
            }
            (!out.is_empty()).then_some(out)
        },
    )?;
    if near_nodes.is_empty() {
        return Ok(BuildingsRaw::default());
    }
    // Keep the last file's coordinate if duplicated (matching import_buildings's store()).
    near_nodes.sort_by_key(|x| x.0);
    // Dedup keeping the last entry for each id.
    {
        let mut w = 0usize;
        for r in 0..near_nodes.len() {
            if r + 1 == near_nodes.len() || near_nodes[r].0 != near_nodes[r + 1].0 {
                near_nodes[w] = near_nodes[r];
                w += 1;
            }
        }
        near_nodes.truncate(w);
    }
    let near_ids: Vec<i64> = near_nodes.iter().map(|x| x.0).collect();

    // 2. Building multipolygon relations.
    let rel_chunks = pbfs.for_each_block(Section::Relations, |block| {
        let mut out: Vec<(i64, i64, bool)> = Vec::new();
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
                if !(mp && bld) {
                    continue;
                }
                for m in r.members() {
                    if m.member_type == osmpbf::RelMemberType::Way {
                        out.push((m.member_id, r.id(), m.role().unwrap_or("") == "inner"));
                    }
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    let mut member_of: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
    for (w, r, inner) in rel_chunks.into_iter().flatten() {
        member_of.entry(w).or_default().push((r, inner));
    }

    // 3. Building ways that touch at least one node in `near_ids` (plus all members of any
    // building relation that touches one).
    let mut pieces: Vec<Piece> = Vec::new();
    let mut hit_rels: FxHashSet<i64> = FxHashSet::default();
    pbfs.for_each_batch(
        Section::Ways,
        |_, batch| {
            for (ps, rs) in batch {
                pieces.extend(ps);
                hit_rels.extend(rs);
            }
            Ok(())
        },
        |block| {
            let mut out: Vec<Piece> = Vec::new();
            let mut rs: Vec<i64> = Vec::new();
            for g in block.groups() {
                for w in g.ways() {
                    let rels = member_of.get(&w.id());
                    let bld = w.tags().any(|(k, v)| k == "building" && is_building(v));
                    if !bld && rels.is_none() {
                        continue;
                    }
                    let refs: Vec<i64> = w.refs().collect();
                    if refs.len() < 2 {
                        continue;
                    }
                    if !refs.iter().any(|id| near_ids.binary_search(id).is_ok()) {
                        continue;
                    }
                    if bld && refs.len() >= 4 && refs.first() == refs.last() && rels.is_none_or(|v| v.iter().all(|r| r.1)) {
                        out.push(Piece { way: w.id(), rel: 0, inner: false, refs: refs.clone() });
                    }
                    for &(rel, inner) in rels.map(|v| v.as_slice()).unwrap_or(&[]) {
                        rs.push(rel);
                        out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() });
                    }
                }
            }
            (!out.is_empty()).then_some((out, rs))
        },
    )?;

    // Complete any hit multipolygon building whose other member ways lay outside `near_ids`.
    if !hit_rels.is_empty() {
        let mut need_ways: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
        for (&w, rs) in &member_of {
            for &(rel, inner) in rs {
                if hit_rels.contains(&rel) {
                    need_ways.entry(w).or_default().push((rel, inner));
                }
            }
        }
        let have: FxHashSet<(i64, i64, bool)> = pieces.iter().map(|p| (p.rel, p.way, p.inner)).collect();
        need_ways.retain(|w, rs| {
            rs.retain(|&(rel, inner)| !have.contains(&(rel, *w, inner)));
            !rs.is_empty()
        });
        if !need_ways.is_empty() {
            pbfs.for_each_batch(
                Section::Ways,
                |_, batch| {
                    for ps in batch {
                        pieces.extend(ps);
                    }
                    Ok(())
                },
                |block| {
                    let mut out: Vec<Piece> = Vec::new();
                    for g in block.groups() {
                        for w in g.ways() {
                            if let Some(rs) = need_ways.get(&w.id()) {
                                let refs: Vec<i64> = w.refs().collect();
                                if refs.len() >= 2 {
                                    for &(rel, inner) in rs {
                                        out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() });
                                    }
                                }
                            }
                        }
                    }
                    (!out.is_empty()).then_some(out)
                },
            )?;
        }
    }

    // 4. Resolve any vertices of kept buildings that fell just outside the padded cell set.
    let mut missing: Vec<i64> = pieces
        .iter()
        .flat_map(|p| p.refs.iter().copied())
        .filter(|id| near_ids.binary_search(id).is_err())
        .collect();
    missing.par_sort_unstable();
    missing.dedup();
    if !missing.is_empty() {
        let extra: Vec<AtomicU64> = (0..missing.len()).map(|_| AtomicU64::new(u64::MAX)).collect();
        pbfs.for_each_batch(
            Section::Nodes,
            |_, _: Vec<()>| Ok(()),
            |block| {
                let mut lk = Lookup::new(&missing);
                for g in block.groups() {
                    for n in g.dense_nodes() {
                        if let Some(i) = lk.find(n.id()) {
                            extra[i].store(((n.decimicro_lat() as u32 as u64) << 32) | n.decimicro_lon() as u32 as u64, Ordering::Relaxed);
                        }
                    }
                    for n in g.nodes() {
                        if let Some(i) = lk.find(n.id()) {
                            extra[i].store(((n.decimicro_lat() as u32 as u64) << 32) | n.decimicro_lon() as u32 as u64, Ordering::Relaxed);
                        }
                    }
                }
                None
            },
        )?;
        for (id, a) in missing.into_iter().zip(extra) {
            let v = a.into_inner();
            if v != u64::MAX {
                near_nodes.push((id, LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 }));
            }
        }
        near_nodes.sort_unstable_by_key(|x| x.0);
    }

    let pos = |id: i64| match near_nodes.binary_search_by_key(&id, |x| x.0) {
        Ok(i) => near_nodes[i].1,
        Err(_) => LatLon::NONE,
    };
    Ok(assemble(pieces, pos, Vec::new(), bbox))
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
    fn default() -> Self {
        // 1.0° lat × 1.5° lon (~111 km × ~105 km at 50°N), with > 550 m overlap in every direction.
        TileSpec { size: Some((10_000_000, 15_000_000)), pad: (50_000, 100_000) }
    }
}

impl TileSpec {
    /// Single whole tile (no spatial splitting).
    pub fn whole() -> Self {
        TileSpec { size: None, pad: (0, 0) }
    }

    /// Reads `KANTE_DOOR_TILE_DEG` if set (`0` = single tile; e.g. `0.5` = 0.5° × 0.75° tiles).
    pub fn from_env() -> Self {
        let Ok(v) = std::env::var("KANTE_DOOR_TILE_DEG") else { return Self::default() };
        let Ok(d) = v.trim().parse::<f64>() else { return Self::default() };
        if d <= 0.0 || !d.is_finite() {
            return Self::whole();
        }
        let dlat = (d * 1e7).round().max(100_000.0) as i32;
        let dlon = (d * 1.5 * 1e7).round().max(100_000.0) as i32;
        TileSpec { size: Some((dlat, dlon)), pad: (50_000, 100_000) }
    }

    #[inline]
    pub fn owner_of(&self, p: LatLon) -> (i32, i32) {
        match self.size {
            Some((dlat, dlon)) => (p.lon.div_euclid(dlon), p.lat.div_euclid(dlat)),
            None => (0, 0),
        }
    }

    /// Tiles whose padded bounding box intersects `bb`.
    pub fn touched_by(&self, bb: &BBox, out: &mut Vec<(i32, i32)>) {
        out.clear();
        let Some((dlat, dlon)) = self.size else {
            out.push((0, 0));
            return;
        };
        let (pl, pn) = self.pad;
        let tx0 = (bb.min.lon.saturating_sub(pn)).div_euclid(dlon);
        let tx1 = (bb.max.lon.saturating_add(pn)).div_euclid(dlon);
        let ty0 = (bb.min.lat.saturating_sub(pl)).div_euclid(dlat);
        let ty1 = (bb.max.lat.saturating_add(pl)).div_euclid(dlat);
        for tx in tx0..=tx1 {
            for ty in ty0..=ty1 {
                out.push((tx, ty));
            }
        }
    }

    /// Owner bounding box of tile `(tx, ty)`, padded by `(pad_lat, pad_lon)`.
    pub fn padded_bbox(&self, key: (i32, i32), extra_pad: (i32, i32)) -> Option<BBox> {
        let (dlat, dlon) = self.size?;
        let (pl, pn) = (self.pad.0.saturating_add(extra_pad.0), self.pad.1.saturating_add(extra_pad.1));
        let min_lon = key.0.saturating_mul(dlon).saturating_sub(pn);
        let max_lon = (key.0 + 1).saturating_mul(dlon).saturating_add(pn);
        let min_lat = key.1.saturating_mul(dlat).saturating_sub(pl);
        let max_lat = (key.1 + 1).saturating_mul(dlat).saturating_add(pl);
        Some(BBox { min: LatLon { lat: min_lat, lon: min_lon }, max: LatLon { lat: max_lat, lon: max_lon } })
    }
}

/// One mapped entrance stored in a [`TileRecord`].
#[derive(Clone, Debug)]
pub struct TileEntrance {
    pub pos: LatLon,
    pub kind: DoorKind,
    pub wheelchair: u8,
    pub addr: String,
}

/// One building record in a spatial tile (owned, or overlap context from a neighbouring tile).
#[derive(Clone, Debug)]
pub struct TileRecord {
    pub owned: bool,
    /// Global sequence number in `(rel, way, inner)` order.
    pub seq: u32,
    pub origin: LatLon,
    pub packed_ring: Vec<[i16; 2]>,
    pub entrances: Vec<TileEntrance>,
}

/// Buildings extracted from PBFs and spilled into per-tile temporary files.
pub struct BuildingTiles {
    pub spec: TileSpec,
    pub total_owned: usize,
    pub total_entrances: usize,
    tiles: BTreeMap<(i32, i32), (TempFile, usize, usize)>,
}

impl BuildingTiles {
    pub fn tile_keys(&self) -> Vec<(i32, i32)> {
        self.tiles.keys().copied().collect()
    }

    pub fn tile_counts(&self, key: (i32, i32)) -> (usize, usize) {
        self.tiles.get(&key).map_or((0, 0), |t| (t.1, t.2))
    }

    /// Reads all records of tile `key` and immediately unlinks its temporary file.
    pub fn take_tile(&mut self, key: (i32, i32)) -> Result<Vec<TileRecord>> {
        let Some((tmp, _, n_total)) = self.tiles.remove(&key) else {
            return Ok(Vec::new());
        };
        let mut r = BufReader::with_capacity(1 << 20, File::open(tmp.path())?);
        let mut out = Vec::with_capacity(n_total);
        for _ in 0..n_total {
            out.push(read_tile_record(&mut r)?);
        }
        drop(tmp);
        Ok(out)
    }

    /// Spills an in-memory [`BuildingsRaw`] into spatial tiles according to `spec` (for tests).
    pub fn from_raw(raw: &BuildingsRaw, spec: TileSpec) -> Result<Self> {
        let mut by_bld: Vec<Vec<TileEntrance>> = vec![Vec::new(); raw.buildings.len()];
        for e in &raw.entrances {
            if let Some(v) = by_bld.get_mut(e.building as usize) {
                v.push(TileEntrance { pos: e.pos, kind: e.kind, wheelchair: e.wheelchair, addr: e.addr.clone() });
            }
        }
        let mut writers: BTreeMap<(i32, i32), (TempFile, BufWriter<File>, usize, usize)> = BTreeMap::new();
        let mut touched = Vec::new();
        let mut total_owned = 0usize;
        let mut total_entrances = 0usize;
        for (bi, bl) in raw.buildings.iter().enumerate() {
            let rings: Vec<&[LatLon]> = std::iter::once(bl.outer.as_slice()).chain(bl.holes.iter().map(|h| h.as_slice())).collect();
            let Some(packed) = kante_core::walk::Doors::pack_rings(bl.outer[0], &rings).filter(|r| r.len() <= u16::MAX as usize) else {
                continue;
            };
            let mut bb = BBox::empty();
            for p in &bl.outer {
                bb.extend(p);
            }
            let owner = spec.owner_of(bl.outer[0]);
            spec.touched_by(&bb, &mut touched);
            if !touched.contains(&owner) {
                touched.push(owner);
            }
            let seq = total_owned as u32;
            total_owned += 1;
            total_entrances += by_bld[bi].len();
            for &tk in &touched {
                let owned = tk == owner;
                let entry = match writers.entry(tk) {
                    std::collections::btree_map::Entry::Occupied(o) => o.into_mut(),
                    std::collections::btree_map::Entry::Vacant(v) => {
                        let (t, f) = TempFile::new(&format!("rawt_{}_{}", tk.0, tk.1))?;
                        v.insert((t, BufWriter::with_capacity(64 << 10, f), 0, 0))
                    }
                };
                let rec = TileRecord {
                    owned,
                    seq,
                    origin: bl.outer[0],
                    packed_ring: packed.clone(),
                    entrances: if owned { by_bld[bi].clone() } else { Vec::new() },
                };
                write_tile_record(&mut entry.1, &rec)?;
                if owned {
                    entry.2 += 1;
                }
                entry.3 += 1;
            }
        }
        let mut tiles = BTreeMap::new();
        for (tk, (tmp, mut w, n_owned, n_total)) in writers {
            w.flush()?;
            tiles.insert(tk, (tmp, n_owned, n_total));
        }
        Ok(BuildingTiles { spec, total_owned, total_entrances, tiles })
    }
}

fn write_tile_record(w: &mut impl Write, rec: &TileRecord) -> Result<()> {
    w.write_all(&[rec.owned as u8])?;
    w.write_all(&rec.seq.to_le_bytes())?;
    w.write_all(&rec.origin.lat.to_le_bytes())?;
    w.write_all(&rec.origin.lon.to_le_bytes())?;
    let rlen = u16::try_from(rec.packed_ring.len()).context("packed_ring exceeds u16::MAX")?;
    w.write_all(&rlen.to_le_bytes())?;
    for &[a, b] in &rec.packed_ring {
        w.write_all(&a.to_le_bytes())?;
        w.write_all(&b.to_le_bytes())?;
    }
    let elen = u16::try_from(rec.entrances.len()).context("entrances exceeds u16::MAX")?;
    w.write_all(&elen.to_le_bytes())?;
    for e in &rec.entrances {
        w.write_all(&e.pos.lat.to_le_bytes())?;
        w.write_all(&e.pos.lon.to_le_bytes())?;
        w.write_all(&[e.kind as u8, e.wheelchair])?;
        let alen = u16::try_from(e.addr.len()).unwrap_or(u16::MAX);
        w.write_all(&alen.to_le_bytes())?;
        w.write_all(&e.addr.as_bytes()[..alen as usize])?;
    }
    Ok(())
}

fn read_tile_record(r: &mut impl Read) -> Result<TileRecord> {
    let mut head = [0u8; 15];
    r.read_exact(&mut head)?;
    let owned = head[0] != 0;
    let seq = u32::from_le_bytes(head[1..5].try_into().unwrap());
    let origin = LatLon {
        lat: i32::from_le_bytes(head[5..9].try_into().unwrap()),
        lon: i32::from_le_bytes(head[9..13].try_into().unwrap()),
    };
    let rlen = u16::from_le_bytes(head[13..15].try_into().unwrap()) as usize;
    let mut rbuf = vec![0u8; rlen * 4];
    r.read_exact(&mut rbuf)?;
    let mut packed_ring = Vec::with_capacity(rlen);
    for c in rbuf.chunks_exact(4) {
        packed_ring.push([
            i16::from_le_bytes(c[0..2].try_into().unwrap()),
            i16::from_le_bytes(c[2..4].try_into().unwrap()),
        ]);
    }
    let mut ebuf = [0u8; 2];
    r.read_exact(&mut ebuf)?;
    let elen = u16::from_le_bytes(ebuf) as usize;
    let mut entrances = Vec::with_capacity(elen);
    for _ in 0..elen {
        let mut eh = [0u8; 12];
        r.read_exact(&mut eh)?;
        let pos = LatLon {
            lat: i32::from_le_bytes(eh[0..4].try_into().unwrap()),
            lon: i32::from_le_bytes(eh[4..8].try_into().unwrap()),
        };
        let kind = match eh[8] {
            0 => DoorKind::Main,
            1 => DoorKind::Yes,
            2 => DoorKind::Shop,
            3 => DoorKind::Home,
            4 => DoorKind::Staircase,
            5 => DoorKind::Service,
            6 => DoorKind::Exit,
            7 => DoorKind::Emergency,
            8 => DoorKind::Garage,
            9 => DoorKind::Private,
            _ => DoorKind::Address,
        };
        let wheelchair = eh[9];
        let alen = u16::from_le_bytes(eh[10..12].try_into().unwrap()) as usize;
        let mut ab = vec![0u8; alen];
        r.read_exact(&mut ab)?;
        let addr = String::from_utf8(ab).unwrap_or_default();
        entrances.push(TileEntrance { pos, kind, wheelchair, addr });
    }
    Ok(TileRecord { owned, seq, origin, packed_ring, entrances })
}

fn write_way_piece(w: &mut impl Write, way_id: i64, refs: &[i64]) -> Result<()> {
    w.write_all(&way_id.to_le_bytes())?;
    let n = u32::try_from(refs.len()).context("building way refs exceed u32::MAX")?;
    w.write_all(&n.to_le_bytes())?;
    write_i64s(w, refs)
}

fn read_way_piece(r: &mut impl Read, out: &mut Vec<i64>) -> Result<Option<i64>> {
    let mut head = [0u8; 12];
    let mut filled = 0;
    while filled < 12 {
        let n = r.read(&mut head[filled..12])?;
        if n == 0 {
            if filled == 0 {
                return Ok(None);
            }
            anyhow::bail!("truncated building way piece file");
        }
        filled += n;
    }
    let way_id = i64::from_le_bytes(head[0..8].try_into().unwrap());
    let n = u32::from_le_bytes(head[8..12].try_into().unwrap()) as usize;
    let mut buf = vec![0u8; n * 8];
    r.read_exact(&mut buf)?;
    out.clear();
    out.reserve(n);
    for c in buf.chunks_exact(8) {
        out.push(i64::from_le_bytes(c.try_into().unwrap()));
    }
    Ok(Some(way_id))
}

/// Streams all buildings and mapped entrances from `pbfs` into per-tile temporary files
/// without holding `BuildingsRaw` in RAM (peak memory ≈ 4.3 GB on all of DACH).
pub fn extract_building_tiles(pbfs: &PbfSet, bbox: Option<&BBox>, spec: TileSpec) -> Result<BuildingTiles> {
    // ---- 1. relations: multipolygon buildings (small: ~70k in all of DACH)
    let rel_chunks = pbfs.for_each_block(Section::Relations, |block| {
        let mut out: Vec<(i64, i64, bool)> = Vec::new();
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
                if !(mp && bld) {
                    continue;
                }
                for m in r.members() {
                    if m.member_type == osmpbf::RelMemberType::Way {
                        out.push((m.member_id, r.id(), m.role().unwrap_or("") == "inner"));
                    }
                }
            }
        }
        (!out.is_empty()).then_some(out)
    })?;
    let mut member_of: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
    for (w, r, inner) in rel_chunks.into_iter().flatten() {
        member_of.entry(w).or_default().push((r, inner));
    }

    // ---- 2. ways: spill rel==0 building ways per file; keep rel!=0 pieces (~200k) in RAM
    let n_files = pbfs.files.len();
    let mut way_tmps: Vec<TempFile> = Vec::with_capacity(n_files);
    let mut way_writers: Vec<BufWriter<File>> = Vec::with_capacity(n_files);
    let mut file_sorted: Vec<bool> = vec![true; n_files];
    let mut last_way: Vec<i64> = vec![i64::MIN; n_files];
    for fi in 0..n_files {
        let (t, f) = TempFile::new(&format!("bldw{fi}"))?;
        way_tmps.push(t);
        way_writers.push(BufWriter::with_capacity(2 << 20, f));
    }
    let (refs_tmp, refs_file) = TempFile::new("bldrefs")?;
    let mut refs_w = BufWriter::with_capacity(4 << 20, refs_file);
    let mut total_refs: usize = 0;
    let mut mp_pieces: Vec<Piece> = Vec::new();

    struct WayBatch {
        standalone: Vec<(i64, Vec<i64>)>,
        mp: Vec<Piece>,
    }
    pbfs.for_each_batch(
        Section::Ways,
        |fi, batch: Vec<WayBatch>| {
            let w = &mut way_writers[fi];
            for ch in batch {
                for (wid, refs) in ch.standalone {
                    if wid < last_way[fi] {
                        file_sorted[fi] = false;
                    }
                    last_way[fi] = wid;
                    write_way_piece(w, wid, &refs)?;
                    write_i64s(&mut refs_w, &refs)?;
                    total_refs += refs.len();
                }
                for p in ch.mp {
                    write_i64s(&mut refs_w, &p.refs)?;
                    total_refs += p.refs.len();
                    mp_pieces.push(p);
                }
            }
            Ok(())
        },
        |block| {
            let mut standalone = Vec::new();
            let mut mp = Vec::new();
            for g in block.groups() {
                for w in g.ways() {
                    let rels = member_of.get(&w.id());
                    let bld = w.tags().any(|(k, v)| k == "building" && is_building(v));
                    if !bld && rels.is_none() {
                        continue;
                    }
                    let refs: Vec<i64> = w.refs().collect();
                    if refs.len() < 2 {
                        continue;
                    }
                    if bld && refs.len() >= 4 && refs.first() == refs.last() && rels.is_none_or(|rs| rs.iter().all(|r| r.1)) {
                        standalone.push((w.id(), refs.clone()));
                    }
                    for &(rel, inner) in rels.map(|v| v.as_slice()).unwrap_or(&[]) {
                        mp.push(Piece { way: w.id(), rel, inner, refs: refs.clone() });
                    }
                }
            }
            (!standalone.is_empty() || !mp.is_empty()).then_some(WayBatch { standalone, mp })
        },
    )?;
    drop(member_of);
    for w in &mut way_writers {
        w.flush()?;
    }
    drop(way_writers);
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
        |_, batch: Vec<Vec<EntranceNode>>| {
            for ents in batch {
                entrances.extend(ents);
            }
            Ok(())
        },
        |block| {
            let mut ents: Vec<EntranceNode> = Vec::new();
            let mut lk = Lookup::new(&ids);
            let mut one = |id: i64, lat: i32, lon: i32, tags: &mut dyn Iterator<Item = (&str, &str)>| {
                let Some(i) = lk.find(id) else { return };
                coords[i].store(((lat as u32 as u64) << 32) | lon as u32 as u64, Ordering::Relaxed);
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
                    let addr = [street, number].iter().filter(|s| !s.is_empty()).copied().collect::<Vec<_>>().join(" ");
                    ents.push((id, LatLon { lat, lon }, kind, w, addr));
                }
            };
            for g in block.groups() {
                for n in g.dense_nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
                }
                for n in g.nodes() {
                    one(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
                }
            }
            (!ents.is_empty()).then_some(ents)
        },
    )?;
    entrances.sort_by_key(|e| e.0);
    entrances.dedup_by_key(|e| e.0);
    let entrance_idx: FxHashMap<i64, u32> = entrances.iter().enumerate().map(|(i, e)| (e.0, i as u32)).collect();
    let mut entrance_claimed: Vec<bool> = vec![false; entrances.len()];

    let pos_of = |id: i64| -> LatLon {
        match ids.binary_search(&id) {
            Ok(i) => {
                let v = coords[i].load(Ordering::Relaxed);
                if v == u64::MAX {
                    LatLon::NONE
                } else {
                    LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 }
                }
            }
            Err(_) => LatLon::NONE,
        }
    };

    // ---- 5. assemble in exact (rel, way, inner) order and spill into spatial tiles
    struct OpenTile {
        tmp: TempFile,
        w: BufWriter<File>,
        n_owned: usize,
        n_total: usize,
    }
    let mut open_tiles: BTreeMap<(i32, i32), OpenTile> = BTreeMap::new();
    let mut total_owned: usize = 0;
    let mut total_entrances: usize = 0;
    let mut raw_seq: u32 = 0;
    let mut touched: Vec<(i32, i32)> = Vec::new();
    let mut claimed_ents: Vec<u32> = Vec::new();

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
        if let Some(b) = bbox {
            if !outer.iter().any(|p| b.contains(p)) {
                return Ok(());
            }
        }
        let mut holes: Vec<Vec<LatLon>> = Vec::with_capacity(hole_ids.len());
        for h in hole_ids {
            let mut ring = Vec::with_capacity(h.len());
            for &id in h {
                ring.push(pos_of(id));
            }
            holes.push(ring);
        }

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

        let origin = outer[0];
        let rings_slices: Vec<&[LatLon]> = std::iter::once(outer.as_slice()).chain(holes.iter().map(|h| h.as_slice())).collect();
        let Some(packed_ring) = Doors::pack_rings(origin, &rings_slices).filter(|r| r.len() <= u16::MAX as usize && claimed_ents.len() <= u16::MAX as usize) else {
            return Ok(());
        };

        let mut bb = BBox::empty();
        for p in &outer {
            bb.extend(p);
        }
        let own_key = spec.owner_of(origin);
        spec.touched_by(&bb, &mut touched);
        let ents: Vec<TileEntrance> = claimed_ents
            .iter()
            .map(|&ei| {
                let (_, pos, kind, wheelchair, ref addr) = entrances[ei as usize];
                TileEntrance { pos, kind, wheelchair, addr: addr.clone() }
            })
            .collect();
        total_owned += 1;
        total_entrances += ents.len();

        for &tk in &touched {
            let owned = tk == own_key;
            let entry = match open_tiles.entry(tk) {
                std::collections::btree_map::Entry::Occupied(o) => o.into_mut(),
                std::collections::btree_map::Entry::Vacant(v) => {
                    let (tmp, f) = TempFile::new(&format!("tile_{}_{}", tk.0, tk.1))?;
                    v.insert(OpenTile { tmp, w: BufWriter::with_capacity(64 << 10, f), n_owned: 0, n_total: 0 })
                }
            };
            let rec = TileRecord {
                owned,
                seq,
                origin,
                packed_ring: packed_ring.clone(),
                entrances: if owned { ents.clone() } else { Vec::new() },
            };
            write_tile_record(&mut entry.w, &rec)?;
            entry.n_total += 1;
            if owned {
                entry.n_owned += 1;
            }
        }
        Ok(())
    };

    // 5a. k-way merge of rel == 0 standalone building ways in ascending way_id order
    {
        let mut readers: Vec<BufReader<File>> = Vec::with_capacity(n_files);
        let mut cur_refs: Vec<Vec<i64>> = vec![Vec::new(); n_files];
        let mut heap: BinaryHeap<Reverse<(i64, usize)>> = BinaryHeap::new();
        for fi in 0..n_files {
            let mut r = BufReader::with_capacity(1 << 20, File::open(way_tmps[fi].path())?);
            if let Some(wid) = read_way_piece(&mut r, &mut cur_refs[fi])? {
                heap.push(Reverse((wid, fi)));
            }
            readers.push(r);
        }
        let mut prev_wid = i64::MIN;
        let mut cur_way = Vec::new();
        while let Some(Reverse((wid, fi))) = heap.pop() {
            std::mem::swap(&mut cur_way, &mut cur_refs[fi]);
            if let Some(next_wid) = read_way_piece(&mut readers[fi], &mut cur_refs[fi])? {
                heap.push(Reverse((next_wid, fi)));
            }
            if wid == prev_wid {
                continue;
            }
            prev_wid = wid;
            if cur_way.len() >= 4 {
                emit_building(&cur_way[..cur_way.len() - 1], &[])?;
            }
        }
    }
    drop(way_tmps);

    // 5b. multipolygon buildings (rel > 0) in exact (rel, way, inner) order
    mp_pieces.sort_by_key(|p| (p.rel, p.way, p.inner));
    mp_pieces.dedup_by_key(|p| (p.rel, p.way, p.inner));
    let ok_ring = |r: &[i64]| r.len() >= 3 && r.iter().all(|&i| !pos_of(i).is_none());
    let mut k = 0;
    while k < mp_pieces.len() {
        let rel = mp_pieces[k].rel;
        let mut end = k + 1;
        while end < mp_pieces.len() && mp_pieces[end].rel == rel {
            end += 1;
        }
        let rings = |inner: bool| -> Vec<Vec<i64>> {
            let ps: Vec<&Piece> = mp_pieces[k..end].iter().filter(|p| p.inner == inner).collect();
            let mut rids: Vec<i64> = ps.iter().flat_map(|p| p.refs.iter().copied()).collect();
            rids.sort_unstable();
            rids.dedup();
            let parts: Vec<Vec<u32>> = ps.iter().map(|p| p.refs.iter().map(|r| rids.binary_search(r).unwrap() as u32).collect()).collect();
            let slices: Vec<&[u32]> = parts.iter().map(|p| p.as_slice()).collect();
            assemble_rings(&slices).into_iter().map(|r| r.into_iter().map(|i| rids[i as usize]).collect::<Vec<i64>>()).filter(|r| ok_ring(r)).collect()
        };
        let outers = rings(false);
        let mut inners = rings(true);
        for o in outers {
            let ring: Vec<LatLon> = o.iter().map(|&i| pos_of(i)).collect();
            let (mine, rest): (Vec<Vec<i64>>, Vec<Vec<i64>>) = inners.into_iter().partition(|h| in_ring_deg(pos_of(h[0]), &ring));
            inners = rest;
            emit_building(&o, &mine)?;
        }
        k = end;
    }

    let mut tiles = BTreeMap::new();
    for (tk, mut ot) in open_tiles {
        ot.w.flush()?;
        if ot.n_owned > 0 {
            tiles.insert(tk, (ot.tmp, ot.n_owned, ot.n_total));
        }
    }
    Ok(BuildingTiles { spec, total_owned, total_entrances, tiles })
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
