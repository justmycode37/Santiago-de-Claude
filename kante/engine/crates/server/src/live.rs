//! Real-time feed polling (SIRI-ET + GTFS-RT), learned hop/dwell profiles, occupancy forecast,
//! vehicle motion physics, and camera-based vehicle identification.

use crate::moment::now_unix;
use crate::state::App;
use crate::{pb, wire};
use kante_core::{ExtraTrip, LiveView, SOURCE_SIRI_ET};
use kante_rt::{FeedKind, FeedMeta, Fetcher, LiveSnapshotBuilder, MatchedTrip, Matcher, Poller};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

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
}

impl FeedState {
    fn live(&self) -> bool {
        self.ok_at.is_some() && !self.expired
    }
}

#[derive(Default)]
pub struct Feeds {
    siri: FeedState,
    gtfs: FeedState,
}

const EXPIRE_S: i64 = 1800;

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

fn ingest(app: &App, matcher: &Matcher, kind: FeedKind, bytes: &[u8]) {
    let t = Instant::now();
    let tt = &app.tt;
    let (mut trips, mut extras, mut journeys) = (Vec::with_capacity(8192), Vec::new(), 0usize);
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
    let st = match kind {
        FeedKind::SiriEt => &mut feeds.siri,
        FeedKind::GtfsRt => &mut feeds.gtfs,
    };
    st.enabled = true;
    match parsed {
        Ok(meta) => {
            eprintln!("live: {}: {} of {journeys} journeys matched, {} extra, {:.1} MB in {:.2}s", kind.as_str(), trips.len(), extras.len(), bytes.len() as f32 / 1e6, t.elapsed().as_secs_f32());
            st.trips = trips;
            st.extras = extras;
            st.meta = Some(meta);
            st.journeys = journeys;
            st.ok_at = Some(now_unix());
            st.error = None;
            st.expired = false;
        }
        Err(e) => {
            eprintln!("live: {}: parse failed: {e:#}", kind.as_str());
            st.error = Some(format!("parse: {e:#}"));
            return;
        }
    }
    publish(app, &feeds);
}

fn publish(app: &App, feeds: &Feeds) {
    let tt = &app.tt;
    let mut b = LiveSnapshotBuilder::with_capacity(feeds.siri.trips.len() + 1024);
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
        if let Some(meta) = &f.meta {
            b.feed(meta.clone());
        }
    }
    let trips = b.len() as u32;
    let snap = b.build_indexed(tt);
    let extras = snap.extras().len() as u32;
    let view = live_view_of(snap);
    let mut live = app.live.write();
    live.meta = match &view {
        Some((_, t)) => meta_of(feeds, Some(wire::ts(*t)), Some(trips), Some(extras)),
        None => meta_of(feeds, None, None, None),
    };
    live.view = view.map(|(v, _)| v);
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
        error: f.error.clone().or_else(|| f.expired.then(|| format!("no answer for {} min: its data was dropped", EXPIRE_S / 60))),
    })
}

fn meta_of(feeds: &Feeds, updated_at: Option<u32>, trips: Option<u32>, extras: Option<u32>) -> pb::RealtimeMeta {
    let source = match (feeds.siri.live(), feeds.gtfs.live()) {
        (true, true) => pb::LiveSource::SiriEtAndGtfsRt,
        (true, false) => pb::LiveSource::SiriEt,
        (false, true) => pb::LiveSource::GtfsRt,
        (false, false) => pb::LiveSource::Unspecified,
    } as i32;
    let error = [&feeds.siri, &feeds.gtfs].iter().filter(|f| !f.live()).find_map(|f| {
        f.error.clone().or_else(|| f.expired.then(|| format!("no answer for {} min: its data was dropped", EXPIRE_S / 60)))
    });
    pb::RealtimeMeta {
        enabled: feeds.siri.enabled || feeds.gtfs.enabled,
        source,
        updated_at,
        trips,
        extras,
        error,
        feeds: [status(pb::Feed::SiriEt, &feeds.siri), status(pb::Feed::GtfsRt, &feeds.gtfs)].into_iter().flatten().collect(),
    }
}

fn failed(app: &App, kind: FeedKind, e: String) {
    eprintln!("live: {}: fetch failed: {e}", kind.as_str());
    let mut feeds = app.feeds.lock();
    match kind {
        FeedKind::SiriEt => feeds.siri.error = Some(e),
        FeedKind::GtfsRt => feeds.gtfs.error = Some(e),
    }
    let mut live = app.live.write();
    let (u, t, x) = (live.meta.updated_at, live.meta.trips, live.meta.extras);
    live.meta = meta_of(&feeds, u, t, x);
}

