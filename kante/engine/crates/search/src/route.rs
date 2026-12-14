//! A mapped directory of the regional vocabularies. Look up a word once,
//! then open posting lists only in the parts likely to contain the query.
//! The station index is always searched. A box still means all parts in it.
use crate::{text, Arr, SearchIndex};
use anyhow::{ensure, Result};
use kante_core::{BBox, LatLon};
use serde::{Deserialize, Serialize};

#[derive(Default, Clone, Serialize, Deserialize)]
pub(crate) struct Directory {
    // High 32 bits: word fingerprint. Low 32: part membership. Collisions
    // can add candidates, never remove an occurrence of the word.
    entries: Arr<u64>,
    // High 16 fingerprint bits to a short, contiguous slice of entries.
    offsets: Arr<u32>,
    cities: Arr<u64>,
    swiss: u32,
    stations: u32,
}

const PREFIX: usize = 6;
const MAX_PARTS: usize = 32;
const MAX_LOOKUPS: usize = 3;

fn key(word: &[u8], prefix: bool) -> u64 {
    let mut h = if prefix { 0x84222325u32 } else { 0x811c9dc5 };
    for &b in word {
        h = (h ^ b as u32).wrapping_mul(0x01000193);
    }
    (h as u64) << 32
}

// Pack equal fingerprints into one membership mask.
fn merged(mut entries: Vec<u64>) -> Arr<u64> {
    entries.sort_unstable();
    entries.dedup_by(|later, earlier| {
        if *later >> 32 == *earlier >> 32 {
            *earlier |= *later;
            true
        } else {
            false
        }
    });
    entries.into()
}

impl Directory {
    pub fn split_stations(&self) -> bool {
        self.stations != 0
    }

    pub fn bytes(&self) -> usize {
        (self.entries.len() + self.cities.len()) * 8 + self.offsets.len() * 4
    }

    pub fn build(parts: &[SearchIndex], other: Option<&SearchIndex>) -> Result<Self> {
        let count = parts.len() + usize::from(other.is_some());
        if count < 2 {
            return Ok(Self::default());
        }
        ensure!(
            count <= MAX_PARTS,
            "too many search parts for the region directory"
        );
        let mut entries = Vec::new();
        let mut cities = Vec::new();
        let mut swiss = 0;
        let mut stations = 0;
        for (i, part) in parts.iter().chain(other).enumerate() {
            if part.split {
                stations |= 1 << i;
            } else if part.country == Some(crate::Country::Switzerland) {
                swiss |= 1 << i;
            }
            let mask = 1u64 << i;
            // Localities are postcode + unit separator + town. Index only
            // these postcodes here. A four-digit year or route number
            // elsewhere in the vocabulary must not steal an Austrian query.
            // The Swiss extract extends over the border. A German
            // locality in its fringe is not a Swiss town completion.
            let home = part.country == Some(crate::Country::Switzerland);
            let add_prefixes = |cities: &mut Vec<u64>, town: &[u8]| {
                for n in 4..=PREFIX.min(town.len()) {
                    cities.push(key(&town[..n], true) | mask);
                }
            };
            for j in 0..part.locs.len() {
                let Some((pc, city)) = part.locs.str(j).split_once('\x1f') else {
                    continue;
                };
                let valid = match part.country {
                    Some(crate::Country::Germany) => pc.len() == 5,
                    _ => pc.len() == 4,
                };
                if valid {
                    cities.push(key(pc.as_bytes(), false) | mask);
                    if home {
                        let mut tokens = text::Toks::default();
                        text::tokenize_into(city, &mut tokens);
                        if tokens.len() == 1 {
                            add_prefixes(&mut cities, tokens.get(0).as_bytes());
                        }
                    }
                }
            }
            for city in part.city_keys.iter() {
                let mut tokens = text::Toks::default();
                text::tokenize_into(city, &mut tokens);
                if tokens.len() == 1 && !tokens.get(0).bytes().all(|b| b.is_ascii_digit()) {
                    let town = tokens.get(0).as_bytes();
                    cities.push(key(town, false) | mask);
                    if !home {
                        add_prefixes(&mut cities, town);
                    }
                }
            }
            for j in 0..part.vocab.len() {
                let word = part.vocab.get(j);
                entries.push(key(word, false) | mask);
                // The vocabulary is sorted. A prefix only needs inserting
                // when this is its first occurrence in the part.
                let prev = if j == 0 {
                    &[][..]
                } else {
                    part.vocab.get(j - 1)
                };
                for n in (1..=PREFIX.min(word.len())).rev() {
                    if prev.starts_with(&word[..n]) {
                        break;
                    }
                    entries.push(key(&word[..n], true) | mask);
                }
            }
        }
        let entries = merged(entries);
        let mut offsets = vec![0u32; (1 << 16) + 1];
        ensure!(
            entries.len() <= u32::MAX as usize,
            "word directory too large"
        );
        for &entry in entries.iter() {
            offsets[(entry >> 48) as usize + 1] += 1;
        }
        for i in 1..offsets.len() {
            offsets[i] += offsets[i - 1];
        }
        Ok(Self {
            entries,
            offsets: offsets.into(),
            cities: merged(cities),
            swiss,
            stations,
        })
    }

