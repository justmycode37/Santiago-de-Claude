//! Swiss national GTFS feed + atlas registry importer into [`kante_core::Timetable`].

use anyhow::{anyhow, bail, ensure, Context, Result};
use kante_core::{
    time::{self, Date},
    *,
};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::sync::{
    mpsc::{channel, sync_channel, Sender, SyncSender},
    Mutex,
};
use std::{
    cmp::Ordering,
    fmt,
    fs::File,
    io::{BufReader, Read},
    path::{Path, PathBuf},
    thread::ScopedJoinHandle,
    time::Instant,
};
use zip::ZipArchive;

#[derive(Clone, Debug)]
pub struct ImportOptions {
    pub gtfs_zip: PathBuf,
    pub atlas_dir: Option<PathBuf>,
    pub min_headway_s: u32,
}
impl Default for ImportOptions {
    fn default() -> Self {
        Self { gtfs_zip: PathBuf::from("data/raw/gtfs/gtfs.zip"), atlas_dir: None, min_headway_s: 300 }
    }
}
pub fn import(opts: &ImportOptions) -> Result<Timetable> {
    run_import(opts).map(|(tt, _)| tt)
}
pub fn import_with_report(opts: &ImportOptions) -> Result<(Timetable, ImportReport)> {
    run_import(opts)
}
/// Every row of `stops.txt` with a valid coordinate, without importing the rest.
pub fn stop_positions(gtfs_zip: &Path) -> Result<Vec<LatLon>> {
    let buf = zip_read(&mut zip_open(gtfs_zip)?, "stops.txt")?;
    let mut t = Table::new("stops.txt", &buf, b',')?;
    let (lat, lon, mut out) = (t.col("stop_lat")?, t.col("stop_lon")?, Vec::new());
    while t.next() {
        if let Some(p) = valid_coord(parse_f64(t.get(lat)), parse_f64(t.get(lon)), true) {
            out.push(p);
        }
    }
    Ok(out)
}
fn valid_coord(lat: Option<f64>, lon: Option<f64>, reject_zero: bool) -> Option<LatLon> {
    let (a, o) = (lat?, lon?);
    ((-90.0..=90.0).contains(&a) && (-180.0..=180.0).contains(&o) && (!reject_zero || (a, o) != (0.0, 0.0)))
        .then(|| LatLon::from_deg(a, o))
}
#[derive(Clone, Debug, Default)]
pub struct ImportReport {
    pub agencies: u64,
    pub routes: u64,
    pub trip_rows: u64,
    pub stop_rows: u64,
    pub stop_rows_parents: u64,
    pub stop_time_rows: u64,
    pub stop_times_bytes: u64,
    pub calendar_rows: u64,
    pub calendar_date_rows: u64,
    pub transfer_rows: u64,
    pub frequency_rows: u64,
    pub routes_unknown_agency: u64,
    pub trips_malformed: u64,
    pub trips_unknown_route: u64,
    pub trips_unknown_service: u64,
    pub trips_duplicate_id: u64,
    pub trips_without_stop_times: u64,
    pub trips_single_stop: u64,
    pub trips_no_times: u64,
    pub trips_too_long: u64,
    pub stop_times_malformed: u64,
    pub stop_times_unknown_trip: u64,
    pub stop_times_unknown_stop: u64,
    pub stop_times_duplicate_seq: u64,
    pub stop_times_resorted: bool,
    pub times_interpolated: u64,
    pub times_clamped: u64,
    pub calendar_malformed: u64,
    pub calendar_dates_malformed: u64,
    pub calendar_dates_out_of_range: u64,
    pub services_only_in_calendar_dates: u64,
    pub stops_duplicate_id: u64,
    pub stops_missing_parent: u64,
    pub stops_bad_coordinate: u64,
    pub frequency_templates: u64,
    pub frequency_unknown_trip: u64,
    pub frequency_malformed: u64,
    pub frequency_trips_materialised: u64,
    pub transfers_type1: u64,
    pub transfers_other_type: u64,
    pub transfers_malformed: u64,
    pub transfers_type2_generic: u64,
    pub transfers_type2_unknown_stop: u64,
    pub transfers_type2_not_a_stop: u64,
    pub transfers_type2_duplicates: u64,
    pub transfers_type2_trip_specific: u64,
    pub trip_specific_shorter: u64,
    pub trip_specific_equal: u64,
    pub trip_specific_longer: u64,
    pub trip_specific_no_generic: u64,
    pub trip_specific_resolvable: u64,
    pub transfers_type4: u64,
    pub continuations_unknown_trip: u64,
    pub continuations_unknown_service: u64,
    pub continuations_duplicate: u64,
    pub continuations_same_stop: u64,
    pub continuations_same_station: u64,
    pub continuations_other_station: u64,
    pub continuations_negative_wait: u64,
    pub continuations_wait_about_minus_24h: u64,
    pub continuations_wait_over_1h: u64,
    pub continuations_not_at_trip_ends: u64,
    pub notes: Vec<String>,
    pub atlas_boarding_points: u64,
    pub atlas_missing_files: Vec<String>,
    pub stops_precision_edge: u64,
    pub stops_precision_edge_at_station: u64,
    pub stops_precision_station: u64,
    pub stops_pos_atlas: u64,
    pub stops_pos_sectors: u64,
    pub stops_pos_sectors_sibling: u64,
    pub stops_pos_gtfs: u64,
    pub stops_label_gtfs: u64,
    pub stops_label_atlas: u64,
    pub stops_with_sectors: u64,
    pub stops_sectors_without_points: u64,
    pub stops_edge_not_in_atlas: u64,
    pub stops_atlas_vs_gtfs_over_5m: u64,
    pub stops_atlas_vs_gtfs_over_50m: u64,
    pub pattern_keys: u64,
    pub stations_without_stops: u64,
    pub trip_rows_per_service: Vec<u32>,
    pub phases: Vec<(String, f64)>,
    pub total_secs: f64,
}
impl ImportReport {
    pub fn trip_rows_active(&self, tt: &Timetable, date: Date) -> u64 {
        self.trip_rows_per_service
            .iter()
            .enumerate()
            .filter(|(s, _)| tt.service_active(*s as u32, date))
            .map(|(_, &n)| n as u64)
            .sum()
    }
}
impl fmt::Display for ImportReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let s = self;
        let miss = if s.atlas_missing_files.is_empty() {
            String::new()
        } else {
            format!("  (missing files: {})", s.atlas_missing_files.join(", "))
        };
        writeln!(
            f,
            "input rows\n  agencies {}  routes {}  trips {}  stops {} ({} parents)  stop_times {} ({} MB)\n\
             \x20 calendar {}  calendar_dates {}  transfers {}  frequencies {}\n\
             skipped / repaired\n  routes: unknown agency {}   trips: malformed {} unknown route {} unknown service {} duplicate id {}\n\
             \x20 trips dropped: no stop_times {} single stop {} no times {} too long {}\n\
             \x20 stop_times: malformed {} unknown trip {} unknown stop {} duplicate sequence {} resorted {}\n\
             \x20 times: interpolated {} clamped (ran backwards) {}\n\
             \x20 calendar: malformed {}   calendar_dates: malformed {} out of feed range {} services only there {}\n\
             \x20 stops: duplicate id {} missing parent {} bad coordinate {}\n\
             frequencies\n  templates {} -> {} trips materialised; unknown trip {} malformed {}\n\
             transfers\n  type 2 generic {} (unknown stop id {}, id is not a Stop {}, duplicate pair {})\n\
             \x20 type 2 trip/route-specific {} (NOT imported; {} resolvable to two timetable trips; \
             vs generic rule of the stop pair: shorter {} equal {} longer {} no generic rule {})\n\
             \x20 type 4 {} (unknown trip {}, unknown service {}, duplicate {})  type 1 {}  other {}  malformed {}\n\
             \x20 type 4 not linking last stop -> first stop (dropped) {}\n\
             \x20 continuations kept: same stop {} same station {} other station {}; wait < 0: {} (of which <= -20 h: {}), wait > 1 h: {}\n\
             stops\n  atlas boarding points {}{miss}\n\
             \x20 precision: edge {} edge-at-station {} station {}   boarding-point ids not in atlas {}\n\
             \x20 position from: sector centroid {} (via sibling edge {}) atlas {} gtfs {}   label from: platform_code {} atlas designation {}\n\
             \x20 with sectors {} (no sector points in atlas: {})   parent stations without any Stop: {}\n\
             \x20 atlas position differs from GTFS by > 5 m: {}, > 50 m: {}\n\
             patterns: {} distinct (line, stops, flags) keys before the no-overtaking split",
            s.agencies, s.routes, s.trip_rows, s.stop_rows, s.stop_rows_parents, s.stop_time_rows, s.stop_times_bytes >> 20, s.calendar_rows, s.calendar_date_rows,
            s.transfer_rows, s.frequency_rows, s.routes_unknown_agency, s.trips_malformed, s.trips_unknown_route, s.trips_unknown_service, s.trips_duplicate_id,
            s.trips_without_stop_times, s.trips_single_stop, s.trips_no_times, s.trips_too_long, s.stop_times_malformed, s.stop_times_unknown_trip,
            s.stop_times_unknown_stop, s.stop_times_duplicate_seq, s.stop_times_resorted, s.times_interpolated, s.times_clamped, s.calendar_malformed,
            s.calendar_dates_malformed, s.calendar_dates_out_of_range, s.services_only_in_calendar_dates, s.stops_duplicate_id, s.stops_missing_parent,
            s.stops_bad_coordinate, s.frequency_templates, s.frequency_trips_materialised, s.frequency_unknown_trip, s.frequency_malformed, s.transfers_type2_generic,
            s.transfers_type2_unknown_stop, s.transfers_type2_not_a_stop, s.transfers_type2_duplicates, s.transfers_type2_trip_specific, s.trip_specific_resolvable,
            s.trip_specific_shorter, s.trip_specific_equal, s.trip_specific_longer, s.trip_specific_no_generic, s.transfers_type4, s.continuations_unknown_trip,
            s.continuations_unknown_service, s.continuations_duplicate, s.transfers_type1, s.transfers_other_type, s.transfers_malformed, s.continuations_not_at_trip_ends,
            s.continuations_same_stop, s.continuations_same_station, s.continuations_other_station, s.continuations_negative_wait, s.continuations_wait_about_minus_24h,
            s.continuations_wait_over_1h, s.atlas_boarding_points, s.stops_precision_edge, s.stops_precision_edge_at_station, s.stops_precision_station,
            s.stops_edge_not_in_atlas, s.stops_pos_sectors, s.stops_pos_sectors_sibling, s.stops_pos_atlas, s.stops_pos_gtfs, s.stops_label_gtfs, s.stops_label_atlas,
            s.stops_with_sectors, s.stops_sectors_without_points, s.stations_without_stops, s.stops_atlas_vs_gtfs_over_5m, s.stops_atlas_vs_gtfs_over_50m, s.pattern_keys
        )?;
        if !s.notes.is_empty() {
            writeln!(f, "notes")?;
            for n in &s.notes {
                writeln!(f, "  {n}")?;
            }
        }
        writeln!(f, "phases")?;
        for (name, secs) in &s.phases {
            writeln!(f, "  {name:<34} {secs:>7.2} s")?;
        }
        write!(f, "  {:<34} {:>7.2} s", "total", s.total_secs)
    }
}

