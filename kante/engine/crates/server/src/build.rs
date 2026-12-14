//! `kante build`: raw inputs in `data/raw` → caches in `data/built`.
//!
//! The steps, what each reads and what it writes are the table [`crate::manifest::STEPS`]:
//!
//! | step        | input                                   | output                              |
//! |-------------|-----------------------------------------|-------------------------------------|
//! | `timetable` | `raw/gtfs/gtfs.zip`, `raw/atlas/`       | `timetable.bin`                     |
//! | `osm`       | the map's extracts (below), `--walk-bbox` | `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin` |
//! | `doors`     | the extracts, the three files above, `raw/register/adr.csv.zip`, `--walk-bbox`, `--without-register` | `doors.bin` |
//! | `elevation` | `walkgraph.bin`, `raw/dem/swissaltiregio.tif` | `slopes.bin` (none without the terrain model) |
//! | `walkindex` | `walkgraph.bin`, `walkattr.bin`, `slopes.bin` | `walkindex.bin` |
//! | `links`     | `timetable.bin`, `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin`, `slopes.bin` | `links.bin`, `walkislands.bin` (+ incremental `links-cache.bin`) |
//! | `shapes-net` | the extracts                           | `shapes-net.bin`: rail/road network for shape matching |
//! | `shapes`    | `timetable.bin`, `shapes-net.bin`       | `shapes.bin`: each pattern's way on rails and roads |
//! | search-places | map extracts, registers, place names and pictures | search-places.bin |
//! | search | timetable.bin and search-places.bin | search.bin (stations) |
//! | `tiles`     | `timetable.bin`, `links.bin` (floors; optional) | `platforms.tiles`: the app's platform tiles (docs/dach/tiles.md) |
//!
//! The table is Switzerland's. `--regions ch,de,at` (else `KANTE_REGIONS`, else Switzerland alone) names the regions
//! the engine is built for (`kante_core::region`, docs/dach/contracts.md): each step then also has the raw inputs of
//! the kinds it reads from every further region (`manifest::step_for`), under `raw/<region>/`.
//!
//! A step runs when it is named in `--only` (then only those named run, except that `osm` also runs `doors`, which
//! refer to the graph's edges), with `--force`, or when the manifest
//! (`built/manifest.json`, see `manifest.rs`) says its outputs are stale: missing, written by something else or in
//! another format, or made from inputs that have changed or been built again since. Each step that runs records its
//! outputs there, so the steps after it see them as new inputs: a new timetable makes the links, shapes and search
//! index again, a new walk graph the doors, slopes and links.
//!
//! The map's extracts are read as one: `raw/osm/switzerland-latest.osm.pbf`, and where they are there
//! `raw/osm/liechtenstein-latest.osm.pbf` (whole) and the pieces of the countries around in `raw/osm/border/` that
//! `kante clip` cut round the timetable's stops (`kante_osm::clip`), so that walks at the stops abroad and across the
//! border have their ways. An object in two of them is read once.
//!
//! Without the terrain model (`scripts/fetch-data.sh --elevation`) there is no `slopes.bin` and walks are timed
//! as if the country were flat.
//!
//! The building address register gives most buildings their doors: without it (missing, unreadable, or fewer than a
//! million doors from it) the build fails, unless `--without-register` (a regional extract, a test) says to build
//! with OpenStreetMap's doors only.
//!
//! The search reads the register too (every address with its postcode and locality), and swisstopo's directory of
//! localities and postcodes and swissNAMES3D (`scripts/fetch-data.sh --search`): all three optional for it, each one
//! missing or unreadable said and left out.

mod search;

use crate::manifest::{self, step_for, Check, Input, Manifest};
use kante_core::region::{self, Region};
use crate::Args;
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::*;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

fn timed<T>(name: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    eprintln!("== {name}");
    let t = Instant::now();
    let r = f().with_context(|| name.to_string())?;
    eprintln!("== {name} done in {:.1}s", t.elapsed().as_secs_f32());
    // hand what the step freed back to the system, so the next one does not add its peak on top
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: malloc_trim only releases free heap memory; no Rust object is touched.
    unsafe {
        libc::malloc_trim(0);
    }
    Ok(r)
}

