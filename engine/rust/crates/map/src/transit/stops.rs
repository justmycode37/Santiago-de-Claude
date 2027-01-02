//! A PLF2 directory is shared by the map, departure boards and nearby search.
//! Keep the file order of edges. It is the identity used by the board.
use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use flate2::read::GzDecoder;
use kante_rules::vehicles::Halts;
use std::collections::HashMap;
use std::io::Read;

pub(super) struct Station {
    pub(super) id: String,
    pub(super) name: String,
    rank: usize,
    min: f64,
    rail: bool,
    /// What its edges are called.
    noun: Noun,
    at: Point,
    low: DVec2,
    high: DVec2,
    pub(super) edges: Vec<(Point, String)>,
}

/// Of a platform: its station, its name, and each of its sectors with its place.
type Sectors = (String, String, Vec<(String, f64, f64)>);
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Header {
    sizes: [usize; 8],
    refs: Vec<String>,
    /// By the place of a platform ("lon,lat" in 1e-5 degrees, as all places here): its station, its name and its sectors.
    #[serde(default)]
    sectors: HashMap<String, Sectors>,
    /// …where the trams of each line halt there.
    #[serde(default)]
    tram_marks: HashMap<String, HashMap<String, [f64; 2]>>,
}
impl Header {
    fn halts(self) -> Halts {
        let spot = |key: &str| {
            let (lon, lat) = key.split_once(',')?;
            Some([lon.parse().ok()?, lat.parse().ok()?])
        };
        let place = |x: f64, y: f64| [y / 1e5, x / 1e5];
        let sectors = self.sectors.into_iter().filter_map(|(key, (_, _, all))| {
            Some((spot(&key)?, all.into_iter().map(|(name, x, y)| (name, place(x, y))).collect()))
        });
        let marks = self.tram_marks.into_iter().filter_map(|(key, lines)| {
            Some((spot(&key)?, lines.into_iter().map(|(line, [x, y])| (line, place(x, y))).collect()))
        });
        Halts { marks: marks.collect(), sectors: sectors.collect() }
    }
}

fn number(bytes: &mut &[u8]) -> Option<u32> {
    let mut n = 0;
    for shift in (0..32).step_by(7) {
        let (&b, rest) = bytes.split_first()?;
        *bytes = rest;
        if shift == 28 && b > 15 {
            return None;
        }
        n |= u32::from(b & 127) << shift;
        if b < 128 {
            return Some(n);
        }
    }
    None
}

pub(super) fn read(encoded: &str) -> Option<(Vec<Station>, Halts)> {
    const MAX: usize = 16 * 1024 * 1024;
    if encoded.len() > MAX {
        return None;
    }
    let gz = STANDARD.decode(encoded).ok()?;
    let mut raw = vec![];
    GzDecoder::new(gz.as_slice()).take((MAX + 1) as u64).read_to_end(&mut raw).ok()?;
    if raw.len() > MAX || raw.get(..4)? != b"PLF2" {
        return None;
    }
    let size = u32::from_le_bytes(raw.get(4..8)?.try_into().ok()?) as usize;
    let (header, mut tail) = raw[8..].split_at_checked(size)?;
    let h: Header = serde_json::from_slice(header).ok()?;
    let mut cols = [&[][..]; 8];
    for (col, len) in cols.iter_mut().zip(h.sizes) {
        (*col, tail) = tail.split_at_checked(len)?;
    }
    let [names, mut ids, modes, mut counts, mut xy, mut refs, mut bearings, recorded] = cols;
    if !tail.is_empty() || modes.len() > 200_000 || refs.len() != recorded.len() || refs.len() > 500_000 {
        return None;
    }
    let mut names = std::str::from_utf8(names).ok()?.split('\n');
    let mut uic = 0u32;
    let mut origin = [0i32; 2];
    let mut stations = Vec::with_capacity(modes.len());
    for &mode in modes {
        uic = uic.checked_add(number(&mut ids)?)?;
        let n = number(&mut counts)? as usize;
        if n == 0 || n > refs.len() || mode > 4 {
            return None;
        }
        let mut edges = Vec::with_capacity(n);
        let mut pos = origin;
        let mut middle = DVec2::ZERO;
        let (mut low, mut high) = (DVec2::ONE, DVec2::ZERO);
        for j in 0..n {
            for c in &mut pos {
                let d = number(&mut xy)?;
                *c = c.checked_add((d >> 1) as i32 ^ -((d & 1) as i32))?;
            }
            if j == 0 {
                origin = pos;
            }
            let at = pos.map(|c| f64::from(c) / 1e5);
            if !valid(at) {
                return None;
            }
            middle += DVec2::from(at);
            let p = world(at);
            low = low.min(p);
            high = high.max(p);
            let (&index, rest) = refs.split_first()?;
            refs = rest;
            number(&mut bearings)?;
            edges.push((at, h.refs.get(usize::from(index))?.clone()));
        }
        let (group, min) = match mode {
            0 => (
                0,
                match n {
                    10.. => 9.,
                    6.. => 10.,
                    3.. => 11.,
                    _ => 12.,
                },
            ),
            3 | 4 => (1, 13.),
            _ => (2, 14.),
        };
        stations.push(Station {
            id: uic.to_string(),
            name: names.next()?.into(),
            rank: group * 1000 + 999 - n.min(999),
            min,
            rail: mode == 0,
            noun: [Noun::Platform, Noun::Bay, Noun::Bay, Noun::Pier, Noun::Platform][usize::from(mode)],
            at: (middle / n as f64).to_array(),
            low,
            high,
            edges,
        });
    }
    if names.next().is_some() || [ids, counts, xy, refs, bearings].iter().any(|c| !c.is_empty()) {
        return None;
    }
    stations.sort_by_key(|s| s.rank);
    Some((stations, h.halts()))
}

