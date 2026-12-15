//! Fast buffered, blob-indexed OpenStreetMap PBF reader and spill helpers.
//!
//! Geofabrik PBF extracts carry `Sort.Type_then_ID` in their header: all nodes
//! come first, then all ways, then all relations. Scanning only the small blob
//! headers once (seeking past the compressed blob bodies) lets each pass read
//! solely the section it needs, using a 4 MiB read buffer and bounded batches
//! of 64 blobs decoded in parallel with rayon.

use anyhow::{Context, Result};
use kante_core::walk::DoorKind;
use osmpbf::{BlobDecode, BlobReader, BlobType, ByteOffset, PrimitiveBlock};
use rayon::prelude::*;
use std::fs::{self, File};
use std::io::{BufRead, BufReader, BufWriter, Read, Write};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

const READ_BUF: usize = 4 << 20;
const BATCH_BLOBS: usize = 64;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Section { Nodes, Ways, Relations, All }

/// Byte-offset index of a PBF file's `OSMData` blobs and its sorted type ranges.
#[derive(Clone, Debug)]
pub struct PbfIndex {
    pub path: PathBuf,
    pub sorted: bool,
    offsets: Vec<ByteOffset>,
    ranges: [Range<usize>; 3],
}

fn block_kind_bounds(block: &PrimitiveBlock) -> Option<(u8, u8)> {
    let (mut lo, mut hi, mut any) = (3u8, 0u8, false);
    for g in block.groups() {
        for (has, k) in [(g.dense_nodes().next().is_some() || g.nodes().next().is_some(), 0), (g.ways().next().is_some(), 1), (g.relations().next().is_some(), 2)] {
            if has { lo = lo.min(k); hi = hi.max(k); any = true; }
        }
    }
    any.then_some((lo, hi))
}

/// Reads a protobuf varint from `buf[pos..]`.
#[inline]
fn read_varint(buf: &[u8], pos: &mut usize) -> Option<u64> {
    let (mut val, mut shift) = (0u64, 0u32);
    while *pos < buf.len() && shift < 64 {
        let b = buf[*pos];
        *pos += 1;
        val |= ((b & 0x7f) as u64) << shift;
        if b & 0x80 == 0 { return Some(val); }
        shift += 7;
    }
    None
}

/// Skips `n` bytes sequentially through a `BufReader` without issuing `lseek`
/// (which discards `BufReader`'s buffer and stalls badly on 9p/FUSE mounts).
fn skip_seq(r: &mut BufReader<File>, mut n: u64) -> std::io::Result<()> {
    while n > 0 {
        let buf = r.fill_buf()?;
        if buf.is_empty() { return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "truncated PBF blob")); }
        let take = (buf.len() as u64).min(n) as usize;
        r.consume(take);
        n -= take as u64;
    }
    Ok(())
}

/// Parses a PBF `BlobHeader` message, returning `(type_bytes, datasize)`.
fn parse_blob_header(hdr: &[u8]) -> Option<(&[u8], u64)> {
    let (mut pos, mut btype, mut dsize) = (0usize, &b""[..], None);
    while pos < hdr.len() {
        let key = read_varint(hdr, &mut pos)?;
        match key & 7 {
            0 => { let v = read_varint(hdr, &mut pos)?; if key >> 3 == 3 { dsize = Some(v); } }
            2 => {
                let len = read_varint(hdr, &mut pos)? as usize;
                let end = pos.checked_add(len).filter(|&e| e <= hdr.len())?;
                if key >> 3 == 1 { btype = &hdr[pos..end]; }
                pos = end;
            }
            1 => pos = pos.checked_add(8)?,
            5 => pos = pos.checked_add(4)?,
            _ => return None,
        }
    }
    Some((btype, dsize?))
}

