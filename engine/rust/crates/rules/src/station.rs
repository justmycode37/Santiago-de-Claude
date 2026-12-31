//! Station file and journey contracts. A host reads the requested public
//! file, supplies catalog hits and current ride observations, and renders
//! localised instructions. Only opened stations are kept (`ways/library.rs`),
//! no journey data.
use crate::formation::berth::{Change, Ride};
use crate::geo::{dist_km, Place};
use crate::station_steps::journey::Journey;
use crate::ways::ride::Rides;
use crate::ways::{get, Load, Record};
use kante_ways::{file, platform_key};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    File(Asset),
    /// Opens a station from its published files and answers its handle.
    Open(Published),
    /// Metres outside of an open station.
    Outside(Spot),
    Endpoint(Evidence),
    Transfer(Box<Transfer>),
    Link(Link),
    /// Whether both vehicles of a change stand at the same track or stop.
    Shared(Change),
    /// Degrees from north, the way a vehicle leaves its stop or arrives there.
    Heading(Ride),
    /// The route a journey's own walk makes in a layout, which has no graph to route on.
    Journey(Box<Journey>),
    /// Which coach to take and by which doors, for trains that follow each other with only a change between.
    Ride(Rides),
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Format {
    Payload,
    Model,
    Solid,
    Layout,
}
/// The texts of a station's two files, or a pack of layouts and which of them.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Published {
    model: Option<String>,
    solid: Option<String>,
    layout: Option<String>,
    key: Option<String>,
}
impl Published {
    fn open(self) -> Result<Value, String> {
        let load = match (self.layout, self.key, self.model) {
            (Some(layout), Some(key), _) => Load::Layout { layout, key },
            (_, _, Some(model)) => Load::Station { model: Record::Text(model), solid: self.solid.map(Record::Text) },
            _ => return Err("no station file".into()),
        };
        Ok(json!(load.open()?))
    }
}

