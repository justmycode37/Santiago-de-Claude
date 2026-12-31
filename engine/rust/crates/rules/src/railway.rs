//! Survey graphs live for the lifetime of their native owner or web tile set.
//! Every query takes a short-lived Arc so matching and height sampling can run concurrently.
mod geometry;
mod levels;
mod matcher;
mod placement;
mod profile;
mod routing;
mod survey;
#[cfg(test)]
mod tests;
mod ways;

use geometry::{Line, Point};
use routing::{Part, Track};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    any::Any,
    collections::HashMap,
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc, LazyLock, Mutex,
    },
};
use survey::{Graph, Platforms};
use ways::{Ride, Session, StopTimes, Vehicle, Way};

type Resource = Arc<dyn Any + Send + Sync>;
static STORE: LazyLock<Mutex<HashMap<u32, Resource>>> = LazyLock::new(Mutex::default);
fn save(value: impl Any + Send + Sync) -> u32 {
    static NEXT: AtomicU32 = AtomicU32::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    STORE.lock().unwrap_or_else(|e| e.into_inner()).insert(id, Arc::new(value));
    id
}
fn get<T: Any + Send + Sync>(id: u32) -> Option<Arc<T>> {
    STORE.lock().ok()?.get(&id)?.clone().downcast().ok()
}
fn platforms(id: Option<u32>) -> Arc<Platforms> {
    id.and_then(get).unwrap_or_default()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Question(Box<Request>);
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Request {
    Speeds {
        file: String,
        points: usize,
    },
    Surveys {
        id: u32,
        speeds: Option<u32>,
        step: f64,
        lines: Vec<Line>,
    },
    Station(levels::Model),
    Sight(levels::Sight),
    Profile {
        id: Option<u32>,
        line: Line,
        step: f64,
        mode: i32,
        tunnels: Option<Vec<bool>>,
        gaps: Option<Vec<bool>>,
    },
    Open {
        files: Vec<String>,
        ids: Option<bool>,
    },
    Platforms {
        file: String,
        points: Option<usize>,
        lines: Option<usize>,
    },
    Lookup {
        id: u32,
        point: Point,
    },
    Release(u32),
    Session {},
    Keep {
        id: u32,
        since: i64,
        most: Option<usize>,
    },
    Count(u32),
    Near {
        id: u32,
        point: Point,
        room: f64,
        toward: Option<Point>,
    },
    Samples {
        id: u32,
        line: usize,
    },
    Trace {
        id: u32,
        point: Point,
        toward: Point,
        reach: f64,
    },
    Match {
        id: u32,
        line: Line,
        mode: i32,
        start: Option<Point>,
    },
    Beyond {
        id: u32,
        pts: Vec<Point>,
    },
    Track {
        id: u32,
        platforms: Option<u32>,
        stop: Point,
        parts: Vec<Part>,
        side: usize,
    },
    Align {
        line: Line,
        from: Option<Track>,
        to: Option<Track>,
    },
    Assign {
        session: u32,
        platforms: Option<u32>,
        turn: i64,
        hops: Vec<StopTimes>,
    },
    Path {
        id: u32,
        session: u32,
        turn: i64,
        mode: i32,
        way: Way,
        start: Option<Point>,
    },
    Vehicles {
        id: u32,
        session: u32,
        platforms: Option<u32>,
        turn: i64,
        hops: Vec<Vehicle>,
    },
    Rides {
        id: u32,
        platforms: Option<u32>,
        rides: Vec<Ride>,
    },
    /// The vehicles of an answer on their tracks: ways for the records of the shared fleet. The lines stay here.
    /// `speeds`: with them trains run as fast as each line lets them, where the graph does not know that itself.
    Place {
        id: u32,
        session: u32,
        platforms: Option<u32>,
        speeds: Option<u32>,
        rows: Vec<placement::Row>,
    },
    /// The same tracks for the vehicle somebody sits in: its hops with the `survey` that its rules (`own`) take.
    /// `linked`: they follow each other, as those of a planned ride do. `berths`: the session of `assign`, where it is
    /// another one.
    Own {
        id: u32,
        session: u32,
        berths: Option<u32>,
        platforms: Option<u32>,
        speeds: Option<u32>,
        rides: Vec<(String, crate::own::hop::Hop)>,
        #[serde(default)]
        linked: bool,
    },
    /// A piece of such a ride as the fleet is told of it. Null where it was laid on nothing.
    Ridden(Box<crate::own::hop::Hop>),
}
impl Question {
    pub(super) fn answer(self) -> Value {
        self.0.run().unwrap_or(Value::Null)
    }
}
impl Request {
    fn run(self) -> Option<Value> {
        let graph = get::<Graph>;
        let session = get::<Mutex<Session>>;
        Some(match self {
            Self::Speeds { file, points } => json!(save(survey::speeds(file, points)?)),
            Self::Surveys { id, speeds, step, lines } => {
                let g = graph(id)?;
                let told = speeds.and_then(get::<Vec<u8>>);
                let speeds = told.as_deref().or(g.speeds.as_ref()).map_or(&[][..], Vec::as_slice);
                Value::Array(
                    lines
                        .into_iter()
                        .map(|l| {
                            let (sea, limits) = profile::Profile::survey(l, &g, speeds, step)?;
                            Some(json!({"sea":sea,"limits":limits}))
                        })
                        .map(Option::unwrap_or_default)
                        .collect(),
                )
            }
            Self::Station(model) => json!(levels::open(model)?),
            Self::Sight(sight) => json!(levels::classify(sight)?),
            Self::Profile { id, line, step, mode, tunnels, gaps } => {
                let mut out = profile::Profile::sample(line.checked()?, step)?;
                if let Some(id) = id {
                    out.match_heights(graph(id)?.as_ref(), mode, step, tunnels.as_deref(), gaps.as_deref());
                }
                json!(out)
            }
            Self::Open { files, ids } => {
                let g = Graph::load(files)?;
                let mut result = json!({"count":g.ids.len(),"points":g.count()});
                if ids.unwrap_or(true) {
                    result["ids"] = json!(g.ids);
                }
                result["id"] = json!(save(g));
                result
            }
            Self::Platforms { file, points, lines } => json!(save(Platforms::load(file, points, lines)?)),
            Self::Lookup { id, point } => json!(get::<Platforms>(id)?.get(point)),
            Self::Release(id) => json!(STORE.lock().ok()?.remove(&id).is_some()),
            Self::Session {} => json!(save(Mutex::new(Session::default()))),
            Self::Keep { id, since, most } => json!(session(id)?.lock().ok()?.keep(since, most)),
            Self::Count(id) => json!(session(id)?.lock().ok()?.count()),
            Self::Near { id, point, room, toward } => {
                let near = graph(id)?.near(point, room);
                Value::Array(
                    near.iter()
                        .map(|p| {
                            let mut v = json!(p);
                            v["along"] =
                                json!(toward.filter(|d| d.norm() > 0.).map_or(1., |d| p.toward.dot(d.unit()).abs()));
                            v
                        })
                        .collect(),
                )
            }
            Self::Trace { id, point, toward, reach } => json!(graph(id)?.trace(point, toward, reach)?),
            Self::Samples { id, line } => {
                let g = graph(id)?;
                g.ids.get(line)?;
                json!({"points":g.samples(line),"kind":g.kind(line)})
            }
            Self::Match { id, line, mode, start } => json!(graph(id)?.match_line(&line.checked()?, mode, start)),
            Self::Beyond { id, pts } => {
                let (pts, ends) = graph(id)?.beyond(&pts);
                json!({"pts":pts,"ends":ends})
            }
            Self::Track { id, platforms: p, stop, parts, side } => {
                json!(graph(id)?.track(stop, &parts, side, &platforms(p)))
            }
            Self::Align { line, from, to } => json!(routing::align(&line.checked()?, from.as_ref(), to.as_ref())),
            Self::Assign { session: id, platforms: p, turn, hops } => {
                json!(session(id)?.lock().ok()?.assign(&hops, p.and_then(get).as_deref(), turn))
            }
            Self::Path { id, session: s, turn, mode, way, start } => {
                json!(session(s)?.lock().ok()?.path(graph(id)?.as_ref(), &way, mode, turn, Some(start)).0)
            }
            Self::Vehicles { id, session: s, platforms: p, turn, hops } => {
                let g = graph(id)?;
                let p = platforms(p);
                let s = session(s)?;
                let mut state = s.lock().ok()?;
                Value::Array(hops.iter().map(|v| json!(state.vehicle(&g, &p, v, turn))).collect())
            }
            Self::Rides { id, platforms: p, rides } => {
                let g = graph(id)?;
                let p = platforms(p);
                Value::Array(rides.into_iter().map(|r| json!(r.lay(&g, &p))).collect())
            }
            Self::Place { id, session: s, platforms: p, speeds, rows } => {
                let (g, p, speeds) = (graph(id)?, p.and_then(get), speeds.and_then(get::<Vec<u8>>));
                let on = placement::Survey {
                    g: &g,
                    platforms: p.as_deref(),
                    speeds: speeds.as_deref().or(g.speeds.as_ref()),
                };
                placement::place(&*session(s)?, on, &rows)?
            }
            Self::Own { id, session: s, berths, platforms: p, speeds, rides, linked } => {
                let (g, p, speeds) = (graph(id)?, p.and_then(get), speeds.and_then(get::<Vec<u8>>));
                let on = placement::Survey {
                    g: &g,
                    platforms: p.as_deref(),
                    speeds: speeds.as_deref().or(g.speeds.as_ref()),
                };
                json!(placement::own(&*session(s)?, berths.and_then(session).as_deref(), on, rides, linked)?)
            }
            Self::Ridden(hop) => placement::ridden(&hop)?,
        })
    }
}
