//! kante-rt — live data for the Kante engine (see `docs/ARCHITECTURE.md`).
//!
//! The sources are the region table's (`kante_core::region::LiveSource`): Switzerland's **SIRI-ET** (XML,
//! 60–150 MB, the richer one: measured times, platform names) and **GTFS-RT TripUpdates** (protobuf, carries the
//! static trip id), and the other regions' GTFS-RT.
//!
//! | Step | Entry point |
//! |---|---|
//! | download | [`Fetcher`], paced by a [`Poller`] at the source's limits ([`PollPolicy::of`]) |
//! | parse | [`parse_siri_et`] (streaming, constant memory), [`parse_gtfs_rt`] → [`RtJourney`] |
//! | match | [`Matcher::match_journey`] (the source's own feed's ids and stops) → [`MatchedTrip`]s with a [`kante_core::TripLive`] |
//! | serve | [`LiveSnapshotBuilder::add_source`] → [`LiveSnapshot`] (implements [`kante_core::LiveView`]) |
//!
//! How a server uses it (one background thread per source):
//!
//! ```no_run
//! use kante_rt::{FeedKind, Fetcher, LiveSnapshotBuilder, Matcher, PollPolicy, Poller};
//! use std::sync::{atomic::AtomicBool, Arc, RwLock};
//! # fn timetable() -> Arc<kante_core::Timetable> { unimplemented!() }
//! let tt = timetable();
//! let matcher = Matcher::new(&tt);                       // once, ~0.3 s
//! let live: Arc<RwLock<Arc<kante_rt::LiveSnapshot>>> = Default::default();
//! let stop = AtomicBool::new(false);
//! let source = &kante_core::region::CH.live[0];
//! let key = std::env::var("KANTE_OTD_KEY").unwrap_or_default();
//! Poller::new(FeedKind::SiriEt, PollPolicy::of(&source.poll)).run(
//!     &Fetcher::new(),
//!     source.url,
//!     Some(&key),
//!     &stop,
//!     |bytes| {
//!         let mut b = LiveSnapshotBuilder::with_capacity(8192);
//!         if b.add_siri_et(&tt, &matcher, source, &bytes[..]).is_ok() {
//!             *live.write().unwrap() = Arc::new(b.build_indexed(&tt));   // swap; queries keep their Arc
//!         }
//!     },
//!     |err| eprintln!("siri-et: {err}"),
//! );
//! ```
//!
//! To combine sources in one snapshot add each feed's primary source first ([`LiveSnapshotBuilder::add_gtfs_rt`]
//! adds trips SIRI-ET did not cover and newer forecasts for stops not yet reached; measured times and platform
//! changes stay).
//!
//! `rt-inspect` (in `src/bin`) runs all of this on saved feed files and prints
//! what the feeds contain and how well they match a `timetable.bin`.

pub mod fetch;
pub mod gtfsrt;
pub mod matcher;
pub mod model;
pub mod siri;
pub mod snapshot;

pub use fetch::{FetchError, Fetcher, PollPolicy, Poller};
pub use gtfsrt::{decode_trip_update, hash_bytes, parse_gtfs_rt, parse_gtfs_rt_streaming};
pub use matcher::{MatchMethod, MatchOptions, MatchedTrip, Matcher, Unmatched, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP};
pub use model::{FeedKind, FeedMeta, RtCall, RtJourney};
pub use siri::{parse_siri_et, parse_siri_et_auto, parse_siri_et_gz};
pub use snapshot::{
    combine_per_trip, feed_of_source, match_gtfs_rt, match_siri_et, IncrementalGtfsCache, IncrementalStats, LiveSnapshot, LiveSnapshotBuilder, MatchCounts, Merge, SharedMatched, SourceReports, LATE_THRESHOLD,
};
