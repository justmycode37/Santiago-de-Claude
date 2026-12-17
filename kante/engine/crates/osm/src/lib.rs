//! kante-osm — OpenStreetMap PBF → [`WalkGraph`] + [`OsmExtract`].
//!
//! ```no_run
//! # use kante_osm::*;
//! let (graph, extract) = import(&OsmOptions { pbfs: vec!["switzerland-latest.osm.pbf".into()], bbox: None })?;
//! # anyhow::Ok(())
//! ```
//!
//! Three parallel passes over the files (relations → ways → nodes, see [`read`]),
//! then [`build`] cuts walkable ways into a Z-order compact graph with lifts,
//! area visibility spanners, stitched platforms, and pruned crumbs.

pub mod build;
pub mod tags;

pub use build::{area, buildings, BuildStats};
pub use tags::attrs;

use anyhow::Result;
use kante_core::geo::BBox;
use kante_core::walk::{OsmExtract, WalkGraph};
use std::path::PathBuf;
use std::time::Instant;

pub struct OsmOptions {
    pub pbfs: Vec<PathBuf>,
    pub bbox: Option<BBox>,
}

pub fn import(opts: &OsmOptions) -> Result<(WalkGraph, OsmExtract)> {
    let (g, x, _) = import_with_stats(opts)?;
    Ok((g, x))
}

pub fn import_with_stats(opts: &OsmOptions) -> Result<(WalkGraph, OsmExtract, BuildStats)> {
    import_full(opts, None)
}

pub fn import_full(opts: &OsmOptions, buildings: Option<&buildings::BuildingsRaw>) -> Result<(WalkGraph, OsmExtract, BuildStats)> {
    let obstacles = buildings.map(build::Obstacles::new);
    let mut stats = BuildStats::default();
    let t = Instant::now();
    let rels = read::read_relations(&opts.pbfs)?;
    (stats.relations_read, stats.secs_relations) = (rels.n_relations, t.elapsed().as_secs_f32());
    rss("relations");
    let t = Instant::now();
    let mut ways = read::read_ways(&opts.pbfs, &rels)?;
    (stats.ways_read, stats.secs_ways) = (ways.n_ways, t.elapsed().as_secs_f32());
    rss("ways");
    let t = Instant::now();
    let nodes = read::read_nodes(&opts.pbfs, &ways.node_ids, opts.bbox.as_ref())?;
    (stats.nodes_read, stats.secs_nodes) = (nodes.n_nodes, t.elapsed().as_secs_f32());
    rss("nodes");
    let t = Instant::now();
    ways.node_ids = Vec::new();
    let mut built = build::build_owned(rels, ways, nodes, opts.bbox.as_ref(), obstacles.as_ref(), stats)?;
    built.stats.secs_build = t.elapsed().as_secs_f32();
    rss("build");
    Ok((built.graph, built.extract, built.stats))
}

fn rss(phase: &str) {
    if std::env::var_os("KANTE_OSM_DEBUG").is_some() {
        if let Ok(s) = std::fs::read_to_string("/proc/self/status") {
            let get = |k: &str| s.lines().find(|l| l.starts_with(k)).and_then(|l| l.split_whitespace().nth(1)).and_then(|x| x.parse::<u64>().ok()).unwrap_or(0) / 1024;
            eprintln!("after {phase}: RSS {} MB, peak {} MB", get("VmRSS:"), get("VmHWM:"));
        }
    }
}

// ---------------------------------------------------------------- PBF reader

/// Three parallel passes over PBF files: relations → ways → nodes (first file wins on shared IDs).
pub mod read {
    use crate::tags::*;
    use anyhow::{Context, Result};
    use kante_core::geo::{BBox, LatLon};
    use kante_core::walk::*;
    use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::path::Path;
    use std::sync::atomic::{AtomicU64, Ordering};

