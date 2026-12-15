//! What the importer saw and what it had to skip or repair.

use kante_core::time::Date;
use kante_core::Timetable;
use std::fmt;

#[derive(Clone, Debug, Default)]
pub struct ImportReport {
    // ---- input rows -------------------------------------------------------
    pub agencies: u64,
    pub routes: u64,
    /// Data rows of trips.txt (before frequency expansion and before any skip).
    pub trip_rows: u64,
    pub stop_rows: u64,
    pub stop_rows_parents: u64,
    pub stop_time_rows: u64,
    pub stop_times_bytes: u64,
    pub calendar_rows: u64,
    pub calendar_date_rows: u64,
    pub transfer_rows: u64,
    pub frequency_rows: u64,

    // ---- skipped / repaired -----------------------------------------------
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
    /// Rows that name an entrance, a passage or a boarding area (`location_type` 2, 3, 4): left out (it has no
    /// station), and taken as calls at its station.
    pub stop_times_not_a_stop: u64,
    pub stop_times_at_station: u64,
    /// Calls no vehicle can make (`runs::possible_calls`), left out; the trips that had some; those of them left
    /// with fewer than two calls, which are no trips; the stop rows only such calls named.
    pub calls_impossible: u64,
    pub trips_with_impossible_calls: u64,
    pub trips_impossible: u64,
    pub stops_only_impossible: u64,
    pub impossible_examples: Vec<String>,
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

    // ---- frequencies ------------------------------------------------------
    pub frequency_templates: u64,
    pub frequency_unknown_trip: u64,
    pub frequency_malformed: u64,
    pub frequency_trips_materialised: u64,

    // ---- transfers --------------------------------------------------------
    pub transfers_type1: u64,
    /// Type 1 rows naming a stop, a route or a trip the feed does not have.
    pub transfers_type1_unknown: u64,
    /// Type 1 rows a more specific type 2 or 3 row of the feed speaks against for some pairs of vehicles (kept).
    pub transfers_type1_narrower: u64,
    /// Type 1 rows kept (`Timetable::guarantees`), by the narrowest side: a stop pair alone, a line, a trip.
    pub guarantees_stop: u64,
    pub guarantees_line: u64,
    pub guarantees_trip: u64,
    /// Type 1 rows with a stop or a side that is not in the timetable (a stop without calls; a trip the join
    /// dropped, or whose piece does not call there).
    pub guarantees_not_in_timetable: u64,
    pub transfers_other_type: u64,
    pub transfers_malformed: u64,
    /// Type 2 rows without route/trip restriction (candidates for `official_transfers`).
    pub transfers_type2_generic: u64,
    pub transfers_type2_unknown_stop: u64,
    pub transfers_type2_not_a_stop: u64,
    pub transfers_type2_duplicates: u64,
    /// Type 2 rows restricted to a route and/or trip pair. They have no place
    /// in `Timetable::official_transfers` and are not imported.
    pub transfers_type2_trip_specific: u64,
    /// Of the trip-specific rows: how their time compares with the generic
    /// rule for the same stop pair.
    pub trip_specific_shorter: u64,
    pub trip_specific_equal: u64,
    pub trip_specific_longer: u64,
    pub trip_specific_no_generic: u64,
    /// Trip-specific rows whose two trips are in the timetable and call at the two stops.
    pub trip_specific_resolvable: u64,
    pub transfers_type4: u64,
    pub continuations_unknown_trip: u64,
    pub continuations_unknown_service: u64,
    pub continuations_duplicate: u64,
    /// Shape of the kept continuations: where the second trip starts
    /// relative to where the first one ends.
    pub continuations_same_stop: u64,
    pub continuations_same_station: u64,
    pub continuations_other_station: u64,
    /// The second trip departs before the first one arrives.
    pub continuations_negative_wait: u64,
    /// … of which by 20 h or more (the second trip belongs to the next service day).
    pub continuations_wait_about_minus_24h: u64,
    pub continuations_wait_over_1h: u64,
    /// Type 4 rows whose stops are not the last stop of the first trip and
    /// the first stop of the second (dropped: not expressible).
    pub continuations_not_at_trip_ends: u64,
    /// Examples of anomalies, for the import log.
    pub notes: Vec<String>,

