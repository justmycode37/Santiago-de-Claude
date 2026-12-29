//! `kante build` and `kante clip`: raw inputs in `data/raw` -> caches in `data/built`, with `built/manifest.json`.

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
    use kante_core::{
        DOORS_SCHEMA, EXTRACT_SCHEMA, LINKS_SCHEMA, SLOPES_SCHEMA, TIMETABLE_SCHEMA, WALKATTR_SCHEMA, WALKGRAPH_SCHEMA,
    };
    use serde::{Deserialize, Serialize};
    use std::collections::BTreeMap;
    use std::path::{Path, PathBuf};

    pub const MANIFEST: &str = "manifest.json";
    const VERSION: u32 = 1;
    pub const TIMETABLE: &str = "timetable.bin";
    pub const WALKGRAPH: &str = "walkgraph.bin";
    pub const EXTRACT: &str = "osm-extract.bin";
    pub const WALKATTR: &str = "walkattr.bin";
    pub const DOORS: &str = "doors.bin";
    pub const SLOPES: &str = "slopes.bin";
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
    pub const DEM: &str = "raw/dem/swissaltiregio.tif";
    pub const DEM_URL: &str = "raw/dem/URL";
    pub const TERRAIN: &str = "raw/dem/terrain.bin";
    pub const LOCALITIES: &str = "raw/localities/plz.csv.zip";
    pub const NAMES: &str = "raw/names/swissnames3d.csv.zip";
    pub const WIKIDATA: &str = "raw/wikidata/pictures.tsv";
    pub const WALK_BBOX: &str = "--walk-bbox";
    pub const WITHOUT_REGISTER: &str = "--without-register";

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Input {
        Cache(&'static str),
        Soft(&'static str),
        Raw(&'static str),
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
            &[(WALKGRAPH, WALKGRAPH_SCHEMA), (EXTRACT, EXTRACT_SCHEMA), (WALKATTR, WALKATTR_SCHEMA)],
        ),
        def(
            "doors",
            &[
                Cache(WALKGRAPH),
                Cache(EXTRACT),
                Cache(WALKATTR),
                Raw(PBF),
                Raw(LI_PBF),
                Raw(BORDER),
                Raw(REGISTER),
                Opt(WALK_BBOX),
                Opt(WITHOUT_REGISTER),
            ],
            &[(DOORS, DOORS_SCHEMA)],
        ),
        def("elevation", &[Cache(WALKGRAPH), Raw(DEM), Raw(DEM_URL)], &[(SLOPES, SLOPES_SCHEMA)]),
        def(
            "walkindex",
            &[Cache(WALKGRAPH), Cache(WALKATTR), Cache(SLOPES)],
            &[(WALKINDEX, kante_walk::WALKINDEX_SCHEMA)],
        ),
        def(
            "links",
            &[Cache(TIMETABLE), Cache(WALKGRAPH), Cache(EXTRACT), Cache(WALKATTR), Soft(SLOPES)],
            &[(LINKS, LINKS_SCHEMA)],
        ),
        def(
            "shapes",
            &[Cache(TIMETABLE), Raw(PBF), Raw(LI_PBF), Raw(BORDER)],
            &[(SHAPES, kante_shapes::SHAPES_SCHEMA)],
        ),
        def(
            "search",
            &[Cache(TIMETABLE), Raw(PBF), Raw(LI_PBF), Raw(REGISTER), Raw(LOCALITIES), Raw(NAMES), Raw(WIKIDATA)],
            &[(SEARCH, kante_search::SEARCH_SCHEMA)],
        ),
    ];
    pub const READS_OLDER: &[(&str, &str)] = &[];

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
        Usable(Vec<&'static str>),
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
                Cache(n) | Soft(n) => Some(self.id_of(n).map(str::to_string)),
                Raw(_) | Opt(_) => outside.map(|f| Some(f(i))),
            }
        }

        pub fn check(&self, step: &Step, outside: Option<&dyn Fn(&Input) -> String>) -> Check {
            let mut soft = Vec::new();
            for (file, schema) in step.outputs {
                let Some(e) = self.doc.outputs.get(*file) else {
                    let msg = if self.dir.join(file).exists() {
                        format!("{file} was not written by `kante build`")
                    } else {
                        format!("{file} is missing")
                    };
                    return Check::Stale(msg);
                };
                if e.schema != *schema
                    && !(outside.is_none() && READS_OLDER.iter().any(|(f, s)| f == file && *s == e.schema))
                {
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
                let compared = |i: &&Input| outside.is_some() || matches!(i, Cache(_) | Soft(_));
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
                        Soft(_) => {
                            if !soft.contains(&n) {
                                soft.push(n);
                            }
                        }
                        Cache(_) if now.is_none() => {
                            return Check::Stale(format!("{file} was built from a {n} that is not usable"))
                        }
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
            for name in ["osm", "doors", "elevation"] {
                assert_eq!(m.check(step(name), Some(&raw)), Check::Fresh, "{name}");
            }
            build(&mut m, "search", "x", &raw);
            assert_eq!(m.check(step("search"), Some(&raw)), Check::Fresh);

            std::fs::write(d.0.join(SEARCH), "from search-cli").unwrap();
            assert!(stale(m.check(step("search"), None)).contains("changed since"));
            std::fs::write(d.0.join(WALKGRAPH), "from osm-import").unwrap();
            assert_eq!(m.id_of(WALKATTR), None);
            for name in ["osm", "doors", "elevation", "links"] {
                assert!(!m.check(step(name), None).usable(), "{name}");
            }
        }

        #[test]
        fn raw_inputs_soft_slopes_and_folder_ids() {
            let d = dir("raw");
            let (mut m, old) = (Manifest::read(&d.0), |_: &Input| "old".to_string());
            for s in STEPS {
                build(&mut m, s.name, if s.name == "elevation" { "" } else { "x" }, &old);
            }
            let new_pbf = |i: &Input| if *i == Raw(PBF) { "new".to_string() } else { "old".to_string() };
            for name in ["osm", "doors", "shapes", "search"] {
                assert!(stale(m.check(step(name), Some(&new_pbf))).contains(PBF), "{name}");
                assert_eq!(m.check(step(name), None), Check::Fresh);
            }
            assert_eq!(
                (
                    m.check(step("timetable"), Some(&new_pbf)),
                    m.check(step("elevation"), None),
                    m.check(step("links"), None)
                ),
                (Check::Fresh, Check::Fresh, Check::Fresh)
            );
            std::fs::write(d.0.join(SLOPES), "x").unwrap();
            assert!(!m.check(step("elevation"), None).usable());
            build(&mut m, "elevation", "slopes", &old);
            assert_eq!(m.check(step("links"), None), Check::Usable(vec![SLOPES]));
            assert!(m.check(step("links"), None).usable());

            let p = dir("path");
            assert_eq!(path_id(&p.0.join("missing")), "absent");
            std::fs::write(p.0.join("a.csv"), "1").unwrap();
            let one = path_id(&p.0);
            std::fs::write(p.0.join("b.csv"), "2").unwrap();
            assert!(path_id(&p.0) != one && path_id(&p.0.join("a.csv")).starts_with("1 "));
        }
    }
}

// ------------------------------------------------------------------ clip

pub mod clip {
    use crate::{data_dir, manifest, Args};
    use anyhow::{bail, Context, Result};
    use kante_core::LatLon;
    use std::path::PathBuf;
    use std::time::Instant;

    pub const NEAR: [(f64, f64); 2] = [(45.6, 5.7), (48.0, 10.7)];

    pub fn run(args: &Args) -> Result<()> {
        let data = data_dir(args);
        let (Some(input), Some(out)) = (args.get("in"), args.get("out")) else {
            bail!("usage: kante clip --in REGION.osm.pbf --out OUT.osm.pbf [--gtfs GTFS.zip] [--near-m 3000] [--far-m 600]");
        };
        let gtfs = args.get("gtfs").map(PathBuf::from).unwrap_or_else(|| data.join(manifest::GTFS));
        let near_m: f32 = args.get("near-m").map(str::parse).transpose().context("--near-m")?.unwrap_or(3000.0);
        let far_m: f32 = args.get("far-m").map(str::parse).transpose().context("--far-m")?.unwrap_or(600.0);
        let t = Instant::now();
        let stops = kante_gtfs::stop_positions(&gtfs).with_context(|| format!("the stops of {}", gtfs.display()))?;
        let near = |p: &LatLon| {
            (NEAR[0].0..=NEAR[1].0).contains(&p.lat_deg()) && (NEAR[0].1..=NEAR[1].1).contains(&p.lon_deg())
        };
        let discs = kante_osm::clip::Discs::new(stops.iter().map(|p| (*p, if near(p) { near_m } else { far_m })));
        let st = kante_osm::clip::clip(input.as_ref(), &discs, out.as_ref())?;
        eprintln!(
            "{out}: {} stops; of {} nodes kept {} nodes, {} ways, {} relations, {:.1} MB in {:.1}s",
            stops.len(),
            st.nodes_read,
            st.nodes,
            st.ways,
            st.relations,
            st.bytes as f64 / 1e6,
            t.elapsed().as_secs_f32()
        );
        Ok(())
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
                Check::Usable(soft) => {
                    eprintln!("{name}: {} built again since", soft.join(", "));
                    true
                }
                Check::Stale(why) => {
                    eprintln!("{name}: {why}");
                    true
                }
            },
        }
    }

    fn run(&mut self, name: &str, f: impl FnOnce(&Manifest) -> Result<()>) -> Result<()> {
        let s = step(name);
        let inputs = self.m.inputs_now(s, &*self.outside);
        kante_core::mem::reset_peak();
        timed(name, || f(&self.m))?;
        eprintln!(
            "   memory: heap peak {:.0} MB in this step; {}",
            kante_core::mem::mb(kante_core::mem::heap_peak()),
            kante_core::mem::line()
        );
        self.m.record(s, inputs).context("built/manifest.json")
    }
}

