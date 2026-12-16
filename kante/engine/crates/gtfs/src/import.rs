//! The import pipeline: zip members → tables → patterns → `Timetable`.

use crate::atlas::{self, Atlas};
use crate::colours;
use crate::csv::{self, Field, Header, Table};
use crate::ifopt;
use crate::infra::{self, Infra};
use crate::join::cut::{self, Decided, FeedEnds, Resolver, Seg};
use crate::join::pairs::{self, PairStats};
use crate::join::report::{FeedLine, InlandLine, JoinReport, Unjoined};
use crate::join::stations::{self, How, Overrides, Places};
use crate::join::{CtxParts, FeedCtx, Grid, Tk, TripIndex, UNUSABLE};
use crate::patterns::{self, Unit};
use crate::registry::Zhv;
use crate::report::ImportReport;
use crate::runs::{call_flags, call_stop, Compactor, Runs};
use crate::stop_times::{self, StRow};
use crate::{zipio, FeedInput, FeedKind};
use anyhow::{anyhow, bail, Context, Result};
use kante_core::flat::Strs;
use kante_core::time::{self, Date, Secs};
use kante_core::*;
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::path::{Path, PathBuf};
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

/// Weight of one departure in `Station::weight`. Rail dominates so that the
/// railway station outranks the bus stops named after it.
fn mode_weight(m: Mode) -> f64 {
    match m {
        Mode::Rail => 10.0,
        Mode::RackRail => 5.0,
        Mode::Metro => 4.0,
        Mode::Boat => 3.0,
        Mode::Tram | Mode::Funicular => 2.0,
        Mode::Bus | Mode::Cableway | Mode::Lift | Mode::Other => 1.0,
        Mode::OnDemand => 0.5,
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
        let colors = colours::colors_of(t.get_opt(c_color), t.get_opt(c_text));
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
// Working model, string pool and timetable builder
// ---------------------------------------------------------------------------
// Stations, boarding points, agencies and lines while a timetable is being made: with their texts as their own.
// The timetable keeps them flat, their texts in one pool (`kante_core::Timetable::meta_strings`), so that it can
// be read in place. While feeds are joined a station changes its name and its id, and a stop is compared by its
// id: that is done on these, and `flatten` puts the texts into the pool at the end.

#[derive(Clone, Debug)]
pub(crate) struct Stop {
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

#[derive(Clone, Debug)]
pub(crate) struct Station {
    pub gtfs_id: String,
    pub name: String,
    pub pos: LatLon,
    pub didok: u32,
    pub stops: Vec<StopIdx>,
    pub weight: u32,
    pub modes: u16,
}

#[derive(Clone, Debug)]
pub(crate) struct Agency {
    pub gtfs_id: String,
    pub name: String,
}

#[derive(Clone, Debug)]
pub(crate) struct Line {
    pub gtfs_route_id: String,
    pub name: String,
    pub category: String,
    pub mode: Mode,
    pub route_type: u16,
    pub agency: u32,
    /// Its colour and the colour of text on it as `Timetable::line_colors` has them; zeros for none.
    pub colors: [u8; 8],
}

/// What [`flatten`] makes.
struct Flat {
    meta_strings: Strs,
    agencies: Vec<kante_core::Agency>,
    lines: Vec<kante_core::Line>,
    stations: Vec<kante_core::Station>,
    station_stops: Vec<Vec<StopIdx>>,
    stops: Vec<kante_core::Stop>,
    /// Per line, or empty when no line has a colour.
    line_colors: Vec<[u8; 8]>,
}

/// The four as the timetable has them. `listed_agencies`: how many agencies the first feed's `agency.txt` gave
/// (the rest were found in routes, or are other feeds').
///
/// The order of the texts in the pool is the order the import of one feed reads them in, which is what a timetable
/// of the Swiss feed alone must be, byte for byte: the listed agencies (id, name); route by route its agency where
/// that was not listed, then its id, name and category; boarding point by boarding point its station where that is
/// new (id, name), then its id, registry id, label and sectors.
fn flatten(
    agencies: Vec<Agency>,
    listed_agencies: usize,
    lines: Vec<Line>,
    stations: Vec<Station>,
    stops: Vec<Stop>,
) -> Flat {
    // The pool of the timetable's texts: each once, in the order they were first put in; index 0 is the empty one.
    let mut strs = Strs::new();
    strs.push("");
    let mut map: FxHashMap<String, StrIdx> = FxHashMap::default();
    let mut intern = |s: &str| -> StrIdx {
        if s.is_empty() {
            return 0;
        }
        if let Some(&i) = map.get(s) {
            return i;
        }
        let i = strs.len() as StrIdx;
        strs.push(s);
        map.insert(s.to_string(), i);
        i
    };
    for a in &agencies[..listed_agencies.min(agencies.len())] {
        intern(&a.gtfs_id);
        intern(&a.name);
    }
    for l in &lines {
        if l.agency as usize >= listed_agencies {
            if let Some(a) = agencies.get(l.agency as usize) {
                intern(&a.gtfs_id);
                intern(&a.name);
            }
        }
        intern(&l.gtfs_route_id);
        intern(&l.name);
        intern(&l.category);
    }
    let mut seen = vec![false; stations.len()];
    for s in &stops {
        let st = s.station as usize;
        if !std::mem::replace(&mut seen[st], true) {
            intern(&stations[st].gtfs_id);
            intern(&stations[st].name);
        }
        for t in [&s.gtfs_id, &s.sloid, &s.label, &s.sectors] {
            intern(t);
        }
    }
    // every text is in the pool now, but for what nothing refers to (an agency without routes)
    let flat_agencies = agencies.iter().map(|a| kante_core::Agency { gtfs_id: intern(&a.gtfs_id), name: intern(&a.name) }).collect();
    let line_colors = if lines.iter().any(|l| l.colors[0] != 0) { lines.iter().map(|l| l.colors).collect() } else { Vec::new() };
    let flat_lines = lines
        .iter()
        .map(|l| kante_core::Line { gtfs_route_id: intern(&l.gtfs_route_id), name: intern(&l.name), category: intern(&l.category), agency: l.agency, route_type: l.route_type, mode: l.mode, pad: 0 })
        .collect();
    let flat_stops = stops
        .iter()
        .map(|s| kante_core::Stop {
            gtfs_id: intern(&s.gtfs_id), sloid: intern(&s.sloid), station: s.station, pos: s.pos,
            label: intern(&s.label), sectors: intern(&s.sectors), compass: s.compass, modes: s.modes, precision: s.precision, access: s.access, pad: [0; 2],
        })
        .collect();
    let mut station_stops = Vec::with_capacity(stations.len());
    let flat_stations = stations
        .into_iter()
        .map(|s| {
            let flat = kante_core::Station { gtfs_id: intern(&s.gtfs_id), name: intern(&s.name), pos: s.pos, didok: s.didok, weight: s.weight, modes: s.modes, pad: 0 };
            station_stops.push(s.stops);
            flat
        })
        .collect();
    Flat { meta_strings: strs, agencies: flat_agencies, lines: flat_lines, stations: flat_stations, station_stops, stops: flat_stops, line_colors }
}

/// A piece of a trip the join cut (`crate::join`): the calls `from..=to` of trip row `src`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Piece {
    pub src: u32,
    pub from: u16,
    pub to: u16,
}

/// Where a feed's trips went.
pub(crate) struct Added {
    /// Per trip row: the trip it became (`NONE`: dropped, cut into pieces only, or a frequency template).
    pub final_of_src: Vec<u32>,
    /// Per piece: the trip it became.
    pub final_of_piece: Vec<u32>,
}

/// The days something holds, on the timetable's days (as a service's bits); `None`: whenever the trip runs.
pub(crate) type DaySet = Option<Vec<u64>>;

struct Pool<'a> {
    strings: &'a mut Vec<String>,
    map: FxHashMap<&'a [u8], u32>,
    buf: &'a [u8],
}

impl<'a> Pool<'a> {
    fn intern(&mut self, sp: Span) -> StrIdx {
        let raw = sp.raw(self.buf);
        if raw.is_empty() {
            return 0;
        }
        if let Some(&i) = self.map.get(raw) {
            return i;
        }
        let i = self.strings.len() as u32;
        self.strings.push(sp.text(self.buf));
        self.map.insert(raw, i);
        i
    }
    fn push(&mut self, s: String) -> StrIdx {
        self.strings.push(s);
        self.strings.len() as u32 - 1
    }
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
        let levels = zipio::read_opt(&mut ar, "levels.txt")?.and_then(|b| parse_levels(&b).ok()).unwrap_or_default();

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
        let instead: Vec<u32> = stop_rows.iter().enumerate().map(|(r, row)| match (row.no_call, row.parent) {
            (false, _) => r as u32,
            (true, p) if p != NONE && stop_rows[p as usize].is_parent => p,
            (true, _) => NONE,
        }).collect();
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
            rx, &cols, &trip_map, &stop_map, n_workers,
            Compactor::new(n_trips, stop_rows.len()).instead(instead.clone()),
            |c, rows| { c.push(rows); !c.messy() },
            // Meanwhile, on this thread: the other files that need the trip table.
            || -> Result<_> {
                let raw_tf = match wait(h_tf, "transfers.txt")? { Some(buf) => parse_transfers(&buf, &stop_map, &route_ids, &trip_map, &cal.ids)?, None => RawTransfers::default() };
                let freq = match &freq_buf { Some(buf) => parse_frequencies(buf, &trip_map, rep)?, None => FxHashMap::default() };
                Ok((raw_tf, freq))
            },
        )?;
        rep.stop_times_bytes = wait(h_st, "stop_times.txt")?;
        let (runs, used, stats) = match comp.finish() {
            Some(x) => x,
            None => {
                // Not grouped by trip and ordered by sequence: read once more, all rows at once, and sort.
                rep.stop_times_resorted = true;
                let ((tx, rx), (cols_tx, cols_rx)) = (sync_channel(stop_times::CHANNEL_CAP), channel());
                let h_st = s.spawn(move || stop_times::inflate(zip, tx, cols_tx));
                let cols = cols_rx.recv().map_err(|_| anyhow!("stop_times.txt: no header"))?;
                let (stats, mut rows, ()) = stop_times::parse(rx, &cols, &trip_map, &stop_map, n_workers, Vec::new(), |v: &mut Vec<StRow>, r| { v.extend_from_slice(r); true }, || Ok(()))?;
                wait(h_st, "stop_times.txt")?;
                st_stats = stats;
                if rows.len() >= u32::MAX as usize {
                    bail!("stop_times.txt has {} usable rows out of order; more than 4 billion are not supported", rows.len());
                }
                let before = rows.len();
                rows.retain(|r| instead[r.stop as usize] != NONE);
                let (left_out, mut moved) = ((before - rows.len()) as u64, 0u64);
                for r in rows.iter_mut().filter(|r| instead[r.stop as usize] != r.stop) {
                    r.stop = instead[r.stop as usize];
                    moved += 1;
                }
                let grouped = patterns::group_rows(&mut rows, n_trips);
                rep.stop_times_duplicate_seq = grouped.duplicate_seq;
                let mut c = Compactor::new(n_trips, stop_rows.len());
                (c.stats.calls_not_at_a_stop, c.stats.calls_at_the_station) = (left_out, moved);
                for t in (0..n_trips).filter(|&t| grouped.len[t] > 0) {
                    c.add_trip(t as u32, &mut rows[grouped.first[t] as usize..(grouped.first[t] + grouped.len[t]) as usize]);
                }
                c.finish().ok_or_else(|| anyhow!("stop_times.txt: rows out of order after sorting"))?
            }
        };
        (rep.stop_time_rows, rep.stop_times_malformed, rep.stop_times_unknown_trip, rep.stop_times_unknown_stop) = (st_stats.rows, st_stats.malformed, st_stats.unknown_trip, st_stats.unknown_stop);
        (rep.stop_times_not_a_stop, rep.stop_times_at_station, rep.times_interpolated, rep.times_clamped, rep.trips_no_times, rep.trips_single_stop, rep.trips_too_long, rep.trips_without_stop_times) = (stats.calls_not_at_a_stop, stats.calls_at_the_station, stats.norm.interpolated, stats.norm.clamped, stats.norm.trips_no_times, stats.trips_single_stop, stats.trips_too_long, stats.trips_without_stop_times);
        ph.mark(rep, "stop_times (inflate + parse + compact), transfers");
        drop((trip_map, stop_map));
        Ok(FeedData { version, start, end, agencies, listed_agencies, lines, stop_rows, used, cal, trips_buf, trip_rows, runs, freq, raw_tf })
    })
}

