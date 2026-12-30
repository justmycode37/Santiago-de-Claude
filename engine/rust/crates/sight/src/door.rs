//! What the apps ask, as JSON: a word that says what, and what goes with it (docs/ar-matching.md). They come through the one door to
//! all shared rules, `crates/rules`.
//!
//! It keeps what is made ready once (the stops around, the country's stops, the departures), so a picture brings only its text.

use crate::boarding::Boarding;
use crate::display::{compare, observe, Board, Departure, Number, Observation, Reading, Shows, Vehicle};
use crate::follow::Tracker;
use crate::sign::{reach, read, By, Country, Here, Hit, Nearby, Service, SignRead, Stop};
use crate::{history, scan};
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
    displays: Vec<Option<String>>,
    tracker: Tracker,
    signs: history::History,
    boarding: Boarding,
    raw: bool,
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
    boarding: Option<Boarding>,
    at: Option<f64>,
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

#[derive(Deserialize)]
struct Detection {
    #[serde(rename = "box")]
    bounds: Box4,
    score: f64,
}
#[derive(Deserialize)]
struct Shift {
    dx: f64,
    dy: f64,
}
#[derive(Deserialize)]
struct Frame {
    at: f64,
    dets: Vec<Detection>,
    shift: Option<Shift>,
    pan: Option<f64>,
    #[serde(default)]
    raw: bool,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Words {
    at: f64,
    captured_at: f64,
    texts: Vec<Text>,
    #[serde(default)]
    remember: bool,
    region: Option<Box4>,
}
#[derive(Deserialize)]
struct Clock {
    at: f64,
}
#[derive(Deserialize)]
struct Target {
    at: f64,
    road: bool,
}

#[derive(Deserialize)]
struct Picture {
    at: f64,
    seen: SeenIn,
}
#[derive(Deserialize)]
struct Window {
    at: f64,
    pictures: Vec<Picture>,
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
fn reading(r: &Reading, order: Option<(&Boarding, f64)>) -> Value {
    let (shows, mut departures) = match &r.shows {
        Shows::Nothing => ("nothing", vec![]),
        Shows::OutOfService => ("outOfService", vec![]),
        Shows::One(one) if one.wanted => ("wanted", vec![&one.departures]),
        Shows::One(one) => ("other", vec![&one.departures]),
        Shows::NotWanted(all) => ("other", all.iter().collect()),
        Shows::EndsBefore(_) => ("other", vec![]),
        Shows::Unlisted => ("unlisted", vec![]),
        Shows::Unclear => ("unclear", vec![]),
    };
    if let Some((board, now)) = order {
        departures.sort_by_key(|group| std::cmp::Reverse(board.rank(group, now)));
    }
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
    fn snapshot(&self, now: Option<f64>) -> Value {
        let alone = self.board.as_ref().is_none_or(|b| b.alone);
        let mut tracks: Vec<_> = self
            .tracker
            .tracks
            .iter()
            .map(|t| {
                let mut out = json!({"id":t.id,"index":t.index});
                if now.is_some() {
                    out["kind"] = json!("none");
                }
                if t.contains {
                    out["reason"] = json!("box_holds_another");
                    return out;
                }
                let a = t.evidence.answer(alone);
                if let Some(r) = a.reading {
                    if let Some(at) = now {
                        if at > a.until {
                            out["reason"] = json!("expired");
                            return out;
                        }
                        let (kind, why) = self.boarding.verdict(&r.shows, a.frames, at);
                        out["kind"] = json!(kind);
                        out["reason"] = json!(why);
                    }
                    out["answer"] = reading(r, now.map(|at| (&self.boarding, at)));
                    out["frames"] = json!(a.frames);
                    out["until"] = json!(a.until);
                } else {
                    out["reason"] = json!(a.reason);
                    if self.raw && matches!(a.reason, "display_unreadable" | "insufficient_temporal_evidence") {
                        if let Some((until, raw)) = t.evidence.raw() {
                            if now.is_some_and(|at| at <= until) {
                                out["kind"] = json!("neutral");
                            }
                            out["raw"] = json!(raw);
                            out["until"] = json!(until);
                        }
                    }
                }
                out
            })
            .collect();
        if now.is_some() && tracks.iter().filter(|t| t["kind"] == "green").count() > 1 {
            for t in tracks.iter_mut().filter(|t| t["kind"] == "green") {
                t["kind"] = json!("neutral");
                t["reason"] = json!("multiple_matching_vehicles");
            }
        }
        json!({ "tracks": tracks, "gyro": self.tracker.gyro, "visibleUntil": self.tracker.visible_until() })
    }

    /// The answer, or why the question is no good.
    pub fn ask(&mut self, what: &str, data: &[u8]) -> Result<Value, String> {
        Ok(match what {
            "accumulate" => self.signs.accumulate(parse(data)?),
            "clearSigns" => {
                self.signs = history::History::default();
                json!({})
            }
            "cameraSign" => history::capture(parse(data)?),
            "pendingSigns" => history::pending(parse(data)?),
            "repeatSign" => history::repeat(parse(data)?),
            "rank" => scan::rank(parse(data)?),
            "inspect" => scan::inspect(parse(data)?),
            "standing" => scan::standing(parse(data)?),
            "photos" => scan::photos(parse(data)?),
            "route" => scan::route(parse(data)?),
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
                let places = all.at.as_chunks::<2>().0.iter().map(|p| (p[0], p[1]));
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
                let mut q: DeparturesIn = parse(data)?;
                let mut boarding = q.boarding.take().unwrap_or_default();
                let wanted = q.wanted;
                let at = q.at;
                let (board, len) = q.board();
                let displays = board.displays(len);
                if let Some(at) = at {
                    self.tracker.board(&board, &self.displays, &displays, at);
                } else {
                    self.tracker = Tracker::default();
                }
                boarding.prepare(&displays, wanted);
                self.boarding = boarding;
                self.board = Some(board);
                self.displays = displays;
                let mut out = self.snapshot(None);
                out["displays"] = json!(self.displays);
                out["canBoard"] = json!(self.boarding.blocked.is_none());
                out
            }
            "labels" => {
                let at = parse::<Clock>(data)?.at;
                if self.tracker.visible_until().is_some_and(|until| at <= until) {
                    self.snapshot(Some(at))
                } else {
                    json!({"tracks":[]})
                }
            }
            "frame" => {
                let q: Frame = parse(data)?;
                let vehicles: Vec<_> =
                    q.dets.into_iter().map(|d| Vehicle { at: area(d.bounds), score: d.score }).collect();
                if vehicles.iter().any(|v| !v.at.is_real()) {
                    return Err("invalid vehicle box".into());
                }
                self.raw = q.raw;
                self.tracker.frame(q.at, &vehicles, q.shift.map_or([0.0; 2], |s| [s.dx, s.dy]), q.pan);
                self.snapshot(None)
            }
            "words" => {
                let q: Words = parse(data)?;
                let board = self.board.as_ref().ok_or("no departures given")?;
                let texts: Vec<_> = q.texts.into_iter().map(Seen::from).collect();
                self.tracker.words(board, &texts, q.captured_at, q.at, q.remember, q.region.map(area));
                self.snapshot(None)
            }
            "target" => {
                let q: Target = parse(data)?;
                json!({"index":self.tracker.target(q.at,q.road)})
            }
            "reset" => {
                self.tracker = Tracker::default();
                json!({})
            }
            "display" => {
                let q: VehicleIn = parse(data)?;
                let texts: Vec<Seen> = q.texts.into_iter().map(Seen::from).collect();
                let others: Vec<Area> = q.others.into_iter().map(area).collect();
                let seen = observe(&texts, Vehicle { at: area(q.vehicle), score: q.score }, &others);
                json!({ "texts": seen.texts.iter().map(Text::from).collect::<Vec<_>>(), "quality": seen.quality })
            }
            "consensus" => {
                let q: Window = parse(data)?;
                let board = self.board.as_ref().ok_or("no departures given")?;
                let pics = q.pictures.into_iter().map(|p| {
                    (
                        p.at,
                        Observation {
                            texts: p.seen.texts.into_iter().map(Seen::from).collect(),
                            quality: p.seen.quality,
                        },
                    )
                });
                crate::follow::consensus(board, q.at, pics)
                    .map_or_else(|| json!({}), |(r, n)| json!({"answer":reading(&r, None),"frames":n}))
            }
            "compare" => {
                let q: SeenIn = parse(data)?;
                let board = self.board.as_ref().ok_or("no departures given")?;
                let texts = q.texts.into_iter().map(Seen::from).collect();
                reading(&compare(&Observation { texts, quality: q.quality }, board), None)
            }
            _ => return Err(format!("{what}: not known")),
        })
    }
}