pub(super) fn show<'a>(
    v: &View<'_>,
    stations: &'a [Station],
    (filter, of_others): (&Stops, &[String]),
    words: &Words,
    route: bool,
    scene: &mut Scene<'a>,
) {
    let zoom = v.zoom + 0.01;
    let edges = zoom >= 17.;
    let all = !route && filter.mode != "edges";
    if zoom < 9. || filter.mode == "none" || (!edges && !all && filter.platform.is_empty()) {
        return;
    }
    let mut taken: Vec<(DVec2, f64)> = vec![];
    let mut shown = 0;
    for station in stations {
        if zoom < station.min {
            break;
        }
        if station.high.cmplt(v.low).any() || station.low.cmpgt(v.high).any() {
            continue;
        }
        let open = station.id == filter.open;
        let highlight = open && !filter.platform.is_empty();
        if filter.hidden.contains(&station.id) || of_others.contains(&station.id) {
            continue;
        }
        let named = station.rail || zoom >= 15.5;
        let room: f64 = match (station.rail, zoom < 13., named) {
            (true, true, _) => 44.,
            (true, _, _) => 26.,
            (_, _, true) => 24.,
            _ => 14.,
        };
        let center = v.see(world(station.at));
        let free = center.is_some_and(|p| open || taken.iter().all(|&(q, r)| p.distance(q) >= room.min(r)));
        let mut sign = free && all;
        let size = if station.rail { 13. } else { 11. };
        let before = scene.marks.len();
        if edges || highlight {
            let mut closest = None;
            let mut distance = f64::INFINITY;
            for (j, (at, label)) in station.edges.iter().enumerate() {
                let selected = highlight && filter.platform == *label;
                if !edges && !selected {
                    continue;
                }
                let Some(p) = v.point(*at) else { continue };
                if center.is_some_and(|q| p.distance(q) <= 26.) {
                    sign = false
                }
                let mut hit = Hit::new("stop", &station.id, *at, &station.name);
                hit.edge = Some(j);
                hit.platform = label.clone();
                if !label.is_empty() {
                    hit.spoken =
                        format!("{}, {}", station.name, format!("{} {label}", words.noun(station.noun)).trim());
                }
                let mut m = Mark::new(p, Icon::Edge(label), if selected { 2 } else { 6 });
                m.hit = Some(hit);
                m.selected = selected;
                let d = metres(*at, station.at);
                if d < distance {
                    distance = d;
                    closest = Some(scene.marks.len());
                }
                scene.marks.push(m);
            }
            if let Some(i) = closest.filter(|_| !sign && all && named) {
                scene.marks[i].label(&station.name, size);
                scene.marks[i].rail = station.rail;
            }
        }
        if let Some(p) = center.filter(|_| sign) {
            taken.push((p, room));
            let mut m = Mark::new(p, Icon::Stop(station.rail, named), if open { 2 } else { 7 });
            m.selected = open;
            m.rail = station.rail;
            m.hit = Some(Hit::new("stop", &station.id, station.at, &station.name));
            if named {
                m.label(&station.name, size);
            }
            scene.marks.push(m);
        }
        if before < scene.marks.len() {
            shown += 1;
        }
        if shown >= 140 {
            break;
        }
    }
}