/// The timetable being made: every feed appends its stops, lines, patterns and trips to one [`Builder`], the first
/// feed first, so that its stops, stations, patterns and trips have the indices they have when it is alone
/// (kante/docs/JOIN.md, "Order"). A timetable of one feed is byte for byte what the importer of one feed made.
#[derive(Default)]
pub(crate) struct Builder {
    /// The days of the whole timetable: every feed's.
    pub start: Date,
    pub n_days: u32,
    pub words: usize,
    /// Service calendars, `words` each: the first feed's, then the next feed's, …, then the day sets the join made.
    pub bits: Vec<u64>,
    by_days: Option<FxHashMap<Vec<u64>, u32>>,
    pub agencies: Vec<Agency>,
    /// How many of them the first feed's `agency.txt` lists ([`flatten`]).
    listed_agencies: usize,
    pub lines: Vec<Line>,
    pub stations: Vec<Station>,
    pub stops: Vec<Stop>,
    pub stop_feed: Vec<FeedIdx>,
    pub stop_source: Vec<PosSource>,
    pub station_feed: Vec<FeedIdx>,
    /// Per station: its registry key and its country.
    pub station_keys: Vec<(String, [u8; 2])>,
    pub pats: Vec<Pattern>,
    pub pattern_stops: Vec<StopIdx>,
    pub pattern_flags: Vec<u8>,
    pub trips: Vec<Trip>,
    pub trip_times: Vec<TripTimes>,
    pub times: Vec<Secs>,
    pub strings: Vec<String>,
    pub continuations: Vec<Continuation>,
    pub official: Vec<OfficialTransfer>,
    pub guarantees: Vec<Guarantee>,
    pub trip_aliases: Vec<TripAlias>,
    /// The platforms other feeds name at calls (`Timetable::call_stops`).
    pub call_stops: Vec<CallStop>,
    pub station_aliases: Vec<StationAlias>,
    pub sector_points: Vec<SectorPoint>,
    /// The stops whose feed says which floor they are on, and the floor (`Timetable::stop_levels`).
    pub stop_levels: Vec<(StopIdx, i8)>,
    /// Names feeds give stations beside the one shown (`Timetable::station_names`): station, kind, feed, name.
    station_names: Vec<(StationIdx, u8, FeedIdx, String)>,
    /// Per station (as far as any has one): its town (`Timetable::station_towns`).
    station_towns: Vec<String>,
    pub feeds: Vec<Feed>,
    /// Per feed: the patterns it brought (`from..to`).
    feed_pats: Vec<(u32, u32)>,
}

/// The least time of a change at a stop that stands for a whole station, where its feed gives none: where trains
/// call, and elsewhere. DELFI's own `min_transfer_time` between the stops of a station is 300 s at the median of
/// the 6,796 stations trains call at and 180 s at the median of the 211,049 others, whatever the station's size
/// (kante/docs/JOIN.md, "Changes at a station without platforms").
const CHANGE_RAIL_S: u16 = 300;
const CHANGE_OTHER_S: u16 = 180;
/// A feed's own time counts up to this (DELFI has 24 rows of 99 minutes).
const CHANGE_MAX_S: u16 = 900;
/// A train may wait this long at the station where one feed's part of it ends and the other's begins.
const CHAIN_WAIT: i32 = 30 * 60;
/// A vehicle's next trip of the same block is one to stay seated into when it leaves within this time.
const BLOCK_WAIT: i32 = 15 * 60;

impl Builder {
    /// For feeds that cover `start..=end` between them.
    pub fn new(start: Date, end: Date) -> Builder {
        let n = (end - start + 1) as usize;
        Builder { start, n_days: n as u32, words: n.div_ceil(64), strings: vec![String::new()], ..Default::default() }
    }

    // ---- calendars

    pub fn n_services(&self) -> usize {
        self.bits.len() / self.words
    }

    #[inline]
    pub fn days(&self, svc: ServiceIdx) -> &[u64] {
        &self.bits[svc as usize * self.words..(svc as usize + 1) * self.words]
    }

    /// Adds a feed's services, in its order, each on the timetable's days; returns the number of its first.
    pub fn add_services(&mut self, cal: &Calendar) -> u32 {
        let (base, shift) = (self.n_services() as u32, (cal.start - self.start) as usize);
        if shift == 0 && cal.words == self.words {
            self.bits.extend_from_slice(&cal.bits);
            return base;
        }
        let at = self.bits.len();
        self.bits.resize(at + cal.n_services() * self.words, 0);
        for s in 0..cal.n_services() {
            let dst = &mut self.bits[at + s * self.words..at + (s + 1) * self.words];
            for (w, &word) in cal.bits[s * cal.words..(s + 1) * cal.words].iter().enumerate() {
                let mut x = word;
                while x != 0 {
                    let d = w * 64 + x.trailing_zeros() as usize + shift;
                    x &= x - 1;
                    dst[d >> 6] |= 1 << (d & 63);
                }
            }
        }
        base
    }

    /// The service that runs on exactly `days` (`words` long): one there is, else a new one.
    pub fn service_of(&mut self, days: &[u64]) -> ServiceIdx {
        debug_assert_eq!(days.len(), self.words);
        let words = self.words;
        let m = self.by_days.get_or_insert_with(|| {
            let mut m = FxHashMap::default();
            for s in 0..self.bits.len() / words {
                m.entry(self.bits[s * words..(s + 1) * words].to_vec()).or_insert(s as u32);
            }
            m
        });
        if let Some(&s) = m.get(days) {
            return s;
        }
        let s = (self.bits.len() / words) as u32;
        self.bits.extend_from_slice(days);
        m.insert(days.to_vec(), s);
        s
    }

    // ---- lines

    /// Adds a feed's agencies and lines; returns the number of its first line. `prefix`: what the ids of a feed
    /// that is not the first begin with (`Timetable::feed_scoped_id`). `categories`: the feed gives its lines no
    /// category (`route_desc`), so each gets one from its name and kind ([`category_of`]). A line keeps the colour
    /// its feed gives it, else has the one of `listed` (by line: the region's lists, `colours.rs`), else none.
    pub fn add_lines(&mut self, data: &FeedData, prefix: &str, categories: bool, listed: &[[u8; 8]]) -> u32 {
        let (agency_base, line_base) = (self.agencies.len() as u32, self.lines.len() as u32);
        if agency_base == 0 && line_base == 0 {
            self.listed_agencies = data.listed_agencies;
        }
        self.agencies.extend(data.agencies.iter().map(|a| Agency { gtfs_id: format!("{prefix}{}", a.gtfs_id), name: a.name.clone() }));
        self.lines.extend(data.lines.iter().enumerate().map(|(i, l)| Line {
            gtfs_route_id: format!("{prefix}{}", l.gtfs_route_id),
            agency: l.agency + agency_base,
            category: if categories { category_of(&l.name, l.route_type, l.mode) } else { l.category.clone() },
            colors: if l.colors != [0; 8] { l.colors } else { listed.get(i).copied().unwrap_or_default() },
            ..l.clone()
        }));
        line_base
    }

    // ---- trips

    /// The stops of a trip of the timetable.
    pub fn trip_stops(&self, t: TripIdx) -> &[StopIdx] {
        let pat = &self.pats[self.trips[t as usize].pattern as usize];
        &self.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }

    /// The running times of a trip of the timetable, and its start.
    pub fn trip_run(&self, t: TripIdx) -> (&[Secs], Secs) {
        let n = 2 * self.pats[self.trips[t as usize].pattern as usize].n_stops as usize;
        let TripTimes { off, start } = self.trip_times[t as usize];
        (&self.times[off as usize..off as usize + n], start)
    }

    fn describe(&self, t: TripIdx) -> String {
        let ((rel, start), st) = (self.trip_run(t), self.trip_stops(t));
        let name = |s: StopIdx| self.stations[self.stops[s as usize].station as usize].name.as_str();
        format!("{} [{} {} -> {} {}]", self.strings[self.trips[t as usize].gtfs_id as usize], fmt_hms(start + rel[1]), name(st[0]), fmt_hms(start + rel[rel.len() - 2]), name(st[st.len() - 1]))
    }

    /// Adds the trips of feed `f` (the next feed), as `units` say: groups them into patterns and appends patterns,
    /// trips, times and texts. `stop_of_row`: the feed's stop rows as stops of the timetable; `line_base`:
    /// [`Self::add_lines`]; `prefix`: what its trips' ids begin with.
    #[allow(clippy::too_many_arguments)]
    pub fn add_trips(&mut self, f: FeedIdx, prefix: &str, data: &FeedData, runs: &Runs, units: Vec<Unit>, pieces: &[Piece], stop_of_row: &[u32], line_base: u32, rep: &mut ImportReport) -> Result<Added> {
        let (chains, n_keys) = patterns::build_patterns(runs, units);
        rep.pattern_keys = n_keys as u64;
        let n_out: usize = self.trips.len() + chains.iter().map(|c| c.len()).sum::<usize>();
        let n_pstops: usize = self.pattern_stops.len() + chains.iter().map(|c| runs.seqs.get(c[0].seq).len()).sum::<usize>();
        if n_out >= u32::MAX as usize || n_pstops >= u32::MAX as usize {
            bail!("timetable too large: {n_out} trips, {n_pstops} pattern stops");
        }
        let first_pat = self.pats.len() as u32;
        self.pats.reserve(chains.len());
        self.trips.reserve(n_out - self.trips.len());
        self.trip_times.reserve(n_out - self.trips.len());
        let mut added = Added { final_of_src: vec![NONE; data.trip_rows.len()], final_of_piece: vec![NONE; pieces.len()] };
        // where each of the feed's running times is in `times`, once it is there
        let mut rel_off = vec![NONE; runs.rels.len()];
        let trips_buf = data.trips_buf.as_slice();
        let mut pool = Pool { strings: &mut self.strings, map: FxHashMap::default(), buf: trips_buf };
        for c in &chains {
            let (calls, p) = (runs.seqs.get(c[0].seq), self.pats.len() as u32);
            self.pats.push(Pattern { line: line_base + c[0].line, stops_off: self.pattern_stops.len() as u32, n_stops: calls.len() as u16, trips_off: self.trips.len() as u32, n_trips: c.len() as u32, marks: 0 });
            for &cl in calls {
                self.pattern_stops.push(stop_of_row[call_stop(cl) as usize]);
                self.pattern_flags.push(call_flags(cl));
            }
            for u in c {
                let rel = runs.rels.get(u.rel);
                if rel_off[u.rel as usize] == NONE {
                    if self.times.len() + rel.len() >= u32::MAX as usize {
                        bail!("timetable too large: more than 4 G running times");
                    }
                    rel_off[u.rel as usize] = self.times.len() as u32;
                    self.times.extend_from_slice(rel);
                }
                let t = self.trips.len() as u32;
                self.trip_times.push(TripTimes { off: rel_off[u.rel as usize], start: u.start });
                let tr = &data.trip_rows[u.src as usize];
                let mut piece = 0;
                let gtfs_id = if u.freq {
                    // One id per materialised departure, so that an instance
                    // can be addressed in the API.
                    pool.push(format!("{prefix}{}@{}", tr.id.text(trips_buf), fmt_hms(u.start + rel[1])))
                } else if u.sub != 0 {
                    // a piece of a cut trip: an id of its own (`Timetable::trip_raw_id` takes the "#…" off again)
                    let pc = &pieces[u.sub as usize - 1];
                    added.final_of_piece[u.sub as usize - 1] = t;
                    piece = TRIP_PIECE;
                    pool.push(format!("{prefix}{}#{}-{}", tr.id.text(trips_buf), pc.from, pc.to))
                } else {
                    added.final_of_src[u.src as usize] = t;
                    pool.push(format!("{prefix}{}", tr.id.text(trips_buf)))
                };
                self.trips.push(Trip {
                    pattern: p, service: u.service, headsign: pool.intern(tr.headsign), short_name: pool.intern(tr.short), gtfs_id, sjyid: pool.intern(tr.sjyid),
                    flags: if u.freq { TRIP_FREQUENCY } else { 0 } | tr.bikes << TRIP_BIKES_SHIFT | piece, headway_s: u.headway, feed: f,
                });
            }
        }
        debug_assert_eq!(self.feed_pats.len(), f as usize);
        self.feed_pats.push((first_pat, self.pats.len() as u32));
        Ok(added)
    }

