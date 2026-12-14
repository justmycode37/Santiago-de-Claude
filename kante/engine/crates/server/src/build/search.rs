//! Search reads the same declared maps and address registers as the walk build.
//! Each German state has an independent posting budget and can be built and
//! dropped before the next state. Keep Swiss and Liechtenstein overlap together.

use super::official_inputs;
use anyhow::{Context, Result};
use kante_core::{region::Region, BBox, Timetable};
use kante_link::register::{self, Kind};
use kante_search::{Country, Official};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
};

struct Part {
    region: &'static Region,
    country: Country,
    state: &'static str,
    maps: Vec<PathBuf>,
    registers: Vec<(Kind, PathBuf)>,
}

fn maps(path: PathBuf) -> Result<Vec<PathBuf>> {
    if !path.try_exists()? {
        return Ok(Vec::new());
    }
    if path.is_file() {
        return Ok(vec![path]);
    }
    let mut files = Vec::new();
    for entry in std::fs::read_dir(&path).with_context(|| format!("read {}", path.display()))? {
        let file = entry?.path();
        if file.is_file()
            && file
                .file_name()
                .is_some_and(|n| n.to_string_lossy().ends_with(".osm.pbf"))
        {
            files.push(file);
        }
    }
    files.sort();
    Ok(files)
}

/// Geofabrik state names and the districts distributed separately for large states.
fn state(path: &Path) -> &'static str {
    let file = path.file_name().unwrap_or_default().to_string_lossy();
    let stem = file
        .split('.')
        .next()
        .unwrap_or("")
        .trim_end_matches("-latest");
    match stem {
        "baden-wuerttemberg" | "freiburg-regbez" | "karlsruhe-regbez" | "stuttgart-regbez"
        | "tuebingen-regbez" | "bw" => "DE-BW",
        "by" | "bayern" | "oberbayern" | "niederbayern" | "oberpfalz" | "oberfranken"
        | "mittelfranken" | "unterfranken" | "schwaben" => "DE-BY",
        "be" | "berlin" | "HKO_EPSG25833" => "DE-BE",
        "bb" | "brandenburg" => "DE-BB",
        "hb" | "bremen" => "DE-HB",
        "hh" | "hamburg" => "DE-HH",
        "he" | "hessen" => "DE-HE",
        "mv" | "mecklenburg-vorpommern" => "DE-MV",
        "ni" | "niedersachsen" => "DE-NI",
        "nw"
        | "nordrhein-westfalen"
        | "nrw"
        | "gebref_EPSG25832_ASCII"
        | "arnsberg-regbez"
        | "detmold-regbez"
        | "duesseldorf-regbez"
        | "koeln-regbez"
        | "muenster-regbez" => "DE-NW",
        "rp" | "rheinland-pfalz" => "DE-RP",
        "sl" | "saarland" => "DE-SL",
        "sn" | "sachsen" => "DE-SN",
        "st" | "sachsen-anhalt" => "DE-ST",
        "sh" | "schleswig-holstein" => "DE-SH",
        "th" | "thueringen" => "DE-TH",
        _ => "",
    }
}

fn parts(data: &Path, regions: &[&'static Region]) -> Result<Vec<Part>> {
    let mut parts = Vec::new();
    for &region in regions {
        let country = match region.id {
            "ch" => Country::Switzerland,
            "de" => Country::Germany,
            "at" => Country::Austria,
            id => anyhow::bail!("no search country for {id}"),
        };
        let mut groups = BTreeMap::new();
        let group = |state| Part {
            region,
            country,
            state,
            maps: Vec::new(),
            registers: Vec::new(),
        };
        let key = |path: &Path| {
            if country == Country::Germany {
                state(path)
            } else {
                ""
            }
        };
        for source in region.extracts.iter().filter(|s| s.format == "pbf") {
            for file in maps(data.join(source.path))? {
                let k = key(&file);
                groups.entry(k).or_insert_with(|| group(k)).maps.push(file);
            }
        }
        if country != Country::Switzerland {
            for source in region.registers {
                let kind = Kind::of_format(source.format)
                    .with_context(|| format!("unsupported search register {}", source.format))?;
                for file in register::files(&data.join(source.path)) {
                    let k = key(&file);
                    groups
                        .entry(k)
                        .or_insert_with(|| group(k))
                        .registers
                        .push((kind, file));
                }
            }
        }
        if groups.is_empty() {
            groups.insert("", group(""));
        }
        parts.extend(groups.into_values());
    }
    Ok(parts)
}

pub(super) fn build(data: &Path, output: &Path, regions: &[&'static Region]) -> Result<()> {
    let parts = parts(data, regions)?;
    kante_search::save_places(output, parts.len(), |i| {
        let part = &parts[i];
        let [west, south, east, north] = part.region.bounds;
        let bounds = BBox::from_deg(south, west, north, east);
        let mut off = if part.country == Country::Switzerland {
            official_inputs(data)
        } else {
            Official::default()
        };
        off.set_region(part.country, bounds, part.state);
        for (kind, path) in &part.registers {
            let count = register::for_each_of(*kind, path, Some(&bounds), |r| {
                off.add_address(
                    r.street,
                    r.number,
                    r.postcode,
                    r.locality,
                    r.municipality,
                    r.state,
                    r.pos,
                )
            })
            .with_context(|| format!("read {}", path.display()))?;
            off.register_loaded();
            eprintln!("   {count} addresses from {}", path.display());
        }
        let pictures = part
            .region
            .search
            .iter()
            .find(|s| s.format == "wikidata-pictures")
            .map(|s| data.join(s.path))
            .filter(|p| p.exists());
        eprintln!(
            "   search {} {}: {:?}",
            part.region.id, part.state, part.maps
        );
        let ix = kante_search::build_with(
            &Timetable::default(),
            &part.maps,
            None,
            &off,
            pictures.as_deref(),
            &mut |l| eprintln!("   {l}"),
        )?;
        let st = ix.stats();
        eprintln!(
            "   {} places, {} streets, {} houses, {} tokens; {} MB",
            st.places,
            st.streets,
            st.houses,
            st.tokens,
            st.heap_bytes >> 20
        );
        Ok(ix)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn map_and_register_share_one_state() {
        for (map, register) in [
            ("berlin-latest.osm.pbf", "be.zip"),
            ("nordrhein-westfalen-latest.osm.pbf", "nw.zip"),
            ("freiburg-regbez-latest.osm.pbf", "bw.zip"),
        ] {
            let code = state(Path::new(map));
            assert!(!code.is_empty());
            assert_eq!(code, state(Path::new(register)));
        }
    }
}
