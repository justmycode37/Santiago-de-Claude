//! Pictures from Wikidata, looked up when the index is built (never while it answers): a place's photo (property
//! P18 of its `wikidata` item) when OpenStreetMap has none, and its brand's logo (P154 of `brand:wikidata`).
//!
//! `kante/scripts/wikidata-pictures.py` fetches them into a small cache, `raw/wikidata/pictures.tsv`, one item a
//! line: `qid`, the P18 file, the P154 file (Wikimedia Commons file names, empty when the item has none) and the day
//! it was fetched. Which items it asks for is [`wanted`] (`kante wikidata-wanted`). Without the cache, or for an item
//! it does not have, a place has no picture from Wikidata: the index is built all the same.

use crate::cats;
use crate::osm::RawData;
use crate::PoiInfo;
use rustc_hash::FxHashMap;
use std::path::Path;

/// The cache: item → (its photo's file, its logo's file), either possibly empty.
#[derive(Default)]
pub struct Pictures {
    items: FxHashMap<String, (String, String)>,
}

/// A Commons file name as the cache has it: one that is not plausibly one is left out.
fn file_name(v: &str) -> String {
    let v = v.trim();
    if v.is_empty() || v.len() > 240 || v.contains(|c: char| c.is_control()) {
        return String::new();
    }
    v.to_string()
}

