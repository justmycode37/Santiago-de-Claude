//! How high a way lies where it is not on the land: on a bridge, on the floor of a tunnel, on a rope. For all
//! that goes along it, and for what is built for it. The files are read in crates/works and crates/scenery; where rails go deep
//! under a hill is known in crates/tunnel.
use crate::camera::{lon_lat, TileId};
use crate::land::Eye;
use glam::DVec2;
use kante_scenery::cable::{self, Hung, Lanes};
use kante_scenery::landmark::List;
use kante_tunnel::{Net, Portal, Track};
use kante_works::shore::Shores;
use kante_works::{bridge, tunnel, Goes, Rect};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
use std::cell::RefCell;
use std::collections::hash_map::Entry;

/// All that is built for ways round a place.
#[derive(Serialize, Deserialize)]
pub(crate) struct Works {
    pub bridges: bridge::Index,
    pub tunnels: tunnel::Index,
    floors: tunnel::Floors,
    /// Quays and retaining walls.
    pub shores: Shores,
    cables: cable::Index,
    /// The openings of covered bridges.
    pub mouths: bridge::Mouths,
    /// Of the bridges and covered bridges that a landmark stands for: their whole numbers (`kante_house::tile::key`) by how
    /// `kante_works` knows them; and where the decks of their models end.
    pub modelled: FxHashMap<u32, u64>,
    pub ends: FxHashMap<(u32, usize), bridge::ModelEnd>,
    /// Where the land is lower than the map has it, for a landmark (`dug::Ask`).
    pub lowered: Vec<(f64, Vec<DVec2>)>,
}
/// Tiles of this zoom, some 27 km wide. What is built there is a part of `FILE`, which apps/ios/scripts/make-works.py makes of
/// bridges.bin, tunnels.bin, shores.bin and walls.bin.
const REGION: u8 = 10;
const FILE: &str = "app:map/works.bin";
/// The first of these tiles and how many there are, to the east and to the south; and the bytes before the first part: a sum of the
/// four files, and where each part ends.
const FIRST: [u32; 2] = [528, 356];
const SIZE: [u32; 2] = [14, 10];
const HEAD: usize = 4 + 4 * (SIZE[0] * SIZE[1]) as usize;
/// The file's head on its way: no region is this tile.
const TABLE: TileId = TileId { z: 0, x: 0, y: 0 };
const BESIDES: [&str; 3] = ["app:map/cableways.bin", "app:map/bridge-mouths.txt", "app:landmarks/landmarks.json"];
/// Metres beside a region what it has besides.
const ROOM: f64 = 400.;
/// How many are kept.
const KEPT: usize = 8;
/// Metres a cabin's way on the map may be beside its rope.
const BESIDE: f64 = 40.;
/// Metres behind a tunnel's mouth that are drawn as they are (`kante_works::tunnel`).
const OPEN: f64 = 36.;

#[derive(Default)]
pub(crate) struct Ways {
    /// Where the first region's part of the file begins, and where each ends; empty: there is no file.
    table: Option<Vec<u32>>,
    /// By region; nothing: nothing is built there.
    works: FxHashMap<TileId, Option<Works>>,
    /// The regions in sight, the nearest first; and those before them that are kept.
    seen: Vec<TileId>,
    /// How high the ways before the mouths of a tunnel are, in this frame.
    mouths: RefCell<FxHashMap<(bool, usize), Vec<Option<f64>>>>,
    /// How many came.
    pub came: u32,
    /// The cableways (`Cable::id`) for which the host has a line of its own on the ground, and whether they are closed.
    pub lifts: FxHashMap<u32, bool>,
}

/// How much is there of the ropes of a cableway for which the host has a line of its own: from afar that line lies on the land
/// and the ropes are not there, from near it is the other way round. (Those of drag lifts are seen from nearer only.)
pub(crate) fn hangs(zoom: f64, is_slim: bool) -> f64 {
    let t = crate::world::ramp(zoom, if is_slim { [15.5, 16.] } else { [13.5, 14.] });
    t * t * (3. - 2. * t)
}

