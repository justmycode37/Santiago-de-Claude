//! Scene batches travel as little-endian typed arrays, never as JSON numbers.
//! The test door only carries lines, so it can also send a batch in base64.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use serde_json::Value;

mod bridge;
mod buildings;
mod land;
mod terrain;

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Question {
    Buffer(String),
    BuildingKey(String),
    MeshSize { zoom: f64 },
    Drape { zoom: f64, position: [f64; 2], bearing: f64, sources: Vec<[f64; 3]> },
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::BuildingKey(id) => Value::from(kante_house::tile::key(&id)),
            Self::MeshSize { zoom } => Value::from(if zoom >= 15. { 16 } else { 32 }),
            Self::Drape { zoom, position, bearing, sources } => terrain::drape(zoom, position, bearing, sources),
            Self::Buffer(data) => STANDARD
                .decode(data)
                .ok()
                .and_then(|data| prepare(&data))
                .map(|out| Value::String(STANDARD.encode(out)))
                .unwrap_or_default(),
        }
    }
}

pub(super) fn prepare(bytes: &[u8]) -> Option<Vec<u8>> {
    let mut input = Reader(bytes);
    let mut out = Writer::default();
    match input.u32()? {
        1 => terrain::vertices(&mut input, &mut out)?,
        2 => terrain::indices(&mut input, &mut out)?,
        3 => terrain::grid(&mut input, &mut out)?,
        4 => terrain::land(&mut input, &mut out)?,
        5 => terrain::quantized(&mut input, &mut out)?,
        6 => buildings::tile(&mut input, &mut out)?,
        7 => buildings::vertices(&mut input, &mut out)?,
        8 => bridge::samples(&mut input, &mut out)?,
        9 => bridge::mesh(&mut input, &mut out)?,
        10 => bridge::stand(&mut input, &mut out)?,
        11 => bridge::shape(&mut input, &mut out)?,
        12 => buildings::cells(&mut input, &mut out)?,
        13 => terrain::terrarium(&mut input, &mut out)?,
        14 => bridge::deck_index(&mut input, &mut out)?,
        15 => bridge::survey(&mut input, &mut out)?,
        16 => bridge::profile(&mut input, &mut out)?,
        17 => land::prepare(&mut input, &mut out)?,
        130 => return Some(kante_station::architecture::viewer::prepare(input.0)),
        131 => return Some(kante_station::architecture::levels::prepare(input.0)),
        132 => return kante_station::architecture::levels::rim::prepare(input.0),
        133 => return kante_station::architecture::levels::sight::open(input.0),
        134 => return kante_station::architecture::levels::sight::vehicles(input.0),
        135 => return kante_station::architecture::levels::sight::places(input.0),
        _ => return None,
    }
    input.0.is_empty().then_some(out.0)
}

struct Reader<'a>(&'a [u8]);
#[derive(Default)]
struct Writer(Vec<u8>);

macro_rules! numbers {
    ($($t:ident),*) => {
        impl Reader<'_> {
            $(fn $t(&mut self) -> Option<$t> {
                Some(<$t>::from_le_bytes(self.take(std::mem::size_of::<$t>())?.try_into().ok()?))
            })*
        }
        impl Writer {
            $(fn $t(&mut self, v: $t) { self.0.extend_from_slice(&v.to_le_bytes()); })*
        }
    };
}
numbers!(u16, u32, i32, f32, f64);

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let data = self.0.get(..n)?;
        self.0 = &self.0[n..];
        Some(data)
    }
    fn count(&mut self, max: usize) -> Option<usize> {
        let n = self.u32()? as usize;
        (n <= max).then_some(n)
    }
    fn finite(&mut self) -> Option<f64> {
        self.f64().filter(|v| v.is_finite())
    }
    fn doubles<const N: usize>(&mut self) -> Option<[f64; N]> {
        let mut values = [0.; N];
        for v in &mut values {
            *v = self.finite()?;
        }
        Some(values)
    }
}

#[cfg(test)]
mod tests;
