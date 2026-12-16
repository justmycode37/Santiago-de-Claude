//! Stops and stations of a feed that names its stops by DHID or IFOPT id (`de:06412:10:20:1`, `at:49:1349:0:1`):
//! Germany's (DELFI), Austria's. What is decided here ([`crate::FeedKind::Ifopt`]):
//!
//! **Stations.** Such feeds give few stops a parent (DELFI: 1.7 % of the stops its trips call at), so a station is
//! the stops that share the first three fields of their id (`station_key_of`: `de:06412:10`), else a parent's key,
//! else the parent, else the stop alone. Its name and place are those of the row that is the station itself (the
//! parent, or the stop whose id is the key), else the registry's, else its stops' (the commonest name, their middle).
//!
//! **Twins.** DELFI gives the second row with an id the id `<id>_G`. For 33,000 of them the two rows are one stop
//! from two sources (same place): one stop, under the id without the suffix. For 1,900 they are two stops that two
//! regions number alike ("Lochow, Abzweig" and "Grimburg, Mühlenstraße", 456 km apart): the `_G` row is then a
//! stop of its own, under its id as delivered, and no registry id ([`twin_of`]).
//!
//! **Ids.** A registry id is kept as delivered, so that the same quay in two feeds is one stop; any other id (a
//! number, `NL:…`) gets the feed's prefix, and has no registry id (`Stop::sloid` is empty).
//!
//! **Boarding points.** A stop is a boarding point when its id names a quay (five fields), the registry has it as a
//! quay, or the feed gives it a `platform_code`. Its place is the registry's quay ([`crate::registry::Zhv`]) where
//! the registry has one, else the feed's. A stop named at the level of the station (`de:04011:13927`: 38 % of
//! DELFI's rail calls) or by a number is the station's point, with the precision that says so: no platform is made up.
//!
//! **Labels.** The track as the registry names it: the infrastructure manager's track where trains call at the quay
//! (ÖBB-Infrastruktur's "G2": [`Zhv::track`], with its sectors), else the registry's name of the quay ("Gleis 2": a
//! feed's own code for a track may be something else, "52" in Bavaria: [`track_of`]); else `platform_code`, without
//! a leading "Gl." or "Pos."; else the registry's name for the quay where that names a sign ("Steig B": [`sign_of`]).
//! A bus that stops under a track's id (ÖBB's at:43:7370:0:2 is a bus stop in the Eastern Region's set) gets no
//! track from the infrastructure manager.

use crate::import::{Stop, StopRow};
use crate::registry::{shown_name, sign_of, track_of, Zhv};
use crate::report::ImportReport;
use kante_core::*;
use rustc_hash::FxHashMap;
use std::collections::BTreeMap;

/// A registry quay is taken for a feed's stop with another id (same station, same last field) only this close.
const SAME_QUAY_M: f32 = 120.0;
/// … and for the feed's stop with its very id only this close: further off, the two are not one thing (DELFI has
/// "Friedrichshagen, Zur Fierwand" under an id the registry has 111 km away), and the feed's place is the one
/// its trips go to.
const REGISTRY_FAR_M: f32 = 2000.0;
/// A `_G` row and the row with its id without the suffix are one stop only this close.
const TWIN_M: f32 = 250.0;
/// … and stops of one station (the key their id shares) only this close.
const TWIN_STATION_M: f32 = 2000.0;

pub(crate) struct LocalStation {
    /// The id it has as a station: its key, else `<feed>:<id of the parent, or of the stop>`.
    pub id: String,
    pub key: String,
    pub country: [u8; 2],
    /// The name it is shown by: the feed's, with the town in front where it does not say it ([`crate::registry::shown_name`]).
    pub name: String,
    /// The feed's name as written, where `name` is not it; else empty.
    pub written: String,
    /// The town it is in, empty where not known.
    pub town: String,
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

/// What a `<id>_G` row is to the row `<id>`.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Twin {
    /// No `_G` row, or none with a row `<id>`: the stop its id (without the suffix) says.
    Alone,
    /// The same stop: it is that row.
    Of(u32),
    /// At the same place as a row no vehicle calls at (the station, an entrance): the stop of that id.
    AtBase,
    /// Another stop of the same station.
    Near,
    /// Another stop somewhere else, which only shares the number.
    Apart,
}

