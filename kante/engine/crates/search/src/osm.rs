//! Reading addresses, places and named streets out of an OSM PBF extract.
//!
//! The file is untrusted input: every string is length-capped and stripped of
//! control characters, every reference is looked up, nothing is assumed about
//! tags being present.
//!
//! The file is read blob-parallel in three phases — relations, ways, nodes —
//! because a way's position needs its nodes and a multipolygon's position
//! needs its ways, and both come *earlier* in the file than the thing that
//! needs them. Geofabrik extracts are sorted (`Sort.Type_then_ID`), so each
//! phase only decodes its own part of the file; an unsorted file is read three
//! times instead.

use crate::cats::{self, Tags};
use anyhow::{Context, Result};
use kante_core::{BBox, LatLon};
use osmpbf::{MmapBlob as Blob, BlobDecode, Mmap, PrimitiveBlock, RelMemberType};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Default, Debug, Serialize, Deserialize)]
pub struct Span {
    pub off: u32,
    pub len: u32,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct RawAddr {
    pub street: Span,
    pub hn: Span,
    pub city: Span,
    pub postcode: Span,
    pub pos: LatLon,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct RawPoi {
    pub name: Span,
    /// Other names (short, alternative, other languages), space separated.
    pub alt: Span,
    pub label: Span,
    pub city: Span,
    pub postcode: Span,
    pub street: Span,
    pub hn: Span,
    pub pos: LatLon,
    /// OSM id × 4 + element type (0 node, 1 way, 2 relation): stable across builds.
    pub code: u64,
    pub score: u8,
    pub class: u8,
    /// Somebody linked a Wikidata or Wikipedia entry.
    pub wiki: bool,
    /// Search words for what it serves ("pizza pizzeria italian …"), from `cats::details`.
    pub kw: Span,
    /// Its `PoiInfo`, encoded (`PoiInfo::encode`).
    pub info: Span,
    /// The OpenStreetMap tags it is found by in a search by kind, "amenity:restaurant tourism:hotel"
    /// (`cats::kind_tags`): its own first.
    pub tags: Span,
    /// How many tags it has (`cats::prominence`).
    pub n_tags: u8,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct RawSeg {
    pub name: Span,
    /// Range in `RawData::seg_pts`.
    pub start: u32,
    pub len: u32,
}

/// Everything the index is built from, apart from the stations.
#[derive(Default, Serialize, Deserialize)]
pub struct RawData {
    pub text: String,
    pub addrs: Vec<RawAddr>,
    pub pois: Vec<RawPoi>,
    /// Places found only by kind, never by a name typed (`cats::utility`): a cash machine, a toilet, a car park
    /// without a name. `name` is empty for those without one, `alt` is their operator.
    pub extra: Vec<RawPoi>,
    pub segs: Vec<RawSeg>,
    pub seg_pts: Vec<LatLon>,
}

impl RawData {
    const SPILL_SCHEMA: &str = "search-raw-v1";

    /// Spill this partition to a temporary file so multi-partition builds do not hold all partitions in RAM.
    pub fn save_spill(&self, path: &Path) -> Result<()> {
        kante_core::io::save(path, Self::SPILL_SCHEMA, self)
    }

    /// Read back a partition spilled by [`Self::save_spill`].
    pub fn load_spill(path: &Path) -> Result<Self> {
        kante_core::io::load(path, Self::SPILL_SCHEMA)
    }

    #[inline]
    pub fn s(&self, sp: Span) -> &str {
        &self.text[sp.off as usize..(sp.off + sp.len) as usize]
    }

    /// Store a cleaned copy of `s` (trimmed, no control characters, capped).
    pub fn put(&mut self, s: &str) -> Span {
        let s = s.trim();
        if s.is_empty() || self.text.len() > u32::MAX as usize - 1024 {
            return Span::default();
        }
        let off = self.text.len() as u32;
        for ch in s.chars().take(160) {
            self.text.push(if ch.is_control() { ' ' } else { ch });
        }
        Span { off, len: self.text.len() as u32 - off }
    }

    pub fn add_addr(&mut self, street: &str, hn: &str, postcode: &str, city: &str, pos: LatLon) {
        let a = RawAddr { street: self.put(street), hn: self.put(hn), city: self.put(city), postcode: self.put(postcode), pos };
        self.addrs.push(a);
    }

    #[allow(clippy::too_many_arguments)]
    pub fn add_poi(&mut self, name: &str, alt: &str, label: &str, score: u8, class: u8, postcode: &str, city: &str, pos: LatLon, code: u64) {
        let p = RawPoi {
            name: self.put(name),
            alt: self.put(alt),
            label: self.put(label),
            city: self.put(city),
            postcode: self.put(postcode),
            street: Span::default(),
            hn: Span::default(),
            pos,
            code,
            score,
            class,
            wiki: false,
            kw: Span::default(),
            info: Span::default(),
            tags: Span::default(),
            n_tags: 0,
        };
        self.pois.push(p);
    }

    /// The tags of the place added last ("amenity:restaurant tourism:hotel", its own first), and how many it has.
    pub fn add_poi_tags(&mut self, tags: &str, n_tags: u8) {
        let tags = self.put(tags);
        if let Some(p) = self.pois.last_mut() {
            p.tags = tags;
            p.n_tags = n_tags;
        }
    }

    /// A place found only by kind (`RawData::extra`): `name` may be empty.
    #[allow(clippy::too_many_arguments)]
    pub fn add_tag_only(&mut self, name: &str, operator: &str, label: &str, tags: &str, street: &str, hn: &str, pos: LatLon, code: u64, info: &crate::PoiInfo) {
        let p = RawPoi {
            name: self.put(name),
            alt: self.put(operator),
            label: self.put(label),
            city: Span::default(),
            postcode: Span::default(),
            street: self.put(street),
            hn: self.put(hn),
            pos,
            code,
            score: 0,
            class: crate::CLASS_POI,
            wiki: false,
            kw: Span::default(),
            info: self.put_verbatim(&info.encode()),
            tags: self.put(tags),
            n_tags: 0,
        };
        self.extra.push(p);
    }

    /// Details of the place added last, and the words it is found by besides its name and category
    /// ("pizza italian" for what it serves).
    pub fn add_poi_info(&mut self, info: &crate::PoiInfo, keywords: &str) {
        let kw = self.put(keywords);
        let info = self.put_verbatim(&info.encode());
        if let Some(p) = self.pois.last_mut() {
            p.kw = kw;
            p.info = info;
        }
    }

    /// Store `s` as it is: the caller has cleaned it (an encoded `PoiInfo` keeps its 0x1f separators).
    pub(crate) fn put_verbatim(&mut self, s: &str) -> Span {
        if s.is_empty() || s.len() > 4096 || self.text.len() + s.len() > u32::MAX as usize - 1024 {
            return Span::default();
        }
        let off = self.text.len() as u32;
        self.text.push_str(s);
        Span { off, len: s.len() as u32 }
    }

    pub fn add_street(&mut self, name: &str, pts: &[LatLon]) {
        let s = RawSeg { name: self.put(name), start: self.seg_pts.len() as u32, len: pts.len() as u32 };
        self.seg_pts.extend_from_slice(pts);
        self.segs.push(s);
    }

    fn shift(sp: Span, by: u32) -> Span {
        if sp.len == 0 {
            sp
        } else {
            Span { off: sp.off + by, len: sp.len }
        }
    }

    fn shift_poi(p: &mut RawPoi, by: u32) {
        for sp in [&mut p.name, &mut p.alt, &mut p.label, &mut p.city, &mut p.postcode, &mut p.street, &mut p.hn, &mut p.kw, &mut p.info, &mut p.tags] {
            *sp = Self::shift(*sp, by);
        }
    }

    fn distribute(self, out: &mut [RawData], part: impl Fn(LatLon) -> usize + Copy, bbox: Option<&BBox>) -> Result<()> {
        let inside = |p: &LatLon| !p.is_none() && bbox.is_none_or(|b| b.contains(p));
        let copy = |dst: &mut RawData, span: Span| -> Result<Span> {
            let off = dst.text.len().try_into()?;
            dst.text.push_str(&self.text[span.off as usize..(span.off + span.len) as usize]);
            Ok(Span { off, len: span.len })
        };
        for mut a in self.addrs.into_iter().filter(|a| inside(&a.pos)) {
            let dst = &mut out[part(a.pos)];
            for sp in [&mut a.street, &mut a.hn, &mut a.city, &mut a.postcode] { *sp = copy(dst, *sp)?; }
            dst.addrs.push(a);
        }
        for (items, extra) in [(self.pois, false), (self.extra, true)] {
            for mut p in items.into_iter().filter(|p| inside(&p.pos)) {
                let dst = &mut out[part(p.pos)];
                for sp in [&mut p.name, &mut p.alt, &mut p.label, &mut p.city, &mut p.postcode, &mut p.street, &mut p.hn, &mut p.kw, &mut p.info, &mut p.tags] { *sp = copy(dst, *sp)?; }
                if extra { dst.extra.push(p); } else { dst.pois.push(p); }
            }
        }
        for s in self.segs {
            let pts = &self.seg_pts[s.start as usize..(s.start + s.len) as usize];
            if let Some(&p) = pts.iter().find(|p| inside(p)) {
                let dst = &mut out[part(p)];
                let name = copy(dst, s.name)?;
                dst.segs.push(RawSeg { name, start: dst.seg_pts.len().try_into()?, len: s.len });
                dst.seg_pts.extend_from_slice(pts);
            }
        }
        anyhow::ensure!(out.iter().all(|d| d.text.len() < u32::MAX as usize), "search partition exceeds 4 GiB");
        Ok(())
    }

    /// Append `o`, keeping only what lies inside `bbox`.
    fn absorb(&mut self, o: RawData, bbox: Option<&BBox>) {
        let by = self.text.len() as u32;
        self.text.push_str(&o.text);
        let inside = |p: &LatLon| !p.is_none() && bbox.is_none_or(|b| b.contains(p));
        for mut a in o.addrs {
            if inside(&a.pos) {
                a.street = Self::shift(a.street, by);
                a.hn = Self::shift(a.hn, by);
                a.city = Self::shift(a.city, by);
                a.postcode = Self::shift(a.postcode, by);
                self.addrs.push(a);
            }
        }
        for mut p in o.pois {
            if inside(&p.pos) {
                Self::shift_poi(&mut p, by);
                self.pois.push(p);
            }
        }
        for mut p in o.extra {
            if inside(&p.pos) {
                Self::shift_poi(&mut p, by);
                self.extra.push(p);
            }
        }
        for s in o.segs {
            let pts = &o.seg_pts[s.start as usize..(s.start + s.len) as usize];
            if pts.is_empty() || !pts.iter().any(inside) {
                continue;
            }
            let seg = RawSeg { name: Self::shift(s.name, by), start: self.seg_pts.len() as u32, len: s.len };
            self.seg_pts.extend_from_slice(pts);
            self.segs.push(seg);
        }
    }
}

const P_ADDR: u8 = 0;
const P_POI: u8 = 1;
const P_SEG: u8 = 2;
const P_EXTRA: u8 = 3;

/// An item whose position is still a list of references.
struct Pend {
    kind: u8,
    idx: u32,
    start: u32,
    len: u32,
}

#[derive(Default)]
struct Chunk {
    data: RawData,
    /// Node ids (ways) or way ids (relations) of the pending items.
    refs: Vec<i64>,
    pend: Vec<Pend>,
    /// Way phase: sampled node ids of ways that a relation asked for.
    rel_ways: Vec<(i64, [i64; 8], u8)>,
    /// Node phase: (index into the needed-id list, lat, lon).
    coords: Vec<(u32, i32, i32)>,
}

struct Found {
    addr: Option<u32>,
    poi: Option<u32>,
    /// A place found only by kind (`RawData::extra`).
    extra: Option<u32>,
    street: bool,
}

impl Found {
    fn any_place(&self) -> bool {
        self.addr.is_some() || self.poi.is_some() || self.extra.is_some()
    }
}

/// Worth reading in full: a name, an address, or a kind found without a name (`cats::utility`).
fn wanted(t: &Tags, services: bool) -> bool {
    !t.name.is_empty() || !t.hn.is_empty() || !t.brand.is_empty() || cats::maybe_utility(t.amenity, services)
}

/// Turn one tagged element into raw items. `pos` is `LatLon::NONE` for ways
/// and relations (filled in later).
fn handle(ch: &mut Chunk, t: &Tags, pos: LatLon, code: u64, is_way: bool, services: bool) -> Found {
    let d = &mut ch.data;
    let mut found = Found { addr: None, poi: None, extra: None, street: false };

    let street = if !t.street.is_empty() { t.street } else { t.addr_place };
    let hn = t.hn.trim();
    if !hn.is_empty() && hn.len() <= 12 && !street.trim().is_empty() {
        let a = RawAddr { street: d.put(street), hn: d.put(hn), city: d.put(t.city), postcode: d.put(t.postcode), pos };
        found.addr = Some(d.addrs.len() as u32);
        d.addrs.push(a);
    }

    let name = if !t.name.trim().is_empty() { t.name } else { t.brand };
    let named = !name.trim().is_empty();
    let cls = if named { cats::classify(t) } else { None };
    if cls.is_none() {
        // found by kind only: a cash machine, a toilet, a car park without a name
        if let Some(u) = cats::utility(t, services && !named) {
            let (info, _) = cats::details(t);
            let p = RawPoi {
                name: if named { d.put(name) } else { Span::default() },
                alt: d.put(t.operator),
                label: d.put(&u.label),
                city: Span::default(),
                postcode: Span::default(),
                street: d.put(t.street),
                hn: if t.street.is_empty() || hn.len() > 12 { Span::default() } else { d.put(hn) },
                pos,
                code,
                score: 0,
                class: u.class,
                wiki: false,
                kw: Span::default(),
                info: d.put_verbatim(&info.encode()),
                tags: d.put(&cats::kind_tags(t, u.key)),
                n_tags: t.n.min(255) as u8,
            };
            found.extra = Some(d.extra.len() as u32);
            d.extra.push(p);
        }
    }
    if named {
        if let Some(cls) = cls {
            let mut alt = String::new();
            for a in [t.short_name, t.alt_name, t.official_name, t.loc_name, t.old_name, t.name_de, t.name_fr, t.name_it, t.name_en, t.name_rm, t.brand] {
                if !a.is_empty() && a != name && alt.len() < 300 {
                    alt.push_str(a);
                    alt.push(' ');
                }
            }
            let (info, kw) = cats::details(t);
            let p = RawPoi {
                name: d.put(name),
                alt: d.put(&alt),
                label: d.put(&cls.label),
                city: d.put(t.city),
                postcode: d.put(t.postcode),
                street: d.put(t.street),
                hn: if t.street.is_empty() || hn.len() > 12 { Span::default() } else { d.put(hn) },
                pos,
                code,
                score: cls.score,
                class: cls.class,
                wiki: !t.wikidata.is_empty() || !t.wikipedia.is_empty(),
                kw: d.put(&kw),
                info: d.put_verbatim(&info.encode()),
                tags: d.put(&cats::kind_tags(t, cls.key)),
                n_tags: t.n.min(255) as u8,
            };
            found.poi = Some(d.pois.len() as u32);
            d.pois.push(p);
        }
        if is_way && cats::is_street(t.highway) && !t.name.trim().is_empty() {
            found.street = true;
        }
    }
    found
}

/// 0 = nodes only, 1 = has ways, 2 = has relations.
fn block_kind(b: &Blob) -> u8 {
    let Ok(BlobDecode::OsmData(block)) = b.decode() else { return 0 };
    let mut k = 0;
    for g in block.groups() {
        if g.relations().next().is_some() {
            k = 2;
        } else if g.ways().next().is_some() {
            k = k.max(1);
        }
    }
    k
}

fn decode(b: &Blob) -> Option<PrimitiveBlock> {
    match b.decode() {
        Ok(BlobDecode::OsmData(block)) => Some(block),
        _ => None,
    }
}

fn relation_phase(blobs: &[Blob], services: bool) -> Vec<Chunk> {
    blobs
        .par_iter()
        .filter_map(|b| {
            let block = decode(b)?;
            let mut ch = Chunk::default();
            for g in block.groups() {
                for r in g.relations() {
                    let t = Tags::collect(r.tags());
                    if t.typ != "multipolygon" || !wanted(&t, services) {
                        continue;
                    }
                    let code = ((r.id() as u64) << 2) | 2;
                    let f = handle(&mut ch, &t, LatLon::NONE, code, false, services);
                    if !f.any_place() {
                        continue;
                    }
                    let start = ch.refs.len() as u32;
                    for m in r.members() {
                        if m.member_type == RelMemberType::Way && m.role().map(|r| r != "inner").unwrap_or(true) {
                            ch.refs.push(m.member_id);
                            if ch.refs.len() as u32 - start >= 8 {
                                break;
                            }
                        }
                    }
                    let len = ch.refs.len() as u32 - start;
                    if let Some(i) = f.addr {
                        ch.pend.push(Pend { kind: P_ADDR, idx: i, start, len });
                    }
                    if let Some(i) = f.poi {
                        ch.pend.push(Pend { kind: P_POI, idx: i, start, len });
                    }
                    if let Some(i) = f.extra {
                        ch.pend.push(Pend { kind: P_EXTRA, idx: i, start, len });
                    }
                }
            }
            Some(ch)
        })
        .collect()
}

fn way_phase(blobs: &[Blob], rel_ways: &[i64], services: bool) -> Vec<Chunk> {
    blobs
        .par_iter()
        .filter_map(|b| {
            let block = decode(b)?;
            let mut ch = Chunk::default();
            for g in block.groups() {
                for w in g.ways() {
                    let refs = w.raw_refs();
                    if refs.is_empty() || refs.len() > 20_000 {
                        continue;
                    }
                    if !rel_ways.is_empty() && rel_ways.binary_search(&w.id()).is_ok() {
                        let mut sample = [0i64; 8];
                        let mut id = 0i64;
                        let ids: Vec<i64> = refs
                            .iter()
                            .map(|d| {
                                id += d;
                                id
                            })
                            .collect();
                        let n = ids.len().min(8);
                        for (k, s) in sample.iter_mut().enumerate().take(n) {
                            *s = ids[k * ids.len() / n];
                        }
                        ch.rel_ways.push((w.id(), sample, n as u8));
                    }
                    let t = Tags::collect(w.tags());
                    if !wanted(&t, services) {
                        continue;
                    }
                    let code = ((w.id() as u64) << 2) | 1;
                    let f = handle(&mut ch, &t, LatLon::NONE, code, true, services);
                    if !f.any_place() && !f.street {
                        continue;
                    }
                    let start = ch.refs.len() as u32;
                    ch.refs.extend(w.refs());
                    let len = ch.refs.len() as u32 - start;
                    if let Some(i) = f.addr {
                        ch.pend.push(Pend { kind: P_ADDR, idx: i, start, len });
                    }
                    if let Some(i) = f.poi {
                        ch.pend.push(Pend { kind: P_POI, idx: i, start, len });
                    }
                    if let Some(i) = f.extra {
                        ch.pend.push(Pend { kind: P_EXTRA, idx: i, start, len });
                    }
                    if f.street {
                        let name = ch.data.put(t.name);
                        let idx = ch.data.segs.len() as u32;
                        ch.data.segs.push(RawSeg { name, start: 0, len: 0 });
                        ch.pend.push(Pend { kind: P_SEG, idx, start, len });
                    }
                }
            }
            Some(ch)
        })
        .collect()
}

fn node_phase(blobs: &[Blob], needed: &[i64], bbox: Option<&BBox>, services: bool) -> Vec<Chunk> {
    blobs
        .par_iter()
        .filter_map(|b| {
            let block = decode(b)?;
            let mut ch = Chunk::default();
            let mut ptr = 0usize;
            let mut prev = i64::MIN;
            let mut visit = |ch: &mut Chunk, id: i64, lat: i32, lon: i32| {
                if id < prev {
                    ptr = needed.partition_point(|&x| x < id);
                } else if ptr == 0 && prev == i64::MIN {
                    ptr = needed.partition_point(|&x| x < id);
                }
                prev = id;
                while ptr < needed.len() && needed[ptr] < id {
                    ptr += 1;
                }
                if ptr < needed.len() && needed[ptr] == id {
                    ch.coords.push((ptr as u32, lat, lon));
                }
            };
            for g in block.groups() {
                for n in g.dense_nodes() {
                    let (lat, lon) = (n.decimicro_lat(), n.decimicro_lon());
                    visit(&mut ch, n.id(), lat, lon);
                    let mut tags = n.tags();
                    let Some(first) = tags.next() else { continue };
                    let pos = LatLon { lat, lon };
                    if bbox.is_some_and(|b| !b.contains(&pos)) {
                        continue;
                    }
                    let t = Tags::collect(std::iter::once(first).chain(tags));
                    if !wanted(&t, services) {
                        continue;
                    }
                    handle(&mut ch, &t, pos, (n.id() as u64) << 2, false, services);
                }
                for n in g.nodes() {
                    let (lat, lon) = (n.decimicro_lat(), n.decimicro_lon());
                    visit(&mut ch, n.id(), lat, lon);
                    let pos = LatLon { lat, lon };
                    if bbox.is_some_and(|b| !b.contains(&pos)) {
                        continue;
                    }
                    let t = Tags::collect(n.tags());
                    if !wanted(&t, services) {
                        continue;
                    }
                    handle(&mut ch, &t, pos, (n.id() as u64) << 2, false, services);
                }
            }
            Some(ch)
        })
        .collect()
}

/// Positions for the pending items of `ch`: bounding-box centre of the nodes
/// for addresses and places, the node polyline for streets.
fn resolve_chunk(ch: &mut Chunk, needed: &[i64], lat: &[i32], lon: &[i32]) {
    let at = |id: i64| -> Option<LatLon> {
        let i = needed.binary_search(&id).ok()?;
        (lat[i] != i32::MIN).then(|| LatLon { lat: lat[i], lon: lon[i] })
    };
    for p in &ch.pend {
        let refs = &ch.refs[p.start as usize..(p.start + p.len) as usize];
        if p.kind == P_SEG {
            let start = ch.data.seg_pts.len() as u32;
            ch.data.seg_pts.extend(refs.iter().filter_map(|&r| at(r)));
            let seg = &mut ch.data.segs[p.idx as usize];
            seg.start = start;
            seg.len = ch.data.seg_pts.len() as u32 - start;
            continue;
        }
        let mut bb = BBox::empty();
        let mut any = false;
        for q in refs.iter().filter_map(|&r| at(r)) {
            bb.extend(&q);
            any = true;
        }
        let pos = if any {
            LatLon { lat: ((bb.min.lat as i64 + bb.max.lat as i64) / 2) as i32, lon: ((bb.min.lon as i64 + bb.max.lon as i64) / 2) as i32 }
        } else {
            LatLon::NONE
        };
        match p.kind {
            P_ADDR => ch.data.addrs[p.idx as usize].pos = pos,
            P_EXTRA => ch.data.extra[p.idx as usize].pos = pos,
            _ => ch.data.pois[p.idx as usize].pos = pos,
        }
    }
}

/// Read the extracts (Switzerland's, Liechtenstein's: an object in two of them, along the border, is read from
/// each). `log` receives progress lines.
pub fn read_pbf(paths: &[PathBuf], bbox: Option<BBox>, log: &mut dyn FnMut(String)) -> Result<RawData> {
    Ok(read_parts(paths, bbox, 1, |_| 0, false, log)?.pop().unwrap())
}

/// Split a national extract by position after resolving its ways. The caller
/// assigns register entries with the same function, regardless of file names.
pub fn read_parts(paths: &[PathBuf], bbox: Option<BBox>, count: usize, part: impl Fn(LatLon) -> usize + Copy, services: bool, log: &mut dyn FnMut(String)) -> Result<Vec<RawData>> {
    let t0 = std::time::Instant::now();
    anyhow::ensure!(count > 0, "expected at least one map part");
    if paths.is_empty() {
        return Ok((0..count).map(|_| RawData::default()).collect());
    }
    // the blobs each phase reads, of every file: a file sorted by type then id has its nodes, ways and relations in
    // three runs (a blob can end one and start the next), else every blob may hold any
    let (mut node_blobs, mut way_blobs, mut rel_blobs): (Vec<Blob>, Vec<Blob>, Vec<Blob>) = Default::default();
    // A copy of Germany's compressed blobs alone is 4.6 GiB.
    let maps: Vec<_> = paths.iter().map(|path| {
        // SAFETY: raw extracts are immutable during the build. As with our
        // mapped caches, replace files atomically, never write in place.
        unsafe { Mmap::from_path(path) }.with_context(|| format!("open {}", path.display()))
    }).collect::<Result<_>>()?;
    for (path, map) in paths.iter().zip(&maps) {
        let mut sorted = false;
        let mut blobs: Vec<Blob> = Vec::new();
        for b in map.blob_iter() {
            let b = b.with_context(|| format!("read {}", path.display()))?;
            match b.get_type() {
                osmpbf::BlobType::OsmHeader => {
                    if let Ok(BlobDecode::OsmHeader(h)) = b.decode() {
                        sorted = h.optional_features().iter().any(|f| f == "Sort.Type_then_ID");
                    }
                }
                osmpbf::BlobType::OsmData => blobs.push(b),
                _ => {}
            }
        }
        let n = blobs.len();
        let (first_way, first_rel) = if sorted {
            let idx: Vec<usize> = (0..n).collect();
            (idx.partition_point(|&i| block_kind(&blobs[i]) < 1), idx.partition_point(|&i| block_kind(&blobs[i]) < 2))
        } else {
            (0, 0)
        };
        let (node_r, way_r, rel_r) = if sorted { (0..(first_way + 1).min(n), first_way..(first_rel + 1).min(n), first_rel..n) } else { (0..n, 0..n, 0..n) };
        log(format!("pbf: {} {n} blobs read in {:.1}s (sorted: {sorted}, ways from blob {first_way}, relations from {first_rel})", path.display(), t0.elapsed().as_secs_f32()));
        for (i, b) in blobs.into_iter().enumerate() {
            if node_r.contains(&i) {
                node_blobs.push(b.clone());
            }
            if way_r.contains(&i) {
                way_blobs.push(b.clone());
            }
            if rel_r.contains(&i) {
                rel_blobs.push(b);
            }
        }
    }

    // Relations → which ways do we need a few nodes of?
    let mut rel_chunks = relation_phase(&rel_blobs, services);
    drop(rel_blobs);
    let mut rel_ways: Vec<i64> = rel_chunks.iter().flat_map(|c| c.refs.iter().copied()).collect();
    rel_ways.par_sort_unstable();
    rel_ways.dedup();

    // Ways.
    let mut way_chunks = way_phase(&way_blobs, &rel_ways, services);
    drop(way_blobs);
    let mut sampled: Vec<(i64, [i64; 8], u8)> = way_chunks.iter_mut().flat_map(|c| std::mem::take(&mut c.rel_ways)).collect();
    sampled.par_sort_unstable_by_key(|s| s.0);
    // Relations now point at node ids like ways do.
    for ch in &mut rel_chunks {
        let way_ids = std::mem::take(&mut ch.refs);
        for p in &mut ch.pend {
            let start = ch.refs.len() as u32;
            for w in &way_ids[p.start as usize..(p.start + p.len) as usize] {
                if let Ok(i) = sampled.binary_search_by_key(w, |s| s.0) {
                    ch.refs.extend_from_slice(&sampled[i].1[..sampled[i].2 as usize]);
                }
            }
            p.start = start;
            p.len = ch.refs.len() as u32 - start;
        }
    }
    drop(sampled);
    log(format!("pbf: relations + ways scanned at {:.1}s", t0.elapsed().as_secs_f32()));

    // Which nodes do we need coordinates for?
    let mut needed: Vec<i64> = way_chunks.iter().chain(rel_chunks.iter()).flat_map(|c| c.refs.iter().copied()).collect();
    needed.par_sort_unstable();
    needed.dedup();
    if needed.len() >= u32::MAX as usize {
        anyhow::bail!("extract too large: {} referenced nodes", needed.len());
    }

    // Nodes: tagged ones become items, referenced ones give coordinates.
    let mut out: Vec<_> = (0..count).map(|_| RawData::default()).collect();
    let mut absorb = |data: RawData| -> Result<()> {
        if count == 1 {
            anyhow::ensure!(out[0].text.len() + data.text.len() < u32::MAX as usize, "search extract exceeds 4 GiB of text; split the extract");
            out[0].absorb(data, bbox.as_ref());
        } else {
            data.distribute(&mut out, part, bbox.as_ref())?;
        }
        Ok(())
    };
    let (mut lat, mut lon) = (vec![i32::MIN; needed.len()], vec![i32::MIN; needed.len()]);
    // Keep only one batch of temporary node coordinates beside the lookup.
    for batch in node_blobs.chunks(256) {
        for ch in node_phase(batch, &needed, bbox.as_ref(), services) {
            for (i, la, lo) in ch.coords { (lat[i as usize], lon[i as usize]) = (la, lo); }
            absorb(ch.data)?;
        }
    }
    drop(node_blobs);
    drop(maps);
    log(format!("pbf: nodes scanned at {:.1}s ({} referenced nodes)", t0.elapsed().as_secs_f32(), needed.len()));
    for chunks in [&mut way_chunks, &mut rel_chunks] {
        for batch in chunks.chunks_mut(256) {
            batch.par_iter_mut().for_each(|ch| resolve_chunk(ch, &needed, &lat, &lon));
            for ch in batch { absorb(std::mem::take(ch).data)?; }
        }
    }
    drop((needed, lat, lon));
    for out in &mut out {
        // Extracts that overlap (Switzerland's and Liechtenstein's, along the Rhine) both have the places there: each once
        // (by its OpenStreetMap id), as `tags.rs` keeps the places found by kind only once.
        if paths.len() > 1 {
            let mut seen = rustc_hash::FxHashSet::default();
            out.pois.retain(|p| p.code == 0 || seen.insert(p.code));
        }
        log(format!("pbf: {} address points, {} places ({} more found by kind only), {} street segments ({} points) in {:.1}s", out.addrs.len(), out.pois.len(), out.extra.len(), out.segs.len(), out.seg_pts.len(), t0.elapsed().as_secs_f32()));
    }
    Ok(out)
}
