//! `kante build`: raw inputs in `data/raw` -> caches in `data/built`, with `built/manifest.json`.

use crate::{data_dir, Args};
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::*;
use manifest::{step, Check, Input, Manifest};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

// ------------------------------------------------------------------ manifest

pub mod manifest {
    use anyhow::{Context, Result};
    use kante_core::{EXTRACT_SCHEMA, LINKS_SCHEMA, TIMETABLE_SCHEMA, WALKGRAPH_SCHEMA};
    use serde::{Deserialize, Serialize};
    use std::collections::BTreeMap;
    use std::path::{Path, PathBuf};

    pub const MANIFEST: &str = "manifest.json";
    const VERSION: u32 = 1;
    pub const TIMETABLE: &str = "timetable.bin";
    pub const WALKGRAPH: &str = "walkgraph.bin";
    pub const EXTRACT: &str = "osm-extract.bin";
    pub const WALKINDEX: &str = "walkindex.bin";
    pub const LINKS: &str = "links.bin";
    pub const SHAPES: &str = "shapes.bin";
    pub const SEARCH: &str = "search.bin";
    pub const GTFS: &str = "raw/gtfs/gtfs.zip";
    pub const ATLAS: &str = "raw/atlas";
    pub const PBF: &str = "raw/osm/switzerland-latest.osm.pbf";
    pub const LI_PBF: &str = "raw/osm/liechtenstein-latest.osm.pbf";
    pub const BORDER: &str = "raw/osm/border";
    pub const REGISTER: &str = "raw/register/adr.csv.zip";
    pub const LOCALITIES: &str = "raw/localities/plz.csv.zip";
    pub const NAMES: &str = "raw/names/swissnames3d.csv.zip";
    pub const WALK_BBOX: &str = "--walk-bbox";

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Input {
        Cache(&'static str),
        Raw(&'static str),
        Opt(&'static str),
    }
    impl Input {
        pub fn name(&self) -> &'static str {
            match *self {
                Input::Cache(n) | Input::Raw(n) | Input::Opt(n) => n,
            }
        }
    }

    pub struct Step {
        pub name: &'static str,
        pub inputs: &'static [Input],
        pub outputs: &'static [(&'static str, &'static str)],
    }
    const fn def(
        name: &'static str,
        inputs: &'static [Input],
        outputs: &'static [(&'static str, &'static str)],
    ) -> Step {
        Step { name, inputs, outputs }
    }

    use Input::*;
    pub const STEPS: &[Step] = &[
        def("timetable", &[Raw(GTFS), Raw(ATLAS)], &[(TIMETABLE, TIMETABLE_SCHEMA)]),
        def(
            "osm",
            &[Raw(PBF), Raw(LI_PBF), Raw(BORDER), Opt(WALK_BBOX)],
            &[(WALKGRAPH, WALKGRAPH_SCHEMA), (EXTRACT, EXTRACT_SCHEMA)],
        ),
        def("walkindex", &[Cache(WALKGRAPH)], &[(WALKINDEX, kante_walk::WALKINDEX_SCHEMA)]),
        def("links", &[Cache(TIMETABLE), Cache(WALKGRAPH), Cache(EXTRACT)], &[(LINKS, LINKS_SCHEMA)]),
        def(
            "shapes",
            &[Cache(TIMETABLE), Raw(PBF), Raw(LI_PBF), Raw(BORDER)],
            &[(SHAPES, kante_shapes::SHAPES_SCHEMA)],
        ),
        def(
            "search",
            &[Cache(TIMETABLE), Raw(PBF), Raw(LI_PBF), Raw(REGISTER), Raw(LOCALITIES), Raw(NAMES)],
            &[(SEARCH, kante_search::SEARCH_SCHEMA)],
        ),
    ];

    pub fn step(name: &str) -> &'static Step {
        STEPS.iter().find(|s| s.name == name).unwrap_or_else(|| panic!("no build step {name}"))
    }
    pub fn step_of(file: &str) -> Option<&'static Step> {
        STEPS.iter().find(|s| s.outputs.iter().any(|(f, _)| *f == file))
    }

