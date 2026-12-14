//! Real-time polling for N timetable feeds driven by [`kante_core::region::ALL`].
//!
//! Each timetable feed that has live sources in the region table gets its own
//! independent [`LiveSnapshot`]:
//! - Switzerland (`ch`): SIRI-ET (primary: measured times, platform changes, extra
//!   journeys) + GTFS-RT (forecasts merged via [`LiveSnapshotBuilder::merge_shared_forecasts`]),
//!   keyed via `KANTE_OTD_KEY` / `KANTE_OTD_GTFS_RT_KEY` or `<data>/secrets/otd.json`.
//! - Germany (`delfi`): DELFI GTFS-RT (`https://germany.motis-project.org/gtfsrt`,
//!   keyless, CC BY-SA 4.0), parsed streaming with per-entity content hashing
//!   ([`IncrementalGtfsCache`]) so unchanged updates skip decoding and matching.
//! - Austria (`oebb`, `wl`): no open live feed.
//!
//! Independent per-feed snapshots are composed on read via [`CompositeLiveView`], so a
//! Swiss poll never copies German trips and a German poll never copies Swiss trips.
//!
//! Offline replay overrides: `KANTE_RT_FILE` (Swiss SIRI-ET), `KANTE_RT_GTFS_FILE`
//! (Swiss GTFS-RT), `KANTE_RT_DELFI_FILE` (German GTFS-RT).

use crate::model::{FeedStatus, RealtimeMeta};
use crate::state::App;
use kante_core::region::{self, LiveSource};
use kante_core::{ExtraTrip, FeedIdx, LiveView, SOURCE_SIRI_ET};
use kante_rt::{
    CompositeLiveView, FeedKind, FeedMeta, Fetcher, IncrementalGtfsCache, LiveSnapshot, LiveSnapshotBuilder, Matcher, PollPolicy, Poller, SharedMatched,
};
use rustc_hash::FxHashMap;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

/// What one live source contributed at its last successful poll.
struct SourceState {
    id: &'static str,
    kind: FeedKind,
    trips: Vec<SharedMatched>,
    extras: Vec<ExtraTrip>,
    meta: Option<FeedMeta>,
    journeys: usize,
    /// Unix time of the last successful poll, and the last error since.
    ok_at: Option<i64>,
    error: Option<String>,
    enabled: bool,
    /// Its data was dropped after [`EXPIRE_S`] without an answer; cleared by the next answer.
    expired: bool,
}

impl SourceState {
    fn new(id: &'static str, kind: FeedKind) -> Self {
        SourceState {
            id,
            kind,
            trips: Vec::new(),
            extras: Vec::new(),
            meta: None,
            journeys: 0,
            ok_at: None,
            error: None,
            enabled: false,
            expired: false,
        }
    }

    /// The source's data is in use: it answered, and not so long ago that it was dropped.
    fn live(&self) -> bool {
        self.ok_at.is_some() && !self.expired
    }
}

/// Independent live state and immutable snapshot of one timetable feed (e.g. `"ch"` or `"delfi"`).
struct FeedGroup {
    tt_feed: &'static str,
    sources: Vec<SourceState>,
    snapshot: Option<Arc<LiveSnapshot>>,
}

impl FeedGroup {
    fn new(tt_feed: &'static str) -> Self {
        FeedGroup { tt_feed, sources: Vec::new(), snapshot: None }
    }

    fn source_mut(&mut self, id: &'static str, kind: FeedKind) -> &mut SourceState {
        if let Some(i) = self.sources.iter().position(|s| s.id == id) {
            return &mut self.sources[i];
        }
        self.sources.push(SourceState::new(id, kind));
        self.sources.last_mut().unwrap()
    }
}

#[derive(Default)]
pub struct Feeds {
    groups: Vec<FeedGroup>,
}

impl Feeds {
    fn group_mut(&mut self, tt_feed: &'static str) -> &mut FeedGroup {
        if let Some(i) = self.groups.iter().position(|g| g.tt_feed == tt_feed) {
            return &mut self.groups[i];
        }
        self.groups.push(FeedGroup::new(tt_feed));
        self.groups.last_mut().unwrap()
    }
}

fn now_unix() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

