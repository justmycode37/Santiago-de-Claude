//! One way in for all apps: a word that says what is asked, and JSON in and out. The iPhone and Android come through the
//! engine's library, the website through WebAssembly. docs/ar-matching.md lists what can be asked.
//!
//! It keeps what is made ready once (the stops around, the country's stops, the departures), so a picture brings only its text.

use crate::display::{compare, observe, Board, Departure, Number, Observation, Reading, Shows, Vehicle};
use crate::sign::{reach, read, By, Country, Here, Hit, Nearby, Service, SignRead, Stop};
use crate::{Area, Seen};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

/// What was made ready, for one camera.
#[derive(Default)]
pub struct Door {
    nearby: Nearby,
    country: Option<Country>,
    board: Option<Board>,
}

/// x, y, width, height: shares of the picture from its top left.
type Box4 = [f64; 4];
/// A text, how sure the reader is of it, and its box.
#[derive(Deserialize, Serialize)]
struct Text(String, f64, f64, f64, f64, f64);

impl From<Text> for Seen {
    fn from(Text(text, score, x, y, w, h): Text) -> Self {
        Self { text, score, at: Area::new(x, y, w, h) }
    }
}
impl From<&Seen> for Text {
    fn from(s: &Seen) -> Self {
        Self(s.text.clone(), s.score, s.at.x, s.at.y, s.at.w, s.at.h)
    }
}
fn area([x, y, w, h]: Box4) -> Area {
    Area::new(x, y, w, h)
}
fn sides(a: &Area) -> Box4 {
    [a.x, a.y, a.w, a.h]
}

#[derive(Deserialize)]
struct Accuracy {
    accuracy: f64,
}

#[derive(Deserialize)]
struct Stops {
    stops: Vec<StopIn>,
}
#[derive(Deserialize)]
struct StopIn {
    name: String,
    distance: f64,
    #[serde(default)]
    edges: Vec<String>,
    #[serde(default)]
    services: Vec<ServiceIn>,
}
#[derive(Deserialize)]
struct ServiceIn {
    edge: Option<usize>,
    #[serde(default)]
    lines: Vec<String>,
    #[serde(default)]
    destinations: Vec<String>,
}
impl From<StopIn> for Stop {
    fn from(s: StopIn) -> Self {
        let service = |s: ServiceIn| Service { edge: s.edge, lines: s.lines, destinations: s.destinations };
        Self {
            name: s.name,
            distance: s.distance,
            edges: s.edges,
            services: s.services.into_iter().map(service).collect(),
        }
    }
}

#[derive(Deserialize)]
struct CountryIn {
    names: Vec<String>,
    /// Longitude and latitude of each, one after the other.
    at: Vec<f64>,
}

#[derive(Deserialize)]
struct SignIn {
    texts: Vec<Text>,
    /// The picture's width by its height.
    aspect: f64,
    /// Longitude and latitude; none: not known.
    position: Option<(f64, f64)>,
    likely: Option<usize>,
}

#[derive(Deserialize)]
struct DeparturesIn {
    departures: Vec<DepartureIn>,
    wanted: Option<usize>,
    #[serde(default)]
    before: Vec<String>,
}
#[derive(Deserialize)]
struct DepartureIn {
    line: String,
    destination: String,
    #[serde(default)]
    vias: Vec<String>,
}
impl DeparturesIn {
    fn board(self) -> (Board, usize) {
        let departure = |d: DepartureIn| Departure { line: d.line, destination: d.destination, vias: d.vias };
        let all: Vec<Departure> = self.departures.into_iter().map(departure).collect();
        (Board::new(&all, self.wanted, &self.before), all.len())
    }
}

#[derive(Deserialize)]
struct VehicleIn {
    texts: Vec<Text>,
    vehicle: Box4,
    score: f64,
    #[serde(default)]
    others: Vec<Box4>,
}
#[derive(Deserialize)]
struct SeenIn {
    texts: Vec<Text>,
    quality: f64,
}

fn hit(h: &Hit) -> Value {
    json!({ "stop": h.stop, "score": h.score, "distinctive": h.distinctive, "at": sides(&h.at), "name": h.name })
}