pub fn verify(tt: &Timetable) -> Result<()> {
    let (ns, nst, nl, np, nt, nstr, sw) = (
        tt.stops.len(),
        tt.stations.len(),
        tt.lines.len(),
        tt.patterns.len(),
        tt.trips.len(),
        tt.strings.len(),
        tt.service_words as usize,
    );
    ensure!(tt.strings.first().is_some_and(str::is_empty) && tt.n_days > 0, "strings[0] must be empty and n_days > 0");
    ensure!(
        sw == (tt.n_days as usize).div_ceil(64) && tt.service_bits.len().is_multiple_of(sw),
        "service bitset layout invalid"
    );
    let (nsvc, spare) = (tt.service_bits.len() / sw, sw * 64 - tt.n_days as usize);
    ensure!(
        spare == 0 || (0..nsvc).all(|s| tt.service_bits[(s + 1) * sw - 1] & (!0u64 << (64 - spare)) == 0),
        "service has bits beyond n_days"
    );
    ensure!(tt.lines.iter().all(|l| (l.agency as usize) < tt.agencies.len()), "line agency out of range");
    let mut seen = vec![false; ns];
    for (i, st) in tt.stations.iter().enumerate() {
        ensure!(!st.stops.is_empty(), "station {i} ({}) has no stops", st.name);
        for &s in &st.stops {
            ensure!(
                (s as usize) < ns && tt.stops[s as usize].station as usize == i && !seen[s as usize],
                "station {i}: bad or duplicate stop {s}"
            );
            seen[s as usize] = true;
        }
    }
    ensure!(
        tt.stops.iter().enumerate().all(|(i, s)| (s.station as usize) < nst && seen[i] && !s.pos.is_none()),
        "stop invalid"
    );
    ensure!(
        tt.pattern_flags.len() == tt.pattern_stops.len() && tt.pattern_stops.iter().all(|&s| (s as usize) < ns),
        "pattern_stops invalid"
    );
    let (mut so, mut to) = (0u64, 0u64);
    for (p, pat) in tt.patterns.iter().enumerate() {
        ensure!(
            pat.n_stops >= 2
                && pat.n_trips >= 1
                && (pat.line as usize) < nl
                && pat.stops_off as u64 == so
                && pat.trips_off as u64 == to,
            "pattern {p} not contiguous"
        );
        (so, to) = (so + pat.n_stops as u64, to + pat.n_trips as u64);
    }
    ensure!(
        so == tt.pattern_stops.len() as u64 && to == nt as u64 && tt.trip_times.len() == nt,
        "pattern/trip array lengths mismatch"
    );
    ensure!(
        tt.trip_times.iter().enumerate().all(|(t, tm)| tt
            .patterns
            .get(tt.trips[t].pattern as usize)
            .is_some_and(|p| tm.off as u64 + 2 * p.n_stops as u64 <= tt.times.len() as u64)),
        "trip stop times out of range"
    );
    tt.patterns.par_iter().enumerate().try_for_each(|(p, pat)| -> Result<()> {
        let (n, mut prev) = (2 * pat.n_stops as usize, Vec::new());
        for k in 0..pat.n_trips as usize {
            let (ti, tr) = (pat.trips_off as usize + k, &tt.trips[pat.trips_off as usize + k]);
            ensure!(
                tr.pattern as usize == p
                    && (tr.service as usize) < nsvc
                    && [tr.headsign, tr.short_name, tr.gtfs_id, tr.sjyid].iter().all(|&s| (s as usize) < nstr),
                "trip {ti}: index out of range"
            );
            let t = tt.trip_times(ti as u32).to_vec();
            ensure!(
                (1..n).all(|i| t[i] >= t[i - 1]),
                "trip {ti} ({}) runs backwards in time",
                tt.trip_gtfs_id(ti as u32)
            );
            ensure!(
                k == 0 || (0..n).all(|i| t[i] >= prev[i]),
                "pattern {p}: trip {ti} ({}) overtakes its predecessor",
                tt.trip_gtfs_id(ti as u32)
            );
            prev = t;
        }
        Ok(())
    })?;
    ensure!(
        tt.stop_pattern_off.len() == ns + 1
            && tt.stop_pattern_off[0] == 0
            && tt.stop_pattern_off[ns] as usize == tt.stop_patterns.len()
            && tt.stop_patterns.len() == tt.pattern_stops.len()
            && (0..ns).all(|s| tt.stop_pattern_off[s] <= tt.stop_pattern_off[s + 1]
                && tt.stop_patterns(s as u32).iter().all(|&(p, pos)| (p as usize) < np
                    && pos < tt.patterns[p as usize].n_stops
                    && tt.pattern_stops(p)[pos as usize] as usize == s))
            && tt.continuations.iter().enumerate().all(|(i, c)| (c.from as usize) < nt
                && (c.to as usize) < nt
                && (c.service == NONE || (c.service as usize) < nsvc)
                && (i == 0 || tt.continuations[i - 1].from <= c.from))
            && tt.official_transfers.iter().enumerate().all(|(i, o)| (o.from as usize) < ns
                && (o.to as usize) < ns
                && (i == 0 || (tt.official_transfers[i - 1].from, tt.official_transfers[i - 1].to) < (o.from, o.to))),
        "stop_pattern, continuation, or official transfer invalid"
    );
    Ok(())
}

type Archive = ZipArchive<BufReader<File>>;
const MAX_MEMBER_BYTES: u64 = 4 << 30;
fn zip_open(path: &Path) -> Result<Archive> {
    let f = File::open(path).with_context(|| format!("open {}", path.display()))?;
    ZipArchive::new(BufReader::with_capacity(1 << 20, f))
        .with_context(|| format!("{}: not a readable zip archive", path.display()))
}
fn zip_read_opt(ar: &mut Archive, name: &str) -> Result<Option<Vec<u8>>> {
    if ar.index_for_name(name).is_none() {
        return Ok(None);
    }
    let mut f = ar.by_name(name).map_err(|e| anyhow!("{name}: {e}"))?;
    let mut buf = Vec::with_capacity((f.size() as usize).min(1 << 30) + 16);
    (&mut f)
        .take(MAX_MEMBER_BYTES + 1)
        .read_to_end(&mut buf)
        .with_context(|| format!("{name}: decompression failed"))?;
    ensure!(
        buf.len() as u64 <= MAX_MEMBER_BYTES,
        "{name}: larger than {} GiB uncompressed; refusing to load it into memory",
        MAX_MEMBER_BYTES >> 30
    );
    Ok(Some(buf))
}
fn zip_read(ar: &mut Archive, name: &str) -> Result<Vec<u8>> {
    zip_read_opt(ar, name)?.ok_or_else(|| anyhow!("GTFS archive has no member {name}"))
}

#[derive(Clone, Copy, Debug, Default)]
struct Field {
    start: usize,
    end: usize,
    esc: bool,
}
impl Field {
    #[inline]
    fn is_empty(&self) -> bool {
        self.start == self.end
    }
    #[inline]
    fn raw<'a>(&self, buf: &'a [u8]) -> &'a [u8] {
        &buf[self.start..self.end]
    }
}
#[inline]
fn next_record(buf: &[u8], mut pos: usize, sep: u8, out: &mut Vec<Field>) -> usize {
    out.clear();
    let len = buf.len();
    loop {
        if pos < len && buf[pos] == b'"' {
            let (start, mut p, mut esc) = (pos + 1, pos + 1, false);
            while let Some(i) = memchr::memchr(b'"', &buf[p..]) {
                p += i;
                if p + 1 < len && buf[p + 1] == b'"' {
                    (esc, p) = (true, p + 2);
                } else {
                    break;
                }
            }
            if p < len && buf[p] != b'"' {
                p = len;
            }
            out.push(Field { start, end: p, esc });
            pos = (p + 1).min(len);
            while pos < len && !matches!(buf[pos], b'\n' | b'\r') && buf[pos] != sep {
                pos += 1;
            }
        } else {
            let start = pos;
            while pos < len && !matches!(buf[pos], b'\n' | b'\r') && buf[pos] != sep {
                pos += 1;
            }
            out.push(Field { start, end: pos, esc: false });
        }
        if pos < len && buf[pos] == sep {
            pos += 1;
        } else {
            pos += usize::from(pos < len && buf[pos] == b'\r');
            return pos + usize::from(pos < len && buf[pos] == b'\n');
        }
    }
}
fn unescape(raw: &[u8], esc: bool) -> String {
    let s = String::from_utf8_lossy(raw);
    if esc {
        s.replace("\"\"", "\"")
    } else {
        s.into_owned()
    }
}
struct Header {
    file: String,
    cols: Vec<String>,
    body: usize,
}
impl Header {
    fn parse(file: &str, buf: &[u8], sep: u8) -> Result<Header> {
        let bom = usize::from(buf.starts_with(b"\xEF\xBB\xBF")) * 3;
        ensure!(bom < buf.len(), "{file}: file is empty");
        let mut fields = Vec::new();
        let body = next_record(buf, bom, sep, &mut fields);
        Ok(Header {
            file: file.into(),
            cols: fields.iter().map(|f| unescape(f.raw(buf), f.esc).trim().into()).collect(),
            body,
        })
    }
    fn opt(&self, name: &str) -> Option<usize> {
        self.cols.iter().position(|c| c == name)
    }
    fn col(&self, name: &str) -> Result<usize> {
        self.opt(name)
            .ok_or_else(|| anyhow!("{}: missing column '{}' (found: {})", self.file, name, self.cols.join(",")))
    }
}
struct Table<'a> {
    buf: &'a [u8],
    h: Header,
    pos: usize,
    sep: u8,
    fields: Vec<Field>,
}
impl<'a> Table<'a> {
    fn new(file: &str, buf: &'a [u8], sep: u8) -> Result<Self> {
        let h = Header::parse(file, buf, sep)?;
        Ok(Table { buf, pos: h.body, h, sep, fields: Vec::with_capacity(32) })
    }
    fn col(&self, name: &str) -> Result<usize> {
        self.h.col(name)
    }
    fn opt(&self, name: &str) -> Option<usize> {
        self.h.opt(name)
    }
    fn next(&mut self) -> bool {
        while self.pos < self.buf.len() {
            self.pos = next_record(self.buf, self.pos, self.sep, &mut self.fields);
            if !(self.fields.len() == 1 && self.fields[0].is_empty()) {
                return true;
            }
        }
        false
    }
    #[inline]
    fn get(&self, col: usize) -> &'a [u8] {
        self.fields.get(col).map_or(b"", |f| f.raw(self.buf))
    }
    #[inline]
    fn get_opt(&self, col: Option<usize>) -> &'a [u8] {
        col.map_or(b"", |c| self.get(c))
    }
    fn text(&self, col: usize) -> String {
        self.fields.get(col).map_or_else(String::new, |f| unescape(f.raw(self.buf), f.esc))
    }
    fn text_opt(&self, col: Option<usize>) -> String {
        col.map(|c| self.text(c)).unwrap_or_default()
    }
}
fn split_lines(buf: &[u8], n: usize) -> Vec<&[u8]> {
    let (target, mut start, mut out) = ((buf.len() / n.max(1)).max(1 << 16), 0, Vec::with_capacity(n.max(1) + 1));
    while start < buf.len() {
        let end = (start + target).min(buf.len());
        let end =
            if end < buf.len() { memchr::memchr(b'\n', &buf[end..]).map_or(buf.len(), |i| end + i + 1) } else { end };
        out.push(&buf[start..end]);
        start = end;
    }
    out
}
#[inline]
fn parse_u32(b: &[u8]) -> Option<u32> {
    let b = b.trim_ascii();
    (!b.is_empty() && b.len() <= 10 && b.iter().all(u8::is_ascii_digit))
        .then(|| u32::try_from(b.iter().fold(0u64, |v, &c| v * 10 + (c - b'0') as u64)).ok())
        .flatten()
}
fn parse_f64(b: &[u8]) -> Option<f64> {
    std::str::from_utf8(b).ok()?.trim().parse::<f64>().ok().filter(|v| v.is_finite())
}
#[inline]
fn parse_time(b: &[u8]) -> Option<i32> {
    let d = |c: u8| c.is_ascii_digit().then(|| (c - b'0') as i32);
    if b.len() == 8 && b[2] == b':' && b[5] == b':' {
        return Some((d(b[0])? * 10 + d(b[1])?) * 3600 + (d(b[3])? * 10 + d(b[4])?) * 60 + d(b[6])? * 10 + d(b[7])?);
    }
    std::str::from_utf8(b).ok().and_then(kante_core::time::parse_hms)
}

const MAX_FREQ_TRIPS_PER_ROW: i64 = 5_000;
const MAX_FEED_DAYS: i64 = 5 * 366;
const MISSING: i32 = i32::MIN;
const ST_CHUNK: usize = 8 << 20;
const ST_CHANNEL_CAP: usize = 256;
type BytesMap = FxHashMap<Vec<u8>, u32>;
type SliceMap<'a> = FxHashMap<&'a [u8], u32>;
type FreqMap = FxHashMap<u32, Vec<(i32, i32, u32)>>;
#[inline]
fn bump(c: &mut u64) {
    *c += 1;
}
fn join<T>(h: ScopedJoinHandle<'_, Result<T>>, what: &str) -> Result<T> {
    h.join().map_err(|_| anyhow!("{what}: worker thread panicked"))?
}
fn par_csv<'a, S: Default + Send>(
    buf: &'a [u8],
    body: usize,
    need: usize,
    on_bad: impl Fn(&mut S) + Sync,
    on_row: impl Fn(&mut S, &'a [u8], usize, &[Field]) + Sync,
) -> Vec<S> {
    split_lines(&buf[body..], rayon::current_num_threads() * 4)
        .into_par_iter()
        .map(|chunk| {
            let base = chunk.as_ptr() as usize - buf.as_ptr() as usize;
            let (mut s, mut fields, mut pos) = (S::default(), Vec::with_capacity(16), 0);
            while pos < chunk.len() {
                pos = next_record(chunk, pos, b',', &mut fields);
                if fields.len() <= need {
                    if !(fields.len() == 1 && fields[0].is_empty()) {
                        on_bad(&mut s);
                    }
                    continue;
                }
                on_row(&mut s, chunk, base, &fields);
            }
            s
        })
        .collect()
}

