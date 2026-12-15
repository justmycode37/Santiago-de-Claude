//! The import pipeline: zip members → tables → patterns → `Timetable`.

use crate::assemble::{self, Added, Builder, Piece};
use crate::atlas::{self, Atlas};
use crate::csv::{self, Field, Header, Table};
use crate::ifopt;
use crate::join::cut::{self, Decided, FeedEnds, Resolver, Seg};
use crate::join::pairs::{self, PairStats};
use crate::join::report::{FeedLine, JoinReport, Unjoined};
use crate::join::stations::{self, How, Overrides, Places};
use crate::join::{CtxParts, FeedCtx, Tk, TripIndex, UNUSABLE};
use crate::model::{Agency, Line, Station, Stop};
use crate::patterns::{self, Unit};
use crate::registry::{NoRegistry, Registry, Zhv};
use crate::report::ImportReport;
use crate::runs::{Compactor, Runs};
use crate::stop_times::{self, StRow};
use crate::{zipio, FeedInput, FeedKind};
use anyhow::{anyhow, bail, Context, Result};
use kante_core::time::{self, Date};
use kante_core::*;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::path::Path;
use std::sync::mpsc::{channel, sync_channel};
use std::thread::ScopedJoinHandle;
use std::time::Instant;

/// Upper bound on trips materialised from one frequencies.txt row (untrusted input).
const MAX_FREQ_TRIPS_PER_ROW: i64 = 5_000;
/// Feeds longer than this are rejected rather than allocating absurd bitsets.
const MAX_FEED_DAYS: i64 = 5 * 366;

fn wait<T>(h: ScopedJoinHandle<'_, Result<T>>, what: &str) -> Result<T> {
    h.join().map_err(|_| anyhow!("{what}: worker thread panicked"))?
}

struct Phases {
    last: Instant,
}

impl Phases {
    fn mark(&mut self, rep: &mut ImportReport, name: &str) {
        let now = Instant::now();
        rep.phases.push((name.to_string(), (now - self.last).as_secs_f64()));
        self.last = now;
    }
}

// ---------------------------------------------------------------------------
// Small tables
// ---------------------------------------------------------------------------

pub(crate) fn mode_of(route_type: u16) -> Mode {
    match route_type {
        116 => Mode::RackRail,
        100..=199 => Mode::Rail,
        200..=299 => Mode::Bus,
        400..=499 => Mode::Metro,
        715 => Mode::OnDemand,
        700..=899 => Mode::Bus,
        900..=999 => Mode::Tram,
        1000..=1099 | 1200..=1299 => Mode::Boat,
        1303 => Mode::Lift,
        1300..=1399 => Mode::Cableway,
        1400..=1499 => Mode::Funicular,
        1500..=1599 => Mode::OnDemand,
        // Basic GTFS route types, should a feed use them.
        0 | 5 => Mode::Tram,
        1 => Mode::Metro,
        2 | 12 => Mode::Rail,
        3 | 11 => Mode::Bus,
        4 => Mode::Boat,
        6 => Mode::Cableway,
        7 => Mode::Funicular,
        _ => Mode::Other,
    }
}

fn parse_agencies(buf: &[u8], rep: &mut ImportReport) -> Result<(Vec<Agency>, FxHashMap<Vec<u8>, u32>)> {
    let mut t = Table::new("agency.txt", buf, b',')?;
    let c_id = t.opt("agency_id");
    let c_name = t.col("agency_name")?;
    let mut out = Vec::new();
    let mut ids = FxHashMap::default();
    while t.next() {
        rep.agencies += 1;
        let id = t.get_opt(c_id);
        if ids.contains_key(id) {
            continue;
        }
        ids.insert(id.to_vec(), out.len() as u32);
        out.push(Agency { gtfs_id: t.text_opt(c_id), name: t.text(c_name) });
    }
    Ok((out, ids))
}

fn parse_routes(
    buf: &[u8],
    agencies: &mut Vec<Agency>,
    agency_ids: &mut FxHashMap<Vec<u8>, u32>,
    rep: &mut ImportReport,
) -> Result<(Vec<Line>, FxHashMap<Vec<u8>, u32>)> {
    let mut t = Table::new("routes.txt", buf, b',')?;
    let c_id = t.col("route_id")?;
    let c_type = t.col("route_type")?;
    let c_agency = t.opt("agency_id");
    let c_short = t.opt("route_short_name");
    let c_long = t.opt("route_long_name");
    let c_desc = t.opt("route_desc");
    let (c_color, c_text) = (t.opt("route_color"), t.opt("route_text_color"));
    let mut lines = Vec::new();
    let mut ids = FxHashMap::default();
    while t.next() {
        rep.routes += 1;
        let id = t.get(c_id);
        if id.is_empty() || ids.contains_key(id) {
            continue;
        }
        let agency_raw = t.get_opt(c_agency);
        let agency = match agency_ids.get(agency_raw) {
            Some(&a) => a,
            // A feed with one agency may leave agency_id empty.
            None if agency_raw.is_empty() && agencies.len() == 1 => 0,
            None => {
                rep.routes_unknown_agency += 1;
                agency_ids.insert(agency_raw.to_vec(), agencies.len() as u32);
                agencies.push(Agency { gtfs_id: t.text_opt(c_agency), name: String::new() });
                agencies.len() as u32 - 1
            }
        };
        let route_type = csv::parse_u32(t.get(c_type)).unwrap_or(u32::MAX).min(u16::MAX as u32) as u16;
        let mut name = t.text_opt(c_short);
        if name.is_empty() {
            name = t.text_opt(c_long);
        }
        ids.insert(id.to_vec(), lines.len() as u32);
        let colors = crate::model::colors_of(t.get_opt(c_color), t.get_opt(c_text));
        lines.push(Line { gtfs_route_id: t.text(c_id), name, category: t.text_opt(c_desc), mode: mode_of(route_type), route_type, agency, colors });
    }
    Ok((lines, ids))
}

#[derive(Clone)]
pub(crate) struct StopRow {
    pub id: String,
    pub name: String,
    pub pos: LatLon,
    pub is_parent: bool,
    /// An entrance, a passage or a boarding area (`location_type` 2, 3, 4): no vehicle calls there. A stop time
    /// that names it is a call at its station (DELFI has taxis on call that stop at "Taxi", an entrance), and is
    /// left out when it has none.
    pub no_call: bool,
    /// Row of the parent station, `NONE` if the stop has none.
    pub parent: u32,
    pub code: String,
    pub orig: String,
    pub didok: u32,
    /// Its floor in half floors (`Timetable::stop_levels`), `LEVEL_NONE` where the feed gives none.
    pub level: i8,
}

/// `levels.txt`: a level's id and its floor in half floors (`level_index` -1 is -2, 0.5 is 1). Floors are an extra:
/// a table that cannot be read gives none, not a failed import.
fn parse_levels(buf: &[u8]) -> Result<FxHashMap<Vec<u8>, i8>> {
    let mut t = Table::new("levels.txt", buf, b',')?;
    let c_id = t.col("level_id")?;
    let c_index = t.col("level_index")?;
    let mut levels = FxHashMap::default();
    while t.next() {
        if let Some(v) = csv::parse_f64(t.get(c_index)).filter(|v| v.abs() <= 60.0 && !t.get(c_id).is_empty()) {
            levels.insert(t.get(c_id).to_vec(), (v * 2.0).round() as i8);
        }
    }
    Ok(levels)
}

fn parse_stops<'a>(buf: &'a [u8], levels: &FxHashMap<Vec<u8>, i8>, rep: &mut ImportReport) -> Result<(Vec<StopRow>, FxHashMap<&'a [u8], u32>)> {
    let mut t = Table::new("stops.txt", buf, b',')?;
    let c_id = t.col("stop_id")?;
    let c_name = t.col("stop_name")?;
    let c_lat = t.col("stop_lat")?;
    let c_lon = t.col("stop_lon")?;
    let c_loc = t.opt("location_type");
    let c_parent = t.opt("parent_station");
    let c_code = t.opt("platform_code");
    let c_orig = t.opt("original_stop_id");
    let c_didok = t.opt("didok");
    let c_level = t.opt("level_id");
    let mut rows = Vec::new();
    let mut parents: Vec<&[u8]> = Vec::new();
    let mut map: FxHashMap<&[u8], u32> = FxHashMap::default();
    while t.next() {
        rep.stop_rows += 1;
        let id = t.get(c_id);
        if id.is_empty() {
            continue;
        }
        if map.contains_key(id) {
            rep.stops_duplicate_id += 1;
            continue;
        }
        let pos = match (csv::parse_f64(t.get(c_lat)), csv::parse_f64(t.get(c_lon))) {
            (Some(lat), Some(lon)) if (-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) => LatLon::from_deg(lat, lon),
            _ => {
                rep.stops_bad_coordinate += 1;
                LatLon::NONE
            }
        };
        let is_parent = t.get_opt(c_loc) == b"1";
        let no_call = matches!(t.get_opt(c_loc), b"2" | b"3" | b"4");
        rep.stop_rows_parents += is_parent as u64;
        map.insert(id, rows.len() as u32);
        parents.push(t.get_opt(c_parent));
        rows.push(StopRow {
            id: t.text(c_id),
            name: t.text(c_name),
            pos,
            is_parent,
            no_call,
            parent: NONE,
            code: t.text_opt(c_code).trim().to_string(),
            orig: t.text_opt(c_orig).trim().to_string(),
            didok: csv::parse_u32(t.get_opt(c_didok)).unwrap_or(0),
            level: levels.get(t.get_opt(c_level)).copied().unwrap_or(LEVEL_NONE),
        });
    }
    for (i, p) in parents.iter().enumerate() {
        if p.is_empty() {
            continue;
        }
        match map.get(p) {
            Some(&r) if r as usize != i => rows[i].parent = r,
            Some(_) => {}
            None => rep.stops_missing_parent += 1,
        }
    }
    Ok((rows, map))
}

