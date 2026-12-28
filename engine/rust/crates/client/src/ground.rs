//! The map in squares: every way, house and rail that touches a square is in its file, whole. Put together, the squares
//! that are loaded make a walking network whose nodes, ways and houses are in the order they have in the whole one.
use anyhow::{ensure, Context, Result};
use kante_core::{
    flat::{Arr, Strs},
    *,
};
use kante_link::doors::DoorIndex;
use kante_walk::WalkRouter;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// `id`s are those in the whole country, as steps from one to the next; an edge's ends are places in `nodes`.
#[derive(Default, Serialize, Deserialize)]
pub struct Tile {
    pub nodes: Vec<Node>,
    /// Of one node after the other, `Node::turns` of them.
    pub turns: Vec<u8>,
    pub edges: Vec<Edge>,
    pub names: Vec<String>,
    pub stops: Vec<(StopIdx, u32)>,
    pub houses: Vec<House>,
    pub rails: Vec<(u32, [LatLon; 2])>,
}
#[derive(Serialize, Deserialize)]
pub struct Node {
    pub id: u32,
    pub pos: LatLon,
    pub flags: u8,
    pub attr: u8,
    /// `WalkRouter::turns_at`: how many.
    pub turns: u16,
}
#[derive(Serialize, Deserialize)]
pub struct Edge {
    pub id: u32,
    pub edge: WalkEdge,
    pub way: u32,
    pub attr: u8,
    pub kerb: u8,
    /// `WalkRouter::mark`
    pub mark: u8,
    pub hours: Option<String>,
    pub slope: Option<EdgeSlope>,
    pub long_dm: Option<u32>,
    /// The points between its nodes, as steps; `ends`: they start and end at them.
    pub ends: bool,
    pub steps: Vec<LatLon>,
}
#[derive(Serialize, Deserialize)]
pub struct House {
    pub id: u32,
    pub origin: LatLon,
    pub ring: Vec<[i16; 2]>,
    pub doors: Vec<HouseDoor>,
}
/// `at`: from the house's origin. `attach`: with the edges' ids.
#[derive(Serialize, Deserialize)]
pub struct HouseDoor {
    pub at: LatLon,
    pub flags: u8,
    pub addr: String,
    pub attach: Vec<DoorAttach>,
}

fn after(from: LatLon, by: LatLon) -> LatLon {
    LatLon { lat: from.lat.wrapping_add(by.lat), lon: from.lon.wrapping_add(by.lon) }
}

/// A square as it is kept here: what every way and house has in lists of its own is in one for all of them.
/// `id`s are those in the whole country.
pub struct Square {
    nodes: Vec<Node>,
    turns: Vec<u8>,
    ways: Vec<Way>,
    names: Strs,
    steps: Vec<LatLon>,
    /// Of the ways that have any, by their place in `ways`.
    hours: Vec<(u32, String)>,
    slopes: Vec<(u32, EdgeSlope)>,
    long_dm: Vec<(u32, u32)>,
    stops: Vec<(StopIdx, u32)>,
    houses: Vec<Block>,
    ring: Vec<[i16; 2]>,
    doors: Vec<BlockDoor>,
    addr: String,
    attach: Vec<DoorAttach>,
    rails: Vec<(u32, [LatLon; 2])>,
}
/// `edge.geom_off`: its first one in `steps`, which go on to the next way's; so in all of these.
struct Way {
    id: u32,
    edge: WalkEdge,
    way: u32,
    attr: u8,
    kerb: u8,
    mark: u8,
    ends: bool,
}
struct Block {
    id: u32,
    origin: LatLon,
    ring: u32,
    doors: u32,
}
struct BlockDoor {
    at: LatLon,
    flags: u8,
    addr: u32,
    attach: u32,
}

/// Of the list `all`, those of the one at `i` of `of`.
fn part<'a, T, U>(all: &'a [T], of: &[U], i: usize, first: impl Fn(&U) -> u32) -> &'a [T] {
    &all[span(all.len(), of, i, first)]
}
fn span<U>(len: usize, of: &[U], i: usize, first: impl Fn(&U) -> u32) -> std::ops::Range<usize> {
    first(&of[i]) as usize..of.get(i + 1).map_or(len, |n| first(n) as usize)
}
fn of_way<T>(v: &[(u32, T)], i: u32) -> Option<&T> {
    v.binary_search_by_key(&i, |x| x.0).ok().map(|at| &v[at].1)
}

