//! A PMTiles (version 3) archive read in ranges, from a file or over HTTP: its header, its directories (gzip-
//! compressed varints, a root directory and leaf directories found through it) and single tiles. Only what reading
//! tiles needs; the format is <https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md>.
//!
//! Every tile asked for costs one range request; a leaf directory is read once and kept.

use anyhow::{bail, Context, Result};
use std::io::Read;
use std::path::PathBuf;
use std::sync::Mutex;

/// Where an archive's bytes are.
#[derive(Clone, Debug)]
pub enum Bytes {
    File(PathBuf),
    Url(String),
    /// For tests.
    Mem(std::sync::Arc<Vec<u8>>),
}

impl Bytes {
    /// `len` bytes from `off` (fewer at the end of the archive).
    pub fn read(&self, off: u64, len: u64) -> Result<Vec<u8>> {
        match self {
            Bytes::File(p) => {
                use std::io::{Seek, SeekFrom};
                let mut f = std::fs::File::open(p).with_context(|| format!("{}", p.display()))?;
                f.seek(SeekFrom::Start(off))?;
                let mut v = Vec::with_capacity(len as usize);
                f.take(len).read_to_end(&mut v)?;
                Ok(v)
            }
            Bytes::Url(u) => Ok(crate::http::range(u, off, off + len)?.0),
            Bytes::Mem(m) => {
                let a = (off as usize).min(m.len());
                Ok(m[a..(a + len as usize).min(m.len())].to_vec())
            }
        }
    }

    /// The archive's length.
    pub fn len(&self) -> Result<u64> {
        match self {
            Bytes::File(p) => Ok(std::fs::metadata(p).with_context(|| format!("{}", p.display()))?.len()),
            Bytes::Url(u) => Ok(crate::http::range(u, 0, 1)?.1),
            Bytes::Mem(m) => Ok(m.len() as u64),
        }
    }
}

pub const TILE_WEBP: u8 = 4;
pub const TILE_PNG: u8 = 2;
const COMPRESSION_NONE: u8 = 1;
const COMPRESSION_GZIP: u8 = 2;

/// The fixed 127-byte header.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Header {
    pub root_off: u64,
    pub root_len: u64,
    pub leaf_off: u64,
    pub leaf_len: u64,
    pub data_off: u64,
    pub data_len: u64,
    pub internal_compression: u8,
    pub tile_compression: u8,
    pub tile_type: u8,
    pub min_zoom: u8,
    pub max_zoom: u8,
    /// Bounds in degrees × 1e7: west, south, east, north.
    pub bounds_e7: [i32; 4],
}

pub const HEADER_LEN: usize = 127;

impl Header {
    pub fn parse(b: &[u8]) -> Result<Header> {
        if b.len() < HEADER_LEN || &b[..7] != b"PMTiles" {
            bail!("not a PMTiles archive");
        }
        if b[7] != 3 {
            bail!("PMTiles version {}, not 3", b[7]);
        }
        let u = |o: usize| u64::from_le_bytes(b[o..o + 8].try_into().expect("8 bytes"));
        let i = |o: usize| i32::from_le_bytes(b[o..o + 4].try_into().expect("4 bytes"));
        Ok(Header {
            root_off: u(8),
            root_len: u(16),
            leaf_off: u(40),
            leaf_len: u(48),
            data_off: u(56),
            data_len: u(64),
            internal_compression: b[97],
            tile_compression: b[98],
            tile_type: b[99],
            min_zoom: b[100],
            max_zoom: b[101],
            bounds_e7: [i(102), i(106), i(110), i(114)],
        })
    }
}

/// One directory entry: tiles `tile_id .. tile_id + run` (all the same bytes), or with `run == 0` a leaf directory.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Entry {
    pub tile_id: u64,
    pub offset: u64,
    pub length: u32,
    pub run: u32,
}

fn varint(b: &[u8], at: &mut usize) -> Result<u64> {
    let mut v = 0u64;
    for shift in (0..64).step_by(7) {
        let &x = b.get(*at).context("a directory cut short")?;
        *at += 1;
        v |= ((x & 0x7f) as u64) << shift;
        if x & 0x80 == 0 {
            return Ok(v);
        }
    }
    bail!("a varint longer than 64 bits")
}

/// A directory's entries from its (decompressed) bytes.
pub fn parse_directory(b: &[u8]) -> Result<Vec<Entry>> {
    let mut at = 0;
    let n = varint(b, &mut at)? as usize;
    if n > b.len() {
        bail!("a directory of {n} entries in {} bytes", b.len());
    }
    let mut e = vec![Entry { tile_id: 0, offset: 0, length: 0, run: 0 }; n];
    let mut last = 0u64;
    for x in e.iter_mut() {
        last = last.checked_add(varint(b, &mut at)?).context("tile ids overflow")?;
        x.tile_id = last;
    }
    for x in e.iter_mut() {
        x.run = varint(b, &mut at)? as u32;
    }
    for x in e.iter_mut() {
        x.length = varint(b, &mut at)? as u32;
    }
    for i in 0..n {
        let v = varint(b, &mut at)?;
        e[i].offset = if v == 0 && i > 0 { e[i - 1].offset + e[i - 1].length as u64 } else { v.checked_sub(1).context("offset 0 for the first entry")? };
    }
    Ok(e)
}