fn load_walk_graph(m: &Manifest, built: &Path, with_slopes: bool) -> Result<WalkGraph> {
    let mut g: WalkGraph = io::load(&built.join(manifest::WALKGRAPH), WALKGRAPH_SCHEMA)?;
    if with_slopes {
        g.slopes = crate::state::load_slopes(m, built, &g).unwrap_or_default();
    }
    g.attrs = crate::state::load_attrs(m, built, &g).unwrap_or_default();
    Ok(g)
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

fn run_elevation(data: &Path, built: &Path) -> Result<()> {
    use kante_elevation::{dem::Dem, store};
    let (dem_path, terrain_path, slopes_path) =
        (data.join(manifest::DEM), data.join(manifest::TERRAIN), built.join(manifest::SLOPES));
    let flat = |why: String| -> Result<()> {
        eprintln!("   {why}: walks are timed as if flat");
        if slopes_path.exists() {
            std::fs::remove_file(&slopes_path)?;
        }
        Ok(())
    };
    let old: Option<store::Store> = terrain_path
        .exists()
        .then(|| io::load(&terrain_path, store::TERRAIN_SCHEMA))
        .transpose()
        .map_err(|e| eprintln!("   warning: {e:#}: the heights kept are not used"))
        .ok()
        .flatten();
    let local = dem_path
        .exists()
        .then(|| Dem::open(&dem_path))
        .transpose()
        .map_err(|e| eprintln!("   warning: the terrain model {} cannot be read ({e:#})", dem_path.display()))
        .ok()
        .flatten();
    let url = std::fs::read_to_string(data.join(manifest::DEM_URL))
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let open_url = || -> Option<Dem> {
        let u = url.as_deref()?;
        eprintln!("   reading the terrain model at {u}");
        Dem::open_url(u).map_err(|e| eprintln!("   warning: the terrain model at {u} cannot be read ({e:#})")).ok()
    };
    let mut remote = None;
    let grid = match local.as_ref().map(|d| d.grid).or(old.as_ref().map(|o| o.grid)) {
        Some(g) => g,
        None => match open_url() {
            Some(d) => remote.insert(d).grid,
            None => {
                return flat(format!(
                    "no terrain model at {} and no heights kept of one (scripts/fetch-data.sh --elevation)",
                    dem_path.display()
                ))
            }
        },
    };
    let graph: WalkGraph = io::load(&built.join(manifest::WALKGRAPH), WALKGRAPH_SCHEMA)?;
    let keys = store::needed(&graph, &grid);
    let mut made = store::make(&keys, old.as_ref(), local.as_ref().or(remote.as_ref()))?;
    if made.missing > 0 && local.is_none() && remote.is_none() {
        if let Some(d) = open_url() {
            made = store::make(&keys, old.as_ref(), Some(remote.insert(d)))?;
        }
    }
    eprintln!(
        "   the walks read {} heights of the terrain model: {} kept, {} read from {} of its tiles, {} missing",
        keys.len(),
        made.kept,
        made.read,
        made.tiles,
        made.missing
    );
    if let Some(dem) = local.as_ref().or(remote.as_ref()).filter(|d| d.failed_tiles() > 0) {
        return flat(format!("{} tiles of the terrain model cannot be read", dem.failed_tiles()));
    }
    if made.missing * 2 > keys.len() {
        return flat(format!("{} of the {} heights the walks read are missing", made.missing, keys.len()));
    }
    if made.changed {
        drop(old);
        io::save(&terrain_path, store::TERRAIN_SCHEMA, &made.store)?;
    }
    let (edges, st) = kante_elevation::build(&graph, &made.store);
    eprintln!(
        concat!(
            "   {} edges on the ground, {} bridges and tunnels ({} with no end on the ground), ",
            "{} flights of stairs; {} nodes outside the terrain model, {} segments steeper than {:.0} %"
        ),
        st.ground,
        st.spans,
        st.spans_unanchored,
        st.stairs,
        st.no_height,
        st.clamped,
        kante_elevation::MAX_GRADE * 100.0
    );
    if st.no_height * 2 > graph.nodes.len() {
        return flat(format!(
            "the terrain model {} has no height for {} of {} nodes",
            dem_path.display(),
            st.no_height,
            graph.nodes.len()
        ));
    }
    io::save(&slopes_path, SLOPES_SCHEMA, &Slopes::from_dense(graph_fingerprint(&graph), made.store.source, &edges))
}

// The binary may be built elsewhere. Package the checkout being released.
fn station_source() -> Result<PathBuf> {
    let cwd = std::env::current_dir()?;
    let root = cwd
        .ancestors()
        .find(|p| p.join("engine/rust/Cargo.toml").is_file())
        .context("run kante build in a Santiago checkout to include station graphs")?;
    Ok(root.join("data/stations3d"))
}

fn station_graphs(source: &Path, dest: &Path) -> Result<()> {
    use kante_answer::stations::Stations;
    use std::fs;

    let source = source.canonicalize().with_context(|| source.display().to_string())?;
    let index = fs::read_to_string(source.join("index.js")).context("read station index.js")?;
    fs::create_dir_all(dest)?;
    let in_place = source == dest.canonicalize()?;
    let graphs = source.clone();
    let stations = Stations::new(&index, move |key| Ok(fs::read_to_string(graphs.join(format!("{key}.js")))?))
        .context("parse station index.js")?;
    let write = |name: &str, data: &str| -> Result<()> {
        if !in_place {
            let path = dest.join(name);
            use std::io::Write;
            let mut file = fs::File::create(&path).with_context(|| format!("create {}", path.display()))?;
            file.write_all(data.as_bytes())?;
            // rsync and the receiving server can reuse unchanged files across releases.
            file.set_modified(source.join(name).metadata()?.modified()?)?;
        }
        Ok(())
    };
    stations.for_each_model(|key, data| write(&format!("{key}.js"), data))?;
    write("index.js", &index)
}

#[test]
fn station_graphs_for_release() -> Result<()> {
    use serde_json::json;
    use std::fs;

    let source = station_source()?;
    let dest = std::env::temp_dir().join(format!("kante-stations-{}", std::process::id()));
    fs::create_dir(&dest)?;
    station_graphs(&source, &dest)?;
    assert!(fs::read_dir(&dest)?.count() >= 236); // index and 235 distinct models
    for name in ["index.js", "zurich.js"] {
        assert_eq!(dest.join(name).metadata()?.modified()?, source.join(name).metadata()?.modified()?);
        assert!(fs::read(dest.join(name))? == fs::read(source.join(name))?, "{name}");
    }
    for name in ["zurich.solid.js", "solid-index.js", "_fixture.js"] {
        assert!(!dest.join(name).exists());
    }

    // A local build may already be in the source directory. It must still validate the graphs.
    station_graphs(&dest, &dest)?;
    fs::write(dest.join("index.js"), r#"window.STATION3D_INDEX = {"8503000":"zurich"};"#)?;
    let graph = dest.join("zurich.js");
    for graph_data in [
        json!({"edges":[]}),
        json!({"edges":[{"a":0,"b":1}]}),
        json!({"nodes":[[0,0,0],[1,0,0]], "edges":[{"a":0,"b":1},{"a":1,"b":2}]}),
    ] {
        let model = json!({"key":"zurich", "origin":[0,0], "stops":[], "graph":graph_data});
        fs::write(&graph, format!(r#"station["zurich"] = {model};"#))?;
        let error = station_graphs(&dest, &dest).unwrap_err();
        assert!(error.to_string().contains("invalid station graph zurich.js"), "{error:#}");
    }
    fs::remove_file(graph)?;
    let error = station_graphs(&dest, &dest).unwrap_err();
    assert!(error.to_string().contains("read zurich.js"), "{error:#}");
    fs::remove_dir_all(dest)?;
    Ok(())
}

pub fn run(args: &Args) -> Result<()> {
    let (data, without_register) = (data_dir(args), args.has("without-register"));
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
    if only.is_none() {
        timed("station graphs", || station_graphs(&station_source()?, &data.join("stations3d")))?;
    }
    let mut b = Build {
        m: Manifest::read(&built),
        only,
        force: args.has("force"),
        outside: Box::new(|i: &Input| match i {
            Input::Opt(manifest::WALK_BBOX) => bbox_arg.clone(),
            Input::Opt(manifest::WITHOUT_REGISTER) => without_register.to_string(),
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
        b.run("timetable", |_| {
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

    let mut buildings: Option<kante_osm::buildings::BuildingsRaw> = None;
    let osm_wanted = b.wanted("osm");
    let doors_wanted = osm_wanted || b.wanted("doors");
    if doors_wanted {
        timed("buildings", || {
            eprintln!("   extracts: {}", names(&pbfs));
            let br = kante_osm::buildings::import_buildings(&pbfs, bbox.as_ref())?;
            eprintln!("   {} buildings, {} mapped entrances", br.len(), br.entrances.len());
            buildings = Some(br);
            Ok(())
        })?;
    }
    if osm_wanted {
        b.run("osm", |_| {
            let (graph, extract, _) = kante_osm::import_full(&kante_osm::OsmOptions { pbfs: pbfs.clone(), bbox }, buildings.as_ref())?;
            eprintln!("   {} nodes, {} edges, {} platforms", graph.nodes.len(), graph.edges.len(), extract.platforms.len());
            let (attrs, st) = kante_osm::attrs::import_attrs(&pbfs, &graph, bbox.as_ref())?;
            eprintln!(
                concat!(
                    "   {} edges ({:.0} km) of roads whose sidewalks are drawn apart, {} car-only, ",
                    "{} away from traffic, {} with hours ({} by an area's; {} of {} hours readable), {} crossing=no nodes"
                ),
                st.separate_edges, st.separate_m / 1000.0, st.car_only_edges, st.favoured_edges,
                st.hours_edges, st.hours_by_area, st.hours_readable, st.hours, st.crossing_no_nodes
            );
            eprintln!("   {} carriageway edges say where their sidewalks are, {} with one on one side only", st.kerb_tagged_edges, st.kerb_sided_edges);
            io::save(&out(manifest::WALKGRAPH), WALKGRAPH_SCHEMA, &graph)?;
            io::save(&out(manifest::WALKATTR), WALKATTR_SCHEMA, &attrs)?;
            io::save(&out(manifest::EXTRACT), EXTRACT_SCHEMA, &extract)
        })?;
    }
    if doors_wanted {
        b.run("doors", |m| {
            let (raw_b, reg_path) = (buildings.take().expect("buildings read above"), data.join(manifest::REGISTER));
            let register = match (reg_path.exists(), without_register) {
                (true, _) => match kante_link::register::read(&reg_path, bbox.as_ref()) {
                    Ok(r) => r,
                    Err(e) if without_register => {
                        eprintln!("   warning: {e:#}; doors from OpenStreetMap only (--without-register)");
                        Vec::new()
                    }
                    Err(e) => bail!(
                        "the building address register {} cannot be read: {e:#} (scripts/fetch-data.sh --register; --without-register builds without it)",
                        reg_path.display()
                    ),
                },
                (false, true) => {
                    eprintln!("   no {}: doors from OpenStreetMap only (--without-register)", reg_path.display());
                    Vec::new()
                }
                (false, false) => bail!("no building address register at {} (scripts/fetch-data.sh --register; --without-register builds without it)", reg_path.display()),
            };
            let router = kante_walk::WalkRouter::new(Arc::new(load_walk_graph(m, &built, false)?));
            let rails = kante_link::doors::extract_ground_rails(&io::load::<OsmExtract>(&out(manifest::EXTRACT), EXTRACT_SCHEMA)?);
            let (doors, st) = kante_link::doors::build_with_rails(&raw_b, &register, &router, rails);
            eprintln!(
                "   {} addresses; {} doors from the register; {} doors, {} buildings ({} doors too far from any way, {} joined only through a building)",
                register.len(), st.register_doors, doors.doors.len(), doors.buildings.len(), st.unattached, st.through_only
            );
            let facing = |f: u8| (0..doors.doors.len() as u32).filter(|&d| doors.door_faces(d) == f).count();
            let crossing = doors.attach.iter().filter(|a| a.crosses().is_some()).count();
            eprintln!(
                "   {} doors look onto their address's street, {} onto another; {} of {} ways out walk over a carriageway",
                facing(DOOR_FACES_OWN), facing(DOOR_FACES_OTHER), crossing, doors.attach.len()
            );
            if st.register_doors < 1_000_000 && !without_register {
                bail!(
                    "only {} doors from the building address register {}, fewer than a million: not building (--without-register builds without it)",
                    st.register_doors, reg_path.display()
                );
            }
            io::save(&out(manifest::DOORS), DOORS_SCHEMA, &kante_link::doors::DoorIndex::new(doors))
        })?;
    }
    if b.wanted("elevation") {
        b.run("elevation", |_| run_elevation(&data, &built))?;
    }
    if b.wanted("walkindex") {
        b.run("walkindex", |m| {
            io::save(
                &out(manifest::WALKINDEX),
                kante_walk::WALKINDEX_SCHEMA,
                &kante_walk::WalkRouter::index(&load_walk_graph(m, &built, true)?),
            )
        })?;
    }
    if b.wanted("links") {
        b.run("links", |m| {
            let tt: Timetable = io::load(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?;
            let router = kante_walk::WalkRouter::new(Arc::new(load_walk_graph(m, &built, true)?));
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
        b.run("shapes", |_| {
            let input = kante_shapes::Input::of(&io::load::<Timetable>(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?);
            let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
            let (shapes, st) = kante_shapes::build_input(input, &pbfs, threads)?;
            eprintln!(
                concat!(
                    "   {} of {} patterns laid out as {} shapes ({} along their line's route relation); ",
                    "hops: {} on the network, {} along the relation, {} straight ({} at a stop off the map, {} others; {:.1} % of the length); ",
                    "{} distinct hops, {} points; boarding point to track or road: median {:.1} m, p95 {:.1} m"
                ),
                st.laid_out, st.patterns, st.shapes, st.with_relation, st.hops[0], st.hops[1], st.hops[2],
                st.straight_off_map, st.straight_other, 100.0 * st.straight_m / st.all_m.max(1.0), st.unique_hops, st.points, st.snap_p50, st.snap_p95
            );
            if std::env::var_os("KANTE_SHAPES_SAMPLES").is_some() {
                for s in &st.samples { eprintln!("   straight: {s}"); }
            }
            io::save(&out(manifest::SHAPES), kante_shapes::SHAPES_SCHEMA, &shapes)
        })?;
    }
    if b.wanted("search") {
        b.run("search", |_| {
            let (tt, off, pbfs) = (
                io::load::<Timetable>(&out(manifest::TIMETABLE), TIMETABLE_SCHEMA)?,
                official_inputs(&data),
                extracts(&data, false),
            );
            eprintln!("   extracts: {}", names(&pbfs));
            let pictures = data.join(manifest::WIKIDATA);
            let idx = kante_search::build_with(
                &tt,
                &pbfs,
                None,
                &off,
                pictures.exists().then_some(pictures.as_path()),
                &mut |l| eprintln!("   {l}"),
            )?;
            drop(off);
            let st = idx.stats();
            eprintln!(
                "   {} stations, {} places, {} streets, {} houses, {} tokens; {} MB; built with: {}",
                st.stations,
                st.places,
                st.streets,
                st.houses,
                st.tokens,
                st.heap_bytes >> 20,
                if idx.sources().is_empty() { "OpenStreetMap only".into() } else { idx.sources().join(", ") }
            );
            kante_search::save(&out(manifest::SEARCH), &idx)
        })?;
    }
    eprintln!("build complete: {}", built.display());
    Ok(())
}
