//! Monthly place indexes and a small station index tied to the current timetable.
//! One file for all the regions so cache replacement and manifest checks are atomic.
//! The cache writer serializes once, in order. Drop each region before building the next.

use crate::{build, tags, Official, RawData, SearchIndex};
use anyhow::Result;
use kante_core::{io, BBox, LatLon, Timetable};
use serde::{
    ser::{Error, SerializeSeq},
    Serialize, Serializer,
};
use std::path::Path;

pub const PLACES_FILE: &str = "search-places.bin";
pub const PLACES_SCHEMA: &str = "search-places-v5";

struct Regions<F>(usize, std::cell::RefCell<F>);

impl<F: FnMut(usize) -> Result<SearchIndex>> Serialize for Regions<F> {
    fn serialize<S: Serializer>(&self, writer: S) -> Result<S::Ok, S::Error> {
        let mut seq = writer.serialize_seq(Some(self.0))?;
        for i in 0..self.0 {
            let ix = (self.1.borrow_mut())(i).map_err(S::Error::custom)?;
            if ix.n_stations != 0 || ix.split {
                return Err(S::Error::custom("expected a places-only index"));
            }
            // The configured bounds are for the station grid. The tighter
            // footprint lets local queries skip other states in that country.
            seq.serialize_element(&(&ix, &ix.more, ix.footprint()))?;
        }
        seq.end()
    }
}

/// Write one index per map region. The first is Switzerland with Liechtenstein.
pub fn save_places(
    path: &Path,
    count: usize,
    make: impl FnMut(usize) -> Result<SearchIndex>,
) -> Result<()> {
    anyhow::ensure!(
        count > 0 && count < u16::MAX as usize,
        "invalid number of search regions"
    );
    io::save(
        path,
        PLACES_SCHEMA,
        &Regions(count, std::cell::RefCell::new(make)),
    )
}

fn places(path: &Path, for_query: bool) -> Result<Vec<SearchIndex>> {
    let rows: Vec<(SearchIndex, tags::More, BBox)> =
        io::load(&path.with_file_name(PLACES_FILE), PLACES_SCHEMA)?;
    let mut parts = Vec::with_capacity(rows.len());
    for (i, (mut part, more, footprint)) in rows.into_iter().enumerate() {
        if for_query {
            part.bounds = Some(footprint);
        }
        part.more = more;
        // 33 low bits encode a local u32 street or house and its kind.
        part.address_base = (i as u64) << 33;
        parts.push(part);
    }
    Ok(parts)
}

/// A timetable refresh needs only the mapped places cache beside path.
pub fn save_stations(path: &Path, tt: &Timetable) -> Result<()> {
    let parts = places(path, false)?;
    let separate = tt.feeds.len() > 1 && tt.feeds[0].id == "ch";
    let make = |swiss_feed| {
        let mut ix = build::assemble(
            tt,
            &RawData::default(),
            &Official::default(),
            &parts,
            swiss_feed,
            &mut |line| eprintln!("   {line}"),
        );
        ix.split = true;
        ix
    };
    let mut ix = make(separate.then_some(true));
    let other = separate.then(|| make(Some(false)));
    ix.directory = crate::route::Directory::build(&parts, other.as_ref())?;
    for part in &parts {
        for source in &part.sources {
            if !ix.sources.contains(source) {
                ix.sources.push(source.clone());
            }
        }
        ix.hidden.push(
            part.cable
                .iter()
                .copied()
                .filter(|&d| {
                    let p = LatLon {
                        lat: part.lat[d as usize],
                        lon: part.lon[d as usize],
                    };
                    ix.near_station(p) || other.as_ref().is_some_and(|part| part.near_station(p))
                })
                .collect(),
        );
    }
    if !parts
        .iter()
        .all(|part| part.sources.iter().any(|s| s == "pictures"))
    {
        ix.sources.retain(|s| s != "pictures");
    }
    ix.parts.extend(other);
    crate::save(path, &ix)
}

impl SearchIndex {
    fn footprint(&self) -> BBox {
        let mut b = BBox::empty();
        for (lats, lons) in [
            (&self.lat, &self.lon),
            (&self.h_lat, &self.h_lon),
            (&self.sp_lat, &self.sp_lon),
            (&self.more.u_lat, &self.more.u_lon),
        ] {
            for (&lat, &lon) in lats.iter().zip(lons.iter()) {
                let p = LatLon { lat, lon };
                if !p.is_none() && self.bounds.is_none_or(|area| area.contains(&p)) {
                    b.extend(&p);
                }
            }
        }
        b
    }

    pub(crate) fn attach_places(&mut self, path: &Path) -> Result<()> {
        self.parts = places(path, true)?;
        anyhow::ensure!(
            self.parts.len() == self.hidden.len(),
            "search places changed, rebuild stations"
        );
        for (part, hidden) in self.parts.iter_mut().zip(self.hidden.drain(..)) {
            part.suppressed = hidden;
        }
        Ok(())
    }

    pub(crate) fn part(&self, i: u16) -> &Self {
        if i == 0 {
            self
        } else {
            &self.parts[i as usize - 1]
        }
    }

    pub(crate) fn indexes(&self) -> impl Iterator<Item = &Self> {
        std::iter::once(self).chain(&self.parts)
    }

    pub(crate) fn has_city(&self, city: &str) -> bool {
        let (mut lo, mut hi) = (0, self.city_keys.len());
        while lo < hi {
            let mid = (lo + hi) / 2;
            match self.city_keys[mid].cmp(city) {
                std::cmp::Ordering::Equal => return true,
                std::cmp::Ordering::Less => lo = mid + 1,
                std::cmp::Ordering::Greater => hi = mid,
            }
        }
        false
    }

    fn near_station(&self, p: LatLon) -> bool {
        let (x, y) = self.dgrid.xy(p);
        for dy in -1..=1 {
            for dx in -1..=1 {
                for &d in self.dgrid.cell(x + dx, y + dy) {
                    let q = LatLon {
                        lat: self.lat[d as usize],
                        lon: self.lon[d as usize],
                    };
                    if q.dist_m(&p) < crate::official::STOP_SAME_M {
                        return true;
                    }
                }
            }
        }
        false
    }
}
