//! Swiss national GTFS feed + atlas registry importer into [`kante_core::Timetable`].

mod import;
use anyhow::{anyhow, bail, ensure, Context, Result};
use kante_core::time::Date;
use kante_core::{LatLon, Timetable, NONE};
use rayon::prelude::*;
use std::fmt;
use std::fs::File;
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};
use zip::ZipArchive;

#[derive(Clone, Debug)]
pub struct ImportOptions {
    pub gtfs_zip: PathBuf,
    pub atlas_dir: Option<PathBuf>,
    pub min_headway_s: u32,
}
impl Default for ImportOptions {
    fn default() -> Self { ImportOptions { gtfs_zip: PathBuf::from("data/raw/gtfs/gtfs.zip"), atlas_dir: None, min_headway_s: 300 } }
}

pub fn import(opts: &ImportOptions) -> Result<Timetable> { import::run(opts).map(|(tt, _)| tt) }
pub fn import_with_report(opts: &ImportOptions) -> Result<(Timetable, ImportReport)> { import::run(opts) }

/// Every row of `stops.txt` with a valid coordinate, without importing the rest.
pub fn stop_positions(gtfs_zip: &Path) -> Result<Vec<LatLon>> {
    let buf = zipio::read_path(gtfs_zip, "stops.txt")?;
    let mut t = csv::Table::new("stops.txt", &buf, b',')?;
    let (lat, lon) = (t.col("stop_lat")?, t.col("stop_lon")?);
    let mut out = Vec::new();
    while t.next() {
        if let (Some(a), Some(o)) = (csv::parse_f64(t.get(lat)), csv::parse_f64(t.get(lon))) {
            if (-90.0..=90.0).contains(&a) && (-180.0..=180.0).contains(&o) && (a, o) != (0.0, 0.0) {
                out.push(LatLon::from_deg(a, o));
            }
        }
    }
    Ok(out)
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
        self.trip_rows_per_service.iter().enumerate().filter(|(s, _)| tt.service_active(*s as u32, date)).map(|(_, &n)| n as u64).sum()
    }
}

