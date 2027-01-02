//! Of engine/proto/kante/v1/engine.proto what a journey is laid out by.
use prost::Message;

#[derive(Clone, Copy, PartialEq, Message)]
pub(super) struct Coord {
    #[prost(sfixed32, tag = "1")]
    pub lat_e7: i32,
    #[prost(sfixed32, tag = "2")]
    pub lon_e7: i32,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Line {
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(string, tag = "2")]
    pub category: String,
    #[prost(int32, tag = "3")]
    pub mode: i32,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Quay {
    #[prost(string, tag = "1")]
    pub id: String,
    #[prost(string, tag = "2")]
    pub sloid: String,
    #[prost(string, tag = "3")]
    pub station_id: String,
    #[prost(string, tag = "4")]
    pub station_name: String,
    #[prost(string, tag = "5")]
    pub label: String,
    #[prost(string, optional, tag = "6")]
    pub sectors: Option<String>,
    #[prost(message, optional, tag = "8")]
    pub pos: Option<Coord>,
    #[prost(int32, tag = "9")]
    pub precision: i32,
    #[prost(float, optional, tag = "10")]
    pub level: Option<f32>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct StopCall {
    #[prost(uint32, tag = "1")]
    pub seq: u32,
    #[prost(message, optional, tag = "2")]
    pub quay: Option<Quay>,
    #[prost(uint32, optional, tag = "3")]
    pub arr: Option<u32>,
    #[prost(uint32, optional, tag = "4")]
    pub dep: Option<u32>,
    #[prost(uint32, optional, tag = "5")]
    pub aimed_arr: Option<u32>,
    #[prost(uint32, optional, tag = "6")]
    pub aimed_dep: Option<u32>,
    #[prost(bool, tag = "8")]
    pub skipped: bool,
    #[prost(bool, tag = "10")]
    pub live: bool,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct RideLeg {
    #[prost(message, optional, tag = "1")]
    pub line: Option<Line>,
    #[prost(string, tag = "2")]
    pub headsign: String,
    #[prost(string, tag = "4")]
    pub trip_id: String,
    #[prost(string, tag = "5")]
    pub service_date: String,
    #[prost(message, optional, tag = "6")]
    pub from: Option<StopCall>,
    #[prost(message, optional, tag = "7")]
    pub to: Option<StopCall>,
    #[prost(message, repeated, tag = "8")]
    pub intermediate: Vec<StopCall>,
    #[prost(string, tag = "10")]
    pub path: String,
    #[prost(uint32, repeated, tag = "11")]
    pub path_at: Vec<u32>,
    #[prost(uint32, repeated, tag = "12")]
    pub straight_hops: Vec<u32>,
    #[prost(bool, tag = "13")]
    pub stay_on_board: bool,
    #[prost(bool, tag = "14")]
    pub onboard: bool,
    #[prost(bool, tag = "16")]
    pub cancelled: bool,
}
impl RideLeg {
    pub fn key(&self) -> String {
        format!("{}|{}", self.trip_id, self.service_date)
    }
    pub fn calls(&self) -> impl Iterator<Item = &StopCall> {
        self.from.iter().chain(&self.intermediate).chain(&self.to)
    }
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct WalkPoint {
    #[prost(message, optional, tag = "2")]
    pub pos: Option<Coord>,
    #[prost(message, optional, tag = "3")]
    pub quay: Option<Quay>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Floor {
    #[prost(float, optional, tag = "1")]
    pub level: Option<f32>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct WalkStep {
    #[prost(int32, tag = "1")]
    pub kind: i32,
    #[prost(float, optional, tag = "6")]
    pub level: Option<f32>,
    #[prost(float, optional, tag = "7")]
    pub to_level: Option<f32>,
    #[prost(uint32, tag = "8")]
    pub from: u32,
    #[prost(uint32, tag = "9")]
    pub to: u32,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Door {}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Walk {
    #[prost(int32, tag = "1")]
    pub kind: i32,
    #[prost(message, optional, tag = "2")]
    pub from: Option<WalkPoint>,
    #[prost(message, optional, tag = "3")]
    pub to: Option<WalkPoint>,
    #[prost(uint32, tag = "4")]
    pub dep: u32,
    #[prost(uint32, tag = "5")]
    pub arr: u32,
    #[prost(int32, tag = "6")]
    pub duration_s: i32,
    #[prost(uint32, tag = "7")]
    pub distance_m: u32,
    #[prost(uint32, tag = "11")]
    pub stairs_up: u32,
    #[prost(uint32, tag = "12")]
    pub stairs_down: u32,
    #[prost(uint32, tag = "13")]
    pub lifts: u32,
    #[prost(uint32, tag = "14")]
    pub escalators: u32,
    #[prost(bool, tag = "20")]
    pub approximate: bool,
    #[prost(string, tag = "21")]
    pub geometry: String,
    #[prost(message, repeated, tag = "22")]
    pub levels: Vec<Floor>,
    #[prost(message, repeated, tag = "23")]
    pub steps: Vec<WalkStep>,
    #[prost(message, optional, tag = "24")]
    pub door: Option<Door>,
    #[prost(uint32, optional, tag = "27")]
    pub approx_start: Option<u32>,
    #[prost(uint32, optional, tag = "28")]
    pub approx_end: Option<u32>,
}
#[derive(Clone, PartialEq, prost::Oneof)]
pub(super) enum Kind {
    #[prost(message, tag = "1")]
    Ride(RideLeg),
    #[prost(message, tag = "2")]
    Walk(Walk),
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Leg {
    #[prost(oneof = "Kind", tags = "1, 2")]
    pub kind: Option<Kind>,
}
impl Leg {
    pub fn ride(&self) -> Option<&RideLeg> {
        match &self.kind {
            Some(Kind::Ride(r)) => Some(r),
            _ => None,
        }
    }
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Journey {
    #[prost(uint32, tag = "2")]
    pub dep: u32,
    #[prost(uint32, tag = "3")]
    pub arr: u32,
    #[prost(message, repeated, tag = "8")]
    pub legs: Vec<Leg>,
}

#[derive(Clone, PartialEq, Message)]
pub(super) struct SaidStop {
    #[prost(bool, tag = "1")]
    pub left_out: bool,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct SaidRide {
    #[prost(uint32, tag = "1")]
    pub first_leg: u32,
    #[prost(bool, tag = "3")]
    pub cancelled: bool,
    #[prost(message, optional, tag = "4")]
    pub board: Option<SaidStop>,
    #[prost(message, optional, tag = "5")]
    pub alight: Option<SaidStop>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct StationWalk {
    #[prost(uint32, tag = "4")]
    pub duration_s: u32,
    #[prost(sint32, tag = "5")]
    pub spare_s: i32,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct SaidChange {
    #[prost(int32, tag = "1")]
    pub level: i32,
    #[prost(int32, optional, tag = "2")]
    pub spare_s: Option<i32>,
    #[prost(int32, optional, tag = "3")]
    pub tight_over_s: Option<i32>,
    #[prost(int32, optional, tag = "4")]
    pub missed_over_s: Option<i32>,
    #[prost(uint32, tag = "5")]
    pub stay_s: u32,
    #[prost(message, optional, tag = "6")]
    pub station_walk: Option<StationWalk>,
}
/// `JourneySaid`.
#[derive(Clone, PartialEq, Message)]
pub(super) struct Said {
    #[prost(uint32, tag = "1")]
    pub leave: u32,
    #[prost(uint32, optional, tag = "2")]
    pub be_there: Option<u32>,
    #[prost(uint32, optional, tag = "4")]
    pub free_at: Option<u32>,
    #[prost(message, repeated, tag = "6")]
    pub rides: Vec<SaidRide>,
    #[prost(message, repeated, tag = "7")]
    pub changes: Vec<SaidChange>,
}

#[derive(Clone, PartialEq, Message)]
pub(super) struct LiveInfo {
    #[prost(int32, tag = "1")]
    pub state: i32,
    #[prost(uint32, optional, tag = "3")]
    pub observed_seq: Option<u32>,
    #[prost(int32, tag = "4")]
    pub observed_kind: i32,
}
#[derive(Clone, Copy, PartialEq, Message)]
pub(super) struct Motion {
    #[prost(float, tag = "1")]
    pub accel: f32,
    #[prost(float, tag = "2")]
    pub brake: f32,
    #[prost(float, tag = "3")]
    pub cruise: f32,
    #[prost(float, tag = "4")]
    pub len_m: f32,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct HopWay {
    #[prost(message, optional, tag = "4")]
    pub motion: Option<Motion>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Position {
    #[prost(int32, tag = "1")]
    pub state: i32,
    #[prost(uint32, tag = "2")]
    pub seq: u32,
    #[prost(float, tag = "5")]
    pub frac: f32,
    #[prost(uint32, tag = "7")]
    pub t: u32,
    #[prost(uint32, optional, tag = "8")]
    pub next_seq: Option<u32>,
    #[prost(uint32, optional, tag = "9")]
    pub dep: Option<u32>,
    #[prost(uint32, optional, tag = "10")]
    pub arr: Option<u32>,
    #[prost(message, optional, tag = "11")]
    pub way: Option<HopWay>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct Trip {
    #[prost(string, tag = "1")]
    pub trip_id: String,
    #[prost(string, tag = "2")]
    pub service_date: String,
    #[prost(message, optional, tag = "3")]
    pub line: Option<Line>,
    #[prost(message, repeated, tag = "6")]
    pub calls: Vec<StopCall>,
    #[prost(string, tag = "8")]
    pub path: String,
    #[prost(uint32, repeated, tag = "9")]
    pub path_at: Vec<u32>,
    #[prost(uint32, repeated, tag = "10")]
    pub straight_hops: Vec<u32>,
    #[prost(int32, tag = "11")]
    pub live: i32,
    #[prost(bool, tag = "12")]
    pub cancelled: bool,
    #[prost(message, optional, tag = "14")]
    pub live_info: Option<LiveInfo>,
    #[prost(message, optional, tag = "15")]
    pub position: Option<Position>,
}
impl Trip {
    pub fn key(&self) -> String {
        format!("{}|{}", self.trip_id, self.service_date)
    }
}

#[derive(Clone, PartialEq, Message)]
pub(super) struct HeldRide {
    #[prost(string, tag = "1")]
    pub trip_id: String,
    #[prost(string, tag = "2")]
    pub service_date: String,
    #[prost(uint32, tag = "3")]
    pub from_seq: u32,
    #[prost(uint32, tag = "4")]
    pub to_seq: u32,
    #[prost(uint32, optional, tag = "5")]
    pub dep: Option<u32>,
    #[prost(uint32, optional, tag = "6")]
    pub arr: Option<u32>,
    #[prost(bool, tag = "7")]
    pub stay_on_board: bool,
    #[prost(bool, tag = "8")]
    pub onboard: bool,
    #[prost(uint32, optional, tag = "9")]
    pub last_dep: Option<u32>,
    #[prost(uint32, optional, tag = "10")]
    pub last_arr: Option<u32>,
    #[prost(uint32, optional, tag = "11")]
    pub last_at: Option<u32>,
    #[prost(bool, tag = "12")]
    pub cancelled: bool,
}
#[derive(Clone, Copy, PartialEq, Message)]
pub(super) struct HeldWalk {
    #[prost(int32, tag = "1")]
    pub kind: i32,
    #[prost(uint32, tag = "2")]
    pub dep: u32,
    #[prost(int32, tag = "3")]
    pub duration_s: i32,
    #[prost(uint32, tag = "4")]
    pub distance_m: u32,
    #[prost(bool, tag = "5")]
    pub door: bool,
}
#[derive(Clone, PartialEq, prost::Oneof)]
pub(super) enum Held {
    #[prost(message, tag = "1")]
    Ride(HeldRide),
    #[prost(message, tag = "2")]
    Walk(HeldWalk),
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct HeldLeg {
    #[prost(oneof = "Held", tags = "1, 2")]
    pub kind: Option<Held>,
}
/// Bytes stand for a message that is only handed on.
#[derive(Clone, PartialEq, Message)]
pub(super) struct HeldJourney {
    #[prost(message, repeated, tag = "1")]
    pub legs: Vec<HeldLeg>,
    #[prost(bytes = "vec", optional, tag = "2")]
    pub said: Option<Vec<u8>>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct RefreshRequest {
    #[prost(message, repeated, tag = "1")]
    pub journeys: Vec<HeldJourney>,
    #[prost(uint32, optional, tag = "2")]
    pub t: Option<u32>,
}
#[derive(Clone, PartialEq, Message)]
pub(super) struct RefreshResponse {
    #[prost(bytes = "vec", repeated, tag = "1")]
    pub trips: Vec<Vec<u8>>,
    #[prost(bytes = "vec", repeated, tag = "2")]
    pub said: Vec<Vec<u8>>,
    #[prost(bool, tag = "3")]
    pub realtime: bool,
}
/// `known` is for the rules alone.
#[derive(Clone, PartialEq, Message)]
pub(super) struct AroundResponse {
    #[prost(bytes = "vec", repeated, tag = "1")]
    pub trips: Vec<Vec<u8>>,
    #[prost(string, tag = "2")]
    pub known: String,
}