    pub(crate) fn for_each_block<T: Send, P: AsRef<Path>>(pbfs: &[P], f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<Vec<T>> {
        let mut out = Vec::new();
        for pbf in pbfs {
            let pbf = pbf.as_ref();
            let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
            let res: Result<Vec<Option<T>>> = reader
                .par_bridge()
                .map(|blob| -> Result<Option<T>> {
                    match blob.with_context(|| format!("read {}", pbf.display()))?.decode()? {
                        BlobDecode::OsmData(block) => Ok(f(&block)),
                        _ => Ok(None),
                    }
                })
                .collect();
            out.extend(res?.into_iter().flatten());
        }
        Ok(out)
    }

    pub(crate) fn mtype(t: &RelMemberType) -> u8 {
        match t {
            RelMemberType::Node => 0,
            RelMemberType::Way => 1,
            RelMemberType::Relation => 2,
        }
    }

    pub struct RelRec {
        pub id: i64,
        pub class: WayClass,
        pub name: String,
        pub plat: Option<PlatInfo>,
        pub outers: Vec<i64>,
        pub inners: Vec<i64>,
    }

    pub struct StopArea {
        pub members: Vec<(u8, i64)>,
        pub modes: u8,
        pub uic_ref: u32,
        pub name: String,
    }

    #[derive(Default)]
    pub struct Relations {
        pub areas: Vec<RelRec>,
        pub stop_areas: Vec<StopArea>,
        pub route_modes: FxHashMap<(u8, i64), u8>,
        pub member_of: FxHashMap<i64, u32>,
        pub n_relations: u64,
    }

    pub fn read_relations<P: AsRef<Path>>(pbfs: &[P]) -> Result<Relations> {
        let chunks = for_each_block(pbfs, |block| {
            let (mut areas, mut stop_areas, mut route_modes_v, mut n) = (Vec::new(), Vec::new(), Vec::new(), 0u64);
            for r in block.groups().flat_map(|g| g.relations()) {
                n += 1;
                let t = Tags::collect(r.tags());
                match t.type_ {
                    "multipolygon" => {
                        let c = classify_way(&t, false, true);
                        if c.roles & R_AREA == 0 { continue; }
                        let (mut outers, mut inners) = (Vec::new(), Vec::new());
                        for m in r.members().filter(|m| m.member_type == RelMemberType::Way) {
                            if m.role().unwrap_or("") == "inner" { inners.push(m.member_id); } else { outers.push(m.member_id); }
                        }
                        if !outers.is_empty() && outers.len() + inners.len() <= 4000 {
                            areas.push(RelRec {
                                id: r.id(), class: c, name: t.name.to_string(),
                                plat: (c.roles & R_PLATFORM != 0).then(|| plat_info(&t)), outers, inners,
                            });
                        }
                    }
                    "public_transport" if t.public_transport == "stop_area" => {
                        let members = r.members().take(2000).map(|m| (mtype(&m.member_type), m.member_id)).collect();
                        stop_areas.push((r.id(), StopArea { members, modes: mode_hints(&t), uic_ref: t.uic_ref.trim().parse().unwrap_or(0), name: t.name.to_string() }));
                    }
                    "route" => {
                        let m = route_modes(t.route);
                        if m != 0 {
                            for mem in r.members() {
                                let role = mem.role().unwrap_or("");
                                if role.starts_with("platform") || role.starts_with("stop") {
                                    route_modes_v.push(((mtype(&mem.member_type), mem.member_id), m));
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            (n > 0).then_some((areas, stop_areas, route_modes_v, n))
        })?;
        let (mut out, mut stop_areas) = (Relations::default(), Vec::new());
        for (areas, sas, rms, n) in chunks {
            out.n_relations += n;
            out.areas.extend(areas);
            stop_areas.extend(sas);
            for (k, m) in rms { *out.route_modes.entry(k).or_insert(0) |= m; }
        }
        out.areas.sort_by_key(|r| r.id);
        out.areas.dedup_by_key(|r| r.id);
        stop_areas.sort_by_key(|r| r.0);
        stop_areas.dedup_by_key(|r| r.0);
        out.stop_areas = stop_areas.into_iter().map(|r| r.1).collect();
        for (i, r) in out.areas.iter().enumerate() {
            for &w in r.outers.iter().chain(&r.inners) { out.member_of.entry(w).or_insert(i as u32); }
        }
        Ok(out)
    }

    pub const NO_IDX: u32 = u32::MAX;

    #[derive(Clone, Debug)]
    pub struct WayRec {
        pub id: i64,
        pub class: WayClass,
        pub name: u32,
        pub refs_off: u32,
        pub refs_len: u32,
        pub plat: u32,
        pub rel: u32,
        pub lift: u32,
        pub closed: bool,
    }

    #[derive(Default)]
    pub struct Ways {
        pub recs: Vec<WayRec>,
        pub refs: Vec<u32>,
        pub names: Vec<String>,
        pub plats: Vec<PlatInfo>,
        pub lift_levels: Vec<Vec<Level2>>,
        pub node_ids: Vec<i64>,
        pub n_ways: u64,
    }

    impl Ways {
        #[inline]
        pub fn refs_of(&self, w: &WayRec) -> &[u32] {
            &self.refs[w.refs_off as usize..(w.refs_off + w.refs_len) as usize]
        }
    }

    struct WayChunk {
        first_id: i64,
        recs: Vec<WayRec>,
        refs: Vec<i64>,
        names: Vec<String>,
        plats: Vec<PlatInfo>,
        lift_levels: Vec<Vec<Level2>>,
        n: u64,
    }

    pub fn read_ways<P: AsRef<Path>>(pbfs: &[P], rels: &Relations) -> Result<Ways> {
        let read = |block: &PrimitiveBlock| {
            let mut ch = WayChunk { first_id: i64::MAX, recs: Vec::new(), refs: Vec::new(), names: vec![String::new()], plats: Vec::new(), lift_levels: Vec::new(), n: 0 };
            for w in block.groups().flat_map(|g| g.ways()) {
                ch.n += 1;
                ch.first_id = ch.first_id.min(w.id());
                let member = rels.member_of.get(&w.id()).copied();
                let t = Tags::collect(w.tags());
                if member.is_none() && t.highway.is_empty() && t.railway.is_empty() && t.public_transport.is_empty() && t.indoor.is_empty() && t.building_part.is_empty() && t.room.is_empty() {
                    continue;
                }
                let raw = w.raw_refs();
                if !(2..=20_000).contains(&raw.len()) { continue; }
                let refs_off = ch.refs.len() as u32;
                let (mut id, mut prev) = (0i64, i64::MIN);
                for &d in raw {
                    id += d;
                    if id != prev { ch.refs.push(id); }
                    prev = id;
                }
                let n = ch.refs.len() as u32 - refs_off;
                let closed = n >= 4 && ch.refs[refs_off as usize] == *ch.refs.last().unwrap();
                let (mut class, mut name, mut rel) = (classify_way(&t, closed, false), t.name, NO_IDX);
                if let Some(ri) = member {
                    rel = ri;
                    class.roles |= R_MEMBER;
                    if class.roles & R_WALK == 0 {
                        let rc = &rels.areas[ri as usize].class;
                        if rc.roles & R_WALK != 0 {
                            class = WayClass { roles: (class.roles & !R_AREA) | R_WALK | R_INHERITED, kind: rc.kind, flags: rc.flags, level: rc.level, incline: 0, step_count: 0, layer: rc.layer };
                            name = &rels.areas[ri as usize].name;
                        }
                    }
                }
                if class.roles == 0 || n < 2 {
                    ch.refs.truncate(refs_off as usize);
                    continue;
                }
                let name_idx = if name.is_empty() || name.len() > 200 { 0 } else { ch.names.push(name.to_string()); ch.names.len() as u32 - 1 };
                let plat = if class.roles & (R_PLATFORM | R_PLATFORM_EDGE) != 0 { ch.plats.push(plat_info(&t)); ch.plats.len() as u32 - 1 } else { NO_IDX };
                let lift = if class.roles & R_LIFT != 0 { ch.lift_levels.push(parse_levels(t.level)); ch.lift_levels.len() as u32 - 1 } else { NO_IDX };
                ch.recs.push(WayRec { id: w.id(), class, name: name_idx, refs_off, refs_len: n, plat, rel, lift, closed });
            }
            (ch.n > 0).then_some(ch)
        };
        let mut chunks = Vec::new();
        for pbf in pbfs {
            let mut c = for_each_block(std::slice::from_ref(pbf), read)?;
            c.sort_by_key(|c| c.first_id);
            chunks.extend(c);
        }
        let mut out = Ways { names: vec![String::new()], ..Default::default() };
        let mut name_ix: FxHashMap<String, u32> = FxHashMap::default();
        let total_refs: usize = chunks.iter().map(|c| c.refs.len()).sum();
        anyhow::ensure!(total_refs < u32::MAX as usize, "too many way nodes");
        let mut refs64 = Vec::with_capacity(total_refs);
        for ch in chunks {
            out.n_ways += ch.n;
            let (ro, po, lo) = (refs64.len() as u32, out.plats.len() as u32, out.lift_levels.len() as u32);
            refs64.extend_from_slice(&ch.refs);
            let name_map: Vec<u32> = ch.names.into_iter().enumerate().map(|(i, s)| {
                if i == 0 { 0 } else if let Some(&x) = name_ix.get(&s) { x } else {
                    let x = out.names.len() as u32;
                    out.names.push(s.clone());
                    name_ix.insert(s, x);
                    x
                }
            }).collect();
            out.plats.extend(ch.plats);
            out.lift_levels.extend(ch.lift_levels);
            for mut r in ch.recs {
                r.refs_off += ro;
                r.name = name_map[r.name as usize];
                if r.plat != NO_IDX { r.plat += po; }
                if r.lift != NO_IDX { r.lift += lo; }
                out.recs.push(r);
            }
        }
        out.recs.sort_by_key(|r| r.id);
        out.recs.dedup_by_key(|r| r.id);
        let mut ids = refs64.clone();
        ids.par_sort_unstable();
        ids.dedup();
        ids.shrink_to_fit();
        anyhow::ensure!(ids.len() < u32::MAX as usize - 1, "too many nodes");
        out.refs = refs64.par_iter().map(|id| ids.binary_search(id).unwrap() as u32).collect();
        out.node_ids = ids;
        Ok(out)
    }

    #[derive(Clone, Debug)]
    pub struct NodeTag {
        pub idx: u32,
        pub class: NodeClass,
        pub levels: Vec<Level2>,
    }

    pub struct StopNode {
        pub id: i64,
        pub pos: LatLon,
        pub kind: PlatformKind,
        pub info: PlatInfo,
    }

    pub struct Nodes {
        pub coords: Vec<LatLon>,
        pub tags: Vec<NodeTag>,
        pub stops: Vec<StopNode>,
        pub n_nodes: u64,
    }

    pub(crate) const UNSET: u64 = u64::MAX;

    #[inline]
    pub(crate) fn pack_coord(lat: i32, lon: i32) -> u64 {
        ((lat as u32 as u64) << 32) | lon as u32 as u64
    }

    #[inline]
    pub(crate) fn unpack_coord(v: u64) -> LatLon {
        if v == UNSET {
            LatLon::NONE
        } else {
            LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 }
        }
    }

    struct Lookup<'a> { ids: &'a [i64], cur: usize, last: i64 }

    impl Lookup<'_> {
        #[inline]
        fn find(&mut self, id: i64) -> Option<usize> {
            if self.cur == usize::MAX || id < self.last {
                self.cur = self.ids.partition_point(|&x| x < id);
            } else {
                let mut steps = 0;
                while self.cur < self.ids.len() && self.ids[self.cur] < id {
                    self.cur += 1;
                    steps += 1;
                    if steps > 32 {
                        self.cur += self.ids[self.cur..].partition_point(|&x| x < id);
                        break;
                    }
                }
            }
            self.last = id;
            (self.cur < self.ids.len() && self.ids[self.cur] == id).then_some(self.cur)
        }
    }

    pub fn read_nodes<P: AsRef<Path>>(pbfs: &[P], node_ids: &[i64], bbox: Option<&BBox>) -> Result<Nodes> {
        #[allow(clippy::too_many_arguments)]
        #[inline]
        fn one<'a>(
            id: i64, lat: i32, lon: i32, it: impl Iterator<Item = (&'a str, &'a str)>,
            lk: &mut Lookup, coords: &[AtomicU64], bbox: Option<&BBox>,
            tags: &mut Vec<NodeTag>, stops: &mut Vec<StopNode>, n: &mut u64,
        ) {
            *n += 1;
            let packed = pack_coord(lat, lon);
            let found = lk.find(id).filter(|&i| coords[i].compare_exchange(UNSET, packed, Ordering::Relaxed, Ordering::Relaxed).is_ok());
            let mut it = it.peekable();
            if it.peek().is_none() { return; }
            let t = Tags::collect(it);
            if let Some(kind) = node_platform_kind(&t) {
                let pos = LatLon { lat, lon };
                if bbox.is_none_or(|b| b.contains(&pos)) {
                    stops.push(StopNode { id, pos, kind, info: plat_info(&t) });
                }
            }
            if let Some(i) = found {
                let class = classify_node(&t);
                if class != NodeClass::default() {
                    let levels = if class.nf & NF_ELEVATOR != 0 { parse_levels(t.level) } else { Vec::new() };
                    tags.push(NodeTag { idx: i as u32, class, levels });
                }
            }
        }
        let coords: Vec<AtomicU64> = (0..node_ids.len()).into_par_iter().map(|_| AtomicU64::new(UNSET)).collect();
        let chunks = for_each_block(pbfs, |block| {
            let (mut tags, mut stops, mut n) = (Vec::new(), Vec::new(), 0u64);
            let mut lk = Lookup { ids: node_ids, cur: usize::MAX, last: i64::MIN };
            for g in block.groups() {
                for nd in g.dense_nodes() { one(nd.id(), nd.decimicro_lat(), nd.decimicro_lon(), nd.tags(), &mut lk, &coords, bbox, &mut tags, &mut stops, &mut n); }
                for nd in g.nodes() { one(nd.id(), nd.decimicro_lat(), nd.decimicro_lon(), nd.tags(), &mut lk, &coords, bbox, &mut tags, &mut stops, &mut n); }
            }
            (n > 0).then_some((tags, stops, n))
        })?;
        let (mut tags, mut stops, mut n_nodes) = (Vec::new(), Vec::new(), 0u64);
        for (ts, ss, n) in chunks {
            n_nodes += n;
            tags.extend(ts);
            stops.extend(ss);
        }
        tags.sort_by_key(|t| t.idx);
        tags.dedup_by_key(|t| t.idx);
        stops.sort_by_key(|s| s.id);
        stops.dedup_by_key(|s| s.id);
        let coords = coords.into_par_iter().map(|a| unpack_coord(a.into_inner())).collect();
        Ok(Nodes { coords, tags, stops, n_nodes })
    }
}

// ---------------------------------------------------------------- PBF clipper

/// Cuts a neighbouring region's PBF extract down to discs around stops (`kante clip`).
pub mod clip {
    use crate::read::mtype;
    use anyhow::{bail, Context, Result};
    use kante_core::geo::LatLon;
    use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::io::Write;
    use std::path::Path;

    pub struct Discs {
        cell_m: f64,
        cells: FxHashMap<(i32, i32), Vec<(LatLon, f32)>>,
    }

    impl Discs {
        pub fn new(discs: impl IntoIterator<Item = (LatLon, f32)>) -> Discs {
            let discs: Vec<_> = discs.into_iter().filter(|(p, r)| !p.is_none() && *r > 0.0).collect();
            let cell_m = discs.iter().map(|d| d.1 as f64).fold(100.0, f64::max);
            let mut cells: FxHashMap<(i32, i32), Vec<(LatLon, f32)>> = FxHashMap::default();
            for (p, r) in discs {
                cells.entry(cell(&p, cell_m)).or_default().push((p, r));
            }
            Discs { cell_m, cells }
        }
        pub fn is_empty(&self) -> bool { self.cells.is_empty() }
        pub fn contains(&self, p: &LatLon) -> bool {
            let (cx, cy) = cell(p, self.cell_m);
            (-2..=2).any(|dx| (-1..=1).any(|dy| self.cells.get(&(cx + dx, cy + dy)).is_some_and(|v| v.iter().any(|(c, r)| c.dist_m(p) <= *r))))
        }
    }

    fn cell(p: &LatLon, cell_m: f64) -> (i32, i32) {
        let lat = p.lat_deg();
        let (x, y) = (p.lon_deg() * 111_320.0 * lat.to_radians().cos(), lat * 111_320.0);
        ((x / cell_m).floor() as i32, (y / cell_m).floor() as i32)
    }

    fn used<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
        tags.into_iter().any(|(k, _)| {
            matches!(k, "highway" | "railway" | "public_transport" | "indoor" | "building" | "building:part" | "room" | "area:highway" | "opening_hours" | "leisure" | "shop" | "amenity" | "route" | "aerialway")
        })
    }

    fn completes<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
        let (mut mp, mut kind) = (false, false);
        for (k, v) in tags {
            match k {
                "type" => mp = v == "multipolygon",
                "highway" | "railway" | "public_transport" | "building" | "building:part" | "indoor" | "area:highway" | "amenity" | "leisure" | "man_made" | "tourism" | "shop" | "room" | "opening_hours" => kind = true,
                _ => {}
            }
        }
        mp && kind
    }

    #[derive(Debug, Default)]
    pub struct ClipStats {
        pub nodes_read: u64,
        pub nodes: u64,
        pub ways: u64,
        pub relations: u64,
        pub bytes: u64,
    }

    fn blocks<T: Send>(pbf: &Path, mut each: impl FnMut(T) -> Result<()>, f: impl Fn(&PrimitiveBlock) -> T + Sync + Send) -> Result<()> {
        let mut reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
        loop {
            let batch: Vec<_> = reader.by_ref().take(256).map(|b| b.with_context(|| format!("read {}", pbf.display()))).collect::<Result<_>>()?;
            if batch.is_empty() { return Ok(()); }
            let out: Vec<Option<T>> = batch
                .par_iter()
                .map(|b| Ok(match b.decode()? { BlobDecode::OsmData(block) => Some(f(&block)), _ => None }))
                .collect::<Result<_>>()?;
            for x in out.into_iter().flatten() { each(x)?; }
        }
    }

    fn is_sorted(pbf: &Path) -> Result<bool> {
        let mut reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
        let Some(b) = reader.next().transpose()? else { return Ok(false) };
        Ok(matches!(b.decode()?, BlobDecode::OsmHeader(h) if h.optional_features().iter().any(|x| x == "Sort.Type_then_ID")))
    }

    fn sorted_unique(mut v: Vec<i64>) -> Vec<i64> { v.par_sort_unstable(); v.dedup(); v }
    fn has(set: &[i64], id: i64) -> bool { set.binary_search(&id).is_ok() }

    pub fn clip(pbf: &Path, discs: &Discs, out: &Path) -> Result<ClipStats> {
        let mut st = ClipStats::default();
        if discs.is_empty() { bail!("no stops to cut {} round", pbf.display()); }
        let mut inside = Vec::new();
        blocks(pbf, |(n, ids)| { st.nodes_read += n; inside.extend(ids); Ok(()) }, |block| {
            let (mut n, mut ids) = (0u64, Vec::new());
            for g in block.groups() {
                for x in g.dense_nodes() { n += 1; if discs.contains(&LatLon { lat: x.decimicro_lat(), lon: x.decimicro_lon() }) { ids.push(x.id()); } }
                for x in g.nodes() { n += 1; if discs.contains(&LatLon { lat: x.decimicro_lat(), lon: x.decimicro_lon() }) { ids.push(x.id()); } }
            }
            (n, ids)
        })?;
        let inside = sorted_unique(inside);

        let (mut touch, mut ways, mut refs) = (Vec::new(), Vec::new(), Vec::new());
        blocks(pbf, |(t, w, r)| { touch.extend(t); ways.extend(w); refs.extend(r); Ok(()) }, |block| {
            let (mut t, mut w, mut r) = (Vec::new(), Vec::new(), Vec::new());
            for x in block.groups().flat_map(|g| g.ways()) {
                if x.refs().any(|id| has(&inside, id)) {
                    t.push(x.id());
                    if used(x.tags()) { w.push(x.id()); r.extend(x.refs()); }
                }
            }
            (t, w, r)
        })?;
        let (touch, mut ways) = (sorted_unique(touch), sorted_unique(ways));

        let (mut rels, mut more_ways) = (Vec::new(), Vec::new());
        blocks(pbf, |(r, w)| { rels.extend(r); more_ways.extend(w); Ok(()) }, |block| {
            let (mut r, mut w) = (Vec::new(), Vec::new());
            for x in block.groups().flat_map(|g| g.relations()) {
                let kept = x.members().any(|m| match m.member_type {
                    RelMemberType::Node => has(&inside, m.member_id),
                    RelMemberType::Way => has(&touch, m.member_id),
                    RelMemberType::Relation => false,
                });
                if kept {
                    r.push(x.id());
                    if completes(x.tags()) && x.members().len() <= 4000 {
                        w.extend(x.members().filter(|m| m.member_type == RelMemberType::Way && !has(&ways, m.member_id)).map(|m| m.member_id));
                    }
                }
            }
            (r, w)
        })?;
        let (rels, more_ways) = (sorted_unique(rels), sorted_unique(more_ways));

        if !more_ways.is_empty() {
            blocks(pbf, |r| { refs.extend(r); Ok(()) }, |block| {
                block.groups().flat_map(|g| g.ways()).filter(|x| has(&more_ways, x.id())).flat_map(|x| x.refs()).collect::<Vec<_>>()
            })?;
            ways.extend_from_slice(&more_ways);
            ways = sorted_unique(ways);
        }
        drop((inside, touch));
        let nodes = sorted_unique(refs);

        let part = out.with_extension("pbf.part");
        if let Some(dir) = out.parent() { std::fs::create_dir_all(dir)?; }
        let mut w = PbfWriter::create(&part)?;
        w.header(is_sorted(pbf)?)?;
        type EncodedBlock = (Option<(usize, Vec<u8>)>, (u64, u64, u64));
        blocks(
            pbf,
            |(block, n): EncodedBlock| {
                (st.nodes, st.ways, st.relations) = (st.nodes + n.0, st.ways + n.1, st.relations + n.2);
                match block {
                    Some((raw, z)) => w.blob("OSMData", raw, &z),
                    None => Ok(()),
                }
            },
            |block| {
                let (b, n) = encode_kept(block, discs, &nodes, &ways, &rels);
                (b.map(|b| (b.len(), zlib(&b))), n)
            },
        )?;
        st.bytes = w.finish()?;
        std::fs::rename(&part, out).with_context(|| format!("rename {} to {}", part.display(), out.display()))?;
        Ok(st)
    }

    fn encode_kept(block: &PrimitiveBlock, discs: &Discs, nodes: &[i64], ways: &[i64], rels: &[i64]) -> (Option<Vec<u8>>, (u64, u64, u64)) {
        let mut b = BlockWriter::default();
        let kept = |id: i64, lat: i32, lon: i32, tagged: bool| has(nodes, id) || (tagged && discs.contains(&LatLon { lat, lon }));
        for g in block.groups() {
            for x in g.dense_nodes() { if kept(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags().next().is_some()) { b.node(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags()); } }
            for x in g.nodes() { if kept(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags().next().is_some()) { b.node(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags()); } }
            for x in g.ways() { if has(ways, x.id()) { b.way(x.id(), x.refs(), x.tags()); } }
            for x in g.relations() { if has(rels, x.id()) { b.relation(x.id(), x.members().map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap_or(""))), x.tags()); } }
        }
        let n = (b.nodes.id.len() as u64, b.n_ways, b.n_rels);
        (b.finish(), n)
    }

    fn varint(buf: &mut Vec<u8>, mut v: u64) {
        while v >= 0x80 { buf.push(v as u8 | 0x80); v >>= 7; }
        buf.push(v as u8);
    }
    fn key(buf: &mut Vec<u8>, field: u32, wire: u32) { varint(buf, ((field << 3) | wire) as u64); }
    fn zigzag(v: i64) -> u64 { ((v << 1) ^ (v >> 63)) as u64 }
    fn bytes(buf: &mut Vec<u8>, field: u32, data: &[u8]) {
        key(buf, field, 2);
        varint(buf, data.len() as u64);
        buf.extend_from_slice(data);
    }
    fn packed(buf: &mut Vec<u8>, field: u32, vals: impl Iterator<Item = u64>) {
        let mut tmp = Vec::new();
        for v in vals { varint(&mut tmp, v); }
        if !tmp.is_empty() { bytes(buf, field, &tmp); }
    }
    fn deltas(vals: &[i64]) -> impl Iterator<Item = u64> + '_ {
        let mut prev = 0i64;
        vals.iter().map(move |&v| { let d = zigzag(v - prev); prev = v; d })
    }

    #[derive(Default)]
    struct Dense { id: Vec<i64>, lat: Vec<i64>, lon: Vec<i64>, keys_vals: Vec<u32> }

    #[derive(Default)]
    struct BlockWriter {
        strings: Vec<Vec<u8>>,
        index: FxHashMap<Vec<u8>, u32>,
        nodes: Dense,
        ways: Vec<u8>,
        rels: Vec<u8>,
        n_ways: u64,
        n_rels: u64,
    }

    impl BlockWriter {
        fn s(&mut self, s: &str) -> u32 {
            if self.strings.is_empty() { self.strings.push(Vec::new()); }
            if let Some(&i) = self.index.get(s.as_bytes()) { return i; }
            let i = self.strings.len() as u32;
            self.strings.push(s.as_bytes().to_vec());
            self.index.insert(s.as_bytes().to_vec(), i);
            i
        }
        fn node<'a>(&mut self, id: i64, lat: i32, lon: i32, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            self.nodes.id.push(id);
            self.nodes.lat.push(lat as i64);
            self.nodes.lon.push(lon as i64);
            for (k, v) in tags {
                let (k, v) = (self.s(k), self.s(v));
                self.nodes.keys_vals.extend([k, v]);
            }
            self.nodes.keys_vals.push(0);
        }
        fn tags<'a>(&mut self, m: &mut Vec<u8>, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            let (mut ks, mut vs) = (Vec::new(), Vec::new());
            for (k, v) in tags { ks.push(self.s(k) as u64); vs.push(self.s(v) as u64); }
            packed(m, 2, ks.into_iter());
            packed(m, 3, vs.into_iter());
        }
        fn way<'a>(&mut self, id: i64, refs: impl Iterator<Item = i64>, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            let mut m = Vec::new();
            key(&mut m, 1, 0);
            varint(&mut m, id as u64);
            self.tags(&mut m, tags);
            let refs: Vec<i64> = refs.collect();
            packed(&mut m, 8, deltas(&refs));
            bytes(&mut self.ways, 3, &m);
            self.n_ways += 1;
        }
        fn relation<'a>(&mut self, id: i64, members: impl Iterator<Item = (u8, i64, &'a str)>, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            let mut m = Vec::new();
            key(&mut m, 1, 0);
            varint(&mut m, id as u64);
            self.tags(&mut m, tags);
            let (mut roles, mut ids, mut types) = (Vec::new(), Vec::new(), Vec::new());
            for (t, id, role) in members { roles.push(self.s(role) as u64); ids.push(id); types.push(t as u64); }
            packed(&mut m, 8, roles.into_iter());
            packed(&mut m, 9, deltas(&ids));
            packed(&mut m, 10, types.into_iter());
            bytes(&mut self.rels, 4, &m);
            self.n_rels += 1;
        }
        fn finish(mut self) -> Option<Vec<u8>> {
            if self.nodes.id.is_empty() && self.ways.is_empty() && self.rels.is_empty() { return None; }
            self.s("");
            let mut table = Vec::new();
            for s in &self.strings { bytes(&mut table, 1, s); }
            let mut block = Vec::new();
            bytes(&mut block, 1, &table);
            if !self.nodes.id.is_empty() {
                let d = &self.nodes;
                let mut dense = Vec::new();
                packed(&mut dense, 1, deltas(&d.id));
                packed(&mut dense, 8, deltas(&d.lat));
                packed(&mut dense, 9, deltas(&d.lon));
                packed(&mut dense, 10, d.keys_vals.iter().map(|&x| x as u64));
                let mut group = Vec::new();
                bytes(&mut group, 2, &dense);
                bytes(&mut block, 2, &group);
            }
            if !self.ways.is_empty() { bytes(&mut block, 2, &self.ways); }
            if !self.rels.is_empty() { bytes(&mut block, 2, &self.rels); }
            Some(block)
        }
    }

    fn zlib(raw: &[u8]) -> Vec<u8> {
        let mut z = flate2::write::ZlibEncoder::new(Vec::with_capacity(raw.len() / 3), flate2::Compression::default());
        z.write_all(raw).expect("writing to memory");
        z.finish().expect("writing to memory")
    }

    pub struct PbfWriter {
        out: std::io::BufWriter<std::fs::File>,
        bytes: u64,
    }

    impl PbfWriter {
        fn create(path: &Path) -> Result<PbfWriter> {
            Ok(PbfWriter { out: std::io::BufWriter::new(std::fs::File::create(path).with_context(|| format!("create {}", path.display()))?), bytes: 0 })
        }
        fn blob(&mut self, kind: &str, raw: usize, z: &[u8]) -> Result<()> {
            let (mut blob, mut head) = (Vec::new(), Vec::new());
            key(&mut blob, 2, 0);
            varint(&mut blob, raw as u64);
            bytes(&mut blob, 3, z);
            bytes(&mut head, 1, kind.as_bytes());
            key(&mut head, 3, 0);
            varint(&mut head, blob.len() as u64);
            self.out.write_all(&(head.len() as u32).to_be_bytes())?;
            self.out.write_all(&head)?;
            self.out.write_all(&blob)?;
            self.bytes += 4 + head.len() as u64 + blob.len() as u64;
            Ok(())
        }
        fn header(&mut self, sorted: bool) -> Result<()> {
            let mut h = Vec::new();
            bytes(&mut h, 4, b"OsmSchema-V0.6");
            bytes(&mut h, 4, b"DenseNodes");
            if sorted { bytes(&mut h, 5, b"Sort.Type_then_ID"); }
            bytes(&mut h, 16, b"kante clip");
            self.blob("OSMHeader", h.len(), &zlib(&h))
        }
        #[cfg(test)]
        fn data(&mut self, block: &[u8]) -> Result<()> { self.blob("OSMData", block.len(), &zlib(block)) }
        fn finish(mut self) -> Result<u64> { self.out.flush()?; Ok(self.bytes) }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn write_pbf(path: &Path, b: BlockWriter) {
            let mut w = PbfWriter::create(path).unwrap();
            w.header(true).unwrap();
            w.data(&b.finish().unwrap()).unwrap();
            w.finish().unwrap();
        }

        #[test]
        fn writes_clips_and_merges_pbfs() {
            let dir = std::env::temp_dir().join(format!("kante-clip-{}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();

            // Round-trip via osmpbf
            let path = dir.join("t.osm.pbf");
            let mut b = BlockWriter::default();
            b.node(5, 471_234_567, 85_432_100, [("highway", "bus_stop"), ("name", "Dorf")].into_iter());
            b.node(9, -10, 20, std::iter::empty());
            b.node(12, 471_234_600, 85_432_000, [("entrance", "main")].into_iter());
            b.way(100, [5i64, 9, 12, 5].into_iter(), [("highway", "footway")].into_iter());
            b.relation(7, [(1u8, 100i64, "outer"), (0, 5, "platform")].into_iter(), [("type", "multipolygon"), ("highway", "pedestrian")].into_iter());
            write_pbf(&path, b);
            let (mut nodes, mut ways, mut rels) = (Vec::new(), Vec::new(), Vec::new());
            osmpbf::ElementReader::from_path(&path).unwrap().for_each(|e| match e {
                osmpbf::Element::DenseNode(n) => nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>())),
                osmpbf::Element::Node(n) => nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags().map(|(k, v)| format!("{k}={v}")).collect())),
                osmpbf::Element::Way(w) => ways.push((w.id(), w.refs().collect::<Vec<_>>(), w.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>())),
                osmpbf::Element::Relation(r) => rels.push((
                    r.id(),
                    r.members().map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap().to_string())).collect::<Vec<_>>(),
                    r.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>(),
                )),
            }).unwrap();
            assert_eq!(nodes, vec![(5, 471_234_567, 85_432_100, vec!["highway=bus_stop".into(), "name=Dorf".into()]), (9, -10, 20, vec![]), (12, 471_234_600, 85_432_000, vec!["entrance=main".into()])]);
            assert_eq!(ways, vec![(100, vec![5, 9, 12, 5], vec!["highway=footway".into()])]);
            assert_eq!(rels, vec![(7, vec![(1, 100, "outer".into()), (0, 5, "platform".into())], vec!["type=multipolygon".into(), "highway=pedestrian".into()])]);

            // Clip to discs
            let mut b = BlockWriter::default();
            b.node(5, 471_234_567, 85_432_100, std::iter::empty());
            b.node(9, 471_334_567, 85_432_100, std::iter::empty());
            b.node(99, 481_234_567, 85_432_100, [("amenity", "bench")].into_iter());
            b.way(100, [5, 9].into_iter(), [("highway", "footway")].into_iter());
            b.way(101, [99, 99].into_iter(), [("highway", "footway")].into_iter());
            b.way(102, [5, 9].into_iter(), [("landuse", "grass")].into_iter());
            b.relation(7, [(1, 100, "")].into_iter(), [("type", "route")].into_iter());
            let (src, out) = (dir.join("src.osm.pbf"), dir.join("out.osm.pbf"));
            write_pbf(&src, b);
            let st = clip(&src, &Discs::new([(LatLon { lat: 471_234_000, lon: 85_432_000 }, 500.0)]), &out).unwrap();
            assert_eq!((st.nodes, st.ways, st.relations), (2, 1, 1));

            // Disc containment
            let d = Discs::new([(LatLon::from_deg(47.0, 9.0), 3000.0), (LatLon::from_deg(45.5, 9.2), 500.0)]);
            assert!(d.contains(&LatLon::from_deg(47.02, 9.0)) && !d.contains(&LatLon::from_deg(47.03, 9.0)));
            assert!(d.contains(&LatLon::from_deg(47.0, 9.035)) && !d.contains(&LatLon::from_deg(47.0, 9.045)));
            assert!(d.contains(&LatLon::from_deg(45.503, 9.2)) && !d.contains(&LatLon::from_deg(45.506, 9.2)));

            // Overlapping extracts read as one
            let write_net = |name: &str, ns: &[(i64, i32)], ws: &[(i64, &[i64])]| {
                let mut b = BlockWriter::default();
                for &(id, lon) in ns { b.node(id, 470_000_000, lon, std::iter::empty()); }
                for &(id, refs) in ws { b.way(id, refs.iter().copied(), [("highway", "footway")].into_iter()); }
                let p = dir.join(name);
                write_pbf(&p, b);
                p
            };
            let lon = |id: i64| 90_000_000 + id as i32 * 16_000;
            let a = write_net("a.osm.pbf", &[(1, lon(1)), (2, lon(2)), (3, lon(3))], &[(10, &[1, 2, 3])]);
            let b = write_net("b.osm.pbf", &[(1, lon(1)), (2, lon(2)), (3, lon(3)), (4, lon(4))], &[(10, &[1, 2, 3]), (11, &[3, 4])]);
            let one = write_net("one.osm.pbf", &[(1, lon(1)), (2, lon(2)), (3, lon(3)), (4, lon(4))], &[(10, &[1, 2, 3]), (11, &[3, 4])]);
            let (g2, _) = crate::import(&crate::OsmOptions { pbfs: vec![a, b], bbox: None }).unwrap();
            let (g1, _) = crate::import(&crate::OsmOptions { pbfs: vec![one], bbox: None }).unwrap();
            assert!(!g1.edges.is_empty());
            assert_eq!((g2.nodes.len(), g2.edges.len(), &g2.edge_way, &g2.way_ids), (g1.nodes.len(), g1.edges.len(), &g1.edge_way, &g1.way_ids));

            // First file wins
            let new = write_net("new.osm.pbf", &[(1, 90_000_000), (2, 90_016_000), (3, 90_032_000)], &[(10, &[1, 2, 3])]);
            let old = write_net("old.osm.pbf", &[(1, 90_000_000), (2, 90_020_000), (4, 90_048_000)], &[(5, &[2, 4]), (10, &[1, 2])]);
            let rd = |pbfs: &[&Path]| {
                let rels = crate::read::read_relations(pbfs).unwrap();
                let ways = crate::read::read_ways(pbfs, &rels).unwrap();
                let nodes = crate::read::read_nodes(pbfs, &ways.node_ids, None).unwrap();
                let w = ways.recs.iter().find(|r| r.id == 10).unwrap();
                let refs: Vec<i64> = ways.refs_of(w).iter().map(|&i| ways.node_ids[i as usize]).collect();
                let i2 = ways.node_ids.binary_search(&2).unwrap();
                (refs, nodes.coords[i2].lon, ways.recs.iter().filter(|r| r.id == 10).count())
            };
            for _ in 0..3 {
                assert_eq!(rd(&[&new, &old]), (vec![1, 2, 3], 90_016_000, 1));
                assert_eq!(rd(&[&old, &new]), (vec![1, 2], 90_020_000, 1));
            }
            std::fs::remove_dir_all(&dir).ok();
        }
    }
}

