//! What the local engine says of the vehicles in a box and of a single trip, as far as the map draws it
//! (engine/proto/kante/v1/engine.proto), and the hop each is on by that.
use super::likely::Forecast;
use super::rails;
use crate::geo::{decode_at, Place, FINE};
use crate::own::hop::{Hop, HopWay, Marks, Near, Onward, Path};
use crate::own::motion::{HopMotion, Mode};
use kante_line::{Paint, Palette};
use prost::Message;
use std::sync::Arc;

#[derive(Clone, Copy, PartialEq, Message)]
pub struct Coord {
    #[prost(sfixed32, tag = "1")]
    lat_e7: i32,
    #[prost(sfixed32, tag = "2")]
    lon_e7: i32,
}
impl Coord {
    fn of(p: Place) -> Self {
        let [lat_e7, lon_e7] = [p.lat, p.lon].map(|v| (v * 1e7).round() as i32);
        Self { lat_e7, lon_e7 }
    }
    /// (0, 0 is nowhere)
    fn place(c: Option<&Self>) -> Option<Place> {
        let c = c.filter(|c| (c.lat_e7, c.lon_e7) != (0, 0))?;
        Some(Place { lat: f64::from(c.lat_e7) / 1e7, lon: f64::from(c.lon_e7) / 1e7 })
    }
}
#[derive(Clone, PartialEq, Message)]
pub struct Line {
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(string, tag = "2")]
    pub category: String,
    #[prost(int32, tag = "3")]
    pub mode: i32,
    #[prost(string, tag = "4")]
    pub operator: String,
}
impl Line {
    fn plain(&self) -> kante_line::Line {
        kante_line::Line {
            mode: self.mode,
            category: self.category.clone(),
            name: self.name.clone(),
            operator: self.operator.clone(),
            ..Default::default()
        }
    }
    pub fn key(&self) -> String {
        self.plain().key()
    }
    pub fn named(&self) -> crate::formation::fleet::Line {
        crate::formation::fleet::Line::new(self.mode, &self.category, &self.name, &self.operator)
    }
    /// What its badge says, and its colours.
    pub fn show(&self, headsign: &str) -> (String, [u32; 4]) {
        let paint = Paint { line: self.plain(), to: headsign.to_owned(), ..Default::default() };
        let Palette { bg, fg, line, dark_line, .. } = paint.resolve();
        (paint.line.show().label, [bg, fg, line, dark_line])
    }
}
#[derive(Clone, Copy, PartialEq, Message)]
struct Motion {
    #[prost(float, tag = "1")]
    accel: f32,
    #[prost(float, tag = "2")]
    brake: f32,
    #[prost(float, tag = "3")]
    cruise: f32,
    #[prost(float, tag = "4")]
    len_m: f32,
}
impl Motion {
    fn told(&self) -> Option<HopMotion> {
        let [accel, brake, cruise, len_m] = [self.accel, self.brake, self.cruise, self.len_m].map(f64::from);
        let is_told = len_m > 0. && [accel, brake, cruise, len_m].iter().all(|v| v.is_finite());
        is_told.then_some(HopMotion { accel, brake, cruise, len_m })
    }
}
#[derive(Clone, Copy, PartialEq, Message)]
struct Span {
    #[prost(float, tag = "1")]
    start: f32,
    #[prost(float, tag = "2")]
    end: f32,
}
#[derive(Clone, PartialEq, Message)]
struct Shape {
    #[prost(string, optional, tag = "1")]
    path: Option<String>,
    #[prost(message, optional, tag = "3")]
    span: Option<Span>,
    #[prost(message, optional, tag = "4")]
    motion: Option<Motion>,
}
impl Shape {
    fn way(shape: Option<&Self>) -> HopWay {
        let Some(s) = shape else { return HopWay::default() };
        let (start, end) = s.span.map_or((0., 1.), |s| (s.start.into(), s.end.into()));
        let path = s.path.as_ref().filter(|p| !p.is_empty()).map(|p| Arc::new(Path::told(p.clone())));
        HopWay { path, start, end, motion: s.motion.and_then(|m| m.told()), ..Default::default() }
    }
}
#[derive(Clone, PartialEq, Message)]
struct LiveInfo {
    #[prost(int32, tag = "1")]
    state: i32,
    #[prost(uint32, optional, tag = "3")]
    observed_seq: Option<u32>,
    #[prost(int32, tag = "4")]
    observed_kind: i32,
}
/// `LIVE_STATE_TIMETABLE` and `…_STALE`.
const UNHEARD: [i32; 2] = [3, 4];
fn is_live(live: i32, info: Option<&LiveInfo>) -> bool {
    !UNHEARD.contains(&info.map(|i| i.state).filter(|&s| s != 0).unwrap_or(live))
}
#[derive(Clone, PartialEq, Message)]
struct Next {
    #[prost(uint32, tag = "1")]
    next_seq: u32,
    #[prost(message, optional, tag = "2")]
    to: Option<Coord>,
    #[prost(uint32, tag = "3")]
    dep: u32,
    #[prost(uint32, tag = "4")]
    arr: u32,
    #[prost(message, optional, tag = "5")]
    way: Option<Shape>,
    #[prost(uint32, optional, tag = "6")]
    forecast_dep: Option<u32>,
}
#[derive(Clone, PartialEq, Message)]
pub struct Vehicle {
    #[prost(string, tag = "1")]
    trip_id: String,
    #[prost(string, tag = "2")]
    service_date: String,
    #[prost(message, optional, tag = "3")]
    line: Option<Line>,
    #[prost(string, tag = "4")]
    pub headsign: String,
    #[prost(message, optional, tag = "5")]
    from: Option<Coord>,
    #[prost(message, optional, tag = "6")]
    to: Option<Coord>,
    #[prost(uint32, tag = "7")]
    dep: u32,
    #[prost(uint32, tag = "8")]
    arr: u32,
    #[prost(string, tag = "9")]
    next_stop: String,
    #[prost(uint32, tag = "10")]
    next_seq: u32,
    #[prost(int32, tag = "11")]
    live: i32,
    #[prost(float, tag = "12")]
    frac: f32,
    #[prost(int32, tag = "13")]
    basis: i32,
    #[prost(message, optional, tag = "14")]
    live_info: Option<LiveInfo>,
    #[prost(bool, tag = "15")]
    pub extra: bool,
    #[prost(message, optional, tag = "16")]
    way: Option<Shape>,
    #[prost(message, optional, tag = "17")]
    point: Option<Coord>,
    #[prost(float, optional, tag = "18")]
    heading: Option<f32>,
    #[prost(message, optional, tag = "19")]
    onward: Option<Next>,
    #[prost(message, optional, tag = "20")]
    behind: Option<Shape>,
    #[prost(uint32, optional, tag = "21")]
    forecast_dep: Option<u32>,
}
/// Each vehicle as it came: the card of one is told of it in those bytes.
#[derive(Clone, PartialEq, Message)]
pub struct Vehicles {
    #[prost(uint32, tag = "1")]
    pub t: u32,
    #[prost(bytes = "vec", repeated, tag = "2")]
    pub vehicles: Vec<Vec<u8>>,
}
#[derive(Clone, Copy, PartialEq, Message)]
struct BBox {
    #[prost(message, optional, tag = "1")]
    south_west: Option<Coord>,
    #[prost(message, optional, tag = "2")]
    north_east: Option<Coord>,
}
#[derive(Clone, Copy, PartialEq, Message)]
struct Request {
    #[prost(message, optional, tag = "1")]
    bbox: Option<BBox>,
}
/// The question for all in a box: south, west, north, east.
pub fn request([south, west, north, east]: [f64; 4]) -> Vec<u8> {
    let corner = |lat, lon| Some(Coord::of(Place { lat, lon }));
    let bbox = BBox { south_west: corner(south, west), north_east: corner(north, east) };
    Request { bbox: Some(bbox) }.encode_to_vec()
}

