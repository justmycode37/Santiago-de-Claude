//! What is known right now, for a browser that has the timetable itself: the server's merged live data as one file, and
//! the forecast and learned times that go with it.

use crate::file::{InV4, OutV4};
use crate::occupancy::{CompactCall, CompactDay, Forecast};
use crate::{pb, App};
use anyhow::Result;
use kante_core::{time::Date, *};
use prost::Message;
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
    /// Format-4 only: `(min_secs, max_secs)` of occupancy calls across all days.
    #[serde(skip)]
    pub occupancy_secs: Option<(time::Secs, time::Secs)>,
}

#[derive(Default, Serialize, Deserialize)]
pub struct View {
    rides: Vec<(Date, TripIdx, TripLive)>,
    extras: Vec<ExtraTrip>,
    max_delay: time::Secs,
    #[serde(skip)]
    date_ranges: Vec<(Date, u32, u32)>,
    #[serde(skip)]
    trip_ids: Vec<TripIdx>,
    #[serde(skip)]
    has_trip: Vec<u64>,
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
        if !self.rides.is_sorted_by_key(|r| (r.0, r.1)) {
            self.rides.sort_unstable_by_key(|r| (r.0, r.1));
        }
        self.trip_ids = self.rides.iter().map(|r| r.1).collect();
        let mut has_trip = vec![0u64; tt.trips.len().div_ceil(64)];
        for &(_, t, _) in &self.rides {
            if ((t as usize) >> 6) < has_trip.len() {
                has_trip[(t as usize) >> 6] |= 1u64 << (t & 63);
            }
        }
        self.has_trip = has_trip;
        self.date_ranges.clear();
        let mut i = 0usize;
        while i < self.rides.len() {
            let d = self.rides[i].0;
            let start = i as u32;
            while i < self.rides.len() && self.rides[i].0 == d {
                i += 1;
            }
            self.date_ranges.push((d, start, i as u32));
        }
        self.bounds = DelayIndex::build(Some(tt), self.rides.iter().map(|r| (r.0, r.1, &r.2)));
        self
    }
}
impl LiveView for View {
    #[inline]
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        let w = self.has_trip.get((trip as usize) >> 6).copied().unwrap_or(0);
        if (w >> (trip & 63)) & 1 == 0 {
            return None;
        }
        let &(_, start, end) = self.date_ranges.iter().find(|r| r.0 == date)?;
        let idx = self.trip_ids[start as usize..end as usize].binary_search(&trip).ok()?;
        Some(&self.rides[start as usize + idx].2)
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
            occupancy_secs: None,
        }
    }
    /// Compact format-4 wire encoding for `/live/v4/now`.
    pub fn write_v4(&self, w: &mut OutV4) -> Result<()> {
        w.put_u64_le(self.trips)?;
        w.put_u32(self.meta.len() as u32)?;
        w.put_bytes(&self.meta)?;
        let mut hflags = 0u8;
        if self.siri_at.is_some() {
            hflags |= 1;
        }
        if self.gtfs_at.is_some() {
            hflags |= 2;
        }
        if self.occupancy.is_some() {
            hflags |= 4;
        }
        if self.profiles.is_some() {
            hflags |= 8;
        }
        if self.occupancy_secs.is_some() {
            hflags |= 16;
        }
        if self.view.is_some() {
            hflags |= 32;
        }
        w.put_u8(hflags)?;
        if let Some(t) = self.siri_at {
            w.put_i64(t)?;
        }
        if let Some(t) = self.gtfs_at {
            w.put_i64(t)?;
        }
        if let Some((a, b, v)) = self.occupancy {
            w.put_i32(a)?;
            w.put_i32(b - a)?;
            w.put_u64_le(v)?;
        }
        if let Some(v) = self.profiles {
            w.put_u64_le(v)?;
        }
        if let Some((lo, hi)) = self.occupancy_secs {
            w.put_i32(lo)?;
            w.put_i32(hi)?;
        }
        let Some(view) = &self.view else { return Ok(()) };
        w.put_i32(view.max_delay)?;
        crate::file::put(w, &view.extras)?;
        // Group sorted rides by date.
        let mut dates: Vec<(Date, usize, usize)> = Vec::new();
        let mut i = 0;
        while i < view.rides.len() {
            let d = view.rides[i].0;
            let start = i;
            while i < view.rides.len() && view.rides[i].0 == d {
                i += 1;
            }
            dates.push((d, start, i));
        }
        w.put_u32(dates.len() as u32)?;
        let mut last_updated = 0i64;
        for (date, start, end) in dates {
            w.put_i32(date)?;
            w.put_u32((end - start) as u32)?;
            let mut last_trip = 0u32;
            for &(_, trip, ref l) in &view.rides[start..end] {
                w.put_u32(trip.wrapping_sub(last_trip))?;
                last_trip = trip;
                w.put_i64(l.updated_at.wrapping_sub(last_updated))?;
                last_updated = l.updated_at;
                let delays = l.raw_delays();
                let uniform = delays.is_empty() || delays.iter().all(|&x| x == delays[0]);
                let has_skipped = l.skipped_lo() != 0 || !l.skipped_hi().is_empty();
                let has_quay = !l.quay_changes().is_empty();
                let has_overflow = !l.delay_overflow().is_empty();
                let has_obs = l.observed_pos != -1 || l.first_live != -1 || l.observed_kind != 0;
                let flags = u8::from(l.cancelled)
                    | (u8::from(l.inaccurate) << 1)
                    | (u8::from(l.congestion) << 2)
                    | (u8::from(has_skipped) << 3)
                    | (u8::from(has_quay) << 4)
                    | (u8::from(uniform) << 5)
                    | (u8::from(has_obs) << 6)
                    | (u8::from(has_overflow) << 7);
                w.put_u8(flags)?;
                w.put_u8(l.sources | (l.observed_kind << 4))?;
                if has_obs {
                    w.put_i32(l.observed_pos as i32)?;
                    w.put_i32(l.first_live as i32)?;
                }
                w.put_u32(delays.len() as u32)?;
                if !delays.is_empty() {
                    if uniform {
                        w.put_i32(delays[0] as i32)?;
                    } else {
                        let mut prev = 0i32;
                        for &d in delays {
                            let v = d as i32;
                            w.put_i32(v - prev)?;
                            prev = v;
                        }
                    }
                }
                if has_skipped {
                    w.put_u64(l.skipped_lo())?;
                    let hi = l.skipped_hi();
                    w.put_u32(hi.len() as u32)?;
                    for &word in hi {
                        w.put_u64(word)?;
                    }
                }
                if has_quay {
                    let q = l.quay_changes();
                    w.put_u32(q.len() as u32)?;
                    for &(pos, stop) in q {
                        w.put_u32(pos as u32)?;
                        w.put_u32(stop)?;
                    }
                }
                if has_overflow {
                    let ov = l.delay_overflow();
                    w.put_u32(ov.len() as u32)?;
                    for &(slot, secs) in ov {
                        w.put_u32(slot)?;
                        w.put_i32(secs)?;
                    }
                }
            }
        }
        Ok(())
    }
    /// Decode format-4 `/live/v4/now`.
    pub fn read_v4(r: &mut InV4) -> Result<Overlay> {
        let trips = r.get_u64_le()?;
        let meta_len = r.get_u32()? as usize;
        let mut meta = vec![0u8; meta_len];
        r.get_bytes(&mut meta)?;
        let hflags = r.get_u8()?;
        let siri_at = (hflags & 1 != 0).then(|| r.get_i64()).transpose()?;
        let gtfs_at = (hflags & 2 != 0).then(|| r.get_i64()).transpose()?;
        let occupancy = if hflags & 4 != 0 {
            let a = r.get_i32()?;
            let d = r.get_i32()?;
            let v = r.get_u64_le()?;
            Some((a, a + d, v))
        } else {
            None
        };
        let profiles = (hflags & 8 != 0).then(|| r.get_u64_le()).transpose()?;
        let occupancy_secs = if hflags & 16 != 0 { Some((r.get_i32()?, r.get_i32()?)) } else { None };
        let view = if hflags & 32 != 0 {
            let max_delay = r.get_i32()?;
            let extras: Vec<ExtraTrip> = crate::file::get(r)?;
            let n_dates = r.get_u32()? as usize;
            let mut rides = Vec::new();
            let mut last_updated = 0i64;
            for _ in 0..n_dates {
                let date = r.get_i32()?;
                let n_rides = r.get_u32()? as usize;
                rides.reserve(n_rides);
                let mut last_trip = 0u32;
                for _ in 0..n_rides {
                    let trip = last_trip.wrapping_add(r.get_u32()?);
                    last_trip = trip;
                    let updated_at = last_updated.wrapping_add(r.get_i64()?);
                    last_updated = updated_at;
                    let flags = r.get_u8()?;
                    let src_obs = r.get_u8()?;
                    let (sources, observed_kind) = (src_obs & 0x0f, src_obs >> 4);
                    let (observed_pos, first_live) = if flags & 64 != 0 {
                        (r.get_i32()? as i16, r.get_i32()? as i16)
                    } else {
                        (-1, -1)
                    };
                    let n_delays = r.get_u32()? as usize;
                    let delays = if n_delays == 0 {
                        Vec::new()
                    } else if flags & 32 != 0 {
                        vec![r.get_i32()? as i16; n_delays]
                    } else {
                        let mut v = Vec::with_capacity(n_delays);
                        let mut prev = 0i32;
                        for _ in 0..n_delays {
                            prev += r.get_i32()?;
                            v.push(prev as i16);
                        }
                        v
                    };
                    let (skipped_lo, skipped_hi) = if flags & 8 != 0 {
                        let lo = r.get_u64()?;
                        let hi_len = r.get_u32()? as usize;
                        let mut hi = Vec::with_capacity(hi_len);
                        for _ in 0..hi_len {
                            hi.push(r.get_u64()?);
                        }
                        (lo, hi)
                    } else {
                        (0, Vec::new())
                    };
                    let quay = if flags & 16 != 0 {
                        let qlen = r.get_u32()? as usize;
                        let mut q = Vec::with_capacity(qlen);
                        for _ in 0..qlen {
                            q.push((r.get_u32()? as u16, r.get_u32()?));
                        }
                        q
                    } else {
                        Vec::new()
                    };
                    let delay_overflow = if flags & 128 != 0 {
                        let olen = r.get_u32()? as usize;
                        let mut ov = Vec::with_capacity(olen);
                        for _ in 0..olen {
                            ov.push((r.get_u32()?, r.get_i32()?));
                        }
                        ov
                    } else {
                        Vec::new()
                    };
                    let tl = TripLive::from_raw(
                        delays,
                        skipped_lo,
                        skipped_hi,
                        quay,
                        delay_overflow,
                        updated_at,
                        observed_pos,
                        first_live,
                        observed_kind,
                        sources,
                        flags & 1 != 0,
                        flags & 2 != 0,
                        flags & 4 != 0,
                    );
                    rides.push((date, trip, tl));
                }
            }
            Some(View { rides, extras, max_delay, ..Default::default() })
        } else {
            None
        };
        Ok(Overlay { trips, view, meta, siri_at, gtfs_at, occupancy, profiles, occupancy_secs })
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
    /// The trains of one day (format-3 legacy wire structure).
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
    /// Compact format-4 wire encoding of one day's occupancy forecast.
    pub fn write_day_v4(&self, date: Date, w: &mut OutV4) -> Result<()> {
        let mut keys: Vec<(u32, u32)> = self.trains.keys().filter(|k| k.1 == date).map(|k| (k.0, k.2)).collect();
        keys.sort_unstable();
        let mut uics: Vec<u32> = Vec::new();
        for &(op, num) in &keys {
            let (off, len) = self.trains[&(op, date, num)];
            for c in &self.calls[off as usize..(off + len) as usize] {
                uics.push(c.uic);
            }
        }
        uics.sort_unstable();
        uics.dedup();
        w.put_i32(date)?;
        w.put_u32_steps(uics.iter().copied())?;
        // Group by operator.
        let mut ops: Vec<(u32, usize, usize)> = Vec::new();
        let mut i = 0;
        while i < keys.len() {
            let op = keys[i].0;
            let start = i;
            while i < keys.len() && keys[i].0 == op {
                i += 1;
            }
            ops.push((op, start, i));
        }
        w.put_u32(ops.len() as u32)?;
        for (op, start, end) in ops {
            w.put_u32(op)?;
            w.put_u32((end - start) as u32)?;
            let mut last_num = 0u32;
            for &(_, num) in &keys[start..end] {
                w.put_u32(num.wrapping_sub(last_num))?;
                last_num = num;
                let (off, len) = self.trains[&(op, date, num)];
                let calls = &self.calls[off as usize..(off + len) as usize];
                w.put_u32(calls.len() as u32)?;
                let mut last_secs = 0i32;
                for c in calls {
                    let ui = uics.binary_search(&c.uic).unwrap() as u32;
                    w.put_u32(ui)?;
                    w.put_i32(c.secs.wrapping_sub(last_secs))?;
                    last_secs = c.secs;
                    w.put_u8(((c.first & 0x0f) << 4) | (c.second & 0x0f))?;
                }
            }
        }
        Ok(())
    }
    /// Decode format-4 one-day occupancy forecast directly into compact memory layout.
    pub fn read_day_v4(r: &mut InV4) -> Result<CompactDay> {
        let date = r.get_i32()?;
        let uics: Vec<u32> = r.get_vec(|v| v as u32)?;
        let n_ops = r.get_u32()? as usize;
        let mut trains = Vec::new();
        let mut calls = Vec::new();
        for _ in 0..n_ops {
            let op = r.get_u32()?;
            let n_trains = r.get_u32()? as usize;
            trains.reserve(n_trains);
            let mut last_num = 0u32;
            for _ in 0..n_trains {
                let num = last_num.wrapping_add(r.get_u32()?);
                last_num = num;
                let n_calls = r.get_u32()? as usize;
                let off = calls.len() as u32;
                calls.reserve(n_calls);
                let mut last_secs = 0i32;
                for _ in 0..n_calls {
                    let uic_idx = r.get_u32()? as u16;
                    let secs = last_secs.wrapping_add(r.get_i32()?);
                    last_secs = secs;
                    let levels = r.get_u8()?;
                    calls.push(CompactCall { secs, uic_idx, levels });
                }
                trains.push((op, num, off, n_calls.min(u16::MAX as usize) as u16));
            }
        }
        Ok(CompactDay { date, uics, trains, calls })
    }
    pub fn add(&mut self, day: Forecast) {
        let from = self.calls.len() as u32;
        self.trains.extend(day.trains.into_iter().map(|(k, (off, len))| (k, (off + from, len))));
        self.calls.extend(day.calls);
    }
}
