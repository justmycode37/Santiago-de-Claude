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
    /// Its colour and the colour of text on it as `Timetable::line_colors` has them; zeros for none.
    pub colors: [u8; 8],
}

/// A feed's `route_color` and `route_text_color` as [`Line::colors`]. None where the feed gives no colour, or
/// only what GTFS takes for one that is not given (white with black text), or a colour nothing can be read on
/// (the text's own). A text colour without a line colour is none either.
pub(crate) fn colors_of(color: &[u8], text: &[u8]) -> [u8; 8] {
    let rgb = |s: &[u8]| -> Option<[u8; 3]> {
        let s = std::str::from_utf8(s).ok()?.trim().trim_start_matches('#');
        (s.len() == 6).then(|| u32::from_str_radix(s, 16).ok()).flatten().map(|v| [(v >> 16) as u8, (v >> 8) as u8, v as u8])
    };
    let Some(c) = rgb(color) else { return [0; 8] };
    let t = rgb(text).filter(|t| *t != c);
    if c == [255; 3] && t.is_none_or(|t| t == [0; 3]) {
        return [0; 8];
    }
    let mut out = [1, c[0], c[1], c[2], 0, 0, 0, 0];
    if let Some(t) = t {
        out[4..].copy_from_slice(&[1, t[0], t[1], t[2]]);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::colors_of;

    #[test]
    fn colours() {
        assert_eq!(colors_of(b"73D700", b"FFFFFF"), [1, 0x73, 0xD7, 0x00, 1, 255, 255, 255]);
        assert_eq!(colors_of(b"#73d700", b""), [1, 0x73, 0xD7, 0x00, 0, 0, 0, 0]);
        // what GTFS takes for no colour, a text colour alone, and what is no colour
        assert_eq!(colors_of(b"FFFFFF", b"000000"), [0; 8]);
        assert_eq!(colors_of(b"FFFFFF", b""), [0; 8]);
        assert_eq!(colors_of(b"", b"FFFFFF"), [0; 8]);
        assert_eq!(colors_of(b"red", b"12345"), [0; 8]);
        // a white line with blue text is a colour; text of the line's own colour is none
        assert_eq!(colors_of(b"FFFFFF", b"0000FF"), [1, 255, 255, 255, 1, 0, 0, 255]);
        assert_eq!(colors_of(b"000000", b"000000"), [1, 0, 0, 0, 0, 0, 0, 0]);
    }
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
    /// Per line, or empty when no line has a colour.
    pub line_colors: Vec<[u8; 8]>,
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
    let line_colors: Vec<[u8; 8]> = if lines.iter().any(|l| l.colors[0] != 0) { lines.iter().map(|l| l.colors).collect() } else { Vec::new() };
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
    Flat { meta_strings: pool.strs, agencies, lines, stations, station_stops, stops, line_colors }
}
