//! Tile-native pre-compiled split walk graph (`w/{id}.bin`) and detail/door tiles (`d/{id}.bin`).
//!
//! Eliminates runtime `ground::join()`, graph/index/junction rebuilding, and cache remapping:
//! every node, state, edge, and door carries a globally stable 32-bit ID `(tile_id << 16) | local_id`.

use crate::{
    kerb,
    net::{
        class_cost, edge_class, lvl0, rules, CostTable, JunRow, Junctions, ARC_HOURS,
        ARC_SLOPED, NO_EDGE, NO_NODE, TRANS_BLOCKED, TRANS_SLACK_S, TRANS_UNIT_S,
    },
    path,
    search::{bound_slack, Heading, Heap, Leg, TurnFrame, TURN_BACK_S},
    SnapOptions, WalkCost, WalkPath,
};
#[cfg(not(target_arch = "wasm32"))]
use crate::WalkRouter;
use anyhow::{ensure, Result};
use kante_core::{
    flat::Strs,
    geo::{
        grid::{CellGrid, FrozenGrid},
        planar, polyline, M_PER_DEG_LAT, REF_LAT,
    },
    ground::{local_id, make_global, tile_id, Ground},
    *,
};
#[cfg(not(target_arch = "wasm32"))]
use kante_core::ground::{cells, Cell, TileIndex, SIDES};
#[cfg(not(target_arch = "wasm32"))]
use rustc_hash::{FxHashMap, FxHashSet};
use std::sync::{Arc, Mutex, RwLock};

// Scratch slot indices matching `search.rs`.
const S_STAMP: usize = 0;
const S_DIST: usize = 1;
const S_VAR: usize = 2;
const S_FIX: usize = 3;
const S_PARC: usize = 4;
const S_PNODE: usize = 5;
const S_MARK: usize = 6;
const S_H: usize = 7;

const SEED_FWD: u32 = u32::MAX;
const SEED_BACK: u32 = u32::MAX - 1;
const MAX_SOURCES: usize = 1 << 16;
const SNAP_FIRST_M: f32 = 60.0;
const FRAME_SLACK: f32 = 1.03;
const DETAIL_GRID_CELL_M: f32 = 25.0;
const DOOR_GRID_CELL_M: f64 = 50.0;

/// Pre-compiled directed routing arc inside a [`WalkTile`].
#[derive(Clone, Copy, Debug)]
#[repr(C)]
pub struct TileArc {
    /// Global `TileNode = (tile << 16) | local_node`.
    pub head: u32,
    /// Global `TileState = (tile << 16) | local_state`.
    pub state: u32,
    /// Global `TileEdge = (tile << 16) | local_edge`, or `NO_EDGE` for virtual lift/jump arcs.
    pub edge: u32,
    pub len_m: f32,
    pub cls: u8,
    pub head_block: u8,
    pub rev: u8,
    pub pad: u8,
    pub share: u16,
    /// `0` = flat (no slope penalty), else 1-based index into `WalkTile.slopes`.
    pub slope_idx: u16,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TileSlope {
    pub time_dm: [u16; 2],
    pub effort_dm: [u16; 2],
    pub steep_dm: [u16; 2],
}

/// Compact pre-compiled routing tile (`w/{id}.bin`): zero polylines, street names, buildings, or doors.
pub struct WalkTile {
    pub id: u16,
    pub n0: u16,
    pub n: u16,
    pub ns: u16,
    pub lift_from: u16,
    pub pos: Vec<LatLon>,
    pub orig: Vec<u16>,
    pub arc_off: Vec<u32>,
    pub arcs: Vec<TileArc>,
    pub jun_of: Vec<u16>,
    pub jun_base: Vec<u16>,
    pub jun_off: Vec<u32>,
    pub jun_deg: Vec<u8>,
    pub jun_max: Vec<u8>,
    pub jun_cost: Vec<u8>,
    pub edge_ia: Vec<u16>,
    pub edge_ib: Vec<u32>,
    pub edge_fwd: Vec<u32>,
    pub edge_back: Vec<u32>,
    /// Index 0 is dummy/flat; 1.. are non-flat slopes referenced by `TileArc.slope_idx`.
    pub slopes: Vec<TileSlope>,
    /// Sparse sorted `(arc_idx, global_hour_id)` for arcs with `ARC_HOURS`.
    pub arc_hours: Vec<(u32, u16)>,
}

impl WalkTile {
    #[inline]
    pub fn out(&self, local_node: u16) -> std::ops::Range<usize> {
        self.arc_off[local_node as usize] as usize..self.arc_off[local_node as usize + 1] as usize
    }
    #[inline]
    pub fn orig_local(&self, local_node: u16) -> u16 {
        if local_node < self.n0 {
            local_node
        } else {
            self.orig[(local_node - self.n0) as usize]
        }
    }
    #[inline]
    pub fn node_pos(&self, local_node: u16) -> LatLon {
        self.pos[self.orig_local(local_node) as usize]
    }
    #[inline]
    pub(crate) fn jun_row(&self, local_node: u16, local_state: u16) -> Option<JunRow> {
        let j = *self.jun_of.get(local_node as usize)?;
        if j == u16::MAX {
            return None;
        }
        let j = j as usize;
        Some(JunRow::new(self.jun_off[j] as usize, self.jun_deg[j] as usize, (local_state - self.jun_base[j]) as usize))
    }
    #[inline]
    pub(crate) fn jun_units(&self, row: JunRow, i: usize) -> u8 {
        Junctions::tri_idx(row.deg, row.k, i).map_or(0, |idx| self.jun_cost[row.off + idx])
    }
    #[inline]
    pub fn states_of(&self, local_node: u16) -> std::ops::Range<u16> {
        let j = self.jun_of[local_node as usize];
        if j == u16::MAX {
            local_node..local_node + 1
        } else {
            let b = self.jun_base[j as usize];
            b..b + self.jun_deg[j as usize] as u16
        }
    }
    #[inline]
    pub fn hour_of_arc(&self, arc_idx: u32) -> Option<u16> {
        self.arc_hours.binary_search_by_key(&arc_idx, |x| x.0).ok().map(|i| self.arc_hours[i].1)
    }
    pub fn heap_bytes(&self) -> usize {
        self.pos.capacity() * 8
            + self.orig.capacity() * 2
            + self.arc_off.capacity() * 4
            + self.arcs.capacity() * size_of::<TileArc>()
            + (self.jun_of.capacity() + self.jun_base.capacity()) * 2
            + self.jun_off.capacity() * 4
            + self.jun_deg.capacity()
            + self.jun_max.capacity()
            + self.jun_cost.capacity()
            + self.edge_ia.capacity() * 2
            + (self.edge_ib.capacity() + self.edge_fwd.capacity() + self.edge_back.capacity()) * 4
            + self.slopes.capacity() * size_of::<TileSlope>()
            + self.arc_hours.capacity() * 8
    }
}

/// Fast local 25 m spatial grid over edges inside one [`DetailTile`].
pub struct LocalEdgeGrid {
    lat0: i32,
    lon0: i32,
    kx: f64,
    ky: f64,
    cell: f32,
    inv: f32,
    nx: i32,
    ny: i32,
    off: Vec<u32>,
    items: Vec<u32>,
}

impl LocalEdgeGrid {
    fn build(n_edges: usize, geom_off: &[u32], geom: &[LatLon]) -> Self {
        if n_edges == 0 || geom.is_empty() {
            return LocalEdgeGrid {
                lat0: 0,
                lon0: 0,
                kx: 1.0,
                ky: 1.0,
                cell: DETAIL_GRID_CELL_M,
                inv: 1.0 / DETAIL_GRID_CELL_M,
                nx: 0,
                ny: 0,
                off: vec![0],
                items: Vec::new(),
            };
        }
        let (mut min_lat, mut min_lon, mut max_lat, mut max_lon) = (i32::MAX, i32::MAX, i32::MIN, i32::MIN);
        for p in geom {
            min_lat = min_lat.min(p.lat);
            min_lon = min_lon.min(p.lon);
            max_lat = max_lat.max(p.lat);
            max_lon = max_lon.max(p.lon);
        }
        let (kx, ky) = (1e-7 * M_PER_DEG_LAT * REF_LAT.to_radians().cos(), 1e-7 * M_PER_DEG_LAT);
        let (w, h) = ((max_lon as f64 - min_lon as f64) * kx, (max_lat as f64 - min_lat as f64) * ky);
        let cell = ((w * h) / 65_536.0).sqrt().max(DETAIL_GRID_CELL_M as f64) as f32;
        let inv = 1.0 / cell;
        let (nx, ny) = (((w as f32) * inv).floor() as i32 + 1, ((h as f32) * inv).floor() as i32 + 1);
        let mut g = LocalEdgeGrid {
            lat0: min_lat,
            lon0: min_lon,
            kx,
            ky,
            cell,
            inv,
            nx,
            ny,
            off: Vec::new(),
            items: Vec::new(),
        };
        let n_cells = (nx as usize) * (ny as usize);
        let mut pairs: Vec<(u32, u32)> = Vec::with_capacity(n_edges * 2);
        let mut tmp = Vec::new();
        for e in 0..n_edges {
            let pts = &geom[geom_off[e] as usize..geom_off[e + 1] as usize];
            tmp.clear();
            g.raster(pts, &mut tmp);
            tmp.sort_unstable();
            tmp.dedup();
            for &c in &tmp {
                pairs.push((c, e as u32));
            }
        }
        let mut off = vec![0u32; n_cells + 1];
        for &(c, _) in &pairs {
            off[c as usize + 1] += 1;
        }
        for i in 1..off.len() {
            off[i] += off[i - 1];
        }
        let mut items = vec![0u32; *off.last().unwrap() as usize];
        let mut cur = off.clone();
        for (c, e) in pairs {
            let slot = &mut cur[c as usize];
            items[*slot as usize] = e;
            *slot += 1;
        }
        g.off = off;
        g.items = items;
        g
    }
    #[inline]
    fn gxy(&self, p: &LatLon) -> (f32, f32) {
        (((p.lon as f64 - self.lon0 as f64) * self.kx) as f32, ((p.lat as f64 - self.lat0 as f64) * self.ky) as f32)
    }
    #[inline]
    fn ci(&self, v: f32, n: i32) -> i32 {
        ((v * self.inv).floor() as i32).clamp(0, n - 1)
    }
    #[inline]
    fn cell_items(&self, cx: i32, cy: i32) -> &[u32] {
        let c = cy as usize * self.nx as usize + cx as usize;
        &self.items[self.off[c] as usize..self.off[c + 1] as usize]
    }
    fn raster(&self, pts: &[LatLon], out: &mut Vec<u32>) {
        let Some(first) = pts.first() else { return };
        let (mut ax, mut ay) = self.gxy(first);
        if pts.len() == 1 {
            out.push((self.ci(ay, self.ny) * self.nx + self.ci(ax, self.nx)) as u32);
            return;
        }
        let eps = self.cell * 1e-3;
        for p in &pts[1..] {
            let (bx, by) = self.gxy(p);
            let (cx0, cx1) = (self.ci(ax.min(bx) - eps, self.nx), self.ci(ax.max(bx) + eps, self.nx));
            let (cy0, cy1) = (self.ci(ay.min(by) - eps, self.ny), self.ci(ay.max(by) + eps, self.ny));
            if cx0 == cx1 || cy0 == cy1 || ay == by {
                for cy in cy0..=cy1 {
                    for cx in cx0..=cx1 {
                        out.push((cy * self.nx + cx) as u32);
                    }
                }
            } else {
                let (ymin, ymax, slope) = (ay.min(by), ay.max(by), (bx - ax) / (by - ay));
                for cy in cy0..=cy1 {
                    let xa = ax + ((cy as f32 * self.cell - eps).max(ymin) - ay) * slope;
                    let xb = ax + (((cy + 1) as f32 * self.cell + eps).min(ymax) - ay) * slope;
                    for cx in self.ci(xa.min(xb) - eps, self.nx).max(cx0)..=self.ci(xa.max(xb) + eps, self.nx).min(cx1)
                    {
                        out.push((cy * self.nx + cx) as u32);
                    }
                }
            }
            (ax, ay) = (bx, by);
        }
    }
    fn heap_bytes(&self) -> usize {
        (self.off.capacity() + self.items.capacity()) * 4
    }
}

/// Geometry, names, kerbs, slopes, buildings, doors, and rails for one tile (`d/{id}.bin`).
/// Loaded ONLY at trip endpoints and along drawn winning walks.
/// Both `LocalEdgeGrid` and `DoorPart` (buildings, doors, rails, spatial grids) are built/decoded lazily.
pub struct DoorPart {
    pub doors: Doors,
    pub door_ids: Vec<u32>,
    pub bldg_ids: Vec<u32>,
    bldg_grid: std::sync::OnceLock<FrozenGrid<u32>>,
    rail_grid: std::sync::OnceLock<FrozenGrid<u32>>,
}

impl DoorPart {
    pub fn empty() -> Self {
        Self {
            doors: Doors::default(),
            door_ids: Vec::new(),
            bldg_ids: Vec::new(),
            bldg_grid: std::sync::OnceLock::new(),
            rail_grid: std::sync::OnceLock::new(),
        }
    }
    #[inline]
    pub fn bldg_grid(&self) -> &FrozenGrid<u32> {
        self.bldg_grid.get_or_init(|| DetailTile::build_bldg_grid(&self.doors))
    }
    #[inline]
    pub fn rail_grid(&self) -> &FrozenGrid<u32> {
        self.rail_grid.get_or_init(|| DetailTile::build_rail_grid(&self.doors))
    }
    pub fn heap_bytes(&self) -> usize {
        size_of_val(&*self.doors.buildings)
            + size_of_val(&*self.doors.ring)
            + size_of_val(&*self.doors.doors)
            + self.doors.door_flags.len()
            + size_of_val(&*self.doors.attach)
            + self.doors.addr.len()
            + self.doors.streets.heap_bytes()
            + size_of_val(&*self.doors.rails)
            + (self.door_ids.capacity() + self.bldg_ids.capacity()) * 4
            + self.bldg_grid.get().map_or(0, FrozenGrid::heap_bytes)
            + self.rail_grid.get().map_or(0, FrozenGrid::heap_bytes)
    }
}

pub struct DetailTile {
    pub id: u16,
    /// Home edges live at `0..n_home_edges` in exact `local_edge` order for O(1) lookup.
    pub n_home_edges: u32,
    /// Global `TileEdge` ID for each edge (`0..edges.len()`).
    pub edge_ids: Vec<u32>,
    /// Extra (straddling / door-attached) edges sorted `(global_edge, local_idx)` for O(log k) lookup.
    pub extra_edges: Vec<(u32, u32)>,
    pub edges: Vec<WalkEdge>,
    pub edge_way: Vec<u32>,
    pub edge_attr: Vec<u8>,
    pub edge_kerb: Vec<u8>,
    /// bit 0 = step-free crumb, bit 1 = island.
    pub edge_mark: Vec<u8>,
    pub geom_off: Vec<u32>,
    pub geom: Vec<LatLon>,
    pub long_dm: Vec<(u32, u32)>,
    pub slopes: Vec<(u32, EdgeSlope)>,
    /// Non-zero node flags sorted by global `TileNode`.
    pub node_flags: Vec<(u32, u8)>,
    pub names: Strs,
    grid: std::sync::OnceLock<LocalEdgeGrid>,
    /// Buildings, doors, rails intersecting this tile; home doors live at `0..n_home_doors`.
    pub n_home_doors: u32,
    pub n_total_doors: u32,
    raw_doors: Mutex<Option<Box<[u8]>>>,
    door_part: std::sync::OnceLock<DoorPart>,
}

impl DetailTile {
    #[inline]
    pub fn grid(&self) -> &LocalEdgeGrid {
        self.grid.get_or_init(|| LocalEdgeGrid::build(self.edges.len(), &self.geom_off, &self.geom))
    }
    #[inline]
    pub fn door_part(&self) -> &DoorPart {
        self.door_part.get_or_init(|| {
            let Some(bytes) = self.raw_doors.lock().unwrap().take() else {
                return DoorPart::empty();
            };
            Self::decode_door_part(self.id, self.n_home_doors, &bytes).unwrap_or_else(|_| DoorPart::empty())
        })
    }
    #[inline]
    pub fn find_edge(&self, global_edge: u32) -> Option<usize> {
        if tile_id(global_edge) == self.id {
            let l = local_id(global_edge) as usize;
            return (l < self.n_home_edges as usize).then_some(l);
        }
        self.extra_edges.binary_search_by_key(&global_edge, |x| x.0).ok().map(|i| self.extra_edges[i].1 as usize)
    }
    #[inline]
    pub fn edge_geom(&self, idx: usize) -> &[LatLon] {
        &self.geom[self.geom_off[idx] as usize..self.geom_off[idx + 1] as usize]
    }
    #[inline]
    pub fn edge_name(&self, idx: usize) -> &str {
        self.names.get(self.edges[idx].name as usize).unwrap_or("")
    }
    #[inline]
    pub fn edge_len_m(&self, idx: usize) -> f32 {
        let dm = self.edges[idx].len_dm;
        if dm == EDGE_LEN_OVERFLOW {
            self.long_dm.binary_search_by_key(&(idx as u32), |x| x.0).map_or(dm as u32, |i| self.long_dm[i].1) as f32
                * 0.1
        } else {
            dm as f32 * 0.1
        }
    }
    #[inline]
    pub fn edge_slope(&self, idx: usize) -> EdgeSlope {
        self.slopes.binary_search_by_key(&(idx as u32), |x| x.0).map_or_else(|_| EdgeSlope::default(), |i| self.slopes[i].1)
    }
    #[inline]
    pub fn node_flag(&self, global_node: u32) -> u8 {
        self.node_flags.binary_search_by_key(&global_node, |x| x.0).map_or(0, |i| self.node_flags[i].1)
    }
    #[inline]
    pub fn is_crumb(&self, idx: usize) -> bool {
        self.edge_mark[idx] & 1 != 0
    }
    #[inline]
    pub fn is_island(&self, idx: usize) -> bool {
        self.edge_mark[idx] & 2 != 0
    }
    #[inline]
    pub fn is_apart(&self, idx: usize) -> bool {
        let ed = &self.edges[idx];
        self.edge_attr[idx] & EA_SIDEWALK_SEPARATE != 0
            && matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy)
            && ed.flags & EF_HAS_SIDEWALK == 0
    }
    #[inline]
    pub fn road_class(&self, idx: usize) -> u8 {
        self.edge_attr[idx] & EA_ROAD
    }
    pub fn heap_bytes(&self) -> usize {
        self.edge_ids.capacity() * 4
            + self.extra_edges.capacity() * 8
            + self.edges.capacity() * size_of::<WalkEdge>()
            + self.edge_way.capacity() * 4
            + self.edge_attr.capacity()
            + self.edge_kerb.capacity()
            + self.edge_mark.capacity()
            + self.geom_off.capacity() * 4
            + self.geom.capacity() * 8
            + self.long_dm.capacity() * 8
            + self.slopes.capacity() * (4 + size_of::<EdgeSlope>())
            + self.node_flags.capacity() * 8
            + self.names.heap_bytes()
            + self.grid.get().map_or(0, LocalEdgeGrid::heap_bytes)
            + self.door_part.get().map_or_else(
                || self.raw_doors.lock().unwrap().as_ref().map_or(0, |b| b.len()),
                DoorPart::heap_bytes,
            )
    }
    fn build_bldg_grid(doors: &Doors) -> FrozenGrid<u32> {
        let mut bg = CellGrid::new(DOOR_GRID_CELL_M);
        for b in 0..doors.buildings.len() as u32 {
            let (origin, packed) = doors.ring_slice(b);
            let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
            for &d in packed.iter().take_while(|&&d| d != RING_BREAK) {
                let (x, y) = LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 }.xy();
                x0 = x0.min(x);
                y0 = y0.min(y);
                x1 = x1.max(x);
                y1 = y1.max(y);
            }
            if x0 <= x1 {
                bg.insert_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, b);
            }
        }
        bg.freeze()
    }
    fn build_rail_grid(doors: &Doors) -> FrozenGrid<u32> {
        let mut rg = CellGrid::new(DOOR_GRID_CELL_M);
        for (i, r) in doors.rails.iter().enumerate() {
            let (a, b) = (r[0].xy(), r[1].xy());
            rg.insert_box(
                a.0.min(b.0) as f64,
                a.1.min(b.1) as f64,
                a.0.max(b.0) as f64,
                a.1.max(b.1) as f64,
                i as u32,
            );
        }
        rg.freeze()
    }
}

/// Lazily inflated and decoded tile slot; raw compressed bytes are freed immediately upon first access.
pub struct LazyTile<T> {
    id: u16,
    est_edges: usize,
    raw: Mutex<Option<(Box<[u8]>, fn(u16, &[u8]) -> Result<T>)>>,
    ready: std::sync::OnceLock<Option<Arc<T>>>,
}

