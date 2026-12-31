//! Pictures the app's own layers draw: vehicles from above. They share one image, each in smaller sizes too, for a
//! chip that draws a large picture small without them shows only some of its pixels.
use rustc_hash::FxHashMap;

/// Pixels of the image's side: what WebGL 2 promises.
pub const SIDE: u32 = 2048;
const SIZES: usize = 4;
/// Seconds for which a full image stays as it is: with more in sight than it holds it would be made anew in every frame.
const FULL: f64 = 10.;

/// Red, green, blue, alpha, premultiplied; and how wide it is.
pub struct Pixels {
    pub rgba: Vec<u8>,
    pub size: [u32; 2],
}

/// Pixels in the image, each size half as large as the one before.
type Sizes = [[u16; 4]; SIZES];

#[derive(Default)]
pub struct Art {
    pictures: FxHashMap<String, Sizes>,
    /// What the graphics chip has not got yet, and where it goes.
    pub(crate) fresh: Vec<([u32; 2], Pixels)>,
    /// The next free place: x, y, and how high this row is.
    free: [u32; 3],
    /// Another number whenever all of them have gone.
    pub age: u32,
    cleared: Option<f64>,
}

impl Art {
    pub fn has(&self, name: &str) -> bool {
        self.pictures.contains_key(name)
    }

    /// The smallest that is at least `wide` pixels wide.
    pub(crate) fn find(&self, name: &str, wide: f32) -> Option<[u16; 4]> {
        let sizes = self.pictures.get(name)?;
        Some(*sizes.iter().rev().find(|s| f32::from(s[2]) >= wide).unwrap_or(&sizes[0]))
    }

    /// - Returns: whether it has room. When it has none all go, and are asked for again as they are seen.
    pub fn add(&mut self, name: &str, picture: Pixels, now: f64) -> bool {
        if self.has(name) {
            return true;
        }
        let mut all = vec![picture];
        while all.len() < SIZES {
            all.push(half(all.last().unwrap()));
        }
        let before = self.free;
        let places: Vec<_> = all.iter().map_while(|p| self.room(p.size)).collect();
        if places.len() < SIZES {
            self.free = before;
            if self.pictures.is_empty() || self.cleared.is_some_and(|t| now - t < FULL) {
                return false;
            }
            self.forget();
            self.cleared = Some(now);
            return self.add(name, all.swap_remove(0), now);
        }
        let sizes = std::array::from_fn(|i| {
            let ([x, y], [w, h]) = (places[i], all[i].size);
            [x, y, w, h].map(|v| v as u16)
        });
        self.pictures.insert(name.to_owned(), sizes);
        self.fresh.extend(places.into_iter().zip(all));
        true
    }

    /// All of them go.
    pub(crate) fn forget(&mut self) {
        *self = Self { age: self.age + 1, cleared: self.cleared, ..Self::default() };
    }

    fn room(&mut self, [w, h]: [u32; 2]) -> Option<[u32; 2]> {
        let [x, y, high] = self.free;
        let [x, y, high] = if x + w > SIDE { [0, y + high + 1, 0] } else { [x, y, high] };
        if w == 0 || h == 0 || w > SIDE || y + h > SIDE {
            return None;
        }
        self.free = [x + w + 1, y, high.max(h)];
        Some([x, y])
    }
}

fn half(p: &Pixels) -> Pixels {
    let [w, h] = p.size;
    let size = [w.div_ceil(2), h.div_ceil(2)];
    let at = |x: u32, y: u32, k: u32| u32::from(p.rgba[((y.min(h - 1) * w + x.min(w - 1)) * 4 + k) as usize]);
    let mut rgba = Vec::with_capacity((size[0] * size[1] * 4) as usize);
    for y in (0..h).step_by(2) {
        for x in (0..w).step_by(2) {
            for k in 0..4 {
                let sum = at(x, y, k) + at(x + 1, y, k) + at(x, y + 1, k) + at(x + 1, y + 1, k);
                rgba.push(((sum + 2) / 4) as u8);
            }
        }
    }
    Pixels { rgba, size }
}

/// A PNG of any kind.
pub fn read(image: &[u8]) -> Option<Pixels> {
    let mut decoder = png::Decoder::new(std::io::Cursor::new(image));
    decoder.set_transformations(png::Transformations::normalize_to_color8() | png::Transformations::ALPHA);
    let mut reader = decoder.read_info().ok()?;
    let mut data = vec![0; reader.output_buffer_size().filter(|n| *n <= 64 << 20)?];
    let info = reader.next_frame(&mut data).ok()?;
    let grey = info.color_type == png::ColorType::GrayscaleAlpha;
    let rgba = data[..info.buffer_size()]
        .chunks_exact(if grey { 2 } else { 4 })
        .flat_map(|p| {
            let [r, g, b, a] = if grey { [p[0], p[0], p[0], p[1]] } else { [p[0], p[1], p[2], p[3]] };
            let by = |c: u8| ((u16::from(c) * u16::from(a) + 127) / 255) as u8;
            [by(r), by(g), by(b), a]
        })
        .collect();
    Some(Pixels { rgba, size: [info.width, info.height] })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plain(w: u32, h: u32) -> Pixels {
        Pixels { rgba: vec![200; (w * h * 4) as usize], size: [w, h] }
    }

    #[test]
    fn sizes_lie_apart_and_the_nearest_is_taken() {
        let mut art = Art::default();
        assert!(art.add("a", plain(501, 77), 0.) && art.add("b", plain(260, 69), 0.));
        assert_eq!(art.find("a", 9000.).unwrap()[2], 501);
        assert_eq!(art.find("a", 252.).unwrap()[2], 501);
        assert_eq!(art.find("a", 251.).unwrap()[2..], [251, 39]);
        assert_eq!(art.find("a", 1.).unwrap()[2], 63);
        assert!(art.find("c", 1.).is_none());
        let all: Vec<_> = art.pictures.values().flatten().collect();
        for (i, a) in all.iter().enumerate() {
            let apart = |b: &&[u16; 4]| (0..2).any(|k| a[k] + a[k + 2] <= b[k] || b[k] + b[k + 2] <= a[k]);
            assert!(all[i + 1..].iter().all(apart));
        }
        assert!(art.fresh.iter().all(|(_, p)| p.rgba.len() as u32 == p.size[0] * p.size[1] * 4));
        assert!(art.fresh.iter().all(|(_, p)| p.rgba.iter().all(|v| *v == 200)));
    }

    #[test]
    fn a_full_image_starts_anew_but_not_over_and_over() {
        let mut art = Art::default();
        let mut n = 0;
        while art.age == 0 {
            assert!(art.add(&n.to_string(), plain(1000, 500), 0.));
            n += 1;
        }
        assert!(art.has(&(n - 1).to_string()) && !art.has("0"));
        assert!((0..n).any(|i| !art.add(&format!("x{i}"), plain(1000, 500), 5.)));
        assert_eq!(art.age, 1);
        assert!(art.add("later", plain(1000, 500), 20.));
        assert_eq!(art.age, 2);
        assert!(!art.add("wide", plain(3000, 1), 40.));
    }
}
