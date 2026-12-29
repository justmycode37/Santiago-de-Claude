//! Downloadable subsets of the national text index. Preserve document order,
//! word flags and original address IDs so the regular matcher can rank hits.
use super::*;
use anyhow::{ensure, Context, Result};
use std::collections::{BTreeMap, BTreeSet};

use kante_core::flat::{Arr, Strs};
use serde::{Deserializer, Serializer};

pub struct Catalog {
    feed: String,
    keys_str: Strs,
    keys_val: Arr<u32>,
    categories: Strs,
    split: Strs,
    modes: Arr<u16>,
}

impl Serialize for Catalog {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        use serde::ser::{SerializeMap, SerializeSeq, SerializeStruct};
        struct Keys<'a>(&'a Strs, &'a Arr<u32>);
        impl Serialize for Keys<'_> {
            fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
                let mut m = s.serialize_map(Some(self.0.len()))?;
                for (k, &v) in self.0.iter().zip(self.1.iter()) {
                    m.serialize_entry(k, &v)?;
                }
                m.end()
            }
        }
        struct Words<'a>(&'a Strs);
        impl Serialize for Words<'_> {
            fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
                let mut seq = s.serialize_seq(Some(self.0.len()))?;
                for w in self.0.iter() {
                    seq.serialize_element(w)?;
                }
                seq.end()
            }
        }
        let mut st = s.serialize_struct("Catalog", 5)?;
        st.serialize_field("feed", &self.feed)?;
        st.serialize_field("keys", &Keys(&self.keys_str, &self.keys_val))?;
        st.serialize_field("categories", &Words(&self.categories))?;
        st.serialize_field("split", &Words(&self.split))?;
        st.serialize_field("modes", self.modes.as_slice())?;
        st.end()
    }
}

impl<'de> Deserialize<'de> for Catalog {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        #[derive(Deserialize)]
        struct Wire {
            feed: String,
            keys: BTreeMap<String, u32>,
            categories: Vec<String>,
            split: BTreeSet<String>,
            modes: Vec<u16>,
        }
        let w = Wire::deserialize(d)?;
        let (mut keys_str, mut keys_val) = (Strs::new(), Vec::with_capacity(w.keys.len()));
        for (k, v) in w.keys {
            keys_str.push(k);
            keys_val.push(v);
        }
        Ok(Catalog {
            feed: w.feed,
            keys_str,
            keys_val: keys_val.into(),
            categories: w.categories.into(),
            split: w.split.iter().collect(),
            modes: w.modes.into(),
        })
    }
}

#[derive(Serialize, Deserialize)]
pub struct Shard {
    feed: String,
    key: u32,
    words: Vec<(u32, String)>,
    numbers: Vec<(u32, String, String)>,
    locations: Vec<(u16, String)>,
    docs: Vec<Doc>,
}

#[derive(Serialize, Deserialize)]
struct Doc {
    rank: u32,
    pos: LatLon,
    label: String,
    locality: u16,
    stat: u8,
    cat: u16,
    tokens: Vec<u32>,
    target: Target,
}

#[derive(Serialize, Deserialize)]
enum Target {
    Station(u32, String),
    // Code, prominence, kind of place, what is known about it (as `PoiInfo::encode` writes it).
    Poi(u64, u8, String, String),
    // National street index, first national house index, then house number,
    // locality and exact position relative to the street.
    Street(u32, u32, Vec<(u32, u16, i32, i32)>),
}

fn prefix(word: &str, len: usize) -> String {
    word.chars().take(len).collect()
}

