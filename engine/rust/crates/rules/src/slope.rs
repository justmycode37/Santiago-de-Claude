//! A hill at the start of a walk. The map samples only land it already has and decodes
//! streets only if the heights agree. All points are [longitude, latitude].
use serde::{Deserialize, Serialize};
use serde_json::Value;

type Point = [f64; 2];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    At { origin: Point, p: Point, acc: f64, age: f64, metres: f64 },
    Sample(Way),
    Rise(Vec<Option<f64>>),
    Cue { rise: Hill, checks: [Point; 11], streets: Vec<Street> },
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Way {
    coords: Vec<Point>,
    levels: Option<Vec<Option<f64>>>,
    approx_to: Option<usize>,
    approx_from: Option<usize>,
    mapped: bool,
    covered: bool,
    floors: bool,
    stairs_up: u32,
    stairs_down: u32,
    lifts: u32,
    escalators: u32,
}

#[derive(Serialize)]
struct Samples {
    land: [Point; 6],
    points: Vec<Point>,
    checks: [Point; 11],
    // Skip encoding distant parts of the map tile when crossing the JSON boundary.
    bounds: [Point; 2],
}

#[derive(Deserialize, Serialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
pub(super) enum Hill {
    Up,
    Down,
}

#[derive(Deserialize)]
pub(super) struct Street {
    a: Point,
    b: Point,
    separated: bool,
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::At { origin, p, acc, age, metres } => super::json(
                (0.0..12.0).contains(&metres)
                    && acc > 0.0
                    && acc <= 15.0
                    && age <= 20_000.0
                    && distance(p, origin) <= 15.0,
            ),
            Self::Sample(way) => super::json(way.samples()),
            Self::Rise(heights) => super::json(rise(&heights)),
            Self::Cue { rise, checks, streets } => super::json(clear(&checks, streets).then_some(rise)),
        }
    }
}

const REACH: f64 = 73.0;
const M: f64 = 6_371_000.0 * std::f64::consts::PI / 180.0;

fn east(lat: f64) -> f64 {
    M * lat.to_radians().cos()
}

fn offset([x, y]: Point, e: f64, n: f64) -> Point {
    [x + e / east(y), y + n / M]
}

fn delta(a: Point, b: Point) -> (f64, f64) {
    ((b[0] - a[0]) * east((a[1] + b[1]) / 2.0), (b[1] - a[1]) * M)
}

fn distance(a: Point, b: Point) -> f64 {
    let (e, n) = delta(a, b);
    e.hypot(n)
}

fn bearing(a: Point, b: Point) -> f64 {
    let (e, n) = delta(a, b);
    e.atan2(n)
}

fn turn(a: f64, b: f64) -> f64 {
    let diff = (a - b).to_degrees().abs();
    diff.min(360.0 - diff)
}

impl Way {
    fn samples(&self) -> Option<Samples> {
        if !self.mapped
            || self.covered
            || self.floors
            || self.stairs_up != 0
            || self.stairs_down != 0
            || self.lifts != 0
            || self.escalators != 0
            || self.approx_to.unwrap_or(0) != 0
        {
            return None;
        }
        let origin = *self.coords.first()?;
        let mut length = 0.0;
        let mut path = Vec::new();
        for (i, &p) in self.coords.iter().enumerate() {
            if i > self.approx_from.unwrap_or(usize::MAX)
                || self.levels.as_ref().and_then(|l| l.get(i)).copied().flatten().unwrap_or(0.0) != 0.0
            {
                return None;
            }
            if i > 0 {
                length += distance(self.coords[i - 1], p);
            }
            path.push((length, p));
            if length >= 65.0 {
                break;
            }
        }
        if length < 65.0 {
            return None;
        }
        let point = |m: f64| {
            let i = path.partition_point(|&(d, _)| d < m);
            if i == 0 {
                return origin;
            }
            let (start, a) = path[i - 1];
            let (end, b) = path[i];
            let t = (m - start) / (end - start);
            [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]
        };
        let course = bearing(origin, point(30.0));
        for m in (0..30).step_by(5) {
            let (a, b) = (point(m as f64), point(m as f64 + 10.0));
            if distance(a, b) < 8.0 || turn(bearing(a, b), course) > 30.0 {
                return None;
            }
        }
        let (e, n) = course.sin_cos();
        let along = |m: f64| if m < 0.0 { offset(origin, m * e, m * n) } else { point(m) };
        // At seven possible starts, sample the centre and three metres to either side.
        let mut points = Vec::with_capacity(84);
        for m in (-15..=15).step_by(5) {
            for side in [0.0, -3.0, 3.0] {
                for d in [0, 17, 30, 50] {
                    points.push(offset(along((m + d) as f64), side * n, -side * e));
                }
            }
        }
        Some(Samples {
            land: [-18.0, 0.0, 15.0, 30.0, 48.0, 65.0].map(along),
            points,
            bounds: [offset(origin, -REACH, -REACH), offset(origin, REACH, REACH)],
            checks: std::array::from_fn(|i| along(i as f64 * 5.0 - 15.0)),
        })
    }
}

