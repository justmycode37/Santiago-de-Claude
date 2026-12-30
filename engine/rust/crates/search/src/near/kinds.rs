//! Category queries in the same squares as reverse geocoding. A tile contains
//! every category, including unnamed places and secondary tags. The request
//! text and selected category never form part of a tile URL.
use super::*;

const MAX_CELLS: usize = 12;
fn name((y, x): Cell) -> String {
    format!("kinds/{y}_{x}")
}

#[derive(Serialize, Deserialize)]
struct Place {
    id: u32,
    row: Row,
    unnamed: bool,
    tags: Vec<String>,
    words: Vec<(String, bool)>,
}

#[derive(Serialize, Deserialize)]
pub struct Kinds {
    cell: Cell,
    places: Vec<Place>,
}

impl SearchIndex {
    /// A tile for every covered square, including empty ones. A missing tile
    /// can therefore never be confused with a search that found no places.
    pub fn kinds(
        &self,
        catalog: &NearCatalog,
        mut write: impl FnMut(&str, Kinds) -> anyhow::Result<()>,
    ) -> anyhow::Result<()> {
        if !self.has_tags() {
            return Ok(());
        }
        let m = &self.more;
        let mut by_cell = BTreeMap::<Cell, Vec<(u32, u16)>>::new();
        for (tag, offsets) in m.t_off.windows(2).enumerate() {
            for i in offsets[0] as usize..offsets[1] as usize {
                let cell = cell_of(LatLon { lat: m.t_lat[i], lon: m.t_lon[i] });
                by_cell.entry(cell).or_default().push((m.t_ref[i], tag as u16));
            }
        }
        for &cell in &catalog.cells {
            let mut ids = by_cell.remove(&cell).unwrap_or_default();
            ids.sort_unstable();
            ids.dedup();
            let places = ids
                .chunk_by(|a, b| a.0 == b.0)
                .map(|group| {
                    let id = group[0].0;
                    let tags = group.iter().map(|&(_, t)| self.tag_name(t).to_owned()).collect();
                    let (hit, words) = if id & TAG_ONLY != 0 {
                        let u = (id & !TAG_ONLY) as usize;
                        (self.extra_hit(u, 0.), self.extra_words(u).into_iter().map(|word| (word, false)).collect())
                    } else {
                        let d = self.poi_doc[id as usize];
                        (
                            self.doc_hit(d, 0.),
                            self.doc_words(d as usize).map(|(word, minor)| (word.to_owned(), minor)).collect(),
                        )
                    };
                    Place { id, row: Row::of(hit), unnamed: self.unnamed(id), tags, words }
                })
                .collect();
            write(&name(cell), Kinds { cell, places })?;
        }
        anyhow::ensure!(by_cell.is_empty(), "category entries outside the place catalog");
        Ok(())
    }
}

impl NearPlaces {
    /// Drop decoded place strings when idle. The original tiles are still
    /// available through the session's on-disk cache.
    pub fn rest_kinds(&mut self) {
        self.kinds.clear();
    }

    pub fn add_kinds(&mut self, file: &str, tile: Kinds) -> anyhow::Result<()> {
        let cell = tile.cell;
        anyhow::ensure!(self.catalog.cells.contains(&cell) && file == name(cell), "wrong category tile");
        self.kinds.insert(cell, tile);
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn search_tags_named(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
        named: usize,
    ) -> Vec<Hit> {
        if limit == 0 || near.is_none() {
            return Vec::new();
        }
        let area = within.unwrap_or_else(|| BBox::around(near, radius_m));
        let ((y0, x0), (y1, x1)) = (cell_of(area.min), cell_of(area.max));
        if y1 < y0 || x1 < x0 {
            return Vec::new();
        }
        let cells: Vec<_> = self
            .catalog
            .cells
            .range((y0, i32::MIN)..=(y1, i32::MAX))
            .filter(|(_, x)| (x0..=x1).contains(x))
            .take(MAX_CELLS + 1)
            .collect();
        if cells.len() > MAX_CELLS || cells.is_empty() {
            self.ground.want(OUTSIDE_COVERAGE.into());
            return Vec::new();
        }
        let mut complete = true;
        for &cell in &cells {
            if !self.kinds.contains_key(cell) {
                self.ground.want(name(*cell));
                complete = false;
            }
        }
        if !complete {
            return Vec::new();
        }
        let wanted: FxHashSet<_> = tags.iter().map(|t| t.trim()).collect();
        let nr = crate::Near::new(near);
        let mut candidates = Vec::new();
        for p in cells.into_iter().flat_map(|c| &self.kinds[c].places) {
            let pos = p.row.pos;
            if !area.contains(&pos) {
                continue;
            }
            let d = nr.dist(pos.lat, pos.lon);
            if within.is_none() && d > radius_m {
                continue;
            }
            for tag in p.tags.iter().filter(|t| wanted.contains(t.as_str())) {
                candidates.push((d, p.id, tag.as_str(), p));
            }
        }
        category_hits(
            candidates,
            q,
            limit,
            named,
            |p| p.unnamed,
            |p, d, words| has_words(words, p.words.iter().map(|(w, minor)| (w.as_str(), *minor))).then(|| p.row.hit(d)),
        )
    }
}