/// Scans all blob offsets in `path` in a single sequential 4 MiB-buffered pass
/// with zero `lseek` calls.
fn scan_blob_offsets(path: &Path) -> Result<(Option<ByteOffset>, Vec<ByteOffset>)> {
    let f = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut r = BufReader::with_capacity(READ_BUF, f);
    let mut pos = 0u64;
    let mut header_off: Option<ByteOffset> = None;
    let mut offsets: Vec<ByteOffset> = Vec::new();
    let mut len_buf = [0u8; 4];
    let mut hdr_buf = Vec::with_capacity(64);
    loop {
        let mut filled = 0;
        while filled < 4 {
            let n = r.read(&mut len_buf[filled..4]).with_context(|| format!("scan {}", path.display()))?;
            if n == 0 {
                if filled == 0 {
                    return Ok((header_off, offsets));
                }
                anyhow::bail!("truncated PBF header length in {}", path.display());
            }
            filled += n;
        }
        let hlen = u32::from_be_bytes(len_buf) as usize;
        anyhow::ensure!(hlen <= 64 * 1024, "corrupt PBF header length {hlen} in {}", path.display());
        hdr_buf.resize(hlen, 0);
        r.read_exact(&mut hdr_buf).with_context(|| format!("scan {}", path.display()))?;
        let (btype, dsize) = parse_blob_header(&hdr_buf)
            .ok_or_else(|| anyhow::anyhow!("corrupt PBF BlobHeader at {pos} in {}", path.display()))?;
        match btype {
            b"OSMHeader" if header_off.is_none() => header_off = Some(ByteOffset(pos)),
            b"OSMData" => offsets.push(ByteOffset(pos)),
            _ => {}
        }
        skip_seq(&mut r, dsize).with_context(|| format!("scan {}", path.display()))?;
        pos += 4 + hlen as u64 + dsize;
    }
}

impl PbfIndex {
    pub fn open(path: &Path) -> Result<Self> {
        let (header_off, offsets) = scan_blob_offsets(path)?;
        let f = File::open(path).with_context(|| format!("open {}", path.display()))?;
        // Small 128 KiB buffer for the ~40 random probe seeks so each seek reads ~1 blob, not 4 MiB.
        let mut reader = BlobReader::new_seekable(BufReader::with_capacity(128 << 10, f)).with_context(|| format!("open {}", path.display()))?;
        let sorted = match header_off {
            Some(off) => matches!(reader.blob_from_offset(off)?.decode()?, BlobDecode::OsmHeader(h) if h.optional_features().iter().any(|x| x == "Sort.Type_then_ID")),
            None => false,
        };
        let n = offsets.len();
        let mut ranges = [0..n, 0..n, 0..n];
        if sorted && n > 0 {
            // Find first index where pred(bounds) is false using binary search.
            let mut part = |pred: fn((u8, u8)) -> bool| -> Result<Option<usize>> {
                let (mut lo, mut hi) = (0usize, n);
                while lo < hi {
                    let mid = lo + (hi - lo) / 2;
                    let BlobDecode::OsmData(b) = reader.blob_from_offset(offsets[mid])?.decode()? else { return Ok(None) };
                    let Some(bounds) = block_kind_bounds(&b) else { return Ok(None) };
                    if pred(bounds) { lo = mid + 1; } else { hi = mid; }
                }
                Ok(Some(lo))
            };
            // For sorted PBFs: min_kind and max_kind are monotonically non-decreasing.
            if let (Some(fw), Some(en), Some(fr), Some(ew)) = (part(|(_, mx)| mx < 1)?, part(|(mn, _)| mn == 0)?, part(|(_, mx)| mx < 2)?, part(|(mn, _)| mn <= 1)?) {
                ranges = [0..(en + 1).min(n), fw.saturating_sub(1)..(ew + 1).min(n), fr.saturating_sub(1)..n];
            }
        }
        Ok(PbfIndex { path: path.to_path_buf(), sorted, offsets, ranges })
    }

    pub fn range(&self, section: Section) -> Range<usize> {
        match section { Section::Nodes => self.ranges[0].clone(), Section::Ways => self.ranges[1].clone(), Section::Relations => self.ranges[2].clone(), Section::All => 0..self.offsets.len() }
    }

