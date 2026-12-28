//! Real-time feed polling (SIRI-ET + GTFS-RT), learned hop/dwell profiles, occupancy forecast,
//! vehicle motion physics, and camera-based vehicle identification.

use crate::liveapi::STALE_S;
use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_core::{ExtraTrip, LiveView, SOURCE_SIRI_ET};
use kante_rt::{FeedKind, FeedMeta, Fetcher, LiveSnapshotBuilder, MatchedTrip, Matcher, Poller};
use std::path::Path;
use std::sync::{atomic::AtomicBool, Arc};
use std::time::{Duration, Instant, SystemTime};

// ------------------------------------------------------------------ real-time feeds

#[derive(Default)]
struct FeedState {
    trips: Vec<MatchedTrip>, extras: Vec<ExtraTrip>, meta: Option<FeedMeta>, journeys: usize,
    ok_at: Option<i64>, error: Option<String>, enabled: bool, expired: bool, replay: bool,
}
impl FeedState {
    fn live(&self) -> bool { self.ok_at.is_some() && !self.expired }
    fn err(&self) -> Option<String> {
        self.error.clone().or_else(|| self.expired.then(|| format!("no new data for {} min: its data was dropped", EXPIRE_S / 60)))
    }
    /// When its data is from: the poll that brought it, or the feed's own time where that is older (an upstream that
    /// keeps answering with the same document). A file played back counts from when it was read.
    fn as_of(&self) -> Option<i64> {
        let own = self.meta.as_ref().filter(|_| !self.replay).map(|m| m.timestamp);
        self.ok_at.filter(|_| !self.expired).map(|t| own.map_or(t, |o| o.min(t)))
    }
    fn older_than(&self, secs: i64, now: i64) -> bool { self.as_of().is_none_or(|t| now - t > secs) }
    /// `was`: it was already without data before this answer, which has been logged.
    fn drop_if_old(&mut self, kind: FeedKind, now: i64, was: bool) -> bool {
        let old = self.live() && self.older_than(EXPIRE_S, now);
        if old {
            if !was { eprintln!("live: {}: no new data for {} min, dropping it until the feed has some again", kind.as_str(), EXPIRE_S / 60); }
            self.trips.clear();
            self.extras.clear();
            (self.journeys, self.expired) = (0, true);
        }
        old
    }
}

#[derive(Default)]
pub struct Feeds { siri: FeedState, gtfs: FeedState }
impl Feeds {
    fn get_mut(&mut self, kind: FeedKind) -> &mut FeedState {
        match kind { FeedKind::SiriEt => &mut self.siri, FeedKind::GtfsRt => &mut self.gtfs }
    }
}

const EXPIRE_S: i64 = 1800;

fn mtime(p: &Path) -> Option<SystemTime> { std::fs::metadata(p).and_then(|m| m.modified()).ok() }

fn spawn_every(name: &str, every_s: u64, initial_sleep: bool, mut f: impl FnMut() + Send + 'static) {
    std::thread::Builder::new().name(name.into()).spawn(move || loop {
        if initial_sleep { std::thread::sleep(Duration::from_secs(every_s)); }
        f();
        if !initial_sleep { std::thread::sleep(Duration::from_secs(every_s)); }
    }).expect("spawn background thread");
}