// ---------------------------------------------------------------------------
// Calendars
// ---------------------------------------------------------------------------

fn days_from_civil(y: i32, m: u32, d: u32) -> i32 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe as i32 - 719_468
}

/// `YYYYMMDD` → days since 1970-01-01.
#[inline]
fn parse_ymd(b: &[u8]) -> Option<Date> {
    if b.len() != 8 || !b.iter().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let n = |r: std::ops::Range<usize>| b[r].iter().fold(0u32, |a, c| a * 10 + (c - b'0') as u32);
    let (y, m, d) = (n(0..4), n(4..6), n(6..8));
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    Some(days_from_civil(y as i32, m, d))
}

pub(crate) struct Calendar {
    pub start: Date,
    pub n_days: u32,
    pub words: usize,
    pub ids: FxHashMap<Vec<u8>, u32>,
    pub bits: Vec<u64>,
}

impl Calendar {
    fn new(start: Date, end: Date) -> Result<Calendar> {
        let n = end as i64 - start as i64 + 1;
        if n <= 0 || n > MAX_FEED_DAYS {
            bail!("feed validity {}..{} is not a usable date range", time::fmt_date(start), time::fmt_date(end));
        }
        Ok(Calendar { start, n_days: n as u32, words: (n as usize).div_ceil(64), ids: FxHashMap::default(), bits: Vec::new() })
    }
    pub fn n_services(&self) -> usize {
        self.ids.len()
    }
    fn service(&mut self, id: &[u8]) -> u32 {
        if let Some(&s) = self.ids.get(id) {
            return s;
        }
        let s = self.ids.len() as u32;
        self.ids.insert(id.to_vec(), s);
        self.bits.resize(self.bits.len() + self.words, 0);
        s
    }
    #[inline]
    fn set(&mut self, svc: u32, day: u32, on: bool) {
        let w = &mut self.bits[svc as usize * self.words + (day as usize >> 6)];
        if on {
            *w |= 1 << (day & 63);
        } else {
            *w &= !(1 << (day & 63));
        }
    }
}

/// Feed version and validity. Falls back to the span of the calendar files
/// when feed_info.txt is absent or incomplete.
fn feed_range(feed_info: Option<&[u8]>, calendar: Option<&[u8]>, calendar_dates: Option<&[u8]>) -> Result<(String, Date, Date)> {
    let mut version = String::new();
    if let Some(buf) = feed_info {
        let mut t = Table::new("feed_info.txt", buf, b',')?;
        let (c_s, c_e, c_v) = (t.opt("feed_start_date"), t.opt("feed_end_date"), t.opt("feed_version"));
        if t.next() {
            version = t.text_opt(c_v);
            if let (Some(s), Some(e)) = (parse_ymd(t.get_opt(c_s)), parse_ymd(t.get_opt(c_e))) {
                return Ok((version, s, e));
            }
        }
    }
    let (mut lo, mut hi) = (Date::MAX, Date::MIN);
    if let Some(buf) = calendar {
        let mut t = Table::new("calendar.txt", buf, b',')?;
        let (c_s, c_e) = (t.col("start_date")?, t.col("end_date")?);
        while t.next() {
            if let (Some(s), Some(e)) = (parse_ymd(t.get(c_s)), parse_ymd(t.get(c_e))) {
                lo = lo.min(s);
                hi = hi.max(e);
            }
        }
    }
    if let Some(buf) = calendar_dates {
        let mut t = Table::new("calendar_dates.txt", buf, b',')?;
        let c_d = t.col("date")?;
        while t.next() {
            if let Some(d) = parse_ymd(t.get(c_d)) {
                lo = lo.min(d);
                hi = hi.max(d);
            }
        }
    }
    if lo > hi {
        bail!("no feed validity: feed_info.txt has no dates and the calendar files are empty");
    }
    Ok((version, lo, hi))
}

fn parse_calendar(buf: &[u8], cal: &mut Calendar, rep: &mut ImportReport) -> Result<()> {
    let mut t = Table::new("calendar.txt", buf, b',')?;
    let c_id = t.col("service_id")?;
    let mut c_wd = [0usize; 7];
    for (i, n) in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].iter().enumerate() {
        c_wd[i] = t.col(n)?;
    }
    let (c_s, c_e) = (t.col("start_date")?, t.col("end_date")?);
    let end = cal.start + cal.n_days as Date - 1;
    let wd0 = time::weekday(cal.start);
    while t.next() {
        rep.calendar_rows += 1;
        let id = t.get(c_id);
        let (Some(s), Some(e), false) = (parse_ymd(t.get(c_s)), parse_ymd(t.get(c_e)), id.is_empty()) else {
            rep.calendar_malformed += 1;
            continue;
        };
        let svc = cal.service(id);
        let mut on = [false; 7];
        for i in 0..7 {
            on[i] = t.get(c_wd[i]) == b"1";
        }
        for d in s.max(cal.start)..=e.min(end) {
            let day = (d - cal.start) as u32;
            if on[((wd0 + day) % 7) as usize] {
                cal.set(svc, day, true);
            }
        }
    }
    Ok(())
}

fn parse_calendar_dates(buf: &[u8], cal: &mut Calendar, rep: &mut ImportReport) -> Result<()> {
    let h = Header::parse("calendar_dates.txt", buf, b',')?;
    let (c_id, c_date, c_type) = (h.col("service_id")?, h.col("date")?, h.col("exception_type")?);
    let need = c_id.max(c_date).max(c_type);
    let (start, n_days) = (cal.start, cal.n_days);
    let ids = &cal.ids;
    struct Part<'a> {
        known: Vec<(u32, u16, bool)>,
        unknown: Vec<(&'a [u8], u16, bool)>,
        rows: u64,
        malformed: u64,
        out_of_range: u64,
    }
    let body = &buf[h.body..];
    let parts: Vec<Part> = csv::split_lines(body, rayon::current_num_threads() * 4)
        .into_par_iter()
        .map(|chunk| {
            let mut p = Part { known: Vec::with_capacity(chunk.len() / 26), unknown: Vec::new(), rows: 0, malformed: 0, out_of_range: 0 };
            let mut fields: Vec<Field> = Vec::with_capacity(8);
            let mut pos = 0;
            let mut last_id: &[u8] = b"";
            let mut last_svc: Option<u32> = None;
            while pos < chunk.len() {
                pos = csv::next_record(chunk, pos, b',', &mut fields);
                if fields.len() <= need {
                    if !(fields.len() == 1 && fields[0].is_empty()) {
                        p.malformed += 1;
                    }
                    continue;
                }
                p.rows += 1;
                let id = fields[c_id].raw(chunk);
                let on = match fields[c_type].raw(chunk) {
                    b"1" => true,
                    b"2" => false,
                    _ => {
                        p.malformed += 1;
                        continue;
                    }
                };
                let Some(date) = parse_ymd(fields[c_date].raw(chunk)) else {
                    p.malformed += 1;
                    continue;
                };
                if id.is_empty() {
                    p.malformed += 1;
                    continue;
                }
                let day = date as i64 - start as i64;
                if day < 0 || day >= n_days as i64 {
                    p.out_of_range += 1;
                    continue;
                }
                if id != last_id || last_svc.is_none() {
                    last_id = id;
                    last_svc = ids.get(id).copied();
                }
                match last_svc {
                    Some(s) => p.known.push((s, day as u16, on)),
                    None => p.unknown.push((id, day as u16, on)),
                }
            }
            p
        })
        .collect();
    let before = cal.n_services();
    for p in &parts {
        rep.calendar_date_rows += p.rows;
        rep.calendar_dates_malformed += p.malformed;
        rep.calendar_dates_out_of_range += p.out_of_range;
        for &(s, day, on) in &p.known {
            cal.set(s, day as u32, on);
        }
    }
    // Services that only exist as lists of dates.
    for p in &parts {
        for &(id, day, on) in &p.unknown {
            let s = cal.service(id);
            cal.set(s, day as u32, on);
        }
    }
    rep.services_only_in_calendar_dates = (cal.n_services() - before) as u64;
    Ok(())
}

// ---------------------------------------------------------------------------
// Trips
// ---------------------------------------------------------------------------

/// Byte range of a field inside the trips buffer.
#[derive(Clone, Copy, Default)]
pub(crate) struct Span {
    off: u32,
    /// Length; the top bit marks `""` escapes.
    len: u32,
}

impl Span {
    const ESC: u32 = 1 << 31;
    fn new(f: Field, base: usize) -> Span {
        Span { off: (base + f.start) as u32, len: (f.end - f.start) as u32 | if f.esc { Span::ESC } else { 0 } }
    }
    pub fn raw<'a>(&self, buf: &'a [u8]) -> &'a [u8] {
        &buf[self.off as usize..self.off as usize + (self.len & !Span::ESC) as usize]
    }
    pub fn text(&self, buf: &[u8]) -> String {
        csv::unescape(self.raw(buf), self.len & Span::ESC != 0)
    }
}

pub(crate) struct TripRow {
    pub route: u32,
    pub service: u32,
    pub id: Span,
    pub headsign: Span,
    pub short: Span,
    pub sjyid: Span,
    /// `block_id`: the vehicle's run it is part of; empty in most feeds.
    pub block: Span,
    /// `BIKES_*` from `hints` (the Swiss feed), else from `bikes_allowed`; 0 for none.
    pub bikes: u8,
}

/// Bikes on a trip by its HRDF codes (`hints`, space-separated): the worst wins (none, then reservation, then allowed).
fn bikes(hints: &[u8]) -> u8 {
    hints
        .split(u8::is_ascii_whitespace)
        .map(|c| match c {
            b"VN" | b"VI" => BIKES_NONE,
            b"VR" | b"VS" => BIKES_RESERVATION,
            b"VB" | b"VK" => BIKES_ALLOWED,
            _ => 0,
        })
        .max()
        .unwrap_or(0)
}

