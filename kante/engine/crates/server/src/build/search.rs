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
        std::fs::create_dir_all(&dir).with_context(|| format!("create {}", dir.display()))?; Ok(Self(dir))
    }
    fn path(&self, kind: &str, i: usize) -> PathBuf { self.0.join(format!("{kind}-{i}.bin")) }
}
impl Drop for SpillDir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

enum Partitions { Memory(std::vec::IntoIter<(RawData, Official)>), Spilled { dir: SpillDir, region: &'static Region, next: usize, count: usize } }
impl Default for Partitions { fn default() -> Self { Self::Memory(Vec::new().into_iter()) } }
impl Partitions {
    fn next(&mut self) -> Result<Option<(RawData, Official)>> {
        match self {
            Self::Memory(it) => Ok(it.next()),
            Self::Spilled { dir, region, next, count } => {
                if *next >= *count { return Ok(None); }
                let (rp, op) = (dir.path("raw", *next), dir.path("off", *next)); *next += 1;
                let (raw, off) = (RawData::load_spill(&rp)?, Official::load_spill(&op, region)?);
                let _ = std::fs::remove_file(&rp); let _ = std::fs::remove_file(&op); Ok(Some((raw, off)))
            }
        }
    }
    #[cfg(test)] fn len(&self) -> usize { match self { Self::Memory(it) => it.len(), Self::Spilled { next, count, .. } => count.saturating_sub(*next) } }
}

struct Part { region: &'static Region, state: &'static str, maps: Vec<PathBuf>, registers: Vec<(Kind, PathBuf)>, cuts: Vec<[f64; 2]> }
impl Part {
    fn new(region: &'static Region, state: &'static str) -> Self { Self { region, state, maps: Vec::new(), registers: Vec::new(), cuts: Vec::new() } }
    fn count(&self) -> usize { self.cuts.len() + 1 }
    // First north-east corner strictly above and to the right; boundary points go to the next partition.
    fn owner(&self, p: LatLon) -> usize { self.cuts.iter().position(|&[east, north]| p.lat_deg() < north && p.lon_deg() < east).unwrap_or(self.cuts.len()) }
    fn read(&self, data: &Path, spill_parent: Option<&Path>) -> Result<Partitions> {
        let [w, s, e, n] = self.region.bounds;
        let bounds = BBox::from_deg(s, w, n, e);
        let mut raw = kante_search::read_parts(&self.maps, (self.count() > 1).then_some(bounds), self.count(), |p| self.owner(p), self.region.search_policy.unnamed_services, &mut |l| eprintln!("   {l}"))?;
        // Multi-partition extracts (e.g. Germany's 8 strips): spill `RawData` before reading registers so partitions never coexist in RAM.
        let spill = if let (true, Some(parent)) = (self.count() > 1, spill_parent) {
            let dir = SpillDir::create(parent)?;
            for i in (0..raw.len()).rev() { raw.pop().unwrap().save_spill(&dir.path("raw", i))?; }
            Some(dir)
        } else { None };
        let empty = || { let mut off = Official::for_region(self.region, bounds); off.set_state(self.state); off };
        let mut official: Vec<_> = (0..self.count()).map(|_| empty()).collect();
        for (kind, path) in &self.registers {
            let res = register::for_each_of(*kind, path, Some(&bounds), |r| official[self.owner(r.pos)].add_address(r.street, r.number, r.postcode, r.locality, r.municipality, if r.canton.is_empty() { r.state } else { r.canton }, r.pos));
            let count = match res {
                // Discard partial rows from a truncated file before falling back to map addresses.
                Err(e) if self.region.search_policy.allow_register_failure => { eprintln!("   warning: {}: {e:#}, using map addresses alone", path.display()); official.fill_with(empty); break; }
                res => res.with_context(|| format!("read {}", path.display()))?,
            };
            for off in &mut official { off.register_loaded(); }
            eprintln!("   {count} addresses from {}", path.display());
        }
        for (i, off) in official.iter_mut().enumerate() {
            for src in self.region.search {
                let path = data.join(src.path);
                let read = match src.format { "wikidata-pictures" => continue, "ch-localities" => off.read_localities(&path), "swissnames3d" => off.read_names(&path, None), other => anyhow::bail!("unsupported search input {other}") };
                match read { Ok(n) => eprintln!("   {n} {} from {}", src.id, path.display()), Err(e) => eprintln!("   warning: {}: {e:#}", path.display()) }
            }
            if self.count() > 1 { off.retain_places(|p| self.owner(p) == i); }
        }
        if let Some(dir) = spill {
            let count = official.len();
            for i in (0..count).rev() { official.pop().unwrap().save_spill(&dir.path("off", i))?; }
            return Ok(Partitions::Spilled { dir, region: self.region, next: 0, count });
        }
        Ok(Partitions::Memory(raw.into_iter().zip(official).collect::<Vec<_>>().into_iter()))
    }
}

/// Group extract/register files by region state or split >1 GiB extracts into stable cuts.
fn state(region: &Region, path: &Path) -> &'static str {
    let file = path.file_name().unwrap_or_default().to_string_lossy();
    let stem = file.split('.').next().unwrap_or("").trim_end_matches("-latest");
    region.search_policy.file_groups.iter().find(|(_, names)| names.contains(&stem)).map_or("", |&(st, _)| st)
}
fn cuts(region: &Region, bytes: u64) -> Vec<[f64; 2]> {
    let count = bytes.div_ceil(1 << 30);
    if count <= 1 { return Vec::new(); }
    if !region.search_policy.large_map_cuts.is_empty() { return region.search_policy.large_map_cuts.to_vec(); }
    let [_, s, _, n] = region.bounds;
    (1..count).map(|i| [f64::INFINITY, s + (n - s) * i as f64 / count as f64]).collect()
}

fn parts(data: &Path, regions: &[&'static Region]) -> Result<Vec<Part>> {
    let mut parts = Vec::new();
    for &region in regions {
        let mut groups = BTreeMap::new();
        for file in super::extracts_for(data, &[region], false) {
            let key = state(region, &file); groups.entry(key).or_insert_with(|| Part::new(region, key)).maps.push(file);
        }
        // An ungrouped map covers the whole region: its registers must follow the map's cuts.
        let whole = groups.contains_key("");
        if whole {
            let mut all = Part::new(region, "");
            for g in groups.into_values() { all.maps.extend(g.maps); }
            let mut bytes = 0; for p in &all.maps { bytes += p.metadata()?.len(); }
            all.cuts = cuts(region, bytes); groups = BTreeMap::from([("", all)]);
        }
        for source in region.registers {
            let kind = Kind::of_format(source.format).with_context(|| format!("unsupported search register {}", source.format))?;
            for file in register::files(&data.join(source.path)) {
                let key = if whole { "" } else { state(region, &file) };
                groups.entry(key).or_insert_with(|| Part::new(region, key)).registers.push((kind, file));
            }
        }
        if groups.is_empty() { groups.insert("", Part::new(region, "")); }
        parts.extend(groups.into_values());
    }
    Ok(parts)
}

pub(super) fn build(data: &Path, output: &Path, regions: &[&'static Region]) -> Result<()> {
    let (parts, spill_parent, mut pending) = (parts(data, regions)?, output.parent(), Partitions::default());
    let mut order = parts.iter().flat_map(|p| (0..p.count()).map(move |i| (p, i)));
    kante_search::save_places(output, parts.iter().map(Part::count).sum(), |_| {
        let (part, i) = order.next().context("missing search input")?;
        if i == 0 { pending = part.read(data, spill_parent)?; }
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
    fn partitioning_state_groups_cuts_and_spills() {
        for (map, reg, code) in [("berlin-latest.osm.pbf", "be.zip", "DE-BE"), ("nordrhein-westfalen-latest.osm.pbf", "nw.zip", "DE-NW"), ("freiburg-regbez-latest.osm.pbf", "bw.zip", "DE-BW")] {
            assert_eq!((state(&DE, Path::new(map)), state(&DE, Path::new(reg)), state(&AT, Path::new(map))), (code, code, ""));
        }
        static OTHER: Region = Region { id: "other", countries: &["zz"], bounds: [-10., 10., 10., 18.], search_policy: SearchPolicy::DEFAULT, ..AT };
        let mut p = Part::new(&OTHER, "");
        p.cuts = cuts(&OTHER, 1 << 30); assert_eq!(p.count(), 1);
        p.cuts = cuts(&OTHER, (1 << 30) + 1);
        assert_eq!((p.count(), p.owner(LatLon::from_deg(13.999, 0.)), p.owner(LatLon::from_deg(14., 0.))), (2, 0, 1));
        let missing = Path::new(env!("CARGO_MANIFEST_DIR")).join("missing-data");
        assert_eq!(parts(&missing, &[&OTHER]).unwrap()[0].read(&missing, None).unwrap().len(), 1);
        // Multi-partition spill inside `save_places` (nested `flat::with_sink` / `with_source`) saves, reloads, and cleans up.
        let tmp = crate::state::testutil::Dir::new("search-spill");
        let (places_out, search_out) = (tmp.0.join(kante_search::PLACES_FILE), tmp.0.join("search.bin"));
        let mut pending = Partitions::default();
        kante_search::save_places(&places_out, p.count(), |i| {
            if i == 0 { pending = p.read(&tmp.0, Some(&tmp.0))?; assert_eq!(pending.len(), 2); }
            let (raw, off) = pending.next()?.unwrap();
            Ok(kante_search::build_from_map(&Timetable::default(), raw, &p.maps, &off, None, &mut |_| {}))
        }).unwrap();
        assert!(pending.next().unwrap().is_none());
        drop(pending);
        assert!(places_out.is_file() && std::fs::read_dir(&tmp.0).unwrap().count() == 1, "only search-places.bin left");
        kante_search::save_stations(&search_out, &Timetable::default()).unwrap();
        kante_search::load(&search_out).unwrap();
        // Stable DE address ids at fixed-point map boundaries.
        let mut de = Part::new(&DE, "");
        de.cuts = cuts(&DE, 4_902_536_754); assert_eq!(de.count(), 8);
        for (i, (lat, lon)) in [(49.59, 9.99), (49.59, 10.), (49.6000001, 7.99), (51.2000001, 7.99), (51.2, 8.), (51.2, 11.5), (52., 10.79), (52., 10.8000001)].into_iter().enumerate() { assert_eq!(de.owner(LatLon::from_deg(lat, lon)), i); }
        assert_eq!((de.owner(LatLon::from_deg(49.6, 7.99)), de.owner(LatLon::from_deg(51.2, 7.99)), de.owner(LatLon::from_deg(52., 10.8))), (0, 2, 6));
    }
}