fn sign(r: &SignRead) -> Value {
    let edge = r.edge.as_ref().map(|e| {
        let by = match &e.by {
            By::Label => None,
            By::Destination(to) => Some(to),
        };
        json!({ "edge": e.edge, "destination": by, "maybe": e.maybe })
    });
    json!({
        "stop": r.stop.as_ref().map(hit),
        "sure": r.sure,
        "others": r.others.iter().map(hit).collect::<Vec<_>>(),
        "plate": r.plate.as_ref().map(sides),
        "edge": edge,
        "lines": r.lines,
        "elsewhere": r.elsewhere.as_ref().map(|e| json!({ "hit": hit(&e.hit), "distance": e.distance })),
    })
}

/// `departures`: a list for each display, of all departures that have it.
fn reading(r: &Reading) -> Value {
    let (shows, departures) = match &r.shows {
        Shows::Nothing => ("nothing", vec![]),
        Shows::OutOfService => ("outOfService", vec![]),
        Shows::One(one) if one.wanted => ("wanted", vec![&one.departures]),
        Shows::One(one) => ("other", vec![&one.departures]),
        Shows::NotWanted(all) => ("other", all.iter().collect()),
        Shows::EndsBefore(_) => ("other", vec![]),
        Shows::Unlisted => ("unlisted", vec![]),
        Shows::Unclear => ("unclear", vec![]),
    };
    let mut out = json!({ "shows": shows, "sure": r.sure, "departures": departures });
    match &r.shows {
        Shows::One(one) => {
            out["endsBefore"] = json!(one.ends_before);
            out["number"] = json!(match one.number {
                Number::Same => "same",
                Number::LooksSame => "looksSame",
                Number::NotRead => "notRead",
                Number::Other => "other",
            });
            out["destination"] = json!(one.destination);
            out["text"] = json!(one.text);
        }
        Shows::EndsBefore(stop) => out["endsBefore"] = json!(stop),
        _ => {}
    }
    out
}

fn parse<T: DeserializeOwned>(data: &[u8]) -> Result<T, String> {
    serde_json::from_slice(data).map_err(|e| e.to_string())
}

impl Door {
    /// The answer as JSON; `{"error": …}` where the question is no good.
    pub fn ask(&mut self, what: &str, data: &[u8]) -> String {
        self.answer(what, data).unwrap_or_else(|why| json!({ "error": why })).to_string()
    }

    fn answer(&mut self, what: &str, data: &[u8]) -> Result<Value, String> {
        Ok(match what {
            "reach" => json!({ "metres": reach(parse::<Accuracy>(data)?.accuracy) }),
            "stops" => {
                let stops: Vec<Stop> = parse::<Stops>(data)?.stops.into_iter().map(Stop::from).collect();
                self.nearby = Nearby::new(&stops);
                json!({})
            }
            "country" => {
                let all: CountryIn = parse(data)?;
                if all.at.len() != 2 * all.names.len() {
                    return Err("not a place for each name".into());
                }
                let places = all.at.chunks_exact(2).map(|p| (p[0], p[1]));
                self.country = Some(Country::new(all.names.iter().map(String::as_str).zip(places)));
                json!({})
            }
            "sign" => {
                let q: SignIn = parse(data)?;
                let texts: Vec<Seen> = q.texts.into_iter().map(Seen::from).collect();
                let here = match q.position {
                    Some(position) => Here::At { position, nearby: &self.nearby, likely: q.likely },
                    None => Here::Unknown,
                };
                sign(&read(&texts, q.aspect, here, self.country.as_ref()))
            }
            "departures" => {
                let (board, len) = parse::<DeparturesIn>(data)?.board();
                let displays = board.displays(len);
                self.board = Some(board);
                json!({ "displays": displays })
            }
            "display" => {
                let q: VehicleIn = parse(data)?;
                let texts: Vec<Seen> = q.texts.into_iter().map(Seen::from).collect();
                let others: Vec<Area> = q.others.into_iter().map(area).collect();
                let seen = observe(&texts, Vehicle { at: area(q.vehicle), score: q.score }, &others);
                json!({ "texts": seen.texts.iter().map(Text::from).collect::<Vec<_>>(), "quality": seen.quality })
            }
            "compare" => {
                let q: SeenIn = parse(data)?;
                let board = self.board.as_ref().ok_or("no departures given")?;
                let texts = q.texts.into_iter().map(Seen::from).collect();
                reading(&compare(&Observation { texts, quality: q.quality }, board))
            }
            _ => return Err(format!("{what}: not known")),
        })
    }
}