fn parse_trips(
    buf: &[u8],
    routes: &FxHashMap<Vec<u8>, u32>,
    services: &FxHashMap<Vec<u8>, u32>,
    rep: &mut ImportReport,
) -> Result<Vec<TripRow>> {
    if buf.len() >= (1 << 31) {
        bail!("trips.txt is larger than 2 GiB uncompressed; not supported");
    }
    let h = Header::parse("trips.txt", buf, b',')?;
    let (c_route, c_service, c_id) = (h.col("route_id")?, h.col("service_id")?, h.col("trip_id")?);
    let (c_head, c_short, c_orig) = (h.opt("trip_headsign"), h.opt("trip_short_name"), h.opt("original_trip_id"));
    let (c_hints, c_block) = (h.opt("hints"), h.opt("block_id"));
    // (GTFS's own column says less than the Swiss codes: 1 bikes allowed, 2 none)
    let c_bikes = if c_hints.is_none() { h.opt("bikes_allowed") } else { None };
    let need = c_route.max(c_service).max(c_id);
    let body = &buf[h.body..];
    let parts: Vec<(Vec<TripRow>, [u64; 4])> = csv::split_lines(body, rayon::current_num_threads() * 4)
        .into_par_iter()
        .map(|chunk| {
            let base = chunk.as_ptr() as usize - buf.as_ptr() as usize;
            let mut rows = Vec::with_capacity(chunk.len() / 120);
            let mut n = [0u64; 4]; // rows, malformed, unknown route, unknown service
            let mut fields: Vec<Field> = Vec::with_capacity(16);
            let mut pos = 0;
            let (mut last_route, mut last_route_idx): (&[u8], Option<u32>) = (b"", None);
            while pos < chunk.len() {
                pos = csv::next_record(chunk, pos, b',', &mut fields);
                if fields.len() <= need {
                    if !(fields.len() == 1 && fields[0].is_empty()) {
                        n[1] += 1;
                    }
                    continue;
                }
                n[0] += 1;
                if fields[c_id].is_empty() {
                    n[1] += 1;
                    continue;
                }
                let r = fields[c_route].raw(chunk);
                if r != last_route || last_route_idx.is_none() {
                    last_route = r;
                    last_route_idx = routes.get(r).copied();
                }
                let Some(route) = last_route_idx else {
                    n[2] += 1;
                    continue;
                };
                let Some(&service) = services.get(fields[c_service].raw(chunk)) else {
                    n[3] += 1;
                    continue;
                };
                let span = |c: Option<usize>| c.and_then(|c| fields.get(c)).map(|f| Span::new(*f, base)).unwrap_or_default();
                let bikes_col = c_bikes.and_then(|c| fields.get(c)).map_or(0, |f| match f.raw(chunk) {
                    b"1" => BIKES_ALLOWED,
                    b"2" => BIKES_NONE,
                    _ => 0,
                });
                rows.push(TripRow {
                    route,
                    service,
                    id: Span::new(fields[c_id], base),
                    headsign: span(c_head),
                    short: span(c_short),
                    sjyid: span(c_orig),
                    block: span(c_block),
                    bikes: c_hints.and_then(|c| fields.get(c)).map_or(bikes_col, |f| bikes(f.raw(chunk))),
                });
            }
            (rows, n)
        })
        .collect();
    let mut out = Vec::with_capacity(parts.iter().map(|p| p.0.len()).sum());
    for (rows, n) in parts {
        rep.trip_rows += n[0];
        rep.trips_malformed += n[1];
        rep.trips_unknown_route += n[2];
        rep.trips_unknown_service += n[3];
        out.extend(rows);
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// Transfers and frequencies
// ---------------------------------------------------------------------------

#[derive(Default)]
pub(crate) struct RawTransfers {
    /// (from stop row, to stop row, seconds) without route/trip restriction.
    pub generic: Vec<(u32, u32, u32)>,
    /// Same, for rows restricted to a route or trip pair, plus the trip rows
    /// (NONE when the row names no or an unknown trip).
    pub specific: Vec<(u32, u32, u32, u32, u32)>,
    /// (from trip row, to trip row, service or NONE, from stop row or NONE, to stop row or NONE)
    pub continuations: Vec<(u32, u32, u32, u32, u32)>,
    /// Type 1 rows: (from stop row, to stop row, from side, to side), a side being what the row names there: a
    /// trip row (`Trip`), else a route row (`Line`), else the stop alone (`Stop`, `NONE`).
    pub guaranteed: Vec<(u32, u32, (GuaranteeScope, u32), (GuaranteeScope, u32))>,
    /// Type 2 rows that name a route or a trip, and type 3 rows: (from stop row, to stop row, from side, to side)
    /// as for `guaranteed`, only to count the guaranteed connections a more specific row speaks against.
    pub narrower: Vec<(u32, u32, (GuaranteeScope, u32), (GuaranteeScope, u32))>,
    pub rows: u64,
    pub type1: u64,
    /// Type 1 rows naming a stop, a route or a trip the feed does not have.
    pub type1_unknown: u64,
    pub other_type: u64,
    pub malformed: u64,
    pub type2_unknown_stop: u64,
    pub type4: u64,
    pub cont_unknown_trip: u64,
    pub cont_unknown_service: u64,
}

fn parse_transfers(
    buf: &[u8],
    stops: &FxHashMap<&[u8], u32>,
    routes: &FxHashMap<Vec<u8>, u32>,
    trips: &FxHashMap<&[u8], u32>,
    services: &FxHashMap<Vec<u8>, u32>,
) -> Result<RawTransfers> {
    let h = Header::parse("transfers.txt", buf, b',')?;
    let (c_from, c_to, c_type) = (h.col("from_stop_id")?, h.col("to_stop_id")?, h.col("transfer_type")?);
    let c_min = h.opt("min_transfer_time");
    let (c_fr, c_tr) = (h.opt("from_route_id"), h.opt("to_route_id"));
    let (c_ft, c_tt) = (h.opt("from_trip_id"), h.opt("to_trip_id"));
    let c_svc = h.opt("service_id");
    let need = c_from.max(c_to).max(c_type);
    let parts: Vec<RawTransfers> = csv::split_lines(&buf[h.body..], rayon::current_num_threads() * 4)
        .into_par_iter()
        .map(|chunk| {
            let mut p = RawTransfers::default();
            let mut fields: Vec<Field> = Vec::with_capacity(16);
            let mut pos = 0;
            while pos < chunk.len() {
                pos = csv::next_record(chunk, pos, b',', &mut fields);
                if fields.len() <= need {
                    if !(fields.len() == 1 && fields[0].is_empty()) {
                        p.malformed += 1;
                    }
                    continue;
                }
                p.rows += 1;
                let get = |c: Option<usize>| -> &[u8] { c.and_then(|c| fields.get(c)).map(|f| f.raw(chunk)).unwrap_or(b"") };
                // What a row names on one side: a trip names more than its route; where a row names both, the trip counts.
                let side = |ct: Option<usize>, cr: Option<usize>| match (get(ct), get(cr)) {
                    (b"", b"") => Some((GuaranteeScope::Stop, NONE)),
                    (b"", r) => routes.get(r).map(|&x| (GuaranteeScope::Line, x)),
                    (t, _) => trips.get(t).map(|&x| (GuaranteeScope::Trip, x)),
                };
                let stop_pair = || Some((*stops.get(fields[c_from].raw(chunk))?, *stops.get(fields[c_to].raw(chunk))?));
                match fields[c_type].raw(chunk) {
                    b"2" => {
                        let Some(secs) = csv::parse_u32(get(c_min)) else {
                            p.malformed += 1;
                            continue;
                        };
                        let (Some(&a), Some(&b)) = (stops.get(fields[c_from].raw(chunk)), stops.get(fields[c_to].raw(chunk))) else {
                            p.type2_unknown_stop += 1;
                            continue;
                        };
                        let restricted = !(get(c_fr).is_empty() && get(c_tr).is_empty() && get(c_ft).is_empty() && get(c_tt).is_empty());
                        if restricted {
                            let trip = |c: Option<usize>| trips.get(get(c)).copied().unwrap_or(NONE);
                            p.specific.push((a, b, secs, trip(c_ft), trip(c_tt)));
                            if let (Some(f), Some(t)) = (side(c_ft, c_fr), side(c_tt, c_tr)) {
                                p.narrower.push((a, b, f, t));
                            }
                        } else {
                            p.generic.push((a, b, secs));
                        }
                    }
                    b"4" => {
                        p.type4 += 1;
                        let (Some(&a), Some(&b)) = (trips.get(get(c_ft)), trips.get(get(c_tt))) else {
                            p.cont_unknown_trip += 1;
                            continue;
                        };
                        let svc = get(c_svc);
                        let svc = if svc.is_empty() {
                            NONE
                        } else {
                            match services.get(svc) {
                                Some(&s) => s,
                                None => {
                                    p.cont_unknown_service += 1;
                                    continue;
                                }
                            }
                        };
                        let stop = |c: usize| stops.get(fields[c].raw(chunk)).copied().unwrap_or(NONE);
                        p.continuations.push((a, b, svc, stop(c_from), stop(c_to)));
                    }
                    b"1" => {
                        p.type1 += 1;
                        match (stop_pair(), side(c_ft, c_fr), side(c_tt, c_tr)) {
                            (Some((a, b)), Some(f), Some(t)) => p.guaranteed.push((a, b, f, t)),
                            _ => p.type1_unknown += 1,
                        }
                    }
                    b"3" => {
                        p.other_type += 1;
                        if let (Some((a, b)), Some(f), Some(t)) = (stop_pair(), side(c_ft, c_fr), side(c_tt, c_tr)) {
                            p.narrower.push((a, b, f, t));
                        }
                    }
                    _ => p.other_type += 1,
                }
            }
            p
        })
        .collect();
    let mut out = RawTransfers::default();
    for mut p in parts {
        out.generic.append(&mut p.generic);
        out.specific.append(&mut p.specific);
        out.continuations.append(&mut p.continuations);
        out.guaranteed.append(&mut p.guaranteed);
        out.narrower.append(&mut p.narrower);
        out.rows += p.rows;
        out.type1 += p.type1;
        out.type1_unknown += p.type1_unknown;
        out.other_type += p.other_type;
        out.malformed += p.malformed;
        out.type2_unknown_stop += p.type2_unknown_stop;
        out.type4 += p.type4;
        out.cont_unknown_trip += p.cont_unknown_trip;
        out.cont_unknown_service += p.cont_unknown_service;
    }
    Ok(out)
}

/// (start, end, headway) windows per template trip row.
fn parse_frequencies(buf: &[u8], trips: &FxHashMap<&[u8], u32>, rep: &mut ImportReport) -> Result<FxHashMap<u32, Vec<(i32, i32, u32)>>> {
    let mut t = Table::new("frequencies.txt", buf, b',')?;
    let (c_trip, c_start, c_end, c_head) = (t.col("trip_id")?, t.col("start_time")?, t.col("end_time")?, t.col("headway_secs")?);
    let mut out: FxHashMap<u32, Vec<(i32, i32, u32)>> = FxHashMap::default();
    while t.next() {
        rep.frequency_rows += 1;
        let Some(&trip) = trips.get(t.get(c_trip)) else {
            rep.frequency_unknown_trip += 1;
            continue;
        };
        match (csv::parse_time(t.get(c_start)), csv::parse_time(t.get(c_end)), csv::parse_u32(t.get(c_head))) {
            (Some(s), Some(e), Some(h)) if h > 0 && e >= s => out.entry(trip).or_default().push((s, e, h)),
            _ => rep.frequency_malformed += 1,
        }
    }
    Ok(out)
}

/// Departures of one frequency window. The national feed gives the last
/// departure as `end_time` (windows such as 11:46–13:14 followed by 13:15–…,
/// every window a whole number of headways), so the end is inclusive. When
/// the coarser materialisation grid misses that last real departure, it is added.
pub(crate) fn frequency_departures(start: i32, end: i32, headway: u32, min_headway: u32) -> Option<Vec<i32>> {
    let step = headway.max(min_headway).max(1) as i64;
    let span = end as i64 - start as i64;
    if span / step > MAX_FREQ_TRIPS_PER_ROW {
        return None;
    }
    let mut out: Vec<i32> = (0..=span / step).map(|k| (start as i64 + k * step) as i32).collect();
    if span % step != 0 && span % headway as i64 == 0 {
        out.push(end);
    }
    Some(out)
}

pub(crate) fn fmt_hms(secs: i32) -> String {
    format!("{:02}:{:02}:{:02}", secs / 3600, secs / 60 % 60, secs % 60)
}

// ---------------------------------------------------------------------------
// Stops and stations
// ---------------------------------------------------------------------------

/// `ch:1:sloid:<stop>:<area>:<edge>` – the id names an edge, not just the stop.
fn sloid_is_edge(sloid: &str) -> bool {
    sloid.strip_prefix("ch:1:sloid:").is_some_and(|rest| rest.bytes().filter(|&c| c == b':').count() >= 2)
}

/// What `build_stops` knows beside the stops and stations themselves (the timetable's side arrays).
struct StopSides {
    /// Per stop: where its position comes from.
    sources: Vec<PosSource>,
    /// Per station: its registry key and its country.
    keys: Vec<(String, [u8; 2])>,
}

/// A station's registry key and country (`Timetable::station_keys`, `station_country`): from the SLOID the feed gives
/// its row, else from its id (`Parentch:1:sloid:7000`), else, for a Swiss DiDok number, the SLOID that number is
/// (8507000 is `ch:1:sloid:7000`); a station abroad the feed knows by number has no key, and its number's country.
fn station_key(row: &StopRow) -> (String, [u8; 2]) {
    for id in [row.orig.as_str(), row.id.as_str()] {
        let (key, country) = station_key_of(id, 0);
        if !key.is_empty() {
            return (key, country);
        }
    }
    if (8_500_001..8_600_000).contains(&row.didok) {
        return (format!("ch:1:sloid:{}", row.didok - 8_500_000), *b"ch");
    }
    (String::new(), uic_country(row.didok))
}

fn build_stops(rows: &[StopRow], used: &[bool], atlas: &Atlas, rep: &mut ImportReport) -> (Vec<Station>, Vec<Stop>, Vec<u32>, StopSides) {
    let key = |r: usize| if rows[r].parent != NONE { rows[r].parent as usize } else { r };
    let mut order: Vec<(usize, usize)> = (0..rows.len()).filter(|&r| used[r]).map(|r| (key(r), r)).collect();
    order.sort_unstable();
    let mut stations: Vec<Station> = Vec::new();
    let mut stops: Vec<Stop> = Vec::with_capacity(order.len());
    // where each stop's position comes from (Timetable::stop_source)
    let mut sources: Vec<PosSource> = Vec::with_capacity(order.len());
    let mut keys: Vec<(String, [u8; 2])> = Vec::new();
    let mut stop_of_row = vec![NONE; rows.len()];
    let mut last_key = usize::MAX;
    for &(k, r) in &order {
        if k != last_key {
            last_key = k;
            let p = &rows[k];
            let pos = if p.pos.is_none() { rows[r].pos } else { p.pos };
            stations.push(Station { gtfs_id: p.id.clone(), name: p.name.clone(), pos, didok: p.didok, stops: Vec::new(), weight: 0, modes: 0 });
            keys.push(station_key(p));
        }
        let station = stations.len() as u32 - 1;
        let st_pos = stations[station as usize].pos;
        let row = &rows[r];
        let gtfs_pos = if row.pos.is_none() { st_pos } else { row.pos };
        let point = if row.orig.is_empty() { None } else { atlas.points.get(row.orig.as_str()) };

        // Label: the sign text. platform_code first, the registry designation
        // otherwise; never anything derived from ids or operational codes.
        let designation = point.map(|p| p.designation.as_str()).filter(|d| !d.is_empty());
        let (mut label, mut sectors) = (String::new(), String::new());
        if row.code.is_empty() {
            if let Some(d) = designation {
                label = d.to_string();
                rep.stops_label_atlas += 1;
            }
        } else {
            rep.stops_label_gtfs += 1;
            match atlas::split_track_sectors(&row.code) {
                // A registry edge that is itself called "2A" is not track 2, sector A.
                Some((track, sect)) if designation != Some(row.code.as_str()) => {
                    label = track.to_string();
                    sectors = sect.to_string();
                }
                _ => label = row.code.clone(),
            }
        }

        let is_edge = !row.is_parent && (point.is_some() || sloid_is_edge(&row.orig) || !row.code.is_empty());
        let mut source = PosSource::Feed;
        let (pos, precision) = if !is_edge {
            rep.stops_precision_station += 1;
            rep.stops_pos_gtfs += 1;
            (gtfs_pos, Precision::Station)
        } else {
            if point.is_none() && sloid_is_edge(&row.orig) {
                rep.stops_edge_not_in_atlas += 1;
            }
            let sector_pos = if sectors.is_empty() { None } else { atlas.sector_centroid(&row.orig, &sectors) };
            if !sectors.is_empty() {
                rep.stops_with_sectors += 1;
                rep.stops_sectors_without_points += sector_pos.is_none() as u64;
            }
            let pos = if let Some((p, sibling)) = sector_pos {
                rep.stops_pos_sectors += 1;
                rep.stops_pos_sectors_sibling += sibling as u64;
                source = PosSource::Atlas;
                p
            } else if let Some(p) = point.and_then(|p| p.pos) {
                rep.stops_pos_atlas += 1;
                source = PosSource::Atlas;
                let moved = p.dist_m(&gtfs_pos);
                rep.stops_atlas_vs_gtfs_over_5m += (moved > 5.0) as u64;
                rep.stops_atlas_vs_gtfs_over_50m += (moved > 50.0) as u64;
                p
            } else {
                rep.stops_pos_gtfs += 1;
                gtfs_pos
            };
            if !st_pos.is_none() && pos.dist_m(&st_pos) > 1.0 {
                rep.stops_precision_edge += 1;
                (pos, Precision::Edge)
            } else {
                rep.stops_precision_edge_at_station += 1;
                (pos, Precision::EdgeAtStation)
            }
        };
        let idx = stops.len() as u32;
        stop_of_row[r] = idx;
        stations[station as usize].stops.push(idx);
        sources.push(source);
        stops.push(Stop {
            gtfs_id: row.id.clone(),
            sloid: row.orig.clone(),
            station,
            pos,
            label,
            sectors,
            precision,
            compass: point.map(|p| p.compass).unwrap_or(-1),
            access: atlas.access.get(row.orig.as_str()).copied().unwrap_or(QuayAccess::Unknown),
            modes: 0,
        });
    }
    // Parent rows (and parentless stops) no trip ever calls at.
    let mut has_stop = vec![false; rows.len()];
    for &(k, _) in &order {
        has_stop[k] = true;
    }
    rep.stations_without_stops = (0..rows.len()).filter(|&r| rows[r].parent == NONE && !has_stop[r]).count() as u64;
    (stations, stops, stop_of_row, StopSides { sources, keys })
}

// ---------------------------------------------------------------------------
// One feed, read
// ---------------------------------------------------------------------------

/// A feed as read: its tables in the feed's own numbers (rows of its files), and its stop times in compact form
/// (`crate::runs`). Nothing here knows of other feeds.
pub(crate) struct FeedData {
    pub version: String,
    /// The first and the last service date it covers.
    pub start: Date,
    pub end: Date,
    pub agencies: Vec<Agency>,
    /// How many of them `agency.txt` lists (the rest were found in routes).
    pub listed_agencies: usize,
    pub lines: Vec<Line>,
    pub stop_rows: Vec<StopRow>,
    /// Per stop row: a stop time names it.
    pub used: Vec<bool>,
    pub cal: Calendar,
    /// `trips.txt`, which the trip rows' texts point into.
    pub trips_buf: Vec<u8>,
    pub trip_rows: Vec<TripRow>,
    pub runs: Runs,
    /// (start, end, headway) windows per template trip row.
    pub freq: FxHashMap<u32, Vec<(i32, i32, u32)>>,
    pub raw_tf: RawTransfers,
}

/// Reads a feed. Rows that reference unknown ids are skipped; a missing member or column is an error.
pub(crate) fn read_feed(zip: &Path, rep: &mut ImportReport) -> Result<FeedData> {
    let mut ar = zipio::open(zip)?;
    for m in ["agency.txt", "routes.txt", "trips.txt", "stops.txt", "stop_times.txt"] {
        if !zipio::has(&ar, m) {
            bail!("{}: GTFS archive has no member {m}", zip.display());
        }
    }
    if !zipio::has(&ar, "calendar.txt") && !zipio::has(&ar, "calendar_dates.txt") {
        bail!("{}: GTFS archive has neither calendar.txt nor calendar_dates.txt", zip.display());
    }
    let n_workers = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4).saturating_sub(2).clamp(1, 48);

    std::thread::scope(|s| -> Result<FeedData> {
        let mut ph = Phases { last: Instant::now() };

        // Inflating stop_times is the one thing that cannot be parallelised,
        // so it starts first and runs ahead into a bounded queue while the
        // tables its parsers need are being built.
        let (tx, rx) = sync_channel(stop_times::CHANNEL_CAP);
        let (cols_tx, cols_rx) = channel();
        let h_st = s.spawn(move || stop_times::inflate(zip, tx, cols_tx));
        let h_trips = s.spawn(move || zipio::read_path(zip, "trips.txt"));
        let h_cd = s.spawn(move || zipio::read_path_opt(zip, "calendar_dates.txt"));
        let h_tf = s.spawn(move || zipio::read_path_opt(zip, "transfers.txt"));

        let agency_buf = zipio::read(&mut ar, "agency.txt")?;
        let routes_buf = zipio::read(&mut ar, "routes.txt")?;
        let stops_buf = zipio::read(&mut ar, "stops.txt")?;
        let calendar_buf = zipio::read_opt(&mut ar, "calendar.txt")?;
        let freq_buf = zipio::read_opt(&mut ar, "frequencies.txt")?;
        let feed_buf = zipio::read_opt(&mut ar, "feed_info.txt")?;
        let levels = match zipio::read_opt(&mut ar, "levels.txt")? {
            Some(buf) => parse_levels(&buf).unwrap_or_default(),
            None => FxHashMap::default(),
        };

        let (mut agencies, mut agency_ids) = parse_agencies(&agency_buf, rep)?;
        let listed_agencies = agencies.len();
        let (lines, route_ids) = parse_routes(&routes_buf, &mut agencies, &mut agency_ids, rep)?;
        let (stop_rows, stop_map) = parse_stops(&stops_buf, &levels, rep)?;
        ph.mark(rep, "agency, routes, stops");

        let cd_buf = wait(h_cd, "calendar_dates.txt")?;
        let (version, start, end) = feed_range(feed_buf.as_deref(), calendar_buf.as_deref(), cd_buf.as_deref())?;
        let mut cal = Calendar::new(start, end)?;
        if let Some(buf) = &calendar_buf {
            parse_calendar(buf, &mut cal, rep)?;
        }
        if let Some(buf) = &cd_buf {
            parse_calendar_dates(buf, &mut cal, rep)?;
        }
        drop(cd_buf);
        ph.mark(rep, "calendar, calendar_dates");

        let trips_buf = wait(h_trips, "trips.txt")?;
        let trip_rows = parse_trips(&trips_buf, &route_ids, &cal.ids, rep)?;
        let n_trips = trip_rows.len();
        let mut trip_map: FxHashMap<&[u8], u32> = FxHashMap::default();
        trip_map.reserve(n_trips);
        rep.trip_rows_per_service = vec![0; cal.n_services()];
        for (i, t) in trip_rows.iter().enumerate() {
            rep.trip_rows_per_service[t.service as usize] += 1;
            match trip_map.entry(t.id.raw(&trips_buf)) {
                std::collections::hash_map::Entry::Occupied(_) => rep.trips_duplicate_id += 1,
                std::collections::hash_map::Entry::Vacant(e) => {
                    e.insert(i as u32);
                }
            }
        }
        ph.mark(rep, "trips");

        // ---- stop_times: trip by trip into compact runs ----------------------
        // (a stop time at an entrance or a passage: at its station, else nowhere)
        let instead: Vec<u32> = stop_rows
            .iter()
            .enumerate()
            .map(|(r, row)| match (row.no_call, row.parent) {
                (false, _) => r as u32,
                (true, p) if p != NONE && stop_rows[p as usize].is_parent => p,
                (true, _) => NONE,
            })
            .collect();
        let cols = match cols_rx.recv() {
            Ok(c) => c,
            Err(_) => {
                // The inflater stopped before it got to the header: report why.
                drop(rx);
                wait(h_st, "stop_times.txt")?;
                bail!("stop_times.txt: no header");
            }
        };
        let (mut st_stats, comp, (raw_tf, freq)) = stop_times::parse(
            rx,
            &cols,
            &trip_map,
            &stop_map,
            n_workers,
            Compactor::new(n_trips, stop_rows.len()).instead(instead.clone()),
            |c, rows| {
                c.push(rows);
                !c.messy()
            },
            // Meanwhile, on this thread: the other files that need the trip table.
            || -> Result<_> {
                let tf_buf = wait(h_tf, "transfers.txt")?;
                let raw_tf = match &tf_buf {
                    Some(buf) => parse_transfers(buf, &stop_map, &route_ids, &trip_map, &cal.ids)?,
                    None => RawTransfers::default(),
                };
                let freq = match &freq_buf {
                    Some(buf) => parse_frequencies(buf, &trip_map, rep)?,
                    None => FxHashMap::default(),
                };
                Ok((raw_tf, freq))
            },
        )?;
        rep.stop_times_bytes = wait(h_st, "stop_times.txt")?;
        let (runs, used, stats) = match comp.finish() {
            Some(x) => x,
            None => {
                // Not grouped by trip and ordered by sequence: read once more, all rows at once, and sort.
                rep.stop_times_resorted = true;
                let (tx, rx) = sync_channel(stop_times::CHANNEL_CAP);
                let (cols_tx, cols_rx) = channel();
                let h_st = s.spawn(move || stop_times::inflate(zip, tx, cols_tx));
                let cols = cols_rx.recv().map_err(|_| anyhow!("stop_times.txt: no header"))?;
                let (stats, mut rows, ()) = stop_times::parse(
                    rx,
                    &cols,
                    &trip_map,
                    &stop_map,
                    n_workers,
                    Vec::new(),
                    |v: &mut Vec<StRow>, rows| {
                        v.extend_from_slice(rows);
                        true
                    },
                    || Ok(()),
                )?;
                wait(h_st, "stop_times.txt")?;
                st_stats = stats;
                if rows.len() >= u32::MAX as usize {
                    bail!("stop_times.txt has {} usable rows out of order; more than 4 billion are not supported", rows.len());
                }
                let before = rows.len();
                rows.retain(|r| instead[r.stop as usize] != NONE);
                let left_out = (before - rows.len()) as u64;
                let mut moved = 0u64;
                for r in rows.iter_mut().filter(|r| instead[r.stop as usize] != r.stop) {
                    r.stop = instead[r.stop as usize];
                    moved += 1;
                }
                let grouped = patterns::group_rows(&mut rows, n_trips);
                rep.stop_times_duplicate_seq = grouped.duplicate_seq;
                let mut c = Compactor::new(n_trips, stop_rows.len());
                (c.stats.calls_not_at_a_stop, c.stats.calls_at_the_station) = (left_out, moved);
                for t in 0..n_trips {
                    if grouped.len[t] > 0 {
                        c.add_trip(t as u32, &mut rows[grouped.first[t] as usize..(grouped.first[t] + grouped.len[t]) as usize]);
                    }
                }
                c.finish().ok_or_else(|| anyhow!("stop_times.txt: rows out of order after sorting"))?
            }
        };
        rep.stop_time_rows = st_stats.rows;
        rep.stop_times_malformed = st_stats.malformed;
        rep.stop_times_unknown_trip = st_stats.unknown_trip;
        rep.stop_times_unknown_stop = st_stats.unknown_stop;
        rep.stop_times_not_a_stop = stats.calls_not_at_a_stop;
        rep.stop_times_at_station = stats.calls_at_the_station;
        rep.times_interpolated = stats.norm.interpolated;
        rep.times_clamped = stats.norm.clamped;
        rep.trips_no_times = stats.norm.trips_no_times;
        rep.trips_single_stop = stats.trips_single_stop;
        rep.trips_too_long = stats.trips_too_long;
        rep.trips_without_stop_times = stats.trips_without_stop_times;
        ph.mark(rep, "stop_times (inflate + parse + compact), transfers");
        drop(trip_map);
        drop(stop_map);
        Ok(FeedData { version, start, end, agencies, listed_agencies, lines, stop_rows, used, cal, trips_buf, trip_rows, runs, freq, raw_tf })
    })
}

// ---------------------------------------------------------------------------
// The pipeline
// ---------------------------------------------------------------------------

/// Trains of a feed whose routes are named by something else than what the trains are (ÖBB: route "A11", trips
/// "RJX 162", "NJ 466", "D 1130" on it): each kind of train on a route becomes a line of its own, named by the
/// kind, as the Swiss feed has them ("RJX"). A trip's kind is the letters its `trip_short_name` begins with, before
/// the number; a route whose own name begins with them is left alone ("S1", trips "S1 20341"). Returns the lines
/// made.
/// Leaves out the calls no vehicle can make ([`crate::runs::possible_calls`]): of a feed whose stop rows are not
/// all where its trips go. DELFI's are not: it has stops at 0° N 25° W, and stop times of buses in the Harz at a
/// stop in Einbeck, 56 km off, a minute from the stops before and after. Counted in the report; a trip left with
/// fewer than two calls is no trip.
fn drop_impossible_calls(data: &mut FeedData, rep: &mut ImportReport) {
    use crate::runs::{call_stop, impossible, possible_calls, HOP_FAR_M};
    // per sequence: has it a hop long enough at all (few have: most trips are buses)
    let mut far: Vec<Option<bool>> = vec![None; data.runs.seqs.len()];
    let mut touched = vec![false; data.stop_rows.len()];
    let (mut pos, mut calls, mut rel): (Vec<LatLon>, Vec<u64>, Vec<i32>) = (Vec::new(), Vec::new(), Vec::new());
    for t in 0..data.runs.seq.len() as u32 {
        let s = data.runs.seq[t as usize] as usize;
        if s == NONE as usize || s >= far.len() {
            continue;
        }
        let rows = &data.stop_rows;
        let all = data.runs.calls(t);
        let is_far = *far[s].get_or_insert_with(|| all.windows(2).any(|w| impossible(rows[call_stop(w[0]) as usize].pos, rows[call_stop(w[1]) as usize].pos, 0)));
        if !is_far {
            continue;
        }
        pos.clear();
        pos.extend(all.iter().map(|&c| rows[call_stop(c) as usize].pos));
        let (times, start) = data.runs.times(t);
        let Some(keep) = possible_calls(&pos, times) else { continue };
        rep.calls_impossible += (all.len() - keep.len()) as u64;
        rep.trips_with_impossible_calls += 1;
        for i in (0..all.len()).filter(|i| !keep.contains(i)) {
            touched[call_stop(all[i]) as usize] = true;
            if rep.impossible_examples.len() < 12 && !rep.impossible_examples.iter().any(|e| e.starts_with(&rows[call_stop(all[i]) as usize].id)) {
                let row = &rows[call_stop(all[i]) as usize];
                let near = &rows[call_stop(all[if i > 0 { i - 1 } else { 1 }]) as usize];
                rep.impossible_examples.push(format!("{} \"{}\", {:.0} km from \"{}\"", row.id, row.name, row.pos.dist_m(&near.pos) / 1000.0, near.name));
            }
        }
        if keep.len() < 2 {
            rep.trips_impossible += 1;
            data.runs.set(t, None);
            continue;
        }
        let first = times[2 * keep[0]];
        calls.clear();
        rel.clear();
        for &i in &keep {
            calls.push(all[i]);
            rel.extend([times[2 * i] - first, times[2 * i + 1] - first]);
        }
        data.runs.set(t, Some((&calls, &rel, start + first)));
    }
    if rep.calls_impossible == 0 {
        return;
    }
    // a stop row no trip calls at any more is no stop
    let mut still = vec![false; data.stop_rows.len()];
    let mut seen = vec![false; data.runs.seqs.len()];
    for t in 0..data.runs.seq.len() as u32 {
        let s = data.runs.seq[t as usize];
        if s != NONE && !std::mem::replace(&mut seen[s as usize], true) {
            for &c in data.runs.calls(t) {
                still[call_stop(c) as usize] = true;
            }
        }
    }
    for r in 0..touched.len() {
        if touched[r] && !still[r] {
            data.used[r] = false;
            rep.stops_only_impossible += 1;
        }
    }
    let _ = HOP_FAR_M;
}

fn lines_by_train_kind(data: &mut FeedData) -> usize {
    let mut made: FxHashMap<(u32, String), u32> = FxHashMap::default();
    for t in 0..data.trip_rows.len() {
        let route = data.trip_rows[t].route;
        if data.lines[route as usize].mode != Mode::Rail {
            continue;
        }
        let short = data.trip_rows[t].short.text(&data.trips_buf);
        let short = short.trim();
        let letters = short.chars().take_while(|c| c.is_alphabetic()).count();
        let kind: String = short.chars().take(letters).flat_map(|c| c.to_uppercase()).collect();
        let rest = short.chars().nth(letters);
        if !(1..=4).contains(&letters) || !rest.is_some_and(|c| c == ' ' || c.is_ascii_digit()) {
            continue;
        }
        if data.lines[route as usize].name.to_uppercase().starts_with(&kind) {
            continue;
        }
        let lines = &mut data.lines;
        let line = *made.entry((route, kind.clone())).or_insert_with(|| {
            let of = lines[route as usize].clone();
            lines.push(Line { name: kind.clone(), category: kind.clone(), ..of });
            lines.len() as u32 - 1
        });
        data.trip_rows[t].route = line;
    }
    made.len()
}

/// A feed's stops and stations go into the timetable: the Swiss feed's as they are, any other's joined to those
/// that are there ([`stations`]). Returns the feed as the join sees it.
#[allow(clippy::too_many_arguments)]
fn place_feed<'a>(
    b: &mut Builder,
    places: &mut Places,
    done: &mut Vec<FeedCtx<'a>>,
    input: &'a FeedInput,
    data: &'a FeedData,
    svc_base: u32,
    owns: &[Vec<[u8; 2]>],
    atlas: Option<Atlas>,
    overrides: &Overrides,
    rep: &mut ImportReport,
) -> Result<Vec<u32>> {
    let f = done.len() as FeedIdx;
    let (first_station, first_stop) = (b.stations.len(), b.stops.len());
    let (stop_of_row, station_of_row, trips) = match input.kind {
        FeedKind::Swiss => {
            let atlas = atlas.unwrap_or_default();
            rep.atlas_boarding_points = atlas.points.len() as u64;
            rep.atlas_missing_files = atlas.missing.clone();
            let (stations, stops, stop_of_row, sides) = build_stops(&data.stop_rows, &data.used, &atlas, rep);
            b.stop_feed = vec![f; stops.len()];
            b.station_feed = vec![f; stations.len()];
            b.stop_source = sides.sources;
            b.station_keys = sides.keys;
            // the registry's sector signs: on the first boarding point with the id they hang on
            let mut first: FxHashMap<&str, u32> = FxHashMap::default();
            for (i, s) in stops.iter().enumerate().filter(|(_, s)| !s.sloid.is_empty()) {
                first.entry(s.sloid.as_str()).or_insert(i as u32);
            }
            for (sloid, signs) in &atlas.sectors {
                let Some(&stop) = first.get(sloid.as_str()) else { continue };
                for (sign, pos) in signs.iter().filter(|(sign, _)| sign.is_ascii() && sign.len() <= 4) {
                    let mut name = [0u8; 4];
                    name[..sign.len()].copy_from_slice(sign.as_bytes());
                    b.sector_points.push(SectorPoint { stop, pos: *pos, name });
                }
            }
            b.sector_points.sort_unstable_by_key(|p| (p.stop, p.name, p.pos.lat, p.pos.lon));
            drop(first);
            b.stations = stations;
            b.stops = stops;
            places.index(b, first_station, first_stop);
            let station_of_row = stop_of_row.iter().map(|&s| if s == NONE { NONE } else { b.stops[s as usize].station }).collect();
            (stop_of_row, station_of_row, None)
        }
        FeedKind::Ifopt => {
            let registry: Box<dyn Registry> = match &input.registry {
                Some(p) => Box::new(Zhv::load(p)?),
                None => Box::new(NoRegistry),
            };
            let prefix = if f == 0 { String::new() } else { format!("{}:", input.id) };
            let local = ifopt::resolve(&prefix, &data.stop_rows, &data.used, registry.as_ref(), rep);
            drop(registry);
            // while its stations are joined, those not yet joined are numbered past the timetable's
            let n_there = b.stations.len() as u32;
            let station_of = |target: &[Option<(u32, How)>]| -> Vec<u32> {
                local.stop_of_row.iter().map(|&s| if s == NONE { NONE } else { let l = local.stops[s as usize].station; target[l as usize].map_or(n_there + l, |t| t.0) }).collect()
            };
            let mut target: Vec<Option<(u32, How)>> = vec![None; local.stations.len()];
            let mut ctx = FeedCtx { idx: f, id: &input.id, kind: input.kind, owns: owns[f as usize].clone(), data, svc_base, station_of_row: station_of(&target), trips: TripIndex::new(data, &station_of(&target)) };
            if f > 0 {
                let rail = stations::rail_stations(&ctx, n_there as usize + local.stations.len());
                // (a train station: trains call there, or its registry says it has tracks)
                let rail: Vec<bool> = rail[n_there as usize..].iter().zip(&local.stations).map(|(r, ls)| *r || ls.tracks).collect();
                let rail = rail.as_slice();
                let own = stations::Owners { f, owns };
                target = stations::by_key_and_name(b, places, own, &local, rail, overrides);
                // (before the calls: where this feed has one station for the trains and the buses in front and
                // the timetable two, the buses' calls would give it to the bus stop)
                stations::by_place(b, places, own, &local, rail, n_there, &mut target, overrides);
                // the stations the same journeys call at: found with what is joined so far, twice over
                for _ in 0..3 {
                    ctx.station_of_row = station_of(&target);
                    ctx.trips.set_stations(data, &ctx.station_of_row);
                    done.push(ctx);
                    let soft = stations::near_rail(b, places, own, &local, rail, n_there, &target);
                    let pairs = pairs::find(b, done, Some(f), Some(&soft), &mut PairStats::default());
                    let made = stations::by_calls(b, places, own, done, &pairs, &local, n_there, &mut target, overrides);
                    ctx = done.pop().expect("pushed above");
                    if made == 0 {
                        break;
                    }
                }
                stations::by_place(b, places, own, &local, rail, n_there, &mut target, overrides);
            }
            let (stop_of_row, station_of_row) = stations::place(b, places, f, owns, local, &target);
            (stop_of_row, station_of_row, Some(ctx.trips))
        }
    };
    let trips = match trips {
        Some(mut t) => {
            t.set_stations(data, &station_of_row);
            t
        }
        None => TripIndex::new(data, &station_of_row),
    };
    let ctx = FeedCtx { idx: f, id: &input.id, kind: input.kind, owns: owns[f as usize].clone(), data, svc_base, station_of_row, trips };
    places.mark_rail(&ctx);
    places.feeds_at.resize(b.stations.len(), 0);
    for &st in ctx.station_of_row.iter().filter(|&&st| st != NONE) {
        places.feeds_at[st as usize] |= 1 << f;
    }
    done.push(ctx);
    Ok(stop_of_row)
}

