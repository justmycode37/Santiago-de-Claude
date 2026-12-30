//! The map of every platform: one engine that owns each of its pixels (docs/map-engine.md).
mod art;
mod build;
mod camera;
mod dark;
#[cfg(any(target_os = "android", target_vendor = "apple"))]
pub mod ffi;
mod gpu;
mod land;
pub mod layers;
mod letters;
mod look;
mod map;
mod mesh;
mod names;
mod photo;
mod rule;
mod screen;
mod sprite;
mod style;
mod tile;
mod touch;
pub mod transit;
pub mod vehicles;
#[cfg(target_arch = "wasm32")]
mod web;

pub use build::{make, Built, What};
pub use camera::{lon_lat, mercator, Camera, TileId};
pub use gpu::{wanted, Gpu};
pub use land::Eye;
pub use map::{Answer, Ask, Job, Map};
pub use rule::Unknown;
pub use screen::Screen;
pub use style::Style;
pub use touch::{Event, Tilt, Touch};