/// Which part of the file a region has, if it is one.
fn part(id: TileId) -> Option<usize> {
    let [x, y] = [id.x.checked_sub(FIRST[0])?, id.y.checked_sub(FIRST[1])?];
    (x < SIZE[0] && y < SIZE[1]).then_some((y * SIZE[0] + x) as usize)
}

/// It runs where the tiles are built.
pub(crate) fn read(id: TileId, files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let [Some(part), besides @ ..] = files else { return None };
    let [cables, mouths, landmarks] = besides else { return Some(part.clone()) };
    let mut rest = &part[..];
    let mut next = || {
        let (long, all) = rest.split_first_chunk::<4>()?;
        let (one, all) = all.split_at_checked(u32::from_le_bytes(*long) as usize)?;
        rest = all;
        Some(one).filter(|f| !f.is_empty())
    };
    let [bridges, tunnels, quays, walls] = [next(), next(), next(), next()];
    let landmarks = landmarks.as_deref().unwrap_or_default();
    let stood_for = List::read(landmarks).map(|l| l.landmarks).unwrap_or_default();
    let keys = stood_for.iter().flat_map(|l| &l.replaces).map(|id| kante_house::tile::key(id));
    let lowered = stood_for.iter().flat_map(|l| &l.ground).map(|g| (g.max, g.polygon.clone()));
    let lowered = lowered.filter(|(_, r)| r.first().is_some_and(|p| TileId::at(kante_works::mercator(*p), id.z) == id));
    let lowered: Vec<_> = lowered.collect();
    let mut modelled: FxHashMap<u32, u64> = keys.map(|k| ((k >> 16) as u32, k)).collect();
    let mut bridges = bridge::Index::new(bridges.and_then(bridge::File::read).unwrap_or_default());
    bridges.unchain(&modelled.keys().copied().collect());
    let bridges = bridges.region([id.z.into(), id.x, id.y], ROOM);
    let mut mouths = bridge::Mouths::read(&mouths.as_deref().map(String::from_utf8_lossy).unwrap_or_default());
    mouths.0.retain(|square, _| bridges.cells.contains_key(square));
    let here: FxHashSet<u32> = bridges.file.pieces.iter().map(|p| p.id).collect();
    let houses: FxHashSet<u32> = mouths.0.values().flatten().map(|m| m.house).collect();
    modelled.retain(|id, _| here.contains(id) || houses.contains(id));
    let mut ends = bridge::ModelEnd::read(landmarks);
    ends.retain(|(id, _), _| here.contains(id));
    let (corner, side) = id.square();
    let middle = corner + side / 2.;
    let tunnels = tunnel::Index::new(tunnels.and_then(tunnel::File::read).unwrap_or_default());
    let tunnels = tunnels.round(middle, side / 2. / kante_works::metre(middle.y) + ROOM);
    let floors = tunnel::Floors::new(&tunnels.file);
    let mut shores = Shores::default();
    for (file, is_dry) in [(quays, false), (walls, true)] {
        file.and_then(|f| shores.read(f, is_dry));
    }
    let shores = shores.round(middle, side / 2. / kante_works::metre(middle.y) + ROOM);
    let cables = cables.as_deref().and_then(cable::File::read).unwrap_or_default();
    let part = Rect { low: corner, high: corner + side }.wider(ROOM * kante_works::metre(middle.y));
    let cables = cable::Index::new(&cables).within(&part);
    bincode::serialize(&Works { bridges, tunnels, floors, shores, cables, mouths, modelled, ends, lowered }).ok()
}

