//! What the engine answers, and how: trips, walks, departures, vehicles, and places.

pub mod answers;
pub mod choose;
mod finite;
pub mod liveapi;
pub mod moment;
pub mod motion;
pub mod occupancy;
pub mod plan;
pub mod said;
pub mod state;
pub mod status;
pub mod wire;

pub use finite::Finite;
pub use state::App;
pub use status::Status;

/// The API's wire types, generated from `engine/proto/kante/v1/engine.proto`.
pub mod pb {
    #![allow(clippy::all, clippy::pedantic)]
    include!(concat!(env!("OUT_DIR"), "/kante.v1.rs"));
}
