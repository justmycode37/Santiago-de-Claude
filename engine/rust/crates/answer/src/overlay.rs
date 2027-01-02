//! What is known right now, for a browser that has the timetable itself: the server's merged live data as one file, and
//! the forecast and learned times that go with it.

use crate::occupancy::{Call, Forecast};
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

/// Separate columns let gzip share stopping patterns across trains. Times are
/// deltas within a train, so departures an hour apart share the same bytes.
#[derive(Default, Serialize, Deserialize)]
pub struct Day {
    trains: Vec<(u32, u32, u32)>,
    stations: Vec<u32>,
    times: Vec<i32>,
    levels: Vec<[u8; 2]>,
}

impl Forecast {
    pub fn compact_day(&self, date: Date) -> Day {
        let mut out = Day::default();
        let mut keys: Vec<_> = self.trains.keys().filter(|k| k.1 == date).copied().collect();
        keys.sort_unstable();
        for k in keys {
            let (off, len) = self.trains[&k];
            out.trains.push((k.0, k.2, len));
            let mut last = 0;
            for c in &self.calls[off as usize..(off + len) as usize] {
                out.stations.push(c.uic);
                out.times.push(c.secs - last);
                out.levels.push([c.first, c.second]);
                last = c.secs;
            }
        }
        out
    }
    pub fn add_day(&mut self, date: Date, day: Day) -> anyhow::Result<()> {
        let n = day.stations.len();
        anyhow::ensure!(
            n == day.times.len()
                && n == day.levels.len()
                && day.trains.iter().map(|k| u64::from(k.2)).sum::<u64>() == n as u64,
            "inconsistent occupancy columns"
        );
        let mut at = 0;
        for (operator, number, len) in day.trains {
            self.trains.insert((operator, date, number), (self.calls.len() as u32, len));
            let mut secs: i32 = 0;
            for _ in 0..len {
                secs = secs.wrapping_add(day.times[at]);
                let [first, second] = day.levels[at];
                self.calls.push(Call { uic: day.stations[at], secs, first, second });
                at += 1;
            }
        }
        Ok(())
    }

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

#[test]
fn occupancy_columns_round_trip_and_reject_bad_lengths() -> anyhow::Result<()> {
    let mut f = Forecast::default();
    for day in [10, 11] {
        for number in 1..=3 {
            f.trains.insert((7, day, number), (f.calls.len() as u32, 2));
            for uic in [42, 60] {
                f.calls.push(Call { uic, secs: 86000 + uic as i32 * 10, first: number as u8, second: 2 });
            }
        }
    }
    let mut out = Forecast::default();
    for day in [11, 10] {
        let bytes = crate::file::write_one(0, &f.compact_day(day))?;
        out.add_day(day, crate::file::read_one(&bytes, 0)?)?;
    }
    assert_eq!(out.calls.len(), f.calls.len());
    assert_eq!(out.at(7, 10, 3, 60, 86600), Some((3, 2)));
    assert_eq!(out.at(7, 11, 1, 42, 86420), Some((1, 2)));
    let mut bad = f.compact_day(11);
    bad.times.pop();
    assert!(out.add_day(11, bad).is_err());
    Ok(())
}
