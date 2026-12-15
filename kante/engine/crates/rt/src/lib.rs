//! kante-rt — live data for the Kante engine (see `docs/ARCHITECTURE.md`).
//!
//! Sources come from `kante_core::region::LiveSource` (SIRI-ET XML and GTFS-RT protobuf):
//! `Fetcher`/`Poller` → `parse_siri_et`/`parse_gtfs_rt` → `Matcher::match_journey` → `LiveSnapshotBuilder::add_source` → `LiveSnapshot`.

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
    combine_per_trip, match_siri_et, IncrementalGtfsCache, IncrementalStats, LiveSnapshot, LiveSnapshotBuilder, MatchCounts, Merge, SharedMatched, SourceReports, LATE_THRESHOLD,
};
