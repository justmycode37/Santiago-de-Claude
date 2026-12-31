//! What a host asks about rails in tunnels (kante-tunnel) that it draws in a world of its own: the vehicles of the fleet
//! and the journey's line know theirs by themselves.
use crate::geo::{Line, Place};
use crate::vehicle_map::body;
use kante_tunnel::{Ends, Net, Point, Rails, Track, Tunnel};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

fn point(p: Place) -> Point {
    [p.lon, p.lat]
}
/// Metres of a line from where to where it is in a tunnel.
pub fn along(line: &Line, track: Track) -> Vec<[f64; 2]> {
    let path: Vec<_> = line.points.iter().map(|p| point(*p)).collect();
    let along: Vec<_> = line.cum.iter().map(|km| km * 1000.).collect();
    Rails::all().tunnels(&path, &along, track)
}
pub fn is_along([a, b]: [Place; 2], track: Track) -> bool {
    Rails::all().is_along(point(a), point(b), track)
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    /// Whether what lies from each place to the other of its number is along a tunnel.
    Along(Along),
    /// From where to where a way of `vehicle_map`'s `register` is in tunnels, metres; null: it is not kept any more.
    Way(Way),
    /// The mouths of the tunnel a place is in; null outside of all.
    Portals(Spot),
    /// How high the rails lie at a place, by the heights before all of its mouths.
    Height(Height),
    /// The same of a way that is known from one end of the tunnel to the other.
    Depth(Depth),
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Along {
    /// `kante.v1.Mode`
    mode: i32,
    from: Vec<Place>,
    to: Vec<Place>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Way {
    id: u32,
    mode: i32,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Spot {
    mode: i32,
    at: Place,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Mouths {
    /// Stays the same, as does the order of its mouths.
    tunnel: u32,
    portals: Vec<Mouth>,
}
/// Where to take the height of the way before a mouth.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Mouth {
    at: Place,
    /// The way out there, east and north.
    toward: Vec<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Height {
    mode: i32,
    at: Place,
    portals: Vec<f64>,
    /// The land's over it, where that is known.
    ground: Option<f64>,
    /// Metres behind a mouth that the host draws open.
    #[serde(default)]
    open: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Depth {
    /// Metres of the way, and the ground there.
    along: Vec<f64>,
    ground: Vec<Option<f64>>,
    /// Whether it comes out at its beginning, and at its end.
    mouths: Vec<bool>,
    /// How high the way before those is, where that is not the ground.
    #[serde(default)]
    ways: Vec<Option<f64>>,
    #[serde(default)]
    open: f64,
    /// So many metres along, and the ground over each.
    at: Vec<f64>,
    over: Vec<Option<f64>>,
}
impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Along(Along { mode, from, to }) => {
                let track = Track::of(mode);
                json!(from
                    .into_iter()
                    .zip(to)
                    .map(|(a, b)| track.is_some_and(|t| is_along([a, b], t)))
                    .collect::<Vec<_>>())
            }
            Self::Way(Way { id, mode }) => json!(body::tunnels(id as usize, Track::of(mode))),
            Self::Portals(Spot { mode, at }) => {
                json!(Track::of(mode).and_then(|t| Net::all(t).portals(point(at))).map(|(tunnel, portals)| Mouths {
                    tunnel: tunnel as u32,
                    portals: portals
                        .iter()
                        .map(|p| Mouth { at: Place { lat: p.at[1], lon: p.at[0] }, toward: p.toward.to_vec() })
                        .collect(),
                }))
            }
            Self::Height(Height { mode, at, portals, ground, open }) => {
                json!(Track::of(mode).and_then(|t| Net::all(t).height(point(at), &portals, ground, open)))
            }
            Self::Depth(Depth { along, ground, mouths, ways, open, at, over }) => {
                let end = |i: usize| mouths.get(i) == Some(&true);
                let way = |i: usize| ways.get(i).copied().flatten();
                let ends = Ends { mouths: [end(0), end(1)], ways: [way(0), way(1)], open };
                json!(Tunnel::new(along, &ground, ends).map(|t| at
                    .into_iter()
                    .zip(over)
                    .map(|(s, ground)| t.at(s, ground))
                    .collect::<Vec<_>>()))
            }
        }
    }
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Question),"actions":{
        "along":schema_for!(Vec<bool>),"way":schema_for!(Option<Vec<[f64; 2]>>),
        "portals":schema_for!(Option<Mouths>),
        "height":schema_for!(Option<f64>),"depth":schema_for!(Option<Vec<f64>>)
    }})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let out: Value = serde_json::from_str(&crate::answer(&json!({"tunnels":q}).to_string())).unwrap();
        assert!(out.get("wrong").is_none(), "{out}");
        out["is"].clone()
    }

    #[test]
    fn a_host_learns_where_to_look_and_then_how_deep() {
        // (the IC5 leaves Zürich below the main station)
        let way = crate::geo::decode("m}d`Hccas@j@oCjHaa@");
        let line = Line::new(way);
        let bored = along(&line, Track::Train)[0];
        let place = |m: f64| line.at_km(m / 1000.).unwrap();
        let (at, next) = (place((bored[0] + bored[1]) / 2.), place((bored[0] + bored[1]) / 2. + 10.));
        assert_eq!(ask(json!({"along":{"mode":1,"from":[at],"to":[next]}})), json!([true]));
        assert_eq!(ask(json!({"along":{"mode":3,"from":[at],"to":[next]}})), json!([false]));

        let found = ask(json!({"portals":{"mode":1,"at":at}}));
        let portals = found["portals"].as_array().unwrap_or_else(|| panic!("{found}"));
        assert!(!portals.is_empty() && found["tunnel"].is_u64(), "{found}");
        let height = |ground: Value, open: f64| {
            let heights = vec![400.; portals.len()];
            ask(json!({"height":{"mode":1,"at":at,"portals":heights,"ground":ground,"open":open}}))
        };
        let [deep, under, open] = [height(json!(null), 0.), height(json!(390.), 0.), height(json!(null), 1e6)];
        assert!((387.9..400.).contains(&deep.as_f64().unwrap()), "{deep}");
        assert!(under.as_f64().unwrap() < 390., "{under}");
        assert!((open.as_f64().unwrap() - 400.).abs() < 1e-6, "{open}");
        for q in [json!({"mode":3,"at":at}), json!({"mode":1,"at":[46., 7.]})] {
            assert!(ask(json!({ "portals": q })).is_null());
        }
        assert!(ask(json!({"height":{"mode":1,"at":at,"portals":[]}})).is_null());
    }

    #[test]
    fn a_way_that_is_known_to_both_ends_goes_as_deep() {
        let q = |ground: Value| {
            ask(
                json!({"depth":{"along":[0, 500, 1000],"ground":ground,"mouths":[true, true],"at":[0, 500],"over":[500, null]}}),
            )
        };
        assert_eq!(q(json!([500, 900, 520])), json!([500., 498.]));
        assert!(q(json!([null, null, null])).is_null());
    }
}
