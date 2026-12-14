//! Which caches in `data/built` still belong to their inputs: `built/manifest.json`, written by `kante build` and
//! read both by the build (which steps to run) and by the server (which caches to use).
//!
//! Each step of the build ([`STEPS`]) names its inputs and its outputs. When a step has run, each of its outputs gets
//! an entry: the schema it was written with, an id for that write (random), the file as written (its size and
//! modification time; none when the step made no such file, as the elevation step without a terrain model), and the
//! ids its inputs had when it ran. One rule, [`Manifest::check`], then says whether a step's outputs are still what it
//! would make:
//!
//! - every output has an entry of the schema this code reads, and the file is the one written: a cache written by
//!   anything else (a dev tool such as `link-run`, a copy that did not keep the times) has no entry or another size or
//!   time, and counts as stale;
//! - every cache it was built from is itself usable and has the id it had then (a cache built again has a new id, so
//!   what was built from the old one is stale);
//! - for the build only: every raw input (a file or folder under `data/`, known by its size and time) and build option
//!   is as it was.
//!
//! The steps' raw inputs in [`STEPS`] are Switzerland's (the paths every host has): an engine built for more regions
//! (`kante build --regions`, `kante_core::region`) reads the same steps with each further region's inputs added
//! ([`step_for`]), so that a file added to a region's table is an input of the steps that read its kind without a
//! line here. Built for Switzerland alone, a step is exactly the one in [`STEPS`] and the manifest what it was.
//!
//! The server applies the cache rules only: `raw/` may change under a running release (`deploy/refresh-data.sh`
//! fetches into the shared folder) without making its caches wrong, and a raw input added to a step since leaves
//! what it made usable. It also uses a cache of an older schema it still reads ([`READS_OLDER`]), which the build
//! makes again. Nothing is deserialised to decide.

use anyhow::{Context, Result};
use kante_core::region::{self, Kind, Region};
use kante_core::{DOORS_SCHEMA, EXTRACT_SCHEMA, LINKS_SCHEMA, SLOPES_SCHEMA, TIMETABLE_SCHEMA, TTINDEX_SCHEMA, WALKATTR_SCHEMA, WALKGRAPH_SCHEMA};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::borrow::Cow;
use std::path::{Path, PathBuf};

pub const MANIFEST: &str = "manifest.json";
/// Bumped when the manifest's own layout changes: one of another version is read as empty (everything stale).
const VERSION: u32 = 1;

pub const TIMETABLE: &str = "timetable.bin";
/// Read-in-place id lookup tables and conformal stop grid built from `timetable.bin`.
pub const TTINDEX: &str = "ttindex.bin";
pub const WALKGRAPH: &str = "walkgraph.bin";
pub const EXTRACT: &str = "osm-extract.bin";
pub const WALKATTR: &str = "walkattr.bin";
pub const DOORS: &str = "doors.bin";
pub const SLOPES: &str = "slopes.bin";
/// What the walk router derives from the graph, its attributes and slopes (kante_walk::WalkIndex), read in place.
pub const WALKINDEX: &str = "walkindex.bin";
/// Stop-anchored islands of the walk graph (kante_walk::WalkIslands), read in place at server start.
pub const WALKISLANDS: &str = "walkislands.bin";
/// Prebuilt RAPTOR routing tables derived from the timetable (kante_raptor::RaptorIndex), read in place.
pub const RAPTORINDEX: &str = "raptorindex.bin";
pub const LINKS: &str = "links.bin";
/// The rail/road network derived from the map extracts for shape matching (`kante_shapes::net::Net`), reused across timetable updates.
pub const SHAPES_NET: &str = "shapes-net.bin";
pub const SHAPES: &str = "shapes.bin";
pub const SEARCH: &str = "search.bin";
/// The app's platform tiles, one store (`kante_tiles`, docs/dach/tiles.md): stream T's.
pub const PLATFORM_TILES: &str = kante_tiles::platforms::FILE;

