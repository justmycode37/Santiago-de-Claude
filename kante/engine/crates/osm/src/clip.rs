//! A neighbouring region's extract cut down to what walks near the timetable's stops need (`kante clip`).
//!
//! The engine's map is Switzerland's extract, plus Liechtenstein's whole, plus the pieces this makes of the
//! extracts around them: the timetable has stops abroad (Konstanz, Annemasse, Como, Milano, München, …) and walks
//! start and end there, and on the far side of the border from Swiss stops. A whole neighbouring extract would
//! double the build's memory for land no walk reaches, so each is cut once, when it is fetched, to discs round the
//! timetable's stops ([`Discs`]), and the small file kept in `raw/osm/border/`.
//!
//! What is kept, so that the readers find every way, area and stop round the stops they would in the whole file:
//!
//! - every way of a kind the engine reads ([`used`]: streets and paths, railways, platforms, buildings, indoor
//!   areas, parks and other areas with opening hours, ferry and aerial lines) with a node within a disc, whole (all
//!   its nodes, also those outside); land use, water, power lines and the like are left out;
//! - every relation with a member within reach, with all its members listed (those not kept are simply missing, as
//!   they are at the edge of any extract); and a multipolygon of the kinds the engine reads ([`completes`]) whole,
//!   its member ways and their nodes too, so that its rings close;
//! - the nodes of those ways, and every node with tags within a disc (stops, entrances, barriers, lifts).
//!
//! The output is a PBF file of its own (dense nodes, no metadata), sorted like the input. The same object can be in
//! two of the files the engine reads (a way across the border is in both countries' extracts): the readers merge
//! them by OSM id.

use crate::pbf::{PbfIndex, Section};
use anyhow::{bail, Context, Result};
use kante_core::geo::LatLon;
use osmpbf::{PrimitiveBlock, RelMemberType};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::io::Write;
use std::path::Path;

/// Discs round points (a stop and how far round it walks are kept), looked up by a grid of cells as wide as the
/// largest disc.
pub struct Discs {
    cell_m: f64,
    cells: FxHashMap<(i32, i32), Vec<(LatLon, f32)>>,
}

impl Discs {
    pub fn new(discs: impl IntoIterator<Item = (LatLon, f32)>) -> Discs {
        let discs: Vec<(LatLon, f32)> = discs.into_iter().filter(|(p, r)| !p.is_none() && *r > 0.0).collect();
        let cell_m = discs.iter().map(|d| d.1 as f64).fold(100.0, f64::max);
        let mut cells: FxHashMap<(i32, i32), Vec<(LatLon, f32)>> = FxHashMap::default();
        for (p, r) in discs {
            cells.entry(cell(&p, cell_m)).or_default().push((p, r));
        }
        Discs { cell_m, cells }
    }

    pub fn is_empty(&self) -> bool {
        self.cells.is_empty()
    }

    pub fn contains(&self, p: &LatLon) -> bool {
        let (cx, cy) = cell(p, self.cell_m);
        // two cells either way: a cell's width east-west is measured at each point's own latitude, which can put a
        // point a disc's width away into the next cell but one
        for dx in -2..=2 {
            for dy in -1..=1 {
                if let Some(v) = self.cells.get(&(cx + dx, cy + dy)) {
                    if v.iter().any(|(c, r)| c.dist_m(p) <= *r) {
                        return true;
                    }
                }
            }
        }
        false
    }
}

fn cell(p: &LatLon, cell_m: f64) -> (i32, i32) {
    let lat = p.lat_deg();
    let y = lat * 111_320.0;
    let x = p.lon_deg() * 111_320.0 * lat.to_radians().cos();
    ((x / cell_m).floor() as i32, (y / cell_m).floor() as i32)
}

/// A way of a kind one of the engine's readers uses (`read.rs`, `buildings.rs`, `attrs.rs`, the shapes' network).
fn used<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
    tags.into_iter().any(|(k, _)| {
        matches!(
            k,
            "highway" | "railway" | "public_transport" | "indoor" | "building" | "building:part" | "room" | "area:highway" | "opening_hours" | "leisure" | "shop" | "amenity" | "route" | "aerialway"
        )
    })
}

