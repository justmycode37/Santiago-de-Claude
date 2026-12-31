//! The parts of vehicles in space, for the 3D views (`kante-coach`). A host says how high the ends of each are, where it
//! lies if it was pulled from its way since (onto a bridge's deck, under a rope), and how large a metre is.
use super::fleet::Fleet;
use crate::geo::Place;
use kante_coach::{Bar, Coach, Joint, Lie, Make};
use serde::Deserialize;
use serde_json::{json, Value};

/// What the fleet knows of one.
pub(super) struct Known<'a> {
    pub make: &'a Make,
    pub mode: i32,
    pub at: Place,
    pub cars: &'a [[Place; 2]],
    pub seen: [usize; 2],
    pub up: &'a mut Option<bool>,
}

#[derive(Deserialize)]
pub struct Stage {
    /// What the places of the answer are measured from (m): x to the east, y to the north. None: only the heights are
    /// wanted, for the flat map.
    zero: Option<Place>,
    zoom: f64,
    /// Points a metre.
    scale: f64,
    rows: Vec<Row>,
}
#[derive(Deserialize)]
struct Row {
    #[serde(default)]
    id: String,
    /// Metres above the sea of the rear and the front of each part, as far as the host knows them; without a way, one for
    /// its place. Nothing at all: the map lies flat.
    seas: Option<Vec<[Option<f64>; 2]>>,
    /// These are those of a rope, so many metres over its floor as its arm is long.
    #[serde(default)]
    roped: bool,
    /// It is looked at: from near by it has its doors.
    #[serde(default)]
    marked: bool,
    /// Whether its track goes uphill here, by a survey of it.
    up: Option<bool>,
    /// Points a metre where it is.
    scale: Option<f64>,
    // Else as the fleet laid it last.
    make: Option<Make>,
    mode: Option<i32>,
    at: Option<Place>,
    cars: Option<Vec<[Place; 2]>>,
    seen: Option<[usize; 2]>,
}

/// From here on the doors of the one that is looked at are drawn.
const DOORS: f64 = 17.;

impl Stage {
    /// An answer for each row, null for one the fleet does not have.
    pub(super) fn answer(&self, mut fleet: Option<&mut Fleet>) -> Value {
        let rows = self.rows.iter().map(|r| r.stand(self, fleet.as_mut().and_then(|f| f.stands(&r.id))));
        json!(rows.collect::<Vec<_>>())
    }
}

impl Row {
    fn stand(&self, stage: &Stage, mut known: Option<Known>) -> Value {
        let k = known.as_ref();
        let Some(make) = self.make.as_ref().or(k.map(|k| k.make)) else { return Value::Null };
        let mode = self.mode.or(k.map(|k| k.mode)).unwrap_or_default();
        let cars = self.cars.as_deref().or(k.map(|k| k.cars)).unwrap_or_default();
        let wider = make.wider(stage.zoom, self.scale.unwrap_or(stage.scale).max(1e-9));
        // (without a zero nothing is drawn of them: their places are of no use)
        let metres = |p: Place| stage.zero.map_or([0.; 2], |zero| round(zero, p));
        if cars.is_empty() {
            let at = self.at.or(k.map(|k| k.at));
            let sea = match &self.seas {
                Some(s) => s.first().and_then(|s| s[0].or(s[1])),
                None => Some(0.),
            };
            let disc = stage.zero.and(at).zip(sea).map(|(at, sea)| Lie::disc(mode, make, metres(at), sea, wider));
            return json!({"coaches":disc.iter().map(wire).collect::<Vec<_>>(),"seas":[]});
        }
        let stood = Lie {
            mode,
            make,
            cars: &cars.iter().map(|c| c.map(metres)).collect::<Vec<_>>(),
            seen: self.seen.or(k.map(|k| k.seen)).unwrap_or([0, cars.len()]),
            seas: self.seas.as_deref(),
            roped: self.roped,
            before: k.and_then(|k| *k.up),
            survey: self.up,
            wider,
            doors: self.marked && stage.zoom >= DOORS,
        }
        .stand();
        if let Some(k) = &mut known {
            *k.up = stood.up
        }
        let drawn = stage.zero.is_some();
        let mut out = json!({
            "coaches":stood.coaches.iter().filter(|_| drawn).map(wire).collect::<Vec<_>>(),
            "seas":stood.seas.iter().map(|s| s.map(|z| z.map(short))).collect::<Vec<_>>(),
        });
        if let Some(b) = stood.bar.filter(|_| drawn) {
            let Bar { rear, front, width, height } = b;
            out["bar"] =
                json!({"rear":rear.map(short),"front":front.map(short),"width":short(width),"height":short(height)})
        }
        out
    }
}

/// Millimetres are enough, and half as long to write.
fn short(metres: f64) -> f64 {
    (metres * 1000.).round() / 1000.
}
fn wire(c: &Coach) -> Value {
    let mut out = json!({
        "part":c.part,"rear":c.rear.map(short),"front":c.front.map(short),"width":short(c.width),
        "height":short(c.height),"flags":c.flags,"car":c.car,"link":short(c.link),
    });
    if let Some(Joint { rear, front, width, height }) = &c.joint {
        out["joint"] =
            json!({"rear":rear.map(short),"front":front.map(short),"width":short(*width),"height":short(*height)})
    }
    if !c.doors.is_empty() {
        out["doors"] = c.doors.iter().map(|&d| short(d)).collect()
    }
    out
}