impl fmt::Display for ImportReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let missing = if self.atlas_missing_files.is_empty() {
            String::new()
        } else {
            format!("  (missing files: {})", self.atlas_missing_files.join(", "))
        };
        writeln!(
            f,
            "input rows\n  agencies {}  routes {}  trips {}  stops {} ({} parents)  stop_times {} ({} MB)",
            self.agencies, self.routes, self.trip_rows, self.stop_rows,
            self.stop_rows_parents, self.stop_time_rows, self.stop_times_bytes >> 20
        )?;
        writeln!(
            f,
            "  calendar {}  calendar_dates {}  transfers {}  frequencies {}",
            self.calendar_rows, self.calendar_date_rows, self.transfer_rows, self.frequency_rows
        )?;
        writeln!(
            f,
            "skipped / repaired\n  routes: unknown agency {}   trips: malformed {} unknown route {} unknown service {} duplicate id {}",
            self.routes_unknown_agency, self.trips_malformed, self.trips_unknown_route,
            self.trips_unknown_service, self.trips_duplicate_id
        )?;
        writeln!(
            f,
            "  trips dropped: no stop_times {} single stop {} no times {} too long {}",
            self.trips_without_stop_times, self.trips_single_stop, self.trips_no_times, self.trips_too_long
        )?;
        writeln!(
            f,
            "  stop_times: malformed {} unknown trip {} unknown stop {} duplicate sequence {} resorted {}",
            self.stop_times_malformed, self.stop_times_unknown_trip, self.stop_times_unknown_stop,
            self.stop_times_duplicate_seq, self.stop_times_resorted
        )?;
        writeln!(
            f,
            "  times: interpolated {} clamped (ran backwards) {}",
            self.times_interpolated, self.times_clamped
        )?;
        writeln!(
            f,
            "  calendar: malformed {}   calendar_dates: malformed {} out of feed range {} services only there {}",
            self.calendar_malformed, self.calendar_dates_malformed,
            self.calendar_dates_out_of_range, self.services_only_in_calendar_dates
        )?;
        writeln!(
            f,
            "  stops: duplicate id {} missing parent {} bad coordinate {}",
            self.stops_duplicate_id, self.stops_missing_parent, self.stops_bad_coordinate
        )?;
        writeln!(
            f,
            "frequencies\n  templates {} -> {} trips materialised; unknown trip {} malformed {}",
            self.frequency_templates, self.frequency_trips_materialised,
            self.frequency_unknown_trip, self.frequency_malformed
        )?;
        writeln!(
            f,
            "transfers\n  type 2 generic {} (unknown stop id {}, id is not a Stop {}, duplicate pair {})",
            self.transfers_type2_generic, self.transfers_type2_unknown_stop,
            self.transfers_type2_not_a_stop, self.transfers_type2_duplicates
        )?;
        writeln!(
            f,
            concat!(
                "  type 2 trip/route-specific {} (NOT imported; {} resolvable to two timetable trips; ",
                "vs generic rule of the stop pair: shorter {} equal {} longer {} no generic rule {})"
            ),
            self.transfers_type2_trip_specific, self.trip_specific_resolvable, self.trip_specific_shorter,
            self.trip_specific_equal, self.trip_specific_longer, self.trip_specific_no_generic
        )?;
        writeln!(
            f,
            "  type 4 {} (unknown trip {}, unknown service {}, duplicate {})  type 1 {}  other {}  malformed {}",
            self.transfers_type4, self.continuations_unknown_trip, self.continuations_unknown_service,
            self.continuations_duplicate, self.transfers_type1, self.transfers_other_type, self.transfers_malformed
        )?;
        writeln!(f, "  type 4 not linking last stop -> first stop (dropped) {}", self.continuations_not_at_trip_ends)?;
        writeln!(
            f,
            "  continuations kept: same stop {} same station {} other station {}; wait < 0: {} (of which <= -20 h: {}), wait > 1 h: {}",
            self.continuations_same_stop, self.continuations_same_station, self.continuations_other_station,
            self.continuations_negative_wait, self.continuations_wait_about_minus_24h, self.continuations_wait_over_1h
        )?;
        writeln!(f, "stops\n  atlas boarding points {}{}", self.atlas_boarding_points, missing)?;
        writeln!(
            f,
            "  precision: edge {} edge-at-station {} station {}   boarding-point ids not in atlas {}",
            self.stops_precision_edge, self.stops_precision_edge_at_station,
            self.stops_precision_station, self.stops_edge_not_in_atlas
        )?;
        writeln!(
            f,
            "  position from: sector centroid {} (via sibling edge {}) atlas {} gtfs {}   label from: platform_code {} atlas designation {}",
            self.stops_pos_sectors, self.stops_pos_sectors_sibling, self.stops_pos_atlas,
            self.stops_pos_gtfs, self.stops_label_gtfs, self.stops_label_atlas
        )?;
        writeln!(
            f,
            "  with sectors {} (no sector points in atlas: {})   parent stations without any Stop: {}",
            self.stops_with_sectors, self.stops_sectors_without_points, self.stations_without_stops
        )?;
        writeln!(
            f,
            "  atlas position differs from GTFS by > 5 m: {}, > 50 m: {}",
            self.stops_atlas_vs_gtfs_over_5m, self.stops_atlas_vs_gtfs_over_50m
        )?;
        writeln!(f, "patterns: {} distinct (line, stops, flags) keys before the no-overtaking split", self.pattern_keys)?;
        if !self.notes.is_empty() {
            writeln!(f, "notes")?;
            for n in &self.notes { writeln!(f, "  {n}")?; }
        }
        writeln!(f, "phases")?;
        for (name, secs) in &self.phases { writeln!(f, "  {name:<34} {secs:>7.2} s")?; }
        write!(f, "  {:<34} {:>7.2} s", "total", self.total_secs)
    }
}