// ---------------------------------------------------------------- stats & self-checks

/// Import statistics, structural invariant checks, and a simple test Dijkstra.
pub mod stats {
    use kante_core::geo::{project_on_segment, BBox, LatLon};
    use kante_core::walk::*;
    use kante_core::Dsu;
    use std::collections::{BTreeMap, BinaryHeap};
    use std::fmt::Write;

    pub const KIND_NAMES: [&str; 12] =
        ["Footway", "Sidewalk", "Crossing", "Path", "Pedestrian", "Steps", "Escalator", "Lift", "Corridor", "Platform", "Road", "RoadBusy"];

    pub fn level_str(l: Level2) -> String {
        if l == LEVEL_NONE { "-".into() } else if l % 2 == 0 { format!("{}", l / 2) } else { format!("{:.1}", l as f32 / 2.0) }
    }

    pub fn edge_in_box(g: &WalkGraph, e: u32, b: &BBox) -> bool {
        g.edge_geom(e).iter().any(|p| b.contains(p))
    }

    pub struct Components {
        pub comp: Vec<u32>,
        pub edges: Vec<u32>,
        pub len_m: Vec<f64>,
    }

    pub fn components(g: &WalkGraph) -> Components {
        let n = g.nodes.len();
        let mut dsu = Dsu::new(n);
        for e in &g.edges { dsu.union(e.a, e.b); }
        let (mut id, mut comp, mut k) = (vec![u32::MAX; n], vec![0u32; n], 0u32);
        for i in 0..n as u32 {
            let r = dsu.find(i) as usize;
            if id[r] == u32::MAX { id[r] = k; k += 1; }
            comp[i as usize] = id[r];
        }
        let (mut edges, mut len_m) = (vec![0u32; k as usize], vec![0f64; k as usize]);
        for (ei, e) in g.edges.iter().enumerate() {
            let c = comp[e.a as usize] as usize;
            edges[c] += 1;
            len_m[c] += g.edge_len_m(ei as u32) as f64;
        }
        Components { comp, edges, len_m }
    }

