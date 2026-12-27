//! Whole edges shared by every tile they touch. Retain national IDs on disk
//! so that neighbouring tiles can be joined without inventing intersections.
use anyhow::{ensure, Context, Result};
use bincode::Options;
use flate2::bufread::GzDecoder;
use kante_core::time::Secs;
use kante_core::*;
use kante_walk::{SnapOptions, WalkPath, WalkRouter};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap};
use std::io::{BufReader, Read};
use std::sync::Arc;

const SIZES: [i32; 4] = [8000, 4000, 2000, 1000];
const RADIUS: f32 = 1300.; // 900 s at 1.3 m/s, plus snap distance and projection slack.
type Cell = (i32, i32, i32);

fn cell(p: LatLon, side: i32) -> (i32, i32) {
    let side = side as f32;
    let (x, y) = p.xy();
    ((x / side).floor() as i32, (y / side).floor() as i32)
}

fn cells(b: BBox, side: i32) -> impl Iterator<Item = Cell> {
    let ((x, y), (u, v)) = (cell(b.min, side), cell(b.max, side));
    (x..=u).flat_map(move |i| (y..=v).map(move |j| (i, j, side)))
}

fn key((x, y, side): Cell) -> String {
    format!("{side}_{x}_{y}")
}

#[derive(Serialize, Deserialize)]
pub struct Catalog {
    release: u64,
    occupied: BTreeSet<Cell>,
}

#[derive(Serialize, Deserialize)]
struct Tile {
    release: u64,
    cell: Cell,
    nodes: Vec<(u32, LatLon, u8, u8)>,
    edges: Vec<Edge>,
    names: Vec<String>,
    stops: Vec<(StopIdx, String, Snap)>,
}

#[derive(Serialize, Deserialize)]
struct Edge {
    id: u32,
    edge: WalkEdge,
    way: u32,
    attr: u8,
    kerb: u8,
    hours: Option<String>,
    slope: Option<EdgeSlope>,
    long_dm: Option<u32>,
    implicit_ends: bool,
    deltas: Vec<LatLon>,
}

const MAGIC: &[u8] = b"KANTE-WALK\x02";

fn decode<T: serde::de::DeserializeOwned>(data: &[u8]) -> Result<T> {
    let mut r = BufReader::new(GzDecoder::new(data));
    let mut tag = [0; MAGIC.len()];
    r.read_exact(&mut tag)?;
    ensure!(tag == MAGIC, "unsupported walking data");
    let value = bincode::DefaultOptions::new()
        .with_limit(32 << 20)
        .deserialize_from(&mut r)?;
    ensure!(
        r.read(&mut [0])? == 0 && r.into_inner().into_inner().is_empty(),
        "trailing walking data"
    );
    Ok(value)
}

impl Catalog {
    pub fn load(data: &[u8]) -> Result<Self> {
        decode(data)
    }

    pub fn keys(&self, p: LatLon) -> Result<Vec<String>> {
        self.with_radius(p, RADIUS)
    }

