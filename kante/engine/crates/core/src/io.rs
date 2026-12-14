//! Binary cache files (`data/built/*.bin`), read in place: the arrays of a cache ([`crate::flat::Arr`]) are its
//! raw bytes, read from the file mapped into memory and never copied; the rest (a small header) is bincode.
//!
//! ```text
//! "KANTE\0\0\x02" | schema length (u32) | schema | arrays, each at a multiple of 64 | header (bincode)
//!   | header offset (u64) | header length (u64) | file length (u64) | "KANTEEND"
//! ```
//!
//! The schema is a caller-chosen version string, so a stale cache from an older struct layout is rejected instead of
//! misread. A file is written to a new name and renamed over the old one: an engine that has the old one mapped keeps
//! reading it as it was.

use crate::flat::{self, Mapping, Sink};
use anyhow::{bail, Context, Result};
use serde::{de::DeserializeOwned, Serialize};
use std::fs::File;
use std::io::{BufWriter, Read, Write};
use std::path::Path;
use std::sync::Arc;

const MAGIC: &[u8; 8] = b"KANTE\0\0\x02";
const END: &[u8; 8] = b"KANTEEND";
const TRAILER: usize = 8 * 3 + 8;

/// Write `value` to `path` atomically (temp file + rename). `schema` is a caller-chosen version string; bump it
/// whenever the struct layout changes.
pub fn save<T: Serialize>(path: &Path, schema: &str, value: &T) -> Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    {
        let mut w = BufWriter::with_capacity(8 << 20, File::create(&tmp).with_context(|| format!("create {}", tmp.display()))?);
        w.write_all(MAGIC)?;
        let s = schema.as_bytes();
        w.write_all(&(s.len() as u32).to_le_bytes())?;
        w.write_all(s)?;
        let pos = (MAGIC.len() + 4 + s.len()) as u64;
        // (serialize_into, not serialize: that one serialises twice, the first time to measure, and would write the
        // arrays twice)
        let mut header = Vec::new();
        let (r, sink) = flat::with_sink(Sink { w: Box::new(w), pos }, || bincode::serialize_into(&mut header, value));
        r?;
        let Sink { mut w, pos } = sink;
        w.write_all(&header)?;
        let len = pos + header.len() as u64 + TRAILER as u64;
        for v in [pos, header.len() as u64, len] {
            w.write_all(&v.to_le_bytes())?;
        }
        w.write_all(END)?;
        w.flush()?;
    }
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// [`save`] for a value too large to hold, made a part at a time: its arrays, in the order the value serialises them,
/// are copied from `arrays` (files of their items' raw bytes, `size` bytes an item), and `header` gives the value with
/// each array as its place in the file, (offset, items): what an array serialises as when [`save`] writes it. The
/// file is the one [`save`] writes for the value with those arrays, byte for byte; [`load`] reads it alike.
pub fn save_from_files<H: Serialize>(path: &Path, schema: &str, arrays: &[(&Path, usize)], header: impl FnOnce(&[(u64, u64)]) -> H) -> Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    {
        let mut w = BufWriter::with_capacity(8 << 20, File::create(&tmp).with_context(|| format!("create {}", tmp.display()))?);
        w.write_all(MAGIC)?;
        let s = schema.as_bytes();
        w.write_all(&(s.len() as u32).to_le_bytes())?;
        w.write_all(s)?;
        let mut pos = (MAGIC.len() + 4 + s.len()) as u64;
        let mut placed = Vec::with_capacity(arrays.len());
        for &(file, size) in arrays {
            let pad = (flat::ALIGN - pos % flat::ALIGN) % flat::ALIGN;
            w.write_all(&[0u8; flat::ALIGN as usize][..pad as usize])?;
            pos += pad;
            let n = std::io::copy(&mut File::open(file).with_context(|| format!("open {}", file.display()))?, &mut w)?;
            if size == 0 || n % size as u64 != 0 {
                bail!("{}: {n} bytes, not items of {size}", file.display());
            }
            placed.push((pos, n / size as u64));
            pos += n;
        }
        let head = bincode::serialize(&header(&placed))?;
        w.write_all(&head)?;
        let len = pos + head.len() as u64 + TRAILER as u64;
        for v in [pos, head.len() as u64, len] {
            w.write_all(&v.to_le_bytes())?;
        }
        w.write_all(END)?;
        w.flush()?;
    }
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// Read a file [`save`] wrote: the header decoded, the arrays in place in the file mapped into memory.
pub fn load<T: DeserializeOwned>(path: &Path, schema: &str) -> Result<T> {
    let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let map = Arc::new(Mapping::open(&file).with_context(|| format!("map {}", path.display()))?);
    let b = map.bytes();
    let head = MAGIC.len() + 4;
    if b.len() < head + TRAILER || &b[..MAGIC.len()] != MAGIC {
        bail!("{}: not a Kante cache file (or one from before the caches were read in place; rebuild the data)", path.display());
    }
    let n = u32::from_le_bytes(b[8..12].try_into().unwrap()) as usize;
    let got = b.get(head..head + n).unwrap_or_default();
    if got != schema.as_bytes() {
        bail!("{}: schema {:?} but expected {:?}; rebuild the data", path.display(), String::from_utf8_lossy(got), schema);
    }
    let t = &b[b.len() - TRAILER..];
    let word = |i: usize| u64::from_le_bytes(t[i * 8..i * 8 + 8].try_into().unwrap());
    let (off, len, total) = (word(0), word(1), word(2));
    if &t[24..] != END || total != b.len() as u64 || off.checked_add(len).is_none_or(|e| e + TRAILER as u64 != total) {
        bail!("{}: cut short or damaged (rebuild the data)", path.display());
    }
    let header = &b[off as usize..(off + len) as usize];
    let v = flat::with_source(map.clone(), || bincode::deserialize(header)).with_context(|| format!("read {}", path.display()))?;
    Ok(v)
}