    /// Streams blobs in `section` through `f` in bounded parallel batches, delivering
    /// per-batch results to `sink` in blob order.
    pub fn for_each_batch<T: Send>(&self, section: Section, mut sink: impl FnMut(Vec<T>) -> Result<()>, f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<()> {
        let range = self.range(section);
        if range.is_empty() { return Ok(()); }
        let file = File::open(&self.path).with_context(|| format!("open {}", self.path.display()))?;
        let mut reader = BlobReader::new_seekable(BufReader::with_capacity(READ_BUF, file)).with_context(|| format!("open {}", self.path.display()))?;
        reader.seek(self.offsets[range.start]).with_context(|| format!("seek {}", self.path.display()))?;
        let (mut remaining, mut batch) = (range.len(), Vec::with_capacity(BATCH_BLOBS));
        while remaining > 0 {
            batch.clear();
            while remaining > 0 && batch.len() < BATCH_BLOBS {
                let Some(res) = reader.next() else { break };
                let blob = res.with_context(|| format!("read {}", self.path.display()))?;
                if blob.get_type() == BlobType::OsmData { batch.push(blob); remaining -= 1; }
            }
            if batch.is_empty() { break; }
            let decoded: Result<Vec<Option<T>>> = batch.par_iter().map(|blob| {
                Ok(match blob.decode().with_context(|| format!("decode {}", self.path.display()))? { BlobDecode::OsmData(block) => f(&block), _ => None })
            }).collect();
            let items: Vec<T> = decoded?.into_iter().flatten().collect();
            if !items.is_empty() { sink(items)?; }
        }
        Ok(())
    }
}

/// An indexed sequence of PBF files read in order.
#[derive(Clone, Debug)]
pub struct PbfSet { pub files: Vec<PbfIndex> }

impl PbfSet {
    pub fn open<P: AsRef<Path>>(pbfs: &[P]) -> Result<Self> {
        let paths: Vec<&Path> = pbfs.iter().map(AsRef::as_ref).collect();
        Ok(PbfSet { files: paths.par_iter().map(|p| PbfIndex::open(p)).collect::<Result<_>>()? })
    }
    pub fn for_each_batch<T: Send>(&self, section: Section, mut sink: impl FnMut(usize, Vec<T>) -> Result<()>, f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<()> {
        for (fi, file) in self.files.iter().enumerate() { file.for_each_batch(section, |items| sink(fi, items), &f)?; }
        Ok(())
    }
    pub fn for_each_block<T: Send>(&self, section: Section, f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<Vec<T>> {
        let mut out = Vec::new();
        self.for_each_batch(section, |_, items| { out.extend(items); Ok(()) }, f)?;
        Ok(out)
    }
}

pub(crate) fn for_each_node_pos(block: &PrimitiveBlock, mut f: impl FnMut(i64, i32, i32)) {
    for g in block.groups() {
        for n in g.dense_nodes() {
            f(n.id(), n.decimicro_lat(), n.decimicro_lon());
        }
        for n in g.nodes() {
            f(n.id(), n.decimicro_lat(), n.decimicro_lon());
        }
    }
}

// ---- spill & binary record helpers

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);
/// Directory for temporary spill files (`KANTE_TMPDIR`, else `std::env::temp_dir()`).
pub fn temp_dir() -> PathBuf {
    std::env::var_os("KANTE_TMPDIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir)
}

/// A temporary file removed automatically on drop.
pub struct TempFile {
    path: PathBuf,
}

impl TempFile {
    pub fn new(tag: &str) -> Result<(Self, File)> {
        let dir = temp_dir();
        fs::create_dir_all(&dir).with_context(|| format!("create {}", dir.display()))?;
        let path = dir.join(format!("kante-osm-{tag}-{}-{}.tmp", std::process::id(), TMP_SEQ.fetch_add(1, Ordering::Relaxed)));
        let file = File::create(&path).with_context(|| format!("create {}", path.display()))?;
        Ok((TempFile { path }, file))
    }
    pub fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempFile {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

pub fn door_kind_from_u8(b: u8) -> DoorKind {
    const KINDS: [DoorKind; 10] = [
        DoorKind::Main, DoorKind::Yes, DoorKind::Shop, DoorKind::Home, DoorKind::Staircase,
        DoorKind::Service, DoorKind::Exit, DoorKind::Emergency, DoorKind::Garage, DoorKind::Private,
    ];
    KINDS.get(b as usize).copied().unwrap_or(DoorKind::Address)
}

/// Write a slice of `i64` values as raw little-endian bytes.
pub fn write_i64s(w: &mut impl Write, vals: &[i64]) -> Result<()> {
    // 4096 i64s = 32 KiB stack buffer
    let mut buf = [0u8; 4096 * 8];
    for chunk in vals.chunks(4096) {
        for (i, &v) in chunk.iter().enumerate() {
            buf[i * 8..i * 8 + 8].copy_from_slice(&v.to_le_bytes());
        }
        w.write_all(&buf[..chunk.len() * 8])?;
    }
    Ok(())
}

/// Read up to `out.capacity()` `i64` values from `r` into `out` (clears `out` first).
pub fn read_i64_chunk(r: &mut impl Read, raw: &mut [u8], out: &mut Vec<i64>) -> Result<usize> {
    out.clear();
    let cap = raw.len() - (raw.len() % 8);
    let mut filled = 0;
    while filled < cap {
        let n = r.read(&mut raw[filled..cap])?;
        if n == 0 {
            break;
        }
        filled += n;
    }
    anyhow::ensure!(filled % 8 == 0, "truncated i64 spill file");
    out.extend(raw[..filled].as_chunks::<8>().0.iter().copied().map(i64::from_le_bytes));
    Ok(filled / 8)
}

/// Deduplicates and sorts `total` `i64` ids stored in `path` without holding a
/// full unsorted copy in memory (uses 16 hash buckets on disk above 25 M ids).
pub fn dedup_i64_file(path: &Path, total: usize) -> Result<Vec<i64>> {
    if total == 0 {
        return Ok(Vec::new());
    }
    const IN_MEM_LIMIT: usize = 25_000_000;
    if total <= IN_MEM_LIMIT {
        let mut r = BufReader::with_capacity(READ_BUF, File::open(path)?);
        let mut raw = vec![0u8; 4 << 20];
        let mut ids = Vec::with_capacity(total);
        let mut chunk = Vec::with_capacity(raw.len() / 8);
        while read_i64_chunk(&mut r, &mut raw, &mut chunk)? > 0 {
            ids.extend_from_slice(&chunk);
        }
        ids.par_sort_unstable();
        ids.dedup();
        ids.shrink_to_fit();
        return Ok(ids);
    }

    const BUCKETS: usize = 16;
    let mut tmps: Vec<TempFile> = Vec::with_capacity(BUCKETS);
    let mut writers: Vec<BufWriter<File>> = Vec::with_capacity(BUCKETS);
    let mut counts = [0usize; BUCKETS];
    for b in 0..BUCKETS {
        let (t, f) = TempFile::new(&format!("idb{b}"))?;
        tmps.push(t);
        writers.push(BufWriter::with_capacity(1 << 20, f));
    }
    {
        let mut r = BufReader::with_capacity(READ_BUF, File::open(path)?);
        let mut raw = vec![0u8; 4 << 20];
        let mut chunk = Vec::with_capacity(raw.len() / 8);
        let mut per: Vec<Vec<i64>> = (0..BUCKETS).map(|_| Vec::with_capacity(4096)).collect();
        while read_i64_chunk(&mut r, &mut raw, &mut chunk)? > 0 {
            for &id in &chunk {
                let b = ((id as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) >> 60) as usize;
                per[b].push(id);
            }
            for b in 0..BUCKETS {
                if !per[b].is_empty() {
                    counts[b] += per[b].len();
                    write_i64s(&mut writers[b], &per[b])?;
                    per[b].clear();
                }
            }
        }
        for w in &mut writers {
            w.flush()?;
        }
    }
    drop(writers);

    let mut out: Vec<i64> = Vec::new();
    let mut raw = vec![0u8; 4 << 20];
    let mut chunk = Vec::with_capacity(raw.len() / 8);
    for (b, tmp) in tmps.into_iter().enumerate() {
        let n = counts[b];
        if n == 0 {
            continue;
        }
        let mut buf = Vec::with_capacity(n);
        {
            let mut r = BufReader::with_capacity(READ_BUF, File::open(tmp.path())?);
            while read_i64_chunk(&mut r, &mut raw, &mut chunk)? > 0 {
                buf.extend_from_slice(&chunk);
            }
        }
        drop(tmp); // unlink bucket file immediately
        buf.par_sort_unstable();
        buf.dedup();
        out.extend_from_slice(&buf);
    }
    out.par_sort_unstable();
    out.shrink_to_fit();
    Ok(out)
}
