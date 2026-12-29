//! Real-time feed polling (SIRI-ET + GTFS-RT), learned hop/dwell profiles, occupancy forecast,
//! vehicle motion physics, and camera-based vehicle identification.

use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_answer::liveapi::STALE_S;
use kante_core::{ExtraTrip, LiveView, SOURCE_SIRI_ET};
use kante_rt::{FeedKind, FeedMeta, Fetcher, LiveSnapshotBuilder, MatchedTrip, Matcher, Poller};
use std::path::Path;
use std::sync::{atomic::AtomicBool, Arc};
use std::time::{Duration, Instant, SystemTime};

// ------------------------------------------------------------------ real-time feeds

#[derive(Default)]
struct FeedState {
    trips: Vec<MatchedTrip>,
    extras: Vec<ExtraTrip>,
    meta: Option<FeedMeta>,
    journeys: usize,
    ok_at: Option<i64>,
    error: Option<String>,
    enabled: bool,
    expired: bool,
    replay: bool,
}
impl FeedState {
    fn live(&self) -> bool {
        self.ok_at.is_some() && !self.expired
    }
    fn err(&self) -> Option<String> {
        self.error
            .clone()
            .or_else(|| self.expired.then(|| format!("no new data for {} min: its data was dropped", EXPIRE_S / 60)))
    }
    /// When its data is from: the poll that brought it, or the feed's own time where that is older (an upstream that
    /// keeps answering with the same document). A file played back counts from when it was read.
    fn as_of(&self) -> Option<i64> {
        let own = self.meta.as_ref().filter(|_| !self.replay).map(|m| m.timestamp);
        self.ok_at.filter(|_| !self.expired).map(|t| own.map_or(t, |o| o.min(t)))
    }
    fn older_than(&self, secs: i64, now: i64) -> bool {
        self.as_of().is_none_or(|t| now - t > secs)
    }
    /// `was`: it was already without data before this answer, which has been logged.
    fn drop_if_old(&mut self, kind: FeedKind, now: i64, was: bool) -> bool {
        let old = self.live() && self.older_than(EXPIRE_S, now);
        if old {
            if !was {
                eprintln!(
                    "live: {}: no new data for {} min, dropping it until the feed has some again",
                    kind.as_str(),
                    EXPIRE_S / 60
                );
            }
            self.trips.clear();
            self.extras.clear();
            (self.journeys, self.expired) = (0, true);
        }
        old
    }
}

#[derive(Default)]
pub struct Feeds {
    siri: FeedState,
    gtfs: FeedState,
}
impl Feeds {
    fn get_mut(&mut self, kind: FeedKind) -> &mut FeedState {
        match kind {
            FeedKind::SiriEt => &mut self.siri,
            FeedKind::GtfsRt => &mut self.gtfs,
        }
    }
}

const EXPIRE_S: i64 = 1800;

fn mtime(p: &Path) -> Option<SystemTime> {
    std::fs::metadata(p).and_then(|m| m.modified()).ok()
}

fn spawn_every(name: &str, every_s: u64, initial_sleep: bool, mut f: impl FnMut() + Send + 'static) {
    std::thread::Builder::new()
        .name(name.into())
        .spawn(move || loop {
            if initial_sleep {
                std::thread::sleep(Duration::from_secs(every_s));
            }
            f();
            if !initial_sleep {
                std::thread::sleep(Duration::from_secs(every_s));
            }
        })
        .expect("spawn background thread");
}

