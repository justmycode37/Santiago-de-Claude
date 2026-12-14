//! Which OpenStreetMap building each of some points (register addresses) lies in, and that building's address: a check
//! of a register's positions against the map, independent of the register.
//! `cargo run --release -p kante-link --example landmark_osm -- EXTRACT.osm.pbf POINTS.tsv`
//! (POINTS.tsv: label, lat, lon, street, number a line). Four passes over the extract: the nodes near the points; the
//! ways using them and the building relations; the relations' other member ways; the nodes of all those ways. A
//! building relation (a multipolygon, as town halls with courtyards are mapped) counts by the even-odd rule over all
//! its member ways, so its rings need not be assembled.
use anyhow::{Context, Result};
use kante_core::geo::LatLon;
use osmpbf::{BlobDecode, BlobReader, Element, RelMemberType};
use rayon::prelude::*;
use std::collections::{HashMap, HashSet};

fn blocks<T: Send>(pbf: &str, f: impl Fn(Element) -> Option<T> + Sync + Send) -> Result<Vec<T>> {
    let reader = BlobReader::from_path(pbf).with_context(|| format!("open {pbf}"))?;
    Ok(reader
        .par_bridge()
        .filter_map(|blob| match blob.ok()?.decode().ok()? {
            BlobDecode::OsmData(b) => Some(b.elements().filter_map(&f).collect::<Vec<T>>()),
            _ => None,
        })
        .flatten()
        .collect())
}

/// A building: its ways (node lists) and address and name.
struct Building {
    ways: Vec<i64>,
    street: String,
    number: String,
    name: String,
}

