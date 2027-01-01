//! What an app tells of the hikes, and what it gets back. Times are milliseconds since 1970, places longitude and latitude, heights metres.
use crate::sports::wire::{Ll, Ticket, View};
use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Action {
    /// How everything stands now, and at most one thing that happened.
    Step(Box<Now>),
    /// A hike as a GPX file, to send to a watch or another app. Null: there is no such hike.
    Gpx(Which),
    /// The add-on is switched off.
    Stop(Ticket),
}
#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Action),"actions":{
        "step":schema_for!(Reply),"gpx":schema_for!(Option<Gpx>),"stop":schema_for!(bool)}})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Now {
    /// Any number the app chose. All is kept in memory under it until `stop`.
    pub id: u32,
    /// The app's clock, and how far it is ahead of the one of the fixes.
    pub now: f64,
    pub offset: f64,
    /// The list is open: with this text in its search field, or the routes in view.
    pub list: bool,
    pub query: String,
    pub view: Option<View>,
    /// The language of swisstopo's names.
    pub lang: String,
    /// The hike whose page is open or whose trail is on the map.
    pub show: Option<String>,
    /// Their walking speed of Settings (km/h).
    pub speed: f64,
    /// The app may not know where they are: what was known of the walk is forgotten.
    pub blind: bool,
    /// What is stored of `keep`, at first and where somebody else changed it since. Empty: nothing is.
    pub kept: Option<String>,
    /// So many characters fit, where the room is shared.
    pub room: Option<usize>,
    pub did: Did,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Did {
    /// The fix that came; as a hike is opened, those of the last minutes too.
    pub fixes: Vec<Fix>,
    /// The answer to one of `ask`.
    pub file: Option<File>,
    pub tap: Option<Tap>,
    pub import: Option<Import>,
    pub rename: Option<Rename>,
    /// The hike of theirs to delete.
    pub delete: Option<String>,
    /// What `keep` said just now could not be stored.
    pub failed: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Tap {
    /// The hike that is shown, walked the other way.
    Reverse,
    /// Look or load again, at once.
    Again,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize)]
pub struct Fix {
    pub t: f64,
    pub ll: Ll,
    pub acc: f64,
}
/// None: it could not be read.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct File {
    pub id: u64,
    pub text: Option<String>,
}
/// A GPX file as it is, in Base64; of one of more than 50 MB only the start, a byte more than that.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Import {
    pub name: String,
    pub bytes: String,
}
/// Another name and stretch for the hike that is shown.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize)]
pub struct Rename {
    pub name: String,
    pub stretch: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Which {
    pub id: u32,
    pub hike: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Gpx {
    pub name: String,
    pub text: String,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    /// To ask swisstopo, each answered with `file` whatever came of it.
    pub ask: Vec<Ask>,
    /// To store in place of what is, before the rest is done; `failed` if it cannot be.
    pub keep: Option<String>,
    /// Not all that is stored could be read: put it aside first.
    pub damaged: bool,
    /// Call again after so many seconds if nothing happens before.
    pub wait: Option<f64>,
    /// To say once.
    pub say: Option<Say>,
    /// Open this hike's page now. Empty: back to the list.
    pub open: Option<String>,
    /// The list and the hike that is shown, where they changed: the app keeps the last ones.
    pub list: Option<List>,
    pub hike: Option<Hike>,
    pub page: Page,
    /// How far they are along the hike that is shown. None: not on it.
    pub walk: Option<Walk>,
    /// They are where it is: the exact position is wanted.
    pub around: bool,
}
/// `body`: to post as `application/x-www-form-urlencoded`, without a charset.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Ask {
    pub id: u64,
    pub url: String,
    pub body: Option<String>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Say {
    /// "That file is too big for a hike.", "No track found in that file."
    TooBig,
    NoTrack,
    /// There is no room for more hikes: one of theirs has to go first.
    NoRoom,
    /// It is only here until the app is closed.
    NotKept,
    /// A change, or the deletion, could not be stored: all is as before.
    NotSaved,
    NotDeleted,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct List {
    /// Theirs that match what is typed, the newest first.
    pub mine: Vec<Row>,
    /// The signed routes in view or by that name.
    pub found: Vec<Row>,
    pub state: Found,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Found {
    #[default]
    Looking,
    Ready,
    /// The map shows too much for a list.
    Far,
    /// swisstopo did not answer.
    Lost,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Row {
    /// "s:" and swisstopo's id ("s:38.01"), or "g:" and one of their own.
    pub id: String,
    pub name: String,
    /// "Plaffeien (Zollhaus) – Gurnigelbad"
    pub stretch: String,
    /// The number on a signed route's green field.
    pub sign: Option<Sign>,
    /// Of theirs only.
    pub km: Option<f64>,
    /// It is only here until the app is closed.
    pub unsaved: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Sign {
    pub number: u32,
    pub tier: Tier,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Tier {
    National,
    Regional,
    Local,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Page {
    /// None is asked for.
    #[default]
    None,
    Loading,
    /// It could not be loaded.
    Lost,
    /// `hike` is the one asked for.
    Open,
}
/// A hike to draw. Nobody walked between the end of one part and the start of the next.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Hike {
    pub id: String,
    pub name: String,
    pub stretch: String,
    pub sign: Option<Sign>,
    pub km: f64,
    /// The walking time, to five minutes.
    pub minutes: u32,
    pub parts: Vec<Vec<Ll>>,
    /// The heights are still on their way.
    pub measuring: bool,
    /// None: no heights are known.
    pub profile: Option<Profile>,
}
/// The heights along the way, and up and down in all. `starts`: where the parts after the first one begin in `samples`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Profile {
    pub samples: Vec<Sample>,
    pub starts: Vec<usize>,
    /// Where the way ends on the scale of their `km`.
    pub end: f64,
    pub low: f64,
    pub high: f64,
    pub up: u32,
    pub down: u32,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Sample {
    pub km: f64,
    pub height: f64,
    pub ll: Ll,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Stage {
    /// No fix for a while: one is missing.
    #[default]
    Waiting,
    /// Too far off the trail, or for too long, to say more.
    Off,
    /// On it, but not yet clear where or which way.
    Unsure,
    Arrived,
    On,
}
/// How far they are. From `at` on only while `on`, or `arrived`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Walk {
    pub stage: Stage,
    /// Beside the trail for a while.
    pub off: bool,
    /// From its end to its start.
    pub reverse: bool,
    /// Where they are in the profile.
    pub at: Option<f64>,
    pub height: Option<f64>,
    /// Kilometres still to go, and from where they set off.
    pub left: f64,
    pub gone: f64,
    /// None: the heights are not known, or not yet.
    pub up: Option<u32>,
    pub down: Option<u32>,
    /// To five minutes.
    pub minutes: Option<u32>,
    /// To five minutes; none also where it would be another day.
    pub arrival: Option<f64>,
}
