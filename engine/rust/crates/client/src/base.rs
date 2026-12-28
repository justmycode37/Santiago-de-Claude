//! The timetable of the whole country, and what of the map is needed before any part of it is.
use anyhow::{ensure, Result};
#[cfg(not(target_arch = "wasm32"))]
use kante_answer::file::put;
use kante_answer::file::{get, get_steps, get_vec, put_steps, In, Out};
use kante_core::ground::Cell;
use kante_core::*;
use kante_search::{near::NearCatalog, shards};
use kante_shapes::Shapes;
use serde::{Deserialize, Serialize};

/// `lifts`: of the whole walking network, see `WalkRouter::part`. `trips`: `Timetable::trips_fingerprint`.
#[derive(Serialize, Deserialize)]
pub struct Map {
    pub cells: Vec<Cell>,
    pub lifts: (f32, Vec<f32>),
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub trips: u64,
    pub near: Option<NearCatalog>,
    pub text: Option<shards::Catalog>,
}

pub struct Base {
    pub map: Map,
    pub tt: Timetable,
    pub links: kante_answer::state::StopLinks,
    pub paths: Footpaths,
    pub shapes: Shapes,
}
/// The file `base`, and of which release it is.
pub fn read(data: &[u8]) -> Result<(u64, Base)> {
    kante_answer::file::read(data, 0, |r| {
        Ok(Base {
            map: get(r)?,
            tt: get_timetable(r)?,
            links: get_links(r)?,
            paths: get_footpaths(r)?,
            shapes: get_shapes(r)?,
        })
    })
}

#[cfg(not(target_arch = "wasm32"))]
pub fn put_timetable(w: &mut Out, tt: &Timetable) -> Result<()> {
    let mut rest = tt.clone();
    (rest.trips, rest.trip_times, rest.times) = Default::default();
    (rest.strings, rest.stop_patterns) = Default::default();
    put(w, &rest)?;
    // The words of the trips without their ids, in the order they are first used in.
    let (mut words, mut at) = (vec![""], rustc_hash::FxHashMap::<&str, u32>::from_iter([("", 0)]));
    let mut of = |i: StrIdx| {
        let s = tt.str(i);
        *at.entry(s).or_insert_with(|| {
            words.push(s);
            words.len() as u32 - 1
        }) as i32
    };
    let (heads, names): (Vec<i32>, Vec<i32>) = tt.trips.iter().map(|t| (of(t.headsign), of(t.short_name))).unzip();
    put(w, &words)?;
    put_steps(w, tt.trips.iter().map(|t| t.service as i32))?;
    for col in [heads, names] {
        put_steps(w, col.into_iter())?;
    }
    put_steps(w, tt.trips.iter().map(|t| i32::from(t.headway_s) << 8 | i32::from(t.flags)))?;
    put_steps(w, tt.trip_times.iter().map(|t| t.off as i32))?;
    put_steps(w, tt.trip_times.iter().map(|t| t.start))?;
    put_steps(w, tt.times.iter().copied())?;
    let ids = trip_ids::TripIds::encode((0..tt.trips.len() as u32).map(|t| tt.str(tt.trips[t as usize].gtfs_id)));
    put(w, &(&ids.templates, &ids.literal))?;
    for col in [&ids.keys, &ids.numbers] {
        put_steps(w, col.iter().map(|&v| i32::from(v)))?;
    }
    Ok(())
}

pub fn get_timetable(r: &mut In) -> Result<Timetable> {
    let mut tt: Timetable = get(r)?;
    tt.strings = get::<Vec<String>>(r)?.into();
    let none = Trip {
        pattern: 0,
        service: 0,
        headsign: 0,
        short_name: 0,
        gtfs_id: 0,
        sjyid: 0,
        headway_s: 0,
        flags: 0,
        pad: 0,
    };
    let mut trips = get_vec(r, |service| Trip { service: service as u32, ..none })?;
    let n = trips.len();
    get_steps(r, n, |i, v| trips[i].headsign = v as u32)?;
    get_steps(r, n, |i, v| trips[i].short_name = v as u32)?;
    get_steps(r, n, |i, v| (trips[i].headway_s, trips[i].flags) = ((v >> 8) as u16, v as u8))?;
    let mut times = get_vec(r, |off| TripTimes { off: off as u32, start: 0 })?;
    ensure!(times.len() == n, "times cut short");
    get_steps(r, n, |i, v| times[i].start = v)?;
    tt.times = get_vec(r, |t| t)?.into();
    let (templates, literal) = get(r)?;
    let (keys, numbers) = (get_vec(r, |v| v as u16)?, get_vec(r, |v| v as u16)?);
    ensure!(keys.len() == n && numbers.len() == n, "ids cut short");
    tt.ids =
        Some(std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys: keys.into(), numbers: numbers.into() }));
    let mut cursor = tt.stop_pattern_off.to_vec();
    tt.stop_patterns = vec![(0, 0); tt.pattern_stops.len()];
    for (p, pat) in tt.patterns.iter().enumerate() {
        for t in &mut trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize] {
            t.pattern = p as u32;
        }
        for i in 0..pat.n_stops {
            let at = &mut cursor[tt.pattern_stops[pat.stops_off as usize + i as usize] as usize];
            tt.stop_patterns[*at as usize] = (p as u32, i);
            *at += 1;
        }
    }
    (tt.trips, tt.trip_times) = (trips.into(), times.into());
    Ok(tt)
}

