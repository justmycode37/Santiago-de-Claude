//! Stations, boarding points, agencies and lines while a timetable is being made: with their texts as their own.
//!
//! The timetable keeps them flat, their texts in one pool (`kante_core::Timetable::meta_strings`), so that it can
//! be read in place. While feeds are joined a station changes its name and its id, and a stop is compared by its
//! id: that is done on these, and [`Pool`] puts the texts into the pool at the end ([`flatten`]).

use kante_core::flat::Strs;
use kante_core::{LatLon, Mode, Precision, QuayAccess, StationIdx, StopIdx, StrIdx};
use rustc_hash::FxHashMap;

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
}

/// The pool of the timetable's texts: each once, in the order they were first put in; index 0 is the empty one.
struct Pool {
    strs: Strs,
    map: FxHashMap<String, StrIdx>,
}

impl Pool {
    fn new() -> Pool {
        let mut strs = Strs::new();
        strs.push("");
        Pool { strs, map: FxHashMap::default() }
    }

    fn intern(&mut self, s: &str) -> StrIdx {
        if s.is_empty() {
            return 0;
        }
        if let Some(&i) = self.map.get(s) {
            return i;
        }
        let i = self.strs.len() as StrIdx;
        self.strs.push(s);
        self.map.insert(s.to_string(), i);
        i
    }
}

/// What [`flatten`] makes.
pub(crate) struct Flat {
    pub meta_strings: Strs,
    pub agencies: Vec<kante_core::Agency>,
    pub lines: Vec<kante_core::Line>,
    pub stations: Vec<kante_core::Station>,
    pub station_stops: Vec<Vec<StopIdx>>,
    pub stops: Vec<kante_core::Stop>,
}

/// The four as the timetable has them. `listed_agencies`: how many agencies the first feed's `agency.txt` gave
/// (the rest were found in routes, or are other feeds').
///
/// The order of the texts in the pool is the order the import of one feed reads them in, which is what a timetable
/// of the Swiss feed alone must be, byte for byte: the listed agencies (id, name); route by route its agency where
/// that was not listed, then its id, name and category; boarding point by boarding point its station where that is
/// new (id, name), then its id, registry id, label and sectors.
pub(crate) fn flatten(agencies: Vec<Agency>, listed_agencies: usize, lines: Vec<Line>, stations: Vec<Station>, stops: Vec<Stop>) -> Flat {
    let mut pool = Pool::new();
    for a in &agencies[..listed_agencies.min(agencies.len())] {
        pool.intern(&a.gtfs_id);
        pool.intern(&a.name);
    }
    for l in &lines {
        if l.agency as usize >= listed_agencies {
            if let Some(a) = agencies.get(l.agency as usize) {
                pool.intern(&a.gtfs_id);
                pool.intern(&a.name);
            }
        }
        pool.intern(&l.gtfs_route_id);
        pool.intern(&l.name);
        pool.intern(&l.category);
    }
    let mut seen = vec![false; stations.len()];
    for s in &stops {
        let st = s.station as usize;
        if !seen[st] {
            seen[st] = true;
            pool.intern(&stations[st].gtfs_id);
            pool.intern(&stations[st].name);
        }
        pool.intern(&s.gtfs_id);
        pool.intern(&s.sloid);
        pool.intern(&s.label);
        pool.intern(&s.sectors);
    }
    // every text is in the pool now, but for what nothing refers to (an agency without routes)
    let agencies = agencies.iter().map(|a| kante_core::Agency { gtfs_id: pool.intern(&a.gtfs_id), name: pool.intern(&a.name) }).collect();
    let lines = lines
        .iter()
        .map(|l| kante_core::Line {
            gtfs_route_id: pool.intern(&l.gtfs_route_id),
            name: pool.intern(&l.name),
            category: pool.intern(&l.category),
            agency: l.agency,
            route_type: l.route_type,
            mode: l.mode,
            pad: 0,
        })
        .collect();
    let stops = stops
        .iter()
        .map(|s| kante_core::Stop {
            gtfs_id: pool.intern(&s.gtfs_id),
            sloid: pool.intern(&s.sloid),
            station: s.station,
            pos: s.pos,
            label: pool.intern(&s.label),
            sectors: pool.intern(&s.sectors),
            compass: s.compass,
            modes: s.modes,
            precision: s.precision,
            access: s.access,
            pad: [0; 2],
        })
        .collect();
    let mut station_stops = Vec::with_capacity(stations.len());
    let stations = stations
        .into_iter()
        .map(|s| {
            let flat = kante_core::Station { gtfs_id: pool.intern(&s.gtfs_id), name: pool.intern(&s.name), pos: s.pos, didok: s.didok, weight: s.weight, modes: s.modes, pad: 0 };
            station_stops.push(s.stops);
            flat
        })
        .collect();
    Flat { meta_strings: pool.strs, agencies, lines, stations, station_stops, stops }
}
