//! Signs, the timetable and OpenStreetMap number the floors of a station.
//! The survey needs an own id for each floor, so a few stations differ:
//! at Zürich HB the platforms of Löwenstrasse are on "−4" and on floor −5.
use super::*;

/// The numbers on the signs, by surveyed floor. Never merge two floors with one number.
pub fn numbering() -> Value {
    json!({
        "zurich":{"-5":-4,"-4":-3,"-3":-2},
        "burgdorf":{"-2":-1},
        "interlaken-west":{"-2":-1},
        "langenthal":{"-3":-1,"-2":-1},
        "lugano":{"-4":-3,"-3":-2,"-2":-1}
    })
}

/// A floor of a station as its file has it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Level {
    pub id: f64,
    #[serde(default)]
    pub name: String,
    pub number: Option<f64>,
}
/// - `levels`: the lowest first
pub fn level_number(levels: &[Level], at: f64) -> f64 {
    let floors: Vec<_> = levels.iter().map(|l| (l.id, l.number.unwrap_or(l.id))).collect();
    floor_number(&floors, at)
}

/// The number on the signs for a level, or for a place on the stairs between
/// two. `floors` are the surveyed levels with their numbers, the lowest first.
pub fn floor_number(floors: &[(f64, f64)], at: f64) -> f64 {
    match floors.iter().position(|f| f.0 >= at) {
        Some(i) if i > 0 && floors[i].0 > at => {
            let ((a, low), (b, high)) = (floors[i - 1], floors[i]);
            low + (high - low) * (at - a) / (b - a)
        }
        Some(i) => floors[i].1 + at - floors[i].0,
        None => at + floors.last().map_or(0., |f| f.1 - f.0),
    }
}