pub fn mode(n: i32) -> Mode {
    use Mode::*;
    [Rail, Tram, Bus, Metro, Boat, Funicular, Cableway, Rack, Lift, OnDemand]
        .into_iter()
        .find(|m| m.number() == n)
        .unwrap_or_default()
}

impl Vehicle {
    /// `tripID|serviceDate`; none of one without a name.
    pub fn id(&self) -> Option<String> {
        (!self.trip_id.is_empty()).then(|| format!("{}|{}", self.trip_id, self.service_date))
    }
    pub fn line(&self) -> Line {
        self.line.clone().unwrap_or_default()
    }
    pub fn mode(&self) -> i32 {
        self.line.as_ref().map_or(0, |l| l.mode)
    }
    pub fn is_live(&self) -> bool {
        is_live(self.live, self.live_info.as_ref())
    }
    pub fn point(&self) -> Option<Place> {
        Coord::place(self.point.as_ref())
    }
    /// Where it is, as far as this says.
    pub fn at(&self) -> Option<Place> {
        let ends = [&self.from, &self.to].map(|c| Coord::place(c.as_ref()));
        self.point().or(ends[1].and(ends[0]))
    }
    /// Where it heads if no way tells (radians).
    pub fn bearing(&self) -> Option<f64> {
        self.heading.filter(|h| h.is_finite()).map(|h| f64::from(h).to_radians())
    }
    /// When this was right, where the answer does not say it, and how far along it was then by time.
    pub fn anchor(&self, t: f64) -> [f64; 2] {
        let frac = Some(f64::from(self.frac)).filter(|f| f.is_finite()).unwrap_or(0.);
        let (dep, arr) = (f64::from(self.dep), f64::from(self.arr));
        [if t > 0. { t } else { dep + (arr - dep).max(0.) * frac }, frac]
    }
    /// How a train's times were found.
    pub fn forecast(&self) -> Option<Forecast> {
        let info = self.live_info.clone().unwrap_or_default();
        (self.mode() == 1).then(|| Forecast {
            category: self.line().category,
            basis: self.basis,
            observed_seq: info.observed_seq.map(Into::into),
            observed_kind: info.observed_kind,
            dep: self.forecast_dep.map(Into::into),
            onward: self.onward.as_ref().and_then(|o| o.forecast_dep).map(Into::into),
        })
    }
    /// From stop to stop; none of one that has only a place. `mark`: where the cab of its line halts at a stop.
    pub fn hop(&self, mark: impl Fn(Place) -> Option<Place>) -> Option<Hop> {
        let [from, to] = [&self.from, &self.to].map(|c| Coord::place(c.as_ref()));
        let (from, to) = from.zip(to)?;
        let straight = |way: HopWay, a: Place, b: Place| match way.path {
            None if a != b => HopWay { path: Some(Arc::new(Path::guessed(vec![a, b]))), ..way },
            _ => way,
        };
        let onward = self.onward.as_ref().and_then(|o| {
            let next = Coord::place(o.to.as_ref())?;
            let way = straight(Shape::way(o.way.as_ref()), to, next);
            Some(Onward { seq: o.next_seq.into(), to: next, dep: o.dep.into(), arr: o.arr.into(), way })
        });
        let behind = self.behind.as_ref().map(|b| Shape::way(Some(b))).filter(|w| w.path.is_some() && w.end >= 1.);
        Some(Hop {
            from,
            to,
            dep: self.dep.into(),
            arr: self.arr.into(),
            seq: self.next_seq.into(),
            way: straight(Shape::way(self.way.as_ref()), from, to),
            marks: Marks { from: mark(from), to: mark(to), onward: onward.as_ref().and_then(|o| mark(o.to)) },
            onward,
            behind,
            mode: mode(self.mode()),
            on_request: false,
            name: None,
        })
    }
    /// As the rules of the one that somebody sits in take it. `length`: metres.
    pub fn near(&self, id: String, hop: Hop, length: f64) -> Near {
        Near { id, hop, length, is_live: self.is_live(), likely: self.forecast() }
    }
    /// Its ways are tracks, which the survey may have.
    pub fn is_railed(&self) -> bool {
        rails(self.mode())
    }
}

