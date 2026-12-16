//! A tile set in one file, read in place.
//!
//! ```text
//! "KTILES\0\x01"
//! the tiles, in grid order (x, then y), each as it is, gzipped and brotli-compressed, back to back
//! zero bytes to a multiple of 8
//! the index: per tile 32 bytes, little-endian: x u32, y u32, where its bytes start u64, the three lengths u32
//!   (as it is, gzip, brotli), zero u32
//! the head: JSON (StoreHead)
//! the index's start u64, the number of tiles u64, the head's start u64, its length u64, "KTILEEND"
//! ```
//!
//! One file rather than a file per tile: Germany's set has tens of thousands of tiles, which as files cost an inode
//! and a write each, and a copy each at a deploy; one file is one entry in the build's manifest, written to a new
//! name and renamed over the old (a server that has the old one mapped keeps reading it as it was), and served from
//! the file mapped into memory: the server's own memory holds nothing of it (kante/docs/ARCHITECTURE.md, "kante-tiles").
//! An empty tile is not stored: the index has the tiles that have something.

use anyhow::{bail, Context, Result};
use kante_core::flat::Mapping;
use kante_core::hash::Hasher128;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::{Path, PathBuf};

const MAGIC: &[u8; 8] = b"KTILES\0\x01";
const END: &[u8; 8] = b"KTILEEND";
const TRAILER: usize = 8 * 4 + 8;
const ENTRY: usize = 32;
/// The seed of a set's hash.
const SEED: u64 = 0x5449_4c45;

/// The version tag of a set: the first 16 hex digits of its 128-bit content hash.
fn tag(h: Hasher128) -> String {
    format!("{:016x}", h.finish()[0])
}

/// What a store says of its set.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoreHead {
    /// "platforms".
    pub kind: String,
    /// The tiles' format and its version, their file extension: "pf1".
    pub format: String,
    /// The one zoom its tiles are at.
    pub zoom: u8,
    /// The set's version tag ([`crate`]): what its path is named by.
    pub hash: String,
    /// West, south, east, north, degrees × 10⁷: the box of the tiles that have something (none: `[0; 4]`).
    pub bounds: [i32; 4],
    /// Tiles that have something.
    pub tiles: u64,
    /// Their bytes, as they are, gzipped and brotli-compressed.
    pub raw_bytes: u64,
    pub gzip_bytes: u64,
    pub brotli_bytes: u64,
    /// What the set holds, by the kind's own names ("stations", "quays").
    pub counts: Vec<(String, u64)>,
}

impl StoreHead {
    /// `/tiles/<kind>/<hash>`: where the engine serves the set, `Meta.tiles`' `path`.
    pub fn path(&self) -> String {
        format!("/tiles/{}/{}", self.kind, self.hash)
    }
}

/// Writes a store: [`Writer::add`] each tile that has something, in grid order, then [`Writer::finish`]. Holds the
/// index (32 bytes a tile) and nothing of the tiles once added.
pub struct Writer {
    w: BufWriter<File>,
    tmp: PathBuf,
    path: PathBuf,
    pos: u64,
    index: Vec<u8>,
    hash: Hasher128,
    last: Option<(u32, u32)>,
    head: StoreHead,
    bounds: Option<[f64; 4]>,
    /// How hard brotli works: 11, its best, unless a test wants it quick.
    pub brotli_quality: u32,
}

impl Writer {
    /// A store of `kind` at `path`, written to a file beside it until [`Writer::finish`] renames it.
    pub fn create(path: &Path, kind: &str, format: &str, zoom: u8) -> Result<Writer> {
        if let Some(dir) = path.parent() { std::fs::create_dir_all(dir)?; }
        let tmp = path.with_extension("tmp");
        let mut w = BufWriter::with_capacity(1 << 20, File::create(&tmp).with_context(|| format!("create {}", tmp.display()))?);
        w.write_all(MAGIC)?;
        let head = StoreHead { kind: kind.into(), format: format.into(), zoom, hash: String::new(), bounds: [0; 4], tiles: 0, raw_bytes: 0, gzip_bytes: 0, brotli_bytes: 0, counts: Vec::new() };
        Ok(Writer { w, tmp, path: path.to_path_buf(), pos: MAGIC.len() as u64, index: Vec::new(), hash: Hasher128::new(SEED), last: None, head, bounds: None, brotli_quality: 11 })
    }

    /// Adds tile `(x, y)`: after every tile before it in grid order (x, then y). An empty one is left out.
    pub fn add(&mut self, x: u32, y: u32, raw: &[u8]) -> Result<()> {
        self.put(x, y, raw, &gzip(raw)?, &brotli(raw, self.brotli_quality)?)
    }

