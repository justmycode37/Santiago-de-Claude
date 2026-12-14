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
use kante_core::region::{self, Region};
use kante_core::LatLon;
use std::path::PathBuf;
use std::time::Instant;

/// Switzerland's box, south-west and north-east corners as (lat, lon) (`CH.bounds`): kept as a
/// constant for callers and for `ch`-only clips.
#[allow(dead_code)]
pub const NEAR: [(f64, f64); 2] = [(45.6, 5.7), (48.0, 10.7)];

/// Whether `p` lies inside the coverage box of any selected region (`Region::bounds` is `[w, s, e, n]`).
pub fn in_regions(p: &LatLon, regions: &[&Region]) -> bool {
    let (lat, lon) = (p.lat_deg(), p.lon_deg());
    regions.iter().any(|r| {
        let [w, s, e, n] = r.bounds;
        lat >= s && lat <= n && lon >= w && lon <= e
    })
}

pub fn run(args: &Args) -> Result<()> {
    let data = args.data_dir();
    let (Some(input), Some(out)) = (args.get("in"), args.get("out")) else {
        bail!("usage: kante clip --in REGION.osm.pbf --out OUT.osm.pbf [--bbox s,w,n,e | --gtfs GTFS.zip[,...]] [--regions ch,de,at] [--near-m 3000] [--far-m 600]");
    };
    let t = Instant::now();
    if let Some(bbox_s) = args.get("bbox") {
        let v: Vec<f64> = bbox_s.split(',').map(|x| x.trim().parse::<f64>()).collect::<Result<_, _>>().context("--bbox")?;
        if v.len() != 4 {
            bail!("--bbox takes south,west,north,east");
        }
        let bbox = kante_core::geo::BBox::from_deg(v[0], v[1], v[2], v[3]);
        let st = kante_osm::clip::clip_bbox(input.as_ref(), &bbox, out.as_ref())?;
        eprintln!(
            "{}: bbox {bbox_s}; of {} nodes kept {} nodes, {} ways, {} relations, {:.1} MB in {:.1}s",
            out,
            st.nodes_read,
            st.nodes,
            st.ways,
            st.relations,
            st.bytes as f64 / 1e6,
            t.elapsed().as_secs_f32()
        );
        return Ok(());
    }
    let regions = region::select(args.get("regions")).map_err(|e| anyhow::anyhow!("--regions / {}: {e}", region::ENV))?;
    let gtfs_paths: Vec<PathBuf> = match args.get("gtfs") {
        Some(list) => list.split(',').map(str::trim).filter(|s| !s.is_empty()).map(PathBuf::from).collect(),
        None => {
            let ps: Vec<PathBuf> = regions
                .iter()
                .flat_map(|r| r.feeds.iter().map(|f| data.join(f.path)))
                .filter(|p| p.exists())
                .collect();
            if ps.is_empty() {
                bail!("no timetable feed of {} under {} (--gtfs names one)", regions.iter().map(|r| r.id).collect::<Vec<_>>().join(", "), data.display());
            }
            ps
        }
    };
    let near_m: f32 = args.get("near-m").map(str::parse).transpose().context("--near-m")?.unwrap_or(3000.0);
    let far_m: f32 = args.get("far-m").map(str::parse).transpose().context("--far-m")?.unwrap_or(600.0);
    let mut stops: Vec<LatLon> = Vec::new();
    for gtfs in &gtfs_paths {
        let s = kante_gtfs::stop_positions(gtfs).with_context(|| format!("the stops of {}", gtfs.display()))?;
        stops.extend(s);
    }
    let discs = kante_osm::clip::Discs::new(stops.iter().map(|p| (*p, if in_regions(p, &regions) { near_m } else { far_m })));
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn near_follows_selected_regions() {
        let ch = region::parse("ch").unwrap();
        let dach = region::parse("ch,de,at").unwrap();
        let bern = LatLon::from_deg(46.948, 7.447);
        let hamburg = LatLon::from_deg(53.551, 9.994);
        let vienna = LatLon::from_deg(48.208, 16.373);
        let paris = LatLon::from_deg(48.856, 2.352);
        assert!(in_regions(&bern, &ch));
        assert!(!in_regions(&hamburg, &ch));
        assert!(!in_regions(&vienna, &ch));
        assert!(in_regions(&bern, &dach));
        assert!(in_regions(&hamburg, &dach));
        assert!(in_regions(&vienna, &dach));
        assert!(!in_regions(&paris, &dach));
    }
}