fn rise(heights: &[Option<f64>]) -> Option<Hill> {
    if heights.len() != 84 {
        return None;
    }
    // Every row must agree on direction, including the centre of the actual start.
    let up = heights[2]? > heights[0]?;
    let sign = if up { 1.0 } else { -1.0 };
    for row in heights.as_chunks::<4>().0 {
        let h = row[0]?;
        if sign * (row[1]? - h) < 0.68 || sign * (row[2]? - h) < 2.4 || sign * (row[3]? - h) < 1.5 {
            return None;
        }
    }
    Some(if up { Hill::Up } else { Hill::Down })
}

impl Street {
    fn distance(&self, p: Point) -> f64 {
        let k = east(p[1]);
        let (x, y) = ((self.a[0] - p[0]) * k, (self.a[1] - p[1]) * M);
        let (dx, dy) = ((self.b[0] - self.a[0]) * k, (self.b[1] - self.a[1]) * M);
        let d2 = dx * dx + dy * dy;
        let t = if d2 > 0.0 { (-(x * dx + y * dy) / d2).clamp(0.0, 1.0) } else { 0.0 };
        (x + t * dx).hypot(y + t * dy)
    }
}

fn clear(checks: &[Point; 11], streets: Vec<Street>) -> bool {
    let origin = checks[3];
    let course = bearing(origin, checks[9]);
    let mut covered = [false; 11];
    for street in streets {
        let d = street.distance(origin);
        if d > REACH {
            continue;
        }
        let angle = turn(course, bearing(street.a, street.b));
        let aligned = angle.min(180.0 - angle) <= 30.0;
        if d <= 20.0 && (street.separated || !aligned) {
            return false;
        }
        if aligned || street.separated {
            for (i, &p) in checks.iter().enumerate() {
                if street.distance(p) <= 7.0 {
                    if street.separated {
                        return false;
                    }
                    covered[i] = true;
                }
            }
        }
    }
    covered.into_iter().all(|c| c)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const O: Point = [7.4, 46.95];
    fn north(m: f64) -> Point {
        offset(O, 0.0, m)
    }
    fn ask(q: Value) -> Value {
        let said = crate::answer(&json!({"slope":q}).to_string());
        let a: Value = serde_json::from_str(&said).unwrap();
        assert!(a.get("is").is_some(), "{said}");
        a["is"].clone()
    }
    fn way() -> Value {
        json!({"coords":[O,O,north(15.0),north(100.0)],"mapped":true,"covered":false,
               "floors":false,"stairsUp":0,"stairsDown":0,"lifts":0,"escalators":0})
    }
    fn street(a: Point, b: Point, separated: bool) -> Value {
        json!({ "a":a,"b":b,"separated":separated })
    }

    #[test]
    fn only_the_first_steps_at_a_good_fix() {
        let at = |d: f64, acc: f64, age: i32, m: f64| {
            ask(json!({"at":{
            "origin":O,"p":north(d),"acc":acc,"age":age,"metres":m}}))
        };
        assert_eq!(at(14.9, 15.0, 20000, 11.99), true);
        for result in [
            at(15.1, 5.0, 0, 0.0),
            at(0.0, 0.0, 0, 0.0),
            at(0.0, 15.1, 0, 0.0),
            at(0.0, 5.0, 20001, 0.0),
            at(0.0, 5.0, 0, 12.0),
        ] {
            assert_eq!(result, false);
        }
    }

    #[test]
    fn a_straight_mapped_way_at_street_level() {
        for change in [
            json!({"mapped":false}),
            json!({"stairsUp":1}),
            json!({"stairsDown":1}),
            json!({"lifts":1}),
            json!({"escalators":1}),
            json!({"covered":true}),
            json!({"floors":true}),
            json!({"approxTo":1}),
            json!({"approxFrom":2}),
            json!({"levels":[null,0,1]}),
            json!({"coords":[O,north(64.9)]}),
            json!({"coords":[O,north(15.0),offset(O,80.0,15.0)]}),
        ] {
            let mut w = way();
            w.as_object_mut().unwrap().extend(change.as_object().unwrap().clone());
            assert!(ask(json!({"sample":w})).is_null(), "{w}");
        }
        let plan = ask(json!({"sample":way()}));
        for (p, m) in plan["land"].as_array().unwrap().iter().zip([-18, 0, 15, 30, 48, 65]) {
            assert!(distance(serde_json::from_value(p.clone()).unwrap(), north(m as f64)) < 0.001);
        }
    }

    #[test]
    fn the_whole_hill_on_both_sides() {
        let plan = ask(json!({"sample":way()}));
        let points: Vec<Point> = serde_json::from_value(plan["points"].clone()).unwrap();
        let grade = |height: fn(f64, f64) -> Option<f64>| {
            ask(json!({"rise":points.iter().map(|&p|{
            let (e,n)=delta(O,p); height(e,n)
        }).collect::<Vec<_>>()}))
        };
        assert_eq!(grade(|_, n| Some(500.0 + 0.1 * n)), "up");
        assert_eq!(grade(|_, n| Some(500.0 - 0.1 * n)), "down");
        for result in [
            grade(|_, n| Some(0.07 * n)),
            grade(|e, _| Some(e * 0.2)),
            grade(|_, n| Some(n.abs() * 0.1)),
            grade(|_, n| Some(n.min(20.0) * 0.1)),
            grade(|e, n| Some(if e > 2.0 { 0.0 } else { n * 0.1 })),
            grade(|_, n| (n <= 64.0).then_some(n * 0.1)),
        ] {
            assert!(result.is_null());
        }
        let heights = |row: [f64; 4]| ask(json!({"rise":row.repeat(21)}));
        assert_eq!(heights([0.0, 0.68, 2.4, 1.5]), "up");
        assert!(heights([0.0, 0.67, 2.4, 1.5]).is_null());
        assert!(heights([0.0, 0.68, 2.4, 1.49]).is_null());
        assert!(ask(json!({"rise":[]})).is_null());
    }

    #[test]
    fn a_continuous_street_without_a_crossing_or_bridge() {
        let plan = ask(json!({"sample":way()}));
        let cue = |streets: Value| ask(json!({"cue":{"rise":"down","checks":plan["checks"],"streets":streets}}));
        let along = street(north(100.0), north(-50.0), false);
        let cross = |m| street(offset(O, -30.0, m), offset(O, 30.0, m), false);
        assert_eq!(cue(json!([along, cross(40.0)])), "down");
        for streets in [
            json!([]),
            json!([street(O, north(100.0), false)]),
            json!([along, cross(10.0)]),
            json!([along, street(offset(O, 3.0, 25.0), offset(O, 3.0, 60.0), true)]),
            json!([along, street(offset(O, 12.0, 0.0), offset(O, 12.0, 30.0), true)]),
        ] {
            assert!(cue(streets.clone()).is_null(), "{streets}");
        }
    }
}