pub(crate) fn secret(app: &App, env: &str, name: &str) -> Option<String> {
    if let Ok(k) = std::env::var(env) {
        if !k.trim().is_empty() {
            return Some(k.trim().to_string());
        }
    }
    let text = std::fs::read_to_string(app.data_dir.join("secrets/otd.json")).ok()?;
    serde_json::from_str::<serde_json::Value>(&text)
        .ok()?
        .get(name)?
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn ingest(app: &App, matcher: &Matcher, kind: FeedKind, bytes: &[u8]) {
    let (t, tt, mut trips, mut extras, mut journeys) =
        (Instant::now(), &app.tt, Vec::with_capacity(8192), Vec::new(), 0usize);
    let mut sink = |j: kante_rt::RtJourney| {
        journeys += 1;
        match matcher.apply(tt, &j) {
            Some(mut m) => {
                m.live.sources = match kind {
                    FeedKind::SiriEt => SOURCE_SIRI_ET,
                    FeedKind::GtfsRt => kante_core::SOURCE_GTFS_RT,
                };
                trips.push(m);
            }
            None if j.extra && kind == FeedKind::SiriEt => extras.extend(matcher.extra_trip(tt, &j)),
            None => {}
        }
    };
    let parsed = match kind {
        FeedKind::SiriEt => kante_rt::parse_siri_et_auto(bytes, &mut sink),
        FeedKind::GtfsRt => {
            let mut all = Vec::new();
            kante_rt::parse_gtfs_rt(bytes, |j| all.push(j)).inspect(|meta| {
                let other = !meta.feed_version.is_empty() && meta.feed_version != tt.feed_version;
                if other {
                    eprintln!(
                        "live: gtfs-rt refers to timetable {} but {} is loaded; matching without its trip ids",
                        meta.feed_version, tt.feed_version
                    );
                }
                for mut j in all {
                    if other {
                        j.trip_id.clear();
                    }
                    sink(j);
                }
            })
        }
    };
    let mut feeds = app.feeds.lock();
    let st = feeds.get_mut(kind);
    st.enabled = true;
    match parsed {
        Ok(meta) => {
            eprintln!(
                "live: {}: {} of {journeys} journeys matched, {} extra, {:.1} MB in {:.2}s",
                kind.as_str(),
                trips.len(),
                extras.len(),
                bytes.len() as f32 / 1e6,
                t.elapsed().as_secs_f32()
            );
            let was = st.expired;
            (st.trips, st.extras, st.meta, st.journeys, st.ok_at, st.error, st.expired) =
                (trips, extras, Some(meta), journeys, Some(now_unix()), None, false);
            st.drop_if_old(kind, now_unix(), was);
        }
        Err(e) => {
            eprintln!("live: {}: parse failed: {e:#}", kind.as_str());
            st.error = Some(format!("parse: {e:#}"));
            return refresh_meta(app, &feeds);
        }
    }
    publish(app, &feeds);
}

fn publish(app: &App, feeds: &Feeds) {
    let tt = &app.tt;
    let mut b = LiveSnapshotBuilder::with_capacity(feeds.siri.trips.len() + 1024);
    let now = now_unix();
    b.gtfs_wins = feeds.siri.older_than(STALE_S, now) && !feeds.gtfs.older_than(STALE_S, now);
    for m in &feeds.siri.trips {
        b.push(m.clone());
    }
    for e in &feeds.siri.extras {
        b.push_extra(e.clone());
    }
    for m in &feeds.gtfs.trips {
        b.merge_forecasts(tt, m.clone());
    }
    for f in [&feeds.siri, &feeds.gtfs] {
        if let Some(meta) = f.meta.as_ref().filter(|_| f.live()) {
            b.feed(meta.clone());
        }
    }
    let (trips, snap) = (b.len() as u32, b.build_indexed(tt));
    let (extras, view) = (snap.extras().len() as u32, live_view_of(snap));
    let mut live = app.live.write();
    live.meta = match &view {
        Some((_, t)) => meta_of(feeds, Some(wire::ts(*t)), Some(trips), Some(extras)),
        None => meta_of(feeds, None, None, None),
    };
    live.view = view.map(|(v, _)| v);
    (live.siri_at, live.gtfs_at) = (feeds.siri.as_of(), feeds.gtfs.as_of());
    drop(live);
    app.bump_live();
}

fn live_view_of(snap: kante_rt::LiveSnapshot) -> Option<(Arc<dyn LiveView>, i64)> {
    (!snap.feeds.is_empty()).then(|| {
        let t = snap.timestamp();
        (Arc::new(snap) as Arc<dyn LiveView>, t)
    })
}

fn status(name: pb::Feed, f: &FeedState) -> Option<pb::FeedStatus> {
    f.enabled.then(|| pb::FeedStatus {
        name: name as i32,
        updated_at: f.meta.as_ref().map(|m| wire::ts(m.timestamp)),
        polled_at: f.ok_at.map(wire::ts),
        journeys: f.live().then_some(f.journeys as u32),
        matched: f.live().then_some(f.trips.len() as u32),
        error: f.err(),
    })
}

fn meta_of(feeds: &Feeds, updated_at: Option<u32>, trips: Option<u32>, extras: Option<u32>) -> pb::RealtimeMeta {
    let source = match (feeds.siri.live(), feeds.gtfs.live()) {
        (true, true) => pb::LiveSource::SiriEtAndGtfsRt,
        (true, false) => pb::LiveSource::SiriEt,
        (false, true) => pb::LiveSource::GtfsRt,
        (false, false) => pb::LiveSource::Unspecified,
    } as i32;
    let error = [&feeds.siri, &feeds.gtfs].iter().filter(|f| !f.live()).find_map(|f| f.err());
    pb::RealtimeMeta {
        enabled: feeds.siri.enabled || feeds.gtfs.enabled,
        source,
        updated_at,
        trips,
        extras,
        error,
        feeds: [status(pb::Feed::SiriEt, &feeds.siri), status(pb::Feed::GtfsRt, &feeds.gtfs)]
            .into_iter()
            .flatten()
            .collect(),
    }
}

fn failed(app: &App, kind: FeedKind, e: String) {
    eprintln!("live: {}: fetch failed: {e}", kind.as_str());
    let mut feeds = app.feeds.lock();
    feeds.get_mut(kind).error = Some(e);
    refresh_meta(app, &feeds);
}

/// Says what became of the feeds while the trips stay as they were published.
fn refresh_meta(app: &App, feeds: &Feeds) {
    let mut live = app.live.write();
    let (u, t, x) = (live.meta.updated_at, live.meta.trips, live.meta.extras);
    live.meta = meta_of(feeds, u, t, x);
}

fn poll(app: Arc<App>, kind: FeedKind, key: String) {
    app.feeds.lock().get_mut(kind).enabled = true;
    std::thread::Builder::new()
        .name(format!("live-{}", kind.as_str()))
        .spawn(move || {
            let (matcher, fetcher, mut poller, stop) =
                (Matcher::new(&app.tt), Fetcher::new(), Poller::new(kind), AtomicBool::new(false));
            poller.run(
                &fetcher,
                &key,
                &stop,
                |bytes| ingest(&app, &matcher, kind, &bytes),
                |e| failed(&app, kind, e.to_string()),
            );
        })
        .expect("spawn live thread");
}

pub fn start(app: Arc<App>) {
    let files = [
        (FeedKind::SiriEt, std::env::var("KANTE_RT_FILE").ok()),
        (FeedKind::GtfsRt, std::env::var("KANTE_RT_GTFS_FILE").ok()),
    ];
    if files.iter().any(|(_, f)| f.is_some()) {
        std::thread::spawn(move || {
            let matcher = Matcher::new(&app.tt);
            for (kind, path) in files {
                if let Some(path) = path {
                    app.feeds.lock().get_mut(kind).replay = true;
                    match std::fs::read(&path) {
                        Ok(bytes) => ingest(&app, &matcher, kind, &bytes),
                        Err(e) => eprintln!("live: cannot read {path}: {e}"),
                    }
                }
            }
        });
        return;
    }
    let siri = secret(&app, "KANTE_OTD_KEY", "siri-et");
    let gtfs = secret(&app, "KANTE_OTD_GTFS_RT_KEY", "gtfs-rt").or_else(|| siri.clone());
    if siri.is_none() && gtfs.is_none() {
        eprintln!("live: no API key (KANTE_OTD_KEY or data/secrets/otd.json) — running on the timetable only");
        return;
    }
    let app_exp = app.clone();
    spawn_every("live-expiry", 60, true, move || {
        let (now, mut feeds, mut dropped) = (now_unix(), app_exp.feeds.lock(), false);
        for kind in [FeedKind::SiriEt, FeedKind::GtfsRt] {
            dropped |= feeds.get_mut(kind).drop_if_old(kind, now, false);
        }
        if dropped {
            publish(&app_exp, &feeds);
        }
    });
    if let Some(k) = siri {
        poll(app.clone(), FeedKind::SiriEt, k);
    }
    if let Some(k) = gtfs {
        poll(app.clone(), FeedKind::GtfsRt, k);
    }
    app.live.write().meta = meta_of(&app.feeds.lock(), None, None, None);
}

/// A number for what is read now that nothing read before has.
fn version() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos() as u64)
}