impl Tile {
    // Nearby positions have small signed deltas. Each tile starts at zero
    // and is independent of tile order and the other squares in memory.
    fn positions(&mut self) -> impl Iterator<Item = &mut LatLon> {
        self.nodes.iter_mut().map(|n| &mut n.pos).chain(self.houses.iter_mut().map(|h| &mut h.origin))
    }

    #[cfg(not(target_arch = "wasm32"))]
    pub fn delta_positions(mut self) -> Self {
        let mut last = LatLon::default();
        for p in self.positions() {
            let at = *p;
            *p = LatLon { lat: at.lat.wrapping_sub(last.lat), lon: at.lon.wrapping_sub(last.lon) };
            last = at;
        }
        self
    }

    pub fn unpack(mut self) -> Result<Square> {
        let mut last = LatLon::default();
        for p in self.positions() {
            *p = after(last, *p);
            last = *p;
        }
        fn sum<'a>(ids: impl Iterator<Item = &'a mut u32>) {
            let mut last = 0u32;
            for id in ids {
                last = last.wrapping_add(*id);
                *id = last;
            }
        }
        sum(self.nodes.iter_mut().map(|n| &mut n.id));
        sum(self.edges.iter_mut().map(|e| &mut e.id));
        sum(self.houses.iter_mut().map(|h| &mut h.id));
        let known = |n: u32| (n as usize) < self.nodes.len();
        ensure!(self.edges.iter().all(|e| known(e.edge.a) && known(e.edge.b)), "no such node");
        ensure!(self.edges.iter().all(|e| (e.edge.name as usize) < self.names.len()), "no such street name");
        ensure!(self.nodes.iter().map(|n| n.turns as usize).sum::<usize>() == self.turns.len(), "turns of other nodes");
        let doors = || self.houses.iter().flat_map(|h| &h.doors);
        let mut s = Square {
            steps: Vec::with_capacity(self.edges.iter().map(|e| e.steps.len()).sum()),
            ways: Vec::with_capacity(self.edges.len()),
            hours: Vec::new(),
            slopes: Vec::with_capacity(self.edges.iter().filter(|e| e.slope.is_some()).count()),
            long_dm: Vec::new(),
            ring: Vec::with_capacity(self.houses.iter().map(|h| h.ring.len()).sum()),
            doors: Vec::with_capacity(doors().count()),
            addr: String::with_capacity(doors().map(|d| d.addr.len()).sum()),
            attach: Vec::with_capacity(doors().map(|d| d.attach.len()).sum()),
            houses: Vec::with_capacity(self.houses.len()),
            nodes: self.nodes,
            turns: self.turns,
            names: self.names.into(),
            stops: self.stops,
            rails: self.rails,
        };
        for (i, e) in self.edges.into_iter().enumerate() {
            let i = i as u32;
            s.ways.push(Way {
                id: e.id,
                edge: WalkEdge { geom_off: s.steps.len() as u32, ..e.edge },
                way: e.way,
                attr: e.attr,
                kerb: e.kerb,
                mark: e.mark,
                ends: e.ends,
            });
            s.steps.extend(e.steps);
            s.hours.extend(e.hours.map(|h| (i, h)));
            s.slopes.extend(e.slope.map(|x| (i, x)));
            s.long_dm.extend(e.long_dm.map(|dm| (i, dm)));
        }
        for h in self.houses {
            s.houses.push(Block { id: h.id, origin: h.origin, ring: s.ring.len() as u32, doors: s.doors.len() as u32 });
            s.ring.extend(h.ring);
            for d in h.doors {
                s.doors.push(BlockDoor {
                    at: d.at,
                    flags: d.flags,
                    addr: s.addr.len() as u32,
                    attach: s.attach.len() as u32,
                });
                s.addr.push_str(&d.addr);
                s.attach.extend(d.attach);
            }
        }
        Ok(s)
    }
}
impl Square {
    pub fn ways(&self) -> usize {
        self.ways.len()
    }

    // Separately loaded access tiles have no edges. Count them too when
    // bounding the cache so old buildings cannot accumulate indefinitely.
    pub fn weight(&self) -> usize {
        self.ways.len() + self.houses.len() + self.doors.len() + self.rails.len()
    }
}