    fn lookup(&self, word: &[u8], prefix: bool) -> u32 {
        let k = key(word, prefix);
        let i = (k >> 48) as usize;
        let lo = self.offsets[i] as usize;
        let hi = self.offsets[i + 1] as usize;
        Self::mask(&self.entries[lo..hi], k)
    }

    fn mask(entries: &[u64], k: u64) -> u32 {
        let i = entries.partition_point(|&v| v < k);
        entries
            .get(i)
            .filter(|v| **v >> 32 == k >> 32)
            .map_or(0, |&v| v as u32)
    }
}

impl SearchIndex {
    /// The default map for an ambiguous query, if the centre is on it.
    pub(crate) fn local_map(&self, near: Option<LatLon>) -> Option<u16> {
        let swiss = self.directory.swiss;
        if swiss == 0 {
            return None;
        }
        let i = swiss.trailing_zeros() as usize;
        near.is_none_or(|p| self.parts[i].bounds.is_some_and(|b| b.contains(&p)))
            .then_some(i as u16 + 1)
    }

    pub(crate) fn selected(
        &self,
        toks: &text::Toks,
        n: usize,
        near: Option<LatLon>,
        within: Option<&BBox>,
        country: Option<crate::Country>,
    ) -> Vec<u16> {
        let mut selected = vec![0];
        if within.is_some() || self.directory.entries.is_empty() {
            for (i, p) in self.parts.iter().enumerate() {
                if within.is_none_or(|b| p.bounds.is_none_or(|a| a.intersects(b))) {
                    selected.push((i + 1) as u16);
                }
            }
            return selected;
        }
        let all = u32::MAX >> (MAX_PARTS - self.parts.len());
        let mut candidates = all;
        let mut best = all;
        let mut postcodes = 0;
        let mut rail = false;
        let mut towns = 0;
        let mut town_prefix = 0;
        let mut house = false;
        let mut exact = all;
        for (i, word) in toks.iter().take(n).enumerate() {
            rail |= matches!(
                word,
                "hbf"
                    | "hauptbahnhof"
                    | "zob"
                    | "busbahnhof"
                    | "pbf"
                    | "personenbahnhof"
                    | "airport"
                    | "flughafen"
                    | "bahnhof"
                    | "bf"
                    | "bhf"
                    | "munich"
                    | "cologne"
                    | "vienna"
            );
            let b = word.as_bytes();
            let number = b.iter().all(u8::is_ascii_digit);
            if number && (4..=5).contains(&b.len()) {
                postcodes |= Directory::mask(&self.directory.cities, key(b, false));
                continue;
            }
            if text::is_house_number(word) {
                house = true;
                continue;
            }
            if text::is_filler(word) {
                continue;
            }
            if b.len() >= 4 && !word.ends_with("strasse") {
                towns |= Directory::mask(&self.directory.cities, key(b, false));
                if n == 1 {
                    town_prefix = Directory::mask(&self.directory.cities, key(&b[..b.len().min(PREFIX)], true));
                }
            }
            let mut mask = self.directory.lookup(b, false);
            exact &= mask;
            // The last word is always a prefix in the posting lists.
            // An unrelated exact word in another region must not disable it.
            if mask == 0 || i + 1 == n {
                mask |= self.directory.lookup(&b[..b.len().min(PREFIX)], true);
            }
            if mask == 0 {
                continue;
            }
            candidates &= mask;
            if mask.count_ones() < best.count_ones() {
                best = mask;
            }
        }
        if candidates == 0 {
            candidates = best;
        }
        if postcodes != 0 {
            candidates = if candidates & postcodes != 0 {
                candidates & postcodes
            } else {
                postcodes
            };
        }
        let station_mask = self.directory.stations;
        let swiss = self.directory.swiss;
        // A town is a stronger location hint than the same word occurring
        // in a restaurant name. Keep a matching station in either case.
        if towns != 0 && postcodes == 0 {
            let local = towns & candidates;
            if local != 0 && !house {
                candidates = local | (station_mask & candidates);
            } else {
                // A typo elsewhere can leave a rarer word in the wrong part.
                candidates = towns | (candidates & station_mask);
            }
        }
        if let Some(c) = country {
            let mut mask = 0;
            for (i, part) in self.parts.iter().enumerate() {
                if part.country == Some(c)
                    || (c == crate::Country::Liechtenstein && swiss & (1 << i) != 0)
                {
                    mask |= 1 << i;
                }
            }
            if mask != 0 {
                candidates = if candidates & mask != 0 {
                    candidates & mask
                } else {
                    mask
                };
            }
        }
        // A named town is an explicit location. A street word can also
        // name a different town (Am Berg, Unter den Linden). Let the
        // street documents verify the combination in every matching
        // region, before any locality is discarded by the default or cap.
        let named_address = house && towns != 0 && n >= 3;
        // The map centre breaks ties on common terms. A specific term or
        // postcode pointing abroad always wins over this default.
        let local = self.local_map(near).is_some();
        // Keep station completions for a town across the border even
        // when the local map also contains its name (e.g. as a road).
        let foreign_town = towns == 0 && town_prefix != 0 && town_prefix & swiss == 0;
        if swiss != 0 && !rail && country.is_none() && !named_address {
            if postcodes != 0 {
                if local && postcodes & swiss != 0 && !house && (towns == 0 || towns & swiss != 0) {
                    candidates = swiss;
                }
            } else if (towns == swiss && n >= 2)
                || (local && (towns & swiss != 0 || (exact & swiss != 0 && towns & exact == 0 && n > 1))) {
                candidates = swiss;
            } else if local && towns != 0 && exact & swiss != 0 && n > 1 {
                // A foreign town can also spell a local name. Keep both
                // readings for full matches before dropping any words.
                candidates |= swiss;
            } else if local && towns == 0 && !foreign_town {
                // No named location. Prefer local completions of a
                // common prefix. On a miss include the local vocabulary
                // in typo correction even if another region has a hit.
                if candidates & swiss != 0 {
                    candidates = swiss;
                } else {
                    candidates |= swiss;
                }
            }
        }
        // A uniquely local town with a rail qualifier should not
        // acquire distant stops on a partial match of the town.
        let local_station = local && towns == swiss && n >= 2 && country.is_none() && postcodes == 0;
        if station_mask != 0 && !local_station
            && (rail || (postcodes == 0 && (candidates & !swiss != 0 || swiss == 0)))
        {
            selected.push(1 + station_mask.trailing_zeros() as u16);
        }
        candidates &= !station_mask;
        // Prefer the nearest occupied footprint on ambiguous names. Without
        // a hint the configured region order is the tie break.
        if let Some(p) = near {
            let mut mask = candidates;
            let mut closest = (f32::INFINITY, 0);
            while mask != 0 {
                let i = mask.trailing_zeros() as usize;
                mask &= mask - 1;
                if let Some(b) = self.parts[i].bounds {
                    if b.min.lat > b.max.lat || b.min.lon > b.max.lon {
                        continue;
                    }
                    let q = LatLon {
                        lat: p.lat.clamp(b.min.lat, b.max.lat),
                        lon: p.lon.clamp(b.min.lon, b.max.lon),
                    };
                    let d = p.dist_m(&q);
                    if d < closest.0 {
                        closest = (d, i);
                    }
                    if d == 0.0 {
                        break;
                    }
                }
            }
            if closest.0.is_finite() {
                selected.push((closest.1 + 1) as u16);
                candidates &= !(1 << closest.1);
            }
        }
        while candidates != 0 && (named_address || selected.len() <= MAX_LOOKUPS) {
            selected.push(1 + candidates.trailing_zeros() as u16);
            candidates &= candidates - 1;
        }
        selected
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_prefixes_and_foreign_border_towns_survive_regional_routing() {
        let mut ch = SearchIndex::default();
        ch.country = Some(crate::Country::Switzerland);
        ch.locs.push(b"8001\x1fSeedorf");
        ch.locs.push(b"79798\x1fGrenzort");
        ch.vocab.push(b"grenzorter");
        ch.vocab.push(b"seedorf");
        ch.vocab.push(b"spielplatz");
        let mut de = SearchIndex::default();
        de.country = Some(crate::Country::Germany);
        de.city_keys = ["grenzort", "seedorf"].into_iter().map(String::from).collect();
        de.vocab.push(b"grenzort");
        de.vocab.push(b"seedorf");
        de.vocab.push(b"spielpl");
        let mut ix = SearchIndex::default();
        ix.parts = vec![ch, de];
        ix.directory = Directory::build(&ix.parts, None).unwrap();
        let selected = |s| {
            let mut t = text::Toks::default();
            text::tokenize_query(s, &mut t);
            ix.selected(&t, t.len(), None, None, None)
        };
        assert_eq!(selected("spielpl"), [0, 1]);
        assert_eq!(selected("seedo"), [0, 1]);
        assert!(selected("grenzo").contains(&2));
    }

    #[test]
    fn rare_word_and_postcode_reach_the_last_part_but_common_queries_are_bounded() {
        let mut ix = SearchIndex::default();
        for i in 0..MAX_PARTS {
            let mut p = SearchIndex::default();
            // Every map contains both numbers as words, only the last
            // two have actual postal localities with those numbers.
            p.vocab.push(b"1100");
            p.vocab.push(b"28195");
            p.vocab.push(b"bahnhofstrasse");
            if i + 1 == MAX_PARTS {
                p.country = Some(crate::Country::Germany);
                p.locs.push(b"28195\x1fbremen");
                p.vocab.push(b"bremen");
            } else if i + 2 == MAX_PARTS {
                p.country = Some(crate::Country::Austria);
                p.locs.push(b"1100\x1fwien");
            }
            ix.parts.push(p);
        }
        ix.directory = Directory::build(&ix.parts, None).unwrap();
        let selected = |s| {
            let mut t = text::Toks::default();
            text::tokenize_query(s, &mut t);
            ix.selected(&t, t.len(), None, None, None)
        };
        assert_eq!(selected("Bahnhofstrasse").len(), MAX_LOOKUPS + 1);
        assert_eq!(selected("Bahnhofstr. 12 28195"), [0, MAX_PARTS as u16]);
        assert_eq!(selected("Bahnhofstr. 12 1100"), [0, MAX_PARTS as u16 - 1]);
        assert_eq!(selected("Bahnhofstr. 12 Brem"), [0, MAX_PARTS as u16]);
    }
}
