//! What an app tells of a trip that is planned, and what it gets back. Times are seconds (Unix).
use super::recovery;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Action {
    /// At most one thing that happened.
    Step(Box<Now>),
    /// The journeys of this planner are not needed any more.
    Stop(Stop),
    Context(recovery::Context),
    Recover(recovery::Recovery),
}
#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Action),"actions":{
        "step":schema_for!(Reply),"stop":schema_for!(Option<u32>),
        "context":schema_for!(recovery::ResolvedContext),"recover":schema_for!(recovery::Recovered)}})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Stop {
    pub id: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Now {
    /// Any number the app chose for this planner. It is kept in memory under it until `stop`.
    pub id: u32,
    pub now: f64,
    /// What the page asks for now. Of `more` only its vias count: those that are behind them by now are not in it. Else read by `plan`, `look` and `restore`, and by what came of a `join`: that may be for another time.
    pub trip: Option<Trip>,
    /// The days of the timetable, where they are known.
    pub days: Option<Period>,
    #[serde(default)]
    pub did: Did,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize)]
pub struct Period {
    pub from: String,
    pub to: String,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct Trip {
    /// None: not known yet.
    pub from: Option<End>,
    pub to: Option<End>,
    pub via: Vec<Via>,
    /// It begins on board this vehicle.
    pub aboard: Option<Aboard>,
    pub time: Option<u32>,
    pub arrive_by: bool,
    pub window_s: u32,
    pub prefer: Prefer,
    /// `PlanOptions` of the engine, in base64.
    pub options: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct End {
    /// None: only the station is known, as in a link.
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub station: Option<String>,
    /// Where they are, whatever place that is. `rough`: only about there.
    pub here: bool,
    pub rough: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct Via {
    pub place: End,
    pub stay_s: i64,
}
/// The call they come to next and when, and the one they passed last.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Aboard {
    pub trip: String,
    pub date: String,
    pub next_seq: Option<u32>,
    pub next_at: Option<f64>,
    pub after_seq: Option<u32>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct Prefer {
    pub less_walking: bool,
    pub flatter: bool,
    pub fewer_changes: bool,
    pub less_outside: bool,
    /// Chosen for this trip, not in the settings: the alternatives to a wanted journey are by them as well.
    pub own: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Did {
    pub plan: Option<Plan>,
    pub more: Option<Direction>,
    /// What came of `ask`.
    pub answer: Option<Answer>,
    pub failed: Option<Failed>,
    /// The journey they look at, by its key.
    pub choose: Option<u32>,
    /// One from elsewhere is theirs now.
    pub take: Option<Take>,
    /// The journeys are in sight again.
    pub look: Option<Look>,
    /// The open journey's walks may be known by now, where they were guessed.
    pub walks: bool,
    /// Journeys kept from before. They count as old.
    pub restore: Option<Answer>,
    pub clear: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Plan {
    /// Only if it is another trip than the last one, or that came to nothing.
    pub if_new: bool,
    /// The app does it by itself.
    pub auto: bool,
    /// The chosen journey stays, also where it is not offered any more.
    pub keep: bool,
    pub stays: Stays,
    /// The journey of a link or a saved one is looked for. It is, until they choose another one or trip.
    pub link: Option<Link>,
    /// Onto a friend's trains, by the app (`Ask.join`).
    pub join: bool,
    /// Only the last connection of this Swiss day is wanted. It is `selected`.
    pub last: Option<String>,
}
/// Whether the journeys on show stay where there are no others.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Stays {
    #[default]
    No,
    Unanswered,
    Always,
}
/// `rides` as the engine's `Wanted` has them. `shown`: it is on show anyway if it is gone.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Link {
    pub rides: String,
    pub saved: bool,
    pub shown: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Answer {
    /// Of the `ask`.
    pub id: u32,
    /// The journeys of the answer, whole ones only, and its walk.
    pub rows: Vec<Row>,
    /// `Choice` of the engine, in base64. None: all of them in this order, the first one is the best.
    pub choice: Option<String>,
    pub earlier: Option<String>,
    pub later: Option<String>,
    pub realtime: bool,
    /// Only to restore: when they were answered, the one that was chosen, and the one that was looked for.
    pub at: Option<f64>,
    pub selected: Option<u32>,
    pub link: Option<Link>,
}
/// A journey, by the number the app has it under.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Row {
    pub key: u32,
    pub id: String,
    pub rides: String,
    pub dep: i64,
    pub arr: i64,
    /// When its first ride leaves.
    pub ride: Option<i64>,
    pub transfers: i64,
    pub missed: bool,
    pub cancelled: bool,
    /// On foot all the way.
    pub walk: bool,
    /// The way of a walk is guessed.
    pub guess: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Failed {
    pub id: u32,
    pub fault: Fault,
    /// The engine's own words.
    #[serde(default)]
    pub message: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Fault {
    // No answer for now.
    Down,
    // None can come.
    Off,
    // The engine does not do it.
    Refused,
    // It has no timetable for that day.
    Outside,
    // The friend's trains are not caught (`Ask.join`).
    NoMeeting,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Take {
    pub row: Row,
    /// From on board a vehicle: it stays beside the list. Else it goes into it.
    #[serde(default)]
    pub aboard: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Look {
    pub online: bool,
    /// The list is what they see, or the page of one of its journeys is open.
    pub list: bool,
    pub page: bool,
    /// They follow a journey.
    pub follows: bool,
    /// Where they are is known as of now.
    pub here: bool,
    /// When the rides of the list leave, by the times as they are now.
    pub leave: Vec<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Direction {
    Earlier,
    Later,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Reply {
    pub show: Show,
    /// What was asked for before is not needed any more: end it.
    pub cancel: bool,
    pub ask: Option<Ask>,
    pub say: Vec<Say>,
    /// Open the page of this journey, which was looked for. `renew`: a saved one goes by it from now on.
    pub open: Option<u32>,
    pub renew: bool,
    /// Nothing came of the plan, and all is as it was before: so are the fields of the page.
    pub back: bool,
    /// Find out where they are, and `look` again.
    pub locate: bool,
    /// The plan has come out. `tell`: they wait for it.
    pub done: bool,
    pub tell: bool,
    pub paged: Option<Paged>,
}
/// Ask the engine **on this device** for this, and return what came of it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Ask {
    pub id: u32,
    /// `PlanRequest`, in base64.
    pub request: String,
    /// None of it: find the ways onto the friend's trains.
    pub join: bool,
    /// The via is not in it, as it is too near to an end.
    pub omits_via: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Say {
    ViaLeftOut,
    // "Your journey stays as it was"
    Stays,
    // What the engine's choice has as `changes`.
    Changed,
    // The saved journey is gone. Not where `Changed` said it already.
    Gone,
    ViaAtEnd,
    AdjacentVias,
    Unsupported,
}
/// What came of `more`. `end`: none are left, as the timetable begins or ends on this day.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Paged {
    pub direction: Direction,
    pub failed: bool,
    pub added: usize,
    pub end: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Show {
    pub phase: Phase,
    /// Why there are none. `retry`: another try may help.
    pub why: Option<Why>,
    pub retry: bool,
    /// By key, in this order. Those of the last plan stay while another one is made. The app forgets all others.
    pub list: Vec<u32>,
    pub walk: Option<u32>,
    pub best: Option<u32>,
    pub selected: Option<u32>,
    /// The journey that was looked for. `link`: they are still at it. `missing`: it is not offered.
    pub wanted: Option<u32>,
    /// The one from on board a vehicle, beside the list.
    pub aboard: Option<u32>,
    pub link: bool,
    pub missing: bool,
    pub earlier: bool,
    pub later: bool,
    pub more: Option<Direction>,
    /// Only the times are asked for again, by the app.
    pub refreshing: bool,
    /// When they were answered, and from when on they are old.
    pub at: Option<f64>,
    pub old_at: Option<f64>,
    /// When they have to be there, for the journeys of the list.
    pub deadline: Option<u32>,
    /// Counts the trips that were planned.
    pub trip: u32,
    pub auto: bool,
    /// Where an id of before leads to now.
    pub aliases: BTreeMap<String, String>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    #[default]
    Idle,
    Loading,
    Loaded,
    // There is no way.
    NoRoute,
    Failed,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Why {
    SameEnds,
    NoWay,
    // None in the time they gave.
    NoneInRange,
    // The timetable does not have that day.
    Outside,
    ViaAtEnd,
    AdjacentVias,
    Unsupported,
    // The engine gave no answer: the app knows why.
    Engine,
}
