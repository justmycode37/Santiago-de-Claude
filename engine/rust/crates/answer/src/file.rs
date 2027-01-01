//! The files a browser loads (`kante-client`): gzip, a tag with the release they are of, then the value.
use anyhow::{ensure, Context, Result};
use bincode::Options;
use flate2::{
    bufread::{DeflateDecoder, GzDecoder},
    write::{DeflateEncoder, GzEncoder},
    Compression,
};
use serde::{de::DeserializeOwned, Serialize};
use std::io::{BufReader, BufWriter, Read, Write};

const MAGIC: &[u8; 8] = b"KANTE-B1";
const MAGIC_V4: &[u8; 8] = b"KANTE-B2";
const MAGIC_V4R: &[u8; 8] = b"KANTE-R2";
const LIMIT: u64 = 512 << 20;

pub type Out<'a> = BufWriter<GzEncoder<&'a mut Vec<u8>>>;
pub type In<'a> = BufReader<GzDecoder<&'a [u8]>>;
pub type OutV4<'a> = FastWriter<DeflateEncoder<&'a mut Vec<u8>>>;
pub type InV4<'a> = FastReader<DeflateDecoder<&'a [u8]>>;

/// Buffered streaming writer with inline zigzag-LEB128 varints (no per-int bincode overhead).
pub struct FastWriter<W: Write> {
    buf: Vec<u8>,
    w: W,
}

impl<W: Write> FastWriter<W> {
    pub fn new(w: W) -> Self {
        Self { buf: Vec::with_capacity(65536), w }
    }
    #[inline]
    fn ensure_room(&mut self, n: usize) -> Result<()> {
        if self.buf.len() + n > self.buf.capacity() {
            self.flush_buf()?;
        }
        Ok(())
    }
    #[cold]
    fn flush_buf(&mut self) -> Result<()> {
        if !self.buf.is_empty() {
            self.w.write_all(&self.buf)?;
            self.buf.clear();
        }
        Ok(())
    }
    pub fn into_inner(mut self) -> Result<W> {
        self.flush_buf()?;
        Ok(self.w)
    }
    #[inline(always)]
    pub fn put_u8(&mut self, v: u8) -> Result<()> {
        self.ensure_room(1)?;
        self.buf.push(v);
        Ok(())
    }
    #[inline(always)]
    pub fn put_u16_le(&mut self, v: u16) -> Result<()> {
        self.ensure_room(2)?;
        self.buf.extend_from_slice(&v.to_le_bytes());
        Ok(())
    }
    #[inline(always)]
    pub fn put_u32_le(&mut self, v: u32) -> Result<()> {
        self.ensure_room(4)?;
        self.buf.extend_from_slice(&v.to_le_bytes());
        Ok(())
    }
    #[inline(always)]
    pub fn put_i32_le(&mut self, v: i32) -> Result<()> {
        self.ensure_room(4)?;
        self.buf.extend_from_slice(&v.to_le_bytes());
        Ok(())
    }
    #[inline(always)]
    pub fn put_u64_le(&mut self, v: u64) -> Result<()> {
        self.ensure_room(8)?;
        self.buf.extend_from_slice(&v.to_le_bytes());
        Ok(())
    }
    #[inline(always)]
    pub fn put_f32_le(&mut self, v: f32) -> Result<()> {
        self.put_u32_le(v.to_bits())
    }
    #[inline(always)]
    pub fn put_u64(&mut self, mut v: u64) -> Result<()> {
        self.ensure_room(10)?;
        while v >= 0x80 {
            self.buf.push((v as u8) | 0x80);
            v >>= 7;
        }
        self.buf.push(v as u8);
        Ok(())
    }
    #[inline(always)]
    pub fn put_u32(&mut self, v: u32) -> Result<()> {
        self.put_u64(v as u64)
    }
    #[inline(always)]
    pub fn put_i64(&mut self, v: i64) -> Result<()> {
        self.put_u64(((v << 1) ^ (v >> 63)) as u64)
    }
    #[inline(always)]
    pub fn put_i32(&mut self, v: i32) -> Result<()> {
        self.put_u32(((v << 1) ^ (v >> 31)) as u32)
    }
    #[inline]
    pub fn put_bytes(&mut self, b: &[u8]) -> Result<()> {
        if b.len() <= self.buf.capacity() - self.buf.len() {
            self.buf.extend_from_slice(b);
        } else {
            self.flush_buf()?;
            if b.len() * 2 <= self.buf.capacity() {
                self.buf.extend_from_slice(b);
            } else {
                self.w.write_all(b)?;
            }
        }
        Ok(())
    }
    #[inline]
    pub fn put_str(&mut self, s: &str) -> Result<()> {
        self.put_u32(u32::try_from(s.len()).context("string too long")?)?;
        self.put_bytes(s.as_bytes())
    }
    pub fn put_steps(&mut self, v: impl ExactSizeIterator<Item = i32>) -> Result<()> {
        self.put_u32(u32::try_from(v.len()).context("column too long")?)?;
        let mut last = 0i32;
        for x in v {
            self.put_i32(x.wrapping_sub(last))?;
            last = x;
        }
        Ok(())
    }
    pub fn put_u32_steps(&mut self, v: impl ExactSizeIterator<Item = u32>) -> Result<()> {
        self.put_steps(v.map(|x| x as i32))
    }
}