pub fn verify(tt: &Timetable) -> Result<()> {
    let (n_stops, n_stations, n_lines, n_pats, n_trips, n_strings) = (tt.stops.len(), tt.stations.len(), tt.lines.len(), tt.patterns.len(), tt.trips.len(), tt.strings.len());
    ensure!(tt.strings.first().is_some_and(str::is_empty) && tt.n_days > 0, "strings[0] must be empty and n_days > 0");
    ensure!(tt.service_words as usize == (tt.n_days as usize).div_ceil(64) && tt.service_bits.len().is_multiple_of(tt.service_words as usize), "service bitset layout invalid");
    let (n_services, spare) = (tt.service_bits.len() / tt.service_words as usize, tt.service_words as usize * 64 - tt.n_days as usize);
    if spare > 0 {
        let mask = !0u64 << (64 - spare);
        for s in 0..n_services { ensure!(tt.service_bits[(s + 1) * tt.service_words as usize - 1] & mask == 0, "service {s} has bits beyond n_days"); }
    }
    ensure!(tt.lines.iter().all(|l| (l.agency as usize) < tt.agencies.len()), "line agency out of range");
    let mut seen = vec![false; n_stops];
    for (i, st) in tt.stations.iter().enumerate() {
        ensure!(!st.stops.is_empty(), "station {i} ({}) has no stops", st.name);
        for &s in &st.stops {
            ensure!((s as usize) < n_stops && tt.stops[s as usize].station as usize == i && !seen[s as usize], "station {i}: bad or duplicate stop {s}");
            seen[s as usize] = true;
        }
    }
    for (i, s) in tt.stops.iter().enumerate() { ensure!((s.station as usize) < n_stations && seen[i] && !s.pos.is_none(), "stop {i} ({}) invalid", s.gtfs_id); }
    ensure!(tt.pattern_flags.len() == tt.pattern_stops.len(), "pattern_flags and pattern_stops differ in length");
    let (mut stops_off, mut trips_off) = (0u64, 0u64);
    for (p, pat) in tt.patterns.iter().enumerate() {
        ensure!(pat.n_stops >= 2 && pat.n_trips >= 1 && (pat.line as usize) < n_lines, "pattern {p} invalid");
        ensure!(pat.stops_off as u64 == stops_off && pat.trips_off as u64 == trips_off, "pattern {p} offsets not contiguous");
        (stops_off, trips_off) = (stops_off + pat.n_stops as u64, trips_off + pat.n_trips as u64);
    }
    ensure!(stops_off == tt.pattern_stops.len() as u64 && trips_off == n_trips as u64 && tt.trip_times.len() == n_trips, "pattern/trip array lengths mismatch");
    for (t, tm) in tt.trip_times.iter().enumerate() {
        let Some(pat) = tt.patterns.get(tt.trips[t].pattern as usize) else { bail!("trip {t}: pattern out of range") };
        ensure!(tm.off as u64 + 2 * pat.n_stops as u64 <= tt.times.len() as u64, "trip {t}: its stop times are not in times");
    }
    ensure!(tt.pattern_stops.iter().all(|&s| (s as usize) < n_stops), "pattern_stops contains out-of-range stop");
    tt.patterns.par_iter().enumerate().try_for_each(|(p, pat)| -> Result<()> {
        let (n, mut prev) = (2 * pat.n_stops as usize, Vec::new());
        for k in 0..pat.n_trips as usize {
            let ti = pat.trips_off as usize + k;
            let trip = &tt.trips[ti];
            ensure!(
                trip.pattern as usize == p
                    && (trip.service as usize) < n_services
                    && [trip.headsign, trip.short_name, trip.gtfs_id, trip.sjyid]
                        .iter()
                        .all(|&s| (s as usize) < n_strings),
                "trip {ti}: index out of range"
            );
            let t = tt.trip_times(ti as u32).to_vec();
            if let Some(i) = (1..n).find(|&i| t[i] < t[i - 1]) { bail!("trip {ti} ({}) runs backwards in time at position {}", tt.trip_gtfs_id(ti as u32), i / 2); }
            if k > 0 {
                if let Some(i) = (0..n).find(|&i| t[i] < prev[i]) { bail!("pattern {p}: trip {ti} ({}) overtakes its predecessor at position {}", tt.trip_gtfs_id(ti as u32), i / 2); }
            }
            prev = t;
        }
        Ok(())
    })?;
    ensure!(
        tt.stop_pattern_off.len() == n_stops + 1
            && tt.stop_pattern_off[0] == 0
            && tt.stop_pattern_off[n_stops] as usize == tt.stop_patterns.len()
            && tt.stop_patterns.len() == tt.pattern_stops.len(),
        "stop_pattern index invalid"
    );
    for s in 0..n_stops {
        ensure!(tt.stop_pattern_off[s] <= tt.stop_pattern_off[s + 1], "stop_pattern_off decreases at stop {s}");
        for &(p, pos) in tt.stop_patterns(s as u32) {
            ensure!((p as usize) < n_pats && pos < tt.patterns[p as usize].n_stops && tt.pattern_stops(p)[pos as usize] as usize == s, "stop {s}: bad pattern ref ({p}, {pos})");
        }
    }
    for (i, c) in tt.continuations.iter().enumerate() {
        ensure!(
            (c.from as usize) < n_trips
                && (c.to as usize) < n_trips
                && (c.service == NONE || (c.service as usize) < n_services)
                && (i == 0 || tt.continuations[i - 1].from <= c.from),
            "continuation {i} invalid"
        );
    }
    for (i, o) in tt.official_transfers.iter().enumerate() {
        ensure!(
            (o.from as usize) < n_stops
                && (o.to as usize) < n_stops
                && (i == 0
                    || (tt.official_transfers[i - 1].from, tt.official_transfers[i - 1].to) < (o.from, o.to)),
            "official transfer {i} invalid"
        );
    }
    Ok(())
}
pub(crate) mod zipio {
    use super::*;
    pub type Archive = ZipArchive<BufReader<File>>;
    const MAX_MEMBER_BYTES: u64 = 4 << 30;