/// OpenStreetMap has the island platform of Zürich Hardbrücke a level over
/// the outer ones, though all four tracks lie on one, and so the bridge with
/// the trams on the second. Every level that is read from it goes through here.
/// Only answers go through it, once. The planner's published files keep the
/// mapped levels: apps from before this rule read them too and correct them themselves.
pub fn mapped_level(lat: f64, lon: f64, level: f64) -> f64 {
    let (x, y) = ((lon - 8.51727) * 111_320. * 47.38518_f64.to_radians().cos(), (lat - 47.38518) * 110_540.);
    if x.hypot(y) < 250. && (0. ..=2.).contains(&level) {
        (level - 1.).max(0.)
    } else {
        level
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub(super) struct Numbers {
    /// The surveyed floors with their numbers, the lowest first.
    pub(super) floors: Vec<(f64, f64)>,
    pub(super) plain: bool,
}
impl Numbers {
    pub fn read(levels: &Value) -> Self {
        let mut floors: Vec<_> = list(levels)
            .iter()
            .filter_map(|l| l["id"].as_f64().map(|id| (id, l["number"].as_f64().unwrap_or(id))))
            .collect();
        floors.sort_by(|a, b| a.0.total_cmp(&b.0));
        let plain = floors.iter().all(|(id, number)| id == number);
        Self { floors, plain }
    }
    /// The floors a whole number can mean.
    fn named(&self, number: f64) -> Vec<f64> {
        let same: Vec<_> = self.floors.iter().filter(|f| f.1 == number).map(|f| f.0).collect();
        // A number of a place without a surveyed floor, a street bridge for
        // example, counts like the surveyed ones over it. An unused id is no number.
        if same.is_empty() && !self.floors.iter().any(|f| f.0 == number) {
            return vec![number];
        }
        same
    }
}

/// What tells the floors of a station from the numbers on its signs, for one who has not the station itself.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Signs {
    numbers: Numbers,
    /// The pieces of its ways, but for the lifts.
    ways: Vec<[Point; 2]>,
}
impl Signs {
    /// `Station::floor_of`.
    pub fn floor_of(&self, number: f64, at: Option<Point>) -> Option<f64> {
        self.numbers.floor(number, at, self.ways.iter().copied())
    }
}
impl Numbers {
    /// - `ways`: the pieces of the station's ways, but for the lifts
    fn floor(&self, number: f64, at: Option<Point>, ways: impl Iterator<Item = [Point; 2]> + Clone) -> Option<f64> {
        if self.plain || !number.is_finite() {
            return Some(number).filter(|n| n.is_finite());
        }
        let (low, share) = (number.floor(), number - number.floor());
        let mut found = self.named(low);
        if share > 0. {
            let up = self.named(low + 1.);
            found = found.iter().flat_map(|a| up.iter().map(move |b| a + (b - a) * share)).collect();
        }
        if let [one] = found[..] {
            return Some(one);
        }
        let at = at?;
        let away = |level: f64| {
            ways.clone()
                .filter_map(|[a, b]| {
                    let q = along(a, b, project(a, b, at));
                    ((q[2] - level).abs() < 0.26).then(|| distance(q, at))
                })
                .fold(f64::INFINITY, f64::min)
        };
        let near = found.into_iter().map(|l| (away(l), l)).min_by(|a, b| a.0.total_cmp(&b.0))?;
        near.0.is_finite().then_some(near.1)
    }
}

impl Station {
    /// The surveyed floor of a number, or the place between two on the stairs.
    /// Two floors with one number are told apart by where one walks. None: unknown.
    pub fn floor_of(&self, number: f64, at: Option<Point>) -> Option<f64> {
        self.numbers.floor(number, at, self.steps())
    }
    fn steps(&self) -> impl Iterator<Item = [Point; 2]> + Clone + '_ {
        let walked = self.edges.iter().flatten().filter(|e| e.kind != Elevator);
        walked.map(|e| [self.nodes[e.a], self.nodes[e.b]])
    }
    /// The same for one who has not the station. `None`: its floors have the numbers of its signs.
    pub fn signs(&self) -> Option<Signs> {
        (!self.numbers.plain).then(|| Signs { numbers: self.numbers.clone(), ways: self.steps().collect() })
    }

    /// A place of a query with its surveyed level. Hosts pass on a `number`
    /// of the timetable or the planner and a `level` of the model as they are.
    pub(super) fn level_at(&self, p: &Value) -> Option<f64> {
        let place = [&p["xy"], &p["stop"]["at"]].into_iter().find_map(point);
        p["level"].as_f64().or_else(|| self.floor_of(p["number"].as_f64()?, place))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn station(key: &str) -> Station {
        let file = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
        let text = std::fs::read_to_string(file.join(format!("{key}.js"))).unwrap();
        Station::new(&file::payload(&text).and_then(|v| file::model(v, key)).unwrap()).unwrap()
    }

    #[test]
    fn a_place_between_two_floors_has_a_number_between_theirs() {
        let floors = [(-5., -4.), (-4., -3.5), (0., 0.), (1., 2.)];
        let near = |at: f64, is: f64| assert!((floor_number(&floors, at) - is).abs() < 1e-9, "{at}");
        for (at, is) in [(-5., -4.), (-4.6, -3.8), (-4., -3.5), (0., 0.), (0.5, 1.), (-6., -5.), (3., 4.)] {
            near(at, is);
        }
        assert_eq!(floor_number(&[], -2.5), -2.5);
    }

    #[test]
    fn every_place_of_a_renumbered_station_has_its_way_back() {
        for key in numbering().as_object().unwrap().keys() {
            let s = station(key);
            for &(id, number) in &s.numbers.floors {
                let on: Vec<_> = s.nodes.iter().filter(|n| n[2] == id).collect();
                assert!(!on.is_empty(), "{key} {id}");
                let back = on.iter().filter(|n| s.floor_of(number, Some(***n)) == Some(id)).count();
                assert_eq!(back, on.len(), "{key} {id}");
            }
            assert!(s.numbers.floors.windows(2).all(|f| f[0].1 <= f[1].1), "{key}: a higher floor has a lower number");
        }
    }

    #[test]
    fn a_number_is_never_taken_for_an_id() {
        let zurich = station("zurich");
        for (number, id) in
            [(-4., Some(-5.)), (-3., Some(-4.)), (-1., Some(-1.)), (0., Some(0.)), (-5., None), (-2., None)]
        {
            assert_eq!(zurich.floor_of(number, None), id, "{number}");
        }
        // On the stairs between Löwenstrasse and Museumstrasse, and over the street.
        assert_eq!((zurich.floor_of(-3.5, None), zurich.floor_of(1., None)), (Some(-4.5), Some(1.)));
    }

    #[test]
    fn floors_with_one_number_need_a_place() {
        for (key, floors) in [("langenthal", vec![-3., -2., -1.]), ("interlaken-west", vec![-2., -1.])] {
            let s = station(key);
            assert_eq!((s.floor_of(-1., None), s.floor_of(-0.5, None)), (None, None), "{key}");
            assert_eq!(s.floor_of(-2., None), None, "{key}: no sign there says −2");
            for id in floors {
                let node = *s.nodes.iter().find(|n| n[2] == id).unwrap();
                assert_eq!(s.floor_of(-1., Some(node)), Some(id), "{key}");
            }
        }
    }

    #[test]
    fn hardbruecke_alone_is_put_right() {
        let at = |level| mapped_level(47.38518, 8.51727, level);
        assert_eq!([-1., 0., 0.5, 1., 1.5, 2., 3.].map(at), [-1., 0., 0., 0., 0.5, 1., 3.]);
        assert_eq!(mapped_level(47.38518, 8.5292, 1.), 1., "900 m away");
    }
}
