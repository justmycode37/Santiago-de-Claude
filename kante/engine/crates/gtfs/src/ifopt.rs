//! Stops and stations of DHID/IFOPT feeds ([`crate::FeedKind::Ifopt`]: DELFI, Austria):
//! - Stations group by 3-field registry key (`station_key_of`), else parent key/id, else stop; names/positions prefer station row, then registry, then stop mode/centroid.
//! - DELFI `<id>_G` twins merge within [`TWIN_M`], share station within [`TWIN_STATION_M`], else become independent prefixed stops without registry id ([`twin_of`]).
//! - Boarding points (5-field quay, registry match, or `platform_code`) take registry position (within [`REGISTRY_FAR_M`] / [`SAME_QUAY_M`]) and label priority: registry track > `platform_code` > registry sign.

use crate::import::{Stop, StopRow};
use crate::registry::{shown_name, sign_of, track_of, Zhv};
use crate::report::ImportReport;
use kante_core::*;
use rustc_hash::FxHashMap;
use std::collections::BTreeMap;

/// Distance thresholds (m): alternate-area quay match, max feed-vs-registry discrepancy, `_G` same-stop and same-station.
const SAME_QUAY_M: f32 = 120.0;
const REGISTRY_FAR_M: f32 = 2000.0;
const TWIN_M: f32 = 250.0;
const TWIN_STATION_M: f32 = 2000.0;

pub(crate) struct LocalStation {
    pub id: String, pub key: String, pub country: [u8; 2],
    /// Display name (possibly town-prefixed), feed-written name when different, town name, position, and rail-tracks flag.
    pub name: String, pub written: String, pub town: String, pub pos: LatLon, pub tracks: bool,
}
pub(crate) struct LocalStop { pub stop: Stop, pub source: PosSource, pub station: u32, pub level: i8 }
/// Resolved stations (sorted by id), stops (station-grouped, sorted by id), and `stop_of_row` (`NONE` if unused).
pub(crate) struct Local { pub stations: Vec<LocalStation>, pub stops: Vec<LocalStop>, pub stop_of_row: Vec<u32> }

/// True for lowercase 2-letter country registry ids (`de:…`, `at:…`, `ch:…`).
pub(crate) fn is_registry_id(id: &str) -> bool {
    let b = id.as_bytes();
    b.len() > 3 && b[2] == b':' && b[0].is_ascii_lowercase() && b[1].is_ascii_lowercase()
}
fn base_id(id: &str) -> &str { id.strip_suffix("_G").unwrap_or(id) }

/// Classification of a DELFI `<id>_G` twin relative to `<id>` (no twin / same stop / at non-call base / same station / unrelated).
#[derive(Clone, Copy, PartialEq, Debug)]
enum Twin { Alone, Of(u32), AtBase, Near, Apart }

fn twin_of(rows: &[StopRow], by_id: &FxHashMap<&str, u32>, r: usize) -> Twin {
    let id = rows[r].id.as_str();
    let Some(&b) = by_id.get(base_id(id)).filter(|_| base_id(id) != id) else { return Twin::Alone };
    let base = &rows[b as usize];
    let d = if rows[r].pos.is_none() { 0.0 } else if base.pos.is_none() { f32::INFINITY } else { rows[r].pos.dist_m(&base.pos) };
    if d <= TWIN_M { if base.is_parent || base.no_call { Twin::AtBase } else { Twin::Of(b) } }
    else if d <= TWIN_STATION_M && is_registry_id(base_id(id)) { Twin::Near }
    else { Twin::Apart }
}