pub const GTFS: &str = "raw/gtfs/gtfs.zip";
pub const ATLAS: &str = "raw/atlas";
pub const PBF: &str = "raw/osm/switzerland-latest.osm.pbf";
/// Liechtenstein's extract, whole (optional): its stops, walks, doors and places.
pub const LI_PBF: &str = "raw/osm/liechtenstein-latest.osm.pbf";
/// The countries around, cut by `kante clip` to the parts round the timetable's stops (optional): a folder of
/// `*.osm.pbf` files, one per region.
pub const BORDER: &str = "raw/osm/border";
pub const REGISTER: &str = "raw/register/adr.csv.zip";
pub const DEM: &str = "raw/dem/swissaltiregio.tif";
/// The terrain model's URL (optional): the build reads the tiles it needs there in ranges, instead of the 10 GB file.
pub const DEM_URL: &str = "raw/dem/URL";
/// The heights of the terrain model the walks read (kante_elevation::store), kept by the build itself: neither an
/// input (the elevation step writes it) nor a cache (it outlives releases).
pub const TERRAIN: &str = "raw/dem/terrain.bin";
/// What each terrain model gave and which regions are timed flat (kante_elevation::step::Report), as JSON.
pub const TERRAIN_REPORT: &str = "terrain.json";
/// swisstopo's directory of localities and postcodes, and swissNAMES3D: the search's (optional, as the register is).
pub const LOCALITIES: &str = "raw/localities/plz.csv.zip";
pub const NAMES: &str = "raw/names/swissnames3d.csv.zip";
/// Wikidata's photos and logos for the search index (kante/scripts/wikidata-pictures.py); optional.
pub const WIKIDATA: &str = "raw/wikidata/pictures.tsv";
pub const WALK_BBOX: &str = "--walk-bbox";
pub const WITHOUT_REGISTER: &str = "--without-register";