    pub fn open(path: &Path) -> Result<Archive> {
        let f = File::open(path).with_context(|| format!("open {}", path.display()))?;
        ZipArchive::new(BufReader::with_capacity(1 << 20, f)).with_context(|| format!("{}: not a readable zip archive", path.display()))
    }
    pub fn has(ar: &Archive, name: &str) -> bool { ar.index_for_name(name).is_some() }
    pub fn read_opt(ar: &mut Archive, name: &str) -> Result<Option<Vec<u8>>> {
        if !has(ar, name) { return Ok(None); }
        let mut f = ar.by_name(name).map_err(|e| anyhow!("{name}: {e}"))?;
        let mut buf = Vec::with_capacity((f.size() as usize).min(1 << 30) + 16);
        (&mut f).take(MAX_MEMBER_BYTES + 1).read_to_end(&mut buf).with_context(|| format!("{name}: decompression failed"))?;
        ensure!(buf.len() as u64 <= MAX_MEMBER_BYTES, "{name}: larger than {} GiB uncompressed; refusing to load it into memory", MAX_MEMBER_BYTES >> 30);
        Ok(Some(buf))
    }
    pub fn read(ar: &mut Archive, name: &str) -> Result<Vec<u8>> { read_opt(ar, name)?.ok_or_else(|| anyhow!("GTFS archive has no member {name}")) }
    pub fn read_path(path: &Path, name: &str) -> Result<Vec<u8>> { read(&mut open(path)?, name) }
    pub fn read_path_opt(path: &Path, name: &str) -> Result<Option<Vec<u8>>> { read_opt(&mut open(path)?, name) }
}
pub(crate) mod csv {
    use anyhow::{anyhow, bail, Result};

    #[derive(Clone, Copy, Debug, Default)]
    pub struct Field { pub start: usize, pub end: usize, pub esc: bool }
    impl Field {
        #[inline] pub fn is_empty(&self) -> bool { self.start == self.end }
        #[inline] pub fn raw<'a>(&self, buf: &'a [u8]) -> &'a [u8] { &buf[self.start..self.end] }
    }