/// Where the boarding points join the walking network. Which edge that is comes with the map.
#[cfg(not(target_arch = "wasm32"))]
pub fn put_links(w: &mut Out, l: &LinkData) -> Result<()> {
    put(w, &l.links.iter().map(|&l| FlatStopLink { osm_id: 0, snap_edge: u32::MAX, ..l }).collect::<Vec<_>>())?;
    put(w, &l.side_strings)
}
pub fn get_links(r: &mut In) -> Result<kante_answer::state::StopLinks> {
    Ok(kante_answer::state::StopLinks { links: get(r)?, side_strings: get(r)? })
}

pub fn put_footpaths(w: &mut Out, f: &Footpaths) -> Result<()> {
    put_steps(w, f.off.iter().map(|&v| v as i32))?;
    put_steps(w, f.edges.iter().map(|e| e.to as i32))?;
    put_steps(w, f.edges.iter().map(|e| i32::from(e.var_m)))?;
    put_steps(w, f.edges.iter().map(|e| i32::from(e.fix_s)))
}
pub fn get_footpaths(r: &mut In) -> Result<Footpaths> {
    let off = get_vec(r, |v| v as u32)?;
    let mut edges = get_vec(r, |to| FootpathEdge { to: to as u32, var_m: 0, fix_s: 0 })?;
    let n = edges.len();
    get_steps(r, n, |i, v| edges[i].var_m = v as u16)?;
    get_steps(r, n, |i, v| edges[i].fix_s = v as u16)?;
    Ok(Footpaths { off: off.into(), edges: edges.into(), ..Default::default() })
}

/// The lines the vehicles run along, without their points (`kante_shapes::Block`).
#[cfg(not(target_arch = "wasm32"))]
pub fn put_shapes(w: &mut Out, s: &Shapes) -> Result<()> {
    for col in [&s.pattern_shape, &s.shape_off, &s.shape_hops] {
        put_steps(w, col.iter().map(|&v| v as i32))?;
    }
    put(w, &(&s.relation, &s.hop_kind, &s.hop_m))
}
pub fn get_shapes(r: &mut In) -> Result<Shapes> {
    let mut col = || Ok::<_, anyhow::Error>(flat::Arr::from(get_vec(r, |v| v as u32)?));
    let (pattern_shape, shape_off, shape_hops) = (col()?, col()?, col()?);
    let (relation, hop_kind, hop_m) = get(r)?;
    Ok(Shapes { pattern_shape, shape_off, shape_hops, relation, hop_kind, hop_m, ..Default::default() })
}

/// The base unpacked in a file, on a phone: its large arrays are read where they lie, which takes none of the app's own memory and no time.
#[cfg(not(target_arch = "wasm32"))]
pub mod kept {
    use super::*;
    use std::path::Path;

    /// One more with every change to how any of it is laid out.
    const LAYOUT: u32 = 1;
    type Ids<'a> = (
        &'a Vec<(String, String)>,
        &'a std::collections::BTreeMap<u32, String>,
        &'a flat::Arr<u16>,
        &'a flat::Arr<u16>,
    );

    fn schema(release: u64) -> String {
        format!("app-{}-{LAYOUT}-{release:016x}", crate::FORMAT)
    }
    pub fn write(path: &Path, release: u64, b: &Base) -> Result<()> {
        let ids = b.tt.ids.as_ref().map(|i| (&i.templates, &i.literal, &i.keys, &i.numbers));
        let ids: Option<Ids> = ids;
        save(
            path,
            release,
            &(&b.map, &b.tt, ids, (&b.links.links, &b.links.side_strings), &b.paths, (&b.shapes, &b.shapes.hop_m)),
        )
    }
    /// (half of one on a full disk would only take what is left of it)
    fn save<T: Serialize>(path: &Path, release: u64, value: &T) -> Result<()> {
        io::save(path, &schema(release), value).inspect_err(|_| {
            let _ = std::fs::remove_file(path.with_extension("tmp"));
        })
    }
    pub fn read(path: &Path, release: u64) -> Result<Base> {
        type Kept = (
            Map,
            Timetable,
            Option<(Vec<(String, String)>, std::collections::BTreeMap<u32, String>, flat::Arr<u16>, flat::Arr<u16>)>,
            (flat::Arr<FlatStopLink>, flat::Strs),
            Footpaths,
            (Shapes, flat::Arr<f32>),
        );
        let (map, mut tt, ids, (links, side_strings), paths, (mut shapes, hop_m)): Kept =
            io::load(path, &schema(release))?;
        shapes.hop_m = hop_m;
        tt.ids = ids.map(|(templates, literal, keys, numbers)| {
            std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys, numbers })
        });
        Ok(Base { map, tt, links: kante_answer::state::StopLinks { links, side_strings }, paths, shapes })
    }
    /// The same for the walks between stops that only some questions need.
    pub fn footpaths(path: &Path, release: u64, f: Footpaths) -> Footpaths {
        let of = schema(release);
        let read = || io::load(path, &of);
        read().or_else(|_| save(path, release, &f).and_then(|()| read())).unwrap_or(f)
    }
}
