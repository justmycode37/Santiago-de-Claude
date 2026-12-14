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

impl Directory {
    pub fn build(parts: &[SearchIndex]) -> Result<Self> {
        if parts.len() < 2 {
            return Ok(Self::default());
        }
        ensure!(
            parts.len() <= MAX_PARTS,
            "too many search parts for the region directory"
        );
        let mut entries = Vec::new();
        for (i, part) in parts.iter().enumerate() {
            let mask = 1u64 << i;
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
        entries.sort_unstable();
        entries.dedup_by(|later, earlier| {
            if *later >> 32 == *earlier >> 32 {
                *earlier |= *later;
                true
            } else {
                false
            }
        });
        Ok(Self {
            entries: entries.into(),
        })
    }

    fn lookup(&self, word: &[u8], prefix: bool) -> u32 {
        let k = key(word, prefix);
        let i = self.entries.partition_point(|&v| v < k);
        self.entries
            .get(i)
            .filter(|v| **v >> 32 == k >> 32)
            .map_or(0, |&v| v as u32)
    }
}

impl SearchIndex {
    pub(crate) fn selected(
        &self,
        toks: &text::Toks,
        n: usize,
        near: Option<LatLon>,
        within: Option<&BBox>,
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
        for word in toks.iter().take(n) {
            let b = word.as_bytes();
            let number = b.iter().all(u8::is_ascii_digit);
            if number && (4..=5).contains(&b.len()) {
                postcodes |= self.directory.lookup(b, false);
                continue;
            }
            if text::is_house_number(word) || text::is_filler(word) {
                continue;
            }
            let mut mask = self.directory.lookup(b, false);
            if mask == 0 {
                mask = self.directory.lookup(&b[..b.len().min(PREFIX)], true);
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
        while candidates != 0 && selected.len() <= MAX_LOOKUPS {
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
    fn rare_word_and_postcode_reach_the_last_part_but_common_queries_are_bounded() {
        let mut ix = SearchIndex::default();
        for i in 0..MAX_PARTS {
            let mut p = SearchIndex::default();
            p.vocab.push(b"bahnhofstrasse");
            if i + 1 == MAX_PARTS {
                p.vocab.push(b"28195");
                p.vocab.push(b"bremen");
            }
            ix.parts.push(p);
        }
        ix.directory = Directory::build(&ix.parts).unwrap();
        let selected = |s| {
            let mut t = text::Toks::default();
            text::tokenize_query(s, &mut t);
            ix.selected(&t, t.len(), None, None)
        };
        assert_eq!(selected("Bahnhofstrasse").len(), MAX_LOOKUPS + 1);
        assert_eq!(selected("Bahnhofstr. 12 28195"), [0, MAX_PARTS as u16]);
        assert_eq!(selected("Bahnhofstr. 12 Brem"), [0, MAX_PARTS as u16]);
    }
}