pub struct Joined {
    pub walk: WalkRouter,
    pub doors: DoorIndex,
    /// Boarding points and their edges.
    pub stops: Vec<(StopIdx, u32)>,
    pub ids: Ids,
}
/// Of what is in a network: its ways and houses in the whole country, and each house's first door here.
#[derive(Default)]
pub struct Ids {
    edges: Vec<u32>,
    houses: Vec<(u32, u32)>,
}
impl Ids {
    pub fn edge(&self, at: u32) -> Option<u32> {
        self.edges.get(at as usize).copied()
    }
    pub fn edge_at(&self, id: u32) -> Option<u32> {
        self.edges.binary_search(&id).ok().map(|i| i as u32)
    }
    /// The house, and which of its doors.
    pub fn door(&self, at: u32) -> Option<(u32, u32)> {
        let (id, first) = self.houses[..self.houses.partition_point(|h| h.1 <= at)].last()?;
        Some((*id, at - first))
    }
    pub fn door_at(&self, (house, n): (u32, u32)) -> Option<u32> {
        self.houses.binary_search_by_key(&house, |h| h.0).ok().map(|i| self.houses[i].1 + n)
    }
}

pub fn join(tiles: &[&Square], ground: &Arc<Ground>, lifts: &(f32, Vec<f32>)) -> Result<Joined> {
    let mut g = WalkGraph::default();
    // Each square's nodes and edges are in order already, which a stable sort makes use of.
    let (mut nodes, mut all) = (Vec::new(), 0);
    for (tile, t) in tiles.iter().enumerate() {
        let mut turns = 0;
        for (i, n) in t.nodes.iter().enumerate() {
            nodes.push((n.id, all + i as u32, tile as u32, turns));
            turns += u32::from(n.turns);
        }
        all += t.nodes.len() as u32;
    }
    nodes.sort_by_key(|n| n.0);
    // `node_at`: of each square, one after the other, where its nodes are in `g`.
    let (mut node_at, mut turns, mut last) = (vec![0u32; all as usize], Vec::with_capacity(nodes.len()), None);
    let first: Vec<u32> =
        tiles.iter().scan(0, |at, t| Some(std::mem::replace(at, *at + t.nodes.len() as u32))).collect();
    for (id, at, tile, off) in nodes {
        if last.replace(id) != Some(id) {
            let (t, i) = (tiles[tile as usize], (at - first[tile as usize]) as usize);
            let n = &t.nodes[i];
            g.nodes.push(n.pos);
            g.node_flags.push(n.flags);
            g.attrs.node.push(n.attr);
            turns.push(&t.turns[off as usize..][..n.turns as usize]);
        }
        node_at[at as usize] = turns.len() as u32 - 1;
    }
    let mut edges: Vec<(u32, u32, u32)> = tiles
        .iter()
        .enumerate()
        .flat_map(|(t, tile)| tile.ways.iter().enumerate().map(move |(i, e)| (e.id, t as u32, i as u32)))
        .collect();
    edges.sort_by_key(|e| e.0);
    edges.dedup_by_key(|e| e.0);
    let mut ids = Ids { edges: edges.iter().map(|e| e.0).collect(), ..Default::default() };
    let points = |(t, at): (u32, u32)| {
        let t = tiles[t as usize];
        2 + span(t.steps.len(), &t.ways, at as usize, |e| e.edge.geom_off).len()
    };
    g.geom = Arr::with_capacity(edges.iter().map(|e| points((e.1, e.2))).sum());
    (g.edges, g.edge_way) = (Arr::with_capacity(edges.len()), Arr::with_capacity(edges.len()));
    (g.attrs.edge, g.attrs.kerb) = (Arr::with_capacity(edges.len()), Arr::with_capacity(edges.len()));
    g.names.push("");
    let (mut names, mut slopes, mut marks) = (
        FxHashMap::<&str, u32>::from_iter([("", 0)]),
        Vec::with_capacity(edges.len()),
        Vec::with_capacity(edges.len()),
    );
    for (i, (_, t, at)) in edges.into_iter().enumerate() {
        let (tile, here) = (tiles[t as usize], first[t as usize]);
        let e = &tile.ways[at as usize];
        let name = tile.names.get(e.edge.name as usize).context("no such street name")?;
        let name = *names.entry(name).or_insert_with(|| {
            g.names.push(name);
            g.names.len() as u32 - 1
        });
        let (a, b, geom_off) =
            (node_at[(here + e.edge.a) as usize], node_at[(here + e.edge.b) as usize], g.geom.len() as u32);
        let mut p = g.nodes[a as usize];
        if e.ends {
            g.geom.push(p);
        }
        for &by in part(&tile.steps, &tile.ways, at as usize, |e| e.edge.geom_off) {
            p = after(p, by);
            g.geom.push(p);
        }
        if e.ends {
            let q = g.nodes[b as usize];
            g.geom.push(q);
        }
        g.edges.push(WalkEdge { a, b, name, geom_off, ..e.edge });
        g.edge_way.push(e.way);
        g.attrs.edge.push(e.attr);
        g.attrs.kerb.push(e.kerb);
        if let Some(h) = of_way(&tile.hours, at) {
            g.attrs.edge_hours.push([i as u32, g.attrs.hours.len() as u32]);
            g.attrs.hours.push(h);
        }
        if let Some(&dm) = of_way(&tile.long_dm, at) {
            g.long_edge_len_dm.push([i as u32, dm]);
        }
        slopes.push(of_way(&tile.slopes, at).copied().unwrap_or_default());
        marks.push(e.mark);
    }
    g.slopes = Slopes::from_edges(&slopes);

    crate::note("graph");
    let mut houses: Vec<(u32, u32, u32)> = tiles
        .iter()
        .enumerate()
        .flat_map(|(t, tile)| tile.houses.iter().enumerate().map(move |(i, h)| (h.id, t as u32, i as u32)))
        .collect();
    houses.sort_by_key(|h| h.0);
    houses.dedup_by_key(|h| h.0);
    let mut rails: Vec<_> = tiles.iter().flat_map(|t| &t.rails).copied().collect();
    rails.sort_unstable_by_key(|r| r.0);
    rails.dedup_by_key(|r| r.0);
    let of = |f: fn(&Square) -> usize| tiles.iter().map(|t| f(t)).sum::<usize>();
    let mut d = Doors {
        // (a few of them are in two squares)
        buildings: Arr::with_capacity(houses.len()),
        ring: Arr::with_capacity(of(|t| t.ring.len())),
        doors: Arr::with_capacity(of(|t| t.doors.len())),
        door_flags: Arr::with_capacity(of(|t| t.doors.len())),
        attach: Arr::with_capacity(of(|t| t.attach.len())),
        rails: rails.into_iter().map(|r| r.1).collect(),
        ..Default::default()
    };
    let (mut streets, mut addr) = (FxHashMap::default(), Vec::new());
    for (id, t, at) in houses {
        let (t, at) = (tiles[t as usize], at as usize);
        let h = &t.houses[at];
        ids.houses.push((id, d.doors.len() as u32));
        d.buildings.push(DoorBuilding {
            origin: h.origin,
            ring_off: d.ring.len() as u32,
            door_off: d.doors.len() as u32,
        });
        d.ring.extend_from_slice(part(&t.ring, &t.houses, at, |h| h.ring));
        for i in span(t.doors.len(), &t.houses, at, |h| h.doors) {
            let x = &t.doors[i];
            d.doors.push(Door {
                pos: after(h.origin, x.at),
                addr_off: addr.len() as u32,
                attach_off: d.attach.len() as u32,
            });
            d.door_flags.push(x.flags);
            let of = span(t.addr.len(), &t.doors, i, |d| d.addr);
            Doors::encode_addr(&t.addr[of], &mut d.streets, &mut streets, &mut addr);
            d.attach.extend(
                part(&t.attach, &t.doors, i, |d| d.attach)
                    .iter()
                    .map(|a| DoorAttach { edge: ids.edge_at(a.edge).unwrap_or(u32::MAX), ..*a }),
            );
        }
    }
    d.addr = addr.into();
    let mut stops: Vec<(StopIdx, u32)> =
        tiles.iter().flat_map(|t| &t.stops).filter_map(|&(s, e)| Some((s, ids.edge_at(e)?))).collect();
    stops.sort_unstable();
    stops.dedup();
    crate::note("doors");
    let mut doors = DoorIndex::new(d);
    crate::note("doorindex");
    doors.ground = Some(ground.clone());
    Ok(Joined { walk: WalkRouter::part(Arc::new(g), ground.clone(), &marks, lifts.clone(), &turns), doors, stops, ids })
}