    pub fn with_radius(&self, p: LatLon, radius: f32) -> Result<Vec<String>> {
        let (x, y) = p.xy();
        let near = |&(i, j, side): &Cell| {
            let (x0, y0, length) = ((i * side) as f32, (j * side) as f32, side as f32);
            let nearest = LatLon::from_xy(x.clamp(x0, x0 + length), y.clamp(y0, y0 + length));
            p.dist_m(&nearest) <= radius
        };
        let keys: Vec<_> = SIZES
            .into_iter()
            .flat_map(|size| cells(BBox::around(p, radius), size))
            .filter(near)
            .filter(|c| self.occupied.contains(c))
            .map(key)
            .collect();
        ensure!(!keys.is_empty(), "outside the walking network");
        Ok(keys)
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub mod export {
    use super::*;
    use flate2::{write::GzEncoder, Compression};
    use std::{
        fs,
        io::{BufWriter, Write},
        path::Path,
    };

    pub fn source(dir: &Path) -> Result<(WalkGraph, LinkData, Timetable)> {
        let mut g: WalkGraph = io::load(&dir.join("walkgraph.bin"), WALKGRAPH_SCHEMA)?;
        let links: LinkData = io::load(&dir.join("links.bin"), LINKS_SCHEMA)?;
        let tt: Timetable = io::load(&dir.join("timetable.bin"), TIMETABLE_SCHEMA)?;
        ensure!(
            links.graph == graph_fingerprint(&g)
                && links.timetable == tt.stops_fingerprint()
                && links.links.len() == tt.stops.len(),
            "walking links do not match graph and timetable"
        );
        g.attrs = io::load(&dir.join("walkattr.bin"), WALKATTR_SCHEMA)?;
        ensure!(
            g.attrs.fits(&g) && g.attrs.graph == links.graph,
            "wrong walking attributes"
        );
        if dir.join("slopes.bin").exists() {
            g.slopes = io::load(&dir.join("slopes.bin"), SLOPES_SCHEMA)?;
            ensure!(
                g.slopes.graph == links.graph && g.slopes.len() == g.edges.len(),
                "wrong walking slopes"
            );
        }
        Ok((g, links, tt))
    }

    fn write(path: &Path, value: &impl Serialize) -> Result<u64> {
        let mut gz = GzEncoder::new(Vec::new(), Compression::default());
        {
            let mut w = BufWriter::new(&mut gz);
            w.write_all(MAGIC)?;
            bincode::DefaultOptions::new().serialize_into(&mut w, value)?;
            w.flush()?;
        }
        let data = gz.finish()?;
        fs::write(path, &data)?;
        Ok(data.len() as u64)
    }

    pub fn pack(dir: &Path, out: &Path) -> Result<()> {
        let (g, links, tt) = source(dir)?;
        let mut bins = HashMap::<Cell, Vec<u32>>::new();
        let mut stops = HashMap::<u32, Vec<u32>>::new();
        for (i, l) in links
            .links
            .iter()
            .enumerate()
            .filter(|(_, l)| l.matched != LinkMatch::None)
        {
            ensure!(
                (l.snap_edge as usize) < g.edges.len(),
                "unknown walking edge"
            );
            stops.entry(l.snap_edge).or_default().push(i as u32);
        }
        for i in 0..g.edges.len() as u32 {
            let mut bbox = BBox::empty();
            for p in g.edge_geom(i) {
                bbox.extend(p);
            }
            ensure!(bbox.min.lat <= bbox.max.lat, "missing edge geometry");
            for c in cells(bbox, SIZES[0]) {
                bins.entry(c).or_default().push(i);
            }
        }
        // Split dense urban tiles while keeping sparse areas in larger files.
        for (sizes, threshold) in SIZES.windows(2).zip([2400, 2600, 2500]) {
            let split: Vec<_> = bins
                .iter()
                .filter(|(k, v)| k.2 == sizes[0] && v.len() > threshold)
                .map(|(&k, _)| k)
                .collect();
            for parent in split {
                for i in bins.remove(&parent).unwrap() {
                    let mut bbox = BBox::empty();
                    for p in g.edge_geom(i) {
                        bbox.extend(p);
                    }
                    for c in cells(bbox, sizes[1]) {
                        if (c.0.div_euclid(2), c.1.div_euclid(2)) == (parent.0, parent.1) {
                            bins.entry(c).or_default().push(i);
                        }
                    }
                }
            }
        }
        let release = links.timetable ^ attrs_fingerprint(&g.attrs) ^ slopes_fingerprint(&g.slopes);
        let index = Catalog {
            release,
            occupied: bins.keys().copied().collect(),
        };
        fs::create_dir_all(out)?;
        ensure!(
            out.read_dir()?.next().is_none(),
            "export walking tiles into an empty directory"
        );
        let mut total = 0;
        for (cell, ids) in bins {
            let mut tile = Tile {
                release,
                cell,
                nodes: vec![],
                edges: vec![],
                names: vec![],
                stops: vec![],
            };
            let mut nodes = std::collections::HashSet::new();
            let mut names = HashMap::new();
            for id in ids {
                let mut edge = g.edges[id as usize];
                for n in [edge.a, edge.b] {
                    if nodes.insert(n) {
                        tile.nodes.push((
                            n,
                            g.nodes[n as usize],
                            g.node_flags[n as usize],
                            g.attrs.node(n),
                        ));
                    }
                }
                edge.name = *names.entry(edge.name).or_insert_with(|| {
                    tile.names.push(g.edge_name(id).to_owned());
                    tile.names.len() as u32 - 1
                });
                edge.geom_off = 0;
                let mut prev = g.nodes[edge.a as usize];
                let pts = g.edge_geom(id);
                let implicit_ends = pts.len() >= 2
                    && pts[0] == prev
                    && pts[pts.len() - 1] == g.nodes[edge.b as usize];
                let inner = if implicit_ends {
                    &pts[1..pts.len() - 1]
                } else {
                    pts
                };
                let deltas = inner
                    .iter()
                    .map(|&p| {
                        let d = LatLon {
                            lat: p.lat - prev.lat,
                            lon: p.lon - prev.lon,
                        };
                        prev = p;
                        d
                    })
                    .collect();
                let slope = g.slopes.get(id as usize);
                let hours = g
                    .attrs
                    .edge_hours
                    .binary_search_by_key(&id, |e| e[0])
                    .ok()
                    .map(|i| g.attrs.hours[g.attrs.edge_hours[i][1] as usize].to_owned());
                tile.edges.push(Edge {
                    id,
                    edge,
                    way: g.edge_way[id as usize],
                    attr: g.attrs.edge(id),
                    kerb: g.attrs.kerb(id),
                    hours,
                    slope: (!slope.is_flat()).then_some(slope),
                    long_dm: (edge.len_dm == EDGE_LEN_OVERFLOW).then(|| g.edge_len_dm(id)),
                    implicit_ends,
                    deltas,
                });
                for &s in stops.get(&id).into_iter().flatten() {
                    tile.stops.push((
                        s,
                        tt.stops[s as usize].gtfs_id.clone(),
                        links.links[s as usize].snap(),
                    ));
                }
            }
            // Encode monotonically increasing IDs as gaps. Edges refer to
            // positions in the tile's sorted node list.
            tile.nodes.sort_unstable_by_key(|n| n.0);
            let mut prev = 0;
            for e in &mut tile.edges {
                (e.id, prev) = (e.id - prev, e.id);
                for n in [&mut e.edge.a, &mut e.edge.b] {
                    *n = tile.nodes.binary_search_by_key(n, |n| n.0).unwrap() as u32;
                }
            }
            prev = 0;
            for n in &mut tile.nodes {
                (n.0, prev) = (n.0 - prev, n.0);
            }
            total += write(&out.join(format!("{}.bin", key(cell))), &tile)?;
        }
        total += write(&out.join("index.bin"), &index)?;
        eprintln!(
            "{} edges, {} walking tiles, {total} bytes",
            g.edges.len(),
            index.occupied.len()
        );
        Ok(())
    }
}

pub struct Area {
    router: WalkRouter,
    stops: Vec<(StopIdx, String, Snap)>,
}

#[derive(Default)]
pub struct Builder(Vec<Tile>);

impl Builder {
    pub fn add(&mut self, catalog: &Catalog, name: &str, data: &[u8]) -> Result<()> {
        let mut tile: Tile = decode(data)?;
        ensure!(
            catalog.release == tile.release && key(tile.cell) == name,
            "wrong walking tile or release"
        );
        let mut prev = 0u32;
        for n in &mut tile.nodes {
            prev = prev.checked_add(n.0).context("invalid node ID")?;
            n.0 = prev;
        }
        prev = 0;
        for e in &mut tile.edges {
            prev = prev.checked_add(e.id).context("invalid edge ID")?;
            e.id = prev;
            for n in [&mut e.edge.a, &mut e.edge.b] {
                *n = tile.nodes.get(*n as usize).context("unknown local node")?.0;
            }
        }
        self.0.push(tile);
        Ok(())
    }

    pub fn build(self) -> Result<Area> {
        // Keep the original edge order for tie breaking. Shared corners can
        // have many different nodes at the same position (e.g. station levels).
        let mut g = WalkGraph::default();
        g.names.push("");
        let mut nodes = HashMap::new();
        let mut names = HashMap::new();
        let mut edges = Vec::with_capacity(self.0.iter().map(|t| t.edges.len()).sum());
        let mut links = Vec::new();
        for tile in self.0 {
            for (id, pos, flags, attr) in tile.nodes {
                nodes.entry(id).or_insert_with(|| {
                    g.nodes.push(pos);
                    g.node_flags.push(flags);
                    g.attrs.node.push(attr);
                    g.nodes.len() as u32 - 1
                });
            }
            for mut e in tile.edges {
                let name = tile
                    .names
                    .get(e.edge.name as usize)
                    .context("missing street name")?;
                e.edge.name = if name.is_empty() {
                    0
                } else if let Some(&i) = names.get(name) {
                    i
                } else {
                    let i = g.names.len() as u32;
                    g.names.push(name);
                    names.insert(name.clone(), i);
                    i
                };
                edges.push(e);
            }
            links.extend(tile.stops);
        }
        ensure!(!edges.is_empty(), "empty walking area");
        edges.sort_unstable_by_key(|e| e.id);
        edges.dedup_by_key(|e| e.id);
        links.sort_unstable_by_key(|s| s.0);
        links.dedup_by_key(|s| s.0);
        for (_, _, snap) in &mut links {
            snap.edge = edges
                .binary_search_by_key(&snap.edge, |e| e.id)
                .ok()
                .context("missing stop edge")? as u32;
        }
        let mut slopes = Vec::with_capacity(edges.len());
        g.edges.reserve(edges.len());
        g.geom.reserve(
            edges
                .iter()
                .map(|e| e.deltas.len() + 2 * usize::from(e.implicit_ends))
                .sum(),
        );
        for (i, e) in edges.into_iter().enumerate() {
            let mut edge = e.edge;
            edge.a = *nodes.get(&edge.a).context("missing start node")?;
            edge.b = *nodes.get(&edge.b).context("missing end node")?;
            edge.geom_off = g.geom.len() as u32;
            let mut p = g.nodes[edge.a as usize];
            if e.implicit_ends {
                g.geom.push(p);
            }
            for d in e.deltas {
                p.lat += d.lat;
                p.lon += d.lon;
                g.geom.push(p);
            }
            if e.implicit_ends {
                g.geom.push(g.nodes[edge.b as usize]);
            }
            g.edges.push(edge);
            g.edge_way.push(e.way);
            g.attrs.edge.push(e.attr);
            g.attrs.kerb.push(e.kerb);
            if let Some(h) = e.hours {
                g.attrs
                    .edge_hours
                    .push([i as u32, g.attrs.hours.len() as u32]);
                g.attrs.hours.push(h);
            }
            if let Some(dm) = e.long_dm {
                g.long_edge_len_dm.push([i as u32, dm]);
            }
            slopes.push(e.slope.unwrap_or_default());
        }
        g.slopes = Slopes::from_edges(&slopes);
        drop((nodes, names, slopes));
        let mut router = WalkRouter::new(Arc::new(g));
        router.set_stops(&links.iter().map(|s| s.2.edge).collect::<Vec<_>>());
        Ok(Area {
            router,
            stops: links,
        })
    }
}

pub fn point(value: &str) -> Result<LatLon> {
    let (lat, lon) = value
        .split_once(',')
        .context("expected a station ID or lat,lon")?;
    let (lat, lon) = (lat.parse::<f64>()?, lon.parse::<f64>()?);
    ensure!(
        (-90.0..=90.).contains(&lat) && (-180.0..=180.).contains(&lon),
        "invalid coordinates"
    );
    Ok(LatLon::from_deg(lat, lon))
}

const BUFFER: Secs = 30;
const LIMIT: Secs = 900;

pub struct End<'a> {
    area: &'a Area,
    snap: Snap,
    profile: WalkProfile,
    limit: Secs,
}

impl Area {
    fn snap(&self, pos: LatLon, profile: WalkProfile) -> Option<Snap> {
        let opt = SnapOptions {
            profile: Some(profile),
            ..Default::default()
        };
        self.router.snap_mainland(pos, &opt, 1).pop()
    }