    // ---- transfers

    /// Adds what a feed's `transfers.txt` says: minimum transfer times between stops, guaranteed connections, and
    /// in-seat continuations. `line_base`: the feed's first line ([`Builder::add_lines`]). `extra`: further
    /// continuations, from trip row to trip row on the days of a service of the timetable (a feed's blocks:
    /// [`block_links`]).
    #[allow(clippy::too_many_arguments)]
    pub fn add_transfers(&mut self, data: &FeedData, stop_of_row: &[u32], svc_base: u32, line_base: u32, ends: &FeedEnds, extra: &[(u32, u32, ServiceIdx)], rep: &mut ImportReport) {
        let raw_tf = &data.raw_tf;
        rep.transfer_rows = raw_tf.rows;
        rep.transfers_type1 = raw_tf.type1;
        rep.transfers_type1_unknown = raw_tf.type1_unknown;
        rep.transfers_type1_narrower = narrower_rows(data);
        self.add_guarantees(data, stop_of_row, line_base, ends, rep);
        rep.transfers_other_type = raw_tf.other_type;
        rep.transfers_malformed = raw_tf.malformed;
        rep.transfers_type2_unknown_stop = raw_tf.type2_unknown_stop;
        rep.transfers_type2_generic = raw_tf.generic.len() as u64;
        rep.transfers_type2_trip_specific = raw_tf.specific.len() as u64;
        rep.transfers_type4 = raw_tf.type4;
        rep.continuations_unknown_service = raw_tf.cont_unknown_service;
        rep.continuations_unknown_trip = raw_tf.cont_unknown_trip;

        let mut official = Vec::with_capacity(raw_tf.generic.len());
        for &(a, b, secs) in &raw_tf.generic {
            let (a, b) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            if a == NONE || b == NONE {
                rep.transfers_type2_not_a_stop += 1;
            } else {
                official.push(OfficialTransfer { from: a, to: b, secs: secs.min(u16::MAX as u32) as u16, pad: 0 });
            }
        }
        official.par_sort_unstable_by_key(|o| (o.from, o.to, o.secs));
        let before = official.len();
        official.dedup_by_key(|o| (o.from, o.to));
        rep.transfers_type2_duplicates = (before - official.len()) as u64;

        let mut from = Vec::new();
        let mut to = Vec::new();
        // Trip-pair specific minimum times: not representable in the contract
        // today; measure what a consumer would get.
        let mut secs_hist: FxHashMap<u32, u64> = FxHashMap::default();
        for &(a, b, secs, ta, tb) in &raw_tf.specific {
            let (a, b) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            let generic = (a != NONE && b != NONE).then(|| official.binary_search_by(|o| (o.from, o.to).cmp(&(a, b))).ok().map(|i| official[i].secs as u32)).flatten();
            match generic {
                None => rep.trip_specific_no_generic += 1,
                Some(g) if secs < g => rep.trip_specific_shorter += 1,
                Some(g) if secs == g => rep.trip_specific_equal += 1,
                Some(_) => rep.trip_specific_longer += 1,
            }
            *secs_hist.entry(secs).or_default() += 1;
            from.clear();
            to.clear();
            if ta != NONE { ends.starts(ta, &mut from); }
            if tb != NONE { ends.starts(tb, &mut to); }
            if let (Some(fa), Some(fb)) = (from.first().map(|x| x.0), to.first().map(|x| x.0)) {
                if a != NONE && b != NONE && self.trip_stops(fa).contains(&a) && self.trip_stops(fb).contains(&b) {
                    rep.trip_specific_resolvable += 1;
                }
            }
        }
        if !secs_hist.is_empty() {
            let mut h: Vec<(u32, u64)> = secs_hist.into_iter().collect();
            h.sort_unstable_by_key(|&(s, n)| (std::cmp::Reverse(n), s));
            rep.notes.push(format!("trip-specific type 2 minimum times, most frequent (seconds x rows): {}", h.iter().take(8).map(|(s, n)| format!("{s} x {n}")).collect::<Vec<_>>().join(", ")));
        }
        let (mut continuations, mut notes, mut examples) = (Vec::with_capacity(raw_tf.continuations.len()), Vec::new(), [0usize; 3]);
        let rows = raw_tf.continuations.iter().map(|&(a, b, svc, f, t)| (a, b, if svc == NONE { NONE } else { svc + svc_base }, f, t));
        for (a, b, svc, from_stop, to_stop) in rows.chain(extra.iter().map(|&(a, b, svc)| (a, b, svc, NONE, NONE))) {
            from.clear();
            to.clear();
            ends.ends(a, &mut from);
            ends.starts(b, &mut to);
            if from.is_empty() || to.is_empty() {
                // A dropped trip or a frequency template.
                rep.continuations_unknown_trip += 1;
                continue;
            }
            for (a, sa_days) in &from {
                for (b, sb_days) in &to {
                    let (a, b) = (*a, *b);
                    // The link must be "last stop of `from`" → "first stop of `to`";
                    // that is the only shape `Continuation` can express.
                    let (sa, sb) = (self.trip_stops(a), self.trip_stops(b));
                    let from_ok = from_stop == NONE || stop_of_row[from_stop as usize] == sa[sa.len() - 1];
                    let to_ok = to_stop == NONE || stop_of_row[to_stop as usize] == sb[0];
                    if !from_ok || !to_ok {
                        rep.continuations_not_at_trip_ends += 1;
                        if examples[0] < 3 {
                            examples[0] += 1;
                            notes.push(format!("type 4 not at trip ends (dropped): {} at {} => {} at {}", self.describe(a), data.stop_rows.get(from_stop as usize).map_or("?", |r| r.id.as_str()), self.describe(b), data.stop_rows.get(to_stop as usize).map_or("?", |r| r.id.as_str())));
                        }
                        continue;
                    }
                    let sa_days = sa_days.as_ref().map_or(NONE, |d| self.service_of(d));
                    let sb_days = sb_days.as_ref().map_or(NONE, |d| self.service_of(d));
                    if let Some(service) = self.days_of_link(svc, sa_days, sb_days) {
                        continuations.push(Continuation { from: a, to: b, service });
                    }
                }
            }
        }
        continuations.par_sort_unstable_by_key(|c| (c.from, c.to, c.service));
        let before = continuations.len();
        continuations.dedup_by_key(|c| (c.from, c.to, c.service));
        rep.continuations_duplicate = (before - continuations.len()) as u64;
        for c in &continuations {
            let (sa, sb) = (self.trip_stops(c.from), self.trip_stops(c.to));
            let (last, head) = (sa[sa.len() - 1], sb[0]);
            if last == head {
                rep.continuations_same_stop += 1;
            } else if self.stops[last as usize].station == self.stops[head as usize].station {
                rep.continuations_same_station += 1;
            } else {
                rep.continuations_other_station += 1;
                if examples[1] < 3 {
                    examples[1] += 1;
                    notes.push(format!("continuation between stations: {} => {}", self.describe(c.from), self.describe(c.to)));
                }
            }
            let ((ra, sa), (rb, sb)) = (self.trip_run(c.from), self.trip_run(c.to));
            let wait = (sb + rb[1]) - (sa + ra[ra.len() - 2]);
            if wait < 0 {
                rep.continuations_negative_wait += 1;
                rep.continuations_wait_about_minus_24h += (wait <= -(20 * 3600)) as u64;
                if examples[2] < 4 {
                    examples[2] += 1;
                    notes.push(format!("continuation with negative wait ({wait} s): {} => {}", self.describe(c.from), self.describe(c.to)));
                }
            } else {
                rep.continuations_wait_over_1h += (wait > 3600) as u64;
            }
        }
        rep.notes.append(&mut notes);
        self.official.append(&mut official);
        self.continuations.append(&mut continuations);
    }

    /// What an infrastructure manager says of its tracks ([`crate::infra`]), on the stops of the joined timetable
    /// that trains call at (by registry id, every such stop with it; a bus that stops under a track's id, as at
    /// ÖBB's at:43:8759:0:1, gets nothing): the track as the stop's label, with its sectors, over a feed's own; the
    /// least change time between two tracks as the official one of those stops, over a feed's own time for the
    /// pair, longer or shorter (it is the railway's own word, ÖBB's network statement), and where a feed has none.
    /// What was done, as a line of the report.
    pub(crate) fn add_infra(&mut self, infra: &Infra) -> String {
        let mut train = vec![false; self.stops.len()];
        for pat in self.pats.iter().filter(|p| matches!(self.lines[p.line as usize].mode, Mode::Rail | Mode::RackRail)) {
            for &s in &self.pattern_stops[pat.stops_off as usize..][..pat.n_stops as usize] {
                train[s as usize] = true;
            }
        }
        let mut by_id: FxHashMap<&str, Vec<StopIdx>> = FxHashMap::default();
        let mut not_trains = 0u64;
        // (by the file's ids: the stops are named below)
        for (s, id) in self.stops.iter().enumerate().filter_map(|(s, stop)| infra.tracks.get_key_value(&stop.sloid).map(|(id, _)| (s, id))) {
            if train[s] {
                by_id.entry(id.as_str()).or_default().push(s as StopIdx);
            } else {
                not_trains += 1;
            }
        }
        // the tracks: (labelled, over another label of a feed, where a feed had none, with sectors)
        let mut named = [0u64; 4];
        for (id, stops) in &by_id {
            let (track, sectors) = &infra.tracks[*id];
            for &s in stops {
                let stop = &mut self.stops[s as usize];
                named[0] += 1;
                named[1] += (!stop.label.is_empty() && stop.label.trim_start_matches('0') != track.trim_start_matches('0')) as u64;
                named[2] += stop.label.is_empty() as u64;
                named[3] += !sectors.is_empty() as u64;
                (stop.label, stop.sectors) = (track.clone(), sectors.clone());
            }
        }
        let mut given: FxHashMap<(StopIdx, StopIdx), u16> = FxHashMap::default();
        let mut unknown = 0u64;
        for (a, b, secs) in &infra.changes {
            match (by_id.get(a.as_str()), by_id.get(b.as_str())) {
                (Some(xs), Some(ys)) => {
                    for &x in xs {
                        for &y in ys {
                            given.insert((x, y), *secs);
                        }
                    }
                }
                _ => unknown += 1,
            }
        }
        // (longer, equal, shorter than the feed's own; a pair two feeds give, once)
        let (mut over, mut seen) = ([0u64; 3], FxHashSet::default());
        self.official.retain(|o| match given.get(&(o.from, o.to)) {
            Some(&s) => {
                if seen.insert((o.from, o.to)) {
                    over[(s <= o.secs) as usize + (s < o.secs) as usize] += 1;
                }
                false
            }
            None => true,
        });
        let replaced = seen.len() as u64;
        self.official.extend(given.iter().map(|(&(from, to), &secs)| OfficialTransfer { from, to, secs, pad: 0 }));
        format!(
            "infrastructure tracks: {} stops named ({} over another of a feed's labels, {} that had none; {} with sectors), {} stops under a track's id that no train calls at left as they are; \
             change times: {} between two stops ({} over a feed's own: {} longer, {} equal, {} shorter; {} new), {} of the file's pairs at a track no train calls at{}",
            named[0], named[1], named[2], named[3], not_trains,
            given.len(), replaced, over[0], over[1], over[2], given.len() as u64 - replaced, unknown,
            if infra.conflicts > 0 { format!("; {} of its connections give a pair another time than one before (the longest kept)", infra.conflicts) } else { String::new() }
        )
    }