impl<W: Write> Write for FastWriter<W> {
    fn write(&mut self, src: &[u8]) -> std::io::Result<usize> {
        if src.len() <= self.buf.capacity() - self.buf.len() {
            self.buf.extend_from_slice(src);
        } else {
            if !self.buf.is_empty() {
                self.w.write_all(&self.buf)?;
                self.buf.clear();
            }
            if src.len() * 2 <= self.buf.capacity() {
                self.buf.extend_from_slice(src);
            } else {
                self.w.write_all(src)?;
            }
        }
        Ok(src.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        if !self.buf.is_empty() {
            self.w.write_all(&self.buf)?;
            self.buf.clear();
        }
        self.w.flush()
    }
}

/// Buffered streaming reader with inline slice zigzag-LEB128 varints (no extra full-file RAM peak).
pub struct FastReader<R: Read> {
    buf: Vec<u8>,
    pos: usize,
    end: usize,
    r: R,
}

impl<R: Read> FastReader<R> {
    pub fn with_capacity(cap: usize, r: R) -> Self {
        Self { buf: vec![0u8; cap.clamp(4096, 65536)], pos: 0, end: 0, r }
    }
    #[cold]
    fn fill(&mut self, need: usize) -> Result<usize> {
        let avail = self.end - self.pos;
        if avail > 0 && self.pos > 0 {
            self.buf.copy_within(self.pos..self.end, 0);
        }
        self.pos = 0;
        self.end = avail;
        while self.end < need && self.end < self.buf.len() {
            let n = self.r.read(&mut self.buf[self.end..])?;
            if n == 0 {
                break;
            }
            self.end += n;
        }
        Ok(self.end)
    }
    #[inline(always)]
    pub fn get_u8(&mut self) -> Result<u8> {
        if self.pos < self.end {
            let b = unsafe { *self.buf.get_unchecked(self.pos) };
            self.pos += 1;
            return Ok(b);
        }
        ensure!(self.fill(1)? >= 1, "unexpected end of file");
        let b = self.buf[0];
        self.pos = 1;
        Ok(b)
    }
    #[inline(always)]
    pub fn get_u64(&mut self) -> Result<u64> {
        if self.end - self.pos >= 10 {
            let b0 = unsafe { *self.buf.get_unchecked(self.pos) };
            if b0 < 0x80 {
                self.pos += 1;
                return Ok(b0 as u64);
            }
            let b1 = unsafe { *self.buf.get_unchecked(self.pos + 1) };
            if b1 < 0x80 {
                self.pos += 2;
                return Ok(((b0 & 0x7f) as u64) | ((b1 as u64) << 7));
            }
            let mut val = ((b0 & 0x7f) as u64) | (((b1 & 0x7f) as u64) << 7);
            let mut shift = 14u32;
            let mut idx = self.pos + 2;
            loop {
                let b = unsafe { *self.buf.get_unchecked(idx) };
                idx += 1;
                val |= ((b & 0x7f) as u64) << shift;
                if b < 0x80 {
                    self.pos = idx;
                    return Ok(val);
                }
                shift += 7;
                ensure!(shift < 64, "varint overflow");
            }
        }
        self.get_u64_slow()
    }
    #[cold]
    fn get_u64_slow(&mut self) -> Result<u64> {
        let mut val = 0u64;
        let mut shift = 0u32;
        loop {
            let b = self.get_u8()?;
            val |= ((b & 0x7f) as u64) << shift;
            if b < 0x80 {
                return Ok(val);
            }
            shift += 7;
            ensure!(shift < 64, "varint overflow");
        }
    }
    #[inline(always)]
    pub fn get_u32(&mut self) -> Result<u32> {
        let v = self.get_u64()?;
        u32::try_from(v).context("u32 varint overflow")
    }
    #[inline(always)]
    pub fn get_i64(&mut self) -> Result<i64> {
        let u = self.get_u64()?;
        Ok(((u >> 1) as i64) ^ -((u & 1) as i64))
    }
    #[inline(always)]
    pub fn get_i32(&mut self) -> Result<i32> {
        let u = self.get_u32()?;
        Ok(((u >> 1) as i32) ^ -((u & 1) as i32))
    }
    #[inline(always)]
    pub fn get_u16_le(&mut self) -> Result<u16> {
        let mut b = [0u8; 2];
        self.get_bytes(&mut b)?;
        Ok(u16::from_le_bytes(b))
    }
    #[inline(always)]
    pub fn get_u32_le(&mut self) -> Result<u32> {
        let mut b = [0u8; 4];
        self.get_bytes(&mut b)?;
        Ok(u32::from_le_bytes(b))
    }
    #[inline(always)]
    pub fn get_i32_le(&mut self) -> Result<i32> {
        let mut b = [0u8; 4];
        self.get_bytes(&mut b)?;
        Ok(i32::from_le_bytes(b))
    }
    #[inline(always)]
    pub fn get_u64_le(&mut self) -> Result<u64> {
        let mut b = [0u8; 8];
        self.get_bytes(&mut b)?;
        Ok(u64::from_le_bytes(b))
    }
    #[inline(always)]
    pub fn get_f32_le(&mut self) -> Result<f32> {
        Ok(f32::from_bits(self.get_u32_le()?))
    }
    #[inline]
    pub fn get_bytes(&mut self, mut dst: &mut [u8]) -> Result<()> {
        let avail = self.end - self.pos;
        if dst.len() <= avail {
            dst.copy_from_slice(&self.buf[self.pos..self.pos + dst.len()]);
            self.pos += dst.len();
            return Ok(());
        }
        if avail > 0 {
            dst[..avail].copy_from_slice(&self.buf[self.pos..self.end]);
            dst = &mut dst[avail..];
            self.pos = self.end;
        }
        if dst.len() * 2 <= self.buf.len() {
            ensure!(self.fill(dst.len())? >= dst.len(), "unexpected end of file");
            dst.copy_from_slice(&self.buf[..dst.len()]);
            self.pos = dst.len();
        } else {
            self.r.read_exact(dst)?;
        }
        Ok(())
    }
    pub fn get_str(&mut self) -> Result<String> {
        let n = self.get_u32()? as usize;
        ensure!(n as u64 <= LIMIT, "string too long");
        let mut b = vec![0u8; n];
        self.get_bytes(&mut b)?;
        String::from_utf8(b).context("invalid utf-8")
    }
    pub fn get_steps(&mut self, len: usize, mut each: impl FnMut(usize, i32)) -> Result<()> {
        let n = self.get_u32()? as usize;
        ensure!(n == len, "columns of different lengths");
        let mut last = 0i32;
        for i in 0..n {
            last = last.wrapping_add(self.get_i32()?);
            each(i, last);
        }
        Ok(())
    }
    pub fn get_vec<T>(&mut self, of: impl Fn(i32) -> T) -> Result<Vec<T>> {
        let n = self.get_u32()? as usize;
        ensure!(n as u64 <= LIMIT / size_of::<T>().max(1) as u64, "too long a column");
        let mut out = Vec::with_capacity(n);
        let mut last = 0i32;
        for _ in 0..n {
            last = last.wrapping_add(self.get_i32()?);
            out.push(of(last));
        }
        Ok(out)
    }
    pub fn ensure_eof(&mut self) -> Result<()> {
        if self.pos < self.end {
            anyhow::bail!("more in the file than expected");
        }
        ensure!(self.fill(1)? == 0, "more in the file than expected");
        Ok(())
    }
}

impl<R: Read> Read for FastReader<R> {
    fn read(&mut self, dst: &mut [u8]) -> std::io::Result<usize> {
        if self.pos < self.end {
            let n = dst.len().min(self.end - self.pos);
            dst[..n].copy_from_slice(&self.buf[self.pos..self.pos + n]);
            self.pos += n;
            return Ok(n);
        }
        if dst.len() >= self.buf.len() {
            return self.r.read(dst);
        }
        self.pos = 0;
        self.end = self.r.read(&mut self.buf)?;
        let n = dst.len().min(self.end);
        dst[..n].copy_from_slice(&self.buf[..n]);
        self.pos = n;
        Ok(n)
    }
}

pub fn check_v4_header(data: &[u8], release: u64) -> Result<u64> {
    ensure!(data.len() >= 16, "not a file of Kante's");
    ensure!(&data[..8] == MAGIC_V4 || &data[..8] == MAGIC_V4R, "a file for another version of the app");
    let own = u64::from_le_bytes(data[8..16].try_into().unwrap());
    ensure!(release == 0 || own == release, "a file of another release");
    Ok(own)
}

pub fn write_v4(release: u64, body: impl FnOnce(&mut OutV4) -> Result<()>) -> Result<Vec<u8>> {
    let mut data = Vec::with_capacity(64);
    data.extend_from_slice(MAGIC_V4);
    data.extend_from_slice(&release.to_le_bytes());
    let mut w = FastWriter::new(DeflateEncoder::new(&mut data, Compression::best()));
    body(&mut w)?;
    w.into_inner()?.finish()?;
    Ok(data)
}

pub fn read_v4<T>(data: &[u8], release: u64, body: impl FnOnce(&mut InV4) -> Result<T>) -> Result<(u64, T)> {
    let own = check_v4_header(data, release)?;
    ensure!(&data[..8] == MAGIC_V4, "expected KANTE-B2 stream");
    let cap = data.len().saturating_mul(4).clamp(4096, 65536);
    let mut r = FastReader::with_capacity(cap, DeflateDecoder::new(&data[16..]));
    let v = body(&mut r)?;
    r.ensure_eof()?;
    Ok((own, v))
}

/// Write a pre-encoded raw byte payload with a 20-byte header (`KANTE-R2`, `release`, `uncompressed_len`)
/// so `inflate_v4` can inflate directly into one exact-size `Vec<u8>` with zero temp buffer or copy.
pub fn write_v4_raw(release: u64, payload: &[u8]) -> Result<Vec<u8>> {
    let len = u32::try_from(payload.len()).context("payload too large")?;
    let mut data = Vec::with_capacity(payload.len() / 2 + 24);
    data.extend_from_slice(MAGIC_V4R);
    data.extend_from_slice(&release.to_le_bytes());
    data.extend_from_slice(&len.to_le_bytes());
    let mut enc = DeflateEncoder::new(&mut data, Compression::best());
    enc.write_all(payload)?;
    enc.finish()?;
    Ok(data)
}

/// Inflate a `KANTE-R2` file directly into one exact-size `Vec<u8>` (zero intermediate buffer or memcpy).
pub fn inflate_v4(data: &[u8], release: u64) -> Result<(u64, Vec<u8>)> {
    ensure!(data.len() >= 20, "not a file of Kante's");
    ensure!(&data[..8] == MAGIC_V4R, "a file for another version of the app");
    let own = u64::from_le_bytes(data[8..16].try_into().unwrap());
    ensure!(release == 0 || own == release, "a file of another release");
    let want = u32::from_le_bytes(data[16..20].try_into().unwrap()) as usize;
    ensure!(want as u64 <= LIMIT, "payload too large");
    let mut out = Vec::with_capacity(want);
    DeflateDecoder::new(&data[20..]).take(LIMIT + 1).read_to_end(&mut out)?;
    ensure!(out.len() == want, "inflated length mismatch");
    Ok((own, out))
}

pub fn put(w: &mut impl Write, v: &(impl Serialize + ?Sized)) -> Result<()> {
    Ok(bincode::DefaultOptions::new().serialize_into(w, v)?)
}
pub fn get<T: DeserializeOwned>(r: &mut impl Read) -> Result<T> {
    Ok(bincode::DefaultOptions::new().with_limit(LIMIT).deserialize_from(r)?)
}

/// A column of numbers, as the steps from one to the next: they are small, and small numbers take one byte.
pub fn put_steps(w: &mut impl Write, v: impl ExactSizeIterator<Item = i32>) -> Result<()> {
    put(w, &v.len())?;
    let mut last = 0i32;
    for x in v {
        put(w, &x.wrapping_sub(last))?;
        last = x;
    }
    Ok(())
}
/// A column beside one of `len` rows.
pub fn get_steps(r: &mut impl Read, len: usize, mut each: impl FnMut(usize, i32)) -> Result<()> {
    let (n, mut last): (usize, i32) = (get(r)?, 0);
    ensure!(n == len, "columns of different lengths");
    for i in 0..n {
        last = last.wrapping_add(get(r)?);
        each(i, last);
    }
    Ok(())
}
/// Made at its full size: memory a browser once gave to a page is never given back.
pub fn get_vec<T>(r: &mut impl Read, of: impl Fn(i32) -> T) -> Result<Vec<T>> {
    let (n, mut last): (usize, i32) = (get(r)?, 0);
    ensure!(n as u64 <= LIMIT / size_of::<T>().max(1) as u64, "too long a column");
    let mut out = Vec::with_capacity(n);
    for _ in 0..n {
        last = last.wrapping_add(get(r)?);
        out.push(of(last));
    }
    Ok(out)
}

pub fn write(release: u64, body: impl FnOnce(&mut Out) -> Result<()>) -> Result<Vec<u8>> {
    let mut data = Vec::new();
    let mut w = BufWriter::with_capacity(1 << 16, GzEncoder::new(&mut data, Compression::best()));
    w.write_all(MAGIC)?;
    w.write_all(&release.to_le_bytes())?;
    body(&mut w)?;
    w.into_inner().map_err(|e| e.into_error())?.finish()?;
    Ok(data)
}
fn head(r: &mut impl Read, release: u64) -> Result<u64> {
    let (mut magic, mut own) = ([0; 8], [0; 8]);
    r.read_exact(&mut magic).context("not a file of Kante's")?;
    r.read_exact(&mut own)?;
    let own = u64::from_le_bytes(own);
    ensure!(&magic == MAGIC, "a file for another version of the app");
    ensure!(release == 0 || own == release, "a file of another release");
    Ok(own)
}
/// `release`: the one it has to be of, or 0 for the file that says which it is.
pub fn read<T>(data: &[u8], release: u64, body: impl FnOnce(&mut In) -> Result<T>) -> Result<(u64, T)> {
    let mut r = BufReader::with_capacity(1 << 16, GzDecoder::new(data));
    let own = head(&mut r, release)?;
    let v = body(&mut r)?;
    ensure!(r.read(&mut [0])? == 0, "more in the file than expected");
    Ok((own, v))
}
pub fn write_one(release: u64, v: &(impl Serialize + ?Sized)) -> Result<Vec<u8>> {
    write(release, |w| put(w, v))
}
/// (All of it unpacked at once, for the small ones: quicker than bit by bit.)
pub fn read_one<T: DeserializeOwned>(data: &[u8], release: u64) -> Result<T> {
    let mut all = Vec::with_capacity(data.len().min(1 << 20) * 4);
    GzDecoder::new(data).take(LIMIT).read_to_end(&mut all).context("not a file of Kante's")?;
    let mut r = &*all;
    head(&mut r, release)?;
    let v = get(&mut r)?;
    ensure!(r.is_empty(), "more in the file than expected");
    Ok(v)
}