#[derive(Clone, PartialEq, Message)]
struct Quay {
    #[prost(string, tag = "4")]
    station_name: String,
    #[prost(message, optional, tag = "8")]
    pos: Option<Coord>,
}
#[derive(Clone, PartialEq, Message)]
struct Call {
    #[prost(uint32, tag = "1")]
    seq: u32,
    #[prost(message, optional, tag = "2")]
    quay: Option<Quay>,
    #[prost(uint32, optional, tag = "3")]
    arr: Option<u32>,
    #[prost(uint32, optional, tag = "4")]
    dep: Option<u32>,
    #[prost(uint32, optional, tag = "5")]
    aimed_arr: Option<u32>,
    #[prost(uint32, optional, tag = "6")]
    aimed_dep: Option<u32>,
    #[prost(bool, tag = "8")]
    skipped: bool,
}
impl Call {
    fn place(&self) -> Option<Place> {
        Coord::place(self.quay.as_ref()?.pos.as_ref())
    }
    fn arrival(&self) -> Option<u32> {
        self.arr.or(self.aimed_arr)
    }
    fn departure(&self) -> Option<u32> {
        self.dep.or(self.aimed_dep)
    }
}
#[derive(Clone, PartialEq, Message)]
struct Position {
    #[prost(int32, tag = "1")]
    state: i32,
    #[prost(uint32, tag = "2")]
    seq: u32,
    #[prost(message, optional, tag = "3")]
    from: Option<Coord>,
    #[prost(message, optional, tag = "4")]
    to: Option<Coord>,
    #[prost(float, tag = "5")]
    frac: f32,
    #[prost(int32, tag = "6")]
    basis: i32,
    #[prost(uint32, tag = "7")]
    t: u32,
    #[prost(uint32, optional, tag = "8")]
    next_seq: Option<u32>,
    #[prost(uint32, optional, tag = "9")]
    dep: Option<u32>,
    #[prost(uint32, optional, tag = "10")]
    arr: Option<u32>,
    #[prost(message, optional, tag = "11")]
    way: Option<Shape>,
    #[prost(message, optional, tag = "12")]
    point: Option<Coord>,
    #[prost(float, optional, tag = "13")]
    heading: Option<f32>,
}
/// `POSITION_STATE_BEFORE_START`, `…_AT`, `…_BETWEEN` and `…_ENDED`.
const BEFORE: i32 = 1;
const AT: i32 = 2;
const BETWEEN: i32 = 3;
const ENDED: i32 = 4;