    /// A feed's guaranteed connections (`transfers.txt` type 1) as [`Guarantee`]s, by one rule for every feed: the
    /// stops as the timetable has them (the join's), a route as every line made of it, a trip as what stands for
    /// it in the timetable and calls at the row's stop (a trip the join cut: its pieces there). A row with a side
    /// that is not in the timetable is counted, not kept.
    fn add_guarantees(&mut self, data: &FeedData, stop_of_row: &[u32], line_base: u32, ends: &FeedEnds, rep: &mut ImportReport) {
        let raw = &data.raw_tf.guaranteed;
        if raw.is_empty() {
            return;
        }
        // a route row's lines: its own, and those made of it by train kind (`lines_by_train_kind`), which keep its id
        let mut lines_of: FxHashMap<&str, Vec<LineIdx>> = FxHashMap::default();
        for (i, l) in data.lines.iter().enumerate() {
            lines_of.entry(l.gtfs_route_id.as_str()).or_default().push(line_base + i as LineIdx);
        }
        let mut found = Vec::new();
        let mut side = |b: &Self, (scope, id): (GuaranteeScope, u32), at: StopIdx| -> Vec<u32> {
            match scope {
                GuaranteeScope::Stop => vec![NONE],
                GuaranteeScope::Line => lines_of.get(data.lines[id as usize].gtfs_route_id.as_str()).cloned().unwrap_or_default(),
                GuaranteeScope::Trip => {
                    found.clear();
                    ends.starts(id, &mut found);
                    ends.ends(id, &mut found);
                    let mut t: Vec<u32> = found.iter().map(|x| x.0).filter(|&t| b.trip_stops(t).contains(&at)).collect();
                    t.sort_unstable();
                    t.dedup();
                    t
                }
            }
        };
        let mut out = Vec::new();
        for &(a, b, from, to) in raw {
            let (sa, sb) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            if sa == NONE || sb == NONE {
                rep.guarantees_not_in_timetable += 1;
                continue;
            }
            let (fs, ts) = (side(self, from, sa), side(self, to, sb));
            if fs.is_empty() || ts.is_empty() {
                rep.guarantees_not_in_timetable += 1;
                continue;
            }
            match from.0.max(to.0) {
                GuaranteeScope::Stop => rep.guarantees_stop += 1,
                GuaranteeScope::Line => rep.guarantees_line += 1,
                GuaranteeScope::Trip => rep.guarantees_trip += 1,
            }
            for &f in &fs {
                for &t in &ts {
                    out.push(Guarantee { from_stop: sa, to_stop: sb, from: f, to: t, from_scope: from.0, to_scope: to.0, pad: [0; 2] });
                }
            }
        }
        out.sort_unstable_by_key(|g| g.key());
        out.dedup_by_key(|g| g.key());
        self.guarantees.append(&mut out);
    }

    /// The days a link holds that is restricted to service `a`, `b` and `c` at once (`NONE`: no restriction):
    /// `Some(NONE)` when none restricts it, `None` when no day is left.
    pub fn days_of_link(&mut self, a: ServiceIdx, b: ServiceIdx, c: ServiceIdx) -> Option<ServiceIdx> {
        let mut named = [a, b, c].into_iter().filter(|&s| s != NONE);
        let Some(first) = named.next() else { return Some(NONE) };
        let rest: Vec<ServiceIdx> = named.filter(|&s| s != first).collect();
        if rest.is_empty() {
            return Some(first);
        }
        let mut days = self.days(first).to_vec();
        for s in rest {
            for (d, o) in days.iter_mut().zip(self.days(s)) {
                *d &= o;
            }
        }
        days.iter().any(|&w| w != 0).then(|| self.service_of(&days))
    }

    // ---- stations' names

    /// Another name of station `st` (`Timetable::station_names`); an empty one is none.
    pub fn add_name(&mut self, st: StationIdx, feed: FeedIdx, kind: u8, name: &str) {
        if !name.is_empty() {
            self.station_names.push((st, kind, feed, name.to_string()));
        }
    }

    /// The town of station `st`: `town` where it has none yet, and in any case when `over` (the word of the feed
    /// that owns the station) and `town` is one.
    pub fn set_town(&mut self, st: StationIdx, town: &str, over: bool) {
        let s = st as usize;
        if town.is_empty() || (!over && self.station_towns.get(s).is_some_and(|t| !t.is_empty())) {
            return;
        }
        if self.station_towns.len() <= s {
            self.station_towns.resize(s + 1, String::new());
        }
        self.station_towns[s] = town.to_string();
    }

    /// Per station whose shown name has the town in front: the name as its feed writes it.
    pub fn names_as_written(&self) -> FxHashMap<StationIdx, &str> {
        self.station_names.iter().filter(|n| n.1 == NAME_AS_WRITTEN && self.station_feed[n.0 as usize] == n.2).map(|n| (n.0, n.3.as_str())).collect()
    }

    /// `Timetable::stop_change_secs`: for every stop that stands for a whole station (`Precision::Station`) in a
    /// country one of the feeds owns, Switzerland apart, the least time of a change there: the feed's own time for
    /// the stop with itself, else the longest it gives between two stops of that station (it does not say which
    /// platforms the two calls are at), else [`CHANGE_RAIL_S`] where trains call at the stop and
    /// [`CHANGE_OTHER_S`] elsewhere. With how many of each: own, the station's, the default for trains, for others.
    /// Call after the stops' modes are set and the official transfers sorted.
    fn change_secs(&self) -> (Vec<u16>, [u64; 4]) {
        let mut how = [0u64; 4];
        let owned: Vec<[u8; 2]> = self.feeds.iter().flat_map(|f| f.countries.iter()).filter(|c| c.len() == 2 && c.as_str() != "ch").map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect();
        if owned.is_empty() {
            return (Vec::new(), how);
        }
        let mut of_station: FxHashMap<StationIdx, u16> = FxHashMap::default();
        for o in &self.official {
            let a = self.stops[o.from as usize].station;
            if a == self.stops[o.to as usize].station {
                let e = of_station.entry(a).or_default();
                *e = (*e).max(o.secs);
            }
        }
        let mut out = vec![0u16; self.stops.len()];
        for (s, stop) in self.stops.iter().enumerate() {
            if stop.precision != Precision::Station || !owned.contains(&self.station_keys[stop.station as usize].1) {
                continue;
            }
            let own = self.official.binary_search_by(|o| (o.from, o.to).cmp(&(s as u32, s as u32))).ok().map(|i| self.official[i].secs);
            out[s] = match (own, of_station.get(&stop.station)) {
                (Some(secs), _) => { how[0] += 1; secs.min(CHANGE_MAX_S) }
                (None, Some(&secs)) => { how[1] += 1; secs.min(CHANGE_MAX_S) }
                (None, None) if stop.modes & Mode::Rail.bit() != 0 => { how[2] += 1; CHANGE_RAIL_S }
                (None, None) => { how[3] += 1; CHANGE_OTHER_S }
            };
        }
        if how.iter().sum::<u64>() == 0 {
            out.clear();
        }
        (out, how)
    }

    /// `Timetable::station_names` of what the feeds said: without the name the station is shown by and without
    /// a name twice; a name as written is one only of the feed whose station it is now.
    fn station_names(&mut self) -> Vec<StationName> {
        let mut names = std::mem::take(&mut self.station_names);
        for n in &mut names {
            if n.1 == NAME_AS_WRITTEN && self.station_feed.get(n.0 as usize).copied().unwrap_or(0) != n.2 {
                n.1 = NAME_OTHER_FEED;
            }
        }
        names.sort();
        let (mut out, mut first) = (Vec::<StationName>::with_capacity(names.len()), 0);
        for (st, kind, feed, name) in names {
            if out.len() > first && out[first].station != st {
                first = out.len();
            }
            if name == self.stations[st as usize].name || out[first..].iter().any(|o| self.strings[o.name as usize] == name) {
                continue;
            }
            self.strings.push(name);
            out.push(StationName { name: self.strings.len() as u32 - 1, station: st, feed, kind, pad: [0; 2] });
        }
        out
    }

    // ---- the join

    /// The platform a trip's copy in another feed names at a call where the trip itself names none
    /// (`Timetable::call_stops`; [`crate::join::cut`]: the loser's platforms). `stop_of_row`: per feed, its stop
    /// rows as stops of the timetable. Returns how many calls got one.
    pub fn add_call_stops(&mut self, res: &Resolver, stop_of_row: &[Vec<u32>]) -> u64 {
        let mut offers: std::collections::BTreeMap<(TripIdx, u16, StopIdx, FeedIdx), Vec<u64>> = Default::default();
        for (trip, pos, feed, row, days) in res.platforms() {
            let (stop, own) = (stop_of_row[feed as usize][row as usize], self.trip_stops(trip).get(pos as usize).copied().unwrap_or(NONE));
            if stop == NONE || own == NONE || stop == own {
                continue;
            }
            let (theirs, ours) = (&self.stops[stop as usize], &self.stops[own as usize]);
            let country = self.station_keys[ours.station as usize].1;
            let owns = |f: FeedIdx| res.feeds[f as usize].owns(country);
            if theirs.station == ours.station && ours.label.is_empty() && !theirs.label.is_empty() && owns(feed) && !owns(self.trips[trip as usize].feed) {
                crate::join::or_into(offers.entry((trip, pos, stop, feed)).or_insert_with(|| vec![0; self.words]), &days);
            }
        }
        for ((trip, pos, stop, feed), days) in offers {
            let runs = self.days(self.trips[trip as usize].service);
            let days: Vec<u64> = days.iter().zip(runs).map(|(d, r)| d & r).collect();
            if days.iter().any(|&w| w != 0) {
                // (every day the trip runs says the same with less)
                let service = if days.as_slice() == runs { NONE } else { self.service_of(&days) };
                self.call_stops.push(CallStop { trip, stop, service, pos, feed, pad: 0 });
            }
        }
        // one stop for a call and its days: the first feed's word, where two feeds name one
        self.call_stops.sort_by_key(|c| (c.trip, c.pos, c.service, c.feed, c.stop));
        self.call_stops.dedup_by_key(|c| (c.trip, c.pos, c.service));
        self.call_stops.len() as u64
    }

    /// What the join made of the cut trips: the in-seat continuations at the cuts, and the aliases.
    pub fn add_join(&mut self, res: &Resolver) -> (u64, u64) {
        let conts = res.continuations();
        let n_conts = conts.len() as u64;
        for (from, to, days) in conts {
            let service = self.service_of(&days);
            self.continuations.push(Continuation { from, to, service });
        }
        let aliases = res.aliases();
        let n_aliases = aliases.len() as u64;
        let mut ids: FxHashMap<Tk, StrIdx> = FxHashMap::default();
        for (t, trip, from, to, days, shift) in aliases {
            let id = *ids.entry(t).or_insert_with(|| {
                self.strings.push(res.feeds[t.feed as usize].raw_id(t.row));
                self.strings.len() as u32 - 1
            });
            let last = self.pats[self.trips[trip as usize].pattern as usize].n_stops - 1;
            let service = match days {
                // (every day the trip runs says the same with less)
                Some(d) if d.as_slice() != self.days(self.trips[trip as usize].service) => self.service_of(&d),
                _ => NONE,
            };
            self.trip_aliases.push(TripAlias { id, trip, service, from, to: if to >= last { TripAlias::WHOLE } else { to }, feed: t.feed, days: shift, pad: [0; 2] });
        }
        (n_conts, n_aliases)
    }