    /// Adds tiles as [`Writer::add`] does, compressing them side by side (brotli at its best takes milliseconds a
    /// tile): a batch of a few hundred tiles at a time keeps the build's memory small.
    pub fn add_batch(&mut self, tiles: &[(u32, u32, Vec<u8>)]) -> Result<()> {
        use rayon::prelude::*;
        let q = self.brotli_quality;
        let packed: Vec<_> = tiles.par_iter().map(|(_, _, raw)| Ok((gzip(raw)?, brotli(raw, q)?))).collect::<Result<_>>()?;
        for ((x, y, raw), (gz, br)) in tiles.iter().zip(packed) { self.put(*x, *y, raw, &gz, &br)?; }
        Ok(())
    }

    fn put(&mut self, x: u32, y: u32, raw: &[u8], gz: &[u8], br: &[u8]) -> Result<()> {
        let z = self.head.zoom;
        if !crate::in_grid(z, x as u64, y as u64) { bail!("tile {z}/{x}/{y} is not in the grid"); }
        if self.last.is_some_and(|l| l >= (x, y)) { bail!("tile {z}/{x}/{y} after {:?}: not in grid order", self.last); }
        self.last = Some((x, y));
        if raw.is_empty() { return Ok(()); }
        if raw.len() > u32::MAX as usize { bail!("tile {z}/{x}/{y}: {} bytes", raw.len()); }
        for part in [raw, gz, br] { self.w.write_all(part)?; }
        (self.head.raw_bytes, self.head.gzip_bytes, self.head.brotli_bytes) = (self.head.raw_bytes + raw.len() as u64, self.head.gzip_bytes + gz.len() as u64, self.head.brotli_bytes + br.len() as u64);
        for v in [z as u32, x, y] { self.hash.u32(v); }
        self.hash.bytes(raw);
        let mut e = [0u8; ENTRY];
        for (o, v) in [(0, x), (4, y), (16, raw.len() as u32), (20, gz.len() as u32), (24, br.len() as u32)] { e[o..o + 4].copy_from_slice(&v.to_le_bytes()); }
        e[8..16].copy_from_slice(&self.pos.to_le_bytes());
        self.index.extend_from_slice(&e);
        self.pos += (raw.len() + gz.len() + br.len()) as u64;
        self.head.tiles += 1;
        let [w, s, e, n] = crate::tile_box(z, x, y);
        let b = self.bounds.get_or_insert([w, s, e, n]);
        *b = [b[0].min(w), b[1].min(s), b[2].max(e), b[3].max(n)];
        Ok(())
    }

    /// Writes the index and the head, and puts the file in its place. `counts`: what the set holds.
    pub fn finish(mut self, counts: Vec<(String, u64)>) -> Result<StoreHead> {
        let pad = (8 - self.pos % 8) % 8;
        self.w.write_all(&[0u8; 8][..pad as usize])?;
        let index_off = self.pos + pad;
        self.w.write_all(&self.index)?;
        self.head.hash = tag(self.hash);
        if let Some([w, s, e, n]) = self.bounds {
            self.head.bounds = [(w * 1e7).floor() as i32, (s * 1e7).floor() as i32, (e * 1e7).ceil() as i32, (n * 1e7).ceil() as i32];
        }
        self.head.counts = counts;
        let head = serde_json::to_vec(&self.head)?;
        let head_off = index_off + self.index.len() as u64;
        self.w.write_all(&head)?;
        for v in [index_off, self.head.tiles, head_off, head.len() as u64] { self.w.write_all(&v.to_le_bytes())?; }
        self.w.write_all(END)?;
        self.w.flush()?;
        drop(self.w);
        std::fs::rename(&self.tmp, &self.path).with_context(|| format!("rename {} to {}", self.tmp.display(), self.path.display()))?;
        Ok(self.head)
    }
}

fn gzip(raw: &[u8]) -> Result<Vec<u8>> {
    // no name and no time in the header (flate2 writes neither): the same tile gives the same bytes
    let mut e = flate2::write::GzEncoder::new(Vec::with_capacity(raw.len() / 2), flate2::Compression::best());
    e.write_all(raw)?;
    Ok(e.finish()?)
}

fn brotli(raw: &[u8], quality: u32) -> Result<Vec<u8>> {
    // a window as large as the tile (from 64 kB): brotli's memory at its best grows with the window, and a larger
    // one than the tile compresses it no better
    let lgwin = (usize::BITS - raw.len().max(1).leading_zeros()).clamp(16, 24);
    let mut w = brotli::CompressorWriter::new(Vec::with_capacity(raw.len() / 2), 4096, quality, lgwin);
    w.write_all(raw)?;
    w.flush()?;
    Ok(w.into_inner())
}

