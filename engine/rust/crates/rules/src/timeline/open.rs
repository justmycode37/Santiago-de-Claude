//! Journeys that nobody follows: read to be shown, asked for again, and written on by what came of it. (The one that is followed is with its session, `follow`.)
use super::record::{Answer, Record};
use super::rows::When;
use super::trip::{Made, Ride, Told, Trip};
use super::{pb, raw, At, Part};
use crate::follow::rides_asked;
use crate::join::batches;
use crate::live::{self, Notice};
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;
use serde::{Deserialize, Serialize};

/// A journey as it is shown.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(crate) struct Shown {
    /// `Journey`, to be kept and handed back as it is. Each ride has the stops and times known of it now. None: the one that was told.
    pub(crate) journey: Option<String>,
    parts: Vec<ShownPart>,
    /// By the timetable, in Unix seconds.
    arrival: f64,
}
/// These legs of it are one ride, or one walk. The steps along a platform between two rides are in none.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ShownPart {
    first: usize,
    last: usize,
    /// So long they wait before this walk, as it was planned.
    wait_s: f64,
    /// Of its legs, from the first, those where the vehicle goes on as another line or to another place while they stay on board.
    turns: Vec<usize>,
}
impl ShownPart {
    pub(super) fn of(part: &Part, rides: &[Ride]) -> Self {
        let words = |l: &super::trip::RideLeg| {
            let pb::Line { name, category, mode } = l.plan.line.clone().unwrap_or_default();
            let line = kante_line::Line { mode, category, name, ..Default::default() };
            (line.show().label, l.plan.headsign.clone())
        };
        let legs = part.ride.map_or(&[][..], |n| &rides[n].legs);
        let turns = (1..legs.len()).filter(|&n| words(&legs[n]) != words(&legs[n - 1])).collect();
        Self { first: part.first, last: part.last, wait_s: part.wait_s, turns }
    }
}
impl Shown {
    pub(crate) fn of(record: &Record, trip: &Trip) -> Self {
        let journey = record.write(&trip.rides, trip.by_own.as_ref());
        Self { journey: Some(journey), parts: trip.parts.clone(), arrival: trip.arr }
    }
    fn read(record: &Record) -> Option<Self> {
        let made = Made::of(record, &[], None).ok()?;
        let parts = made.parts.iter().map(|p| ShownPart::of(p, &made.rides)).collect();
        Some(Self { journey: as_it_runs(record, &made.rides), parts, arrival: made.arrival })
    }
    /// Without the journey where that is the one that was told.
    pub(super) fn brief(record: &Record, trip: &Trip, told: &str) -> Self {
        Self {
            journey: as_it_runs(record, &trip.rides).filter(|j| j != told),
            parts: trip.parts.clone(),
            arrival: trip.arr,
        }
    }
}

fn as_it_runs(record: &Record, rides: &[Ride]) -> Option<String> {
    let is_other = !record.has_legs || !record.heard.is_empty() || rides.iter().any(|r| !r.is_planned());
    is_other.then(|| record.write(rides, None))
}

fn words(all: &str) -> Option<Vec<u8>> {
    STANDARD.decode(all).ok()
}

/// A journey (`Journey`) to be shown. None: nobody can read it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Open {
    journey: String,
}
impl Open {
    pub(super) fn open(self) -> Option<Shown> {
        Shown::read(&Record::read(&self.journey).ok()?)
    }
}

/// What there is to ask the engine of these journeys now. The first is the one they look at.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Ask {
    journeys: Vec<String>,
    /// Unix seconds. `start`: when it begins, where no journey is told. `came`: when they were planned, by live times.
    now: f64,
    start: Option<f64>,
    came: Option<f64>,
    /// They wait for it, or are reminded of it: it is asked for long before it begins. `whole`: whenever it runs, and all of it.
    early: bool,
    whole: bool,
    /// Without a network; the last question is not answered yet, or was not; the phone saves its battery.
    offline: bool,
    asking: bool,
    failed: bool,
    low_power: bool,
}
/// The questions (`RefreshRequest`), each with the journeys it is about, and how it is with the first journey: it is time for live times, those shown are old, and
/// it is asked for again in so long.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Questions {
    requests: Vec<Request>,
    active: bool,
    notice: Notice,
    delay_s: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Request {
    question: String,
    of: Vec<usize>,
}
/// The question for these journeys, at this time (Unix s).
pub(crate) fn question<'a>(of: impl IntoIterator<Item = &'a Record>, now: f64) -> String {
    let journeys = of.into_iter().map(Record::held).collect();
    STANDARD.encode(pb::RefreshRequest { journeys, t: Some(now as u32) }.encode_to_vec())
}
impl Ask {
    fn read(&self, record: &Record) -> Option<live::Schedule> {
        let trip = Told::default().read(record, None).ok()?;
        let laid = trip.lay(When { now: self.now, engine: self.now }, &[], &At::default());
        let mut legs = rides_asked(&trip.live(&laid, self.now));
        for l in legs.iter_mut().filter(|l| self.came.is_some() && l.at.is_none()) {
            (l.at, l.live) = (self.came, l.live || l.planned_live);
        }
        Some(self.schedule((laid.start, laid.end), legs))
    }
    fn schedule(&self, (start, end): (f64, f64), legs: Vec<live::Leg>) -> live::Schedule {
        let poll = live::Poll {
            now: self.now,
            start,
            end,
            legs,
            early: self.early,
            offline: self.offline,
            asking: self.asking,
            failed: self.failed,
            low_power: self.low_power,
            ..Default::default()
        };
        poll.schedule()
    }
    pub(super) fn questions(self) -> Questions {
        let (mut first, mut due) = (self.start.map(|t| self.schedule((t, t), vec![])), vec![]);
        for (i, journey) in self.journeys.iter().enumerate() {
            let Ok(record) = Record::read(journey) else { continue };
            let Some(schedule) = self.read(&record) else { continue };
            if self.whole || !schedule.due.is_empty() {
                due.push((i, record));
            }
            if i == 0 {
                first = Some(schedule);
            }
        }
        let requests = batches(due.iter().map(|d| d.1.journey.legs.len())).into_iter().map(|batch| Request {
            question: question(batch.iter().map(|&k| &due[k].1), self.now),
            of: batch.iter().map(|&k| due[k].0).collect(),
        });
        let (active, notice, delay_s) =
            first.map_or((false, Notice::None, live::POLL_S.into()), |s| (s.active, s.notice, s.delay_s));
        Questions { requests: requests.collect(), active, notice, delay_s }
    }
}