impl Catalog {
    pub fn from_mapped(
        feed: String,
        keys_str: Strs,
        keys_val: Arr<u32>,
        categories: Strs,
        split: Strs,
        modes: Arr<u16>,
    ) -> Catalog {
        Catalog { feed, keys_str, keys_val, categories, split, modes }
    }
    pub fn to_mapped(&self) -> (&str, &Strs, &Arr<u32>, &Strs, &Strs, &Arr<u16>) {
        (&self.feed, &self.keys_str, &self.keys_val, &self.categories, &self.split, &self.modes)
    }
    pub fn feed(&self) -> &str {
        &self.feed
    }
    pub fn modes(&self, station: u32) -> u16 {
        self.modes[station as usize]
    }
    fn has_split(&self, word: &str) -> bool {
        let (mut lo, mut hi) = (0, self.split.len());
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            match self.split.get(mid).unwrap_or("").cmp(word) {
                std::cmp::Ordering::Less => lo = mid + 1,
                std::cmp::Ordering::Greater => hi = mid,
                std::cmp::Ordering::Equal => return true,
            }
        }
        false
    }
    fn key_of(&self, word: &str) -> Option<u32> {
        let (mut lo, mut hi) = (0, self.keys_str.len().min(self.keys_val.len()));
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            match self.keys_str.get(mid).unwrap_or("").cmp(word) {
                std::cmp::Ordering::Less => lo = mid + 1,
                std::cmp::Ordering::Greater => hi = mid,
                std::cmp::Ordering::Equal => return Some(self.keys_val[mid]),
            }
        }
        None
    }

    pub fn keys(&self, query: &str) -> Vec<u32> {
        let mut toks = text::Toks::default();
        text::tokenize_query(query, &mut toks);
        let mut keys = BTreeSet::new();
        let mut add = |word: &str| {
            let mut name = prefix(word, 3);
            if self.has_split(&name) {
                name = prefix(word, 5);
            }
            for key in [name, format!("#{}", prefix(word, KEYWORD_MIN_PREFIX))] {
                if let Some(id) = self.key_of(&key) {
                    keys.insert(id);
                }
            }
        };
        for (i, t) in toks.iter().take(MAX_Q).enumerate() {
            if toks.len() > 1 && (text::is_minor(t) || (text::is_house_number(t) && t.len() < 4)) {
                continue;
            }
            add(t);
            for (src, dst) in text::ALIASES.split(',').filter_map(|s| s.split_once('=')) {
                if t == src || (i + 1 == toks.len() && t.len() >= 3 && src.starts_with(t)) {
                    add(dst);
                }
            }
        }
        keys.into_iter().collect()
    }
}

#[cfg(not(target_arch = "wasm32"))]
impl SearchIndex {
    pub fn shards(&self, tt: &Timetable, mut write: impl FnMut(u32, &Shard) -> Result<()>) -> Result<Catalog> {
        ensure!(
            tt.stations.len() == self.st_ids.len()
                && tt.stations.iter().zip(&self.st_ids).all(|(a, b)| a.gtfs_id == *b),
            "station IDs differ"
        );
        let mut counts = FxHashMap::<String, usize>::default();
        for i in 0..self.vocab.len() {
            *counts.entry(prefix(self.vocab.str(i), 3)).or_default() +=
                self.npost_off[i + 1] as usize - self.npost_off[i] as usize;
        }
        let split: BTreeSet<_> = counts.into_iter().filter(|(_, n)| *n > 1500).map(|(k, _)| k).collect();
        let mut groups = BTreeMap::<String, Vec<u32>>::new();
        for d in 0..self.doc_count() {
            for &e in self.words_of(d) {
                let cls = e >> CLS_SHIFT;
                if cls == CLS_LOC {
                    continue;
                }
                let word = self.vocab.str((e & ID_MASK) as usize);
                let keyword = cls == CLS_ALT && e & MINOR != 0;
                // For short typeahead keep the most prominent candidates. A
                // completed word and all longer prefixes get the full list.
                let len = if split.contains(&prefix(word, 3)) { 5 } else { 3 };
                if !keyword {
                    for n in 1..len {
                        let short: String = word.chars().take(n).collect();
                        if short == word {
                            break;
                        }
                        let ids = groups.entry(short).or_default();
                        if ids.len() < 80 && ids.last() != Some(&(d as u32)) {
                            ids.push(d as u32);
                        }
                    }
                }
                let key = if keyword { format!("#{}", prefix(word, KEYWORD_MIN_PREFIX)) } else { prefix(word, len) };
                let ids = groups.entry(key).or_default();
                if cls == CLS_NAME && e & MINOR != 0 && ids.len() >= 80 {
                    continue;
                }
                if ids.last() != Some(&(d as u32)) {
                    ids.push(d as u32);
                }
            }
        }
        let mut catalog = Catalog {
            feed: self.feed_version.clone(),
            keys_str: Strs::new(),
            keys_val: Arr::new(),
            categories: self.cats.iter().collect(),
            split: split.iter().collect(),
            modes: tt.stations.iter().map(|s| s.modes).collect(),
        };
        let mut ids = BTreeSet::new();
        let mut key = 0;
        for (word, group) in groups {
            if !ids.is_empty() && ids.len() + group.len() > 800 {
                write(key, &self.shard(key, &ids))?;
                key += 1;
                ids.clear();
            }
            catalog.keys_str.push(word);
            catalog.keys_val.push(key);
            ids.extend(group);
        }
        if !ids.is_empty() {
            write(key, &self.shard(key, &ids))?;
        }
        Ok(catalog)
    }

    fn words_of(&self, d: usize) -> &[u32] {
        &self.fwd[self.fwd_off[d] as usize..self.fwd_off[d + 1] as usize]
    }

