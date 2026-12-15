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
//! [`STEPS`] names the caches and options a step reads. Its raw inputs are those of the regions the engine is built
//! for (`kante build --regions`, `kante_core::region`), of the kinds the step reads ([`region_inputs`]): the build
//! checks and records a step with them ([`step_for`]), so that a file added to a region's table is an input of the
//! steps that read its kind without a line here, and a build for other regions on the same data is one from other
//! inputs: every step that reads regions runs again.
//!
//! The server applies the cache rules only: `raw/` may change under a running release (`deploy/refresh-data.sh`
//! fetches into the shared folder) without making its caches wrong, and a raw input added to a step since leaves
//! what it made usable. Nothing is deserialised to decide.

use anyhow::{Context, Result};
use kante_core::region::Region;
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
/// The regions' public and school holidays and where each holds (`kante_core::holidays::Holidays`).
pub const HOLIDAYS: &str = "holidays.bin";
/// The stops' fare zones of the regions' zone networks (`kante_core::fares::Fares`).
pub const FARES: &str = "fares.bin";
/// The app's platform tiles, one store (`kante_tiles`, kante/docs/ARCHITECTURE.md, "kante-tiles").
pub const PLATFORM_TILES: &str = kante_tiles::platforms::FILE;

/// What each terrain model gave and which regions are timed flat (kante_elevation::step::Report), as JSON: written
/// by the elevation step with its slopes, and read with them.
pub const TERRAIN_REPORT: &str = "terrain.json";
pub const TERRAIN_REPORT_SCHEMA: &str = "terrain-report-v1";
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
    /// Borrowed from [`STEPS`] (caches and options); owned with the regions' raw inputs ([`step_for`]).
    pub inputs: Cow<'static, [Input]>,
    /// (file in `built/`, schema)
    pub outputs: &'static [(&'static str, &'static str)],
}

use Input::*;

/// The build's steps, in the order they run (each after those it reads from).
pub const STEPS: &[Step] = &[
    Step { name: "timetable", inputs: Cow::Borrowed(&[]), outputs: &[(TIMETABLE, TIMETABLE_SCHEMA)] },
    Step { name: "ttindex", inputs: Cow::Borrowed(&[Cache(TIMETABLE)]), outputs: &[(TTINDEX, TTINDEX_SCHEMA)] },
    Step {
        name: "osm",
        inputs: Cow::Borrowed(&[Opt(WALK_BBOX)]),
        outputs: &[(WALKGRAPH, WALKGRAPH_SCHEMA), (EXTRACT, EXTRACT_SCHEMA), (WALKATTR, WALKATTR_SCHEMA)],
    },
    Step {
        name: "doors",
        inputs: Cow::Borrowed(&[Cache(WALKGRAPH), Cache(EXTRACT), Cache(WALKATTR), Opt(WALK_BBOX), Opt(WITHOUT_REGISTER)]),
        outputs: &[(DOORS, DOORS_SCHEMA)],
    },
    Step { name: "elevation", inputs: Cow::Borrowed(&[Cache(WALKGRAPH)]), outputs: &[(SLOPES, SLOPES_SCHEMA), (TERRAIN_REPORT, TERRAIN_REPORT_SCHEMA)] },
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
        inputs: Cow::Borrowed(&[]),
        outputs: &[(SHAPES_NET, kante_shapes::SHAPES_NET_SCHEMA)],
    },
    Step {
        name: "shapes",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Cache(SHAPES_NET)]),
        outputs: &[(SHAPES, kante_shapes::SHAPES_SCHEMA)],
    },
    Step {
        name: "search-places",
        inputs: Cow::Borrowed(&[]),
        outputs: &[(kante_search::PLACES_FILE, kante_search::PLACES_SCHEMA)],
    },
    Step {
        name: "search",
        inputs: Cow::Borrowed(&[Cache(TIMETABLE), Cache(kante_search::PLACES_FILE)]),
        outputs: &[(SEARCH, kante_search::SEARCH_SCHEMA)],
    },
    // the app's tiles from the timetable's stops; the links give floors where they have them
    Step { name: "tiles", inputs: Cow::Borrowed(&[Cache(TIMETABLE), Soft(LINKS)]), outputs: &[(PLATFORM_TILES, kante_tiles::platforms::SCHEMA)] },
    // the regions' calendars, placed on their countries' and states' boundaries from the map
    Step { name: "holidays", inputs: Cow::Borrowed(&[]), outputs: &[(HOLIDAYS, kante_core::holidays::HOLIDAYS_SCHEMA)] },
    // the stops' zones of the regions' fare networks (joined to the timetable's stations as the server loads it)
    Step { name: "fares", inputs: Cow::Borrowed(&[]), outputs: &[(FARES, kante_core::fares::FARES_SCHEMA)] },
];

