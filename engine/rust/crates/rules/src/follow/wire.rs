//! What an app tells of a followed journey, and what it gets back. Times are milliseconds on the clock the journey is followed by, but where it says otherwise.
use crate::geo::Place;
use crate::live::Notice;
use crate::motion::Fix;
use crate::ride::watch::Which;
use crate::timeline::{Laid, Lay, Told, Via};
use crate::tracking::follow::{onward::Start, BoardingAt, Live, Reading, View};
#[cfg(test)]
use crate::tracking::projection::Mode;
use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Action {
    /// A journey laid out as it is now, where nobody follows it: its steps, their times and their lines.
    Lay(Box<Lay>),
    /// How everything stands now, and at most one thing that came of what was asked for or tapped.
    Step(Box<Now>),
    /// Nothing is followed any more. The answer: the alarms to take back.
    Stop(Stop),
    /// The app was started, and a journey was followed when it ended. What becomes of that.
    Back(Back),
}
#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Action),"actions":{"lay":schema_for!(Option<Laid>),"step":schema_for!(Reply),"stop":schema_for!(Vec<Alarm>),"back":schema_for!(Return)}})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Stop {
    pub id: u32,
    /// `keep` of the last reply that had one, for alarms of before the app was ended.
    pub kept: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Now {
    /// Any number the app chose for what it follows. It is kept in memory under it until `stop`.
    pub id: u32,
    /// That clock now, and how far it is ahead of the device's.
    pub now: f64,
    #[serde(default)]
    pub offset: f64,
    /// Only to look: nothing of it counts, nothing is asked for, and `show` is how it would be then.
    #[serde(default)]
    pub peek: bool,
    /// Somebody sees the app, or will see what it says.
    #[serde(default)]
    pub seen: bool,
    /// Nobody looks at it just now, though it goes on.
    #[serde(default)]
    pub hidden: bool,
    /// The phone has a network; and its engine has no live times to give.
    #[serde(default)]
    pub online: bool,
    #[serde(default)]
    pub timetable_only: bool,
    /// The phone saves its battery. It gives the app only rough positions.
    #[serde(default)]
    pub low_power: bool,
    #[serde(default)]
    pub rough: bool,
    /// The journey is open, and nobody follows it: it does not end.
    #[serde(default)]
    pub browsing: bool,
    /// It went on by itself after the app was ended. They may be somewhere else by now.
    #[serde(default)]
    pub returned: bool,
    /// Another vehicle than planned may be offered.
    #[serde(default)]
    pub offers: bool,
    /// The phone may still say where they are, where no fix does now.
    #[serde(default)]
    pub located: bool,
    /// "Get off now" is wanted. None: nobody knows yet, as while they are asked whether notices may be shown. That is not "no": what was said stays.
    /// `rings`: the device says those that were booked by itself, also while the app sleeps.
    pub alight: Option<bool>,
    #[serde(default)]
    pub rings: bool,
    /// Counts the plans that were installed, and the changes of what is told in `trip`.
    pub journey: i64,
    pub version: i64,
    /// The journey. Only sent after `needsTrip`.
    pub trip: Option<Told>,
    /// That of the engine's clock (ms), where it is another. The places of the vehicles go by it.
    pub engine_now: Option<f64>,
    /// What the rules work out of it. (Their own tests may say it themselves.)
    #[cfg(test)]
    pub layout: Option<Vec<Line>>,
    #[cfg_attr(not(test), serde(skip))]
    #[cfg_attr(test, serde(default))]
    pub steps: Vec<Live>,
    #[cfg(test)]
    #[serde(default)]
    pub vias: Vec<Via>,
    #[cfg_attr(not(test), serde(skip))]
    pub planned: Option<f64>,
    #[cfg_attr(not(test), serde(skip))]
    pub end: Option<f64>,
    pub destination: Option<Place>,
    #[serde(default)]
    pub starts_elsewhere: bool,
    /// How fast they walk (m/s), and the margin (s) they want at a change.
    pub pace: f64,
    #[serde(default)]
    pub margin_s: f64,
    /// The settings that plans are made with, in any words: others end what was asked for with them.
    #[serde(default)]
    pub options: String,
    /// The last fixes as the phone gave them, by the device's clock. Those known already may be among them.
    #[serde(default)]
    pub fixes: Vec<Fix>,
    /// Fixes of before this moment (device) say nothing of the vehicle they are in.
    pub rides_since: Option<f64>,
    /// The number of the tracker of the vehicle they are in (`own`).
    pub own: Option<u32>,
    /// `keep` of the last reply that had one, before the app was ended.
    pub kept: Option<String>,
    #[serde(default)]
    pub did: Did,
}

