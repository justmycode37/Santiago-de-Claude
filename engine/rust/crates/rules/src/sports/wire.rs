//! What an app tells of the ski or the bike add-on, and what it gets back. Times are milliseconds since 1970, durations seconds, places longitude and latitude.
use super::area::{Area, Info};
use serde::{Deserialize, Serialize};

macro_rules! numbers {
    ($name:ident, $n:literal) => {
        #[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize, Serialize)]
        pub struct $name(pub [f64; $n]);
        impl std::ops::Deref for $name {
            type Target = [f64; $n];
            fn deref(&self) -> &Self::Target {
                &self.0
            }
        }
        #[cfg(feature = "bindings")]
        impl schemars::JsonSchema for $name {
            fn schema_name() -> std::borrow::Cow<'static, str> {
                stringify!($name).into()
            }
            fn inline_schema() -> bool {
                true
            }
            fn json_schema(generator: &mut schemars::SchemaGenerator) -> schemars::Schema {
                Vec::<f64>::json_schema(generator)
            }
        }
    };
}
numbers!(Ll, 2);
numbers!(Bounds, 4); // west, south, east, north

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Action {
    /// How everything stands now, and at most one thing that happened.
    Step(Box<Now>),
    /// What one can do at a place.
    At(At),
    /// How the lifts of an area are at this moment, as far as somebody told.
    Lifts(Lifts),
    /// The add-on is switched off. The answer: what is still to be kept.
    Stop(Ticket),
}
#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Action),"actions":{
        "step":schema_for!(Reply),"at":schema_for!(Here),"lifts":schema_for!(Option<LiftsNow>),"stop":schema_for!(Option<String>)}})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Sport {
    #[default]
    Ski,
    Mtb,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Ticket {
    pub id: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Now {
    /// Any number the app chose for this add-on. All is kept in memory under it until `stop`.
    pub id: u32,
    pub sport: Sport,
    /// The app's clock, and how far it is ahead of the device's, by which the fixes are.
    pub now: f64,
    pub offset: f64,
    /// Where they are, or were not long ago.
    pub you: Option<Ll>,
    pub view: Option<View>,
    /// Areas that are looked at, beside those in view and those they are in.
    pub open: Vec<String>,
    /// Their speed is measured.
    pub track: bool,
    /// The saved Home, and whether they ride a journey's vehicle: nothing begins to be measured there.
    pub home: Option<Ll>,
    pub aboard: bool,
    /// The speed they picked (km/h), or that it is their own one.
    pub kmh: Option<f64>,
    pub mine: bool,
    /// What is stored of `keep`, at first and where somebody else changed it since. Empty: nothing is.
    pub kept: Option<String>,
    /// LiftRadar may be asked, and ways count with what it says.
    pub busy: bool,
    /// The way that is shown.
    pub way: Option<Goal>,
    pub did: Did,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct View {
    pub bounds: Bounds,
    pub zoom: f64,
}

/// A way to a place, from where they are or from a start of their own.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Goal {
    /// Another number for each way asked for.
    pub n: u32,
    pub to: Ll,
    /// The area it was tapped in.
    pub area: Option<String>,
    pub from: Option<Ll>,
    /// It begins a journey: no lift is ridden down.
    pub down: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Did {
    pub fix: Option<Fix>,
    /// The answer to one of `ask`.
    pub file: Option<File>,
    pub tap: Option<Tap>,
    /// The route of the way that they chose.
    pub choose: Option<usize>,
    /// They want to know which lifts of this area are open, also while `busy` is off. Nothing but `lifts` tells it then.
    pub lifts: Option<String>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Tap {
    /// The app is in front again, or the network is back.
    Front,
    /// It goes out of sight, and may be ended there.
    Leave,
    /// Nothing more is measured today, or it is again after all.
    Pause,
    Resume,
    /// "Delete my history".
    Delete,
}

/// A fix as the phone gave it, by the device's clock.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize)]
pub struct Fix {
    pub t: f64,
    pub ll: Ll,
    pub acc: f64,
    /// Its own speed (m/s).
    pub speed: Option<f64>,
    /// Above the sea, where the phone knows it well (m).
    pub height: Option<f64>,
    #[serde(default)]
    pub simulated: bool,
}
/// None: it could not be read.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct File {
    pub id: u64,
    pub text: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    /// Files to read, each answered with `file` whatever came of it.
    pub ask: Vec<Ask>,
    /// To store in place of what is. Empty: what is stored goes.
    pub keep: Option<String>,
    /// What is stored is no history: put it aside first.
    pub damaged: bool,
    /// Call again after so many seconds if nothing happens before.
    pub wait: Option<f64>,
    /// All areas, once they are read, and the operators' piste maps.
    pub areas: Option<Vec<Info>>,
    pub maps: Option<Vec<PisteMap>>,
    /// The areas just read, and those to forget.
    pub read: Vec<Area>,
    pub gone: Vec<String>,
    /// What does not change goes without these: the app keeps the last ones.
    pub way: Option<Ways>,
    pub stats: Option<Measured>,
    pub show: Show,
}
/// A file of the add-on, or an address of LiftRadar.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Ask {
    pub id: u64,
    pub file: String,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Show {
    /// How closely the position is needed to measure their speed.
    pub level: Level,
    /// It has ended by itself: nothing was measured for hours.
    pub ended: bool,
    /// They stopped it for today.
    pub stopped: bool,
    /// The map shows the area they are in.
    pub you: bool,
    /// The areas that the map draws.
    pub view: Vec<String>,
    /// Once in each area they come to: its name.
    pub welcome: Option<String>,
    /// The piste map of where they are.
    pub piste: Option<String>,
    /// The list of areas could not be read.
    pub lost: bool,
    /// The way is being looked for.
    pub finding: bool,
    /// Another number whenever `lifts` may say something else.
    pub lifts: u32,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Level {
    #[default]
    Off,
    /// They stay where they are: a rough place now and then tells when they go on.
    Rest,
    Measure,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Serialize)]
pub struct PisteMap {
    pub area: String,
    pub url: String,
    /// Its size. None: a page to open, not a picture.
    pub size: Option<Ll>,
}

/// Their speeds. `paces`: the presets from slow to fast, then their own one once enough was measured. `picked`: the one that ways count with.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Measured {
    pub paces: Vec<Pace>,
    pub picked: usize,
    pub stats: Option<Stats>,
}
/// On an easy run or the flat (km/h), and the metres climbed in an hour (bikes).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Pace {
    pub kmh: f64,
    pub climb: f64,
}
/// The last day ("2026-12-24") beside all days.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Stats {
    pub day: String,
    pub rows: Vec<Stat>,
}
/// `kind`: a run's difficulty ("easy"), or a trail's direction and difficulty ("down2").
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Stat {
    pub kind: String,
    pub day: Option<Tally>,
    pub all: Tally,
}
/// Seconds, metres, metres risen and the top speed (km/h).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Tally {
    pub s: f64,
    pub m: f64,
    pub dz: f64,
    pub top: f64,
}

