//! The mouths of all rail and road tunnels of Switzerland and their galleries (`apps/ios/scripts/make-tunnels.py` makes the file
//! from swisstopo's swissTLM3D and tells what is in it): `file` has them, `index` where they are, `floors` how high one is in them.
//!
//! A front is a wall across the slope. Its places are metres east and north of its middle and above its floor; `right` is to the
//! right of who goes in.
pub mod file;
pub mod floors;
mod index;
pub(crate) mod mesh;
pub(crate) mod mouth;

pub use file::{Corner, End, File, Front, Hole, Roof, Way, Wing};
pub use floors::Floors;
pub use index::Index;

pub(crate) const VERSION: u32 = 6;
