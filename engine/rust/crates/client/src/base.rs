//! The timetable of the whole country, and what of the map is needed before any part of it is.
use anyhow::{ensure, Result};
use kante_answer::file::{get, put, put_steps, In, Out};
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

pub fn read_of(data: &[u8], release: u64) -> Result<Base> {
    let (own, base) = read(data)?;
    ensure!(own == release, "a file of another release");
    Ok(base)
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

/// A column of numbers as an array, settled while it is read (`Arr::settled`).
fn get_arr<T: flat::Flat>(r: &mut In, of: impl Fn(i32) -> T) -> Result<flat::Arr<T>> {
    let len = get::<usize>(r)?;
    ensure!(len as u64 <= (512 << 20) / size_of::<T>() as u64, "too long a column");
    let (mut last, mut wrong) = (0i32, None);
    let steps = std::iter::from_fn(|| {
        // (it ends with the first that cannot be read, however many it says there are)
        let step = get::<i32>(r).map_err(|e| wrong = Some(e)).ok()?;
        last = last.wrapping_add(step);
        Some(of(last))
    });
    let all = flat::Arr::settled(Exactly(len, steps));
    match wrong {
        Some(e) => Err(e),
        None => Ok(all?),
    }
}
/// So many of them.
struct Exactly<I>(usize, I);
impl<I: Iterator> Iterator for Exactly<I> {
    type Item = I::Item;
    fn next(&mut self) -> Option<I::Item> {
        self.0 = self.0.checked_sub(1)?;
        self.1.next()
    }
    fn size_hint(&self) -> (usize, Option<usize>) {
        (self.0, Some(self.0))
    }
}
impl<I: Iterator> ExactSizeIterator for Exactly<I> {}

/// A column that waits for those beside it, as small as in the file.
struct Column(Vec<u8>, usize);
impl Column {
    fn get(r: &mut In) -> Result<Column> {
        let (len, mut steps) = (get::<usize>(r)?, Vec::new());
        for _ in 0..len {
            put(&mut steps, &get::<i32>(r)?)?;
        }
        steps.shrink_to_fit();
        Ok(Column(steps, len))
    }
    fn read(self) -> impl ExactSizeIterator<Item = i32> {
        let (mut at, mut last) = (std::io::Cursor::new(self.0), 0i32);
        (0..self.1).map(move |_| {
            last = last.wrapping_add(get(&mut at).expect("a step that was put there"));
            last
        })
    }
}

/// Each large array is settled at the latest when it is whole (`Arr::settle`): where a file is made of this, hardly
/// more than one of them is in memory at a time.
pub fn get_timetable(r: &mut In) -> Result<Timetable> {
    let mut tt: Timetable = get(r)?;
    let mut words = flat::Strs::new();
    for _ in 0..get::<usize>(r)? {
        words.push(get::<String>(r)?);
    }
    tt.strings = words.settle()?;
    let columns = [Column::get(r)?, Column::get(r)?, Column::get(r)?, Column::get(r)?];
    let n = columns[0].1;
    ensure!(columns.iter().all(|c| c.1 == n), "trips cut short");
    let next = |c: &mut dyn Iterator<Item = i32>| c.next().unwrap_or(0);
    let [mut services, mut heads, mut names, mut rides] = columns.map(Column::read);
    let after = tt.patterns.iter().try_fold(0, |at, p| (p.trips_off == at).then(|| at + p.n_trips));
    ensure!(after == Some(n as u32), "trips in another order than their patterns");
    let mut patterns = tt.patterns.iter().zip(0..).flat_map(|(p, i)| std::iter::repeat_n(i, p.n_trips as usize));
    tt.trips = flat::Arr::settled((0..n).map(move |_| {
        let pattern = patterns.next().unwrap_or(0);
        let (service, headsign, short_name, ride) =
            (next(&mut services) as u32, next(&mut heads) as u32, next(&mut names) as u32, next(&mut rides));
        let (headway_s, flags) = ((ride >> 8) as u16, ride as u8);
        Trip { pattern, service, headsign, short_name, gtfs_id: 0, sjyid: 0, headway_s, flags, pad: 0 }
    }))?;
    let (offs, starts) = (Column::get(r)?, Column::get(r)?);
    ensure!(offs.1 == n && starts.1 == n, "times cut short");
    tt.trip_times =
        flat::Arr::settled(offs.read().zip(starts.read()).map(|(off, start)| TripTimes { off: off as u32, start }))?;
    tt.times = get_arr(r, |t| t)?;
    let (templates, literal) = get(r)?;
    let (keys, numbers) = (get_arr(r, |v| v as u16)?, get_arr(r, |v| v as u16)?);
    ensure!(keys.len() == n && numbers.len() == n, "ids cut short");
    tt.ids = Some(std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys, numbers }));
    let mut cursor = tt.stop_pattern_off.to_vec();
    let mut stop_patterns = vec![(0, 0); tt.pattern_stops.len()];
    for (p, pat) in tt.patterns.iter().enumerate() {
        for i in 0..pat.n_stops {
            let at = &mut cursor[tt.pattern_stops[pat.stops_off as usize + i as usize] as usize];
            stop_patterns[*at as usize] = (p as u32, i);
            *at += 1;
        }
    }
    tt.stop_patterns = flat::Arr::from(stop_patterns).settle()?;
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
    let off = get_arr(r, |v| v as u32)?;
    let (to, var_m, fix_s) = (Column::get(r)?, Column::get(r)?, Column::get(r)?);
    ensure!(var_m.1 == to.1 && fix_s.1 == to.1, "columns of different lengths");
    let edges =
        flat::Arr::settled(to.read().zip(var_m.read().zip(fix_s.read())).map(|(to, (var_m, fix_s))| FootpathEdge {
            to: to as u32,
            var_m: var_m as u16,
            fix_s: fix_s as u16,
        }))?;
    Ok(Footpaths { off, edges, ..Default::default() })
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
    let mut col = || get_arr(r, |v| v as u32);
    let (pattern_shape, shape_off, shape_hops) = (col()?, col()?, col()?);
    let (relation, hop_kind, hop_m) = get(r)?;
    Ok(Shapes { pattern_shape, shape_off, shape_hops, relation, hop_kind, hop_m, ..Default::default() })
}