// ------------------------------------------------------------------ learned hop & dwell profiles

pub mod profiles {
    use super::version;
    use super::{mtime, spawn_every};
    use crate::state::App;
    use kante_answer::profiles::{Profiles, Table, ALL_DAY, MISSING};
    use kante_core::StationIdx;
    use rustc_hash::FxHashMap;
    use std::io::{BufRead, BufReader};
    use std::path::Path;
    use std::sync::Arc;

    const MIN_SAMPLES: u32 = 5;

    fn read(path: &Path, uic: &FxHashMap<u32, StationIdx>) -> std::io::Result<Table> {
        read_rows(BufReader::new(flate2::read::MultiGzDecoder::new(std::fs::File::open(path)?)), uic)
    }

    fn read_rows(r: impl BufRead, uic: &FxHashMap<u32, StationIdx>) -> std::io::Result<Table> {
        let (mut out, mut samples): (Table, FxHashMap<(StationIdx, StationIdx), [u32; ALL_DAY + 1]>) =
            Default::default();
        let station = |n: u32| uic.get(&if n >= 100_000_000 { n / 100 } else { n }).copied();
        for line in r.lines().skip(1) {
            let line = line?;
            let f: Vec<&str> = line.split(',').collect();
            if f.len() < 6 {
                continue;
            }
            let bucket = match (f[2], f[3]) {
                ("*", "*") => ALL_DAY,
                ("0", h) => match h.parse::<usize>() {
                    Ok(h @ 0..=23) => h,
                    _ => continue,
                },
                _ => continue,
            };
            let (Ok(a), Ok(b), Ok(n), Ok(s)) =
                (f[0].parse::<u32>(), f[1].parse::<u32>(), f[4].parse::<u32>(), f[5].parse::<f64>())
            else {
                continue;
            };
            if n < MIN_SAMPLES || !(0.0..7200.0).contains(&s) {
                continue;
            }
            if let (Some(sa), Some(sb)) = (station(a), station(b)) {
                let counts = samples.entry((sa, sb)).or_insert([0; ALL_DAY + 1]);
                if n > counts[bucket] {
                    counts[bucket] = n;
                    out.entry((sa, sb)).or_insert([MISSING; ALL_DAY + 1])[bucket] = s.round() as u16;
                }
            }
        }
        Ok(out)
    }

