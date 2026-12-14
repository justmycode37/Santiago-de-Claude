//! Stops and stations of a feed that names its stops by DHID or IFOPT id (`de:06412:10:20:1`, `at:49:1349:0:1`):
//! Germany's (DELFI), Austria's. What is decided here ([`crate::FeedKind::Ifopt`]):
//!
//! **Stations.** Such feeds give few stops a parent (DELFI: 1.7 % of the stops its trips call at), so a station is
//! the stops that share the first three fields of their id (`station_key_of`: `de:06412:10`), else a parent's key,
//! else the parent, else the stop alone. Its name and place are those of the row that is the station itself (the
//! parent, or the stop whose id is the key), else the registry's, else its stops' (the commonest name, their middle).
//!
//! **Twins.** DELFI has 36,000 stops twice, once as `<id>_G`: both are one stop, under the id without the suffix.
//!
//! **Ids.** A registry id is kept as delivered, so that the same quay in two feeds is one stop; any other id (a
//! number, `NL:…`) gets the feed's prefix, and has no registry id (`Stop::sloid` is empty).
//!
//! **Boarding points.** A stop is a boarding point when its id names a quay (five fields), the registry has it as a
//! quay, or the feed gives it a `platform_code`. Its place is the registry's quay ([`crate::registry::Zhv`]) where
//! the registry has one, else the feed's. A stop named at the level of the station (`de:04011:13927`: 38 % of
//! DELFI's rail calls) or by a number is the station's point, with the precision that says so: no platform is made up.
//!
//! **Labels.** The track as the registry names it ("Gleis 2": a feed's own code for a track may be something else,
//! "52" in Bavaria: [`track_of`]); else `platform_code`, without a leading "Gl." or "Pos."; else the registry's
//! name for the quay where that names a sign ("Steig B": [`sign_of`]).

use crate::import::StopRow;
use crate::model::Stop;
use crate::registry::{sign_of, track_of, Point, Registry};
use crate::report::ImportReport;
use kante_core::*;
use rustc_hash::FxHashMap;
use std::collections::BTreeMap;

/// A registry quay is taken for a feed's stop with another id (same station, same last field) only this close.
const SAME_QUAY_M: f32 = 120.0;

pub(crate) struct LocalStation {
    /// The id it has as a station: its key, else `<feed>:<id of the parent, or of the stop>`.
    pub id: String,
    pub key: String,
    pub country: [u8; 2],
    pub name: String,
    pub pos: LatLon,
    /// The registry says it has tracks.
    pub tracks: bool,
}

pub(crate) struct LocalStop {
    /// As it goes into the timetable, but for `station`.
    pub stop: Stop,
    pub source: PosSource,
    pub station: u32,
    /// Its floor as the feed's row says it (`StopRow::level`).
    pub level: i8,
}

/// A feed's stops and stations before they meet those of other feeds.
pub(crate) struct Local {
    /// Sorted by id.
    pub stations: Vec<LocalStation>,
    /// Station by station, sorted by id within one.
    pub stops: Vec<LocalStop>,
    /// Per stop row: its stop, `NONE` for a row no trip calls at.
    pub stop_of_row: Vec<u32>,
}

/// `de:…`, `at:…`, `ch:…`: an id of a country's registry.
pub(crate) fn is_registry_id(id: &str) -> bool {
    let b = id.as_bytes();
    b.len() > 3 && b[2] == b':' && b[0].is_ascii_lowercase() && b[1].is_ascii_lowercase()
}

/// DELFI's twin of a stop: the id without `_G`.
fn base_id(id: &str) -> &str {
    id.strip_suffix("_G").unwrap_or(id)
}

