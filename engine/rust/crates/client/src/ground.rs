//! The map in squares: every way, house and rail that touches a square is in its file, whole. Put together, the squares
//! that are loaded make a walking network whose nodes, ways and houses are in the order they have in the whole one.
use anyhow::{ensure, Context, Result};
use kante_core::{
    flat::{Arr, Aside, Strs},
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
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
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
#[derive(Serialize, Deserialize)]
pub struct Square {
    nodes: Arr<Node>,
    turns: Arr<u8>,
    ways: Arr<Way>,
    names: Strs,
    steps: Arr<LatLon>,
    /// Of the ways that have any, by their place in `ways`.
    hours: Vec<(u32, String)>,
    slopes: Arr<Slope>,
    long_dm: Arr<[u32; 2]>,
    stops: Arr<[u32; 2]>,
    houses: Arr<Block>,
    ring: Arr<[i16; 2]>,
    doors: Arr<BlockDoor>,
    addr: Arr<u8>,
    attach: Arr<DoorAttach>,
    rails: Arr<Rail>,
}
/// `edge.geom_off`: its first one in `steps`, which go on to the next way's; so in all of these.
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct Way {
    id: u32,
    edge: WalkEdge,
    way: u32,
    attr: u8,
    kerb: u8,
    mark: u8,
    /// 1: its points start and end at its nodes.
    ends: u8,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct Slope {
    way: u32,
    slope: EdgeSlope,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct Block {
    id: u32,
    origin: LatLon,
    ring: u32,
    doors: u32,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct BlockDoor {
    at: LatLon,
    flags: u32,
    addr: u32,
    attach: u32,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct Rail {
    id: u32,
    ends: [LatLon; 2],
}
kante_core::flat_struct!(Node: u32, LatLon, u8, u8, u16);
kante_core::flat_struct!(Way: u32, WalkEdge, u32, u8, u8, u8, u8);
kante_core::flat_struct!(Slope: u32, EdgeSlope);
kante_core::flat_struct!(Block: u32, LatLon, u32, u32);
kante_core::flat_struct!(BlockDoor: LatLon, u32, u32, u32);
kante_core::flat_struct!(Rail: u32, [LatLon; 2]);

/// Of the list `all`, those of the one at `i` of `of`.
fn part<'a, T, U>(all: &'a [T], of: &[U], i: usize, first: impl Fn(&U) -> u32) -> &'a [T] {
    &all[span(all.len(), of, i, first)]
}
fn span<U>(len: usize, of: &[U], i: usize, first: impl Fn(&U) -> u32) -> std::ops::Range<usize> {
    first(&of[i]) as usize..of.get(i + 1).map_or(len, |n| first(n) as usize)
}
fn of_way<T>(v: &[T], i: u32, way: impl Fn(&T) -> u32) -> Option<&T> {
    v.binary_search_by_key(&i, way).ok().map(|at| &v[at])
}
/// The items of all lists by their ids, each of which is in order already: `(id, list, place in it)`. An id that is in
/// several of them comes from the first and then from the others.
fn merged<'a, T: 'a>(
    lists: impl Iterator<Item = &'a [T]>,
    id: impl Fn(&T) -> u32 + 'a,
) -> impl Iterator<Item = (u32, u32, u32)> + 'a {
    use std::cmp::Reverse;
    let lists: Vec<&[T]> = lists.collect();
    let mut next: std::collections::BinaryHeap<_> =
        lists.iter().enumerate().filter_map(|(l, v)| Some(Reverse((id(v.first()?), l as u32, 0u32)))).collect();
    std::iter::from_fn(move || {
        let mut top = next.peek_mut()?;
        let Reverse((this, l, at)) = *top;
        match lists[l as usize].get(at as usize + 1) {
            Some(x) => *top = Reverse((id(x), l, at + 1)),
            None => drop(std::collections::binary_heap::PeekMut::pop(top)),
        }
        Some((this, l, at))
    })
}
/// The first of each id.
fn once(all: impl Iterator<Item = (u32, u32, u32)>) -> impl Iterator<Item = (u32, u32, u32)> {
    let mut last = None;
    all.filter(move |x| last.replace(x.0) != Some(x.0))
}

impl Tile {
    pub fn unpack(mut self) -> Result<Square> {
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
        // (every list of ids in order: `join` and `of_way` go by it)
        ensure!(
            self.nodes.is_sorted_by_key(|n| n.id)
                && self.edges.is_sorted_by_key(|e| e.id)
                && self.houses.is_sorted_by_key(|h| h.id)
                && self.rails.is_sorted_by_key(|r| r.0),
            "ids out of order"
        );
        let mut s = Square {
            steps: Arr::with_capacity(self.edges.iter().map(|e| e.steps.len()).sum()),
            ways: Arr::with_capacity(self.edges.len()),
            hours: Vec::new(),
            slopes: Arr::with_capacity(self.edges.iter().filter(|e| e.slope.is_some()).count()),
            long_dm: Arr::new(),
            ring: Arr::with_capacity(self.houses.iter().map(|h| h.ring.len()).sum()),
            doors: Arr::with_capacity(doors().count()),
            addr: Arr::with_capacity(doors().map(|d| d.addr.len()).sum()),
            attach: Arr::with_capacity(doors().map(|d| d.attach.len()).sum()),
            houses: Arr::with_capacity(self.houses.len()),
            nodes: self.nodes.into(),
            turns: self.turns.into(),
            names: self.names.into(),
            stops: self.stops.into_iter().map(|(s, e)| [s, e]).collect(),
            rails: self.rails.into_iter().map(|(id, ends)| Rail { id, ends }).collect(),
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
                ends: e.ends.into(),
            });
            s.steps.extend(e.steps);
            s.hours.extend(e.hours.map(|h| (i, h)));
            s.slopes.extend(e.slope.map(|slope| Slope { way: i, slope }));
            s.long_dm.extend(e.long_dm.map(|dm| [i, dm]));
        }
        for h in self.houses {
            s.houses.push(Block { id: h.id, origin: h.origin, ring: s.ring.len() as u32, doors: s.doors.len() as u32 });
            s.ring.extend(h.ring);
            for d in h.doors {
                s.doors.push(BlockDoor {
                    at: d.at,
                    flags: d.flags.into(),
                    addr: s.addr.len() as u32,
                    attach: s.attach.len() as u32,
                });
                s.addr.extend_from_slice(d.addr.as_bytes());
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
    edges: Arr<u32>,
    houses: Arr<[u32; 2]>,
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
        let [id, first] = *self.houses[..self.houses.partition_point(|h| h[1] <= at)].last()?;
        Some((id, at - first))
    }
    pub fn door_at(&self, (house, n): (u32, u32)) -> Option<u32> {
        self.houses.binary_search_by_key(&house, |h| h[0]).ok().map(|i| self.houses[i][1] + n)
    }
}

/// `aside`: where its large arrays lie.
pub fn join(tiles: &[&Square], ground: &Arc<Ground>, lifts: &(f32, Vec<f32>), aside: &Aside) -> Result<Joined> {
    let mut g = WalkGraph::default();
    let of = |f: fn(&Square) -> usize| tiles.iter().map(|t| f(t)).sum::<usize>();
    // `node_at`: of each square, one after the other, where its nodes are in `g`.
    let mut node_at = aside.room(of(|t| t.nodes.len()), 0u32);
    let first: Vec<u32> =
        tiles.iter().scan(0, |at, t| Some(std::mem::replace(at, *at + t.nodes.len() as u32))).collect();
    let most = of(|t| t.nodes.len());
    let (mut nodes, mut flags, mut attrs) = (aside.pour(most), aside.pour(most), aside.pour(most));
    let (mut turns_off, mut turns) = (aside.pour(most + 1), aside.pour(0));
    let (mut turns_at, mut last) = (vec![0u32; tiles.len()], None);
    // (looked at now and then: `Aside::check`)
    const NOW: usize = 1 << 14;
    for (id, tile, at) in merged(tiles.iter().map(|t| &t.nodes[..]), |n| n.id) {
        if nodes.len().is_multiple_of(NOW) {
            aside.check()?;
        }
        let t = tiles[tile as usize];
        let n = &t.nodes[at as usize];
        let off = &mut turns_at[tile as usize];
        if last.replace(id) != Some(id) {
            nodes.push(n.pos);
            flags.push(n.flags);
            attrs.push(n.attr);
            turns_off.push(turns.len() as u32);
            turns.extend_from_slice(&t.turns[*off as usize..][..n.turns as usize]);
        }
        *off += u32::from(n.turns);
        node_at[(first[tile as usize] + at) as usize] = nodes.len() as u32 - 1;
    }
    turns_off.push(turns.len() as u32);
    (g.nodes, g.node_flags, g.attrs.node) = (nodes.done(), flags.done(), attrs.done());
    let (turns_off, turns) = (turns_off.done(), turns.done());

    let edges = || once(merged(tiles.iter().map(|t| &t.ways[..]), |w| w.id));
    let most = of(|t| t.ways.len());
    let mut ids = Ids::default();
    let (mut edge_ids, mut geom) = (aside.pour(most), aside.pour(of(|t| t.steps.len()) + 2 * most));
    let (mut all, mut edge_way) = (aside.pour(most), aside.pour(most));
    let (mut attr, mut kerb) = (aside.pour(most), aside.pour(most));
    g.names.push("");
    let (mut names, mut marks) = (FxHashMap::<&str, u32>::from_iter([("", 0)]), Vec::with_capacity(most));
    for (i, (id, t, at)) in edges().enumerate() {
        if i.is_multiple_of(NOW) {
            aside.check()?;
        }
        let (tile, here) = (tiles[t as usize], first[t as usize]);
        let e = &tile.ways[at as usize];
        let name = tile.names.get(e.edge.name as usize).context("no such street name")?;
        let name = *names.entry(name).or_insert_with(|| {
            g.names.push(name);
            g.names.len() as u32 - 1
        });
        let (a, b, geom_off) =
            (node_at[(here + e.edge.a) as usize], node_at[(here + e.edge.b) as usize], geom.len() as u32);
        let mut p = g.nodes[a as usize];
        if e.ends == 1 {
            geom.push(p);
        }
        for &by in part(&tile.steps, &tile.ways, at as usize, |e| e.edge.geom_off) {
            p = after(p, by);
            geom.push(p);
        }
        if e.ends == 1 {
            geom.push(g.nodes[b as usize]);
        }
        edge_ids.push(id);
        all.push(WalkEdge { a, b, name, geom_off, ..e.edge });
        edge_way.push(e.way);
        attr.push(e.attr);
        kerb.push(e.kerb);
        if let Some((_, h)) = of_way(&tile.hours, at, |x| x.0) {
            g.attrs.edge_hours.push([i as u32, g.attrs.hours.len() as u32]);
            g.attrs.hours.push(h);
        }
        if let Some(&[_, dm]) = of_way(&tile.long_dm, at, |x| x[0]) {
            g.long_edge_len_dm.push([i as u32, dm]);
        }
        marks.push(e.mark);
    }
    drop((names, node_at));
    (ids.edges, g.geom, g.edges, g.edge_way) = (edge_ids.done(), geom.done(), all.done(), edge_way.done());
    (g.attrs.edge, g.attrs.kerb) = (attr.done(), kerb.done());
    let slopes = edges()
        .enumerate()
        .filter_map(|(i, (_, t, at))| Some((i as u32, of_way(&tiles[t as usize].slopes, at, |x| x.way)?.slope)));
    g.slopes = Slopes::from_sparse(ids.edges.len(), slopes, aside);

    crate::note("graph");
    let mut rails = aside.pour(of(|t| t.rails.len()));
    for (_, t, at) in once(merged(tiles.iter().map(|t| &t.rails[..]), |r| r.id)) {
        rails.push(tiles[t as usize].rails[at as usize].ends);
    }
    let mut d = Doors { rails: rails.done(), ..Default::default() };
    // (a few of them are in two squares)
    let (mut buildings, mut ring) = (aside.pour(of(|t| t.houses.len())), aside.pour(of(|t| t.ring.len())));
    let (mut doors, mut door_flags) = (aside.pour(of(|t| t.doors.len())), aside.pour(of(|t| t.doors.len())));
    let (mut attach, mut addrs) = (aside.pour(of(|t| t.attach.len())), aside.pour(0));
    let mut house_ids = aside.pour(of(|t| t.houses.len()));
    let (mut streets, mut addr) = (FxHashMap::default(), Vec::new());
    for (id, t, at) in once(merged(tiles.iter().map(|t| &t.houses[..]), |h| h.id)) {
        if house_ids.len().is_multiple_of(NOW) {
            aside.check()?;
        }
        let (t, at) = (tiles[t as usize], at as usize);
        let h = &t.houses[at];
        house_ids.push([id, doors.len() as u32]);
        buildings.push(DoorBuilding { origin: h.origin, ring_off: ring.len() as u32, door_off: doors.len() as u32 });
        ring.extend_from_slice(part(&t.ring, &t.houses, at, |h| h.ring));
        for i in span(t.doors.len(), &t.houses, at, |h| h.doors) {
            let x = &t.doors[i];
            doors.push(Door {
                pos: after(h.origin, x.at),
                addr_off: addrs.len() as u32,
                attach_off: attach.len() as u32,
            });
            door_flags.push(x.flags as u8);
            addr.clear();
            let of = std::str::from_utf8(part(&t.addr, &t.doors, i, |d| d.addr))?;
            Doors::encode_addr(of, &mut d.streets, &mut streets, &mut addr);
            addrs.extend_from_slice(&addr);
            for a in part(&t.attach, &t.doors, i, |d| d.attach) {
                attach.push(DoorAttach { edge: ids.edge_at(a.edge).unwrap_or(u32::MAX), ..*a });
            }
        }
    }
    drop(streets);
    (d.buildings, d.ring, d.doors) = (buildings.done(), ring.done(), doors.done());
    (d.door_flags, d.attach, d.addr) = (door_flags.done(), attach.done(), addrs.done());
    ids.houses = house_ids.done();
    let mut stops: Vec<(StopIdx, u32)> =
        tiles.iter().flat_map(|t| &t.stops).filter_map(|&[s, e]| Some((s, ids.edge_at(e)?))).collect();
    stops.sort_unstable();
    stops.dedup();
    crate::note("doors");
    aside.check()?;
    let mut doors = DoorIndex::new_in(d, aside);
    crate::note("doorindex");
    aside.check()?;
    doors.ground = Some(ground.clone());
    let walk = WalkRouter::part(Arc::new(g), ground.clone(), &marks, lifts.clone(), (&turns_off, &turns), aside);
    Ok(Joined { walk, doors, stops, ids })
}

#[cfg(not(target_arch = "wasm32"))]
pub mod cut {
    use super::*;
    use kante_core::ground::{cells, Cell, SIDES};
    use rayon::prelude::*;

    /// Squares with more ways than this are cut in four.
    const FULL: [usize; 3] = [2400, 2600, 2500];

    fn step(from: LatLon, to: LatLon) -> LatLon {
        LatLon { lat: to.lat - from.lat, lon: to.lon - from.lon }
    }
    fn quarters(b: &BBox, (x, y, side): Cell) -> impl Iterator<Item = Cell> {
        cells(b, side / 2).filter(move |c| (c.0.div_euclid(2), c.1.div_euclid(2)) == (x, y))
    }

    /// `each`: called with every square of the map and what is in it.
    pub fn cut(
        walk: &WalkRouter,
        doors: Option<&DoorIndex>,
        links: &LinkData,
        each: impl Fn(Cell, Tile) -> Result<()> + Sync,
    ) -> Result<Vec<Cell>> {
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
        let mut all: Vec<Cell> = bins.keys().chain(houses.keys()).chain(rails.keys()).copied().collect();
        all.sort_unstable();
        all.dedup();
        let none = Vec::new();
        all.par_iter().try_for_each(|c| {
            let ids = |m: &FxHashMap<Cell, Vec<u32>>| m.get(c).unwrap_or(&none).clone();
            each(*c, tile(walk, doors, &stops, ids(&bins), ids(&houses), ids(&rails)))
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