fn expire(app: Arc<App>) {
    std::thread::Builder::new()
        .name("live-expiry".into())
        .spawn(move || loop {
            std::thread::sleep(std::time::Duration::from_secs(60));
            let now = now_unix();
            let mut guard = app.feeds.lock();
            let mut dropped = false;
            let feeds = &mut *guard;
            for (name, f) in [("siri-et", &mut feeds.siri), ("gtfs-rt", &mut feeds.gtfs)] {
                if !f.expired && f.ok_at.is_some_and(|t| now - t > EXPIRE_S) {
                    eprintln!("live: {name}: no data for {} min, dropping it until the feed answers again", EXPIRE_S / 60);
                    f.trips.clear();
                    f.extras.clear();
                    f.meta = None;
                    f.journeys = 0;
                    f.expired = true;
                    dropped = true;
                }
            }
            if dropped {
                publish(&app, &guard);
            }
        })
        .expect("spawn live expiry thread");
}

fn poll(app: Arc<App>, kind: FeedKind, key: String) {
    {
        let mut feeds = app.feeds.lock();
        feeds.gtfs.enabled |= kind == FeedKind::GtfsRt;
        feeds.siri.enabled |= kind == FeedKind::SiriEt;
    }
    std::thread::Builder::new()
        .name(format!("live-{}", kind.as_str()))
        .spawn(move || {
            let (matcher, fetcher, mut poller, stop) = (Matcher::new(&app.tt), Fetcher::new(), Poller::new(kind), AtomicBool::new(false));
            poller.run(&fetcher, &key, &stop, |bytes| ingest(&app, &matcher, kind, &bytes), |e| failed(&app, kind, e.to_string()));
        })
        .expect("spawn live thread");
}

