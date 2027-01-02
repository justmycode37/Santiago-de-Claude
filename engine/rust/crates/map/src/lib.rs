//! The map of every platform: one engine that owns each of its pixels (docs/map-engine.md).
mod aim;
mod along;
mod bridges;
mod build;
mod cableways;
mod camera;
mod cut;
mod drawn;
mod dug;
#[cfg(not(target_arch = "wasm32"))]
pub mod ffi;
mod flight;
mod gpu;
mod hill;
#[cfg(not(target_arch = "wasm32"))]
mod host;
mod houses;
mod land;
mod landmarks;
#[cfg_attr(target_arch = "wasm32", allow(dead_code, unused_imports))]
mod later;
pub mod layers;
mod letters;
mod levels;
mod look;
mod map;
mod mesh;
mod names;
mod now;
mod photo;
mod room;
mod rule;
mod scenery;
mod screen;
mod shapes;
mod sprite;
mod stations;
mod style;
mod touch;
pub mod transit;
mod trees;
mod tunnels;
pub mod vehicles;
mod viewer;
mod ways;
#[cfg(target_arch = "wasm32")]
mod web;
mod world;

use kante_tile as tile;
pub use kante_works::Goes;

pub use aim::Goal;
pub use build::{make, Built, What};
pub use camera::{lon_lat, mercator, Camera, TileId};
pub use cut::{Cut, Holes, Masks};
pub use flight::How;
pub use gpu::{wanted, Gpu};
pub use land::Eye;
pub use map::{Answer, Ask, Job, Map};
pub use now::{Now, State};
pub use rule::Unknown;
pub use screen::Screen;
pub use style::Style;
pub use touch::{Event, Hand, Tilt, Touch};
pub use world::{Kind, Pass, Program, Solid, Stage, World};