/// One tile's bytes in the store.
#[derive(Clone, Copy, Debug)]
pub struct Tile<'a> {
    pub raw: &'a [u8],
    pub gzip: &'a [u8],
    pub brotli: &'a [u8],
}

/// A store, mapped: [`Store::get`] finds a tile by a binary search in the index, in the file.
pub struct Store {
    map: Mapping,
    head: StoreHead,
    index: usize,
    n: usize,
}

impl Store {
    pub fn open(path: &Path) -> Result<Store> {
        let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
        let map = Mapping::open(&file).with_context(|| format!("map {}", path.display()))?;
        map.advise_random();
        let b = map.bytes();
        if b.len() < MAGIC.len() + TRAILER || &b[..8] != MAGIC || &b[b.len() - 8..] != END {
            bail!("{}: not a tile store of this version (rebuild the data)", path.display());
        }
        let t = &b[b.len() - TRAILER..];
        let word = |i: usize| u64::from_le_bytes(t[i * 8..i * 8 + 8].try_into().unwrap()) as usize;
        let (index, n, head_off, head_len) = (word(0), word(1), word(2), word(3));
        if index.checked_add(n.saturating_mul(ENTRY)) != Some(head_off) || head_off.checked_add(head_len) != Some(b.len() - TRAILER) {
            bail!("{}: cut short or damaged (rebuild the data)", path.display());
        }
        let head: StoreHead = serde_json::from_slice(&b[head_off..head_off + head_len]).with_context(|| format!("{}: head", path.display()))?;
        let store = Store { head, index, n, map };
        // every tile's bytes inside the part before the index
        for i in 0..n {
            let (_, off, lens) = store.entry(i);
            if off.checked_add(lens.iter().sum::<usize>()).is_none_or(|e| e > index) {
                bail!("{}: tile {i} out of place (rebuild the data)", path.display());
            }
        }
        Ok(store)
    }

    pub fn head(&self) -> &StoreHead { &self.head }
    /// The number of tiles that have something.
    pub fn len(&self) -> usize { self.n }
    pub fn is_empty(&self) -> bool { self.n == 0 }
    /// The tile `(x, y)` of the i-th entry in grid order.
    pub fn key(&self, i: usize) -> (u32, u32) { self.entry(i).0 }

    fn entry(&self, i: usize) -> ((u32, u32), usize, [usize; 3]) {
        let e = &self.map.bytes()[self.index + i * ENTRY..self.index + (i + 1) * ENTRY];
        let u = |o: usize| u32::from_le_bytes(e[o..o + 4].try_into().unwrap());
        ((u(0), u(4)), u64::from_le_bytes(e[8..16].try_into().unwrap()) as usize, [u(16) as usize, u(20) as usize, u(24) as usize])
    }

    /// Tile `(x, y)`, or None when it is empty.
    pub fn get(&self, x: u32, y: u32) -> Option<Tile<'_>> {
        let (mut lo, mut hi) = (0, self.n);
        while lo < hi {
            let mid = (lo + hi) / 2;
            let (k, off, [r, g, br]) = self.entry(mid);
            match k.cmp(&(x, y)) {
                std::cmp::Ordering::Less => lo = mid + 1,
                std::cmp::Ordering::Greater => hi = mid,
                std::cmp::Ordering::Equal => {
                    let b = self.map.bytes();
                    return Some(Tile { raw: &b[off..off + r], gzip: &b[off + r..off + r + g], brotli: &b[off + r + g..off + r + g + br] });
                }
            }
        }
        None
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::Read;

    pub(crate) struct Dir(pub PathBuf);
    impl Drop for Dir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