    pub fn report(g: &WalkGraph, x: &OsmExtract, bbox: Option<&BBox>, list_platforms: bool) -> String {
        let mut s = String::new();
        let sel: Vec<u32> = (0..g.edges.len() as u32).filter(|&e| bbox.is_none_or(|b| edge_in_box(g, e, b))).collect();
        let (mut n_kind, mut m_kind) = ([0u64; 12], [0f64; 12]);
        let mut lv_hist: BTreeMap<(i16, i16), (u64, f64)> = BTreeMap::new();
        let (mut area_e, mut esc_ab, mut esc_ba, mut esc_both, mut esc_up) = (0u64, 0, 0, 0, 0);
        let (mut steps_e, mut steps_total, mut steps_up, mut steps_ramp) = (0u64, 0, 0, 0);
        let (mut with_lv, mut indoor, mut wc_no, mut wc_yes, mut rough) = (0u64, 0, 0, 0, 0);
        for &ei in &sel {
            let (e, len) = (&g.edges[ei as usize], g.edge_len_m(ei) as f64);
            n_kind[e.kind as usize] += 1;
            m_kind[e.kind as usize] += len;
            area_e += (e.flags & EF_AREA != 0) as u64;
            indoor += (e.flags & EF_INDOOR != 0) as u64;
            wc_no += (e.flags & EF_WHEELCHAIR_NO != 0) as u64;
            wc_yes += (e.flags & EF_WHEELCHAIR_YES != 0) as u64;
            rough += (e.flags & EF_ROUGH != 0) as u64;
            with_lv += (e.level_a != LEVEL_NONE || e.level_b != LEVEL_NONE) as u64;
            let h = lv_hist.entry((e.level_a.min(e.level_b) as i16, e.level_a.max(e.level_b) as i16)).or_default();
            h.0 += 1;
            h.1 += len;
            match e.kind {
                EdgeKind::Escalator => {
                    match (e.flags & EF_ONEWAY_AB != 0, e.flags & EF_ONEWAY_BA != 0) {
                        (true, false) => esc_ab += 1,
                        (false, true) => esc_ba += 1,
                        _ => esc_both += 1,
                    }
                    esc_up += (e.flags & (EF_UP_AB | EF_UP_BA) != 0) as u64;
                }
                EdgeKind::Steps => {
                    steps_e += 1;
                    steps_total += e.steps as u64;
                    steps_up += (e.flags & (EF_UP_AB | EF_UP_BA) != 0) as u64;
                    steps_ramp += (e.flags & EF_RAMP != 0) as u64;
                }
                _ => {}
            }
        }
        let conn: Vec<f32> = sel.iter().filter(|&&e| g.edge_way[e as usize] == 0 && g.edges[e as usize].kind == EdgeKind::Footway).map(|&e| g.edge_len_m(e)).collect();
        let _ = writeln!(s, "edges {}  length {:.1} km", sel.len(), m_kind.iter().sum::<f64>() / 1000.0);
        for k in 0..12 {
            if n_kind[k] > 0 {
                let _ = writeln!(s, "  {:<10} {:>9} edges {:>10.2} km", KIND_NAMES[k], n_kind[k], m_kind[k] / 1000.0);
            }
        }
        let _ = writeln!(
            s,
            "connector edges {}: mean {:.1} m, {} longer than 10 m, {} longer than 20 m",
            conn.len(),
            conn.iter().sum::<f32>() / conn.len().max(1) as f32,
            conn.iter().filter(|&&l| l > 10.0).count(),
            conn.iter().filter(|&&l| l > 20.0).count()
        );
        let _ = writeln!(s, "synthetic area edges {area_e}; indoor {indoor}; wheelchair=no {wc_no} yes {wc_yes}; rough {rough}");
        let _ = writeln!(s, "escalator edges: one-way a→b {esc_ab}, one-way b→a {esc_ba}, both ways {esc_both}; up direction known on {esc_up}");
        let _ = writeln!(s, "steps edges {steps_e}: {steps_total} steps, up direction known on {steps_up}, with ramp {steps_ramp}");
        let (mut nf, mut n_nodes, mut odd) = ([0u64; 8], 0u64, 0u64);
        for n in 0..g.nodes.len() as u32 {
            if bbox.is_some_and(|b| !b.contains(&g.nodes[n as usize])) { continue; }
            n_nodes += 1;
            let f = g.node_flags[n as usize];
            for (b, c) in nf.iter_mut().enumerate() { *c += (f & (1 << b) != 0) as u64; }
            if f & NF_ELEVATOR == 0 {
                let mut lv = Vec::new();
                for &ei in g.incident(n) {
                    let e = &g.edges[ei as usize];
                    if e.level_a == e.level_b && !matches!(e.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift) && e.level_a != LEVEL_NONE && !lv.contains(&e.level_a) {
                        lv.push(e.level_a);
                    }
                }
                odd += (lv.len() >= 2) as u64;
            }
        }
        let _ = writeln!(s, "nodes {n_nodes}: lift ports {} entrance {} door {} no-wheelchair {} crossing {} crossing-with-signals {}", nf[0], nf[1], nf[5], nf[2], nf[4], nf[3]);
        let _ = writeln!(s, "nodes where flat ways of different levels meet without a lift: {odd}");
        let _ = writeln!(s, "edges with a level: {with_lv}");
        for (&(lo, hi), &(n, m)) in &lv_hist {
            let name = if lo == LEVEL_NONE as i16 && hi == LEVEL_NONE as i16 { "none".into() }
                else if lo == hi { level_str(lo as Level2) }
                else if lo == LEVEL_NONE as i16 { format!("?..{}", level_str(hi as Level2)) }
                else { format!("{}..{}", level_str(lo as Level2), level_str(hi as Level2)) };
            let _ = writeln!(s, "  level {:<9} {:>8} edges {:>9.2} km", name, n, m / 1000.0);
        }
        let ps: Vec<&OsmPlatform> = x.platforms.iter().filter(|p| bbox.is_none_or(|b| b.contains(&p.pos))).collect();
        let cnt = |k: PlatformKind| ps.iter().filter(|p| p.kind == k).count();
        let _ = writeln!(
            s, "platform objects {}: ways/areas {} (with walk edges {}), nodes {}, stop positions {}; with refs {}, sloid {}, uic_ref {}, level {}, mode hint {}",
            ps.len(), cnt(PlatformKind::PlatformWay), ps.iter().filter(|p| !p.edges.is_empty()).count(),
            cnt(PlatformKind::PlatformNode), cnt(PlatformKind::StopPosition),
            ps.iter().filter(|p| !p.refs.is_empty()).count(), ps.iter().filter(|p| !p.sloid.is_empty()).count(),
            ps.iter().filter(|p| p.uic_ref != 0).count(), ps.iter().filter(|p| p.level != LEVEL_NONE).count(), ps.iter().filter(|p| p.modes != 0).count(),
        );
        if list_platforms {
            let mut rows: Vec<String> = ps.iter().filter(|p| p.kind != PlatformKind::StopPosition).map(|p| {
                format!("  {:<22} refs {:<10} level {:<3} {} {:<11} modes {:06b} uic {:<8} edges {:<3} {:.6},{:.6} {}",
                    p.name, p.refs.join(";"), level_str(p.level), ["node", "way ", "rel "][p.osm_type as usize],
                    p.osm_id, p.modes, p.uic_ref, p.edges.len(), p.pos.lat_deg(), p.pos.lon_deg(), p.sloid)
            }).collect();
            rows.sort();
            for r in rows { let _ = writeln!(s, "{r}"); }
        }
        s
    }