impl Pictures {
    /// The cache at `path`; an empty one when there is none. A line that is not an item is skipped.
    pub fn read(path: &Path) -> anyhow::Result<Pictures> {
        let mut p = Pictures::default();
        let text = match std::fs::read_to_string(path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(p),
            Err(e) => return Err(anyhow::anyhow!("{}: {e}", path.display())),
        };
        for line in text.lines() {
            let mut f = line.split('\t');
            let qid = f.next().unwrap_or("").trim();
            if !cats::is_qid(qid) {
                continue; // the header, a comment
            }
            let photo = file_name(f.next().unwrap_or(""));
            let logo = file_name(f.next().unwrap_or(""));
            p.items.insert(qid.to_string(), (photo, logo));
        }
        Ok(p)
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    /// Was item `qid` fetched (with or without a picture)?
    pub fn has(&self, qid: &str) -> bool {
        self.items.contains_key(qid)
    }

    /// Fill in `image` (when empty) and `logo` from the cache. Whether anything changed.
    fn fill(&self, info: &mut PoiInfo) -> (bool, bool) {
        let (mut photo, mut logo) = (false, false);
        if info.image.is_empty() && !info.wikidata.is_empty() {
            if let Some((f, _)) = self.items.get(&info.wikidata).filter(|(f, _)| !f.is_empty()) {
                info.image = cats::commons_file(f);
                photo = true;
            }
        }
        if !info.brand_wikidata.is_empty() {
            if let Some((_, f)) = self.items.get(&info.brand_wikidata).filter(|(_, f)| !f.is_empty()) {
                info.logo = cats::commons_file(f);
                logo = true;
            }
        }
        (photo, logo)
    }
}

/// Every place's photo and logo from the cache, into its details. (photos, logos) filled.
pub fn apply(raw: &mut RawData, pics: &Pictures) -> (usize, usize) {
    if pics.is_empty() {
        return (0, 0);
    }
    let (mut photos, mut logos) = (0, 0);
    for extra in [false, true] {
        let n = if extra { raw.extra.len() } else { raw.pois.len() };
        for i in 0..n {
            let span = if extra { raw.extra[i].info } else { raw.pois[i].info };
            let Some(mut info) = PoiInfo::decode(raw.s(span)) else { continue };
            let (p, l) = pics.fill(&mut info);
            if !(p || l) {
                continue;
            }
            photos += p as usize;
            logos += l as usize;
            let span = raw.put_verbatim(&info.encode());
            if extra {
                raw.extra[i].info = span;
            } else {
                raw.pois[i].info = span;
            }
        }
    }
    (photos, logos)
}

/// Of the items [`wanted`], how many the cache does not have, and how many there are: with none missing, what the
/// places have not is not on Wikidata either.
pub fn missing(raw: &RawData, pics: &Pictures) -> (usize, usize) {
    let w = wanted(raw);
    (w.iter().filter(|q| !pics.has(q)).count(), w.len())
}

/// The Wikidata items the index would take a picture from: the item of every place without a photo of its own,
/// and every brand's. Sorted, each once.
pub fn wanted(raw: &RawData) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for p in raw.pois.iter().chain(raw.extra.iter()) {
        let Some(info) = PoiInfo::decode(raw.s(p.info)) else { continue };
        if info.image.is_empty() && !info.wikidata.is_empty() {
            out.push(info.wikidata);
        }
        if !info.brand_wikidata.is_empty() {
            out.push(info.brand_wikidata);
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_cache_fills_photos_and_logos() {
        let dir = std::env::temp_dir().join(format!("kante-pictures-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("pictures.tsv");
        std::fs::write(&path, "qid\tp18\tp154\tfetched\nQ1\tZytglogge Bern.jpg\t\t2026-12-01\nQ2\t\tMigros logo.svg\t2026-12-01\nQ4\t\t\t2026-12-01\nnot an item\nQ05\tx.jpg\t\t2026-12-01\n").unwrap();
        let pics = Pictures::read(&path).unwrap();
        // Q4 without a picture (Wikidata has none, or the item is deleted); Q05 is no item's id
        assert_eq!(pics.len(), 3);
        assert!(Pictures::read(&dir.join("none.tsv")).unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);

        let mut raw = RawData::default();
        let ll = kante_core::LatLon::from_deg(46.95, 7.44);
        raw.add_poi("Zytglogge", "", "Attraction", 40, crate::CLASS_POI, "", "", ll, 4);
        raw.add_poi_info(&PoiInfo { wikidata: "Q1".into(), ..PoiInfo::default() }, "");
        raw.add_poi("Migros", "", "Supermarket", 34, crate::CLASS_POI, "", "", ll, 8);
        raw.add_poi_info(&PoiInfo { brand_wikidata: "Q2".into(), wikidata: "Q1".into(), image: "https://x.ch/a.jpg".into(), ..PoiInfo::default() }, "");
        assert_eq!(wanted(&raw), vec!["Q1".to_string(), "Q2".to_string()]);
        assert!(pics.has("Q1") && pics.has("Q2") && !pics.has("Q3"));
        assert_eq!(missing(&raw, &pics), (0, 2));
        raw.add_poi("Bärengraben", "", "Attraction", 40, crate::CLASS_POI, "", "", ll, 12);
        raw.add_poi_info(&PoiInfo { wikidata: "Q3".into(), ..PoiInfo::default() }, "");
        assert_eq!(missing(&raw, &pics), (1, 3));
        // an item fetched without a picture (deleted on Wikidata, or with neither P18 nor P154) is not missing: the
        // place has no picture there either, and the index is complete without it ("pictures", GetMeta's
        // "search-pictures")
        raw.add_poi("Brunnen", "", "Fountain", 40, crate::CLASS_POI, "", "", ll, 16);
        raw.add_poi_info(&PoiInfo { wikidata: "Q4".into(), ..PoiInfo::default() }, "");
        assert_eq!(missing(&raw, &pics), (1, 4));
        assert_eq!(apply(&mut raw, &pics), (1, 1));
        assert!(PoiInfo::decode(raw.s(raw.pois[3].info)).unwrap().image.is_empty());
        let a = PoiInfo::decode(raw.s(raw.pois[0].info)).unwrap();
        assert_eq!(a.image, "https://commons.wikimedia.org/wiki/Special:FilePath/Zytglogge_Bern.jpg?width=400");
        let b = PoiInfo::decode(raw.s(raw.pois[1].info)).unwrap();
        // a photo of its own stays
        assert_eq!((b.image.as_str(), b.logo.as_str()), ("https://x.ch/a.jpg", "https://commons.wikimedia.org/wiki/Special:FilePath/Migros_logo.svg?width=400"));
    }
}