/// The answer to `GetTrip`.
#[derive(Clone, PartialEq, Message)]
pub struct Trip {
    #[prost(string, tag = "1")]
    trip_id: String,
    #[prost(string, tag = "2")]
    service_date: String,
    #[prost(message, optional, tag = "3")]
    line: Option<Line>,
    #[prost(string, tag = "4")]
    headsign: String,
    #[prost(message, repeated, tag = "6")]
    calls: Vec<Call>,
    #[prost(string, tag = "8")]
    path: String,
    #[prost(uint32, repeated, tag = "9")]
    path_at: Vec<u32>,
    #[prost(int32, tag = "11")]
    live: i32,
    #[prost(bool, tag = "12")]
    cancelled: bool,
    #[prost(message, optional, tag = "14")]
    live_info: Option<LiveInfo>,
    #[prost(message, optional, tag = "15")]
    position: Option<Position>,
}
impl Trip {
    pub fn read(bytes: &[u8]) -> Option<Self> {
        Self::decode(bytes).ok().filter(|t| !t.trip_id.is_empty())
    }
    pub fn id(&self) -> String {
        format!("{}|{}", self.trip_id, self.service_date)
    }
    /// When its place was right.
    pub fn t(&self) -> f64 {
        self.position.as_ref().map_or(0., |p| p.t.into())
    }
    /// Where it waits to start, or has ended, for a camera that goes along with it: no vehicle is there.
    pub fn stands(&self) -> Option<Place> {
        let places = || self.calls.iter().filter(|c| !c.skipped);
        match self.position.as_ref()?.state {
            BEFORE => places().find_map(Call::place),
            ENDED => places().rev().find_map(Call::place),
            _ => None,
        }
    }
    /// Its way from one of its calls to another, by what it goes along as a whole.
    fn stretch(&self, line: &[Place], from: Option<usize>, to: Option<usize>) -> Option<Shape> {
        let at = |k: Option<usize>| self.path_at.get(k?).map(|&i| i as usize);
        let (a, b) = at(from).zip(at(to))?;
        let points = line.get(a..=b).filter(|p| p.len() > 1)?;
        Some(Shape { path: Some(crate::geo::encode(points)), ..Default::default() })
    }
    /// The vehicle that runs it, where it is under way.
    pub fn vehicle(&self) -> Option<Vehicle> {
        let p = self.position.as_ref().filter(|p| !self.cancelled && matches!(p.state, AT | BETWEEN))?;
        let (calls, stands) = (&self.calls, p.state == AT);
        let place = |c: &Option<Coord>| Coord::place(c.as_ref());
        let here = calls.iter().position(|c| c.seq == p.seq);
        let is_next = |c: &Call| match p.next_seq.filter(|_| !stands) {
            Some(seq) => c.seq == seq,
            None => c.seq > p.seq,
        };
        let next = calls.iter().position(|c| !c.skipped && is_next(c));
        let from = place(&p.from).or_else(|| calls[here?].place()).or(place(&p.point));
        let to = if stands { from } else { place(&p.to).or_else(|| calls[next?].place()) };
        if place(&p.point).is_none() && (from.is_none() || to.is_none()) {
            return None;
        }
        let call = |k: Option<usize>| k.map(|k| &calls[k]);
        let leaves = p.dep.or_else(|| call(here)?.departure());
        let arrives = p.arr.or_else(|| call(if stands { here } else { next })?.arrival());
        let after = |seq: u32| calls.iter().position(|c| !c.skipped && c.seq > seq);
        let onward = if stands { next } else { next.and_then(|k| after(calls[k].seq)) };
        let line = decode_at(&self.path, FINE);
        let end = if stands { here } else { next };
        let own = |way: &Option<Shape>| way.clone().filter(|w| w.path.as_ref().is_some_and(|p| !p.is_empty()));
        let motion = p.way.as_ref().and_then(|w| w.motion);
        let way = own(&p.way).or_else(|| Some(Shape { motion, ..self.stretch(&line, here, next)? })).or(p.way.clone());
        let before = here.and_then(|k| (0..k).rev().find(|&k| !calls[k].skipped));
        Some(Vehicle {
            trip_id: self.trip_id.clone(),
            service_date: self.service_date.clone(),
            line: self.line.clone(),
            headsign: self.headsign.clone(),
            from: from.map(Coord::of),
            to: to.map(Coord::of),
            dep: leaves.unwrap_or(0),
            arr: arrives.unwrap_or(0),
            // (one that stands does so at its next stop: as the engine's answers have it)
            next_stop: call(end).and_then(|c| Some(c.quay.as_ref()?.station_name.clone())).unwrap_or_default(),
            next_seq: call(end).map(|c| c.seq).or(p.next_seq).unwrap_or(p.seq),
            live: self.live,
            frac: p.frac,
            basis: p.basis,
            live_info: self.live_info.clone(),
            way: way.filter(|_| !stands),
            point: p.point,
            heading: p.heading,
            behind: self.stretch(&line, before, here),
            onward: call(onward).and_then(|c| {
                let dep = if stands { leaves } else { call(next)?.departure() }?;
                let arr = c.arrival().filter(|&arr| arr > dep)?;
                let (to, way) = (c.place().map(Coord::of), self.stretch(&line, end, onward));
                Some(Next { next_seq: c.seq, to: Some(to?), dep, arr, way, forecast_dep: None })
            }),
            ..Default::default()
        })
    }
}