    pub fn connectivity(g: &WalkGraph, c: &Components, bbox: Option<&BBox>, list: usize) -> String {
        let mut s = String::new();
        let main = (0..c.edges.len()).max_by_key(|&i| c.edges[i]).unwrap_or(0) as u32;
        let (mut per, mut total, mut total_m): (BTreeMap<u32, (u32, f64, u32)>, u64, f64) = (BTreeMap::new(), 0, 0.0);
        for (ei, e) in g.edges.iter().enumerate() {
            if bbox.is_some_and(|b| !edge_in_box(g, ei as u32, b)) { continue; }
            let len = g.edge_len_m(ei as u32) as f64;
            total += 1;
            total_m += len;
            let p = per.entry(c.comp[e.a as usize]).or_insert((0, 0.0, ei as u32));
            p.0 += 1;
            p.1 += len;
        }
        let (me, mm, _) = per.get(&main).copied().unwrap_or((0, 0.0, 0));
        let _ = writeln!(
            s,
            "components touching the selection: {}; largest holds {:.3}% of edges ({me} of {total}) and {:.3}% of length",
            per.len(),
            100.0 * me as f64 / total.max(1) as f64,
            100.0 * mm / total_m.max(1e-9)
        );
        let mut others: Vec<_> = per.into_iter().filter(|(k, _)| *k != main).collect();
        others.sort_by_key(|a| std::cmp::Reverse(a.1 .0));
        for (_, (n, m, ei)) in others.iter().take(list) {
            let e = &g.edges[*ei as usize];
            let p = g.nodes[e.a as usize];
            let _ = writeln!(
                s,
                "  fragment: {n:>4} edges {m:>7.1} m  e.g. way {} {} level {} at {:.6},{:.6} name {:?}",
                g.osm_way(*ei), KIND_NAMES[e.kind as usize], level_str(e.level_a), p.lat_deg(), p.lon_deg(), g.edge_name(*ei)
            );
        }
        s
    }

