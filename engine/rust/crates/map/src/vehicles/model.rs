//! The operators' own vehicles, from the files in `data/vehicles3d` (docs/models-3d.md): `<file>.bin` has the shapes of a kind's
//! cars, `<file>-<page>.webp` what is painted on them. They are read where the tiles are built, and go to the graphics chip
//! as they come out of here.
use rustc_hash::FxHasher;
use serde::{Deserialize, Serialize};
use std::hash::Hasher;
use std::io::Read;

/// Pixels of a page on each side, and how many halvings of it there are.
pub const PAGE: usize = 1024;
pub const LEVELS: u32 = 8;
/// Bytes of a corner.
pub const CORNER: usize = 16;
/// The most a file may unpack to: the largest there is has a tenth of it.
const MOST: usize = 8 << 20;

/// A shape of a car: `corners` of 16 bytes at `at` among all shapes of the file, then `numbers`, three for each triangle.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Level {
    pub corners: usize,
    pub numbers: usize,
    pub at: usize,
    #[serde(default)]
    packed: usize,
}
impl Level {
    /// Where its numbers are, and its end.
    pub fn numbers_at(&self) -> usize {
        self.at + self.corners * CORNER
    }
    fn end(&self) -> usize {
        self.numbers_at() + (self.numbers * 2).next_multiple_of(4)
    }
}
/// Left, top, right and bottom in the page, 0…1.
type Rect = [f32; 4];
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Faces {
    pub side: Rect,
    pub roof: Rect,
    pub left: Option<Rect>,
    pub front: Option<Rect>,
    pub rear: Option<Rect>,
}
/// Axles about which some corners stay level on a slope: metres before the car's middle, and how high.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Turns {
    pub x: Vec<f32>,
    pub z: f32,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Car {
    pub name: String,
    pub length: f32,
    pub width: f32,
    pub height: f32,
    /// Its lower edge above the rail, and how far its front leans back up to the roof.
    pub floor: f32,
    pub lean: f32,
    pub page: u32,
    pub faces: Faces,
    #[serde(default)]
    pub turns: Option<Turns>,
    /// All of its shape, and a simpler one.
    pub levels: [Level; 2],
}
#[derive(Debug, Serialize, Deserialize)]
pub struct Model {
    pub cars: Vec<Car>,
}

/// The number a file is known by.
pub fn key(file: &str) -> u32 {
    let mut h = FxHasher::default();
    h.write(file.as_bytes());
    h.finish() as u32
}

fn split<'a>(file: &'a [u8], magic: &[u8]) -> Option<(Model, &'a [u8])> {
    let (size, rest) = file.strip_prefix(magic)?.split_first_chunk::<4>()?;
    let (head, body) = rest.split_at_checked(u32::from_le_bytes(*size) as usize)?;
    Some((serde_json::from_slice(head).ok()?, body))
}

/// A `.bin` with all of its shapes unpacked, one after the other, and a head that says where.
pub fn read(file: &[u8]) -> Option<Vec<u8>> {
    let (mut model, body) = split(file, b"SWV1")?;
    let mut all = vec![];
    for car in &mut model.cars {
        if !(car.length > 0. && car.width > 0. && car.height > car.floor) {
            return None;
        }
        for l in &mut car.levels {
            let packed = body.get(l.at..l.at.checked_add(l.packed)?)?;
            *l = Level { at: all.len(), packed: 0, ..*l };
            if l.corners > 1 << 16 || !l.numbers.is_multiple_of(3) || l.numbers > MOST || l.end() > MOST {
                return None;
            }
            shape(packed, l.corners, l.numbers, &mut all)?;
            all.resize(l.end(), 0);
        }
    }
    let head = serde_json::to_vec(&model).ok()?;
    Some([&(head.len() as u32).to_le_bytes(), &head[..], &all].concat())
}
/// What `read` made: the cars, and the bytes their shapes lie in.
pub fn open(made: &[u8]) -> Option<(Model, &[u8])> {
    split(made, b"")
}

/// In the file a shape lies in columns, which pack best: of each corner's eight words what it adds to the corner before, first
/// all low bytes, then all high ones; then how far each number is below the highest so far, in the same way.
fn shape(packed: &[u8], corners: usize, numbers: usize, out: &mut Vec<u8>) -> Option<()> {
    let size = corners * CORNER + numbers * 2;
    let mut raw = Vec::with_capacity(size);
    flate2::read::DeflateDecoder::new(packed).take(size as u64 + 1).read_to_end(&mut raw).ok()?;
    if raw.len() != size {
        return None;
    }
    let (words, below) = raw.split_at(corners * CORNER);
    let from = out.len();
    out.resize(from + corners * CORNER, 0);
    for w in 0..CORNER / 2 {
        let (low, high) = words[2 * w * corners..][..2 * corners].split_at(corners);
        let mut value = 0u16;
        for (i, (l, h)) in low.iter().zip(high).enumerate() {
            value = value.wrapping_add(u16::from_le_bytes([*l, *h]));
            out[from + i * CORNER + w * 2..][..2].copy_from_slice(&value.to_le_bytes());
        }
    }
    let (low, high) = below.split_at(numbers);
    let mut top = 0u16;
    for (l, h) in low.iter().zip(high) {
        let k = top.wrapping_sub(u16::from_le_bytes([*l, *h]));
        if usize::from(k) >= corners {
            return None;
        }
        out.extend(k.to_le_bytes());
        top = top.max(k);
    }
    Some(())
}