/// The trips of a feed after the join: as the feed gives them ([`assemble::units_of`]), but a cut trip is its
/// pieces, and the trip itself only on the days it still runs whole.
fn units_after_join(b: &mut Builder, f: FeedIdx, data: &mut FeedData, decided: &Decided, min_headway: u32, svc_base: u32, rep: &mut ImportReport) -> (Vec<Unit>, Vec<Piece>) {
    let mut units = assemble::units_of(data, min_headway, svc_base, rep);
    let pieces = &decided.pieces[f as usize];
    if decided.cuts.is_empty() {
        return (units, Vec::new());
    }
    let whole = &decided.whole[f as usize];
    units.retain_mut(|u| {
        if !decided.cuts.contains_key(&Tk { feed: f, row: u.src }) {
            return true;
        }
        match whole.get(&u.src) {
            Some(days) => {
                u.service = b.service_of(days);
                true
            }
            None => false,
        }
    });
    for (i, (pc, days)) in pieces.iter().enumerate() {
        let t = pc.src as usize;
        let calls: Vec<u64> = data.runs.calls(pc.src)[pc.from as usize..=pc.to as usize].to_vec();
        let (rel, start) = data.runs.times(pc.src);
        let base = rel[2 * pc.from as usize];
        let rel: Vec<i32> = rel[2 * pc.from as usize..2 * pc.to as usize + 2].iter().map(|r| r - base).collect();
        let (seq, rel) = data.runs.intern(&calls, &rel);
        units.push(Unit { src: pc.src, sub: i as u32 + 1, seq, rel, start: start + base, shift: 0, line: data.trip_rows[t].route, service: b.service_of(days), headway: 0, freq: false });
    }
    (units, pieces.iter().map(|p| p.0).collect())
}