    fn uic_map(app: &App) -> FxHashMap<u32, StationIdx> {
        app.tt
            .stations
            .iter()
            .enumerate()
            .filter_map(|(i, s)| {
                let id = s.gtfs_id.as_str();
                let n = if let Some(p) = id.rfind("sloid:") {
                    id[p + 6..]
                        .split(':')
                        .next()?
                        .parse::<u32>()
                        .ok()
                        .filter(|&n| n < 100_000)
                        .map(|n| 8_500_000 + n)?
                } else {
                    id.trim_start_matches("Parent")
                        .split(':')
                        .next()?
                        .parse::<u32>()
                        .ok()
                        .filter(|&n| n >= 1_000_000)?
                };
                Some((n, i as StationIdx))
            })
            .collect()
    }

    pub fn start(app: Arc<App>) {
        let dir = app.data_dir.join("profiles");
        let (hp, dp, mut uic, mut read_at) = (dir.join("hop.csv.gz"), dir.join("dwell.csv.gz"), None, None);
        spawn_every("profiles", 600, false, move || {
            if let (Some(h), Some(d)) = (mtime(&hp), mtime(&dp)) {
                if read_at.replace((h, d)) != Some((h, d)) {
                    let uic = uic.get_or_insert_with(|| uic_map(&app));
                    match (read(&hp, uic), read(&dp, uic)) {
                        (Ok(hop), Ok(dwell)) => {
                            eprintln!("profiles: {} hops, {} dwells", hop.len(), dwell.len());
                            *app.profiles.write() = Profiles { hop, dwell, version: version() };
                        }
                        (Err(e), _) | (_, Err(e)) => {
                            eprintln!("profiles: cannot read {}: {e}", dir.display());
                        }
                    }
                }
            }
        });
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use kante_answer::profiles::lookup;
        use kante_core::time;

        #[test]
        fn hourly_profile_uses_service_day_and_local_hour_then_pair() {
            let rows = concat!(
                "a,b,daytype,hour,n,median_s\n8500001,8500002,*,*,30,105\n8500001,8500002,0,1,9,80\n",
                "8500001,8500002,0,2,4,60\n850000100,850000200,0,1,5,95\n8500001,8500002,0,25,9,61\n8500001,8500002,1,1,55,52\n",
            ).as_bytes();
            let uic: FxHashMap<u32, StationIdx> = [(8500001, 1), (8500002, 2)].into_iter().collect();
            let (table, friday) = (read_rows(rows, &uic).unwrap(), time::parse_date("2026-11-27").unwrap());
            let early_sat = time::to_unix(friday, 25 * 3600);
            for (a, b, d, at, want) in [
                (1, 2, friday, Some(early_sat), Some(80)),
                (1, 2, friday + 1, Some(early_sat), Some(105)),
                (1, 2, friday, Some(early_sat + 3600), Some(105)),
                (1, 2, friday, None, Some(105)),
                (2, 1, friday, None, None),
            ] {
                assert_eq!(lookup(&table, a, b, d, at), want);
            }
        }
    }
}