/// The base unpacked in a file, on a phone: its large arrays are read where they lie, which takes none of the app's own memory.
#[cfg(not(target_arch = "wasm32"))]
pub mod kept {
    use super::*;
    use anyhow::Context;
    use std::fs::File;
    use std::io::Read;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

    /// One more with every change to how any of it is laid out, and to what `read` above makes of the file `base`.
    const LAYOUT: u32 = 3;
    type Kept = (
        Map,
        Timetable,
        flat::Arr<(PatternIdx, u16)>,
        Option<(Vec<(String, String)>, std::collections::BTreeMap<u32, String>, flat::Arr<u16>, flat::Arr<u16>)>,
        (flat::Arr<FlatStopLink>, flat::Strs),
        Footpaths,
        (Shapes, flat::Arr<f32>),
    );

    fn schema(path: &Path, release: u64) -> String {
        let what = path.file_stem().unwrap_or_default().to_string_lossy();
        format!("app-{what}-{}-{LAYOUT}-{:?}-{release:016x}", crate::FORMAT, flat::PAIR)
    }
    /// Every other content has another one.
    fn sum(mut file: &File) -> Result<u64> {
        let mut block = Vec::with_capacity(1 << 20);
        let (mut lanes, mut len) = ([1u64, 2, 3, 4], 0u64);
        let mix = |h: u64, w: u64| (h ^ w).rotate_left(23).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        loop {
            block.clear();
            let n = file.by_ref().take(1 << 20).read_to_end(&mut block)?;
            block.resize(n.next_multiple_of(32), 0);
            for w in block.chunks_exact(32) {
                for (h, w) in lanes.iter_mut().zip(w.chunks_exact(8)) {
                    *h = mix(*h, u64::from_le_bytes(w.try_into()?));
                }
            }
            len += n as u64;
            if n < 1 << 20 {
                return Ok(lanes.into_iter().fold(len, mix));
            }
        }
    }
    /// The files that this process has read from end to end, as they were then. An app opens them again and again, and one
    /// that is still the same needs no second look: they are never written to under their own names, only replaced as a
    /// whole (another inode), and whatever else writes to one changes its time or its length. A new process looks again.
    #[cfg(unix)]
    static SEEN: std::sync::Mutex<std::collections::BTreeMap<PathBuf, [i64; 5]>> =
        std::sync::Mutex::new(std::collections::BTreeMap::new());
    #[cfg(unix)]
    fn stamp(file: &File) -> Result<[i64; 5]> {
        use std::os::unix::fs::MetadataExt;
        let m = file.metadata()?;
        Ok([m.dev() as i64, m.ino() as i64, m.size() as i64, m.mtime(), m.mtime_nsec()])
    }
    #[cfg(unix)]
    fn is_seen(path: &Path, file: &File) -> bool {
        stamp(file).is_ok_and(|now| SEEN.lock().unwrap().get(path) == Some(&now))
    }
    #[cfg(not(unix))]
    fn is_seen(_: &Path, _: &File) -> bool {
        false
    }
    /// Checked as a whole before anything in it is believed: what is mapped is read as it lies there.
    /// It is then read from the same open file, whatever has its name by then. What is noted of it stays for as long as
    /// the program: not to be called in `flat::apart`.
    pub fn open(path: &Path) -> Result<File> {
        let mut file = File::open(path)?;
        if !is_seen(path, &file) {
            #[cfg(unix)]
            let before = stamp(&file)?;
            let known = std::fs::read(path.with_extension("sum"))?;
            ensure!(known == sum(&file)?.to_le_bytes(), "damaged");
            std::io::Seek::rewind(&mut file)?;
            #[cfg(unix)]
            SEEN.lock().unwrap().insert(path.to_owned(), before);
        }
        Ok(file)
    }
    fn load<T: serde::de::DeserializeOwned>(file: &File, path: &Path, release: u64) -> Result<T> {
        io::load_from(file, path, &schema(path, release))
    }
    /// `data`: the file `base`. Unpacked piece by piece into the new file, never all of it in memory.
    /// What it returns reads its arrays from there already.
    pub fn write(path: &Path, release: u64, data: &[u8]) -> Result<Base> {
        let kept = save(path, release, || -> Result<Kept> {
            let Base { map, mut tt, links, paths, mut shapes } = super::read_of(data, release)?;
            let ids = tt.ids.take().and_then(std::sync::Arc::into_inner);
            let ids = ids.map(|i| (i.templates, i.literal, i.keys, i.numbers));
            let (at_stops, hop_m) = (std::mem::take(&mut tt.stop_patterns), std::mem::take(&mut shapes.hop_m));
            Ok((map, tt, at_stops, ids, (links.links, links.side_strings), paths, (shapes, hop_m)))
        })?;
        Ok(base_of(kept))
    }
    /// Under a name of its own until it is whole and on the disk: what another engine has mapped is never written to.
    fn save<T: Serialize>(path: &Path, release: u64, make: impl FnOnce() -> Result<T>) -> Result<T> {
        static TIMES: AtomicU32 = AtomicU32::new(0);
        let folder = path.parent().context("no folder")?;
        let (mine, n) = (format!("{}-", std::process::id()), TIMES.fetch_add(1, Relaxed));
        let left = |f: &PathBuf| f.extension().is_some_and(|x| x == "part" || x == "tmp");
        // (of an app that ended while it wrote)
        for f in std::fs::read_dir(folder).into_iter().flatten().flatten().map(|f| f.path()).filter(left) {
            if !f.file_name().is_some_and(|n| n.to_string_lossy().starts_with(&mine)) {
                let _ = std::fs::remove_file(f);
            }
        }
        let part = folder.join(format!("{mine}{n}.part"));
        let write = || -> Result<T> {
            let value = io::save_made(&part, &schema(path, release), make)?;
            let file = File::options().read(true).write(true).open(&part)?;
            file.sync_all()?;
            let sum = sum(&file)?;
            std::fs::rename(&part, path)?;
            std::fs::write(path.with_extension("sum"), sum.to_le_bytes())?;
            // (it was read from end to end just now)
            #[cfg(unix)]
            SEEN.lock().unwrap().insert(path.to_owned(), stamp(&file)?);
            Ok(value)
        };
        // (half of one on a full disk would only take what is left of it)
        write().inspect_err(|_| {
            for f in [part.with_extension("tmp"), part.clone()] {
                let _ = std::fs::remove_file(f);
            }
        })
    }
    /// `file`: of `open`.
    pub fn read(file: &File, path: &Path, release: u64) -> Result<Base> {
        load(file, path, release).map(base_of)
    }
    fn base_of(kept: Kept) -> Base {
        let (map, mut tt, at_stops, ids, (links, side_strings), paths, (mut shapes, hop_m)) = kept;
        (tt.stop_patterns, shapes.hop_m) = (at_stops, hop_m);
        tt.ids = ids.map(|(templates, literal, keys, numbers)| {
            std::sync::Arc::new(trip_ids::TripIds { templates, literal, keys, numbers })
        });
        Base { map, tt, links: kante_answer::state::StopLinks { links, side_strings }, paths, shapes }
    }
    /// The same for the walks between stops that only some questions need.
    pub fn footpaths(path: &Path, release: u64, make: impl Fn() -> Result<Footpaths>) -> Result<Footpaths> {
        let read = || load(&open(path)?, path, release);
        read().or_else(|_| save(path, release, &make).and_then(|_| read())).or_else(|_| make())
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn walks(to: u32) -> Footpaths {
            let edges = vec![FootpathEdge { to, var_m: 70, fix_s: 9 }; 2];
            Footpaths { off: vec![0, 1, 2].into(), edges: edges.into(), ..Default::default() }
        }
        fn first(f: &Footpaths) -> (bool, u32, usize) {
            (f.edges.is_mapped(), f.edges[0].to, f.edges.len())
        }

        #[test]
        fn what_is_damaged_or_another_file_is_made_anew() {
            let folder = std::env::temp_dir().join(format!("kante-kept-{}", std::process::id()));
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join("1-0.part"), "of an app that ended").unwrap();
            let (few, free) = (folder.join("few.kept"), folder.join("step-free.kept"));
            let one = footpaths(&few, 7, || Ok(walks(1))).unwrap();
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!folder.join("1-0.part").exists());
            // What is there is used, whatever else is offered.
            assert_eq!(first(&footpaths(&few, 7, || Ok(walks(2))).unwrap()), (true, 1, 2));
            // One byte of it.
            let mut bytes = std::fs::read(&few).unwrap();
            let at = bytes.windows(4).position(|w| w == [1, 0, 0, 0]).unwrap();
            std::fs::remove_file(&few).unwrap();
            bytes[at] = 5;
            std::fs::write(&few, &bytes).unwrap();
            assert_eq!(first(&footpaths(&few, 7, || Ok(walks(3))).unwrap()), (true, 3, 2));
            // (the same length, and at the same place on the disk)
            let kept = few.with_extension("kept");
            footpaths(&few, 7, || Ok(walks(3))).unwrap();
            let mut file = std::fs::File::options().write(true).open(&kept).unwrap();
            std::io::Write::write_all(&mut file, &bytes).unwrap();
            file.set_modified(std::time::UNIX_EPOCH).unwrap();
            drop(file);
            assert_eq!(first(&footpaths(&few, 7, || Ok(walks(9))).unwrap()), (true, 9, 2));
            // Cut short.
            std::fs::File::options().write(true).open(&kept).unwrap().set_len(bytes.len() as u64 - 40).unwrap();
            assert_eq!(first(&footpaths(&few, 7, || Ok(walks(3))).unwrap()), (true, 3, 2));
            // Another release; another file under its name.
            assert_eq!(first(&footpaths(&few, 8, || Ok(walks(4))).unwrap()), (true, 4, 2));
            footpaths(&free, 8, || Ok(walks(6))).unwrap();
            for x in ["kept", "sum"] {
                std::fs::rename(free.with_extension(x), few.with_extension(x)).unwrap();
            }
            assert_eq!(first(&footpaths(&few, 8, || Ok(walks(4))).unwrap()), (true, 4, 2));
            // The one that was open all the time.
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!std::fs::read_dir(&folder).unwrap().flatten().any(|f| f.path().extension().unwrap() == "part"));
            // One that cannot be made leaves nothing; without a folder they are in memory.
            assert!(footpaths(&few, 9, || anyhow::bail!("no")).is_err());
            assert!(!std::fs::read_dir(&folder).unwrap().flatten().any(|f| f.path().extension().unwrap() == "tmp"));
            std::fs::remove_dir_all(&folder).unwrap();
            std::fs::write(&folder, "not a folder").unwrap();
            assert_eq!(first(&footpaths(&few, 9, || Ok(walks(5))).unwrap()), (false, 5, 2));
            std::fs::remove_file(folder).unwrap();
        }
    }
}