impl<T> LazyTile<T> {
    pub fn ready(id: u16, v: Arc<T>, est_edges: usize) -> Self {
        let ready = std::sync::OnceLock::new();
        let _ = ready.set(Some(v));
        Self { id, est_edges, raw: Mutex::new(None), ready }
    }
    pub fn raw(id: u16, bytes: Box<[u8]>, est_edges: usize, decode: fn(u16, &[u8]) -> Result<T>) -> Self {
        Self { id, est_edges, raw: Mutex::new(Some((bytes, decode))), ready: std::sync::OnceLock::new() }
    }
    #[inline]
    pub fn get(&self) -> Option<&Arc<T>> {
        self.ready
            .get_or_init(|| {
                let (bytes, decode) = self.raw.lock().unwrap().take()?;
                decode(self.id, &bytes).ok().map(Arc::new)
            })
            .as_ref()
    }
    #[inline]
    pub fn get_if_ready(&self) -> Option<&Arc<T>> {
        self.ready.get().and_then(|o| o.as_ref())
    }
    pub fn heap_bytes(&self, ready_bytes: impl Fn(&T) -> usize) -> usize {
        if let Some(Some(t)) = self.ready.get() {
            ready_bytes(t)
        } else {
            self.raw.lock().unwrap().as_ref().map_or(0, |(b, _)| b.len())
        }
    }
}

#[inline]
fn walk_at(tiles: &[Option<LazyTile<WalkTile>>], tid: u16) -> Option<&WalkTile> {
    tiles.get(tid as usize).and_then(|o| o.as_ref()).and_then(|s| s.get()).map(Arc::as_ref)
}

#[inline]
fn detail_at(tiles: &[Option<LazyTile<DetailTile>>], tid: u16) -> Option<&DetailTile> {
    tiles.get(tid as usize).and_then(|o| o.as_ref()).and_then(|s| s.get()).map(Arc::as_ref)
}

/// Shared tile store backing both `WalkRouter::tiled` and `DoorIndex::tiled`.
pub struct TiledStore {
    pub ground: Arc<Ground>,
    pub lifts: (f32, Vec<f32>),
    pub hours_str: Strs,
    parsed_hours: RwLock<Vec<Option<Option<Hours>>>>,
    last_closed: Mutex<Option<(WalkTime, Arc<[u32]>, Arc<[bool]>)>>,
    walk_tiles: RwLock<Vec<Option<LazyTile<WalkTile>>>>,
    detail_tiles: RwLock<Vec<Option<LazyTile<DetailTile>>>>,
}

impl TiledStore {
    pub fn new(ground: Arc<Ground>, lifts: (f32, Vec<f32>), hours_str: Strs) -> Self {
        let n = ground.index().len();
        let nh = hours_str.len();
        TiledStore {
            ground,
            lifts,
            hours_str,
            parsed_hours: RwLock::new(vec![None; nh]),
            last_closed: Mutex::new(None),
            walk_tiles: RwLock::new((0..n).map(|_| None).collect()),
            detail_tiles: RwLock::new((0..n).map(|_| None).collect()),
        }
    }
    pub fn has_walk(&self, id: u16) -> bool {
        self.walk_tiles.read().unwrap().get(id as usize).is_some_and(Option::is_some)
    }
    pub fn has_detail(&self, id: u16) -> bool {
        self.detail_tiles.read().unwrap().get(id as usize).is_some_and(Option::is_some)
    }
    pub fn insert_walk(&self, tile: WalkTile) {
        let id = tile.id;
        let edges = tile.edge_ia.len();
        if (id as usize) < self.ground.index().len() {
            self.walk_tiles.write().unwrap()[id as usize] = Some(LazyTile::ready(id, Arc::new(tile), edges));
            self.ground.set_walk(id, true);
            self.ground.touch_walk(id);
        }
    }
    pub fn insert_walk_raw(&self, id: u16, bytes: Box<[u8]>, decode: fn(u16, &[u8]) -> Result<WalkTile>) {
        if (id as usize) < self.ground.index().len() {
            let est = (bytes.len() / 16).max(1);
            self.walk_tiles.write().unwrap()[id as usize] = Some(LazyTile::raw(id, bytes, est, decode));
            self.ground.set_walk(id, true);
            self.ground.touch_walk(id);
        }
    }
    pub fn insert_detail(&self, tile: DetailTile) {
        let id = tile.id;
        if (id as usize) < self.ground.index().len() {
            self.detail_tiles.write().unwrap()[id as usize] = Some(LazyTile::ready(id, Arc::new(tile), 0));
            self.ground.set_detail(id, true);
            self.ground.touch_detail(id);
        }
    }
    pub fn insert_detail_raw(&self, id: u16, bytes: Box<[u8]>, decode: fn(u16, &[u8]) -> Result<DetailTile>) {
        if (id as usize) < self.ground.index().len() {
            self.detail_tiles.write().unwrap()[id as usize] = Some(LazyTile::raw(id, bytes, 0, decode));
            self.ground.set_detail(id, true);
            self.ground.touch_detail(id);
        }
    }
    pub fn get_walk(&self, id: u16) -> Option<Arc<WalkTile>> {
        let guard = self.walk_tiles.read().unwrap();
        let t = guard.get(id as usize).and_then(|o| o.as_ref()).and_then(LazyTile::get).cloned();
        if t.is_some() {
            self.ground.touch_walk(id);
        }
        t
    }
    pub fn get_detail(&self, id: u16) -> Option<Arc<DetailTile>> {
        let guard = self.detail_tiles.read().unwrap();
        let t = guard.get(id as usize).and_then(|o| o.as_ref()).and_then(LazyTile::get).cloned();
        if t.is_some() {
            self.ground.touch_detail(id);
        }
        t
    }
    pub fn detail_tiles_read(&self) -> std::sync::RwLockReadGuard<'_, Vec<Option<LazyTile<DetailTile>>>> {
        self.detail_tiles.read().unwrap()
    }
    pub fn walk_tiles_read(&self) -> std::sync::RwLockReadGuard<'_, Vec<Option<LazyTile<WalkTile>>>> {
        self.walk_tiles.read().unwrap()
    }
    /// Evict least-recently-used tiles past the cache budgets (never evicts tiles used in `current_question`).
    pub fn evict_lru_edges(&self, max_walk_edges: usize, max_detail: usize) {
        let cur = self.ground.current_question();
        {
            let mut wt = self.walk_tiles.write().unwrap();
            let mut total_edges = 0usize;
            let mut loaded: Vec<(u64, u16, usize)> = wt
                .iter()
                .enumerate()
                .filter_map(|(i, o)| {
                    o.as_ref().map(|slot| {
                        let e = slot.get_if_ready().map_or(slot.est_edges, |t| t.edge_ia.len());
                        total_edges += e;
                        (self.ground.walk_last_used(i as u16), i as u16, e)
                    })
                })
                .collect();
            if total_edges > max_walk_edges {
                loaded.sort_unstable();
                for &(used, id, e) in &loaded {
                    if total_edges <= max_walk_edges {
                        break;
                    }
                    if used < cur {
                        wt[id as usize] = None;
                        self.ground.set_walk(id, false);
                        total_edges = total_edges.saturating_sub(e);
                    }
                }
            }
        }
        {
            let mut dt = self.detail_tiles.write().unwrap();
            let mut loaded: Vec<(u64, u16)> = dt
                .iter()
                .enumerate()
                .filter_map(|(i, o)| o.as_ref().map(|_| (self.ground.detail_last_used(i as u16), i as u16)))
                .collect();
            if loaded.len() > max_detail {
                loaded.sort_unstable();
                let drop_n = loaded.len() - max_detail;
                for &(used, id) in loaded.iter().take(drop_n) {
                    if used < cur {
                        dt[id as usize] = None;
                        self.ground.set_detail(id, false);
                    }
                }
            }
        }
    }
    /// Drop tiles touched by the current oversized question (leaving earlier cached tiles intact).
    pub fn evict_current_question(&self) {
        let cur = self.ground.current_question();
        {
            let mut wt = self.walk_tiles.write().unwrap();
            for (i, slot) in wt.iter_mut().enumerate() {
                if slot.is_some() && self.ground.walk_last_used(i as u16) == cur {
                    *slot = None;
                    self.ground.set_walk(i as u16, false);
                }
            }
        }
        {
            let mut dt = self.detail_tiles.write().unwrap();
            for (i, slot) in dt.iter_mut().enumerate() {
                if slot.is_some() && self.ground.detail_last_used(i as u16) == cur {
                    *slot = None;
                    self.ground.set_detail(i as u16, false);
                }
            }
        }
    }
    pub fn hour_closed_at(&self, idx: u16, t: WalkTime) -> bool {
        let i = idx as usize;
        if let Some(Some(parsed)) = self.parsed_hours.read().unwrap().get(i) {
            return parsed.as_ref().is_some_and(|h| h.closed_at(t));
        }
        let parsed = self.hours_str.get(i).and_then(parse_hours_entry);
        let closed = parsed.as_ref().is_some_and(|h| h.closed_at(t));
        if let Some(slot) = self.parsed_hours.write().unwrap().get_mut(i) {
            *slot = Some(parsed);
        }
        closed
    }
    pub fn closed_mask(&self, at: Option<WalkTime>) -> (Arc<[u32]>, Arc<[bool]>) {
        let Some(t) = at.filter(|_| rules::is_on(rules::HOURS)) else {
            return (Arc::from([]), Arc::from([]));
        };
        let mut cache = self.last_closed.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((lt, ids, mask)) = &*cache {
            if *lt == t {
                return (ids.clone(), mask.clone());
            }
        }
        let mut ids = Vec::new();
        let mut mask = vec![false; self.hours_str.len()];
        for i in 0..self.hours_str.len() {
            if self.hour_closed_at(i as u16, t) {
                ids.push(i as u32);
                mask[i] = true;
            }
        }
        let (ids, mask): (Arc<[u32]>, Arc<[bool]>) = (ids.into(), mask.into());
        *cache = Some((t, ids.clone(), mask.clone()));
        (ids, mask)
    }
    pub fn closed_ways(&self, at: Option<WalkTime>) -> Arc<[u32]> {
        self.closed_mask(at).0
    }
    pub fn closed_among(&self, ways: &[u32], at: Option<WalkTime>) -> Vec<u32> {
        let Some(t) = at.filter(|_| rules::is_on(rules::HOURS)) else { return Vec::new() };
        ways.iter().copied().filter(|&i| self.hour_closed_at(i as u16, t)).collect()
    }
    /// Collect all opening-hour IDs present in currently-decoded walk tiles intersecting `bb`.
    pub fn hours_in_bbox(&self, bb: &BBox) -> Vec<u32> {
        if self.hours_str.is_empty() {
            return Vec::new();
        }
        let mut tids = Vec::new();
        self.ground.index().tiles_in(bb, &mut tids);
        let wt = self.walk_tiles.read().unwrap();
        let mut out = Vec::new();
        for tid in tids {
            if let Some(tile) = wt.get(tid as usize).and_then(|o| o.as_ref()).and_then(LazyTile::get_if_ready) {
                for &(_, h) in &tile.arc_hours {
                    out.push(h as u32);
                }
            }
        }
        out.sort_unstable();
        out.dedup();
        out
    }
    /// Find detail tile containing `global_edge` (checks home tile first, then already-decoded neighbor tiles).
    pub fn detail_for_edge(&self, global_edge: u32) -> Option<(Arc<DetailTile>, usize)> {
        if global_edge == NO_EDGE || global_edge == u32::MAX {
            return None;
        }
        let home = tile_id(global_edge);
        let dt = self.detail_tiles.read().unwrap();
        if let Some(tile) = dt.get(home as usize).and_then(|o| o.as_ref()).and_then(LazyTile::get) {
            if let Some(idx) = tile.find_edge(global_edge) {
                self.ground.touch_detail(home);
                return Some((tile.clone(), idx));
            }
        }
        // Fallback: edge may be a straddling/door-attached edge inside an already-decoded neighbor tile.
        for tile in dt.iter().flatten().filter_map(LazyTile::get_if_ready) {
            if let Some(idx) = tile.find_edge(global_edge) {
                self.ground.touch_detail(tile.id);
                return Some((tile.clone(), idx));
            }
        }
        self.ground.want_detail(home);
        None
    }
    /// O(1) lookup of a global `TileDoor`, with fallback scan across already-decoded neighbor tiles for straddling buildings.
    pub fn detail_for_door(&self, global_door: u32) -> Option<(Arc<DetailTile>, u32)> {
        let home = tile_id(global_door);
        let local = local_id(global_door) as u32;
        let dt = self.detail_tiles.read().unwrap();
        if let Some(tile) = dt.get(home as usize).and_then(|o| o.as_ref()).and_then(LazyTile::get) {
            if local < tile.n_home_doors {
                self.ground.touch_detail(home);
                return Some((tile.clone(), local));
            }
        }
        for tile in dt.iter().flatten().filter_map(LazyTile::get_if_ready) {
            if tile.n_total_doors > tile.n_home_doors {
                let dp = tile.door_part();
                if let Some(idx) = dp.door_ids[tile.n_home_doors as usize..].iter().position(|&id| id == global_door) {
                    self.ground.touch_detail(tile.id);
                    return Some((tile.clone(), tile.n_home_doors + idx as u32));
                }
            }
        }
        self.ground.want_detail(home);
        None
    }
    pub fn loaded_counts(&self) -> (usize, usize) {
        let w = self.walk_tiles.read().unwrap().iter().filter(|o| o.is_some()).count();
        let d = self.detail_tiles.read().unwrap().iter().filter(|o| o.is_some()).count();
        (w, d)
    }
    pub fn walk_edges_loaded(&self) -> usize {
        self.walk_tiles
            .read()
            .unwrap()
            .iter()
            .flatten()
            .map(|s| s.get_if_ready().map_or(s.est_edges, |t| t.edge_ia.len()))
            .sum()
    }
    pub fn walk_edges_current(&self) -> usize {
        let cur = self.ground.current_question();
        self.walk_tiles
            .read()
            .unwrap()
            .iter()
            .enumerate()
            .filter_map(|(i, o)| {
                o.as_ref()
                    .filter(|_| self.ground.walk_last_used(i as u16) == cur)
                    .map(|s| s.get_if_ready().map_or(s.est_edges, |t| t.edge_ia.len()))
            })
            .sum()
    }
    pub fn memory_bytes(&self) -> (usize, usize) {
        let wb: usize = self
            .walk_tiles
            .read()
            .unwrap()
            .iter()
            .flatten()
            .map(|s| s.heap_bytes(WalkTile::heap_bytes))
            .sum();
        let db: usize = self
            .detail_tiles
            .read()
            .unwrap()
            .iter()
            .flatten()
            .map(|s| s.heap_bytes(DetailTile::heap_bytes))
            .sum();
        (wb, db)
    }
}

// ───────────────────────── compact wire codecs ─────────────────────────

struct BufW(Vec<u8>);
impl BufW {
    fn new(cap: usize) -> Self {
        Self(Vec::with_capacity(cap))
    }
    #[inline]
    fn u8(&mut self, v: u8) {
        self.0.push(v);
    }
    #[inline]
    fn u16_le(&mut self, v: u16) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    #[inline]
    fn u32_le(&mut self, v: u32) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    #[inline]
    fn f32_le(&mut self, v: f32) {
        self.u32_le(v.to_bits());
    }
    #[inline]
    fn u32(&mut self, mut v: u32) {
        while v >= 0x80 {
            self.0.push((v as u8) | 0x80);
            v >>= 7;
        }
        self.0.push(v as u8);
    }
    #[inline]
    fn i32(&mut self, v: i32) {
        self.u32(((v << 1) ^ (v >> 31)) as u32);
    }
    #[inline]
    fn bytes(&mut self, b: &[u8]) {
        self.0.extend_from_slice(b);
    }
    #[inline]
    fn str(&mut self, s: &str) {
        self.u32(s.len() as u32);
        self.bytes(s.as_bytes());
    }
}

struct BufR<'a> {
    d: &'a [u8],
    at: usize,
}
impl<'a> BufR<'a> {
    fn new(d: &'a [u8]) -> Self {
        Self { d, at: 0 }
    }
    #[inline]
    fn u8(&mut self) -> Result<u8> {
        ensure!(self.at < self.d.len(), "tiled: truncated");
        let b = self.d[self.at];
        self.at += 1;
        Ok(b)
    }
    #[inline]
    fn u16_le(&mut self) -> Result<u16> {
        ensure!(self.at + 2 <= self.d.len(), "tiled: truncated u16");
        let v = u16::from_le_bytes([self.d[self.at], self.d[self.at + 1]]);
        self.at += 2;
        Ok(v)
    }
    #[inline]
    fn u32_le(&mut self) -> Result<u32> {
        ensure!(self.at + 4 <= self.d.len(), "tiled: truncated u32");
        let v = u32::from_le_bytes([self.d[self.at], self.d[self.at + 1], self.d[self.at + 2], self.d[self.at + 3]]);
        self.at += 4;
        Ok(v)
    }
    #[inline]
    fn f32_le(&mut self) -> Result<f32> {
        Ok(f32::from_bits(self.u32_le()?))
    }
    #[inline(always)]
    fn u32(&mut self) -> Result<u32> {
        let d = self.d;
        let at = self.at;
        if at < d.len() {
            let b0 = d[at];
            if b0 < 0x80 {
                self.at = at + 1;
                return Ok(b0 as u32);
            }
            if at + 1 < d.len() {
                let b1 = d[at + 1];
                if b1 < 0x80 {
                    self.at = at + 2;
                    return Ok(((b0 & 0x7f) as u32) | ((b1 as u32) << 7));
                }
            }
        }
        self.u32_slow()
    }
    #[cold]
    #[inline(never)]
    fn u32_slow(&mut self) -> Result<u32> {
        let (mut val, mut shift) = (0u32, 0u32);
        loop {
            let b = self.u8()?;
            val |= ((b & 0x7f) as u32) << shift;
            if b < 0x80 {
                return Ok(val);
            }
            shift += 7;
            ensure!(shift < 32, "tiled: varint overflow");
        }
    }
    #[inline(always)]
    fn i32(&mut self) -> Result<i32> {
        let u = self.u32()?;
        Ok(((u >> 1) as i32) ^ -((u & 1) as i32))
    }
    #[inline]
    fn slice(&mut self, n: usize) -> Result<&'a [u8]> {
        ensure!(self.at + n <= self.d.len(), "tiled: truncated slice");
        let s = &self.d[self.at..self.at + n];
        self.at += n;
        Ok(s)
    }
    fn str(&mut self) -> Result<&'a str> {
        let n = self.u32()? as usize;
        Ok(std::str::from_utf8(self.slice(n)?)?)
    }
    fn ensure_eof(&self) -> Result<()> {
        ensure!(self.at == self.d.len(), "tiled: trailing bytes");
        Ok(())
    }
}

