//! The style's small pictures: one image and where each lies in it.
use crate::tile::plain;
use rustc_hash::FxHashMap;

#[derive(Clone, Copy, Debug)]
pub struct Picture {
    /// Pixels: x, y, width, height.
    pub at: [u16; 4],
    /// Pixels a point.
    pub ratio: f32,
}

#[derive(Default)]
pub struct Sprite {
    pictures: FxHashMap<String, Picture>,
    pub size: [u32; 2],
    /// Red, green, blue, alpha, premultiplied.
    pub pixels: Vec<u8>,
    /// It has come, or never will.
    pub is_here: bool,
}

impl Sprite {
    /// In place of one that cannot be had: no picture is in it.
    pub fn none() -> Self {
        Self { size: [1, 1], pixels: vec![0; 4], is_here: true, ..Default::default() }
    }
    pub fn picture(&self, name: &str) -> Option<Picture> {
        self.pictures.get(name).copied()
    }

    pub fn read(index: &[u8], image: &[u8]) -> Option<Self> {
        let (index, image) = (&*plain(index), &*plain(image));
        let (pixels, [width, height]) = decode(image)?;
        let index: serde_json::Value = serde_json::from_slice(index).ok()?;
        let pictures = index.as_object()?.iter().filter_map(|(name, p)| {
            let n = |key: &str| p.get(key).and_then(serde_json::Value::as_u64).and_then(|n| u16::try_from(n).ok());
            let at = [n("x")?, n("y")?, n("width")?, n("height")?];
            let inside = u32::from(at[0]) + u32::from(at[2]) <= width && u32::from(at[1]) + u32::from(at[3]) <= height;
            let ratio = p.get("pixelRatio").and_then(serde_json::Value::as_f64).unwrap_or(1.) as f32;
            (inside && ratio > 0.).then(|| (name.clone(), Picture { at, ratio }))
        });
        let pictures = pictures.collect();
        let mut out = Self { pictures, size: [width, height], pixels, is_here: true };
        out.draw_dark_ones();
        Some(out)
    }

    /// Under swisstopo's own.
    fn draw_dark_ones(&mut self) {
        let ratio = self.pictures.values().next().map_or(1., |p| p.ratio);
        let width = self.size[0] as usize;
        let (mut x, mut y) = (0, self.size[1] as usize);
        let mut high = 0;
        for name in crate::dark::names() {
            let Some(([w, h], pixels)) = crate::dark::picture(&name, ratio) else { continue };
            if x + w > width {
                (x, y, high) = (0, y + high + 1, 0);
            }
            high = high.max(h);
            if w > width {
                continue;
            }
            self.pixels.resize(self.pixels.len().max((y + high) * width * 4), 0);
            for (row, line) in pixels.chunks(w).enumerate() {
                let to = ((y + row) * width + x) * 4;
                self.pixels[to..to + w * 4].copy_from_slice(line.as_flattened());
            }
            let at = [x, y, w, h].map(|v| v as u16);
            self.pictures.insert(format!("dark|{name}"), Picture { at, ratio });
            x += w + 1;
        }
        self.size[1] = (self.pixels.len() / 4 / width) as u32;
    }
}

/// The pixels of a PNG of any kind, premultiplied, and how wide and high it is.
pub fn decode(image: &[u8]) -> Option<(Vec<u8>, [u32; 2])> {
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
    Some((rgba, [info.width, info.height]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_dark_ones_lie_beside_swisstopos() {
        let mut image = vec![];
        let mut png = png::Encoder::new(&mut image, 200, 4);
        png.set_color(png::ColorType::Rgba);
        png.write_header().unwrap().write_image_data(&[255; 200 * 4 * 4]).unwrap();
        let index = br#"{"star": {"x": 0, "y": 0, "width": 4, "height": 4, "pixelRatio": 2}}"#;
        let s = Sprite::read(index, &image).unwrap();
        assert_eq!(s.pixels.len(), (s.size[0] * s.size[1] * 4) as usize);
        assert_eq!(s.picture("star").unwrap().at, [0, 0, 4, 4]);
        let all: Vec<[u16; 4]> = s.pictures.values().map(|p| p.at).collect();
        for (i, a) in all.iter().enumerate() {
            assert!(u32::from(a[1] + a[3]) <= s.size[1] && a[0] + a[2] <= 200);
            let apart = |b: &[u16; 4]| (0..2).any(|k| a[k] + a[k + 2] <= b[k] || b[k] + b[k + 2] <= a[k]);
            assert!(all[i + 1..].iter().all(apart));
        }
    }
}