    // ---- line colours (colours.rs) -----------------------------------------
    /// Lines the feed colours itself (`route_color`).
    pub lines_own_colour: u64,
    /// Lines a list of the region colours, by the list's id.
    pub lines_listed_colour: Vec<(String, u64)>,
    /// Lines whose rides a list gives different colours by where they go: given their operator's.
    pub lines_colour_split: u64,
    /// Rides of a line a list colours that go where the list names no line of the number.
    pub rides_colour_unlisted: u64,

    // ---- stops ------------------------------------------------------------
    pub atlas_boarding_points: u64,
    pub atlas_missing_files: Vec<String>,
    pub stops_precision_edge: u64,
    pub stops_precision_edge_at_station: u64,
    pub stops_precision_station: u64,
    pub stops_pos_atlas: u64,
    pub stops_pos_sectors: u64,
    /// … of which the sector points hang on another edge of the same track.
    pub stops_pos_sectors_sibling: u64,
    pub stops_pos_gtfs: u64,
    pub stops_label_gtfs: u64,
    pub stops_label_atlas: u64,
    pub stops_with_sectors: u64,
    pub stops_sectors_without_points: u64,
    /// Stops that are boarding points by id but unknown to the atlas file.
    pub stops_edge_not_in_atlas: u64,
    /// Atlas position used although it differs from the GTFS coordinate by more than 5 m / 50 m.
    pub stops_atlas_vs_gtfs_over_5m: u64,
    pub stops_atlas_vs_gtfs_over_50m: u64,
    /// Distinct (line, stop sequence, flags) keys before splitting for overtaking.
    pub pattern_keys: u64,
    pub stations_without_stops: u64,

    /// trips.txt rows per service calendar (all rows with a known service).
    pub trip_rows_per_service: Vec<u32>,
    /// (phase, seconds since the previous mark)
    pub phases: Vec<(String, f64)>,
    pub total_secs: f64,
}