/// What a step reads.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Input {
    /// A cache in `built/`, made by an earlier step.
    Cache(&'static str),
    /// A cache whose change leaves the output usable (the server says so) but stale for the build: the links keep the
    /// walking times of the slopes they were timed with until they are made again.
    Soft(&'static str),
    /// A file or folder under the data directory: only the build compares it.
    Raw(&'static str),
    /// A build option: only the build compares it.
    Opt(&'static str),
}

impl Input {
    pub fn name(&self) -> &'static str {
        match *self {
            Input::Cache(n) | Input::Soft(n) | Input::Raw(n) | Input::Opt(n) => n,
        }
    }
}

pub struct Step {
    pub name: &'static str,
    /// Borrowed from [`STEPS`]; owned where further regions add theirs ([`step_for`]).
    pub inputs: Cow<'static, [Input]>,
    /// (file in `built/`, schema)
    pub outputs: &'static [(&'static str, &'static str)],
}

use Input::*;

/// The build's steps, in the order they run (each after those it reads from).
pub const STEPS: &[Step] = &[
    Step { name: "timetable", inputs: Cow::Borrowed(&[Raw(GTFS), Raw(ATLAS)]), outputs: &[(TIMETABLE, TIMETABLE_SCHEMA)] },
    Step { name: "ttindex", inputs: Cow::Borrowed(&[Cache(TIMETABLE)]), outputs: &[(TTINDEX, TTINDEX_SCHEMA)] },
    Step {
        name: "osm",
        inputs: Cow::Borrowed(&[Raw(PBF), Raw(LI_PBF), Raw(BORDER), Opt(WALK_BBOX)]),
        outputs: &[(WALKGRAPH, WALKGRAPH_SCHEMA), (EXTRACT, EXTRACT_SCHEMA), (WALKATTR, WALKATTR_SCHEMA)],
    },
    Step {
        name: "doors",
        inputs: Cow::Borrowed(&[Cache(WALKGRAPH), Cache(EXTRACT), Cache(WALKATTR), Raw(PBF), Raw(LI_PBF), Raw(BORDER), Raw(REGISTER), Opt(WALK_BBOX), Opt(WITHOUT_REGISTER)]),
        outputs: &[(DOORS, DOORS_SCHEMA)],
    },
    Step { name: "elevation", inputs: Cow::Borrowed(&[Cache(WALKGRAPH), Raw(DEM), Raw(DEM_URL)]), outputs: &[(SLOPES, SLOPES_SCHEMA)] },
    Step {
        name: "walkindex",
        inputs: Cow::Borrowed(&[Cache(WALKGRAPH), Cache(WALKATTR), Cache(SLOPES)]),
        outputs: &[(WALKINDEX, kante_walk::WALKINDEX_SCHEMA)],
    },
    Step {
        name: "links",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Cache(WALKGRAPH), Cache(EXTRACT), Cache(WALKATTR), Soft(SLOPES)]),
        outputs: &[(LINKS, LINKS_SCHEMA), (WALKISLANDS, kante_walk::WALKISLANDS_SCHEMA)],
    },
    Step {
        name: "raptorindex",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Soft(LINKS)]),
        outputs: &[(RAPTORINDEX, kante_raptor::RAPTORINDEX_SCHEMA)],
    },
    Step {
        name: "shapes-net",
        inputs: Cow::Borrowed(&[Raw(PBF), Raw(LI_PBF), Raw(BORDER)]),
        outputs: &[(SHAPES_NET, kante_shapes::SHAPES_NET_SCHEMA)],
    },
    Step {
        name: "shapes",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Cache(SHAPES_NET)]),
        outputs: &[(SHAPES, kante_shapes::SHAPES_SCHEMA)],
    },
    Step {
        name: "search-places",
        inputs: Cow::Borrowed(&[Raw(PBF), Raw(LI_PBF), Raw(REGISTER), Raw(LOCALITIES), Raw(NAMES), Raw(WIKIDATA)]),
        outputs: &[(kante_search::PLACES_FILE, kante_search::PLACES_SCHEMA)],
    },
    Step {
        name: "search",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Cache(kante_search::PLACES_FILE)]),
        outputs: &[(SEARCH, kante_search::SEARCH_SCHEMA)],
    },
    // (stream T) the app's tiles from the timetable's stops; the links give floors where they have them
    Step { name: "tiles", inputs: Cow::Borrowed(&[Cache(TIMETABLE), Soft(LINKS)]), outputs: &[(PLATFORM_TILES, kante_tiles::platforms::SCHEMA)] },
];

/// Caches of an older schema the server still reads (without what the newer one adds); the build makes them again.
pub const READS_OLDER: &[(&str, &str)] = &[];

pub fn step(name: &str) -> &'static Step {
    STEPS.iter().find(|s| s.name == name).unwrap_or_else(|| panic!("no build step {name}"))
}

/// Which kinds of a region's raw inputs (`kante_core::region`) each step reads: the one place that says so. A step
/// not named reads none (it works from caches).
pub fn region_kinds(step: &str) -> &'static [Kind] {
    match step {
        "timetable" => &[Kind::Feeds, Kind::Registries],
        "osm" | "shapes-net" => &[Kind::Extracts],
        "doors" => &[Kind::Extracts, Kind::Registers],
        "elevation" => &[Kind::Terrain],
        // (the places of the search, made from the map and the registers; `search` itself joins caches)
        "search-places" => &[Kind::Extracts, Kind::Registers, Kind::Search],
        _ => &[],
    }
}