/// The entry for `id` in a sorted directory: a tile run that holds it, or the leaf directory that may.
pub fn find(entries: &[Entry], id: u64) -> Option<Entry> {
    let i = entries.partition_point(|e| e.tile_id <= id);
    let e = *entries.get(i.checked_sub(1)?)?;
    if e.run == 0 || id < e.tile_id + e.run as u64 {
        Some(e)
    } else {
        None
    }
}

/// The tile id of (z, x, y): the tiles of the zooms below, then the position along a Hilbert curve.
pub fn tile_id(z: u8, x: u32, y: u32) -> u64 {
    let base = ((1u64 << (2 * z as u32)) - 1) / 3;
    let n = 1u64 << z;
    let (mut x, mut y) = (x as u64, y as u64);
    let mut d = 0u64;
    let mut s = n / 2;
    while s > 0 {
        let rx = u64::from(x & s > 0);
        let ry = u64::from(y & s > 0);
        d += s * s * ((3 * rx) ^ ry);
        if ry == 0 {
            if rx == 1 {
                x = n - 1 - x;
                y = n - 1 - y;
            }
            std::mem::swap(&mut x, &mut y);
        }
        s /= 2;
    }
    base + d
}

fn decompress(c: u8, b: Vec<u8>) -> Result<Vec<u8>> {
    match c {
        COMPRESSION_NONE | 0 => Ok(b),
        COMPRESSION_GZIP => {
            let mut out = Vec::new();
            flate2::read::GzDecoder::new(&b[..]).read_to_end(&mut out).context("a directory that does not gunzip")?;
            Ok(out)
        }
        c => bail!("directories compressed as {c} (only gzip is read)"),
    }
}

/// An open archive.
pub struct Archive {
    pub bytes: Bytes,
    pub header: Header,
    pub len: u64,
    root: Vec<Entry>,
    /// Leaf directories read so far, by their offset.
    leaves: Mutex<rustc_hash::FxHashMap<u64, std::sync::Arc<Vec<Entry>>>>,
    /// Bytes read: directories, tiles.
    pub fetched: std::sync::atomic::AtomicU64,
}

impl Archive {
    pub fn open(bytes: Bytes) -> Result<Archive> {
        let len = bytes.len()?;
        // the header and, in most archives, the root directory right after it
        let first = bytes.read(0, 16_384.min(len))?;
        let header = Header::parse(&first)?;
        if header.root_off + header.root_len > len || header.data_off + header.data_len > len || header.leaf_off + header.leaf_len > len {
            bail!("the header points past the end of the archive ({len} bytes)");
        }
        let raw = if header.root_off + header.root_len <= first.len() as u64 {
            first[header.root_off as usize..(header.root_off + header.root_len) as usize].to_vec()
        } else {
            bytes.read(header.root_off, header.root_len)?
        };
        let root = parse_directory(&decompress(header.internal_compression, raw)?)?;
        Ok(Archive { bytes, header, len, root, leaves: Mutex::default(), fetched: std::sync::atomic::AtomicU64::new(16_384) })
    }

    fn leaf(&self, e: Entry) -> Result<std::sync::Arc<Vec<Entry>>> {
        if let Some(l) = self.leaves.lock().unwrap_or_else(|e| e.into_inner()).get(&e.offset) {
            return Ok(l.clone());
        }
        let raw = self.bytes.read(self.header.leaf_off + e.offset, e.length as u64)?;
        self.fetched.fetch_add(raw.len() as u64, std::sync::atomic::Ordering::Relaxed);
        let l = std::sync::Arc::new(parse_directory(&decompress(self.header.internal_compression, raw)?)?);
        self.leaves.lock().unwrap_or_else(|e| e.into_inner()).insert(e.offset, l.clone());
        Ok(l)
    }

    /// Where tile (z, x, y) is in the tile data: (offset, length); `None` for a tile the archive does not have.
    pub fn locate(&self, z: u8, x: u32, y: u32) -> Result<Option<(u64, u32)>> {
        let id = tile_id(z, x, y);
        let mut dir: std::sync::Arc<Vec<Entry>> = std::sync::Arc::new(self.root.clone());
        for _ in 0..4 {
            let Some(e) = find(&dir, id) else { return Ok(None) };
            if e.run > 0 {
                return Ok(Some((e.offset, e.length)));
            }
            dir = self.leaf(e)?;
        }
        bail!("leaf directories nested more than 3 deep")
    }