    #[inline]
    pub fn next_record(buf: &[u8], mut pos: usize, sep: u8, out: &mut Vec<Field>) -> usize {
        out.clear();
        let len = buf.len();
        loop {
            if pos < len && buf[pos] == b'"' {
                let (start, mut p, mut esc) = (pos + 1, pos + 1, false);
                loop {
                    match memchr::memchr(b'"', &buf[p..]) {
                        None => {
                            p = len;
                            break;
                        }
                        Some(i) => {
                            p += i;
                            if p + 1 < len && buf[p + 1] == b'"' { (esc, p) = (true, p + 2); } else { break; }
                        }
                    }
                }
                out.push(Field { start, end: p, esc });
                pos = (p + 1).min(len);
                while pos < len && buf[pos] != sep && buf[pos] != b'\n' && buf[pos] != b'\r' { pos += 1; }
            } else {
                let start = pos;
                while pos < len && buf[pos] != sep && buf[pos] != b'\n' && buf[pos] != b'\r' { pos += 1; }
                out.push(Field { start, end: pos, esc: false });
            }
            if pos < len && buf[pos] == sep {
                pos += 1;
                continue;
            }
            if pos < len && buf[pos] == b'\r' { pos += 1; }
            if pos < len && buf[pos] == b'\n' { pos += 1; }
            return pos;
        }
    }

    pub fn unescape(raw: &[u8], esc: bool) -> String {
        let s = String::from_utf8_lossy(raw);
        if esc { s.replace("\"\"", "\"") } else { s.into_owned() }
    }

    pub struct Header { pub file: String, pub cols: Vec<String>, pub body: usize }
    impl Header {
        pub fn parse(file: &str, buf: &[u8], sep: u8) -> Result<Header> {
            let bom = usize::from(buf.starts_with(b"\xEF\xBB\xBF")) * 3;
            if bom == buf.len() { bail!("{file}: file is empty"); }
            let mut fields = Vec::new();
            let body = next_record(buf, bom, sep, &mut fields);
            Ok(Header { file: file.to_string(), cols: fields.iter().map(|f| unescape(f.raw(buf), f.esc).trim().to_string()).collect(), body })
        }
        pub fn opt(&self, name: &str) -> Option<usize> { self.cols.iter().position(|c| c == name) }
        pub fn col(&self, name: &str) -> Result<usize> { self.opt(name).ok_or_else(|| anyhow!("{}: missing column '{}' (found: {})", self.file, name, self.cols.join(","))) }
    }