/// What came of a way asked for.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Serialize)]
pub struct Ways {
    pub n: u32,
    /// The name and id of the area it is in.
    pub area: String,
    pub id: String,
    /// Where it starts. None: nowhere yet.
    pub from: Option<Ll>,
    /// The quickest at each difficulty, the easiest first, and the one that is shown.
    pub routes: Vec<Route>,
    pub chosen: usize,
    pub why: Option<Why>,
}
/// Why there is no way.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Why {
    /// The place is in no area.
    Outside,
    /// An area could not be read.
    Lost,
    /// No start is known in its area.
    Start,
    None,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Route {
    pub seconds: f64,
    pub metres: f64,
    pub up: f64,
    pub down: f64,
    pub hardest: i32,
    pub legs: Vec<Leg>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Leg {
    pub kind: LegKind,
    pub name: String,
    /// A lift's kind.
    pub lift: Option<String>,
    /// A run's or trail's difficulty as mapped.
    pub grade: Option<i32>,
    pub metres: f64,
    pub seconds: f64,
    pub up: f64,
    pub down: f64,
    pub line: Vec<Ll>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum LegKind {
    Way,
    Lift,
    Walk,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct At {
    pub id: u32,
    pub p: Ll,
    /// The area it was tapped in.
    pub area: Option<String>,
    /// Where a way there would start, or the trip that is planned does: their own pick, else the trip's, else where they are.
    pub start: Option<Ll>,
    pub trip: Option<Ll>,
    pub you: Option<Ll>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Here {
    /// The areas it is in or beside, the nearest first.
    pub areas: Vec<String>,
    /// The one on whose slopes or trails it is.
    pub on: Option<String>,
    /// A way can start from where they are or their own start. `outside`: they are elsewhere, so the place is one to travel to.
    pub begins: bool,
    pub outside: bool,
    /// Where the pictures of these areas show it.
    pub pictures: Vec<Picture>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Picture {
    pub url: String,
    pub xy: Ll,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Lifts {
    pub id: u32,
    pub area: String,
    pub now: f64,
    /// For a bike area the ski add-on, whose areas have some of the same lifts: what is closed there is closed here.
    pub ski: Option<u32>,
}
/// None: LiftRadar may not be asked. `asking`: its answer is on the way.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct LiftsNow {
    pub asking: bool,
    /// One for each lift of the area.
    pub lifts: Vec<LiftNow>,
    /// The oldest report. None: nothing is known, or nothing of the last twelve hours.
    pub told: Option<Told>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Serialize)]
pub struct LiftNow {
    pub open: Option<bool>,
    /// The same for a day on skis: only what was reported today, while the lifts run.
    pub today: Option<bool>,
    /// The usual minutes to wait. 0: outside the usual opening hours.
    pub minutes: u32,
    pub told: Option<Told>,
}
/// When a report was made. `read`: only when LiftRadar read it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Told {
    pub at: f64,
    pub read: bool,
}
