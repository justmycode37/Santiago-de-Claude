//! `kante build`: raw inputs in `data/raw` → caches in `data/built`.
//!
//! The steps, the caches each reads and what it writes are the table [`crate::manifest::STEPS`]; the raw inputs are
//! those of the regions the engine is built for (`--regions ch,de,at`, else `KANTE_REGIONS`, else
//! `kante_core::region::DEFAULT`; kante/docs/BUILD.md, "Selecting regions"), of the kinds the step reads
//! (`manifest::region_inputs`), and of no other region:
//!
//! | step        | of each region                          | caches                              | output |
//! |-------------|-----------------------------------------|-------------------------------------|--------|
//! | `timetable` | its feeds and stop registries           |                                     | `timetable.bin` (and `join-report.txt`) |
//! | `ttindex`   |                                         | `timetable.bin`                     | `ttindex.bin` |
//! | `osm`       | its map extracts, `--walk-bbox`         |                                     | `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin` |
//! | `doors`     | its extracts and address registers, `--walk-bbox`, `--without-register` | the three above | `doors.bin` |
//! | `elevation` | its terrain models                      | `walkgraph.bin`                     | `slopes.bin` (none without heights), `terrain.json` |
//! | `walkindex` |                                         | `walkgraph.bin`, `walkattr.bin`, `slopes.bin` | `walkindex.bin` |
//! | `links`     |                                         | `timetable.bin`, `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin`, `slopes.bin` | `links.bin`, `walkislands.bin` (+ incremental `links-cache.bin`) |
//! | `raptorindex` |                                       | `timetable.bin`, `links.bin`        | `raptorindex.bin` |
//! | `shapes-net` | its extracts                           |                                     | `shapes-net.bin`: rail/road network for shape matching |
//! | `shapes`    |                                         | `timetable.bin`, `shapes-net.bin`   | `shapes.bin`: each pattern's way on rails and roads |
//! | `search-places` | its own extracts, registers, place names and pictures |                   | `search-places.bin` |
//! | `search`    |                                         | `timetable.bin`, `search-places.bin` | `search.bin` (stations) |
//! | `tiles`     |                                         | `timetable.bin`, `links.bin` (floors; optional) | `platforms.tiles`: the app's platform tiles (docs/engine-contract.md, "Platform tiles") |
//! | `holidays`  | its calendars, its own extracts (the states' boundaries) |                    | `holidays.bin` (none without a calendar) |
//! | `fares`     | its tariffs' fare zones                 |                                     | `fares.bin` (none without a zone file) |
//!
//! A step runs when it is named in `--only` (then only those named run, except that `osm` also runs `doors`, which
//! refer to the graph's edges), with `--force`, or when the manifest
//! (`built/manifest.json`, see `manifest.rs`) says its outputs are stale: missing, written by something else or in
//! another format, or made from inputs that have changed or been built again since. Each step that runs records its
//! outputs there, so the steps after it see them as new inputs: a new timetable makes the links, shapes and search
//! index again, a new walk graph the doors, slopes and links.
//!
//! The map's extracts of the regions are read as one: each region's own (a file, or a folder's files), then the
//! pieces of the countries around that `kante clip` cut round the timetable's stops (`kante_osm::clip`; a region's
//! extract of the format `pbf-cuts`), so that walks at the stops abroad and across the border have their ways. An
//! object in two of them is read once.
//!
//! Without a terrain model there is no `slopes.bin` and walks are timed as if the ground were flat; a region most of
//! whose nodes have no height is timed flat on its own (`terrain.json` says which).
//!
//! A register the table calls required (Switzerland's building address register, which gives most buildings their
//! doors) must be there and give doors: without it (missing, unreadable, or fewer than a million doors) the build
//! fails, unless `--without-register` (a regional extract, a test) says to build with OpenStreetMap's doors only.
//!
//! The search reads the registers too (every address with its postcode and locality), and a region's directory of
//! localities and its names: all optional for it, each one missing or unreadable said and left out.

