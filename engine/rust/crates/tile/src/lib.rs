//! Vector tiles ("Mapbox Vector Tile 2") and the wire format they and the letters come in. What it reads comes from the
//! network or the disk: a damaged file is `None`, and nothing outside its own bytes is looked at.
mod value;
use std::borrow::Cow;
use std::io::Read;
use std::sync::Arc;
pub use value::{Bits, Value};

/// A message of the wire format, field by field.
pub struct Wire<'a>(pub &'a [u8]);

pub enum Field<'a> {
    Number(u64),
    Bytes(&'a [u8]),
    Four([u8; 4]),
    Eight([u8; 8]),
}

impl<'a> Wire<'a> {
    pub fn varint(&mut self) -> Option<u64> {
        let mut out = 0u64;
        for shift in (0..64).step_by(7) {
            let (&b, rest) = self.0.split_first()?;
            self.0 = rest;
            out |= u64::from(b & 0x7f) << shift;
            if b < 0x80 {
                return Some(out);
            }
        }
        None
    }
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let data = self.0.get(..n)?;
        self.0 = &self.0[n..];
        Some(data)
    }
    /// The next field, `Ok(None)` at the end.
    pub fn field(&mut self) -> Result<Option<(u32, Field<'a>)>, Damaged> {
        if self.0.is_empty() {
            return Ok(None);
        }
        let mut read = || {
            let key = self.varint()?;
            let field = match key & 7 {
                0 => Field::Number(self.varint()?),
                1 => Field::Eight(self.take(8)?.try_into().ok()?),
                2 => {
                    let n = usize::try_from(self.varint()?).ok()?;
                    Field::Bytes(self.take(n)?)
                }
                5 => Field::Four(self.take(4)?.try_into().ok()?),
                _ => return None,
            };
            Some((u32::try_from(key >> 3).ok()?, field))
        };
        read().map(Some).ok_or(Damaged)
    }
}

#[derive(Debug, PartialEq)]
pub struct Damaged;

pub fn zigzag(v: u64) -> i64 {
    (v >> 1) as i64 ^ -((v & 1) as i64)
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Point,
    Line,
    Area,
}

pub type Spot = [f32; 2];

pub struct Feature {
    pub kind: Kind,
    /// Pairs of a key and a value of its layer.
    tags: Vec<u32>,
    shape: Vec<u32>,
}

pub struct Layer {
    pub name: String,
    extent: f32,
    keys: Vec<String>,
    values: Vec<Value>,
    pub features: Vec<Feature>,
}

/// Units of a tile's side in everything the engine makes of it, whatever the file counts in.
pub const EXTENT: f32 = 4096.;
/// No tile that is right has more of either.
const MOST_POINTS: usize = 4_000_000;

impl Layer {
    /// One of points that are in no file.
    pub fn of_points(name: &str, points: &[Spot]) -> Self {
        // (in halves of a unit, which is less than one sees)
        let all: Vec<_> = points.iter().map(|p| p.map(|v| (v * 2.).round() as i32)).collect();
        let mut shape = vec![(all.len() as u32) << 3 | 1];
        let mut last = [0; 2];
        for p in &all {
            shape.extend([0, 1].map(|i| ((p[i] - last[i]) << 1 ^ (p[i] - last[i]) >> 31) as u32));
            last = *p;
        }
        let features = vec![Feature { kind: Kind::Point, tags: vec![], shape }];
        Self { name: name.into(), extent: 2. * EXTENT, keys: vec![], values: vec![], features }
    }
    pub fn value(&self, f: &Feature, key: &str) -> Option<&Value> {
        let key = self.keys.iter().position(|k| k == key)? as u32;
        let pair = f.tags.as_chunks::<2>().0.iter().find(|p| p[0] == key)?;
        self.values.get(pair[1] as usize)
    }

    /// Its points, lines or rings.
    pub fn shape(&self, f: &Feature) -> Vec<Vec<Spot>> {
        let scale = EXTENT / self.extent;
        let (mut x, mut y) = (0i64, 0i64);
        let mut out: Vec<Vec<Spot>> = vec![];
        let mut left = f.shape.iter().copied();
        let mut total = 0;
        while let Some(command) = left.next() {
            let (what, n) = (command & 7, command >> 3);
            match what {
                1 | 2 => {
                    for _ in 0..n {
                        let (Some(dx), Some(dy)) = (left.next(), left.next()) else { return out };
                        x += zigzag(dx.into());
                        y += zigzag(dy.into());
                        total += 1;
                        if total > MOST_POINTS {
                            return out;
                        }
                        let p = [x as f32 * scale, y as f32 * scale];
                        match out.last_mut() {
                            Some(line) if what == 2 => line.push(p),
                            _ => out.push(vec![p]),
                        }
                    }
                }
                7 => {}
                _ => return out,
            }
        }
        out
    }
}