    // ---- rides inside a region

    /// Writes the regions' rule on rides inside them into the patterns (`Region::inland`; kante/docs/JOIN.md,
    /// "Rides inside a region"): every call inside the territory of a region with the rule gets the region's number
    /// in its flags ([`inland_of`]), and its pattern the mark ([`PATTERN_INLAND`]), where the trip is of another
    /// region's feed, or of the region's own and stayed seated through with such a trip (tied to one by in-seat
    /// continuations, on any day): a seated ride is judged whole (`kante_core::inland_ride`). `feed_region`: per feed
    /// its region of the table (`None`: of no region). The report counts the other regions' trips.
    ///
    /// The rule is a region's that is built: of one of these feeds. Inside is where the call's station stands, by
    /// the territory (a station without a position, its stop's): every boarding point of a station is on its side,
    /// so a change of track, which keeps the station, keeps the side. Nothing is asked where every feed is of one region:
    /// a timetable of Switzerland alone has no number and no mark.
    pub fn mark_inland(&mut self, feed_region: &[Option<&'static region::Region>]) -> Vec<InlandLine> {
        let mut ruled: Vec<(u8, &'static region::Region, &'static region::Territory)> = Vec::new();
        for r in feed_region.iter().flatten() {
            if let (Some(t), false) = (r.inland, ruled.iter().any(|x| x.1.id == r.id)) {
                ruled.push((region::inland_code(r), r, t));
            }
        }
        let own_of: Vec<u8> = (0..self.feed_pats.len()).map(|f| feed_region.get(f).copied().flatten().map_or(0, region::inland_code)).collect();
        if !own_of.iter().any(|&own| ruled.iter().any(|x| x.0 != own)) {
            return Vec::new();
        }
        // Per trip's group of trips tied by in-seat continuations: the ruled regions (bit by number) that one of
        // its trips is not of. A region's own trip in such a group is stayed seated through with another's.
        let n_trips = self.trips.len();
        let mut up = kante_core::Dsu::new(n_trips);
        for c in &self.continuations {
            up.union(c.from, c.to);
        }
        let foreign_bits = |own: u8| ruled.iter().filter(|x| x.0 != own).fold(0u32, |m, x| m | 1 << x.0);
        let mut group = vec![0u32; n_trips];
        for t in 0..n_trips as u32 {
            group[up.find(t) as usize] |= foreign_bits(own_of[self.trips[t as usize].feed as usize]);
        }
        let (mut side, mut out) = (vec![u8::MAX; self.stations.len()], Vec::new());
        for (f, &(from, to)) in self.feed_pats.iter().enumerate() {
            let own = own_of[f];
            // (region number, operator) → patterns, trips, and those of them with two calls inside
            let mut lines: FxHashMap<(u8, u32), [u64; 4]> = FxHashMap::default();
            for p in from as usize..to as usize {
                let (off, n, t0, nt) = (self.pats[p].stops_off as usize, self.pats[p].n_stops as usize, self.pats[p].trips_off, self.pats[p].n_trips);
                // the regions whose numbers its calls get: every other ruled one; its own where seated with another's
                let seated = (t0..t0 + nt).fold(0u32, |m, t| m | group[up.find(t) as usize]);
                let numbered = foreign_bits(own) | (seated & (1u32 << own) & !1);
                if numbered == 0 {
                    continue;
                }
                let mut calls = [0u16; 16];
                for i in off..off + n {
                    let st = &self.stops[self.pattern_stops[i] as usize];
                    let at = st.station as usize;
                    if side[at] == u8::MAX {
                        let pos = if self.stations[at].pos.is_none() { st.pos } else { self.stations[at].pos };
                        side[at] = ruled.iter().find(|x| x.2.contains(pos)).map_or(0, |x| x.0);
                    }
                    if side[at] != 0 && numbered & 1 << side[at] != 0 {
                        self.pattern_flags[i] |= side[at] << FLAG_INLAND_SHIFT;
                        self.pats[p].marks |= PATTERN_INLAND;
                        calls[side[at] as usize] += (side[at] != own) as u16;
                    }
                }
                let agency = self.lines[self.pats[p].line as usize].agency;
                for (code, &c) in calls.iter().enumerate().filter(|(_, &c)| c > 0) {
                    let l = lines.entry((code as u8, agency)).or_default();
                    let (trips, twice) = (self.pats[p].n_trips as u64, (c >= 2) as u64);
                    *l = [l[0] + 1, l[1] + trips, l[2] + twice, l[3] + twice * trips];
                }
            }
            let mut lines: Vec<_> = lines.into_iter().collect();
            lines.sort_unstable_by(|a, b| (a.0 .0, b.1[3], b.1[1], &self.agencies[a.0 .1 as usize].name).cmp(&(b.0 .0, a.1[3], a.1[1], &self.agencies[b.0 .1 as usize].name)));
            out.extend(lines.into_iter().map(|((code, agency), [patterns, trips, patterns_twice, trips_twice])| InlandLine {
                region: ruled.iter().find(|x| x.0 == code).map_or("", |x| x.1.id).to_string(),
                feed: f as FeedIdx, operator: self.agencies[agency as usize].name.clone(), patterns, trips, patterns_twice, trips_twice,
            }));
        }
        out
    }

    /// A train given in parts, end to end: by two feeds (the Swiss feed to the border station, the other feed
    /// from there), or by one feed (ÖBB gives RJX 162 as Hegyeshalom to Kufstein and Kufstein to Buchs, and its
    /// blocks do not always tie the two). The same number, the one ends where and when the other begins (up to
    /// [`CHAIN_WAIT`] later), on a common day: they are tied by an in-seat continuation. `infer`: per feed, whether
    /// its continuations may be inferred (`FeedSource::infer_continuations` of the region table); a pair is tied
    /// when one of its two trips is of such a feed, whatever the number or order of the feeds. A feed that may
    /// not (the Swiss feed) has its own trips tied as it says, and no further. Returns how many.
    pub fn chain_trains(&mut self, infer: &[bool]) -> u64 {
        let infers: Vec<bool> = self.trips.iter().map(|t| infer.get(t.feed as usize).copied().unwrap_or(false)).collect();
        // rail trips by number, with their ends
        let mut by_num: FxHashMap<u64, Vec<TripIdx>> = FxHashMap::default();
        for t in 0..self.trips.len() as u32 {
            let trip = &self.trips[t as usize];
            if self.lines[self.pats[trip.pattern as usize].line as usize].mode == Mode::Rail && trip.flags & TRIP_FREQUENCY == 0 {
                let n = crate::join::train_number(self.strings[trip.short_name as usize].as_bytes());
                if n != 0 {
                    by_num.entry(n).or_default().push(t);
                }
            }
        }
        let mut linked: FxHashSet<(TripIdx, TripIdx)> = self.continuations.iter().map(|c| (c.from, c.to)).collect();
        let mut groups: Vec<Vec<TripIdx>> = by_num.into_values().filter(|g| g.len() > 1 && g.iter().any(|&t| infers[t as usize])).collect();
        groups.sort_unstable();
        let (mut made, mut begins): (u64, FxHashMap<u32, Vec<TripIdx>>) = (0, FxHashMap::default());
        for g in groups {
            begins.clear();
            for &y in &g {
                begins.entry(self.stops[self.trip_stops(y)[0] as usize].station).or_default().push(y);
            }
            for &x in &g {
                let sx = self.trip_stops(x);
                let Some(next) = begins.get(&self.stops[sx[sx.len() - 1] as usize].station) else { continue };
                for &y in next {
                    if x == y || !(infers[x as usize] || infers[y as usize]) || linked.contains(&(x, y)) {
                        continue;
                    }
                    let ((rx, x0), (ry, y0)) = (self.trip_run(x), self.trip_run(y));
                    let wait = (y0 + ry[1]) - (x0 + rx[rx.len() - 2]);
                    // (a day apart where one feed counts a run past midnight to the day before)
                    let Some(k) = [0, 1, -1].into_iter().find(|k| (0..=CHAIN_WAIT).contains(&(wait + k * 86_400))) else { continue };
                    let common = crate::join::and_days(self.days(self.trips[x as usize].service), &crate::join::shift_days(self.days(self.trips[y as usize].service), -k, self.n_days));
                    if crate::join::any_day(&common) {
                        let service = self.service_of(&common);
                        self.continuations.push(Continuation { from: x, to: y, service });
                        linked.insert((x, y));
                        made += 1;
                    }
                }
            }
        }
        made
    }

    // ---- the end

    /// The timetable: the index of patterns by stop, the stops' modes and the stations' weights are made here.
    /// `feed_version`: the first feed's.
    pub fn finish(mut self, feed_version: String) -> Timetable {
        let service_days: Vec<u32> = (0..self.n_services()).map(|s| self.days(s as u32).iter().map(|w| w.count_ones()).sum()).collect();
        // (a station's weight is its departures a day: each feed's over that feed's own days)
        let mut stop_weight: Vec<Vec<f64>> = self.feed_pats.iter().map(|_| vec![0f64; self.stops.len()]).collect();
        let mut counts = vec![0u32; self.stops.len() + 1];
        for (f, &(from, to)) in self.feed_pats.iter().enumerate() {
            for pat in &self.pats[from as usize..to as usize] {
                let line = &self.lines[pat.line as usize];
                let (bit, w) = (line.mode.bit(), mode_weight(line.mode));
                let days: u64 = self.trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize].iter().map(|t| service_days[t.service as usize] as u64).sum();
                let n = pat.n_stops as usize;
                for i in 0..n {
                    let s = self.pattern_stops[pat.stops_off as usize + i] as usize;
                    self.stops[s].modes |= bit;
                    counts[s + 1] += 1;
                    if i + 1 < n && self.pattern_flags[pat.stops_off as usize + i] & FLAG_NO_PICKUP == 0 {
                        stop_weight[f][s] += w * days as f64;
                    }
                }
            }
        }
        for i in 0..self.stops.len() {
            counts[i + 1] += counts[i];
        }
        let stop_pattern_off = counts;
        let mut cursor = stop_pattern_off.clone();
        let mut stop_patterns = vec![StopPattern::default(); self.pattern_stops.len()];
        for (p, pat) in self.pats.iter().enumerate() {
            for i in 0..pat.n_stops as usize {
                let s = self.pattern_stops[pat.stops_off as usize + i] as usize;
                stop_patterns[cursor[s] as usize] = StopPattern::new(p as u32, i as u16);
                cursor[s] += 1;
            }
        }
        let feed_days: Vec<f64> = self.feeds.iter().map(|f| (f.end_date - f.start_date + 1) as f64).collect();
        for st in &mut self.stations {
            // Mode-weighted departures per day, averaged over the feed.
            let mut per_day = 0f64;
            for (f, sw) in stop_weight.iter().enumerate() {
                let w: f64 = st.stops.iter().map(|&s| sw[s as usize]).sum();
                if w > 0.0 {
                    per_day += w / feed_days[f];
                }
            }
            for &s in &st.stops {
                st.modes |= self.stops[s as usize].modes;
            }
            st.weight = if per_day > 0.0 { (per_day.round() as u32).max(1) } else { 0 };
        }
        // Sorted as `Timetable` documents them, which its lookups search by (`continuations_from` by `from`): each
        // feed's own are, but two feeds may name the same pair of stops, and the join's continuations at its cuts
        // and the trains chained end to end come after them, also with one feed alone.
        self.official.par_sort_unstable_by_key(|o| (o.from, o.to, o.secs));
        self.official.dedup_by_key(|o| (o.from, o.to));
        self.guarantees.sort_unstable_by_key(|g| g.key());
        self.guarantees.dedup_by_key(|g| g.key());
        self.continuations.par_sort_unstable_by_key(|c| (c.from, c.to, c.service));
        self.continuations.dedup_by_key(|c| (c.from, c.to, c.service));
        self.trip_aliases.sort_unstable_by_key(|a| (a.trip, a.feed, a.from, a.to, a.service, a.id, a.days));
        self.trip_aliases.dedup();
        self.station_aliases.sort_unstable_by_key(|a| (a.station, a.feed, a.id));
        self.station_aliases.dedup();
        let mut stop_levels = Vec::new();
        if !self.stop_levels.is_empty() {
            stop_levels = vec![LEVEL_NONE; self.stops.len()];
            for &(s, l) in &self.stop_levels {
                stop_levels[s as usize] = l;
            }
        }
        let (stop_change_secs, how) = self.change_secs();
        if !stop_change_secs.is_empty() {
            eprintln!("  changes at stops that stand for a station: {} with the feed's own time, {} with the longest of their station, {} with {CHANGE_RAIL_S} s (trains), {} with {CHANGE_OTHER_S} s", how[0], how[1], how[2], how[3]);
        }
        let station_names = self.station_names();
        let mut station_towns = std::mem::take(&mut self.station_towns);
        if !station_towns.is_empty() {
            station_towns.resize(self.stations.len(), String::new());
        }
        let flat = flatten(self.agencies, self.listed_agencies, self.lines, self.stations, self.stops);
        let mut tt = Timetable {
            feed_version,
            start_date: self.start,
            n_days: self.n_days,
            meta_strings: flat.meta_strings,
            agencies: flat.agencies.into(),
            lines: flat.lines.into(),
            stop_feed: self.stop_feed.into(),
            stop_source: self.stop_source.into(),
            station_feed: self.station_feed.into(),
            station_country: self.station_keys.iter().map(|k| k.1).collect(),
            station_keys: self.station_keys.iter().map(|k| k.0.as_str()).collect(),
            stations: flat.stations.into(),
            station_stops_off: Default::default(),
            station_stops: Default::default(),
            stops: flat.stops.into(),
            patterns: self.pats.into(),
            pattern_stops: self.pattern_stops.into(),
            pattern_flags: self.pattern_flags.into(),
            trips: self.trips.into(),
            trip_times: self.trip_times.into(),
            times: self.times.into(),
            strings: self.strings.into(),
            service_words: self.words as u32,
            service_bits: self.bits.into(),
            stop_pattern_off: stop_pattern_off.into(),
            stop_patterns: stop_patterns.into(),
            continuations: self.continuations.into(),
            official_transfers: self.official.into(),
            guarantees: self.guarantees.into(),
            feeds: self.feeds,
            trip_aliases: self.trip_aliases.into(),
            station_aliases: self.station_aliases.into(),
            line_colors: flat.line_colors.into(),
            sector_points: self.sector_points.into(),
            stop_levels: stop_levels.into(),
            station_names: station_names.into(),
            station_towns: station_towns.iter().map(|t| t.as_str()).collect(),
            call_stops: self.call_stops.into(),
            stop_change_secs: stop_change_secs.into(),
            // (the region's station registries give them once the feeds are one timetable: crate::numbers)
            station_numbers: Default::default(),
        };
        tt.set_station_stops(&flat.station_stops);
        tt
    }
}

