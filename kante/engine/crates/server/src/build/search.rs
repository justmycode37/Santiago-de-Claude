//! Map files and address registers share the same spatial ownership.
//! The order of partitions is part of search address ids.
use anyhow::{Context, Result};
use kante_core::{region::Region, BBox, LatLon, Timetable};
use kante_link::register::{self, Kind};
use kante_search::{Official, RawData};
use std::{collections::BTreeMap, path::{Path, PathBuf}, sync::atomic::{AtomicU64, Ordering}};

/// Temporary directory for spilled multi-partition search build inputs; cleaned up on drop.
struct SpillDir(PathBuf);

impl SpillDir {
    fn create(parent: &Path) -> Result<Self> {
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let dir = parent.join(format!(".search-spill-{}-{}", std::process::id(), SEQ.fetch_add(1, Ordering::Relaxed)));
        std::fs::create_dir_all(&dir).with_context(|| format!("create {}", dir.display()))?;
        Ok(Self(dir))
    }
    fn raw(&self, i: usize) -> PathBuf { self.0.join(format!("raw-{i}.bin")) }
    fn off(&self, i: usize) -> PathBuf { self.0.join(format!("off-{i}.bin")) }
}

impl Drop for SpillDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

enum Partitions {
    Memory(std::vec::IntoIter<(RawData, Official)>),
    Spilled { dir: SpillDir, region: &'static Region, next: usize, count: usize },
}

impl Default for Partitions {
    fn default() -> Self {
        Self::Memory(Vec::new().into_iter())
    }
}

impl Partitions {
    fn next(&mut self) -> Result<Option<(RawData, Official)>> {
        match self {
            Self::Memory(it) => Ok(it.next()),
            Self::Spilled { dir, region, next, count } => {
                if *next >= *count {
                    return Ok(None);
                }
                let i = *next;
                *next += 1;
                let (raw_path, off_path) = (dir.raw(i), dir.off(i));
                let raw = RawData::load_spill(&raw_path)?;
                let _ = std::fs::remove_file(&raw_path);
                let off = Official::load_spill(&off_path, region)?;
                let _ = std::fs::remove_file(&off_path);
                Ok(Some((raw, off)))
            }
        }
    }
    #[cfg(test)]
    fn len(&self) -> usize {
        match self {
            Self::Memory(it) => it.len(),
            Self::Spilled { next, count, .. } => count.saturating_sub(*next),
        }
    }
}

struct Part {
    region: &'static Region,
    state: &'static str,
    maps: Vec<PathBuf>,
    registers: Vec<(Kind, PathBuf)>,
    cuts: Vec<[f64; 2]>,
}

impl Part {
    fn new(region: &'static Region, state: &'static str) -> Self {
        Self { region, state, maps: Vec::new(), registers: Vec::new(), cuts: Vec::new() }
    }
    fn count(&self) -> usize {
        self.cuts.len() + 1
    }
    // First north-east corner strictly above and to the right. Points
    // on a boundary belong to the next partition. The last takes the rest.
    fn owner(&self, p: LatLon) -> usize {
        self.cuts.iter().position(|&[east, north]| p.lat_deg() < north && p.lon_deg() < east).unwrap_or(self.cuts.len())
    }
    fn read(&self, data: &Path, spill_parent: Option<&Path>) -> Result<Partitions> {
        let [w, s, e, n] = self.region.bounds;
        let bounds = BBox::from_deg(s, w, n, e);
        let mut raw = kante_search::read_parts(&self.maps, (self.count() > 1).then_some(bounds), self.count(), |p| self.owner(p), self.region.search_policy.unnamed_services, &mut |l| eprintln!("   {l}"))?;
        // Multi-partition extracts (e.g. Germany's 8 strips): spill `RawData` to disk before reading
        // address registers so `RawData`, `Official` and assembly never coexist for all partitions at once.
        let spill = match (self.count() > 1, spill_parent) {
            (true, Some(parent)) => {
                let dir = SpillDir::create(parent)?;
                for i in (0..raw.len()).rev() {
                    let part = raw.pop().unwrap();
                    part.save_spill(&dir.raw(i))?;
                }
                Some(dir)
            }
            _ => None,
        };
        let empty = || {
            let mut off = Official::for_region(self.region, bounds);
            off.set_state(self.state);
            off
        };
        let mut official: Vec<_> = (0..self.count()).map(|_| empty()).collect();
        for (kind, path) in &self.registers {
            let res = register::for_each_of(*kind, path, Some(&bounds), |r| {
                let st = if r.canton.is_empty() { r.state } else { r.canton };
                official[self.owner(r.pos)].add_address(r.street, r.number, r.postcode, r.locality, r.municipality, st, r.pos);
            });
            let count = match res {
                Err(e) if self.region.search_policy.allow_register_failure => {
                    // A reader can discover a truncated file after delivering rows.
                    // Discard them before falling back to the map.
                    eprintln!("   warning: {}: {e:#}, using map addresses alone", path.display());
                    official.fill_with(empty);
                    break;
                }
                res => res.with_context(|| format!("read {}", path.display()))?,
            };
            for off in &mut official {
                off.register_loaded();
            }
            eprintln!("   {count} addresses from {}", path.display());
        }
        for (i, off) in official.iter_mut().enumerate() {
            for src in self.region.search {
                let path = data.join(src.path);
                let read = match src.format {
                    "wikidata-pictures" => continue,
                    "ch-localities" => off.read_localities(&path),
                    "swissnames3d" => off.read_names(&path, None),
                    other => anyhow::bail!("unsupported search input {other}"),
                };
                match read {
                    Ok(n) => eprintln!("   {n} {} from {}", src.id, path.display()),
                    Err(e) => eprintln!("   warning: {}: {e:#}", path.display()),
                }
            }
            if self.count() > 1 {
                off.retain_places(|p| self.owner(p) == i);
            }
        }
        if let Some(dir) = spill {
            let count = official.len();
            for i in (0..count).rev() {
                let off = official.pop().unwrap();
                off.save_spill(&dir.off(i))?;
            }
            return Ok(Partitions::Spilled { dir, region: self.region, next: 0, count });
        }
        Ok(Partitions::Memory(raw.into_iter().zip(official).collect::<Vec<_>>().into_iter()))
    }
}

fn state(region: &Region, path: &Path) -> &'static str {
    let file = path.file_name().unwrap_or_default().to_string_lossy();
    let stem = file.split('.').next().unwrap_or("").trim_end_matches("-latest");
    region.search_policy.file_groups.iter().find(|(_, names)| names.contains(&stem)).map_or("", |&(st, _)| st)
}

