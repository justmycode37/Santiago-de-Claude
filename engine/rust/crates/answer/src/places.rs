//! Finding places by name, kind and position.

use kante_core::geo::{BBox, LatLon};
use kante_search::{Hit, SearchIndex};

/// The search index, whole on a server and in parts in a browser.
/// `resolve`: `near` is where the place was when its id was given out.
pub trait Places: Send + Sync {
    /// Release writers can reuse the index that was validated against the timetable.
    #[cfg(not(target_arch = "wasm32"))]
    fn full_index(&self) -> Option<&SearchIndex> {
        None
    }
    fn search_within(&self, q: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit>;
    #[allow(clippy::too_many_arguments)]
    fn search_tags_named(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
        named: usize,
    ) -> Vec<Hit>;
    fn resolve(&self, id: &str, near: Option<LatLon>) -> Option<Hit>;
    fn reverse(&self, pos: LatLon) -> Option<Hit>;
    fn has_tags(&self) -> bool;
    fn sources(&self) -> &[String];
}

impl Places for SearchIndex {
    #[cfg(not(target_arch = "wasm32"))]
    fn full_index(&self) -> Option<&SearchIndex> {
        Some(self)
    }
    fn search_within(&self, q: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        self.search_within(q, near, within, limit)
    }
    fn search_tags_named(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
        named: usize,
    ) -> Vec<Hit> {
        self.search_tags_named(tags, q, near, within, radius_m, limit, named)
    }
    fn resolve(&self, id: &str, _: Option<LatLon>) -> Option<Hit> {
        self.resolve(id)
    }
    fn reverse(&self, pos: LatLon) -> Option<Hit> {
        self.reverse(pos)
    }
    fn has_tags(&self) -> bool {
        self.has_tags()
    }
    fn sources(&self) -> &[String] {
        self.sources()
    }
}