mod holidays;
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
    kante_core::mem::trim_os_heap();
    Ok(r)
}

fn parse_bbox(s: &str) -> Result<BBox> {
    let v: Vec<f64> = s.split(',').map(|x| x.trim().parse::<f64>()).collect::<Result<_, _>>().context("--walk-bbox")?;
    if v.len() != 4 {
        bail!("--walk-bbox takes south,west,north,east");
    }
    Ok(BBox::from_deg(v[0], v[1], v[2], v[3]))
}

/// The map extracts declared by `regions` (`kante_core::region::Region::extracts`), those that
/// exist on disk. Full country/state extracts come first (in table order, sorted within folders),
/// followed by border cuts ([`manifest::CUTS`]) when `abroad` is true, so fresh whole extracts
/// always take precedence over border cuts where they overlap.
pub fn extracts_for(data: &Path, regions: &[&Region], abroad: bool) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for cuts in if abroad { &[false, true][..] } else { &[false][..] } {
        for s in regions.iter().flat_map(|r| r.extracts).filter(|s| (s.format == manifest::CUTS) == *cuts) {
            let p = data.join(s.path);
            if p.is_dir() {
                let mut files: Vec<PathBuf> = std::fs::read_dir(&p).ok().into_iter().flatten().flatten().map(|e| e.path()).filter(|f| f.is_file() && f.to_string_lossy().ends_with(".osm.pbf")).collect();
                files.sort();
                out.extend(files);
            } else if p.exists() {
                out.push(p);
            }
        }
    }
    out
}

