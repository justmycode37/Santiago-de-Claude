//! National timetable in routing-ready form (stops, stations, patterns, trips, calendars).

use crate::flat::{Arr, Strs};
use crate::geo::LatLon;
use crate::time::{Date, Secs};
use crate::trip_ids::TripIds;
use crate::util::Fnv;
use serde::{Deserialize, Serialize};
use std::{borrow::Cow, sync::Arc};

pub type StopIdx = u32;
pub type StationIdx = u32;
pub type PatternIdx = u32;
pub type TripIdx = u32;
pub type LineIdx = u32;
pub type ServiceIdx = u32;
pub type StrIdx = u32;

pub const NONE: u32 = u32::MAX;
pub const TIMETABLE_SCHEMA: &str = "timetable-v2";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum Mode {
    Rail = 0,
    Tram = 1,
    Bus = 2,
    Metro = 3,
    Boat = 4,
    Funicular = 5,
    Cableway = 6,
    RackRail = 7,
    Lift = 8,
    OnDemand = 9,
    Other = 10,
}

impl Mode {
    pub fn bit(self) -> u16 {
        1 << (self as u8)
    }
    pub fn as_str(self) -> &'static str {
        ["rail", "tram", "bus", "metro", "boat", "funicular", "cableway", "rack", "lift", "ondemand", "other"]
            [self as usize]
    }
    pub const ALL: [Mode; 11] = [
        Mode::Rail,
        Mode::Tram,
        Mode::Bus,
        Mode::Metro,
        Mode::Boat,
        Mode::Funicular,
        Mode::Cableway,
        Mode::RackRail,
        Mode::Lift,
        Mode::OnDemand,
        Mode::Other,
    ];
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum Precision {
    Edge = 0,
    EdgeAtStation = 1,
    Station = 2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum QuayAccess {
    Unknown = 0,
    Autonomous = 1,
    Assisted = 2,
    AssistedOnNotice = 3,
    NotAccessible = 4,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Stop {
    pub gtfs_id: String,
    pub sloid: String,
    pub station: StationIdx,
    pub pos: LatLon,
    pub label: String,
    pub sectors: String,
    pub precision: Precision,
    pub compass: i16,
    pub access: QuayAccess,
    pub modes: u16,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Station {
    pub gtfs_id: String,
    pub name: String,
    pub pos: LatLon,
    pub didok: u32,
    pub stops: Vec<StopIdx>,
    pub weight: u32,
    pub modes: u16,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Agency {
    pub gtfs_id: String,
    pub name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Line {
    pub gtfs_route_id: String,
    pub name: String,
    pub category: String,
    pub mode: Mode,
    pub route_type: u16,
    pub agency: u32,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Pattern {
    pub line: LineIdx,
    pub stops_off: u32,
    pub n_stops: u16,
    pub trips_off: u32,
    pub n_trips: u32,
}

pub const FLAG_NO_PICKUP: u8 = 1;
pub const FLAG_NO_DROPOFF: u8 = 2;
pub const FLAG_PICKUP_ON_REQUEST: u8 = 4;
pub const FLAG_DROPOFF_ON_REQUEST: u8 = 8;

pub const TRIP_FREQUENCY: u8 = 1;
pub const TRIP_BIKES_SHIFT: u8 = 1;
pub const TRIP_BIKES: u8 = 3 << TRIP_BIKES_SHIFT;
pub const BIKES_ALLOWED: u8 = 1;
pub const BIKES_RESERVATION: u8 = 2;
pub const BIKES_NONE: u8 = 3;

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Trip {
    pub pattern: PatternIdx,
    pub service: ServiceIdx,
    pub headsign: StrIdx,
    pub short_name: StrIdx,
    pub gtfs_id: StrIdx,
    pub sjyid: StrIdx,
    pub headway_s: u16,
    pub flags: u8,
    pub pad: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct TripTimes {
    pub off: u32,
    pub start: Secs,
}

#[derive(Clone, Copy, Debug)]
pub struct Times<'a> {
    pub rel: &'a [Secs],
    pub start: Secs,
}

impl<'a> Times<'a> {
    #[inline]
    pub fn len(&self) -> usize {
        self.rel.len()
    }
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.rel.is_empty()
    }
    #[inline]
    pub fn get(&self, i: usize) -> Secs {
        self.rel[i] + self.start
    }
    #[inline]
    pub fn arr(&self, pos: usize) -> Secs {
        self.get(2 * pos)
    }
    #[inline]
    pub fn dep(&self, pos: usize) -> Secs {
        self.get(2 * pos + 1)
    }
    #[inline]
    pub fn last(&self) -> Option<Secs> {
        self.rel.last().map(|&t| t + self.start)
    }
    pub fn iter(&self) -> impl DoubleEndedIterator<Item = Secs> + ExactSizeIterator + 'a {
        let start = self.start;
        self.rel.iter().map(move |&t| t + start)
    }
    pub fn to_vec(&self) -> Vec<Secs> {
        self.iter().collect()
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Continuation {
    pub from: TripIdx,
    pub to: TripIdx,
    pub service: ServiceIdx,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct OfficialTransfer {
    pub from: StopIdx,
    pub to: StopIdx,
    pub secs: u16,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Timetable {
    pub feed_version: String,
    pub start_date: Date,
    pub n_days: u32,
    pub agencies: Vec<Agency>,
    pub lines: Vec<Line>,
    pub stations: Vec<Station>,
    pub stops: Vec<Stop>,
    #[serde(with = "crate::flat::inline")]
    pub patterns: Arr<Pattern>,
    pub pattern_stops: Arr<StopIdx>,
    pub pattern_flags: Arr<u8>,
    pub trips: Arr<Trip>,
    pub trip_times: Arr<TripTimes>,
    pub times: Arr<Secs>,
    pub strings: Strs,
    pub service_words: u32,
    pub service_bits: Arr<u64>,
    pub stop_pattern_off: Arr<u32>,
    #[serde(with = "crate::flat::inline")]
    pub stop_patterns: Arr<(PatternIdx, u16)>,
    pub continuations: Arr<Continuation>,
    #[serde(with = "crate::flat::inline")]
    pub official_transfers: Arr<OfficialTransfer>,
    /// The trips' ids in short, where they are not among the `strings` (in a browser).
    #[serde(skip)]
    pub ids: Option<Arc<TripIds>>,
}

#[derive(Clone, Debug)]
pub struct DayIndex {
    pub date: Date,
    pub pat_off: Vec<u32>,
    pub trips: Vec<TripIdx>,
}

impl DayIndex {
    #[inline]
    pub fn pattern_trips(&self, p: PatternIdx) -> &[TripIdx] {
        &self.trips[self.pat_off[p as usize] as usize..self.pat_off[p as usize + 1] as usize]
    }
}

impl Timetable {
    /// Of all that live data is matched to: two timetables with the same one number their trips and stops alike.
    pub fn trips_fingerprint(&self) -> u64 {
        let mut h = Fnv(self.stops_fingerprint());
        h.bytes(self.feed_version.as_bytes());
        h.mix(self.start_date as u64);
        for &s in &self.pattern_stops {
            h.mix(s as u64);
        }
        for (i, t) in self.trips.iter().enumerate() {
            h.mix(((t.pattern as u64) << 32) | t.service as u64);
            h.bytes(self.trip_gtfs_id(i as TripIdx).as_bytes());
        }
        h.0
    }
    pub fn stops_fingerprint(&self) -> u64 {
        let mut h = Fnv::new();
        h.mix(self.stops.len() as u64);
        for s in &self.stops {
            h.bytes(s.gtfs_id.as_bytes());
            h.mix(((s.pos.lat as u32 as u64) << 32) | s.pos.lon as u32 as u64);
        }
        h.0
    }
    #[inline]
    pub fn str(&self, i: StrIdx) -> &str {
        &self.strings[i as usize]
    }
    #[inline]
    pub fn pattern_stops(&self, p: PatternIdx) -> &[StopIdx] {
        let pat = &self.patterns[p as usize];
        &self.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }
    #[inline]
    pub fn pattern_flags(&self, p: PatternIdx) -> &[u8] {
        let pat = &self.patterns[p as usize];
        &self.pattern_flags[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }
    #[inline]
    pub fn trip_times(&self, t: TripIdx) -> Times<'_> {
        let n = 2 * self.patterns[self.trips[t as usize].pattern as usize].n_stops as usize;
        let TripTimes { off, start } = self.trip_times[t as usize];
        Times { rel: &self.times[off as usize..off as usize + n], start }
    }
    #[inline]
    pub fn arr(&self, t: TripIdx, pos: usize) -> Secs {
        self.trip_times(t).arr(pos)
    }
    #[inline]
    pub fn dep(&self, t: TripIdx, pos: usize) -> Secs {
        self.trip_times(t).dep(pos)
    }

    /// Deduplicates relative running times across trips into `self.times` / `self.trip_times`.
    pub fn set_times(&mut self, all: &[Secs]) {
        let (mut seen, mut times, mut trip_times, mut rel, mut at) = (
            rustc_hash::FxHashMap::<Vec<Secs>, u32>::default(),
            Vec::new(),
            Vec::with_capacity(self.trips.len()),
            Vec::new(),
            0,
        );
        for trip in self.trips.iter() {
            let n = 2 * self.patterns[trip.pattern as usize].n_stops as usize;
            let t = &all[at..at + n];
            at += n;
            let start = t[0];
            rel.clear();
            rel.extend(t.iter().map(|&x| x - start));
            let off = match seen.get(rel.as_slice()) {
                Some(&off) => off,
                None => {
                    let off = times.len() as u32;
                    times.extend_from_slice(&rel);
                    seen.insert(rel.clone(), off);
                    off
                }
            };
            trip_times.push(TripTimes { off, start });
        }
        assert_eq!(at, all.len(), "set_times: the stop times do not match the trips");
        (self.trip_times, self.times) = (trip_times.into(), times.into());
    }

    #[inline]
    pub fn trip_line(&self, t: TripIdx) -> &Line {
        &self.lines[self.patterns[self.trips[t as usize].pattern as usize].line as usize]
    }
    #[inline]
    pub fn stop_patterns(&self, s: StopIdx) -> &[(PatternIdx, u16)] {
        &self.stop_patterns[self.stop_pattern_off[s as usize] as usize..self.stop_pattern_off[s as usize + 1] as usize]
    }
    #[inline]
    pub fn service_active(&self, service: ServiceIdx, date: Date) -> bool {
        let d = date - self.start_date;
        if d < 0 || d as u32 >= self.n_days || service == NONE {
            return false;
        }
        let w = self.service_bits[service as usize * self.service_words as usize + (d as usize >> 6)];
        (w >> (d as usize & 63)) & 1 == 1
    }
    #[inline]
    pub fn trip_active(&self, t: TripIdx, date: Date) -> bool {
        self.service_active(self.trips[t as usize].service, date)
    }
    pub fn end_date(&self) -> Date {
        self.start_date + self.n_days as Date - 1
    }
    pub fn day_index(&self, date: Date) -> DayIndex {
        let (mut pat_off, mut trips, in_range) = (
            Vec::with_capacity(self.patterns.len() + 1),
            Vec::new(),
            date >= self.start_date && date <= self.end_date(),
        );
        for pat in &self.patterns {
            pat_off.push(trips.len() as u32);
            if in_range {
                for t in pat.trips_off..pat.trips_off + pat.n_trips {
                    if self.trip_active(t, date) {
                        trips.push(t);
                    }
                }
            }
        }
        pat_off.push(trips.len() as u32);
        DayIndex { date, pat_off, trips }
    }
    pub fn continuations_from(&self, t: TripIdx) -> &[Continuation] {
        // Usually just one continuation. A split train can have several.
        let tail = &self.continuations[self.continuations.partition_point(|c| c.from < t)..];
        &tail[..tail.iter().take_while(|c| c.from == t).count()]
    }
    pub fn official_transfer(&self, from: StopIdx, to: StopIdx) -> Option<u16> {
        self.official_transfers
            .binary_search_by(|o| (o.from, o.to).cmp(&(from, to)))
            .ok()
            .map(|i| self.official_transfers[i].secs)
    }
    pub fn trip_gtfs_id(&self, t: TripIdx) -> Cow<'_, str> {
        match &self.ids {
            Some(ids) => ids.id(t).into(),
            None => self.str(self.trips[t as usize].gtfs_id).into(),
        }
    }
}

crate::flat_struct!(Trip: u32, u32, u32, u32, u32, u32, u16, u8, u8);
crate::flat_struct!(Continuation: u32, u32, u32);
crate::flat_struct!(TripTimes: u32, i32);

// SAFETY: `Pattern` is `#[repr(C)]`, `Copy`, has all-bits-valid integer fields, and `write_slice` zeroes padding.
unsafe impl crate::flat::Flat for Pattern {
    fn write_slice(slice: &[Self], w: &mut impl std::io::Write) -> std::io::Result<()> {
        const SZ: usize = std::mem::size_of::<Pattern>();
        const O_LINE: usize = std::mem::offset_of!(Pattern, line);
        const O_SO: usize = std::mem::offset_of!(Pattern, stops_off);
        const O_NS: usize = std::mem::offset_of!(Pattern, n_stops);
        const O_TO: usize = std::mem::offset_of!(Pattern, trips_off);
        const O_NT: usize = std::mem::offset_of!(Pattern, n_trips);
        let mut buf = [0u8; 4000];
        for chunk in slice.chunks(buf.len() / SZ) {
            let n = chunk.len() * SZ;
            buf[..n].fill(0);
            for (i, p) in chunk.iter().enumerate() {
                let b = i * SZ;
                buf[b + O_LINE..b + O_LINE + 4].copy_from_slice(&p.line.to_ne_bytes());
                buf[b + O_SO..b + O_SO + 4].copy_from_slice(&p.stops_off.to_ne_bytes());
                buf[b + O_NS..b + O_NS + 2].copy_from_slice(&p.n_stops.to_ne_bytes());
                buf[b + O_TO..b + O_TO + 4].copy_from_slice(&p.trips_off.to_ne_bytes());
                buf[b + O_NT..b + O_NT + 4].copy_from_slice(&p.n_trips.to_ne_bytes());
            }
            w.write_all(&buf[..n])?;
        }
        Ok(())
    }
}

// SAFETY: `OfficialTransfer` is `#[repr(C)]`, `Copy`, has all-bits-valid integer fields, and `write_slice` zeroes padding.
unsafe impl crate::flat::Flat for OfficialTransfer {
    fn write_slice(slice: &[Self], w: &mut impl std::io::Write) -> std::io::Result<()> {
        const SZ: usize = std::mem::size_of::<OfficialTransfer>();
        const O_FROM: usize = std::mem::offset_of!(OfficialTransfer, from);
        const O_TO: usize = std::mem::offset_of!(OfficialTransfer, to);
        const O_SECS: usize = std::mem::offset_of!(OfficialTransfer, secs);
        let mut buf = [0u8; 4080];
        for chunk in slice.chunks(buf.len() / SZ) {
            let n = chunk.len() * SZ;
            buf[..n].fill(0);
            for (i, o) in chunk.iter().enumerate() {
                let b = i * SZ;
                buf[b + O_FROM..b + O_FROM + 4].copy_from_slice(&o.from.to_ne_bytes());
                buf[b + O_TO..b + O_TO + 4].copy_from_slice(&o.to.to_ne_bytes());
                buf[b + O_SECS..b + O_SECS + 2].copy_from_slice(&o.secs.to_ne_bytes());
            }
            w.write_all(&buf[..n])?;
        }
        Ok(())
    }
}
