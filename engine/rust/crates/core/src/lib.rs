//! Shared data model for the Kante engine.

pub mod geo;
pub mod ground;
pub mod live;
pub mod store;
#[cfg(feature = "test-util")]
pub mod test_util;
pub mod timetable;
pub mod trip_ids;
pub mod util;
pub mod walk;

pub use store::{flat, io, mem};
pub use util::{dsu, hours, pool, swiss, text, time};
pub use walk::slope;

pub use dsu::Dsu;
pub use geo::{BBox, LatLon, LocalFrame};
pub use ground::Ground;
pub use hours::{parse_closing_condition, parse_opening_hours, Hours, WalkTime};
pub use live::{
    DelayBounds, DelayIndex, DerivedSlot, ExtraCall, ExtraTrip, LiveView, TripLive, NO_LIVE, OBSERVED_ARR,
    OBSERVED_DEP, SOURCE_GTFS_RT, SOURCE_SIRI_ET,
};
pub use slope::*;
pub use timetable::*;
pub use walk::*;

/// Defines a borrowed OSM tag struct and `collect(iter)` matcher without duplicating field names.
#[macro_export]
macro_rules! osm_tags {
    (
        $(#[$meta:meta])*
        pub struct $name:ident<'a> {
            $( $field:ident : $($key:literal)|+ ),+ $(,)?
        }
    ) => {
        $(#[$meta])*
        #[derive(Default, Clone, Copy, Debug)]
        pub struct $name<'a> {
            $( pub $field: &'a str, )+
        }
        impl<'a> $name<'a> {
            pub fn collect(it: impl Iterator<Item = (&'a str, &'a str)>) -> $name<'a> {
                let mut t = $name::default();
                for (k, v) in it {
                    match k {
                        $( $($key)|+ => t.$field = v, )+
                        _ => {}
                    }
                }
                t
            }
        }
    };
    (
        $(#[$meta:meta])*
        pub struct $name:ident<'a> with count {
            $( $field:ident : $($key:literal)|+ ),+ $(,)?
        }
    ) => {
        $(#[$meta])*
        #[derive(Default, Clone, Copy, Debug)]
        pub struct $name<'a> {
            $( pub $field: &'a str, )+
            pub n: u16,
        }
        impl<'a> $name<'a> {
            pub fn collect(it: impl Iterator<Item = (&'a str, &'a str)>) -> $name<'a> {
                let mut t = $name::default();
                for (k, v) in it {
                    t.n = t.n.saturating_add(1);
                    match k {
                        $( $($key)|+ => t.$field = v, )+
                        _ => {}
                    }
                }
                t
            }
        }
    };
}
