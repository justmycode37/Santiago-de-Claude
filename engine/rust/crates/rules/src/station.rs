//! Station file and journey contracts. A host reads the requested public
//! file, supplies catalog hits and current ride observations, and renders
//! localised instructions. Neither files nor journey data are retained here.
use crate::geo::{dist_km, Place};
use kante_ways::{file, platform_key};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    File(Asset),
    Numbers(bool),
    Transfer(Box<Transfer>),
    Link(Link),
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
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Asset {
    kind: Format,
    key: Option<String>,
    text: String,
}
impl Asset {
    fn read(self) -> Result<String, &'static str> {
        let v = file::payload(&self.text)?;
        let key = self.key.as_deref().or_else(|| v["key"].as_str()).unwrap_or_default().to_owned();
        let value = match self.kind {
            Format::Payload => v,
            Format::Model => file::model(v, &key)?,
            Format::Solid => file::solid(v, &key)?,
            Format::Layout => file::layout(v, &key)?,
        };
        Ok(value.to_string())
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
struct Evidence {
    key: Option<String>,
    uic: Option<String>,
    reference: Option<String>,
    sector: Option<String>,
    position: Option<Position>,
    level: Option<f64>,
    edge: bool,
    mapped_ref: Option<String>,
    mapped: Option<Position>,
    mapped_level: Option<f64>,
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
    level: Option<f64>,
    spot: bool,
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
                level: None,
                spot: false,
            });
        }
        let valid = |s: &String| !platform_key(s).is_empty();
        let reference = self.reference.filter(valid).or_else(|| self.mapped_ref.filter(valid));
        let position = self.mapped.or(self.position);
        if reference.is_none() && position.is_none() {
            return None;
        }
        Some(Endpoint {
            outside: false,
            uic: self.uic,
            spot: reference.is_some() && self.edge && position.is_some(),
            reference,
            sector: self.sector.filter(|s| !s.trim().is_empty()),
            position,
            level: self.mapped_level.or(self.level),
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
            Self::File(f) => json!(f.read()?),
            Self::Numbers(all) => json!(if all { file::numbering() } else { json!({}) }.to_string()),
            Self::Transfer(t) => crate::json(t.select()),
            Self::Link(l) => crate::json(l.assemble()),
        })
    }
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Question),"actions":{
        "file":schema_for!(String),"numbers":schema_for!(String),
        "transfer":schema_for!(Option<Selected>),"link":schema_for!(Street)
    }})
}
