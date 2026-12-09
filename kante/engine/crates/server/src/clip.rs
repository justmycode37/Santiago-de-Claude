//! `kante clip`: a neighbouring region's OpenStreetMap extract cut down to the parts round the timetable's stops,
//! for the walks abroad and across the border (`kante_osm::clip`). Run by `scripts/fetch-data.sh` on each region
//! it downloads; the result goes to `raw/osm/border/`, which `kante build` reads beside Switzerland's extract.
//!
//! ```text
//! kante clip --in REGION.osm.pbf --out raw/osm/border/REGION.osm.pbf [--gtfs raw/gtfs/gtfs.zip] [--near-m 3000] [--far-m 600]
//! ```
//!
//! Round each stop of the timetable (`--gtfs`, default `<data>/raw/gtfs/gtfs.zip`) a disc is kept: `--near-m` within
//! the app's map ([`NEAR`]: a walk there can start or end anywhere, at a dropped pin or where you are, and the stops
//! a walk reaches with the default longest walk, 20 minutes, or the twice as long one for a far better journey, are
//! within it), `--far-m` beyond it, where a walk is only ever a change between two stops (a footpath is at most
//! 12 minutes, `kante_link::LinkOptions::max_transfer_s`, so its ends are under about 1 km apart and a way between
//! them stays within 600 m of one end unless it goes round something). Swiss stops count too: their discs reach over
//! the border and keep the land a walk crosses it on.

use crate::Args;
use anyhow::{bail, Context, Result};
use kante_core::LatLon;
use std::path::PathBuf;
use std::time::Instant;

/// The app's map, south-west and north-east corners as (lat, lon) (`src/map-start.ts` `CH_BOUNDS`): where a dropped
/// pin and a position can be, so where a walk can start or end away from a stop.
pub const NEAR: [(f64, f64); 2] = [(45.6, 5.7), (48.0, 10.7)];

pub fn run(args: &Args) -> Result<()> {
    let data = args.data_dir();
    let (Some(input), Some(out)) = (args.get("in"), args.get("out")) else {
        bail!("usage: kante clip --in REGION.osm.pbf --out OUT.osm.pbf [--gtfs GTFS.zip] [--near-m 3000] [--far-m 600]");
    };
    let gtfs = args.get("gtfs").map(PathBuf::from).unwrap_or_else(|| data.join(crate::manifest::GTFS));
    let near_m: f32 = args.get("near-m").map(str::parse).transpose().context("--near-m")?.unwrap_or(3000.0);
    let far_m: f32 = args.get("far-m").map(str::parse).transpose().context("--far-m")?.unwrap_or(600.0);
    let t = Instant::now();
    let stops = kante_gtfs::stop_positions(&gtfs).with_context(|| format!("the stops of {}", gtfs.display()))?;
    let near = |p: &LatLon| {
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        lat >= NEAR[0].0 && lat <= NEAR[1].0 && lon >= NEAR[0].1 && lon <= NEAR[1].1
    };
    let discs = kante_osm::clip::Discs::new(stops.iter().map(|p| (*p, if near(p) { near_m } else { far_m })));
    let st = kante_osm::clip::clip(input.as_ref(), &discs, out.as_ref())?;
    eprintln!(
        "{}: {} stops; of {} nodes kept {} nodes, {} ways, {} relations, {:.1} MB in {:.1}s",
        out,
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