/// A multipolygon kept whole when one of its ways is in reach: the kinds of area the engine's readers use (walkable
/// squares and platforms, indoor areas, buildings, parks and other areas with opening hours). Others (forests,
/// lakes, boundaries) can be tens of kilometres across and are of no use to a walk.
fn completes<'a>(mut tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
    let (mut mp, mut kind) = (false, false);
    for (k, v) in &mut tags {
        match k {
            "type" => mp = v == "multipolygon",
            "highway" | "railway" | "public_transport" | "building" | "building:part" | "indoor" | "area:highway" | "amenity" | "leisure"
            | "man_made" | "tourism" | "shop" | "room" | "opening_hours" => kind = true,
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

/// The data blocks of `idx` in `section` in file order, `f` run on a batch of them at a time in parallel.
fn blocks<T: Send>(idx: &PbfIndex, section: Section, mut each: impl FnMut(T) -> Result<()>, f: impl Fn(&PrimitiveBlock) -> T + Sync + Send) -> Result<()> {
    idx.for_each_batch(
        section,
        |batch| {
            for x in batch {
                each(x)?;
            }
            Ok(())
        },
        |block| Some(f(block)),
    )
}

fn mtype(t: &RelMemberType) -> u8 {
    match t {
        RelMemberType::Node => 0,
        RelMemberType::Way => 1,
        RelMemberType::Relation => 2,
    }
}

fn sorted_unique(mut v: Vec<i64>) -> Vec<i64> {
    v.par_sort_unstable();
    v.dedup();
    v
}

fn has(set: &[i64], id: i64) -> bool {
    set.binary_search(&id).is_ok()
}

/// Cuts `pbf` down to the `discs` (see the module docs) and writes the result to `out`.
pub fn clip(pbf: &Path, discs: &Discs, out: &Path) -> Result<ClipStats> {
    if discs.is_empty() {
        bail!("no stops to cut {} round", pbf.display());
    }
    clip_where(pbf, |p| discs.contains(p), out)
}

/// Cuts `pbf` down to `bbox`, keeping every used way and multipolygon touching `bbox` whole.
pub fn clip_bbox(pbf: &Path, bbox: &kante_core::geo::BBox, out: &Path) -> Result<ClipStats> {
    clip_where(pbf, |p| bbox.contains(p), out)
}

/// Cuts `pbf` down to nodes matching `contains`, keeping used ways and multipolygons whole.
pub fn clip_where(pbf: &Path, contains: impl Fn(&LatLon) -> bool + Sync, out: &Path) -> Result<ClipStats> {
    let idx = PbfIndex::open(pbf)?;
    let mut st = ClipStats::default();
    // 1. the nodes within reach
    let mut inside: Vec<i64> = Vec::new();
    blocks(
        &idx,
        Section::Nodes,
        |(n, ids): (u64, Vec<i64>)| {
            st.nodes_read += n;
            inside.extend(ids);
            Ok(())
        },
        |block| {
            let (mut n, mut ids) = (0u64, Vec::new());
            for g in block.groups() {
                for x in g.dense_nodes() {
                    n += 1;
                    if contains(&LatLon { lat: x.decimicro_lat(), lon: x.decimicro_lon() }) {
                        ids.push(x.id());
                    }
                }
                for x in g.nodes() {
                    n += 1;
                    if contains(&LatLon { lat: x.decimicro_lat(), lon: x.decimicro_lon() }) {
                        ids.push(x.id());
                    }
                }
            }
            (n, ids)
        },
    )?;
    let inside = sorted_unique(inside);

    // 2. the ways that reach a node within (`touch`); those of the kinds used are kept whole
    let mut touch: Vec<i64> = Vec::new();
    let mut ways: Vec<i64> = Vec::new();
    let mut refs: Vec<i64> = Vec::new();
    blocks(
        &idx,
        Section::Ways,
        |(t, w, r): (Vec<i64>, Vec<i64>, Vec<i64>)| {
            touch.extend(t);
            ways.extend(w);
            refs.extend(r);
            Ok(())
        },
        |block| {
            let (mut t, mut w, mut r) = (Vec::new(), Vec::new(), Vec::new());
            for g in block.groups() {
                for x in g.ways() {
                    if x.refs().any(|id| has(&inside, id)) {
                        t.push(x.id());
                        if used(x.tags()) {
                            w.push(x.id());
                            r.extend(x.refs());
                        }
                    }
                }
            }
            (t, w, r)
        },
    )?;
    let touch = sorted_unique(touch);
    let mut ways = sorted_unique(ways);

    // 3. the relations with a member kept; the multipolygons among them that are kept whole
    let mut rels: Vec<i64> = Vec::new();
    let mut more_ways: Vec<i64> = Vec::new();
    blocks(
        &idx,
        Section::Relations,
        |(r, w): (Vec<i64>, Vec<i64>)| {
            rels.extend(r);
            more_ways.extend(w);
            Ok(())
        },
        |block| {
            let (mut r, mut w) = (Vec::new(), Vec::new());
            for g in block.groups() {
                for x in g.relations() {
                    let kept = x.members().any(|m| match m.member_type {
                        RelMemberType::Node => has(&inside, m.member_id),
                        RelMemberType::Way => has(&touch, m.member_id),
                        RelMemberType::Relation => false,
                    });
                    if !kept {
                        continue;
                    }
                    r.push(x.id());
                    if completes(x.tags()) && x.members().len() <= 4000 {
                        w.extend(x.members().filter(|m| m.member_type == RelMemberType::Way && !has(&ways, m.member_id)).map(|m| m.member_id));
                    }
                }
            }
            (r, w)
        },
    )?;
    let rels = sorted_unique(rels);
    let more_ways = sorted_unique(more_ways);

    // 4. the other ways of those multipolygons, and their nodes
    if !more_ways.is_empty() {
        blocks(
            &idx,
            Section::Ways,
            |r: Vec<i64>| {
                refs.extend(r);
                Ok(())
            },
            |block| {
                let mut r = Vec::new();
                for g in block.groups() {
                    for x in g.ways() {
                        if has(&more_ways, x.id()) {
                            r.extend(x.refs());
                        }
                    }
                }
                r
            },
        )?;
        ways.extend_from_slice(&more_ways);
        ways = sorted_unique(ways);
    }
    drop((inside, touch));
    let nodes = sorted_unique(refs);

    // 5. write what is kept, block by block in the input's order (each compressed on the thread that made it)
    let part = out.with_extension("pbf.part");
    if let Some(dir) = out.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut w = PbfWriter::create(&part)?;
    w.header(idx.sorted)?;
    blocks(
        &idx,
        Section::All,
        |(block, n): (Option<(usize, Vec<u8>)>, (u64, u64, u64))| {
            (st.nodes, st.ways, st.relations) = (st.nodes + n.0, st.ways + n.1, st.relations + n.2);
            match block {
                Some((raw, z)) => w.blob("OSMData", raw, &z),
                None => Ok(()),
            }
        },
        |block| {
            let (b, n) = encode_kept(block, &contains, &nodes, &ways, &rels);
            (b.map(|b| (b.len(), zlib(&b))), n)
        },
    )?;
    st.bytes = w.finish()?;
    std::fs::rename(&part, out).with_context(|| format!("rename {} to {}", part.display(), out.display()))?;
    Ok(st)
}

/// The kept nodes (those of the kept ways, and those with tags matching `contains`), ways and relations of one input block,
/// as a block of the output (None: nothing kept), and how many of each.
fn encode_kept(block: &PrimitiveBlock, contains: &impl Fn(&LatLon) -> bool, nodes: &[i64], ways: &[i64], rels: &[i64]) -> (Option<Vec<u8>>, (u64, u64, u64)) {
    let mut b = BlockWriter::default();
    let kept = |id: i64, lat: i32, lon: i32, tagged: bool| has(nodes, id) || (tagged && contains(&LatLon { lat, lon }));
    for g in block.groups() {
        for x in g.dense_nodes() {
            if kept(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags().next().is_some()) {
                b.node(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags());
            }
        }
        for x in g.nodes() {
            if kept(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags().next().is_some()) {
                b.node(x.id(), x.decimicro_lat(), x.decimicro_lon(), x.tags());
            }
        }
        for x in g.ways() {
            if has(ways, x.id()) {
                b.way(x.id(), x.refs(), x.tags());
            }
        }
        for x in g.relations() {
            if has(rels, x.id()) {
                b.relation(x.id(), x.members().map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap_or(""))), x.tags());
            }
        }
    }
    let n = (b.nodes.id.len() as u64, b.n_ways, b.n_rels);
    (b.finish(), n)
}

