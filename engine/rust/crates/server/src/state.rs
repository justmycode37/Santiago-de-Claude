//! Loading the caches `kante build` made, and what the server keeps beside them.

use crate::manifest::{self, Check, Manifest};
use anyhow::{Context, Result};
use kante_answer::state::StopLinks;
use kante_core::geo::BBox;
use kante_core::*;
use kante_raptor::Router;
use kante_walk::WalkRouter;
use parking_lot::Mutex;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

/// What answers are made from (`data`), with the server's own affairs around it.
pub struct App {
    pub data: Arc<kante_answer::App>,
    pub feeds: Mutex<crate::live::Feeds>,
    pub live_tx: tokio::sync::watch::Sender<u64>,
    pub shutdown: tokio::sync::watch::Sender<bool>,
    pub heavy: Arc<tokio::sync::Semaphore>,
    pub due_slots: Arc<tokio::sync::Semaphore>,
    pub plan_slots: Arc<tokio::sync::Semaphore>,
    pub streams: std::sync::atomic::AtomicUsize,
    pub data_dir: PathBuf,
    /// The timetable's train numbers, made at the first formation asked for.
    pub train_numbers: std::sync::OnceLock<crate::formation::TrainNumbers>,
}
impl std::ops::Deref for App {
    type Target = kante_answer::App;
    fn deref(&self) -> &kante_answer::App {
        &self.data
    }
}

fn per_core() -> Arc<tokio::sync::Semaphore> {
    Arc::new(tokio::sync::Semaphore::new(std::thread::available_parallelism().map_or(4, |n| n.get())))
}
fn plan_slots() -> Arc<tokio::sync::Semaphore> {
    match std::env::var("KANTE_PLAN_SLOTS").ok().map(|v| (v.trim().parse::<usize>(), v)) {
        Some((Ok(n), _)) if n > 0 => Arc::new(tokio::sync::Semaphore::new(n)),
        Some((_, v)) => {
            eprintln!("KANTE_PLAN_SLOTS={v:?} is not a number above 0; one per core");
            per_core()
        }
        None => per_core(),
    }
}