impl Ways {
    pub fn take(&mut self, id: TileId, bytes: Option<&[u8]>) {
        if id == TABLE {
            let head = bytes.filter(|b| b.len() == HEAD).unwrap_or_default().chunks_exact(4);
            let ends = head.skip(1).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]));
            self.table = Some([HEAD as u32].into_iter().chain(ends).collect());
            return;
        }
        self.came += 1;
        self.works.insert(id, bytes.and_then(|b| bincode::deserialize(b).ok()));
    }
    /// Begins a frame. - Returns: what is to be made (`World::make_of`), of which files.
    pub fn step(&mut self, cells: &[TileId]) -> Vec<(TileId, Vec<String>)> {
        self.mouths.get_mut().clear();
        let mut seen = vec![];
        for r in cells.iter().filter(|c| c.z > REGION).map(|c| c.up_to(REGION)).chain(self.seen.drain(..)) {
            if !seen.contains(&r) && seen.len() < KEPT {
                seen.push(r);
            }
        }
        self.works.retain(|r, _| seen.contains(r));
        self.seen = seen;
        let Some(table) = &self.table else {
            return self.seen.first().map(|_| (TABLE, vec![format!("{FILE}#0-{HEAD}")])).into_iter().collect();
        };
        let mut out = vec![];
        for r in &self.seen {
            if let Entry::Vacant(works) = self.works.entry(*r) {
                match part(*r).and_then(|k| Some((table.get(k)?, table.get(k + 1)?))).filter(|(from, to)| from < to) {
                    Some((from, to)) => {
                        let files = [format!("{FILE}#{from}-{to}")].into_iter().chain(BESIDES.map(String::from));
                        out.push((*r, files.collect()));
                    }
                    None => drop(works.insert(None)),
                }
            }
        }
        out
    }
    /// Which cableway a line of the host's is (`Cable::id`), and whether it is seen from nearer than others.
    pub fn lift(&self, line: &[DVec2]) -> Option<(u32, bool)> {
        self.at(line[line.len() / 2])?.cables.lift(line).map(|c| (c.id, c.kind.is_slim()))
    }
    /// Those round a place.
    pub fn at(&self, p: DVec2) -> Option<&Works> {
        self.works.get(&TileId::at(p, REGION))?.as_ref()
    }
}

