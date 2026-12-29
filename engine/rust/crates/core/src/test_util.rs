//! Small bus timetables for journey and API tests.
use crate::time::{Date, Secs};
use crate::*;

pub struct BusTimetable {
    tt: Timetable,
    times: Vec<Secs>,
    by_stop: Vec<Vec<(PatternIdx, u16)>>,
}

impl BusTimetable {
    pub fn new(start_date: Date, n_days: u32) -> Self {
        assert!(n_days <= 64);
        let tt = Timetable {
            start_date,
            n_days,
            service_words: 1,
            strings: [""].into_iter().collect(),
            ..Default::default()
        };
        Self { tt, times: Vec::new(), by_stop: Vec::new() }
    }

    /// One station with a single boarding point.
    pub fn station(&mut self, id: &str, name: &str, quay: &str, pos: LatLon) {
        let index = self.tt.stops.len() as StopIdx;
        self.tt.stations.push(Station {
            gtfs_id: id.into(),
            name: name.into(),
            pos,
            didok: 0,
            stops: vec![index],
            weight: 1,
            modes: 0,
        });
        self.tt.stops.push(Stop {
            gtfs_id: quay.into(),
            sloid: String::new(),
            station: index,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        });
        self.by_stop.push(Vec::new());
    }

    /// One time in minutes per stop, repeated for each trip in order (t1, t2, ...).
    pub fn pattern(&mut self, stops: &[StopIdx], service: ServiceIdx, minutes: &[i32]) {
        assert_eq!(minutes.len() % stops.len(), 0);
        let tt = &mut self.tt;
        let pattern = tt.patterns.len() as PatternIdx;
        let n_trips = minutes.len() / stops.len();
        tt.patterns.push(Pattern {
            line: 0,
            stops_off: tt.pattern_stops.len() as u32,
            n_stops: stops.len() as u16,
            trips_off: tt.trips.len() as u32,
            n_trips: n_trips as u32,
        });
        for (pos, &stop) in stops.iter().enumerate() {
            tt.pattern_stops.push(stop);
            tt.pattern_flags.push(0);
            self.by_stop[stop as usize].push((pattern, pos as u16));
        }
        for _ in 0..n_trips {
            let gtfs_id = tt.strings.len() as StrIdx;
            tt.strings.push(format!("t{gtfs_id}"));
            tt.trips.push(Trip {
                pattern,
                service,
                gtfs_id,
                headsign: 0,
                short_name: 0,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            });
        }
        self.times.extend(minutes.iter().flat_map(|m| [m * 60; 2]));
    }

    /// One day mask per service, with bit zero corresponding to the start date.
    pub fn build(self, days: &[u64]) -> Timetable {
        let mut tt = self.tt;
        if !tt.patterns.is_empty() {
            tt.agencies.push(Agency { gtfs_id: "a".into(), name: "A".into() });
            tt.lines.push(Line {
                gtfs_route_id: "1".into(),
                name: "1".into(),
                category: String::new(),
                mode: Mode::Bus,
                route_type: 0,
                agency: 0,
            });
        }
        tt.service_bits.extend(days.iter().copied());
        tt.set_times(&self.times);
        tt.stop_pattern_off.push(0);
        for patterns in self.by_stop {
            tt.stop_patterns.extend(patterns);
            tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
        }
        tt
    }
}