    fn shard(&self, key: u32, ids: &BTreeSet<u32>) -> Shard {
        let (mut words, mut numbers, mut locations) = (BTreeSet::new(), BTreeSet::new(), BTreeSet::new());
        let docs = ids
            .iter()
            .map(|&rank| {
                let d = rank as usize;
                let pos = self.doc_pos(d);
                let ext = self.ext[d] as usize;
                let tokens = self
                    .words_of(d)
                    .iter()
                    .map(|&e| {
                        words.insert(e & ID_MASK);
                        // Move the class bits low for varint encoding.
                        e.rotate_left(3)
                    })
                    .collect();
                locations.insert(self.loc[d]);
                let target = match self.kind[d] {
                    KIND_STATION => Target::Station(ext as u32, self.st_ids[ext].clone()),
                    KIND_POI => Target::Poi(
                        self.poi_code[ext],
                        self.more.prom.get(ext).copied().unwrap_or(0),
                        self.more.tag.get(ext).map(|&i| self.tag_name(i).to_owned()).unwrap_or_default(),
                        self.poi_info_at(ext).map(|i| i.encode()).unwrap_or_default(),
                    ),
                    _ => {
                        let start = self.house_off[ext];
                        let houses = (start..self.house_off[ext + 1])
                            .map(|h| {
                                let i = h as usize;
                                let p = self.house_pos_on(i, pos);
                                locations.insert(self.h_loc[i]);
                                numbers.insert(self.h_hn[i]);
                                (self.h_hn[i], self.h_loc[i], p.lat - pos.lat, p.lon - pos.lon)
                            })
                            .collect();
                        Target::Street(ext as u32, start, houses)
                    }
                };
                Doc {
                    rank,
                    pos,
                    label: self.strs.str(d).into(),
                    locality: self.loc[d],
                    stat: self.stat[d],
                    cat: self.cat[d],
                    tokens,
                    target,
                }
            })
            .collect();
        locations.remove(&LOC_NONE);
        Shard {
            feed: self.feed_version.clone(),
            key,
            docs,
            words: words.into_iter().map(|i| (i, self.vocab.str(i as usize).into())).collect(),
            numbers: numbers
                .into_iter()
                .map(|i| (i, self.hn_raw.str(i as usize).into(), self.hn_key.str(i as usize).into()))
                .collect(),
            locations: locations.into_iter().map(|i| (i, self.locs.str(i as usize).into())).collect(),
        }
    }
}

pub struct LocalIndex {
    index: SearchIndex,
    stations: Vec<u32>,
    streets: Vec<u32>,
    houses: Vec<u32>,
}