    fn level_or_ground(l: Level2) -> Level2 { if l == LEVEL_NONE { 0 } else { l } }

    fn usable(e: &WalkEdge, step_free: bool) -> bool {
        !step_free || match e.kind { EdgeKind::Steps => e.flags & EF_RAMP != 0, EdgeKind::Escalator => false, _ => e.flags & EF_WHEELCHAIR_NO == 0 }
    }

    pub fn snap(g: &WalkGraph, p: LatLon, level: Option<Level2>, step_free: bool, only: Option<(&Components, u32)>) -> Option<(u32, f32, f32)> {
        let (mut best, reach): (Option<(u32, f32, f32)>, _) = (None, BBox::around(p, 150.0));
        for (ei, e) in g.edges.iter().enumerate() {
            if e.kind == EdgeKind::Lift || !usable(e, step_free) { continue; }
            if level.is_some_and(|l| level_or_ground(e.level_a) != l && level_or_ground(e.level_b) != l) { continue; }
            let geom = g.edge_geom(ei as u32);
            let mut bb = BBox::empty();
            for q in geom { bb.extend(q); }
            if !bb.intersects(&reach) || only.is_some_and(|(c, id)| c.comp[e.a as usize] != id) { continue; }
            let (mut done, len) = (0f32, g.edge_len_m(ei as u32).max(0.01));
            for w in geom.windows(2) {
                let seg = w[0].dist_m(&w[1]);
                let (t, d) = project_on_segment(&p, &w[0], &w[1]);
                if best.is_none_or(|b| d < b.2) {
                    best = Some((ei as u32, ((done + t * seg) / len).clamp(0.0, 1.0), d));
                }
                done += seg;
            }
        }
        best
    }