fn main() -> Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let pts: Vec<(String, LatLon, String, String)> = std::fs::read_to_string(&a[2])?
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| {
            let v: Vec<&str> = l.split('\t').collect();
            (v[0].to_string(), LatLon::from_deg(v[1].parse().unwrap(), v[2].parse().unwrap()), v[3].to_string(), v[4].to_string())
        })
        .collect();
    // within about 150 m
    let near = |lat: f64, lon: f64| pts.iter().any(|p| (p.1.lat_deg() - lat).abs() < 0.0014 && (p.1.lon_deg() - lon).abs() < 0.0022);
    let t = std::time::Instant::now();
    let close: HashSet<i64> = blocks(&a[1], |e| match e {
        Element::DenseNode(n) if near(n.lat(), n.lon()) => Some(n.id()),
        Element::Node(n) if near(n.lat(), n.lon()) => Some(n.id()),
        _ => None,
    })?
    .into_iter()
    .collect();
    let tag = |tags: &HashMap<&str, &str>, k: &str| tags.get(k).unwrap_or(&"").to_string();
    enum Found {
        Way(i64, Vec<i64>, Option<(String, String, String)>),
        Rel(Vec<i64>, (String, String, String)),
    }
    let found = blocks(&a[1], |e| match e {
        Element::Way(w) => {
            let refs: Vec<i64> = w.refs().collect();
            if !refs.iter().any(|r| close.contains(r)) {
                return None;
            }
            let tags: HashMap<&str, &str> = w.tags().collect();
            let b = tags.contains_key("building").then(|| (tag(&tags, "addr:street"), tag(&tags, "addr:housenumber"), tag(&tags, "name")));
            Some(Found::Way(w.id(), refs, b))
        }
        Element::Relation(r) => {
            let tags: HashMap<&str, &str> = r.tags().collect();
            if !tags.contains_key("building") {
                return None;
            }
            let ways: Vec<i64> = r.members().filter(|m| m.member_type == RelMemberType::Way).map(|m| m.member_id).collect();
            Some(Found::Rel(ways, (tag(&tags, "addr:street"), tag(&tags, "addr:housenumber"), tag(&tags, "name"))))
        }
        _ => None,
    })?;
    let mut way_nodes: HashMap<i64, Vec<i64>> = HashMap::new();
    let mut buildings: Vec<Building> = Vec::new();
    let mut rels = Vec::new();
    for f in found {
        match f {
            Found::Way(id, refs, b) => {
                way_nodes.insert(id, refs);
                if let Some((street, number, name)) = b {
                    buildings.push(Building { ways: vec![id], street, number, name });
                }
            }
            Found::Rel(ways, t) => rels.push((ways, t)),
        }
    }
    // the building relations with a member near a point, and their members not yet read
    let rels: Vec<(Vec<i64>, (String, String, String))> = rels.into_iter().filter(|r| r.0.iter().any(|w| way_nodes.contains_key(w))).collect();
    let missing: HashSet<i64> = rels.iter().flat_map(|r| r.0.iter().copied()).filter(|w| !way_nodes.contains_key(w)).collect();
    if !missing.is_empty() {
        for (id, refs) in blocks(&a[1], |e| match e {
            Element::Way(w) if missing.contains(&w.id()) => Some((w.id(), w.refs().collect::<Vec<i64>>())),
            _ => None,
        })? {
            way_nodes.insert(id, refs);
        }
    }
    for (ways, (street, number, name)) in rels {
        buildings.push(Building { ways, street, number, name });
    }
    let want: HashSet<i64> = buildings.iter().flat_map(|b| b.ways.iter().filter_map(|w| way_nodes.get(w)).flatten().copied()).collect();
    let pos: HashMap<i64, LatLon> = blocks(&a[1], |e| match e {
        Element::DenseNode(n) if want.contains(&n.id()) => Some((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
        Element::Node(n) if want.contains(&n.id()) => Some((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
        _ => None,
    })?
    .into_iter()
    .collect();
    eprintln!("{} buildings near the points; {:.0} s", buildings.len(), t.elapsed().as_secs_f64());
    let norm = |s: &str| s.replace("Straße", "Str.").replace("straße", "str.").replace("Strasse", "Str.").to_lowercase();
    for (label, p, street, number) in &pts {
        // local metres around the point
        let xy = |q: &LatLon| ((q.lon_deg() - p.lon_deg()) * 111_320.0 * p.lat_deg().to_radians().cos(), (q.lat_deg() - p.lat_deg()) * 110_574.0);
        let mut best: Option<(f64, &Building)> = None;
        for b in &buildings {
            let (mut inside, mut d, mut segs) = (false, f64::MAX, 0);
            for w in &b.ways {
                let Some(nodes) = way_nodes.get(w) else { continue };
                let line: Vec<(f64, f64)> = nodes.iter().filter_map(|r| pos.get(r)).map(xy).collect();
                for s in line.windows(2) {
                    let ((x1, y1), (x2, y2)) = (s[0], s[1]);
                    segs += 1;
                    if (y1 > 0.0) != (y2 > 0.0) && 0.0 < (x2 - x1) * (0.0 - y1) / (y2 - y1) + x1 {
                        inside = !inside;
                    }
                    let (dx, dy) = (x2 - x1, y2 - y1);
                    let l2 = dx * dx + dy * dy;
                    let t = if l2 == 0.0 { 0.0 } else { ((-x1) * dx + (-y1) * dy) / l2 }.clamp(0.0, 1.0);
                    d = d.min((x1 + t * dx).hypot(y1 + t * dy));
                }
            }
            if segs < 3 {
                continue;
            }
            let d = if inside { 0.0 } else { d };
            if best.is_none_or(|x| d < x.0) {
                best = Some((d, b));
            }
        }
        match best {
            Some((d, b)) if d < 150.0 => {
                let same = norm(&b.street) == norm(street) && b.number.split([';', ',']).any(|n| n.trim().replace(' ', "") == *number);
                let at = if d == 0.0 { "in".to_string() } else { format!("{d:.1} m from") };
                println!("{label}: {at} building [{} {}] {}; address {}", b.street, b.number, b.name, if same { "matches" } else if b.street.is_empty() { "not mapped" } else { "differs" });
            }
            _ => println!("{label}: no building within 150 m"),
        }
    }
    Ok(())
}