/// What importing feeds made: the timetable, what was read, skipped and repaired in each feed (in the feeds'
/// order), and what the join did.
pub struct Imported {
    pub timetable: Timetable,
    pub reports: Vec<ImportReport>,
    pub join: JoinReport,
}

/// Imports the feeds into one timetable, the first one first. `today`: the day of the build, to say which feeds
/// have run out.
pub(crate) fn run_feeds(inputs: &[FeedInput], today: Option<Date>) -> Result<Imported> {
    let t_all = Instant::now();
    if inputs.is_empty() {
        bail!("no timetable feed to import");
    }
    if inputs.len() > 32 {
        bail!("{} feeds: more than 32 are not supported", inputs.len());
    }
    for (i, input) in inputs.iter().enumerate() {
        if input.kind == FeedKind::Swiss && i > 0 {
            bail!("feed {}: the Swiss feed is the first feed or none", input.id);
        }
        if inputs[..i].iter().any(|o| o.id == input.id) {
            bail!("feed {}: named twice", input.id);
        }
    }
    let n = inputs.len();
    let mut reps: Vec<ImportReport> = inputs.iter().map(|_| ImportReport::default()).collect();
    let mut jr = JoinReport::default();
    let tt = std::thread::scope(|s| -> Result<Timetable> {
        let first = &inputs[0];
        let atlas_dir = if first.kind == FeedKind::Swiss { first.registry.as_deref() } else { None };
        let h_atlas = s.spawn(move || atlas::load(atlas_dir));

        let mut ph = Phases { last: Instant::now() };
        let mut feeds: Vec<FeedData> = Vec::with_capacity(n);
        for (input, rep) in inputs.iter().zip(reps.iter_mut()) {
            let mut data = read_feed(&input.zip, rep).with_context(|| format!("feed {} ({})", input.id, input.zip.display()))?;
            if input.kind == FeedKind::Ifopt {
                drop_impossible_calls(&mut data, rep);
                let made = lines_by_train_kind(&mut data);
                if made > 0 {
                    rep.notes.push(format!("{made} lines made of routes that are not named by their trains' kind (the kind is in trip_short_name)"));
                }
            }
            feeds.push(data);
        }
        let (start, end) = (feeds.iter().map(|f| f.start).min().expect("a feed"), feeds.iter().map(|f| f.end).max().expect("a feed"));
        if end as i64 - start as i64 + 1 > MAX_FEED_DAYS {
            bail!("the feeds span {} .. {}: more than {MAX_FEED_DAYS} days are not supported", time::fmt_date(start), time::fmt_date(end));
        }
        let mut b = Builder::new(start, end);
        ph.last = Instant::now();
        let svc_base: Vec<u32> = feeds.iter().map(|data| b.add_services(&data.cal)).collect();
        let owns: Vec<Vec<[u8; 2]>> = inputs.iter().map(|i| i.countries.iter().filter(|c| c.len() == 2).map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect()).collect();
        let prefix: Vec<String> = inputs.iter().enumerate().map(|(f, i)| if f == 0 { String::new() } else { format!("{}:", i.id) }).collect();

        // ---- stops and stations, feed by feed
        let overrides = Overrides::checked_in();
        let mut places = Places::default();
        let mut ctxs: Vec<FeedCtx> = Vec::with_capacity(n);
        let mut stop_of_row: Vec<Vec<u32>> = Vec::with_capacity(n);
        let mut atlas = Some(wait(h_atlas, "atlas")?);
        for f in 0..n {
            let before = (b.stations.len(), b.stops.len());
            let stops = place_feed(&mut b, &mut places, &mut ctxs, &inputs[f], &feeds[f], svc_base[f], &owns, atlas.take(), &overrides, &mut reps[f])?;
            stop_of_row.push(stops);
            ph.mark(&mut reps[f], if f == 0 { "stops" } else { "stops, stations joined" });
            jr.feeds.push(FeedLine {
                id: inputs[f].id.clone(),
                name: inputs[f].name.clone(),
                start: feeds[f].start,
                end: feeds[f].end,
                expired: today.is_some_and(|t| t > feeds[f].end),
                stations: (b.stations.len() - before.0) as u64,
                stops: (b.stops.len() - before.1) as u64,
                joined: places.joined.get(f).copied().unwrap_or_default(),
                trips_read: ctxs[f].trips.mode.iter().filter(|&&m| m != UNUSABLE).count() as u64 + feeds[f].freq.len() as u64,
                calls_at_station: reps[f].stop_times_at_station,
                calls_left_out: reps[f].stop_times_not_a_stop,
                calls_impossible: reps[f].calls_impossible,
                trips_impossible: reps[f].trips_impossible,
                ..Default::default()
            });
        }

        // ---- the same journeys in two feeds, and who carries what
        let t_join = Instant::now();
        let decided = if n > 1 {
            let same_place = stations::near_other_feed(&b, &places);
            let pairs = pairs::find(&b, &ctxs, None, Some(&same_place), &mut jr.pairs);
            let country = |st: u32| b.station_keys[st as usize].1;
            cut::decide(&b, &ctxs, &pairs, &country)
        } else {
            Decided { pieces: vec![Vec::new()], whole: vec![FxHashMap::default()], ..Default::default() }
        };
        jr.unjoined(&b, &places, &ctxs, inputs, &owns);
        if n > 1 {
            ph.mark(&mut reps[0], "join: same journeys, cuts");
        }

        // ---- trips: the feeds' own, and the pieces of the cut ones (the feeds are changed for those: the join's
        // view of them is put aside meanwhile)
        let parts: Vec<CtxParts> = ctxs.into_iter().map(|c| c.parts()).collect();
        let mut added: Vec<Added> = Vec::with_capacity(n);
        let mut line_bases: Vec<u32> = Vec::with_capacity(n);
        for f in 0..n {
            let (units, pieces) = units_after_join(&mut b, f as FeedIdx, &mut feeds[f], &decided, inputs[f].min_headway_s, svc_base[f], &mut reps[f]);
            let lists = inputs[f].colours.iter().map(|c| Ok((c.id.clone(), crate::colours::List::load(c)?))).collect::<Result<Vec<_>>>()?;
            let (outside, counts) = crate::colours::line_colours(&feeds[f], &lists);
            let rep = &mut reps[f];
            rep.lines_own_colour = feeds[f].lines.iter().filter(|l| l.colors != [0; 8]).count() as u64;
            (rep.lines_listed_colour, rep.lines_colour_split, rep.rides_colour_unlisted) = (counts.listed, counts.split, counts.unlisted_rides);
            let line_base = b.add_lines(&feeds[f], &prefix[f], inputs[f].kind == FeedKind::Ifopt, &outside);
            line_bases.push(line_base);
            let (trips_before, pats_before) = (b.trips.len(), b.pats.len());
            added.push(b.add_trips(f as FeedIdx, &prefix[f], &feeds[f], &feeds[f].runs, units, &pieces, &stop_of_row[f], line_base, &mut reps[f])?);
            ph.mark(&mut reps[f], "patterns (group, sort, split), trips, times, strings");
            let line = &mut jr.feeds[f];
            line.trips = (b.trips.len() - trips_before) as u64;
            line.patterns = (b.pats.len() - pats_before) as u64;
            line.pieces = pieces.len() as u64;
            for (t, cut) in decided.cuts.iter().filter(|(t, _)| t.feed as usize == f) {
                let (whole, piece) = (decided.whole[f].contains_key(&t.row), cut.groups.iter().any(|g| g.segs.iter().any(|s| matches!(s, Seg::Kept { piece, .. } if *piece != NONE))));
                match (whole, piece) {
                    (_, true) => line.trips_cut += 1,
                    (true, false) => line.trips_fewer_days += 1,
                    (false, false) => line.trips_gone += 1,
                }
            }
        }

        // ---- transfers, continuations, aliases
        let ctxs: Vec<FeedCtx> = parts.into_iter().enumerate().map(|(f, p)| p.with(&inputs[f].id, &feeds[f])).collect();
        let res = Resolver::new(&b, &decided, &ctxs, &added);
        for f in 0..n {
            let links = match inputs[f].infer_continuations {
                false => Vec::new(),
                true => {
                    let ctx = &ctxs[f];
                    assemble::block_links(&feeds[f], &ctx.station_of_row, &|row| b.days(ctx.service(row)).to_vec())
                }
            };
            let links: Vec<(u32, u32, ServiceIdx)> = links.into_iter().map(|(x, y, days)| (x, y, b.service_of(&days))).collect();
            jr.feeds[f].block_links = links.len() as u64;
            b.add_transfers(&feeds[f], &stop_of_row[f], svc_base[f], line_bases[f], &FeedEnds { res: &res, feed: f as FeedIdx }, &links, &mut reps[f]);
            ph.mark(&mut reps[f], "transfers, continuations");
        }
        if n > 1 {
            (jr.continuations, jr.aliases) = b.add_join(&res);
            jr.call_stops = b.add_call_stops(&res, &stop_of_row);
        }
        // (after the join's own continuations, which it does not make twice)
        let infer: Vec<bool> = inputs.iter().map(|i| i.infer_continuations).collect();
        jr.chain_links = b.chain_trains(&infer);
        if n > 1 {
            let name = |f: u8| inputs[f as usize].id.clone();
            jr.joined = crate::join::report::by_pair_lines(&decided.joined, &name);
            jr.unclean = crate::join::report::by_pair_lines(&decided.unclean, &name);
            jr.unclean_examples = decided.unclean_examples.clone();
            jr.conflicts = decided.conflicts;
            jr.too_many_covers = decided.too_many_covers;
            jr.ends_given = decided.ends_given;
            jr.secs = t_join.elapsed().as_secs_f64();
        }
        drop(res);
        drop(ctxs);
        for (f, input) in inputs.iter().enumerate() {
            b.feeds.push(Feed {
                id: input.id.clone(),
                name: input.name.clone(),
                version: feeds[f].version.clone(),
                countries: input.countries.clone(),
                start_date: feeds[f].start,
                end_date: feeds[f].end,
                attribution: input.credit.clone(),
                timezone: input.timezone.clone(),
            });
            if jr.feeds[f].expired {
                jr.warnings.push(format!(
                    "feed {} ({}) ended on {}: its trips are in the timetable, but none runs today or later; fetch a current file",
                    input.id,
                    input.name,
                    time::fmt_date(feeds[f].end)
                ));
            }
        }
        let version = feeds[0].version.clone();
        drop(feeds);
        jr.stations = b.stations.len() as u64;
        jr.stops = b.stops.len() as u64;
        jr.station_aliases = b.station_aliases.len() as u64;
        jr.numbered(&b, &places, &owns);
        let feed_region: Vec<Option<&'static region::Region>> = inputs.iter().map(|i| region::of_feed(&i.id).map(|(r, _)| r)).collect();
        jr.inland = b.mark_inland(&feed_region);
        let tt = b.finish(version);
        ph.mark(&mut reps[0], "stop index, modes, weights");
        Ok(tt)
    })?;
    reps[0].total_secs = t_all.elapsed().as_secs_f64();
    Ok(Imported { timetable: tt, reports: reps, join: jr })
}