pub fn step(name: &str) -> &'static Step {
    STEPS.iter().find(|s| s.name == name).unwrap_or_else(|| panic!("no build step {name}"))
}

/// The format of a map extract that is pieces of the countries around a region, cut round the timetable's stops by
/// `kante clip` (a folder of `*.osm.pbf`), not the region's own map.
pub const CUTS: &str = "pbf-cuts";

/// The raw inputs of `region` that step `step` reads (`kante_core::region`): the one place that says which step
/// reads what of a region. A step not named reads none (it works from caches).
pub fn region_inputs(step: &str, region: &Region) -> Vec<&'static str> {
    let paths = |v: &'static [kante_core::region::Source]| v.iter().map(|s| s.path);
    match step {
        "timetable" => region.feeds.iter().map(|f| f.path).chain(region.colours.iter().map(|c| c.path)).chain(paths(region.registries)).collect(),
        "osm" | "shapes-net" => paths(region.extracts).collect(),
        "doors" => paths(region.extracts).chain(paths(region.registers)).collect(),
        "elevation" => paths(region.terrain).collect(),
        // (the places of the search, made from the map and the registers; `search` itself joins caches. Not from
        // the pieces of the countries around: the search has a region's own places)
        "search-places" => region.extracts.iter().filter(|s| s.format != CUTS).map(|s| s.path).chain(paths(region.registers)).chain(paths(region.search)).collect(),
        // (the boundaries from the region's own map, not the pieces of the countries around)
        "holidays" => paths(region.calendar).chain(region.extracts.iter().filter(|s| s.format != CUTS).map(|s| s.path)).collect(),
        "fares" => paths(region.fares).collect(),
        _ => Vec::new(),
    }
}