    #[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
    pub struct Stamp {
        pub len: u64,
        pub secs: u64,
        pub nanos: u32,
    }
    impl Stamp {
        pub fn of(path: &Path) -> Option<Stamp> {
            let m = std::fs::metadata(path).ok()?;
            let t = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).unwrap_or_default();
            Some(Stamp { len: m.len(), secs: t.as_secs(), nanos: t.subsec_nanos() })
        }
    }

    pub fn path_id(path: &Path) -> String {
        let one = |s: Stamp| format!("{} {}.{:09}", s.len, s.secs, s.nanos);
        if !path.is_dir() {
            return Stamp::of(path).map_or_else(|| "absent".into(), one);
        }
        let mut files: Vec<_> = std::fs::read_dir(path)
            .map(|rd| {
                rd.flatten()
                    .filter_map(|e| Some((e.file_name().to_string_lossy().into_owned(), Stamp::of(&e.path())?)))
                    .collect()
            })
            .unwrap_or_default();
        files.sort_by(|a, b| a.0.cmp(&b.0));
        files.into_iter().map(|(n, s)| format!("{n} {}", one(s))).collect::<Vec<_>>().join("; ")
    }

    #[derive(Clone, Debug, Serialize, Deserialize)]
    struct Entry {
        schema: String,
        id: String,
        file: Option<Stamp>,
        inputs: BTreeMap<String, Option<String>>,
    }
    #[derive(Default, Serialize, Deserialize)]
    struct Doc {
        version: u32,
        outputs: BTreeMap<String, Entry>,
    }

    #[derive(Debug, PartialEq, Eq)]
    pub enum Check {
        Fresh,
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
        pub fn read(built: &Path) -> Manifest {
            let doc = std::fs::read(built.join(MANIFEST))
                .ok()
                .and_then(|b| serde_json::from_slice::<Doc>(&b).ok())
                .filter(|d| d.version == VERSION)
                .unwrap_or_default();
            Manifest { dir: built.to_path_buf(), doc }
        }

        fn save(&self) -> Result<()> {
            let (path, tmp) = (self.dir.join(MANIFEST), self.dir.join("manifest.json.tmp"));
            std::fs::write(&tmp, serde_json::to_vec_pretty(&self.doc)?)
                .with_context(|| format!("write {}", tmp.display()))?;
            Ok(std::fs::rename(&tmp, &path)?)
        }

        fn resolve_input(&self, i: &Input, outside: Option<&dyn Fn(&Input) -> String>) -> Option<Option<String>> {
            match i {
                Cache(n) => Some(self.id_of(n).map(str::to_string)),
                Raw(_) | Opt(_) => outside.map(|f| Some(f(i))),
            }
        }

        pub fn check(&self, step: &Step, outside: Option<&dyn Fn(&Input) -> String>) -> Check {
            for (file, schema) in step.outputs {
                let Some(e) = self.doc.outputs.get(*file) else {
                    let msg = if self.dir.join(file).exists() {
                        format!("{file} was not written by `kante build`")
                    } else {
                        format!("{file} is missing")
                    };
                    return Check::Stale(msg);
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
                let compared = |i: &&Input| outside.is_some() || matches!(i, Cache(_));
                if (outside.is_some() && e.inputs.len() != step.inputs.len())
                    || step.inputs.iter().filter(compared).any(|i| !e.inputs.contains_key(i.name()))
                {
                    return Check::Stale(format!("{file} was built from other inputs than this build reads"));
                }
                for i in step.inputs {
                    let Some(now) = self.resolve_input(i, outside) else { continue };
                    let n = i.name();
                    if e.inputs.get(n).cloned().flatten().is_some_and(|then| Some(then) == now) {
                        continue;
                    }
                    match i {
                        Cache(_) if now.is_none() => {
                            return Check::Stale(format!("{file} was built from a {n} that is not usable"))
                        }
                        Cache(_) => return Check::Stale(format!("{file} was built from another {n}")),
                        Raw(_) | Opt(_) => return Check::Stale(format!("{n} changed since {file} was built")),
                    }
                }
            }
            Check::Fresh
        }

        pub fn check_file(&self, file: &str) -> Check {
            step_of(file)
                .map_or_else(|| Check::Stale(format!("{file} is not made by `kante build`")), |s| self.check(s, None))
        }
        pub fn id_of(&self, file: &str) -> Option<&str> {
            self.check_file(file).usable().then(|| self.doc.outputs.get(file).map(|e| e.id.as_str())).flatten()
        }
        pub fn built_with(&self, file: &str, input: &str, what: &str) -> bool {
            self.id_of(file).is_some()
                && self
                    .doc
                    .outputs
                    .get(file)
                    .and_then(|e| e.inputs.get(input))
                    .and_then(|i| i.as_deref())
                    .is_some_and(|i| i.contains(what))
        }
        pub fn inputs_now(&self, step: &Step, outside: &dyn Fn(&Input) -> String) -> BTreeMap<String, Option<String>> {
            step.inputs.iter().map(|i| (i.name().to_string(), self.resolve_input(i, Some(outside)).flatten())).collect()
        }
        pub fn record(&mut self, step: &Step, inputs: BTreeMap<String, Option<String>>) -> Result<()> {
            for (file, schema) in step.outputs {
                let entry = Entry {
                    schema: schema.to_string(),
                    id: new_id(),
                    file: Stamp::of(&self.dir.join(file)),
                    inputs: inputs.clone(),
                };
                self.doc.outputs.insert(file.to_string(), entry);
            }
            self.doc.version = VERSION;
            self.save()
        }
    }

    fn new_id() -> String {
        let mut b = [0u8; 8];
        if getrandom::getrandom(&mut b).is_err() {
            b = (std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos()
                as u64)
                .to_le_bytes();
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
        fn build(m: &mut Manifest, name: &str, bytes: &str, raw: &dyn Fn(&Input) -> String) {
            let s = step(name);
            let inputs = m.inputs_now(s, raw);
            for (f, _) in s.outputs {
                std::fs::write(m.dir.join(f), bytes).unwrap();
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
        fn rebuilt_timetable_and_foreign_caches_invalidate_dependents() {
            let d = dir("tt");
            let (raw, mut m) = (|_: &Input| "same".to_string(), Manifest::read(&d.0));
            for s in STEPS {
                for (f, _) in s.outputs {
                    std::fs::write(d.0.join(f), "x").unwrap();
                }
                assert!(stale(m.check(s, None)).contains("not written by `kante build`"));
            }
            for s in STEPS {
                build(&mut m, s.name, "x", &raw);
            }
            for s in STEPS {
                assert_eq!(m.check(s, Some(&raw)), Check::Fresh, "{}", s.name);
            }
            assert_eq!(Manifest::read(&d.0).check(step("search"), Some(&raw)), Check::Fresh);

            build(&mut m, "timetable", "xy", &raw);
            assert_eq!(m.check(step("timetable"), Some(&raw)), Check::Fresh);
            for name in ["search", "links", "shapes"] {
                assert!(stale(m.check(step(name), Some(&raw))).contains("another timetable.bin"), "{name}");
                assert!(!m.check(step(name), None).usable());
            }
            assert_eq!(m.check(step("osm"), Some(&raw)), Check::Fresh);
            build(&mut m, "search", "x", &raw);
            assert_eq!(m.check(step("search"), Some(&raw)), Check::Fresh);

            std::fs::write(d.0.join(SEARCH), "tampered").unwrap();
            assert!(stale(m.check(step("search"), None)).contains("changed since"));
            std::fs::write(d.0.join(WALKGRAPH), "tampered").unwrap();
            for name in ["osm", "walkindex", "links"] {
                assert!(!m.check(step(name), None).usable(), "{name}");
            }
        }

        #[test]
        fn raw_inputs_and_folder_ids() {
            let d = dir("raw");
            let (mut m, old) = (Manifest::read(&d.0), |_: &Input| "old".to_string());
            for s in STEPS {
                build(&mut m, s.name, "x", &old);
            }
            let new_pbf = |i: &Input| if *i == Raw(PBF) { "new".to_string() } else { "old".to_string() };
            for name in ["osm", "shapes", "search"] {
                assert!(stale(m.check(step(name), Some(&new_pbf))).contains(PBF), "{name}");
                assert_eq!(m.check(step(name), None), Check::Fresh);
            }
            assert_eq!(m.check(step("timetable"), Some(&new_pbf)), Check::Fresh);

            let p = dir("path");
            assert_eq!(path_id(&p.0.join("missing")), "absent");
            std::fs::write(p.0.join("a.csv"), "1").unwrap();
            let one = path_id(&p.0);
            std::fs::write(p.0.join("b.csv"), "2").unwrap();
            assert!(path_id(&p.0) != one && path_id(&p.0.join("a.csv")).starts_with("1 "));
        }
    }
}

// ------------------------------------------------------------------ build pipeline

fn timed<T>(name: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    eprintln!("== {name}");
    let t = Instant::now();
    let r = f().with_context(|| name.to_string())?;
    eprintln!("== {name} done in {:.1}s", t.elapsed().as_secs_f32());
    kante_core::pool::released();
    Ok(r)
}

fn parse_bbox(s: &str) -> Result<BBox> {
    let v: Vec<f64> = s.split(',').map(|x| x.trim().parse::<f64>()).collect::<Result<_, _>>().context("--walk-bbox")?;
    if v.len() != 4 {
        bail!("--walk-bbox takes south,west,north,east");
    }
    Ok(BBox::from_deg(v[0], v[1], v[2], v[3]))
}

pub fn extracts(data: &Path, abroad: bool) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> =
        [manifest::PBF, manifest::LI_PBF].iter().map(|p| data.join(p)).filter(|p| p.exists()).collect();
    if abroad {
        let mut border: Vec<PathBuf> = std::fs::read_dir(data.join(manifest::BORDER))
            .map(|rd| rd.flatten().map(|e| e.path()).filter(|p| p.to_string_lossy().ends_with(".osm.pbf")).collect())
            .unwrap_or_default();
        border.sort();
        out.extend(border);
    }
    out
}

struct Build<'a> {
    m: Manifest,
    only: Option<Vec<&'a str>>,
    force: bool,
    outside: Box<dyn Fn(&Input) -> String + 'a>,
}

impl Build<'_> {
    fn wanted(&self, name: &str) -> bool {
        match &self.only {
            Some(list) => list.contains(&name),
            None if self.force => true,
            None => match self.m.check(step(name), Some(&*self.outside)) {
                Check::Fresh => false,
                Check::Stale(why) => {
                    eprintln!("{name}: {why}");
                    true
                }
            },
        }
    }

    fn run(&mut self, name: &str, f: impl FnOnce() -> Result<()>) -> Result<()> {
        let s = step(name);
        let inputs = self.m.inputs_now(s, &*self.outside);
        timed(name, f)?;
        self.m.record(s, inputs).context("built/manifest.json")
    }
}