impl WalkTile {
    pub fn encode(&self) -> Vec<u8> {
        let mut w = BufW::new(self.arcs.len() * 12 + self.pos.len() * 6 + 64);
        w.u16_le(self.id);
        w.u32(self.n0 as u32);
        w.u32(self.n as u32);
        w.u32(self.ns as u32);
        w.u32(self.lift_from as u32);
        // Delta-coded real node coordinates.
        let (mut llat, mut llon) = (0i32, 0i32);
        for p in &self.pos {
            w.i32(p.lat.wrapping_sub(llat));
            w.i32(p.lon.wrapping_sub(llon));
            (llat, llon) = (p.lat, p.lon);
        }
        // Virtual orig nodes.
        let mut last = 0i32;
        for &o in &self.orig {
            w.i32((o as i32) - last);
            last = o as i32;
        }
        // Arc offsets (degrees).
        for win in self.arc_off.windows(2) {
            w.u32(win[1] - win[0]);
        }
        // Arcs (compact flags + delta head/edge + exact decimeter varint length).
        w.u32(self.arcs.len() as u32);
        let me = self.id;
        let mut last_edge = 0i32;
        for u in 0..self.n as usize {
            for a in &self.arcs[self.arc_off[u] as usize..self.arc_off[u + 1] as usize] {
                let head_ext = tile_id(a.head) != me;
                let state_same = a.state == a.head;
                let edge_none = a.edge == NO_EDGE;
                let edge_ext = !edge_none && tile_id(a.edge) != me;
                let share_full = a.share == 65535;
                let has_slope = a.slope_idx != 0;
                let dm_f = (a.len_m * 10.0).round();
                let dm_u = dm_f as u32;
                let len_raw =
                    !(dm_f >= 0.0 && dm_f <= 16_000_000.0 && (dm_u as f32 * 0.1).to_bits() == a.len_m.to_bits());
                let f = u8::from(head_ext)
                    | (u8::from(state_same) << 1)
                    | (u8::from(edge_none) << 2)
                    | (u8::from(edge_ext) << 3)
                    | (u8::from(share_full) << 4)
                    | (u8::from(has_slope) << 5)
                    | ((a.rev & 1) << 6)
                    | (u8::from(len_raw) << 7);
                w.u8(f);
                if head_ext {
                    w.u16_le(tile_id(a.head));
                    w.u32(local_id(a.head) as u32);
                } else {
                    w.i32((local_id(a.head) as i32) - (u as i32));
                }
                if !state_same {
                    // state always lives in head's tile
                    w.u32(local_id(a.state) as u32);
                }
                if !edge_none {
                    if edge_ext {
                        w.u16_le(tile_id(a.edge));
                        w.u32(local_id(a.edge) as u32);
                    } else {
                        let el = local_id(a.edge) as i32;
                        w.i32(el - last_edge);
                        last_edge = el;
                    }
                }
                if len_raw {
                    w.f32_le(a.len_m);
                } else {
                    w.u32(dm_u);
                }
                w.u8(a.cls);
                w.u8(a.head_block);
                if !share_full {
                    w.u16_le(a.share);
                }
                if has_slope {
                    w.u32(a.slope_idx as u32);
                }
            }
        }
        // Junctions (only nodes that have one).
        let n_jun = self.jun_deg.len();
        w.u32(n_jun as u32);
        let mut last_u = 0u32;
        for (u, &j) in self.jun_of.iter().enumerate() {
            if j != u16::MAX {
                w.u32((u as u32) - last_u);
                last_u = u as u32;
                let ji = j as usize;
                w.u8(self.jun_deg[ji]);
                w.u8(self.jun_max[ji]);
                let tri = (self.jun_deg[ji] as usize) * (self.jun_deg[ji] as usize - 1) / 2;
                w.bytes(&self.jun_cost[self.jun_off[ji] as usize..self.jun_off[ji] as usize + tri]);
            }
        }
        // Home edges (`0..n_home`).
        let n_home = self.edge_ia.len();
        w.u32(n_home as u32);
        let (mut last_ia, mut last_fwd, mut last_back) = (0i32, 0i32, 0i32);
        for i in 0..n_home {
            let ib = self.edge_ib[i];
            let ib_ext = tile_id(ib) != me;
            let has_fwd = self.edge_fwd[i] != NO_NODE;
            let has_back = self.edge_back[i] != NO_NODE;
            let f = u8::from(ib_ext) | (u8::from(has_fwd) << 1) | (u8::from(has_back) << 2);
            w.u8(f);
            let ia = self.edge_ia[i] as i32;
            w.i32(ia - last_ia);
            last_ia = ia;
            if ib_ext {
                w.u16_le(tile_id(ib));
                w.u32(local_id(ib) as u32);
            } else {
                w.i32((local_id(ib) as i32) - ia);
            }
            if has_fwd {
                let fv = self.edge_fwd[i] as i32;
                w.i32(fv.wrapping_sub(last_fwd));
                last_fwd = fv;
            }
            if has_back {
                let bv = self.edge_back[i] as i32;
                w.i32(bv.wrapping_sub(last_back));
                last_back = bv;
            }
        }
        // Slopes (skip dummy index 0).
        w.u32(self.slopes.len().saturating_sub(1) as u32);
        for s in self.slopes.iter().skip(1) {
            w.u32(s.time_dm[0] as u32);
            w.u32(s.time_dm[1] as u32);
            w.u32(s.effort_dm[0] as u32);
            w.u32(s.effort_dm[1] as u32);
            w.u32(s.steep_dm[0] as u32);
            w.u32(s.steep_dm[1] as u32);
        }
        // Opening hours on arcs.
        w.u32(self.arc_hours.len() as u32);
        let mut last_a = 0u32;
        for &(a, h) in &self.arc_hours {
            w.u32(a - last_a);
            last_a = a;
            w.u32(h as u32);
        }
        w.0
    }

    pub fn decode(data: &[u8]) -> Result<WalkTile> {
        let mut r = BufR::new(data);
        let id = r.u16_le()?;
        let n0 = r.u32()? as u16;
        let n = r.u32()? as u16;
        let ns = r.u32()? as u16;
        let lift_from = r.u32()? as u16;
        let mut pos = Vec::with_capacity(n0 as usize);
        let (mut llat, mut llon) = (0i32, 0i32);
        for _ in 0..n0 {
            llat = llat.wrapping_add(r.i32()?);
            llon = llon.wrapping_add(r.i32()?);
            pos.push(LatLon { lat: llat, lon: llon });
        }
        let n_virt = (n - n0) as usize;
        let mut orig = Vec::with_capacity(n_virt);
        let mut last = 0i32;
        for _ in 0..n_virt {
            last += r.i32()?;
            orig.push(last as u16);
        }
        let mut arc_off = Vec::with_capacity(n as usize + 1);
        arc_off.push(0u32);
        let mut acc = 0u32;
        for _ in 0..n {
            acc += r.u32()?;
            arc_off.push(acc);
        }
        let n_arcs = r.u32()? as usize;
        ensure!(acc as usize == n_arcs, "tiled: arc_off mismatch");
        let mut arcs = Vec::with_capacity(n_arcs);
        let mut last_edge = 0i32;
        for u in 0..n as usize {
            let cnt = (arc_off[u + 1] - arc_off[u]) as usize;
            for _ in 0..cnt {
                let f = r.u8()?;
                let (head_tile, head_local) = if f & 1 != 0 {
                    (r.u16_le()?, r.u32()? as u16)
                } else {
                    (id, (u as i32 + r.i32()?) as u16)
                };
                let head = make_global(head_tile, head_local);
                let state = if f & 2 != 0 { head } else { make_global(head_tile, r.u32()? as u16) };
                let edge = if f & 4 != 0 {
                    NO_EDGE
                } else if f & 8 != 0 {
                    let et = r.u16_le()?;
                    make_global(et, r.u32()? as u16)
                } else {
                    last_edge += r.i32()?;
                    make_global(id, last_edge as u16)
                };
                let len_m = if f & 128 != 0 { r.f32_le()? } else { r.u32()? as f32 * 0.1 };
                let cls = r.u8()?;
                let head_block = r.u8()?;
                let share = if f & 16 != 0 { 65535 } else { r.u16_le()? };
                let slope_idx = if f & 32 != 0 { r.u32()? as u16 } else { 0 };
                let rev = (f >> 6) & 1;
                arcs.push(TileArc { head, state, edge, len_m, cls, head_block, rev, pad: 0, share, slope_idx });
            }
        }
        let n_jun = r.u32()? as usize;
        let mut jun_of = vec![u16::MAX; n as usize];
        let mut jun_base = Vec::with_capacity(n_jun);
        let mut jun_off = Vec::with_capacity(n_jun);
        let mut jun_deg = Vec::with_capacity(n_jun);
        let mut jun_max = Vec::with_capacity(n_jun);
        let mut jun_cost = Vec::new();
        let mut next_state = n;
        let mut last_u = 0u32;
        for ji in 0..n_jun {
            last_u += r.u32()?;
            let deg = r.u8()?;
            let max = r.u8()?;
            let tri = (deg as usize) * (deg as usize - 1) / 2;
            let bytes = r.slice(tri)?;
            jun_of[last_u as usize] = ji as u16;
            jun_base.push(next_state);
            jun_off.push(jun_cost.len() as u32);
            jun_deg.push(deg);
            jun_max.push(max);
            jun_cost.extend_from_slice(bytes);
            next_state += deg as u16;
        }
        ensure!(next_state == ns, "tiled: state count mismatch");
        let n_home = r.u32()? as usize;
        let mut edge_ia = Vec::with_capacity(n_home);
        let mut edge_ib = Vec::with_capacity(n_home);
        let mut edge_fwd = Vec::with_capacity(n_home);
        let mut edge_back = Vec::with_capacity(n_home);
        let (mut last_ia, mut last_fwd, mut last_back) = (0i32, 0i32, 0i32);
        for _ in 0..n_home {
            let f = r.u8()?;
            last_ia += r.i32()?;
            let ia = last_ia as u16;
            let (ib_tile, ib_local) = if f & 1 != 0 {
                (r.u16_le()?, r.u32()? as u16)
            } else {
                (id, (last_ia + r.i32()?) as u16)
            };
            let fwd = if f & 2 != 0 {
                last_fwd = last_fwd.wrapping_add(r.i32()?);
                last_fwd as u32
            } else {
                NO_NODE
            };
            let back = if f & 4 != 0 {
                last_back = last_back.wrapping_add(r.i32()?);
                last_back as u32
            } else {
                NO_NODE
            };
            edge_ia.push(ia);
            edge_ib.push(make_global(ib_tile, ib_local));
            edge_fwd.push(fwd);
            edge_back.push(back);
        }
        let n_slopes = r.u32()? as usize;
        let mut slopes = Vec::with_capacity(n_slopes + 1);
        slopes.push(TileSlope::default());
        for _ in 0..n_slopes {
            slopes.push(TileSlope {
                time_dm: [r.u32()? as u16, r.u32()? as u16],
                effort_dm: [r.u32()? as u16, r.u32()? as u16],
                steep_dm: [r.u32()? as u16, r.u32()? as u16],
            });
        }
        let n_hours = r.u32()? as usize;
        let mut arc_hours = Vec::with_capacity(n_hours);
        let mut last_a = 0u32;
        for _ in 0..n_hours {
            last_a += r.u32()?;
            let h = r.u32()? as u16;
            arc_hours.push((last_a, h));
        }
        r.ensure_eof()?;
        Ok(WalkTile {
            id,
            n0,
            n,
            ns,
            lift_from,
            pos,
            orig,
            arc_off,
            arcs,
            jun_of,
            jun_base,
            jun_off,
            jun_deg,
            jun_max,
            jun_cost,
            edge_ia,
            edge_ib,
            edge_fwd,
            edge_back,
            slopes,
            arc_hours,
        })
    }
}

impl DetailTile {
    pub fn encode(&self) -> Vec<u8> {
        let dp = self.door_part();
        let mut w = BufW::new(self.edges.len() * 20 + dp.doors.buildings.len() * 32 + 256);
        let me = self.id;
        w.u16_le(me);
        w.u32(self.n_home_edges);
        let n_edges = self.edges.len();
        let n_extra = n_edges - self.n_home_edges as usize;
        w.u32(n_extra as u32);
        for &gid in &self.edge_ids[self.n_home_edges as usize..] {
            w.u32_le(gid);
        }
        // Names table.
        w.u32(self.names.len() as u32);
        for i in 0..self.names.len() {
            w.str(self.names.get(i).unwrap_or(""));
        }
        // Deduplicated local node positions (stored ONCE instead of ~6x across incident edges!).
        let mut n_local_nodes = 0usize;
        for e in &self.edges {
            if tile_id(e.a) == me {
                n_local_nodes = n_local_nodes.max(local_id(e.a) as usize + 1);
            }
            if tile_id(e.b) == me {
                n_local_nodes = n_local_nodes.max(local_id(e.b) as usize + 1);
            }
        }
        let mut node_pos: Vec<Option<LatLon>> = vec![None; n_local_nodes];
        let mut n_present = 0u32;
        for i in 0..n_edges {
            let e = &self.edges[i];
            let pts = self.edge_geom(i);
            if !pts.is_empty() {
                if tile_id(e.a) == me {
                    let slot = &mut node_pos[local_id(e.a) as usize];
                    if slot.is_none() {
                        *slot = Some(pts[0]);
                        n_present += 1;
                    }
                }
                if tile_id(e.b) == me {
                    let slot = &mut node_pos[local_id(e.b) as usize];
                    if slot.is_none() {
                        *slot = Some(pts[pts.len() - 1]);
                        n_present += 1;
                    }
                }
            }
        }
        w.u32(n_local_nodes as u32);
        w.u32(n_present);
        let (mut last_nu, mut nlat, mut nlon) = (0u32, 0i32, 0i32);
        for (u, p) in node_pos.iter().enumerate() {
            if let Some(p) = *p {
                w.u32((u as u32) - last_nu);
                last_nu = u as u32;
                w.i32(p.lat.wrapping_sub(nlat));
                w.i32(p.lon.wrapping_sub(nlon));
                (nlat, nlon) = (p.lat, p.lon);
            }
        }
        // Edges + deduplicated delta geometry (0 geometry bytes for straight 2-point local edges!).
        let (mut llat, mut llon) = (0i32, 0i32);
        let (mut last_way, mut last_a) = (0i32, 0i32);
        for i in 0..n_edges {
            let e = &self.edges[i];
            let pts = self.edge_geom(i);
            let a_ext = tile_id(e.a) != me;
            let b_ext = tile_id(e.b) != me;
            let has_name = e.name != 0;
            let has_flags = e.flags != 0;
            let has_lvl = e.level_a != LEVEL_NONE || e.level_b != LEVEL_NONE;
            let has_steps = e.steps != 0;
            let has_akm = self.edge_attr[i] != 0 || self.edge_kerb[i] != 0 || self.edge_mark[i] != 0;
            let not_two_pts = pts.len() != 2;
            let ef = u8::from(a_ext)
                | (u8::from(b_ext) << 1)
                | (u8::from(has_name) << 2)
                | (u8::from(has_flags) << 3)
                | (u8::from(has_lvl) << 4)
                | (u8::from(has_steps) << 5)
                | (u8::from(has_akm) << 6)
                | (u8::from(not_two_pts) << 7);
            w.u8(ef);
            let a_loc = local_id(e.a) as i32;
            if a_ext {
                w.u16_le(tile_id(e.a));
                w.u32(a_loc as u32);
            } else {
                w.i32(a_loc - last_a);
                last_a = a_loc;
            }
            let b_loc = local_id(e.b) as i32;
            if b_ext {
                w.u16_le(tile_id(e.b));
                w.u32(b_loc as u32);
            } else {
                w.i32(b_loc - last_a);
            }
            let reuse_a = !a_ext && !pts.is_empty() && node_pos[a_loc as usize] == Some(pts[0]);
            let reuse_b = !b_ext && pts.len() >= 2 && node_pos[b_loc as usize] == Some(pts[pts.len() - 1]);
            w.u8((e.kind as u8) | (u8::from(reuse_a) << 6) | (u8::from(reuse_b) << 7));
            w.u32(e.len_dm as u32);
            let way = self.edge_way[i] as i32;
            w.i32(way.wrapping_sub(last_way));
            last_way = way;
            if has_name {
                w.u32(e.name);
            }
            if has_flags {
                w.u32(e.flags as u32);
            }
            if has_lvl {
                w.u8(e.level_a as u8);
                w.u8(e.level_b as u8);
            }
            if has_steps {
                w.u8(e.steps);
            }
            if has_akm {
                w.u8(self.edge_attr[i]);
                w.u8(self.edge_kerb[i]);
                w.u8(self.edge_mark[i]);
            }
            if not_two_pts {
                w.u32(pts.len() as u32);
            }
            if !pts.is_empty() {
                if reuse_a {
                    (llat, llon) = (pts[0].lat, pts[0].lon);
                } else {
                    w.i32(pts[0].lat.wrapping_sub(llat));
                    w.i32(pts[0].lon.wrapping_sub(llon));
                    (llat, llon) = (pts[0].lat, pts[0].lon);
                }
                if pts.len() >= 2 {
                    for p in &pts[1..pts.len() - 1] {
                        w.i32(p.lat.wrapping_sub(llat));
                        w.i32(p.lon.wrapping_sub(llon));
                        (llat, llon) = (p.lat, p.lon);
                    }
                    let last_p = pts[pts.len() - 1];
                    if reuse_b {
                        (llat, llon) = (last_p.lat, last_p.lon);
                    } else {
                        w.i32(last_p.lat.wrapping_sub(llat));
                        w.i32(last_p.lon.wrapping_sub(llon));
                        (llat, llon) = (last_p.lat, last_p.lon);
                    }
                }
            }
        }
        // Long edge lengths.
        w.u32(self.long_dm.len() as u32);
        for &(i, dm) in &self.long_dm {
            w.u32(i);
            w.u32(dm);
        }
        // Slopes.
        w.u32(self.slopes.len() as u32);
        let mut last_si = 0u32;
        for &(i, sl) in &self.slopes {
            w.u32(i - last_si);
            last_si = i;
            w.u32(sl.up_dm as u32);
            w.u32(sl.down_dm as u32);
            w.u32(sl.time_dm[0] as u32);
            w.u32(sl.time_dm[1] as u32);
            w.u32(sl.effort_dm[0] as u32);
            w.u32(sl.effort_dm[1] as u32);
            w.u32(sl.steep_dm[0] as u32);
            w.u32(sl.steep_dm[1] as u32);
        }
        // Non-zero node flags.
        w.u32(self.node_flags.len() as u32);
        for &(n, f) in &self.node_flags {
            w.u32_le(n);
            w.u8(f);
        }
        // Doors / buildings / rails header + lazily-decoded tail section.
        let d = &dp.doors;
        w.u32(self.n_home_doors);
        w.u32(d.doors.len() as u32);
        w.u32(d.streets.len() as u32);
        for i in 0..d.streets.len() {
            w.str(d.streets.get(i).unwrap_or(""));
        }
        w.u32(d.buildings.len() as u32);
        let (mut blat, mut blon, mut last_bid) = (0i32, 0i32, 0i32);
        for b in 0..d.buildings.len() as u32 {
            let bid = dp.bldg_ids[b as usize] as i32;
            w.i32(bid.wrapping_sub(last_bid));
            last_bid = bid;
            let (origin, ring) = d.ring_slice(b);
            w.i32(origin.lat.wrapping_sub(blat));
            w.i32(origin.lon.wrapping_sub(blon));
            (blat, blon) = (origin.lat, origin.lon);
            w.u32(ring.len() as u32);
            let (mut ldy, mut ldx) = (0i16, 0i16);
            for &[dy, dx] in ring {
                w.i32(dy.wrapping_sub(ldy) as i32);
                w.i32(dx.wrapping_sub(ldx) as i32);
                (ldy, ldx) = (dy, dx);
            }
            let dr = d.doors_of(b);
            w.u32(dr.end - dr.start);
            for di in dr {
                let is_home = di < self.n_home_doors;
                if !is_home {
                    w.u32_le(dp.door_ids[di as usize]);
                }
                let door = &d.doors[di as usize];
                w.i32(door.pos.lat.wrapping_sub(origin.lat));
                w.i32(door.pos.lon.wrapping_sub(origin.lon));
                w.u8(d.door_flags[di as usize]);
                let lo = door.addr_off as usize;
                let hi = d.doors.get(di as usize + 1).map_or(d.addr.len(), |n| n.addr_off as usize);
                w.u32((hi - lo) as u32);
                w.bytes(&d.addr[lo..hi]);
                let att = d.attach_of(di);
                w.u32(att.len() as u32);
                for a in att {
                    let ext = tile_id(a.edge) != me;
                    w.u32(((local_id(a.edge) as u32) << 1) | u32::from(ext));
                    if ext {
                        w.u16_le(tile_id(a.edge));
                    }
                    w.u16_le(a.frac_q);
                    w.u32(a.dist_dm as u32);
                }
            }
        }
        w.u32(d.rails.len() as u32);
        let (mut rlat, mut rlon) = (0i32, 0i32);
        for seg in d.rails.iter() {
            for p in seg {
                w.i32(p.lat.wrapping_sub(rlat));
                w.i32(p.lon.wrapping_sub(rlon));
                (rlat, rlon) = (p.lat, p.lon);
            }
        }
        w.0
    }