#[cfg(not(target_arch = "wasm32"))]
pub mod cut {
    use super::*;
    use kante_core::ground::{cells, Cell, Piece, SIDES};
    use rayon::prelude::*;

    /// Squares with more ways than this are cut in four.
    const FULL: [usize; 3] = [2400, 2600, 2500];

    fn step(from: LatLon, to: LatLon) -> LatLon {
        LatLon { lat: to.lat - from.lat, lon: to.lon - from.lon }
    }
    fn quarters(b: &BBox, (x, y, side): Cell) -> impl Iterator<Item = Cell> {
        cells(b, side / 2).filter(move |c| (c.0.div_euclid(2), c.1.div_euclid(2)) == (x, y))
    }

    /// Emit a separate file for each nonempty layer of each square.
    pub fn cut(
        walk: &WalkRouter,
        doors: Option<&DoorIndex>,
        links: &LinkData,
        each: impl Fn(Piece, Tile) -> Result<()> + Sync,
    ) -> Result<Vec<Piece>> {
        let g = walk.graph();
        let of_edge = |i: u32| {
            let mut b = BBox::empty();
            for p in g.edge_geom(i) {
                b.extend(p);
            }
            b
        };
        let mut bins = FxHashMap::<Cell, Vec<u32>>::default();
        for i in 0..g.edges.len() as u32 {
            for c in cells(&of_edge(i), SIDES[0]) {
                bins.entry(c).or_default().push(i);
            }
        }
        for (side, full) in SIDES.into_iter().zip(FULL) {
            let split: Vec<Cell> =
                bins.iter().filter(|(c, v)| c.2 == side && v.len() > full).map(|(&c, _)| c).collect();
            for c in split {
                for i in bins.remove(&c).unwrap() {
                    for q in quarters(&of_edge(i), c) {
                        bins.entry(q).or_default().push(i);
                    }
                }
            }
        }
        // Houses go where the ways are; beyond them, into squares of their own.
        let mut houses = FxHashMap::<Cell, Vec<u32>>::default();
        let mut rails = FxHashMap::<Cell, Vec<u32>>::default();
        if let Some(ix) = doors {
            let above: rustc_hash::FxHashSet<Cell> = bins
                .keys()
                .flat_map(|&c| {
                    std::iter::successors(Some(c), |&(x, y, side)| {
                        (side < SIDES[0]).then(|| (x.div_euclid(2), y.div_euclid(2), side * 2))
                    })
                    .skip(1)
                })
                .collect();
            let place = |b: &BBox| -> Vec<Cell> {
                cells(b, SIDES[0])
                    .flat_map(|c| {
                        let (mut out, mut open) = (Vec::new(), vec![c]);
                        while let Some(c) = open.pop() {
                            if above.contains(&c) {
                                open.extend(quarters(b, c));
                            } else {
                                out.push(c);
                            }
                        }
                        out
                    })
                    .collect()
            };
            let placed: Vec<Vec<Cell>> = (0..ix.doors.buildings.len() as u32)
                .into_par_iter()
                .map(|b| {
                    let mut bb = BBox::empty();
                    for ring in ix.doors.rings_of(b) {
                        for p in ring {
                            bb.extend(&p);
                        }
                    }
                    place(&bb)
                })
                .collect();
            for (b, cells) in placed.into_iter().enumerate() {
                for c in cells {
                    houses.entry(c).or_default().push(b as u32);
                }
            }
            for (i, r) in ix.doors.rails.iter().enumerate() {
                let mut bb = BBox::empty();
                for p in r {
                    bb.extend(p);
                }
                for c in place(&bb) {
                    rails.entry(c).or_default().push(i as u32);
                }
            }
        }
        let mut stops = FxHashMap::<u32, Vec<StopIdx>>::default();
        for (s, l) in links.links.iter().enumerate().filter(|(_, l)| l.matched != LinkMatch::None) {
            stops.entry(l.snap_edge).or_default().push(s as u32);
        }
        let mut all: Vec<Piece> = bins
            .keys()
            .copied()
            .map(Piece::Ways)
            .chain(houses.keys().chain(rails.keys()).copied().map(Piece::Access))
            .collect();
        all.sort_unstable();
        all.dedup();
        let none = Vec::new();
        all.par_iter().try_for_each(|&piece| {
            let t = match piece {
                Piece::Ways(c) => tile(walk, None, &stops, bins[&c].clone(), vec![], vec![]),
                Piece::Access(c) => tile(
                    walk,
                    doors,
                    &stops,
                    vec![],
                    houses.get(&c).unwrap_or(&none).clone(),
                    rails.get(&c).unwrap_or(&none).clone(),
                ),
            };
            each(piece, t.delta_positions())
        })?;
        Ok(all)
    }