pub(crate) fn secret(app: &App, env: &str, name: &str) -> Option<String> {
    if let Ok(k) = std::env::var(env) {
        if !k.trim().is_empty() { return Some(k.trim().to_string()); }
    }
    let text = std::fs::read_to_string(app.data_dir.join("secrets/otd.json")).ok()?;
    serde_json::from_str::<serde_json::Value>(&text).ok()?.get(name)?.as_str().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn ingest(app: &App, matcher: &Matcher, kind: FeedKind, bytes: &[u8]) {
    let (t, tt, mut trips, mut extras, mut journeys) = (Instant::now(), &app.tt, Vec::with_capacity(8192), Vec::new(), 0usize);
    let mut sink = |j: kante_rt::RtJourney| {
        journeys += 1;
        match matcher.apply(tt, &j) {
            Some(mut m) => {
                m.live.sources = match kind { FeedKind::SiriEt => SOURCE_SIRI_ET, FeedKind::GtfsRt => kante_core::SOURCE_GTFS_RT };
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
                    eprintln!("live: gtfs-rt refers to timetable {} but {} is loaded; matching without its trip ids", meta.feed_version, tt.feed_version);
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
            eprintln!("live: {}: {} of {journeys} journeys matched, {} extra, {:.1} MB in {:.2}s",
                kind.as_str(), trips.len(), extras.len(), bytes.len() as f32 / 1e6, t.elapsed().as_secs_f32());
            let was = st.expired;
            (st.trips, st.extras, st.meta, st.journeys, st.ok_at, st.error, st.expired) = (trips, extras, Some(meta), journeys, Some(now_unix()), None, false);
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
    for m in &feeds.siri.trips { b.push(m.clone()); }
    for e in &feeds.siri.extras { b.push_extra(e.clone()); }
    for m in &feeds.gtfs.trips { b.merge_forecasts(tt, m.clone()); }
    for f in [&feeds.siri, &feeds.gtfs] {
        if let Some(meta) = f.meta.as_ref().filter(|_| f.live()) { b.feed(meta.clone()); }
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
        name: name as i32, updated_at: f.meta.as_ref().map(|m| wire::ts(m.timestamp)), polled_at: f.ok_at.map(wire::ts),
        journeys: f.live().then_some(f.journeys as u32), matched: f.live().then_some(f.trips.len() as u32), error: f.err(),
    })
}

fn meta_of(feeds: &Feeds, updated_at: Option<u32>, trips: Option<u32>, extras: Option<u32>) -> pb::RealtimeMeta {
    let source = match (feeds.siri.live(), feeds.gtfs.live()) {
        (true, true) => pb::LiveSource::SiriEtAndGtfsRt, (true, false) => pb::LiveSource::SiriEt,
        (false, true) => pb::LiveSource::GtfsRt, (false, false) => pb::LiveSource::Unspecified,
    } as i32;
    let error = [&feeds.siri, &feeds.gtfs].iter().filter(|f| !f.live()).find_map(|f| f.err());
    pb::RealtimeMeta {
        enabled: feeds.siri.enabled || feeds.gtfs.enabled, source, updated_at, trips, extras, error,
        feeds: [status(pb::Feed::SiriEt, &feeds.siri), status(pb::Feed::GtfsRt, &feeds.gtfs)].into_iter().flatten().collect(),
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
    std::thread::Builder::new().name(format!("live-{}", kind.as_str())).spawn(move || {
        let (matcher, fetcher, mut poller, stop) = (Matcher::new(&app.tt), Fetcher::new(), Poller::new(kind), AtomicBool::new(false));
        poller.run(&fetcher, &key, &stop, |bytes| ingest(&app, &matcher, kind, &bytes), |e| failed(&app, kind, e.to_string()));
    }).expect("spawn live thread");
}

pub fn start(app: Arc<App>) {
    let files = [(FeedKind::SiriEt, std::env::var("KANTE_RT_FILE").ok()), (FeedKind::GtfsRt, std::env::var("KANTE_RT_GTFS_FILE").ok())];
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
        for kind in [FeedKind::SiriEt, FeedKind::GtfsRt] { dropped |= feeds.get_mut(kind).drop_if_old(kind, now, false); }
        if dropped { publish(&app_exp, &feeds); }
    });
    if let Some(k) = siri { poll(app.clone(), FeedKind::SiriEt, k); }
    if let Some(k) = gtfs { poll(app.clone(), FeedKind::GtfsRt, k); }
    app.live.write().meta = meta_of(&app.feeds.lock(), None, None, None);
}

// ------------------------------------------------------------------ learned hop & dwell profiles

pub mod profiles {
    use super::{mtime, spawn_every};
    use crate::state::App;
    use kante_core::{time, StationIdx};
    use parking_lot::RwLock;
    use rustc_hash::FxHashMap;
    use std::io::{BufRead, BufReader};
    use std::path::Path;
    use std::sync::Arc;
    use std::time::SystemTime;

    const MIN_SAMPLES: u32 = 5;
    const ALL_DAY: usize = 24;
    const MISSING: u16 = u16::MAX;
    type Table = FxHashMap<(StationIdx, StationIdx), [u16; ALL_DAY + 1]>;
    pub type Shared = RwLock<Profiles>;

    fn lookup(table: &Table, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
        let rows = table.get(&(a, b))?;
        let hourly = aimed.filter(|_| time::weekday(date) < 5).and_then(time::local_hour).map(|h| rows[h as usize]);
        let secs = hourly.filter(|&s| s != MISSING).unwrap_or(rows[ALL_DAY]);
        (secs != MISSING).then_some(i64::from(secs))
    }

    #[derive(Default)]
    pub struct Profiles { hop: Table, dwell: Table, stamp: Option<(SystemTime, SystemTime)> }
    impl Profiles {
        pub fn hop(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> { lookup(&self.hop, a, b, date, aimed) }
        pub fn dwell(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> { lookup(&self.dwell, a, b, date, aimed) }
    }

    fn read(path: &Path, uic: &FxHashMap<u32, StationIdx>) -> std::io::Result<Table> {
        read_rows(BufReader::new(flate2::read::MultiGzDecoder::new(std::fs::File::open(path)?)), uic)
    }

    fn read_rows(r: impl BufRead, uic: &FxHashMap<u32, StationIdx>) -> std::io::Result<Table> {
        let (mut out, mut samples): (Table, FxHashMap<(StationIdx, StationIdx), [u32; ALL_DAY + 1]>) = Default::default();
        let station = |n: u32| uic.get(&if n >= 100_000_000 { n / 100 } else { n }).copied();
        for line in r.lines().skip(1) {
            let line = line?;
            let f: Vec<&str> = line.split(',').collect();
            if f.len() < 6 { continue; }
            let bucket = match (f[2], f[3]) {
                ("*", "*") => ALL_DAY,
                ("0", h) => match h.parse::<usize>() { Ok(h @ 0..=23) => h, _ => continue },
                _ => continue,
            };
            let (Ok(a), Ok(b), Ok(n), Ok(s)) = (f[0].parse::<u32>(), f[1].parse::<u32>(), f[4].parse::<u32>(), f[5].parse::<f64>()) else { continue };
            if n < MIN_SAMPLES || !(0.0..7200.0).contains(&s) { continue; }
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
        app.tt.stations.iter().enumerate().filter_map(|(i, s)| {
            let id = s.gtfs_id.as_str();
            let n = if let Some(p) = id.rfind("sloid:") {
                id[p + 6..].split(':').next()?.parse::<u32>().ok().filter(|&n| n < 100_000).map(|n| 8_500_000 + n)?
            } else {
                id.trim_start_matches("Parent").split(':').next()?.parse::<u32>().ok().filter(|&n| n >= 1_000_000)?
            };
            Some((n, i as StationIdx))
        }).collect()
    }

    pub fn start(app: Arc<App>) {
        let dir = app.data_dir.join("profiles");
        let (hp, dp, mut uic) = (dir.join("hop.csv.gz"), dir.join("dwell.csv.gz"), None);
        spawn_every("profiles", 600, false, move || {
            if let (Some(h), Some(d)) = (mtime(&hp), mtime(&dp)) {
                if app.profiles.read().stamp != Some((h, d)) {
                    let uic = uic.get_or_insert_with(|| uic_map(&app));
                    match (read(&hp, uic), read(&dp, uic)) {
                        (Ok(hop), Ok(dwell)) => {
                            eprintln!("profiles: {} hops, {} dwells", hop.len(), dwell.len());
                            *app.profiles.write() = Profiles { hop, dwell, stamp: Some((h, d)) };
                        }
                        (Err(e), _) | (_, Err(e)) => {
                            eprintln!("profiles: cannot read {}: {e}", dir.display());
                            app.profiles.write().stamp = Some((h, d));
                        }
                    }
                }
            }
        });
    }

    #[cfg(test)]
    mod tests {
        use super::*;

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
                (1, 2, friday, Some(early_sat), Some(80)), (1, 2, friday + 1, Some(early_sat), Some(105)),
                (1, 2, friday, Some(early_sat + 3600), Some(105)), (1, 2, friday, None, Some(105)), (2, 1, friday, None, None),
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
    use kante_core::{time::{self, Date, Secs, DAY}, TripIdx};
    use parking_lot::RwLock;
    use rustc_hash::FxHashMap;
    use serde::Deserialize;
    use std::io::Read;
    use std::path::Path;
    use std::sync::Arc;

    pub type Level = u8;
    pub type Shared = RwLock<Arc<Forecast>>;
    const SLACK_S: Secs = 20 * 60;

    #[derive(Clone, Copy)]
    struct Call { uic: u32, secs: Secs, first: Level, second: Level }

    #[derive(Default)]
    pub struct Forecast { trains: FxHashMap<(u32, Date, u32), (u32, u32)>, calls: Vec<Call>, pub days: Option<(Date, Date)> }

    impl Forecast {
        pub fn loaded(&self) -> bool { !self.trains.is_empty() }
        pub fn at(&self, operator: u32, date: Date, number: u32, uic: u32, secs: Secs) -> Option<(Level, Level)> {
            let mut best: Option<(Secs, Call)> = None;
            for shift in [0, 1, -1] {
                let Some(&(off, len)) = self.trains.get(&(operator, date + shift, number)) else { continue };
                let want = secs - shift * DAY;
                for c in &self.calls[off as usize..(off + len) as usize] {
                    let d = (c.secs - want).abs();
                    if c.uic == uic && d <= SLACK_S && best.is_none_or(|(b, _)| d < b) {
                        best = Some((d, *c));
                    }
                }
            }
            best.map(|(_, c)| (c.first, c.second)).filter(|&(a, b)| a != 0 || b != 0)
        }
    }

    impl App {
        pub fn occupancy_at(&self, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
            let (f, stops) = (self.occupancy.read().clone(), self.trip_stops(trip));
            if !f.loaded() || pos + 1 >= stops.len() { return None; }
            let tt = &self.tt;
            let number = tt.str(tt.trips[trip as usize].short_name).parse::<u32>().ok()?;
            let operator = tt.agencies.get(tt.trip_line(trip).agency as usize)?.gtfs_id.parse::<u32>().ok()?;
            let uic = tt.stations[self.stop_station(stops[pos]) as usize].didok;
            (uic != 0).then(|| f.at(operator, date, number, uic, tt.dep(trip, pos))).flatten()
        }
    }

    #[derive(Deserialize)] #[serde(rename_all = "camelCase")]
    struct File { operator_ref: String, op_date: String, #[serde(default)] trains: Vec<Train> }
    #[derive(Deserialize)] #[serde(rename_all = "camelCase")]
    struct Train { train_number: String, #[serde(default)] sections: Vec<Section> }
    #[derive(Deserialize)] #[serde(rename_all = "camelCase")]
    struct Section {
        #[serde(default)] departure_day_shift: i32, departure_station_id: String, departure_time: String,
        #[serde(default)] expected_departure_occupancies: Vec<ClassLevel>,
    }
    #[derive(Deserialize)] #[serde(rename_all = "camelCase")]
    struct ClassLevel { fare_class: String, occupancy_level: String }

    fn level(s: &str) -> Level {
        match s {
            "empty" | "manySeatsAvailable" => 1, "fewSeatsAvailable" => 2,
            "standingRoomOnly" | "crushedStandingRoomOnly" | "full" | "notAcceptingPassengers" => 3, _ => 0,
        }
    }

    fn add(out: &mut Forecast, f: File) -> Option<()> {
        let (operator, date) = (f.operator_ref.trim().parse::<u32>().ok()?, time::parse_date(&f.op_date)?);
        for t in f.trains {
            let Ok(number) = t.train_number.trim().parse::<u32>() else { continue };
            let off = out.calls.len() as u32;
            for s in t.sections {
                let (Ok(uic), Some(hms)) = (s.departure_station_id.trim().parse::<u32>(), time::parse_hms(&s.departure_time)) else { continue };
                let (mut first, mut second) = (0, 0);
                for o in &s.expected_departure_occupancies {
                    match o.fare_class.as_str() { "firstClass" => first = level(&o.occupancy_level), "secondClass" => second = level(&o.occupancy_level), _ => {} }
                }
                if first != 0 || second != 0 {
                    out.calls.push(Call { uic, secs: s.departure_day_shift * DAY + hms, first, second });
                }
            }
            let len = out.calls.len() as u32 - off;
            if len > 0 { out.trains.insert((operator, date, number), (off, len)); }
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
            if !name.ends_with(".json") || day < from || day > to { continue; }
            buf.clear();
            e.read_to_end(&mut buf)?;
            match serde_json::from_slice::<File>(&buf) {
                Ok(f) => if add(&mut out, f).is_none() { eprintln!("occupancy: {name}: no operator or day"); },
                Err(e) => eprintln!("occupancy: {name}: {e}"),
            }
        }
        anyhow::ensure!(out.loaded(), "no forecast for {} to {}", time::fmt_date(from), time::fmt_date(to));
        out.calls.shrink_to_fit();
        out.trains.shrink_to_fit();
        Ok(out)
    }

    fn path_of(app: &App) -> std::path::PathBuf { app.data_dir.join("occupancy").join("occupancy.zip") }

    fn load(app: &App, path: &Path) {
        let (today, t0) = (time::from_unix(crate::moment::now_unix()).0, std::time::Instant::now());
        match read(path, today - 1, app.tt.end_date()) {
            Ok(f) => {
                let (a, b) = f.days.unwrap_or_default();
                eprintln!("occupancy: {} trains, {} sections, {} to {} ({:.1} s)",
                    f.trains.len(), f.calls.len(), time::fmt_date(a), time::fmt_date(b), t0.elapsed().as_secs_f32());
                *app.occupancy.write() = Arc::new(f);
            }
            Err(e) => eprintln!("occupancy: cannot read {}: {e}; keeping the forecast there is", path.display()),
        }
    }

    pub fn load_now(app: &App) {
        let path = path_of(app);
        if path.exists() { load(app, &path); }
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
                (11, d, 2509, 8507000, 8 * 3600, Some((2, 2))), (11, d, 2509, 8507000, 8 * 3600 + 60, Some((2, 2))),
                (11, d, 2509, 8503000, 8 * 3600, None), (33, d, 2509, 8507000, 8 * 3600, None),
                (11, d, 2509, 8503000, DAY + 600, Some((0, 1))), (11, d - 1, 466, 8509411, DAY + 7 * 3600 + 49 * 60, Some((1, 3))),
                (11, d - 1, 466, 8100003, 21 * 3600 + 40 * 60, None),
            ] {
                assert_eq!(f.at(op, day, num, uic, sec), want);
            }
            assert_eq!(f.days, Some((d, d)));
        }
    }
}

// ------------------------------------------------------------------ vehicle motion physics

pub mod motion {
    use kante_core::Mode;

    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct Motion { pub accel: f32, pub brake: f32, pub cruise: f32, pub vmax: f32, pub dwell: i64 }

    pub const BORROW_S: i64 = 60;

    pub fn of(mode: Option<Mode>, category: &str) -> Option<Motion> {
        let long = matches!(category, "IC" | "ICE" | "ICN" | "IR" | "IRE" | "EC" | "EN" | "NJ" | "TGV" | "RJ" | "RJX" | "PE" | "EXT");
        let m = |accel, brake, cruise, vmax, dwell| Motion { accel, brake, cruise, vmax, dwell };
        Some(match mode? {
            Mode::Tram => m(1.2, 1.2, 9.0, 19.5, 15), Mode::Bus | Mode::OnDemand => m(1.0, 1.1, 9.0, 22.0, 12),
            Mode::Rail if long => m(0.5, 0.6, 30.0, 55.0, 45), Mode::Rail => m(0.9, 0.8, 18.0, 44.0, 25),
            Mode::Metro => m(1.1, 1.1, 12.0, 22.0, 20), Mode::RackRail => m(0.5, 0.5, 7.0, 20.0, 25),
            Mode::Funicular | Mode::Cableway => m(0.5, 0.5, 5.0, 12.0, 20), Mode::Boat => m(0.2, 0.3, 7.0, 15.0, 45),
            Mode::Lift | Mode::Other => return None,
        })
    }

    impl Motion {
        fn c(&self) -> f32 { 0.5 / self.accel + 0.5 / self.brake }
        pub fn cruise(&self, len: f32, t: f32) -> Option<f32> {
            let (c, disc) = (self.c(), t * t - 4.0 * self.c() * len);
            (len > 0.0 && t > 0.0 && disc >= -0.01).then(|| (t - disc.max(0.0).sqrt()) / (2.0 * c))
        }
        pub fn profile(&self, len: f32, t: f32) -> Option<[f32; 3]> {
            if len <= 0.0 || t <= 0.0 { return None; }
            match self.cruise(len, t) {
                Some(v) if v > 0.0 && v <= self.vmax => Some([self.accel, self.brake, v]),
                _ => {
                    let v = len / (0.75 * t);
                    Some([v / (0.25 * t), v / (0.25 * t), v])
                }
            }
        }
        fn least(&self, len: f32) -> i64 { (len / (0.75 * self.vmax)).ceil() as i64 }
        fn unhurried(&self, len: f32) -> i64 {
            let (v, c) = (0.5 * self.cruise, self.c());
            (if len >= v * v * c { len / v + v * c } else { 2.0 * (len * c).sqrt() }).ceil() as i64
        }
    }

    pub fn share_at(accel: f32, brake: f32, v: f32, len: f32, t: f32, tau: f32) -> f32 {
        if len <= 0.0 || t <= 0.0 { return 1.0; }
        let (t1, t3) = (v / accel, v / brake);
        let d = if tau < t1 { 0.5 * accel * tau * tau }
            else if tau < t - t3 { 0.5 * v * t1 + v * (tau - t1) }
            else { len - 0.5 * brake * (t - tau).powi(2) };
        (d / len).clamp(0.0, 1.0)
    }

    /// Seconds after its timetabled time a train leaves at the earliest: the published time is when its doors close, and forecasts without a delay repeat it.
    pub fn earliest(mode: Option<Mode>, m: &Motion) -> i64 {
        match mode { Some(Mode::Rail) if m.dwell >= 45 => 45, Some(Mode::Rail) => 30, _ => 0 }
    }

    /// Departures nobody has measured yet are no earlier than `earliest` after their timetabled time; what comes after them keeps its order.
    pub fn leave(served: &mut [(usize, i64, i64)], earliest: i64, aimed_dep: impl Fn(usize) -> Option<i64>, fixed_dep: impl Fn(usize) -> bool) {
        if earliest <= 0 { return; }
        for k in 0..served.len().saturating_sub(1) {
            if fixed_dep(k) { continue; }
            if let Some(a) = aimed_dep(k) { served[k].2 = served[k].2.max(a + earliest); }
            served[k + 1].1 = served[k + 1].1.max(served[k].2);
            served[k + 1].2 = served[k + 1].2.max(served[k + 1].1);
        }
    }

    pub fn fit(
        served: &mut [(usize, i64, i64)], m: &Motion, from: i64, until: i64,
        mut len: impl FnMut(usize) -> Option<f32>, fixed_dep: impl Fn(usize) -> bool, fixed_arr: impl Fn(usize) -> bool,
    ) {
        let n = served.len();
        if n < 2 { return; }
        let lens: Vec<Option<f32>> = (0..n - 1).map(|k| (served[k + 1].1 >= from && served[k].2 <= until).then(|| len(k)).flatten()).collect();
        for k in 0..n - 1 {
            let Some(l) = lens[k] else { continue };
            let mut deficit = m.least(l) - (served[k + 1].1 - served[k].2);
            if deficit <= 0 { continue; }
            let dwell = served[k].2 - served[k].1;
            let room = if fixed_dep(k) || dwell > BORROW_S { 0 } else { dwell.max(0) };
            let x = room.min((deficit + 1) / 2);
            served[k].2 -= x;
            deficit -= x;
            if !fixed_arr(k + 1) {
                let cap = if fixed_dep(k + 1) { (served[k + 1].2 - served[k + 1].1).max(0) } else { BORROW_S };
                let y = deficit.min(cap);
                served[k + 1].1 += y;
                served[k + 1].2 = served[k + 1].2.max(served[k + 1].1);
                deficit -= y;
            }
            served[k].2 -= (room - x).min(deficit.max(0));
        }
        let room = |s: &[(usize, i64, i64)], k: usize| lens[k].map_or(0, |l| (s[k + 1].1 - s[k].2 - m.least(l)).max(0));
        for k in 1..n - 1 {
            let short = m.dwell - (served[k].2 - served[k].1);
            if (lens[k - 1].is_none() && lens[k].is_none()) || short <= 0 { continue; }
            let (ra, rd) = (if fixed_arr(k) { 0 } else { room(served, k - 1) }, if fixed_dep(k) { 0 } else { room(served, k) });
            let x = ra.min((short + 1) / 2);
            let y = rd.min(short - x);
            served[k].1 -= x + (ra - x).min(short - x - y);
            served[k].2 += y;
        }
        for k in 0..n - 1 {
            if let Some(l) = lens[k].filter(|_| !fixed_dep(k)) {
                let spare = served[k + 1].1 - served[k].2 - m.unhurried(l);
                if spare > 5 { served[k].2 += spare; }
            }
        }
        for k in 1..n {
            let least = lens[k - 1].map_or(0, |l| m.least(l));
            if !fixed_arr(k) && served[k].1 < served[k - 1].2 + least { served[k].1 = served[k - 1].2 + least; }
            if !fixed_dep(k) && served[k].2 < served[k].1 { served[k].2 = served[k].1; }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn a_train_leaves_after_its_time() {
            let (long, regional) = (of(Some(Mode::Rail), "IC").unwrap(), of(Some(Mode::Rail), "S").unwrap());
            assert_eq!((earliest(Some(Mode::Rail), &long), earliest(Some(Mode::Rail), &regional)), (45, 30));
            assert_eq!(earliest(Some(Mode::Tram), &of(Some(Mode::Tram), "T").unwrap()), 0);
            let aimed = |k: usize| [Some(0), Some(300), None][k];
            // on time: moved; the first one is measured: it stays
            let mut s = vec![(0, 0, 10), (3, 240, 300), (4, 600, 600)];
            leave(&mut s, 30, aimed, |k| k == 0);
            assert_eq!(s, [(0, 0, 10), (3, 240, 330), (4, 600, 600)]);
            // a forecast that is later than that stays, and nothing arrives before it left
            let mut s = vec![(0, 0, 20), (3, 25, 400), (4, 410, 410)];
            leave(&mut s, 30, aimed, |_| false);
            assert_eq!(s, [(0, 0, 30), (3, 30, 400), (4, 410, 410)]);
            leave(&mut s, 0, |_| Some(9000), |_| false);
            assert_eq!(s[1].2, 400);
        }

        #[test]
        fn profile_and_fit_preserve_physics() {
            let m = of(Some(Mode::Tram), "T").unwrap();
            let [a, b, v] = m.profile(500.0, 60.0).unwrap();
            assert!((a, b) == (1.2, 1.2) && (share_at(a, b, v, 500.0, 60.0, 5.0) * 500.0 - 15.0).abs() < 0.1);
            let [a, b, v] = m.profile(2000.0, 70.0).unwrap();
            assert!(a > 1.2 && b > 1.2 && (v - 2000.0 / 52.5).abs() < 0.01);
            for (len, t) in [(2000.0f32, 70.0f32), (500.0, 60.0), (150.0, 10.0), (400.0, 600.0)] {
                let [a, b, v] = m.profile(len, t).unwrap();
                assert!(share_at(a, b, v, len, t, 0.0) == 0.0 && (share_at(a, b, v, len, t, t) - 1.0).abs() < 1e-3);
                assert!(share_at(a, b, v, len, t, 1.0) * len < 0.6 * a.max(1.0) + 0.01);
                let mut last = 0.0;
                for s in 0..=1000 {
                    let x = share_at(a, b, v, len, t, t * s as f32 / 1000.0);
                    assert!(x >= last - 1e-6 && (x - last) * len <= v * t / 1000.0 + 0.05);
                    last = x;
                }
            }
            assert!(m.profile(500.0, 41.0).unwrap()[2] <= m.vmax + 1e-3);

            let run = |init: &[(usize, i64, i64)], len: f32, fd: Option<usize>, fa: Option<usize>| {
                let mut s = init.to_vec();
                fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(len), |k| fd == Some(k), |k| fa == Some(k));
                s
            };
            let s = run(&[(0, 0, 0), (1, 120, 120), (2, 240, 240)], 400.0, None, None);
            assert!(s[1].2 - s[1].1 >= m.dwell && s[1].1 < 120 && s[1].2 > 120);
            let s = run(&[(0, 0, 0), (1, 120, 120), (2, 240, 240)], 400.0, None, Some(1));
            assert!(s[1].1 == 120 && s[1].2 - s[1].1 >= m.dwell);
            let s = run(&[(0, 0, 0), (1, 52, 52), (2, 104, 104)], 760.0, None, None);
            assert!(s[1].1 >= 51 && s[1].2 <= 53 && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2));
            let s = run(&[(0, 0, 60), (1, 60, 60), (2, 180, 180)], 300.0, None, None);
            assert!(s[1].1 - s[0].2 >= m.least(300.0) && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2));
            let s = run(&[(0, 0, 60), (1, 60, 60), (2, 180, 180)], 300.0, Some(0), None);
            assert!(s[0].2 == 60 && s[1].1 - s[0].2 >= m.least(300.0));
            let s = run(&[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0), (4, 300, 300)], 450.0, None, None);
            assert!(s.windows(2).all(|w| w[1].1 - w[0].2 >= m.least(450.0)) && s.iter().all(|x| x.1 <= x.2));
            let s = run(&[(0, 0, 0), (1, 300, 300)], 300.0, None, None);
            let t = (s[1].1 - s[0].2) as f32;
            assert!(t < 100.0 && s[1].1 == 300 && 300.0 / t > 0.4 * m.cruise);
            assert_eq!(run(&[(0, 0, 0), (1, 300, 300)], 300.0, Some(0), None)[0].2, 0);
        }
    }
}

// ------------------------------------------------------------------ camera vehicle identification

pub mod identify {
    use crate::liveapi::{self, norm, DueQuery, Run};
    use crate::state::App;
    use crate::{pb, wire};
    use kante_core::{geo::{BBox, LatLon}, *};
    use std::collections::HashMap;

    pub const MATCH_MIN: f32 = 0.6;
    pub const MATCH_MARGIN: f32 = 0.15;
    pub const TEXT_AGAINST: f32 = 0.45;

    pub struct IdentifyQuery {
        pub pos: LatLon, pub t: i64, pub line: String, pub headsign: String,
        pub bearing: Option<f32>, pub radius: f32, pub stops: Option<Vec<StopIdx>>,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum LineEvidence { Exact, Confusable, Unseen, Contradicted }

    fn confusion_key(s: &str) -> String {
        norm(s).chars().map(|c| match c { 'o' => '0', 'i' | 'l' => '1', 's' => '5', 'b' => '8', 'z' => '2', 'g' => '6', c => c }).collect()
    }

    pub fn line_evidence(read: &str, name: &str, category: &str) -> LineEvidence {
        let r = norm(read);
        if r.is_empty() { return LineEvidence::Unseen; }
        let forms = [norm(name), norm(&format!("{category}{name}"))];
        if forms.iter().any(|f| !f.is_empty() && *f == r)
            || (r.chars().all(|c| c.is_ascii_digit()) && forms.iter().any(|f| f.trim_start_matches(|c: char| c.is_alphabetic()) == r))
        {
            return LineEvidence::Exact;
        }
        let rk = confusion_key(read);
        if forms.iter().any(|f| !f.is_empty() && confusion_key(f) == rk) { LineEvidence::Confusable } else { LineEvidence::Contradicted }
    }

    fn fold(w: &str) -> String {
        w.to_lowercase().chars().map(|c| match c {
            'ä' | 'à' | 'â' | 'á' => 'a', 'ö' | 'ô' | 'ó' | '0' => 'o', 'ü' | 'ù' | 'û' | 'ú' => 'u',
            'é' | 'è' | 'ê' | 'ë' => 'e', 'ï' | 'î' | 'í' | '1' => 'i', 'ç' => 'c', '5' => 's', '8' => 'b', c => c,
        }).collect()
    }
    fn words(s: &str) -> Vec<String> { s.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(fold).collect() }

    fn similar(a: &str, b: &str) -> f32 {
        let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
        if a.is_empty() || b.is_empty() { return 0.0; }
        let mut prev: Vec<usize> = (0..=b.len()).collect();
        for (i, ca) in a.iter().enumerate() {
            let mut cur = vec![i + 1; b.len() + 1];
            for (j, cb) in b.iter().enumerate() {
                cur[j + 1] = (prev[j] + (ca != cb) as usize).min(prev[j + 1] + 1).min(cur[j] + 1);
            }
            prev = cur;
        }
        1.0 - prev[b.len()] as f32 / a.len().max(b.len()) as f32
    }

    pub fn text_fit(read: &str, name: &str) -> f32 {
        let (r, n) = (words(read), words(name));
        if r.is_empty() || n.is_empty() { return 0.0; }
        let best = |w: &String, among: &[String]| among.iter().map(|x| similar(w, x)).fold(0.0f32, f32::max);
        let read_fit = r.iter().map(|w| best(w, &n)).sum::<f32>() / r.len() as f32;
        let name_cover = n.iter().map(|w| best(w, &r)).filter(|&s| s >= 0.75).count() as f32 / n.len() as f32;
        0.7 * read_fit + 0.3 * name_cover
    }

    pub fn angle_diff(a: f32, b: f32) -> f32 {
        let d = (a - b).rem_euclid(360.0);
        if d > 180.0 { 360.0 - d } else { d }
    }

    #[derive(Clone, Debug)]
    pub struct Evidence { pub line: LineEvidence, pub text: Option<f32>, pub distance_m: f32, pub time_off_s: i64, pub bearing_diff: Option<f32> }

    impl Evidence {
        pub fn score(&self, radius: f32) -> Option<f32> {
            if self.line == LineEvidence::Contradicted || self.bearing_diff.is_some_and(|d| d > 120.0) { return None; }
            let line = match self.line { LineEvidence::Exact => 1.0, LineEvidence::Confusable => 0.75, _ => 0.35 };
            let text = self.text.map(|t| ((t - 0.3) / 0.6).clamp(0.0, 1.0)).unwrap_or(0.35);
            let place = (-(self.distance_m / radius.max(50.0))).exp() * (-(self.time_off_s.abs() as f32) / 120.0).exp();
            let bearing = self.bearing_diff.map(|d| 1.0 - (d / 120.0).clamp(0.0, 1.0)).unwrap_or(0.5);
            let s = 0.35 * line + 0.3 * text + 0.25 * place + 0.1 * bearing;
            Some(if self.text.is_some_and(|t| t < TEXT_AGAINST) { s.min(MATCH_MIN - 0.05) } else { s })
        }
    }

    pub fn admit_moving(d: f32, radius: f32, quay_named: bool) -> bool { !quay_named && d <= radius }

    struct Cand {
        trip_id: String, service_date: String, line: Option<pb::Line>, headsign: String, seq: u32,
        quay_id: Option<String>, ev: Evidence, live_info: Option<pb::LiveInfo>, extra: bool, cancelled: bool,
    }

    fn text_of(read: &str, headsign: &str, vias: &[String]) -> Option<f32> {
        (!words(read).is_empty()).then(|| std::iter::once(headsign).chain(vias.iter().map(String::as_str)).map(|n| text_fit(read, n)).fold(0.0f32, f32::max))
    }

    fn run_of(app: &App, live: Option<&dyn LiveView>, trip_id: &str, date: &str) -> Option<Run> {
        let date = time::parse_date(date)?;
        if trip_id.starts_with("extra:") { return live.and_then(|l| l.extra(trip_id)).map(Run::of_extra); }
        let trip = app.router.find_trip(trip_id)?;
        Some(Run::of_trip(app, trip, date, live.and_then(|l| l.trip(date, trip))))
    }

    pub fn identify(app: &App, q: &IdentifyQuery) -> pb::IdentifyResponse {
        let (tt, live_arc, mut cands) = (&app.tt, app.live_view(), HashMap::<(String, String), Cand>::new());
        let live = live_arc.as_deref();
        let mut keep = |c: Cand| {
            let key = (c.trip_id.clone(), c.service_date.clone());
            if cands.get(&key).is_none_or(|o| c.ev.score(q.radius).unwrap_or(-1.0) > o.ev.score(q.radius).unwrap_or(-1.0)) {
                cands.insert(key, c);
            }
        };
        let make_ev = |line: &Option<pb::Line>, headsign: &str, vias: &[String], distance_m: f32, time_off_s: i64, travel: Option<f32>| {
            let (lname, lcat) = line.as_ref().map_or(("", ""), |l| (l.name.as_str(), l.category.as_str()));
            Evidence {
                line: line_evidence(&q.line, lname, lcat), text: text_of(&q.headsign, headsign, vias),
                distance_m, time_off_s, bearing_diff: q.bearing.zip(travel).map(|(a, b)| angle_diff(a, b)),
            }
        };
        let stops = q.stops.clone().unwrap_or_else(|| {
            let mut v = Vec::new();
            app.stop_grid.around(q.pos, q.radius, |s| if tt.stops[s as usize].pos.dist_m(&q.pos) <= q.radius { v.push(s); });
            v
        });
        if !stops.is_empty() {
            for d in liveapi::due_in(app, live, &DueQuery { stops, t: q.t, before: 180, after: 300, limit: 200, to: None }).due {
                let dist = app.stop_ids.get(&d.quay_id).map(|&s| tt.stops[s as usize].pos.dist_m(&q.pos)).unwrap_or(q.radius);
                let (at, gone) = (d.arr.or(d.dep).map(i64::from).unwrap_or(q.t), d.dep.or(d.arr).map(i64::from).unwrap_or(q.t));
                let time_off = if q.t < at { at - q.t } else if q.t > gone { q.t - gone } else { 0 };
                let travel = match d.state() { pb::DueState::Approaching => d.approach_bearing.or(d.depart_bearing), _ => d.depart_bearing.or(d.approach_bearing) };
                let ev = make_ev(&d.line, &d.headsign, &d.vias, dist, time_off, travel);
                keep(Cand {
                    trip_id: d.trip_id, service_date: d.service_date, line: d.line, headsign: d.headsign,
                    seq: d.seq, quay_id: Some(d.quay_id), ev, live_info: d.live_info, extra: d.extra, cancelled: d.cancelled,
                });
            }
        }
        let moving = if q.stops.is_some() { Vec::new() } else { liveapi::vehicles_in(app, live, &BBox::around(q.pos, q.radius), q.t).vehicles };
        for x in moving {
            let (Some(from), Some(to)) = (x.from, x.to) else { continue };
            let (a, b) = (from.lat_lon(), to.lat_lon());
            let d = x.point.map_or_else(|| a.lerp(&b, x.frac), pb::Coord::lat_lon).dist_m(&q.pos);
            if !admit_moving(d, q.radius, q.stops.is_some()) {
                continue;
            }
            let travel = x.heading.or_else(|| (a.dist_m(&b) > 5.0).then(|| a.bearing_deg(&b)));
            let vias = run_of(app, live, &x.trip_id, &x.service_date).filter(|r| !r.calls.is_empty()).map(|r| {
                let next = x.next_seq as usize;
                let mut out = vec![app.stop_name(r.calls[next.min(r.calls.len() - 1)].stop).to_string()];
                out.extend(r.calls[(next + 1).min(r.calls.len())..].iter().filter(|c| !c.skipped).take(4).map(|c| app.stop_name(c.stop).to_string()));
                out.dedup();
                out
            }).unwrap_or_default();
            let ev = make_ev(&x.line, &x.headsign, &vias, d, 0, travel);
            keep(Cand {
                trip_id: x.trip_id, service_date: x.service_date, line: x.line, headsign: x.headsign,
                seq: x.next_seq, quay_id: None, ev, live_info: x.live_info, extra: x.extra, cancelled: false,
            });
        }
        let mut ranked: Vec<(f32, Cand)> = cands.into_values().filter(|c| !c.cancelled).filter_map(|c| c.ev.score(q.radius).map(|s| (s, c))).collect();
        ranked.sort_by(|a, b| b.0.total_cmp(&a.0));
        let (best, second) = (ranked.first().map_or(0.0, |r| r.0), ranked.get(1).map_or(0.0, |r| r.0));
        let result = if ranked.is_empty() || best < 0.4 { pb::IdentifyResult::None }
            else if best >= MATCH_MIN && best - second >= MATCH_MARGIN { pb::IdentifyResult::Match }
            else { pb::IdentifyResult::Ambiguous };
        let candidates = ranked.into_iter().take(5).map(|(score, c)| {
            let downstream = run_of(app, live, &c.trip_id, &c.service_date).map(|r| {
                r.calls.iter().enumerate().skip(c.seq as usize).filter(|(_, x)| !x.skipped).map(|(i, x)| pb::DownstreamStop {
                    seq: i as u32, station: app.stop_name(x.stop).to_string(),
                    quay_id: tt.stops[x.stop as usize].gtfs_id.clone(), arr: x.arr.map(wire::ts),
                }).collect()
            }).unwrap_or_default();
            let line_ev = match c.ev.line {
                LineEvidence::Exact => pb::LineEvidence::Exact, LineEvidence::Confusable => pb::LineEvidence::Confusable,
                LineEvidence::Unseen => pb::LineEvidence::Unseen, LineEvidence::Contradicted => pb::LineEvidence::Unspecified,
            };
            pb::IdentifyCandidate {
                trip_id: c.trip_id, service_date: c.service_date, score: (score * 1000.0).round() / 1000.0,
                line: c.line, headsign: c.headsign, seq: c.seq, quay_id: c.quay_id, downstream,
                evidence: Some(pb::IdentifyEvidence {
                    line: line_ev as i32, text: c.ev.text.map(|t| (t * 100.0).round() / 100.0),
                    distance_m: c.ev.distance_m.round() as u32, time_off_s: wire::secs(c.ev.time_off_s),
                    bearing_diff: c.ev.bearing_diff.map(f32::round),
                }),
                live_info: c.live_info, extra: c.extra,
            }
        }).collect();
        pb::IdentifyResponse {
            t: wire::ts(q.t), result: result as i32,
            confidence: (result == pb::IdentifyResult::Match).then(|| (best * 1000.0).round() / 1000.0), candidates,
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn identify_evidence_and_scoring() {
            for (read, name, cat, exp) in [
                ("10", "10", "T", LineEvidence::Exact), ("S1", "S1", "S", LineEvidence::Exact),
                ("S 1", "S1", "S", LineEvidence::Exact), ("1", "S1", "S", LineEvidence::Exact),
                ("IC 8", "IC8", "IC", LineEvidence::Exact), ("1O", "10", "T", LineEvidence::Confusable),
                ("", "10", "T", LineEvidence::Unseen), ("12", "10", "T", LineEvidence::Contradicted),
                ("10", "S10", "S", LineEvidence::Exact), ("1", "10", "T", LineEvidence::Contradicted),
            ] {
                assert_eq!(line_evidence(read, name, cat), exp, "{read}/{name}");
            }
            assert!(text_fit("Ostermundigen Rüti", "Ostermundigen, Rüti") > 0.95 && text_fit("Ostermundigen Rut1", "Ostermundigen, Rüti") > 0.75);
            assert!(text_fit("Bern", "Bern, Bahnhof") > 0.6 && text_fit("Bern", "Bern, Bahnhof") < text_fit("Bern Bahnhof", "Bern, Bahnhof"));
            assert!(text_fit("Wabern", "Ostermundigen, Rüti") < 0.4);
            assert!(admit_moving(15.0, 20.0, false) && !admit_moving(150.0, 20.0, false) && !admit_moving(5.0, 120.0, true));
            assert_eq!((angle_diff(10.0, 350.0), angle_diff(0.0, 180.0), angle_diff(90.0, 90.0)), (20.0, 180.0, 0.0));
            let ev = |line, text, d, b| Evidence { line, text, distance_m: d, time_off_s: 0, bearing_diff: b };
            assert!(ev(LineEvidence::Exact, Some(0.95), 20.0, Some(10.0)).score(150.0).unwrap() >= MATCH_MIN);
            assert_eq!(ev(LineEvidence::Exact, Some(0.2), 20.0, Some(170.0)).score(150.0), None);
            assert!(ev(LineEvidence::Unseen, None, 20.0, None).score(150.0).unwrap() < MATCH_MIN);
            assert_eq!(ev(LineEvidence::Contradicted, Some(1.0), 0.0, None).score(150.0), None);
            assert!(ev(LineEvidence::Exact, Some(0.16), 5.0, None).score(150.0).unwrap() < MATCH_MIN);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::{Agency, Line, Mode, Pattern, Precision, QuayAccess, Station, Stop, Timetable, Trip};

    #[test]
    fn meta_tells_a_dropped_feed_and_no_feed_means_no_live_view() {
        let mut feeds = Feeds { siri: FeedState { enabled: true, ok_at: Some(1_795_260_000), journeys: 13_000, ..Default::default() }, ..Default::default() };
        let m = meta_of(&feeds, Some(1_795_260_000), Some(13_000), Some(0));
        assert_eq!((m.source(), m.error.as_deref()), (pb::LiveSource::SiriEt, None));
        (feeds.siri.expired, feeds.siri.journeys) = (true, 0);
        let m = meta_of(&feeds, None, None, None);
        assert!(m.source() == pb::LiveSource::Unspecified && m.error.as_deref().unwrap().contains("dropped") && m.updated_at.is_none());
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
            (now - 40, now - 30, false, now - 40, false), (now - 30, now - 1801, false, now - 1801, true),
            (now - 1801, now, false, now - 1801, true), (now + 86_400, now - 10, false, now - 10, false),
            (now + 86_400, now - 1801, false, now - 1801, true), (now - 86_400, now, true, now, false),
        ] {
            let mut f = FeedState { replay, ..feed(at, polled) };
            assert_eq!((f.as_of(), f.drop_if_old(FeedKind::SiriEt, now, false), f.live()), (Some(as_of), dropped, !dropped), "{at} {polled} {replay}");
        }
        assert!(!FeedState::default().drop_if_old(FeedKind::SiriEt, now, false) && FeedState::default().older_than(STALE_S, now));
    }

    fn one_trip() -> App {
        let stop = |station| Stop {
            gtfs_id: format!("q{station}"), sloid: format!("ch:1:sloid:{}", station + 1), station, pos: Default::default(), label: String::new(), sectors: String::new(),
            precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0,
        };
        let station = |i: u32| Station { gtfs_id: format!("s{i}"), name: format!("S{i}"), pos: Default::default(), didok: 0, stops: vec![i], weight: 1, modes: 0 };
        let mut tt = Timetable {
            start_date: kante_core::time::from_unix(now_unix()).0 - 1, n_days: 3, service_words: 1, service_bits: vec![0b111].into(), strings: ["", "trip"].into_iter().collect(),
            stations: vec![station(0), station(1)], stops: vec![stop(0), stop(1)],
            agencies: vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }],
            lines: vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Rail, route_type: 0, agency: 0 }],
            patterns: vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }],
            pattern_stops: vec![0, 1].into(), pattern_flags: vec![0, 0].into(),
            trips: vec![Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, flags: 0, headway_s: 0, pad: 0 }].into(),
            stop_pattern_off: vec![0, 1, 2].into(), stop_patterns: vec![(0, 0), (0, 1)], ..Default::default()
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
    fn delay(app: &App) -> Option<i32> { app.live_view()?.trip(app.tt.start_date + 1, 0).map(|l| l.dep_delay_at(0)) }

    #[test]
    fn a_document_that_is_no_feed_keeps_the_data_and_shows_the_error() {
        let app = one_trip();
        let matcher = Matcher::new(&app.tt);
        ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now_unix(), 300).as_bytes());
        assert_eq!(delay(&app), Some(300));
        for body in ["", r#"{"error":"backend"}"#, "<html><body>Down</body></html>"] {
            ingest(&app, &matcher, FeedKind::SiriEt, body.as_bytes());
            let f = app.live.read().meta.feeds[0].clone();
            assert!(delay(&app) == Some(300) && f.matched == Some(1) && f.error.is_some_and(|e| e.starts_with("parse")), "{body:?}");
        }
        ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now_unix(), 240).as_bytes());
        assert!(delay(&app) == Some(240) && app.live.read().meta.feeds[0].error.is_none());
    }

    #[test]
    fn a_frozen_upstream_goes_stale_then_is_dropped_but_a_replayed_file_stays() {
        let app = one_trip();
        let (matcher, now) = (Matcher::new(&app.tt), now_unix());
        for (age, replay, live, fresh) in [(10, false, true, true), (900, false, true, false), (2000, false, false, false), (2000, true, true, true), (-7200, false, true, true)] {
            app.feeds.lock().siri.replay = replay;
            ingest(&app, &matcher, FeedKind::SiriEt, siri_doc(&app, now - age, 300).as_bytes());
            assert_eq!((delay(&app).is_some(), crate::liveapi::feed_age(&app).siri.is_some_and(|a| a <= STALE_S)), (live, fresh), "{age} s old, replay {replay}");
            assert_eq!(crate::liveapi::feeds_fresh(&app), fresh);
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
            let mut j = kante_rt::RtJourney { trip_id: "trip".into(), operating_day: kante_core::time::fmt_date(day), recorded_at: at, ..Default::default() };
            j.calls = (0..2).map(|i| kante_rt::RtCall { stop_ref: format!("ch:1:sloid:{}", i + 1), dep_delay: Some(delay), arr_delay: Some(delay), ..Default::default() }).collect();
            let mut m = matcher.explain(&app.tt, &j).unwrap();
            m.live.sources = if siri { SOURCE_SIRI_ET } else { kante_core::SOURCE_GTFS_RT };
            m
        };
        for (siri_at, siri_polled, gtfs_at, want) in [
            (now, now, now, 600), (now - 400, now - 400, now, 60), (now - 400, now, now, 60), (now + 7200, now - 400, now, 60), (now - 400, now - 400, now - 400, 600),
        ] {
            let feeds = Feeds {
                siri: FeedState { trips: vec![trip(FeedKind::SiriEt, siri_at, 600)], ..feed(siri_at, siri_polled) },
                gtfs: FeedState { trips: vec![trip(FeedKind::GtfsRt, gtfs_at, 60)], ..feed(gtfs_at, now) },
            };
            publish(&app, &feeds);
            assert_eq!(delay(&app), Some(want), "SIRI {} s old, polled {} s ago, GTFS-RT {} s", now - siri_at, now - siri_polled, now - gtfs_at);
        }
    }
}