    pub fn decode(data: &[u8]) -> Result<DetailTile> {
        let mut r = BufR::new(data);
        let id = r.u16_le()?;
        let n_home_edges = r.u32()?;
        let n_extra = r.u32()? as usize;
        let n_edges = n_home_edges as usize + n_extra;
        let mut edge_ids = Vec::with_capacity(n_edges);
        for i in 0..n_home_edges {
            edge_ids.push(make_global(id, i as u16));
        }
        let mut extra_edges = Vec::with_capacity(n_extra);
        for i in 0..n_extra {
            let gid = r.u32_le()?;
            edge_ids.push(gid);
            extra_edges.push((gid, n_home_edges + i as u32));
        }
        extra_edges.sort_unstable_by_key(|x| x.0);
        let n_names = r.u32()? as usize;
        let mut names = Strs::new();
        for _ in 0..n_names {
            names.push(r.str()?);
        }
        let n_local_nodes = r.u32()? as usize;
        let n_present = r.u32()? as usize;
        let mut node_pos = vec![LatLon::NONE; n_local_nodes];
        let (mut last_nu, mut nlat, mut nlon) = (0u32, 0i32, 0i32);
        for _ in 0..n_present {
            last_nu += r.u32()?;
            nlat = nlat.wrapping_add(r.i32()?);
            nlon = nlon.wrapping_add(r.i32()?);
            ensure!((last_nu as usize) < n_local_nodes, "tiled: node_pos out of range");
            node_pos[last_nu as usize] = LatLon { lat: nlat, lon: nlon };
        }
        let mut edges = Vec::with_capacity(n_edges);
        let mut edge_way = Vec::with_capacity(n_edges);
        let mut edge_attr = Vec::with_capacity(n_edges);
        let mut edge_kerb = Vec::with_capacity(n_edges);
        let mut edge_mark = Vec::with_capacity(n_edges);
        let mut geom_off = Vec::with_capacity(n_edges + 1);
        let mut geom = Vec::with_capacity(n_edges * 3);
        geom_off.push(0u32);
        let (mut llat, mut llon) = (0i32, 0i32);
        let (mut last_way, mut last_a) = (0i32, 0i32);
        for _ in 0..n_edges {
            let ef = r.u8()?;
            let (a_tile, a_loc) = if ef & 1 != 0 {
                (r.u16_le()?, r.u32()? as u16)
            } else {
                last_a += r.i32()?;
                (id, last_a as u16)
            };
            let a = make_global(a_tile, a_loc);
            let (b_tile, b_loc) = if ef & 2 != 0 {
                (r.u16_le()?, r.u32()? as u16)
            } else {
                (id, (last_a + r.i32()?) as u16)
            };
            let b = make_global(b_tile, b_loc);
            let kb = r.u8()?;
            let kind = EdgeKind::from_u8(kb & 0x3f);
            let reuse_a = kb & 0x40 != 0;
            let reuse_b = kb & 0x80 != 0;
            let len_dm = r.u32()? as u16;
            last_way = last_way.wrapping_add(r.i32()?);
            let name = if ef & 4 != 0 { r.u32()? } else { 0 };
            let flags = if ef & 8 != 0 { r.u32()? as u16 } else { 0 };
            let (level_a, level_b) = if ef & 16 != 0 {
                (r.u8()? as Level2, r.u8()? as Level2)
            } else {
                (LEVEL_NONE, LEVEL_NONE)
            };
            let steps = if ef & 32 != 0 { r.u8()? } else { 0 };
            let (attr, kerb, mark) = if ef & 64 != 0 { (r.u8()?, r.u8()?, r.u8()?) } else { (0, 0, 0) };
            let n_pts = if ef & 128 != 0 { r.u32()? as usize } else { 2 };
            let off = geom.len() as u32;
            if n_pts > 0 {
                if reuse_a {
                    let p = node_pos[a_loc as usize];
                    (llat, llon) = (p.lat, p.lon);
                    geom.push(p);
                } else {
                    llat = llat.wrapping_add(r.i32()?);
                    llon = llon.wrapping_add(r.i32()?);
                    geom.push(LatLon { lat: llat, lon: llon });
                }
                if n_pts >= 2 {
                    for _ in 1..n_pts - 1 {
                        llat = llat.wrapping_add(r.i32()?);
                        llon = llon.wrapping_add(r.i32()?);
                        geom.push(LatLon { lat: llat, lon: llon });
                    }
                    if reuse_b {
                        let p = node_pos[b_loc as usize];
                        (llat, llon) = (p.lat, p.lon);
                        geom.push(p);
                    } else {
                        llat = llat.wrapping_add(r.i32()?);
                        llon = llon.wrapping_add(r.i32()?);
                        geom.push(LatLon { lat: llat, lon: llon });
                    }
                }
            }
            geom_off.push(geom.len() as u32);
            edges.push(WalkEdge { a, b, geom_off: off, name, flags, len_dm, kind, level_a, level_b, steps });
            edge_way.push(last_way as u32);
            edge_attr.push(attr);
            edge_kerb.push(kerb);
            edge_mark.push(mark);
        }
        let n_long = r.u32()? as usize;
        let mut long_dm = Vec::with_capacity(n_long);
        for _ in 0..n_long {
            long_dm.push((r.u32()?, r.u32()?));
        }
        let n_slopes = r.u32()? as usize;
        let mut slopes = Vec::with_capacity(n_slopes);
        let mut last_si = 0u32;
        for _ in 0..n_slopes {
            last_si += r.u32()?;
            slopes.push((
                last_si,
                EdgeSlope {
                    up_dm: r.u32()? as u16,
                    down_dm: r.u32()? as u16,
                    time_dm: [r.u32()? as u16, r.u32()? as u16],
                    effort_dm: [r.u32()? as u16, r.u32()? as u16],
                    steep_dm: [r.u32()? as u16, r.u32()? as u16],
                },
            ));
        }
        let n_nflags = r.u32()? as usize;
        let mut node_flags = Vec::with_capacity(n_nflags);
        for _ in 0..n_nflags {
            node_flags.push((r.u32_le()?, r.u8()?));
        }
        let n_home_doors = r.u32()?;
        let n_total_doors = r.u32()?;
        let raw_doors: Box<[u8]> = data[r.at..].into();
        Ok(DetailTile {
            id,
            n_home_edges,
            edge_ids,
            extra_edges,
            edges,
            edge_way,
            edge_attr,
            edge_kerb,
            edge_mark,
            geom_off,
            geom,
            long_dm,
            slopes,
            node_flags,
            names,
            grid: std::sync::OnceLock::new(),
            n_home_doors,
            n_total_doors,
            raw_doors: Mutex::new(Some(raw_doors)),
            door_part: std::sync::OnceLock::new(),
        })
    }

    fn decode_door_part(id: u16, n_home_doors: u32, data: &[u8]) -> Result<DoorPart> {
        let mut r = BufR::new(data);
        let n_streets = r.u32()? as usize;
        let mut streets = Strs::new();
        for _ in 0..n_streets {
            streets.push(r.str()?);
        }
        let n_bld = r.u32()? as usize;
        let mut buildings = Vec::with_capacity(n_bld);
        let mut bldg_ids = Vec::with_capacity(n_bld);
        let mut ring = Vec::new();
        let mut doors_v = Vec::new();
        let mut door_flags = Vec::new();
        let mut door_ids = Vec::new();
        let mut addr = Vec::new();
        let mut attach = Vec::new();
        let (mut blat, mut blon, mut last_bid) = (0i32, 0i32, 0i32);
        for _ in 0..n_bld {
            last_bid = last_bid.wrapping_add(r.i32()?);
            bldg_ids.push(last_bid as u32);
            blat = blat.wrapping_add(r.i32()?);
            blon = blon.wrapping_add(r.i32()?);
            let origin = LatLon { lat: blat, lon: blon };
            buildings.push(DoorBuilding { origin, ring_off: ring.len() as u32, door_off: doors_v.len() as u32 });
            let rlen = r.u32()? as usize;
            ring.reserve(rlen);
            let (mut ldy, mut ldx) = (0i16, 0i16);
            for _ in 0..rlen {
                ldy = ldy.wrapping_add(r.i32()? as i16);
                ldx = ldx.wrapping_add(r.i32()? as i16);
                ring.push([ldy, ldx]);
            }
            let dlen = r.u32()? as usize;
            for _ in 0..dlen {
                let di = doors_v.len() as u32;
                let gid = if di < n_home_doors { make_global(id, di as u16) } else { r.u32_le()? };
                door_ids.push(gid);
                let pos = LatLon { lat: origin.lat.wrapping_add(r.i32()?), lon: origin.lon.wrapping_add(r.i32()?) };
                let flags = r.u8()?;
                let addr_off = addr.len() as u32;
                let alen = r.u32()? as usize;
                addr.extend_from_slice(r.slice(alen)?);
                let attach_off = attach.len() as u32;
                let natt = r.u32()? as usize;
                for _ in 0..natt {
                    let e_enc = r.u32()?;
                    let local_e = (e_enc >> 1) as u16;
                    let et = if e_enc & 1 != 0 { r.u16_le()? } else { id };
                    let frac_q = r.u16_le()?;
                    let dist_dm = r.u32()? as u16;
                    attach.push(DoorAttach { edge: make_global(et, local_e), frac_q, dist_dm });
                }
                doors_v.push(Door { pos, addr_off, attach_off });
                door_flags.push(flags);
            }
        }
        let n_rails = r.u32()? as usize;
        let mut rails = Vec::with_capacity(n_rails);
        let (mut rlat, mut rlon) = (0i32, 0i32);
        for _ in 0..n_rails {
            rlat = rlat.wrapping_add(r.i32()?);
            rlon = rlon.wrapping_add(r.i32()?);
            let p0 = LatLon { lat: rlat, lon: rlon };
            rlat = rlat.wrapping_add(r.i32()?);
            rlon = rlon.wrapping_add(r.i32()?);
            let p1 = LatLon { lat: rlat, lon: rlon };
            rails.push([p0, p1]);
        }
        r.ensure_eof()?;
        let doors = Doors {
            graph: 0,
            buildings: buildings.into(),
            ring: ring.into(),
            doors: doors_v.into(),
            door_flags: door_flags.into(),
            addr: addr.into(),
            streets,
            attach: attach.into(),
            rails: rails.into(),
        };
        Ok(DoorPart {
            doors,
            door_ids,
            bldg_ids,
            bldg_grid: std::sync::OnceLock::new(),
            rail_grid: std::sync::OnceLock::new(),
        })
    }
}

// ───────────────────────── tiled search (Dijkstra & A*) ─────────────────────────

struct TiledScratch {
    gen: u32,
    tile_base: Vec<(u32, u32)>,
    states: Vec<[u32; 8]>,
    heap: Heap,
    table: CostTable,
    table_for: Option<(WalkProfile, bool)>,
    closed: Arc<[bool]>,
    targets: Vec<[u32; 4]>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_WALK }>,
}

impl TiledScratch {
    fn new() -> Self {
        Self {
            gen: 0,
            tile_base: Vec::new(),
            states: Vec::new(),
            heap: Heap::default(),
            table: CostTable::new(),
            table_for: None,
            closed: Arc::from([]),
            targets: Vec::new(),
            kept: Default::default(),
        }
    }
    fn begin(&mut self, store: &TiledStore, profile: &WalkProfile, walked: bool) {
        let n_tiles = store.ground.index().len();
        if self.tile_base.len() < n_tiles {
            self.tile_base.resize(n_tiles, (0, 0));
        }
        if self.gen >= u32::MAX - 2 {
            self.tile_base.fill((0, 0));
            self.gen = 0;
        }
        self.gen += 1;
        self.states.clear();
        if self.states.capacity() > 65_536 {
            self.states.shrink_to(32_768);
        }
        self.heap.clear();
        let key = WalkProfile { at: None, ..*profile };
        if self.table_for != Some((key, walked)) {
            self.table.fill_mode(profile, walked);
            self.table_for = Some((key, walked));
        }
        self.table.set_time(profile.at);
        self.closed = store.closed_mask(profile.at).1;
        self.kept.set(self.states.capacity() * 32 + self.tile_base.capacity() * 8);
    }
    #[inline]
    fn base_of(&mut self, tid: u16, ns: u16) -> usize {
        let slot = &mut self.tile_base[tid as usize];
        if slot.0 == self.gen {
            return slot.1 as usize;
        }
        let base = self.states.len() as u32;
        self.states.resize(self.states.len() + ns as usize, [0u32; 8]);
        *slot = (self.gen, base);
        base as usize
    }
    #[inline]
    fn get_if_alloc(&self, tid: u16, local_s: u16) -> Option<[u32; 8]> {
        let (g, base) = self.tile_base[tid as usize];
        (g == self.gen).then(|| self.states[base as usize + local_s as usize])
    }
    #[inline]
    fn state_mut(&mut self, tid: u16, local_s: u16, ns: u16) -> &mut [u32; 8] {
        let base = self.base_of(tid, ns);
        &mut self.states[base + local_s as usize]
    }
}

static TILED_SCRATCH: kante_core::pool::Pool<TiledScratch> = kante_core::pool::Pool::new(TiledScratch::new);

#[inline]
fn arc_is_closed(t: &CostTable, closed: &[bool], tile: &WalkTile, arc_idx: u32, a: &TileArc) -> bool {
    if t.walked || t.at.is_none() || a.head_block & ARC_HOURS == 0 || closed.is_empty() {
        return false;
    }
    tile.hour_of_arc(arc_idx).is_some_and(|h| closed.get(h as usize).copied().unwrap_or(false))
}

#[inline]
fn tile_slope_costs(t: &CostTable, tile: &WalkTile, a: &TileArc) -> (f32, f32) {
    if a.head_block & ARC_SLOPED == 0 || a.slope_idx == 0 {
        return (0.0, 0.0);
    }
    let s = &tile.slopes[a.slope_idx as usize];
    let i = (a.rev as usize) ^ t.slope_dir;
    let tm = s.time_dm[i] as f32;
    (tm * t.k_slope[0] + s.effort_dm[i] as f32 * t.k_slope[1] + s.steep_dm[i] as f32 * t.k_slope[2], tm * 0.1)
}

#[inline]
fn tile_arc_cost(t: &CostTable, closed: &[bool], tile: &WalkTile, arc_idx: u32, a: &TileArc, scale: f32) -> (f32, f32, f32) {
    let c = a.cls as usize;
    if !t.usable[c] || a.head_block & t.dir_mask != 0 {
        return (f32::INFINITY, 0.0, 0.0);
    }
    let gm = t.gen_m[(((a.head_block >> 3) & 7) as usize) << 8 | c]
        * if arc_is_closed(t, closed, tile, arc_idx, a) { crate::net::CLOSED_MULT } else { 1.0 };
    let (l, sh, (sg, sv)) = (a.len_m * scale, a.share as f32 * scale, tile_slope_costs(t, tile, a));
    (l * gm + sh * t.gen_c[c] + scale * sg, l * t.var_m[c] + scale * sv, l * t.fix_m[c] + sh * t.fix_c[c])
}

#[inline(always)]
#[allow(clippy::too_many_arguments)]
fn tile_step_arc(
    t: &CostTable,
    closed: &[bool],
    tile: &WalkTile,
    row: Option<JunRow>,
    i: usize,
    arc_idx: u32,
    a: &TileArc,
    d: f32,
    turn: f32,
) -> Option<(f32, f32, f32)> {
    if a.head_block & t.head_mask != 0 {
        return None;
    }
    let tc = row.map_or(Some(0.0), |row| t.trans(tile.jun_units(row, i)))?;
    let c = a.cls as usize;
    let gm = t.gen_m[(((a.head_block >> 3) & 7) as usize) << 8 | c]
        * if arc_is_closed(t, closed, tile, arc_idx, a) { crate::net::CLOSED_MULT } else { 1.0 };
    let (sh, (sg, sv_s)) = (a.share as f32, tile_slope_costs(t, tile, a));
    let nd = d + tc + a.len_m * gm + sh * t.gen_c[c] + sg + turn;
    (!nd.is_nan()).then_some((nd, a.len_m * t.var_m[c] + sv_s, a.len_m * t.fix_m[c] + sh * t.fix_c[c]))
}

#[inline]
fn tile_through(t: &CostTable, a: &TileArc) -> bool {
    t.usable[a.cls as usize] && a.head_block & t.head_mask == 0
}

#[inline]
fn tile_search_bound(froms: &[(Snap, f32, f32)], profile: &WalkProfile, max_time_s: f32, walked: bool) -> f32 {
    let speed = profile.speed_mps.max(0.05);
    max_time_s * if walked { 1.0 } else { bound_slack(profile) }
        + if walked { 0.0 } else { TRANS_SLACK_S }
        + froms.iter().map(|f| f.1 / speed + f.2).fold(0.0, f32::max)
}

#[inline]
fn get_edge_endpoints<'a>(
    tiles: &'a [Option<LazyTile<WalkTile>>],
    ground: &Ground,
    edge: u32,
    want: bool,
) -> Option<(&'a WalkTile, u16, u32, u32, Option<(&'a WalkTile, u32)>, bool)> {
    if edge == NO_EDGE || edge == u32::MAX {
        return None;
    }
    let ta = tile_id(edge);
    let le = local_id(edge) as usize;
    let Some(tile_a) = walk_at(tiles, ta) else {
        if want {
            ground.want_walk(ta);
        }
        return None;
    };
    ground.touch_walk(ta);
    if le >= tile_a.edge_ia.len() {
        return None;
    }
    let ia_local = tile_a.edge_ia[le];
    let ib = tile_a.edge_ib[le];
    let fwd = tile_a.edge_fwd[le];
    let back_idx = tile_a.edge_back[le];
    let mut missing_b = false;
    let back = if back_idx == NO_NODE {
        None
    } else {
        let tb = tile_id(ib);
        match walk_at(tiles, tb) {
            Some(tile_b) => {
                ground.touch_walk(tb);
                Some((tile_b, back_idx))
            }
            None => {
                if want {
                    ground.want_walk(tb);
                }
                missing_b = true;
                None
            }
        }
    };
    Some((tile_a, ia_local, ib, fwd, back, missing_b))
}

#[allow(clippy::too_many_arguments)]
fn tile_seed(
    tiles: &[Option<LazyTile<WalkTile>>],
    ground: &Ground,
    s: &mut TiledScratch,
    from: &Snap,
    h: impl Fn(&WalkTile, u16) -> f32,
    h_slot: impl Fn(f32) -> u32,
    turn: impl Fn(bool) -> f32,
    gen0: f32,
    var0: f32,
    tag: u32,
) -> bool {
    let Some((tile_a, _, _, fwd, back, _)) = get_edge_endpoints(tiles, ground, from.edge, true) else { return false };
    let f = from.frac.clamp(0.0, 1.0);
    let mut any = false;
    let candidates: [(Option<(&WalkTile, u32)>, f32, u32); 2] = [
        ((fwd != NO_NODE).then_some((tile_a, fwd)), 1.0 - f, SEED_FWD),
        (back, f, SEED_BACK),
    ];
    for (cand, scale, mark) in candidates {
        let Some((src_tile, arc_idx)) = cand else { continue };
        let a = &src_tile.arcs[arc_idx as usize];
        if !tile_through(&s.table, a) {
            continue;
        }
        let ht = tile_id(a.head);
        let Some(head_tile) = walk_at(tiles, ht) else {
            ground.want_walk(ht);
            continue;
        };
        ground.touch_walk(ht);
        let (gc, var, fix) = tile_arc_cost(&s.table, &s.closed, src_tile, arc_idx, a, scale);
        if !gc.is_finite() {
            continue;
        }
        let (gc, var) = (gc + gen0 + turn(mark == SEED_FWD), var + var0);
        let hs = local_id(a.state);
        let hn = local_id(a.head);
        let gen = s.gen;
        let st = s.state_mut(ht, hs, head_tile.ns);
        if st[S_STAMP] != gen || gc < f32::from_bits(st[S_DIST]) {
            let hv = h(head_tile, hn);
            (st[S_STAMP], st[S_DIST], st[S_VAR], st[S_FIX], st[S_PARC], st[S_PNODE], st[S_H]) =
                (gen, gc.to_bits(), var.to_bits(), fix.to_bits(), tag, mark, h_slot(hv));
            if hs >= head_tile.n {
                st[S_MARK] = a.head;
            }
            s.heap.push(gc + hv, a.state);
            any = true;
        }
    }
    any
}

pub(crate) fn many_to_many_mode(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    many_to_many_inner(store, froms, targets, profile, max_time_s, walked, false)
}

/// Opportunistic exact multi-target Dijkstra strictly inside already-loaded `WalkTile`s.
/// Never calls `ground.want_walk`; tracks the minimum frontier cost `d_miss` touching any unloaded tile
/// and returns ONLY targets mathematically proven exact (`gen_cost < d_miss`).
pub(crate) fn many_to_many_raw_loaded(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    many_to_many_inner(store, froms, targets, profile, max_time_s, false, true)
}