impl JoinReport {
    /// The stations one feed has in another feed's country that did not meet that feed's, though that feed has a
    /// train station within two kilometres (where it has none, it does not have the line: the Außerfern railway is
    /// in DELFI and not in ÖBB's feed).
    fn unjoined(&mut self, b: &Builder, places: &Places, ctxs: &[FeedCtx], inputs: &[FeedInput], owns: &[Vec<[u8; 2]>]) {
        if ctxs.len() < 2 {
            return;
        }
        // train departures a day per station
        let mut per_day = vec![0f64; b.stations.len()];
        for (f, ctx) in ctxs.iter().enumerate() {
            let days = (ctx.data.end - ctx.data.start + 1) as f64;
            let mut seq_days = vec![0u64; ctx.data.runs.seqs.len()];
            for (row, &m) in ctx.trips.mode.iter().enumerate() {
                if m == Mode::Rail as u8 {
                    seq_days[ctx.data.runs.seq[row] as usize] += crate::join::count_days(b.days(ctx.service(row as u32))) as u64;
                }
            }
            for (seq, &d) in seq_days.iter().enumerate().filter(|(_, &d)| d > 0) {
                let st = ctx.trips.seq_stations(seq as u32);
                for &s in &st[..st.len() - 1] {
                    per_day[s as usize] += d as f64 / days;
                }
            }
            let _ = f;
        }
        // the train stations of every feed, on a grid of about two kilometres
        let cell = |p: LatLon| ((p.lat_deg() * 50.0).floor() as i32, (p.lon_deg() * 50.0).floor() as i32);
        let mut grid: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
        for (st, station) in b.stations.iter().enumerate() {
            if places.rail[st] && !station.pos.is_none() {
                grid.entry(cell(station.pos)).or_default().push(st as u32);
            }
        }
        let mut found: Vec<Unjoined> = Vec::new();
        for (st, station) in b.stations.iter().enumerate() {
            let country = b.station_keys[st].1;
            let Some(owner) = (0..owns.len()).find(|&f| country[0] != 0 && owns[f].contains(&country)) else { continue };
            // (a station of a feed of that very country is not one abroad: where two feeds of a country name
            // their stations by the same registry, the key says whether they are one, and the local railways of
            // Austria's regional sets, the Traunseetram's Gmunden Seebahnhof, are in no other set)
            if owns[b.station_feed[st] as usize].contains(&country) {
                continue;
            }
            if places.feeds_at[st] & (1 << owner) != 0 || per_day[st] < crate::join::report::BUSY_PER_DAY || station.pos.is_none() {
                continue;
            }
            let (cy, cx) = cell(station.pos);
            let near = (cy - 1..=cy + 1).flat_map(|y| (cx - 1..=cx + 1).map(move |x| (y, x))).filter_map(|c| grid.get(&c)).flatten();
            if !near.into_iter().any(|&o| places.feeds_at[o as usize] & (1 << owner) != 0 && b.stations[o as usize].pos.dist_m(&station.pos) <= 2000.0) {
                continue;
            }
            found.push(Unjoined {
                id: station.gtfs_id.clone(),
                name: station.name.clone(),
                feed: inputs[b.station_feed[st] as usize].id.clone(),
                country: String::from_utf8_lossy(&country).into_owned(),
                per_day: per_day[st],
            });
        }
        found.sort_by(|a, b| b.per_day.partial_cmp(&a.per_day).expect("numbers").then_with(|| a.id.cmp(&b.id)));
        self.unjoined_busy = found.len() as u64;
        found.truncate(60);
        self.unjoined = found;
    }

