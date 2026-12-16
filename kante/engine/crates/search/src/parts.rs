//! Monthly place indexes and a small station index tied to the current timetable.
//! One file for all the regions so cache replacement and manifest checks are atomic.
//! The cache writer serializes once, in order. Drop each region before building the next.
//!
//! A region has its own vocabulary and candidate budget. Check each
//! independently so a literal occurrence of a typo or a high posting
//! count elsewhere cannot suppress local spelling and fallback matches.

use crate::{build, tags, text, Country, Official, RawData, SearchIndex, KIND_POI};
use anyhow::Result;
use kante_core::{io, BBox, LatLon, Timetable};
use serde::{ser::{Error, SerializeSeq}, Serialize, Serializer};
use std::path::Path;

pub const PLACES_FILE: &str = "search-places.bin";
pub const PLACES_SCHEMA: &str = "search-places-v6";

struct Regions<F>(usize, std::cell::RefCell<F>);

impl<F: FnMut(usize) -> Result<SearchIndex>> Serialize for Regions<F> {
    fn serialize<S: Serializer>(&self, writer: S) -> Result<S::Ok, S::Error> {
        let mut seq = writer.serialize_seq(Some(self.0))?;
        for i in 0..self.0 {
            let ix = (self.1.borrow_mut())(i).map_err(S::Error::custom)?;
            if ix.n_stations != 0 || ix.split { return Err(S::Error::custom("expected a places-only index")); }
            // The configured bounds are for the station grid. The tighter
            // footprint lets local queries skip other states in that country.
            seq.serialize_element(&(&ix, &ix.more, ix.footprint()))?;
        }
        seq.end()
    }
}

/// Write one index per map region.
pub fn save_places(path: &Path, count: usize, make: impl FnMut(usize) -> Result<SearchIndex>) -> Result<()> {
    anyhow::ensure!(count > 0 && count < u16::MAX as usize, "invalid number of search regions");
    io::save(path, PLACES_SCHEMA, &Regions(count, std::cell::RefCell::new(make)))
}

fn places(path: &Path, for_query: bool) -> Result<Vec<SearchIndex>> {
    let rows: Vec<(SearchIndex, tags::More, BBox)> = io::load(&path.with_file_name(PLACES_FILE), PLACES_SCHEMA)?;
    Ok(rows.into_iter().enumerate().map(|(i, (mut part, more, footprint))| {
        if for_query { part.bounds = Some(footprint); }
        part.more = more;
        // 33 low bits encode a local u32 street or house and its kind.
        part.address_base = (i as u64) << 33;
        part
    }).collect())
}

/// A timetable refresh needs only the mapped places cache beside path.
pub fn save_stations(path: &Path, tt: &Timetable) -> Result<()> {
    let parts = places(path, false)?;
    // Group the owners of a region together (for example all Austrian
    // feeds). No feed position or id determines search precedence.
    let mut groups: Vec<(Option<Country>, Vec<u8>)> = Vec::new();
    for (i, feed) in tt.feeds.iter().enumerate() {
        let country = feed.countries.iter().find_map(|c| crate::country::from_code(c));
        let id = u8::try_from(i)?;
        if let Some((_, owners)) = groups.iter_mut().find(|(c, _)| *c == country) { owners.push(id); } else { groups.push((country, vec![id])); }
    }
    if groups.is_empty() {
        // A timetable without feed metadata can still share the
        // vocabulary of a single region split over several map files.
        let country = parts[0].country.filter(|&c| parts.iter().all(|p| p.country == Some(c)));
        groups.push((country, vec![0]));
    }
    let mut stations = groups.into_iter().map(|(country, owners)| {
        let mut ix = build::assemble(tt, &RawData::default(), &Official::default(), &parts, Some(&owners), &mut |line| eprintln!("   {line}"));
        (ix.country, ix.split) = (country, true);
        ix
    });
    let mut ix = stations.next().unwrap();
    ix.parts.extend(stations);
    anyhow::ensure!(parts.len() + ix.parts.len() < u16::MAX as usize, "too many search parts");
    for part in &parts {
        for source in &part.sources {
            if !ix.sources.contains(source) { ix.sources.push(source.clone()); }
        }
        ix.hidden.push(part.cable.iter().copied().filter(|&d| {
            let p = LatLon { lat: part.lat[d as usize], lon: part.lon[d as usize] };
            ix.indexes().any(|stations| stations.near_station(p))
        }).collect());
    }
    if !parts.iter().all(|p| p.sources.iter().any(|s| s == "pictures")) {
        ix.sources.retain(|s| s != "pictures");
    }
    crate::save(path, &ix)
}

pub(crate) struct Region {
    pub country: Option<Country>,
    pub parts: Vec<u16>,
}

