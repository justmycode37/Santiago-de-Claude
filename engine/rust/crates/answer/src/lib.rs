//! What the engine answers, and how: trips, walks, departures and places, from a timetable and what goes with it.
//! The server (`kante-server`) and the browser (`kante-client`) both answer with this code.

pub mod answers;
pub mod choose;
pub mod file;
mod finite;
pub mod identify;
pub mod liveapi;
pub mod moment;
pub mod motion;
pub mod occupancy;
pub mod outside;
pub mod overlay;
pub mod places;
pub mod plan;
pub mod profiles;
pub mod said;
pub mod state;
pub mod stations;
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