fn many_to_many_inner(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
    loaded_only: bool,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    let mut out = vec![None; targets.len()];
    if targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 || froms.len() >= MAX_SOURCES {
        return out;
    }
    let tiles_guard = store.walk_tiles.read().unwrap();
    let tiles: &[Option<LazyTile<WalkTile>>] = &tiles_guard;
    let ground = &*store.ground;
    TILED_SCRATCH.with(|s| {
        s.begin(store, profile, walked);
        let (speed, gen, mut any) = (profile.speed_mps.max(0.05), s.gen, false);
        for (i, (f, var0, pen)) in froms.iter().enumerate() {
            any |= tile_seed(
                tiles,
                ground,
                s,
                f,
                |_, _| 0.0,
                |_| i as u32,
                |_| 0.0,
                var0 / speed + pen,
                *var0,
                NO_NODE - i as u32,
            );
        }
        if !any {
            return;
        }
        let (bound, mut tends, mut remaining) =
            (tile_search_bound(froms, profile, max_time_s, walked), std::mem::take(&mut s.targets), 0u32);
        tends.clear();
        for tg in targets {
            let mut te = [NO_NODE; 4]; // [ia_global, ib_global, fwd_idx, back_idx]
            if tg.edge == NO_EDGE || tg.edge == u32::MAX {
                tends.push(te);
                continue;
            }
            if let Some((tile_a, ia_local, ib, fwd, back, missing_b)) =
                get_edge_endpoints(tiles, ground, tg.edge, false)
            {
                let ia = make_global(tile_a.id, ia_local);
                te[0] = ia;
                te[1] = ib;
                if fwd != NO_NODE {
                    let a = &tile_a.arcs[fwd as usize];
                    if s.table.usable[a.cls as usize] && a.head_block & s.table.dir_mask == 0 {
                        te[2] = fwd;
                        let st = s.state_mut(tile_a.id, ia_local, tile_a.ns);
                        if st[S_MARK] != gen {
                            st[S_MARK] = gen;
                            remaining += 1;
                        }
                    }
                }
                if let Some((tile_b, back_idx)) = back {
                    let a = &tile_b.arcs[back_idx as usize];
                    if s.table.usable[a.cls as usize] && a.head_block & s.table.dir_mask == 0 {
                        te[3] = back_idx;
                        let st = s.state_mut(tile_b.id, local_id(ib), tile_b.ns);
                        if st[S_MARK] != gen {
                            st[S_MARK] = gen;
                            remaining += 1;
                        }
                    }
                } else if missing_b {
                    remaining += 1;
                }
            } else {
                // Target tile is not loaded yet: prevent early exit so Dijkstra discovers reachable unloaded tiles.
                remaining += 1;
            }
            tends.push(te);
        }
        let mut deadline = f32::NEG_INFINITY;
        let mut d_miss = f32::INFINITY;
        while let Some((d, u_state)) = s.heap.pop() {
            let ut = tile_id(u_state);
            let us = local_id(u_state);
            let Some(tile) = walk_at(tiles, ut) else { continue };
            let base = s.tile_base[ut as usize].1 as usize;
            let su = s.states[base + us as usize];
            if d > f32::from_bits(su[S_DIST]) {
                continue;
            }
            if d > bound || d >= d_miss || (remaining == 0 && d > deadline) {
                break;
            }
            let vn = if us < tile.n { us } else { local_id(su[S_MARK]) };
            if s.states[base + vn as usize][S_MARK] == gen && (us >= tile.n || us == vn) {
                s.states[base + vn as usize][S_MARK] = 0;
                remaining -= 1;
                let j = tile.jun_of[vn as usize];
                let sl = if j == u16::MAX {
                    0.0
                } else if tile.jun_max[j as usize] == TRANS_BLOCKED {
                    f32::INFINITY
                } else {
                    tile.jun_max[j as usize] as f32 * TRANS_UNIT_S
                };
                deadline = deadline.max(d + sl);
            }
            // Junction dominance check.
            let j = tile.jun_of[vn as usize];
            if j != u16::MAX {
                let b = &mut s.states[base + vn as usize];
                if b[S_PARC] != gen {
                    (b[S_PARC], b[S_PNODE]) = (gen, d.to_bits());
                } else if tile.jun_max[j as usize] != TRANS_BLOCKED
                    && d > f32::from_bits(b[S_PNODE]) + tile.jun_max[j as usize] as f32 * TRANS_UNIT_S
                {
                    continue;
                }
            }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            let row = if us >= tile.n { tile.jun_row(vn, us) } else { None };
            let out_r = tile.out(vn);
            let out_start = out_r.start;
            for (i, a) in tile.arcs[out_r].iter().enumerate() {
                let Some((nd, dvar, dfix)) =
                    tile_step_arc(&s.table, &s.closed, tile, row, i, (out_start + i) as u32, a, d, 0.0)
                else {
                    continue;
                };
                if nd > bound {
                    continue;
                }
                let (nvar, nfix) = (var + dvar, fix + dfix);
                if walk_secs(nvar, nfix, speed) > max_time_s {
                    continue;
                }
                let ht = tile_id(a.head);
                let head_tile = if ht == ut {
                    tile
                } else {
                    match walk_at(tiles, ht) {
                        Some(t2) => {
                            ground.touch_walk(ht);
                            t2
                        }
                        None => {
                            if loaded_only {
                                if nd < d_miss {
                                    d_miss = nd;
                                }
                            } else {
                                ground.want_walk(ht);
                            }
                            continue;
                        }
                    }
                };
                let hs = local_id(a.state);
                let sv = s.state_mut(ht, hs, head_tile.ns);
                if sv[S_STAMP] != gen || nd < f32::from_bits(sv[S_DIST]) {
                    (sv[S_STAMP], sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_H]) =
                        (gen, nd.to_bits(), nvar.to_bits(), nfix.to_bits(), su[S_H]);
                    if hs >= head_tile.n {
                        sv[S_MARK] = a.head;
                    }
                    s.heap.push(nd, a.state);
                }
            }
        }
        // Extract target costs.
        for (i, (tg, &[ia, ib, fwd, back])) in targets.iter().zip(&tends).enumerate() {
            if ia == NO_NODE {
                continue;
            }
            let (ft, mut best) = (tg.frac.clamp(0.0, 1.0), (f32::INFINITY, 0f32, 0f32, 0usize));
            for (arc_idx, node_g, scale) in [(fwd, ia, ft), (back, ib, 1.0 - ft)] {
                if arc_idx == NO_NODE {
                    continue;
                }
                let nt = tile_id(node_g);
                let nl = local_id(node_g);
                let Some(ntile) = walk_at(tiles, nt) else { continue };
                let (gc, var, fix) = tile_arc_cost(&s.table, &s.closed, ntile, arc_idx, &ntile.arcs[arc_idx as usize], scale);
                if !gc.is_finite() {
                    continue;
                }
                let slot = arc_idx as usize - ntile.out(nl).start;
                for st_local in ntile.states_of(nl) {
                    let Some(sn) = s.get_if_alloc(nt, st_local) else { continue };
                    let d = f32::from_bits(sn[S_DIST]);
                    if sn[S_STAMP] != gen || d > bound {
                        continue;
                    }
                    let tc = if st_local < ntile.n {
                        Some(0.0)
                    } else {
                        ntile.jun_row(nl, st_local).and_then(|row| s.table.trans(ntile.jun_units(row, slot)))
                    };
                    let Some(tc) = tc else { continue };
                    if d + tc + gc < best.0 {
                        best = (
                            d + tc + gc,
                            f32::from_bits(sn[S_VAR]) + var,
                            f32::from_bits(sn[S_FIX]) + fix,
                            sn[S_H] as usize,
                        );
                    }
                }
            }
            // Same-edge direct walk.
            for (k, (from, var0, pen)) in froms.iter().enumerate() {
                if from.edge == tg.edge {
                    let (fs, ft) = (from.frac.clamp(0.0, 1.0), tg.frac.clamp(0.0, 1.0));
                    let (arc_opt, scale) = if ft >= fs {
                        ((fwd != NO_NODE).then_some((tile_id(ia), fwd)), ft - fs)
                    } else {
                        ((back != NO_NODE).then_some((tile_id(ib), back)), fs - ft)
                    };
                    if let Some((at, aidx)) = arc_opt {
                        if let Some(atile) = walk_at(tiles, at) {
                            let (gc, var, fix) = tile_arc_cost(&s.table, &s.closed, atile, aidx, &atile.arcs[aidx as usize], scale);
                            if gc + var0 / speed + pen < best.0 {
                                best = (gc + var0 / speed + pen, var + var0, fix, k);
                            }
                        }
                    }
                }
            }
            if best.0.is_finite() && (!loaded_only || best.0 < d_miss) {
                out[i] = Some((best.3, WalkCost { var_m: best.1, fix_s: best.2 }, best.0));
            }
        }
        s.targets = tends;
    });
    out
}

/// Goal-directed A* single-target exact cost (supports `profile.backwards`), returning the exact same
/// `(source_idx, WalkCost, gen_score)` as `many_to_many_mode(store, froms, &[target], profile, max_time_s, walked)[0]`,
/// touching only `WalkTile`s along the corridor to `target` (zero `DetailTile`s).
pub(crate) fn shortest_cost_one(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    target: &Snap,
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
) -> Option<(usize, WalkCost, f32)> {
    if froms.is_empty()
        || max_time_s.is_nan()
        || max_time_s < 0.0
        || froms.len() >= MAX_SOURCES
        || target.edge == NO_EDGE
        || target.edge == u32::MAX
    {
        return None;
    }
    let tiles_guard = store.walk_tiles.read().unwrap();
    let tiles: &[Option<LazyTile<WalkTile>>] = &tiles_guard;
    let ground = &*store.ground;
    TILED_SCRATCH.with(|s| {
        s.begin(store, profile, walked);
        let (speed, gen) = (profile.speed_mps.max(0.05), s.gen);
        let bound = tile_search_bound(froms, profile, max_time_s, walked);

        // Admissible A* heuristic toward `target.pos` (matches `route_between`).
        let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let rate = if walked || !rules::is_on(rules::FAVOURED) {
            plain
        } else {
            plain * rules::favoured_mult()
        };
        let slack = store.lifts.0 + 1.0;
        let (rate_l, save) = if profile.lifts {
            (rate.min(LIFT_S / slack), store.lifts.1.iter().map(|r| (rate * r - LIFT_S).max(0.0)).sum::<f32>())
        } else {
            (rate, 0.0)
        };
        let m = LocalFrame::new(target.pos);
        let (kx, ky) = (m.kx as f32, m.ky as f32);
        let h = |tile: &WalkTile, local_node: u16| -> f32 {
            let p = tile.node_pos(local_node);
            let d = (((p.lon - target.pos.lon) as f32 * kx).powi(2) + ((p.lat - target.pos.lat) as f32 * ky).powi(2)).sqrt();
            let d = if local_node >= tile.lift_from { (d - slack).max(0.0) } else { d };
            (rate_l * d).max(rate * d - save)
        };

        // Register target finishes (`want = true`: we explicitly want to verify this stop).
        let Some((tile_a, ia_local, ib, fwd, back, _)) = get_edge_endpoints(tiles, ground, target.edge, true) else {
            return None;
        };
        let ft = target.frac.clamp(0.0, 1.0);
        let mut fins: [(u32, usize, f32, f32, f32); 2] = [(NO_NODE, 0, 0.0, 0.0, 0.0); 2];
        let mut n_fins = 0usize;
        let cands: [(Option<(&WalkTile, u32)>, u32, f32); 2] = [
            ((fwd != NO_NODE).then_some((tile_a, fwd)), make_global(tile_a.id, ia_local), ft),
            (back, ib, 1.0 - ft),
        ];
        for (cand, node_g, scale) in cands {
            let Some((ntile, arc_idx)) = cand else { continue };
            let a = &ntile.arcs[arc_idx as usize];
            if !s.table.usable[a.cls as usize] || a.head_block & s.table.dir_mask != 0 {
                continue;
            }
            let (gc, var, fix) = tile_arc_cost(&s.table, &s.closed, ntile, arc_idx, a, scale);
            if !gc.is_finite() {
                continue;
            }
            let nl = local_id(node_g);
            let slot = arc_idx as usize - ntile.out(nl).start;
            fins[n_fins] = (node_g, slot, gc, var, fix);
            n_fins += 1;
        }
        let key_bound = bound + fins[..n_fins].iter().map(|f| f.2).fold(0.0f32, f32::max) + TRANS_SLACK_S;

        // Same-edge direct walk.
        let mut best = (f32::INFINITY, 0f32, 0f32, 0usize);
        for (k, (from, var0, pen)) in froms.iter().enumerate() {
            if from.edge == target.edge {
                let fs = from.frac.clamp(0.0, 1.0);
                let (cand, scale) = if ft >= fs {
                    ((fwd != NO_NODE).then_some((tile_a, fwd)), ft - fs)
                } else {
                    (back, fs - ft)
                };
                if let Some((atile, aidx)) = cand {
                    let (gc, var, fix) =
                        tile_arc_cost(&s.table, &s.closed, atile, aidx, &atile.arcs[aidx as usize], scale);
                    let tot = gc + var0 / speed + pen;
                    if tot < best.0 {
                        best = (tot, var + var0, fix, k);
                    }
                }
            }
        }
        if n_fins == 0 {
            return best.0.is_finite().then_some((best.3, WalkCost { var_m: best.1, fix_s: best.2 }, best.0));
        }

        let mut any = false;
        for (i, (f, var0, pen)) in froms.iter().enumerate() {
            any |= tile_seed(
                tiles,
                ground,
                s,
                f,
                &h,
                f32::to_bits,
                |_| 0.0,
                var0 / speed + pen,
                *var0,
                i as u32,
            );
        }
        if !any {
            return best.0.is_finite().then_some((best.3, WalkCost { var_m: best.1, fix_s: best.2 }, best.0));
        }

        while let Some((key, u_state)) = s.heap.pop() {
            if key >= best.0 || key > key_bound {
                break;
            }
            let (ut, us) = (tile_id(u_state), local_id(u_state));
            let Some(su) = s.get_if_alloc(ut, us) else { continue };
            let d = f32::from_bits(su[S_DIST]);
            if d > bound || key > d + f32::from_bits(su[S_H]) {
                continue;
            }
            let Some(tile) = walk_at(tiles, ut) else { continue };
            let vn = if us < tile.n { us } else { local_id(su[S_MARK]) };
            let v_global = make_global(ut, vn);
            let row = if us >= tile.n { tile.jun_row(vn, us) } else { None };
            let (var, fix, src_idx) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]), su[S_PARC] as usize);

            // Check target finishes at `v_global` (at most 2 endpoints).
            if v_global == fins[0].0 || (n_fins == 2 && v_global == fins[1].0) {
                for &(node_g, slot, gc, var_f, fix_f) in &fins[..n_fins] {
                    if node_g == v_global {
                        let tc = match row {
                            None => Some(0.0),
                            Some(r) => s.table.trans(tile.jun_units(r, slot)),
                        };
                        if let Some(tc) = tc {
                            let tot = d + tc + gc;
                            if tot < best.0 {
                                best = (tot, var + var_f, fix + fix_f, src_idx);
                            }
                        }
                    }
                }
            }
            // Junction dominance pruning: uses `S_MARK` (stamp) and `S_PNODE` (best_d) on node state `vn < tile.n`,
            // completely disjoint from `S_PARC` (`src_idx`) and from junction-state `S_MARK` (`us >= tile.n`).
            let j = tile.jun_of[vn as usize];
            if j != u16::MAX {
                let b = s.state_mut(ut, vn, tile.ns);
                if b[S_MARK] != gen {
                    (b[S_MARK], b[S_PNODE]) = (gen, d.to_bits());
                } else if tile.jun_max[j as usize] != TRANS_BLOCKED
                    && d > f32::from_bits(b[S_PNODE]) + tile.jun_max[j as usize] as f32 * TRANS_UNIT_S
                {
                    continue;
                }
            }
            let out_r = tile.out(vn);
            let out_start = out_r.start;
            for (i, a) in tile.arcs[out_r].iter().enumerate() {
                let Some((nd, dvar, dfix)) =
                    tile_step_arc(&s.table, &s.closed, tile, row, i, (out_start + i) as u32, a, d, 0.0)
                else {
                    continue;
                };
                if nd > bound || nd >= best.0 {
                    continue;
                }
                let (nvar, nfix) = (var + dvar, fix + dfix);
                if walk_secs(nvar, nfix, speed) > max_time_s {
                    continue;
                }
                let ht = tile_id(a.head);
                let head_tile = if ht == ut {
                    tile
                } else {
                    match walk_at(tiles, ht) {
                        Some(t2) => {
                            ground.touch_walk(ht);
                            t2
                        }
                        None => {
                            ground.want_walk(ht);
                            continue;
                        }
                    }
                };
                let hs = local_id(a.state);
                let hn = local_id(a.head);
                let sv = s.state_mut(ht, hs, head_tile.ns);
                let fresh = sv[S_STAMP] != gen;
                if fresh || nd < f32::from_bits(sv[S_DIST]) {
                    let hv = if fresh {
                        let hv = h(head_tile, hn);
                        (sv[S_STAMP], sv[S_H]) = (gen, hv.to_bits());
                        hv
                    } else {
                        f32::from_bits(sv[S_H])
                    };
                    (sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_PARC]) =
                        (nd.to_bits(), nvar.to_bits(), nfix.to_bits(), src_idx as u32);
                    if hs >= head_tile.n {
                        sv[S_MARK] = a.head;
                    }
                    if nd + hv < best.0 && nd + hv <= key_bound {
                        s.heap.push(nd + hv, a.state);
                    }
                }
            }
        }
        best.0.is_finite().then_some((best.3, WalkCost { var_m: best.1, fix_s: best.2 }, best.0))
    })
}

