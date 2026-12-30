//! Swissimage has 256-pixel tiles all the way to zoom 20, independently of the
//! vector pyramid (512 points, through 14). Never delay either for the other.
use crate::camera::{mercator, Camera, TileId};
use glam::DVec2;
use zune_core::{bytestream::ZCursor, colorspace::ColorSpace, options::DecoderOptions};
use zune_jpeg::JpegDecoder;

pub struct Photos {
    pub address: String,
    pub deepest: u8,
    pub bounds: [f64; 4],
}

impl Photos {
    pub fn tiles(&self, camera: &Camera) -> Vec<TileId> {
        let [west, south, east, north] = self.bounds;
        let (min, max) = (mercator(west, north), mercator(east, south));
        let mut out = Vec::new();
        for tile in camera.tiles(self.deepest.saturating_sub(1)) {
            for t in tile.children() {
                let (low, side) = t.square();
                if low.cmplt(max).all() && (low + side).cmpgt(min).all() {
                    out.push(t)
                }
            }
        }
        out
    }
}

pub fn decode(file: &[u8]) -> Option<Vec<u8>> {
    let options =
        DecoderOptions::default().set_max_width(256).set_max_height(256).jpeg_set_out_colorspace(ColorSpace::RGBA);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(file), options);
    let pixels = decoder.decode().ok()?;
    (pixels.len() == 256 * 256 * 4).then_some(pixels)
}

/// The visible piece of a photo. An ancestor can supply it while a finer one loads.
pub fn corners(camera: &Camera, tile: TileId, part: TileId) -> [[f32; 6]; 4] {
    let (origin, width) = tile.square();
    let (low, side) = part.square();
    let clip = camera.clip();
    [DVec2::ZERO, DVec2::X, DVec2::Y, DVec2::ONE].map(|offset| {
        let p = low + offset * side;
        let uv = ((p - origin) / width).as_vec2();
        let v = (clip * ((p - camera.middle) * camera.world()).extend(0.).extend(1.)).as_vec4();
        [v.x, v.y, v.z, v.w, uv.x, uv.y]
    })
}