// ---------------------------------------------------------------- writing PBF

fn varint(buf: &mut Vec<u8>, mut v: u64) {
    while v >= 0x80 {
        buf.push(v as u8 | 0x80);
        v >>= 7;
    }
    buf.push(v as u8);
}

fn key(buf: &mut Vec<u8>, field: u32, wire: u32) {
    varint(buf, ((field << 3) | wire) as u64);
}

fn zigzag(v: i64) -> u64 {
    ((v << 1) ^ (v >> 63)) as u64
}

fn bytes(buf: &mut Vec<u8>, field: u32, data: &[u8]) {
    key(buf, field, 2);
    varint(buf, data.len() as u64);
    buf.extend_from_slice(data);
}

fn packed(buf: &mut Vec<u8>, field: u32, vals: impl Iterator<Item = u64>) {
    let mut tmp = Vec::new();
    for v in vals {
        varint(&mut tmp, v);
    }
    if !tmp.is_empty() {
        bytes(buf, field, &tmp);
    }
}

fn deltas(vals: &[i64]) -> impl Iterator<Item = u64> + '_ {
    let mut prev = 0i64;
    vals.iter().map(move |&v| {
        let d = zigzag(v - prev);
        prev = v;
        d
    })
}

#[derive(Default)]
struct Dense {
    id: Vec<i64>,
    lat: Vec<i64>,
    lon: Vec<i64>,
    keys_vals: Vec<u32>,
}