    #[derive(Clone, Debug)]
    pub struct TestLeg {
        pub way: i64,
        pub kind: EdgeKind,
        pub level_a: Level2,
        pub level_b: Level2,
        pub len_m: f32,
        pub name: String,
        pub flags: u16,
    }

    #[derive(Clone, Debug)]
    pub struct TestRoute {
        pub dist_m: f32,
        pub snap_from_m: f32,
        pub snap_to_m: f32,
        pub lifts: u32,
        pub steps: u32,
        pub escalators: u32,
        pub legs: Vec<TestLeg>,
    }

    #[derive(PartialEq)]
    struct QItem(f32, u32);
    impl Eq for QItem {}
    impl PartialOrd for QItem { fn partial_cmp(&self, o: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(o)) } }
    impl Ord for QItem { fn cmp(&self, o: &Self) -> std::cmp::Ordering { o.0.partial_cmp(&self.0).unwrap().then(o.1.cmp(&self.1)) } }

    pub fn route(g: &WalkGraph, from: (u32, f32, f32), to: (u32, f32, f32), step_free: bool) -> Option<TestRoute> {
        let (mut dist, mut prev, mut heap) = (vec![f32::INFINITY; g.nodes.len()], vec![u32::MAX; g.nodes.len()], BinaryHeap::new());
        let (fe, te) = (&g.edges[from.0 as usize], &g.edges[to.0 as usize]);
        let can = |e: &WalkEdge, from_a: bool| usable(e, step_free) && !(from_a && e.flags & EF_ONEWAY_BA != 0) && !(!from_a && e.flags & EF_ONEWAY_AB != 0);
        let (fe_len, te_len) = (g.edge_len_m(from.0), g.edge_len_m(to.0));
        if can(fe, false) { dist[fe.a as usize] = fe_len * from.1; heap.push(QItem(dist[fe.a as usize], fe.a)); }
        if can(fe, true) {
            let d = fe_len * (1.0 - from.1);
            if d < dist[fe.b as usize] { dist[fe.b as usize] = d; heap.push(QItem(d, fe.b)); }
        }
        let (mut best, mut best_end) = (f32::INFINITY, u32::MAX);
        if from.0 == to.0 && can(fe, to.1 >= from.1) { best = fe_len * (to.1 - from.1).abs(); }
        while let Some(QItem(d, u)) = heap.pop() {
            if d > dist[u as usize] { continue; }
            if d >= best { break; }
            if step_free && g.node_flags[u as usize] & NF_NO_WHEELCHAIR != 0 { continue; }
            if u == te.a && can(te, true) && d + te_len * to.1 < best { (best, best_end) = (d + te_len * to.1, u); }
            if u == te.b && can(te, false) && d + te_len * (1.0 - to.1) < best { (best, best_end) = (d + te_len * (1.0 - to.1), u); }
            for &ei in g.incident(u) {
                let e = &g.edges[ei as usize];
                let from_a = e.a == u;
                if !can(e, from_a) { continue; }
                let (v, nd) = (if from_a { e.b } else { e.a }, d + g.edge_len_m(ei));
                if nd < dist[v as usize] {
                    dist[v as usize] = nd;
                    prev[v as usize] = ei;
                    heap.push(QItem(nd, v));
                }
            }
        }
        if !best.is_finite() { return None; }
        let mut chain = Vec::new();
        if best_end == u32::MAX {
            chain.push((from.0, best));
        } else {
            chain.push((to.0, if best_end == te.a { te_len * to.1 } else { te_len * (1.0 - to.1) }));
            let mut u = best_end;
            while prev[u as usize] != u32::MAX {
                let ei = prev[u as usize];
                chain.push((ei, g.edge_len_m(ei)));
                u = g.edges[ei as usize].other(u);
            }
            chain.push((from.0, if u == fe.a { fe_len * from.1 } else { fe_len * (1.0 - from.1) }));
        }
        chain.reverse();
        let mut r = TestRoute { dist_m: best, snap_from_m: from.2, snap_to_m: to.2, lifts: 0, steps: 0, escalators: 0, legs: Vec::new() };
        for (ei, m) in chain {
            let e = &g.edges[ei as usize];
            match e.kind { EdgeKind::Lift => r.lifts += 1, EdgeKind::Steps => r.steps += e.steps as u32, EdgeKind::Escalator => r.escalators += 1, _ => {} }
            let way = g.osm_way(ei);
            match r.legs.last_mut() {
                Some(l) if l.way == way && l.kind == e.kind && way != 0 && e.kind != EdgeKind::Lift => {
                    l.len_m += m;
                    l.level_b = if e.level_a == l.level_b { e.level_b } else { e.level_a };
                }
                _ => r.legs.push(TestLeg { way, kind: e.kind, level_a: e.level_a, level_b: e.level_b, len_m: m, name: g.edge_name(ei).to_string(), flags: e.flags }),
            }
        }
        Some(r)
    }

    pub fn describe(r: &TestRoute) -> String {
        let mut s = String::new();
        let _ = writeln!(s, "    {:.0} m (snap {:.1} m / {:.1} m), lifts {}, steps {}, escalators {}", r.dist_m, r.snap_from_m, r.snap_to_m, r.lifts, r.steps, r.escalators);
        for l in &r.legs {
            let lv = if l.level_a == l.level_b { level_str(l.level_a) } else { format!("{}→{}", level_str(l.level_a), level_str(l.level_b)) };
            let _ = writeln!(s, "      {:>6.1} m  {:<10} level {:<6} way {:<11} {}{}", l.len_m, KIND_NAMES[l.kind as usize], lv, l.way, l.name, if l.flags & EF_AREA != 0 { " [area]" } else { "" });
        }
        s
    }

    pub fn check(g: &WalkGraph, x: &OsmExtract) -> Vec<String> {
        let (mut bad, n) = (Vec::new(), g.nodes.len());
        if g.node_flags.len() != n || g.edge_way.len() != g.edges.len() {
            return vec!["array lengths disagree".into()];
        }
        if g.names.first().is_none_or(|s| !s.is_empty()) { bad.push("names[0] is not the empty string".into()); }
        let mut deg = vec![0u32; n];
        for (i, e) in g.edges.iter().enumerate() {
            if bad.len() > 50 { break; }
            if e.a as usize >= n || e.b as usize >= n { bad.push(format!("edge {i}: node out of range")); continue; }
            deg[e.a as usize] += 1;
            deg[e.b as usize] += 1;
            if e.a == e.b { bad.push(format!("edge {i}: self loop")); }
            let (lo, hi) = (e.geom_off as usize, g.edges.get(i + 1).map_or(g.geom.len(), |n| n.geom_off as usize));
            if hi < lo + 2 || hi > g.geom.len() { bad.push(format!("edge {i}: bad geometry range")); continue; }
            let geom = g.edge_geom(i as u32);
            if geom[0] != g.nodes[e.a as usize] || geom[geom.len() - 1] != g.nodes[e.b as usize] { bad.push(format!("edge {i}: geometry does not start/end at its nodes")); }
            let (len, edge_m) = (kante_core::geo::polyline::length_m(geom), g.edge_len_m(i as u32));
            if (len - edge_m).abs() > 0.2 + len * 0.001 { bad.push(format!("edge {i}: len_dm {} but geometry is {len:.1} m", g.edge_len_dm(i as u32))); }
            if e.name as usize >= g.names.len() { bad.push(format!("edge {i}: name out of range")); }
            if e.flags & EF_ONEWAY_AB != 0 && e.flags & EF_ONEWAY_BA != 0 { bad.push(format!("edge {i}: one-way in both directions")); }
            if e.flags & EF_UP_AB != 0 && e.flags & EF_UP_BA != 0 { bad.push(format!("edge {i}: up in both directions")); }
            if e.kind == EdgeKind::Steps && e.steps == 0 { bad.push(format!("edge {i}: steps without step count")); }
            if (e.level_a == LEVEL_NONE) != (e.level_b == LEVEL_NONE) && e.kind != EdgeKind::Lift { bad.push(format!("edge {i}: level known at one end only")); }
        }
        for v in 0..n as u32 {
            if bad.len() > 50 { break; }
            let inc = g.incident(v);
            if inc.len() as u32 != deg[v as usize] || inc.is_empty() { bad.push(format!("node {v}: adjacency has {} edges, expected {}", inc.len(), deg[v as usize])); }
            for &e in inc {
                if g.edges[e as usize].a != v && g.edges[e as usize].b != v { bad.push(format!("node {v}: adjacency lists edge {e} which does not touch it")); }
            }
        }
        for (i, p) in x.platforms.iter().enumerate() {
            if p.edges.iter().any(|&e| e as usize >= g.edges.len()) { bad.push(format!("platform {i}: edge index out of range")); }
            if p.pos.is_none() { bad.push(format!("platform {i}: no position")); }
        }
        for (i, c) in x.carriageways.iter().enumerate() {
            if c.geom_len < 2 || c.geom_off as usize + c.geom_len as usize > x.carriageway_geom.len() || c.name as usize >= x.carriageway_names.len() {
                bad.push(format!("carriageway {i}: bad range"));
                break;
            }
        }
        bad
    }

    pub fn odd_junctions(g: &WalkGraph, bbox: Option<&BBox>) -> String {
        let mut s = String::new();
        for n in 0..g.nodes.len() as u32 {
            if bbox.is_some_and(|b| !b.contains(&g.nodes[n as usize])) || g.node_flags[n as usize] & NF_ELEVATOR != 0 { continue; }
            let mut lv: Vec<(Level2, i64, EdgeKind)> = Vec::new();
            for &ei in g.incident(n) {
                let e = &g.edges[ei as usize];
                if e.level_a == e.level_b && !matches!(e.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift) && e.level_a != LEVEL_NONE && !lv.iter().any(|x| x.0 == e.level_a) {
                    lv.push((e.level_a, g.osm_way(ei), e.kind));
                }
            }
            if lv.len() >= 2 {
                let d: Vec<String> = lv.iter().map(|x| format!("level {} way {} {}", level_str(x.0), x.1, KIND_NAMES[x.2 as usize])).collect();
                let _ = writeln!(s, "  {:.6},{:.6}: {}", g.nodes[n as usize].lat_deg(), g.nodes[n as usize].lon_deg(), d.join(" | "));
            }
        }
        s
    }
}
