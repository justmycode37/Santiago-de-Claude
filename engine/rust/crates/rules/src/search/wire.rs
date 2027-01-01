//! What an app tells of a search field or of a list of places on its map, and what it gets back. Times are milliseconds.
use super::lines::Vehicle;
use super::places::Found;
use super::tiles::Map;
use crate::geo::Place;
use serde::{Deserialize, Serialize};

/// West, south, east, north.
pub type Box4 = [f64; 4];

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Action {
    /// How things stand around a field now, and what came of it: something typed or tapped, an answer, or only that the time of `wake` is there.
    Step(Box<Now>),
    /// Places of the map that the device has read. They are kept for all fields.
    Map(Map),
    /// The field is not needed any more.
    Stop(Stop),
}
#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Action),"actions":{"step":schema_for!(Reply),"map":schema_for!(bool),"stop":schema_for!(bool)}})
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Stop {
    pub id: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Now {
    /// Any number the app chose for this field or list. It is kept in memory under it until `stop`.
    pub id: u32,
    /// Since 1970.
    pub now: f64,
    pub field: Field,
    /// The middle of the map and what of it is in view, where they are, and where their trip starts if they chose that.
    pub center: Option<Place>,
    pub view: Option<Vec<f64>>,
    pub gps: Option<Place>,
    pub start: Option<Place>,
    pub online: bool,
    /// The engine on this device can answer.
    pub engine: bool,
    /// A line on the map can be shown.
    pub lines: bool,
    /// The add-ons that have a category: "language", "hikes", "skiday". With "newcomer", what is for newcomers goes first.
    pub offers: Vec<String>,
    /// Only where it is other than last time.
    pub library: Option<Library>,
    pub did: Did,
}
/// What is picked is for: an end of the trip, a stop on the way, or Home, Work or a favourite.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Field {
    #[default]
    To,
    From,
    Via,
    Saved,
}

/// The places they saved, and what they searched for before, the last first.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Library {
    pub saved: Vec<Kept>,
    pub recent: Vec<Kept>,
}
/// A place, or with `key` a category, or without `at` a trip.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Kept {
    pub title: String,
    pub at: Option<Place>,
    pub id: Option<String>,
    pub kind: String,
    pub origin: String,
    pub name: Option<String>,
    pub role: Option<String>,
    pub key: Option<String>,
    /// When it was used last, and how much until then (`place-store`).
    pub t: f64,
    pub s: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Did {
    /// The text in the field now.
    pub typed: Option<String>,
    /// The arrow of a row: `text` comes back for the field.
    pub fill: Option<Fill>,
    pub tap: Option<Pick>,
    /// `go` comes back, at once or with a later answer.
    pub enter: bool,
    /// Look once more for what did not answer.
    pub again: bool,
    /// The field was left: nothing is asked for any more, and nothing follows.
    pub leave: bool,
    /// Places for a list on the map.
    pub list: Option<List>,
    pub answers: Vec<Answer>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Fill {
    pub title: String,
    /// The line below it, of an address.
    pub address: Option<String>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize)]
pub struct Pick {
    pub of: Of,
    pub i: usize,
}
/// One of `show`: a row, a category (`offers`) or a line. Or of the library. Or the places among the rows, all on the map. Or nothing was found.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Of {
    Row,
    Offer,
    Line,
    Saved,
    Recent,
    Pins,
    Nothing,
}
/// The best places of a kind (the key of an `Offer`), or those a text finds. `here`: only in what is in view.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize)]
pub struct List {
    pub text: String,
    #[serde(default)]
    pub here: bool,
}
/// What came of an `Ask`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Answer {
    pub id: u64,
    pub rows: Vec<Found>,
    pub vehicles: Vec<Vehicle>,
    /// Nobody answered. There may be rows that the app has of its own.
    pub failed: bool,
    /// Why there may be more places on the map than were read.
    pub missing: Option<Say>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Reply {
    pub asks: Vec<Ask>,
    /// Ask again after so long if nothing else happens.
    pub wake: Option<f64>,
    /// Where it is other than before.
    pub show: Option<Show>,
    pub text: Option<String>,
    pub go: Option<Go>,
    /// The answers to asks before this one are not shown any more.
    pub since: u64,
}
/// Exactly one of them, for the engine on this device or what the app has read. The places that come are kept under `id`: the rows are some of them.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Ask {
    pub id: u64,
    pub find: Option<Find>,
    pub map: Option<MapAsk>,
    /// The vehicles in this box.
    pub vehicles: Option<Vec<f64>>,
    pub platform: Option<Platform>,
}
/// The engine's `SearchRequest`. Without `tags` nothing but the text goes in.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Find {
    pub q: String,
    pub limit: u32,
    pub tags: Vec<String>,
    pub named: Option<u32>,
    pub near: Option<Place>,
    pub radius: Option<u32>,
    pub within: Option<Vec<f64>>,
}
/// Read the map's places in these boxes (`map`), then answer. `q`: for what else the app finds by itself.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct MapAsk {
    pub q: String,
    pub near: Option<Place>,
    pub boxes: Vec<Vec<f64>>,
}
/// The platform with this sign at the first of the stations that has it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Platform {
    pub stations: Vec<String>,
    pub sign: String,
}

/// Act on this: card or destination (`card`) of a place, the category, the line, the trip, the places on the map.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Go {
    pub of: Of,
    pub i: usize,
    pub card: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Show {
    pub rows: Vec<Row>,
    /// The rows are of this kind, not of a name.
    pub category: Option<String>,
    /// Open ones were asked for: they are first.
    #[serde(rename = "openNow")]
    pub open_now: bool,
    /// More may come yet.
    pub busy: bool,
    /// What to say where there are no rows, or above them.
    pub say: Option<Say>,
    /// So many of the rows are places that "on the map" can show together; 0: that is not offered.
    pub pins: usize,
    /// Nothing typed: the categories for them now. Else those that the text names.
    pub offers: Vec<Offer>,
    pub lines: Vec<LineRow>,
    /// What of the library fits the text.
    pub saved: Vec<usize>,
    pub recent: Vec<usize>,
    /// Nothing typed: what else they search for often.
    pub frequent: Vec<usize>,
}
/// Partial: the engine did not answer, there are only places of the map.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Say {
    NoResults,
    NoConnection,
    Unavailable,
    Partial,
    PlacesComing,
    PlacesHeldBack,
    PlacesFailed,
}
/// The place `i` of the answer to `ask`, or of the `file` of the map; of neither, a point on the map that was typed.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Row {
    pub ask: Option<u64>,
    pub file: Option<u32>,
    pub i: usize,
    pub title: String,
    pub subtitle: String,
    pub kind: String,
    /// It has a card of its own, as a restaurant has: not a stop, an address or a town.
    pub place: bool,
    pub at: Option<Place>,
    pub metres: f64,
    pub category: String,
    pub address: String,
    pub open: Option<bool>,
    pub hours: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Offer {
    pub key: String,
    pub label: String,
    /// The add-on of that key opens. Else `list` with the key shows the places.
    pub addon: bool,
    pub newcomer: bool,
}
/// A line of that name on its way nearby: these vehicles of the answer, the nearest first.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct LineRow {
    pub ask: u64,
    pub vehicles: Vec<usize>,
    pub signs: Vec<String>,
    pub metres: f64,
}