/// One block of the output: a string table and a group per kind of object.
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
        if self.strings.is_empty() {
            // index 0 is the empty string, the dense nodes' end of tags
            self.strings.push(Vec::new());
        }
        if let Some(&i) = self.index.get(s.as_bytes()) {
            return i;
        }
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
        for (k, v) in tags {
            ks.push(self.s(k) as u64);
            vs.push(self.s(v) as u64);
        }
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
        for (t, id, role) in members {
            roles.push(self.s(role) as u64);
            ids.push(id);
            types.push(t as u64);
        }
        packed(&mut m, 8, roles.into_iter());
        packed(&mut m, 9, deltas(&ids));
        packed(&mut m, 10, types.into_iter());
        bytes(&mut self.rels, 4, &m);
        self.n_rels += 1;
    }

    fn finish(mut self) -> Option<Vec<u8>> {
        if self.nodes.id.is_empty() && self.ways.is_empty() && self.rels.is_empty() {
            return None;
        }
        self.s("");
        let mut table = Vec::new();
        for s in &self.strings {
            bytes(&mut table, 1, s);
        }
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
        // ways and relations each in a group of their own (a group holds one kind of object)
        if !self.ways.is_empty() {
            bytes(&mut block, 2, &self.ways);
        }
        if !self.rels.is_empty() {
            bytes(&mut block, 2, &self.rels);
        }
        Some(block)
    }
}

fn zlib(raw: &[u8]) -> Vec<u8> {
    let mut z = flate2::write::ZlibEncoder::new(Vec::with_capacity(raw.len() / 3), flate2::Compression::default());
    z.write_all(raw).expect("writing to memory");
    z.finish().expect("writing to memory")
}

