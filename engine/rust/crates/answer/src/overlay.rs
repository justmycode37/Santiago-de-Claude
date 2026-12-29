//! What is known right now, for a browser that has the timetable itself: the server's merged live data as one file, and
//! the forecast and learned times that go with it.

use crate::occupancy::Forecast;
use crate::{pb, App};
use kante_core::{time::Date, *};
use prost::Message;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// `trips`: `Timetable::trips_fingerprint`, as the rides are given by their number.
#[derive(Default, Serialize, Deserialize)]
pub struct Overlay {
    pub trips: u64,
    pub view: Option<View>,
    pub meta: Vec<u8>,
    pub siri_at: Option<i64>,
    pub gtfs_at: Option<i64>,
    /// The days there is a forecast for, and which forecast and learned times those are.
    pub occupancy: Option<(Date, Date, u64)>,
    pub profiles: Option<u64>,
}

#[derive(Default, Serialize, Deserialize)]
pub struct View {
    rides: Vec<(Date, TripIdx, TripLive)>,
    extras: Vec<ExtraTrip>,
    max_delay: time::Secs,
    #[serde(skip)]
    at: FxHashMap<(Date, TripIdx), u32>,
    #[serde(skip)]
    bounds: DelayIndex,
    #[serde(skip)]
    derived: DerivedSlot,
}

impl View {
    fn of(live: &dyn LiveView) -> View {
        let mut rides = Vec::new();
        live.for_each_trip(&mut |d, t, l| rides.push((d, t, l.clone())));
        rides.sort_unstable_by_key(|r| (r.0, r.1));
        View { rides, extras: live.extras().to_vec(), max_delay: live.max_delay(), ..Default::default() }
    }
    fn indexed(mut self, tt: &Timetable) -> View {
        self.at = self.rides.iter().enumerate().map(|(i, r)| ((r.0, r.1), i as u32)).collect();
        self.bounds = DelayIndex::build(Some(tt), self.rides.iter().map(|r| (r.0, r.1, &r.2)));
        self
    }
}
impl LiveView for View {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.at.get(&(date, trip)).map(|&i| &self.rides[i as usize].2)
    }
    fn max_delay(&self) -> time::Secs {
        self.max_delay
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        self.bounds.get(date)
    }
    fn extras(&self) -> &[ExtraTrip] {
        &self.extras
    }
    fn extra(&self, id: &str) -> Option<&ExtraTrip> {
        self.extras.iter().find(|x| x.id == id)
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        for (d, t, l) in &self.rides {
            f(*d, *t, l);
        }
        true
    }
    fn derived(&self) -> Option<&DerivedSlot> {
        Some(&self.derived)
    }
}

impl Overlay {
    pub fn of(app: &App, trips: u64) -> Overlay {
        let live = app.live.read();
        Overlay {
            trips,
            view: live.view.as_deref().map(View::of),
            meta: live.meta.encode_to_vec(),
            siri_at: live.siri_at,
            gtfs_at: live.gtfs_at,
            occupancy: None,
            profiles: None,
        }
    }
    /// What the app then knows is what the server knew. The caller has compared `trips`.
    pub fn apply(self, app: &App) {
        let view = self.view.map(|v| Arc::new(v.indexed(&app.tt)) as Arc<dyn LiveView>);
        let mut live = app.live.write();
        live.meta = pb::RealtimeMeta::decode(&self.meta[..]).unwrap_or_default();
        (live.view, live.siri_at, live.gtfs_at) = (view, self.siri_at, self.gtfs_at);
    }
}