    /// How many stations with trains have a UIC number, by country (of the countries a feed that is not the
    /// Swiss one owns).
    fn numbered(&mut self, b: &Builder, places: &Places, owns: &[Vec<[u8; 2]>]) {
        let mut by: std::collections::BTreeMap<[u8; 2], (u64, u64)> = std::collections::BTreeMap::new();
        for (st, station) in b.stations.iter().enumerate() {
            let country = b.station_keys[st].1;
            if !places.rail[st] || !owns.iter().skip(1).any(|o| o.contains(&country)) {
                continue;
            }
            let e = by.entry(country).or_default();
            e.0 += (station.didok != 0) as u64;
            e.1 += 1;
        }
        self.numbered = by.into_iter().map(|(c, (with, all))| (String::from_utf8_lossy(&c).into_owned(), with, all)).collect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates() {
        for s in ["19700101", "20251214", "20260228", "20261212", "20240229", "21000301", "19991231"] {
            assert_eq!(parse_ymd(s.as_bytes()), time::parse_date(s), "{s}");
        }
        assert_eq!(parse_ymd(b"19700101"), Some(0));
        assert_eq!(parse_ymd(b"20261212").unwrap() - parse_ymd(b"20251214").unwrap(), 363);
        assert_eq!(parse_ymd(b"2026121"), None);
        assert_eq!(parse_ymd(b"20261301"), None);
    }

    #[test]
    fn frequency_windows() {
        // Real headway kept when it is above the minimum; end inclusive.
        assert_eq!(frequency_departures(0, 3600, 1800, 300), Some(vec![0, 1800, 3600]));
        // "Continuous" 60 s service on a 300 s grid, last real departure kept.
        let d = frequency_departures(42360, 47640, 60, 300).unwrap(); // 11:46 – 13:14
        assert_eq!((d[0], d[1], d[d.len() - 2], d[d.len() - 1], d.len()), (42360, 42660, 47460, 47640, 19));
        assert_eq!(frequency_departures(0, 600, 60, 300), Some(vec![0, 300, 600]));
        assert_eq!(frequency_departures(0, 0, 60, 300), Some(vec![0]));
        assert_eq!(frequency_departures(0, 86_400 * 30, 1, 1), None);
    }

    #[test]
    fn modes() {
        assert_eq!(mode_of(109), Mode::Rail);
        assert_eq!(mode_of(116), Mode::RackRail);
        assert_eq!(mode_of(401), Mode::Metro);
        assert_eq!(mode_of(700), Mode::Bus);
        assert_eq!(mode_of(715), Mode::OnDemand);
        assert_eq!(mode_of(900), Mode::Tram);
        assert_eq!(mode_of(1000), Mode::Boat);
        assert_eq!(mode_of(1300), Mode::Cableway);
        assert_eq!(mode_of(1303), Mode::Lift);
        assert_eq!(mode_of(1400), Mode::Funicular);
        assert_eq!(mode_of(1500), Mode::OnDemand);
        assert_eq!(mode_of(202), Mode::Bus);
        assert!(sloid_is_edge("ch:1:sloid:7000:3:5") && sloid_is_edge("ch:1:sloid:73022::3"));
        assert!(!sloid_is_edge("ch:1:sloid:7000") && !sloid_is_edge("8014586") && !sloid_is_edge(""));
    }
}