/// Resolves a DHID/IFOPT feed's stations and stops against `reg` (`prefix`: e.g. `"delfi:"` for non-registry ids).
pub(crate) fn resolve(prefix: &str, rows: &[StopRow], used: &[bool], reg: &Zhv, rep: &mut ImportReport) -> Local {
    let by_id: FxHashMap<&str, u32> = rows.iter().enumerate().map(|(i, r)| (r.id.as_str(), i as u32)).collect();
    let twin: Vec<Twin> = (0..rows.len()).map(|r| twin_of(rows, &by_id, r)).collect();
    let (mut canon, mut is_canon, mut twins, mut apart) = (vec![NONE; rows.len()], vec![false; rows.len()], 0u64, 0u64);
    for r in (0..rows.len()).filter(|&r| used[r]) {
        let mut c = r as u32;
        for _ in 0..4 { if let Twin::Of(b) = twin[c as usize] { c = b; } else { break; } }
        twins += (c != r as u32) as u64;
        apart += matches!(twin[r], Twin::Near | Twin::Apart) as u64;
        (canon[r], is_canon[c as usize]) = (c, true);
    }
    let stop_id = |c: usize| if matches!(twin[c], Twin::Near | Twin::Apart) { rows[c].id.as_str() } else { base_id(&rows[c].id) };

    let mut groups: BTreeMap<String, (String, [u8; 2], Vec<u32>)> = BTreeMap::new();
    for c in (0..rows.len()).filter(|&c| is_canon[c]) {
        let (row, id) = (&rows[c], stop_id(c));
        let (mut key, mut country) = if twin[c] == Twin::Apart { (String::new(), [0, 0]) } else { station_key_of(base_id(&row.id), 0) };
        if key.is_empty() && row.parent != NONE { (key, country) = station_key_of(&rows[row.parent as usize].id, 0); }
        let sid = if !key.is_empty() { key.clone() } else if row.parent != NONE { format!("{prefix}{}", rows[row.parent as usize].id) } else { format!("{prefix}{id}") };
        groups.entry(sid).or_insert_with(|| (key, country, Vec::new())).2.push(c as u32);
    }

    let mut local = Local { stations: Vec::with_capacity(groups.len()), stops: Vec::new(), stop_of_row: vec![NONE; rows.len()] };
    let (mut stop_of_canon, mut registry_off) = (vec![NONE; rows.len()], [0u64; 3]);
    let (mut by_other_id, mut named_by_registry, mut tracks_over_code, mut with_town, mut town_in_front, mut by_registry_name) = (0u64, 0u64, 0u64, 0u64, 0u64, 0u64);
    for (sid, (key, country, members)) in groups {
        let head = (!key.is_empty()).then(|| by_id.get(key.as_str()).copied()).flatten()
            .or_else(|| members.iter().map(|&r| rows[r as usize].parent).find(|&p| p != NONE))
            .map(|r| &rows[r as usize]);
        let registry = (!key.is_empty()).then(|| reg.station(&key)).flatten();
        let name = match head {
            Some(h) if !h.name.is_empty() => h.name.clone(),
            _ => {
                // Most common stop name (tie-broken by file order), falling back to registry name.
                let mut count: Vec<(&str, u32)> = Vec::new();
                for &r in &members {
                    let n = rows[r as usize].name.as_str();
                    match count.iter_mut().find(|c| c.0 == n) { Some(c) => c.1 += 1, None => count.push((n, 1)) }
                }
                let best = count.iter().map(|c| c.1).max().unwrap_or(0);
                let n = count.iter().find(|c| c.1 == best).map_or("", |c| c.0);
                if n.is_empty() { registry.map_or("", |r| r.0) } else { n }.to_string()
            }
        };
        let pos = head.map(|h| h.pos).filter(|p| !p.is_none()).or_else(|| registry.and_then(|r| r.1)).unwrap_or_else(|| {
            let (lat, lon, n) = members.iter().map(|&r| rows[r as usize].pos).filter(|p| !p.is_none())
                .fold((0f64, 0f64, 0f64), |(la, lo, n), p| (la + p.lat_deg(), lo + p.lon_deg(), n + 1.0));
            if n > 0.0 { LatLon::from_deg(lat / n, lon / n) } else { LatLon::NONE }
        });

        let (station, mut stops) = (local.stations.len() as u32, Vec::<(u32, LocalStop)>::with_capacity(members.len()));
        for &mr in &members {
            let (row, id) = (&rows[mr as usize], stop_id(mr as usize));
            let (registered, fields, feed_pos) = (is_registry_id(id) && !matches!(twin[mr as usize], Twin::Near | Twin::Apart), id.split(':').count(), if row.pos.is_none() { pos } else { row.pos });
            let mut point = registered.then(|| reg.point(id)).flatten();
            if let Some(d) = point.and_then(|p| p.0).filter(|_| !row.pos.is_none()).map(|q| q.dist_m(&row.pos)) {
                for (n, limit) in registry_off.iter_mut().zip([500.0, REGISTRY_FAR_M, 10_000.0]) { *n += (d > limit) as u64; }
                if d > REGISTRY_FAR_M { point = None; }
            }
            let track = point.and_then(|p| track_of(p.1));
            if point.is_none() && registered && fields >= 5 && !key.is_empty() {
                let near: Vec<_> = reg.quays_named(&key, id.rsplit(':').next().unwrap_or("")).into_iter()
                    .filter(|p| p.0.is_some_and(|q| !feed_pos.is_none() && q.dist_m(&feed_pos) <= SAME_QUAY_M)).collect();
                if near.len() == 1 { point = Some(near[0]); by_other_id += 1; }
            }
            let code = sign_of(&row.code).unwrap_or(row.code.as_str());
            let label = if let Some(track) = track {
                named_by_registry += 1;
                tracks_over_code += (!code.is_empty() && code.trim_start_matches('0') != track.trim_start_matches('0')) as u64;
                track.into()
            } else if !row.code.is_empty() { rep.stops_label_gtfs += 1; code.into() }
            else if let Some(sign) = point.and_then(|p| sign_of(p.1)) { named_by_registry += 1; sign.into() }
            else { String::new() };
            let is_edge = !row.is_parent && (point.is_some() || (registered && fields >= 5) || !row.code.is_empty());
            let mut source = PosSource::Feed;
            let (stop_pos, precision) = if !is_edge {
                rep.stops_precision_station += 1; rep.stops_pos_gtfs += 1;
                (feed_pos, Precision::Station)
            } else {
                let p = match point.and_then(|p| p.0) {
                    Some(p) => {
                        source = reg.source; rep.stops_pos_atlas += 1;
                        let moved = if feed_pos.is_none() { 0.0 } else { p.dist_m(&feed_pos) };
                        rep.stops_atlas_vs_gtfs_over_5m += (moved > 5.0) as u64;
                        rep.stops_atlas_vs_gtfs_over_50m += (moved > 50.0) as u64;
                        p
                    }
                    None => { rep.stops_pos_gtfs += 1; feed_pos }
                };
                if !pos.is_none() && !p.is_none() && p.dist_m(&pos) > 1.0 { rep.stops_precision_edge += 1; (p, Precision::Edge) }
                else { rep.stops_precision_edge_at_station += 1; (p, Precision::EdgeAtStation) }
            };
            let (gtfs_id, sloid) = if registered { (id.into(), id.into()) } else { (format!("{prefix}{id}"), String::new()) };
            stops.push((mr, LocalStop {
                stop: Stop { gtfs_id, sloid, station: NONE, pos: stop_pos, label, sectors: String::new(), precision, compass: -1, access: QuayAccess::Unknown, modes: 0 },
                source, station, level: row.level,
            }));
        }
        stops.sort_by(|a, b| a.1.stop.gtfs_id.cmp(&b.1.stop.gtfs_id));
        for (r, ls) in stops { stop_of_canon[r as usize] = local.stops.len() as u32; local.stops.push(ls); }
        let (tracks, town) = (!key.is_empty() && reg.has_tracks(&key), if key.is_empty() { "" } else { reg.town(&key).unwrap_or("") }.to_string());
        with_town += !town.is_empty() as u64;
        let registered = registry.map(|r| r.0).filter(|_| reg.names_say_place);
        let (name, written) = match shown_name(&name, &town, pos, reg, registered) {
            Some(shown) => { town_in_front += 1; by_registry_name += registered.is_some_and(|r| r.trim() == shown) as u64; (shown, name) }
            None => (name, String::new()),
        };
        local.stations.push(LocalStation { id: sid, key, country, name, written, town, pos, tracks });
    }
    for r in (0..rows.len()).filter(|&r| used[r]) { local.stop_of_row[r] = stop_of_canon[canon[r] as usize]; }
    rep.atlas_boarding_points = reg.len() as u64;
    if twins > 0 { rep.notes.push(format!("{twins} stops are another's twin (`_G`): one stop each")); }
    if apart > 0 { rep.notes.push(format!("{apart} `_G` stops share only the number with the stop of their id: stops of their own")); }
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
        let mut rows: Vec<StopRow> = [
            ("de:04011:13927", "Bremen Hbf", 53.0834, 8.8138, NONE, ""), ("de:04011:13927_G", "Bremen Hbf", 53.0835, 8.8133, NONE, ""),
            ("de:04011:13927:2:7", "Bremen Hbf", 53.08335, 8.81398, NONE, ""), ("de:04011:13927:9:A", "Bremen Hbf", 53.0840, 8.8140, NONE, "A"),
            ("000320", "Dorf, Mitte", 53.5, 8.5, NONE, ""), ("8507000", "Halt", 53.6, 8.6, 6, ""),
            ("de:01001:55", "Halt (Station)", 53.6, 8.6, NONE, ""), ("NL:S:asn", "Assen", 53.0, 6.5, NONE, ""), ("de:04011:99:1:1", "Unbenutzt", 53.0, 8.0, NONE, ""),
        ].into_iter().map(|(id, n, la, lo, p, c)| row(id, n, la, lo, p, c)).collect();
        rows[6].is_parent = true;
        let used = [true, true, true, true, true, true, false, true, false];
        let zhv = Zhv::parse(b"\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\
             \"S\";\"de:04011:13927\";\"\";\"Bremen Hauptbahnhof\";\"53,0833\";\"8,8139\";\"04011000\";\"Bremen\"\n\
             \"S\";\"de:01001:55\";\"\";\"Halt\";\"53,6\";\"8,6\";\"01001000\";\"Flensburg, Stadt\"\n\
             \"Q\";\"de:04011:13927::7\";\"de:04011:13927:7\";\"Gleis 7\";\"53,083354\";\"8,813982\";\"\";\"\"\n").unwrap();
        let l = resolve("delfi:", &rows, &used, &zhv, &mut ImportReport::default());
        assert_eq!(l.stations.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["de:01001:55", "de:04011:13927", "delfi:000320", "delfi:NL:S:asn"]);
        assert_eq!((l.stop_of_row[0], l.stop_of_row[8]), (l.stop_of_row[1], NONE));
        // Far/near `_G` twins stay separate; far twin gets its own station.
        let (mut more, mut used_more) = (rows.clone(), used.to_vec());
        more.extend([row("000320_G", "Stadt, Markt", 50.0, 11.0, NONE, ""), row("de:04011:13927:9:A_G", "Bremen Hbf (Nord)", 53.0890, 8.8140, NONE, ""), row("de:04011:13927:2:7_G", "Anderswo", 51.0, 9.0, NONE, "")]);
        used_more.extend([true, true, true]);
        let m = resolve("delfi:", &more, &used_more, &zhv, &mut ImportReport::default());
        let at = |r: usize| { let s = &m.stops[m.stop_of_row[r] as usize]; (s.stop.gtfs_id.as_str(), s.stop.sloid.as_str(), m.stations[s.station as usize].id.as_str()) };
        assert_eq!((at(4), at(9)), (("delfi:000320", "", "delfi:000320"), ("delfi:000320_G", "", "delfi:000320_G")));
        assert_eq!((at(10), at(11)), (("delfi:de:04011:13927:9:A_G", "", "de:04011:13927"), ("delfi:de:04011:13927:2:7_G", "", "delfi:de:04011:13927:2:7_G")));
        assert_eq!((at(2).0, at(2).2), ("de:04011:13927:2:7", "de:04011:13927"));
        assert!(m.stops[m.stop_of_row[11] as usize].stop.pos.dist_m(&LatLon::from_deg(51.0, 9.0)) < 1.0);
        let (bremen, stop) = (&l.stations[1], |r: usize| &l.stops[l.stop_of_row[r] as usize]);
        assert_eq!((bremen.name.as_str(), bremen.key.as_str(), &bremen.country, l.stops.iter().filter(|s| s.station == 1).count()), ("Bremen Hbf", "de:04011:13927", b"de", 3));
        assert_eq!((stop(0).stop.precision, stop(0).stop.label.as_str(), stop(0).source), (Precision::Station, "", PosSource::Feed));
        assert_eq!((stop(2).stop.precision, stop(2).stop.label.as_str(), stop(2).source, stop(2).stop.sloid.as_str()), (Precision::Edge, "7", PosSource::ZhvQuay, "de:04011:13927:2:7"));
        assert_eq!((stop(3).stop.precision, stop(3).stop.label.as_str(), stop(3).source), (Precision::Edge, "A", PosSource::Feed));
        assert_eq!((stop(4).stop.gtfs_id.as_str(), stop(4).stop.sloid.as_str(), stop(4).stop.precision, l.stations[stop(5).station as usize].id.as_str()), ("delfi:000320", "", Precision::Station, "de:01001:55"));
        assert_eq!((l.stations[0].name.as_str(), l.stations[0].written.as_str(), l.stations[0].town.as_str()), ("Flensburg Halt (Station)", "Halt (Station)", "Flensburg"));
        assert_eq!((bremen.written.as_str(), bremen.town.as_str(), l.stations[2].town.as_str(), stop(7).stop.gtfs_id.as_str(), l.stations[3].country), ("", "Bremen", "", "delfi:NL:S:asn", [0, 0]));
        let l = resolve("delfi:", &rows, &used, &Zhv::default(), &mut ImportReport::default());
        let s2 = &l.stops[l.stop_of_row[2] as usize];
        assert_eq!((l.stations[0].name.as_str(), l.stations[0].town.as_str(), s2.stop.precision, s2.stop.label.as_str(), s2.source), ("Halt (Station)", "", Precision::Edge, "", PosSource::Feed));
    }
}