/// The engine has answered a question for these journeys (`RefreshResponse`), which was asked at this time (Unix s). None: nothing came.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Hear {
    journeys: Vec<String>,
    answer: Option<String>,
    now: f64,
}
/// A journey by what the engine said of it. `live`: all its live times are of now. `checked`: the engine has live data, and what the journey says is by that.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(super) struct Updated {
    shown: Shown,
    live: bool,
    checked: bool,
    news: News,
}
/// Of which of its vehicles the engine had something.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum News {
    All,
    Some,
    None,
}
impl Hear {
    pub(super) fn heard(self) -> Vec<Option<Updated>> {
        let answer = self.answer.as_deref().and_then(Answer::read);
        let update = |(n, journey): (usize, String)| {
            let mut record = Record::read(&journey).ok()?;
            record.hear(answer.as_ref(), n, self.now);
            let shown = Shown::read(&record)?;
            let made = Made::of(&record, &[], None).ok()?;
            let has = |l: &super::trip::RideLeg| answer.as_ref().is_some_and(|a| a.has(&l.plan.key()));
            let legs: Vec<_> = made.rides.iter().flat_map(|r| &r.legs).collect();
            let news = match legs.iter().filter(|l| has(l)).count() {
                0 => News::None,
                n if n < legs.len() => News::Some,
                _ => News::All,
            };
            Some(Updated {
                shown,
                live: answer.as_ref().is_some_and(|a| a.is_whole(&made.rides, self.now)),
                checked: answer.as_ref().is_some_and(|a| a.realtime && a.says_of(n) == made.rides.len()),
                news,
            })
        };
        self.journeys.into_iter().enumerate().map(update).collect()
    }
}

/// A plan from on board `trip` (`Trip`, asked for at this time, Unix s), which has passed its call `from` last. The engine lets the first ride begin at a stop still
/// to come: it begins there instead.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Aboard {
    journey: String,
    trip: String,
    at: f64,
    from: u32,
}
impl Aboard {
    pub(super) fn along(self) -> Option<Shown> {
        let mut record = Record::read(&self.journey).ok()?;
        record.aboard(&words(&self.trip)?, self.at, self.from)?;
        Shown::read(&record)
    }
}

/// The ride (`RideLeg`) of `trip` (`Trip`) from its call `from` on instead. None: the trip does not have it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Board {
    ride: String,
    trip: String,
    from: u32,
}
impl Board {
    pub(super) fn leg(self) -> Option<String> {
        let (ride, trip) = (words(&self.ride)?, words(&self.trip)?);
        let to = raw::of(&ride, 7).last().and_then(|c| pb::StopCall::decode(c).ok())?.seq;
        let leg = super::record::along(&ride, &trip, &pb::Trip::decode(&*trip).ok()?, (self.from, to))?;
        Some(STANDARD.encode(leg))
    }
}

/// The vehicles of an `AroundResponse`, each as a `Trip`, and what the rules know of them by it.
pub(crate) fn around(answer: &str) -> Option<(Vec<Vec<u8>>, String)> {
    let all = pb::AroundResponse::decode(&*words(answer)?).ok()?;
    Some((all.trips, all.known))
}
/// Which vehicle a `Trip` is.
pub(crate) fn trip_key(trip: &[u8]) -> Option<String> {
    let text = |tag| std::str::from_utf8(raw::of(trip, tag).last().unwrap_or_default()).ok();
    Some(format!("{}|{}", text(1)?, text(2)?))
}
/// An answer with these trips, and what the rules know of them.
#[cfg(test)]
pub(crate) fn known(words: &str, trips: Vec<Vec<u8>>) -> String {
    STANDARD.encode(pb::AroundResponse { trips, known: words.into() }.encode_to_vec())
}