/// Classify a DELFI `<id>_G` twin relative to `<id>`.
fn twin_of(rows: &[StopRow], by_id: &FxHashMap<&str, u32>, r: usize) -> Twin {
    let id = rows[r].id.as_str();
    let Some(&b) = by_id.get(base_id(id)).filter(|_| base_id(id) != id) else { return Twin::Alone };
    let base = &rows[b as usize];
    // (a row without a place has none of its own to be apart with)
    let d = if rows[r].pos.is_none() {
        0.0
    } else if base.pos.is_none() {
        f32::INFINITY
    } else {
        rows[r].pos.dist_m(&base.pos)
    };
    if d <= TWIN_M {
        if base.is_parent || base.no_call { Twin::AtBase } else { Twin::Of(b) }
    } else if d <= TWIN_STATION_M && is_registry_id(base_id(id)) {
        Twin::Near
    } else {
        Twin::Apart
    }
}

/// The stations and boarding points of a feed with registry ids. `prefix`: what ids that are no registry id get in
/// front ("delfi:"; nothing for the first feed). `rail`: per row, a train of the feed calls there.
pub(crate) fn resolve(prefix: &str, rows: &[StopRow], used: &[bool], rail: &[bool], reg: &Zhv, rep: &mut ImportReport) -> Local {
    let by_id: FxHashMap<&str, u32> = rows.iter().enumerate().map(|(i, r)| (r.id.as_str(), i as u32)).collect();
    // the row that stands for each used row: itself, or the stop it is the twin of
    let (mut canon, mut is_canon) = (vec![NONE; rows.len()], vec![false; rows.len()]);
    let (mut twins, mut apart) = (0u64, 0u64);
    for r in (0..rows.len()).filter(|&r| used[r]) {
        // (the row it is the twin of may be a twin itself: `<id>_G_G`)
        let mut c = r as u32;
        for _ in 0..4 {
            match twin_of(rows, &by_id, c as usize) {
                Twin::Of(b) => c = b,
                _ => break,
            }
        }
        twins += (c != r as u32) as u64;
        apart += matches!(twin_of(rows, &by_id, r), Twin::Near | Twin::Apart) as u64;
        canon[r] = c;
        is_canon[c as usize] = true;
    }
    // the id a row's stop has: as delivered where the `_G` row is a stop of its own
    let stop_id = |c: usize| match twin_of(rows, &by_id, c) {
        Twin::Near | Twin::Apart => rows[c].id.as_str(),
        _ => base_id(&rows[c].id),
    };

    // ---- stations: the stops that share a key
    struct Member {
        row: u32,
        key: String,
        country: [u8; 2],
    }
    let mut groups: BTreeMap<String, Vec<Member>> = BTreeMap::new();
    for c in (0..rows.len()).filter(|&c| is_canon[c]) {
        let row = &rows[c];
        let id = stop_id(c);
        let (mut key, mut country) = match twin_of(rows, &by_id, c) {
            Twin::Apart => (String::new(), [0, 0]),
            _ => station_key_of(base_id(&row.id), 0),
        };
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
    let (mut with_town, mut town_in_front, mut by_registry_name) = (0u64, 0u64, 0u64);
    let mut registry_off = [0u64; 3];
    for (sid, members) in groups {
        let (key, country) = (members[0].key.clone(), members[0].country);
        // the row that is the station: the stop whose id is the key, else a member's parent
        let own = (!key.is_empty()).then(|| by_id.get(key.as_str()).copied()).flatten();
        let parent = members.iter().map(|m| rows[m.row as usize].parent).find(|&p| p != NONE);
        let head = own.or(parent).map(|r| &rows[r as usize]);
        let registry = (!key.is_empty()).then(|| reg.station(&key)).flatten();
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
                    Some((rn, _)) if n.is_empty() => rn.to_string(),
                    _ => n.to_string(),
                }
            }
        };
        let pos = match (head.map(|h| h.pos).filter(|p| !p.is_none()), registry.and_then(|r| r.1)) {
            (Some(p), _) | (None, Some(p)) => p,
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
        let mut stops: Vec<(u32, LocalStop)> = Vec::with_capacity(members.len());
        for m in &members {
            let row = &rows[m.row as usize];
            let id = stop_id(m.row as usize);
            // (a `_G` row that is a stop of its own is not what the registry has under the id)
            let registered = is_registry_id(id) && !matches!(twin_of(rows, &by_id, m.row as usize), Twin::Near | Twin::Apart);
            let fields = id.split(':').count();
            let feed_pos = if row.pos.is_none() { pos } else { row.pos };
            // the registry's quay: by the id, else the station's one quay that ends alike and lies where the feed
            // says the stop is
            let mut point = if registered { reg.point(id) } else { None };
            if let Some(d) = point.and_then(|p| p.0).filter(|_| !row.pos.is_none()).map(|q| q.dist_m(&row.pos)) {
                for (n, limit) in registry_off.iter_mut().zip([500.0, REGISTRY_FAR_M, 10_000.0]) {
                    *n += (d > limit) as u64;
                }
                if d > REGISTRY_FAR_M {
                    point = None;
                }
            }
            // the track: the infrastructure manager's where trains call, else the registry's name of the quay under
            // this very id
            let (track, sectors) = match reg.track(id).filter(|_| registered && rail.get(m.row as usize).copied().unwrap_or(false)) {
                Some((t, s)) => (Some(t), s),
                None => (point.and_then(|p| track_of(p.1)), ""),
            };
            if point.is_none() && registered && fields >= 5 && !key.is_empty() {
                let last = id.rsplit(':').next().unwrap_or("");
                let near: Vec<_> = reg.quays_named(&key, last).into_iter().filter(|p| p.0.is_some_and(|q| !feed_pos.is_none() && q.dist_m(&feed_pos) <= SAME_QUAY_M)).collect();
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
            } else if let Some(sign) = point.and_then(|p| sign_of(p.1)) {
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
                let p = match point.and_then(|p| p.0) {
                    Some(p) => {
                        source = reg.source;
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
            let gtfs_id = if registered { id.to_string() } else { format!("{prefix}{id}") };
            let sloid = if registered { id.to_string() } else { String::new() };
            stops.push((m.row, LocalStop {
                stop: Stop { gtfs_id, sloid, station: NONE, pos: stop_pos, label, sectors: sectors.to_string(), precision, compass: -1, access: QuayAccess::Unknown, modes: 0 },
                source,
                station,
                level: row.level,
            }));
        }
        stops.sort_by(|a, b| a.1.stop.gtfs_id.cmp(&b.1.stop.gtfs_id));
        for (r, ls) in stops {
            stop_of_canon[r as usize] = local.stops.len() as u32;
            local.stops.push(ls);
        }
        let tracks = !key.is_empty() && reg.has_tracks(&key);
        let town = if key.is_empty() { "" } else { reg.town(&key).unwrap_or("") }.to_string();
        with_town += !town.is_empty() as u64;
        let registered = registry.map(|r| r.0).filter(|_| reg.names_say_place);
        let (name, written) = match shown_name(&name, &town, pos, reg, registered) {
            Some(shown) => {
                town_in_front += 1;
                by_registry_name += registered.is_some_and(|r| r.trim() == shown) as u64;
                (shown, name)
            }
            None => (name, String::new()),
        };
        local.stations.push(LocalStation { id: sid, key, country, name, written, town, pos, tracks });
    }
    for r in (0..rows.len()).filter(|&r| used[r]) {
        local.stop_of_row[r] = stop_of_canon[canon[r] as usize];
    }
    rep.atlas_boarding_points = reg.len() as u64;
    if twins > 0 {
        rep.notes.push(format!("{twins} stops are another's twin (`_G`): one stop each"));
    }
    if apart > 0 {
        rep.notes.push(format!("{apart} `_G` stops share only the number with the stop of their id: stops of their own"));
    }
    if with_town > 0 {
        let how = if by_registry_name > 0 { format!(" ({by_registry_name} of them by the registry's name of the station, which says it)") } else { String::new() };
        rep.notes.push(format!("{with_town} stations have a town; {town_in_front} names do not say it and are shown with it in front{how}"));
    }
    if reg.len() > 0 {
        rep.notes.push(format!("registry: {by_other_id} quays found under another area's id, {named_by_registry} labels from the registry's names ({tracks_over_code} tracks where the feed's code says otherwise)"));
        rep.notes.push(format!("registry: {} quays more than 500 m from the feed's stop of the same id, {} more than 2 km (not taken: the feed's place stays), {} more than 10 km", registry_off[0], registry_off[1], registry_off[2]));
    }
    local
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(id: &str, name: &str, lat: f64, lon: f64, parent: u32, code: &str) -> StopRow {
        StopRow { id: id.into(), name: name.into(), pos: LatLon::from_deg(lat, lon), is_parent: false, no_call: false, parent, code: code.into(), orig: String::new(), didok: 0, level: LEVEL_NONE }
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
            b"\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\
             \"S\";\"de:04011:13927\";\"\";\"Bremen Hauptbahnhof\";\"53,0833\";\"8,8139\";\"04011000\";\"Bremen\"\n\
             \"S\";\"de:01001:55\";\"\";\"Halt\";\"53,6\";\"8,6\";\"01001000\";\"Flensburg, Stadt\"\n\
             \"Q\";\"de:04011:13927::7\";\"de:04011:13927:7\";\"Gleis 7\";\"53,083354\";\"8,813982\";\"\";\"\"\n",
        ).unwrap();
        let l = resolve("delfi:", &rows, &used, &[], &zhv, &mut ImportReport::default());
        assert_eq!(l.stations.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["de:01001:55", "de:04011:13927", "delfi:000320", "delfi:NL:S:asn"]);
        // the twin is the stop it is the twin of
        assert_eq!(l.stop_of_row[0], l.stop_of_row[1]);
        // … but not when it is somewhere else and only has the number: a stop and a station of its own, under its
        // id as delivered; and of the same station but no registry id when it is another stop near by
        let mut more = rows.clone();
        more.extend([
            row("000320_G", "Stadt, Markt", 50.0, 11.0, NONE, ""),
            row("de:04011:13927:9:A_G", "Bremen Hbf (Nord)", 53.0890, 8.8140, NONE, ""),
            row("de:04011:13927:2:7_G", "Anderswo", 51.0, 9.0, NONE, ""),
        ]);
        let mut used_more = used.to_vec();
        used_more.extend([true, true, true]);
        let m = resolve("delfi:", &more, &used_more, &[], &zhv, &mut ImportReport::default());
        let at = |r: usize| (
            m.stops[m.stop_of_row[r] as usize].stop.gtfs_id.as_str(),
            m.stops[m.stop_of_row[r] as usize].stop.sloid.as_str(),
            m.stations[m.stops[m.stop_of_row[r] as usize].station as usize].id.as_str(),
        );
        assert_eq!((at(4), at(9)), (("delfi:000320", "", "delfi:000320"), ("delfi:000320_G", "", "delfi:000320_G")));
        assert_eq!(at(10), ("delfi:de:04011:13927:9:A_G", "", "de:04011:13927"));
        assert_eq!(at(11), ("delfi:de:04011:13927:2:7_G", "", "delfi:de:04011:13927:2:7_G"));
        assert_eq!((at(2).0, at(2).2), ("de:04011:13927:2:7", "de:04011:13927"));
        assert!(m.stops[m.stop_of_row[11] as usize].stop.pos.dist_m(&LatLon::from_deg(51.0, 9.0)) < 1.0);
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
        // the town in front of a name that does not say it; and none where there is no registry to say the town
        assert_eq!((l.stations[0].name.as_str(), l.stations[0].written.as_str(), l.stations[0].town.as_str()), ("Flensburg Halt (Station)", "Halt (Station)", "Flensburg"));
        assert_eq!((bremen.written.as_str(), bremen.town.as_str(), l.stations[2].town.as_str()), ("", "Bremen", ""));
        // capitals are no registry id
        assert_eq!((stop(7).stop.gtfs_id.as_str(), l.stations[3].country), ("delfi:NL:S:asn", [0, 0]));
        let l = resolve("delfi:", &rows, &used, &[], &Zhv::default(), &mut ImportReport::default());
        assert_eq!((l.stations[0].name.as_str(), l.stations[0].town.as_str()), ("Halt (Station)", ""));
        let s2 = &l.stops[l.stop_of_row[2] as usize];
        assert_eq!((s2.stop.precision, s2.stop.label.as_str(), s2.source), (Precision::Edge, "", PosSource::Feed));
    }

    /// The infrastructure manager's track is the label where trains call, over the feed's code; not where only
    /// buses stop under the track's id; with its sectors.
    #[test]
    fn infrastructure_tracks() {
        let rows = vec![
            row("at:43:3004:0:1", "Absdorf-Hippersdorf", 48.40, 15.97, NONE, "g1"),
            row("at:43:3004:0:5", "Absdorf-Hippersdorf", 48.40, 15.97, NONE, "A"),
            row("at:43:3004:0:6", "Absdorf-Hippersdorf", 48.40, 15.97, NONE, "3"),
            row("at:46:1:0:1", "Graz Hbf", 47.07, 15.42, NONE, ""),
        ];
        let mut infra = crate::infra::Infra::default();
        for (id, t, s) in [("at:43:3004:0:1", "1", ""), ("at:43:3004:0:5", "2", ""), ("at:46:1:0:1", "1", "B-E")] {
            infra.tracks.insert(id.into(), (t.into(), s.into()));
        }
        let mut reg = Zhv::default();
        reg.add_tracks(&infra);
        let l = resolve("", &rows, &[true; 4], &[true, false, true, true], &reg, &mut ImportReport::default());
        let stop = |r: usize| &l.stops[l.stop_of_row[r] as usize].stop;
        assert_eq!([0, 1, 2, 3].map(|r| (stop(r).label.as_str(), stop(r).sectors.as_str())), [("1", ""), ("A", ""), ("3", ""), ("1", "B-E")]);
        assert!(l.stations.iter().all(|s| s.tracks));
    }
}
