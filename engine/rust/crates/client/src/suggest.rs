//! Exact typeahead answers for public station names and their common prefixes.
//! Build once per immutable release, independent of any user's search history.
//! The regular text shards remain available for an offline best-effort search.
use crate::{pb, Answer};
use anyhow::{ensure, Result};
use kante_search::shards::Catalog;
use prost::Message;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, VecDeque};

pub(crate) const METHOD: &str = "Suggest";
const PER_PAGE: usize = 64;
// These are the result counts requested by the search boxes. The ranker
// deduplicates after partial sorting, so do not slice a longer answer.
const LIMITS: [u32; 2] = [10, 18];
#[derive(Serialize, Deserialize)]
pub(crate) struct Page {
    id: u32,
    answers: BTreeMap<String, [Vec<u8>; LIMITS.len()]>,
}

fn name(id: u32) -> String {
    format!("suggest/{id}")
}

pub(crate) fn miss() -> Answer {
    Answer::Wants(vec![kante_search::near::OUTSIDE_COVERAGE.into()])
}

#[derive(Default)]
pub(crate) struct Cache(VecDeque<Page>);

impl Cache {
    pub(crate) fn add(&mut self, path: &str, page: Page, catalog: &Catalog) -> Result<()> {
        ensure!(path == name(page.id) && (1..=PER_PAGE).contains(&page.answers.len()), "wrong suggestion page");
        for (key, answers) in &page.answers {
            ensure!(catalog.suggestion(key) == Some(page.id), "wrong suggestion key");
            for (data, limit) in answers.iter().zip(LIMITS) {
                let answer = pb::SearchResponse::decode(data.as_slice())?;
                ensure!(answer.results.len() <= limit as usize, "too many suggestions");
            }
        }
        self.0.retain(|p| p.id != page.id);
        self.0.push_front(page);
        self.0.truncate(4);
        Ok(())
    }

    pub(crate) fn answer(&self, catalog: &Catalog, req: pb::SearchRequest) -> Result<Answer> {
        let plain = pb::SearchRequest { q: req.q.clone(), limit: req.limit, ..Default::default() };
        if req != plain || req.q.len() > 160 {
            return Ok(miss());
        }
        let Some(which) = LIMITS.iter().position(|&limit| limit == req.limit.unwrap_or(10)) else {
            return Ok(miss());
        };
        let key = Catalog::suggestion_key(&req.q);
        let Some(id) = catalog.suggestion(&key) else { return Ok(miss()) };
        let Some(page) = self.0.iter().find(|p| p.id == id) else {
            return Ok(Answer::Wants(vec![name(id)]));
        };
        Ok(match page.answers.get(&key) {
            Some(answers) => Answer::Done(answers[which].clone()),
            None => miss(),
        })
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub(crate) fn build(
    app: &kante_answer::App,
    index: &kante_search::SearchIndex,
    catalog: &mut Catalog,
    save: impl Fn(&str, &Page) -> Result<()> + Sync,
) -> Result<()> {
    use rayon::prelude::*;

    // Bound both release work and catalog overhead. No request logs are used.
    // Aggregate station weights so a short prefix shared by many stops competes
    // with the full name of a major interchange.
    let mut weights = BTreeMap::<String, (u64, String)>::new();
    for station in &app.tt.stations {
        let s = station.name.trim();
        let mut last = String::new();
        for end in s.char_indices().skip(2).map(|(i, _)| i).take(7).chain([s.len()]) {
            let query = &s[..end];
            if end > 160 || !query.ends_with(char::is_alphanumeric) {
                continue;
            }
            let key = Catalog::suggestion_key(query);
            if key.len() < 3 || key == last {
                continue;
            }
            last.clone_from(&key);
            let weight = weights.entry(key).or_insert_with(|| (0, query.to_owned()));
            weight.0 += u64::from(station.weight) + 1;
        }
    }
    let mut popular = weights.into_iter().collect::<Vec<_>>();
    popular.sort_unstable_by(|(a, (x, _)), (b, (y, _))| y.cmp(x).then(a.cmp(b)));
    popular.truncate(16_384);
    popular.sort_unstable_by(|a, b| a.0.cmp(&b.0));
    for (i, (_, (_, q))) in popular.iter().enumerate() {
        catalog.register_suggestion(q, (i / PER_PAGE) as u32);
    }
    popular.par_chunks(PER_PAGE).enumerate().try_for_each(|(i, group)| {
        let id = i as u32;
        let answers = group
            .iter()
            .map(|(key, (_, q))| {
                let rows = LIMITS.map(|limit| {
                    let hits = index.search(q, None, limit as usize);
                    let results = hits.iter().map(|h| app.hit_place(h, None)).collect();
                    pb::SearchResponse { results }.encode_to_vec()
                });
                (key.clone(), rows)
            })
            .collect();
        save(&name(id), &Page { id, answers })
    })
}