pub fn load_slopes(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<Slopes> {
    m.id_of(manifest::SLOPES)?;
    io::load::<Slopes>(&built.join(manifest::SLOPES), SLOPES_SCHEMA).ok().filter(|s| s.len() == g.edges.len())
}
pub fn load_attrs(m: &Manifest, built: &Path, g: &WalkGraph) -> Option<WalkAttrs> {
    m.id_of(manifest::WALKATTR)?;
    io::load::<WalkAttrs>(&built.join(manifest::WALKATTR), WALKATTR_SCHEMA).ok().filter(|a| a.fits(g))
}
fn usable(m: &Manifest, built: &Path, file: &str, what_instead: &str) -> bool {
    if let Check::Stale(why) = m.check_file(file) {
        if built.join(file).exists() {
            eprintln!("  {file} not used ({why}): {what_instead} (run `kante build`)");
        }
        return false;
    }
    true
}
fn join2<A: Send, B: Send>(a: impl FnOnce() -> A + Send, b: impl FnOnce() -> B + Send) -> (A, B) {
    if kante_core::mem::report() {
        (a(), b())
    } else {
        rayon::join(a, b)
    }
}
fn timed<T>(what: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    let t = Instant::now();
    let r = kante_core::mem::step(what, f).with_context(|| what.to_string())?;
    eprintln!("  {what}: {:.2}s", t.elapsed().as_secs_f32());
    Ok(r)
}
fn load_opt<T>(ok: bool, name: &str, f: impl FnOnce() -> Result<T>) -> Option<T> {
    ok.then(|| timed(name, f).map_err(|e| eprintln!("  {name} unavailable: {e:#}")).ok()).flatten()
}
fn fit<T>(v: Option<T>, ok: impl FnOnce(&T) -> bool, msg: &str) -> Option<T> {
    v.filter(|x| {
        let good = ok(x);
        if !good {
            eprintln!("  {msg}");
        }
        good
    })
}

impl App {
    pub fn of(data: kante_answer::App, data_dir: PathBuf) -> App {
        App {
            data: Arc::new(data),
            feeds: Default::default(),
            live_tx: tokio::sync::watch::channel(0).0,
            shutdown: tokio::sync::watch::channel(false).0,
            heavy: Arc::new(tokio::sync::Semaphore::new(4)),
            due_slots: per_core(),
            plan_slots: plan_slots(),
            streams: Default::default(),
            data_dir,
            train_numbers: Default::default(),
        }
    }

    pub fn load(data_dir: &Path) -> Result<App> {
        let (built, t0) = (data_dir.join("built"), Instant::now());
        eprintln!("loading caches from {}", built.display());
        let m = Manifest::read(&built);
        for root in [manifest::TIMETABLE, manifest::WALKGRAPH] {
            if let Check::Stale(why) = m.check_file(root) {
                if built.join(root).exists() {
                    eprintln!("  {why}: nothing built from it is used (run `kante build`)");
                }
            }
        }
        let ok = |f, instead| usable(&m, &built, f, instead);
        let (search_ok, links_ok) =
            (ok(manifest::SEARCH, "stations-only search"), ok(manifest::LINKS, "straight-line footpaths"));
        if let Check::Usable(_) = m.check_file(manifest::LINKS) {
            eprintln!("  links.bin was timed with other slopes: changes keep those times until `kante build` runs");
        }
        let (slopes_ok, attrs_ok) = (
            ok(manifest::SLOPES, "walks timed as if flat"),
            ok(manifest::WALKATTR, "sidewalks drawn apart, road sizes and opening hours unknown"),
        );
        let (doors_ok, shapes_ok) =
            (ok(manifest::DOORS, "no doors"), ok(manifest::SHAPES, "vehicles move in straight lines"));
        let walkindex_ok = ok(manifest::WALKINDEX, "the walk index made at start");

        let (tt, ((graph, links), search)) = join2(
            || timed("timetable", || io::load::<Timetable>(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)),
            || {
                join2(
                    || {
                        let gp = [manifest::WALKGRAPH, "walkgraph-bern.bin"]
                            .iter()
                            .map(|f| built.join(f))
                            .find(|p| p.exists());
                        (
                            gp.and_then(|p| {
                                load_opt(true, "walk graph", || io::load::<WalkGraph>(&p, WALKGRAPH_SCHEMA))
                            }),
                            load_opt(links_ok, "links", || {
                                io::load::<LinkData>(&built.join(manifest::LINKS), LINKS_SCHEMA)
                            }),
                        )
                    },
                    || load_opt(search_ok, "search index", || kante_search::load(&built.join(manifest::SEARCH))),
                )
            },
        );
        let tt = Arc::new(tt?);
        let search = fit(
            search,
            |s| s.station_count() as usize == tt.stations.len() && s.feed_version() == tt.feed_version,
            "search.bin was built for another timetable: stations-only search (run `kante build`)",
        );
        let links = fit(
            links,
            |l| l.links.len() == tt.stops.len(),
            "links.bin does not fit the timetable's boarding points: ignoring it (run `kante build`)",
        );

        let pre_bbox = links.as_ref().map(|l| l.walk_bbox).filter(|b| b.min.lat <= b.max.lat);
        let (mut walk_bbox, slopes_path) = (pre_bbox.unwrap_or_else(BBox::empty), built.join(manifest::SLOPES));
        let mut walk = graph.map(|mut g| {
            if pre_bbox.is_none() {
                for n in g.nodes.iter().step_by(64) { walk_bbox.extend(n); }
            }
            match (slopes_ok && slopes_path.exists()).then(|| timed("slopes", || Ok(load_slopes(&m, &built, &g))).ok().flatten()).flatten() {
                Some(s) => g.slopes = s,
                None if !slopes_path.exists() => eprintln!("  no slopes.bin: walks timed as if flat (scripts/fetch-data.sh --elevation, then `kante build`)"),
                None if slopes_ok => eprintln!("  slopes.bin cannot be read or does not fit the walk graph: walks timed as if flat (run `kante build`)"),
                None => {}
            }
            match attrs_ok.then(|| timed("walk attributes", || Ok(load_attrs(&m, &built, &g))).ok().flatten()).flatten() {
                Some(a) => g.attrs = a,
                None if attrs_ok => eprintln!(
                    "  walkattr.bin cannot be read or does not fit the walk graph: sidewalks drawn apart, road sizes and opening hours unknown (run `kante build`)"
                ),
                None => {}
            }
            let (t, g) = (Instant::now(), Arc::new(g));
            let r = walkindex_ok
                .then(|| io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA).ok()).flatten()
                .and_then(|ix| kante_core::mem::step("walk index (walkindex.bin)", || WalkRouter::with_index(g.clone(), ix)))
                .unwrap_or_else(|| kante_core::mem::step("walk index (made at start)", || WalkRouter::new(g)));
            let st = r.index_stats();
            eprintln!("  walk index: {:.2}s ({} junctions with turns or crossings, {} search states, {} MB)",
                t.elapsed().as_secs_f32(), st.junctions, st.search_states, st.net_bytes / 1_000_000);
            r
        });
        if walk.is_none() {
            walk_bbox = BBox::from_deg(0.0, 0.0, 0.0, 0.0);
        }
        let doors = load_opt(walk.is_some() && doors_ok, "doors", || io::load::<kante_link::doors::DoorIndex>(&built.join(manifest::DOORS), DOORS_SCHEMA))
            .inspect(|ix| {
                let b = ix.breakdown_mb();
                eprintln!("  door index: {} buildings, {} doors, {} MB (outlines {:.0}, doors {:.0}, ways out {:.0}, addresses {:.0}, grid {:.0})",
                    ix.doors.buildings.len(), ix.doors.doors.len(), ix.heap_bytes() >> 20, b[0], b[1], b[2], b[3], b[4]);
            });
        let (stop_links, fp_normal, fp_step_free, fp_few) = match links {
            Some(l) if walk.is_some() => {
                let few = if l.few.off.len() == tt.stops.len() + 1 {
                    l.few
                } else {
                    kante_core::mem::step("footpaths for few changes", || Footpaths::merge_few(&l.normal, &l.step_free))
                };
                (Some(StopLinks { links: l.links, side_strings: l.side_strings }), l.normal, l.step_free, few)
            }
            _ => {
                eprintln!("  no stop links: using straight-line footpaths (run `kante build`)");
                let t = Instant::now();
                let fp = kante_raptor::crowfly_footpaths(&tt, 400.0, 1.35);
                eprintln!("  crow-fly footpaths: {} in {:.2}s", fp.len(), t.elapsed().as_secs_f32());
                (None, fp.clone(), fp.clone(), fp)
            }
        };
        if let (Some(w), Some(l)) = (walk.as_mut(), stop_links.as_ref()) {
            let t = Instant::now();
            let edges: Vec<u32> =
                l.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
            kante_core::mem::step("islands", || w.set_stops(&edges));
            eprintln!("  islands of the walking network: {:.2}s", t.elapsed().as_secs_f32());
        }
        let shapes_path = built.join(manifest::SHAPES);
        if !shapes_path.exists() {
            eprintln!("  no shapes.bin: vehicles move in straight lines between stops (run `kante build`)");
        }
        let shapes = fit(
            load_opt(shapes_ok && shapes_path.exists(), "shapes", || {
                io::load::<kante_shapes::Shapes>(&shapes_path, kante_shapes::SHAPES_SCHEMA)
            }),
            |sh| sh.pattern_shape.len() == tt.patterns.len(),
            "shapes.bin does not fit the timetable's patterns: vehicles move in straight lines (run `kante build`)",
        )
        .map(|mut sh| {
            kante_core::mem::step("shapes measured", || sh.measure());
            sh
        });

        let t = Instant::now();
        let router = kante_core::mem::step("router", || Router::new(tt.clone()));
        if let Some(sh) = &shapes {
            kante_core::mem::step("router: shape boxes", || {
                let (boxes, of) = sh.hop_boxes(&tt);
                router.set_shape_boxes(sh.pattern_boxes(), kante_raptor::HopBoxes { boxes, of });
            });
        }
        let today = kante_core::time::from_unix(kante_answer::moment::now_unix()).0;
        kante_core::mem::step("router: today's trips", || router.warm_up(today));
        kante_core::mem::step("router: footpaths prepared", || {
            for fp in [&fp_normal, &fp_step_free, &fp_few] {
                router.prepare_footpaths(fp);
            }
        });
        eprintln!("  router: {:.2}s", t.elapsed().as_secs_f32());

        let maps_heap = kante_core::mem::heap();
        let mut app = kante_answer::App::new(tt, router, true);
        let stations = data_dir.join("stations3d");
        app.stations = load_opt(stations.is_dir(), "station index", || {
            let index = std::fs::read_to_string(stations.join("index.js"))?;
            kante_answer::stations::Stations::new(&index, move |key| {
                Ok(std::fs::read_to_string(stations.join(format!("{key}.js")))?)
            })
        });
        app.walks_abroad = walk.is_some() && m.built_with(manifest::WALKGRAPH, manifest::BORDER, ".osm.pbf");
        (app.walk, app.links, app.fp_normal, app.fp_step_free, app.fp_few) =
            (walk, stop_links, fp_normal, fp_step_free, fp_few);
        (app.search, app.walk_bbox, app.doors, app.shapes) =
            (search.map(|s| Box::new(s) as _), walk_bbox, doors, shapes);
        if kante_core::mem::report() {
            eprintln!(
                "  mem: stop grid and id maps: +{:.1} MB heap; {}",
                (kante_core::mem::heap() - maps_heap) as f64 / 1e6,
                kante_core::mem::line()
            );
        }
        eprintln!(
            "ready in {:.2}s: {} stations, {} boarding points, {} trips, {} footpaths, walking {}, search {}",
            t0.elapsed().as_secs_f32(),
            app.tt.stations.len(),
            app.tt.stops.len(),
            app.tt.trips.len(),
            app.fp_normal.len(),
            if app.walk.is_some() { "on" } else { "off" },
            if app.search.is_some() { "full" } else { "stations only" },
        );
        Ok(Self::of(app, data_dir.to_path_buf()))
    }

    #[cfg(test)]
    pub fn bare(tt: Timetable) -> App {
        Self::of(kante_answer::App::bare(tt), PathBuf::new())
    }

    pub fn bump_live(&self) {
        self.live_tx.send_modify(|v| *v += 1);
    }
}
