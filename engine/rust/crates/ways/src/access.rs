//! Precise endpoints for timed transfers. The explorer may snap to an
//! approximate location, but an itinerary must be able to prove the match.
use super::*;

impl Station {
    /// A timetable coordinate is not necessarily the walkable pavement node.
    /// If a viewer drops the UIC, the coordinate must be unambiguous by itself.
    pub fn boarding(&self, q: &Value) -> Option<usize> {
        let uic = q["uic"].as_str()?;
        let label = q["ref"].as_str()?.trim();
        let key = platform_key(label);
        if !key.is_empty() {
            return self
                .stops
                .iter()
                .position(|s| s["uic"] == uic && platform_key(s["ref"].as_str().unwrap_or_default()) == key);
        }
        let at = point(&q["xy"])?;
        let tolerance = q["tolerance"].as_f64()?.min(3.);
        let mut matches = self.stops.iter().enumerate().filter_map(|(i, s)| {
            let d = distance(point(&s["at"])?, at);
            (s["ref"] == "" && d <= 3.).then_some((i, s, d))
        });
        if q["viewer"] == true && matches.clone().count() != 1 {
            return None;
        }
        let mut hits = matches.by_ref().filter(|(_, s, d)| {
            s["uic"] == uic
                && *d <= tolerance
                && q["level"].as_f64().is_none_or(|l| (l - number(&s["level"])).abs() < 0.01)
        });
        let (i, _, _) = hits.next()?;
        hits.next().is_none().then_some(i)
    }

    /// Match a street step boundary to both the surveyed entrance and its node.
    /// Without floor evidence the only safe door is on the street level.
    pub fn entrance_at(&self, q: &Value, day: &str) -> Option<usize> {
        let at = point(&q["xy"])?;
        let level = q["level"].as_f64();
        self.entrances.iter().find_map(|e| {
            let i = index(&e["node"])?;
            let node = *self.nodes.get(i)?;
            let l = number(&e["level"]);
            (node[2] == l
                && level.map_or(l == 0., |f| (l - f).abs() < 0.01)
                && distance(at, node) <= 2.
                && distance(at, point(&e["xy"])?) <= 2.
                && !active(&e["closed"], day))
            .then_some(i)
        })
    }

    /// Return alternatives in order. A local street request still has to
    /// reach the chosen point, and the indoor route must satisfy preferences.
    pub fn access(&self, q: &Value, day: &str) -> Option<Value> {
        let at = point(&q["xy"])?;
        let mut doors: Vec<_> = self
            .entrances
            .iter()
            .filter_map(|e| {
                let i = index(&e["node"])?;
                let node = *self.nodes.get(i)?;
                let xy = point(&e["xy"])?;
                (node[2] == 0. && number(&e["level"]) == 0. && distance(xy, node) <= 2. && !active(&e["closed"], day))
                    .then_some((i, distance(xy, at)))
            })
            .collect();
        doors.sort_by(|a, b| a.1.total_cmp(&b.1));
        let mut seen = std::collections::HashSet::new();
        let doors: Vec<_> = doors.into_iter().map(|d| d.0).filter(|i| seen.insert(*i)).collect();
        let floor = q["level"].as_f64();
        let level = floor.and_then(|f| self.levels.iter().map(|l| l.0).find(|l| (l - f).abs() < 0.01));
        let node = if floor.is_none() { self.entrance_at(q, day) } else { None };
        let join = self.snap_to_graph(&json!({"xy":q["xy"]}), day).and_then(|h| {
            let edge = self.edges.get(h.edge?)?.as_ref()?;
            (matches!(edge.kind, Walk) && h.point[2].abs() < 0.01 && h.dist >= 2.).then_some(h.point)
        });
        Some(json!({"node":node,"level":level,"doors":doors,"join":join}))
    }
}