impl Eye<'_> {
    /// Metres above the sea of what carries one who goes along here, as it is drawn: the floor of a short tunnel, else a deck, else
    /// the land. `None`: that is not known, or the map is flat.
    /// - `p`: web mercator, 0…1. `toward`: where it goes, metres east and north, of any length: what only crosses there is another
    ///   way; zero: not known
    pub fn way(&self, p: DVec2, toward: DVec2, goes: Goes) -> Option<f64> {
        let land = self.ground(p);
        let Some(Works { bridges, floors, .. }) = self.ways().and_then(|w| w.at(p)) else { return land };
        let at = DVec2::from(lon_lat(p));
        if let Some(floor) = floors.floor(at, toward, goes) {
            return Some(floor);
        }
        let Some(spot) = bridges.carries(goes.over(), at, toward) else { return land };
        let deck = bridges.height(&spot, at, &|q| self.ground(kante_works::mercator(q)));
        Some(land.map_or(deck, |l| l + (deck - l) * crate::world::rise(self)))
    }
    /// The same of what goes on rails (`Track::of` its mode), which may be deep under a hill.
    pub fn rail(&self, p: DVec2, toward: DVec2, track: Track) -> Option<f64> {
        self.inside(p, track).or_else(|| self.way(p, toward, Goes::Rail))
    }
    /// The way at each place of a line, web mercator, that are so many metres from each other: it is in a long tunnel of a road if it
    /// goes in at one mouth and comes out of the other, where `way` alone cannot tell it from a street over that.
    pub fn along(&self, places: &[DVec2], step: f64, goes: Goes) -> Vec<Option<f64>> {
        let mut regions: Vec<_> = places.iter().map(|p| TileId::at(*p, REGION)).collect();
        regions.dedup();
        let degrees: Vec<DVec2> = places.iter().map(|p| lon_lat(*p).into()).collect();
        let works = regions.iter().filter_map(|r| self.ways()?.works.get(r)?.as_ref()).filter(|_| goes == Goes::Road);
        let inside: Vec<_> = works.map(|w| w.floors.through(&degrees, step)).collect();
        let last = places.len().saturating_sub(1);
        let one = |(k, p): (usize, &DVec2)| {
            let toward = (places[(k + 1).min(last)] - places[k.saturating_sub(1)]) * DVec2::new(1., -1.);
            inside.iter().find_map(|i| i[k]).or_else(|| self.way(*p, toward, goes))
        };
        places.iter().enumerate().map(one).collect()
    }
    /// Where a cabin hangs that goes along here (`cable::Index::hung`), as far as the map is tilted and its ropes are there:
    /// from its place on the flat map it goes over to its rope. `None`: no rope is known there, or the map is flat.
    pub fn rope(&self, p: DVec2, toward: DVec2) -> Option<Hung> {
        let ways = self.ways()?;
        let hung = ways.at(p)?.cables.hung(p, toward, BESIDE)?;
        let there = if ways.lifts.contains_key(&hung.line) { hangs(self.camera.zoom, false) } else { 1. };
        let (land, share) = (self.ground(p)?, crate::world::tilted(self) * there);
        (share > 0.).then(|| Hung { place: p.lerp(hung.place, share), sea: land + (hung.sea - land) * share, ..hung })
    }
    /// Where cabins go over a part of the land, for what grows there. `None`: that is not known yet.
    pub fn lanes(&self, part: &Rect) -> Option<Lanes<'_>> {
        Some(self.ways()?.at((part.low + part.high) / 2.)?.cables.lanes(part))
    }
    /// How high rails lie in a tunnel. `None`: in none.
    fn inside(&self, p: DVec2, track: Track) -> Option<f64> {
        let (net, at, ways, ground) = (Net::all(track), lon_lat(p), self.ways()?, self.ground(p)?);
        let (tunnel, portals) = net.portals(at)?;
        let mut mouths = ways.mouths.borrow_mut();
        let known = mouths.entry((track == Track::Tram, tunnel)).or_insert_with(|| {
            let way = |m: &Portal| self.way(kante_works::mercator(m.at.into()), m.toward.into(), Goes::Rail);
            portals.iter().map(way).collect()
        });
        // (the land before a mouth far away may never come: then that one is as high as the land here, and the rails under it)
        let known: Vec<_> = known.iter().map(|z| z.unwrap_or(ground)).collect();
        net.height(at, &known, Some(ground), OPEN)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::camera::mercator;
    use crate::houses::tests::{Town, STYLE};
    use crate::land::Land;

    /// `FILE` is what make-works.py makes of the four files as they are now, and each of its parts is where the head says.
    #[test]
    fn works_are_those_of_their_sources() {
        let folder = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/");
        let get = |name: &str| std::fs::read(format!("{folder}{name}.bin")).unwrap();
        let mut sum = flate2::Crc::new();
        ["bridges", "tunnels", "shores", "walls"].iter().for_each(|name| sum.update(&get(name)));
        let file = get("works");
        assert_eq!(file[..4], sum.sum().to_le_bytes(), "run apps/ios/scripts/make-works.py");
        let mut ways = Ways::default();
        ways.take(TABLE, Some(&file[..HEAD]));
        let table = ways.table.unwrap();
        assert!(table.is_sorted() && table[table.len() - 1] as usize == file.len());
    }

    /// The rails on a bridge in Zug, the road under it, and the rails under the hill between two stations of Zürich.
    #[test]
    fn a_way_lies_on_its_deck_and_in_its_tunnel() {
        let Some(mut town) = Town::over(mercator(8.51651, 47.17995), 418, STYLE, |_| None) else { return };
        town.rest();
        let (map, bare, east) = (&town.map, Land::default(), DVec2::new(0.97, -0.24));
        let eye = |land| Eye::new(&map.camera, Some(land));
        let (here, on) = (map.camera.middle, eye(&map.land));
        let near = |z: Option<f64>, to: f64| z.is_some_and(|z| (z - to).abs() < 0.5);
        assert!(
            near(on.way(here, east.perp(), Goes::Rail), 424.5) && near(on.rail(here, east.perp(), Track::Train), 424.5)
        );
        assert!(near(on.way(here, east, Goes::Road), 418.) && near(on.way(here, DVec2::ZERO, Goes::Road), 418.));
        assert!(eye(&bare).way(here, east, Goes::Rail).is_none());

        // (where the way before one of its mouths is not known yet it is taken for one on the land)
        let deep = mercator(8.54709, 47.30319);
        town.map.camera.middle = deep;
        town.rest();
        let on = Eye::new(&town.map.camera, Some(&town.map.land));
        let z = on.rail(deep, DVec2::Y, Track::Train);
        assert!(near(on.ground(deep), 418.) && z.is_some_and(|z| (400. ..413.).contains(&z)), "{z:?}");
    }
}