/// The line of a step.
#[cfg(test)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Line {
    pub mode: Mode,
    pub points: Vec<Place>,
    /// How far each point is along it (km).
    pub km: Vec<f64>,
    /// So many of the points are of pieces already walked (`take`).
    #[serde(default)]
    pub walked: usize,
    /// Where no way is known (km).
    #[serde(default)]
    pub guesses: Vec<Span>,
    /// The floor of each point, where that is known of the line.
    #[serde(default)]
    pub levels: Vec<Option<f64>>,
    /// The stops of a ride (km).
    #[serde(default)]
    pub stops: Vec<f64>,
}
#[cfg(test)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Span {
    pub a: f64,
    pub b: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Did {
    /// What came of asking for `hear`.
    pub heard: Option<Heard>,
    /// The answers to `walk`, `look` and `plan`.
    pub walk: Option<Walked>,
    pub trips: Option<Trips>,
    pub way: Option<Planned>,
    /// They take the offer.
    pub accept: Option<Ticket>,
    pub dismiss: bool,
    /// They want another way from where they are: `another` is the answer, now or later.
    pub another: Option<Want>,
    /// What they say to the `question`. No answer is no.
    pub been: Option<Been>,
    /// They chose something else meanwhile.
    pub cancel: bool,
    /// Where they were counts no more.
    pub forget: Option<Forget>,
    /// The device has forgotten the alarms.
    pub rebook: bool,
    pub station: Option<Matched>,
}
/// The engine's `RefreshResponse`. None: nothing came.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Heard {
    pub id: u32,
    pub answer: Option<String>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Ticket {
    pub id: u64,
}
/// Another way to the same place. `vias`: by these, where they changed them. `behind`: so many of the journey's were not shown them to be changed (`been`).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Want {
    pub vias: Option<Vec<Via>>,
    pub behind: usize,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Been {
    pub id: u32,
    pub yes: bool,
}
/// The way on from here. No line: there is none (`refused`), or nobody answered.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Walked {
    pub id: u32,
    pub line: Option<Vec<Place>>,
    /// It is a straight line, or begins with one up to this point of it.
    #[serde(default)]
    pub approximate: bool,
    pub start: Option<f64>,
    #[serde(default)]
    pub refused: bool,
}
/// The vehicles around: the engine's `AroundResponse`. None: nobody answered.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Trips {
    pub id: u64,
    pub answer: Option<String>,
}
/// The way on from a vehicle, in the engine's words (`PlanResponse.onward`). None: there is none, or nobody answered (`down`).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Planned {
    pub id: u64,
    pub way: Option<String>,
    #[serde(default)]
    pub down: bool,
}
/// `switched`: the fixes were of a simulation, or are from now on. Nothing they said holds.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Forget {
    #[serde(default)]
    pub switched: bool,
}
/// Where a station's plan has them on a walk: so many metres after `fromKm` of the step.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Matched {
    pub step: usize,
    pub metres: f64,
    #[serde(default)]
    pub from_km: f64,
    /// They stand at the platform of the ride after it, or at another one.
    #[serde(default)]
    pub there: bool,
    #[serde(default)]
    pub elsewhere: bool,
    /// The metres before were on another line.
    #[serde(default)]
    pub new_line: bool,
    /// They went another way: nothing is matched yet, the answer is `take`.
    pub strayed: Option<Strayed>,
}
/// The station's way begins anew at `to`, on this floor.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Strayed {
    pub to: Place,
    pub level: Option<f64>,
    /// So many metres after `fromKm` they were first seen on the way before.
    pub joined: Option<f64>,
    /// Where they went since.
    pub past: Option<WalkedPiece>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    /// Nothing was done: the same once more, with `trip`.
    pub needs_trip: bool,
    /// The way they went for is theirs: tell it from now on (`trip.ways`), with what is walked of it.
    pub take: Option<Take>,
    pub show: Option<Show>,
    /// Ask the engine on this device, and tell what it says in `did`. `hear`: the live times of the journey, and it is told that nothing came too.
    pub hear: Option<Hear>,
    pub walk: Option<WalkAsk>,
    pub look: Option<Look>,
    pub plan: Option<Plan>,
    /// Plan this other way now. It is waited a moment for a position that may be about to come.
    pub another: Option<Way>,
    /// The offer was taken, and the journey is that of the other vehicle now: this step is the ride with it.
    pub onto: Option<Onto>,
    /// That of `onto`, before it is.
    #[cfg_attr(not(test), serde(skip))]
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub(super) replace: Option<Replace>,
    /// The offer was taken by this `accept`. `install`: its plan is installed now. `rejected`: it is of no use any more.
    pub accepted: bool,
    pub install: bool,
    pub rejected: bool,
    /// What they accepted came to nothing else: the clock, the settings or the plan are others now, or its trip is not at hand any more.
    /// It ends in exactly one of `install`, `rejected` and `lost`, in this reply or a later one, unless they end it (`cancel`).
    pub lost: bool,
    pub alarms: Vec<Alarm>,
    /// To store with the journey, where it is other than before.
    pub keep: Option<String>,
}
impl Reply {
    /// This one, and the next one right after it.
    pub(super) fn then(self, next: Self) -> Self {
        let mut alarms = self.alarms;
        alarms.extend(next.alarms);
        Self {
            walk: next.walk.or(self.walk),
            look: next.look.or(self.look),
            plan: next.plan.or(self.plan),
            another: next.another.or(self.another),
            accepted: self.accepted || next.accepted,
            install: self.install || next.install,
            rejected: self.rejected || next.rejected,
            keep: next.keep.or(self.keep),
            alarms,
            ..next
        }
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Onto {
    pub step: usize,
    pub which: Which,
}
#[derive(Serialize)]
pub(super) struct Replace {
    pub step: usize,
    pub key: String,
    pub which: Which,
}
/// The engine's `RefreshRequest`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Hear {
    pub id: u32,
    pub question: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Take {
    pub step: usize,
    /// Goes into the way that is told from now on (`trip.ways`).
    pub ends: String,
    /// All that is behind them then.
    pub walked: Vec<WalkedPiece>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct WalkedPiece {
    pub points: Vec<Place>,
    #[serde(default)]
    pub levels: Vec<f64>,
    /// No way is known there.
    #[serde(default)]
    pub guess: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WalkAsk {
    pub id: u32,
    pub step: usize,
    pub from: Place,
    /// Which way they go there.
    pub heading: Option<f64>,
    pub time: u32,
    pub limit_s: Option<u32>,
}
/// Which vehicles are within so many metres.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Look {
    pub id: u64,
    pub center: Place,
    pub heading: Option<f64>,
    pub half: f64,
}
/// The way on from the vehicle `key`, which is between these stops. `taking`: they have accepted it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Plan {
    pub id: u64,
    pub key: String,
    pub last_seq: i32,
    pub next_seq: Option<i32>,
    pub taking: bool,
    /// By way of these of the journey's vias.
    pub vias: Vec<Stay>,
}
/// The other way they want: from where `onward` says (`start`), by way of these. `leave`: it has not begun yet, and sets out from its own start at this time.
/// `been`: so many of the journey's vias are behind them.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Way {
    pub start: Option<Start>,
    pub leave: Option<f64>,
    pub vias: Vec<Stay>,
    pub been: usize,
}
/// The via `n`, from the first, of those they want, or else of the journey's, and how long they still want to stay there (s).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Stay {
    pub n: usize,
    pub stay_s: f64,
}
/// "Get off now" of a ride: said now, or booked for a time, or taken back.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Debug, PartialEq, Serialize)]
pub struct Alarm {
    pub key: String,
    /// None: the journey has it no more.
    pub step: Option<usize>,
    pub kind: AlarmKind,
    pub at: Option<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum AlarmKind {
    Now,
    Book,
    Off,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Show {
    #[serde(flatten)]
    pub view: View,
    pub track: Option<On>,
    /// They have arrived, and a fix elsewhere does not change that any more.
    pub settled: bool,
    /// Where the fixes have them by themselves, off any line.
    pub fix: Option<Reading>,
    /// The rides they have been on.
    pub riding: Vec<usize>,
    pub boarding: BoardingAt,
    /// The rides that they got off too early, that left without them, and that they got off last where they were to.
    pub early: Option<usize>,
    pub gone: Option<usize>,
    pub passed: Option<usize>,
    pub offer: Option<Offer>,
    /// The way on from where they are is being asked for (`walk`).
    pub asking: bool,
    /// They are in a vehicle that is none of the journey.
    pub other: bool,
    /// So many of the vias, from the first, look done with, and how long they still want to stay at the one where they are (s).
    pub been: usize,
    pub staying: f64,
    /// Ask them this. What they wanted waits for the answer (`been`).
    pub question: Option<ViaAsked>,
    /// The ride of which "Get off now" was said.
    pub get_off: Option<usize>,
    /// The journey as it is by all this.
    pub trip: Option<Laid>,
    /// Where they are on it, for the map that goes along with them: handed on to its channel `along` as it is. None: nobody follows it.
    pub lead: Option<String>,
    #[cfg(test)]
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub marks: Vec<Mark>,
    #[serde(flatten)]
    pub care: Care,
}
/// "Have you been there?", of the journey's via with this number from the first.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct ViaAsked {
    pub id: u32,
    pub via: usize,
}
/// How it is watched.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Care {
    /// It is over: they arrived a while ago, or it ended long ago.
    pub over: bool,
    /// It went on by itself, and they are clearly somewhere else: it ends, and is offered instead.
    pub elsewhere: bool,
    /// How closely positions are asked for, and whether the screen stays on for it.
    pub precision: Precision,
    pub awake: bool,
    /// The live times shown are old: without a network, or because none have come for a while.
    pub notice: Notice,
    /// When the engine last had live times of all of it.
    pub checked: Option<f64>,
}
/// As little as the step under way allows, for the battery. `ride`: they are in a vehicle, with a while to go.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Precision {
    #[default]
    Off,
    Coarse,
    Ride,
    Precise,
}