fn parse_bbox(s: &str) -> Result<BBox> {
    let v: Vec<f64> = s.split(',').map(|x| x.trim().parse::<f64>()).collect::<Result<_, _>>().context("--walk-bbox")?;
    if v.len() != 4 {
        bail!("--walk-bbox takes south,west,north,east");
    }
    Ok(BBox::from_deg(v[0], v[1], v[2], v[3]))
}

/// The extracts the map is read from for Switzerland (kept for compatibility; see [`extracts_for`]).
pub fn extracts(data: &Path, abroad: bool) -> Vec<PathBuf> {
    extracts_for(data, &[&region::CH], abroad)
}

/// The map extracts declared by `regions` (`kante_core::region::Region::extracts`), those that
/// exist on disk. Full country/state extracts come first (in table order, sorted within folders),
/// followed by border cuts (`format == "pbf-cuts"`) when `abroad` is true, so fresh whole extracts
/// always take precedence over border cuts where they overlap.
pub fn extracts_for(data: &Path, regions: &[&Region], abroad: bool) -> Vec<PathBuf> {
    let collect = |cuts: bool, out: &mut Vec<PathBuf>| {
        for r in regions {
            for s in r.extracts {
                if (s.format == "pbf-cuts") != cuts {
                    continue;
                }
                let p = data.join(s.path);
                if p.is_dir() {
                    let mut files: Vec<PathBuf> = std::fs::read_dir(&p)
                        .map(|rd| rd.flatten().map(|e| e.path()).filter(|f| f.is_file() && f.to_string_lossy().ends_with(".osm.pbf")).collect())
                        .unwrap_or_default();
                    files.sort();
                    out.extend(files);
                } else if p.exists() {
                    out.push(p);
                }
            }
        }
    };
    let mut out = Vec::new();
    collect(false, &mut out);
    if abroad {
        collect(true, &mut out);
    }
    out
}

/// Whether step `name` reads the inputs of regions beyond Switzerland (`kante_core::region`): a stream that teaches a
/// step to read them names it here, and the build's warning for it goes.
fn reads_region(name: &str) -> bool {
    const READ: &[&str] = &["osm", "doors", "elevation", "shapes-net", "search-places", "timetable"];
    READ.contains(&name)
}

/// The steps' bookkeeping: which to run, and what each that ran wrote.
struct Build<'a> {
    m: Manifest,
    only: Option<Vec<&'a str>>,
    force: bool,
    /// What a raw input or an option is now.
    outside: Box<dyn Fn(&Input) -> String + 'a>,
    /// The regions the engine is built for: each step's inputs are Switzerland's and theirs (`manifest::step_for`).
    regions: Vec<&'static Region>,
}