    pub fn end(&self, pos: LatLon, at: i64) -> Result<End<'_>> {
        self.with_profile(pos, at, WalkProfile::normal(DEFAULT_SPEED_MPS), LIMIT)
    }

    pub fn with_profile(
        &self,
        pos: LatLon,
        at: i64,
        mut profile: WalkProfile,
        limit: Secs,
    ) -> Result<End<'_>> {
        profile.at = Some(WalkTime::from_unix(at));
        let snap = self
            .snap(pos, profile)
            .context("no connected footway within 50 m")?;
        Ok(End {
            area: self,
            snap,
            profile,
            limit,
        })
    }
}

impl End<'_> {
    pub fn reach<T: TripInfo>(
        &self,
        tt: &Schedule<T>,
        backwards: bool,
    ) -> Result<Vec<(StopIdx, Secs)>> {
        let profile = WalkProfile {
            backwards,
            ..self.profile
        };
        let mut targets = Vec::with_capacity(self.area.stops.len());
        for (s, id, snap) in &self.area.stops {
            ensure!(
                tt.stops.get(*s as usize).is_some_and(|v| &v.gtfs_id == id),
                "walking tiles do not match timetable"
            );
            targets.push(*snap);
        }
        let costs = self.area.router.many_to_many(
            &[(self.snap, self.snap.dist_m, 0.)],
            &targets,
            &profile,
            (self.limit - BUFFER) as f32,
        );
        Ok(self
            .area
            .stops
            .iter()
            .zip(costs)
            .filter_map(|(&(s, _, _), c)| {
                let secs = c?.secs(profile.speed_mps).ceil() as Secs + BUFFER;
                (secs <= self.limit).then_some((s, secs))
            })
            .collect())
    }

    pub fn path(&self, s: StopIdx, backwards: bool) -> Result<WalkPath> {
        let i = self
            .area
            .stops
            .binary_search_by_key(&s, |v| v.0)
            .ok()
            .context("missing stop link")?;
        let stop = self.area.stops[i].2;
        let (from, to) = if backwards {
            (stop, self.snap)
        } else {
            (self.snap, stop)
        };
        self.area
            .router
            .route(&from, &to, &self.profile)
            .context("cannot reconstruct station walk")
    }

    pub fn direct(&self, to: LatLon) -> Option<(Secs, WalkPath)> {
        if self.snap.pos.dist_m(&to) > self.limit as f32 * self.profile.speed_mps + 50. {
            return None;
        }
        let dest = self.area.snap(to, self.profile)?;
        let path = self.area.router.route(&self.snap, &dest, &self.profile)?;
        let secs = (path.cost.secs(self.profile.speed_mps)
            + (self.snap.dist_m + dest.dist_m) / self.profile.speed_mps)
            .ceil() as Secs;
        (secs <= self.limit).then_some((secs, path))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mixed_sizes_across_zero_and_empty_cells() {
        let cells = [
            (-1, -1, 4000),
            (-1, 0, 2000),
            (0, -1, 1000),
            (0, 0, 1000),
            (1, 1, 1000),
        ];
        let index = Catalog {
            release: 0,
            occupied: cells.into_iter().collect(),
        };
        let origin = LatLon::from_xy(0., 0.);
        assert_eq!(
            index.keys(origin).unwrap(),
            cells[..4].iter().copied().map(key).collect::<Vec<_>>()
        );
        assert!(index.keys(LatLon::from_xy(10000., 10000.)).is_err());
        for invalid in ["NaN,8", "0,inf", "0,181", "-91,0", ""] {
            assert!(point(invalid).is_err());
        }
    }
}
