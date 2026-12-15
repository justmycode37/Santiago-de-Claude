//! The `holidays` step: each region's calendars (`Region::calendar`, OpenHolidays: a folder per country) on the
//! areas their states (or the country, where it has none) have in the region's own map extracts, as one grid over the
//! regions: `holidays.bin` (`kante_core::holidays`). Without a calendar there is no file, and the server has no
//! holidays.

use anyhow::{bail, Result};
use kante_core::holidays::{self, Area, Holidays, HOLIDAYS_SCHEMA};
use kante_core::region::Region;
use kante_core::{io, time::Date};
use kante_osm::boundaries::read_boundaries;
use kante_osm::pbf::PbfSet;
use std::path::Path;

/// The grid's cell, in degrees (about 1.1 km north–south, 0.7 to 0.8 km east–west in these latitudes): a place
/// within a cell of a border has both sides' holidays.
const STEP: f64 = 0.01;
/// Sample points a cell, each way: a cell is in an area when one of its 3 × 3 points is.
const SAMPLES: u32 = 3;

pub fn build(data: &Path, out: &Path, regions: &[&'static Region]) -> Result<()> {
    let mut calendars = Vec::new();
    let mut sources = Vec::new();
    for r in regions {
        for s in r.calendar {
            let dir = data.join(s.path);
            if !dir.is_dir() {
                eprintln!("   warning: {}: no calendar at {} (scripts: kante/scripts/fetch)", r.id, dir.display());
                continue;
            }
            let source = std::fs::read_to_string(dir.join("SOURCE")).map(|t| t.trim().to_string()).unwrap_or_else(|_| s.id.to_string());
            if !sources.contains(&source) {
                sources.push(source);
            }
            for cc in r.countries {
                let cal = holidays::read_calendar(&dir, cc)?;
                for s in &cal.skipped {
                    eprintln!("   warning: {s}: left out");
                }
                calendars.push((*r, cal));
            }
        }
    }
    if calendars.is_empty() {
        let _ = std::fs::remove_file(out);
        eprintln!("   no calendar: no {}", out.display());
        return Ok(());
    }
    let days = calendars.iter().flat_map(|(_, c)| c.days.iter());
    let (first, last) = days.fold((Date::MAX, Date::MIN), |(a, b), d| (a.min(d.from), b.max(d.to)));
    let mut areas: Vec<Area> = Vec::new();
    let mut shapes = Vec::new();
    let mut bounds = [f64::MAX, f64::MAX, f64::MIN, f64::MIN];
    for r in regions {
        let mine: Vec<Area> = calendars.iter().filter(|(cr, _)| cr.id == r.id).flat_map(|(_, c)| holidays::areas_of(c, first, last)).collect();
        if mine.is_empty() {
            continue;
        }
        // the region's own extracts: the states are in them whole (not the pieces of the countries around)
        let pbfs = crate::build::extracts_for(data, &[r], false);
        let codes: Vec<&str> = mine.iter().map(|a| a.code.as_str()).collect();
        let found = if pbfs.is_empty() { Vec::new() } else { read_boundaries(&PbfSet::open(&pbfs)?, &codes)? };
        for a in mine {
            let i = areas.len() as u16;
            match found.iter().find(|b| b.code == a.code && !b.rings.is_empty()) {
                Some(b) => {
                    let points: usize = b.rings.iter().map(Vec::len).sum();
                    eprintln!("   {} {}: {} rings, {points} points{}", a.code, a.name, b.rings.len(), loose(b.loose_points, b.missing_ways));
                    if i >= 64 {
                        bail!("more than 64 areas with a boundary: the grid's cells hold at most 64");
                    }
                    shapes.push((i, b.rings.clone()));
                }
                None => eprintln!("   warning: {} {}: no boundary in {}: its holidays are said nowhere", a.code, a.name, r.id),
            }
            areas.push(a);
        }
        let [w, s, e, n] = r.bounds;
        bounds = [bounds[0].min(w), bounds[1].min(s), bounds[2].max(e), bounds[3].max(n)];
    }
    let (grid, sets) = holidays::rasterize(bounds, STEP, SAMPLES, &shapes);
    let border = sets.iter().filter(|s| s.len() > 1).count();
    eprintln!(
        "   {} areas, {} with a place; {} × {} cells, {} sets ({border} of several areas); {} to {}",
        areas.len(),
        shapes.len(),
        grid.cols,
        grid.rows,
        sets.len(),
        kante_core::time::fmt_date(first),
        kante_core::time::fmt_date(last)
    );
    let h = Holidays { areas, sets, grid, first, last, source: sources.join(", ") };
    io::save(out, HOLIDAYS_SCHEMA, &h)
}

fn loose(points: usize, ways: usize) -> String {
    match (points, ways) {
        (0, 0) => String::new(),
        (p, w) => format!(" (warning: {w} member ways not in the files, {p} points in no closed ring)"),
    }
}