impl Forecast {
    /// The trains of one day.
    pub fn day(&self, date: Date) -> Forecast {
        let mut out = Forecast { days: Some((date, date)), ..Default::default() };
        let mut keys: Vec<_> = self.trains.keys().filter(|k| k.1 == date).copied().collect();
        keys.sort_unstable();
        for k in keys {
            let (off, len) = self.trains[&k];
            out.trains.insert(k, (out.calls.len() as u32, len));
            out.calls.extend_from_slice(&self.calls[off as usize..(off + len) as usize]);
        }
        out
    }
    pub fn add(&mut self, day: Forecast) {
        let from = self.calls.len() as u32;
        self.trains.extend(day.trains.into_iter().map(|(k, (off, len))| (k, (off + from, len))));
        self.calls.extend(day.calls);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::file;
    use crate::occupancy::Call;
    use kante_core::geo::LatLon;

    fn tiny_timetable() -> Timetable {
        let pos = LatLon::from_deg(46.9488, 7.4391);
        let stop = |id: &str| Stop {
            gtfs_id: id.into(),
            sloid: String::new(),
            station: 0,
            pos,
            label: id.into(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: 0,
            access: QuayAccess::Unknown,
            modes: Mode::Rail.bit(),
        };
        let mut tt = Timetable {
            feed_version: "test-v1".into(),
            start_date: 20_000,
            n_days: 7,
            agencies: vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }],
            lines: vec![Line {
                gtfs_route_id: "r1".into(),
                name: "IC1".into(),
                category: "IC".into(),
                mode: Mode::Rail,
                route_type: 100,
                agency: 0,
            }],
            stations: vec![Station {
                gtfs_id: "8507000".into(),
                name: "Bern".into(),
                pos,
                didok: 8507000,
                stops: vec![0, 1],
                weight: 1,
                modes: Mode::Rail.bit(),
            }],
            stops: vec![stop("s0"), stop("s1")],
            patterns: vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }],
            pattern_stops: vec![0, 1].into(),
            pattern_flags: vec![0, 0].into(),
            trips: vec![Trip {
                pattern: 0,
                service: 0,
                headsign: 0,
                short_name: 1,
                gtfs_id: 2,
                sjyid: 0,
                headway_s: 0,
                flags: 0,
                pad: 0,
            }]
            .into(),
            strings: ["Zurich", "701", "t0"].into_iter().collect(),
            service_words: 1,
            service_bits: vec![0b1111_1111].into(),
            stop_pattern_off: vec![0, 1, 2].into(),
            stop_patterns: vec![(0, 0), (0, 1)],
            ..Default::default()
        };
        tt.set_times(&[36_000, 36_000, 37_800, 37_800]);
        tt
    }

    struct StubLive {
        rides: Vec<(Date, TripIdx, TripLive)>,
        extras: Vec<ExtraTrip>,
        max_delay: time::Secs,
    }
    impl LiveView for StubLive {
        fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
            self.rides.iter().find(|r| r.0 == date && r.1 == trip).map(|r| &r.2)
        }
        fn max_delay(&self) -> time::Secs {
            self.max_delay
        }
        fn extras(&self) -> &[ExtraTrip] {
            &self.extras
        }
        fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
            for (d, t, l) in &self.rides {
                f(*d, *t, l);
            }
            true
        }
    }

    #[test]
    fn overlay_round_trips_and_applies_live_view_and_meta() {
        let tt = tiny_timetable();
        let fp = tt.trips_fingerprint();
        let src = App::bare(tt.clone());

        let mut live_a = TripLive::from_delays(&[60, 180], &[120, 240]).with_skipped(&[false, true]).with_quay(0, 1);
        live_a.updated_at = 1_700_000_123;
        live_a.first_live = 0;
        live_a.sources = SOURCE_SIRI_ET;

        let mut live_b = TripLive::uniform(2, -30);
        live_b.cancelled = true;

        let extra = ExtraTrip {
            id: "ext-1".into(),
            date: 20_000,
            line: "IC1".into(),
            mode: Some(Mode::Rail),
            headsign: "Basel".into(),
            cancelled: false,
            calls: vec![ExtraCall {
                station: 0,
                stop: 0,
                platform: "7".into(),
                aimed_arr: None,
                aimed_dep: Some(1_700_000_000),
                arr: None,
                dep: Some(1_700_000_060),
                skipped: false,
            }],
            observed_pos: 0,
            observed_kind: OBSERVED_DEP,
            updated_at: 1_700_000_123,
            inaccurate: false,
            congestion: true,
        };

        {
            let mut live = src.live.write();
            // Intentionally unsorted to verify `View::of` sorts by `(Date, TripIdx)`.
            live.view = Some(Arc::new(StubLive {
                rides: vec![(20_001, 0, live_b.clone()), (20_000, 0, live_a.clone())],
                extras: vec![extra.clone()],
                max_delay: 240,
            }));
            live.meta = pb::RealtimeMeta {
                enabled: true,
                source: pb::LiveSource::SiriEt as i32,
                updated_at: Some(1_700_000_123),
                trips: Some(2),
                extras: Some(1),
                ..Default::default()
            };
            live.siri_at = Some(1_700_000_100);
            live.gtfs_at = Some(1_700_000_110);
        }

        let mut overlay = Overlay::of(&src, fp);
        assert_eq!((overlay.trips, overlay.occupancy, overlay.profiles), (fp, None, None));
        overlay.occupancy = Some((20_000, 20_002, 0x99));
        overlay.profiles = Some(0x55);

        let bytes = file::write_one(0, &overlay).unwrap();
        let decoded: Overlay = file::read_one(&bytes, 0).unwrap();
        assert_eq!(decoded.trips, fp);
        assert_eq!(decoded.siri_at, Some(1_700_000_100));
        assert_eq!(decoded.gtfs_at, Some(1_700_000_110));
        assert_eq!(decoded.occupancy, Some((20_000, 20_002, 0x99)));
        assert_eq!(decoded.profiles, Some(0x55));

        let dst = App::bare(tt);
        decoded.apply(&dst);

        let live = dst.live.read();
        assert_eq!((live.siri_at, live.gtfs_at), (Some(1_700_000_100), Some(1_700_000_110)));
        assert!(live.meta.enabled && live.meta.trips == Some(2) && live.meta.extras == Some(1));
        let view = live.view.as_ref().expect("applied view");
        assert_eq!(view.max_delay(), 240);
        assert!(view.derived().is_some());

        let got_a = view.trip(20_000, 0).expect("day 20_000 ride");
        assert_eq!((got_a.arr_delay_at(0), got_a.dep_delay_at(1)), (60, 240));
        assert!(got_a.is_stop_skipped(1) && got_a.quay_at(0) == 1 && got_a.sources == SOURCE_SIRI_ET);
        let got_b = view.trip(20_001, 0).expect("day 20_001 ride");
        assert!(got_b.cancelled && got_b.dep_delay_at(0) == -30);
        assert!(view.trip(20_002, 0).is_none());

        let mut visited = Vec::new();
        assert!(view.for_each_trip(&mut |d, t, _| visited.push((d, t))));
        assert_eq!(visited, vec![(20_000, 0), (20_001, 0)]);

        assert_eq!(view.extras().len(), 1);
        let got_ext = view.extra("ext-1").expect("extra trip");
        assert_eq!((got_ext.line.as_str(), got_ext.congestion, got_ext.calls.len()), ("IC1", true, 1));
        assert!(view.extra("missing").is_none());

        let bounds = view.delay_bounds(20_000);
        assert_eq!(bounds.pattern(0), Some(240));
        assert_eq!(bounds.stop(0), Some(120));
        assert_eq!(bounds.stop(1), Some(240));
        assert!(!view.delay_bounds(20_002).any());
        drop(live);

        // Applying an overlay with no view clears the existing live view.
        Overlay { trips: fp, ..Default::default() }.apply(&dst);
        assert!(dst.live_view().is_none());
    }

    #[test]
    fn forecast_day_split_serialize_and_merge_round_trip() {
        let mut full = Forecast { days: Some((20_000, 20_001)), version: 7, ..Default::default() };
        full.calls.extend([
            Call { uic: 8507000, secs: 28_800, first: 1, second: 2 },
            Call { uic: 8503000, secs: 32_400, first: 2, second: 3 },
            Call { uic: 8507000, secs: 36_000, first: 3, second: 1 },
        ]);
        full.trains.insert((11, 20_000, 701), (0, 2));
        full.trains.insert((11, 20_001, 701), (2, 1));

        let d0_bytes = file::write_one(0, &full.day(20_000)).unwrap();
        let d1_bytes = file::write_one(0, &full.day(20_001)).unwrap();
        let d0: Forecast = file::read_one(&d0_bytes, 0).unwrap();
        let d1: Forecast = file::read_one(&d1_bytes, 0).unwrap();

        assert_eq!(d0.days, Some((20_000, 20_000)));
        assert_eq!((d0.trains.len(), d0.calls.len(), d0.version), (1, 2, 0));
        assert_eq!(d0.at(11, 20_000, 701, 8503000, 32_400), Some((2, 3)));
        assert_eq!(d0.at(11, 20_001, 701, 8507000, 36_000), None);

        assert_eq!(d1.days, Some((20_001, 20_001)));
        assert_eq!((d1.trains.len(), d1.calls.len()), (1, 1));

        let mut merged = Forecast::default();
        merged.add(d0);
        merged.add(d1);
        assert_eq!((merged.trains.len(), merged.calls.len()), (2, 3));
        assert_eq!(merged.at(11, 20_000, 701, 8507000, 28_800), Some((1, 2)));
        assert_eq!(merged.at(11, 20_000, 701, 8503000, 32_400), Some((2, 3)));
        assert_eq!(merged.at(11, 20_001, 701, 8507000, 36_000), Some((3, 1)));
    }
}