    /// The bytes of tile (z, x, y), as stored (compressed as the header says); `None` where there is no tile.
    pub fn tile(&self, z: u8, x: u32, y: u32) -> Result<Option<Vec<u8>>> {
        let Some((off, len)) = self.locate(z, x, y)? else { return Ok(None) };
        let b = self.bytes.read(self.header.data_off + off, len as u64)?;
        if b.len() != len as usize {
            bail!("tile {z}/{x}/{y}: {} bytes where {len} were expected", b.len());
        }
        self.fetched.fetch_add(len as u64, std::sync::atomic::Ordering::Relaxed);
        Ok(Some(b))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::Write;

    fn put_varint(out: &mut Vec<u8>, mut v: u64) {
        loop {
            let b = (v & 0x7f) as u8;
            v >>= 7;
            if v == 0 {
                out.push(b);
                return;
            }
            out.push(b | 0x80);
        }
    }

    pub(crate) fn directory(e: &[Entry]) -> Vec<u8> {
        let mut out = Vec::new();
        put_varint(&mut out, e.len() as u64);
        let mut last = 0;
        for x in e {
            put_varint(&mut out, x.tile_id - last);
            last = x.tile_id;
        }
        for x in e {
            put_varint(&mut out, x.run as u64);
        }
        for x in e {
            put_varint(&mut out, x.length as u64);
        }
        for (i, x) in e.iter().enumerate() {
            let contiguous = i > 0 && x.offset == e[i - 1].offset + e[i - 1].length as u64;
            put_varint(&mut out, if contiguous { 0 } else { x.offset + 1 });
        }
        let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        gz.write_all(&out).unwrap();
        gz.finish().unwrap()
    }

    /// An archive of `tiles` ((z, x, y), bytes), with its directory split into leaves of `per_leaf` entries.
    pub(crate) fn archive(tiles: &[((u8, u32, u32), Vec<u8>)], tile_type: u8, per_leaf: usize) -> Vec<u8> {
        let mut t: Vec<(u64, &Vec<u8>)> = tiles.iter().map(|((z, x, y), b)| (tile_id(*z, *x, *y), b)).collect();
        t.sort_by_key(|x| x.0);
        let mut data = Vec::new();
        let mut entries = Vec::new();
        for (id, b) in t {
            entries.push(Entry { tile_id: id, offset: data.len() as u64, length: b.len() as u32, run: 1 });
            data.extend_from_slice(b);
        }
        let (root, leaves) = if entries.len() <= per_leaf {
            (directory(&entries), Vec::new())
        } else {
            let mut leaves = Vec::new();
            let mut root = Vec::new();
            for c in entries.chunks(per_leaf) {
                let d = directory(c);
                root.push(Entry { tile_id: c[0].tile_id, offset: leaves.len() as u64, length: d.len() as u32, run: 0 });
                leaves.extend(d);
            }
            (directory(&root), leaves)
        };
        let mut h = vec![0u8; HEADER_LEN];
        h[..7].copy_from_slice(b"PMTiles");
        h[7] = 3;
        let root_off = HEADER_LEN as u64;
        let leaf_off = root_off + root.len() as u64;
        let data_off = leaf_off + leaves.len() as u64;
        for (o, v) in [(8, root_off), (16, root.len() as u64), (40, leaf_off), (48, leaves.len() as u64), (56, data_off), (64, data.len() as u64)] {
            h[o..o + 8].copy_from_slice(&v.to_le_bytes());
        }
        h[97] = COMPRESSION_GZIP;
        h[98] = COMPRESSION_NONE;
        h[99] = tile_type;
        h[101] = 12;
        h.extend(root);
        h.extend(leaves);
        h.extend(data);
        h
    }

    #[test]
    fn tile_ids_follow_the_spec() {
        // the spec's examples
        assert_eq!(tile_id(0, 0, 0), 0);
        assert_eq!(tile_id(1, 0, 0), 1);
        assert_eq!(tile_id(1, 0, 1), 2);
        assert_eq!(tile_id(1, 1, 1), 3);
        assert_eq!(tile_id(1, 1, 0), 4);
        assert_eq!(tile_id(2, 0, 0), 5);
        // every id of a zoom once
        let mut ids: Vec<u64> = (0..16).flat_map(|x| (0..16).map(move |y| tile_id(4, x, y))).collect();
        ids.sort_unstable();
        assert_eq!(ids, (85..85 + 256).collect::<Vec<u64>>());
    }

    #[test]
    fn reads_tiles_through_leaves() {
        let tiles: Vec<((u8, u32, u32), Vec<u8>)> = (0..40u32).map(|i| ((12, 2100 + i % 7, 1400 + i / 7), vec![i as u8; 3 + i as usize])).collect();
        for per_leaf in [100, 6] {
            let a = Archive::open(Bytes::Mem(std::sync::Arc::new(archive(&tiles, TILE_WEBP, per_leaf)))).unwrap();
            assert_eq!(a.header.tile_type, TILE_WEBP);
            for ((z, x, y), b) in &tiles {
                assert_eq!(a.tile(*z, *x, *y).unwrap().as_ref(), Some(b));
            }
            assert_eq!(a.tile(12, 2000, 1400).unwrap(), None);
            assert_eq!(a.tile(11, 1050, 700).unwrap(), None);
        }
    }
}
