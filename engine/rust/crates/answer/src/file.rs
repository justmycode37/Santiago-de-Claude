//! The files a browser loads (`kante-client`): gzip, a tag with the release they are of, then the value.
use anyhow::{ensure, Context, Result};
use bincode::Options;
use flate2::{bufread::GzDecoder, write::GzEncoder, Compression};
use serde::{de::DeserializeOwned, Serialize};
use std::io::{BufRead, BufReader, BufWriter, Read, Write};

const MAGIC: &[u8; 8] = b"KANTE-B1";
const LIMIT: u64 = 512 << 20;

pub type Out<'a> = BufWriter<GzEncoder<&'a mut Vec<u8>>>;
pub type In<'a> = BufReader<GzDecoder<&'a [u8]>>;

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
// Most bincode deltas are single-byte zigzag values. Read those straight
// from the buffer, leaving longer values and buffer boundaries to bincode.
fn steps(r: &mut impl BufRead, len: usize, mut each: impl FnMut(usize, i32)) -> Result<()> {
    let (mut i, mut last) = (0, 0i32);
    while i < len {
        let bytes = r.fill_buf()?;
        let mut used = 0;
        for &b in bytes.iter().take(len - i) {
            if b > 250 {
                break;
            }
            last = last.wrapping_add(i32::from(b >> 1) ^ -i32::from(b & 1));
            each(i, last);
            i += 1;
            used += 1;
        }
        r.consume(used);
        if i < len {
            last = last.wrapping_add(get(r)?);
            each(i, last);
            i += 1;
        }
    }
    Ok(())
}
/// A column beside one of `len` rows.
pub fn get_steps(r: &mut impl BufRead, len: usize, each: impl FnMut(usize, i32)) -> Result<()> {
    ensure!(get::<usize>(r)? == len, "columns of different lengths");
    steps(r, len, each)
}
/// Made at its full size: memory a browser once gave to a page is never given back.
pub fn get_vec<T>(r: &mut impl BufRead, of: impl Fn(i32) -> T) -> Result<Vec<T>> {
    let n: usize = get(r)?;
    ensure!(n as u64 <= LIMIT / size_of::<T>().max(1) as u64, "too long a column");
    let mut out = Vec::with_capacity(n);
    steps(r, n, |_, v| out.push(of(v)))?;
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

#[test]
fn delta_columns_cross_buffers() -> Result<()> {
    let values = [0, -1, 124, 250, -200, i32::MAX, i32::MIN, 7, 7];
    let mut data = Vec::new();
    put_steps(&mut data, values.into_iter())?;
    for n in 1..=data.len() {
        let mut r = BufReader::with_capacity(n, data.as_slice());
        assert_eq!(get_vec(&mut r, |x| x)?, values);
    }
    assert!(get_vec(&mut &data[..data.len() - 1], |x| x).is_err());
    Ok(())
}
