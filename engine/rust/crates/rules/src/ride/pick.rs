//! Select the trips to read locally before matching fixes. A vehicle can be
//! drawn well away from its rider, so consider the previous and next hops too.
use super::{
    line::{bearing, distance, place, Point},
    *,
};
use crate::geo::{decode, off_segment, turn};

#[derive(Deserialize)]
pub(super) struct Search {
    here: Point,
    heading: Option<f64>,
    dest: Option<Point>,
    wide: Option<f64>,
    limit: usize,
    vehicles: Vec<Vehicle>,
}

#[derive(Deserialize)]
struct Vehicle {
    key: String,
    from: Point,
    to: Point,
    point: Option<Point>,
    heading: Option<f64>,
    next: Option<Point>,
    path: Option<String>,
    onward: Option<String>,
    behind: Option<String>,
    #[serde(default)]
    extra: bool,
}

fn hop(p: Point, a: Point, b: Point, path: Option<&str>) -> f64 {
    let points = decode(path.unwrap_or_default());
    let p = place(p);
    points
        .windows(2)
        .filter_map(|w| off_segment(p, w[0], w[1]).map(|q| q.d))
        .reduce(f64::min)
        .unwrap_or_else(|| off_segment(p, place(a), place(b)).map_or(f64::INFINITY, |q| q.d))
}

impl Search {
    pub(super) fn picks(self) -> Value {
        let p = self.here;
        let toward = self.heading.or_else(|| self.dest.map(|q| bearing(p, q)));
        let mut seen = HashSet::new();
        let mut near = Vec::new();
        for (index, v) in self.vehicles.iter().enumerate() {
            if v.extra || !seen.insert(&v.key) {
                continue;
            }
            let mut d = hop(p, v.from, v.to, v.path.as_deref());
            if let Some(q) = v.next {
                d = d.min(hop(p, v.to, q, v.onward.as_deref()))
            }
            if v.behind.is_some() {
                d = d.min(hop(p, v.from, v.from, v.behind.as_deref()))
            }
            if let Some(q) = v.point {
                d = d.min(distance(p, q))
            }
            if d > self.wide.unwrap_or(400.) {
                continue;
            }
            let heading = v.heading.or_else(|| {
                if v.from == v.to {
                    v.next.map(|q| bearing(v.to, q))
                } else {
                    Some(bearing(v.from, v.to))
                }
            });
            let angle = heading.zip(toward).map_or(0., |(a, b)| turn(a, b));
            let rank = if self.wide.is_some() {
                d + 300. * (1. - angle.to_radians().cos()) + 0.25 * distance(p, v.point.unwrap_or(v.from))
            } else if angle <= 100. {
                d
            } else {
                continue;
            };
            near.push((rank, index, d, heading));
        }
        near.sort_by(|a, b| a.0.total_cmp(&b.0));
        let crowded = near.iter().filter(|r| r.2 <= 150.).count() > self.limit;
        let picks = near
            .into_iter()
            .take(self.limit)
            .map(|(_, index, d, heading)| json!({ "index":index, "d":d, "heading":heading }))
            .collect::<Vec<_>>();
        json!({"picks":picks,"crowded":crowded})
    }
}