// Atlas registry
#[derive(Clone, Debug)]
struct BoardingPoint {
    pos: Option<LatLon>,
    designation: String,
    compass: i16,
    parent: String,
}
#[derive(Default)]
struct Atlas {
    points: FxHashMap<String, BoardingPoint>,
    sectors: FxHashMap<String, Vec<(String, LatLon)>>,
    access: FxHashMap<String, QuayAccess>,
    same_label: FxHashMap<(String, String), Vec<String>>,
    missing: Vec<String>,
}
fn parse_traffic_points(buf: &[u8]) -> Result<FxHashMap<String, BoardingPoint>> {
    let mut t = Table::new("traffic-point.csv", buf, b';')?;
    let (c_s, c_d, c_c, c_e, c_n, c_ty, c_p) = (
        t.col("sloid")?,
        t.col("designation")?,
        t.col("compassDirection")?,
        t.col("wgs84East")?,
        t.col("wgs84North")?,
        t.col("trafficPointElementType")?,
        t.opt("parentSloidServicePoint"),
    );
    let mut out = FxHashMap::default();
    while t.next() {
        if t.get(c_ty) != b"BOARDING_PLATFORM" || t.get(c_s).is_empty() {
            continue;
        }
        let compass =
            parse_f64(t.get(c_c)).filter(|v| (0.0..=360.0).contains(v)).map_or(-1, |v| (v.round() as i16) % 360);
        let pos = valid_coord(parse_f64(t.get(c_n)), parse_f64(t.get(c_e)), true);
        out.insert(
            t.text(c_s),
            BoardingPoint { pos, designation: t.text(c_d).trim().into(), compass, parent: t.text_opt(c_p) },
        );
    }
    Ok(out)
}
fn parse_sectors(buf: &[u8]) -> Result<FxHashMap<String, Vec<(String, LatLon)>>> {
    let mut t = Table::new("sectors.csv", buf, b';')?;
    let (c_tp, c_d, c_e, c_n, c_ty) =
        (t.col("trafficPointSloid")?, t.col("designation")?, t.col("wgs84East")?, t.col("wgs84North")?, t.opt("type"));
    let mut out: FxHashMap<String, Vec<(String, LatLon)>> = FxHashMap::default();
    while t.next() {
        let des = t.text(c_d).trim().to_string();
        if c_ty.is_none_or(|c| t.get(c) == b"SECTOR") && !des.is_empty() {
            if let Some(pos) = valid_coord(parse_f64(t.get(c_n)), parse_f64(t.get(c_e)), true) {
                out.entry(t.text(c_tp)).or_default().push((des, pos));
            }
        }
    }
    Ok(out)
}
fn parse_access(buf: &[u8]) -> Result<FxHashMap<String, QuayAccess>> {
    let mut t = Table::new("prm-platform.csv", buf, b';')?;
    let (c_s, c_va, mut out) = (t.col("sloid")?, t.col("vehicleAccess")?, FxHashMap::default());
    while t.next() {
        let a = match t.get(c_va) {
            b"PLATFORM_ACCESS_WITHOUT_ASSISTANCE" => QuayAccess::Autonomous,
            b"PLATFORM_ACCESS_WITH_ASSISTANCE" => QuayAccess::Assisted,
            b"PLATFORM_ACCESS_WITH_ASSISTANCE_WHEN_NOTIFIED" => QuayAccess::AssistedOnNotice,
            b"PLATFORM_NOT_WHEELCHAIR_ACCESSIBLE" => QuayAccess::NotAccessible,
            _ => continue,
        };
        out.insert(t.text(c_s), a);
    }
    Ok(out)
}
fn load_atlas(dir: Option<&Path>) -> Result<Atlas> {
    let (mut a, Some(dir)) = (Atlas::default(), dir) else { return Ok(Atlas::default()) };
    let mut read = |name: &str| -> Result<Option<Vec<u8>>> {
        let p = dir.join(name);
        if p.exists() {
            return Ok(Some(std::fs::read(&p).with_context(|| format!("read {}", p.display()))?));
        }
        a.missing.push(name.into());
        Ok(None)
    };
    if let Some(buf) = read("traffic-point.csv")? {
        a.points = parse_traffic_points(&buf)?;
    }
    if let Some(buf) = read("sectors.csv")? {
        a.sectors = parse_sectors(&buf)?;
    }
    if let Some(buf) = read("prm-platform.csv")? {
        a.access = parse_access(&buf)?;
    }
    if !a.points.is_empty() {
        a.index_labels();
    }
    Ok(a)
}
fn split_track_sectors(code: &str) -> Option<(&str, &str)> {
    let digits = code.bytes().take_while(u8::is_ascii_digit).count();
    if digits == 0 || digits == code.len() {
        return None;
    }
    let sect = code[digits..].trim_start_matches(' ');
    let b = sect.as_bytes();
    let ok = !b.is_empty()
        && b[0].is_ascii_uppercase()
        && b[b.len() - 1].is_ascii_uppercase()
        && b.iter().enumerate().all(|(i, &c)| c.is_ascii_uppercase() || (c == b'-' && b[i - 1].is_ascii_uppercase()));
    ok.then_some((&code[..digits], sect))
}
fn sector_letters(sectors: &str) -> Vec<char> {
    let (b, mut out, mut i) = (sectors.as_bytes(), Vec::new(), 0);
    while i < b.len() {
        if b[i].is_ascii_uppercase()
            && i + 2 < b.len()
            && b[i + 1] == b'-'
            && b[i + 2].is_ascii_uppercase()
            && b[i + 2] >= b[i]
        {
            out.extend((b[i]..=b[i + 2]).map(char::from));
            i += 3;
        } else {
            if b[i].is_ascii_uppercase() {
                out.push(b[i] as char);
            }
            i += 1;
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}
impl Atlas {
    fn index_labels(&mut self) {
        self.same_label.clear();
        let mut sloids: Vec<&String> = self.points.keys().collect();
        sloids.sort_unstable();
        for sloid in sloids {
            let p = &self.points[sloid];
            if !p.parent.is_empty() && !p.designation.is_empty() {
                self.same_label.entry((p.parent.clone(), p.designation.clone())).or_default().push(sloid.clone());
            }
        }
    }
    fn sector_centroid(&self, sloid: &str, sectors: &str) -> Option<(LatLon, bool)> {
        let letters = sector_letters(sectors);
        let own = self.centroid_of(std::iter::once(sloid), &letters);
        let sibs = self
            .points
            .get(sloid)
            .filter(|p| !p.parent.is_empty() && !p.designation.is_empty())
            .and_then(|p| self.same_label.get(&(p.parent.clone(), p.designation.clone())));
        match sibs {
            Some(s) if s.len() > 1 => {
                self.centroid_of(s.iter().map(String::as_str), &letters).map(|p| (p, own.is_none()))
            }
            _ => own.map(|p| (p, false)),
        }
    }
    fn centroid_of<'a>(&self, sloids: impl Iterator<Item = &'a str> + Clone, letters: &[char]) -> Option<LatLon> {
        let (mut lat, mut lon, mut n) = (0f64, 0f64, 0f64);
        for &l in letters {
            let mut buf = [0u8; 4];
            let name = l.encode_utf8(&mut buf);
            let (la, lo, k) = sloids
                .clone()
                .flat_map(|s| self.sectors.get(s).map_or(&[][..], Vec::as_slice))
                .filter(|(des, _)| des == name)
                .fold((0i64, 0i64, 0i64), |(la, lo, k), (_, p)| (la + p.lat as i64, lo + p.lon as i64, k + 1));
            if k > 0 {
                (lat, lon, n) = (lat + la as f64 / k as f64, lon + lo as f64 / k as f64, n + 1.0);
            }
        }
        (n > 0.0).then(|| LatLon { lat: (lat / n).round() as i32, lon: (lon / n).round() as i32 })
    }
}
// stop_times streaming & patterns
#[derive(Clone, Copy, Debug)]
struct StRow {
    trip: u32,
    stop: u32,
    arr: i32,
    dep: i32,
    seqf: u32,
}
impl StRow {
    #[inline]
    fn seq(&self) -> u32 {
        self.seqf >> 8
    }
    #[inline]
    fn flags(&self) -> u8 {
        self.seqf as u8
    }
}
#[derive(Clone, Copy, Debug)]
struct StCols {
    trip: usize,
    arr: usize,
    dep: usize,
    stop: usize,
    seq: usize,
    pickup: Option<usize>,
    dropoff: Option<usize>,
    need: usize,
}
impl StCols {
    fn from_header(h: &Header) -> Result<StCols> {
        let (trip, arr, dep, stop, seq) = (
            h.col("trip_id")?,
            h.col("arrival_time")?,
            h.col("departure_time")?,
            h.col("stop_id")?,
            h.col("stop_sequence")?,
        );
        Ok(StCols {
            trip,
            arr,
            dep,
            stop,
            seq,
            pickup: h.opt("pickup_type"),
            dropoff: h.opt("drop_off_type"),
            need: [trip, arr, dep, stop, seq].into_iter().max().unwrap(),
        })
    }
}
struct Chunk {
    idx: usize,
    data: Vec<u8>,
    start: usize,
}
#[derive(Clone, Copy, Debug, Default)]
struct StStats {
    rows: u64,
    malformed: u64,
    unknown_trip: u64,
    unknown_stop: u64,
}
fn inflate_stop_times(zip: &Path, tx: SyncSender<Chunk>, cols_tx: Sender<StCols>) -> Result<u64> {
    let mut ar = zip_open(zip)?;
    let mut f = ar.by_name("stop_times.txt").map_err(|e| anyhow!("stop_times.txt: {e}"))?;
    let (mut carry, mut idx, mut header_done, mut total) = (Vec::new(), 0, false, 0u64);
    loop {
        let mut buf = Vec::with_capacity(carry.len() + ST_CHUNK + 16);
        buf.append(&mut carry);
        let n = (&mut f).take(ST_CHUNK as u64).read_to_end(&mut buf).context("stop_times.txt: decompression failed")?;
        total += n as u64;
        let eof = n == 0;
        let cut = if eof {
            buf.len()
        } else if let Some(i) = memchr::memrchr(b'\n', &buf) {
            i + 1
        } else {
            carry = buf;
            continue;
        };
        carry.extend_from_slice(&buf[cut..]);
        buf.truncate(cut);
        let mut start = 0;
        if !header_done {
            let h = Header::parse("stop_times.txt", &buf, b',')?;
            if cols_tx.send(StCols::from_header(&h)?).is_err() {
                return Ok(total);
            }
            (start, header_done) = (h.body, true);
        }
        if start < buf.len() {
            if tx.send(Chunk { idx, data: buf, start }).is_err() {
                return Ok(total);
            }
            idx += 1;
        }
        if eof {
            break;
        }
    }
    ensure!(header_done, "stop_times.txt: file is empty");
    Ok(total)
}
fn parse_st_chunk(
    buf: &[u8],
    cols: &StCols,
    trips: &SliceMap<'_>,
    stops: &SliceMap<'_>,
    rows: &mut Vec<StRow>,
    st: &mut StStats,
) {
    let (mut fields, mut pos, mut last_trip, mut last_idx) = (Vec::with_capacity(16), 0, &b""[..], NONE);
    let raw = |fields: &[Field], col: usize| fields[col].raw(buf);
    while pos < buf.len() {
        pos = next_record(buf, pos, b',', &mut fields);
        if fields.len() <= cols.need {
            st.malformed += u64::from(!(fields.len() == 1 && fields[0].is_empty()));
        } else {
            st.rows += 1;
            let tb = raw(&fields, cols.trip);
            if tb != last_trip {
                (last_trip, last_idx) = (tb, trips.get(tb).copied().unwrap_or(NONE));
            }
            if last_idx == NONE {
                st.unknown_trip += 1;
            } else if let Some(&stop) = stops.get(raw(&fields, cols.stop)) {
                if let Some(seq) = parse_u32(raw(&fields, cols.seq)).filter(|&s| s < (1 << 24)) {
                    let (arr, dep) = (
                        parse_time(raw(&fields, cols.arr)).unwrap_or(MISSING),
                        parse_time(raw(&fields, cols.dep)).unwrap_or(MISSING),
                    );
                    let fl = |c: Option<usize>, no, req| match c.and_then(|c| fields.get(c)).map(|f| f.raw(buf)) {
                        Some(b"1") => no,
                        Some(b"2" | b"3") => req,
                        _ => 0,
                    };
                    let flags = fl(cols.pickup, FLAG_NO_PICKUP, FLAG_PICKUP_ON_REQUEST)
                        | fl(cols.dropoff, FLAG_NO_DROPOFF, FLAG_DROPOFF_ON_REQUEST);
                    rows.push(StRow { trip: last_idx, stop, arr, dep, seqf: (seq << 8) | flags as u32 });
                } else {
                    st.malformed += 1;
                }
            } else {
                st.unknown_stop += 1;
            }
        }
    }
}
fn runs(rows: &[StRow], n_trips: usize) -> Option<(Vec<u32>, Vec<u32>)> {
    let (mut first, mut len, mut i) = (vec![NONE; n_trips], vec![0u32; n_trips], 0);
    while i < rows.len() {
        let (t, mut j) = (rows[i].trip as usize, i + 1);
        while j < rows.len() && rows[j].trip as usize == t {
            if rows[j].seq() <= rows[j - 1].seq() {
                return None;
            }
            j += 1;
        }
        if first[t] != NONE {
            return None;
        }
        (first[t], len[t], i) = (i as u32, (j - i) as u32, j);
    }
    Some((first, len))
}
fn group_rows(rows: &mut Vec<StRow>, n_trips: usize) -> (Vec<u32>, Vec<u32>, bool, u64) {
    if let Some((first, len)) = runs(rows, n_trips) {
        return (first, len, false, 0);
    }
    rows.par_sort_by_key(|r| (r.trip, r.seq()));
    let before = rows.len();
    rows.dedup_by(|b, a| a.trip == b.trip && a.seq() == b.seq());
    let (first, len) = runs(rows, n_trips).expect("sorted rows are grouped");
    (first, len, true, (before - rows.len()) as u64)
}
fn normalise(rows: &mut [StRow], first: &[u32], len: &mut [u32]) -> (u64, u64, u64) {
    let (mut interp, mut clamped, mut no_times) = (0u64, 0u64, 0u64);
    for t in 0..first.len() {
        if len[t] == 0 {
            continue;
        }
        let (r, mut gaps) = (&mut rows[first[t] as usize..(first[t] + len[t]) as usize], false);
        for x in r.iter_mut() {
            match (x.arr == MISSING, x.dep == MISSING) {
                (true, false) => (x.arr, interp) = (x.dep, interp + 1),
                (false, true) => (x.dep, interp) = (x.arr, interp + 1),
                (true, true) => gaps = true,
                _ => {}
            }
        }
        if gaps {
            let known: Vec<usize> = (0..r.len()).filter(|&i| r[i].arr != MISSING).collect();
            if known.is_empty() {
                (no_times, len[t]) = (no_times + 1, 0);
                continue;
            }
            let (first_v, last_k) = (r[known[0]].arr, *known.last().unwrap());
            let last_v = r[last_k].dep;
            for x in &mut r[..known[0]] {
                (x.arr, x.dep, interp) = (first_v, first_v, interp + 1);
            }
            for x in &mut r[last_k + 1..] {
                (x.arr, x.dep, interp) = (last_v, last_v, interp + 1);
            }
            for w in known.windows(2) {
                let ((a, b), ta, tb) = ((w[0], w[1]), r[w[0]].dep as i64, r[w[1]].arr.max(r[w[0]].dep) as i64);
                for (off, x) in r[a + 1..b].iter_mut().enumerate() {
                    let v = (ta + (tb - ta) * (off + 1) as i64 / (b - a) as i64) as i32;
                    (x.arr, x.dep, interp) = (v, v, interp + 1);
                }
            }
        }
        let mut prev = i32::MIN;
        for x in r.iter_mut() {
            let moved = x.arr < prev || x.dep < x.arr.max(prev);
            (x.arr, x.dep) = (x.arr.max(prev), x.dep.max(x.arr.max(prev)));
            (clamped, prev) = (clamped + u64::from(moved), x.dep);
        }
    }
    (interp, clamped, no_times)
}
struct TripTable<'a> {
    rows: &'a [StRow],
    first: &'a [u32],
    len: &'a [u32],
    line: &'a [u32],
}
impl<'a> TripTable<'a> {
    #[inline]
    fn rows_of(&self, t: u32) -> &'a [StRow] {
        let n = self.len[t as usize] as usize;
        if n == 0 {
            &[]
        } else {
            &self.rows[self.first[t as usize] as usize..self.first[t as usize] as usize + n]
        }
    }
}
#[derive(Clone, Copy, Debug)]
struct Inst {
    src: u32,
    shift: i32,
    headway: u16,
    freq: bool,
}
fn build_patterns(t: &TripTable, mut insts: Vec<Inst>) -> (Vec<Vec<Inst>>, usize) {
    if insts.is_empty() {
        return (Vec::new(), 0);
    }
    let hashes: Vec<u64> = (0..t.first.len() as u32)
        .into_par_iter()
        .map(|trip| {
            const K: u64 = 0x9E37_79B9_7F4A_7C15;
            let h = t.rows_of(trip).iter().fold((t.line[trip as usize] as u64 + 1).wrapping_mul(K), |h, r| {
                (h.rotate_left(23) ^ (((r.stop as u64) << 8) | r.flags() as u64)).wrapping_mul(K)
            });
            h ^ (h >> 29)
        })
        .collect();
    let key_cmp = |a: u32, b: u32| -> Ordering {
        if a == b {
            return Ordering::Equal;
        }
        hashes[a as usize]
            .cmp(&hashes[b as usize])
            .then_with(|| (t.line[a as usize], t.len[a as usize]).cmp(&(t.line[b as usize], t.len[b as usize])))
            .then_with(|| {
                t.rows_of(a)
                    .iter()
                    .zip(t.rows_of(b))
                    .map(|(x, y)| (x.stop, x.flags()).cmp(&(y.stop, y.flags())))
                    .find(|&o| o != Ordering::Equal)
                    .unwrap_or(Ordering::Equal)
            })
    };
    let time_cmp = |x: &Inst, y: &Inst| -> Ordering {
        let (ra, rb, d) = (t.rows_of(x.src), t.rows_of(y.src), y.shift - x.shift);
        ra[0].dep.cmp(&(rb[0].dep + d)).then_with(|| {
            ra.iter()
                .zip(rb)
                .map(|(p, q)| (p.arr, p.dep).cmp(&(q.arr + d, q.dep + d)))
                .find(|&o| o != Ordering::Equal)
                .unwrap_or(Ordering::Equal)
        })
    };
    insts.par_sort_unstable_by(|x, y| {
        key_cmp(x.src, y.src).then_with(|| time_cmp(x, y)).then_with(|| (x.src, x.shift).cmp(&(y.src, y.shift)))
    });
    let mut bounds: Vec<usize> = std::iter::once(0)
        .chain((1..insts.len()).filter(|&i| key_cmp(insts[i - 1].src, insts[i].src) != Ordering::Equal))
        .collect();
    bounds.push(insts.len());
    let mut groups: Vec<(u32, u32, Vec<Vec<Inst>>)> = bounds
        .par_windows(2)
        .map(|w| {
            let (g, mut chains) = (&insts[w[0]..w[1]], Vec::<Vec<Inst>>::new());
            for inst in g {
                if let Some(c) = chains.iter_mut().find(|c| {
                    let (prev, d) = (c.last().unwrap(), inst.shift - c.last().unwrap().shift);
                    t.rows_of(prev.src)
                        .iter()
                        .zip(t.rows_of(inst.src))
                        .all(|(x, y)| x.arr <= y.arr + d && x.dep <= y.dep + d)
                }) {
                    c.push(*inst);
                } else {
                    chains.push(vec![*inst]);
                }
            }
            (t.line[g[0].src as usize], g.iter().map(|i| i.src).min().unwrap_or(0), chains)
        })
        .collect();
    groups.par_sort_unstable_by_key(|g| (g.0, g.1));
    let n_keys = groups.len();
    (groups.into_iter().flat_map(|g| g.2).collect(), n_keys)
}