/// A page and its halvings, one after the other. - `half`: without its largest
pub fn page(file: &[u8], half: bool) -> Option<Vec<u8>> {
    let mut d = image_webp::WebPDecoder::new(std::io::Cursor::new(file)).ok()?;
    if d.dimensions() != (PAGE as u32, PAGE as u32) || !d.has_alpha() {
        return None;
    }
    let mut last = vec![0; d.output_buffer_size()?];
    d.read_image(&mut last).ok()?;
    let mut out = if half { vec![] } else { last.clone() };
    let mut side = PAGE;
    for _ in 1..LEVELS {
        side /= 2;
        let line = side * 8;
        let mut next = Vec::with_capacity(side * side * 4);
        for rows in last.chunks_exact(line * 2) {
            let (a, b) = rows.split_at(line);
            for (a, b) in a.as_chunks::<8>().0.iter().zip(b.as_chunks::<8>().0) {
                next.extend::<[u8; 4]>(std::array::from_fn(|c| {
                    let sum = [a[c], a[c + 4], b[c], b[c + 4]].map(u16::from).iter().sum::<u16>();
                    ((sum + 2) / 4) as u8
                }));
            }
        }
        out.extend(&next);
        last = next;
    }
    Some(out)
}
/// Pixels on each side of the largest picture in what `page` made.
pub fn side(page: &[u8]) -> Option<u32> {
    let all = |side: usize, levels: u32| (0..levels).map(|l| (side >> l).pow(2) * 4).sum::<usize>();
    [(PAGE, LEVELS), (PAGE / 2, LEVELS - 1)]
        .into_iter()
        .find(|(side, levels)| all(*side, *levels) == page.len())
        .map(|(side, _)| side as u32)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn folder() -> PathBuf {
        concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data/vehicles3d").into()
    }

    #[test]
    fn every_vehicle_there_is_can_be_read() {
        let index: serde_json::Value =
            serde_json::from_slice(&std::fs::read(folder().join("index.json")).unwrap()).unwrap();
        let mut names = rustc_hash::FxHashMap::default();
        for (file, note) in index["models"].as_object().unwrap() {
            assert_eq!(names.insert(key(file), file), None, "two files have one number");
            let made = read(&std::fs::read(folder().join(format!("{file}.bin"))).unwrap()).expect(file);
            let (model, body) = open(&made).unwrap();
            assert_eq!(model.cars.last().unwrap().levels[1].end(), body.len());
            for car in &model.cars {
                assert!((car.page as usize) < note["pages"].as_array().unwrap().len());
                let [near, far] = car.levels.map(|l| l.numbers / 3);
                assert!(near > far && near <= 3000 && far <= 520, "{file}/{}: {near}, {far}", car.name);
                for l in &car.levels {
                    let at = |c: &[u8], i: usize| f32::from(i16::from_le_bytes([c[i], c[i + 1]])) / 1000.;
                    let corners = &body[l.at..l.numbers_at()];
                    let long = corners.chunks(CORNER).map(|c| at(c, 0)).fold(0., f32::max);
                    // (it is as long as the list says, but for a bumper, and it stands on its rail)
                    assert!((long - car.length / 2.).abs() < 2., "{file}/{}: {long} of {}", car.name, car.length);
                }
            }
        }
        assert!(names.len() > 300);
    }

    #[test]
    fn a_page_comes_with_its_halvings_or_without_the_largest() {
        let file = std::fs::read(folder().join("sbb-rabe511-0.webp")).unwrap();
        let (all, half) = (page(&file, false).unwrap(), page(&file, true).unwrap());
        assert_eq!((side(&all), side(&half)), (Some(1024), Some(512)));
        assert!(all.ends_with(&half));
        // Paint is 255, glass is 128, and there is some of both.
        let glass = all[..PAGE * PAGE * 4].chunks(4).filter(|p| p[3] < 200).count();
        assert!((1000..PAGE * PAGE / 2).contains(&glass), "{glass}");
        assert_eq!(side(&all[1..]), None);
        assert!(page(&file[..file.len() / 2], false).is_none() && page(b"no", true).is_none());
    }

    #[test]
    fn a_damaged_file_is_refused() {
        let file = std::fs::read(folder().join("sbb-rabe511.bin")).unwrap();
        for n in (0..file.len()).step_by(file.len() / 40) {
            assert!(read(&file[..n]).is_none(), "{n}");
        }
        assert!(read(b"SWV1\xff\xff\xff\xff{}").is_none() && read(b"SVM2").is_none());
        // Whatever is in it, it ends.
        for at in (900..file.len()).step_by(997) {
            let mut bad = file.clone();
            bad[at] ^= 0x55;
            let _ = read(&bad);
        }
    }
}