/// Goal-directed cluster A* for multiple nearby targets (e.g. all platforms of one station).
/// Uses the mathematically admissible triangle-inequality heuristic `max(0, dist(u, center) - cluster_r)`
/// so search stays strictly inside the corridor from `froms` to the station and settles every platform
/// in one pass (instead of N separate A* searches or an undirected 360° Dijkstra).
pub(crate) fn shortest_cost_many(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
    walked: bool,
) -> Vec<Option<(usize, WalkCost, f32)>> {
    let mut out = vec![None; targets.len()];
    if targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 || froms.len() >= MAX_SOURCES {
        return out;
    }
    if targets.len() == 1 {
        out[0] = shortest_cost_one(store, froms, &targets[0], profile, max_time_s, walked);
        return out;
    }
    let tiles_guard = store.walk_tiles.read().unwrap();
    let tiles: &[Option<LazyTile<WalkTile>>] = &tiles_guard;
    let ground = &*store.ground;
    TILED_SCRATCH.with(|s| {
        s.begin(store, profile, walked);
        let (speed, gen) = (profile.speed_mps.max(0.05), s.gen);
        let bound = tile_search_bound(froms, profile, max_time_s, walked);

        // Compute target cluster centroid and bounding radius.
        let (mut sum_lat, mut sum_lon) = (0i64, 0i64);
        for tg in targets {
            sum_lat += tg.pos.lat as i64;
            sum_lon += tg.pos.lon as i64;
        }
        let center = LatLon {
            lat: (sum_lat / targets.len() as i64) as i32,
            lon: (sum_lon / targets.len() as i64) as i32,
        };
        let cluster_r = targets.iter().map(|tg| center.dist_m(&tg.pos)).fold(0.0f32, f32::max);

        // Admissible A* heuristic toward any target in the cluster.
        let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let rate = if walked || !rules::is_on(rules::FAVOURED) {
            plain
        } else {
            plain * rules::favoured_mult()
        };
        let slack = store.lifts.0 + 1.0;
        let (rate_l, save) = if profile.lifts {
            (rate.min(LIFT_S / slack), store.lifts.1.iter().map(|r| (rate * r - LIFT_S).max(0.0)).sum::<f32>())
        } else {
            (rate, 0.0)
        };
        let m = LocalFrame::new(center);
        let (kx, ky) = (m.kx as f32, m.ky as f32);
        let h = |tile: &WalkTile, local_node: u16| -> f32 {
            let p = tile.node_pos(local_node);
            let d0 = (((p.lon - center.lon) as f32 * kx).powi(2) + ((p.lat - center.lat) as f32 * ky).powi(2)).sqrt();
            let d = (d0 - cluster_r).max(0.0);
            let d = if local_node >= tile.lift_from { (d - slack).max(0.0) } else { d };
            (rate_l * d).max(rate * d - save)
        };

        // Register all target finishes (marking all missing target tiles in one round).
        let mut best = vec![(f32::INFINITY, 0f32, 0f32, 0usize); targets.len()];
        let mut fins: Vec<(u32, usize, usize, f32, f32, f32)> = Vec::with_capacity(targets.len() * 2);
        let mut fin_tiles_bloom = 0u64;
        let mut max_fin_gc = 0.0f32;
        let mut has_fin = vec![false; targets.len()];

        for (ti, target) in targets.iter().enumerate() {
            if target.edge == NO_EDGE || target.edge == u32::MAX {
                continue;
            }
            let Some((tile_a, ia_local, ib, fwd, back, _)) = get_edge_endpoints(tiles, ground, target.edge, true)
            else {
                continue;
            };
            let ft = target.frac.clamp(0.0, 1.0);
            let cands: [(Option<(&WalkTile, u32)>, u32, f32); 2] = [
                ((fwd != NO_NODE).then_some((tile_a, fwd)), make_global(tile_a.id, ia_local), ft),
                (back, ib, 1.0 - ft),
            ];
            for (cand, node_g, scale) in cands {
                let Some((ntile, arc_idx)) = cand else { continue };
                let a = &ntile.arcs[arc_idx as usize];
                if !s.table.usable[a.cls as usize] || a.head_block & s.table.dir_mask != 0 {
                    continue;
                }
                let (gc, var, fix) = tile_arc_cost(&s.table, &s.closed, ntile, arc_idx, a, scale);
                if !gc.is_finite() {
                    continue;
                }
                let nl = local_id(node_g);
                let slot = arc_idx as usize - ntile.out(nl).start;
                fins.push((node_g, slot, ti, gc, var, fix));
                fin_tiles_bloom |= 1u64 << (tile_id(node_g) & 63);
                max_fin_gc = max_fin_gc.max(gc);
                has_fin[ti] = true;
            }
            // Same-edge direct walks.
            for (k, (from, var0, pen)) in froms.iter().enumerate() {
                if from.edge == target.edge {
                    let fs = from.frac.clamp(0.0, 1.0);
                    let (cand, scale) = if ft >= fs {
                        ((fwd != NO_NODE).then_some((tile_a, fwd)), ft - fs)
                    } else {
                        (back, fs - ft)
                    };
                    if let Some((atile, aidx)) = cand {
                        let (gc, var, fix) =
                            tile_arc_cost(&s.table, &s.closed, atile, aidx, &atile.arcs[aidx as usize], scale);
                        let tot = gc + var0 / speed + pen;
                        if tot < best[ti].0 {
                            best[ti] = (tot, var + var0, fix, k);
                        }
                    }
                }
            }
        }
        if fins.is_empty() {
            for (ti, b) in best.into_iter().enumerate() {
                if b.0.is_finite() {
                    out[ti] = Some((b.3, WalkCost { var_m: b.1, fix_s: b.2 }, b.0));
                }
            }
            return;
        }
        fins.sort_unstable_by_key(|f| f.0);
        let key_bound = bound + max_fin_gc + TRANS_SLACK_S;
        let mut remaining_inf = (0..targets.len()).filter(|&i| has_fin[i] && !best[i].0.is_finite()).count();
        let mut worst_best = if remaining_inf == 0 {
            best.iter().enumerate().filter(|&(i, _)| has_fin[i]).map(|(_, b)| b.0).fold(0.0f32, f32::max)
        } else {
            f32::INFINITY
        };

        let mut any = false;
        for (i, (f, var0, pen)) in froms.iter().enumerate() {
            any |= tile_seed(
                tiles,
                ground,
                s,
                f,
                &h,
                f32::to_bits,
                |_| 0.0,
                var0 / speed + pen,
                *var0,
                i as u32,
            );
        }
        if any {
            while let Some((key, u_state)) = s.heap.pop() {
                if key >= worst_best || key > key_bound {
                    break;
                }
                let (ut, us) = (tile_id(u_state), local_id(u_state));
                let Some(su) = s.get_if_alloc(ut, us) else { continue };
                let d = f32::from_bits(su[S_DIST]);
                if d > bound || key > d + f32::from_bits(su[S_H]) {
                    continue;
                }
                let Some(tile) = walk_at(tiles, ut) else { continue };
                let vn = if us < tile.n { us } else { local_id(su[S_MARK]) };
                let v_global = make_global(ut, vn);
                let row = if us >= tile.n { tile.jun_row(vn, us) } else { None };
                let (var, fix, src_idx) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]), su[S_PARC] as usize);

                if (fin_tiles_bloom >> (ut & 63)) & 1 != 0 {
                    let lo = fins.partition_point(|f| f.0 < v_global);
                    if lo < fins.len() && fins[lo].0 == v_global {
                        let mut updated = false;
                        for &(node_g, slot, ti, gc, var_f, fix_f) in &fins[lo..] {
                            if node_g != v_global {
                                break;
                            }
                            let tc = match row {
                                None => Some(0.0),
                                Some(r) => s.table.trans(tile.jun_units(r, slot)),
                            };
                            if let Some(tc) = tc {
                                let tot = d + tc + gc;
                                if tot < best[ti].0 {
                                    if !best[ti].0.is_finite() {
                                        remaining_inf -= 1;
                                    }
                                    best[ti] = (tot, var + var_f, fix + fix_f, src_idx);
                                    updated = true;
                                }
                            }
                        }
                        if updated && remaining_inf == 0 {
                            worst_best =
                                best.iter().enumerate().filter(|&(i, _)| has_fin[i]).map(|(_, b)| b.0).fold(0.0f32, f32::max);
                        }
                    }
                }
                // Junction dominance pruning (disjoint from `S_PARC` and junction-state `S_MARK`).
                let j = tile.jun_of[vn as usize];
                if j != u16::MAX {
                    let b = s.state_mut(ut, vn, tile.ns);
                    if b[S_MARK] != gen {
                        (b[S_MARK], b[S_PNODE]) = (gen, d.to_bits());
                    } else if tile.jun_max[j as usize] != TRANS_BLOCKED
                        && d > f32::from_bits(b[S_PNODE]) + tile.jun_max[j as usize] as f32 * TRANS_UNIT_S
                    {
                        continue;
                    }
                }
                let out_r = tile.out(vn);
                let out_start = out_r.start;
                for (i, a) in tile.arcs[out_r].iter().enumerate() {
                    let Some((nd, dvar, dfix)) =
                        tile_step_arc(&s.table, &s.closed, tile, row, i, (out_start + i) as u32, a, d, 0.0)
                    else {
                        continue;
                    };
                    if nd > bound || nd >= worst_best {
                        continue;
                    }
                    let (nvar, nfix) = (var + dvar, fix + dfix);
                    if walk_secs(nvar, nfix, speed) > max_time_s {
                        continue;
                    }
                    let ht = tile_id(a.head);
                    let head_tile = if ht == ut {
                        tile
                    } else {
                        match walk_at(tiles, ht) {
                            Some(t2) => {
                                ground.touch_walk(ht);
                                t2
                            }
                            None => {
                                ground.want_walk(ht);
                                continue;
                            }
                        }
                    };
                    let hs = local_id(a.state);
                    let hn = local_id(a.head);
                    let sv = s.state_mut(ht, hs, head_tile.ns);
                    let fresh = sv[S_STAMP] != gen;
                    if fresh || nd < f32::from_bits(sv[S_DIST]) {
                        let hv = if fresh {
                            let hv = h(head_tile, hn);
                            (sv[S_STAMP], sv[S_H]) = (gen, hv.to_bits());
                            hv
                        } else {
                            f32::from_bits(sv[S_H])
                        };
                        (sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_PARC]) =
                            (nd.to_bits(), nvar.to_bits(), nfix.to_bits(), src_idx as u32);
                        if hs >= head_tile.n {
                            sv[S_MARK] = a.head;
                        }
                        if nd + hv < worst_best && nd + hv <= key_bound {
                            s.heap.push(nd + hv, a.state);
                        }
                    }
                }
            }
        }
        for (ti, b) in best.into_iter().enumerate() {
            if b.0.is_finite() {
                out[ti] = Some((b.3, WalkCost { var_m: b.1, fix_s: b.2 }, b.0));
            }
        }
    });
    out
}

pub(crate) fn route_between(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    tos: &[(Snap, f32, f32)],
    profile: &WalkProfile,
    walked: bool,
    heading: Option<&Heading>,
) -> Option<(usize, usize, Vec<Leg>, f32)> {
    debug_assert!(!profile.backwards, "routes run in the direction of travel");
    let profile = &WalkProfile { backwards: false, ..*profile };
    let froms: Vec<_> =
        froms.iter().enumerate().filter(|(_, f)| f.0.edge != NO_EDGE && f.0.edge != u32::MAX).take(MAX_SOURCES).collect();
    let tos: Vec<_> = tos.iter().enumerate().filter(|(_, t)| t.0.edge != NO_EDGE && t.0.edge != u32::MAX).collect();
    if tos.is_empty() || froms.is_empty() {
        return None;
    }
    let tiles_guard = store.walk_tiles.read().unwrap();
    let tiles: &[Option<LazyTile<WalkTile>>] = &tiles_guard;
    let ground = &*store.ground;
    TILED_SCRATCH.with(|s| {
        s.begin(store, profile, walked);
        let (gen, speed) = (s.gen, profile.speed_mps.max(0.05));
        let frame = if walked { None } else { heading.and_then(TurnFrame::new) };
        let off = |f: &(Snap, f32, f32)| f.1 / speed + f.2;
        let place = |f: &TurnFrame, tile: &WalkTile, local_node: u16| {
            let p = tile.node_pos(local_node);
            f.place(p.lat, p.lon)
        };
        let turn_along = |from: &Snap, toward: f32| -> f32 {
            let Some(fr) = frame.as_ref() else { return 0.0 };
            let (f0, toward) = (from.frac.clamp(0.0, 1.0), toward.clamp(0.0, 1.0));
            let Some((dtile, idx)) = store.detail_for_edge(from.edge) else { return 0.0 };
            let step = (TURN_BACK_NEAR_M + from.dist_m + 5.0) / dtile.edge_len_m(idx).max(0.1);
            let tf = if (toward - f0).abs() <= step { toward } else { f0 + step.copysign(toward - f0) };
            let pts = dtile.edge_geom(idx);
            let p = if pts.len() < 2 || tf <= 0.0 {
                pts.first().copied().unwrap_or(from.pos)
            } else if tf >= 1.0 {
                pts[pts.len() - 1]
            } else {
                let cum = polyline::cum_m(pts);
                polyline::point_at(pts, &cum, tf * cum[cum.len() - 1])
            };
            TurnFrame::cost((0.0, 0.0), fr.place(p.lat, p.lon))
        };
        let plain = (1.0 / speed).min(1.0 / ESCALATOR_MPS) * 0.995;
        let rate = if walked || !rules::is_on(rules::FAVOURED) {
            plain
        } else {
            plain * rules::favoured_mult()
        };
        let slack = store.lifts.0 + 1.0;
        let (rate_l, save) = if profile.lifts {
            (rate.min(LIFT_S / slack), store.lifts.1.iter().map(|r| (rate * r - LIFT_S).max(0.0)).sum::<f32>())
        } else {
            (rate, 0.0)
        };
        let tpos: Vec<LatLon> = tos.iter().map(|(_, t)| t.0.pos).collect();
        let m = LocalFrame::new(tpos[0]);
        let (kx, ky) = (m.kx as f32, m.ky as f32);
        let dist_to = |tile: &WalkTile, local_node: u16, init: f32, fold: fn(f32, f32) -> f32| {
            let p = tile.node_pos(local_node);
            tpos.iter()
                .map(|tp| ((p.lon - tp.lon) as f32 * kx).powi(2) + ((p.lat - tp.lat) as f32 * ky).powi(2))
                .fold(init, fold)
                .sqrt()
        };
        let h = |tile: &WalkTile, local_node: u16| -> f32 {
            let d = dist_to(tile, local_node, f32::INFINITY, f32::min);
            let d = if local_node >= tile.lift_from { (d - slack).max(0.0) } else { d };
            (rate_l * d).max(rate * d - save)
        };
        // Register target finishes.
        let mut fins = Vec::new(); // (node_global, slot, k, c, fwd)
        for (k, (_, t)) in tos.iter().enumerate() {
            let Some((tile_a, ia_local, ib, fwd, back, _)) = get_edge_endpoints(tiles, ground, t.0.edge, true) else {
                continue;
            };
            let ft = t.0.frac.clamp(0.0, 1.0);
            let tp = frame.as_ref().map(|f| f.place(tpos[k].lat, tpos[k].lon));
            let cands: [(Option<(&WalkTile, u32)>, u32, f32, bool); 2] = [
                ((fwd != NO_NODE).then_some((tile_a, fwd)), make_global(tile_a.id, ia_local), ft, true),
                (back, ib, 1.0 - ft, false),
            ];
            for (cand, node_g, scale, is_fwd) in cands {
                let Some((ntile, arc_idx)) = cand else { continue };
                let nl = local_id(node_g);
                let turn = frame.as_ref().zip(tp).map_or(0.0, |(f, tp)| TurnFrame::cost(place(f, ntile, nl), tp));
                let c = tile_arc_cost(&s.table, &s.closed, ntile, arc_idx, &ntile.arcs[arc_idx as usize], scale).0
                    + off(t)
                    + turn;
                if c.is_finite() {
                    fins.push((node_g, arc_idx as usize - ntile.out(nl).start, k, c, is_fwd));
                }
            }
        }
        for &(node_g, ..) in &fins {
            let nt = tile_id(node_g);
            if let Some(ntile) = walk_at(tiles, nt) {
                s.state_mut(nt, local_id(node_g), ntile.ns)[S_MARK] = gen;
            }
        }
        // Same-edge candidates.
        let mut best = (f32::INFINITY, 0u8, 0usize, 0usize, NO_NODE);
        for &(i, f) in &froms {
            for (k, (_, t)) in tos.iter().enumerate() {
                if f.0.edge == t.0.edge {
                    if let Some((tile_a, _, _, fwd, back, _)) = get_edge_endpoints(tiles, ground, f.0.edge, true) {
                        let (fs, ft) = (f.0.frac.clamp(0.0, 1.0), t.0.frac.clamp(0.0, 1.0));
                        let (cand, scale) = if ft >= fs {
                            ((fwd != NO_NODE).then_some((tile_a, fwd)), ft - fs)
                        } else {
                            (back, fs - ft)
                        };
                        if let Some((atile, aidx)) = cand {
                            let gc = tile_arc_cost(&s.table, &s.closed, atile, aidx, &atile.arcs[aidx as usize], scale).0;
                            let c = gc + off(f) + off(t) + turn_along(&f.0, ft);
                            if gc.is_finite() && c < best.0 {
                                best = (c, 0, i, k, NO_NODE);
                            }
                        }
                    }
                }
            }
        }
        let (mut any, mut cap) = (false, 0f32);
        for &(i, f) in &froms {
            any |= tile_seed(
                tiles,
                ground,
                s,
                &f.0,
                h,
                f32::to_bits,
                |fwd| turn_along(&f.0, if fwd { 1.0 } else { 0.0 }),
                off(f),
                f.1,
                NO_NODE - i as u32,
            );
            if let Some((tile_a, ia_local, ib, _, _, _)) = get_edge_endpoints(tiles, ground, f.0.edge, true) {
                let d1 = dist_to(tile_a, ia_local, 0.0, f32::max);
                let d2 = walk_at(tiles, tile_id(ib))
                    .map_or(d1, |tb| dist_to(tb, local_id(ib), 0.0, f32::max));
                cap = cap.max(plain * d1.max(d2) * 4.0 + 1800.0 + off(f) + if frame.is_some() { TURN_BACK_S } else { 0.0 });
            }
        }
        if !any && !best.0.is_finite() {
            return None;
        }
        while let Some((key, u_state)) = s.heap.pop() {
            if key >= best.0 || key > cap {
                break;
            }
            let ut = tile_id(u_state);
            let us = local_id(u_state);
            let Some(tile) = walk_at(tiles, ut) else { continue };
            let base = s.tile_base[ut as usize].1 as usize;
            let su = s.states[base + us as usize];
            let d = f32::from_bits(su[S_DIST]);
            if key > d + f32::from_bits(su[S_H]) {
                continue;
            }
            let vn = if us < tile.n { us } else { local_id(su[S_MARK]) };
            let v_global = make_global(ut, vn);
            let row = if us >= tile.n { tile.jun_row(vn, us) } else { None };
            if s.states[base + vn as usize][S_MARK] == gen {
                for &(node_g, slot, k, c, is_fwd) in &fins {
                    if node_g == v_global {
                        let Some(tc) = row.map_or(Some(0.0), |row| s.table.trans(tile.jun_units(row, slot))) else {
                            continue;
                        };
                        if d + tc + c < best.0 {
                            best = (d + tc + c, if is_fwd { 1 } else { 2 }, 0, k, u_state);
                        }
                    }
                }
            }
            let j = tile.jun_of[vn as usize];
            if j != u16::MAX {
                let b = &mut s.states[base + vn as usize];
                if b[S_PARC] != gen {
                    (b[S_PARC], b[S_PNODE]) = (gen, d.to_bits());
                } else if tile.jun_max[j as usize] != TRANS_BLOCKED
                    && d > f32::from_bits(b[S_PNODE]) + tile.jun_max[j as usize] as f32 * TRANS_UNIT_S
                {
                    continue;
                }
            }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            let from_here = frame.as_ref().map(|f| (f, place(f, tile, vn))).filter(|(_, p)| TurnFrame::near(*p));
            let out_r = tile.out(vn);
            let out_start = out_r.start;
            for (i, a) in tile.arcs[out_r].iter().enumerate() {
                let ht = tile_id(a.head);
                let head_tile = if ht == ut {
                    tile
                } else {
                    match walk_at(tiles, ht) {
                        Some(t2) => {
                            ground.touch_walk(ht);
                            t2
                        }
                        None => {
                            ground.want_walk(ht);
                            continue;
                        }
                    }
                };
                let hn = local_id(a.head);
                let turn = from_here.map_or(0.0, |(f, p)| TurnFrame::cost(p, place(f, head_tile, hn)));
                let Some((nd, dvar, dfix)) =
                    tile_step_arc(&s.table, &s.closed, tile, row, i, (out_start + i) as u32, a, d, turn)
                else {
                    continue;
                };
                if nd >= best.0 {
                    continue;
                }
                let hs = local_id(a.state);
                let sv = s.state_mut(ht, hs, head_tile.ns);
                let fresh = sv[S_STAMP] != gen;
                if fresh || nd < f32::from_bits(sv[S_DIST]) {
                    if fresh {
                        (sv[S_STAMP], sv[S_H]) = (gen, h(head_tile, hn).to_bits());
                    }
                    (sv[S_DIST], sv[S_VAR], sv[S_FIX], sv[S_PARC], sv[S_PNODE]) =
                        (nd.to_bits(), (var + dvar).to_bits(), (fix + dfix).to_bits(), (out_start + i) as u32, u_state);
                    if hs >= head_tile.n {
                        sv[S_MARK] = a.head;
                    }
                    let hv = f32::from_bits(sv[S_H]);
                    s.heap.push(nd + hv, a.state);
                }
            }
        }
        if !best.0.is_finite() {
            return None;
        }
        let leg_of = |tile: &WalkTile, arc_idx: u32, f0: f32, f1: f32, end_node: u32| -> Leg {
            let a = &tile.arcs[arc_idx as usize];
            let ((_, var_m, fix_s), len_m) =
                (tile_arc_cost(&s.table, &s.closed, tile, arc_idx, a, (f1 - f0).abs()), a.len_m * (f1 - f0).abs());
            Leg {
                edge: a.edge,
                f0,
                f1,
                cls: a.cls,
                len_m,
                var_m,
                fix_s,
                end_node,
                closed_m: if arc_is_closed(&s.table, &s.closed, tile, arc_idx, a) { len_m } else { 0.0 },
            }
        };
        let (target, to) = (tos[best.3].0, &tos[best.3].1 .0);
        let ft = to.frac.clamp(0.0, 1.0);
        let (tile_a, _, _, fwd, back, _) = get_edge_endpoints(tiles, ground, to.edge, true)?;
        let mut legs = Vec::new();
        if best.1 == 0 {
            let f = &froms.iter().find(|(i, _)| *i == best.2).unwrap().1 .0;
            let fs = f.frac.clamp(0.0, 1.0);
            let (atile, aidx) = if ft >= fs { (tile_a, fwd) } else { back? };
            legs.push(leg_of(atile, aidx, fs, ft, NO_NODE));
            return Some((best.2, target, legs, best.0));
        }
        let (ttile, tarc, tf0) = if best.1 == 1 { (tile_a, fwd, 0.0) } else { let (tb, ba) = back?; (tb, ba, 1.0) };
        legs.push(leg_of(ttile, tarc, tf0, ft, NO_NODE));
        let (mut state, mut guard) = (best.4, 0usize);
        let source = loop {
            let st_t = tile_id(state);
            let st_l = local_id(state);
            let sv = s.get_if_alloc(st_t, st_l)?;
            let (parc, pnode) = (sv[S_PARC], sv[S_PNODE]);
            if parc > NO_NODE - MAX_SOURCES as u32 {
                let i = (NO_NODE - parc) as usize;
                let f = &froms.iter().find(|(k, _)| *k == i).unwrap().1 .0;
                let fs = f.frac.clamp(0.0, 1.0);
                let (fta, fia, fib, ffwd, fback, _) = get_edge_endpoints(tiles, ground, f.edge, true)?;
                let (stile, sarc, sf1, en) = if pnode == SEED_FWD {
                    let bt = tile_id(fib);
                    let en = walk_at(tiles, bt).map_or(NO_NODE, |t| make_global(bt, t.orig_local(local_id(fib))));
                    (fta, ffwd, 1.0, en)
                } else {
                    let (tb, ba) = fback?;
                    let en = make_global(fta.id, fta.orig_local(fia));
                    (tb, ba, 0.0, en)
                };
                legs.push(leg_of(stile, sarc, fs, sf1, en));
                break i;
            }
            let pt = tile_id(pnode);
            let ptile = walk_at(tiles, pt)?;
            let arc = &ptile.arcs[parc as usize];
            let (f0, f1) = if arc.rev != 0 { (1.0, 0.0) } else { (0.0, 1.0) };
            let ht = tile_id(arc.head);
            let en = walk_at(tiles, ht)
                .map_or(NO_NODE, |t| make_global(ht, t.orig_local(local_id(arc.head))));
            legs.push(leg_of(ptile, parc, f0, f1, en));
            (state, guard) = (pnode, guard + 1);
            if guard > 1_000_000 {
                return None;
            }
        };
        legs.reverse();
        Some((source, target, legs, best.0))
    })
}