fn official_inputs(data: &Path) -> kante_search::Official {
    let (mut off, reg) = (kante_search::Official::default(), data.join(manifest::REGISTER));
    if !reg.exists() {
        eprintln!(
            "   no {}: the search has OpenStreetMap's addresses only (scripts/fetch-data.sh --register)",
            reg.display()
        );
    } else if let Err(e) = kante_link::register::for_each(&reg, None, |r| {
        off.add_address(r.street, r.number, r.postcode, r.locality, r.municipality, r.canton, r.pos)
    }) {
        eprintln!("   warning: {e:#}: the search has OpenStreetMap's addresses only");
        off = kante_search::Official::default();
    } else {
        off.register_loaded();
        eprintln!("   {} addresses from the building address register", off.address_count());
    }
    let load_dir = |path: PathBuf, label: &str, missing: &str, f: &mut dyn FnMut(&Path) -> Result<usize>| {
        if !path.exists() {
            eprintln!("   no {}: {missing} (scripts/fetch-data.sh --search)", path.display());
        } else {
            match f(&path) {
                Ok(n) => eprintln!("   {n} {label}"),
                Err(e) => eprintln!("   warning: {e:#}: {missing}"),
            }
        }
    };
    load_dir(
        data.join(manifest::LOCALITIES),
        "localities and postcodes from the directory",
        "no postcodes from the directory",
        &mut |p| off.read_localities(p),
    );
    load_dir(data.join(manifest::NAMES), "names from swissNAMES3D", "no names from swissNAMES3D", &mut |p| {
        off.read_names(p, None)
    });
    off
}