pub(crate) fn secret(app: &App, env: &str, name: &str) -> Option<String> {
    if let Ok(k) = std::env::var(env) {
        if !k.trim().is_empty() {
            return Some(k.trim().to_string());
        }
    }
    let text = std::fs::read_to_string(app.data_dir.join("secrets/otd.json")).ok()?;
    let v: serde_json::Value = serde_json::from_str(&text).ok()?;
    v.get(name)?.as_str().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn feed_kind_of(format: &str) -> Option<FeedKind> {
    match format {
        "siri-et" => Some(FeedKind::SiriEt),
        "gtfs-rt" => Some(FeedKind::GtfsRt),
        _ => None,
    }
}

/// Configured live source resolved for a loaded timetable.
#[derive(Clone)]
struct ConfiguredSource {
    id: &'static str,
    tt_feed: &'static str,
    feed_idx: FeedIdx,
    kind: FeedKind,
    url: String,
    api_key: Option<String>,
    policy: PollPolicy,
    /// Check `FeedHeader.feed_version` against `tt.feed_version` (Swiss GTFS-RT only).
    check_feed_version: bool,
}

fn configured_sources(app: &App) -> Vec<ConfiguredSource> {
    let tt = &app.tt;
    let loaded_feeds: Vec<(FeedIdx, &str)> = if tt.feeds.is_empty() {
        vec![(0, region::CH.feeds[0].id)]
    } else {
        tt.feeds.iter().enumerate().map(|(i, f)| (i as FeedIdx, f.id.as_str())).collect()
    };
    let siri_key = secret(app, "KANTE_OTD_KEY", "siri-et");
    let gtfs_key = secret(app, "KANTE_OTD_GTFS_RT_KEY", "gtfs-rt").or_else(|| siri_key.clone());
    let delfi_off = std::env::var("KANTE_RT_DELFI").ok().is_some_and(|v| v.trim() == "0" || v.eq_ignore_ascii_case("false"));
    let delfi_url_override = std::env::var("KANTE_RT_DELFI_URL").ok().filter(|s| !s.trim().is_empty());

    let mut out = Vec::new();
    for (feed_idx, fid) in loaded_feeds {
        for r in region::ALL {
            for l in r.live.iter().filter(|l| l.feed == fid) {
                let Some(kind) = feed_kind_of(l.format) else { continue };
                match l.id {
                    "siri-et" => {
                        if let Some(k) = siri_key.clone() {
                            out.push(ConfiguredSource {
                                id: l.id,
                                tt_feed: l.feed,
                                feed_idx,
                                kind,
                                url: l.url.to_string(),
                                api_key: Some(k),
                                policy: PollPolicy::for_kind(FeedKind::SiriEt),
                                check_feed_version: false,
                            });
                        }
                    }
                    "gtfs-rt" => {
                        if let Some(k) = gtfs_key.clone() {
                            out.push(ConfiguredSource {
                                id: l.id,
                                tt_feed: l.feed,
                                feed_idx,
                                kind,
                                url: l.url.to_string(),
                                api_key: Some(k),
                                policy: PollPolicy::for_kind(FeedKind::GtfsRt),
                                check_feed_version: true,
                            });
                        }
                    }
                    "delfi-rt" => {
                        if !delfi_off {
                            out.push(ConfiguredSource {
                                id: l.id,
                                tt_feed: l.feed,
                                feed_idx,
                                kind,
                                url: delfi_url_override.clone().unwrap_or_else(|| l.url.to_string()),
                                api_key: None,
                                policy: PollPolicy::community_gtfs_rt(),
                                check_feed_version: false,
                            });
                        }
                    }
                    _ if !l.url.is_empty() => {
                        out.push(ConfiguredSource {
                            id: l.id,
                            tt_feed: l.feed,
                            feed_idx,
                            kind,
                            url: l.url.to_string(),
                            api_key: None,
                            policy: PollPolicy::community_gtfs_rt(),
                            check_feed_version: false,
                        });
                    }
                    _ => {}
                }
            }
        }
    }
    out
}

/// Find the region table's [`LiveSource`] for an offline replay file override.
fn live_source_by_id(app: &App, id: &str) -> Option<(FeedIdx, &'static LiveSource)> {
    for r in region::ALL {
        for l in r.live {
            if l.id == id {
                let feed_idx = app
                    .tt
                    .feeds
                    .iter()
                    .position(|f| f.id == l.feed)
                    .map(|i| i as FeedIdx)
                    .unwrap_or(0);
                return Some((feed_idx, l));
            }
        }
    }
    None
}

/// Parse one document of `src` (streaming; incremental hash cache for GTFS-RT) and
/// rebuild ONLY its timetable feed's immutable snapshot.
fn ingest(app: &App, matcher: &Matcher, gtfs_cache: &mut IncrementalGtfsCache, src: &ConfiguredSource, bytes: &[u8]) {
    let t = Instant::now();
    let tt = &app.tt;
    let parsed: anyhow::Result<(FeedMeta, Vec<SharedMatched>, Vec<ExtraTrip>, usize, Option<kante_rt::IncrementalStats>)> = match src.kind {
        FeedKind::SiriEt => {
            let mut trips = Vec::with_capacity(8192);
            let mut extras = Vec::new();
            let mut journeys = 0usize;
            let mut scratch = Vec::with_capacity(2);
            let res = kante_rt::parse_siri_et_auto(bytes, |j| {
                journeys += 1;
                scratch.clear();
                if matcher.apply_for_feed(tt, src.feed_idx, &j, &mut scratch) {
                    for mut m in scratch.drain(..) {
                        m.live.sources = SOURCE_SIRI_ET;
                        trips.push(SharedMatched::from(m));
                    }
                } else if j.extra {
                    extras.extend(matcher.extra_trip(tt, &j));
                }
            });
            res.map(|meta| (meta, trips, extras, journeys, None))
        }
        FeedKind::GtfsRt => {
            gtfs_cache
                .ingest(bytes, tt, matcher, src.feed_idx, src.check_feed_version)
                .map(|(meta, trips, stats)| (meta, trips, Vec::new(), stats.entities, Some(stats)))
        }
    };

    let mut feeds = app.feeds.lock();
    let group = feeds.group_mut(src.tt_feed);
    let st = group.source_mut(src.id, src.kind);
    st.enabled = true;
    match parsed {
        Ok((meta, trips, extras, journeys, inc)) => {
            match inc {
                Some(s) => eprintln!(
                    "live: {}: {} of {journeys} journeys matched (reused {}, decoded {}), {:.1} MB in {:.2}s",
                    src.id,
                    trips.len(),
                    s.reused,
                    s.decoded,
                    bytes.len() as f32 / 1e6,
                    t.elapsed().as_secs_f32()
                ),
                None => eprintln!(
                    "live: {}: {} of {journeys} journeys matched, {} extra, {:.1} MB in {:.2}s",
                    src.id,
                    trips.len(),
                    extras.len(),
                    bytes.len() as f32 / 1e6,
                    t.elapsed().as_secs_f32()
                ),
            }
            st.trips = trips;
            st.extras = extras;
            st.meta = Some(meta);
            st.journeys = journeys;
            st.ok_at = Some(now_unix());
            st.error = None;
            st.expired = false;
        }
        Err(e) => {
            eprintln!("live: {}: parse failed: {e:#}", src.id);
            st.error = Some(format!("parse: {e:#}"));
            return;
        }
    }
    rebuild_group(tt, group);
    publish_composite(app, &feeds);
}

/// Rebuild ONLY this timetable feed group's immutable [`LiveSnapshot`] (other feeds'
/// snapshots stay untouched and uncopied).
fn rebuild_group(tt: &kante_core::Timetable, group: &mut FeedGroup) {
    let any_live = group.sources.iter().any(|s| s.meta.is_some());
    if !any_live {
        group.snapshot = None;
        return;
    }
    let cap: usize = group.sources.iter().map(|s| s.trips.len()).max().unwrap_or(0) + 1024;
    let mut b = LiveSnapshotBuilder::with_capacity(cap);
    let mut has_siri = false;
    // Primary sources (SIRI-ET) first, with their extras.
    for s in group.sources.iter().filter(|s| s.kind == FeedKind::SiriEt && s.meta.is_some()) {
        has_siri = true;
        for m in &s.trips {
            b.push_shared(m);
        }
        for e in &s.extras {
            b.push_extra(e.clone());
        }
    }
    // GTFS-RT sources: merge forecasts over SIRI-ET when present, otherwise push directly (zero clone).
    for s in group.sources.iter().filter(|s| s.kind == FeedKind::GtfsRt && s.meta.is_some()) {
        if has_siri {
            for m in &s.trips {
                b.merge_shared_forecasts(tt, m);
            }
        } else {
            for m in &s.trips {
                b.push_shared(m);
            }
        }
    }
    for s in &group.sources {
        if let Some(meta) = &s.meta {
            b.feed(meta.clone());
        }
    }
    let snap = b.build_indexed(tt);
    group.snapshot = (!snap.feeds.is_empty()).then(|| Arc::new(snap));
}

/// Compose all active per-feed snapshots on read and publish updated metadata into `app.live`.
fn publish_composite(app: &App, feeds: &Feeds) {
    let active_snaps: Vec<Arc<LiveSnapshot>> = feeds.groups.iter().filter_map(|g| g.snapshot.clone()).collect();
    let view: Option<Arc<dyn LiveView>> = match active_snaps.len() {
        0 => None,
        1 => Some(active_snaps.into_iter().next().unwrap() as Arc<dyn LiveView>),
        _ => Some(Arc::new(CompositeLiveView::new(active_snaps)) as Arc<dyn LiveView>),
    };
    let mut by_feed: FxHashMap<String, RealtimeMeta> = FxHashMap::default();
    for g in &feeds.groups {
        by_feed.insert(g.tt_feed.to_string(), group_meta_of(g));
    }
    let meta = engine_meta_of(&feeds.groups);

    let mut live = app.live.write();
    live.meta = meta;
    live.by_feed = by_feed;
    live.view = view;
    drop(live);
    app.bump_live();
}

/// The snapshot to serve and its time, or none when no feed contributed to it (all expired):
/// an empty snapshot would make every answer look live, dated 1 January 1970.
#[cfg(test)]
fn live_view_of(snap: LiveSnapshot) -> Option<(Arc<dyn LiveView>, i64)> {
    if snap.feeds.is_empty() {
        return None;
    }
    let t = snap.timestamp();
    Some((Arc::new(snap) as Arc<dyn LiveView>, t))
}

fn status(f: &SourceState) -> Option<FeedStatus> {
    f.enabled.then(|| FeedStatus {
        name: f.kind.as_str(),
        updated_at: f.meta.as_ref().map(|m| m.timestamp),
        // when it last answered, also after its data was dropped
        polled_at: f.ok_at,
        journeys: f.live().then_some(f.journeys),
        matched: f.live().then_some(f.trips.len()),
        error: f.error.clone().or_else(|| f.expired.then(|| format!("no answer for {} min: its data was dropped", EXPIRE_S / 60))),
    })
}

fn group_meta_of(group: &FeedGroup) -> RealtimeMeta {
    let siri_live = group.sources.iter().any(|s| s.kind == FeedKind::SiriEt && s.live());
    let gtfs_live = group.sources.iter().any(|s| s.kind == FeedKind::GtfsRt && s.live());
    let source = match (siri_live, gtfs_live) {
        (true, true) => Some("siri-et+gtfs-rt".to_string()),
        (true, false) => Some("siri-et".to_string()),
        (false, true) => Some("gtfs-rt".to_string()),
        (false, false) => None,
    };
    let error = group.sources.iter().filter(|f| !f.live()).find_map(|f| {
        f.error.clone().or_else(|| f.expired.then(|| format!("no answer for {} min: its data was dropped", EXPIRE_S / 60)))
    });
    let (updated_at, trips, extras) = match &group.snapshot {
        Some(snap) => (Some(snap.timestamp()), Some(snap.len()), Some(snap.extras().len())),
        None => (None, None, None),
    };
    RealtimeMeta {
        enabled: group.sources.iter().any(|s| s.enabled),
        source,
        updated_at,
        trips,
        extras,
        error,
        feeds: group.sources.iter().filter_map(status).collect(),
    }
}

fn engine_meta_of(groups: &[FeedGroup]) -> RealtimeMeta {
    match groups {
        [] => RealtimeMeta::default(),
        [only] => group_meta_of(only),
        many => {
            let siri_live = many.iter().flat_map(|g| &g.sources).any(|s| s.kind == FeedKind::SiriEt && s.live());
            let gtfs_live = many.iter().flat_map(|g| &g.sources).any(|s| s.kind == FeedKind::GtfsRt && s.live());
            let source = match (siri_live, gtfs_live) {
                (true, true) => Some("siri-et+gtfs-rt".to_string()),
                (true, false) => Some("siri-et".to_string()),
                (false, true) => Some("gtfs-rt".to_string()),
                (false, false) => None,
            };
            let error = many
                .iter()
                .flat_map(|g| &g.sources)
                .filter(|f| !f.live())
                .find_map(|f| f.error.clone().or_else(|| f.expired.then(|| format!("no answer for {} min: its data was dropped", EXPIRE_S / 60))));
            let mut updated_at: Option<i64> = None;
            let mut trips = 0usize;
            let mut extras = 0usize;
            let mut any_snap = false;
            for g in many {
                if let Some(snap) = &g.snapshot {
                    any_snap = true;
                    updated_at = Some(updated_at.map_or(snap.timestamp(), |t| t.max(snap.timestamp())));
                    trips += snap.len();
                    extras += snap.extras().len();
                }
            }
            RealtimeMeta {
                enabled: many.iter().flat_map(|g| &g.sources).any(|s| s.enabled),
                source,
                updated_at,
                trips: any_snap.then_some(trips),
                extras: any_snap.then_some(extras),
                error,
                feeds: many.iter().flat_map(|g| g.sources.iter().filter_map(status)).collect(),
            }
        }
    }
}

fn failed(app: &App, src: &ConfiguredSource, e: String) {
    eprintln!("live: {}: fetch failed: {e}", src.id);
    let mut feeds = app.feeds.lock();
    let group = feeds.group_mut(src.tt_feed);
    let st = group.source_mut(src.id, src.kind);
    st.error = Some(e);
    let updated_meta = group_meta_of(group);
    let engine_meta = engine_meta_of(&feeds.groups);
    let mut live = app.live.write();
    live.by_feed.insert(src.tt_feed.to_string(), updated_meta);
    live.meta = engine_meta;
}

/// A feed that has not been fetched for this long is dropped from the snapshot: its delays are
/// too old to plan with (they are shown as `stale` well before, after 5 minutes).
const EXPIRE_S: i64 = 1800;

/// Every minute: drop the data of any source that has been failing for [`EXPIRE_S`].
fn expire(app: Arc<App>) {
    std::thread::Builder::new()
        .name("live-expiry".into())
        .spawn(move || loop {
            std::thread::sleep(std::time::Duration::from_secs(60));
            let now = now_unix();
            let mut guard = app.feeds.lock();
            let feeds = &mut *guard;
            let mut any_dropped = false;
            for group in &mut feeds.groups {
                let mut group_dropped = false;
                for f in &mut group.sources {
                    if !f.expired && f.ok_at.is_some_and(|t| now - t > EXPIRE_S) {
                        eprintln!("live: {}: no data for {} min, dropping it until the feed answers again", f.id, EXPIRE_S / 60);
                        f.trips.clear();
                        f.extras.clear();
                        f.meta = None;
                        f.journeys = 0;
                        f.expired = true;
                        group_dropped = true;
                    }
                }
                if group_dropped {
                    rebuild_group(&app.tt, group);
                    any_dropped = true;
                }
            }
            if any_dropped {
                publish_composite(&app, feeds);
            }
        })
        .expect("spawn live expiry thread");
}

fn poll(app: Arc<App>, src: ConfiguredSource) {
    {
        let mut feeds = app.feeds.lock();
        let g = feeds.group_mut(src.tt_feed);
        g.source_mut(src.id, src.kind).enabled = true;
    }
    std::thread::Builder::new()
        .name(format!("live-{}", src.id))
        .spawn(move || {
            let matcher = Matcher::with_index(app.idx.clone(), Default::default());
            let mut gtfs_cache = IncrementalGtfsCache::default();
            let fetcher = Fetcher::new();
            let mut poller = Poller::with_policy(src.kind, src.policy);
            let stop = AtomicBool::new(false);
            let url = src.url.clone();
            let key = src.api_key.clone();
            poller.run_url(
                &fetcher,
                &url,
                key.as_deref(),
                &stop,
                |bytes| ingest(&app, &matcher, &mut gtfs_cache, &src, &bytes),
                |e| failed(&app, &src, e.to_string()),
            );
        })
        .expect("spawn live thread");
}

pub fn start(app: Arc<App>) {
    let file_overrides = [
        ("siri-et", std::env::var("KANTE_RT_FILE").ok()),
        ("gtfs-rt", std::env::var("KANTE_RT_GTFS_FILE").ok()),
        ("delfi-rt", std::env::var("KANTE_RT_DELFI_FILE").ok()),
    ];
    if file_overrides.iter().any(|(_, f)| f.is_some()) {
        std::thread::spawn(move || {
            let matcher = Matcher::with_index(app.idx.clone(), Default::default());
            let mut gtfs_cache = IncrementalGtfsCache::default();
            for (id, path) in file_overrides {
                let Some(path) = path else { continue };
                let Some((feed_idx, l)) = live_source_by_id(&app, id) else { continue };
                let Some(kind) = feed_kind_of(l.format) else { continue };
                let src = ConfiguredSource {
                    id: l.id,
                    tt_feed: l.feed,
                    feed_idx,
                    kind,
                    url: String::new(),
                    api_key: None,
                    policy: PollPolicy::for_kind(kind),
                    check_feed_version: id == "gtfs-rt",
                };
                match std::fs::read(&path) {
                    Ok(bytes) => ingest(&app, &matcher, &mut gtfs_cache, &src, &bytes),
                    Err(e) => eprintln!("live: cannot read {path}: {e}"),
                }
            }
        });
        return;
    }
    if std::env::var("KANTE_RT_DISABLE").ok().is_some_and(|v| v.trim() == "1" || v.eq_ignore_ascii_case("true")) {
        eprintln!("live: disabled by KANTE_RT_DISABLE — running on the timetable only");
        return;
    }
    let sources = configured_sources(&app);
    if sources.is_empty() {
        eprintln!("live: no API key (KANTE_OTD_KEY or data/secrets/otd.json) — running on the timetable only");
        return;
    }
    expire(app.clone());
    for src in sources {
        poll(app.clone(), src);
    }
    let feeds = app.feeds.lock();
    publish_composite(&app, &feeds);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn meta_tells_a_dropped_feed() {
        let mut g = FeedGroup::new("ch");
        let mut s = SourceState::new("siri-et", FeedKind::SiriEt);
        s.enabled = true;
        s.ok_at = Some(1_795_260_000);
        s.journeys = 13_000;
        let mut b = LiveSnapshotBuilder::new();
        b.feed(FeedMeta { timestamp: 1_795_260_000, journeys: 13_000, source: "siri-et", feed_version: String::new() });
        g.snapshot = Some(Arc::new(b.build()));
        g.sources.push(s);
        let m = group_meta_of(&g);
        assert_eq!((m.source.as_deref(), m.error.as_deref()), (Some("siri-et"), None));
        assert_eq!(m.updated_at, Some(1_795_260_000));
        // 30 minutes without an answer: dropped
        g.sources[0].expired = true;
        g.sources[0].journeys = 0;
        g.snapshot = None;
        let m = group_meta_of(&g);
        assert_eq!(m.source, None, "no feed in use");
        assert!(m.error.as_deref().unwrap().contains("dropped"), "{:?}", m.error);
        assert!(m.updated_at.is_none());
        let f = &m.feeds[0];
        assert_eq!((f.journeys, f.matched), (None, None));
        assert_eq!(f.polled_at, Some(1_795_260_000), "when it last answered");
        assert!(f.error.is_some());
    }

    #[test]
    fn no_feed_means_no_live_view() {
        assert!(live_view_of(LiveSnapshotBuilder::new().build()).is_none(), "all feeds expired: timetable only");
        let mut b = LiveSnapshotBuilder::new();
        b.feed(FeedMeta { timestamp: 1_795_262_000, journeys: 0, source: "siri-et", feed_version: String::new() });
        let (_, t) = live_view_of(b.build()).expect("a feed answered, even with nothing in it");
        assert_eq!(t, 1_795_262_000);
    }
}