    pub struct Table<'a> { pub buf: &'a [u8], pub header: Header, pos: usize, sep: u8, fields: Vec<Field> }
    impl<'a> Table<'a> {
        pub fn new(file: &str, buf: &'a [u8], sep: u8) -> Result<Self> {
            let header = Header::parse(file, buf, sep)?;
            let pos = header.body;
            Ok(Table { buf, header, pos, sep, fields: Vec::with_capacity(32) })
        }
        pub fn col(&self, name: &str) -> Result<usize> { self.header.col(name) }
        pub fn opt(&self, name: &str) -> Option<usize> { self.header.opt(name) }
        pub fn next(&mut self) -> bool {
            while self.pos < self.buf.len() {
                self.pos = next_record(self.buf, self.pos, self.sep, &mut self.fields);
                if !(self.fields.len() == 1 && self.fields[0].is_empty()) { return true; }
            }
            false
        }
        #[inline] pub fn get(&self, col: usize) -> &'a [u8] { self.fields.get(col).map_or(b"", |f| &self.buf[f.start..f.end]) }
        #[inline] pub fn get_opt(&self, col: Option<usize>) -> &'a [u8] { col.map_or(b"", |c| self.get(c)) }
        pub fn text(&self, col: usize) -> String {
            let f = self.fields.get(col).copied().unwrap_or_default();
            unescape(f.raw(self.buf), f.esc)
        }
        pub fn text_opt(&self, col: Option<usize>) -> String { col.map(|c| self.text(c)).unwrap_or_default() }
    }

    pub fn split_lines(buf: &[u8], n: usize) -> Vec<&[u8]> {
        let (n, mut start, mut out) = (n.max(1), 0, Vec::with_capacity(n.max(1) + 1));
        let target = (buf.len() / n).max(1 << 16);
        while start < buf.len() {
            let mut end = (start + target).min(buf.len());
            if end < buf.len() { end = memchr::memchr(b'\n', &buf[end..]).map_or(buf.len(), |i| end + i + 1); }
            out.push(&buf[start..end]);
            start = end;
        }
        out
    }

    #[inline]
    pub fn parse_u32(b: &[u8]) -> Option<u32> {
        let b = b.trim_ascii();
        if b.is_empty() || b.len() > 10 { return None; }
        let mut v = 0u64;
        for &c in b {
            if !c.is_ascii_digit() { return None; }
            v = v * 10 + (c - b'0') as u64;
        }
        u32::try_from(v).ok()
    }

    pub fn parse_f64(b: &[u8]) -> Option<f64> { std::str::from_utf8(b).ok()?.trim().parse::<f64>().ok().filter(|v| v.is_finite()) }

    #[inline]
    pub fn parse_time(b: &[u8]) -> Option<i32> {
        #[inline(always)]
        fn d(c: u8) -> Option<i32> { c.is_ascii_digit().then(|| (c - b'0') as i32) }
        if b.len() == 8 && b[2] == b':' && b[5] == b':' {
            return Some((d(b[0])? * 10 + d(b[1])?) * 3600 + (d(b[3])? * 10 + d(b[4])?) * 60 + d(b[6])? * 10 + d(b[7])?);
        }
        let b = b.trim_ascii();
        if b.is_empty() { return None; }
        let (mut parts, mut idx, mut digits) = ([0i32; 3], 0usize, 0usize);
        for &c in b {
            if c == b':' {
                if digits == 0 || idx == 2 { return None; }
                (idx, digits) = (idx + 1, 0);
            } else {
                parts[idx] = parts[idx].checked_mul(10)?.checked_add(d(c)?)?;
                digits += 1;
                if digits > 4 { return None; }
            }
        }
        (idx == 2 && digits > 0).then(|| parts[0] * 3600 + parts[1] * 60 + parts[2])
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn rec(s: &str, sep: u8) -> Vec<Vec<String>> {
            let (b, mut out, mut f, mut pos) = (s.as_bytes(), Vec::new(), Vec::new(), 0);
            while pos < b.len() {
                pos = next_record(b, pos, sep, &mut f);
                out.push(f.iter().map(|x| unescape(x.raw(b), x.esc)).collect());
            }
            out
        }

        #[test]
        fn csv_records_table_numbers_and_split() {
            let r = rec("\"a\",\"b,\"\"x\"\"\",c\r\n1,,\"\"\n\"multi\nline\",2", b',');
            assert_eq!(r, vec![vec!["a", "b,\"x\"", "c"], vec!["1", "", ""], vec!["multi\nline", "2"]]);
            assert_eq!(rec("x;y;\n;;z", b';'), vec![vec!["x", "y", ""], vec!["", "", "z"]]);
            let mut t = Table::new("x.txt", b"\xEF\xBB\xBFa,b\r\n\"1\",\"2\"\r\n\r\n3,4\r\n", b',').unwrap();
            assert!(t.col("c").is_err());
            let (a, b) = (t.col("a").unwrap(), t.col("b").unwrap());
            assert!(t.next() && (t.get(a), t.get(b)) == (b"1", b"2"));
            assert!(t.next() && t.text(b) == "4" && !t.next());
            assert_eq!(
                (parse_time(b"25:15:00"), parse_time(b"5:07:09"), parse_time(b"105:00:00"), parse_time(b""), parse_time(b"aa:bb:cc")),
                (Some(90900), Some(18429), Some(378000), None, None)
            );
            assert_eq!((parse_u32(b" 42 "), parse_u32(b"4294967296"), parse_u32(b"-1")), (Some(42), None, None));
            let s: String = (0..100_000).map(|i| format!("row{i},x\r\n")).collect();
            let parts = split_lines(s.as_bytes(), 7);
            assert!(parts.len() > 1 && parts.iter().map(|p| p.len()).sum::<usize>() == s.len() && parts.iter().all(|p| p.ends_with(b"\n")));
        }
    }
}