#[cfg(any(test, feature = "samples"))]
pub mod samples {
    //! Answers of an engine, for the tests of what is made of them.
    pub use super::Vehicle;
    use super::*;

    fn coord([lat, lon]: [f64; 2]) -> Option<Coord> {
        Some(Coord::of(Place { lat, lon }))
    }
    pub fn line(mode: i32, category: &str, name: &str) -> Line {
        Line { name: name.into(), category: category.into(), mode, operator: "SBB".into() }
    }
    /// One from a place to another, by its times.
    pub fn vehicle(trip: &str, line: Line, ends: [[f64; 2]; 2], [dep, arr]: [u32; 2], frac: f32) -> Vehicle {
        let [from, to] = ends.map(coord);
        Vehicle {
            trip_id: trip.into(),
            service_date: "20270102".into(),
            line: Some(line),
            headsign: "Thun".into(),
            way: Some(Shape { path: Some(crate::geo::encode(&ends.map(Into::into))), ..Default::default() }),
            from,
            to,
            dep,
            arr,
            next_seq: 2,
            live: 1,
            frac,
            ..Default::default()
        }
    }
    /// Its way goes along these.
    pub fn along(v: &mut Vehicle, path: &[[f64; 2]]) {
        let path: Vec<Place> = path.iter().map(|&p| p.into()).collect();
        v.way = Some(Shape { path: Some(crate::geo::encode(&path)), ..Default::default() })
    }
    /// A train whose times are a forecast.
    pub fn forecast(v: Vehicle) -> Vehicle {
        Vehicle { basis: 2, forecast_dep: Some(v.dep), ..v }
    }
    /// It has gone so much of its way.
    pub fn gone(v: Vehicle, frac: f32) -> Vehicle {
        Vehicle { frac, ..v }
    }
    pub fn asked(question: &[u8]) -> [f64; 4] {
        let b = Request::decode(question).unwrap().bbox.unwrap();
        let [a, c] = [b.south_west, b.north_east].map(|c| Coord::place(c.as_ref()).unwrap());
        [a.lat, a.lon, c.lat, c.lon]
    }
    pub fn answer(t: u32, all: &[Vehicle]) -> Vec<u8> {
        Vehicles { t, vehicles: all.iter().map(Message::encode_to_vec).collect() }.encode_to_vec()
    }
    /// One that halts at each place 100 s after it left the one before, for 20 s. `state`: as in the engine's `Position`.
    pub fn trip(id: &str, line: Line, stops: &[[f64; 2]], dep: u32, state: i32, seq: u32) -> Trip {
        let call = |(k, p): (usize, &[f64; 2])| Call {
            seq: k as u32,
            quay: Some(Quay { station_name: format!("{k}"), pos: coord(*p) }),
            arr: Some(dep + 120 * k as u32 - 20),
            dep: Some(dep + 120 * k as u32),
            ..Default::default()
        };
        let path: Vec<Place> = stops.iter().map(|&p| p.into()).collect();
        Trip {
            trip_id: id.into(),
            service_date: "20270102".into(),
            line: Some(line),
            headsign: "Thun".into(),
            calls: stops.iter().enumerate().map(call).collect(),
            path: crate::geo::encode_at(&path, FINE),
            path_at: (0..stops.len() as u32).collect(),
            live: 1,
            position: Some(Position { state, seq, t: dep + 120 * seq, ..Default::default() }),
            ..Default::default()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::samples::*;
    use super::*;

    const STOPS: [[f64; 2]; 4] = [[46.95, 7.44], [46.94, 7.45], [46.93, 7.46], [46.92, 7.47]];

    #[test]
    fn a_question_has_its_box_and_an_answer_keeps_each_as_it_came() {
        let asked = Request::decode(&request([46.9, 7.4, 47., 7.5])[..]).unwrap().bbox.unwrap();
        assert_eq!(asked.south_west, Some(Coord { lat_e7: 469_000_000, lon_e7: 74_000_000 }));
        assert_eq!(asked.north_east, Some(Coord { lat_e7: 470_000_000, lon_e7: 75_000_000 }));
        let train = vehicle("a", line(1, "IC", "1"), [STOPS[0], STOPS[1]], [100, 200], 0.5);
        let all = Vehicles::decode(&answer(150, std::slice::from_ref(&train))[..]).unwrap();
        assert_eq!(Vehicle::decode(&all.vehicles[0][..]).unwrap(), train);
        assert_eq!((train.id().as_deref(), train.is_live()), (Some("a|20270102"), true));
        assert_eq!(train.line().show("Thun").0, "IC 1");
        assert!(train.forecast().is_some() && train.at() == Some(STOPS[0].into()));
    }

    #[test]
    fn a_way_nobody_knows_goes_straight_and_is_on_no_road() {
        let mut bus = vehicle("b", line(3, "B", "12"), [STOPS[0], STOPS[1]], [100, 200], 0.);
        bus.way = None;
        let hop = bus.hop(|_| None).unwrap();
        assert!(hop.way.path.unwrap().is_guessed());
        assert_eq!((hop.seq, hop.mode, bus.forecast().is_none()), (2, Mode::Bus, true));
        bus.from = None;
        assert!(bus.hop(|_| None).is_none() && bus.at().is_none());
    }

    #[test]
    fn the_vehicle_of_a_trip_is_on_the_hop_its_position_tells() {
        // (between its stops 1 and 2)
        let on_way = trip("a", line(1, "S", "1"), &STOPS, 1000, BETWEEN, 1).vehicle().unwrap();
        let hop = on_way.hop(|_| None).unwrap();
        assert_eq!((hop.from, hop.to, hop.seq), (STOPS[1].into(), STOPS[2].into(), 2));
        assert_eq!((hop.dep, hop.arr), (1120., 1220.));
        let next = hop.onward.unwrap();
        assert_eq!((next.to, next.dep, next.arr), (STOPS[3].into(), 1240., 1340.));
        assert!(hop.behind.is_some() && !hop.way.path.unwrap().is_guessed());
        // (at a stop it goes nowhere, and the next hop is the one from there)
        let waits = trip("a", line(1, "S", "1"), &STOPS, 1000, AT, 1).vehicle().unwrap().hop(|_| None).unwrap();
        assert!(waits.stands() && waits.way.path.is_none() && waits.seq == 1);
        assert_eq!(waits.onward.map(|o| (o.to, o.dep)), Some((STOPS[2].into(), 1120.)));
    }

    #[test]
    fn one_that_has_not_started_or_has_ended_has_a_place_but_no_vehicle() {
        for (state, place) in [(BEFORE, STOPS[0]), (ENDED, STOPS[3])] {
            let trip = trip("a", line(1, "S", "1"), &STOPS, 1000, state, 0);
            assert!(trip.vehicle().is_none() && trip.stands() == Some(place.into()));
        }
        let mut gone = trip("a", line(1, "S", "1"), &STOPS, 1000, BETWEEN, 1);
        gone.cancelled = true;
        assert!(gone.vehicle().is_none() && gone.stands().is_none());
    }
}