pub fn start(app: Arc<App>) {
    let files = [(FeedKind::SiriEt, std::env::var("KANTE_RT_FILE").ok()), (FeedKind::GtfsRt, std::env::var("KANTE_RT_GTFS_FILE").ok())];
    if files.iter().any(|(_, f)| f.is_some()) {
        std::thread::spawn(move || {
            let matcher = Matcher::new(&app.tt);
            for (kind, path) in files {
                let Some(path) = path else { continue };
                match std::fs::read(&path) {
                    Ok(bytes) => ingest(&app, &matcher, kind, &bytes),
                    Err(e) => eprintln!("live: cannot read {path}: {e}"),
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
    expire(app.clone());
    if let Some(k) = siri {
        poll(app.clone(), FeedKind::SiriEt, k);
    }
    if let Some(k) = gtfs {
        poll(app.clone(), FeedKind::GtfsRt, k);
    }
    let feeds = app.feeds.lock();
    app.live.write().meta = meta_of(&feeds, None, None, None);
}

// ------------------------------------------------------------------ learned hop & dwell profiles

pub mod profiles {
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
    pub struct Profiles {
        hop: Table,
        dwell: Table,
        stamp: Option<(SystemTime, SystemTime)>,
    }

    impl Profiles {
        pub fn hop(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
            lookup(&self.hop, a, b, date, aimed)
        }
        pub fn dwell(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
            lookup(&self.dwell, a, b, date, aimed)
        }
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
            let (Ok(a), Ok(b), Ok(n), Ok(s)) = (f[0].parse::<u32>(), f[1].parse::<u32>(), f[4].parse::<u32>(), f[5].parse::<f64>()) else { continue };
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
        let mut m = FxHashMap::default();
        for (i, s) in app.tt.stations.iter().enumerate() {
            let id = s.gtfs_id.as_str();
            let n = if let Some(p) = id.rfind("sloid:") {
                id[p + 6..].split(':').next().and_then(|x| x.parse::<u32>().ok()).filter(|&n| n < 100_000).map(|n| 8_500_000 + n)
            } else {
                id.trim_start_matches("Parent").split(':').next().and_then(|x| x.parse::<u32>().ok()).filter(|&n| n >= 1_000_000)
            };
            if let Some(n) = n {
                m.insert(n, i as StationIdx);
            }
        }
        m
    }

    fn mtime(p: &Path) -> Option<SystemTime> {
        std::fs::metadata(p).and_then(|m| m.modified()).ok()
    }

    pub fn start(app: Arc<App>) {
        let dir = app.data_dir.join("profiles");
        let (hp, dp) = (dir.join("hop.csv.gz"), dir.join("dwell.csv.gz"));
        std::thread::Builder::new()
            .name("profiles".into())
            .spawn(move || {
                let mut uic = None;
                loop {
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
                    std::thread::sleep(std::time::Duration::from_secs(600));
                }
            })
            .expect("spawn profiles thread");
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn hourly_profile_uses_service_day_and_local_hour_then_pair() {
            let rows = b"a,b,daytype,hour,n,median_s\n8500001,8500002,*,*,30,105\n8500001,8500002,0,1,9,80\n8500001,8500002,0,2,4,60\n850000100,850000200,0,1,5,95\n8500001,8500002,0,25,9,61\n8500001,8500002,1,1,55,52\n";
            let uic: FxHashMap<u32, StationIdx> = [(8500001, 1), (8500002, 2)].into_iter().collect();
            let table = read_rows(&rows[..], &uic).unwrap();
            let friday = time::parse_date("2026-11-27").unwrap();
            let early_saturday = time::to_unix(friday, 25 * 3600);
            assert_eq!(lookup(&table, 1, 2, friday, Some(early_saturday)), Some(80));
            assert_eq!(lookup(&table, 1, 2, friday + 1, Some(early_saturday)), Some(105));
            assert_eq!(lookup(&table, 1, 2, friday, Some(early_saturday + 3600)), Some(105));
            assert_eq!(lookup(&table, 1, 2, friday, None), Some(105));
            assert_eq!(lookup(&table, 2, 1, friday, None), None);
        }
    }
}

// ------------------------------------------------------------------ occupancy forecast

pub mod occupancy {
    use crate::state::App;
    use kante_core::time::{self, Date, Secs, DAY};
    use kante_core::TripIdx;
    use parking_lot::RwLock;
    use rustc_hash::FxHashMap;
    use serde::Deserialize;
    use std::io::Read;
    use std::path::Path;
    use std::sync::Arc;
    use std::time::SystemTime;

    pub type Level = u8;
    pub type Shared = RwLock<Arc<Forecast>>;
    const SLACK_S: Secs = 20 * 60;

    #[derive(Clone, Copy)]
    struct Call {
        uic: u32,
        secs: Secs,
        first: Level,
        second: Level,
    }

    #[derive(Default)]
    pub struct Forecast {
        trains: FxHashMap<(u32, Date, u32), (u32, u32)>,
        calls: Vec<Call>,
        pub days: Option<(Date, Date)>,
    }

    impl Forecast {
        pub fn loaded(&self) -> bool {
            !self.trains.is_empty()
        }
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
            let f = self.occupancy.read().clone();
            if !f.loaded() {
                return None;
            }
            let tt = &self.tt;
            let t = &tt.trips[trip as usize];
            let stops = tt.pattern_stops(t.pattern);
            if pos + 1 >= stops.len() {
                return None;
            }
            let number = tt.str(t.short_name).parse::<u32>().ok()?;
            let operator = tt.agencies.get(tt.trip_line(trip).agency as usize)?.gtfs_id.parse::<u32>().ok()?;
            let uic = tt.stations[tt.stops[stops[pos] as usize].station as usize].didok;
            (uic != 0).then(|| f.at(operator, date, number, uic, tt.dep(trip, pos))).flatten()
        }
    }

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
        let operator = f.operator_ref.trim().parse::<u32>().ok()?;
        let date = time::parse_date(&f.op_date)?;
        for t in f.trains {
            let Ok(number) = t.train_number.trim().parse::<u32>() else { continue };
            let off = out.calls.len() as u32;
            for s in t.sections {
                let (Ok(uic), Some(hms)) = (s.departure_station_id.trim().parse::<u32>(), time::parse_hms(&s.departure_time)) else { continue };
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
        let today = time::from_unix(crate::moment::now_unix()).0;
        let t0 = std::time::Instant::now();
        match read(path, today - 1, app.tt.end_date()) {
            Ok(f) => {
                let (a, b) = f.days.unwrap_or_default();
                eprintln!("occupancy: {} trains, {} sections, {} to {} ({:.1} s)", f.trains.len(), f.calls.len(), time::fmt_date(a), time::fmt_date(b), t0.elapsed().as_secs_f32());
                *app.occupancy.write() = Arc::new(f);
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
        let path = path_of(&app);
        std::thread::Builder::new()
            .name("occupancy".into())
            .spawn(move || {
                let mut read_at: Option<SystemTime> = None;
                loop {
                    if let Some(m) = std::fs::metadata(&path).and_then(|m| m.modified()).ok().filter(|&m| read_at != Some(m)) {
                        read_at = Some(m);
                        load(&app, &path);
                    }
                    std::thread::sleep(std::time::Duration::from_secs(600));
                }
            })
            .expect("spawn occupancy thread");
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn sections_match_by_station_and_time_across_midnight() {
            let mut f = Forecast::default();
            add(
                &mut f,
                serde_json::from_str(
                    r#"{"operatorRef":"11","opDate":"2026-12-10","trains":[
                      {"trainNumber":"466","journeyRef":"null","sections":[
                        {"departureDayShift":-1,"departureStationId":"8100003","departureTime":"21:40:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"unknown"},{"fareClass":"secondClass","occupancyLevel":"unknown"}]},
                        {"departureDayShift":0,"departureStationId":"8509411","departureTime":"07:49:06","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"manySeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"standingRoomOnly"}]}]},
                      {"trainNumber":"2509","sections":[
                        {"departureDayShift":0,"departureStationId":"8507000","departureTime":"08:00:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"fewSeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"fewSeatsAvailable"}]},
                        {"departureDayShift":1,"departureStationId":"8503000","departureTime":"00:10:00","expectedDepartureOccupancies":[{"fareClass":"secondClass","occupancyLevel":"manySeatsAvailable"}]}]}]}"#,
                )
                .unwrap(),
            )
            .unwrap();
            let d = time::parse_date("2026-12-10").unwrap();
            assert_eq!(f.at(11, d, 2509, 8507000, 8 * 3600), Some((2, 2)));
            assert_eq!(f.at(11, d, 2509, 8507000, 8 * 3600 + 60), Some((2, 2)));
            assert_eq!(f.at(11, d, 2509, 8503000, 8 * 3600), None);
            assert_eq!(f.at(33, d, 2509, 8507000, 8 * 3600), None);
            assert_eq!(f.at(11, d, 2509, 8503000, DAY + 600), Some((0, 1)));
            assert_eq!(f.at(11, d - 1, 466, 8509411, DAY + 7 * 3600 + 49 * 60), Some((1, 3)));
            assert_eq!(f.at(11, d - 1, 466, 8100003, 21 * 3600 + 40 * 60), None);
            assert_eq!(f.days, Some((d, d)));
        }
    }
}

// ------------------------------------------------------------------ vehicle motion physics

pub mod motion {
    use kante_core::Mode;

    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct Motion {
        pub accel: f32,
        pub brake: f32,
        pub cruise: f32,
        pub vmax: f32,
        pub dwell: i64,
    }

    pub const BORROW_S: i64 = 60;

    pub fn of(mode: Option<Mode>, category: &str) -> Option<Motion> {
        let long = matches!(category, "IC" | "ICE" | "ICN" | "IR" | "IRE" | "EC" | "EN" | "NJ" | "TGV" | "RJ" | "RJX" | "PE" | "EXT");
        let m = |accel, brake, cruise, vmax, dwell| Motion { accel, brake, cruise, vmax, dwell };
        Some(match mode? {
            Mode::Tram => m(1.2, 1.2, 9.0, 19.5, 15),
            Mode::Bus | Mode::OnDemand => m(1.0, 1.1, 9.0, 22.0, 12),
            Mode::Rail if long => m(0.5, 0.6, 30.0, 55.0, 45),
            Mode::Rail => m(0.9, 0.8, 18.0, 44.0, 25),
            Mode::Metro => m(1.1, 1.1, 12.0, 22.0, 20),
            Mode::RackRail => m(0.5, 0.5, 7.0, 20.0, 25),
            Mode::Funicular | Mode::Cableway => m(0.5, 0.5, 5.0, 12.0, 20),
            Mode::Boat => m(0.2, 0.3, 7.0, 15.0, 45),
            Mode::Lift | Mode::Other => return None,
        })
    }

    impl Motion {
        fn c(&self) -> f32 {
            0.5 / self.accel + 0.5 / self.brake
        }

        pub fn cruise(&self, len: f32, t: f32) -> Option<f32> {
            if len <= 0.0 || t <= 0.0 {
                return None;
            }
            let c = self.c();
            let disc = t * t - 4.0 * c * len;
            (disc >= -0.01).then(|| (t - disc.max(0.0).sqrt()) / (2.0 * c))
        }

        pub fn profile(&self, len: f32, t: f32) -> Option<[f32; 3]> {
            if len <= 0.0 || t <= 0.0 {
                return None;
            }
            match self.cruise(len, t) {
                Some(v) if v > 0.0 && v <= self.vmax => Some([self.accel, self.brake, v]),
                _ => {
                    let v = len / (0.75 * t);
                    let a = v / (0.25 * t);
                    Some([a, a, v])
                }
            }
        }

        fn least(&self, len: f32) -> i64 {
            (len / (0.75 * self.vmax)).ceil() as i64
        }

        fn unhurried(&self, len: f32) -> i64 {
            let (v, c) = (0.5 * self.cruise, self.c());
            (if len >= v * v * c { len / v + v * c } else { 2.0 * (len * c).sqrt() }).ceil() as i64
        }
    }

    pub fn share_at(accel: f32, brake: f32, v: f32, len: f32, t: f32, tau: f32) -> f32 {
        if len <= 0.0 || t <= 0.0 {
            return 1.0;
        }
        let (t1, t3) = (v / accel, v / brake);
        let d = if tau < t1 {
            0.5 * accel * tau * tau
        } else if tau < t - t3 {
            0.5 * v * t1 + v * (tau - t1)
        } else {
            len - 0.5 * brake * (t - tau).powi(2)
        };
        (d / len).clamp(0.0, 1.0)
    }

    pub fn fit(
        served: &mut [(usize, i64, i64)],
        m: &Motion,
        from: i64,
        until: i64,
        mut len: impl FnMut(usize) -> Option<f32>,
        fixed_dep: impl Fn(usize) -> bool,
        fixed_arr: impl Fn(usize) -> bool,
    ) {
        let n = served.len();
        if n < 2 {
            return;
        }
        let lens: Vec<Option<f32>> = (0..n - 1).map(|k| (served[k + 1].1 >= from && served[k].2 <= until).then(|| len(k)).flatten()).collect();
        for k in 0..n - 1 {
            let Some(l) = lens[k] else { continue };
            let mut deficit = m.least(l) - (served[k + 1].1 - served[k].2);
            if deficit <= 0 {
                continue;
            }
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
            if lens[k - 1].is_none() && lens[k].is_none() {
                continue;
            }
            let short = m.dwell - (served[k].2 - served[k].1);
            if short <= 0 {
                continue;
            }
            let ra = if fixed_arr(k) { 0 } else { room(served, k - 1) };
            let rd = if fixed_dep(k) { 0 } else { room(served, k) };
            let x = ra.min((short + 1) / 2);
            let y = rd.min(short - x);
            let x = x + (ra - x).min(short - x - y);
            served[k].1 -= x;
            served[k].2 += y;
        }
        for k in 0..n - 1 {
            let Some(l) = lens[k] else { continue };
            if !fixed_dep(k) {
                let spare = served[k + 1].1 - served[k].2 - m.unhurried(l);
                if spare > 5 {
                    served[k].2 += spare;
                }
            }
        }
        for k in 1..n {
            let least = lens[k - 1].map_or(0, |l| m.least(l));
            if !fixed_arr(k) && served[k].1 < served[k - 1].2 + least {
                served[k].1 = served[k - 1].2 + least;
            }
            if !fixed_dep(k) && served[k].2 < served[k].1 {
                served[k].2 = served[k].1;
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn profile_and_fit_preserve_physics() {
            let m = of(Some(Mode::Tram), "T").unwrap();
            let [a, b, v] = m.profile(500.0, 60.0).unwrap();
            assert_eq!((a, b), (1.2, 1.2));
            assert!((share_at(a, b, v, 500.0, 60.0, 5.0) * 500.0 - 15.0).abs() < 0.1);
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
            let [_, _, v] = m.profile(500.0, 41.0).unwrap();
            assert!(v <= m.vmax + 1e-3);

            let mut s = vec![(0, 0, 0), (1, 120, 120), (2, 240, 240)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(400.0), |_| false, |_| false);
            assert!(s[1].2 - s[1].1 >= m.dwell && s[1].1 < 120 && s[1].2 > 120);

            let mut s = vec![(0, 0, 0), (1, 120, 120), (2, 240, 240)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(400.0), |_| false, |k| k == 1);
            assert!(s[1].1 == 120 && s[1].2 - s[1].1 >= m.dwell);

            let mut s = vec![(0, 0, 0), (1, 52, 52), (2, 104, 104)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(760.0), |_| false, |_| false);
            assert!(s[1].1 >= 51 && s[1].2 <= 53 && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2));

            let mut s = vec![(0, 0, 60), (1, 60, 60), (2, 180, 180)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(300.0), |_| false, |_| false);
            assert!(s[1].1 - s[0].2 >= m.least(300.0) && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2));

            let mut s = vec![(0, 0, 60), (1, 60, 60), (2, 180, 180)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(300.0), |k| k == 0, |_| false);
            assert!(s[0].2 == 60 && s[1].1 - s[0].2 >= m.least(300.0));

            let mut s = vec![(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0), (4, 300, 300)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(450.0), |_| false, |_| false);
            assert!(s.windows(2).all(|w| w[1].1 - w[0].2 >= m.least(450.0)) && s.iter().all(|x| x.1 <= x.2));

            let mut s = vec![(0, 0, 0), (1, 300, 300)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(300.0), |_| false, |_| false);
            let t = (s[1].1 - s[0].2) as f32;
            assert!(t < 100.0 && s[1].1 == 300 && 300.0 / t > 0.4 * m.cruise);

            let mut s = vec![(0, 0, 0), (1, 300, 300)];
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(300.0), |k| k == 0, |_| false);
            assert_eq!(s[0].2, 0);
        }
    }
}

// ------------------------------------------------------------------ camera vehicle identification

pub mod identify {
    use crate::liveapi::{self, DueQuery, Run};
    use crate::state::App;
    use crate::{pb, wire};
    use kante_core::geo::{BBox, LatLon};
    use kante_core::*;
    use std::collections::HashMap;

    pub const MATCH_MIN: f32 = 0.6;
    pub const MATCH_MARGIN: f32 = 0.15;
    pub const TEXT_AGAINST: f32 = 0.45;

    pub struct IdentifyQuery {
        pub pos: LatLon,
        pub t: i64,
        pub line: String,
        pub headsign: String,
        pub bearing: Option<f32>,
        pub radius: f32,
        pub stops: Option<Vec<StopIdx>>,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum LineEvidence {
        Exact,
        Confusable,
        Unseen,
        Contradicted,
    }

    fn alnum(s: &str) -> String {
        s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
    }

    fn confusion_key(s: &str) -> String {
        alnum(s)
            .chars()
            .map(|c| match c {
                'o' => '0',
                'i' | 'l' => '1',
                's' => '5',
                'b' => '8',
                'z' => '2',
                'g' => '6',
                c => c,
            })
            .collect()
    }

    pub fn line_evidence(read: &str, name: &str, category: &str) -> LineEvidence {
        let r = alnum(read);
        if r.is_empty() {
            return LineEvidence::Unseen;
        }
        let forms = [alnum(name), alnum(&format!("{category}{name}"))];
        if forms.iter().any(|f| !f.is_empty() && *f == r)
            || (r.chars().all(|c| c.is_ascii_digit()) && forms.iter().any(|f| f.trim_start_matches(|c: char| c.is_alphabetic()) == r))
        {
            return LineEvidence::Exact;
        }
        let rk = confusion_key(read);
        if forms.iter().any(|f| !f.is_empty() && confusion_key(f) == rk) {
            return LineEvidence::Confusable;
        }
        LineEvidence::Contradicted
    }

    fn fold(w: &str) -> String {
        w.to_lowercase()
            .chars()
            .map(|c| match c {
                'ä' | 'à' | 'â' | 'á' => 'a',
                'ö' | 'ô' | 'ó' | '0' => 'o',
                'ü' | 'ù' | 'û' | 'ú' => 'u',
                'é' | 'è' | 'ê' | 'ë' => 'e',
                'ï' | 'î' | 'í' | '1' => 'i',
                'ç' => 'c',
                '5' => 's',
                '8' => 'b',
                c => c,
            })
            .collect()
    }

    fn words(s: &str) -> Vec<String> {
        s.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(fold).collect()
    }

    fn similar(a: &str, b: &str) -> f32 {
        let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
        if a.is_empty() || b.is_empty() {
            return 0.0;
        }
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
        if r.is_empty() || n.is_empty() {
            return 0.0;
        }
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
    pub struct Evidence {
        pub line: LineEvidence,
        pub text: Option<f32>,
        pub distance_m: f32,
        pub time_off_s: i64,
        pub bearing_diff: Option<f32>,
    }

    impl Evidence {
        pub fn score(&self, radius: f32) -> Option<f32> {
            if self.line == LineEvidence::Contradicted || self.bearing_diff.is_some_and(|d| d > 120.0) {
                return None;
            }
            let text_against = self.text.is_some_and(|t| t < TEXT_AGAINST);
            let line = match self.line {
                LineEvidence::Exact => 1.0,
                LineEvidence::Confusable => 0.75,
                _ => 0.35,
            };
            let text = self.text.map(|t| ((t - 0.3) / 0.6).clamp(0.0, 1.0)).unwrap_or(0.35);
            let place = (-(self.distance_m / radius.max(50.0))).exp() * (-(self.time_off_s.abs() as f32) / 120.0).exp();
            let bearing = self.bearing_diff.map(|d| 1.0 - (d / 120.0).clamp(0.0, 1.0)).unwrap_or(0.5);
            let s = 0.35 * line + 0.3 * text + 0.25 * place + 0.1 * bearing;
            Some(if text_against { s.min(MATCH_MIN - 0.05) } else { s })
        }
    }

    pub fn admit_moving(d: f32, radius: f32, quay_named: bool) -> bool {
        !quay_named && d <= radius
    }

    struct Cand {
        trip_id: String,
        service_date: String,
        line: Option<pb::Line>,
        headsign: String,
        seq: u32,
        quay_id: Option<String>,
        ev: Evidence,
        live_info: Option<pb::LiveInfo>,
        extra: bool,
        cancelled: bool,
    }

    fn text_of(read: &str, headsign: &str, vias: &[String]) -> Option<f32> {
        (!words(read).is_empty()).then(|| std::iter::once(headsign).chain(vias.iter().map(String::as_str)).map(|n| text_fit(read, n)).fold(0.0f32, f32::max))
    }

    fn run_of(app: &App, live: Option<&dyn LiveView>, trip_id: &str, date: &str) -> Option<Run> {
        let date = time::parse_date(date)?;
        if trip_id.starts_with("extra:") {
            return live.and_then(|l| l.extra(trip_id)).map(Run::of_extra);
        }
        let trip = app.router.find_trip(trip_id)?;
        Some(Run::of_trip(app, trip, date, live.and_then(|l| l.trip(date, trip))))
    }

    pub fn identify(app: &App, q: &IdentifyQuery) -> pb::IdentifyResponse {
        let tt = &app.tt;
        let live_arc = app.live_view();
        let live = live_arc.as_deref();
        let mut cands: HashMap<(String, String), Cand> = HashMap::new();
        let mut keep = |c: Cand| {
            let key = (c.trip_id.clone(), c.service_date.clone());
            if cands.get(&key).is_none_or(|o| c.ev.score(q.radius).unwrap_or(-1.0) > o.ev.score(q.radius).unwrap_or(-1.0)) {
                cands.insert(key, c);
            }
        };

        let stops = q.stops.clone().unwrap_or_else(|| {
            let mut v = Vec::new();
            app.stop_grid.around(q.pos, q.radius, |s| {
                if tt.stops[s as usize].pos.dist_m(&q.pos) <= q.radius {
                    v.push(s);
                }
            });
            v
        });
        if !stops.is_empty() {
            let due = liveapi::due_in(app, live, &DueQuery { stops, t: q.t, before: 180, after: 300, limit: 200, to: None });
            for d in due.due {
                let quay = app.stop_ids.get(&d.quay_id).map(|&s| tt.stops[s as usize].pos);
                let at = d.arr.or(d.dep).map(i64::from).unwrap_or(q.t);
                let gone = d.dep.map(i64::from).unwrap_or(at);
                let time_off_s = if q.t < at { at - q.t } else if q.t > gone { q.t - gone } else { 0 };
                let travel = match d.state() {
                    pb::DueState::Approaching => d.approach_bearing.or(d.depart_bearing),
                    _ => d.depart_bearing.or(d.approach_bearing),
                };
                let (lname, lcat) = d.line.as_ref().map_or(("", ""), |l| (l.name.as_str(), l.category.as_str()));
                let ev = Evidence {
                    line: line_evidence(&q.line, lname, lcat),
                    text: text_of(&q.headsign, &d.headsign, &d.vias),
                    distance_m: quay.map(|p| p.dist_m(&q.pos)).unwrap_or(q.radius),
                    time_off_s,
                    bearing_diff: q.bearing.zip(travel).map(|(a, b)| angle_diff(a, b)),
                };
                keep(Cand { trip_id: d.trip_id, service_date: d.service_date, line: d.line, headsign: d.headsign, seq: d.seq, quay_id: Some(d.quay_id), ev, live_info: d.live_info, extra: d.extra, cancelled: d.cancelled });
            }
        }

        let moving = if q.stops.is_some() { Vec::new() } else { liveapi::vehicles_in(app, live, &BBox::around(q.pos, q.radius), q.t).vehicles };
        for x in moving {
            let (Some(from), Some(to)) = (x.from, x.to) else { continue };
            let (a, b) = (from.lat_lon(), to.lat_lon());
            let here = x.point.map_or_else(|| a.lerp(&b, x.frac), pb::Coord::lat_lon);
            let d = here.dist_m(&q.pos);
            if !admit_moving(d, q.radius, q.stops.is_some()) {
                continue;
            }
            let travel = x.heading.or_else(|| (a.dist_m(&b) > 5.0).then(|| a.bearing_deg(&b)));
            let vias = run_of(app, live, &x.trip_id, &x.service_date)
                .filter(|r| !r.calls.is_empty())
                .map(|r| {
                    let next = x.next_seq as usize;
                    let own = tt.stops[r.calls[next.min(r.calls.len() - 1)].stop as usize].station;
                    let mut out = vec![tt.stations[own as usize].name.clone()];
                    out.extend(r.calls[(next + 1).min(r.calls.len())..].iter().filter(|c| !c.skipped).take(4).map(|c| tt.stations[tt.stops[c.stop as usize].station as usize].name.clone()));
                    out.dedup();
                    out
                })
                .unwrap_or_default();
            let (lname, lcat) = x.line.as_ref().map_or(("", ""), |l| (l.name.as_str(), l.category.as_str()));
            let ev = Evidence {
                line: line_evidence(&q.line, lname, lcat),
                text: text_of(&q.headsign, &x.headsign, &vias),
                distance_m: d,
                time_off_s: 0,
                bearing_diff: q.bearing.zip(travel).map(|(a, b)| angle_diff(a, b)),
            };
            keep(Cand { trip_id: x.trip_id, service_date: x.service_date, line: x.line, headsign: x.headsign, seq: x.next_seq, quay_id: None, ev, live_info: x.live_info, extra: x.extra, cancelled: false });
        }

        let mut ranked: Vec<(f32, Cand)> = cands.into_values().filter(|c| !c.cancelled).filter_map(|c| c.ev.score(q.radius).map(|s| (s, c))).collect();
        ranked.sort_by(|a, b| b.0.total_cmp(&a.0));
        let best = ranked.first().map_or(0.0, |r| r.0);
        let second = ranked.get(1).map_or(0.0, |r| r.0);
        let result = if ranked.is_empty() || best < 0.4 {
            pb::IdentifyResult::None
        } else if best >= MATCH_MIN && best - second >= MATCH_MARGIN {
            pb::IdentifyResult::Match
        } else {
            pb::IdentifyResult::Ambiguous
        };
        let candidates = ranked
            .into_iter()
            .take(5)
            .map(|(score, c)| {
                let downstream = run_of(app, live, &c.trip_id, &c.service_date)
                    .map(|r| {
                        r.calls
                            .iter()
                            .enumerate()
                            .skip(c.seq as usize)
                            .filter(|(_, x)| !x.skipped)
                            .map(|(i, x)| pb::DownstreamStop {
                                seq: i as u32,
                                station: tt.stations[tt.stops[x.stop as usize].station as usize].name.clone(),
                                quay_id: tt.stops[x.stop as usize].gtfs_id.clone(),
                                arr: x.arr.map(wire::ts),
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                pb::IdentifyCandidate {
                    trip_id: c.trip_id,
                    service_date: c.service_date,
                    score: (score * 1000.0).round() / 1000.0,
                    line: c.line,
                    headsign: c.headsign,
                    seq: c.seq,
                    quay_id: c.quay_id,
                    downstream,
                    evidence: Some(pb::IdentifyEvidence {
                        line: (match c.ev.line {
                            LineEvidence::Exact => pb::LineEvidence::Exact,
                            LineEvidence::Confusable => pb::LineEvidence::Confusable,
                            LineEvidence::Unseen => pb::LineEvidence::Unseen,
                            LineEvidence::Contradicted => pb::LineEvidence::Unspecified,
                        }) as i32,
                        text: c.ev.text.map(|t| (t * 100.0).round() / 100.0),
                        distance_m: c.ev.distance_m.round() as u32,
                        time_off_s: wire::secs(c.ev.time_off_s),
                        bearing_diff: c.ev.bearing_diff.map(f32::round),
                    }),
                    live_info: c.live_info,
                    extra: c.extra,
                }
            })
            .collect();
        pb::IdentifyResponse {
            t: wire::ts(q.t),
            result: result as i32,
            confidence: (result == pb::IdentifyResult::Match).then(|| (best * 1000.0).round() / 1000.0),
            candidates,
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn identify_evidence_and_scoring() {
            for (read, name, cat, exp) in [
                ("10", "10", "T", LineEvidence::Exact),
                ("S1", "S1", "S", LineEvidence::Exact),
                ("S 1", "S1", "S", LineEvidence::Exact),
                ("1", "S1", "S", LineEvidence::Exact),
                ("IC 8", "IC8", "IC", LineEvidence::Exact),
                ("1O", "10", "T", LineEvidence::Confusable),
                ("", "10", "T", LineEvidence::Unseen),
                ("12", "10", "T", LineEvidence::Contradicted),
                ("10", "S10", "S", LineEvidence::Exact),
                ("1", "10", "T", LineEvidence::Contradicted),
            ] {
                assert_eq!(line_evidence(read, name, cat), exp, "{read}/{name}");
            }
            assert!(text_fit("Ostermundigen Rüti", "Ostermundigen, Rüti") > 0.95);
            assert!(text_fit("Ostermundigen Rut1", "Ostermundigen, Rüti") > 0.75);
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

    #[test]
    fn meta_tells_a_dropped_feed_and_no_feed_means_no_live_view() {
        let mut feeds = Feeds {
            siri: FeedState { enabled: true, ok_at: Some(1_795_260_000), journeys: 13_000, ..Default::default() },
            ..Default::default()
        };
        let m = meta_of(&feeds, Some(1_795_260_000), Some(13_000), Some(0));
        assert_eq!((m.source(), m.error.as_deref()), (pb::LiveSource::SiriEt, None));
        feeds.siri.expired = true;
        feeds.siri.journeys = 0;
        let m = meta_of(&feeds, None, None, None);
        assert_eq!(m.source(), pb::LiveSource::Unspecified);
        assert!(m.error.as_deref().unwrap().contains("dropped") && m.updated_at.is_none());
        let f = &m.feeds[0];
        assert_eq!((f.journeys, f.matched, f.polled_at), (None, None, Some(1_795_260_000)));
        assert!(f.error.is_some());

        assert!(live_view_of(LiveSnapshotBuilder::new().build()).is_none());
        let mut b = LiveSnapshotBuilder::new();
        b.feed(FeedMeta { timestamp: 1_795_262_000, journeys: 0, source: "siri-et", feed_version: String::new() });
        assert_eq!(live_view_of(b.build()).unwrap().1, 1_795_262_000);
    }
}
