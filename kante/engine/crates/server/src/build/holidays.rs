//! `holidays` step: rasterizes each region's OpenHolidays calendars (`Region::calendar`) onto OSM boundaries into `holidays.bin`.
use anyhow::{bail, Result};
use kante_core::{holidays::{self, Area, Holidays, HOLIDAYS_SCHEMA}, io, region::Region, time::Date};
use kante_osm::{boundaries::read_boundaries, pbf::PbfSet};
use std::path::Path;

/// Grid cell in degrees (~1.1 km N-S, 0.7-0.8 km E-W); border cells get both sides' holidays, sampled on a 3x3 grid.
const STEP: f64 = 0.01;
const SAMPLES: u32 = 3;

pub fn build(data: &Path, out: &Path, regions: &[&'static Region]) -> Result<()> {
    let (mut calendars, mut sources) = (Vec::new(), Vec::new());
    for (r, s) in regions.iter().flat_map(|r| r.calendar.iter().map(move |s| (*r, s))) {
        let dir = data.join(s.path);
        if !dir.is_dir() { eprintln!("   warning: {}: no calendar at {} (scripts: kante/scripts/fetch)", r.id, dir.display()); continue; }
        let src = std::fs::read_to_string(dir.join("SOURCE")).map(|t| t.trim().to_string()).unwrap_or_else(|_| s.id.to_string());
        if !sources.contains(&src) { sources.push(src); }
        for cc in r.countries {
            let cal = holidays::read_calendar(&dir, cc)?;
            for sk in &cal.skipped { eprintln!("   warning: {sk}: left out"); }
            calendars.push((r, cal));
        }
    }
    if calendars.is_empty() { let _ = std::fs::remove_file(out); eprintln!("   no calendar: no {}", out.display()); return Ok(()); }
    let (first, last) = calendars.iter().flat_map(|(_, c)| &c.days).fold((Date::MAX, Date::MIN), |(a, b), d| (a.min(d.from), b.max(d.to)));
    let (mut areas, mut shapes, mut bounds) = (Vec::<Area>::new(), Vec::new(), [f64::MAX, f64::MAX, f64::MIN, f64::MIN]);
    for r in regions {
        let mine: Vec<Area> = calendars.iter().filter(|(cr, _)| cr.id == r.id).flat_map(|(_, c)| holidays::areas_of(c, first, last)).collect();
        if mine.is_empty() { continue; }
        let (pbfs, codes) = (crate::build::extracts_for(data, &[r], false), mine.iter().map(|a| a.code.as_str()).collect::<Vec<_>>());
        let found = if pbfs.is_empty() { Vec::new() } else { read_boundaries(&PbfSet::open(&pbfs)?, &codes)? };
        for a in mine {
            let i = areas.len() as u16;
            if let Some(b) = found.iter().find(|b| b.code == a.code && !b.rings.is_empty()) {
                let note = if b.loose_points == 0 && b.missing_ways == 0 { String::new() } else { format!(" (warning: {} member ways not in the files, {} points in no closed ring)", b.missing_ways, b.loose_points) };
                eprintln!("   {} {}: {} rings, {} points{note}", a.code, a.name, b.rings.len(), b.rings.iter().map(Vec::len).sum::<usize>());
                if i >= 64 { bail!("more than 64 areas with a boundary: the grid's cells hold at most 64"); }
                shapes.push((i, b.rings.clone()));
            } else { eprintln!("   warning: {} {}: no boundary in {}: its holidays are said nowhere", a.code, a.name, r.id); }
            areas.push(a);
        }
        let [w, s, e, n] = r.bounds; bounds = [bounds[0].min(w), bounds[1].min(s), bounds[2].max(e), bounds[3].max(n)];
    }
    let (grid, sets) = holidays::rasterize(bounds, STEP, SAMPLES, &shapes);
    eprintln!("   {} areas, {} with a place; {} × {} cells, {} sets ({} of several areas); {} to {}", areas.len(), shapes.len(), grid.cols, grid.rows, sets.len(), sets.iter().filter(|s| s.len() > 1).count(), kante_core::time::fmt_date(first), kante_core::time::fmt_date(last));
    io::save(out, HOLIDAYS_SCHEMA, &Holidays { areas, sets, grid, first, last, source: sources.join(", ") })
}
