//! Swissimage has 256-pixel tiles all the way to zoom 20, independently of the
//! vector pyramid (512 points, through 14). Never delay either for the other.
use crate::camera::{mercator, TileId};
use glam::{DVec2, DVec4};
use zune_core::{bytestream::ZCursor, colorspace::ColorSpace, options::DecoderOptions};
use zune_jpeg::JpegDecoder;

pub struct Photos {
    pub address: String,
    pub deepest: u8,
    pub bounds: [f64; 4],
}

impl Photos {
    /// The pictures of cells of the ground, each a quarter of one.
    pub fn tiles(&self, cells: &[TileId]) -> Vec<TileId> {
        within(self.bounds, cells)
    }
}

pub fn decode(file: &[u8]) -> Option<Vec<u8>> {
    let options =
        DecoderOptions::default().set_max_width(256).set_max_height(256).jpeg_set_out_colorspace(ColorSpace::RGBA);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(file), options);
    let pixels = decoder.decode().ok()?;
    (pixels.len() == 256 * 256 * 4).then_some(pixels)
}

/// The visible piece of a photo. An ancestor can supply it while a finer one loads. - `to`: from a place to the clip space
pub fn corners(to: impl Fn(DVec2) -> DVec4, tile: TileId, part: TileId) -> [[f32; 6]; 4] {
    let (origin, width) = tile.square();
    let (low, side) = part.square();
    [DVec2::ZERO, DVec2::X, DVec2::Y, DVec2::ONE].map(|offset| {
        let p = low + offset * side;
        let uv = ((p - origin) / width).as_vec2();
        let v = to(p).as_vec4();
        [v.x, v.y, v.z, v.w, uv.x, uv.y]
    })
}

/// Pictures with see-through parts that a host lays over the ground (docs/map-engine.md, "Shapes").
#[derive(serde::Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Overlay {
    address: String,
    pub deepest: u8,
    /// West, south, east, north.
    #[serde(rename = "box")]
    bounds: [f64; 4],
    #[serde(default = "whole")]
    pub alpha: f64,
    /// The zoom from which it is seen.
    #[serde(default)]
    pub from: f64,
}
fn whole() -> f64 {
    1.
}
impl Overlay {
    /// The parts of cells of the ground, each with a picture of its own as far as there are any so deep. Their 256 pixels
    /// lie on 128 points: what is written in them is as large as in the pictures of other maps, and sharp.
    pub fn parts(&self, cells: &[TileId], zoom: f64) -> Vec<TileId> {
        if zoom < self.from {
            return vec![];
        }
        let near = |c: &TileId| f64::from(c.z) >= zoom.floor();
        let mut out = vec![];
        for c in cells {
            let halves = within(self.bounds, &[*c]);
            // (far away on the land one level less is as sharp)
            out.extend(if near(c) { within(self.bounds, &halves) } else { halves });
        }
        out
    }
    pub fn address(&self, t: TileId) -> String {
        filled(&self.address, t)
    }
}
/// 256² pixels, premultiplied.
pub fn decode_overlay(file: &[u8]) -> Option<Vec<u8>> {
    crate::art::read(file).filter(|p| p.size == [256; 2]).map(|p| p.rgba)
}

pub fn filled(address: &str, t: TileId) -> String {
    address.replace("{z}", &t.z.to_string()).replace("{x}", &t.x.to_string()).replace("{y}", &t.y.to_string())
}

/// The quarters of cells that touch a box.
fn within([west, south, east, north]: [f64; 4], cells: &[TileId]) -> Vec<TileId> {
    let (min, max) = (mercator(west, north), mercator(east, south));
    let is_there = |t: &TileId| {
        let (low, side) = t.square();
        low.cmplt(max).all() && (low + side).cmpgt(min).all()
    };
    cells.iter().flat_map(|c| c.children()).filter(is_there).collect()
}