// Small tables, calendars, trips, transfers, stops
fn mode_of(rt: u16) -> Mode {
    match rt {
        116 => Mode::RackRail,
        100..=199 | 2 | 12 => Mode::Rail,
        200..=299 | 700..=714 | 716..=899 | 3 | 11 => Mode::Bus,
        400..=499 | 1 => Mode::Metro,
        715 | 1500..=1599 => Mode::OnDemand,
        900..=999 | 0 | 5 => Mode::Tram,
        1000..=1099 | 1200..=1299 | 4 => Mode::Boat,
        1303 => Mode::Lift,
        1300..=1399 | 6 => Mode::Cableway,
        1400..=1499 | 7 => Mode::Funicular,
        _ => Mode::Other,
    }
}
fn mode_weight(m: Mode) -> f64 {
    match m {
        Mode::Rail => 10.0,
        Mode::RackRail => 5.0,
        Mode::Metro => 4.0,
        Mode::Boat => 3.0,
        Mode::Tram | Mode::Funicular => 2.0,
        Mode::OnDemand => 0.5,
        _ => 1.0,
    }
}
fn parse_agencies(buf: &[u8], rep: &mut ImportReport) -> Result<(Vec<Agency>, BytesMap)> {
    let mut t = Table::new("agency.txt", buf, b',')?;
    let (c_id, c_name, mut out, mut ids) =
        (t.opt("agency_id"), t.col("agency_name")?, Vec::new(), FxHashMap::default());
    while t.next() {
        rep.agencies += 1;
        let id = t.get_opt(c_id);
        if !ids.contains_key(id) {
            ids.insert(id.to_vec(), out.len() as u32);
            out.push(Agency { gtfs_id: t.text_opt(c_id), name: t.text(c_name) });
        }
    }
    Ok((out, ids))
}
fn parse_routes(
    buf: &[u8],
    agencies: &mut Vec<Agency>,
    agency_ids: &mut BytesMap,
    rep: &mut ImportReport,
) -> Result<(Vec<Line>, BytesMap)> {
    let mut t = Table::new("routes.txt", buf, b',')?;
    let (c_id, c_type, c_ag, c_short, c_long, c_desc) = (
        t.col("route_id")?,
        t.col("route_type")?,
        t.opt("agency_id"),
        t.opt("route_short_name"),
        t.opt("route_long_name"),
        t.opt("route_desc"),
    );
    let (mut lines, mut ids) = (Vec::new(), FxHashMap::default());
    while t.next() {
        rep.routes += 1;
        let id = t.get(c_id);
        if id.is_empty() || ids.contains_key(id) {
            continue;
        }
        let ar = t.get_opt(c_ag);
        let agency = if let Some(&a) = agency_ids.get(ar) {
            a
        } else if ar.is_empty() && agencies.len() == 1 {
            0
        } else {
            rep.routes_unknown_agency += 1;
            agency_ids.insert(ar.to_vec(), agencies.len() as u32);
            agencies.push(Agency { gtfs_id: t.text_opt(c_ag), name: String::new() });
            agencies.len() as u32 - 1
        };
        let (route_type, short) =
            (parse_u32(t.get(c_type)).unwrap_or(u32::MAX).min(u16::MAX as u32) as u16, t.text_opt(c_short));
        ids.insert(id.to_vec(), lines.len() as u32);
        lines.push(Line {
            gtfs_route_id: t.text(c_id),
            name: if short.is_empty() { t.text_opt(c_long) } else { short },
            category: t.text_opt(c_desc),
            mode: mode_of(route_type),
            route_type,
            agency,
        });
    }
    Ok((lines, ids))
}
struct StopRow {
    id: String,
    name: String,
    pos: LatLon,
    is_parent: bool,
    parent: u32,
    code: String,
    orig: String,
    didok: u32,
}
fn parse_stops<'a>(buf: &'a [u8], rep: &mut ImportReport) -> Result<(Vec<StopRow>, SliceMap<'a>)> {
    let mut t = Table::new("stops.txt", buf, b',')?;
    let (c_id, c_name, c_lat, c_lon) = (t.col("stop_id")?, t.col("stop_name")?, t.col("stop_lat")?, t.col("stop_lon")?);
    let (c_loc, c_par, c_code, c_orig, c_didok) = (
        t.opt("location_type"),
        t.opt("parent_station"),
        t.opt("platform_code"),
        t.opt("original_stop_id"),
        t.opt("didok"),
    );
    let (mut rows, mut parents, mut map) = (Vec::new(), Vec::new(), FxHashMap::default());
    while t.next() {
        rep.stop_rows += 1;
        let id = t.get(c_id);
        if id.is_empty() {
            continue;
        }
        if map.contains_key(id) {
            rep.stops_duplicate_id += 1;
        } else {
            let pos = valid_coord(parse_f64(t.get(c_lat)), parse_f64(t.get(c_lon)), false)
                .unwrap_or_else(|| (rep.stops_bad_coordinate += 1, LatLon::NONE).1);
            let is_parent = t.get_opt(c_loc) == b"1";
            rep.stop_rows_parents += u64::from(is_parent);
            map.insert(id, rows.len() as u32);
            parents.push(t.get_opt(c_par));
            rows.push(StopRow {
                id: t.text(c_id),
                name: t.text(c_name),
                pos,
                is_parent,
                parent: NONE,
                code: t.text_opt(c_code).trim().into(),
                orig: t.text_opt(c_orig).trim().into(),
                didok: parse_u32(t.get_opt(c_didok)).unwrap_or(0),
            });
        }
    }
    for (i, p) in parents.iter().enumerate().filter(|(_, p)| !p.is_empty()) {
        match map.get(p) {
            Some(&r) if r as usize != i => rows[i].parent = r,
            Some(_) => {}
            None => rep.stops_missing_parent += 1,
        }
    }
    Ok((rows, map))
}
#[inline]
fn parse_ymd(b: &[u8]) -> Option<Date> {
    if b.len() != 8 || !b.iter().all(u8::is_ascii_digit) {
        return None;
    }
    let n = |r: std::ops::Range<usize>| b[r].iter().fold(0u32, |a, c| a * 10 + (c - b'0') as u32);
    let (y, m, d) = (n(0..4) as i32, n(4..6), n(6..8));
    let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);
    let days = [31, 28 + u32::from(leap), 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if !(1..=12).contains(&m) || !(1..=days[m as usize - 1]).contains(&d) {
        return None;
    }
    let y = y - i32::from(m <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let (yoe, doy) = ((y - era * 400) as u32, (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1);
    Some(era * 146_097 + (yoe * 365 + yoe / 4 - yoe / 100 + doy) as i32 - 719_468)
}
struct Calendar {
    start: Date,
    n_days: u32,
    words: usize,
    ids: BytesMap,
    bits: Vec<u64>,
}
impl Calendar {
    fn new(start: Date, end: Date) -> Result<Calendar> {
        let n = end as i64 - start as i64 + 1;
        ensure!(
            n > 0 && n <= MAX_FEED_DAYS,
            "feed validity {}..{} is not a usable date range",
            time::fmt_date(start),
            time::fmt_date(end)
        );
        Ok(Calendar {
            start,
            n_days: n as u32,
            words: (n as usize).div_ceil(64),
            ids: FxHashMap::default(),
            bits: Vec::new(),
        })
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
    fn days(&self, svc: u32) -> u32 {
        self.bits[svc as usize * self.words..(svc as usize + 1) * self.words].iter().map(|w| w.count_ones()).sum()
    }
}
fn feed_range(
    feed_info: Option<&[u8]>,
    calendar: Option<&[u8]>,
    calendar_dates: Option<&[u8]>,
) -> Result<(String, Date, Date)> {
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
    for (file, buf, cols) in [
        ("calendar.txt", calendar, &["start_date", "end_date"][..]),
        ("calendar_dates.txt", calendar_dates, &["date"][..]),
    ] {
        if let Some(buf) = buf {
            let mut t = Table::new(file, buf, b',')?;
            let idx: Vec<usize> = cols.iter().map(|c| t.col(c)).collect::<Result<_>>()?;
            while t.next() {
                let ds: Vec<Date> = idx.iter().filter_map(|&c| parse_ymd(t.get(c))).collect();
                if ds.len() == idx.len() {
                    (lo, hi) = (lo.min(ds[0]), hi.max(*ds.last().unwrap()));
                }
            }
        }
    }
    ensure!(lo <= hi, "no feed validity: feed_info.txt has no dates and the calendar files are empty");
    Ok((version, lo, hi))
}
fn parse_calendar(buf: &[u8], cal: &mut Calendar, rep: &mut ImportReport) -> Result<()> {
    let mut t = Table::new("calendar.txt", buf, b',')?;
    let c_id = t.col("service_id")?;
    let mut c_wd = [0usize; 7];
    for (dst, name) in
        c_wd.iter_mut().zip(["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
    {
        *dst = t.col(name)?;
    }
    let (c_s, c_e, end, wd0) =
        (t.col("start_date")?, t.col("end_date")?, cal.start + cal.n_days as Date - 1, time::weekday(cal.start));
    while t.next() {
        rep.calendar_rows += 1;
        let id = t.get(c_id);
        if let (Some(s), Some(e), false) = (parse_ymd(t.get(c_s)), parse_ymd(t.get(c_e)), id.is_empty()) {
            let (svc, on) = (cal.service(id), c_wd.map(|c| t.get(c) == b"1"));
            for d in s.max(cal.start)..=e.min(end) {
                let day = (d - cal.start) as u32;
                if on[((wd0 + day) % 7) as usize] {
                    cal.set(svc, day, true);
                }
            }
        } else {
            rep.calendar_malformed += 1;
        }
    }
    Ok(())
}
#[derive(Default)]
struct CalDatesChunk<'a> {
    known: Vec<(u32, u16, bool)>,
    unknown: Vec<(&'a [u8], u16, bool)>,
    counts: [u64; 3],
    last_id: &'a [u8],
    last_svc: Option<u32>,
}
fn parse_calendar_dates(buf: &[u8], cal: &mut Calendar, rep: &mut ImportReport) -> Result<()> {
    let h = Header::parse("calendar_dates.txt", buf, b',')?;
    let (c_id, c_date, c_type, start, n_days, ids) =
        (h.col("service_id")?, h.col("date")?, h.col("exception_type")?, cal.start, cal.n_days, &cal.ids);
    let parts = par_csv::<CalDatesChunk>(
        buf,
        h.body,
        c_id.max(c_date).max(c_type),
        |s| s.counts[1] += 1,
        |s, chunk, _, fields| {
            s.counts[0] += 1;
            let id = fields[c_id].raw(chunk);
            let on = match fields[c_type].raw(chunk) {
                b"1" => true,
                b"2" => false,
                _ => return bump(&mut s.counts[1]),
            };
            let (Some(date), false) = (parse_ymd(fields[c_date].raw(chunk)), id.is_empty()) else {
                return bump(&mut s.counts[1]);
            };
            let day = date as i64 - start as i64;
            if day < 0 || day >= n_days as i64 {
                return bump(&mut s.counts[2]);
            }
            if id != s.last_id || s.last_svc.is_none() {
                (s.last_id, s.last_svc) = (id, ids.get(id).copied());
            }
            match s.last_svc {
                Some(svc) => s.known.push((svc, day as u16, on)),
                None => s.unknown.push((id, day as u16, on)),
            }
        },
    );
    let before = cal.ids.len();
    for p in &parts {
        (rep.calendar_date_rows, rep.calendar_dates_malformed, rep.calendar_dates_out_of_range) = (
            rep.calendar_date_rows + p.counts[0],
            rep.calendar_dates_malformed + p.counts[1],
            rep.calendar_dates_out_of_range + p.counts[2],
        );
        for &(s, day, on) in &p.known {
            cal.set(s, day as u32, on);
        }
    }
    for &(id, day, on) in parts.iter().flat_map(|p| &p.unknown) {
        let s = cal.service(id);
        cal.set(s, day as u32, on);
    }
    rep.services_only_in_calendar_dates = (cal.ids.len() - before) as u64;
    Ok(())
}
#[derive(Clone, Copy, Default)]
struct Span {
    off: u32,
    len: u32,
}
impl Span {
    const ESC: u32 = 1 << 31;
    fn new(f: Field, base: usize) -> Span {
        Span { off: (base + f.start) as u32, len: (f.end - f.start) as u32 | if f.esc { Self::ESC } else { 0 } }
    }
    fn raw<'a>(&self, buf: &'a [u8]) -> &'a [u8] {
        &buf[self.off as usize..self.off as usize + (self.len & !Self::ESC) as usize]
    }
    fn text(&self, buf: &[u8]) -> String {
        unescape(self.raw(buf), self.len & Self::ESC != 0)
    }
}
struct TripRow {
    route: u32,
    service: u32,
    id: Span,
    headsign: Span,
    short: Span,
    sjyid: Span,
    bikes: u8,
}
#[derive(Default)]
struct TripsChunk<'a> {
    rows: Vec<TripRow>,
    n: [u64; 4],
    last_route: &'a [u8],
    last_idx: Option<u32>,
}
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
fn parse_trips(buf: &[u8], routes: &BytesMap, services: &BytesMap, rep: &mut ImportReport) -> Result<Vec<TripRow>> {
    ensure!(buf.len() < (1 << 31), "trips.txt is larger than 2 GiB uncompressed; not supported");
    let h = Header::parse("trips.txt", buf, b',')?;
    let (c_route, c_service, c_id) = (h.col("route_id")?, h.col("service_id")?, h.col("trip_id")?);
    let (c_head, c_short, c_orig, c_hints) =
        (h.opt("trip_headsign"), h.opt("trip_short_name"), h.opt("original_trip_id"), h.opt("hints"));
    let parts = par_csv::<TripsChunk>(
        buf,
        h.body,
        c_route.max(c_service).max(c_id),
        |s| s.n[1] += 1,
        |s, chunk, base, fields| {
            s.n[0] += 1;
            if fields[c_id].is_empty() {
                return bump(&mut s.n[1]);
            }
            let r = fields[c_route].raw(chunk);
            if r != s.last_route || s.last_idx.is_none() {
                (s.last_route, s.last_idx) = (r, routes.get(r).copied());
            }
            let Some(route) = s.last_idx else { return bump(&mut s.n[2]) };
            let Some(&service) = services.get(fields[c_service].raw(chunk)) else { return bump(&mut s.n[3]) };
            let span =
                |c: Option<usize>| c.and_then(|c| fields.get(c)).map(|f| Span::new(*f, base)).unwrap_or_default();
            s.rows.push(TripRow {
                route,
                service,
                id: Span::new(fields[c_id], base),
                headsign: span(c_head),
                short: span(c_short),
                sjyid: span(c_orig),
                bikes: c_hints.and_then(|c| fields.get(c)).map_or(0, |f| bikes(f.raw(chunk))),
            });
        },
    );
    let mut out = Vec::with_capacity(parts.iter().map(|p| p.rows.len()).sum());
    for p in parts {
        (rep.trip_rows, rep.trips_malformed, rep.trips_unknown_route, rep.trips_unknown_service) = (
            rep.trip_rows + p.n[0],
            rep.trips_malformed + p.n[1],
            rep.trips_unknown_route + p.n[2],
            rep.trips_unknown_service + p.n[3],
        );
        out.extend(p.rows);
    }
    Ok(out)
}
#[derive(Default)]
struct RawTransfers {
    generic: Vec<(u32, u32, u32)>,
    specific: Vec<(u32, u32, u32, u32, u32)>,
    continuations: Vec<(u32, u32, u32, u32, u32)>,
    counts: [u64; 8],
}
fn parse_transfers(
    buf: &[u8],
    stops: &SliceMap<'_>,
    trips: &SliceMap<'_>,
    services: &BytesMap,
) -> Result<RawTransfers> {
    let h = Header::parse("transfers.txt", buf, b',')?;
    let (c_from, c_to, c_type) = (h.col("from_stop_id")?, h.col("to_stop_id")?, h.col("transfer_type")?);
    let (c_min, c_fr, c_tr, c_ft, c_tt, c_svc) = (
        h.opt("min_transfer_time"),
        h.opt("from_route_id"),
        h.opt("to_route_id"),
        h.opt("from_trip_id"),
        h.opt("to_trip_id"),
        h.opt("service_id"),
    );
    let parts = par_csv::<RawTransfers>(
        buf,
        h.body,
        c_from.max(c_to).max(c_type),
        |p| p.counts[3] += 1,
        |p, chunk, _, fields| {
            p.counts[0] += 1;
            let get = |c: Option<usize>| c.and_then(|c| fields.get(c)).map_or(&b""[..], |f| f.raw(chunk));
            match fields[c_type].raw(chunk) {
                b"2" => {
                    let Some(secs) = parse_u32(get(c_min)) else { return bump(&mut p.counts[3]) };
                    let (Some(&a), Some(&b)) =
                        (stops.get(fields[c_from].raw(chunk)), stops.get(fields[c_to].raw(chunk)))
                    else {
                        return bump(&mut p.counts[4]);
                    };
                    if [c_fr, c_tr, c_ft, c_tt].into_iter().any(|c| !get(c).is_empty()) {
                        let tr = |c: Option<usize>| trips.get(get(c)).copied().unwrap_or(NONE);
                        p.specific.push((a, b, secs, tr(c_ft), tr(c_tt)));
                    } else {
                        p.generic.push((a, b, secs));
                    }
                }
                b"4" => {
                    p.counts[5] += 1;
                    let (Some(&a), Some(&b)) = (trips.get(get(c_ft)), trips.get(get(c_tt))) else {
                        return bump(&mut p.counts[6]);
                    };
                    let svc = get(c_svc);
                    let svc = if svc.is_empty() {
                        NONE
                    } else if let Some(&s) = services.get(svc) {
                        s
                    } else {
                        return bump(&mut p.counts[7]);
                    };
                    let stop = |c: usize| stops.get(fields[c].raw(chunk)).copied().unwrap_or(NONE);
                    p.continuations.push((a, b, svc, stop(c_from), stop(c_to)));
                }
                b"1" => p.counts[1] += 1,
                _ => p.counts[2] += 1,
            }
        },
    );
    let mut out = RawTransfers::default();
    for mut p in parts {
        out.generic.append(&mut p.generic);
        for (dst, src) in [(&mut out.specific, &mut p.specific), (&mut out.continuations, &mut p.continuations)] {
            dst.append(src);
        }
        for (a, b) in out.counts.iter_mut().zip(p.counts) {
            *a += b;
        }
    }
    Ok(out)
}
fn parse_frequencies(buf: &[u8], trips: &SliceMap<'_>, rep: &mut ImportReport) -> Result<FreqMap> {
    let mut t = Table::new("frequencies.txt", buf, b',')?;
    let (c_trip, c_s, c_e, c_h, mut out) =
        (t.col("trip_id")?, t.col("start_time")?, t.col("end_time")?, t.col("headway_secs")?, FreqMap::default());
    while t.next() {
        rep.frequency_rows += 1;
        if let Some(&trip) = trips.get(t.get(c_trip)) {
            match (parse_time(t.get(c_s)), parse_time(t.get(c_e)), parse_u32(t.get(c_h))) {
                (Some(s), Some(e), Some(h)) if h > 0 && e >= s => out.entry(trip).or_default().push((s, e, h)),
                _ => rep.frequency_malformed += 1,
            }
        } else {
            rep.frequency_unknown_trip += 1;
        }
    }
    Ok(out)
}
fn frequency_departures(start: i32, end: i32, headway: u32, min_headway: u32) -> Option<Vec<i32>> {
    let (step, span) = (headway.max(min_headway).max(1) as i64, end as i64 - start as i64);
    if span / step > MAX_FREQ_TRIPS_PER_ROW {
        return None;
    }
    let mut out: Vec<i32> = (0..=span / step).map(|k| (start as i64 + k * step) as i32).collect();
    if span % step != 0 && span % headway as i64 == 0 {
        out.push(end);
    }
    Some(out)
}
fn fmt_hms(s: i32) -> String {
    format!("{:02}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
}
fn sloid_is_edge(s: &str) -> bool {
    s.strip_prefix("ch:1:sloid:").is_some_and(|r| r.bytes().filter(|&c| c == b':').count() >= 2)
}
fn build_stops(
    rows: &[StopRow],
    used: &[bool],
    atlas: &Atlas,
    rep: &mut ImportReport,
) -> (Vec<Station>, Vec<Stop>, Vec<u32>) {
    let mut order: Vec<_> = (0..rows.len())
        .filter(|&r| used[r])
        .map(|r| (if rows[r].parent != NONE { rows[r].parent as usize } else { r }, r))
        .collect();
    order.sort_unstable();
    let (mut stations, mut stops, mut stop_of_row, mut last_key) =
        (Vec::<Station>::new(), Vec::with_capacity(order.len()), vec![NONE; rows.len()], usize::MAX);
    for &(k, r) in &order {
        if k != last_key {
            let p = &rows[k];
            last_key = k;
            stations.push(Station {
                gtfs_id: p.id.clone(),
                name: p.name.clone(),
                pos: if p.pos.is_none() { rows[r].pos } else { p.pos },
                didok: p.didok,
                stops: Vec::new(),
                weight: 0,
                modes: 0,
            });
        }
        let (station, row) = (stations.len() as u32 - 1, &rows[r]);
        let st_pos = stations[station as usize].pos;
        let gtfs_pos = if row.pos.is_none() { st_pos } else { row.pos };
        let point = (!row.orig.is_empty()).then(|| atlas.points.get(row.orig.as_str())).flatten();
        let des = point.map(|p| p.designation.as_str()).filter(|d| !d.is_empty());
        let (label, sectors) = if row.code.is_empty() {
            des.map_or_else(Default::default, |d| (rep.stops_label_atlas += 1, (d.into(), String::new())).1)
        } else {
            rep.stops_label_gtfs += 1;
            match split_track_sectors(&row.code) {
                Some((tr, sc)) if des != Some(row.code.as_str()) => (tr.into(), sc.into()),
                _ => (row.code.clone(), String::new()),
            }
        };
        let is_edge = !row.is_parent && (point.is_some() || sloid_is_edge(&row.orig) || !row.code.is_empty());
        let (pos, precision) = if !is_edge {
            (rep.stops_precision_station, rep.stops_pos_gtfs) =
                (rep.stops_precision_station + 1, rep.stops_pos_gtfs + 1);
            (gtfs_pos, Precision::Station)
        } else {
            rep.stops_edge_not_in_atlas += u64::from(point.is_none() && sloid_is_edge(&row.orig));
            let sec_pos = (!sectors.is_empty()).then(|| atlas.sector_centroid(&row.orig, &sectors)).flatten();
            if !sectors.is_empty() {
                (rep.stops_with_sectors, rep.stops_sectors_without_points) =
                    (rep.stops_with_sectors + 1, rep.stops_sectors_without_points + u64::from(sec_pos.is_none()));
            }
            let pos = if let Some((p, sib)) = sec_pos {
                (rep.stops_pos_sectors, rep.stops_pos_sectors_sibling) =
                    (rep.stops_pos_sectors + 1, rep.stops_pos_sectors_sibling + u64::from(sib));
                p
            } else if let Some(p) = point.and_then(|p| p.pos) {
                let d = p.dist_m(&gtfs_pos);
                (rep.stops_pos_atlas, rep.stops_atlas_vs_gtfs_over_5m, rep.stops_atlas_vs_gtfs_over_50m) = (
                    rep.stops_pos_atlas + 1,
                    rep.stops_atlas_vs_gtfs_over_5m + u64::from(d > 5.0),
                    rep.stops_atlas_vs_gtfs_over_50m + u64::from(d > 50.0),
                );
                p
            } else {
                (rep.stops_pos_gtfs += 1, gtfs_pos).1
            };
            if !st_pos.is_none() && pos.dist_m(&st_pos) > 1.0 {
                (rep.stops_precision_edge += 1, (pos, Precision::Edge)).1
            } else {
                (rep.stops_precision_edge_at_station += 1, (pos, Precision::EdgeAtStation)).1
            }
        };
        let idx = stops.len() as u32;
        stop_of_row[r] = idx;
        stations[station as usize].stops.push(idx);
        stops.push(Stop {
            gtfs_id: row.id.clone(),
            sloid: row.orig.clone(),
            station,
            pos,
            label,
            sectors,
            precision,
            compass: point.map_or(-1, |p| p.compass),
            access: atlas.access.get(row.orig.as_str()).copied().unwrap_or(QuayAccess::Unknown),
            modes: 0,
        });
    }
    let mut has_stop = vec![false; rows.len()];
    for &(k, _) in &order {
        has_stop[k] = true;
    }
    rep.stations_without_stops = (0..rows.len()).filter(|&r| rows[r].parent == NONE && !has_stop[r]).count() as u64;
    (stations, stops, stop_of_row)
}
fn run_import(opts: &ImportOptions) -> Result<(Timetable, ImportReport)> {
    let (t_all, mut rep, zip) = (Instant::now(), ImportReport::default(), opts.gtfs_zip.as_path());
    let mut ar = zip_open(zip)?;
    for m in ["agency.txt", "routes.txt", "trips.txt", "stops.txt", "stop_times.txt"] {
        ensure!(ar.index_for_name(m).is_some(), "{}: GTFS archive has no member {m}", zip.display());
    }
    ensure!(
        ar.index_for_name("calendar.txt").is_some() || ar.index_for_name("calendar_dates.txt").is_some(),
        "{}: GTFS archive has neither calendar.txt nor calendar_dates.txt",
        zip.display()
    );
    let n_workers = std::thread::available_parallelism().map_or(4, |n| n.get()).saturating_sub(2).clamp(1, 48);
    let (min_headway, atlas_dir) = (opts.min_headway_s, opts.atlas_dir.as_deref());
    let tt = std::thread::scope(|s| -> Result<Timetable> {
        let (rep, mut last) = (&mut rep, Instant::now());
        let mut mark = |rep: &mut ImportReport, name: &str| {
            let now = Instant::now();
            rep.phases.push((name.into(), (now - last).as_secs_f64()));
            last = now;
        };
        let ((tx, rx), (cols_tx, cols_rx)) = (sync_channel(ST_CHANNEL_CAP), channel());
        let h_st = s.spawn(move || inflate_stop_times(zip, tx, cols_tx));
        let h_trips = s.spawn(move || zip_read(&mut zip_open(zip)?, "trips.txt"));
        let h_cd = s.spawn(move || zip_read_opt(&mut zip_open(zip)?, "calendar_dates.txt"));
        let h_tf = s.spawn(move || zip_read_opt(&mut zip_open(zip)?, "transfers.txt"));
        let h_atlas = s.spawn(move || load_atlas(atlas_dir));
        let (ag_buf, rt_buf, st_buf) =
            (zip_read(&mut ar, "agency.txt")?, zip_read(&mut ar, "routes.txt")?, zip_read(&mut ar, "stops.txt")?);
        let (cal_buf, freq_buf, feed_buf) = (
            zip_read_opt(&mut ar, "calendar.txt")?,
            zip_read_opt(&mut ar, "frequencies.txt")?,
            zip_read_opt(&mut ar, "feed_info.txt")?,
        );
        let (mut agencies, mut agency_ids) = parse_agencies(&ag_buf, rep)?;
        let (lines, route_ids) = parse_routes(&rt_buf, &mut agencies, &mut agency_ids, rep)?;
        let (stop_rows, stop_map) = parse_stops(&st_buf, rep)?;
        mark(rep, "agency, routes, stops");
        let cd_buf = join(h_cd, "calendar_dates.txt")?;
        let (feed_version, feed_start, feed_end) =
            feed_range(feed_buf.as_deref(), cal_buf.as_deref(), cd_buf.as_deref())?;
        let mut cal = Calendar::new(feed_start, feed_end)?;
        if let Some(buf) = &cal_buf {
            parse_calendar(buf, &mut cal, rep)?;
        }
        if let Some(buf) = &cd_buf {
            parse_calendar_dates(buf, &mut cal, rep)?;
        }
        drop(cd_buf);
        let service_days: Vec<u32> = (0..cal.ids.len() as u32).map(|s| cal.days(s)).collect();
        mark(rep, "calendar, calendar_dates");
        let trips_buf = join(h_trips, "trips.txt")?;
        let trip_rows = parse_trips(&trips_buf, &route_ids, &cal.ids, rep)?;
        let n_trips = trip_rows.len();
        let mut trip_map: SliceMap = FxHashMap::with_capacity_and_hasher(n_trips, Default::default());
        rep.trip_rows_per_service = vec![0; cal.ids.len()];
        for (i, t) in trip_rows.iter().enumerate() {
            rep.trip_rows_per_service[t.service as usize] += 1;
            if *trip_map.entry(t.id.raw(&trips_buf)).or_insert(i as u32) != i as u32 {
                rep.trips_duplicate_id += 1;
            }
        }
        let trip_line: Vec<u32> = trip_rows.iter().map(|t| t.route).collect();
        mark(rep, "trips");
        let cols = match cols_rx.recv() {
            Ok(c) => c,
            Err(_) => {
                drop(rx);
                join(h_st, "stop_times.txt")?;
                bail!("stop_times.txt: no header");
            }
        };
        let rx = Mutex::new(rx);
        let ((mut parts, st_stats), raw_tf, freq) = std::thread::scope(|s2| -> Result<_> {
            let workers: Vec<_> = (0..n_workers)
                .map(|_| {
                    s2.spawn(|| {
                        let (mut out, mut st) = (Vec::new(), StStats::default());
                        while let Ok(chunk) = rx.lock().unwrap_or_else(|e| e.into_inner()).recv() {
                            let buf = &chunk.data[chunk.start..];
                            let mut rows = Vec::with_capacity(buf.len() / 72 + 16);
                            parse_st_chunk(buf, &cols, &trip_map, &stop_map, &mut rows, &mut st);
                            out.push((chunk.idx, rows));
                        }
                        (out, st)
                    })
                })
                .collect();
            let raw_tf = join(h_tf, "transfers.txt")?
                .map(|b| parse_transfers(&b, &stop_map, &trip_map, &cal.ids))
                .transpose()?
                .unwrap_or_default();
            let freq =
                freq_buf.as_deref().map(|b| parse_frequencies(b, &trip_map, rep)).transpose()?.unwrap_or_default();
            let (mut parts, mut st) = (Vec::new(), StStats::default());
            for w in workers {
                let (p, x) = w.join().map_err(|_| anyhow!("stop_times.txt: parser thread panicked"))?;
                parts.extend(p);
                (st.rows, st.malformed, st.unknown_trip, st.unknown_stop) = (
                    st.rows + x.rows,
                    st.malformed + x.malformed,
                    st.unknown_trip + x.unknown_trip,
                    st.unknown_stop + x.unknown_stop,
                );
            }
            Ok(((parts, st), raw_tf, freq))
        })?;
        drop(rx);
        rep.stop_times_bytes = join(h_st, "stop_times.txt")?;
        (rep.stop_time_rows, rep.stop_times_malformed, rep.stop_times_unknown_trip, rep.stop_times_unknown_stop) =
            (st_stats.rows, st_stats.malformed, st_stats.unknown_trip, st_stats.unknown_stop);
        parts.sort_unstable_by_key(|p| p.0);
        let total_rows: usize = parts.iter().map(|p| p.1.len()).sum();
        ensure!(
            total_rows < u32::MAX as usize,
            "stop_times.txt has {total_rows} usable rows; more than 4 billion are not supported"
        );
        let mut rows: Vec<StRow> = Vec::with_capacity(total_rows);
        for (_, p) in parts {
            rows.extend_from_slice(&p);
        }
        mark(rep, "stop_times (inflate + parse), transfers");
        let (first, mut len, resorted, dup_seq) = group_rows(&mut rows, n_trips);
        (rep.stop_times_resorted, rep.stop_times_duplicate_seq) = (resorted, dup_seq);
        (rep.times_interpolated, rep.times_clamped, rep.trips_no_times) = normalise(&mut rows, &first, &mut len);
        let mut used = vec![false; stop_rows.len()];
        for r in &rows {
            used[r.stop as usize] = true;
        }
        mark(rep, "index + repair stop_times");
        let mut insts: Vec<Inst> = Vec::with_capacity(n_trips);
        for t in 0..n_trips {
            match len[t] {
                0 if first[t] == NONE => rep.trips_without_stop_times += 1,
                0 => {}
                1 => rep.trips_single_stop += 1,
                n if n > u16::MAX as u32 => rep.trips_too_long += 1,
                _ => match freq.get(&(t as u32)) {
                    None => insts.push(Inst { src: t as u32, shift: 0, headway: 0, freq: false }),
                    Some(windows) => {
                        rep.frequency_templates += 1;
                        let first_dep = rows[first[t] as usize].dep;
                        for &(start, end, headway) in windows {
                            if let Some(deps) = frequency_departures(start, end, headway, min_headway) {
                                rep.frequency_trips_materialised += deps.len() as u64;
                                let hw = headway.min(u16::MAX as u32) as u16;
                                insts.extend(deps.into_iter().map(|d| Inst {
                                    src: t as u32,
                                    shift: d - first_dep,
                                    headway: hw,
                                    freq: true,
                                }));
                            } else {
                                rep.frequency_malformed += 1;
                            }
                        }
                    }
                },
            }
        }
        let table = TripTable { rows: &rows, first: &first, len: &len, line: &trip_line };
        let (chains, n_keys) = build_patterns(&table, insts);
        rep.pattern_keys = n_keys as u64;
        mark(rep, "patterns (group, sort, split)");
        let atlas = join(h_atlas, "atlas")?;
        (rep.atlas_boarding_points, rep.atlas_missing_files) = (atlas.points.len() as u64, atlas.missing.clone());
        let (mut stations, mut stops, stop_of_row) = build_stops(&stop_rows, &used, &atlas, rep);
        drop(atlas);
        let (n_out, n_pstops, n_times): (usize, usize, usize) = (
            chains.iter().map(Vec::len).sum(),
            chains.iter().map(|c| table.len[c[0].src as usize] as usize).sum(),
            chains.iter().map(|c| 2 * c.len() * table.len[c[0].src as usize] as usize).sum(),
        );
        ensure!(
            n_out < u32::MAX as usize && n_pstops < u32::MAX as usize,
            "timetable too large: {n_out} trips, {n_pstops} pattern stops"
        );
        let (mut pats, mut pattern_stops, mut pattern_flags) =
            (Vec::with_capacity(chains.len()), Vec::with_capacity(n_pstops), Vec::with_capacity(n_pstops));
        let (mut times, mut times_off, mut out_insts, mut final_of_src) = (
            Vec::with_capacity(n_times),
            Vec::with_capacity(chains.len()),
            Vec::with_capacity(n_out),
            vec![NONE; n_trips],
        );
        for c in &chains {
            let src_rows = table.rows_of(c[0].src);
            pats.push(Pattern {
                line: trip_line[c[0].src as usize],
                stops_off: pattern_stops.len() as u32,
                n_stops: src_rows.len() as u16,
                trips_off: out_insts.len() as u32,
                n_trips: c.len() as u32,
            });
            times_off.push(times.len());
            for r in src_rows {
                pattern_stops.push(stop_of_row[r.stop as usize]);
                pattern_flags.push(r.flags());
            }
            for inst in c {
                if !inst.freq {
                    final_of_src[inst.src as usize] = out_insts.len() as u32;
                }
                out_insts.push(*inst);
                for r in table.rows_of(inst.src) {
                    times.extend([r.arr + inst.shift, r.dep + inst.shift]);
                }
            }
        }
        drop((chains, rows));
        mark(rep, "stops, pattern arrays, times");

        let (mut strings, mut str_map, mut trips) =
            (Vec::with_capacity(2 * n_out + 16), SliceMap::default(), Vec::with_capacity(n_out));
        strings.push(String::new());
        let mut intern = |sp: Span, strings: &mut Vec<String>| -> StrIdx {
            let raw = sp.raw(&trips_buf);
            if raw.is_empty() {
                return 0;
            }
            *str_map.entry(raw).or_insert_with(|| {
                strings.push(sp.text(&trips_buf));
                strings.len() as u32 - 1
            })
        };
        for (p, pat) in pats.iter().enumerate() {
            for inst in &out_insts[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize] {
                let tr = &trip_rows[inst.src as usize];
                let id_s = if inst.freq {
                    format!(
                        "{}@{}",
                        tr.id.text(&trips_buf),
                        fmt_hms(
                            times[times_off[p] + (trips.len() - pat.trips_off as usize) * 2 * pat.n_stops as usize + 1]
                        )
                    )
                } else {
                    tr.id.text(&trips_buf)
                };
                strings.push(id_s);
                let gtfs_id = strings.len() as u32 - 1;
                trips.push(Trip {
                    pattern: p as u32,
                    service: tr.service,
                    headsign: intern(tr.headsign, &mut strings),
                    short_name: intern(tr.short, &mut strings),
                    gtfs_id,
                    sjyid: intern(tr.sjyid, &mut strings),
                    flags: if inst.freq { TRIP_FREQUENCY } else { 0 } | (tr.bikes << TRIP_BIKES_SHIFT),
                    headway_s: inst.headway,
                    pad: 0,
                });
            }
        }
        mark(rep, "trips + string pool");
        let tc = raw_tf.counts;
        (rep.transfer_rows, rep.transfers_type1, rep.transfers_other_type, rep.transfers_malformed) =
            (tc[0], tc[1], tc[2], tc[3]);
        (rep.transfers_type2_unknown_stop, rep.transfers_type2_generic, rep.transfers_type2_trip_specific) =
            (tc[4], raw_tf.generic.len() as u64, raw_tf.specific.len() as u64);
        (rep.transfers_type4, rep.continuations_unknown_trip, rep.continuations_unknown_service) =
            (tc[5], tc[6], tc[7]);
        let mut official = Vec::with_capacity(raw_tf.generic.len());
        for &(a, b, secs) in &raw_tf.generic {
            match (stop_of_row[a as usize], stop_of_row[b as usize]) {
                (NONE, _) | (_, NONE) => rep.transfers_type2_not_a_stop += 1,
                (a, b) => official.push(OfficialTransfer { from: a, to: b, secs: secs.min(u16::MAX as u32) as u16 }),
            }
        }
        official.par_sort_unstable_by_key(|o| (o.from, o.to, o.secs));
        let before = official.len();
        official.dedup_by_key(|o| (o.from, o.to));
        rep.transfers_type2_duplicates = (before - official.len()) as u64;
        let trip_times = |t: TripIdx| -> &[i32] {
            let p = trips[t as usize].pattern as usize;
            let (pat, n) = (&pats[p], 2 * pats[p].n_stops as usize);
            &times[times_off[p] + (t - pat.trips_off) as usize * n..][..n]
        };
        let trip_stops = |t: TripIdx| -> &[StopIdx] {
            let pat = &pats[trips[t as usize].pattern as usize];
            &pattern_stops[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
        };
        let describe = |t: TripIdx| {
            let (tm, st) = (trip_times(t), trip_stops(t));
            let name = |s: StopIdx| stations[stops[s as usize].station as usize].name.as_str();
            format!(
                "{} [{} {} -> {} {}]",
                strings[trips[t as usize].gtfs_id as usize],
                fmt_hms(tm[1]),
                name(st[0]),
                fmt_hms(tm[tm.len() - 2]),
                name(st[st.len() - 1])
            )
        };
        let mut secs_hist: FxHashMap<u32, u64> = FxHashMap::default();
        for &(a, b, secs, ta, tb) in &raw_tf.specific {
            let (a, b) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            match (a != NONE && b != NONE)
                .then(|| {
                    official.binary_search_by(|o| (o.from, o.to).cmp(&(a, b))).ok().map(|i| official[i].secs as u32)
                })
                .flatten()
            {
                None => rep.trip_specific_no_generic += 1,
                Some(g) if secs < g => rep.trip_specific_shorter += 1,
                Some(g) if secs == g => rep.trip_specific_equal += 1,
                Some(_) => rep.trip_specific_longer += 1,
            }
            *secs_hist.entry(secs).or_default() += 1;
            let (fa, fb) = (
                if ta == NONE { NONE } else { final_of_src[ta as usize] },
                if tb == NONE { NONE } else { final_of_src[tb as usize] },
            );
            if fa != NONE
                && fb != NONE
                && a != NONE
                && b != NONE
                && trip_stops(fa).contains(&a)
                && trip_stops(fb).contains(&b)
            {
                rep.trip_specific_resolvable += 1;
            }
        }
        if !secs_hist.is_empty() {
            let mut h: Vec<_> = secs_hist.into_iter().collect();
            h.sort_unstable_by_key(|&(s, n)| (std::cmp::Reverse(n), s));
            let top = h.iter().take(8).map(|(s, n)| format!("{s} x {n}")).collect::<Vec<_>>().join(", ");
            rep.notes.push(format!("trip-specific type 2 minimum times, most frequent (seconds x rows): {top}"));
        }
        let (mut continuations, mut notes, mut ex) =
            (Vec::with_capacity(raw_tf.continuations.len()), Vec::new(), [0usize; 3]);
        let mut note = |i: usize, cap: usize, msg: &dyn Fn() -> String| {
            if ex[i] < cap {
                ex[i] += 1;
                notes.push(msg());
            }
        };
        for &(a, b, svc, from_stop, to_stop) in &raw_tf.continuations {
            let (a, b) = (final_of_src[a as usize], final_of_src[b as usize]);
            if a == NONE || b == NONE {
                rep.continuations_unknown_trip += 1;
                continue;
            }
            let (sa, sb) = (trip_stops(a), trip_stops(b));
            if (from_stop != NONE && stop_of_row[from_stop as usize] != sa[sa.len() - 1])
                || (to_stop != NONE && stop_of_row[to_stop as usize] != sb[0])
            {
                rep.continuations_not_at_trip_ends += 1;
                note(0, 3, &|| {
                    format!(
                        "type 4 not at trip ends (dropped): {} at {} => {} at {}",
                        describe(a),
                        stop_rows.get(from_stop as usize).map_or("?", |r| r.id.as_str()),
                        describe(b),
                        stop_rows.get(to_stop as usize).map_or("?", |r| r.id.as_str())
                    )
                });
                continue;
            }
            continuations.push(Continuation { from: a, to: b, service: svc });
        }
        continuations.par_sort_unstable_by_key(|c| (c.from, c.to, c.service));
        let before = continuations.len();
        continuations.dedup_by_key(|c| (c.from, c.to, c.service));
        rep.continuations_duplicate = (before - continuations.len()) as u64;
        for c in &continuations {
            let ((sa, sb), (ta, tb)) = ((trip_stops(c.from), trip_stops(c.to)), (trip_times(c.from), trip_times(c.to)));
            let (last, head, wait) = (sa[sa.len() - 1], sb[0], tb[1] - ta[ta.len() - 2]);
            if last == head {
                rep.continuations_same_stop += 1;
            } else if stops[last as usize].station == stops[head as usize].station {
                rep.continuations_same_station += 1;
            } else {
                rep.continuations_other_station += 1;
                note(1, 3, &|| format!("continuation between stations: {} => {}", describe(c.from), describe(c.to)));
            }
            if wait < 0 {
                (rep.continuations_negative_wait, rep.continuations_wait_about_minus_24h) = (
                    rep.continuations_negative_wait + 1,
                    rep.continuations_wait_about_minus_24h + u64::from(wait <= -(20 * 3600)),
                );
                note(2, 4, &|| {
                    format!("continuation with negative wait ({wait} s): {} => {}", describe(c.from), describe(c.to))
                });
            } else {
                rep.continuations_wait_over_1h += u64::from(wait > 3600);
            }
        }
        rep.notes.append(&mut notes);
        mark(rep, "transfers, continuations");
        let (mut stop_weight, mut counts) = (vec![0f64; stops.len()], vec![0u32; stops.len() + 1]);
        for pat in &pats {
            let line = &lines[pat.line as usize];
            let (bit, w, n) = (line.mode.bit(), mode_weight(line.mode), pat.n_stops as usize);
            let days: u64 = trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize]
                .iter()
                .map(|t| service_days[t.service as usize] as u64)
                .sum();
            for i in 0..n {
                let s = pattern_stops[pat.stops_off as usize + i] as usize;
                (stops[s].modes, counts[s + 1]) = (stops[s].modes | bit, counts[s + 1] + 1);
                if i + 1 < n && pattern_flags[pat.stops_off as usize + i] & FLAG_NO_PICKUP == 0 {
                    stop_weight[s] += w * days as f64;
                }
            }
        }
        for i in 0..stops.len() {
            counts[i + 1] += counts[i];
        }
        let (mut cursor, mut stop_patterns) = (counts.clone(), vec![(0u32, 0u16); pattern_stops.len()]);
        for (p, pat) in pats.iter().enumerate() {
            for i in 0..pat.n_stops as usize {
                let s = pattern_stops[pat.stops_off as usize + i] as usize;
                (stop_patterns[cursor[s] as usize], cursor[s]) = ((p as u32, i as u16), cursor[s] + 1);
            }
        }
        for st in &mut stations {
            let mut w = 0f64;
            for &s in &st.stops {
                (st.modes, w) = (st.modes | stops[s as usize].modes, w + stop_weight[s as usize]);
            }
            st.weight = if w > 0.0 { ((w / cal.n_days as f64).round() as u32).max(1) } else { 0 };
        }
        mark(rep, "stop index, modes, weights");
        let mut tt = Timetable {
            feed_version,
            start_date: cal.start,
            n_days: cal.n_days,
            agencies,
            lines,
            stations,
            stops,
            patterns: pats,
            pattern_stops: pattern_stops.into(),
            pattern_flags: pattern_flags.into(),
            trips: trips.into(),
            trip_times: Default::default(),
            times: Default::default(),
            strings: strings.into(),
            service_words: cal.words as u32,
            service_bits: cal.bits.into(),
            stop_pattern_off: counts.into(),
            stop_patterns,
            continuations: continuations.into(),
            official_transfers: official,
            ids: None,
        };
        tt.set_times(&times);
        Ok(tt)
    })?;
    rep.total_secs = t_all.elapsed().as_secs_f64();
    Ok((tt, rep))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn row(trip: u32, stop: u32, seq: u32, arr: i32, dep: i32) -> StRow {
        StRow { trip, stop, arr, dep, seqf: seq << 8 }
    }
    #[test]
    fn platform_codes_and_atlas_files() {
        for (c, want) in [
            ("5A-C", Some(("5", "A-C"))),
            ("33AB", Some(("33", "AB"))),
            ("1 E-G", Some(("1", "E-G"))),
            ("2A", Some(("2", "A"))),
        ] {
            assert_eq!(split_track_sectors(c), want, "{c}");
        }
        for c in ["K1", "A", "12", "1a", "41/42", "3 Süd", "5-A", "5A-", "", "Kante C", "45/5"] {
            assert_eq!(split_track_sectors(c), None, "{c}");
        }
        assert_eq!(
            ["A-C", "AB", "E-H", "A-BD"].map(sector_letters),
            [vec!['A', 'B', 'C'], vec!['A', 'B'], vec!['E', 'F', 'G', 'H'], vec!['A', 'B', 'D']]
        );
        let tp = "\u{feff}sloid;designation;designationOperational;compassDirection;trafficPointElementType;wgs84East;wgs84North;parentSloidServicePoint\n\
            ch:1:sloid:1:0:5;A;05;70.0;BOARDING_PLATFORM;7.440602;46.947568;ch:1:sloid:1\n\
            ch:1:sloid:1:0:6;;06;;BOARDING_PLATFORM;;;ch:1:sloid:1\nch:1:sloid:1:9;X;;;BOARDING_AREA;7.0;46.0;ch:1:sloid:1\n";
        let m = parse_traffic_points(tp.as_bytes()).unwrap();
        let a = &m["ch:1:sloid:1:0:5"];
        assert_eq!(
            (m.len(), a.designation.as_str(), a.compass, a.pos),
            (2, "A", 70, Some(LatLon::from_deg(46.947568, 7.440602)))
        );
        assert!(m["ch:1:sloid:1:0:6"].pos.is_none() && m["ch:1:sloid:1:0:6"].compass == -1);
        let sec = "sloid;type;trafficPointSloid;designation;wgs84East;wgs84North\ns1;SECTOR;tp;A;7.0;46.0\ns2;SECTOR;tp;B;7.2;46.2\ns3;SECTOR;tp;C;7.4;46.4\n";
        let mut a = Atlas { sectors: parse_sectors(sec.as_bytes()).unwrap(), ..Default::default() };
        assert_eq!(
            [("tp", "A-C"), ("tp", "AB"), ("tp", "D"), ("other", "A")].map(|(sl, s)| a.sector_centroid(sl, s)),
            [Some((LatLon::from_deg(46.2, 7.2), false)), Some((LatLon::from_deg(46.1, 7.1), false)), None, None]
        );
        for (k, d, p) in [("tp", "5", "st"), ("tp2", "5", "st"), ("tp3", "6", "st"), ("tp4", "5", "other")] {
            a.points
                .insert(k.into(), BoardingPoint { pos: None, designation: d.into(), compass: -1, parent: p.into() });
        }
        a.index_labels();
        let bc = LatLon::from_deg(46.3, 7.3);
        assert_eq!(
            ["tp2", "tp", "tp3", "tp4"].map(|s| a.sector_centroid(s, "BC")),
            [Some((bc, true)), Some((bc, false)), None, None]
        );
        let m = parse_access(b"sloid;vehicleAccess\na;PLATFORM_ACCESS_WITHOUT_ASSISTANCE\nb;TO_BE_COMPLETED\nc;\nd;PLATFORM_NOT_WHEELCHAIR_ACCESSIBLE\n").unwrap();
        assert_eq!(
            (m.len(), m["a"], m["d"], parse_access(b"sloid;other\n").is_err()),
            (2, QuayAccess::Autonomous, QuayAccess::NotAccessible, true)
        );
    }
    #[test]
    fn stop_times_chunk_and_patterns() {
        let h = Header::parse(
            "stop_times.txt",
            b"trip_id,arrival_time,departure_time,stop_id,stop_sequence,pickup_type,drop_off_type\r\n",
            b',',
        )
        .unwrap();
        let body = b"\"t1\",\"05:47:00\",\"05:48:00\",\"s1\",\"1\",\"0\",\"1\"\r\n\"t1\",\"\",\"\",\"s2\",\"2\",\"2\",\"3\"\r\n\
            \"tX\",\"06:00:00\",\"06:00:00\",\"s2\",\"3\",\"0\",\"0\"\r\n\"t1\",\"25:00:00\",\"25:00:00\",\"sX\",\"3\",\"0\",\"0\"\r\n\
            \"t1\",\"25:00:00\"\r\n\"t2\",\"25:00:00\",\"25:01:00\",\"s1\",\"7\",\"1\",\"0\"\r\n";
        let (trips, stops): (SliceMap, SliceMap) = (
            [(&b"t1"[..], 0), (&b"t2"[..], 1)].into_iter().collect(),
            [(&b"s1"[..], 10), (&b"s2"[..], 11)].into_iter().collect(),
        );
        let (mut rows, mut st) = (Vec::new(), StStats::default());
        parse_st_chunk(body, &StCols::from_header(&h).unwrap(), &trips, &stops, &mut rows, &mut st);
        assert_eq!((st.rows, st.malformed, st.unknown_trip, st.unknown_stop, rows.len()), (5, 1, 1, 1, 3));
        assert_eq!(
            (rows[0].trip, rows[0].stop, rows[0].arr, rows[0].dep, rows[0].seq(), rows[0].flags()),
            (0, 10, 20820, 20880, 1, FLAG_NO_DROPOFF)
        );
        assert_eq!(
            (rows[1].arr, rows[1].dep, rows[1].flags()),
            (MISSING, MISSING, FLAG_PICKUP_ON_REQUEST | FLAG_DROPOFF_ON_REQUEST)
        );
        assert_eq!(
            (rows[2].trip, rows[2].arr, rows[2].dep, rows[2].seq(), rows[2].flags()),
            (1, 90000, 90060, 7, FLAG_NO_PICKUP)
        );
        assert!(Header::parse("stop_times.txt", b"trip_id,stop_id\n", b',')
            .and_then(|h| StCols::from_header(&h))
            .is_err());
        let mut rows = vec![row(1, 5, 1, 10, 10), row(1, 6, 2, 20, 20), row(0, 5, 1, 0, 0), row(0, 6, 4, 5, 5)];
        assert_eq!(group_rows(&mut rows, 3), (vec![2, 0, NONE], vec![2, 2, 0], false, 0));
        let mut rows = vec![
            row(1, 6, 2, 20, 20),
            row(0, 5, 1, 0, 0),
            row(1, 5, 1, 10, 10),
            row(0, 6, 4, 5, 5),
            row(0, 7, 4, 6, 6),
        ];
        assert_eq!(group_rows(&mut rows, 2), (vec![0, 2], vec![2, 2], true, 1));
        assert_eq!(rows.iter().map(|r| (r.trip, r.stop)).collect::<Vec<_>>(), [(0, 5), (0, 6), (1, 5), (1, 6)]);
        let m = MISSING;
        let mut rows = vec![
            row(0, 1, 1, m, 100),
            row(0, 2, 2, m, m),
            row(0, 3, 3, m, m),
            row(0, 4, 4, 400, m),
            row(0, 5, 5, 390, 380),
            row(1, 1, 1, m, m),
            row(1, 2, 2, m, m),
        ];
        let (first, mut len) = (vec![0, 5], vec![5, 2]);
        assert_eq!((normalise(&mut rows, &first, &mut len), &len[..]), ((4, 1, 1), &[5, 0][..]));
        assert_eq!(
            rows[..5].iter().map(|r| (r.arr, r.dep)).collect::<Vec<_>>(),
            [(100, 100), (200, 200), (300, 300), (400, 400), (400, 400)]
        );
        let mut rows = Vec::new();
        for (trip, times, flag) in [
            (0, [100, 200, 300], 0),
            (1, [150, 400, 500], 0),
            (2, [160, 250, 350], 0),
            (3, [400, 500, 600], 0),
            (4, [100, 200, 300], 1),
            (5, [100, 200, 300], 0),
        ] {
            for (i, &x) in times.iter().enumerate() {
                rows.push(StRow {
                    trip,
                    stop: i as u32 + 1,
                    arr: x,
                    dep: x,
                    seqf: ((i as u32 + 1) << 8) | if i == 1 { flag } else { 0 },
                });
            }
        }
        let (first, len, line) = ((0..6).map(|i| i * 3).collect::<Vec<_>>(), vec![3u32; 6], vec![0, 0, 0, 0, 0, 1]);
        let t = TripTable { rows: &rows, first: &first, len: &len, line: &line };
        let (pats, keys) =
            build_patterns(&t, (0..6).rev().map(|src| Inst { src, shift: 0, headway: 0, freq: false }).collect());
        assert_eq!(
            (keys, pats.iter().map(|c| c.iter().map(|i| i.src).collect::<Vec<_>>()).collect::<Vec<_>>()),
            (3, vec![vec![0, 1, 3], vec![2], vec![4], vec![5]])
        );
        let (pats, _) =
            build_patterns(&t, [600, 0, 300].map(|shift| Inst { src: 0, shift, headway: 60, freq: true }).to_vec());
        assert_eq!((pats.len(), pats[0].iter().map(|i| i.shift).collect::<Vec<_>>()), (1, vec![0, 300, 600]));
    }
    #[test]
    fn bad_calendar_exception_cannot_cancel_the_next_months_service() {
        for (bad, good) in [("20260229", "20260301"), ("20260431", "20260501"), ("21000229", "21000301")] {
            let day = time::parse_date(good).unwrap();
            let mut cal = Calendar::new(day, day).unwrap();
            let service = cal.service(b"A");
            cal.set(service, 0, true);
            let mut report = ImportReport::default();
            let csv = format!("service_id,date,exception_type\nA,{bad},2\nB,{bad},1\nC,{good},1\n");
            parse_calendar_dates(csv.as_bytes(), &mut cal, &mut report).unwrap();
            assert_eq!(cal.days(service), 1, "{bad} must not cancel service on {good}");
            assert!(!cal.ids.contains_key(b"B".as_slice()));
            assert_eq!(cal.days(cal.ids[b"C".as_slice()]), 1);
            assert_eq!(report.calendar_dates_malformed, 2);
        }
    }
    #[test]
    fn dates_frequencies_modes_and_csv() {
        let rec = |s: &str, sep: u8| {
            let (b, mut out, mut f, mut pos) = (s.as_bytes(), Vec::new(), Vec::new(), 0);
            while pos < b.len() {
                pos = next_record(b, pos, sep, &mut f);
                out.push(f.iter().map(|x| unescape(x.raw(b), x.esc)).collect::<Vec<_>>());
            }
            out
        };
        assert_eq!(
            rec("\"a\",\"b,\"\"x\"\"\",c\r\n1,,\"\"\n\"multi\nline\",2", b','),
            [vec!["a", "b,\"x\"", "c"], vec!["1", "", ""], vec!["multi\nline", "2"]]
        );
        assert_eq!(rec("x;y;\n;;z", b';'), [["x", "y", ""], ["", "", "z"]]);
        let mut t = Table::new("x.txt", b"\xEF\xBB\xBFa,b\r\n\"1\",\"2\"\r\n\r\n3,4\r\n", b',').unwrap();
        let (a, b) = (t.col("a").unwrap(), t.col("b").unwrap());
        assert!(
            t.col("c").is_err()
                && t.next()
                && (t.get(a), t.get(b)) == (b"1", b"2")
                && t.next()
                && t.text(b) == "4"
                && !t.next()
        );
        assert_eq!(
            [b"25:15:00".as_slice(), b"5:07:09", b"105:00:00", b"", b"aa:bb:cc"].map(parse_time),
            [Some(90900), Some(18429), Some(378000), None, None]
        );
        assert_eq!([b" 42 ".as_slice(), b"4294967296", b"-1"].map(parse_u32), [Some(42), None, None]);
        let s: String = (0..100_000).map(|i| format!("row{i},x\r\n")).collect();
        let parts = split_lines(s.as_bytes(), 7);
        assert!(
            parts.len() > 1
                && parts.iter().map(|p| p.len()).sum::<usize>() == s.len()
                && parts.iter().all(|p| p.ends_with(b"\n"))
        );
        for s in [
            "19700101", "20251214", "20260228", "20261212", "20240229", "21000301", "19991231", "20000229",
            // (days no month has)
            "20260229", "21000229", "20260230", "20260431", "20261131", "20260100",
        ] {
            assert_eq!(parse_ymd(s.as_bytes()), time::parse_date(s), "{s}");
        }
        assert_eq!(
            (
                parse_ymd(b"19700101"),
                parse_ymd(b"2026121"),
                parse_ymd(b"20261301"),
                parse_ymd(b"20261212").unwrap() - parse_ymd(b"20251214").unwrap()
            ),
            (Some(0), None, None, 363)
        );
        let d = frequency_departures(42360, 47640, 60, 300).unwrap();
        assert_eq!((d[0], d[1], d[d.len() - 2], d[d.len() - 1], d.len()), (42360, 42660, 47460, 47640, 19));
        assert_eq!(
            (
                frequency_departures(0, 3600, 1800, 300),
                frequency_departures(0, 600, 60, 300),
                frequency_departures(0, 0, 60, 300),
                frequency_departures(0, 86_400 * 30, 1, 1)
            ),
            (Some(vec![0, 1800, 3600]), Some(vec![0, 300, 600]), Some(vec![0]), None)
        );
        for (rt, m) in [
            (109, Mode::Rail),
            (116, Mode::RackRail),
            (401, Mode::Metro),
            (700, Mode::Bus),
            (715, Mode::OnDemand),
            (900, Mode::Tram),
            (1000, Mode::Boat),
            (1300, Mode::Cableway),
            (1303, Mode::Lift),
            (1400, Mode::Funicular),
            (1500, Mode::OnDemand),
            (202, Mode::Bus),
        ] {
            assert_eq!(mode_of(rt), m);
        }
        assert!(sloid_is_edge("ch:1:sloid:7000:3:5") && sloid_is_edge("ch:1:sloid:73022::3"));
        assert!(!sloid_is_edge("ch:1:sloid:7000") && !sloid_is_edge("8014586") && !sloid_is_edge(""));
    }
}
