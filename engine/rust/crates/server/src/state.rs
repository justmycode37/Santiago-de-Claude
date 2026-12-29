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

/// What answers are made from (`data`), with the server's own state around it.
pub struct App {
    pub data: Arc<kante_answer::App>,
    pub feeds: Mutex<crate::live::Feeds>,
    pub shutdown: tokio::sync::watch::Sender<bool>,
    pub heavy: Arc<tokio::sync::Semaphore>,
    pub due_slots: Arc<tokio::sync::Semaphore>,
    pub plan_slots: Arc<tokio::sync::Semaphore>,
    pub data_dir: PathBuf,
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

fn usable(m: &Manifest, built: &Path, file: &str, what_instead: &str) -> bool {
    if let Check::Stale(why) = m.check_file(file) {
        if built.join(file).exists() {
            eprintln!("  {file} not used ({why}): {what_instead} (run `kante build`)");
        }
        return false;
    }
    true
}
fn timed<T>(what: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
    let t = Instant::now();
    let r = f().with_context(|| what.to_string())?;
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
            shutdown: tokio::sync::watch::channel(false).0,
            heavy: Arc::new(tokio::sync::Semaphore::new(4)),
            due_slots: per_core(),
            plan_slots: plan_slots(),
            data_dir,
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
        let shapes_ok = ok(manifest::SHAPES, "vehicles move in straight lines");
        let walkindex_ok = ok(manifest::WALKINDEX, "the walk index made at start");

        let (tt, ((graph, links), search)) = rayon::join(
            || timed("timetable", || io::load::<Timetable>(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)),
            || {
                rayon::join(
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
        let mut walk_bbox = pre_bbox.unwrap_or_else(BBox::empty);
        let mut walk = graph.map(|g| {
            if pre_bbox.is_none() {
                for n in g.nodes.iter().step_by(64) {
                    walk_bbox.extend(n);
                }
            }
            let (t, g) = (Instant::now(), Arc::new(g));
            let r = walkindex_ok
                .then(|| {
                    io::load::<kante_walk::WalkIndex>(&built.join(manifest::WALKINDEX), kante_walk::WALKINDEX_SCHEMA)
                        .ok()
                })
                .flatten()
                .and_then(|ix| WalkRouter::with_index(g.clone(), ix))
                .unwrap_or_else(|| WalkRouter::new(g));
            eprintln!("  walk index: {:.2}s", t.elapsed().as_secs_f32());
            r
        });
        if walk.is_none() {
            walk_bbox = BBox::from_deg(0.0, 0.0, 0.0, 0.0);
        }
        let (stop_links, fp_normal, fp_step_free, fp_few) = match links {
            Some(l) if walk.is_some() => {
                let few = if l.few.off.len() == tt.stops.len() + 1 {
                    l.few
                } else {
                    Footpaths::merge_few(&l.normal, &l.step_free)
                };
                (Some(StopLinks { links: l.links }), l.normal, l.step_free, few)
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
            w.set_stops(&edges);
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
            sh.measure();
            sh
        });

        let t = Instant::now();
        let router = Router::new(tt.clone());
        if let Some(sh) = &shapes {
            let (boxes, of) = sh.hop_boxes(&tt);
            router.set_shape_boxes(sh.pattern_boxes(), kante_raptor::HopBoxes { boxes, of });
        }
        let today = kante_core::time::from_unix(kante_answer::moment::now_unix()).0;
        router.warm_up(today);
        for fp in [&fp_normal, &fp_step_free, &fp_few] {
            router.prepare_footpaths(fp);
        }
        eprintln!("  router: {:.2}s", t.elapsed().as_secs_f32());

        let mut app = kante_answer::App::new(tt, router, true);
        app.walks_abroad = walk.is_some() && m.built_with(manifest::WALKGRAPH, manifest::BORDER, ".osm.pbf");
        (app.walk, app.links, app.fp_normal, app.fp_step_free, app.fp_few) =
            (walk, stop_links, fp_normal, fp_step_free, fp_few);
        (app.search, app.walk_bbox, app.shapes) = (search, walk_bbox, shapes);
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

    pub fn bump_live(&self) {}
}