/// A place in the metres of an open station.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Spot {
    station: u64,
    x: f64,
    y: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Asset {
    kind: Format,
    key: Option<String>,
    text: String,
}
impl Asset {
    fn read(self) -> Result<Value, &'static str> {
        let v = file::payload(&self.text)?;
        let key = self.key.as_deref().or_else(|| v["key"].as_str()).unwrap_or_default().to_owned();
        match self.kind {
            Format::Payload => Ok(v),
            Format::Model => file::model(v, &key),
            Format::Solid => file::solid(v, &key),
            Format::Layout => file::layout(v, &key),
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize, Deserialize)]
struct Position {
    lat: f64,
    lon: f64,
}
impl Position {
    fn metres(self, b: Self) -> f64 {
        let place = |p: Self| Place { lat: p.lat, lon: p.lon };
        1000. * dist_km(place(self), place(b))
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
/// A stop as the planner tells it, or a place beside the station.
pub struct Evidence {
    key: Option<String>,
    uic: Option<String>,
    reference: Option<String>,
    sector: Option<String>,
    position: Option<Position>,
    /// The planner's number for the floor, as it tells it.
    level: Option<f64>,
    edge: bool,
    unspecified: bool,
    outside: Option<Position>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Transfer {
    from: Evidence,
    to: Evidence,
    #[serde(default)]
    change: bool,
    #[serde(default)]
    chosen: bool,
    #[serde(default)]
    via: bool,
    user: Option<Position>,
    destination: Option<Position>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Endpoint {
    outside: bool,
    uic: Option<String>,
    reference: Option<String>,
    sector: Option<String>,
    position: Option<Position>,
    /// What signs and the timetable call the floor. Only the model knows which of its floors that is.
    number: Option<f64>,
    spot: bool,
    /// Set for a bay without a number: metres from `position` within which it has to lie.
    tolerance: Option<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Selected {
    key: String,
    from: Endpoint,
    to: Endpoint,
    way_in: bool,
    here: bool,
}
impl Evidence {
    fn model(&self) -> Option<&str> {
        self.key.as_deref().filter(|s| !s.is_empty())
    }
    fn select(self, key: &str) -> Option<Endpoint> {
        if self.model() != Some(key) {
            return Some(Endpoint {
                outside: true,
                uic: None,
                reference: None,
                sector: None,
                position: Some(self.outside?),
                number: None,
                spot: false,
                tolerance: None,
            });
        }
        self.inside()
    }
    fn inside(self) -> Option<Endpoint> {
        let valid = |s: &String| !platform_key(s).is_empty();
        let bay = matches!(self.reference.as_deref().unwrap_or_default().trim(), "" | "-" | "–" | "—");
        let reference = self.reference.filter(valid);
        let sector = self.sector.filter(|s| reference.is_some() && !s.trim().is_empty());
        // A bay is known by its place alone. The centre of a station and an unreadable label say nothing of it.
        let tolerance = match () {
            () if reference.is_some() => None,
            () if !bay || self.position.is_none() => return None,
            () if self.edge => Some(3.),
            () if self.unspecified => Some(0.25),
            () => return None,
        };
        Some(Endpoint {
            outside: false,
            uic: self.uic,
            tolerance,
            spot: reference.is_some() && self.edge && self.position.is_some(),
            reference,
            sector,
            position: self.position,
            number: self.level,
        })
    }
}
impl Transfer {
    fn select(mut self) -> Option<Selected> {
        // Prefer the graph used to board. Two different UICs can share it.
        let key = self.to.model().or_else(|| self.from.model())?.to_owned();
        let here = !self.change && !self.chosen && !self.via && self.user.is_some();
        if here {
            self.from.outside = self.user
        }
        if !self.change {
            self.to.outside = self.destination.or(self.to.outside)
        }
        let from = self.from.select(&key)?;
        let to = self.to.select(&key)?;
        let way_in =
            !self.change && from.outside && from.position.zip(to.position).is_some_and(|(a, b)| a.metres(b) > 500.);
        Some(Selected { key, from, to, way_in, here })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Link {
    engine: Position,
    edge: Position,
    ride: Option<Position>,
    platform: bool,
    place: bool,
    before: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Street {
    join: bool,
    exact: bool,
    outer: Position,
}
impl Link {
    fn assemble(self) -> Street {
        // Do not double back to a superseded platform. Even a very short
        // final link may be the only part of the route that has the door.
        let ride = self.ride.filter(|p| !self.place && p.metres(self.engine) > 5.);
        let outer = ride.unwrap_or(self.engine);
        let join = !self.platform && ((!self.before && self.place) || outer.metres(self.edge) >= 2.);
        Street { join, exact: ride.is_some(), outer }
    }
}

impl Question {
    pub fn answer(self) -> Result<Value, String> {
        Ok(match self {
            Self::File(f) => f.read()?,
            Self::Open(p) => p.open()?,
            Self::Outside(p) => crate::json(get(p.station).map(|m| m.outside(p.x, p.y))),
            Self::Endpoint(e) => crate::json(e.inside()),
            Self::Transfer(t) => crate::json(t.select()),
            Self::Link(l) => crate::json(l.assemble()),
            Self::Shared(c) => c.shared().into(),
            Self::Heading(r) => r.heading().into(),
            Self::Journey(j) => j.route(),
            Self::Ride(r) => crate::json(r.plans()),
        })
    }
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    use serde_json::json;
    json!({"intent":schema_for!(Question),"actions":{
        "file":schema_for!(Value),"open":schema_for!(u64),"outside":schema_for!(Option<f64>),
        "endpoint":schema_for!(Option<Endpoint>),"transfer":schema_for!(Option<Selected>),"link":schema_for!(Street),
        "shared":schema_for!(bool),"heading":schema_for!(Option<f64>),
        "journey":schema_for!(Value),"ride":schema_for!(Vec<crate::ways::ride::Plans>)
    }})
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn ask(v: Value) -> Value {
        serde_json::from_value::<Question>(v).unwrap().answer().unwrap()
    }
    const BERN: [f64; 2] = [46.9488, 7.4391];
    fn at(metres: f64) -> Value {
        json!({"lat": BERN[0] + metres / 111_195., "lon": BERN[1]})
    }

    #[test]
    fn a_transfer_uses_one_graph_and_only_edge_positions_pin_a_platform() {
        let pick = |from: &Value, to: &Value| ask(json!({"transfer":{"from":from,"to":to,"change":true}}));
        let platform = json!({"key":"bern","uic":"8507000","reference":"7","position":at(0.)});
        let spot = json!({"key":"bern","uic":"8507000","reference":"8","sector":"A","position":at(0.),"edge":true});
        let bay = json!({"key":"bern","reference":"–","position":at(0.),"edge":true});
        let outside = json!({"outside":at(900.)});
        let r = pick(&spot, &platform);
        assert_eq!((&r["key"], &r["from"]["spot"], &r["to"]["spot"]), (&json!("bern"), &json!(true), &json!(false)));
        assert_eq!((&r["from"]["reference"], &r["from"]["sector"]), (&json!("8"), &json!("A")));
        let r = pick(&outside, &bay);
        assert_eq!((&r["from"]["outside"], &r["to"]["outside"]), (&json!(true), &json!(false)));
        assert_eq!((&r["from"]["position"], &r["to"]["reference"]), (&at(900.), &Value::Null));
        // The graph used to board wins. The other stop is then only a street point.
        let tram = json!({"key":"tram","reference":"1","outside":at(300.)});
        let r = pick(&tram, &spot);
        assert_eq!(
            (&r["key"], &r["from"]["outside"], &r["from"]["reference"]),
            (&json!("bern"), &json!(true), &Value::Null)
        );
        assert!(pick(&platform, &json!({"key":"tram","reference":"1"})).is_null());
        assert!(pick(&outside, &outside).is_null());
        assert!(pick(&outside, &json!({"key":"bern"})).is_null());
    }

    #[test]
    fn a_walk_starts_with_the_user_unless_a_start_was_chosen() {
        let go = |more: Value| {
            let mut t = json!({"user":at(700.),"destination":at(-50.),
                "from":{"outside":at(100.)},"to":{"key":"bern","reference":"7","position":at(0.)}});
            t.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            let r = ask(json!({ "transfer": t }));
            (r["from"]["position"].clone(), r["here"] == true, r["wayIn"] == true)
        };
        assert_eq!(go(json!({})), (at(700.), true, true));
        assert_eq!(go(json!({"user":at(400.)})), (at(400.), true, false));
        assert_eq!(go(json!({"chosen":true})), (at(100.), false, false));
        assert_eq!(go(json!({"via":true})), (at(100.), false, false));
        assert_eq!(go(json!({"change":true})), (at(100.), false, false));
    }

    #[test]
    fn only_a_located_bay_can_match_without_a_number() {
        let end = |v: Value| ask(json!({ "endpoint": v }));
        let e = end(json!({"reference":"3","level":-1,"sector":" ","position":at(4.)}));
        assert_eq!((&e["reference"], &e["position"], &e["number"]), (&json!("3"), &at(4.), &json!(-1.)));
        assert!(e["sector"].is_null() && e["tolerance"].is_null());
        assert_eq!(end(json!({"position":at(0.),"edge":true}))["tolerance"], 3.);
        assert_eq!(end(json!({"reference":"-","position":at(0.),"unspecified":true}))["tolerance"], 0.25);
        // A station centre and an unreadable label must never stand in for a bay.
        assert!(end(json!({"position":at(0.)})).is_null());
        assert!(end(json!({"position":at(0.),"edge":true,"reference":"?"})).is_null());
        assert!(end(json!({"edge":true})).is_null());
    }

    #[test]
    fn links_keep_doors_and_do_not_double_back_to_old_platforms() {
        let link = |platform, place, before, edge: f64, ride: Option<f64>| {
            let r = ask(json!({"link":{"platform":platform,"place":place,"before":before,
                "engine":at(0.),"edge":at(edge),"ride":ride.map(at)}}));
            (r["join"] == true, r["exact"] == true)
        };
        assert_eq!(link(false, false, true, 2.1, Some(4.9)), (true, false));
        assert_eq!(link(false, false, true, 6.1, Some(5.1)), (false, true));
        assert_eq!(link(false, false, true, 1.9, None), (false, false));
        // The last link of a trip can carry only the door. The first one cannot.
        assert_eq!(link(false, true, false, 0., Some(20.)), (true, false));
        assert_eq!(link(false, true, true, 0., Some(20.)), (false, false));
        assert_eq!(link(true, true, false, 20., None), (false, false));
    }
}