impl SearchIndex {
    fn footprint(&self) -> BBox {
        let mut b = BBox::empty();
        let mut add = |p: LatLon| {
            if !p.is_none() && self.bounds.is_none_or(|area| area.contains(&p)) { b.extend(&p); }
        };
        for (lats, lons) in [(&self.lat, &self.lon), (&self.sp_lat, &self.sp_lon), (&self.more.u_lat, &self.more.u_lon)] {
            for (&lat, &lon) in lats.iter().zip(lons.iter()) { add(LatLon { lat, lon }); }
        }
        for (s, &d) in self.street_doc.iter().enumerate() {
            let base = if d != crate::NONE { LatLon { lat: self.lat[d as usize], lon: self.lon[d as usize] } } else { LatLon::NONE };
            for h in self.house_off[s] as usize..self.house_off[s + 1] as usize {
                add(self.house_pos_on(h, base));
            }
        }
        b
    }

    pub(crate) fn attach_places(&mut self, path: &Path) -> Result<()> {
        self.parts = places(path, true)?;
        anyhow::ensure!(self.parts.len() == self.hidden.len(), "search places changed, rebuild stations");
        for (part, hidden) in self.parts.iter_mut().zip(self.hidden.drain(..)) { part.suppressed = hidden; }
        Ok(())
    }

    pub(crate) fn part(&self, i: u16) -> &Self {
        if i == 0 { self } else { &self.parts[i as usize - 1] }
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
        (-1..=1).any(|dy| (-1..=1).any(|dx| self.dgrid.cell(x + dx, y + dy).iter().any(|&d| self.doc_pos(d as usize).dist_m(&p) < crate::official::STOP_SAME_M)))
    }

    pub(crate) fn regions(&self, within: Option<&BBox>) -> Vec<Region> {
        let mut groups: Vec<Region> = Vec::new();
        for (id, ix) in self.indexes().enumerate() {
            // A station can be across a border from its owner. Only
            // the places files have a tight geographic footprint.
            if !ix.split && within.is_some_and(|b| ix.bounds.is_some_and(|a| !a.intersects(b))) { continue; }
            if let Some(g) = groups.iter_mut().find(|g| g.country == ix.country) { g.parts.push(id as u16); } else { groups.push(Region { country: ix.country, parts: vec![id as u16] }); }
        }
        groups
    }
}

impl Region {
    /// Physical map coverage, independent of the timetable owner or
    /// overlapping extract bounding boxes. Use the closest few grid cells.
    pub fn distance(&self, index: &SearchIndex, p: LatLon) -> f32 {
        let mut nearest = f32::INFINITY;
        for &id in &self.parts {
            let ix = index.part(id);
            if ix.split { continue; }
            let (x, y) = ix.dgrid.xy(p);
            for dy in -3..=3 {
                for dx in -4..=4 {
                    for &d in ix.dgrid.cell(x + dx, y + dy) { nearest = nearest.min(p.dist_m(&ix.doc_pos(d as usize))); }
                }
            }
        }
        nearest
    }

    /// Lower bound on the distance in metres from `p` to this region's geographic footprint (`0` if unbounded).
    pub fn bbox_distance(&self, index: &SearchIndex, p: LatLon) -> f32 {
        let mut best = f32::INFINITY;
        let mut any_bounded = false;
        for &id in &self.parts {
            let ix = index.part(id);
            if ix.split { continue; }
            let Some(b) = ix.bounds else { return 0.0; };
            if b.min.lat > b.max.lat || b.min.lon > b.max.lon { continue; }
            any_bounded = true;
            let clamped = LatLon { lat: p.lat.clamp(b.min.lat, b.max.lat), lon: p.lon.clamp(b.min.lon, b.max.lon) };
            best = best.min(p.dist_m(&clamped));
        }
        if any_bounded { best } else { 0.0 }
    }

    /// Mark locality words together so "St. Gallen" and "Weil am Rhein"
    /// supply evidence even when no individual token is a town.
    pub fn place_mask(&self, index: &SearchIndex, toks: &text::Toks, n: usize) -> u8 {
        let (mut mask, mut phrase) = (0, String::new());
        for i in 0..n {
            if self.names_place(index, toks.get(i)) { mask |= 1 << i; }
            phrase.clear();
            phrase.push_str(toks.get(i));
            for j in i + 1..n {
                phrase.push(' ');
                phrase.push_str(toks.get(j));
                if self.parts.iter().any(|&id| index.part(id).has_city(&phrase)) {
                    for k in i..=j { mask |= 1 << k; }
                }
            }
        }
        mask
    }

    fn names_place(&self, index: &SearchIndex, word: &str) -> bool {
        if word.len() < 3 || text::is_minor(word) || text::is_filler(word) || word.ends_with("strasse")
            || matches!(word, "train" | "station" | "stop" | "bus" | "tram" | "gleis" | "bahnhof") {
            return false;
        }
        self.parts.iter().any(|&id| {
            let ix = index.part(id);
            if ix.split { return false; }
            if matches!(word.len(), 4 | 5) && word.bytes().all(|b| b.is_ascii_digit()) {
                return ix.vocab_find(word.as_bytes()).is_some_and(|t| {
                    ix.npost(t, t + 1).iter().any(|&d| {
                        let i = (d & crate::POST_MASK) as usize;
                        ix.kind[i] == KIND_POI && ix.cats.get((ix.cat[i] & 0xfff) as usize).is_some_and(|c| c == "Postcode")
                    })
                });
            }
            ix.has_city(word) || text::aliases(true).iter().any(|(alias, town)| alias == word && ix.has_city(town))
        })
    }
}
