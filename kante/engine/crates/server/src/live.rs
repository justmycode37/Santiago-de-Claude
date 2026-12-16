//! Real-time polling of `kante_core::region::live_sources` for loaded timetable feeds (one thread per source, keys via
//! env or `<data>/secrets/otd.json`), merged into one [`LiveSnapshot`] (own feed first, vehicle lateness carried over).
//! Offline replay: setting any `replay_env` (`KANTE_RT_FILE`, `KANTE_RT_GTFS_FILE`, `KANTE_RT_DELFI_FILE`) reads once.

use crate::model::{FeedStatus, RealtimeMeta};
use crate::state::App;
use kante_core::region::{self, LiveSource};
use kante_core::{ExtraTrip, FeedIdx, LiveView, Timetable};
use kante_rt::{FeedKind, FeedMeta, Fetcher, LiveSnapshot, LiveSnapshotBuilder, MatchedTrip, Matcher, PollPolicy, Poller, SourceReports};
use rustc_hash::FxHashMap;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

/// A live source of the region table, as this engine reads it (`bit` is its `TripLive::sources` bit; `replay` overrides polling).
#[derive(Clone)]
struct ConfiguredSource { def: &'static LiveSource, feed: FeedIdx, kind: FeedKind, url: String, key: Option<String>, policy: PollPolicy, bit: u8, replay: Option<String> }

/// What one live source contributed at its last successful poll (`expired`: not current for [`EXPIRE_S`]).
struct SourceState { src: ConfiguredSource, trips: Vec<MatchedTrip>, extras: Vec<ExtraTrip>, meta: Option<FeedMeta>, journeys: usize, ok_at: Option<i64>, error: Option<String>, expired: bool }

impl SourceState {
    fn new(src: ConfiguredSource) -> Self { Self { src, trips: Vec::new(), extras: Vec::new(), meta: None, journeys: 0, ok_at: None, error: None, expired: false } }
    fn live(&self) -> bool { self.ok_at.is_some() && !self.expired }
    fn current_at(&self) -> Option<i64> { current_at(self.ok_at, self.meta.as_ref().map(|m| m.timestamp)) }
}

/// The live sources in use and the snapshot made of them.
#[derive(Default)]
pub struct Feeds { sources: Vec<SourceState>, snapshot: Option<Arc<LiveSnapshot>> }

impl Feeds {
    fn source_mut(&mut self, src: &ConfiguredSource) -> &mut SourceState {
        if let Some(i) = self.sources.iter().position(|s| s.src.def.id == src.def.id) { return &mut self.sources[i]; }
        self.sources.push(SourceState::new(src.clone()));
        self.sources.last_mut().unwrap()
    }
}

fn now_unix() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// Last time a live source's data was current (`min(polled_at, document_at)` if doc > 0; None if never answered).
pub fn current_at(polled_at: Option<i64>, document_at: Option<i64>) -> Option<i64> {
    let polled = polled_at?;
    Some(document_at.filter(|&d| d > 0).map_or(polled, |d| polled.min(d)))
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

fn feed_kind_of(format: &str) -> Option<FeedKind> { match format { "siri-et" => Some(FeedKind::SiriEt), "gtfs-rt" => Some(FeedKind::GtfsRt), _ => None } }

/// Live sources of loaded feeds from the region table (skipping missing keys unless replayed, or disabled by `off_env`).
fn configured_sources(app: &App) -> Vec<ConfiguredSource> {
    let env = |name: &str| (!name.is_empty()).then(|| std::env::var(name).ok()).flatten().map(|v| v.trim().to_string()).filter(|v| !v.is_empty());
    let mut out = Vec::new();
    for l in region::live_sources() {
        let (Some(feed), Some(kind)) = (app.tt.feed_by_id(l.feed), feed_kind_of(l.format)) else { continue };
        if env(l.off_env).is_some_and(|v| v == "0" || v.eq_ignore_ascii_case("false")) { eprintln!("live: {}: switched off by {}", l.id, l.off_env); continue; }
        let (replay, key) = (env(l.replay_env), l.key.iter().find_map(|(var, field)| secret(app, var, field)));
        if !l.key.is_empty() && key.is_none() && replay.is_none() { eprintln!("live: {}: no key ({} or data/secrets/otd.json) — not read", l.id, l.key.iter().map(|k| k.0).collect::<Vec<_>>().join(", ")); continue; }
        out.push(ConfiguredSource { def: l, feed, kind, url: env(l.url_env).unwrap_or_else(|| l.url.to_string()), key, policy: PollPolicy::of(&l.poll), bit: region::live_bit(l.id), replay });
    }
    out
}

/// Parse one document of `src` (streaming) and publish a new snapshot.
fn ingest(app: &App, matcher: &Matcher, src: &ConfiguredSource, bytes: &[u8]) {
    let (t, tt) = (Instant::now(), &app.tt);
    let parsed = match src.kind {
        FeedKind::SiriEt => kante_rt::match_siri_et(tt, matcher, src.feed, src.bit, bytes).map(|(m, tr, ex, c)| (m, tr, ex, c.journeys)),
        FeedKind::GtfsRt => kante_rt::match_gtfs_rt(tt, matcher, src.feed, src.bit, bytes, src.def.check_version).map(|(m, tr, c)| (m, tr, Vec::new(), c.journeys)),
    };
    let mut feeds = app.feeds.lock();
    let st = feeds.source_mut(src);
    let (meta, trips, extras, journeys) = match parsed {
        Ok(p) => p,
        Err(e) => { eprintln!("live: {}: parse failed: {e:#}", src.def.id); st.error = Some(format!("parse: {e:#}")); publish(app, &mut feeds, false); return; }
    };
    let (mb, dt) = (bytes.len() as f32 / 1e6, t.elapsed().as_secs_f32());
    match src.kind {
        FeedKind::GtfsRt => eprintln!("live: {}: {} trips from {journeys} journeys, {mb:.1} MB in {dt:.2}s", src.def.id, trips.len()),
        FeedKind::SiriEt => eprintln!("live: {}: {} trips from {journeys} journeys, {} extra, {mb:.1} MB in {dt:.2}s", src.def.id, trips.len(), extras.len()),
    }
    let now = now_unix();
    (st.ok_at, st.meta, st.journeys) = (Some(now), Some(meta), journeys);
    // Reject already-frozen documents older than `EXPIRE_S`.
    if st.current_at().is_some_and(|c| now - c > EXPIRE_S) {
        eprintln!("live: {}: its document is {} min old: not used", src.def.id, (now - st.current_at().unwrap_or(now)) / 60);
        st.trips.clear(); st.extras.clear(); (st.expired, st.error) = (true, Some(format!("its document is more than {} min old", EXPIRE_S / 60)));
    } else { (st.trips, st.extras, st.expired, st.error) = (trips, extras, false, None); }
    publish(app, &mut feeds, true);
}

/// One snapshot of what every source in use reported: primary sources (SIRI-ET) before others.
fn snapshot_of(tt: &Timetable, sources: &[SourceState]) -> Option<Arc<LiveSnapshot>> {
    let live: Vec<&SourceState> = sources.iter().filter(|s| s.live()).collect();
    if live.is_empty() { return None; }
    let primary = |s: &&&SourceState| s.src.kind == FeedKind::SiriEt;
    let mut b = LiveSnapshotBuilder::with_capacity(live.iter().map(|s| s.trips.len()).sum::<usize>() + 1024);
    for s in live.iter().filter(primary).chain(live.iter().filter(|s| !primary(s))) {
        b.add_source(tt, &SourceReports { feed: s.src.feed, primary: s.src.kind == FeedKind::SiriEt, trips: &s.trips, extras: &s.extras });
        if let Some(meta) = &s.meta { b.feed(meta.clone()); }
    }
    Some(Arc::new(b.build_indexed(tt)))
}

/// Publish the snapshot (rebuilt when `data` changed) and per-feed metadata into `app.live`.
fn publish(app: &App, feeds: &mut Feeds, data: bool) {
    let tt = &app.tt;
    if data { feeds.snapshot = snapshot_of(tt, &feeds.sources); }
    let snap = feeds.snapshot.as_deref();
    let mut by_feed = FxHashMap::default();
    for (f, feed) in tt.feeds.iter().enumerate() {
        let of: Vec<&SourceState> = feeds.sources.iter().filter(|s| s.src.feed as usize == f).collect();
        if !of.is_empty() { by_feed.insert(feed.id.clone(), meta_of(tt, &of, snap, Some(f as FeedIdx))); }
    }
    let (meta, view) = (meta_of(tt, &feeds.sources.iter().collect::<Vec<_>>(), snap, None), feeds.snapshot.clone().map(|s| s as Arc<dyn LiveView>));
    { let mut live = app.live.write(); (live.meta, live.by_feed) = (meta, by_feed); if data { live.view = view; } }
    if data { app.bump_live(); }
}

fn dropped_error(f: &SourceState) -> Option<String> { f.error.clone().or_else(|| f.expired.then(|| format!("no current data for {} min: its data was dropped", EXPIRE_S / 60))) }
fn status(f: &SourceState) -> FeedStatus {
    // polled_at: when it last answered, also after its data was dropped
    FeedStatus { name: f.src.kind.as_str(), source: f.src.def.id, updated_at: f.meta.as_ref().map(|m| m.timestamp), polled_at: f.ok_at, journeys: f.live().then_some(f.journeys), matched: f.live().then_some(f.trips.len()), error: dropped_error(f) }
}

/// Metadata of `sources`: of timetable feed `feed`'s, or of all (`None`).
fn meta_of(tt: &Timetable, sources: &[&SourceState], snap: Option<&LiveSnapshot>, feed: Option<FeedIdx>) -> RealtimeMeta {
    let live = |kind: FeedKind| sources.iter().any(|s| s.src.kind == kind && s.live());
    let source = match (live(FeedKind::SiriEt), live(FeedKind::GtfsRt)) {
        (true, true) => Some("siri-et+gtfs-rt".into()), (true, false) => Some("siri-et".into()), (false, true) => Some("gtfs-rt".into()), (false, false) => None,
    };
    let in_use: Vec<&&SourceState> = sources.iter().filter(|s| s.live()).collect();
    let (updated_at, trips, extras) = match (snap, in_use.is_empty()) {
        (Some(snap), false) => (in_use.iter().filter_map(|s| s.meta.as_ref().map(|m| m.timestamp)).max(), Some(feed.map_or_else(|| snap.len(), |f| snap.iter().filter(|(_, t, _)| tt.trip_feed(*t) == f).count())), Some(in_use.iter().map(|s| s.extras.len()).sum())),
        _ => (None, None, None),
    };
    RealtimeMeta { enabled: !sources.is_empty(), source, updated_at, trips, extras, error: sources.iter().filter(|f| !f.live()).find_map(|f| dropped_error(f)), feeds: sources.iter().map(|s| status(s)).collect() }
}

fn failed(app: &App, src: &ConfiguredSource, e: String) {
    eprintln!("live: {}: fetch failed: {e}", src.def.id);
    let mut feeds = app.feeds.lock(); feeds.source_mut(src).error = Some(e); publish(app, &mut feeds, false);
}

/// A source whose data has not been current for this long ([`current_at`]) is dropped from the snapshot: its delays
/// are too old to plan with (they are shown as `stale` well before, after 5 minutes).
const EXPIRE_S: i64 = 1800;

/// Every minute: drop the data of any source that has not been current for [`EXPIRE_S`].
fn expire(app: Arc<App>) {
    std::thread::Builder::new()
        .name("live-expiry".into())
        .spawn(move || loop {
            std::thread::sleep(std::time::Duration::from_secs(60));
            let mut feeds = app.feeds.lock();
            if drop_old(&mut feeds, now_unix()) {
                publish(&app, &mut feeds, true);
            }
        })
        .expect("spawn live expiry thread");
}

/// Drop the data of sources not current for [`EXPIRE_S`] at `now`; whether any was.
fn drop_old(feeds: &mut Feeds, now: i64) -> bool {
    let mut any = false;
    for f in &mut feeds.sources {
        if !f.expired && f.current_at().is_some_and(|t| now - t > EXPIRE_S) {
            eprintln!("live: {}: no current data for {} min, dropping it until a current document comes", f.src.def.id, EXPIRE_S / 60);
            f.trips.clear(); f.extras.clear();
            (f.journeys, f.expired, any) = (0, true, true);
        }
    }
    any
}

fn poll(app: Arc<App>, src: ConfiguredSource) {
    std::thread::Builder::new().name(format!("live-{}", src.def.id)).spawn(move || {
        let (matcher, fetcher, stop) = (Matcher::with_index(app.idx.clone(), Default::default()), Fetcher::new(), AtomicBool::new(false));
        let mut poller = Poller::new(src.kind, src.policy);
        poller.run(&fetcher, &src.url, src.key.as_deref(), &stop, |bytes| ingest(&app, &matcher, &src, &bytes), |e| failed(&app, &src, e.to_string()));
    }).expect("spawn live thread");
}

pub fn start(app: Arc<App>) {
    if std::env::var("KANTE_RT_DISABLE").ok().is_some_and(|v| v.trim() == "1" || v.eq_ignore_ascii_case("true")) {
        eprintln!("live: disabled by KANTE_RT_DISABLE — running on the timetable only");
        return;
    }
    let sources = configured_sources(&app);
    if sources.is_empty() { eprintln!("live: no live source to read — running on the timetable only"); return; }
    let replays: Vec<ConfiguredSource> = sources.iter().filter(|s| s.replay.is_some()).cloned().collect();
    let read = if replays.is_empty() { sources } else { replays };
    {
        let mut feeds = app.feeds.lock();
        for s in &read { feeds.source_mut(s); }
        publish(&app, &mut feeds, false);
    }
    if read.iter().any(|s| s.replay.is_some()) {
        std::thread::spawn(move || {
            let matcher = Matcher::with_index(app.idx.clone(), Default::default());
            for src in &read {
                let path = src.replay.as_deref().unwrap_or_default();
                match std::fs::read(path) { Ok(bytes) => ingest(&app, &matcher, src, &bytes), Err(e) => eprintln!("live: cannot read {path}: {e}") }
            }
        });
        return;
    }
    expire(app.clone());
    for src in read { poll(app.clone(), src); }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn source(id: &str) -> ConfiguredSource {
        let def = region::live_sources().find(|l| l.id == id).unwrap();
        ConfiguredSource { def, feed: 0, kind: feed_kind_of(def.format).unwrap(), url: def.url.into(), key: None, policy: PollPolicy::of(&def.poll), bit: region::live_bit(id), replay: None }
    }

    /// Dropped stale feed metadata and frozen-document expiry (freshness uses `min(polled_at, document_at)`).
    #[test]
    fn dropped_feed_and_frozen_document_expiry() {
        let (tt, mut feeds, t0) = (Timetable::default(), Feeds::default(), 1_795_260_000);
        let s = feeds.source_mut(&source("siri-et"));
        (s.ok_at, s.journeys, s.meta) = (Some(t0), 13_000, Some(FeedMeta { timestamp: t0, journeys: 13_000, source: "siri-et", feed_version: String::new() }));
        feeds.snapshot = snapshot_of(&tt, &feeds.sources);
        let m = meta_of(&tt, &feeds.sources.iter().collect::<Vec<_>>(), feeds.snapshot.as_deref(), None);
        assert_eq!((m.source.as_deref(), m.error.as_deref(), m.updated_at, m.feeds[0].source), (Some("siri-et"), None, Some(t0), "siri-et"));
        assert!(!drop_old(&mut feeds, t0 + EXPIRE_S) && drop_old(&mut feeds, t0 + EXPIRE_S + 1));
        feeds.snapshot = snapshot_of(&tt, &feeds.sources);
        assert!(feeds.snapshot.is_none(), "no source in use: timetable only");
        let m = meta_of(&tt, &feeds.sources.iter().collect::<Vec<_>>(), feeds.snapshot.as_deref(), None);
        assert_eq!((m.source.as_deref(), m.updated_at, m.feeds[0].journeys, m.feeds[0].matched, m.feeds[0].polled_at), (None, None, None, None, Some(t0)));
        assert!(m.error.as_deref().unwrap().contains("dropped") && m.feeds[0].error.is_some());
        // Frozen document answered recently is still dropped by its document timestamp; doc=0 uses poll time.
        let mut feeds = Feeds::default();
        let s = feeds.source_mut(&source("delfi-rt"));
        (s.meta, s.ok_at) = (Some(FeedMeta { timestamp: t0, journeys: 1, source: "gtfs-rt", feed_version: String::new() }), Some(t0 + EXPIRE_S + 60));
        assert_eq!((current_at(s.ok_at, Some(t0)), current_at(Some(100), Some(0)), current_at(None, Some(100))), (Some(t0), Some(100), None));
        assert!(drop_old(&mut feeds, t0 + EXPIRE_S + 120));
    }
}