/// A PBF file being written: a header block, then data blocks, each zlib-compressed in a blob of its own.
pub struct PbfWriter {
    out: std::io::BufWriter<std::fs::File>,
    bytes: u64,
}

impl PbfWriter {
    fn create(path: &Path) -> Result<PbfWriter> {
        let f = std::fs::File::create(path).with_context(|| format!("create {}", path.display()))?;
        Ok(PbfWriter { out: std::io::BufWriter::new(f), bytes: 0 })
    }

    /// A blob of `kind` holding `z`, the zlib-compressed `raw` bytes.
    fn blob(&mut self, kind: &str, raw: usize, z: &[u8]) -> Result<()> {
        let mut blob = Vec::new();
        key(&mut blob, 2, 0);
        varint(&mut blob, raw as u64);
        bytes(&mut blob, 3, z);
        let mut head = Vec::new();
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
        if sorted {
            bytes(&mut h, 5, b"Sort.Type_then_ID");
        }
        bytes(&mut h, 16, b"kante clip");
        self.blob("OSMHeader", h.len(), &zlib(&h))
    }

    #[cfg(test)]
    fn data(&mut self, block: &[u8]) -> Result<()> {
        self.blob("OSMData", block.len(), &zlib(block))
    }

    fn finish(mut self) -> Result<u64> {
        self.out.flush()?;
        Ok(self.bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A block written here reads back through osmpbf as it was written.
    #[test]
    fn writes_what_osmpbf_reads() {
        let dir = std::env::temp_dir().join(format!("kante-clip-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("t.osm.pbf");
        let mut b = BlockWriter::default();
        b.node(5, 471_234_567, 85_432_100, [("highway", "bus_stop"), ("name", "Dorf")].into_iter());
        b.node(9, -10, 20, std::iter::empty());
        b.node(12, 471_234_600, 85_432_000, [("entrance", "main")].into_iter());
        b.way(100, [5i64, 9, 12, 5].into_iter(), [("highway", "footway")].into_iter());
        b.relation(7, [(1u8, 100i64, "outer"), (0, 5, "platform")].into_iter(), [("type", "multipolygon"), ("highway", "pedestrian")].into_iter());
        let mut w = PbfWriter::create(&path).unwrap();
        w.header(true).unwrap();
        w.data(&b.finish().unwrap()).unwrap();
        w.finish().unwrap();

        let mut nodes = Vec::new();
        let mut ways = Vec::new();
        let mut rels = Vec::new();
        osmpbf::ElementReader::from_path(&path)
            .unwrap()
            .for_each(|e| match e {
                osmpbf::Element::DenseNode(n) => nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>())),
                osmpbf::Element::Node(n) => nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags().map(|(k, v)| format!("{k}={v}")).collect())),
                osmpbf::Element::Way(w) => ways.push((w.id(), w.refs().collect::<Vec<_>>(), w.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>())),
                osmpbf::Element::Relation(r) => rels.push((
                    r.id(),
                    r.members().map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap().to_string())).collect::<Vec<_>>(),
                    r.tags().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>(),
                )),
            })
            .unwrap();
        assert_eq!(
            nodes,
            vec![
                (5, 471_234_567, 85_432_100, vec!["highway=bus_stop".to_string(), "name=Dorf".to_string()]),
                (9, -10, 20, vec![]),
                (12, 471_234_600, 85_432_000, vec!["entrance=main".to_string()]),
            ]
        );
        assert_eq!(ways, vec![(100, vec![5, 9, 12, 5], vec!["highway=footway".to_string()])]);
        assert_eq!(rels, vec![(7, vec![(1, 100, "outer".to_string()), (0, 5, "platform".to_string())], vec!["type=multipolygon".to_string(), "highway=pedestrian".to_string()])]);

        // and the cut: the discs keep node 5 (and so the footway, its other node and the relation), not node 99, nor the
        // grass that no reader uses
        let mut b = BlockWriter::default();
        b.node(5, 471_234_567, 85_432_100, std::iter::empty());
        b.node(9, 471_334_567, 85_432_100, std::iter::empty());
        b.node(99, 481_234_567, 85_432_100, [("amenity", "bench")].into_iter());
        b.way(100, [5i64, 9].into_iter(), [("highway", "footway")].into_iter());
        b.way(101, [99i64, 99].into_iter(), [("highway", "footway")].into_iter());
        b.way(102, [5i64, 9].into_iter(), [("landuse", "grass")].into_iter());
        b.relation(7, [(1u8, 100i64, "")].into_iter(), [("type", "route")].into_iter());
        let src = dir.join("src.osm.pbf");
        let mut w = PbfWriter::create(&src).unwrap();
        w.header(true).unwrap();
        w.data(&b.finish().unwrap()).unwrap();
        w.finish().unwrap();
        let discs = Discs::new([(LatLon { lat: 471_234_000, lon: 85_432_000 }, 500.0)]);
        let out = dir.join("out.osm.pbf");
        let st = clip(&src, &discs, &out).unwrap();
        assert_eq!((st.nodes, st.ways, st.relations), (2, 1, 1));
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn discs() {
        let d = Discs::new([(LatLon::from_deg(47.0, 9.0), 3000.0), (LatLon::from_deg(45.5, 9.2), 500.0)]);
        assert!(d.contains(&LatLon::from_deg(47.02, 9.0)));
        assert!(!d.contains(&LatLon::from_deg(47.03, 9.0)));
        assert!(d.contains(&LatLon::from_deg(47.0, 9.035)));
        assert!(!d.contains(&LatLon::from_deg(47.0, 9.045)));
        assert!(d.contains(&LatLon::from_deg(45.503, 9.2)));
        assert!(!d.contains(&LatLon::from_deg(45.506, 9.2)));
    }

    /// Two extracts that overlap (a way across the border is in both) read as one give the graph that one file with
    /// everything once gives.
    #[test]
    fn overlapping_extracts_read_as_one() {
        let dir = std::env::temp_dir().join(format!("kante-clip-two-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // four nodes 120 m apart along a parallel; way 10 crosses the "border" between nodes 2 and 3
        let node = |b: &mut BlockWriter, id: i64| b.node(id, 470_000_000, 90_000_000 + id as i32 * 16_000, std::iter::empty());
        let write = |name: &str, nodes: &[i64], ways: &[(i64, &[i64])]| {
            let mut b = BlockWriter::default();
            for &n in nodes {
                node(&mut b, n);
            }
            for &(id, refs) in ways {
                b.way(id, refs.iter().copied(), [("highway", "footway")].into_iter());
            }
            let p = dir.join(name);
            let mut w = PbfWriter::create(&p).unwrap();
            w.header(true).unwrap();
            w.data(&b.finish().unwrap()).unwrap();
            w.finish().unwrap();
            p
        };
        let a = write("a.osm.pbf", &[1, 2, 3], &[(10, &[1, 2, 3])]);
        let b = write("b.osm.pbf", &[1, 2, 3, 4], &[(10, &[1, 2, 3]), (11, &[3, 4])]);
        let one = write("one.osm.pbf", &[1, 2, 3, 4], &[(10, &[1, 2, 3]), (11, &[3, 4])]);
        let (g2, _) = crate::import(&crate::OsmOptions { pbfs: vec![a, b], bbox: None }).unwrap();
        let (g1, _) = crate::import(&crate::OsmOptions { pbfs: vec![one], bbox: None }).unwrap();
        assert_eq!(g2.nodes.len(), g1.nodes.len());
        assert_eq!(g2.edges.len(), g1.edges.len());
        assert_eq!(g2.edge_way, g1.edge_way);
        assert!(!g1.edges.is_empty());
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A way or node in two of the files is the first file's (Switzerland's daily extract over a month-old border
    /// cut), whatever order the blocks are decoded in and whatever ids the other blocks start with.
    #[test]
    fn the_first_file_wins() {
        let dir = std::env::temp_dir().join(format!("kante-clip-first-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let write = |name: &str, nodes: &[(i64, i32)], ways: &[(i64, &[i64])]| {
            let mut b = BlockWriter::default();
            for &(id, lon) in nodes {
                b.node(id, 470_000_000, lon, std::iter::empty());
            }
            for &(id, refs) in ways {
                b.way(id, refs.iter().copied(), [("highway", "footway")].into_iter());
            }
            let p = dir.join(name);
            let mut w = PbfWriter::create(&p).unwrap();
            w.header(true).unwrap();
            w.data(&b.finish().unwrap()).unwrap();
            w.finish().unwrap();
            p
        };
        // the new file has way 10 through three nodes; the old one has it through two, node 2 elsewhere, and a way
        // with a lower id, so its block's first way comes before the new file's
        let new = write("new.osm.pbf", &[(1, 90_000_000), (2, 90_016_000), (3, 90_032_000)], &[(10, &[1, 2, 3])]);
        let old = write("old.osm.pbf", &[(1, 90_000_000), (2, 90_020_000), (4, 90_048_000)], &[(5, &[2, 4]), (10, &[1, 2])]);
        let read = |pbfs: &[&std::path::Path]| {
            let rels = crate::read::read_relations(pbfs).unwrap();
            let ways = crate::read::read_ways(pbfs, &rels).unwrap();
            let nodes = crate::read::read_nodes(pbfs, &ways.node_ids, None).unwrap();
            let w = ways.recs.iter().find(|r| r.id == 10).unwrap();
            let refs: Vec<i64> = ways.refs_of(w).iter().map(|&i| ways.node_ids[i as usize]).collect();
            let i2 = ways.node_ids.binary_search(&2).unwrap();
            (refs, nodes.coords[i2].lon, ways.recs.iter().filter(|r| r.id == 10).count())
        };
        for _ in 0..3 {
            assert_eq!(read(&[&new, &old]), (vec![1, 2, 3], 90_016_000, 1));
            assert_eq!(read(&[&old, &new]), (vec![1, 2], 90_020_000, 1));
        }
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn attrs_and_buildings_first_file_wins() {
        use kante_core::walk::*;
        let dir = std::env::temp_dir().join(format!("kante-clip-first-ab-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let write_variant = |name: &str, is_new: bool| {
            let mut b = BlockWriter::default();
            // Road way 10 (~300 m, above crumb pruning): nodes 1..=2
            b.node(1, 470_000_000, 90_000_000, std::iter::empty());
            b.node(2, 470_000_000, 90_040_000, std::iter::empty());
            // Footway 11 inside park (~250 m): nodes 3..=4
            b.node(3, 470_005_000, 90_005_000, std::iter::empty());
            b.node(4, 470_005_000, 90_035_000, std::iter::empty());
            // Park multipolygon outer ring: nodes 20..=23 (in `new` encloses footway 11; in `old` shifted south)
            let park_lat_shift = if is_new { 0 } else { -20_000 };
            b.node(20, 470_002_000 + park_lat_shift, 90_002_000, std::iter::empty());
            b.node(21, 470_002_000 + park_lat_shift, 90_038_000, std::iter::empty());
            b.node(22, 470_008_000 + park_lat_shift, 90_038_000, std::iter::empty());
            b.node(23, 470_008_000 + park_lat_shift, 90_002_000, std::iter::empty());
            // Building way 200: nodes 30..=33 (node 30 shifted and different entrance tag in `old`)
            let bld_lat0 = if is_new { 470_010_000 } else { 470_012_000 };
            let ent_tag = if is_new { "main" } else { "service" };
            b.node(30, bld_lat0, 90_010_000, [("entrance", ent_tag)].into_iter());
            b.node(31, 470_010_000, 90_012_000, std::iter::empty());
            b.node(32, 470_012_000, 90_012_000, std::iter::empty());
            b.node(33, 470_012_000, 90_010_000, std::iter::empty());

            // Way 10: road with different sidewalk/kerb/hours in new vs old
            if is_new {
                b.way(10, [1, 2].into_iter(), [("highway", "residential"), ("sidewalk", "left")].into_iter());
            } else {
                b.way(
                    10,
                    [1, 2].into_iter(),
                    [("highway", "residential"), ("sidewalk:right", "separate"), ("opening_hours", "08:00-18:00")].into_iter(),
                );
            }
            b.way(11, [3, 4].into_iter(), [("highway", "path")].into_iter());
            b.way(20, [20, 21, 22, 23, 20].into_iter(), std::iter::empty());
            b.way(200, [30, 31, 32, 33, 30].into_iter(), [("building", "yes")].into_iter());

            let park_oh = if is_new { "06:00-22:00" } else { "09:00-17:00" };
            b.relation(
                100,
                [(1u8, 20i64, "outer")].into_iter(),
                [("type", "multipolygon"), ("leisure", "park"), ("opening_hours", park_oh)].into_iter(),
            );

            let p = dir.join(name);
            let mut w = PbfWriter::create(&p).unwrap();
            w.header(true).unwrap();
            w.data(&b.finish().unwrap()).unwrap();
            w.finish().unwrap();
            p
        };

        let new = write_variant("new.osm.pbf", true);
        let old = write_variant("old.osm.pbf", false);

        let check = |pbfs: &[std::path::PathBuf], expect_new: bool| {
            let pbf_set = crate::pbf::PbfSet::open(pbfs).unwrap();
            let (g, _, _) = crate::import_with_set(&pbf_set, None, None, false).unwrap();
            let (attrs, _) = crate::attrs::import_attrs_set(&pbf_set, &g, None).unwrap();
            let e10 = g.edge_way.iter().position(|&w| w == 10).expect("road way 10");
            let e11 = g.edge_way.iter().position(|&w| w == 11).expect("path way 11");
            if expect_new {
                assert_eq!(attrs.edge[e10] & EA_SIDEWALK_SEPARATE, 0, "new file has no separate sidewalk");
                assert_ne!(attrs.kerb[e10] & KB_LEFT, 0, "new file has sidewalk=left");
                assert_eq!(attrs.kerb[e10] & KB_RIGHT, 0, "old file's sidewalk=right must not overwrite");
                assert_ne!(attrs.edge[e11] & EA_HOURS, 0, "new file's park covers path 11");
                assert_eq!(attrs.hours, vec!["oh:06:00-22:00"]);
            } else {
                assert_ne!(attrs.edge[e10] & EA_SIDEWALK_SEPARATE, 0, "old file has separate sidewalk");
                assert_eq!(attrs.edge[e11] & EA_HOURS, 0, "old file's shifted park does not cover path 11");
                assert!(attrs.hours.contains(&"oh:08:00-18:00".to_string()));
            }

            let want_lat0 = if expect_new { 470_010_000 } else { 470_012_000 };
            let want_kind = if expect_new { DoorKind::Main } else { DoorKind::Service };
            let near_box = kante_core::geo::BBox { min: LatLon { lat: 470_009_000, lon: 90_009_000 }, max: LatLon { lat: 470_013_000, lon: 90_013_000 } };
            let near = crate::buildings::import_buildings_near_boxes(&pbf_set, &[near_box], None).unwrap();
            assert_eq!(near.buildings.len(), 1);
            assert_eq!(near.buildings[0].outer[0].lat, want_lat0, "import_buildings_near_boxes first file wins");

            let mut tiles = crate::buildings::extract_building_tiles(&pbf_set, None, crate::buildings::TileSpec::whole()).unwrap();
            let recs = tiles.take_tile((0, 0)).unwrap();
            assert_eq!(recs.len(), 1);
            assert_eq!(recs[0].origin.lat, want_lat0, "extract_building_tiles first file wins on coords");
            assert_eq!(recs[0].entrances.len(), 1);
            assert_eq!(recs[0].entrances[0].kind, want_kind, "extract_building_tiles first file wins on entrance");
        };

        check(&[new.clone(), old.clone()], true);
        check(&[old, new], false);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