    pub(crate) fn temp(name: &str) -> Dir {
        let d = std::env::temp_dir().join(format!("kante-tiles-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        Dir(d)
    }

    fn write_store(path: &Path, q: u32, tiles: &[(u32, u32, &[u8])]) -> StoreHead {
        let mut w = Writer::create(path, "platforms", "pf1", 12).unwrap();
        w.brotli_quality = q;
        for &(x, y, b) in tiles { w.add(x, y, b).unwrap(); }
        w.finish(Vec::new()).unwrap()
    }

    #[test]
    fn written_read_hashed_batched_and_validated() {
        let d = temp("store");
        let p = d.0.join("x.tiles");
        let mut w = Writer::create(&p, "platforms", "pf1", 12).unwrap();
        w.brotli_quality = 5;
        let big: Vec<u8> = (0..5000u32).flat_map(|i| (i % 251).to_le_bytes()).collect();
        for (x, y, b) in [(2132, 1442, &b"bern"[..]), (2132, 1443, b""), (2145, 1434, &big)] { w.add(x, y, b).unwrap(); }
        assert!(w.add(2145, 1434, b"again").is_err() && w.add(2000, 1, b"back").is_err());
        let head = w.finish(vec![("stations".into(), 2)]).unwrap();
        assert_eq!((head.tiles, head.raw_bytes, head.hash.len()), (2, 4 + big.len() as u64, 16));
        assert_eq!(head.path(), format!("/tiles/platforms/{}", head.hash));
        let s = Store::open(&p).unwrap();
        assert_eq!((s.head(), s.len(), s.key(0), s.key(1), s.get(2132, 1442).unwrap().raw), (&head, 2, (2132, 1442), (2145, 1434), &b"bern"[..]));
        assert!(s.get(2132, 1443).is_none() && s.get(0, 0).is_none() && s.get(9999, 9999).is_none());
        let t = s.get(2145, 1434).unwrap();
        let (mut ug, mut ub) = (Vec::new(), Vec::new());
        flate2::read::GzDecoder::new(t.gzip).read_to_end(&mut ug).unwrap();
        brotli::Decompressor::new(t.brotli, 4096).read_to_end(&mut ub).unwrap();
        assert!(t.raw == big && ug == big && ub == big && t.gzip.len() < big.len() / 2 && t.brotli.len() < big.len() / 2);
        // the box of the two tiles: west and south of the first, east and north of the second
        let (a, b) = (crate::tile_box(12, 2132, 1442), crate::tile_box(12, 2145, 1434));
        assert_eq!(head.bounds, [(a[0] * 1e7).floor(), (a[1] * 1e7).floor(), (b[2] * 1e7).ceil(), (b[3] * 1e7).ceil()].map(|v| v as i32));
        drop(s);

        // content-addressed hash, empty store, and damaged-file refusal
        let ha = write_store(&d.0.join("a"), 1, &[(1, 2, b"one"), (1, 3, b"two")]);
        let hb = write_store(&d.0.join("b"), 1, &[(1, 2, b"one"), (1, 3, b"two")]);
        assert!(ha.hash == hb.hash && std::fs::read(d.0.join("a")).unwrap() == std::fs::read(d.0.join("b")).unwrap());
        for (name, tiles) in [("c", &[(1, 2, &b"one"[..]), (1, 3, b"twO")][..]), ("d", &[(1, 2, b"one"), (1, 4, b"two")]), ("e", &[(1, 2, b"one"), (1, 3, b"two"), (5, 0, b"x")])] {
            assert_ne!(ha.hash, write_store(&d.0.join(name), 1, tiles).hash);
        }
        let mut h = Hasher128::new(SEED);
        for (x, y, b) in [(1u32, 2u32, &b"one"[..]), (1, 3, b"two")] { for v in [12, x, y] { h.u32(v); } h.bytes(b); }
        assert_eq!(ha.hash, tag(h));
        let e = write_store(&d.0.join("f"), 1, &[]);
        assert_eq!((e.tiles, e.bounds), (0, [0; 4]));
        assert!(Store::open(&d.0.join("f")).unwrap().is_empty() && Store::open(&d.0.join("f")).unwrap().get(1, 2).is_none());

        // batch write matches one-by-one byte for byte
        let tiles: Vec<(u32, u32, Vec<u8>)> = (0..40u32).map(|i| (i / 7, i % 7, (0..i * 13).map(|b| (b % 7) as u8).collect())).collect();
        let (mut wa, mut wb) = (Writer::create(&d.0.join("ba"), "platforms", "pf1", 12).unwrap(), Writer::create(&d.0.join("bb"), "platforms", "pf1", 12).unwrap());
        for (x, y, b) in &tiles { wa.add(*x, *y, b).unwrap(); }
        wb.add_batch(&tiles[..25]).unwrap();
        wb.add_batch(&tiles[25..]).unwrap();
        assert_eq!(wa.finish(Vec::new()).unwrap(), wb.finish(Vec::new()).unwrap());
        assert_eq!(std::fs::read(d.0.join("ba")).unwrap(), std::fs::read(d.0.join("bb")).unwrap());

        // truncated or garbage store is refused
        let bad = d.0.join("bad");
        write_store(&bad, 1, &[(1, 1, b"abc")]);
        let full = std::fs::read(&bad).unwrap();
        for data in [&full[..full.len() - 3], &b"nothing"[..]] {
            std::fs::write(&bad, data).unwrap();
            assert!(Store::open(&bad).is_err());
        }
    }
}