impl Catalog {
    /// Merge overlapping prefix groups before scoring. Searching each in
    /// isolation would mix strong matches with relaxed matches from other groups.
    pub fn assemble(&self, parts: Vec<(u32, Shard)>) -> Result<LocalIndex> {
        let (mut vocab, mut numbers, mut locs) = (BTreeMap::new(), BTreeMap::new(), BTreeMap::new());
        let mut docs = Vec::new();
        for (key, part) in parts {
            ensure!(part.key == key && part.feed == self.feed, "wrong search file or timetable");
            vocab.extend(part.words);
            numbers.extend(part.numbers.into_iter().map(|(n, raw, k)| (n, (raw, k))));
            locs.extend(part.locations);
            docs.extend(part.docs);
        }
        docs.sort_unstable_by_key(|d| d.rank);
        docs.dedup_by_key(|d| d.rank);
        let mut ix = SearchIndex { cats: self.categories.to_vec(), ..Default::default() };
        let mut words = FxHashMap::default();
        for (id, word) in vocab {
            words.insert(id, ix.vocab.len() as u32);
            ix.vocab.push(word.as_bytes());
        }
        let mut hns = FxHashMap::default();
        for (id, (raw, key)) in numbers {
            hns.insert(id, ix.hn_raw.len() as u32);
            ix.hn_int.push(text::leading_int(&key));
            ix.hn_raw.push(raw.as_bytes());
            ix.hn_key.push(key.as_bytes());
        }
        let mut locations = FxHashMap::default();
        locations.insert(LOC_NONE, LOC_NONE);
        for (id, loc) in locs {
            locations.insert(id, ix.locs.len() as u16);
            ix.locs.push(loc.as_bytes());
        }
        let mut tags = FxHashMap::default();
        ix.more.present = true;
        let mut infos = PoiInfoInterner::new(&ix.poi_logos);
        ix.house_off.push(0);
        let (mut fwd, mut offsets, mut name_counts) = (vec![], vec![0], vec![]);
        let (mut stations, mut streets, mut houses) = (vec![], vec![], vec![]);
        for doc in docs {
            let d = ix.kind.len() as u32;
            let (kind, ext) = match doc.target {
                Target::Station(st, id) => {
                    stations.push(st);
                    ix.st_ids.push(id);
                    (KIND_STATION, stations.len() as u32 - 1)
                }
                Target::Poi(code, prom, tag, info) => {
                    ix.poi_code.push(code);
                    ix.more.prom.push(prom);
                    ix.more.tag.push(*tags.entry(tag.clone()).or_insert_with(|| {
                        ix.more.tag_names.push(tag);
                        ix.more.tag_names.len() as u16 - 1
                    }));
                    ix.poi_info_id.push(infos.intern(&info, &mut ix.poi_logos));
                    (KIND_POI, ix.poi_code.len() as u32 - 1)
                }
                Target::Street(street, start, entries) => {
                    streets.push(street);
                    ix.street_doc.push(d);
                    for (i, (hn, loc, lat, lon)) in entries.into_iter().enumerate() {
                        if lat > i16::MIN as i32 && i16::try_from(lat).is_ok() && i16::try_from(lon).is_ok() {
                            ix.h_dpos.push([lat as i16, lon as i16]);
                        } else {
                            ix.h_ov_idx.push(ix.h_hn.len() as u32);
                            ix.h_ov_pos.push(LatLon { lat: doc.pos.lat + lat, lon: doc.pos.lon + lon });
                            ix.h_dpos.push([HOUSE_POS_OUTLIER, 0]);
                        }
                        ix.h_hn.push(*hns.get(&hn).context("unknown house number")?);
                        ix.h_loc.push(*locations.get(&loc).context("unknown house locality")?);
                        houses.push(start + i as u32);
                    }
                    ix.house_off.push(ix.h_hn.len() as u32);
                    (KIND_STREET, streets.len() as u32 - 1)
                }
            };
            let loc = *locations.get(&doc.locality).context("unknown locality")?;
            push_row!(ix.kind => kind, ix.ext => ext, ix.lat => doc.pos.lat, ix.lon => doc.pos.lon,
                ix.cat => doc.cat, ix.stat => doc.stat, ix.loc => loc);
            ix.strs.push(doc.label.as_bytes());
            let mut n = 0;
            for v in doc.tokens {
                let e = v.rotate_right(3);
                n += u8::from(e >> CLS_SHIFT == CLS_NAME);
                fwd.push((e & !ID_MASK) | *words.get(&(e & ID_MASK)).context("unknown word")?);
            }
            offsets.push(fwd.len() as u32);
            name_counts.push(n);
        }
        ix.poi_info = infos.infos;
        build::index_words(&mut ix, fwd, offsets, &name_counts);
        Ok(LocalIndex { index: ix, stations, streets, houses })
    }
}

impl LocalIndex {
    pub fn search(&self, query: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        let mut hits = self.index.search_within(query, near, within, limit.min(30));
        for h in &mut hits {
            if let Some(s) = h.station {
                h.station = Some(self.stations[s as usize]);
            }
            if let Some(n) = h.id.strip_prefix("addr:").and_then(|v| v.parse::<usize>().ok()) {
                let id = if n & 1 == 0 { self.houses[n / 2] * 2 } else { self.streets[n / 2] * 2 + 1 };
                h.id = format!("addr:{id}");
            }
        }
        hits
    }
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;

    #[test]
    fn overlapping_files_preserve_address_ids_and_positions() -> Result<()> {
        let tt = Timetable::default();
        let mut raw = RawData::default();
        for (street, lon) in [("Aarstrasse", 7.44), ("Langgasse", 7.45), ("Zollweg", 7.46)] {
            for (number, lat) in [("1", 46.948), ("7a", 46.959)] {
                raw.add_addr(street, number, "3011", "Bern", LatLon::from_deg(lat, lon));
            }
        }
        let ix = build_from_raw(&tt, &raw);
        let catalog = ix.shards(&tt, |_, _| Ok(()))?;
        let query = "Langgasse 7a Bern";
        let keys = catalog.keys(query);
        assert!(!keys.is_empty());
        let ids =
            (0..ix.doc_count() as u32).filter(|&d| ix.doc_name(d as usize) == "Langgasse").collect::<BTreeSet<_>>();
        assert_eq!(ids.len(), 1);
        let part = |key| ix.shard(key, &ids);
        assert!(catalog.assemble(vec![(1, part(0))]).is_err());
        let local = catalog.assemble(vec![(0, part(0)), (1, part(1))])?;
        assert_eq!(local.index.doc_count(), 1);
        for q in ["Langgasse", query] {
            let expected = &ix.search(q, None, 1)[0];
            let hit = &local.search(q, None, None, 1)[0];
            assert_eq!((&hit.id, hit.pos), (&expected.id, expected.pos));
        }
        assert!(catalog.assemble(vec![])?.search("unknown", None, None, 10).is_empty());
        Ok(())
    }
}