const TURN_BACK_NEAR_M: f32 = 25.0;

// ───────────────────────── tiled snapping & bbox queries ─────────────────────────

#[inline]
fn project_pts(pts: &[LatLon], edge_id: u32, frame: &LocalFrame, bound: f32) -> Option<Snap> {
    let first = pts.first()?;
    let ((mut ax, mut ay), mut total) = (frame.xy32(*first), 0f32);
    let mut best = (ax * ax + ay * ay, 0usize, 0f32, 0f32);
    for (i, q) in pts[1..].iter().enumerate() {
        let (bx, by) = frame.xy32(*q);
        let (t, l) = (planar::seg_t((0.0, 0.0), (ax, ay), (bx, by)), ((bx - ax).powi(2) + (by - ay).powi(2)).sqrt());
        let (qx, qy) = planar::lerp((ax, ay), (bx, by), t);
        if qx * qx + qy * qy < best.0 {
            best = (qx * qx + qy * qy, i, t, total + l * t);
        }
        (ax, ay, total) = (bx, by, total + l);
    }
    if best.0.is_nan() || best.0 > bound * bound {
        return None;
    }
    let frac = if total > 0.0 { (best.3 / total).clamp(0.0, 1.0) } else { 0.0 };
    Some(Snap {
        edge: edge_id,
        frac,
        pos: if pts.len() > 1 { pts[best.1].lerp(&pts[best.1 + 1], best.2) } else { *first },
        dist_m: best.0.sqrt(),
    })
}

#[inline]
fn detail_edge_allowed(tile: &DetailTile, idx: usize, opts: &SnapOptions) -> bool {
    let ed = &tile.edges[idx];
    if opts.exclude_kinds & (1u32 << ed.kind as u8) != 0 {
        return false;
    }
    if let Some(l) = opts.level {
        let (la, lb) = (lvl0(ed.level_a), lvl0(ed.level_b));
        if l < la.min(lb) || l > la.max(lb) {
            return false;
        }
    }
    opts.profile.as_ref().is_none_or(|p| {
        class_cost(edge_class(ed, ed.flags), p).is_some()
            && !((p.wheelchair || p.stairs == StairsPref::Never) && tile.is_crumb(idx))
    })
}

pub(crate) fn snap_k(store: &TiledStore, p: LatLon, opts: &SnapOptions, skip_islands: bool, k: usize) -> Vec<Snap> {
    let mut out = Vec::with_capacity(k.min(64) + 1);
    if k == 0 || opts.max_dist_m.is_nan() || opts.max_dist_m < 0.0 || p.is_none() {
        return out;
    }
    let mut tids = Vec::new();
    store.ground.index().tiles_in(&BBox::around(p, opts.max_dist_m * FRAME_SLACK + 1.0), &mut tids);
    let dt = store.detail_tiles.read().unwrap();
    let frame = LocalFrame::new(p);
    let mut bound = opts.max_dist_m;
    for &tid in &tids {
        let Some(tile) = detail_at(&dt, tid) else { continue };
        store.ground.touch_detail(tid);
        let grid = tile.grid();
        if grid.items.is_empty() {
            continue;
        }
        let (px, py) = grid.gxy(&p);
        let (cx0, cx1) = (
            grid.ci(px - bound * FRAME_SLACK, grid.nx),
            grid.ci(px + bound * FRAME_SLACK, grid.nx),
        );
        let (cy0, cy1) = (
            grid.ci(py - bound * FRAME_SLACK, grid.ny),
            grid.ci(py + bound * FRAME_SLACK, grid.ny),
        );
        let mut seen = [u32::MAX; 64];
        for cy in cy0..=cy1 {
            for cx in cx0..=cx1 {
                let dx = (cx as f32 * grid.cell - px).max(px - (cx + 1) as f32 * grid.cell).max(0.0);
                let dy = (cy as f32 * grid.cell - py).max(py - (cy + 1) as f32 * grid.cell).max(0.0);
                if dx * dx + dy * dy > (bound * FRAME_SLACK).powi(2) {
                    continue;
                }
                for &idx in grid.cell_items(cx, cy) {
                    let h = (idx.wrapping_mul(0x9E37_79B1) >> 26) as usize;
                    if seen[h] == idx {
                        continue;
                    }
                    seen[h] = idx;
                    let i = idx as usize;
                    if !detail_edge_allowed(tile, i, opts) || (skip_islands && tile.is_island(i)) {
                        continue;
                    }
                    let gid = tile.edge_ids[i];
                    if let Some(s) = project_pts(tile.edge_geom(i), gid, &frame, bound) {
                        if out.iter().any(|o| o.edge == gid) {
                            continue;
                        }
                        let at = out.partition_point(|o| o.dist_m < s.dist_m || (o.dist_m == s.dist_m && o.edge < s.edge));
                        out.insert(at, s);
                        out.truncate(k);
                        if out.len() == k {
                            bound = out[k - 1].dist_m;
                        }
                    }
                }
            }
        }
    }
    let far = if out.len() == k { out.last().map_or(0.0, |s| s.dist_m) } else { opts.max_dist_m };
    if store.ground.covers_detail(&BBox::around(p, far.min(SNAP_FIRST_M))) {
        store.ground.covers_detail(&BBox::around(p, far * 1.01 + 1.0));
    }
    out
}

fn geom_hits_box(pts: &[LatLon], b: &BBox) -> bool {
    pts.iter().any(|p| b.contains(p))
        || pts.windows(2).any(|w| {
            let ((x0, y0), (dx, dy)) = (
                (w[0].lon as f64, w[0].lat as f64),
                ((w[1].lon - w[0].lon) as f64, (w[1].lat - w[0].lat) as f64),
            );
            let (mut t0, mut t1) = (0f64, 1f64);
            for (p, q) in [
                (-dx, x0 - b.min.lon as f64),
                (dx, b.max.lon as f64 - x0),
                (-dy, y0 - b.min.lat as f64),
                (dy, b.max.lat as f64 - y0),
            ] {
                if p == 0.0 {
                    if q < 0.0 {
                        return false;
                    }
                } else {
                    let r = q / p;
                    if p < 0.0 {
                        t0 = t0.max(r);
                    } else {
                        t1 = t1.min(r);
                    }
                    if t0 > t1 {
                        return false;
                    }
                }
            }
            true
        })
}

pub(crate) fn edges_in(store: &TiledStore, bbox: &BBox) -> Vec<u32> {
    let mut out = Vec::new();
    if bbox.min.lat > bbox.max.lat || bbox.min.lon > bbox.max.lon {
        return out;
    }
    store.ground.covers_detail(bbox);
    let mut tids = Vec::new();
    store.ground.index().tiles_in(bbox, &mut tids);
    let dt = store.detail_tiles.read().unwrap();
    for tid in tids {
        let Some(tile) = detail_at(&dt, tid) else { continue };
        let grid = tile.grid();
        if grid.items.is_empty() {
            continue;
        }
        let ((x0, y0), (x1, y1)) = (grid.gxy(&bbox.min), grid.gxy(&bbox.max));
        if x1 < -grid.cell
            || y1 < -grid.cell
            || x0 > (grid.nx + 1) as f32 * grid.cell
            || y0 > (grid.ny + 1) as f32 * grid.cell
        {
            continue;
        }
        let (cx0, cx1, cy0, cy1) =
            (grid.ci(x0, grid.nx), grid.ci(x1, grid.nx), grid.ci(y0, grid.ny), grid.ci(y1, grid.ny));
        for cy in cy0..=cy1 {
            for cx in cx0..=cx1 {
                let interior = cy > cy0 && cy < cy1 && cx > cx0 && cx < cx1;
                for &idx in grid.cell_items(cx, cy) {
                    if interior || geom_hits_box(tile.edge_geom(idx as usize), bbox) {
                        out.push(tile.edge_ids[idx as usize]);
                    }
                }
            }
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}

pub(crate) fn point_on_edge(store: &TiledStore, edge: u32, frac: f32) -> LatLon {
    let Some((tile, idx)) = store.detail_for_edge(edge) else { return LatLon::NONE };
    let pts = tile.edge_geom(idx);
    if pts.len() < 2 || frac <= 0.0 {
        return pts.first().copied().unwrap_or(LatLon::NONE);
    }
    if frac >= 1.0 {
        return pts[pts.len() - 1];
    }
    let cum = polyline::cum_m(pts);
    polyline::point_at(pts, &cum, frac * cum[cum.len() - 1])
}

/// Build a [`WalkPath`] from tiled search legs by reading the 1–4 [`DetailTile`]s along the path.
/// Requests any missing detail tile(s) on `store.ground`.
pub(crate) fn build_path(store: &TiledStore, from: &Snap, to: &Snap, profile: &WalkProfile, legs: &[Leg]) -> WalkPath {
    // Check that every DetailTile needed along the path is resident (collect ALL missing in one round!).
    let dt = store.detail_tiles.read().unwrap();
    let wt = store.walk_tiles.read().unwrap();
    let mut missing = false;
    for leg in legs {
        if leg.edge != NO_EDGE {
            let tid = tile_id(leg.edge);
            if dt.get(tid as usize).and_then(|o| o.as_ref()).is_none() {
                store.ground.want_detail(tid);
                missing = true;
            } else {
                store.ground.touch_detail(tid);
            }
        }
    }
    if missing {
        return WalkPath {
            cost: WalkCost {
                var_m: legs.iter().map(|l| l.var_m).sum(),
                fix_s: legs.iter().map(|l| l.fix_s).sum(),
            },
            dist_m: legs.iter().map(|l| l.len_m).sum(),
            climb_m: 0.0,
            descent_m: 0.0,
            stairs_up: 0,
            stairs_down: 0,
            lifts: 0,
            escalators: 0,
            unmapped_level_changes: 0,
            closed_m: legs.iter().map(|l| l.closed_m).sum(),
            geometry: vec![from.pos, to.pos],
            levels: vec![LEVEL_NONE, LEVEL_NONE],
            steps: Vec::new(),
            covered: Vec::new(),
            kerb: Vec::new(),
        };
    }
    let view = TiledDetailView { dt: &dt, wt: &wt, ground: &store.ground };
    path::build_with(&view, from, to, profile, legs)
}

/// Read-only adapter exposing `DetailTile` + `WalkTile` data to `path::build_with` and `steps::build_with`.
pub(crate) struct TiledDetailView<'a> {
    dt: &'a [Option<LazyTile<DetailTile>>],
    wt: &'a [Option<LazyTile<WalkTile>>],
    ground: &'a Ground,
}

impl<'a> TiledDetailView<'a> {
    #[inline]
    fn locate(&self, edge: u32) -> Option<(&'a DetailTile, usize)> {
        let tid = tile_id(edge);
        if let Some(tile) = detail_at(self.dt, tid) {
            if let Some(idx) = tile.find_edge(edge) {
                return Some((tile, idx));
            }
        }
        for tile in self.dt.iter().flatten().filter_map(LazyTile::get_if_ready) {
            if let Some(idx) = tile.find_edge(edge) {
                return Some((tile, idx));
            }
        }
        None
    }
}

pub(crate) fn usable(store: &TiledStore, edge: u32, profile: &WalkProfile) -> bool {
    let Some((t, i)) = store.detail_for_edge(edge) else { return false };
    let ed = &t.edges[i];
    class_cost(edge_class(ed, ed.flags), profile).is_some()
        && !((profile.wheelchair || profile.stairs == StairsPref::Never) && t.is_crumb(i))
}

pub(crate) fn on_island(store: &TiledStore, edge: u32) -> bool {
    store.detail_for_edge(edge).is_some_and(|(t, i)| t.is_island(i))
}

pub(crate) fn hours_within(
    store: &TiledStore,
    froms: &[(Snap, f32, f32)],
    targets: &[Snap],
    profile: &WalkProfile,
    max_time_s: f32,
) -> Vec<u32> {
    let mut out = Vec::new();
    if store.hours_str.is_empty() || targets.is_empty() || froms.is_empty() || max_time_s.is_nan() || max_time_s < 0.0 {
        return out;
    }
    let tiles_guard = store.walk_tiles.read().unwrap();
    let tiles: &[Option<LazyTile<WalkTile>>] = &tiles_guard;
    let ground = &*store.ground;
    let mut add_edge_hours = |edge: u32, want: bool| {
        if let Some((ta, _, _, fwd, back, _)) = get_edge_endpoints(tiles, ground, edge, want) {
            if fwd != NO_NODE && ta.arcs[fwd as usize].head_block & ARC_HOURS != 0 {
                if let Some(h) = ta.hour_of_arc(fwd) {
                    out.push(h as u32);
                }
            }
            if let Some((tb, bi)) = back {
                if tb.arcs[bi as usize].head_block & ARC_HOURS != 0 {
                    if let Some(h) = tb.hour_of_arc(bi) {
                        out.push(h as u32);
                    }
                }
            }
        }
    };
    for f in froms {
        add_edge_hours(f.0.edge, true);
    }
    for t in targets {
        add_edge_hours(t.edge, false);
    }
    TILED_SCRATCH.with(|s| {
        s.begin(store, profile, false);
        let speed = profile.speed_mps.max(0.05);
        let (gen, bound) = (s.gen, tile_search_bound(froms, profile, max_time_s, false));
        for f in froms {
            if let Some((ta, ia_local, ib, _, _, _)) = get_edge_endpoints(tiles, ground, f.0.edge, true) {
                for (tid, nl, ns) in [(ta.id, ia_local, ta.ns), (tile_id(ib), local_id(ib), walk_at(tiles, tile_id(ib)).map_or(0, |t| t.ns))] {
                    if ns == 0 {
                        continue;
                    }
                    let sv = s.state_mut(tid, nl, ns);
                    if sv[S_STAMP] != gen {
                        (sv[S_STAMP], sv[S_DIST], sv[S_VAR], sv[S_FIX]) =
                            (gen, 0.0f32.to_bits(), 0.0f32.to_bits(), 0.0f32.to_bits());
                        s.heap.push(0.0, make_global(tid, nl));
                    }
                }
            }
        }
        while let Some((d, u)) = s.heap.pop() {
            if d > bound {
                break;
            }
            let (ut, ul) = (tile_id(u), local_id(u));
            let Some(su) = s.get_if_alloc(ut, ul) else { continue };
            if d > f32::from_bits(su[S_DIST]) {
                continue;
            }
            let (var, fix) = (f32::from_bits(su[S_VAR]), f32::from_bits(su[S_FIX]));
            let Some(tile) = walk_at(tiles, ut) else { continue };
            let out_r = tile.out(ul);
            let out_start = out_r.start;
            for (i, a) in tile.arcs[out_r].iter().enumerate() {
                if a.head_block & ARC_HOURS != 0 {
                    if let Some(h) = tile.hour_of_arc((out_start + i) as u32) {
                        out.push(h as u32);
                    }
                }
                let c = a.cls as usize;
                let gm = s.table.gen_m[(((a.head_block >> 3) & 7) as usize) << 8 | c];
                let nd = d + a.len_m * gm + a.share as f32 * s.table.gen_c[c];
                if !gm.is_finite() || nd > bound {
                    continue;
                }
                let (_, sv_s) = tile_slope_costs(&s.table, tile, a);
                let nvar = var + a.len_m * s.table.var_m[c] + sv_s;
                let nfix = fix + a.len_m * s.table.fix_m[c] + a.share as f32 * s.table.fix_c[c];
                if walk_secs(nvar, nfix, speed) > max_time_s {
                    continue;
                }
                let ht = tile_id(a.head);
                let Some(htile) = walk_at(tiles, ht) else {
                    ground.want_walk(ht);
                    continue;
                };
                let hl = local_id(a.head);
                let sv = s.state_mut(ht, hl, htile.ns);
                if sv[S_STAMP] != gen || nd < f32::from_bits(sv[S_DIST]) {
                    (sv[S_STAMP], sv[S_DIST], sv[S_VAR], sv[S_FIX]) =
                        (gen, nd.to_bits(), nvar.to_bits(), nfix.to_bits());
                    s.heap.push(nd, a.head);
                }
            }
        }
    });
    out.sort_unstable();
    out.dedup();
    out
}

impl crate::path::DetailSource for TiledDetailView<'_> {
    fn edge_view(&self, e: u32) -> WalkEdge {
        self.locate(e).map_or(
            WalkEdge {
                a: 0,
                b: 0,
                geom_off: 0,
                name: 0,
                flags: 0,
                len_dm: 0,
                kind: EdgeKind::Footway,
                level_a: LEVEL_NONE,
                level_b: LEVEL_NONE,
                steps: 0,
            },
            |(t, i)| t.edges[i],
        )
    }
    fn edge_geom(&self, e: u32) -> &[LatLon] {
        self.locate(e).map_or(&[], |(t, i)| t.edge_geom(i))
    }
    fn edge_way(&self, e: u32) -> u32 {
        self.locate(e).map_or(0, |(t, i)| t.edge_way[i])
    }
    fn edge_name(&self, e: u32) -> &str {
        self.locate(e).map_or("", |(t, i)| t.edge_name(i))
    }
    fn edge_slope(&self, e: u32) -> Option<EdgeSlope> {
        self.locate(e).map(|(t, i)| t.edge_slope(i))
    }
    fn kerb_piece(&self, e: u32, rev: bool, v0: u32, v1: u32, len_m: f32, cross_end: bool) -> Option<kerb::KerbPiece> {
        let (t, i) = self.locate(e)?;
        kerb::piece_raw(&t.edges[i], t.road_class(i), t.edge_kerb[i], rev, v0, v1, len_m, cross_end)
    }
    fn node_flag(&self, node: u32) -> u8 {
        if node == NO_NODE {
            return 0;
        }
        let tid = tile_id(node);
        detail_at(self.dt, tid).map_or(0, |t| t.node_flag(node))
    }
    fn visit_incident_edges(&self, node: u32, mut f: impl FnMut(u32) -> bool) -> bool {
        if node == NO_NODE {
            return false;
        }
        let tid = tile_id(node);
        let Some(tile) = walk_at(self.wt, tid) else { return false };
        let local = local_id(node);
        if local >= tile.n {
            return false;
        }
        let orig = tile.orig_local(local);
        let (mut seen, mut n_seen, mut qi) = ([local; 16], 1usize, 0usize);
        while qi < n_seen {
            let u = seen[qi];
            qi += 1;
            for a in &tile.arcs[tile.out(u)] {
                if a.edge == NO_EDGE {
                    if tile_id(a.head) == tid {
                        let hl = local_id(a.head);
                        if tile.orig_local(hl) == orig && n_seen < seen.len() && !seen[..n_seen].contains(&hl) {
                            seen[n_seen] = hl;
                            n_seen += 1;
                        }
                    }
                } else {
                    if self.locate(a.edge).is_none() {
                        self.ground.want_detail(tile_id(a.edge));
                    }
                    if f(a.edge) {
                        return true;
                    }
                }
            }
        }
        false
    }
}

// ───────────────────────── offline tile packer (`kante client`) ─────────────────────────