    fn tile(
        walk: &WalkRouter,
        doors: Option<&DoorIndex>,
        stops: &FxHashMap<u32, Vec<StopIdx>>,
        edges: Vec<u32>,
        houses: Vec<u32>,
        rails: Vec<u32>,
    ) -> Tile {
        let (g, mut t) = (walk.graph(), Tile::default());
        let mut nodes: Vec<u32> = edges.iter().flat_map(|&e| [g.edges[e as usize].a, g.edges[e as usize].b]).collect();
        nodes.sort_unstable();
        nodes.dedup();
        let mut last = 0;
        t.nodes = nodes
            .iter()
            .map(|&n| {
                let (id, turns) = (n - std::mem::replace(&mut last, n), walk.turns_at(n));
                t.turns.extend_from_slice(&turns);
                Node {
                    id,
                    pos: g.nodes[n as usize],
                    flags: g.node_flags[n as usize],
                    attr: g.attrs.node(n),
                    turns: turns.len() as u16,
                }
            })
            .collect();
        let (mut names, mut last) = (FxHashMap::default(), 0);
        for id in edges {
            let mut edge = g.edges[id as usize];
            let (a, b, pts) = (g.nodes[edge.a as usize], g.nodes[edge.b as usize], g.edge_geom(id));
            let name = g.edge_name(id);
            edge.name = *names.entry(name).or_insert_with(|| {
                t.names.push(name.to_owned());
                t.names.len() as u32 - 1
            });
            (edge.a, edge.b, edge.geom_off) =
                (nodes.binary_search(&edge.a).unwrap() as u32, nodes.binary_search(&edge.b).unwrap() as u32, 0);
            let ends = pts.len() >= 2 && pts[0] == a && pts[pts.len() - 1] == b;
            let mut at = a;
            let steps = if ends { &pts[1..pts.len() - 1] } else { pts }
                .iter()
                .map(|&p| step(std::mem::replace(&mut at, p), p))
                .collect();
            let slope = g.slopes.get(id as usize);
            let hours = g
                .attrs
                .edge_hours
                .binary_search_by_key(&id, |e| e[0])
                .ok()
                .map(|i| g.attrs.hours[g.attrs.edge_hours[i][1] as usize].to_owned());
            t.edges.push(Edge {
                id: id - std::mem::replace(&mut last, id),
                edge,
                way: g.edge_way[id as usize],
                attr: g.attrs.edge(id),
                kerb: g.attrs.kerb(id),
                mark: walk.mark(id),
                hours,
                slope: (!slope.is_flat()).then_some(slope),
                long_dm: (edge.len_dm == EDGE_LEN_OVERFLOW).then(|| g.edge_len_dm(id)),
                ends,
                steps,
            });
            t.stops.extend(stops.get(&id).into_iter().flatten().map(|&s| (s, id)));
        }
        let Some(ix) = doors else { return t };
        let mut last = 0;
        t.houses = houses
            .into_iter()
            .map(|b| {
                let (origin, ring) = ix.doors.ring_slice(b);
                House {
                    id: b - std::mem::replace(&mut last, b),
                    origin,
                    ring: ring.to_vec(),
                    doors: ix
                        .doors
                        .doors_of(b)
                        .map(|d| HouseDoor {
                            at: step(origin, ix.doors.doors[d as usize].pos),
                            flags: ix.doors.door_flags[d as usize],
                            addr: ix.doors.addr_of(d).into_owned(),
                            attach: ix.doors.attach_of(d).to_vec(),
                        })
                        .collect(),
                }
            })
            .collect();
        t.rails = rails.into_iter().map(|r| (r, ix.doors.rails[r as usize])).collect();
        t
    }
}