/// A journey that was followed when the app ended.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Back {
    pub now: f64,
    /// When it is over by what is known, and since when it was followed.
    pub end: Option<f64>,
    pub since: Option<f64>,
    /// This app can ask whether to go on with it.
    #[serde(default)]
    pub asks: bool,
    /// Only what it is was kept, and it has to be looked for.
    #[serde(default)]
    pub partial: bool,
    /// Its live times have been asked for since. `end` is by them.
    #[serde(default)]
    pub heard: bool,
    /// They said that they want to go on.
    #[serde(default)]
    pub wanted: bool,
    /// They are somewhere else (`show` of a look at it), or have begun something else.
    #[serde(default)]
    pub elsewhere: bool,
    #[serde(default)]
    pub busy: bool,
}
/// `hear`: ask for its live times, and then this once more. It should be over, but the train may have become later. `offer`: ask them whether to go on.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Return {
    Go,
    Hear,
    Offer,
    Over,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct On {
    pub i: usize,
    pub km_in: f64,
    /// Along the journey (km), and off its line (m).
    pub km: f64,
    pub d: f64,
    /// Metres along the platform they got off at to their walk.
    pub aside: f64,
    /// So far they surely are, where no way is known.
    pub walked_km_in: Option<f64>,
    pub off: bool,
    pub on_route: bool,
    pub arrived: bool,
    pub missed: Option<usize>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Offer {
    pub id: u64,
    pub key: String,
    pub next_seq: Option<i32>,
    pub kind: OfferKind,
    pub which: Which,
    /// When they arrive by it, and how many minutes later than by the journey.
    pub arrival: f64,
    pub later: i64,
}
/// `Taken`: it goes in the place of a ride of the journey already. `Still`: it is a ride of the journey, which they did not get off.
/// `Times`: the same rides as the journey's, at other times. `Vehicle`: any other.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum OfferKind {
    Taken,
    Still,
    Times,
    Vehicle,
}
/// What is known of a step: when it was seen ahead of them last, and when they came to its end and where that was.
/// `walked`: some of a walk is behind them.
/// Of a walk from where they were (`pieces`): when they come there, seconds for each metre, how long all of it takes, and how long one asked for in its place may take (s).
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Mark {
    pub walked: bool,
    pub seen: Option<f64>,
    pub got: Option<f64>,
    pub place: Option<Place>,
    pub eta: Option<f64>,
    pub rate: Option<f64>,
    pub walk_s: Option<f64>,
    pub minutes: Option<u32>,
    pub limit_s: Option<u32>,
}