#[cfg(not(target_arch = "wasm32"))]
pub fn build_tiles(
    walk: &WalkRouter,
    doors: Option<&Doors>,
    links: &LinkData,
    on_walk: impl Fn(u16, WalkTile) -> Result<()> + Sync,
    on_detail: impl Fn(u16, DetailTile) -> Result<()> + Sync,
) -> Result<(Vec<Cell>, Vec<u32>, Strs)> {
    use rayon::prelude::*;
    /// Split thresholds for `[8000, 4000, 2000, 1000]` -> leaves down to 500 m in dense city cores.
    const FULL: [usize; 4] = [2400, 2600, 2500, 1500];

    let g = walk.graph();
    let net = &walk.net;
    let of_edge = |i: u32| {
        let mut b = BBox::empty();
        for p in g.edge_geom(i) {
            b.extend(p);
        }
        b
    };
    let quarters = |b: &BBox, (x, y, side): Cell| {
        cells(b, side / 2).filter(move |c| (c.0.div_euclid(2), c.1.div_euclid(2)) == (x, y))
    };

    // 1. Adaptive quadtree partitioning down to 500 m.
    let mut bins = FxHashMap::<Cell, Vec<u32>>::default();
    for i in 0..g.edges.len() as u32 {
        for c in cells(&of_edge(i), SIDES[0]) {
            bins.entry(c).or_default().push(i);
        }
    }
    for (side, full) in SIDES.into_iter().zip(FULL) {
        let split: Vec<Cell> = bins.iter().filter(|(c, v)| c.2 == side && v.len() > full).map(|(&c, _)| c).collect();
        for c in split {
            for i in bins.remove(&c).unwrap() {
                for q in quarters(&of_edge(i), c) {
                    bins.entry(q).or_default().push(i);
                }
            }
        }
    }
    // Place buildings & rails into the same leaf quadtree (plus any extra cells where buildings exist without ways).
    let mut bld_bins = FxHashMap::<Cell, Vec<u32>>::default();
    let mut rail_bins = FxHashMap::<Cell, Vec<u32>>::default();
    if let Some(d) = doors {
        let above: FxHashSet<Cell> = bins
            .keys()
            .flat_map(|&c| {
                std::iter::successors(Some(c), |&(x, y, side)| {
                    (side < SIDES[0]).then(|| (x.div_euclid(2), y.div_euclid(2), side * 2))
                })
                .skip(1)
            })
            .collect();
        let place = |b: &BBox| -> Vec<Cell> {
            cells(b, SIDES[0])
                .flat_map(|c| {
                    let (mut out, mut open) = (Vec::new(), vec![c]);
                    while let Some(c) = open.pop() {
                        if above.contains(&c) {
                            open.extend(quarters(b, c));
                        } else {
                            out.push(c);
                        }
                    }
                    out
                })
                .collect()
        };
        let placed: Vec<Vec<Cell>> = (0..d.buildings.len() as u32)
            .into_par_iter()
            .map(|b| {
                let mut bb = BBox::empty();
                for ring in d.rings_of(b) {
                    for p in ring {
                        bb.extend(&p);
                    }
                }
                place(&bb)
            })
            .collect();
        for (b, cs) in placed.into_iter().enumerate() {
            for c in cs {
                bld_bins.entry(c).or_default().push(b as u32);
            }
        }
        for (i, r) in d.rails.iter().enumerate() {
            let mut bb = BBox::empty();
            for p in r {
                bb.extend(p);
            }
            for c in place(&bb) {
                rail_bins.entry(c).or_default().push(i as u32);
            }
        }
    }
    let mut leaf_cells: Vec<Cell> = bins.keys().chain(bld_bins.keys()).chain(rail_bins.keys()).copied().collect();
    leaf_cells.sort_unstable();
    leaf_cells.dedup();
    // Ensure every real node in g.nodes falls into a leaf cell (handles any isolated node).
    let mut tmp_idx = TileIndex::new(leaf_cells.clone());
    let mut extra_cells = Vec::new();
    for p in g.nodes.iter() {
        if !p.is_none() && tmp_idx.tile_of(*p).is_none() {
            if let Some(c) = cells(&BBox { min: *p, max: *p }, SIDES[0]).next() {
                extra_cells.push(c);
            }
        }
    }
    if !extra_cells.is_empty() {
        leaf_cells.extend(extra_cells);
        leaf_cells.sort_unstable();
        leaf_cells.dedup();
        tmp_idx = TileIndex::new(leaf_cells.clone());
    }
    let index = tmp_idx;
    let n_tiles = index.len();
    ensure!(n_tiles < 32_767, "too many walk tiles ({n_tiles}) for global ID encoding");

    // 2. Assign every real node, virtual node, and junction state to its unique home tile.
    let n0 = net.n0 as usize;
    let n_total = net.n as usize;
    let mut tile_real: Vec<Vec<u32>> = vec![Vec::new(); n_tiles];
    let mut tile_virt_floor: Vec<Vec<u32>> = vec![Vec::new(); n_tiles];
    let mut tile_virt_lift: Vec<Vec<u32>> = vec![Vec::new(); n_tiles];
    let mut node_home: Vec<u16> = vec![0; n0];
    for (u, p) in g.nodes.iter().enumerate() {
        let tid = index.tile_of(*p).unwrap_or(0);
        node_home[u] = tid;
        tile_real[tid as usize].push(u as u32);
    }
    for r in n0..n_total {
        let orig = net.orig_node(r as u32) as usize;
        let tid = node_home[orig];
        if (r as u32) < net.lift_from {
            tile_virt_floor[tid as usize].push(r as u32);
        } else {
            tile_virt_lift[tid as usize].push(r as u32);
        }
    }

    let mut global_node = vec![NO_NODE; n_total];
    let mut global_state = vec![NO_NODE; net.ns as usize];
    let mut tile_arc_base = vec![0u32; n_total];
    let mut tile_n_info: Vec<(u16, u16, u16, u16)> = vec![(0, 0, 0, 0); n_tiles]; // (n0, lift_from, n, ns)

    for tid in 0..n_tiles {
        let t = tid as u16;
        let mut local = 0u32;
        let mut arc_acc = 0u32;
        for &u in &tile_real[tid] {
            ensure!(local < u16::MAX as u32, "tile {tid}: > 65535 routing nodes");
            let gn = make_global(t, local as u16);
            global_node[u as usize] = gn;
            global_state[u as usize] = gn;
            tile_arc_base[u as usize] = arc_acc;
            arc_acc += net.arc_off[u as usize + 1] - net.arc_off[u as usize];
            local += 1;
        }
        let tn0 = local as u16;
        for &r in &tile_virt_floor[tid] {
            ensure!(local < u16::MAX as u32, "tile {tid}: > 65535 routing nodes");
            let gn = make_global(t, local as u16);
            global_node[r as usize] = gn;
            global_state[r as usize] = gn;
            tile_arc_base[r as usize] = arc_acc;
            arc_acc += net.arc_off[r as usize + 1] - net.arc_off[r as usize];
            local += 1;
        }
        let tlift = local as u16;
        for &r in &tile_virt_lift[tid] {
            ensure!(local < u16::MAX as u32, "tile {tid}: > 65535 routing nodes");
            let gn = make_global(t, local as u16);
            global_node[r as usize] = gn;
            global_state[r as usize] = gn;
            tile_arc_base[r as usize] = arc_acc;
            arc_acc += net.arc_off[r as usize + 1] - net.arc_off[r as usize];
            local += 1;
        }
        let tn = local as u16;
        // Assign junction states in exact local node order.
        let mut next_state = tn as u32;
        for &old_r in tile_real[tid].iter().chain(&tile_virt_floor[tid]).chain(&tile_virt_lift[tid]) {
            if let Some(j) = net.jun.of(old_r) {
                let deg = net.jun.deg[j] as u32;
                let old_base = net.jun.base[j];
                ensure!(next_state + deg <= u16::MAX as u32, "tile {tid}: > 65535 search states");
                for k in 0..deg {
                    global_state[(old_base + k) as usize] = make_global(t, (next_state + k) as u16);
                }
                next_state += deg;
            }
        }
        tile_n_info[tid] = (tn0, tlift, tn, next_state as u16);
    }

    // 3. Assign every edge to its unique home tile (`node_home[ed.a]`).
    let mut tile_home_edges: Vec<Vec<u32>> = vec![Vec::new(); n_tiles];
    let mut global_edge = vec![NO_EDGE; g.edges.len()];
    for (e, ed) in g.edges.iter().enumerate() {
        let tid = node_home[ed.a as usize];
        let local = tile_home_edges[tid as usize].len();
        ensure!(local < u16::MAX as usize, "tile {tid}: > 65535 home edges");
        tile_home_edges[tid as usize].push(e as u32);
        global_edge[e] = make_global(tid, local as u16);
    }
    let stop_edges: Vec<u32> = links
        .links
        .iter()
        .map(|l| {
            if l.matched == LinkMatch::None || (l.snap_edge as usize) >= global_edge.len() {
                NO_EDGE
            } else {
                global_edge[l.snap_edge as usize]
            }
        })
        .collect();

    // 4. Assign buildings & doors to unique home tiles (`index.tile_of(origin)`).
    let mut tile_home_blds: Vec<Vec<u32>> = vec![Vec::new(); n_tiles];
    let mut tile_n_home_doors: Vec<u32> = vec![0; n_tiles];
    let mut global_door: Vec<u32> = Vec::new();
    if let Some(d) = doors {
        global_door = vec![NO_NODE; d.doors.len()];
        for b in 0..d.buildings.len() as u32 {
            let tid = index.tile_of(d.buildings[b as usize].origin).unwrap_or(0);
            tile_home_blds[tid as usize].push(b);
            for di in d.doors_of(b) {
                let local = tile_n_home_doors[tid as usize];
                ensure!(local < u16::MAX as u32, "tile {tid}: > 65535 home doors");
                global_door[di as usize] = make_global(tid, local as u16);
                tile_n_home_doors[tid as usize] = local + 1;
            }
        }
    }

    // 5. Build & write `WalkTile` and `DetailTile` for all tiles in parallel!
    let has_slopes = g.slopes.len() == g.edges.len();
    let has_attrs = g.attrs.fits(g);
    let empty_u32: Vec<u32> = Vec::new();

    (0..n_tiles).into_par_iter().try_for_each(|tid| -> Result<()> {
        let t = tid as u16;
        let cell = index.cells[tid];
        let (tn0, tlift, tn, tns) = tile_n_info[tid];
        let all_nodes: Vec<u32> = tile_real[tid]
            .iter()
            .chain(&tile_virt_floor[tid])
            .chain(&tile_virt_lift[tid])
            .copied()
            .collect();
        // ---- Build WalkTile ----
        let pos: Vec<LatLon> = tile_real[tid].iter().map(|&u| g.nodes[u as usize]).collect();
        let orig: Vec<u16> = tile_virt_floor[tid]
            .iter()
            .chain(&tile_virt_lift[tid])
            .map(|&r| local_id(global_node[net.orig_node(r) as usize]))
            .collect();
        let mut arc_off = Vec::with_capacity(tn as usize + 1);
        let mut arcs = Vec::new();
        let mut slopes = vec![TileSlope::default()];
        let mut slope_map: FxHashMap<(u16, u16, u16, u16, u16, u16), u16> = FxHashMap::default();
        let mut arc_hours = Vec::new();
        let mut jun_of = vec![u16::MAX; tn as usize];
        let mut jun_base = Vec::new();
        let mut jun_off = Vec::new();
        let mut jun_deg = Vec::new();
        let mut jun_max = Vec::new();
        let mut jun_cost = Vec::new();
        let mut next_state = tn;

        arc_off.push(0u32);
        for (li, &old_r) in all_nodes.iter().enumerate() {
            if let Some(j) = net.jun.of(old_r) {
                let deg = net.jun.deg[j];
                let tri = (deg as usize) * (deg as usize - 1) / 2;
                let off = net.jun.off[j] as usize;
                jun_of[li] = jun_deg.len() as u16;
                jun_base.push(next_state);
                jun_off.push(jun_cost.len() as u32);
                jun_deg.push(deg);
                jun_max.push(net.jun.max[j]);
                jun_cost.extend_from_slice(&net.jun.cost[off..off + tri]);
                next_state += deg as u16;
            }
            for a in &net.arcs[net.out(old_r)] {
                let arc_idx = arcs.len() as u32;
                let old_e = a.edge();
                let ge = if old_e == NO_EDGE { NO_EDGE } else { global_edge[old_e as usize] };
                let slope_idx = if old_e != NO_EDGE && a.head_block & ARC_SLOPED != 0 && has_slopes {
                    let s = g.slopes.get(old_e as usize);
                    let key = (s.time_dm[0], s.time_dm[1], s.effort_dm[0], s.effort_dm[1], s.steep_dm[0], s.steep_dm[1]);
                    *slope_map.entry(key).or_insert_with(|| {
                        let idx = slopes.len() as u16;
                        slopes.push(TileSlope {
                            time_dm: s.time_dm,
                            effort_dm: s.effort_dm,
                            steep_dm: s.steep_dm,
                        });
                        idx
                    })
                } else {
                    0
                };
                if old_e != NO_EDGE && a.head_block & ARC_HOURS != 0 {
                    if let Some(h) = net.hours_of(old_e) {
                        arc_hours.push((arc_idx, h as u16));
                    }
                }
                arcs.push(TileArc {
                    head: global_node[a.head as usize],
                    state: global_state[a.state as usize],
                    edge: ge,
                    len_m: a.len_m,
                    cls: a.cls,
                    head_block: a.head_block,
                    rev: u8::from(a.rev()),
                    pad: 0,
                    share: a.share,
                    slope_idx,
                });
            }
            arc_off.push(arcs.len() as u32);
        }
        debug_assert_eq!(next_state, tns);

        let home_edges = &tile_home_edges[tid];
        let mut edge_ia = Vec::with_capacity(home_edges.len());
        let mut edge_ib = Vec::with_capacity(home_edges.len());
        let mut edge_fwd = Vec::with_capacity(home_edges.len());
        let mut edge_back = Vec::with_capacity(home_edges.len());
        for &old_e in home_edges {
            let ea = net.edge_arcs(g, old_e);
            edge_ia.push(local_id(global_node[ea.ia as usize]));
            edge_ib.push(global_node[ea.ib as usize]);
            let fwd_local = if ea.fwd == NO_NODE {
                NO_NODE
            } else {
                tile_arc_base[ea.ia as usize] + (ea.fwd - net.arc_off[ea.ia as usize])
            };
            let back_local = if ea.back == NO_NODE {
                NO_NODE
            } else {
                tile_arc_base[ea.ib as usize] + (ea.back - net.arc_off[ea.ib as usize])
            };
            edge_fwd.push(fwd_local);
            edge_back.push(back_local);
        }

        let walk_tile = WalkTile {
            id: t,
            n0: tn0,
            n: tn,
            ns: tns,
            lift_from: tlift,
            pos,
            orig,
            arc_off,
            arcs,
            jun_of,
            jun_base,
            jun_off,
            jun_deg,
            jun_max,
            jun_cost,
            edge_ia,
            edge_ib,
            edge_fwd,
            edge_back,
            slopes,
            arc_hours,
        };
        on_walk(t, walk_tile)?;

        // ---- Build DetailTile ----
        // Collect home buildings first (so their doors are 0..n_home_doors), then straddling buildings.
        let home_blds = &tile_home_blds[tid];
        let mut extra_blds: Vec<u32> = bld_bins
            .get(&cell)
            .unwrap_or(&empty_u32)
            .iter()
            .copied()
            .filter(|b| home_blds.binary_search(b).is_err())
            .collect();
        extra_blds.sort_unstable();
        extra_blds.dedup();
        let all_blds: Vec<u32> = home_blds.iter().copied().chain(extra_blds).collect();

        // Collect home edges first (0..n_home_edges), then straddling + door-attached edges.
        let mut extra_old_edges: Vec<u32> = bins
            .get(&cell)
            .unwrap_or(&empty_u32)
            .iter()
            .copied()
            .filter(|&e| tile_id(global_edge[e as usize]) != t)
            .collect();
        if let Some(d) = doors {
            for &b in &all_blds {
                for di in d.doors_of(b) {
                    for a in d.attach_of(di) {
                        if (a.edge as usize) < g.edges.len() && tile_id(global_edge[a.edge as usize]) != t {
                            extra_old_edges.push(a.edge);
                        }
                    }
                }
            }
        }
        extra_old_edges.sort_unstable();
        extra_old_edges.dedup();
        let n_home_edges = home_edges.len() as u32;
        let all_old_edges: Vec<u32> = home_edges.iter().copied().chain(extra_old_edges).collect();

        let mut edge_ids = Vec::with_capacity(all_old_edges.len());
        let mut extra_edges = Vec::new();
        let mut edges = Vec::with_capacity(all_old_edges.len());
        let mut edge_way = Vec::with_capacity(all_old_edges.len());
        let mut edge_attr = Vec::with_capacity(all_old_edges.len());
        let mut edge_kerb = Vec::with_capacity(all_old_edges.len());
        let mut edge_mark = Vec::with_capacity(all_old_edges.len());
        let mut geom_off = Vec::with_capacity(all_old_edges.len() + 1);
        let mut geom = Vec::new();
        let mut long_dm = Vec::new();
        let mut d_slopes = Vec::new();
        let mut names = Strs::new();
        names.push("");
        let mut name_map: FxHashMap<&str, u32> = FxHashMap::from_iter([("", 0)]);
        let mut nflags_set: FxHashMap<u32, u8> = FxHashMap::default();
        geom_off.push(0u32);

        for (i, &old_e) in all_old_edges.iter().enumerate() {
            let gid = global_edge[old_e as usize];
            edge_ids.push(gid);
            if i as u32 >= n_home_edges {
                extra_edges.push((gid, i as u32));
            }
            let mut ed = net.edge_view(g, old_e);
            for &old_n in &[ed.a, ed.b] {
                let nf = g.node_flags.get(old_n as usize).copied().unwrap_or(0);
                if nf != 0 {
                    nflags_set.insert(global_node[old_n as usize], nf);
                }
            }
            let sname = g.edge_name(old_e);
            let name_id = *name_map.entry(sname).or_insert_with(|| {
                names.push(sname);
                names.len() as u32 - 1
            });
            ed.a = global_node[ed.a as usize];
            ed.b = global_node[ed.b as usize];
            ed.name = name_id;
            ed.geom_off = geom.len() as u32;
            geom.extend_from_slice(g.edge_geom(old_e));
            geom_off.push(geom.len() as u32);
            if ed.len_dm == EDGE_LEN_OVERFLOW {
                long_dm.push((i as u32, g.edge_len_dm(old_e)));
            }
            if has_slopes {
                let sl = g.slopes.get(old_e as usize);
                if !sl.is_flat() {
                    d_slopes.push((i as u32, sl));
                }
            }
            edges.push(ed);
            edge_way.push(g.edge_way.get(old_e as usize).copied().unwrap_or(0));
            edge_attr.push(if has_attrs { g.attrs.edge(old_e) } else { 0 });
            edge_kerb.push(if has_attrs { g.attrs.kerb(old_e) } else { 0 });
            edge_mark.push(u8::from(walk.crumbs.contains(old_e)) | (u8::from(walk.islands.contains(old_e)) << 1));
        }
        // Also record non-zero flags on all real nodes homed in this tile.
        for &old_n in &tile_real[tid] {
            let nf = g.node_flags.get(old_n as usize).copied().unwrap_or(0);
            if nf != 0 {
                nflags_set.insert(global_node[old_n as usize], nf);
            }
        }
        extra_edges.sort_unstable_by_key(|x| x.0);
        let mut node_flags: Vec<(u32, u8)> = nflags_set.into_iter().collect();
        node_flags.sort_unstable_by_key(|x| x.0);

        // Pack buildings, doors, and rails for this tile.
        let mut d_out = Doors::default();
        let mut door_ids = Vec::new();
        let mut bldg_ids = Vec::with_capacity(all_blds.len());
        if let Some(d) = doors {
            let (mut streets_ix, mut addr_buf) = (FxHashMap::default(), Vec::new());
            for &b in &all_blds {
                bldg_ids.push(b);
                let (origin, rslice) = d.ring_slice(b);
                d_out.buildings.push(DoorBuilding {
                    origin,
                    ring_off: d_out.ring.len() as u32,
                    door_off: d_out.doors.len() as u32,
                });
                d_out.ring.extend_from_slice(rslice);
                for di in d.doors_of(b) {
                    door_ids.push(global_door[di as usize]);
                    let door = &d.doors[di as usize];
                    d_out.doors.push(Door {
                        pos: door.pos,
                        addr_off: addr_buf.len() as u32,
                        attach_off: d_out.attach.len() as u32,
                    });
                    d_out.door_flags.push(d.door_flags[di as usize]);
                    Doors::encode_addr(&d.addr_of(di), &mut d_out.streets, &mut streets_ix, &mut addr_buf);
                    for a in d.attach_of(di) {
                        let ge = global_edge.get(a.edge as usize).copied().unwrap_or(NO_EDGE);
                        d_out.attach.push(DoorAttach { edge: ge, ..*a });
                    }
                }
            }
            d_out.addr = addr_buf.into();
            if let Some(rs) = rail_bins.get(&cell) {
                d_out.rails = rs.iter().map(|&ri| d.rails[ri as usize]).collect();
            }
        }
        let n_total_doors = d_out.doors.len() as u32;
        let dp = DoorPart {
            doors: d_out,
            door_ids,
            bldg_ids,
            bldg_grid: std::sync::OnceLock::new(),
            rail_grid: std::sync::OnceLock::new(),
        };
        let door_part = std::sync::OnceLock::new();
        let _ = door_part.set(dp);
        let detail_tile = DetailTile {
            id: t,
            n_home_edges,
            edge_ids,
            extra_edges,
            edges,
            edge_way,
            edge_attr,
            edge_kerb,
            edge_mark,
            geom_off,
            geom,
            long_dm,
            slopes: d_slopes,
            node_flags,
            names,
            grid: std::sync::OnceLock::new(),
            n_home_doors: tile_n_home_doors[tid],
            n_total_doors,
            raw_doors: Mutex::new(None),
            door_part,
        };
        on_detail(t, detail_tile)?;
        Ok(())
    })?;

    Ok((leaf_cells, stop_edges, net.hours_str.clone()))
}