/// The schema a cache file was written with, or None if it is not one (or cannot be read).
pub fn schema_of(path: &Path) -> Option<String> {
    let mut r = File::open(path).ok()?;
    let mut magic = [0u8; 8];
    r.read_exact(&mut magic).ok()?;
    if &magic != MAGIC {
        return None;
    }
    let mut len = [0u8; 4];
    r.read_exact(&mut len).ok()?;
    let n = u32::from_le_bytes(len) as usize;
    if n > 256 {
        return None;
    }
    let mut s = vec![0u8; n];
    r.read_exact(&mut s).ok()?;
    String::from_utf8(s).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flat::{Arr, Strs};

    #[derive(Serialize, serde::Deserialize, PartialEq, Debug)]
    struct S {
        name: String,
        a: Arr<u32>,
        b: Vec<Arr<u8>>,
        c: Arr<[i16; 2]>,
        s: Strs,
        e: Arr<u64>,
    }

    #[test]
    fn arrays_read_in_place() {
        let dir = std::env::temp_dir().join(format!("kante-io-test-{}", std::process::id()));
        let p = dir.join("x.bin");
        let v = S {
            name: "x".into(),
            a: (0..1000u32).collect(),
            b: vec![vec![1u8, 2, 3].into(), Arr::new()],
            c: vec![[1, -2], [3, 4]].into(),
            s: ["", "zürich", "bern"].into_iter().collect(),
            e: Arr::new(),
        };
        save(&p, "t-1", &v).unwrap();
        // each array once: 4000 + 3 + 8 bytes, each at a multiple of 64, and the rest small
        assert!(std::fs::metadata(&p).unwrap().len() < 4000 + 64 * 5 + 200);
        let w: S = load(&p, "t-1").unwrap();
        assert_eq!(v, w);
        assert!(w.a.is_mapped() && w.c.is_mapped() && w.b[0].is_mapped());
        assert_eq!(&w.s[1], "zürich");
        assert_eq!(w.s.len(), 3);
        assert!(load::<S>(&p, "t-2").is_err());
        assert_eq!(schema_of(&p).as_deref(), Some("t-1"));
        // a mapped array changes as a copy
        let mut w = w;
        w.a.push(7);
        assert!(!w.a.is_mapped());
        assert_eq!(w.a.len(), 1001);
        // plain bincode (no file): as a Vec would
        let bytes = bincode::serialize(&v.a).unwrap();
        assert_eq!(bytes, bincode::serialize(&v.a.to_vec()).unwrap());
        // cut short
        let all = std::fs::read(&p).unwrap();
        drop(w);
        std::fs::write(&p, &all[..all.len() - 3]).unwrap();
        assert!(load::<S>(&p, "t-1").is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn arrays_from_files_are_the_file_save_writes() {
        #[derive(Serialize, serde::Deserialize, PartialEq, Debug)]
        struct T {
            name: String,
            a: Arr<u64>,
            b: Arr<u32>,
            c: Arr<f32>,
        }
        #[derive(Serialize)]
        struct Head<'a> {
            name: &'a str,
            a: (u64, u64),
            b: (u64, u64),
            c: (u64, u64),
        }
        let dir = std::env::temp_dir().join(format!("kante-io-parts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let v = T { name: "parts".into(), a: (0..1001u64).map(|x| x * 3).collect(), b: Arr::new(), c: vec![1.5f32, -2.0, 7.25].into() };
        save(&dir.join("whole.bin"), "t-1", &v).unwrap();
        let raw = |name: &str, bytes: &[u8]| {
            let p = dir.join(name);
            std::fs::write(&p, bytes).unwrap();
            p
        };
        let a = raw("a", &v.a.iter().flat_map(|x| x.to_ne_bytes()).collect::<Vec<u8>>());
        let b = raw("b", &[]);
        let c = raw("c", &v.c.iter().flat_map(|x| x.to_ne_bytes()).collect::<Vec<u8>>());
        save_from_files(&dir.join("parts.bin"), "t-1", &[(&a, 8), (&b, 4), (&c, 4)], |at| Head { name: "parts", a: at[0], b: at[1], c: at[2] }).unwrap();
        assert_eq!(std::fs::read(dir.join("whole.bin")).unwrap(), std::fs::read(dir.join("parts.bin")).unwrap());
        assert_eq!(load::<T>(&dir.join("parts.bin"), "t-1").unwrap(), v);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
