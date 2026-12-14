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

/// The extracts the map is read from (see the module docs), those that are there: Switzerland's, Liechtenstein's and,
/// with `abroad`, the pieces of the countries around (the walks and the rides' shapes; the search keeps to the two
/// countries).
pub fn extracts(data: &Path, abroad: bool) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = [manifest::PBF, manifest::LI_PBF].iter().map(|p| data.join(p)).filter(|p| p.exists()).collect();
    if abroad {
        let mut border: Vec<PathBuf> = std::fs::read_dir(data.join(manifest::BORDER))
            .map(|rd| rd.flatten().map(|e| e.path()).filter(|p| p.to_string_lossy().ends_with(".osm.pbf")).collect())
            .unwrap_or_default();
        border.sort();
        out.extend(border);
    }
    out
}

/// Whether step `name` reads the inputs of regions beyond Switzerland (`kante_core::region`): a stream that teaches a
/// step to read them names it here, and the build's warning for it goes.
fn reads_region(name: &str) -> bool {
    const READ: &[&str] = &[];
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
    let pbfs = extracts(&data, true);
    let names = |v: &[PathBuf]| v.iter().map(|p| p.file_name().unwrap_or_default().to_string_lossy().into_owned()).collect::<Vec<_>>().join(", ");

    if b.wanted("timetable") {
        b.run("timetable", |_| {
            let atlas = data.join(manifest::ATLAS);
            let tt = kante_gtfs::import(&kante_gtfs::ImportOptions {
                gtfs_zip: data.join(manifest::GTFS),
                atlas_dir: atlas.join("traffic-point.csv").exists().then_some(atlas),
                min_headway_s: 300,
            })?;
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

    // buildings: obstacles for the straight lines across squares, and the doors
    let mut buildings: Option<kante_osm::buildings::BuildingsRaw> = None;
    let osm_wanted = b.wanted("osm");
    // the doors refer to the graph's edges: built again whenever the graph is, even with `--only osm` (decided
    // before the graph is built, as both read the buildings, read once for both)
    let doors_wanted = osm_wanted || b.wanted("doors");
    if osm_wanted || doors_wanted {
        timed("buildings", || {
            eprintln!("   extracts: {}", names(&pbfs));
            let b = kante_osm::buildings::import_buildings(&pbfs, bbox.as_ref())?;
            eprintln!("   {} buildings, {} mapped entrances", b.len(), b.entrances.len());
            buildings = Some(b);
            Ok(())
        })?;
    }
    if osm_wanted {
        b.run("osm", |_| {
            let (graph, extract, _) = kante_osm::import_full(&kante_osm::OsmOptions { pbfs: pbfs.clone(), bbox }, buildings.as_ref())?;
            eprintln!("   {} nodes, {} edges, {} platforms", graph.nodes.len(), graph.edges.len(), extract.platforms.len());
            let (attrs, st) = kante_osm::attrs::import_attrs(&pbfs, &graph, bbox.as_ref())?;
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
            io::save(&graph_path, WALKGRAPH_SCHEMA, &graph)?;
            io::save(&attrs_path, WALKATTR_SCHEMA, &attrs)?;
            io::save(&extract_path, EXTRACT_SCHEMA, &extract)
        })?;
    }

    // the doors refer to the walk graph's edges: built again whenever the graph is; right after it, so that the
    // buildings are not held through the steps after (they set the build's peak memory)
    if doors_wanted {
        b.run("doors", |m| {
            let raw_b = buildings.take().expect("buildings read above");
            // the official address register gives the buildings without a mapped door theirs; without it, OSM's doors only
            let reg_path = data.join(manifest::REGISTER);
            let register = if reg_path.exists() {
                match kante_link::register::read(&reg_path, bbox.as_ref()) {
                    Ok(r) => r,
                    Err(e) if without_register => {
                        eprintln!("   warning: {e:#}; doors from OpenStreetMap only (--without-register)");
                        Vec::new()
                    }
                    Err(e) => bail!("the building address register {} cannot be read: {e:#} (scripts/fetch-data.sh --register; --without-register builds without it)", reg_path.display()),
                }
            } else if without_register {
                eprintln!("   no {}: doors from OpenStreetMap only (--without-register)", reg_path.display());
                Vec::new()
            } else {
                bail!("no building address register at {} (scripts/fetch-data.sh --register; --without-register builds without it)", reg_path.display());
            };
            let mut graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            // the attributes say which carriageways are busy (a door's way out across one counts more)
            graph.attrs = crate::state::load_attrs(m, &built, &graph).unwrap_or_default();
            let extract: OsmExtract = io::load(&extract_path, EXTRACT_SCHEMA)?;
            let router = kante_walk::WalkRouter::new(Arc::new(graph));
            let (doors, st) = kante_link::doors::build(&raw_b, &register, &router, &extract);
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
            if st.register_doors < 1_000_000 && !without_register {
                bail!("only {} doors from the building address register {}, fewer than a million: not building (--without-register builds without it)", st.register_doors, reg_path.display());
            }
            io::save(&doors_path, DOORS_SCHEMA, &kante_link::doors::DoorIndex::new(doors))
        })?;
    }
    // the slopes of the graph's edges, from the terrain model; without it, none (a slopes.bin left from one is
    // removed)
    if b.wanted("elevation") {
        b.run("elevation", |_| {
            let flat = |why: String| -> Result<()> {
                eprintln!("   {why}: walks are timed as if flat");
                if slopes_path.exists() {
                    std::fs::remove_file(&slopes_path)?;
                }
                Ok(())
            };
            use kante_elevation::{dem::Dem, store};
            // the heights kept, the model as a file, the model's URL: each optional, and one that cannot be read is
            // said, not a reason to stop the build
            let old: Option<store::Store> = terrain_path.exists().then(|| io::load(&terrain_path, store::TERRAIN_SCHEMA)).transpose().unwrap_or_else(|e| {
                eprintln!("   warning: {e:#}: the heights kept are not used");
                None
            });
            let local = dem_path.exists().then(|| Dem::open(&dem_path)).transpose().unwrap_or_else(|e| {
                eprintln!("   warning: the terrain model {} cannot be read ({e:#})", dem_path.display());
                None
            });
            let url = std::fs::read_to_string(&dem_url_path).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
            let open_url = |url: &Option<String>| -> Option<Dem> {
                let u = url.as_deref()?;
                eprintln!("   reading the terrain model at {u}");
                Dem::open_url(u).map_err(|e| eprintln!("   warning: the terrain model at {u} cannot be read ({e:#})")).ok()
            };
            let mut remote = None;
            let grid = match local.as_ref().map(|d| d.grid).or(old.as_ref().map(|o| o.grid)) {
                Some(g) => g,
                None => match open_url(&url) {
                    Some(d) => remote.insert(d).grid,
                    None => return flat(format!("no terrain model at {} and no heights kept of one (scripts/fetch-data.sh --elevation)", dem_path.display())),
                },
            };
            let graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            let keys = store::needed(&graph, &grid);
            let mut made = store::make(&keys, old.as_ref(), local.as_ref().or(remote.as_ref()))?;
            // pixels a new map reads beside those kept: from the model at its URL
            if made.missing > 0 && local.is_none() && remote.is_none() {
                if let Some(d) = open_url(&url) {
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
                // (the store read is mapped: let go before it is replaced)
                drop(old);
                io::save(&terrain_path, store::TERRAIN_SCHEMA, &made.store)?;
            }
            let id = made.store.source.clone();
            let (edges, st) = kante_elevation::build(&graph, &made.store);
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
            if st.no_height * 2 > graph.nodes.len() {
                return flat(format!("the terrain model {} has no height for {} of {} nodes", dem_path.display(), st.no_height, graph.nodes.len()));
            }
            io::save(&slopes_path, SLOPES_SCHEMA, &Slopes { graph: graph_fingerprint(&graph), source: id, edges: edges.into() })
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
            let stop_edges: Vec<u32> = links.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap.edge).collect();
            let islands = router.islands_for_stops(&stop_edges);
            io::save(&links_path, LINKS_SCHEMA, &links)?;
            io::save(&built.join(manifest::WALKISLANDS), kante_walk::WALKISLANDS_SCHEMA, &islands)?;
            io::save(&links_cache_path, kante_link::LINKS_CACHE_SCHEMA, &cache)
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
        b.run("search-places", |_| {
            let pictures = data.join(manifest::WIKIDATA);
            let pictures = pictures.exists().then_some(pictures.as_path());
            kante_search::save_places(&built.join(kante_search::PLACES_FILE), 1, |_| {
                let off = official_inputs(&data);
                let pbfs = extracts(&data, false);
                eprintln!("   extracts: {}", names(&pbfs));
                let ix = kante_search::build_with(&Timetable::default(), &pbfs, None, &off, pictures, &mut |l| eprintln!("   {l}"))?;
                let st = ix.stats();
                eprintln!("   {} places, {} streets, {} houses, {} tokens; {} MB", st.places, st.streets, st.houses, st.tokens, st.heap_bytes >> 20);
                Ok(ix)
            })
        })?;
    }
    if b.wanted("search") {
        b.run("search", |_| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            kante_search::save_stations(&search_path, &tt)
        })?;
    }
    eprintln!("build complete: {}", built.display());
    Ok(())
}