impl Build<'_> {
    /// Whether step `name` is to run: named in `--only`, `--force`, or its outputs stale (the one rule, `manifest.rs`).
    fn wanted(&self, name: &str) -> bool {
        match &self.only {
            Some(list) => list.contains(&name),
            None if self.force => true,
            None => match self.m.check(&step_for(name, &self.regions), Some(&*self.outside)) {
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

    /// Runs step `name` and records what it wrote, made from its inputs as they were when it started.
    fn run(&mut self, name: &str, f: impl FnOnce(&Manifest) -> Result<()>) -> Result<()> {
        let s = &step_for(name, &self.regions);
        let inputs = self.m.inputs_now(s, &*self.outside);
        kante_core::mem::reset_peak();
        timed(name, || f(&self.m))?;
        eprintln!("   memory: heap peak {:.0} MB in this step; {}", kante_core::mem::mb(kante_core::mem::heap_peak()), kante_core::mem::line());
        self.m.record(s, inputs).context("built/manifest.json")
    }
}

/// The search's official inputs (kante-search's `official.rs`), national: each one that is missing or cannot be read
/// is said and left out; the search then has OpenStreetMap's addresses or places only.
fn official_inputs(data: &Path) -> kante_search::Official {
    let mut off = kante_search::Official::default();
    let reg = data.join(manifest::REGISTER);
    if reg.exists() {
        let read = kante_link::register::for_each(&reg, None, |r| off.add_address(r.street, r.number, r.postcode, r.locality, r.municipality, r.canton, r.pos));
        match read {
            Ok(_) => {
                off.register_loaded();
                eprintln!("   {} addresses from the building address register", off.address_count());
            }
            Err(e) => {
                eprintln!("   warning: {e:#}: the search has OpenStreetMap's addresses only");
                off = kante_search::Official::default();
            }
        }
    } else {
        eprintln!("   no {}: the search has OpenStreetMap's addresses only (scripts/fetch-data.sh --register)", reg.display());
    }
    let loc = data.join(manifest::LOCALITIES);
    if loc.exists() {
        match off.read_localities(&loc) {
            Ok(n) => eprintln!("   {n} localities and postcodes from the directory"),
            Err(e) => eprintln!("   warning: {e:#}: no postcodes from the directory"),
        }
    } else {
        eprintln!("   no {}: no postcodes from the directory (scripts/fetch-data.sh --search)", loc.display());
    }
    let names = data.join(manifest::NAMES);
    if names.exists() {
        match off.read_names(&names, None) {
            Ok(n) => eprintln!("   {n} names from swissNAMES3D"),
            Err(e) => eprintln!("   warning: {e:#}: no names from swissNAMES3D"),
        }
    } else {
        eprintln!("   no {}: no names from swissNAMES3D (scripts/fetch-data.sh --search)", names.display());
    }
    off
}

pub fn run(args: &Args) -> Result<()> {
    let data = args.data_dir();
    let built = data.join("built");
    std::fs::create_dir_all(&built)?;
    let without_register = args.has("without-register");
    let only: Option<Vec<&str>> = args.get("only").map(|s| s.split(',').map(str::trim).collect());
    if let Some(bad) = only.iter().flatten().find(|n| !manifest::STEPS.iter().any(|s| s.name == **n)) {
        bail!("--only {bad}: no such step (steps: {})", manifest::STEPS.iter().map(|s| s.name).collect::<Vec<_>>().join(", "));
    }
    let regions = region::select(args.get("regions")).map_err(|e| anyhow::anyhow!("--regions / {}: {e}", region::ENV))?;
    if !region::is_default(&regions) {
        eprintln!("regions: {}", regions.iter().map(|r| r.id).collect::<Vec<_>>().join(", "));
        // Until each stream's step reads them, a further region's inputs are named in the manifest and not read: said
        // here, once, so that a build for three regions that is Switzerland's is not taken for more.
        for r in regions.iter().filter(|r| r.id != region::DEFAULT) {
            for s in manifest::STEPS {
                let paths: Vec<&str> = manifest::region_kinds(s.name).iter().flat_map(|k| r.paths(*k)).collect();
                if !paths.is_empty() && !reads_region(s.name) {
                    eprintln!("   warning: {}: the {} step does not read {} yet", r.id, s.name, paths.join(", "));
                }
            }
        }
    }
    let bbox_arg = args.get("walk-bbox").unwrap_or("").trim().to_string();
    let bbox = (!bbox_arg.is_empty()).then(|| parse_bbox(&bbox_arg)).transpose()?;
    // (the regions, for the steps that read theirs: doors, elevation)
    let picked: Vec<&'static Region> = regions.clone();
    let mut b = Build {
        m: Manifest::read(&built),
        only,
        force: args.has("force"),
        outside: Box::new(|i: &Input| match i {
            Input::Opt(manifest::WALK_BBOX) => bbox_arg.clone(),
            Input::Opt(manifest::WITHOUT_REGISTER) => without_register.to_string(),
            i => manifest::path_id(&data.join(i.name())),
        }),
        regions,
    };

    let tt_path = built.join(manifest::TIMETABLE);
    let ttindex_path = built.join(manifest::TTINDEX);
    let graph_path = built.join(manifest::WALKGRAPH);
    let extract_path = built.join(manifest::EXTRACT);
    let attrs_path = built.join(manifest::WALKATTR);
    let links_path = built.join(manifest::LINKS);
    let search_path = built.join(manifest::SEARCH);
    let doors_path = built.join(manifest::DOORS);
    let slopes_path = built.join(manifest::SLOPES);
    let dem_path = data.join(manifest::DEM);
    let dem_url_path = data.join(manifest::DEM_URL);
    let terrain_path = data.join(manifest::TERRAIN);
    let pbfs = extracts_for(&data, &b.regions, true);
    let has_ch = b.regions.iter().any(|r| r.id == region::DEFAULT);
    let names = |v: &[PathBuf]| v.iter().map(|p| p.file_name().unwrap_or_default().to_string_lossy().into_owned()).collect::<Vec<_>>().join(", ");

    if b.wanted("timetable") {
        b.run("timetable", |_| {
            let atlas = data.join(manifest::ATLAS);
            let tt = if region::is_default(&picked) {
                kante_gtfs::import(&kante_gtfs::ImportOptions {
                    gtfs_zip: data.join(manifest::GTFS),
                    atlas_dir: atlas.join("traffic-point.csv").exists().then_some(atlas),
                    min_headway_s: 300,
                })?
            } else {
                // Further regions (stream A): every feed of the regions into one timetable, joined
                // (docs/dach/join.md). What the join did is written beside the caches, and a join past its limits
                // fails the build.
                let (inputs, missing) = kante_gtfs::feed_inputs(&data, &picked, 300);
                for m in &missing {
                    eprintln!("   warning: {m}");
                }
                let today = time::from_unix(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)).0;
                let imported = kante_gtfs::import_feeds(&inputs, Some(today))?;
                let report = built.join("join-report.txt");
                std::fs::write(&report, imported.join.to_string())?;
                for w in &imported.join.warnings {
                    eprintln!("   WARNING: {w}");
                }
                eprintln!("   join: {} (report: {})", imported.join.summary(), report.display());
                imported.join.check()?;
                imported.timetable
            };
            eprintln!("   {} stations, {} boarding points, {} patterns, {} trips", tt.stations.len(), tt.stops.len(), tt.patterns.len(), tt.trips.len());
            for f in &tt.feeds {
                eprintln!("   feed {} ({}): {} to {}", f.id, f.name, time::fmt_date(f.start_date), time::fmt_date(f.end_date));
            }
            let keyed = (0..tt.stations.len() as u32).filter(|&s| !tt.station_key(s).is_empty()).count();
            let placed = (0..tt.stops.len() as u32).filter(|&s| !matches!(tt.stop_source(s), PosSource::Feed | PosSource::Unknown)).count();
            eprintln!("   {keyed} stations with a registry key, {placed} boarding points placed by a registry");
            io::save(&tt_path, TIMETABLE_SCHEMA, &tt)
        })?;
    }

    if b.wanted("ttindex") {
        b.run("ttindex", |_| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            let idx = TimetableIndex::build(&tt);
            eprintln!(
                "   {} trip ids, {} sjyids, {} station ids, {} stop ids, {} grid tiles",
                idx.trip_gtfs_keys.len(),
                idx.sjyid_keys.len(),
                idx.station_id_keys.len(),
                idx.stop_id_keys.len(),
                idx.stop_grid.tiles()
            );
            io::save(&ttindex_path, TTINDEX_SCHEMA, &idx)
        })?;
    }

    let osm_wanted = b.wanted("osm");
    // the doors refer to the graph's edges: built again whenever the graph is, even with `--only osm`
    let doors_wanted = osm_wanted || b.wanted("doors");
    // Index PBF blob offsets once for both `osm` and `doors`, without holding buildings across steps.
    let pbf_set: Option<kante_osm::pbf::PbfSet> = if osm_wanted || doors_wanted {
        if pbfs.is_empty() {
            bail!("no OSM extracts found for the selected regions");
        }
        eprintln!("   extracts: {}", names(&pbfs));
        Some(kante_osm::pbf::PbfSet::open(&pbfs)?)
    } else {
        None
    };
    if osm_wanted {
        let pbf_set = pbf_set.as_ref().expect("indexed above");
        b.run("osm", |_| {
            let (graph, extract, _) = kante_osm::import_with_set(pbf_set, bbox, None, true)?;
            eprintln!("   {} nodes, {} edges, {} platforms", graph.nodes.len(), graph.edges.len(), extract.platforms.len());
            io::save(&graph_path, WALKGRAPH_SCHEMA, &graph)?;
            io::save(&extract_path, EXTRACT_SCHEMA, &extract)?;
            // Drop heap WalkGraph and OsmExtract and reload WalkGraph mapped in place (0 private RAM)
            // before reading edge/node attributes.
            drop((graph, extract));
            #[cfg(all(target_os = "linux", target_env = "gnu"))]
            // SAFETY: malloc_trim only releases free heap pages back to the OS.
            unsafe {
                libc::malloc_trim(0);
            }
            let graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            let (attrs, st) = kante_osm::attrs::import_attrs_set(pbf_set, &graph, bbox.as_ref())?;
            eprintln!(
                "   {} edges ({:.0} km) of roads whose sidewalks are drawn apart, {} car-only, {} away from traffic, {} with hours ({} by an area's; {} of {} hours readable), {} crossing=no nodes",
                st.separate_edges,
                st.separate_m / 1000.0,
                st.car_only_edges,
                st.favoured_edges,
                st.hours_edges,
                st.hours_by_area,
                st.hours_readable,
                st.hours,
                st.crossing_no_nodes
            );
            eprintln!("   {} carriageway edges say where their sidewalks are, {} with one on one side only", st.kerb_tagged_edges, st.kerb_sided_edges);
            io::save(&attrs_path, WALKATTR_SCHEMA, &attrs)
        })?;
    }

    // the doors refer to the walk graph's edges: built again whenever the graph is, tiled spatially so
    // building outlines and their index stay within bounded memory even for all of DACH
    if doors_wanted {
        let pbf_set = pbf_set.as_ref().expect("indexed above");
        b.run("doors", |m| {
            let tile_spec = kante_osm::buildings::TileSpec::from_env();
            let mut tiles = timed("buildings", || {
                let t = kante_osm::buildings::extract_building_tiles(pbf_set, bbox.as_ref(), tile_spec)?;
                eprintln!("   {} buildings, {} mapped entrances ({} tiles)", t.total_owned, t.total_entrances, t.tile_keys().len());
                Ok(t)
            })?;
            // the official address register gives the buildings without a mapped door theirs; without it, OSM's doors only.
            // The registers are read into the tiles' temporary files as they are read (kante_link::register_tiles):
            // the step holds one tile's addresses at a time, not every register's.
            let mut register = kante_link::register_tiles::RegisterTiles::new(tiles.spec, &tiles.tile_keys());
            let reg_path = data.join(manifest::REGISTER);
            if has_ch && reg_path.exists() {
                match kante_link::register::tile_of(kante_link::register::Kind::Swiss, &reg_path, bbox.as_ref(), &mut register) {
                    Ok(_) => {}
                    Err(e) if without_register => eprintln!("   warning: {e:#}; doors from OpenStreetMap only (--without-register)"),
                    Err(e) => bail!("the building address register {} cannot be read: {e:#} (scripts/fetch-data.sh --register; --without-register builds without it)", reg_path.display()),
                }
            } else if has_ch && without_register {
                eprintln!("   no {}: doors from OpenStreetMap only (--without-register)", reg_path.display());
            } else if has_ch {
                bail!("no building address register at {} (scripts/fetch-data.sh --register; --without-register builds without it)", reg_path.display());
            }
            // the other regions' registers, where they have one (Austria's, the German states': kante_core::region's
            // `registers`): a region without one has OpenStreetMap's doors; one that is there but cannot be read stops
            // the build
            for r in picked.iter().filter(|r| r.id != region::DEFAULT) {
                for src in r.registers {
                    let Some(kind) = kante_link::register::Kind::of_format(src.format) else { bail!("{}: register {} of a format no reader knows ({})", r.id, src.id, src.format) };
                    let files = kante_link::register::files(&data.join(src.path));
                    if files.is_empty() {
                        eprintln!("   {}: no {} at {}: doors from OpenStreetMap only there", r.id, src.id, src.path);
                    }
                    for path in files {
                        let n = kante_link::register::tile_of(kind, &path, bbox.as_ref(), &mut register).with_context(|| format!("the address register {} cannot be read (scripts/fetch/{}.sh)", path.display(), r.id))?;
                        eprintln!("   {}: {} addresses from {}", r.id, n, path.display());
                    }
                }
            }
            let mut graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            // the attributes say which carriageways are busy (a door's way out across one counts more)
            graph.attrs = crate::state::load_attrs(m, &built, &graph).unwrap_or_default();
            let extract: OsmExtract = io::load(&extract_path, EXTRACT_SCHEMA)?;
            let (ix, st) = kante_link::doors::build_tiled_from(&mut tiles, &mut register, &graph, &extract)?;
            let doors = &ix.doors;
            eprintln!(
                "   {} addresses; {} doors from the register; {} doors, {} buildings ({} doors too far from any way, {} joined only through a building)",
                register.len(),
                st.register_doors,
                doors.doors.len(),
                doors.buildings.len(),
                st.unattached,
                st.through_only
            );
            let facing = |f: u8| doors.doors.iter().filter(|d| d.faces == f).count();
            let crossing = doors.attach.iter().filter(|a| a.crosses().is_some()).count();
            eprintln!("   {} doors look onto their address's street, {} onto another; {} of {} ways out walk over a carriageway", facing(DOOR_FACES_OWN), facing(DOOR_FACES_OTHER), crossing, doors.attach.len());
            if has_ch && st.register_doors < 1_000_000 && !without_register {
                bail!("only {} doors from the building address register {}, fewer than a million: not building (--without-register builds without it)", st.register_doors, reg_path.display());
            }
            io::save(&doors_path, DOORS_SCHEMA, &ix)
        })?;
    }
    // the slopes of the graph's edges, from the terrain models (kante_elevation::step: the Swiss model, then terrain
    // tiles where configured); without any, none (a slopes.bin left from one is removed). A region without heights is
    // timed flat on its own and said so in built/terrain.json.
    if b.wanted("elevation") {
        b.run("elevation", |_| {
            use kante_elevation::step;
            let graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            let mut models = vec![step::Model::Lv95 { dem: dem_path.clone(), url: dem_url_path.clone(), kept: terrain_path.clone() }];
            // further regions' terrain (kante_core::region's `terrain`): Terrarium tiles at the URL in the file listed,
            // asked within the region's bounds; the heights the walks read kept beside it
            let mut parts = Vec::new();
            for r in picked.iter().filter(|r| r.id != region::DEFAULT) {
                let area = kante_elevation::layers::Area::BBox(kante_core::geo::BBox::from_deg(r.bounds[1], r.bounds[0], r.bounds[3], r.bounds[2]));
                parts.push(step::Region { id: r.id.to_string(), area: area.clone() });
                for src in r.terrain.iter().filter(|s| s.format == "pmtiles-terrarium-url") {
                    let url = data.join(src.path);
                    let kept = url.with_file_name("terrain.bin");
                    models.push(step::Model::Terrarium { url, kept, area: area.clone() });
                }
            }
            // (built for Switzerland alone: one region, the whole map, as always)
            let parts = if parts.is_empty() {
                Vec::new()
            } else {
                let ch = region::CH.bounds;
                let mut v = vec![step::Region { id: region::DEFAULT.to_string(), area: kante_elevation::layers::Area::BBox(kante_core::geo::BBox::from_deg(ch[1], ch[0], ch[3], ch[2])) }];
                v.extend(parts);
                v
            };
            let (out, report, why) = step::run(&graph, &models, &parts, &mut |l| eprintln!("   {l}"))?;
            // what each region got, for the meta (written only when there is more than Switzerland)
            if !parts.is_empty() {
                std::fs::write(built.join(manifest::TERRAIN_REPORT), serde_json::to_vec_pretty(&report)?)?;
            }
            let Some(out) = out else {
                eprintln!("   {}: walks are timed as if flat", why.unwrap_or_default());
                if slopes_path.exists() {
                    std::fs::remove_file(&slopes_path)?;
                }
                return Ok(());
            };
            let st = out.stats;
            eprintln!(
                "   {} edges on the ground, {} bridges and tunnels ({} with no end on the ground), {} flights of stairs; {} nodes outside the terrain model, {} segments steeper than {:.0} %",
                st.ground,
                st.spans,
                st.spans_unanchored,
                st.stairs,
                st.no_height,
                st.clamped,
                kante_elevation::MAX_GRADE * 100.0
            );
            // (the graph is mapped: its pages let go as they are read, as in the step)
            let fp = kante_core::graph_fingerprint_with(&graph, &|| graph.nodes.release());
            io::save(&slopes_path, SLOPES_SCHEMA, &Slopes { graph: fp, source: out.source, edges: out.edges.into() })
        })?;
    }

    // what the walk router derives from the graph, its attributes and slopes: read in place by the server
    if b.wanted("walkindex") {
        b.run("walkindex", |m| {
            let mut graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            graph.slopes = crate::state::load_slopes(m, &built, &graph).unwrap_or_default();
            graph.attrs = crate::state::load_attrs(m, &built, &graph).unwrap_or_default();
            let ix = kante_walk::WalkRouter::index(&graph);
            io::save(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA, &ix)
        })?;
    }

    // the links refer to the graph's edges and the timetable's stops, and their footpaths are timed with the slopes
    if b.wanted("links") {
        let force = b.force;
        let links_cache_path = built.join("links-cache.bin");
        b.run("links", |m| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            let mut graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            graph.slopes = crate::state::load_slopes(m, &built, &graph).unwrap_or_default();
            graph.attrs = crate::state::load_attrs(m, &built, &graph).unwrap_or_default();
            let extract: OsmExtract = io::load(&extract_path, EXTRACT_SCHEMA)?;
            let graph = Arc::new(graph);
            let router = m
                .check_file(manifest::WALKINDEX)
                .usable()
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok())
                .flatten()
                .and_then(|ix| kante_walk::WalkRouter::with_index(graph.clone(), ix))
                .unwrap_or_else(|| kante_walk::WalkRouter::new(graph));
            let prev = (!force && links_cache_path.exists())
                .then(|| io::load::<kante_link::LinkCache>(&links_cache_path, kante_link::LINKS_CACHE_SCHEMA).ok())
                .flatten();
            let (links, cache, ist) = kante_link::link_incremental(&tt, &router, &extract, &kante_link::LinkOptions { max_transfer_s: 720.0 }, prev.as_ref());
            // Drop any memory-mapped previous cache before overwriting it (required on Windows).
            drop(prev);
            let linked = links.links.iter().filter(|l| l.matched != LinkMatch::None).count();
            eprintln!(
                "   {} of {} boarding points attached, {} footpaths ({} step-free); cache: {}/{} links reused, {}/{} stop footpaths reused",
                linked,
                links.links.len(),
                links.normal.len(),
                links.step_free.len(),
                ist.reused_links,
                links.links.len(),
                ist.reused_footpaths,
                links.links.len()
            );
            let stop_edges: Vec<u32> = links.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
            let islands = router.islands_for_stops(&stop_edges);
            io::save(&links_path, LINKS_SCHEMA, &links)?;
            io::save(&built.join(manifest::WALKISLANDS), kante_walk::WALKISLANDS_SCHEMA, &islands)?;
            io::save(&links_cache_path, kante_link::LINKS_CACHE_SCHEMA, &cache)
        })?;
    }

    if b.wanted("raptorindex") {
        b.run("raptorindex", |m| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            let links = (links_path.exists() && m.check_file(manifest::LINKS).usable())
                .then(|| io::load::<LinkData>(&links_path, LINKS_SCHEMA).ok())
                .flatten()
                .filter(|l| l.links.len() == tt.stops.len());
            let ix = match &links {
                Some(l) => {
                    let few_owned;
                    let few: &Footpaths = if l.few.off.len() == tt.stops.len() + 1 {
                        &l.few
                    } else {
                        few_owned = Footpaths::merge_few(&l.normal, &l.step_free);
                        &few_owned
                    };
                    kante_raptor::Router::index_with_footpaths(&tt, &[&l.normal, &l.step_free, few])
                }
                None => kante_raptor::Router::index(&tt),
            };
            eprintln!(
                "   {} patterns, {} day variants, {} departures, {} lb_edges, {} footpath graphs ({:.1} MB)",
                ix.n_patterns,
                ix.variant_count(),
                ix.var_deps.len(),
                ix.lb_from.len(),
                ix.lb_walks.len(),
                ix.array_bytes() as f64 / 1e6
            );
            io::save(&built.join(manifest::RAPTORINDEX), kante_raptor::RAPTORINDEX_SCHEMA, &ix)
        })?;
    }

    // the rail/road network the shapes matcher runs on: built from the PBFs once and reused across timetable updates
    let shapes_net_path = built.join(manifest::SHAPES_NET);
    let shapes_net_step = &step_for("shapes-net", &b.regions);
    let shapes_requested = b.only.as_ref().is_some_and(|steps| steps.contains(&"shapes"));
    if b.wanted("shapes-net") || (shapes_requested && !matches!(b.m.check(shapes_net_step, Some(&*b.outside)), Check::Fresh)) {
        b.run("shapes-net", |_| {
            eprintln!("   extracts: {}", names(&pbfs));
            let net = kante_shapes::net::load(&pbfs)?;
            eprintln!("   {} nodes, {} edges, {} route relations", net.node_pos.len(), net.ea.len(), net.rel_id.len());
            kante_shapes::net::save(&shapes_net_path, &net)
        })?;
    }

    // the way each pattern's vehicles take on the rails and roads
    let shapes_path = built.join(manifest::SHAPES);
    if b.wanted("shapes") {
        let force = b.force;
        b.run("shapes", |_| {
            // what it needs of the timetable; the rest (its trips and times, most of its memory) goes before the
            // network is loaded
            let input = kante_shapes::Input::of(&io::load::<Timetable>(&tt_path, TIMETABLE_SCHEMA)?);
            let net = kante_shapes::net::load_cache(&shapes_net_path)?;
            let prev = (!force && shapes_path.exists())
                .then(|| io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA).ok())
                .flatten();
            let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
            let (shapes, st) = kante_shapes::build_with_net(input, &net, prev.as_ref(), threads)?;
            // Drop the memory-mapped previous shapes.bin before overwriting it (required on Windows).
            drop(prev);
            eprintln!(
                "   {} of {} patterns laid out as {} shapes ({} reused, {} along their line's route relation); hops: {} on the network, {} along the relation, {} straight ({} at a stop off the map, {} others; {:.1} % of the length); {} distinct hops, {} points; boarding point to track or road: median {:.1} m, p95 {:.1} m",
                st.laid_out,
                st.patterns,
                st.shapes,
                st.reused_shapes,
                st.with_relation,
                st.hops[0],
                st.hops[1],
                st.hops[2],
                st.straight_off_map,
                st.straight_other,
                100.0 * st.straight_m / st.all_m.max(1.0),
                st.unique_hops,
                st.points,
                st.snap_p50,
                st.snap_p95
            );
            if std::env::var_os("KANTE_SHAPES_SAMPLES").is_some() {
                for s in &st.samples {
                    eprintln!("   straight: {s}");
                }
            }
            io::save(&shapes_path, kante_shapes::SHAPES_SCHEMA, &shapes)
        })?;
    }

    // Preserve --only search on a fresh data directory. A timetable change
    // with an up-to-date places cache never opens a map or a register.
    let places_step = &step_for("search-places", &b.regions);
    let requested = b.only.as_ref().is_some_and(|steps| steps.contains(&"search"));
    if b.wanted("search-places") || (requested && !matches!(b.m.check(places_step, Some(&*b.outside)), Check::Fresh)) {
        let regions = b.regions.clone();
        b.run("search-places", |_| search::build(&data, &built.join(kante_search::PLACES_FILE), &regions))?;
    }
    if b.wanted("search") {
        b.run("search", |_| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            kante_search::save_stations(&search_path, &tt)
        })?;
    }
    // (stream T) the app's platform tiles: crate::tiles
    if b.wanted("tiles") {
        b.run("tiles", |m| crate::tiles::build(m, &built))?;
    }
    eprintln!("build complete: {}", built.display());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_for_puts_whole_extracts_before_border_cuts() {
        let dir = std::env::temp_dir().join(format!("kante-extracts-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for rel in [
            "raw/osm/switzerland-latest.osm.pbf",
            "raw/osm/liechtenstein-latest.osm.pbf",
            "raw/osm/border/austria.osm.pbf",
            "raw/osm/border/alsace.osm.pbf",
            "raw/de/osm/germany-latest.osm.pbf",
            "raw/at/osm/austria-latest.osm.pbf",
        ] {
            let p = dir.join(rel);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, b"x").unwrap();
        }
        let names = |v: Vec<PathBuf>| v.into_iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect::<Vec<_>>();
        let ch = region::parse("ch").unwrap();
        assert_eq!(
            names(extracts_for(&dir, &ch, true)),
            vec!["switzerland-latest.osm.pbf", "liechtenstein-latest.osm.pbf", "alsace.osm.pbf", "austria.osm.pbf"]
        );
        assert_eq!(
            names(extracts_for(&dir, &ch, false)),
            vec!["switzerland-latest.osm.pbf", "liechtenstein-latest.osm.pbf"]
        );
        let dach = region::parse("ch,de,at").unwrap();
        assert_eq!(
            names(extracts_for(&dir, &dach, true)),
            vec![
                "switzerland-latest.osm.pbf",
                "liechtenstein-latest.osm.pbf",
                "germany-latest.osm.pbf",
                "austria-latest.osm.pbf",
                "alsace.osm.pbf",
                "austria.osm.pbf",
            ]
        );
        let de = region::parse("de").unwrap();
        assert_eq!(names(extracts_for(&dir, &de, true)), vec!["germany-latest.osm.pbf"]);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
