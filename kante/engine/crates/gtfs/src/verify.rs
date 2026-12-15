//! Structural invariants every consumer of a `Timetable` relies on.

use anyhow::{bail, ensure, Result};
use kante_core::{GuaranteeScope, Timetable, NONE};
use rayon::prelude::*;

/// Check the invariants of a `Timetable`:
/// - every index is in range and the cross references agree (stop ↔ station,
///   trip ↔ pattern, `stop_patterns` ↔ `pattern_stops`);
/// - trips of a pattern are contiguous in `trips`, their times contiguous in
///   `times`, in the same order;
/// - times never run backwards along a trip;
/// - no trip overtakes another inside a pattern (arrival and departure are
///   non-decreasing from trip to trip at every position);
/// - `continuations` and `official_transfers` are sorted as documented.
pub fn verify(tt: &Timetable) -> Result<()> {
    let (n_stops, n_stations, n_lines) = (tt.stops.len(), tt.stations.len(), tt.lines.len());
    let (n_pats, n_trips, n_strings) = (tt.patterns.len(), tt.trips.len(), tt.strings.len());

    ensure!(tt.strings.first().is_some_and(|s| s.is_empty()), "strings[0] must be the empty string");
    ensure!(tt.n_days > 0, "n_days is 0");
    ensure!(tt.service_words as usize == (tt.n_days as usize).div_ceil(64), "service_words does not match n_days");
    ensure!(tt.service_bits.len().is_multiple_of(tt.service_words as usize), "service_bits is not a multiple of service_words");
    let n_services = tt.service_bits.len() / tt.service_words as usize;
    let spare = tt.service_words as usize * 64 - tt.n_days as usize;
    if spare > 0 {
        let mask = !0u64 << (64 - spare);
        for s in 0..n_services {
            ensure!(tt.service_bits[(s + 1) * tt.service_words as usize - 1] & mask == 0, "service {s} has bits beyond n_days");
        }
    }

    for (i, l) in tt.lines.iter().enumerate() {
        ensure!((l.agency as usize) < tt.agencies.len(), "line {i}: agency {} out of range", l.agency);
    }

    // Stops and stations refer to each other, every stop exactly once.
    let mut seen = vec![false; n_stops];
    for i in 0..n_stations {
        let st_stops = tt.station_stops(i as u32);
        ensure!(!st_stops.is_empty(), "station {i} ({}) has no stops", tt.station_name(i as u32));
        for &s in st_stops {
            ensure!((s as usize) < n_stops, "station {i}: stop {s} out of range");
            ensure!(tt.stops[s as usize].station as usize == i, "station {i}: stop {s} points to station {}", tt.stops[s as usize].station);
            ensure!(!seen[s as usize], "stop {s} is listed twice");
            seen[s as usize] = true;
        }
    }
    for (i, s) in tt.stops.iter().enumerate() {
        ensure!((s.station as usize) < n_stations, "stop {i}: station out of range");
        ensure!(seen[i], "stop {i} is not listed by its station");
        ensure!(!s.pos.is_none(), "stop {i} ({}) has no position", tt.stop_gtfs_id(i as u32));
    }

    // Patterns tile `pattern_stops` and `trips` without gaps; every trip's stop times lie in `times`.
    ensure!(tt.pattern_flags.len() == tt.pattern_stops.len(), "pattern_flags and pattern_stops differ in length");
    let (mut stops_off, mut trips_off) = (0u64, 0u64);
    for (p, pat) in tt.patterns.iter().enumerate() {
        ensure!(pat.n_stops >= 2, "pattern {p} has {} stops", pat.n_stops);
        ensure!(pat.n_trips >= 1, "pattern {p} has no trips");
        ensure!((pat.line as usize) < n_lines, "pattern {p}: line out of range");
        ensure!(pat.stops_off as u64 == stops_off, "pattern {p}: stops_off {} but expected {stops_off}", pat.stops_off);
        ensure!(pat.trips_off as u64 == trips_off, "pattern {p}: trips are not contiguous (trips_off {} expected {trips_off})", pat.trips_off);
        stops_off += pat.n_stops as u64;
        trips_off += pat.n_trips as u64;
    }
    ensure!(stops_off == tt.pattern_stops.len() as u64, "pattern_stops has {} entries, patterns cover {stops_off}", tt.pattern_stops.len());
    ensure!(trips_off == n_trips as u64, "trips has {n_trips} entries, patterns cover {trips_off}");
    ensure!(tt.trip_times.len() == n_trips, "trip_times has {} entries for {n_trips} trips", tt.trip_times.len());
    for (t, tm) in tt.trip_times.iter().enumerate() {
        let Some(pat) = tt.patterns.get(tt.trips[t].pattern as usize) else { bail!("trip {t}: pattern out of range") };
        let n = 2 * pat.n_stops as u64;
        ensure!(tm.off as u64 + n <= tt.times.len() as u64, "trip {t}: its stop times are not in times");
    }
    if let Some(&s) = tt.pattern_stops.iter().find(|&&s| s as usize >= n_stops) {
        bail!("pattern_stops contains stop {s}, out of range");
    }

    // Trips: back references, calendars, strings; times along and across trips.
    tt.patterns.par_iter().enumerate().try_for_each(|(p, pat)| -> Result<()> {
        let n = 2 * pat.n_stops as usize;
        let mut prev: Vec<i32> = Vec::new();
        for k in 0..pat.n_trips as usize {
            let ti = pat.trips_off as usize + k;
            let trip = &tt.trips[ti];
            ensure!(trip.pattern as usize == p, "trip {ti} lies in pattern {p} but says {}", trip.pattern);
            ensure!((trip.service as usize) < n_services, "trip {ti}: service out of range");
            for s in [trip.headsign, trip.short_name, trip.gtfs_id, trip.sjyid] {
                ensure!((s as usize) < n_strings, "trip {ti}: string index out of range");
            }
            let t = tt.trip_times(ti as u32).to_vec();
            if let Some(i) = (1..n).find(|&i| t[i] < t[i - 1]) {
                bail!("trip {ti} ({}) runs backwards in time at position {}", tt.trip_gtfs_id(ti as u32), i / 2);
            }
            if k > 0 {
                if let Some(i) = (0..n).find(|&i| t[i] < prev[i]) {
                    bail!("pattern {p}: trip {ti} ({}) overtakes its predecessor at position {}", tt.trip_gtfs_id(ti as u32), i / 2);
                }
            }
            prev = t;
        }
        Ok(())
    })?;

    // stop → (pattern, position) index.
    ensure!(tt.stop_pattern_off.len() == n_stops + 1, "stop_pattern_off must have stops + 1 entries");
    ensure!(tt.stop_pattern_off[0] == 0 && tt.stop_pattern_off[n_stops] as usize == tt.stop_patterns.len(), "stop_pattern_off does not span stop_patterns");
    ensure!(tt.stop_patterns.len() == tt.pattern_stops.len(), "stop_patterns must have one entry per pattern stop");
    for s in 0..n_stops {
        ensure!(tt.stop_pattern_off[s] <= tt.stop_pattern_off[s + 1], "stop_pattern_off decreases at stop {s}");
        for sp in tt.stop_patterns(s as u32) {
            let (p, pos) = (sp.pattern, sp.pos);
            ensure!((p as usize) < n_pats && pos < tt.patterns[p as usize].n_stops, "stop {s}: (pattern {p}, position {pos}) out of range");
            ensure!(tt.pattern_stops(p)[pos as usize] as usize == s, "stop {s}: pattern {p} position {pos} is another stop");
        }
    }

    for (i, c) in tt.continuations.iter().enumerate() {
        ensure!((c.from as usize) < n_trips && (c.to as usize) < n_trips, "continuation {i}: trip out of range");
        ensure!(c.service == NONE || (c.service as usize) < n_services, "continuation {i}: service out of range");
        ensure!(i == 0 || tt.continuations[i - 1].from <= c.from, "continuations are not sorted by `from` at {i}");
    }
    for (i, o) in tt.official_transfers.iter().enumerate() {
        ensure!((o.from as usize) < n_stops && (o.to as usize) < n_stops, "official transfer {i}: stop out of range");
        if i > 0 {
            let prev = &tt.official_transfers[i - 1];
            ensure!((prev.from, prev.to) < (o.from, o.to), "official_transfers not strictly sorted by (from, to) at {i}");
        }
    }

    for (i, g) in tt.guarantees.iter().enumerate() {
        ensure!((g.from_stop as usize) < n_stops && (g.to_stop as usize) < n_stops, "guarantee {i}: stop out of range");
        for (scope, id) in [(g.from_scope, g.from), (g.to_scope, g.to)] {
            let ok = match scope {
                GuaranteeScope::Stop => id == NONE,
                GuaranteeScope::Line => (id as usize) < n_lines,
                GuaranteeScope::Trip => (id as usize) < n_trips,
            };
            ensure!(ok, "guarantee {i}: side out of range");
        }
        ensure!(g.pad == [0; 2], "guarantee {i}: padding not zero");
        ensure!(i == 0 || tt.guarantees[i - 1].key() < g.key(), "guarantees not strictly sorted at {i}");
    }

    // Line colours: none at all, or one entry per line; a colour is flagged 0 or 1.
    ensure!(tt.line_colors.is_empty() || tt.line_colors.len() == n_lines, "line_colors has {} entries for {n_lines} lines", tt.line_colors.len());
    if let Some(i) = tt.line_colors.iter().position(|c| c[0] > 1 || c[4] > 1 || (c[0] == 0 && c[4] == 1)) {
        bail!("line {i}: its colours are not as documented");
    }
    ensure!(tt.stop_levels.is_empty() || tt.stop_levels.len() == n_stops, "stop_levels has {} entries for {n_stops} stops", tt.stop_levels.len());
    ensure!(tt.station_towns.is_empty() || tt.station_towns.len() == n_stations, "station_towns has {} entries for {n_stations} stations", tt.station_towns.len());
    for (i, n) in tt.station_names.iter().enumerate() {
        ensure!((n.station as usize) < n_stations && (n.name as usize) < tt.strings.len() && n.kind <= kante_core::NAME_AS_WRITTEN, "station_names[{i}] out of range");
        ensure!(!tt.str(n.name).is_empty() && tt.str(n.name) != tt.station_name(n.station), "station_names[{i}] is empty or the station's own name");
        ensure!(tt.feeds.is_empty() || (n.feed as usize) < tt.feeds.len(), "station_names[{i}] names feed {}", n.feed);
        if i > 0 {
            let p = &tt.station_names[i - 1];
            ensure!((p.station, p.kind, p.feed) <= (n.station, n.kind, n.feed), "station_names not sorted by (station, kind, feed) at {i}");
        }
    }
    ensure!(tt.stop_change_secs.is_empty() || tt.stop_change_secs.len() == n_stops, "stop_change_secs has {} entries for {n_stops} stops", tt.stop_change_secs.len());
    ensure!(tt.station_numbers.is_empty() || tt.station_numbers.len() == tt.stations.len(), "station_numbers has {} entries for {} stations", tt.station_numbers.len(), tt.stations.len());
    for (i, c) in tt.call_stops.iter().enumerate() {
        ensure!((c.trip as usize) < tt.trips.len() && (c.stop as usize) < n_stops, "call_stops[{i}] out of range");
        let stops = tt.pattern_stops(tt.trips[c.trip as usize].pattern);
        ensure!((c.pos as usize) < stops.len() && tt.stops[stops[c.pos as usize] as usize].station == tt.stops[c.stop as usize].station, "call_stops[{i}] is not at its trip's station");
        ensure!(c.service == NONE || (c.service as usize) < n_services, "call_stops[{i}] names service {}", c.service);
        if i > 0 {
            let p = &tt.call_stops[i - 1];
            ensure!((p.trip, p.pos, p.service) < (c.trip, c.pos, c.service), "call_stops not strictly sorted by (trip, pos, service) at {i}");
        }
    }
    // Sector signs: at a stop that exists, sorted by (stop, name), a name once per stop.
    for (i, p) in tt.sector_points.iter().enumerate() {
        ensure!((p.stop as usize) < n_stops, "sector point {i}: stop out of range");
        ensure!(!p.pos.is_none(), "sector point {i} has no position");
        if i > 0 {
            let prev = &tt.sector_points[i - 1];
            ensure!((prev.stop, prev.name) < (p.stop, p.name), "sector_points not strictly sorted by (stop, name) at {i}");
        }
    }
    Ok(())
}