/// A line's category (`Line::category`: what the page takes the mode, the colour and the vehicle's length from)
/// for a feed that gives none (docs/line-colours.md, "Germany and Austria"): the letters its name begins with ("RE 5", "S3", "RJX",
/// "ICE 71", "U6", "STR"), else by its kind for trains (DB's long-distance lines are named by number: 101 is an ICE,
/// 102 an IC), else the mode's plain one.
fn category_of(name: &str, route_type: u16, mode: Mode) -> String {
    let letters: String = name.trim().chars().take_while(|c| c.is_alphabetic()).flat_map(char::to_uppercase).collect();
    if (1..=4).contains(&letters.chars().count()) {
        return letters;
    }
    match (mode, route_type) {
        (Mode::Rail, 101) => "ICE",
        (Mode::Rail, 102) => "IC",
        (Mode::Rail | Mode::RackRail, _) => "R",
        (Mode::Metro, _) => "U",
        (Mode::Tram, _) => "T",
        (Mode::Boat, _) => "BAT",
        (Mode::Cableway | Mode::Lift, _) => "PB",
        (Mode::Funicular, _) => "FUN",
        (Mode::Bus | Mode::OnDemand | Mode::Other, _) => "B",
    }
    .to_string()
}

/// A feed's blocks (`block_id`: the trips one vehicle runs one after the other) as continuations: on each day a trip
/// runs, the vehicle's next trip is the block's first one to leave after it arrives that day; where that one begins
/// at the station the trip ends at within [`BLOCK_WAIT`], the traveller may stay seated. One block can hold several
/// trips leaving within that time on days they share (DELFI's do: other vehicles' or other weeks' runs), but on a
/// day the vehicle goes on as one of them. `(from trip row, to trip row, the days)`.
fn block_links(data: &FeedData, station_of_row: &[u32], days: &dyn Fn(u32) -> Vec<u64>) -> Vec<(u32, u32, Vec<u64>)> {
    let runs = &data.runs;
    let mut blocks: FxHashMap<&[u8], Vec<u32>> = FxHashMap::default();
    for (t, tr) in data.trip_rows.iter().enumerate() {
        let block = tr.block.raw(&data.trips_buf);
        if !block.is_empty() && runs.has(t as u32) && !data.freq.contains_key(&(t as u32)) {
            blocks.entry(block).or_default().push(t as u32);
        }
    }
    let mut out = Vec::new();
    let first_dep = |t: u32| runs.start[t as usize] + runs.rels.get(runs.rel[t as usize])[1];
    for (_, mut trips) in blocks {
        if trips.len() < 2 {
            continue;
        }
        trips.sort_unstable_by_key(|&t| (first_dep(t), t));
        let deps: Vec<i32> = trips.iter().map(|&t| first_dep(t)).collect();
        for &a in &trips {
            let (calls, rel) = (runs.calls(a), runs.rels.get(runs.rel[a as usize]));
            let (arr, end) = (runs.start[a as usize] + rel[rel.len() - 2], station_of_row[call_stop(calls[calls.len() - 1]) as usize]);
            // the days on which the vehicle's next trip after `a` is not known yet
            let mut open: Option<Vec<u64>> = None;
            for (i, &b) in trips.iter().enumerate().skip(deps.partition_point(|&d| d < arr)) {
                if deps[i] > arr + BLOCK_WAIT {
                    break;
                }
                if b == a {
                    continue;
                }
                let rest = open.get_or_insert_with(|| days(a));
                let next: Vec<u64> = days(b).iter().zip(rest.iter()).map(|(x, y)| x & y).collect();
                if next.iter().all(|&w| w == 0) {
                    continue;
                }
                for (r, n) in rest.iter_mut().zip(&next) {
                    *r &= !n;
                }
                if station_of_row[call_stop(runs.calls(b)[0]) as usize] == end {
                    out.push((a, b, next));
                }
                if rest.iter().all(|&w| w == 0) {
                    break;
                }
            }
        }
    }
    out.sort_unstable();
    out
}

/// The trips of a feed as it gives them: a unit for every trip row that has a run, a frequency template's
/// departures in the template's place. `svc_base`: [`Builder::add_services`].
fn units_of(data: &FeedData, min_headway: u32, svc_base: u32, rep: &mut ImportReport) -> Vec<Unit> {
    let runs = &data.runs;
    let mut units = Vec::with_capacity(data.trip_rows.len());
    for (t, tr) in data.trip_rows.iter().enumerate() {
        if !runs.has(t as u32) {
            continue;
        }
        let unit = Unit { src: t as u32, sub: 0, seq: runs.seq[t], rel: runs.rel[t], start: runs.start[t], shift: 0, line: tr.route, service: svc_base + tr.service, headway: 0, freq: false };
        match data.freq.get(&(t as u32)) {
            None => units.push(unit),
            Some(windows) => {
                rep.frequency_templates += 1;
                let first_dep = runs.start[t] + runs.rels.get(runs.rel[t])[1];
                for &(start, end, headway) in windows {
                    let Some(deps) = frequency_departures(start, end, headway, min_headway) else {
                        rep.frequency_malformed += 1;
                        continue;
                    };
                    for d in deps {
                        rep.frequency_trips_materialised += 1;
                        let shift = d - first_dep;
                        units.push(Unit { start: runs.start[t] + shift, shift, headway: headway.min(u16::MAX as u32) as u16, freq: true, ..unit });
                    }
                }
            }
        }
    }
    units
}

/// Type 1 rows of a feed that a more specific type 2 or 3 row of it speaks against for some pairs of vehicles: same
/// stops, each side the same or inside the type 1 row's (a trip of its route, anything at its stop), and not the
/// same row. Counted for the report; the guaranteed connection is kept.
fn narrower_rows(data: &FeedData) -> u64 {
    let raw = &data.raw_tf;
    if raw.guaranteed.is_empty() || raw.narrower.is_empty() {
        return 0;
    }
    let pairs: FxHashSet<(u32, u32)> = raw.guaranteed.iter().map(|g| (g.0, g.1)).collect();
    let mut by_pair: FxHashMap<(u32, u32), Vec<((GuaranteeScope, u32), (GuaranteeScope, u32))>> = FxHashMap::default();
    for n in &raw.narrower {
        if pairs.contains(&(n.0, n.1)) {
            by_pair.entry((n.0, n.1)).or_default().push((n.2, n.3));
        }
    }
    let within = |outer: (GuaranteeScope, u32), inner: (GuaranteeScope, u32)| match outer.0 {
        GuaranteeScope::Stop => true,
        GuaranteeScope::Line => inner == outer || (inner.0 == GuaranteeScope::Trip && data.trip_rows.get(inner.1 as usize).is_some_and(|t| t.route == outer.1)),
        GuaranteeScope::Trip => inner == outer,
    };
    raw.guaranteed.iter().filter(|g| by_pair.get(&(g.0, g.1)).is_some_and(|v| v.iter().any(|&(f, t)| (f, t) != (g.2, g.3) && within(g.2, f) && within(g.3, t)))).count() as u64
}

// ---------------------------------------------------------------------------
// The pipeline
// ---------------------------------------------------------------------------