// ------------------------------------------------------------------ occupancy forecast

pub mod occupancy {
    use super::{mtime, spawn_every};
    use crate::state::App;
    use kante_answer::occupancy::{Call, Forecast, Level};
    use kante_core::time::{self, Date, DAY};
    use serde::Deserialize;
    use std::io::Read;
    use std::path::Path;
    use std::sync::Arc;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct File {
        operator_ref: String,
        op_date: String,
        #[serde(default)]
        trains: Vec<Train>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Train {
        train_number: String,
        #[serde(default)]
        sections: Vec<Section>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Section {
        #[serde(default)]
        departure_day_shift: i32,
        departure_station_id: String,
        departure_time: String,
        #[serde(default)]
        expected_departure_occupancies: Vec<ClassLevel>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct ClassLevel {
        fare_class: String,
        occupancy_level: String,
    }

    fn level(s: &str) -> Level {
        match s {
            "empty" | "manySeatsAvailable" => 1,
            "fewSeatsAvailable" => 2,
            "standingRoomOnly" | "crushedStandingRoomOnly" | "full" | "notAcceptingPassengers" => 3,
            _ => 0,
        }
    }

    fn add(out: &mut Forecast, f: File) -> Option<()> {
        let (operator, date) = (f.operator_ref.trim().parse::<u32>().ok()?, time::parse_date(&f.op_date)?);
        for t in f.trains {
            let Ok(number) = t.train_number.trim().parse::<u32>() else { continue };
            let off = out.calls.len() as u32;
            for s in t.sections {
                let (Ok(uic), Some(hms)) =
                    (s.departure_station_id.trim().parse::<u32>(), time::parse_hms(&s.departure_time))
                else {
                    continue;
                };
                let (mut first, mut second) = (0, 0);
                for o in &s.expected_departure_occupancies {
                    match o.fare_class.as_str() {
                        "firstClass" => first = level(&o.occupancy_level),
                        "secondClass" => second = level(&o.occupancy_level),
                        _ => {}
                    }
                }
                if first != 0 || second != 0 {
                    out.calls.push(Call { uic, secs: s.departure_day_shift * DAY + hms, first, second });
                }
            }
            let len = out.calls.len() as u32 - off;
            if len > 0 {
                out.trains.insert((operator, date, number), (off, len));
            }
        }
        out.days = Some(out.days.map_or((date, date), |(a, b)| (a.min(date), b.max(date))));
        Some(())
    }

    fn read(path: &Path, from: Date, to: Date) -> anyhow::Result<Forecast> {
        let mut zip = zip::ZipArchive::new(std::io::BufReader::new(std::fs::File::open(path)?))?;
        let (mut out, mut buf) = (Forecast::default(), Vec::new());
        for i in 0..zip.len() {
            let mut e = zip.by_index(i)?;
            let Ok(name) = e.name().map(|n| n.into_owned()) else { continue };
            let Some(day) = name.split('/').next().and_then(time::parse_date) else { continue };
            if !name.ends_with(".json") || day < from || day > to {
                continue;
            }
            buf.clear();
            e.read_to_end(&mut buf)?;
            match serde_json::from_slice::<File>(&buf) {
                Ok(f) => {
                    if add(&mut out, f).is_none() {
                        eprintln!("occupancy: {name}: no operator or day");
                    }
                }
                Err(e) => eprintln!("occupancy: {name}: {e}"),
            }
        }
        anyhow::ensure!(out.loaded(), "no forecast for {} to {}", time::fmt_date(from), time::fmt_date(to));
        out.calls.shrink_to_fit();
        out.trains.shrink_to_fit();
        Ok(out)
    }

    fn path_of(app: &App) -> std::path::PathBuf {
        app.data_dir.join("occupancy").join("occupancy.zip")
    }

    fn load(app: &App, path: &Path) {
        let (today, t0) = (time::from_unix(crate::moment::now_unix()).0, std::time::Instant::now());
        match read(path, today - 1, app.tt.end_date()) {
            Ok(f) => {
                let (a, b) = f.days.unwrap_or_default();
                eprintln!(
                    "occupancy: {} trains, {} sections, {} to {} ({:.1} s)",
                    f.trains.len(),
                    f.calls.len(),
                    time::fmt_date(a),
                    time::fmt_date(b),
                    t0.elapsed().as_secs_f32()
                );
                *app.occupancy.write() = Arc::new(Forecast { version: super::version(), ..f });
            }
            Err(e) => eprintln!("occupancy: cannot read {}: {e}; keeping the forecast there is", path.display()),
        }
    }

    pub fn load_now(app: &App) {
        let path = path_of(app);
        if path.exists() {
            load(app, &path);
        }
    }
    pub fn start(app: Arc<App>) {
        let (path, mut read_at) = (path_of(&app), None);
        spawn_every("occupancy", 600, false, move || {
            if let Some(m) = mtime(&path).filter(|&m| read_at != Some(m)) {
                read_at = Some(m);
                load(&app, &path);
            }
        });
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn sections_match_by_station_and_time_across_midnight() {
            let mut f = Forecast::default();
            let raw = concat!(
                r#"{"operatorRef":"11","opDate":"2026-12-10","trains":[{"trainNumber":"466","journeyRef":"null","sections":["#,
                r#"{"departureDayShift":-1,"departureStationId":"8100003","departureTime":"21:40:00","expectedDepartureOccupancies":"#,
                r#"[{"fareClass":"firstClass","occupancyLevel":"unknown"},{"fareClass":"secondClass","occupancyLevel":"unknown"}]},"#,
                r#"{"departureDayShift":0,"departureStationId":"8509411","departureTime":"07:49:06","expectedDepartureOccupancies":"#,
                r#"[{"fareClass":"firstClass","occupancyLevel":"manySeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"standingRoomOnly"}]}]},"#,
                r#"{"trainNumber":"2509","sections":["#,
                r#"{"departureDayShift":0,"departureStationId":"8507000","departureTime":"08:00:00","expectedDepartureOccupancies":"#,
                r#"[{"fareClass":"firstClass","occupancyLevel":"fewSeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"fewSeatsAvailable"}]},"#,
                r#"{"departureDayShift":1,"departureStationId":"8503000","departureTime":"00:10:00","expectedDepartureOccupancies":"#,
                r#"[{"fareClass":"secondClass","occupancyLevel":"manySeatsAvailable"}]}]}]}"#,
            );
            add(&mut f, serde_json::from_str(raw).unwrap()).unwrap();
            let d = time::parse_date("2026-12-10").unwrap();
            for (op, day, num, uic, sec, want) in [
                (11, d, 2509, 8507000, 8 * 3600, Some((2, 2))),
                (11, d, 2509, 8507000, 8 * 3600 + 60, Some((2, 2))),
                (11, d, 2509, 8503000, 8 * 3600, None),
                (33, d, 2509, 8507000, 8 * 3600, None),
                (11, d, 2509, 8503000, DAY + 600, Some((0, 1))),
                (11, d - 1, 466, 8509411, DAY + 7 * 3600 + 49 * 60, Some((1, 3))),
                (11, d - 1, 466, 8100003, 21 * 3600 + 40 * 60, None),
            ] {
                assert_eq!(f.at(op, day, num, uic, sec), want);
            }
            assert_eq!(f.days, Some((d, d)));
        }
    }
}

// ------------------------------------------------------------------ vehicle motion physics

// ------------------------------------------------------------------ camera vehicle identification

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::{Agency, Line, Mode, Pattern, Precision, QuayAccess, Station, Stop, Timetable, Trip};

    #[test]
    fn meta_tells_a_dropped_feed_and_no_feed_means_no_live_view() {
        let mut feeds = Feeds {
            siri: FeedState { enabled: true, ok_at: Some(1_795_260_000), journeys: 13_000, ..Default::default() },
            ..Default::default()
        };
        let m = meta_of(&feeds, Some(1_795_260_000), Some(13_000), Some(0));
        assert_eq!((m.source(), m.error.as_deref()), (pb::LiveSource::SiriEt, None));
        (feeds.siri.expired, feeds.siri.journeys) = (true, 0);
        let m = meta_of(&feeds, None, None, None);
        assert!(
            m.source() == pb::LiveSource::Unspecified
                && m.error.as_deref().unwrap().contains("dropped")
                && m.updated_at.is_none()
        );
        let f = &m.feeds[0];
        assert!((f.journeys, f.matched, f.polled_at) == (None, None, Some(1_795_260_000)) && f.error.is_some());
        assert!(live_view_of(LiveSnapshotBuilder::new().build()).is_none());
        let mut b = LiveSnapshotBuilder::new();
        b.feed(FeedMeta { timestamp: 1_795_262_000, journeys: 0, source: "siri-et", feed_version: String::new() });
        assert_eq!(live_view_of(b.build()).unwrap().1, 1_795_262_000);
    }

    fn feed(at: i64, polled: i64) -> FeedState {
        let meta = FeedMeta { timestamp: at, journeys: 0, source: "", feed_version: String::new() };
        FeedState { enabled: true, ok_at: Some(polled), meta: Some(meta), journeys: 1, ..Default::default() }
    }

    #[test]
    fn a_feed_is_as_old_as_its_poll_or_its_own_time() {
        let now = 1_795_262_000;
        for (at, polled, replay, as_of, dropped) in [
            (now - 40, now - 30, false, now - 40, false),
            (now - 30, now - 1801, false, now - 1801, true),
            (now - 1801, now, false, now - 1801, true),
            (now + 86_400, now - 10, false, now - 10, false),
            (now + 86_400, now - 1801, false, now - 1801, true),
            (now - 86_400, now, true, now, false),
        ] {
            let mut f = FeedState { replay, ..feed(at, polled) };
            assert_eq!(
                (f.as_of(), f.drop_if_old(FeedKind::SiriEt, now, false), f.live()),
                (Some(as_of), dropped, !dropped),
                "{at} {polled} {replay}"
            );
        }
        assert!(
            !FeedState::default().drop_if_old(FeedKind::SiriEt, now, false)
                && FeedState::default().older_than(STALE_S, now)
        );
    }

    fn one_trip() -> App {
        let stop = |station| Stop {
            gtfs_id: format!("q{station}"),
            sloid: format!("ch:1:sloid:{}", station + 1),
            station,
            pos: Default::default(),
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        };
        let station = |i: u32| Station {
            gtfs_id: format!("s{i}"),
            name: format!("S{i}"),
            pos: Default::default(),
            didok: 0,
            stops: vec![i],
            weight: 1,
            modes: 0,
        };
        let mut tt = Timetable {
            start_date: kante_core::time::from_unix(now_unix()).0 - 1,
            n_days: 3,
            service_words: 1,
            service_bits: vec![0b111].into(),
            strings: ["", "trip"].into_iter().collect(),
            stations: vec![station(0), station(1)],
            stops: vec![stop(0), stop(1)],
            agencies: vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }],
            lines: vec![Line {
                gtfs_route_id: "1".into(),
                name: "1".into(),
                category: String::new(),
                mode: Mode::Rail,
                route_type: 0,
                agency: 0,
            }],
            patterns: vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }].into(),
            pattern_stops: vec![0, 1].into(),
            pattern_flags: vec![0, 0].into(),
            trips: vec![Trip {
                pattern: 0,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id: 1,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            }]
            .into(),
            stop_pattern_off: vec![0, 1, 2].into(),
            stop_patterns: vec![(0, 0), (0, 1)].into(),
            ..Default::default()
        };
        tt.set_times(&[36_000, 36_000, 39_600, 39_600]);
        App::bare(tt)
    }
    fn siri_doc(app: &App, at: i64, delay: i64) -> String {
        let (day, iso) = (app.tt.start_date + 1, kante_core::time::fmt_iso);
        let dep = kante_core::time::to_unix(day, 36_000);
        format!("<Siri><ServiceDelivery><ResponseTimestamp>{}</ResponseTimestamp><EstimatedVehicleJourney><DataFrameRef>{}</DataFrameRef>\
            <PublishedLineName>1</PublishedLineName><EstimatedCalls>\
            <EstimatedCall><StopPointRef>ch:1:sloid:1</StopPointRef><AimedDepartureTime>{}</AimedDepartureTime><ExpectedDepartureTime>{}</ExpectedDepartureTime></EstimatedCall>\
            <EstimatedCall><StopPointRef>ch:1:sloid:2</StopPointRef><AimedArrivalTime>{}</AimedArrivalTime></EstimatedCall>\
            </EstimatedCalls></EstimatedVehicleJourney></ServiceDelivery></Siri>",
            iso(at), kante_core::time::fmt_date(day), iso(dep), iso(dep + delay), iso(dep + 3600))
    }
    fn delay(app: &App) -> Option<i32> {
        app.live_view()?.trip(app.tt.start_date + 1, 0).map(|l| l.dep_delay_at(0))
    }

    #[test]
    fn a_document_that_is_no_feed_keeps_the_data_and_shows_the_error() {
        let app = one_trip();
        let matcher = Matcher::new(&app.tt);
        ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now_unix(), 300).as_bytes());
        assert_eq!(delay(&app), Some(300));
        for body in ["", r#"{"error":"backend"}"#, "<html><body>Down</body></html>"] {
            ingest(&app, &matcher, FeedKind::SiriEt, body.as_bytes());
            let f = app.live.read().meta.feeds[0].clone();
            assert!(
                delay(&app) == Some(300) && f.matched == Some(1) && f.error.is_some_and(|e| e.starts_with("parse")),
                "{body:?}"
            );
        }
        ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now_unix(), 240).as_bytes());
        assert!(delay(&app) == Some(240) && app.live.read().meta.feeds[0].error.is_none());
    }

    #[test]
    fn a_frozen_upstream_goes_stale_then_is_dropped_but_a_replayed_file_stays() {
        let app = one_trip();
        let (matcher, now) = (Matcher::new(&app.tt), now_unix());
        for (age, replay, live, fresh) in [
            (10, false, true, true),
            (900, false, true, false),
            (2000, false, false, false),
            (2000, true, true, true),
            (-7200, false, true, true),
        ] {
            app.feeds.lock().siri.replay = replay;
            ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now - age, 300).as_bytes());
            assert_eq!(
                (delay(&app).is_some(), kante_answer::liveapi::feed_age(&app).siri.is_some_and(|a| a <= STALE_S)),
                (live, fresh),
                "{age} s old, replay {replay}"
            );
            assert_eq!(kante_answer::liveapi::feeds_fresh(&app), fresh);
            let meta = app.live.read().meta.clone();
            assert_eq!((meta.feeds[0].updated_at, meta.updated_at.is_some()), (Some(wire::ts(now - age)), live));
        }
    }

    #[test]
    fn gtfs_rt_wins_only_while_siri_is_stale() {
        let app = one_trip();
        let (matcher, now, day) = (Matcher::new(&app.tt), now_unix(), app.tt.start_date + 1);
        let trip = |kind: FeedKind, at: i64, delay: i32| {
            let siri = kind == FeedKind::SiriEt;
            let mut j = kante_rt::RtJourney {
                trip_id: "trip".into(),
                operating_day: kante_core::time::fmt_date(day),
                recorded_at: at,
                ..Default::default()
            };
            j.calls = (0..2)
                .map(|i| kante_rt::RtCall {
                    stop_ref: format!("ch:1:sloid:{}", i + 1),
                    dep_delay: Some(delay),
                    arr_delay: Some(delay),
                    ..Default::default()
                })
                .collect();
            let mut m = matcher.explain(&app.tt, &j).unwrap();
            m.live.sources = if siri { SOURCE_SIRI_ET } else { kante_core::SOURCE_GTFS_RT };
            m
        };
        for (siri_at, siri_polled, gtfs_at, want) in [
            (now, now, now, 600),
            (now - 400, now - 400, now, 60),
            (now - 400, now, now, 60),
            (now + 7200, now - 400, now, 60),
            (now - 400, now - 400, now - 400, 600),
        ] {
            let feeds = Feeds {
                siri: FeedState { trips: vec![trip(FeedKind::SiriEt, siri_at, 600)], ..feed(siri_at, siri_polled) },
                gtfs: FeedState { trips: vec![trip(FeedKind::GtfsRt, gtfs_at, 60)], ..feed(gtfs_at, now) },
            };
            publish(&app, &feeds);
            assert_eq!(
                delay(&app),
                Some(want),
                "SIRI {} s old, polled {} s ago, GTFS-RT {} s",
                now - siri_at,
                now - siri_polled,
                now - gtfs_at
            );
        }
    }
}