/// Step `name` as an engine for `regions` runs it: the step of [`STEPS`] (Switzerland's inputs, also when it is not
/// among the regions: its files are then absent, as any optional input may be), and after them the raw inputs of the
/// kinds the step reads ([`region_kinds`]) of every other region, in the regions' order.
pub fn step_for(name: &str, regions: &[&'static Region]) -> Step {
    let base = step(name);
    let mut inputs = base.inputs.clone();
    // Distinguish "de" from "ch,de" even when both sets of raw files are
    // present for steps that read only the selected regions' inputs.
    if matches!(name, "osm" | "doors" | "shapes-net" | "search-places") && !regions.iter().any(|r| r.id == region::DEFAULT) {
        inputs.to_mut().retain(|input| !matches!(input, Raw(_)));
    }
    for r in regions.iter().filter(|r| r.id != region::DEFAULT) {
        for kind in region_kinds(name) {
            for path in r.paths(*kind) {
                if !inputs.iter().any(|i| i.name() == path) {
                    inputs.to_mut().push(Raw(path));
                }
            }
        }
    }
    Step { name: base.name, inputs, outputs: base.outputs }
}

/// The step that writes `file`.
pub fn step_of(file: &str) -> Option<&'static Step> {
    STEPS.iter().find(|s| s.outputs.iter().any(|(f, _)| *f == file))
}

/// A file as written: its size and modification time.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Stamp {
    pub len: u64,
    pub secs: u64,
    pub nanos: u32,
}

impl Stamp {
    /// None when there is no such file.
    pub fn of(path: &Path) -> Option<Stamp> {
        let m = std::fs::metadata(path).ok()?;
        let t = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).unwrap_or_default();
        Some(Stamp { len: m.len(), secs: t.as_secs(), nanos: t.subsec_nanos() })
    }
}