/// Step `name` as an engine for `regions` builds it: the step of [`STEPS`], and the raw inputs the step reads
/// ([`region_inputs`]) of these regions and of no other. Two builds for different regions never have the same
/// inputs, whatever files are there.
pub fn step_for(name: &str, regions: &[&'static Region]) -> Step {
    let base = step(name);
    let mut inputs = base.inputs.to_vec();
    inputs.extend(regions.iter().flat_map(|r| region_inputs(name, r)).map(Raw));
    Step { name: base.name, inputs: Cow::Owned(inputs), outputs: base.outputs }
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
            if e.schema != *schema {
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
    use kante_core::region;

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
        build_for(m, step(name), bytes, raw)
    }

    fn build_for(m: &mut Manifest, s: &Step, bytes: &str, raw: &dyn Fn(&Input) -> String) {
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
        let ch = region::parse("ch").unwrap();
        let old = |_: &Input| "old".to_string();
        for s in STEPS {
            build_for(&mut m, &step_for(s.name, &ch), "x", &old);
        }
        let pbf = region::CH.extracts[0].path;
        let new_pbf = |i: &Input| if *i == Raw(pbf) { "new".to_string() } else { "old".to_string() };
        for name in ["osm", "doors", "shapes-net", "search-places"] {
            assert!(stale(m.check(&step_for(name, &ch), Some(&new_pbf))).contains(pbf), "{name}");
            assert_eq!(m.check(step(name), None), Check::Fresh, "the server keeps {name}");
        }
        assert_eq!(m.check(&step_for("timetable", &ch), Some(&new_pbf)), Check::Fresh);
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

    fn raws(s: &Step) -> Vec<&'static str> {
        s.inputs.iter().filter(|i| matches!(i, Raw(_))).map(Input::name).collect()
    }

    /// A step's raw inputs are the selected regions' and no other's, however the option is written; a step that
    /// reads no region has none.
    #[test]
    fn a_steps_raw_inputs_are_the_selected_regions() {
        use region::{AT, CH, DE};
        for (list, want) in [("ch", vec![&CH]), ("de", vec![&DE]), ("at", vec![&AT]), ("de,at", vec![&DE, &AT]), ("at,de", vec![&DE, &AT]), ("ch,de,at", vec![&CH, &DE, &AT]), ("at,de,ch", vec![&CH, &DE, &AT])] {
            let regions = region::parse(list).unwrap();
            for s in STEPS {
                let got = raws(&step_for(s.name, &regions));
                let all: Vec<&str> = want.iter().flat_map(|r| region_inputs(s.name, r)).collect();
                assert_eq!(got, all, "{list}: {}", s.name);
                for other in region::ALL.iter().filter(|o| !want.iter().any(|w| w.id == o.id)) {
                    assert!(!region_inputs(s.name, other).iter().any(|p| got.contains(p)), "{list}: {} reads {}", s.name, other.id);
                }
            }
            let tt = raws(&step_for("timetable", &regions));
            for r in &want {
                assert!(r.feeds.iter().all(|f| tt.contains(&f.path)) && r.registries.iter().all(|s| tt.contains(&s.path)), "{list}: {}", r.id);
                // a changed colour list makes the timetable again
                assert!(r.colours.iter().all(|c| tt.contains(&c.path)), "{list}: {}", r.id);
            }
        }
        // Switzerland's, as its hosts' manifests have them (and its line colours)
        let ch = region::parse("ch").unwrap();
        assert_eq!(raws(&step_for("timetable", &ch)), ["raw/gtfs/gtfs.zip", "raw/colours/ch-lines.tsv", "raw/atlas"]);
        assert_eq!(raws(&step_for("osm", &ch)), ["raw/osm/switzerland-latest.osm.pbf", "raw/osm/liechtenstein-latest.osm.pbf", "raw/osm/border"]);
        assert_eq!(raws(&step_for("shapes-net", &ch)), raws(&step_for("osm", &ch)));
        assert_eq!(raws(&step_for("doors", &ch)), ["raw/osm/switzerland-latest.osm.pbf", "raw/osm/liechtenstein-latest.osm.pbf", "raw/osm/border", "raw/register/adr.csv.zip"]);
        assert_eq!(raws(&step_for("elevation", &ch)), ["raw/dem/swissaltiregio.tif", "raw/dem/URL"]);
        assert_eq!(
            raws(&step_for("search-places", &ch)),
            ["raw/osm/switzerland-latest.osm.pbf", "raw/osm/liechtenstein-latest.osm.pbf", "raw/register/adr.csv.zip", "raw/localities/plz.csv.zip", "raw/names/swissnames3d.csv.zip", "raw/wikidata/pictures.tsv"]
        );
        assert_eq!(
            raws(&step_for("holidays", &ch)),
            ["raw/calendar/openholidays", "raw/osm/switzerland-latest.osm.pbf", "raw/osm/liechtenstein-latest.osm.pbf"]
        );
        // Switzerland's fare is an outside service's: no zones to read; Germany's MVV zones
        assert!(raws(&step_for("fares", &ch)).is_empty());
        assert_eq!(raws(&step_for("fares", &[&region::DE])), ["raw/de/fares/mvv"]);
        for name in ["ttindex", "walkindex", "links", "raptorindex", "shapes", "search", "tiles"] {
            assert!(raws(&step_for(name, region::ALL)).is_empty(), "{name}");
            assert_eq!(step_for(name, region::ALL).inputs, step(name).inputs, "{name}");
        }
    }

    /// The same data folder, every file there and none changing, built for one selection and then asked for
    /// another: every step that reads regions is made again, the timetable first; asked for the same again, none.
    #[test]
    fn other_regions_on_the_same_data_run_the_steps_again() {
        let raw = |_: &Input| "same".to_string();
        let lists = ["ch", "de", "at", "de,at", "ch,de", "ch,at", "ch,de,at"];
        for built in lists {
            let d = dir(&format!("regions-{}", built.replace(',', "-")));
            let mut m = Manifest::read(&d.0);
            let was = region::parse(built).unwrap();
            for s in STEPS {
                build_for(&mut m, &step_for(s.name, &was), "x", &raw);
            }
            for asked in lists {
                let now = region::parse(asked).unwrap();
                for name in ["timetable", "osm", "doors", "elevation", "shapes-net", "search-places", "holidays"] {
                    let check = m.check(&step_for(name, &now), Some(&raw));
                    if asked == built {
                        assert_eq!(check, Check::Fresh, "{built} again: {name}");
                    } else {
                        assert!(stale(check).contains("other inputs"), "{built} then {asked}: {name}");
                    }
                }
                // the server compares caches only: it goes on using what there is
                assert_eq!(m.check(step("timetable"), None), Check::Fresh);
            }
        }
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
    fn built_with_any_tells_present_from_absent_inputs() {
        let d = dir("built-any");
        let mut m = Manifest::read(&d.0);
        let all = region::parse("ch,de,at").unwrap();
        let osm = step_for("osm", &all);
        let raw = |i: &Input| match i.name() {
            "raw/osm/switzerland-latest.osm.pbf" => "100 1.0".into(),
            "raw/de/osm/germany-latest.osm.pbf" => "200 1.0".into(),
            _ => "absent".into(),
        };
        build_for(&mut m, &osm, "x", &raw);
        let whole = |r: &'static Region| r.extracts.iter().filter(|s| s.format != CUTS).map(|s| s.path);
        assert!(m.built_with_any(WALKGRAPH, whole(&region::CH)));
        assert!(m.built_with_any(WALKGRAPH, whole(&region::DE)));
        assert!(!m.built_with_any(WALKGRAPH, whole(&region::AT)));
    }
}