/// The steps' bookkeeping: which to run, and what each that ran wrote.
struct Build<'a> {
    m: Manifest,
    only: Option<Vec<&'a str>>,
    force: bool,
    /// What a raw input or an option is now.
    outside: Box<dyn Fn(&Input) -> String + 'a>,
    /// The regions the engine is built for: each step's raw inputs are theirs (`manifest::step_for`).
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

    fn needed(&self, name: &str, child: &str) -> bool {
        self.wanted(name) || (self.only.as_ref().is_some_and(|s| s.contains(&child)) && !matches!(self.m.check(&step_for(name, &self.regions), Some(&*self.outside)), Check::Fresh))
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
    eprintln!("regions: {}", regions.iter().map(|r| r.id).collect::<Vec<_>>().join(", "));
    let bbox_arg = args.get("walk-bbox").unwrap_or("").trim().to_string();
    let bbox = (!bbox_arg.is_empty()).then(|| parse_bbox(&bbox_arg)).transpose()?;
    // (the regions, for the steps that read theirs)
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
    let pbfs = extracts_for(&data, &b.regions, true);
    let names = |v: &[PathBuf]| v.iter().map(|p| p.file_name().unwrap_or_default().to_string_lossy().into_owned()).collect::<Vec<_>>().join(", ");

    if b.wanted("timetable") {
        b.run("timetable", |_| {
            // Every feed of the regions that is there into one timetable, joined where there are several
            // (kante/docs/JOIN.md). What the join did is written beside the caches, and a join past its limits
            // fails the build.
            let (inputs, missing) = kante_gtfs::feed_inputs(&data, &picked, 300)?;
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
            let mut tt = imported.timetable;
            // the stations' railway numbers, from the regions' station registries (kante_gtfs's `numbers`)
            let (sources, missing) = kante_gtfs::number_sources(&data, &picked);
            for m in &missing {
                eprintln!("   warning: {m}");
            }
            eprintln!("   {}", kante_gtfs::station_numbers(&mut tt, &sources)?);
            // the invariants every reader relies on, as gtfs-import checks them: a timetable that breaks one is not saved
            let t = Instant::now();
            kante_gtfs::verify(&tt).context("timetable verify")?;
            eprintln!("   verify: OK ({:.1} s)", t.elapsed().as_secs_f64());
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
            eprintln!("   {} trip ids, {} sjyids, {} station ids, {} stop ids, {} grid tiles", idx.trip_gtfs_keys.len(), idx.sjyid_keys.len(), idx.station_id_keys.len(), idx.stop_id_keys.len(), idx.stop_grid.tiles());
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
            kante_core::mem::trim_os_heap();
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
            let mut tiles = timed("buildings", || {
                let t = kante_osm::buildings::extract_building_tiles(pbf_set, bbox.as_ref(), kante_osm::buildings::TileSpec::from_env())?;
                eprintln!("   {} buildings, {} mapped entrances ({} tiles)", t.total_owned, t.total_entrances, t.tile_keys().len());
                Ok(t)
            })?;
            // the official address register gives the buildings without a mapped door theirs; without it, OSM's doors only.
            // The registers are read into the tiles' temporary files as they are read (kante_link::register_tiles):
            // the step holds one tile's addresses at a time, not every register's.
            let mut register = kante_link::register_tiles::RegisterTiles::new(tiles.spec, &tiles.tile_keys());
            // The regions' registers (`kante_core::region`'s `registers`), each read by its format. One the table
            // calls required must be there and readable, unless `--without-register`; a region without one, or
            // whose file is not there, has OpenStreetMap's doors.
            let mut required: Vec<&str> = Vec::new();
            for r in &picked {
                for src in r.registers {
                    let Some(kind) = kante_link::register::Kind::of_format(src.format) else { bail!("{}: register {} of a format no reader knows ({})", r.id, src.id, src.format) };
                    let files = kante_link::register::files(&data.join(src.path));
                    if src.required {
                        required.push(src.path);
                    }
                    if files.is_empty() && src.required && !without_register {
                        bail!("no building address register at {} (scripts/fetch-data.sh --register; --without-register builds without it)", data.join(src.path).display());
                    } else if files.is_empty() {
                        eprintln!("   {}: no {} at {}: doors from OpenStreetMap only there", r.id, src.id, src.path);
                    }
                    for path in files {
                        match kante_link::register::tile_of(kind, &path, bbox.as_ref(), &mut register) {
                            Ok(n) => eprintln!("   {}: {} addresses from {}", r.id, n, path.display()),
                            Err(e) if without_register => eprintln!("   warning: {e:#}; doors from OpenStreetMap only (--without-register)"),
                            Err(e) => bail!("the address register {} cannot be read: {e:#} (scripts/fetch-data.sh --register, scripts/fetch/{}.sh; --without-register builds without it)", path.display(), r.id),
                        }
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
            if !required.is_empty() && st.register_doors < 1_000_000 && !without_register {
                bail!("only {} doors from the address registers ({} is required), fewer than a million: not building (--without-register builds without it)", st.register_doors, required.join(", "));
            }
            io::save(&doors_path, DOORS_SCHEMA, &ix)
        })?;
    }
    // The slopes of the graph's edges, from the regions' terrain models (`kante_core::region`'s `terrain`, each read by
    // its format: kante_elevation::step); without any, none (a slopes.bin left from one is removed). A region most of
    // whose nodes have no height is timed flat on its own. What each model gave and which regions are flat is the
    // step's second output, built/terrain.json: the engine reads it with the slopes.
    if b.wanted("elevation") {
        b.run("elevation", |_| {
            use kante_elevation::step;
            let graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            let (mut models, mut parts) = (Vec::new(), Vec::new());
            for r in &picked {
                let area = kante_elevation::layers::Area::BBox(BBox::from_deg(r.bounds[1], r.bounds[0], r.bounds[3], r.bounds[2]));
                parts.push(step::Region { id: r.id.to_string(), area: area.clone() });
                let of = |fmt: &str| -> Vec<PathBuf> { r.terrain.iter().filter(|s| s.format == fmt).map(|s| data.join(s.path)).collect() };
                // a model in LV95 as one file, or at the URL in the file beside it; the heights the walks read are
                // kept beside them (terrain.bin: it outlives the caches)
                if let Some(dem) = of("cog-lv95").pop() {
                    let url = of("cog-lv95-url").pop().unwrap_or_else(|| dem.with_file_name("URL"));
                    models.push(step::Model::Lv95 { kept: dem.with_file_name("terrain.bin"), dem, url });
                }
                // Terrarium tiles at the URL in the file listed, asked within the region's bounds; kept as above
                for url in of("pmtiles-terrarium-url") {
                    models.push(step::Model::Terrarium { kept: url.with_file_name("terrain.bin"), url, area: area.clone() });
                }
            }
            let (out, report, why) = step::run(&graph, &models, &parts, &mut |l| eprintln!("   {l}"))?;
            std::fs::write(built.join(manifest::TERRAIN_REPORT), serde_json::to_vec_pretty(&report)?)?;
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
        let islands_path = built.join(manifest::WALKISLANDS);
        b.run("links", |m| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            let mut graph: WalkGraph = io::load(&graph_path, WALKGRAPH_SCHEMA)?;
            graph.slopes = crate::state::load_slopes(m, &built, &graph).unwrap_or_default();
            graph.attrs = crate::state::load_attrs(m, &built, &graph).unwrap_or_default();
            let graph = Arc::new(graph);
            let router = m.check_file(manifest::WALKINDEX).usable()
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok())
                .flatten().and_then(|ix| kante_walk::WalkRouter::with_index(graph.clone(), ix))
                .unwrap_or_else(|| kante_walk::WalkRouter::new(graph));
            let s = kante_link::build_links_files(&tt, &router, &extract_path, &kante_link::LinkOptions { max_transfer_s: 720.0 }, &links_path, &islands_path, &links_cache_path, force)?;
            eprintln!("   {} of {} boarding points attached, {} footpaths ({} step-free); cache: {}/{} links reused, {}/{} stop footpaths reused", s.linked_stops, s.total_stops, s.normal_footpaths, s.step_free_footpaths, s.stats.reused_links, s.total_stops, s.stats.reused_footpaths, s.total_stops);
            Ok(())
        })?;
    }

    if b.wanted("raptorindex") {
        b.run("raptorindex", |m| {
            let tt: Timetable = io::load(&tt_path, TIMETABLE_SCHEMA)?;
            let links = (links_path.exists() && m.check_file(manifest::LINKS).usable())
                .then(|| io::load::<LinkData>(&links_path, LINKS_SCHEMA).ok()).flatten().filter(|l| l.links.len() == tt.stops.len());
            let ix = match &links {
                Some(l) => kante_raptor::Router::index_with_footpaths(&tt, &[&l.normal, &l.step_free, &l.few]),
                None => kante_raptor::Router::index(&tt),
            };
            eprintln!("   {} patterns, {} day variants, {} departures, {} lb_edges, {} footpath graphs ({:.1} MB)", ix.n_patterns, ix.variant_count(), ix.var_deps.len(), ix.lb_from.len(), ix.lb_walks.len(), ix.array_bytes() as f64 / 1e6);
            io::save(&built.join(manifest::RAPTORINDEX), kante_raptor::RAPTORINDEX_SCHEMA, &ix)
        })?;
    }

    // the rail/road network the shapes matcher runs on: built from the PBFs once and reused across timetable updates
    let shapes_net_path = built.join(manifest::SHAPES_NET);
    if b.needed("shapes-net", "shapes") {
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
            let prev = (!force && shapes_path.exists()).then(|| io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA).ok()).flatten();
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
    if b.needed("search-places", "search") {
        let regions = b.regions.clone();
        b.run("search-places", |_| search::build(&data, &built.join(kante_search::PLACES_FILE), &regions))?;
    }
    if b.wanted("search") {
        b.run("search", |_| kante_search::save_stations(&search_path, &io::load::<Timetable>(&tt_path, TIMETABLE_SCHEMA)?))?;
    }
    // the app's platform tiles: crate::tiles
    if b.wanted("tiles") {
        b.run("tiles", |m| crate::tiles::build(m, &built))?;
    }
    // the regions' public and school holidays, on their states' boundaries: build/holidays.rs
    if b.wanted("holidays") {
        let regions = b.regions.clone();
        b.run("holidays", |_| holidays::build(&data, &built.join(manifest::HOLIDAYS), &regions))?;
    }
    // the stops' fare zones of the regions' tariffs: build_fares
    if b.wanted("fares") {
        let regions = b.regions.clone();
        b.run("fares", |_| build_fares(&data, &built.join(manifest::FARES), &regions))?;
    }
    eprintln!("build complete: {}", built.display());
    Ok(())
}

/// The `fares` step: the stops' zones of each region's tariffs of zones (`Region::fares`, read by the tariff's
/// `stops` source) as `fares.bin` (`kante_core::fares`). A network whose file is missing or unreadable is said and
/// left out (the region then has no fare there); with none there is no file, and the server prices nothing.
fn build_fares(data: &Path, out: &Path, regions: &[&'static Region]) -> Result<()> {
    let mut all = kante_core::fares::Fares::default();
    for r in regions {
        for (net, tariff) in r.zone_tariffs() {
            let Some(src) = r.fares.iter().find(|s| s.id == tariff.stops) else { continue };
            let dir = data.join(src.path);
            if !dir.is_dir() {
                eprintln!("   warning: {}: no fare zones at {} (scripts: kante/scripts/fetch): no fares in {}", r.id, dir.display(), net.name);
                continue;
            }
            match kante_core::fares::read_zones(&dir, src.format, net.id, tariff) {
                Ok((stops, skipped)) => {
                    for s in &skipped {
                        eprintln!("   warning: {s}: left out");
                    }
                    let borders = stops.stops.iter().filter(|s| s.rings.len() > 1).count();
                    eprintln!("   {}: {} stops ({borders} on a border), {} municipalities; {}", net.id, stops.stops.len(), stops.places.len(), stops.source);
                    all.networks.push(stops);
                }
                Err(e) => eprintln!("   warning: {}: {e:#}: no fares in {}", r.id, net.name),
            }
        }
    }
    if all.networks.is_empty() {
        let _ = std::fs::remove_file(out);
        eprintln!("   no fare zones: no {}", out.display());
        return Ok(());
    }
    io::save(out, kante_core::fares::FARES_SCHEMA, &all)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_for_puts_whole_extracts_before_border_cuts() {
        let dir = std::env::temp_dir().join(format!("kante-extracts-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for rel in ["raw/osm/switzerland-latest.osm.pbf", "raw/osm/liechtenstein-latest.osm.pbf", "raw/osm/border/austria.osm.pbf", "raw/osm/border/alsace.osm.pbf", "raw/de/osm/germany-latest.osm.pbf", "raw/at/osm/austria-latest.osm.pbf"] {
            let p = dir.join(rel);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, b"x").unwrap();
        }
        let names = |reg, abroad| extracts_for(&dir, &region::parse(reg).unwrap(), abroad).into_iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect::<Vec<_>>();
        assert_eq!(names("ch", true), ["switzerland-latest.osm.pbf", "liechtenstein-latest.osm.pbf", "alsace.osm.pbf", "austria.osm.pbf"]);
        assert_eq!(names("ch", false), ["switzerland-latest.osm.pbf", "liechtenstein-latest.osm.pbf"]);
        assert_eq!(names("ch,de,at", true), ["switzerland-latest.osm.pbf", "liechtenstein-latest.osm.pbf", "germany-latest.osm.pbf", "austria-latest.osm.pbf", "alsace.osm.pbf", "austria.osm.pbf"]);
        assert_eq!(names("de", true), ["germany-latest.osm.pbf"]);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