/// What a raw input is now: a file's size and time, a folder's files' names, sizes and times, or `absent`.
pub fn path_id(path: &Path) -> String {
    let one = |s: Stamp| format!("{} {}.{:09}", s.len, s.secs, s.nanos);
    if path.is_dir() {
        let mut files: Vec<(String, Stamp)> = std::fs::read_dir(path)
            .map(|rd| rd.flatten().filter_map(|e| Some((e.file_name().to_string_lossy().into_owned(), Stamp::of(&e.path())?))).collect())
            .unwrap_or_default();
        files.sort_by(|a, b| a.0.cmp(&b.0));
        files.into_iter().map(|(n, s)| format!("{n} {}", one(s))).collect::<Vec<_>>().join("; ")
    } else {
        Stamp::of(path).map_or_else(|| "absent".to_string(), one)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Entry {
    schema: String,
    /// This write's id: what the outputs built from it record.
    id: String,
    /// None: the step made no such file (and there must be none).
    file: Option<Stamp>,
    /// Each input's id when the step ran (None: it had none, not being from `kante build`).
    inputs: BTreeMap<String, Option<String>>,
}

#[derive(Default, Serialize, Deserialize)]
struct Doc {
    version: u32,
    outputs: BTreeMap<String, Entry>,
}

/// Whether a step's outputs belong to their inputs.
#[derive(Debug, PartialEq, Eq)]
pub enum Check {
    Fresh,
    /// Usable, but these soft inputs changed since: the build makes them again.
    Usable(Vec<&'static str>),
    /// Not to be used; why.
    Stale(String),
}

impl Check {
    pub fn usable(&self) -> bool {
        !matches!(self, Check::Stale(_))
    }
}

pub struct Manifest {
    dir: PathBuf,
    doc: Doc,
}

impl Manifest {
    /// The manifest of the caches in `built` (an empty one when there is none, or it cannot be read).
    pub fn read(built: &Path) -> Manifest {
        let doc = std::fs::read(built.join(MANIFEST))
            .ok()
            .and_then(|b| serde_json::from_slice::<Doc>(&b).ok())
            .filter(|d| d.version == VERSION)
            .unwrap_or_default();
        Manifest { dir: built.to_path_buf(), doc }
    }

    fn save(&self) -> Result<()> {
        let path = self.dir.join(MANIFEST);
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(&self.doc)?).with_context(|| format!("write {}", tmp.display()))?;
        std::fs::rename(&tmp, &path)?;
        Ok(())
    }

    /// The rule. `outside` gives the raw inputs' and options' ids now; without it (the server) they are not compared.
    pub fn check(&self, step: &Step, outside: Option<&dyn Fn(&Input) -> String>) -> Check {
        let mut soft = Vec::new();
        for (file, schema) in step.outputs {
            let Some(e) = self.doc.outputs.get(*file) else {
                return Check::Stale(if self.dir.join(file).exists() {
                    format!("{file} was not written by `kante build`")
                } else {
                    format!("{file} is missing")
                });
            };
            let older_read = outside.is_none() && READS_OLDER.iter().any(|(f, s)| f == file && *s == e.schema);
            if e.schema != *schema && !older_read {
                return Check::Stale(format!("{file} was written as {}, not {schema}", e.schema));
            }
            let now = Stamp::of(&self.dir.join(file));
            if now != e.file {
                return Check::Stale(match (&e.file, now) {
                    (Some(_), None) => format!("{file} is missing"),
                    (Some(_), Some(_)) => format!("{file} was changed since `kante build` wrote it"),
                    (None, _) => format!("{file} was not written by `kante build`"),
                });
            }
            // (the server compares the caches a file was made from, not the raw inputs: one added since is no reason
            // not to use it)
            let compared = |i: &&Input| outside.is_some() || matches!(i, Cache(_) | Soft(_));
            if (outside.is_some() && e.inputs.len() != step.inputs.len()) || step.inputs.iter().filter(compared).any(|i| !e.inputs.contains_key(i.name())) {
                return Check::Stale(format!("{file} was built from other inputs than this build reads"));
            }
            for i in step.inputs.iter() {
                let n = i.name();
                let now = match i {
                    Cache(_) | Soft(_) => self.id_of(n).map(str::to_string),
                    Raw(_) | Opt(_) => match outside {
                        Some(f) => Some(f(i)),
                        None => continue,
                    },
                };
                let then = e.inputs.get(n).cloned().flatten();
                if then.is_some() && then == now {
                    continue;
                }
                match i {
                    Soft(_) => {
                        if !soft.contains(&n) {
                            soft.push(n)
                        }
                    }
                    Cache(_) if now.is_none() => return Check::Stale(format!("{file} was built from a {n} that is not usable")),
                    Cache(_) => return Check::Stale(format!("{file} was built from another {n}")),
                    Raw(_) | Opt(_) => return Check::Stale(format!("{n} changed since {file} was built")),
                }
            }
        }
        if soft.is_empty() {
            Check::Fresh
        } else {
            Check::Usable(soft)
        }
    }

    /// The check of the step that writes `file` (stale for a file no step writes), with the server's rules.
    pub fn check_file(&self, file: &str) -> Check {
        match step_of(file) {
            Some(s) => self.check(s, None),
            None => Check::Stale(format!("{file} is not made by `kante build`")),
        }
    }

    /// The id of the write `file` is, when it is usable (the server's rules).
    pub fn id_of(&self, file: &str) -> Option<&str> {
        if !self.check_file(file).usable() {
            return None;
        }
        self.doc.outputs.get(file).map(|e| e.id.as_str())
    }

    /// Whether `file`, usable, was written from a raw input `input` whose id then names `what` (a folder's files
    /// are named in its id: [`path_id`]).
    pub fn built_with(&self, file: &str, input: &str, what: &str) -> bool {
        self.id_of(file).is_some()
            && self.doc.outputs.get(file).and_then(|e| e.inputs.get(input)).and_then(|i| i.as_deref()).is_some_and(|i| i.contains(what))
    }

    /// Whether `file`, usable, was written from at least one present raw input in `paths`
    /// (recorded in `inputs` with a non-empty value other than `"absent"`).
    pub fn built_with_any<'a>(&self, file: &str, mut paths: impl Iterator<Item = &'a str>) -> bool {
        if self.id_of(file).is_none() {
            return false;
        }
        let Some(e) = self.doc.outputs.get(file) else { return false };
        paths.any(|p| e.inputs.get(p).and_then(|i| i.as_deref()).is_some_and(|i| !i.is_empty() && i != "absent"))
    }

    /// The ids `step`'s inputs have now: what [`Self::record`] takes once the step has run.
    pub fn inputs_now(&self, step: &Step, outside: &dyn Fn(&Input) -> String) -> BTreeMap<String, Option<String>> {
        step.inputs
            .iter()
            .map(|i| {
                let id = match i {
                    Cache(n) | Soft(n) => self.id_of(n).map(str::to_string),
                    Raw(_) | Opt(_) => Some(outside(i)),
                };
                (i.name().to_string(), id)
            })
            .collect()
    }

    /// Says that `step` has just written its outputs from inputs of these ids, and saves the manifest.
    pub fn record(&mut self, step: &Step, inputs: BTreeMap<String, Option<String>>) -> Result<()> {
        for (file, schema) in step.outputs {
            let entry = Entry { schema: schema.to_string(), id: new_id(), file: Stamp::of(&self.dir.join(file)), inputs: inputs.clone() };
            self.doc.outputs.insert(file.to_string(), entry);
        }
        self.doc.version = VERSION;
        self.save()
    }
}

fn new_id() -> String {
    let mut b = [0u8; 8];
    if getrandom::getrandom(&mut b).is_err() {
        // no randomness: the time, which is as good for telling one write from the next
        let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos() as u64;
        b = t.to_le_bytes();
    }
    b.iter().map(|x| format!("{x:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Dir(PathBuf);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    fn dir(tag: &str) -> Dir {
        let d = std::env::temp_dir().join(format!("kante-manifest-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        Dir(d)
    }

    /// Runs `name` as the build would: its outputs written (with `bytes`, or none), then recorded.
    fn build(m: &mut Manifest, name: &str, bytes: &str, raw: &dyn Fn(&Input) -> String) {
        let s = step(name);
        let inputs = m.inputs_now(s, raw);
        for (f, _) in s.outputs {
            let p = m.dir.join(f);
            if bytes.is_empty() {
                let _ = std::fs::remove_file(&p);
            } else {
                std::fs::write(&p, bytes).unwrap();
            }
        }
        m.record(s, inputs).unwrap();
    }

    fn stale(c: Check) -> String {
        match c {
            Check::Stale(why) => why,
            c => panic!("expected stale, got {c:?}"),
        }
    }

    #[test]
    fn a_rebuilt_timetable_makes_what_was_built_from_it_stale() {
        let d = dir("tt");
        let raw = |_: &Input| "same".to_string();
        let mut m = Manifest::read(&d.0);
        for s in STEPS {
            build(&mut m, s.name, "x", &raw);
        }
        for s in STEPS {
            assert_eq!(m.check(s, Some(&raw)), Check::Fresh, "{}", s.name);
        }
        // read back from disk: the same answers
        let m2 = Manifest::read(&d.0);
        assert_eq!(m2.check(step("search"), Some(&raw)), Check::Fresh);

        build(&mut m, "timetable", "xy", &raw);
        assert_eq!(m.check(step("timetable"), Some(&raw)), Check::Fresh);
        for name in ["ttindex", "search", "links", "shapes"] {
            assert!(stale(m.check(step(name), Some(&raw))).contains("another timetable.bin"), "{name}");
            assert!(!m.check(step(name), None).usable(), "the server does not use {name} either");
        }
        for name in ["osm", "doors", "elevation", "shapes-net", "search-places"] {
            assert_eq!(m.check(step(name), Some(&raw)), Check::Fresh, "{name}");
        }
        build(&mut m, "search", "x", &raw);
        assert_eq!(m.check(step("search"), Some(&raw)), Check::Fresh);
    }

    #[test]
    fn a_cache_written_by_anything_else_is_stale() {
        let d = dir("other");
        let raw = |_: &Input| "same".to_string();
        let mut m = Manifest::read(&d.0);
        // no manifest at all: everything stale, though the files are there
        for s in STEPS {
            for (f, _) in s.outputs {
                std::fs::write(d.0.join(f), "x").unwrap();
            }
        }
        for s in STEPS {
            assert!(stale(m.check(s, None)).contains("not written by `kante build`"));
        }
        for s in STEPS {
            build(&mut m, s.name, "x", &raw);
        }
        // a dev tool rewrites the search index (another size)
        std::fs::write(d.0.join(SEARCH), "from search-cli").unwrap();
        assert!(stale(m.check(step("search"), None)).contains("changed since"));
        // the walk graph rewritten: its siblings and everything built from it are not used
        std::fs::write(d.0.join(WALKGRAPH), "from osm-import").unwrap();
        assert_eq!(m.id_of(WALKATTR), None);
        for name in ["osm", "doors", "elevation", "links"] {
            assert!(!m.check(step(name), None).usable(), "{name}");
        }
        assert!(m.check(step("shapes"), None).usable());
    }

    #[test]
    fn raw_inputs_count_for_the_build_only() {
        let d = dir("raw");
        let mut m = Manifest::read(&d.0);
        let old = |_: &Input| "old".to_string();
        for s in STEPS {
            build(&mut m, s.name, "x", &old);
        }
        let new_pbf = |i: &Input| if *i == Raw(PBF) { "new".to_string() } else { "old".to_string() };
        for name in ["osm", "doors", "shapes-net", "search-places"] {
            assert!(stale(m.check(step(name), Some(&new_pbf))).contains(PBF), "{name}");
            assert_eq!(m.check(step(name), None), Check::Fresh, "the server keeps {name}");
        }
        assert_eq!(m.check(step("timetable"), Some(&new_pbf)), Check::Fresh);
    }


    #[test]
    fn slopes_are_soft_for_the_links_and_may_be_no_file() {
        let d = dir("soft");
        let raw = |_: &Input| "same".to_string();
        let mut m = Manifest::read(&d.0);
        for s in STEPS {
            // the elevation step without a terrain model: no slopes.bin
            build(&mut m, s.name, if s.name == "elevation" { "" } else { "x" }, &raw);
        }
        assert_eq!(m.check(step("elevation"), None), Check::Fresh);
        assert_eq!(m.check(step("links"), None), Check::Fresh);
        // a slopes.bin that appears from elsewhere is not one the step made
        std::fs::write(d.0.join(SLOPES), "x").unwrap();
        assert!(!m.check(step("elevation"), None).usable());
        // the slopes made again: the links still usable, but the build makes them again
        build(&mut m, "elevation", "slopes", &raw);
        assert_eq!(m.check(step("links"), None), Check::Usable(vec![SLOPES]));
        assert!(m.check(step("links"), None).usable());
    }

    /// Switzerland's region (`kante_core::region`) names the paths this file does: one description of today's
    /// inputs, said twice and held together here.
    #[test]
    fn switzerlands_region_names_the_steps_inputs() {
        use kante_core::region::CH;
        assert_eq!(CH.paths(Kind::Feeds), [GTFS]);
        assert_eq!(CH.paths(Kind::Registries), [ATLAS]);
        assert_eq!(CH.paths(Kind::Extracts), [PBF, LI_PBF, BORDER]);
        assert_eq!(CH.paths(Kind::Registers), [REGISTER]);
        assert_eq!(CH.paths(Kind::Terrain), [DEM, DEM_URL]);
        assert_eq!(CH.paths(Kind::Search), [LOCALITIES, NAMES, WIKIDATA]);
        // and every raw input of a step is of a kind the step is said to read
        for s in STEPS {
            let kinds: Vec<&str> = region_kinds(s.name).iter().flat_map(|k| CH.paths(*k)).collect();
            for i in s.inputs.iter() {
                if let Raw(p) = i {
                    assert!(kinds.contains(p), "{}: {p}", s.name);
                }
            }
        }
    }

    #[test]
    fn a_step_for_switzerland_alone_is_the_step() {
        let ch = region::parse(region::DEFAULT).unwrap();
        for s in STEPS {
            assert_eq!(step_for(s.name, &ch).inputs, s.inputs, "{}", s.name);
        }
    }

    #[test]
    fn further_regions_add_their_inputs_and_a_change_of_regions_is_stale() {
        let all = region::parse("ch,de,at").unwrap();
        let tt = step_for("timetable", &all);
        assert_eq!(tt.inputs[..2], [Raw(GTFS), Raw(ATLAS)]);
        for p in ["raw/de/gtfs/delfi.zip", "raw/de/registry/zhv.zip", "raw/at/gtfs/mvo-rail.zip", "raw/at/registry/mvo-stops.csv.zip"] {
            assert!(tt.inputs.contains(&Raw(p)), "{p}");
        }
        let de = region::parse("de").unwrap();
        let places = step_for("search-places", &de);
        assert!(!places.inputs.contains(&Raw(PBF)));
        assert!(places.inputs.contains(&Raw("raw/de/osm")));
        assert!(places.inputs.contains(&Raw("raw/de/search/pictures.tsv")));
        assert_eq!(step_for("search", &de).inputs, step("search").inputs);
        assert!(step_for("osm", &all).inputs.contains(&Raw("raw/de/osm")));
        assert!(!step_for("osm", &all).inputs.contains(&Raw("raw/de/gtfs/delfi.zip")));
        assert_eq!(step_for("links", &all).inputs, step("links").inputs);

        // built for Switzerland alone, then asked for three regions: the timetable is made again; the server, which
        // compares caches only, goes on using what there is
        let d = dir("regions");
        let raw = |_: &Input| "same".to_string();
        let mut m = Manifest::read(&d.0);
        for s in STEPS {
            build(&mut m, s.name, "x", &raw);
        }
        assert_eq!(m.check(step("timetable"), Some(&raw)), Check::Fresh);
        assert!(stale(m.check(&tt, Some(&raw))).contains("other inputs"));
        assert_eq!(m.check(&tt, None), Check::Fresh);
        // built for the three: fresh for the three, stale for Switzerland alone
        let inputs = m.inputs_now(&tt, &raw);
        m.record(&tt, inputs).unwrap();
        assert_eq!(m.check(&tt, Some(&raw)), Check::Fresh);
        assert!(stale(m.check(step("timetable"), Some(&raw))).contains("other inputs"));
    }

    #[test]
    fn a_folder_is_known_by_its_files() {
        let d = dir("path");
        assert_eq!(path_id(&d.0.join("missing")), "absent");
        std::fs::write(d.0.join("a.csv"), "1").unwrap();
        let one = path_id(&d.0);
        std::fs::write(d.0.join("b.csv"), "2").unwrap();
        assert_ne!(path_id(&d.0), one);
        assert!(path_id(&d.0.join("a.csv")).starts_with("1 "));
    }

    #[test]
    fn built_with_any_distinguishes_present_absent_and_empty_inputs() {
        let d = dir("built-any");
        let mut m = Manifest::read(&d.0);
        let all = region::parse("ch,de,at").unwrap();
        let osm = step_for("osm", &all);
        let raw = |i: &Input| match i.name() {
            "raw/osm/switzerland-latest.osm.pbf" => "100 1.0".into(),
            "raw/de/osm" => "de.osm.pbf 200 1.0".into(),
            "raw/at/osm" => String::new(), // empty folder
            _ => "absent".into(),
        };
        for (f, _) in osm.outputs {
            std::fs::write(d.0.join(f), b"x").unwrap();
        }
        let ins = m.inputs_now(&osm, &raw);
        m.record(&osm, ins).unwrap();
        assert!(m.built_with_any(WALKGRAPH, region::CH.extracts.iter().filter(|s| s.format != "pbf-cuts").map(|s| s.path)));
        assert!(m.built_with_any(WALKGRAPH, region::DE.extracts.iter().filter(|s| s.format != "pbf-cuts").map(|s| s.path)));
        assert!(!m.built_with_any(WALKGRAPH, region::AT.extracts.iter().filter(|s| s.format != "pbf-cuts").map(|s| s.path)));
    }
}
