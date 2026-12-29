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

    fn gunzip(data: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        GzDecoder::new(data).read_to_end(&mut out).unwrap();
        out
    }

    #[test]
    fn golden_kante_b1_plain_payload_wire_format() {
        const RELEASE: u64 = 0x0102_0304_0506_0708;
        // Independent wire-format specification:
        // - 8-byte ASCII magic "KANTE-B1"
        // - 8-byte little-endian u64 release
        // - bincode DefaultOptions (varint) encoding of (42u32, "Bern", vec![-1i32, 0, 300])
        #[rustfmt::skip]
        const EXPECTED_RAW: &[u8] = &[
            b'K', b'A', b'N', b'T', b'E', b'-', b'B', b'1',
            0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
            0x2a,                         // 42u32
            0x04, b'B', b'e', b'r', b'n', // "Bern" (len=4 + UTF-8)
            0x03,                         // Vec len=3
            0x01,                         // -1i32 (zigzag 1)
            0x00,                         //  0i32 (zigzag 0)
            0xfb, 0x58, 0x02,             // 300i32 (zigzag 600 = 0x0258, u16 tag 0xfb + LE)
        ];
        // Precomputed independent RFC 1952 gzip stream of EXPECTED_RAW (not produced by file::write_one).
        #[rustfmt::skip]
        const GOLDEN_GZ: &[u8] = &[
            0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0a, 0xf3, 0x76, 0xf4, 0x0b,
            0x71, 0xd5, 0x75, 0x32, 0xe4, 0x60, 0x67, 0x63, 0x65, 0x61, 0x66, 0x62, 0xd4, 0x62,
            0x71, 0x4a, 0x2d, 0xca, 0x63, 0x66, 0x64, 0xf8, 0x1d, 0xc1, 0x04, 0x00, 0xe8, 0xe0,
            0x8d, 0xd9, 0x1c, 0x00, 0x00, 0x00,
        ];

        assert_eq!(gunzip(GOLDEN_GZ), EXPECTED_RAW);

        let expected = (42u32, "Bern".to_string(), vec![-1i32, 0, 300]);
        let decoded_one: (u32, String, Vec<i32>) = read_one(GOLDEN_GZ, RELEASE).unwrap();
        assert_eq!(decoded_one, expected);
        let decoded_any: (u32, String, Vec<i32>) = read_one(GOLDEN_GZ, 0).unwrap();
        assert_eq!(decoded_any, expected);
        let (own, decoded_stream): (u64, (u32, String, Vec<i32>)) = read(GOLDEN_GZ, RELEASE, |r| get(r)).unwrap();
        assert_eq!((own, &decoded_stream), (RELEASE, &expected));

        let written = write_one(RELEASE, &expected).unwrap();
        assert!(written.starts_with(&[0x1f, 0x8b]), "write_one must emit a gzip stream");
        let unpacked = gunzip(&written);
        assert_eq!(&unpacked[..8], b"KANTE-B1");
        assert_eq!(&unpacked[8..16], &[0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01]);
        assert_eq!(unpacked, EXPECTED_RAW);
    }

    #[test]
    fn golden_kante_b1_delta_steps_wire_format() {
        const RELEASE: u64 = 0x0a0b_0c0d_0e0f_1011;
        const VALUES: [i32; 5] = [10, 10, 5, 305, -5];
        // Independent wire-format specification for put_steps([10, 10, 5, 305, -5]):
        // - 8-byte ASCII magic "KANTE-B1"
        // - 8-byte little-endian u64 release
        // - varint column length (5), then zigzag-varint deltas from running previous value (init 0)
        #[rustfmt::skip]
        const EXPECTED_RAW: &[u8] = &[
            b'K', b'A', b'N', b'T', b'E', b'-', b'B', b'1',
            0x11, 0x10, 0x0f, 0x0e, 0x0d, 0x0c, 0x0b, 0x0a,
            0x05,             // len = 5
            0x14,             // +10  (zigzag 20)
            0x00,             //   0  (zigzag 0)
            0x09,             //  -5  (zigzag 9)
            0xfb, 0x58, 0x02, // +300 (zigzag 600 = 0x0258)
            0xfb, 0x6b, 0x02, // -310 (zigzag 619 = 0x026b)
        ];
        // Precomputed independent RFC 1952 gzip stream of EXPECTED_RAW (not produced by file::write).
        #[rustfmt::skip]
        const GOLDEN_GZ: &[u8] = &[
            0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0a, 0xf3, 0x76, 0xf4, 0x0b,
            0x71, 0xd5, 0x75, 0x32, 0x14, 0x14, 0xe0, 0xe7, 0xe3, 0xe5, 0xe1, 0xe6, 0x62, 0x15,
            0x61, 0xe0, 0xfc, 0x1d, 0xc1, 0xf4, 0x3b, 0x9b, 0x09, 0x00, 0x67, 0x92, 0x5a, 0xb4,
            0x1a, 0x00, 0x00, 0x00,
        ];

        assert_eq!(gunzip(GOLDEN_GZ), EXPECTED_RAW);

        let (own, by_steps) = read(GOLDEN_GZ, RELEASE, |r| {
            let mut dst = vec![0i32; VALUES.len()];
            get_steps(r, VALUES.len(), |i, v| dst[i] = v)?;
            Ok(dst)
        })
        .unwrap();
        assert_eq!((own, by_steps), (RELEASE, VALUES.to_vec()));

        let (own, by_vec) = read(GOLDEN_GZ, RELEASE, |r| get_vec(r, |v| v)).unwrap();
        assert_eq!((own, by_vec), (RELEASE, VALUES.to_vec()));

        let written = write(RELEASE, |w| put_steps(w, VALUES.into_iter())).unwrap();
        assert!(written.starts_with(&[0x1f, 0x8b]), "write must emit a gzip stream");
        let unpacked = gunzip(&written);
        assert_eq!(&unpacked[..8], b"KANTE-B1");
        assert_eq!(&unpacked[8..16], &[0x11, 0x10, 0x0f, 0x0e, 0x0d, 0x0c, 0x0b, 0x0a]);
        assert_eq!(unpacked, EXPECTED_RAW);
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
