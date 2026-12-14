//! A region has its own vocabulary and candidate budget. Check each
//! independently so a literal occurrence of a typo or a high posting
//! count elsewhere cannot suppress local spelling and fallback matches.

use crate::{text, Country, SearchIndex, KIND_POI};
use kante_core::{BBox, LatLon};

pub(crate) struct Region {
    pub country: Option<Country>,
    pub parts: Vec<u16>,
}

impl SearchIndex {
    pub(crate) fn regions(&self, within: Option<&BBox>) -> Vec<Region> {
        let mut groups: Vec<Region> = Vec::new();
        for (id, ix) in self.indexes().enumerate() {
            // A station can be across a border from its owner. Only
            // the places files have a tight geographic footprint.
            if !ix.split && within.is_some_and(|b| ix.bounds.is_some_and(|a| !a.intersects(b))) {
                continue;
            }
            if let Some(group) = groups.iter_mut().find(|g| g.country == ix.country) {
                group.parts.push(id as u16);
            } else {
                groups.push(Region {
                    country: ix.country,
                    parts: vec![id as u16],
                });
            }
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
            if ix.split {
                continue;
            }
            let (x, y) = ix.dgrid.xy(p);
            for dy in -3..=3 {
                for dx in -4..=4 {
                    for &d in ix.dgrid.cell(x + dx, y + dy) {
                        nearest = nearest.min(p.dist_m(&ix.doc_pos(d as usize)));
                    }
                }
            }
        }
        nearest
    }

    /// Mark locality words together so "St. Gallen" and "Weil am Rhein"
    /// supply evidence even when no individual token is a town.
    pub fn place_mask(&self, index: &SearchIndex, toks: &text::Toks, n: usize) -> u8 {
        let mut mask = 0;
        let mut phrase = String::new();
        for i in 0..n {
            if self.names_place(index, toks.get(i)) {
                mask |= 1 << i;
            }
            phrase.clear();
            phrase.push_str(toks.get(i));
            for j in i + 1..n {
                phrase.push(' ');
                phrase.push_str(toks.get(j));
                if self
                    .parts
                    .iter()
                    .any(|&id| index.part(id).has_city(&phrase))
                {
                    for k in i..=j {
                        mask |= 1 << k;
                    }
                }
            }
        }
        mask
    }

    fn names_place(&self, index: &SearchIndex, word: &str) -> bool {
        if word.len() < 3
            || text::is_minor(word)
            || text::is_filler(word)
            || word.ends_with("strasse")
            || matches!(
                word,
                "train" | "station" | "stop" | "bus" | "tram" | "gleis" | "bahnhof"
            )
        {
            return false;
        }
        self.parts.iter().any(|&id| {
            let ix = index.part(id);
            if ix.split {
                return false;
            }
            if matches!(word.len(), 4 | 5) && word.bytes().all(|b| b.is_ascii_digit()) {
                return ix.vocab_find(word.as_bytes()).is_some_and(|t| {
                    ix.npost(t, t + 1).iter().any(|&d| {
                        let i = (d & crate::POST_MASK) as usize;
                        ix.kind[i] == KIND_POI
                            && ix
                                .cats
                                .get((ix.cat[i] & 0xfff) as usize)
                                .is_some_and(|c| c == "Postcode")
                    })
                });
            }
            ix.has_city(word)
                || text::aliases(true)
                    .iter()
                    .any(|(alias, town)| alias == word && ix.has_city(town))
        })
    }
}
