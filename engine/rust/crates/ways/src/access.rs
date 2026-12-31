//! Precise endpoints for timed transfers. The explorer may snap to an
//! approximate location, but an itinerary must be able to prove the match.
use super::*;

impl Station {
    /// A timetable coordinate is not necessarily the walkable pavement node.
    pub fn boarding(&self, q: &Value) -> Option<usize> {
        let uic = q["uic"].as_str()?;
        let label = q["ref"].as_str().unwrap_or_default().trim();
        let key = platform_key(label);
        if !key.is_empty() {
            return self
                .stops
                .iter()
                .position(|s| s["uic"] == uic && platform_key(s["ref"].as_str().unwrap_or_default()) == key);
        }
        let at = point(&q["xy"])?;
        let tolerance = q["tolerance"].as_f64()?.min(3.);
        let level = self.level_at(q);
        let mut hits = self.stops.iter().enumerate().filter(|(_, s)| {
            s["uic"] == uic
                && s["ref"] == ""
                && point(&s["at"]).is_some_and(|p| distance(p, at) <= tolerance)
                && level.is_none_or(|l| (l - number(&s["level"])).abs() < 0.01)
        });
        let (i, _) = hits.next()?;
        hits.next().is_none().then_some(i)
    }

    /// Whether a walk that ends there really begins or ends where the timetable
    /// says. The explorer may show the nearest place it knows, a timed walk not.
    pub(super) fn proves(&self, q: &Value, end: &End) -> bool {
        let stop = end.stop.map(|i| &self.stops[i]);
        if !q["stop"].is_object() {
            let near = |m| {
                let level = self.level_at(q);
                end.dist <= m && level.is_some_and(|l| (l - end.point[2]).abs() < 0.01)
            };
            return stop.is_some() || q["tolerance"].is_null() && q["within"].as_f64().is_none_or(near);
        }
        // A platform the model does not have is where the train stands at it. The street leads on from there.
        // Without that spot its position can be the centre of the station.
        if stop.is_none() {
            return point(&q["stop"]["at"]).is_some();
        }
        let (uic, reference) = (label(&q["stop"]["uic"]), platform_key(&label(&q["stop"]["ref"])));
        let uic = identity::station_uic(&uic).unwrap_or(uic);
        stop.is_some_and(|s| label(&s["uic"]) == uic && platform_key(&label(&s["ref"])) == reference)
    }

    /// Match a street step boundary to both the surveyed entrance and its node.
    /// Without floor evidence the only safe door is on the street level.
    /// The answer is the entrance and its node.
    pub fn entrance_at(&self, q: &Value, day: &str) -> Option<(usize, usize)> {
        let at = point(&q["xy"])?;
        let level = self.level_at(q);
        if level.is_none() && !q["number"].is_null() {
            return None;
        }
        self.entrances.iter().enumerate().find_map(|(n, e)| {
            let i = index(&e["node"])?;
            let node = *self.nodes.get(i)?;
            let l = number(&e["level"]);
            (node[2] == l
                && level.map_or(l == 0., |f| (l - f).abs() < 0.01)
                && distance(at, node) <= 2.
                && distance(at, point(&e["xy"])?) <= 2.
                && !active(&e["closed"], day))
            .then_some((n, i))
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
        let floor = self.level_at(q);
        let level = floor.and_then(|f| self.levels.iter().map(|l| l.0).find(|l| (l - f).abs() < 0.01));
        let node =
            if q["level"].is_null() && q["number"].is_null() { self.entrance_at(q, day).map(|e| e.1) } else { None };
        let join = self.snap_to_graph(&json!({"xy":q["xy"]}), day).and_then(|h| {
            let edge = self.edges.get(h.edge?)?.as_ref()?;
            (matches!(edge.kind, Walk) && h.point[2].abs() < 0.01 && h.dist >= 2.).then_some(h.point)
        });
        Some(json!({"node":node,"level":level,"doors":doors,"join":join}))
    }

    /// A place on an open way of the floor it is told to be on.
    pub fn on_path(&self, q: &Value, day: &str) -> Option<f64> {
        let (level, hit) = self.indoors(q, day)?;
        (hit.dist <= 0.25).then_some(level)
    }

    /// A place in a hall or passage: its ways are near, and in the same room.
    pub fn in_hall(&self, q: &Value, day: &str) -> Option<f64> {
        let (level, hit) = self.indoors(q, day)?;
        let [x, y, _] = point(&q["xy"])?;
        let walk = self.edges.get(hit.edge?)?.as_ref()?.kind == Walk;
        (walk
            && hit.dist <= 5.
            && self
                .halls
                .iter()
                .any(|(a, closed)| a.contains([x, y, level]) && a.contains(hit.point) && !active(closed, day)))
        .then_some(level)
    }

    fn indoors(&self, q: &Value, day: &str) -> Option<(f64, End)> {
        let level = self.level_at(q)?;
        self.levels.iter().find(|l| l.0 == level)?;
        let hit = self.snap_to_graph(&json!({"xy":q["xy"],"level":level}), day)?;
        ((hit.point[2] - level).abs() <= 0.01).then_some((level, hit))
    }

    /// Whether a part of a street walk is worth its own view: it is certain,
    /// and more than a few steps along the platform.
    pub fn is_section(&self, from: &Value, to: &Value, p: &Prefs) -> bool {
        let Ok(r) = self.route(from, to, p) else { return false };
        if r.segs.is_empty() || r.seconds == 0 || r.blocked || !r.relaxed.is_empty() {
            return false;
        }
        let along = |q: &Value| {
            let key = platform_key(&label(&q["stop"]["ref"]));
            !key.is_empty()
                && label(&q["stop"]["sector"]).trim().is_empty()
                && r.segs.iter().all(|s| self.platforms_of(s.edge).contains(&key))
        };
        let climbs = r.segs.iter().any(|s| (s.l0 - s.l1).abs() > 0.01);
        !along(from) && !along(to) && (climbs || r.length >= 10 && r.seconds >= 5)
    }
}