/// A small extract stays whole. Split a large one into one strip per
/// GiB of compressed input. A source with stable, non-uniform geographic
/// boundaries supplies its own cuts so address ids survive map updates.
fn cuts(region: &Region, bytes: u64) -> Vec<[f64; 2]> {
    let count = bytes.div_ceil(1 << 30);
    if count <= 1 {
        return Vec::new();
    }
    if !region.search_policy.large_map_cuts.is_empty() {
        return region.search_policy.large_map_cuts.to_vec();
    }
    let [_, south, _, north] = region.bounds;
    (1..count).map(|i| [f64::INFINITY, south + (north - south) * i as f64 / count as f64]).collect()
}

fn parts(data: &Path, regions: &[&'static Region]) -> Result<Vec<Part>> {
    let mut parts = Vec::new();
    for &region in regions {
        let mut groups = BTreeMap::new();
        for file in super::extracts_for(data, &[region], false) {
            let key = state(region, &file);
            groups.entry(key).or_insert_with(|| Part::new(region, key)).maps.push(file);
        }
        // An ungrouped map covers the whole region. Its registers must
        // follow the map's cuts, including registers named for a state.
        let whole = groups.contains_key("");
        if whole {
            let mut all = Part::new(region, "");
            for g in groups.into_values() {
                all.maps.extend(g.maps);
            }
            let mut bytes = 0;
            for p in &all.maps {
                bytes += p.metadata()?.len();
            }
            all.cuts = cuts(region, bytes);
            groups = BTreeMap::from([("", all)]);
        }
        for source in region.registers {
            let kind = Kind::of_format(source.format).with_context(|| format!("unsupported search register {}", source.format))?;
            for file in register::files(&data.join(source.path)) {
                let key = if whole { "" } else { state(region, &file) };
                groups.entry(key).or_insert_with(|| Part::new(region, key)).registers.push((kind, file));
            }
        }
        if groups.is_empty() {
            groups.insert("", Part::new(region, ""));
        }
        parts.extend(groups.into_values());
    }
    Ok(parts)
}

pub(super) fn build(data: &Path, output: &Path, regions: &[&'static Region]) -> Result<()> {
    let parts = parts(data, regions)?;
    let spill_parent = output.parent();
    let mut order = parts.iter().flat_map(|p| (0..p.count()).map(move |i| (p, i)));
    let mut pending = Partitions::default();
    kante_search::save_places(output, parts.iter().map(Part::count).sum(), |_| {
        let (part, i) = order.next().context("missing search input")?;
        if i == 0 {
            pending = part.read(data, spill_parent)?;
        }
        let (raw, off) = pending.next()?.context("missing search partition")?;
        let pictures = part.region.search.iter().find(|s| s.format == "wikidata-pictures").map(|s| data.join(s.path)).filter(|p| p.exists());
        eprintln!("   search {} {} part {}/{}: {:?}", part.region.id, part.state, i + 1, part.count(), part.maps);
        let ix = kante_search::build_from_map(&Timetable::default(), raw, &part.maps, &off, pictures.as_deref(), &mut |l| eprintln!("   {l}"));
        let st = ix.stats();
        eprintln!("   {} places, {} streets, {} houses, {} tokens; {} MB", st.places, st.streets, st.houses, st.tokens, st.heap_bytes >> 20);
        Ok(ix)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::region::{SearchPolicy, AT, DE};

    #[test]
    fn map_and_register_share_one_state() {
        for (map, reg, code) in [("berlin-latest.osm.pbf", "be.zip", "DE-BE"), ("nordrhein-westfalen-latest.osm.pbf", "nw.zip", "DE-NW"), ("freiburg-regbez-latest.osm.pbf", "bw.zip", "DE-BW")] {
            assert_eq!((state(&DE, Path::new(map)), state(&DE, Path::new(reg)), state(&AT, Path::new(map))), (code, code, ""));
        }
    }

    #[test]
    fn unlisted_region_uses_its_own_bounds_and_data() {
        static OTHER: Region = Region { id: "other", countries: &["zz"], bounds: [-10., 10., 10., 18.], search_policy: SearchPolicy::DEFAULT, ..AT };
        let mut p = Part::new(&OTHER, "");
        p.cuts = cuts(&OTHER, 1 << 30);
        assert_eq!(p.count(), 1);
        p.cuts = cuts(&OTHER, (1 << 30) + 1);
        assert_eq!((p.count(), p.owner(LatLon::from_deg(13.999, 0.)), p.owner(LatLon::from_deg(14., 0.))), (2, 0, 1));
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("missing-data");
        assert_eq!(parts(&dir, &[&OTHER]).unwrap()[0].read(&dir, None).unwrap().len(), 1);
    }

    #[test]
    fn multi_partition_spills_and_cleans_up_temp_files() {
        static OTHER: Region = Region { id: "other", countries: &["zz"], bounds: [-10., 10., 10., 18.], search_policy: SearchPolicy::DEFAULT, ..AT };
        let mut p = Part::new(&OTHER, "");
        p.cuts = cuts(&OTHER, (1 << 30) + 1);
        assert_eq!(p.count(), 2);
        let tmp = std::env::temp_dir().join(format!("kante-search-spill-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();
        let mut parts_iter = p.read(&tmp, Some(&tmp)).unwrap();
        assert_eq!(parts_iter.len(), 2);
        assert!(parts_iter.next().unwrap().is_some());
        assert!(parts_iter.next().unwrap().is_some());
        assert!(parts_iter.next().unwrap().is_none());
        drop(parts_iter);
        assert_eq!(std::fs::read_dir(&tmp).unwrap().count(), 0, "spill directory cleaned up on drop");
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn stable_address_ids_at_map_boundaries() {
        let mut p = Part::new(&DE, "");
        p.cuts = cuts(&DE, 4_902_536_754);
        assert_eq!(p.count(), 8);
        for (i, (lat, lon)) in [(49.59, 9.99), (49.59, 10.), (49.6000001, 7.99), (51.2000001, 7.99), (51.2, 8.), (51.2, 11.5), (52., 10.79), (52., 10.8000001)].into_iter().enumerate() {
            assert_eq!(p.owner(LatLon::from_deg(lat, lon)), i);
        }
        // These fixed-point coordinates round just below the decimal
        // cut in degrees. Preserve the owner used by existing address ids.
        assert_eq!((p.owner(LatLon::from_deg(49.6, 7.99)), p.owner(LatLon::from_deg(51.2, 7.99)), p.owner(LatLon::from_deg(52., 10.8))), (0, 2, 6));
    }
}
