//! The `fares` step: the stops' zones of each region's tariffs of zones (`Region::fares`, read by the tariff's
//! `stops` source) as `fares.bin` (`kante_core::fares`). A network whose file is missing or unreadable is said and
//! left out (the region then has no fare there); with none there is no file, and the server prices nothing.

use anyhow::Result;
use kante_core::fares::{self, Fares, FARES_SCHEMA};
use kante_core::io;
use kante_core::region::Region;
use std::path::Path;

pub fn build(data: &Path, out: &Path, regions: &[&'static Region]) -> Result<()> {
    let mut all = Fares::default();
    for r in regions {
        for (network, tariff) in r.zone_tariffs() {
            let Some(source) = r.fares.iter().find(|s| s.id == tariff.stops) else { continue };
            let dir = data.join(source.path);
            if !dir.is_dir() {
                eprintln!("   warning: {}: no fare zones at {} (scripts: kante/scripts/fetch): no fares in {}", r.id, dir.display(), network.name);
                continue;
            }
            match fares::read_zones(&dir, source.format, network.id, tariff) {
                Ok((stops, skipped)) => {
                    for s in &skipped {
                        eprintln!("   warning: {s}: left out");
                    }
                    let borders = stops.stops.iter().filter(|s| s.rings.len() > 1).count();
                    eprintln!("   {}: {} stops ({borders} on a border), {} municipalities; {}", network.id, stops.stops.len(), stops.places.len(), stops.source);
                    all.networks.push(stops);
                }
                Err(e) => eprintln!("   warning: {}: {e:#}: no fares in {}", r.id, network.name),
            }
        }
    }
    if all.networks.is_empty() {
        let _ = std::fs::remove_file(out);
        eprintln!("   no fare zones: no {}", out.display());
        return Ok(());
    }
    io::save(out, FARES_SCHEMA, &all)
}
