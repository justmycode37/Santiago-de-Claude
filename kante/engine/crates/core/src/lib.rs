//! Shared data model for the Kante engine.
//!
//! Every other crate depends on this one and only on this one for cross-crate
//! types. Importers (`kante-gtfs`, `kante-osm`) *produce* these structures,
//! `kante-link` joins them, and the query-time crates (`kante-raptor`,
//! `kante-walk`, `kante-search`, the server) *consume* them.

pub mod dsu;
pub mod fares;
pub mod flat;
pub mod geo;
pub mod hash;
pub mod holidays;
pub mod hours;
pub mod index;
pub mod io;
pub mod live;
pub mod mem;
pub mod pool;
pub mod proj;
pub mod region;
pub mod slope;
pub mod swiss;
pub mod text;
pub mod time;
pub mod timetable;
pub mod walk;

pub use dsu::Dsu;
pub use geo::{BBox, LatLon, LocalFrame};
pub use hours::{parse_closing_condition, parse_opening_hours, Hours, WalkTime};
pub use index::{TimetableIndex, TTINDEX_SCHEMA};
pub use live::{DelayBounds, DelayIndex, DerivedSlot, ExtraCall, ExtraTrip, LiveView, TripLive, NO_LIVE, OBSERVED_ARR, OBSERVED_DEP, SOURCE_GTFS_RT, SOURCE_SIRI_ET};
pub use timetable::*;
pub use slope::*;
pub use walk::*;