/// The layers `wanted` of a tile, as it came (packed or not).
pub fn read(bytes: &[u8], wanted: impl Fn(&str) -> bool) -> Result<Vec<Layer>, Damaged> {
    let bytes = plain(bytes);
    let mut out = vec![];
    let mut wire = Wire(&bytes);
    while let Some((key, field)) = wire.field()? {
        if let (3, Field::Bytes(b)) = (key, field) {
            out.extend(layer(b, &wanted)?);
        }
    }
    Ok(out)
}

/// A file without its gzip: swisstopo's server packs every one, asked to or not, and not every host unpacks them.
pub fn plain(bytes: &[u8]) -> Cow<'_, [u8]> {
    if !bytes.starts_with(&[0x1f, 0x8b]) {
        return bytes.into();
    }
    let mut out = vec![];
    // (what is damaged ends early, and whoever reads it will say so)
    let _ = flate2::read::GzDecoder::new(bytes).take(64 << 20).read_to_end(&mut out);
    out.into()
}

fn numbers(bytes: &[u8]) -> Result<Vec<u32>, Damaged> {
    let mut wire = Wire(bytes);
    let mut out = Vec::with_capacity(bytes.len());
    while !wire.0.is_empty() {
        out.push(wire.varint().ok_or(Damaged)? as u32);
    }
    Ok(out)
}

fn layer(bytes: &[u8], wanted: &impl Fn(&str) -> bool) -> Result<Option<Layer>, Damaged> {
    let mut l = Layer { name: String::new(), extent: 4096., keys: vec![], values: vec![], features: vec![] };
    // (the name may stand anywhere, so it is looked for first: most layers are not read at all)
    let mut wire = Wire(bytes);
    while let Some((key, field)) = wire.field()? {
        if let (1, Field::Bytes(b)) = (key, field) {
            l.name = String::from_utf8_lossy(b).into_owned();
        }
    }
    if !wanted(&l.name) {
        return Ok(None);
    }
    let mut wire = Wire(bytes);
    while let Some((key, field)) = wire.field()? {
        match (key, field) {
            (2, Field::Bytes(b)) => {
                let (mut kind, mut tags, mut shape) = (None, vec![], vec![]);
                let mut wire = Wire(b);
                while let Some(field) = wire.field()? {
                    match field {
                        (2, Field::Bytes(b)) => tags = numbers(b)?,
                        (4, Field::Bytes(b)) => shape = numbers(b)?,
                        (3, Field::Number(n)) => {
                            kind = [Kind::Point, Kind::Line, Kind::Area].get((n as usize).wrapping_sub(1)).copied()
                        }
                        _ => {}
                    }
                }
                l.features.extend(kind.map(|kind| Feature { kind, tags, shape }));
            }
            (3, Field::Bytes(b)) => l.keys.push(String::from_utf8_lossy(b).into_owned()),
            (4, Field::Bytes(b)) => l.values.push(value(b)?),
            (5, Field::Number(n)) => l.extent = (n as f32).max(1.),
            _ => {}
        }
    }
    Ok(Some(l))
}

fn value(bytes: &[u8]) -> Result<Value, Damaged> {
    let mut out = Value::None;
    let mut wire = Wire(bytes);
    while let Some(field) = wire.field()? {
        out = match field {
            (1, Field::Bytes(b)) => Value::Text(Arc::from(&*String::from_utf8_lossy(b))),
            (2, Field::Four(b)) => Value::number(f32::from_le_bytes(b).into()),
            (3, Field::Eight(b)) => Value::number(f64::from_le_bytes(b)),
            (4, Field::Number(n)) => Value::number(n as i64 as f64),
            (5, Field::Number(n)) => Value::number(n as f64),
            (6, Field::Number(n)) => Value::number(zigzag(n) as f64),
            (7, Field::Number(n)) => Value::Flag(n != 0),
            _ => continue,
        };
    }
    Ok(out)
}
