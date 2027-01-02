//! The engine's messages field by field: what the rules do not know of one stays in it, whoever writes on it.
use prost::encoding::{
    decode_key, decode_varint, encode_key, encode_varint, encoded_len_varint, key_len, WireType, WireType::*,
};

struct Field<'a> {
    tag: u32,
    /// With its number, and its value alone: of a message, a text or packed numbers what is in it.
    all: &'a [u8],
    is: &'a [u8],
}
/// Up to what cannot be read.
fn fields(mut rest: &[u8]) -> impl Iterator<Item = Field<'_>> {
    std::iter::from_fn(move || {
        let start = rest;
        let (tag, kind) = decode_key(&mut rest).ok()?;
        let mut value = rest;
        let len = match kind {
            Varint => {
                decode_varint(&mut rest).ok()?;
                value.len() - rest.len()
            }
            SixtyFourBit => 8,
            ThirtyTwoBit => 4,
            LengthDelimited => {
                let len = decode_varint(&mut rest).ok()? as usize;
                value = rest;
                len
            }
            StartGroup | EndGroup => return None,
        };
        let is = value.get(..len)?;
        rest = &value[len..];
        Some(Field { tag, all: &start[..start.len() - rest.len()], is })
    })
}
/// The values of its field `tag`.
pub(super) fn of(message: &[u8], tag: u32) -> impl Iterator<Item = &[u8]> {
    fields(message).filter(move |f| f.tag == tag).map(|f| f.is)
}
/// It without these fields.
pub(super) fn without(message: &[u8], tags: &[u32]) -> Vec<u8> {
    let mut out = Vec::with_capacity(message.len());
    fields(message).filter(|f| !tags.contains(&f.tag)).for_each(|f| out.extend(f.all));
    out
}

/// What a number field holds.
pub(super) fn number(mut value: &[u8]) -> u64 {
    decode_varint(&mut value).unwrap_or(0)
}
/// A message with nothing but that one in it.
pub(super) fn message(tag: u32, value: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(value.len() + 8);
    put(&mut out, tag, value);
    out
}

fn key(out: &mut Vec<u8>, tag: u32, kind: WireType) {
    out.reserve(key_len(tag));
    encode_key(tag, kind, out);
}
/// A message, a text or packed numbers.
pub(super) fn put(out: &mut Vec<u8>, tag: u32, value: impl AsRef<[u8]>) {
    let value = value.as_ref();
    key(out, tag, LengthDelimited);
    encode_varint(value.len() as u64, out);
    out.extend(value);
}
pub(super) fn put_number(out: &mut Vec<u8>, tag: u32, value: u64) {
    key(out, tag, Varint);
    encode_varint(value, out);
}
pub(super) fn put_float(out: &mut Vec<u8>, tag: u32, value: f32) {
    key(out, tag, ThirtyTwoBit);
    out.extend(value.to_le_bytes());
}
pub(super) fn put_double(out: &mut Vec<u8>, tag: u32, value: f64) {
    key(out, tag, SixtyFourBit);
    out.extend(value.to_le_bytes());
}
pub(super) fn put_packed(out: &mut Vec<u8>, tag: u32, values: &[usize]) {
    if values.is_empty() {
        return;
    }
    let mut all = Vec::with_capacity(values.iter().map(|&v| encoded_len_varint(v as u64)).sum());
    values.iter().for_each(|&v| encode_varint(v as u64, &mut all));
    put(out, tag, all);
}

#[test]
fn what_is_not_known_of_a_message_stays_in_it() {
    let mut m = Vec::new();
    put(&mut m, 1, "a");
    put_number(&mut m, 2, 300);
    put_float(&mut m, 1000, 1.5);
    put(&mut m, 1, "b");
    put_packed(&mut m, 4, &[1, 300]);
    assert_eq!(of(&m, 1).collect::<Vec<_>>(), [b"a", b"b"]);
    assert_eq!(of(&m, 1000).next(), Some(&1.5_f32.to_le_bytes()[..]));
    let less = without(&m, &[1, 4]);
    assert_eq!((of(&less, 1).count(), of(&less, 2).count(), of(&less, 1000).count()), (0, 1, 1));
    assert_eq!(without(&m, &[]), m);
    assert_eq!(of(&m[..m.len() - 1], 4).count(), 0, "what is cut off is none");
}