/// The stations and boarding points of a feed with registry ids. `prefix`: what ids that are no registry id get in
/// front ("delfi:"; nothing for the first feed).
pub(crate) fn resolve(prefix: &str, rows: &[StopRow], used: &[bool], reg: &dyn Registry, rep: &mut ImportReport) -> Local {
    let by_id: FxHashMap<&str, u32> = rows.iter().enumerate().map(|(i, r)| (r.id.as_str(), i as u32)).collect();
    // the row that stands for each used row: itself, or the stop it is the twin of
    let mut canon = vec![NONE; rows.len()];
    let mut is_canon = vec![false; rows.len()];
    let mut twins = 0u64;
    for r in (0..rows.len()).filter(|&r| used[r]) {
        let id = rows[r].id.as_str();
        let c = match by_id.get(base_id(id)) {
            Some(&b) if base_id(id) != id && !rows[b as usize].is_parent => {
                twins += 1;
                b
            }
            _ => r as u32,
        };
        canon[r] = c;
        is_canon[c as usize] = true;
    }

    // ---- stations: the stops that share a key
    struct Member {
        row: u32,
        key: String,
        country: [u8; 2],
    }
    let mut groups: BTreeMap<String, Vec<Member>> = BTreeMap::new();
    for c in (0..rows.len()).filter(|&c| is_canon[c]) {
        let row = &rows[c];
        let id = base_id(&row.id);
        let (mut key, mut country) = station_key_of(id, 0);
        if key.is_empty() && row.parent != NONE {
            (key, country) = station_key_of(&rows[row.parent as usize].id, 0);
        }
        let sid = if !key.is_empty() {
            key.clone()
        } else if row.parent != NONE {
            format!("{prefix}{}", rows[row.parent as usize].id)
        } else {
            format!("{prefix}{id}")
        };
        groups.entry(sid).or_default().push(Member { row: c as u32, key, country });
    }

    let mut local = Local { stations: Vec::with_capacity(groups.len()), stops: Vec::new(), stop_of_row: vec![NONE; rows.len()] };
    let mut stop_of_canon = vec![NONE; rows.len()];
    let (mut by_other_id, mut named_by_registry, mut tracks_over_code) = (0u64, 0u64, 0u64);
    for (sid, members) in groups {
        let (key, country) = (members[0].key.clone(), members[0].country);
        // the row that is the station: the stop whose id is the key, else a member's parent
        let own = if key.is_empty() { None } else { by_id.get(key.as_str()).copied() };
        let parent = members.iter().map(|m| rows[m.row as usize].parent).find(|&p| p != NONE);
        let head = own.or(parent).map(|r| &rows[r as usize]);
        let registry = if key.is_empty() { None } else { reg.station(&key) };
        let name = match head {
            Some(h) if !h.name.is_empty() => h.name.clone(),
            _ => {
                // the name most of its stops have, the first of those in the file
                let mut count: Vec<(&str, u32)> = Vec::new();
                for m in &members {
                    let n = rows[m.row as usize].name.as_str();
                    match count.iter_mut().find(|c| c.0 == n) {
                        Some(c) => c.1 += 1,
                        None => count.push((n, 1)),
                    }
                }
                let best = count.iter().map(|c| c.1).max().unwrap_or(0);
                let n = count.iter().find(|c| c.1 == best).map(|c| c.0).unwrap_or("");
                match registry {
                    Some((reg_name, _)) if n.is_empty() => reg_name.to_string(),
                    _ => n.to_string(),
                }
            }
        };
        let pos = match (head.map(|h| h.pos).filter(|p| !p.is_none()), registry.and_then(|r| r.1)) {
            (Some(p), _) => p,
            (None, Some(p)) => p,
            (None, None) => {
                let (mut lat, mut lon, mut n) = (0f64, 0f64, 0f64);
                for m in &members {
                    let p = rows[m.row as usize].pos;
                    if !p.is_none() {
                        lat += p.lat_deg();
                        lon += p.lon_deg();
                        n += 1.0;
                    }
                }
                if n > 0.0 {
                    LatLon::from_deg(lat / n, lon / n)
                } else {
                    LatLon::NONE
                }
            }
        };

        let station = local.stations.len() as u32;
        let mut stops: Vec<LocalStop> = Vec::with_capacity(members.len());
        for m in &members {
            let row = &rows[m.row as usize];
            let id = base_id(&row.id);
            let registered = is_registry_id(id);
            let fields = id.split(':').count();
            let feed_pos = if row.pos.is_none() { pos } else { row.pos };
            // the registry's quay: by the id, else the station's one quay that ends alike and lies where the feed
            // says the stop is
            let mut point: Option<Point> = if registered { reg.point(id) } else { None };
            // (the registry's name of the track, where it has the quay under this very id)
            let track = point.and_then(|p| track_of(p.designation));
            if point.is_none() && registered && fields >= 5 && !key.is_empty() {
                let last = id.rsplit(':').next().unwrap_or("");
                let near: Vec<Point> = reg
                    .quays_named(&key, last)
                    .into_iter()
                    .map(|(_, p)| p)
                    .filter(|p| p.pos.is_some_and(|q| !feed_pos.is_none() && q.dist_m(&feed_pos) <= SAME_QUAY_M))
                    .collect();
                if near.len() == 1 {
                    point = Some(near[0]);
                    by_other_id += 1;
                }
            }
            let mut label = String::new();
            let code = sign_of(&row.code).unwrap_or(row.code.as_str());
            if let Some(track) = track {
                named_by_registry += 1;
                if !code.is_empty() && code.trim_start_matches('0') != track.trim_start_matches('0') {
                    tracks_over_code += 1;
                }
                label = track.to_string();
            } else if !row.code.is_empty() {
                rep.stops_label_gtfs += 1;
                label = code.to_string();
            } else if let Some(sign) = point.and_then(|p| sign_of(p.designation)) {
                named_by_registry += 1;
                label = sign.to_string();
            }
            let is_edge = !row.is_parent && (point.is_some() || (registered && fields >= 5) || !row.code.is_empty());
            let mut source = PosSource::Feed;
            let (stop_pos, precision) = if !is_edge {
                rep.stops_precision_station += 1;
                rep.stops_pos_gtfs += 1;
                (feed_pos, Precision::Station)
            } else {
                let p = match point.and_then(|p| p.pos) {
                    Some(p) => {
                        source = reg.source();
                        rep.stops_pos_atlas += 1;
                        let moved = if feed_pos.is_none() { 0.0 } else { p.dist_m(&feed_pos) };
                        rep.stops_atlas_vs_gtfs_over_5m += (moved > 5.0) as u64;
                        rep.stops_atlas_vs_gtfs_over_50m += (moved > 50.0) as u64;
                        p
                    }
                    None => {
                        rep.stops_pos_gtfs += 1;
                        feed_pos
                    }
                };
                if !pos.is_none() && !p.is_none() && p.dist_m(&pos) > 1.0 {
                    rep.stops_precision_edge += 1;
                    (p, Precision::Edge)
                } else {
                    rep.stops_precision_edge_at_station += 1;
                    (p, Precision::EdgeAtStation)
                }
            };
            stops.push(LocalStop {
                stop: Stop {
                    gtfs_id: if registered { id.to_string() } else { format!("{prefix}{id}") },
                    sloid: if registered { id.to_string() } else { String::new() },
                    station: NONE,
                    pos: stop_pos,
                    label,
                    sectors: String::new(),
                    precision,
                    compass: point.map_or(-1, |p| p.compass),
                    access: if registered { reg.access(id) } else { QuayAccess::Unknown },
                    modes: 0,
                },
                source,
                station,
                level: row.level,
            });
            // (the place in `stops` is known once they are sorted)
            stop_of_canon[m.row as usize] = stops.len() as u32 - 1;
        }
        let mut order: Vec<u32> = (0..stops.len() as u32).collect();
        order.sort_by(|&a, &b| stops[a as usize].stop.gtfs_id.cmp(&stops[b as usize].stop.gtfs_id));
        let mut place = vec![0u32; stops.len()];
        for (new, &old) in order.iter().enumerate() {
            place[old as usize] = local.stops.len() as u32 + new as u32;
        }
        for m in &members {
            stop_of_canon[m.row as usize] = place[stop_of_canon[m.row as usize] as usize];
        }
        let mut slots: Vec<Option<LocalStop>> = stops.into_iter().map(Some).collect();
        for &old in &order {
            local.stops.push(slots[old as usize].take().expect("each once"));
        }
        let tracks = !key.is_empty() && reg.has_tracks(&key);
        local.stations.push(LocalStation { id: sid, key, country, name, pos, tracks });
    }
    for r in (0..rows.len()).filter(|&r| used[r]) {
        local.stop_of_row[r] = stop_of_canon[canon[r] as usize];
    }
    rep.atlas_boarding_points = reg.len() as u64;
    if twins > 0 {
        rep.notes.push(format!("{twins} stops are another's twin (`_G`): one stop each"));
    }
    if reg.len() > 0 {
        rep.notes.push(format!(
            "registry: {by_other_id} quays found under another area's id, {named_by_registry} labels from the registry's names ({tracks_over_code} tracks where the feed's code says otherwise)"
        ));
    }
    local
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::registry::{NoRegistry, Zhv};

    fn row(id: &str, name: &str, lat: f64, lon: f64, parent: u32, code: &str) -> StopRow {
        StopRow { id: id.into(), name: name.into(), pos: LatLon::from_deg(lat, lon), is_parent: false, parent, code: code.into(), orig: String::new(), didok: 0, level: LEVEL_NONE }
    }

    #[test]
    fn german_stops() {
        let mut rows = vec![
            row("de:04011:13927", "Bremen Hbf", 53.0834, 8.8138, NONE, ""),
            row("de:04011:13927_G", "Bremen Hbf", 53.0835, 8.8133, NONE, ""),
            row("de:04011:13927:2:7", "Bremen Hbf", 53.08335, 8.81398, NONE, ""),
            row("de:04011:13927:9:A", "Bremen Hbf", 53.0840, 8.8140, NONE, "A"),
            row("000320", "Dorf, Mitte", 53.5, 8.5, NONE, ""),
            row("8507000", "Halt", 53.6, 8.6, 6, ""),
            row("de:01001:55", "Halt (Station)", 53.6, 8.6, NONE, ""),
            row("NL:S:asn", "Assen", 53.0, 6.5, NONE, ""),
            row("de:04011:99:1:1", "Unbenutzt", 53.0, 8.0, NONE, ""),
        ];
        rows[6].is_parent = true;
        let used = [true, true, true, true, true, true, false, true, false];
        let zhv = Zhv::parse(
            "\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\"\n\
             \"S\";\"de:04011:13927\";\"\";\"Bremen Hauptbahnhof\";\"53,0833\";\"8,8139\"\n\
             \"Q\";\"de:04011:13927::7\";\"de:04011:13927:7\";\"Gleis 7\";\"53,083354\";\"8,813982\"\n"
                .as_bytes(),
        )
        .unwrap();
        let mut rep = ImportReport::default();
        let l = resolve("delfi:", &rows, &used, &zhv, &mut rep);
        let ids: Vec<&str> = l.stations.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, ["de:01001:55", "de:04011:13927", "delfi:000320", "delfi:NL:S:asn"]);
        // the twin is the stop it is the twin of
        assert_eq!(l.stop_of_row[0], l.stop_of_row[1]);
        assert_eq!(l.stop_of_row[8], NONE);
        let bremen = &l.stations[1];
        assert_eq!((bremen.name.as_str(), bremen.key.as_str(), &bremen.country), ("Bremen Hbf", "de:04011:13927", b"de"));
        assert_eq!(l.stops.iter().filter(|s| s.station == 1).count(), 3);
        let stop = |r: usize| &l.stops[l.stop_of_row[r] as usize];
        // named at the level of the station: the station's point, no platform
        assert_eq!((stop(0).stop.precision, stop(0).stop.label.as_str(), stop(0).source), (Precision::Station, "", PosSource::Feed));
        // a quay the registry has under another area: its place and its sign
        assert_eq!((stop(2).stop.precision, stop(2).stop.label.as_str(), stop(2).source), (Precision::Edge, "7", PosSource::ZhvQuay));
        assert_eq!(stop(2).stop.sloid, "de:04011:13927:2:7");
        // a quay the registry has not: the feed's place, the feed's platform
        assert_eq!((stop(3).stop.precision, stop(3).stop.label.as_str(), stop(3).source), (Precision::Edge, "A", PosSource::Feed));
        // a number: the feed's prefix, no registry id, its own station
        assert_eq!((stop(4).stop.gtfs_id.as_str(), stop(4).stop.sloid.as_str(), stop(4).stop.precision), ("delfi:000320", "", Precision::Station));
        // a number with a parent that has a key: the parent's station
        assert_eq!(l.stations[stop(5).station as usize].id, "de:01001:55");
        assert_eq!(l.stations[0].name, "Halt (Station)");
        // capitals are no registry id
        assert_eq!((stop(7).stop.gtfs_id.as_str(), l.stations[3].country), ("delfi:NL:S:asn", [0, 0]));

        let l = resolve("delfi:", &rows, &used, &NoRegistry, &mut ImportReport::default());
        let stop = |r: usize| &l.stops[l.stop_of_row[r] as usize];
        assert_eq!((stop(2).stop.precision, stop(2).stop.label.as_str(), stop(2).source), (Precision::Edge, "", PosSource::Feed));
    }
}