/// Metres of a place round `zero`, as the maps draw it: on Mercator's, by the length of the equator.
fn round(zero: Place, p: Place) -> [f64; 2] {
    const EQUATOR: f64 = 40_075_016.685_578_488;
    let y = |lat: f64| lat.to_radians().sin().atanh() / std::f64::consts::TAU;
    let k = EQUATOR * zero.lat.to_radians().cos();
    [(p.lon - zero.lon) / 360. * k, (y(p.lat) - y(zero.lat)) * k]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let reply = crate::answer(&json!({"vehicle-map":q}).to_string());
        let out: Value = serde_json::from_str(&reply).unwrap();
        assert!(out.get("wrong").is_none(), "{reply}");
        out["is"].clone()
    }
    fn num(v: &Value) -> f64 {
        v.as_f64().unwrap_or_else(|| panic!("{v}"))
    }

    #[test]
    fn places_are_metres_as_the_map_draws_them() {
        let bern = Place { lat: 46.95, lon: 7.44 };
        let [x, y] = round(bern, Place { lat: 46.96, lon: 7.45 });
        assert!((x - 760.0).abs() < 1. && (y - 1113.3).abs() < 0.6, "{x} {y}");
        assert_eq!(round(bern, bern), [0.; 2]);
    }

    #[test]
    fn a_funicular_of_the_fleet_keeps_its_front_uphill() {
        let id = ask(json!({"fleet":[0,"open"]}));
        let fleet = |q: Value| ask(json!({"fleet":[id,q]}));
        let way = ask(json!({"register":{"points":[[47.,7.],[47.01,7.]]}}));
        let make = json!({"parts":[8.8],"width":2.4,"cabs":2,"facesUp":true,
            "looks":[{"car":3,"width":2.4,"height":3.,"colour":1,"joined":false,"turned":false}]});
        fleet(json!({"put":{"clock":0,"rows":[{"id":"f","mode":6,"from":[47,7],"to":[47.01,7],"dep":0,"arr":100,
            "way":{"id":way[0],"start":0,"end":1},"make":make}]}}));
        fleet(json!({"frame":[{"now":50,"clock":0},{"clock":0,"zoom":17}]}));
        let stand = |seas: Value, zero: Value| {
            let row = json!({"id":"f","seas":seas});
            fleet(json!({"coaches":{"zero":zero,"zoom":19,"scale":10,"rows":[row,{"id":"x"}]}}))
        };
        let zero = json!([47.005, 7.]);
        let down = stand(json!([[500, 495]]), zero.clone());
        assert_eq!(down[1], Value::Null);
        let c = &down[0]["coaches"][0];
        assert_eq!((c["flags"].as_u64().unwrap() as u32 & kante_coach::TURNED, c["car"].as_i64()), (32, Some(3)));
        assert!((num(&c["front"][1]) + num(&c["rear"][1])).abs() < 0.1, "{c}");
        let level = stand(json!([[500, 500]]), zero.clone());
        assert_eq!(level[0]["coaches"][0]["flags"], c["flags"], "in the station it looks as it did");
        let up = stand(json!([[500, 505]]), Value::Null);
        assert_eq!(up[0], json!({"coaches":[],"seas":[[500.,505.]]}));
        let after = stand(json!([[500, 500]]), zero);
        assert_eq!(after[0]["coaches"][0]["flags"].as_u64().unwrap() & 32, 0);
        fleet(json!("close"));
    }

    #[test]
    fn a_host_may_tell_all_of_one_itself() {
        let make = json!({"parts":[10.,10.],"gap":1.,"width":2.5,"cabs":1,"road":true,"doors":[3.]});
        let cars = json!([[[47., 7.], [47.00009, 7.]], [[47.0001, 7.], [47.00019, 7.]]]);
        let stand = |row: Value| ask(json!({"coaches":{"zero":[47,7],"zoom":17,"scale":0.5,"rows":[row]}}))[0].clone();
        let row = json!({"make":make,"mode":3,"cars":cars,"marked":true,"scale":10.});
        let bus = stand(row.clone());
        assert_eq!((&bus["coaches"][0]["width"], &bus["coaches"][0]["height"]), (&json!(2.5), &json!(3.1)));
        assert_eq!(bus["coaches"][0]["doors"], json!([3.]));
        assert!(num(&bus["coaches"][0]["joint"]["rear"][1]) < -0.29 && bus["coaches"][1]["joint"].is_null());
        let mut far = row;
        far["scale"] = Value::Null;
        assert_eq!(stand(far)["coaches"][0]["width"], 5., "2.5 points");
        let disc = stand(json!({"make":make,"mode":3,"at":[47,7],"seas":[[400,null]]}));
        assert_eq!((&disc["coaches"][0]["flags"], &disc["coaches"][0]["rear"][2]), (&json!(4), &json!(400.)));
        assert_eq!(stand(json!({"make":make,"at":[47,7],"seas":[]}))["coaches"], json!([]));
    }
}