/// Leaves out the calls no vehicle can make ([`crate::runs::possible_calls`]): of a feed whose stop rows are not
/// all where its trips go. DELFI's are not: it has stops at 0° N 25° W, and stop times of buses in the Harz at a
/// stop in Einbeck, 56 km off, a minute from the stops before and after. Counted in the report; a trip left with
/// fewer than two calls is no trip.
fn drop_impossible_calls(data: &mut FeedData, rep: &mut ImportReport) {
    use crate::runs::{impossible, possible_calls};
    // per sequence: has it a hop long enough at all (few have: most trips are buses)
    let (mut far, mut touched) = (vec![None; data.runs.seqs.len()], vec![false; data.stop_rows.len()]);
    let (mut pos, mut calls, mut rel) = (Vec::new(), Vec::new(), Vec::new());
    for t in 0..data.runs.seq.len() as u32 {
        let s = data.runs.seq[t as usize] as usize;
        if s == NONE as usize || s >= far.len() {
            continue;
        }
        let (rows, all) = (&data.stop_rows, data.runs.calls(t));
        if !*far[s].get_or_insert_with(|| all.windows(2).any(|w| impossible(rows[call_stop(w[0]) as usize].pos, rows[call_stop(w[1]) as usize].pos, 0))) {
            continue;
        }
        pos.clear();
        pos.extend(all.iter().map(|&c| rows[call_stop(c) as usize].pos));
        let (times, start) = data.runs.times(t);
        let Some(keep) = possible_calls(&pos, times) else { continue };
        rep.calls_impossible += (all.len() - keep.len()) as u64;
        rep.trips_with_impossible_calls += 1;
        for i in (0..all.len()).filter(|i| !keep.contains(i)) {
            let sr = call_stop(all[i]) as usize;
            touched[sr] = true;
            if rep.impossible_examples.len() < 12 && !rep.impossible_examples.iter().any(|e| e.starts_with(&rows[sr].id)) {
                let near = &rows[call_stop(all[if i > 0 { i - 1 } else { 1 }]) as usize];
                rep.impossible_examples.push(format!("{} \"{}\", {:.0} km from \"{}\"", rows[sr].id, rows[sr].name, rows[sr].pos.dist_m(&near.pos) / 1000.0, near.name));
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
    let (mut still, mut seen) = (vec![false; data.stop_rows.len()], vec![false; data.runs.seqs.len()]);
    for t in 0..data.runs.seq.len() as u32 {
        let s = data.runs.seq[t as usize];
        if s != NONE && !std::mem::replace(&mut seen[s as usize], true) {
            for &c in data.runs.calls(t) {
                still[call_stop(c) as usize] = true;
            }
        }
    }
    for r in (0..touched.len()).filter(|&r| touched[r] && !still[r]) {
        data.used[r] = false;
        rep.stops_only_impossible += 1;
    }
}

/// Trains of a feed whose routes are named by something else than what the trains are (ÖBB: route "A11", trips
/// "RJX 162", "NJ 466", "D 1130" on it): each kind of train on a route becomes a line of its own, named by the
/// kind, as the Swiss feed has them ("RJX"). A trip's kind is the letters its `trip_short_name` begins with, before
/// the number; a route whose own name begins with them is left alone ("S1", trips "S1 20341"). Returns the lines
/// made.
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
        let kind: String = short.chars().take(letters).flat_map(char::to_uppercase).collect();
        if !(1..=4).contains(&letters) || !short.chars().nth(letters).is_some_and(|c| c == ' ' || c.is_ascii_digit()) || data.lines[route as usize].name.to_uppercase().starts_with(&kind) {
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
    infra: &[(PathBuf, Infra)],
    overrides: &Overrides,
    rep: &mut ImportReport,
) -> Result<Vec<u32>> {
    let (f, first_station, first_stop) = (done.len() as FeedIdx, b.stations.len(), b.stops.len());
    let (stop_of_row, station_of_row, trips) = match input.kind {
        FeedKind::Swiss => {
            let atlas = atlas.unwrap_or_default();
            (rep.atlas_boarding_points, rep.atlas_missing_files) = (atlas.points.len() as u64, atlas.missing.clone());
            let (stations, stops, stop_of_row, sides) = build_stops(&data.stop_rows, &data.used, &atlas, rep);
            (b.stop_feed, b.station_feed, b.stop_source, b.station_keys) = (vec![f; stops.len()], vec![f; stations.len()], sides.sources, sides.keys);
            // the registry's sector signs: on the first boarding point with the id they hang on
            let mut first: FxHashMap<&str, u32> = FxHashMap::default();
            for (i, s) in stops.iter().enumerate().filter(|(_, s)| !s.sloid.is_empty()) {
                first.entry(s.sloid.as_str()).or_insert(i as u32);
            }
            for (sloid, signs) in &atlas.sectors {
                if let Some(&stop) = first.get(sloid.as_str()) {
                    for (sign, pos) in signs.iter().filter(|(sign, _)| sign.is_ascii() && sign.len() <= 4) {
                        let mut name = [0u8; 4];
                        name[..sign.len()].copy_from_slice(sign.as_bytes());
                        b.sector_points.push(SectorPoint { stop, pos: *pos, name });
                    }
                }
            }
            b.sector_points.sort_unstable_by_key(|p| (p.stop, p.name, p.pos.lat, p.pos.lon));
            drop(first);
            (b.stations, b.stops) = (stations, stops);
            places.index(b, first_station, first_stop);
            let station_of_row = stop_of_row.iter().map(|&s| if s == NONE { NONE } else { b.stops[s as usize].station }).collect();
            (stop_of_row, station_of_row, None)
        }
        FeedKind::Ifopt => {
            let registry = Zhv::load_all(&input.registries, infra)?;
            let prefix = if f == 0 { String::new() } else { format!("{}:", input.id) };
            let local = ifopt::resolve(&prefix, &data.stop_rows, &data.used, &registry, rep);
            drop(registry);
            // while its stations are joined, those not yet joined are numbered past the timetable's
            let n_there = b.stations.len() as u32;
            let station_of = |target: &[Option<(u32, How)>]| -> Vec<u32> {
                local.stop_of_row.iter().map(|&s| if s == NONE { NONE } else { let l = local.stops[s as usize].station; target[l as usize].map_or(n_there + l, |t| t.0) }).collect()
            };
            let mut target = vec![None; local.stations.len()];
            let mut ctx = FeedCtx { idx: f, id: &input.id, kind: input.kind, owns: owns[f as usize].clone(), data, svc_base, station_of_row: station_of(&target), trips: TripIndex::new(data, &station_of(&target)) };
            if f > 0 {
                // (a train station: trains call there, or its registry says it has tracks)
                let rail: Vec<bool> = stations::rail_stations(&ctx, n_there as usize + local.stations.len())[n_there as usize..].iter().zip(&local.stations).map(|(r, ls)| *r || ls.tracks).collect();
                let own = stations::Owners { f, owns };
                target = stations::by_key_and_name(b, places, own, &local, &rail, overrides);
                // (before the calls: where this feed has one station for the trains and the buses in front and
                // the timetable two, the buses' calls would give it to the bus stop)
                stations::by_place(b, places, own, &local, &rail, n_there, &mut target, overrides);
                // the stations the same journeys call at: found with what is joined so far, twice over
                for _ in 0..3 {
                    ctx.station_of_row = station_of(&target);
                    ctx.trips.set_stations(data, &ctx.station_of_row);
                    done.push(ctx);
                    let soft = stations::near_rail(b, places, own, &local, &rail, n_there, &target);
                    let pairs = pairs::find(b, done, Some(f), Some(&soft), &mut PairStats::default());
                    let made = stations::by_calls(b, places, own, done, &pairs, &local, n_there, &mut target, overrides);
                    ctx = done.pop().expect("pushed above");
                    if made == 0 {
                        break;
                    }
                }
                stations::by_place(b, places, own, &local, &rail, n_there, &mut target, overrides);
            }
            let (stop_of_row, station_of_row) = stations::place(b, places, f, owns, local, &target);
            (stop_of_row, station_of_row, Some(ctx.trips))
        }
    };
    let trips = match trips { Some(mut t) => { t.set_stations(data, &station_of_row); t } None => TripIndex::new(data, &station_of_row) };
    let ctx = FeedCtx { idx: f, id: &input.id, kind: input.kind, owns: owns[f as usize].clone(), data, svc_base, station_of_row, trips };
    places.mark_rail(&ctx);
    places.feeds_at.resize(b.stations.len(), 0);
    for &st in ctx.station_of_row.iter().filter(|&&st| st != NONE) {
        places.feeds_at[st as usize] |= 1 << f;
    }
    done.push(ctx);
    Ok(stop_of_row)
}

/// The trips of a feed after the join: as the feed gives them ([`units_of`]), but a cut trip is its
/// pieces, and the trip itself only on the days it still runs whole.
fn units_after_join(b: &mut Builder, f: FeedIdx, data: &mut FeedData, decided: &Decided, min_headway: u32, svc_base: u32, rep: &mut ImportReport) -> (Vec<Unit>, Vec<Piece>) {
    let mut units = units_of(data, min_headway, svc_base, rep);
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
        let calls: Vec<u64> = data.runs.calls(pc.src)[pc.from as usize..=pc.to as usize].to_vec();
        let (rel, start) = data.runs.times(pc.src);
        let base = rel[2 * pc.from as usize];
        let rel: Vec<i32> = rel[2 * pc.from as usize..2 * pc.to as usize + 2].iter().map(|r| r - base).collect();
        let (seq, rel) = data.runs.intern(&calls, &rel);
        units.push(Unit { src: pc.src, sub: i as u32 + 1, seq, rel, start: start + base, shift: 0, line: data.trip_rows[pc.src as usize].route, service: b.service_of(days), headway: 0, freq: false });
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
    let (n, mut reps, mut jr) = (inputs.len(), vec![ImportReport::default(); inputs.len()], JoinReport::default());
    let tt = std::thread::scope(|s| -> Result<Timetable> {
        let atlas_dir = (inputs[0].kind == FeedKind::Swiss).then(|| inputs[0].registries.first().map(|r| r.path.as_path())).flatten();
        let h_atlas = s.spawn(move || atlas::load(atlas_dir));
        let (mut ph, mut feeds) = (Phases { last: Instant::now() }, Vec::with_capacity(n));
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
        // the infrastructure managers' files, each once: those that hold for days of the timetable
        let (mut infra, mut tried): (Vec<(PathBuf, Infra)>, FxHashSet<&Path>) = Default::default();
        for r in inputs.iter().flat_map(|i| i.registries.iter()).filter(|r| r.format == infra::FORMAT) {
            if !tried.insert(&r.path) {
                continue;
            }
            let i = infra::load(&r.path).with_context(|| format!("registry {}", r.id))?;
            match i.valid {
                Some((from, to)) if to < start || from > end => {
                    jr.warnings.push(format!("registry {} holds for {} .. {}, none of the timetable's days ({} .. {}): not read; fetch the current year's file", r.id, time::fmt_date(from), time::fmt_date(to), time::fmt_date(start), time::fmt_date(end)));
                    continue;
                }
                Some((_, to)) if today.is_some_and(|t| t > to) => jr.warnings.push(format!("registry {} ended on {}: fetch the current year's file", r.id, time::fmt_date(to))),
                _ => {}
            }
            infra.push((r.path.clone(), i));
        }
        ph.last = Instant::now();
        let svc_base: Vec<u32> = feeds.iter().map(|data| b.add_services(&data.cal)).collect();
        let owns: Vec<Vec<[u8; 2]>> = inputs.iter().map(|i| i.countries.iter().filter(|c| c.len() == 2).map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect()).collect();
        let prefix: Vec<String> = inputs.iter().enumerate().map(|(f, i)| if f == 0 { String::new() } else { format!("{}:", i.id) }).collect();

        // ---- stops and stations, feed by feed
        let (overrides, mut places, mut ctxs, mut stop_of_row, mut atlas) = (Overrides::checked_in(), Places::default(), Vec::with_capacity(n), Vec::with_capacity(n), Some(wait(h_atlas, "atlas")?));
        for f in 0..n {
            let before = (b.stations.len(), b.stops.len());
            stop_of_row.push(place_feed(&mut b, &mut places, &mut ctxs, &inputs[f], &feeds[f], svc_base[f], &owns, atlas.take(), &infra, &overrides, &mut reps[f])?);
            ph.mark(&mut reps[f], if f == 0 { "stops" } else { "stops, stations joined" });
            jr.feeds.push(FeedLine {
                id: inputs[f].id.clone(), name: inputs[f].name.clone(), start: feeds[f].start, end: feeds[f].end,
                expired: today.is_some_and(|t| t > feeds[f].end), stations: (b.stations.len() - before.0) as u64, stops: (b.stops.len() - before.1) as u64,
                joined: places.joined.get(f).copied().unwrap_or_default(),
                trips_read: ctxs[f].trips.mode.iter().filter(|&&m| m != UNUSABLE).count() as u64 + feeds[f].freq.len() as u64,
                calls_at_station: reps[f].stop_times_at_station, calls_left_out: reps[f].stop_times_not_a_stop,
                calls_impossible: reps[f].calls_impossible, trips_impossible: reps[f].trips_impossible, ..Default::default()
            });
        }

        // ---- the same journeys in two feeds, and who carries what
        let t_join = Instant::now();
        let decided = if n > 1 {
            let same_place = stations::near_other_feed(&b, &places);
            let pairs = pairs::find(&b, &ctxs, None, Some(&same_place), &mut jr.pairs);
            cut::decide(&b, &ctxs, &pairs, &|st| b.station_keys[st as usize].1)
        } else {
            Decided { pieces: vec![Vec::new()], whole: vec![FxHashMap::default()], ..Default::default() }
        };
        jr.unjoined(&b, &places, &ctxs, inputs, &owns);
        if n > 1 {
            ph.mark(&mut reps[0], "join: same journeys, cuts");
        }

        // ---- trips: the feeds' own, and the pieces of the cut ones (the feeds are changed for those: the join's
        // view of them is put aside meanwhile)
        let parts: Vec<CtxParts> = ctxs.into_iter().map(FeedCtx::parts).collect();
        let (mut added, mut line_bases) = (Vec::with_capacity(n), Vec::with_capacity(n));
        for f in 0..n {
            let (units, pieces) = units_after_join(&mut b, f as FeedIdx, &mut feeds[f], &decided, inputs[f].min_headway_s, svc_base[f], &mut reps[f]);
            let lists = inputs[f].colours.iter().map(|c| Ok((c.id.clone(), colours::List::load(c)?))).collect::<Result<Vec<_>>>()?;
            let (outside, counts) = colours::line_colours(&feeds[f], &lists);
            reps[f].lines_own_colour = feeds[f].lines.iter().filter(|l| l.colors != [0; 8]).count() as u64;
            (reps[f].lines_listed_colour, reps[f].lines_colour_split, reps[f].rides_colour_unlisted) = (counts.listed, counts.split, counts.unlisted_rides);
            let line_base = b.add_lines(&feeds[f], &prefix[f], inputs[f].kind == FeedKind::Ifopt, &outside);
            line_bases.push(line_base);
            let (trips_before, pats_before) = (b.trips.len(), b.pats.len());
            added.push(b.add_trips(f as FeedIdx, &prefix[f], &feeds[f], &feeds[f].runs, units, &pieces, &stop_of_row[f], line_base, &mut reps[f])?);
            ph.mark(&mut reps[f], "patterns (group, sort, split), trips, times, strings");
            let line = &mut jr.feeds[f];
            (line.trips, line.patterns, line.pieces) = ((b.trips.len() - trips_before) as u64, (b.pats.len() - pats_before) as u64, pieces.len() as u64);
            for (t, cut) in decided.cuts.iter().filter(|(t, _)| t.feed as usize == f) {
                let piece = cut.groups.iter().any(|g| g.segs.iter().any(|s| matches!(s, Seg::Kept { piece, .. } if *piece != NONE)));
                if piece {
                    line.trips_cut += 1;
                } else if decided.whole[f].contains_key(&t.row) {
                    line.trips_fewer_days += 1;
                } else {
                    line.trips_gone += 1;
                }
            }
        }

        // ---- transfers, continuations, aliases
        let ctxs: Vec<FeedCtx> = parts.into_iter().enumerate().map(|(f, p)| p.with(&inputs[f].id, &feeds[f])).collect();
        let res = Resolver::new(&b, &decided, &ctxs, &added);
        for f in 0..n {
            let links: Vec<(u32, u32, ServiceIdx)> = if inputs[f].infer_continuations {
                block_links(&feeds[f], &ctxs[f].station_of_row, &|row| b.days(ctxs[f].service(row)).to_vec()).into_iter().map(|(x, y, d)| (x, y, b.service_of(&d))).collect()
            } else {
                Vec::new()
            };
            jr.feeds[f].block_links = links.len() as u64;
            b.add_transfers(&feeds[f], &stop_of_row[f], svc_base[f], line_bases[f], &FeedEnds { res: &res, feed: f as FeedIdx }, &links, &mut reps[f]);
            ph.mark(&mut reps[f], "transfers, continuations");
        }
        // the infrastructure managers' tracks and change times, over the feeds' own, where trains call in the joined
        // timetable (on the report of the first feed that reads the file)
        for (path, i) in &infra {
            let line = b.add_infra(i);
            if let Some(f) = inputs.iter().position(|inp| inp.registries.iter().any(|r| r.path == *path)) {
                reps[f].notes.push(line);
            }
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
            (jr.joined, jr.unclean, jr.unclean_examples) = (crate::join::report::by_pair_lines(&decided.joined, &name), crate::join::report::by_pair_lines(&decided.unclean, &name), decided.unclean_examples.clone());
            (jr.conflicts, jr.too_many_covers, jr.ends_given, jr.secs) = (decided.conflicts, decided.too_many_covers, decided.ends_given, t_join.elapsed().as_secs_f64());
        }
        drop(res);
        drop(ctxs);
        for (f, input) in inputs.iter().enumerate() {
            b.feeds.push(Feed { id: input.id.clone(), name: input.name.clone(), version: feeds[f].version.clone(), countries: input.countries.clone(), start_date: feeds[f].start, end_date: feeds[f].end, attribution: input.credit.clone(), timezone: input.timezone.clone() });
            if jr.feeds[f].expired {
                jr.warnings.push(format!("feed {} ({}) ended on {}: its trips are in the timetable, but none runs today or later; fetch a current file", input.id, input.name, time::fmt_date(feeds[f].end)));
            }
        }
        let version = feeds[0].version.clone();
        drop(feeds);
        (jr.stations, jr.stops, jr.station_aliases) = (b.stations.len() as u64, b.stops.len() as u64, b.station_aliases.len() as u64);
        jr.numbered(&b, &places, &owns);
        let feed_region: Vec<_> = inputs.iter().map(|i| region::of_feed(&i.id).map(|(r, _)| r)).collect();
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
        for ctx in ctxs {
            let (days, mut seq_days) = ((ctx.data.end - ctx.data.start + 1) as f64, vec![0u64; ctx.data.runs.seqs.len()]);
            for (row, _) in ctx.trips.mode.iter().enumerate().filter(|(_, &m)| m == Mode::Rail as u8) {
                seq_days[ctx.data.runs.seq[row] as usize] += crate::join::count_days(b.days(ctx.service(row as u32))) as u64;
            }
            for (seq, &d) in seq_days.iter().enumerate().filter(|(_, &d)| d > 0) {
                let st = ctx.trips.seq_stations(seq as u32);
                for &s in &st[..st.len() - 1] {
                    per_day[s as usize] += d as f64 / days;
                }
            }
        }
        // the train stations of every feed, on a grid of about two kilometres
        let grid = Grid::new(50.0, b.stations.iter().enumerate().filter(|&(st, _)| places.rail[st]).map(|(st, s)| (st as u32, s.pos)));
        let mut found = Vec::new();
        for (st, station) in b.stations.iter().enumerate() {
            let country = b.station_keys[st].1;
            let Some(owner) = (0..owns.len()).find(|&f| country[0] != 0 && owns[f].contains(&country)) else { continue };
            // (a station of a feed of that very country is not one abroad: where two feeds of a country name
            // their stations by the same registry, the key says whether they are one, and the local railways of
            // Austria's regional sets, the Traunseetram's Gmunden Seebahnhof, are in no other set)
            if owns[b.station_feed[st] as usize].contains(&country) || places.feeds_at[st] & (1 << owner) != 0 || per_day[st] < crate::join::report::BUSY_PER_DAY || station.pos.is_none() {
                continue;
            }
            let mut has_near = false;
            grid.near(station.pos, 1, |o| {
                if places.feeds_at[o as usize] & (1 << owner) != 0 && b.stations[o as usize].pos.dist_m(&station.pos) <= 2000.0 {
                    has_near = true;
                }
            });
            if has_near {
                found.push(Unjoined { id: station.gtfs_id.clone(), name: station.name.clone(), feed: inputs[b.station_feed[st] as usize].id.clone(), country: String::from_utf8_lossy(&country).into_owned(), per_day: per_day[st] });
            }
        }
        found.sort_by(|a, b| b.per_day.partial_cmp(&a.per_day).expect("numbers").then_with(|| a.id.cmp(&b.id)));
        self.unjoined_busy = found.len() as u64;
        found.truncate(60);
        self.unjoined = found;
    }

    /// How many stations with trains have a UIC number, by country (of the countries a feed that is not the
    /// Swiss one owns).
    fn numbered(&mut self, b: &Builder, places: &Places, owns: &[Vec<[u8; 2]>]) {
        let mut by: std::collections::BTreeMap<[u8; 2], (u64, u64)> = Default::default();
        for (st, station) in b.stations.iter().enumerate() {
            let country = b.station_keys[st].1;
            if places.rail[st] && owns.iter().skip(1).any(|o| o.contains(&country)) {
                let e = by.entry(country).or_default();
                (e.0, e.1) = (e.0 + (station.didok != 0) as u64, e.1 + 1);
            }
        }
        self.numbered = by.into_iter().map(|(c, (with, all))| (String::from_utf8_lossy(&c).into_owned(), with, all)).collect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The infrastructure manager's track is the label of a stop trains call at, with its sectors, over a feed's
    /// own; its change time is the official one: over a feed's shorter and longer time alike, new where a feed has
    /// none, a track to itself included; a pair it does not name keeps the feed's. A stop only buses call at under
    /// a track's id gets neither; one a train calls at in any feed gets both.
    #[test]
    fn infrastructure_tracks_and_change_times() {
        let mut b = Builder::new(0, 1);
        for (id, label) in [("at:1:1:0:1", "01"), ("at:1:1:0:2", "A"), ("at:1:1:0:3", ""), ("x", ""), ("at:1:1:0:4", "B"), ("at:1:1:0:5", "")] {
            b.stops.push(Stop { gtfs_id: id.into(), sloid: if id == "x" { String::new() } else { id.into() }, station: 0, pos: LatLon::NONE, label: label.into(), sectors: String::new(), precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0 });
        }
        for mode in [Mode::Rail, Mode::Bus] {
            b.lines.push(Line { gtfs_route_id: String::new(), name: String::new(), category: String::new(), mode, route_type: 0, agency: 0, colors: [0; 8] });
        }
        // a train at 0, 1, 2 and x; a bus at 4 and 5, and a train of another feed at 5
        for (line, stops) in [(0, vec![0, 1, 2, 3]), (1, vec![4, 5]), (0, vec![5])] {
            b.pats.push(Pattern { line, stops_off: b.pattern_stops.len() as u32, trips_off: 0, n_trips: 0, n_stops: stops.len() as u16, marks: 0 });
            b.pattern_stops.extend(stops);
        }
        let o = |from, to, secs| OfficialTransfer { from, to, secs, pad: 0 };
        b.official = vec![o(0, 1, 60), o(1, 0, 600), o(0, 2, 120), o(0, 1, 90)];
        let mut infra = Infra { changes: vec![("at:1:1:0:1".into(), "at:1:1:0:2".into(), 180), ("at:1:1:0:2".into(), "at:1:1:0:1".into(), 180), ("at:1:1:0:1".into(), "at:1:1:0:1".into(), 120), ("at:1:1:0:1".into(), "at:9:9:0:9".into(), 300), ("at:1:1:0:1".into(), "at:1:1:0:4".into(), 300)], ..Default::default() };
        for (id, track, sectors) in [("at:1:1:0:1", "1", ""), ("at:1:1:0:2", "2", "B-E"), ("at:1:1:0:4", "4", ""), ("at:1:1:0:5", "5", "")] {
            infra.tracks.insert(id.into(), (track.into(), sectors.into()));
        }
        let line = b.add_infra(&infra);
        let labels: Vec<(&str, &str)> = b.stops.iter().map(|s| (s.label.as_str(), s.sectors.as_str())).collect();
        assert_eq!(labels, [("1", ""), ("2", "B-E"), ("", ""), ("", ""), ("B", ""), ("5", "")]);
        b.official.sort_unstable_by_key(|o| (o.from, o.to));
        assert_eq!(b.official, vec![o(0, 0, 120), o(0, 1, 180), o(0, 2, 120), o(1, 0, 180)]);
        assert!(line.contains("3 stops named (1 over another of a feed's labels, 1 that had none; 1 with sectors), 1 stops under a track's id that no train"), "{line}");
        assert!(line.contains("3 between two stops (2 over a feed's own: 1 longer, 0 equal, 1 shorter; 1 new), 2 of the file's pairs"), "{line}");
    }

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
