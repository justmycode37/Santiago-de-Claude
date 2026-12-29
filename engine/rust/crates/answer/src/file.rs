//! The files a browser loads (`kante-client`): gzip, a tag with the release they are of, then the value.
use anyhow::{ensure, Context, Result};
use bincode::Options;
use flate2::{bufread::GzDecoder, write::GzEncoder, Compression};
use serde::{de::DeserializeOwned, Serialize};
use std::io::{BufReader, BufWriter, Read, Write};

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

#[cfg(test)]
mod tests {
    use super::*;

    fn gzip_raw(raw: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut enc = GzEncoder::new(&mut out, Compression::fast());
        enc.write_all(raw).unwrap();
        enc.finish().unwrap();
        out
    }

    #[test]
    fn write_and_read_one_round_trip_and_wildcard_release() {
        let payload = (42u32, "Bern".to_string(), vec![-1i32, 0, 7]);
        let bytes = write_one(0x1234, &payload).unwrap();

        let exact: (u32, String, Vec<i32>) = read_one(&bytes, 0x1234).unwrap();
        assert_eq!(exact, payload);

        let any: (u32, String, Vec<i32>) = read_one(&bytes, 0).unwrap();
        assert_eq!(any, payload);

        let (own, streamed): (u64, (u32, String, Vec<i32>)) = read(&bytes, 0, |r| get(r)).unwrap();
        assert_eq!((own, streamed), (0x1234, payload));
    }

    #[test]
    fn magic_and_truncated_input_are_rejected() {
        // Non-gzip garbage and truncated gzip streams.
        assert!(read(&b"not gzip"[..], 0, |r| get::<u32>(r)).is_err());
        assert!(read_one::<u32>(&b"not gzip"[..], 0).is_err());
        assert!(read(&gzip_raw(b"KANTE"), 0, |r| get::<u32>(r)).is_err());
        assert!(read_one::<u32>(&gzip_raw(b"KANTE-B1\x01\x02"), 0).is_err());

        // Valid gzip stream with wrong 8-byte magic.
        let mut bad = Vec::new();
        bad.extend_from_slice(b"KANTE-B2");
        bad.extend_from_slice(&1u64.to_le_bytes());
        put(&mut bad, &99u32).unwrap();
        let gz = gzip_raw(&bad);

        let e_stream = read(&gz, 1, |r| get::<u32>(r)).unwrap_err().to_string();
        assert!(e_stream.contains("another version"), "unexpected error: {e_stream}");
        let e_one = read_one::<u32>(&gz, 1).unwrap_err().to_string();
        assert!(e_one.contains("another version"), "unexpected error: {e_one}");
    }

    #[test]
    fn release_mismatch_is_rejected() {
        let bytes = write_one(0x1111, &7u32).unwrap();
        let e_stream = read(&bytes, 0x2222, |r| get::<u32>(r)).unwrap_err().to_string();
        assert!(e_stream.contains("another release"), "unexpected error: {e_stream}");
        let e_one = read_one::<u32>(&bytes, 0x2222).unwrap_err().to_string();
        assert!(e_one.contains("another release"), "unexpected error: {e_one}");
    }

    #[test]
    fn trailing_bytes_are_rejected() {
        let bytes = write(7, |w| {
            put(w, &1u32)?;
            put(w, &2u32)
        })
        .unwrap();

        let e_stream = read(&bytes, 7, |r| get::<u32>(r)).unwrap_err().to_string();
        assert!(e_stream.contains("more in the file"), "unexpected error: {e_stream}");
        let e_one = read_one::<u32>(&bytes, 7).unwrap_err().to_string();
        assert!(e_one.contains("more in the file"), "unexpected error: {e_one}");
    }

    #[test]
    fn delta_columns_round_trip_and_validate_lengths() {
        let cases: &[&[i32]] = &[&[], &[0], &[0, 10, 10, -5, 1000, i32::MAX, i32::MIN, i32::MAX, 0, -1]];
        for &vals in cases {
            let bytes = write(9, |w| {
                put_steps(w, vals.iter().copied())?;
                put_steps(w, vals.iter().copied())
            })
            .unwrap();

            let (own, (by_steps, by_vec)) = read(&bytes, 9, |r| {
                let mut dst = vec![0i32; vals.len()];
                get_steps(r, vals.len(), |i, v| dst[i] = v)?;
                let mapped = get_vec(r, |v| i64::from(v) * 2)?;
                Ok((dst, mapped))
            })
            .unwrap();
            assert_eq!(own, 9);
            assert_eq!(by_steps, vals);
            assert_eq!(by_vec, vals.iter().map(|&v| i64::from(v) * 2).collect::<Vec<_>>());
        }

        // Length mismatch in `get_steps`.
        let three = write(9, |w| put_steps(w, [1, 2, 3].into_iter())).unwrap();
        for wrong_len in [2, 4] {
            let err = read(&three, 9, |r| get_steps(r, wrong_len, |_, _| {})).unwrap_err().to_string();
            assert!(err.contains("different lengths"), "unexpected error for len {wrong_len}: {err}");
        }

        // Overlong column header rejected by `get_vec`.
        let huge = write(9, |w| put(w, &usize::MAX)).unwrap();
        let err = read(&huge, 9, |r| get_vec(r, |v| v)).unwrap_err().to_string();
        assert!(err.contains("too long a column"), "unexpected error: {err}");
    }
}