impl ImportReport {
    /// trips.txt rows whose calendar runs on `date` (frequency templates count once).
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
        writeln!(f, "input rows")?;
        writeln!(
            f,
            "  agencies {}  routes {}  trips {}  stops {} ({} parents)  stop_times {} ({} MB)",
            self.agencies,
            self.routes,
            self.trip_rows,
            self.stop_rows,
            self.stop_rows_parents,
            self.stop_time_rows,
            self.stop_times_bytes >> 20
        )?;
        writeln!(
            f,
            "  calendar {}  calendar_dates {}  transfers {}  frequencies {}",
            self.calendar_rows, self.calendar_date_rows, self.transfer_rows, self.frequency_rows
        )?;
        writeln!(f, "skipped / repaired")?;
        writeln!(
            f,
            "  routes: unknown agency {}   trips: malformed {} unknown route {} unknown service {} duplicate id {}",
            self.routes_unknown_agency, self.trips_malformed, self.trips_unknown_route, self.trips_unknown_service, self.trips_duplicate_id
        )?;
        writeln!(
            f,
            "  trips dropped: no stop_times {} single stop {} no times {} too long {}",
            self.trips_without_stop_times, self.trips_single_stop, self.trips_no_times, self.trips_too_long
        )?;
        writeln!(
            f,
            "  stop_times: malformed {} unknown trip {} unknown stop {} duplicate sequence {} resorted {}",
            self.stop_times_malformed, self.stop_times_unknown_trip, self.stop_times_unknown_stop, self.stop_times_duplicate_seq, self.stop_times_resorted
        )?;
        writeln!(f, "  stop_times at an entrance or a passage: {} taken as calls at its station, {} left out (it has none)", self.stop_times_at_station, self.stop_times_not_a_stop)?;
        writeln!(
            f,
            "  calls no vehicle can make (over 20 km at over 400 km/h), left out: {} in {} trips ({} of them no trips any more); {} stops no trip calls at now",
            self.calls_impossible, self.trips_with_impossible_calls, self.trips_impossible, self.stops_only_impossible
        )?;
        for e in &self.impossible_examples {
            writeln!(f, "    e.g. {e}")?;
        }
        writeln!(f, "  times: interpolated {} clamped (ran backwards) {}", self.times_interpolated, self.times_clamped)?;
        writeln!(
            f,
            "  calendar: malformed {}   calendar_dates: malformed {} out of feed range {} services only there {}",
            self.calendar_malformed, self.calendar_dates_malformed, self.calendar_dates_out_of_range, self.services_only_in_calendar_dates
        )?;
        writeln!(
            f,
            "  stops: duplicate id {} missing parent {} bad coordinate {}",
            self.stops_duplicate_id, self.stops_missing_parent, self.stops_bad_coordinate
        )?;
        writeln!(f, "frequencies")?;
        writeln!(
            f,
            "  templates {} -> {} trips materialised; unknown trip {} malformed {}",
            self.frequency_templates, self.frequency_trips_materialised, self.frequency_unknown_trip, self.frequency_malformed
        )?;
        writeln!(f, "transfers")?;
        writeln!(
            f,
            "  type 2 generic {} (unknown stop id {}, id is not a Stop {}, duplicate pair {})",
            self.transfers_type2_generic, self.transfers_type2_unknown_stop, self.transfers_type2_not_a_stop, self.transfers_type2_duplicates
        )?;
        writeln!(
            f,
            "  type 2 trip/route-specific {} (NOT imported; {} resolvable to two timetable trips; vs generic rule of the stop pair: shorter {} equal {} longer {} no generic rule {})",
            self.transfers_type2_trip_specific,
            self.trip_specific_resolvable,
            self.trip_specific_shorter,
            self.trip_specific_equal,
            self.trip_specific_longer,
            self.trip_specific_no_generic
        )?;
        writeln!(
            f,
            "  type 4 {} (unknown trip {}, unknown service {}, duplicate {})  other {}  malformed {}",
            self.transfers_type4,
            self.continuations_unknown_trip,
            self.continuations_unknown_service,
            self.continuations_duplicate,
            self.transfers_other_type,
            self.transfers_malformed
        )?;
        writeln!(
            f,
            "  type 1 (guaranteed) {}: kept by stop pair {}, by line {}, by trip {}; unknown in the feed {}, not in the timetable {}; with a more specific type 2/3 row {}",
            self.transfers_type1,
            self.guarantees_stop,
            self.guarantees_line,
            self.guarantees_trip,
            self.transfers_type1_unknown,
            self.guarantees_not_in_timetable,
            self.transfers_type1_narrower
        )?;
        writeln!(
            f,
            "  type 4 not linking last stop -> first stop (dropped) {}",
            self.continuations_not_at_trip_ends
        )?;
        writeln!(
            f,
            "  continuations kept: same stop {} same station {} other station {}; wait < 0: {} (of which <= -20 h: {}), wait > 1 h: {}",
            self.continuations_same_stop,
            self.continuations_same_station,
            self.continuations_other_station,
            self.continuations_negative_wait,
            self.continuations_wait_about_minus_24h,
            self.continuations_wait_over_1h
        )?;
        writeln!(
            f,
            "line colours: own {}; from lists {}; by place, rides apart {} lines, rides to places the list does not name {}",
            self.lines_own_colour,
            if self.lines_listed_colour.is_empty() { "none".to_string() } else { self.lines_listed_colour.iter().map(|(id, n)| format!("{id} {n}")).collect::<Vec<_>>().join(", ") },
            self.lines_colour_split,
            self.rides_colour_unlisted
        )?;
        writeln!(f, "stops")?;
        writeln!(
            f,
            "  atlas boarding points {}{}",
            self.atlas_boarding_points,
            if self.atlas_missing_files.is_empty() { String::new() } else { format!("  (missing files: {})", self.atlas_missing_files.join(", ")) }
        )?;
        writeln!(
            f,
            "  precision: edge {} edge-at-station {} station {}   boarding-point ids not in atlas {}",
            self.stops_precision_edge, self.stops_precision_edge_at_station, self.stops_precision_station, self.stops_edge_not_in_atlas
        )?;
        writeln!(
            f,
            "  position from: sector centroid {} (via sibling edge {}) atlas {} gtfs {}   label from: platform_code {} atlas designation {}",
            self.stops_pos_sectors, self.stops_pos_sectors_sibling, self.stops_pos_atlas, self.stops_pos_gtfs, self.stops_label_gtfs, self.stops_label_atlas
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
            for n in &self.notes {
                writeln!(f, "  {n}")?;
            }
        }
        writeln!(f, "phases")?;
        for (name, secs) in &self.phases {
            writeln!(f, "  {:<34} {:>7.2} s", name, secs)?;
        }
        write!(f, "  {:<34} {:>7.2} s", "total", self.total_secs)
    }
}