pub fn run(args: &Args) -> Result<()> {
    let data = data_dir(args);
    let built = data.join("built");
    std::fs::create_dir_all(&built)?;
    let only: Option<Vec<&str>> = args.get("only").map(|s| s.split(',').map(str::trim).collect());
    if let Some(bad) = only.iter().flatten().find(|n| !manifest::STEPS.iter().any(|s| s.name == **n)) {
        bail!(
            "--only {bad}: no such step (steps: {})",
            manifest::STEPS.iter().map(|s| s.name).collect::<Vec<_>>().join(", ")
        );
    }
    let bbox_arg = args.get("walk-bbox").unwrap_or("").trim().to_string();
    let bbox = (!bbox_arg.is_empty()).then(|| parse_bbox(&bbox_arg)).transpose()?;
    let mut b = Build {
        m: Manifest::read(&built),
        only,
        force: args.has("force"),
        outside: Box::new(|i: &Input| match i {
            Input::Opt(manifest::WALK_BBOX) => bbox_arg.clone(),
            i => manifest::path_id(&data.join(i.name())),
        }),
    };
    let out = |f: &str| built.join(f);
    let pbfs = extracts(&data, true);
    let names = |v: &[PathBuf]| {
        v.iter()
            .map(|p| p.file_name().unwrap_or_default().to_string_lossy().into_owned())
            .collect::<Vec<_>>()
            .join(", ")
    };

    if b.wanted("timetable") {
        b.run("timetable", || {
            let atlas = data.join(manifest::ATLAS);
            let tt = kante_gtfs::import(&kante_gtfs::ImportOptions {
                gtfs_zip: data.join(manifest::GTFS),
                atlas_dir: atlas.join("traffic-point.csv").exists().then_some(atlas),
                min_headway_s: 300,
            })?;
            eprintln!(
                "   {} stations, {} boarding points, {} patterns, {} trips",
                tt.stations.len(),
                tt.stops.len(),
                tt.patterns.len(),
                tt.trips.len()
            );
            io::save(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA, &tt)
        })?;
    }

    if b.wanted("osm") {
        b.run("osm", || {
            eprintln!("   extracts: {}", names(&pbfs));
            let (graph, extract) = kante_osm::import(&kante_osm::OsmOptions { pbfs: pbfs.clone(), bbox })?;
            eprintln!(
                "   {} nodes, {} edges, {} platforms",
                graph.nodes.len(),
                graph.edges.len(),
                extract.platforms.len()
            );
            io::save(&out(manifest::WALKGRAPH), WALKGRAPH_SCHEMA, &graph)?;
            io::save(&out(manifest::EXTRACT), EXTRACT_SCHEMA, &extract)
        })?;
    }

    if b.wanted("walkindex") {
        b.run("walkindex", || {
            let g: WalkGraph = io::load(&out(manifest::WALKGRAPH), WALKGRAPH_SCHEMA)?;
            io::save(&out(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA, &kante_walk::WalkRouter::index(&g))
        })?;
    }

    if b.wanted("links") {
        b.run("links", || {
            let tt: Timetable = io::load(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?;
            let g: WalkGraph = io::load(&out(manifest::WALKGRAPH), WALKGRAPH_SCHEMA)?;
            let router = kante_walk::WalkRouter::new(Arc::new(g));
            let extract: OsmExtract = io::load(&out(manifest::EXTRACT), EXTRACT_SCHEMA)?;
            let links =
                kante_link::link_from(&tt, &router, extract, &kante_link::LinkOptions { max_transfer_s: 720.0 });
            let linked = links.links.iter().filter(|l| l.matched != LinkMatch::None).count();
            eprintln!(
                "   {} of {} boarding points attached, {} footpaths ({} step-free)",
                linked,
                links.links.len(),
                links.normal.len(),
                links.step_free.len()
            );
            io::save(&out(manifest::LINKS), LINKS_SCHEMA, &links)
        })?;
    }

    if b.wanted("shapes") {
        b.run("shapes", || {
            let input = kante_shapes::Input::of(&io::load::<Timetable>(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?);
            let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
            let (shapes, st) = kante_shapes::build_input(input, &pbfs, threads)?;
            eprintln!(
                concat!(
                    "   {} of {} patterns laid out as {} shapes ({} along their line's route relation); ",
                    "hops: {} on the network, {} along the relation, {} straight ({} at a stop off the map, {} others; {:.1} % of the length)"
                ),
                st.laid_out,
                st.patterns,
                st.shapes,
                st.with_relation,
                st.hops[0],
                st.hops[1],
                st.hops[2],
                st.straight_off_map,
                st.straight_other,
                100.0 * st.straight_m / st.all_m.max(1.0)
            );
            io::save(&out(manifest::SHAPES), kante_shapes::SHAPES_SCHEMA, &shapes)
        })?;
    }

    if b.wanted("search") {
        b.run("search", || {
            let (tt, off, pbfs) = (
                io::load::<Timetable>(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?,
                official_inputs(&data),
                extracts(&data, false),
            );
            eprintln!("   extracts: {}", names(&pbfs));
            let idx = kante_search::build_with(&tt, &pbfs, None, &off, &mut |l| eprintln!("   {l}"))?;
            drop(off);
            let st = idx.stats();
            eprintln!(
                "   {} stations, {} places, {} streets, {} houses, {} tokens; built with: {}",
                st.stations,
                st.places,
                st.streets,
                st.houses,
                st.tokens,
                if idx.sources().is_empty() { "OpenStreetMap only".into() } else { idx.sources().join(", ") }
            );
            kante_search::save(&out(manifest::SEARCH), &idx)
        })?;
    }
    eprintln!("build complete: {}", built.display());
    Ok(())
}
