//! How large the kept heights of the terrain tiles (`kante_elevation::mercator::MercStore`, the `terrain.bin` beside
//! the tiles' URL) are for a walk graph, without reading a tile: the pixels the walks read are those the elevation
//! step collects ([`mercator::Collect`], the same pass as `step::terrarium`), and the store holds 4 bytes a pixel and
//! 20 a block of 8 × 8 (`blocks` u64, `masks` u64, `first` u32). With the Swiss model's kept heights given
//! (`raw/dem/terrain.bin`), it answers first, as in the step, and the tiles count only the points it leaves.
//! `cargo run --release -p kante-elevation --example kept_estimate -- BUILT_DIR [AREA_KM2] [SWISS_TERRAIN_BIN]`
use kante_core::*;
use kante_elevation::layers::{Area, Layer, Layered};
use kante_elevation::mercator::{Collect, MercGrid};
use kante_elevation::store::{Store, TERRAIN_SCHEMA};

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let built = std::path::PathBuf::from(&a[1]);
    let area_km2: Option<f64> = a.get(2).map(|s| s.parse()).transpose()?.filter(|k: &f64| *k > 0.0);
    let swiss: Option<Store> = a.get(3).map(|p| io::load(std::path::Path::new(p), TERRAIN_SCHEMA)).transpose()?;
    let t = std::time::Instant::now();
    let g: WalkGraph = io::load(&built.join("walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    // Mapterhorn's planet.pmtiles: zoom 12, 512-pixel tiles (docs/dach/data-sources.md §6)
    let grid = MercGrid { zoom: 12, tile: 512 };
    let collect = Collect { grid, keys: std::sync::Mutex::new(Vec::new()) };
    let mut layers = Vec::new();
    if let Some(s) = &swiss {
        let sg = &s.grid;
        layers.push(Layer { area: Area::Lv95([sg.e0, sg.n0 - sg.px * sg.height as f64], [sg.e0 + sg.px * sg.width as f64, sg.n0]), terrain: s, off: false });
    }
    layers.push(Layer { area: Area::Everywhere, terrain: &collect, off: false });
    kante_elevation::build(&g, &Layered { layers });
    let mut keys = collect.keys.into_inner().unwrap();
    keys.sort_unstable();
    keys.dedup();
    let mut blocks = keys.iter().map(|k| k >> 6).collect::<Vec<_>>();
    blocks.dedup();
    let bytes = 4 * keys.len() + 20 * blocks.len();
    let km: f64 = g.edges.iter().map(|e| e.len_m() as f64).sum::<f64>() / 1000.0;
    let nodes = g.nodes.len();
    println!(
        "{}{}: {} nodes, {} edges, {:.0} km of edges; {} pixels in {} blocks ({:.1} a block); store {:.1} MB = {:.1} B/node, {:.0} B/km of edge{}; {:.0} s",
        built.display(),
        if swiss.is_some() { " (the Swiss model first)" } else { "" },
        nodes,
        g.edges.len(),
        km,
        keys.len(),
        blocks.len(),
        keys.len() as f64 / blocks.len().max(1) as f64,
        bytes as f64 / 1e6,
        bytes as f64 / nodes.max(1) as f64,
        bytes as f64 / km.max(1e-9),
        area_km2.map(|k| format!(", {:.0} B/km² over {k:.0} km²", bytes as f64 / k)).unwrap_or_default(),
        t.elapsed().as_secs_f64()
    );
    Ok(())
}
