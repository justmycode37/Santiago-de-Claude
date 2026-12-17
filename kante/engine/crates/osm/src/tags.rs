//! Interpretation of OSM tags (ways, nodes, levels, platforms) and extra
//! route-choice attributes (`pub mod attrs`, `walkattr.bin`).

use kante_core::walk::*;

kante_core::osm_tags! {
    /// Tags the importer looks at, by key. Empty string = tag absent.
    pub struct Tags<'a> {
        highway: "highway", railway: "railway", public_transport: "public_transport",
        footway: "footway", cycleway: "cycleway", crossing: "crossing",
        crossing_signals: "crossing:signals", crossing_markings: "crossing:markings",
        foot: "foot", access: "access", area: "area", indoor: "indoor", level: "level",
        tunnel: "tunnel", bridge: "bridge", covered: "covered", wheelchair: "wheelchair",
        surface: "surface", smoothness: "smoothness", tracktype: "tracktype",
        sac_scale: "sac_scale", step_count: "step_count", ramp: "ramp",
        ramp_wheelchair: "ramp:wheelchair", incline: "incline", conveying: "conveying",
        sidewalk: "sidewalk", sidewalk_both: "sidewalk:both",
        sidewalk_left: "sidewalk:left", sidewalk_right: "sidewalk:right",
        segregated: "segregated", name: "name", ref_: "ref", local_ref: "local_ref",
        sloid: "ref:sloid", ifopt: "ref:IFOPT", uic_ref: "uic_ref",
        bus: "bus", trolleybus: "trolleybus", tram: "tram", train: "train",
        subway: "subway", light_rail: "light_rail", monorail: "monorail",
        ferry: "ferry", aerialway: "aerialway", funicular: "funicular",
        service: "service", motor_vehicle: "motor_vehicle", psv: "psv", motorroad: "motorroad",
        building_part: "building:part" | "building_part", elevator: "elevator", room: "room",
        type_: "type", route: "route", entrance: "entrance", door: "door",
        barrier: "barrier", kerb: "kerb", locked: "locked",
        maxwidth: "maxwidth" | "maxwidth:physical", width: "width",
        amenity: "amenity", station: "station", layer: "layer",
    }
}

impl<'a> Tags<'a> {
    #[inline]
    pub fn is_platform(&self) -> bool { self.highway == "platform" || self.railway == "platform" || self.public_transport == "platform" }
}

#[inline]
fn yes(v: &str) -> bool { matches!(v, "yes" | "designated" | "permissive" | "official") }
#[inline]
fn set(v: &str) -> bool { !v.is_empty() && v != "no" }
#[inline]
fn wc_flags(v: &str) -> u16 {
    if v == "no" { EF_WHEELCHAIR_NO } else if matches!(v, "yes" | "designated") { EF_WHEELCHAIR_YES } else { 0 }
}

/// Parsed `level=*`, values ×2 (see [`Level2`]). `first`/`last` follow tag order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LevelSpec { pub first: Level2, pub last: Level2, pub min: Level2, pub max: Level2 }

impl LevelSpec {
    pub const NONE: LevelSpec = LevelSpec { first: LEVEL_NONE, last: LEVEL_NONE, min: LEVEL_NONE, max: LEVEL_NONE };
    #[inline]
    pub fn is_none(&self) -> bool { self.first == LEVEL_NONE }
    #[inline]
    pub fn is_multi(&self) -> bool { !self.is_none() && self.min != self.max }
    pub fn single(v: Level2) -> Self { LevelSpec { first: v, last: v, min: v, max: v } }
}

fn level_num(s: &str) -> Option<Level2> {
    let v: f32 = s.trim().parse().ok()?;
    (v.is_finite() && v.abs() <= 60.0).then_some((v * 2.0).round() as Level2)
}

/// All levels named by a `level` tag, ×2, in tag order (`"-1;0"` → `[-2, 0]`, `"1-3"` → `[2, 4, 6]`).
pub fn parse_levels(s: &str) -> Vec<Level2> {
    let mut out = Vec::new();
    for tok in s.split([';', ',']).map(str::trim).filter(|t| !t.is_empty()) {
        if let Some(v) = level_num(tok) {
            out.push(v);
            continue;
        }
        for i in 1..tok.len() {
            if tok.as_bytes()[i] != b'-' { continue; }
            if let (Some(a), Some(end)) = (level_num(&tok[..i]), level_num(&tok[i + 1..])) {
                if (end as i32 - a as i32).abs() <= 40 {
                    let (mut v, step) = (a as i32, if end >= a { 2 } else { -2 });
                    loop {
                        out.push(v as Level2);
                        if v == end as i32 || (step > 0 && v + step > end as i32) || (step < 0 && v + step < end as i32) { break; }
                        v += step;
                    }
                    if *out.last().unwrap() != end { out.push(end); }
                }
                break;
            }
        }
    }
    out
}

pub fn level_spec(levels: &[Level2]) -> LevelSpec {
    if levels.is_empty() { return LevelSpec::NONE; }
    LevelSpec { first: levels[0], last: *levels.last().unwrap(), min: *levels.iter().min().unwrap(), max: *levels.iter().max().unwrap() }
}

pub fn parse_level(s: &str) -> LevelSpec { if s.is_empty() { LevelSpec::NONE } else { level_spec(&parse_levels(s)) } }

pub const R_WALK: u16 = 1 << 0;
pub const R_AREA: u16 = 1 << 1;
pub const R_PLATFORM: u16 = 1 << 2;
pub const R_LIFT: u16 = 1 << 3;
pub const R_LIFT_PRIVATE: u16 = 1 << 4;
pub const R_CARR_ROAD: u16 = 1 << 5;
pub const R_CARR_TRAM: u16 = 1 << 6;
pub const R_CARR_RAIL: u16 = 1 << 7;
pub const R_PLATFORM_EDGE: u16 = 1 << 8;
pub const R_MEMBER: u16 = 1 << 9;
pub const R_INHERITED: u16 = 1 << 10;
pub const R_OFF_GROUND: u16 = 1 << 11;

#[derive(Clone, Copy, Debug)]
pub struct WayClass {
    pub roles: u16,
    pub kind: EdgeKind,
    pub flags: u16,
    pub level: LevelSpec,
    /// +1 uphill in drawing direction, -1 downhill, 0 unknown.
    pub incline: i8,
    pub step_count: u16,
    /// `layer` (or +1 / -1 for untagged bridge / tunnel), for separating floors at untagged lifts.
    pub layer: i8,
}

impl WayClass {
    pub const NONE: WayClass = WayClass { roles: 0, kind: EdgeKind::Footway, flags: 0, level: LevelSpec::NONE, incline: 0, step_count: 0, layer: 0 };
}

fn paved(s: &str) -> bool {
    matches!(s, "asphalt" | "paved" | "concrete" | "paving_stones" | "concrete:plates" | "concrete:lanes" | "metal" | "wood" | "bricks" | "brick")
}

fn rough(t: &Tags) -> bool {
    matches!(t.surface, "gravel" | "ground" | "dirt" | "earth" | "grass" | "sand" | "unpaved" | "cobblestone" | "unhewn_cobblestone" | "sett"
        | "pebblestone" | "mud" | "rock" | "stone" | "woodchips" | "grass_paver" | "snow" | "ice" | "scree")
        || matches!(t.smoothness, "bad" | "very_bad" | "horrible" | "very_horrible" | "impassable")
        || matches!(t.tracktype, "grade3" | "grade4" | "grade5")
        || !matches!(t.sac_scale, "" | "hiking" | "strolling")
}

fn has_sidewalk(t: &Tags) -> bool {
    matches!(t.sidewalk, "both" | "left" | "right" | "yes") || t.sidewalk_both == "yes" || t.sidewalk_left == "yes" || t.sidewalk_right == "yes"
}

fn incline(v: &str) -> i8 {
    match v {
        "" => 0, "up" => 1, "down" => -1,
        _ => {
            let n = v.bytes().take_while(|b| b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.')).count();
            match v[..n].parse::<f32>() { Ok(x) if x > 0.0 => 1, Ok(x) if x < 0.0 => -1, _ => 0 }
        }
    }
}

fn lift_area(t: &Tags) -> bool {
    t.highway == "elevator" || (t.highway.is_empty() && (t.building_part == "elevator" || t.indoor == "elevator" || t.room == "elevator"
        || (t.elevator == "yes" && (matches!(t.indoor, "room" | "area" | "yes") || !t.building_part.is_empty()))))
}

/// Classify a way (or, with `relation = true`, the tags of a multipolygon).
pub fn classify_way(t: &Tags, closed: bool, relation: bool) -> WayClass {
    let mut c = WayClass::NONE;
    let (hw, foot_yes, foot_no, platform) = (t.highway, yes(t.foot), matches!(t.foot, "no" | "private"), t.is_platform());
    let access_no = matches!(t.access, "no" | "private" | "military") && !foot_yes;

    if !relation && t.area != "yes" {
        let road = matches!(hw, "motorway" | "motorway_link" | "trunk" | "trunk_link" | "primary" | "primary_link"
            | "secondary" | "secondary_link" | "tertiary" | "tertiary_link" | "unclassified" | "residential"
            | "living_street" | "service" | "road" | "busway" | "bus_guideway");
        let transit_ok = yes(t.bus) || yes(t.psv) || yes(t.motor_vehicle);
        if road {
            if !(matches!(t.access, "no" | "private" | "military") && !transit_ok) && !matches!(t.service, "parking_aisle" | "driveway") {
                c.roles |= R_CARR_ROAD;
            }
        } else if hw == "pedestrian" && transit_ok { c.roles |= R_CARR_ROAD; }
        c.roles |= match t.railway {
            "tram" => R_CARR_TRAM, "rail" | "light_rail" | "narrow_gauge" | "subway" => R_CARR_RAIL, "platform_edge" => R_PLATFORM_EDGE, _ => 0,
        };
    }

    if platform { c.roles |= R_PLATFORM; }
    c.level = parse_level(t.level);
    c.layer = match t.layer.trim().parse::<i8>() {
        Ok(v) => v,
        Err(_) if set(t.bridge) => 1,
        Err(_) if set(t.tunnel) && t.tunnel != "building_passage" && t.covered != "arcade" => -1,
        Err(_) => 0,
    };
    if c.roles & (R_CARR_ROAD | R_CARR_TRAM | R_CARR_RAIL) != 0
        && ((set(t.tunnel) && t.tunnel != "building_passage") || set(t.bridge) || c.layer != 0 || (!c.level.is_none() && c.level.first != 0))
    {
        c.roles |= R_OFF_GROUND;
    }

    if lift_area(t) && !platform {
        c.roles |= R_LIFT | if access_no { R_LIFT_PRIVATE } else { 0 };
        c.kind = EdgeKind::Lift;
        c.flags |= wc_flags(t.wheelchair);
        return c;
    }

    let (conveying, indoor, sidewalk) = (set(t.conveying), set(t.indoor), has_sidewalk(t));
    let crossing = t.footway == "crossing" || t.cycleway == "crossing" || set(t.crossing);
    let mut extra = 0u16;
    let kind = if foot_no || access_no { None } else if platform { Some(EdgeKind::Platform) } else {
        match hw {
            "steps" => Some(if conveying { EdgeKind::Escalator } else { EdgeKind::Steps }),
            "footway" | "path" if conveying => Some(EdgeKind::Escalator),
            "footway" | "path" => Some(if t.footway == "sidewalk" { EdgeKind::Sidewalk } else if crossing { EdgeKind::Crossing }
                else if indoor { EdgeKind::Corridor } else if hw == "footway" || paved(t.surface) { EdgeKind::Footway } else { EdgeKind::Path }),
            "cycleway" => Some(if crossing { EdgeKind::Crossing } else if foot_yes || !t.segregated.is_empty() { EdgeKind::Footway } else { EdgeKind::Road }),
            "bridleway" if foot_yes => Some(EdgeKind::Path),
            "pedestrian" => Some(EdgeKind::Pedestrian),
            "corridor" => {
                extra |= EF_INDOOR;
                Some(EdgeKind::Corridor)
            }
            "track" => Some(if t.tracktype == "grade1" || paved(t.surface) { EdgeKind::Road } else { EdgeKind::Path }),
            "living_street" | "residential" | "service" | "unclassified" | "road" => {
                if sidewalk { extra |= EF_HAS_SIDEWALK; }
                Some(EdgeKind::Road)
            }
            "tertiary" | "tertiary_link" | "secondary" | "secondary_link" | "primary" | "primary_link" | "trunk" | "trunk_link" => {
                if (t.motorroad == "yes" || (hw.starts_with("trunk") && !sidewalk)) && !foot_yes { None }
                else if sidewalk {
                    extra |= EF_HAS_SIDEWALK;
                    Some(EdgeKind::Road)
                } else { Some(EdgeKind::RoadBusy) }
            }
            _ => None,
        }
    };

    let area_ok = closed || relation;
    if let Some(mut kind) = kind {
        c.roles |= R_WALK;
        let ped_area = matches!(hw, "pedestrian" | "footway") && (t.area == "yes" || relation) && !platform;
        if area_ok && (ped_area || (platform && t.area != "no")) {
            c.roles |= R_AREA;
            if ped_area { kind = EdgeKind::Pedestrian; }
        }
        (c.kind, c.flags) = (kind, c.flags | extra | wc_flags(t.wheelchair));
        if set(t.tunnel) && !(t.covered == "arcade" && t.tunnel != "building_passage") {
            c.flags |= EF_TUNNEL | if t.tunnel == "building_passage" { EF_COVERED } else { 0 };
        }
        if set(t.bridge) { c.flags |= EF_BRIDGE; }
        if set(t.covered) { c.flags |= EF_COVERED; }
        if indoor { c.flags |= EF_INDOOR; }
        if rough(t) { c.flags |= EF_ROUGH; }
        match kind {
            EdgeKind::Crossing => {
                if t.crossing == "traffic_signals" || t.crossing_signals == "yes" { c.flags |= EF_SIGNALS; }
                else if matches!(t.crossing, "zebra" | "marked" | "uncontrolled") || set(t.crossing_markings) { c.flags |= EF_MARKED; }
            }
            EdgeKind::Steps | EdgeKind::Escalator => {
                if kind == EdgeKind::Steps && (t.ramp == "yes" || t.ramp_wheelchair == "yes") { c.flags |= EF_RAMP; }
                if kind == EdgeKind::Escalator {
                    c.flags |= match t.conveying { "forward" => EF_ONEWAY_AB, "backward" => EF_ONEWAY_BA, _ => 0 };
                }
                c.step_count = t.step_count.trim().parse().unwrap_or(0);
            }
            _ => {}
        }
        c.incline = incline(t.incline);
    } else if area_ok && hw.is_empty() && !platform && matches!(t.indoor, "corridor" | "area") && !foot_no && !access_no {
        (c.roles, c.kind, c.flags) = (c.roles | R_AREA, EdgeKind::Corridor, c.flags | EF_INDOOR);
    }
    c
}

pub const X_BLOCK: u8 = 1 << 0;
pub const X_MARKED: u8 = 1 << 1;
pub const X_LIFT_PRIVATE: u8 = 1 << 2;
pub const X_WC_YES: u8 = 1 << 3;
pub const X_WC_NO: u8 = 1 << 4;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NodeClass { pub nf: u8, pub extra: u8 }

fn metres(v: &str) -> Option<f32> {
    let s = v.trim();
    let x: f32 = s[..s.bytes().take_while(|b| b.is_ascii_digit() || *b == b'.').count()].parse().ok()?;
    Some(if v.contains("cm") { x / 100.0 } else { x })
}

pub fn classify_node(t: &Tags) -> NodeClass {
    let (mut c, foot_yes) = (NodeClass::default(), yes(t.foot));
    if t.highway == "elevator" {
        c.nf |= NF_ELEVATOR;
        if matches!(t.access, "no" | "private") && !foot_yes { c.extra |= X_LIFT_PRIVATE; }
        if t.wheelchair == "no" { c.extra |= X_WC_NO; } else if matches!(t.wheelchair, "yes" | "designated") { c.extra |= X_WC_YES; }
    }
    if t.highway == "crossing" || (t.highway == "traffic_signals" && set(t.crossing)) {
        if t.crossing == "traffic_signals" || t.crossing_signals == "yes" || t.highway == "traffic_signals" {
            c.nf |= NF_CROSSING_SIGNALS;
        } else {
            c.nf |= NF_CROSSING;
            if matches!(t.crossing, "zebra" | "marked" | "uncontrolled") || set(t.crossing_markings) { c.extra |= X_MARKED; }
        }
    }
    if set(t.entrance) { c.nf |= NF_ENTRANCE; }
    if set(t.door) || t.indoor == "door" { c.nf |= NF_DOOR; }
    let wc_ok = matches!(t.wheelchair, "yes" | "designated");
    if set(t.barrier) {
        let closed = (matches!(t.access, "no" | "private" | "military") && !foot_yes) || matches!(t.foot, "no" | "private") || t.locked == "yes";
        let solid = matches!(t.barrier, "wall" | "fence" | "hedge" | "retaining_wall" | "city_wall" | "guard_rail" | "handrail" | "ditch");
        if closed || (solid && !foot_yes) { c.extra |= X_BLOCK; }
        let narrow = t.barrier == "cycle_barrier" && metres(t.maxwidth).or_else(|| metres(t.width)).is_some_and(|w| w < 0.9);
        let no_wc = matches!(t.barrier, "stile" | "turnstile" | "full-height_turnstile" | "kissing_gate" | "steps" | "step" | "horse_stile" | "squeeze_stile" | "log" | "debris")
            || narrow || (t.barrier == "kerb" && t.kerb == "raised") || t.wheelchair == "no";
        if no_wc && !wc_ok { c.nf |= NF_NO_WHEELCHAIR; }
    }
    if t.kerb == "raised" && !wc_ok { c.nf |= NF_NO_WHEELCHAIR; }
    c
}

pub const M_BUS: u8 = 1 << 0;
pub const M_TRAM: u8 = 1 << 1;
pub const M_TRAIN: u8 = 1 << 2;
pub const M_SUBWAY: u8 = 1 << 3;
pub const M_FERRY: u8 = 1 << 4;
pub const M_AERIAL: u8 = 1 << 5;

pub fn route_modes(route: &str) -> u8 {
    match route {
        "bus" | "trolleybus" | "coach" | "share_taxi" => M_BUS, "tram" => M_TRAM, "train" | "railway" => M_TRAIN,
        "subway" | "light_rail" | "monorail" => M_SUBWAY, "ferry" => M_FERRY, "funicular" | "aerialway" | "gondola" | "cable_car" => M_AERIAL, _ => 0,
    }
}

pub fn mode_hints(t: &Tags) -> u8 {
    let mut m = 0;
    if yes(t.bus) || yes(t.trolleybus) || t.highway == "bus_stop" { m |= M_BUS; }
    if yes(t.tram) || t.railway == "tram_stop" { m |= M_TRAM; }
    if yes(t.train) || t.railway == "halt" { m |= M_TRAIN; }
    if yes(t.subway) || yes(t.light_rail) || yes(t.monorail) || matches!(t.station, "subway" | "light_rail") { m |= M_SUBWAY; }
    if yes(t.ferry) || t.amenity == "ferry_terminal" { m |= M_FERRY; }
    if yes(t.aerialway) || yes(t.funicular) || t.aerialway == "station" || t.station == "funicular" { m |= M_AERIAL; }
    m
}

pub fn node_platform_kind(t: &Tags) -> Option<PlatformKind> {
    if t.public_transport == "platform" || t.highway == "bus_stop" || t.highway == "platform" || t.railway == "platform"
        || t.amenity == "ferry_terminal" || t.aerialway == "station"
    {
        Some(PlatformKind::PlatformNode)
    } else if t.public_transport == "stop_position" || matches!(t.railway, "tram_stop" | "stop" | "halt") {
        Some(PlatformKind::StopPosition)
    } else { None }
}

/// `ref` then `local_ref`, split on `;` `/` `,`, trimmed, de-duplicated.
pub fn split_refs(ref_: &str, local_ref: &str) -> Vec<String> {
    let mut out = Vec::new();
    for p in [ref_, local_ref].into_iter().flat_map(|s| s.split([';', '/', ','])).map(str::trim) {
        if !p.is_empty() && p.len() <= 24 && !out.iter().any(|x| x == p) { out.push(p.to_string()); }
    }
    out
}

#[derive(Clone, Debug, Default)]
pub struct PlatInfo { pub refs: Vec<String>, pub name: String, pub sloid: String, pub uic_ref: u32, pub modes: u8, pub level: Level2 }

pub fn plat_info(t: &Tags) -> PlatInfo {
    let sloid = if !t.sloid.is_empty() { t.sloid } else if t.ifopt.contains("sloid") { t.ifopt } else { "" };
    PlatInfo {
        refs: split_refs(t.ref_, t.local_ref), name: t.name.to_string(), sloid: sloid.trim().to_string(),
        uic_ref: t.uic_ref.trim().parse().unwrap_or(0), modes: mode_hints(t), level: parse_level(t.level).first,
    }
}

/// Route-choice attributes beyond edge kind/flags (`walkattr.bin`): road class,
/// separate sidewalks, car-only service roads, favoured paths, hours, kerbs, `crossing=no`.
pub mod attrs {
    use crate::area::assemble_i64_rings;
    use crate::read::{for_each_block, for_each_node, pack_coord, unpack_coord, UNSET};
    use anyhow::Result;
    use kante_core::geo::{in_rings_deg, polyline, BBox, CellGrid, LatLon};
    use kante_core::walk::*;
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::path::Path;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

    const CYCLEWAY: u8 = 1 << 7;

    fn get<'a>(tags: &[(&str, &'a str)], k: &str) -> &'a str { tags.iter().find(|t| t.0 == k).map_or("", |t| t.1) }

    pub fn way_attrs(tags: &[(&str, &str)]) -> (u8, Option<String>) {
        let (bits, hours, _) = way_attrs_full(tags);
        (bits, hours)
    }

    fn way_attrs_full(tags: &[(&str, &str)]) -> (u8, Option<String>, bool) {
        let hw = get(tags, "highway");
        let mut bits = match hw {
            "residential" | "unclassified" | "living_street" | "road" => RC_MINOR, "service" => RC_SERVICE,
            "tertiary" | "tertiary_link" => RC_TERTIARY, "secondary" | "secondary_link" => RC_SECONDARY,
            "primary" | "primary_link" => RC_PRIMARY, "trunk" | "trunk_link" => RC_TRUNK, _ => RC_NONE,
        };
        let (foot, side) = (get(tags, "foot"), ["sidewalk", "sidewalk:both", "sidewalk:left", "sidewalk:right"].map(|k| get(tags, k)));
        let (foot_yes, on_road) = (super::yes(foot), matches!(side[0], "both" | "left" | "right" | "yes") || side[1..].contains(&"yes"));
        if (bits != RC_NONE && side.contains(&"separate") && !on_road) || foot == "use_sidepath" { bits |= EA_SIDEWALK_SEPARATE; }
        if hw == "service" && (matches!(get(tags, "service"), "parking_aisle" | "driveway" | "drive-through")
            || (!foot_yes && matches!(get(tags, "access"), "destination" | "customers" | "delivery" | "permit" | "agricultural" | "forestry" | "residents")))
        {
            bits |= EA_CAR_ONLY;
        }
        let (oh, fc, ac) = (get(tags, "opening_hours"), get(tags, "foot:conditional"), get(tags, "access:conditional"));
        let hours = if !oh.is_empty() { Some(format!("oh:{oh}")) }
            else if !fc.is_empty() { Some(format!("no:{fc}")) }
            else if !ac.is_empty() && !foot_yes { Some(format!("no:{ac}")) } else { None }
            .filter(|h| {
                let s: String = h.split_whitespace().collect();
                !s.starts_with("no:") || s.contains("no@") || s.contains("private@")
            });
        (bits, hours, hw == "cycleway")
    }

    /// Sidewalk placement and carriageway width (`KB_*`, sides relative to way direction).
    pub fn way_kerb(tags: &[(&str, &str)]) -> u8 {
        let mut side = match get(tags, "sidewalk") {
            "both" | "yes" => [Some("yes"); 2], "separate" => [Some("separate"); 2],
            "left" => [Some("yes"), Some("no")], "right" => [Some("no"), Some("yes")],
            "no" | "none" => [Some("no"); 2], _ => [None; 2],
        };
        let norm = |v: &str| match v { "yes" => Some("yes"), "separate" => Some("separate"), "no" | "none" => Some("no"), _ => None };
        if let Some(v) = norm(get(tags, "sidewalk:both")) { side = [Some(v); 2]; }
        for (i, k) in ["sidewalk:left", "sidewalk:right"].into_iter().enumerate() {
            if let Some(v) = norm(get(tags, k)) { side[i] = Some(v); }
        }
        let on_road = side.map(|s| s == Some("yes"));
        let sides = if on_road.contains(&true) { on_road } else { side.map(|s| s == Some("separate")) };
        let width = get(tags, "width").trim().trim_end_matches('m').trim().replace(',', ".").parse::<f32>().ok().filter(|w| (2.0..=15.0).contains(w))
            .or_else(|| get(tags, "lanes").trim().parse::<u8>().ok().filter(|l| (1..=4).contains(l)).map(|l| l as f32 * 3.25));
        let mut k = width.map_or(0, |w| w.round().clamp(1.0, 15.0) as u8) << KB_WIDTH_SHIFT;
        if side.iter().any(Option::is_some) { k |= KB_TAGGED | if sides[0] { KB_LEFT } else { 0 } | if sides[1] { KB_RIGHT } else { 0 }; }
        let hw = get(tags, "highway");
        let major = matches!(hw, "tertiary" | "secondary" | "primary" | "trunk" | "tertiary_link" | "secondary_link" | "primary_link" | "trunk_link");
        if matches!(get(tags, "junction"), "roundabout" | "circular") || (major && matches!(get(tags, "oneway"), "yes" | "-1" | "true" | "1")) || hw == "living_street" {
            k |= KB_NO_GUESS;
        }
        k
    }

    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    pub enum AreaKind { Park, Indoor }

    pub fn area_kind(tags: &[(&str, &str)]) -> Option<(AreaKind, Option<String>)> {
        if !get(tags, "highway").is_empty() { return None; }
        let oh = get(tags, "opening_hours");
        let hours = (!oh.is_empty()).then(|| format!("oh:{oh}"));
        if matches!(get(tags, "leisure"), "park" | "garden") { Some((AreaKind::Park, hours)) }
        else if (get(tags, "shop") == "mall" || matches!(get(tags, "indoor"), "area" | "yes" | "corridor")) && hours.is_some() { Some((AreaKind::Indoor, hours)) }
        else { None }
    }

    fn closes(kind: AreaKind, e: &WalkEdge) -> bool {
        match kind {
            AreaKind::Park => matches!(e.kind, EdgeKind::Footway | EdgeKind::Path | EdgeKind::Pedestrian | EdgeKind::Steps) && e.flags & EF_INDOOR == 0,
            AreaKind::Indoor => e.flags & EF_INDOOR != 0 || e.kind == EdgeKind::Corridor,
        }
    }

    #[derive(Clone, Debug, Default)]
    pub struct AttrStats {
        pub separate_edges: usize, pub separate_m: f64, pub car_only_edges: usize, pub favoured_edges: usize,
        pub hours_edges: usize, pub hours_by_area: usize, pub hours: usize, pub hours_readable: usize,
        pub areas: usize, pub crossing_no_nodes: usize, pub kerb_tagged_edges: usize, pub kerb_sided_edges: usize,
    }

    struct Area { kind: AreaKind, hours: u32, rings: Vec<Vec<LatLon>>, bbox: (i32, i32, i32, i32) }
    type AreaPiece = (i64, i64, bool, Vec<i64>, Option<(AreaKind, Option<String>)>);

    pub fn import_attrs<P: AsRef<Path>>(pbfs: &[P], g: &WalkGraph, bbox: Option<&BBox>) -> Result<(WalkAttrs, AttrStats)> {
        let mut st = AttrStats::default();
        let rel_chunks = for_each_block(pbfs, |block| {
            let mut out = Vec::new();
            for r in block.groups().flat_map(|grp| grp.relations()) {
                let tags: Vec<_> = r.tags().collect();
                if !tags.contains(&("type", "multipolygon")) { continue; }
                let Some((kind, hours)) = area_kind(&tags) else { continue };
                let ms: Vec<_> = r.members().filter(|m| m.member_type == osmpbf::RelMemberType::Way)
                    .map(|m| (m.member_id, m.role().unwrap_or("") == "inner")).collect();
                if !ms.is_empty() { out.push((r.id(), kind, hours, ms)); }
            }
            (!out.is_empty()).then_some(out)
        })?;
        let (mut member_of, mut rel_info) = (FxHashMap::<i64, Vec<(i64, bool)>>::default(), FxHashMap::<i64, (AreaKind, Option<String>)>::default());
        for (r, kind, hours, ms) in rel_chunks.into_iter().flatten() {
            if let std::collections::hash_map::Entry::Vacant(e) = rel_info.entry(r) {
                e.insert((kind, hours));
                for (w, inner) in ms { member_of.entry(w).or_default().push((r, inner)); }
            }
        }
        for v in member_of.values_mut() {
            v.sort_unstable();
            v.dedup();
        }

        let ways_owned: Vec<i64>;
        let ways_in_graph: &[i64] = if g.way_ids.len() > 1 { &g.way_ids[1..] } else {
            let mut v: Vec<i64> = (0..g.edges.len() as u32).map(|e| g.osm_way(e)).filter(|&w| w != 0).collect();
            v.par_sort_unstable();
            v.dedup();
            ways_owned = v;
            &ways_owned
        };
        let seen_walk: Vec<AtomicBool> = (0..ways_in_graph.len()).map(|_| AtomicBool::new(false)).collect();
        struct WayOut { attrs: Vec<(i64, u8, Option<String>)>, kerb: Vec<(i64, u8)>, pieces: Vec<AreaPiece> }
        let way_chunks = for_each_block(pbfs, |block| {
            let mut out = WayOut { attrs: Vec::new(), kerb: Vec::new(), pieces: Vec::new() };
            for w in block.groups().flat_map(|grp| grp.ways()) {
                let rels = member_of.get(&w.id());
                let walk = ways_in_graph.binary_search(&w.id()).ok().is_some_and(|i| !seen_walk[i].swap(true, Ordering::Relaxed));
                if !walk && rels.is_none() && !w.tags().any(|(k, v)| k == "opening_hours" || (k == "leisure" && matches!(v, "park" | "garden"))) { continue; }
                let tags: Vec<_> = w.tags().collect();
                if walk {
                    let (bits, hours, cw) = way_attrs_full(&tags);
                    if bits != 0 || hours.is_some() || cw { out.attrs.push((w.id(), bits | if cw { CYCLEWAY } else { 0 }, hours)); }
                    if bits & EA_ROAD != RC_NONE {
                        let k = way_kerb(&tags);
                        if k != 0 { out.kerb.push((w.id(), k)); }
                    }
                }
                if let Some(a) = area_kind(&tags) {
                    let refs: Vec<i64> = w.refs().collect();
                    if refs.len() >= 4 && refs.first() == refs.last() { out.pieces.push((w.id(), 0, false, refs, Some(a))); }
                }
                for &(rel, inner) in rels.map(Vec::as_slice).unwrap_or(&[]) { out.pieces.push((w.id(), rel, inner, w.refs().collect(), None)); }
            }
            (!out.attrs.is_empty() || !out.kerb.is_empty() || !out.pieces.is_empty()).then_some(out)
        })?;
        let (mut hours_ix, mut hours) = (FxHashMap::default(), Vec::<String>::new());
        let mut intern = |h: String| -> u32 {
            if let Some(&i) = hours_ix.get(&h) { return i; }
            let i = hours.len() as u32;
            hours.push(h.clone());
            hours_ix.insert(h, i);
            i
        };
        let (mut way_bits, mut way_kerb_bits, mut pieces) = (FxHashMap::default(), FxHashMap::default(), Vec::new());
        for ch in way_chunks {
            for (w, bits, h) in ch.attrs { way_bits.entry(w).or_insert_with(|| (bits, h.map(&mut intern).unwrap_or(u32::MAX))); }
            for (w, k) in ch.kerb { way_kerb_bits.entry(w).or_insert(k); }
            pieces.extend(ch.pieces);
        }
        drop(seen_walk);
        pieces.sort_by_key(|p| (p.1, p.0, p.2));
        pieces.dedup_by_key(|p| (p.1, p.0, p.2));

        let mut ids: Vec<i64> = pieces.iter().flat_map(|p| p.3.iter().copied()).collect();
        ids.par_sort_unstable();
        ids.dedup();
        let coords: Vec<AtomicU64> = (0..ids.len()).into_par_iter().map(|_| AtomicU64::new(UNSET)).collect();
        let no_cross = for_each_block(pbfs, |block| {
            let mut out = Vec::new();
            for_each_node(block, |id, lat, lon, tags| {
                if let Ok(i) = ids.binary_search(&id) {
                    let _ = coords[i].compare_exchange(UNSET, pack_coord(lat, lon), Ordering::Relaxed, Ordering::Relaxed);
                }
                for t in tags {
                    if t == ("crossing", "no") {
                        out.push((lat, lon));
                        break;
                    }
                }
            });
            (!out.is_empty()).then_some(out)
        })?;
        let pos = |id: i64| ids.binary_search(&id).map_or(LatLon::NONE, |i| unpack_coord(coords[i].load(Ordering::Relaxed)));

        let (mut areas, mut by_rel) = (Vec::new(), FxHashMap::<i64, Vec<(bool, Vec<i64>)>>::default());
        let mut push_area = |kind: AreaKind, h: Option<String>, rings: Vec<Vec<LatLon>>, areas: &mut Vec<Area>| {
            let rings: Vec<_> = rings.into_iter().filter(|r| r.len() >= 3 && r.iter().all(|p| !p.is_none())).collect();
            if rings.is_empty() || bbox.is_some_and(|b| !rings.iter().flatten().any(|p| b.contains(p))) { return; }
            let bb = rings.iter().flatten().fold((i32::MAX, i32::MAX, i32::MIN, i32::MIN), |b, p| (b.0.min(p.lat), b.1.min(p.lon), b.2.max(p.lat), b.3.max(p.lon)));
            areas.push(Area { kind, hours: h.map_or(u32::MAX, &mut intern), rings, bbox: bb });
        };
        for (_, rel, inner, refs, area) in pieces {
            if rel == 0 {
                if let Some((kind, h)) = area { push_area(kind, h, vec![refs[..refs.len() - 1].iter().map(|&i| pos(i)).collect()], &mut areas); }
            } else { by_rel.entry(rel).or_default().push((inner, refs)); }
        }
        let mut rels: Vec<i64> = by_rel.keys().copied().collect();
        rels.sort_unstable();
        for rel in rels {
            let Some((kind, h)) = rel_info.get(&rel).cloned() else { continue };
            let (parts, mut rings) = (&by_rel[&rel], Vec::new());
            for inner in [false, true] {
                let ps: Vec<&[i64]> = parts.iter().filter(|p| p.0 == inner).map(|p| p.1.as_slice()).collect();
                rings.extend(assemble_i64_rings(&ps).into_iter().map(|r| r.into_iter().map(&pos).collect()));
            }
            push_area(kind, h, rings, &mut areas);
        }
        st.areas = areas.len();
        let mut grid = CellGrid::new(100_000.0);
        for (i, a) in areas.iter().enumerate() { grid.insert_box(a.bbox.1 as f64, a.bbox.0 as f64, a.bbox.3 as f64, a.bbox.2 as f64, i as u32); }

        let per: Vec<(u8, u32, bool)> = g.edges.par_iter().enumerate().map(|(i, e)| {
            let osm_w = g.osm_way(i as u32);
            let (mut bits, mut h) = if e.flags & EF_AREA != 0 { (0, way_bits.get(&osm_w).map_or(u32::MAX, |x| x.1)) }
                else { way_bits.get(&osm_w).copied().unwrap_or((0, u32::MAX)) };
            let cycleway = bits & CYCLEWAY != 0;
            bits &= !CYCLEWAY;
            if !matches!(e.kind, EdgeKind::Road | EdgeKind::RoadBusy) { bits &= !(EA_ROAD | EA_SIDEWALK_SEPARATE | EA_CAR_ONLY); }
            if (e.kind == EdgeKind::Footway && !cycleway) || e.kind == EdgeKind::Pedestrian { bits |= EA_FAVOURED; }
            let geom = g.edge_geom(i as u32);
            let cum = polyline::cum_m(geom);
            let pts = [0.25, 0.5, 0.75].map(|f| polyline::point_at(geom, &cum, f * cum[cum.len() - 1]));
            let mut by_area = false;
            for &ai in grid.cell(grid.cell_of(pts[1].lon as f64, pts[1].lat as f64)) {
                let a = &areas[ai as usize];
                if closes(a.kind, e) && pts.iter().all(|p| p.lat >= a.bbox.0 && p.lat <= a.bbox.2 && p.lon >= a.bbox.1 && p.lon <= a.bbox.3 && in_rings_deg(*p, &a.rings)) {
                    if a.kind == AreaKind::Park && matches!(e.kind, EdgeKind::Footway | EdgeKind::Path | EdgeKind::Pedestrian) { bits |= EA_FAVOURED; }
                    if h == u32::MAX && a.hours != u32::MAX { (h, by_area) = (a.hours, true); }
                }
            }
            if h != u32::MAX { bits |= EA_HOURS; }
            (bits, h, by_area)
        }).collect();
        let kerb: Vec<u8> = g.edges.iter().enumerate().map(|(i, e)| {
            let road = matches!(e.kind, EdgeKind::Road | EdgeKind::RoadBusy) && e.flags & (EF_AREA | EF_INDOOR) == 0 && per[i].0 & EA_ROAD != RC_NONE;
            if road { way_kerb_bits.get(&g.osm_way(i as u32)).copied().unwrap_or(0) } else { 0 }
        }).collect();
        st.kerb_sided_edges = kerb.iter().filter(|&&k| (k & KB_LEFT != 0) != (k & KB_RIGHT != 0)).count();
        st.kerb_tagged_edges = kerb.iter().filter(|&&k| k & KB_TAGGED != 0).count();

        let mut h_order: Vec<u32> = (0..hours.len() as u32).collect();
        h_order.sort_unstable_by(|&a, &b| hours[a as usize].cmp(&hours[b as usize]));
        let mut h_remap = vec![0u32; hours.len()];
        for (new_i, &old_i) in h_order.iter().enumerate() { h_remap[old_i as usize] = new_i as u32; }
        let hours: kante_core::flat::Strs = h_order.into_iter().map(|i| hours[i as usize].as_str()).collect();
        let (mut edge_hours, mut edge_bits) = (Vec::new(), Vec::with_capacity(per.len()));
        for (i, &(bits, h, by_area)) in per.iter().enumerate() {
            edge_bits.push(bits);
            if h != u32::MAX {
                edge_hours.push([i as u32, h_remap[h as usize]]);
                st.hours_edges += 1;
                st.hours_by_area += by_area as usize;
            }
            if bits & EA_SIDEWALK_SEPARATE != 0 {
                st.separate_edges += 1;
                st.separate_m += g.edge_len_m(i as u32) as f64;
            }
            st.car_only_edges += (bits & EA_CAR_ONLY != 0) as usize;
            st.favoured_edges += (bits & EA_FAVOURED != 0) as usize;
        }
        let mut attrs = WalkAttrs {
            graph: graph_fingerprint(g), edge: edge_bits.into(), node: vec![0; g.nodes.len()].into(), hours, edge_hours: edge_hours.into(), kerb: kerb.into(),
        };
        let mut no: Vec<(i32, i32)> = no_cross.into_iter().flatten().collect();
        no.sort_unstable();
        no.dedup();
        for (n, p) in g.nodes.iter().enumerate() {
            if no.binary_search(&(p.lat, p.lon)).is_ok() {
                attrs.node[n] |= NA_CROSSING_NO;
                st.crossing_no_nodes += 1;
            }
        }
        st.hours = attrs.hours.len();
        st.hours_readable = attrs.hours.iter().filter(|h| parse_hours_entry(h).is_some()).count();
        Ok((attrs, st))
    }
}

#[cfg(test)]
mod tests {
    use super::attrs::*;
    use super::*;

    fn tg<'a>(kv: &[(&'a str, &'a str)]) -> Tags<'a> { Tags::collect(kv.iter().copied()) }

    #[test]
    fn levels_and_platforms() {
        for (s, exp) in [
            ("-1", vec![-2]), ("0;1", vec![0, 2]), ("-1;0", vec![-2, 0]), ("0.5", vec![1]), ("1-3", vec![2, 4, 6]),
            ("-2--1", vec![-4, -2]), ("-1-1", vec![-2, 0, 2]), (" 0 ; -1 ", vec![0, -2]), ("EG", vec![]), ("999", vec![]),
        ] {
            assert_eq!(parse_levels(s), exp, "{s}");
        }
        let l = parse_level("0;-1");
        assert!((l.first, l.last, l.min, l.max) == (0, -2, -2, 0) && l.is_multi() && parse_level("").is_none() && !parse_level("2").is_multi());
        let p = plat_info(&tg(&[("ref", "7;8"), ("local_ref", "7 / 8"), ("uic_ref", "8507000"), ("level", "-2"), ("train", "yes"), ("name", "Bern")]));
        assert_eq!((p.refs, p.uic_ref, p.level, p.modes, p.name.as_str()), (vec!["7".into(), "8".into()], 8507000, -4, M_TRAIN, "Bern"));
        assert_eq!((split_refs("K1", ""), split_refs("A, B", "C")), (vec!["K1".into()], vec!["A".into(), "B".into(), "C".into()]));
        let t = tg(&[("highway", "bus_stop")]);
        assert_eq!((node_platform_kind(&t), mode_hints(&t)), (Some(PlatformKind::PlatformNode), M_BUS));
        assert_eq!(node_platform_kind(&tg(&[("public_transport", "stop_position")])), Some(PlatformKind::StopPosition));
    }

    #[test]
    fn way_and_node_classification() {
        let cw = |kv: &[(&str, &str)]| classify_way(&tg(kv), false, false);
        let sw = cw(&[("highway", "footway"), ("footway", "sidewalk")]);
        assert_eq!((sw.roles & R_WALK != 0, sw.kind), (true, EdgeKind::Sidewalk));
        let c = cw(&[("highway", "footway"), ("footway", "crossing"), ("crossing", "traffic_signals")]);
        assert!(c.kind == EdgeKind::Crossing && c.flags & EF_SIGNALS != 0 && c.flags & EF_MARKED == 0);
        let c = cw(&[("highway", "footway"), ("crossing", "zebra")]);
        assert!(c.kind == EdgeKind::Crossing && c.flags & EF_MARKED != 0);
        let c = cw(&[("highway", "footway"), ("indoor", "yes"), ("level", "-1"), ("tunnel", "yes")]);
        assert!(c.kind == EdgeKind::Corridor && c.flags & EF_INDOOR != 0 && c.flags & EF_TUNNEL != 0 && c.level.first == -2);
        for kv in [
            &[("highway", "motorway")][..], &[("highway", "construction")], &[("highway", "footway"), ("foot", "no")],
            &[("highway", "service"), ("access", "private")], &[("highway", "bridleway")], &[("highway", "trunk")],
        ] {
            assert_eq!(cw(kv).roles & R_WALK, 0);
        }
        assert!(cw(&[("highway", "construction")]).roles == 0 && cw(&[("highway", "service"), ("access", "private")]).roles == 0
            && cw(&[("highway", "service"), ("access", "private"), ("foot", "yes")]).roles & R_WALK != 0
            && classify_way(&tg(&[("indoor", "room"), ("shop", "bakery")]), true, false).roles == 0);
        let (tr, se, te, pa) = (cw(&[("highway", "trunk"), ("sidewalk", "right")]), cw(&[("highway", "secondary")]),
            cw(&[("highway", "tertiary"), ("sidewalk", "both")]), cw(&[("highway", "path"), ("surface", "gravel")]));
        assert!(tr.roles & R_WALK != 0 && tr.kind == EdgeKind::Road && tr.flags & EF_HAS_SIDEWALK != 0 && se.kind == EdgeKind::RoadBusy
            && se.roles & R_CARR_ROAD != 0 && te.kind == EdgeKind::Road && te.flags & EF_HAS_SIDEWALK != 0 && pa.kind == EdgeKind::Path && pa.flags & EF_ROUGH != 0);

        let st = cw(&[("highway", "steps"), ("step_count", "24"), ("incline", "up"), ("ramp", "yes"), ("level", "-1;0")]);
        let eb = cw(&[("highway", "steps"), ("conveying", "backward"), ("incline", "down")]);
        let er = cw(&[("highway", "steps"), ("conveying", "reversible")]);
        let ef = cw(&[("highway", "footway"), ("conveying", "forward")]);
        assert!(st.kind == EdgeKind::Steps && (st.step_count, st.incline) == (24, 1) && st.flags & EF_RAMP != 0 && st.level.is_multi()
            && eb.kind == EdgeKind::Escalator && eb.flags & EF_ONEWAY_BA != 0 && eb.flags & EF_ONEWAY_AB == 0 && eb.incline == -1
            && er.kind == EdgeKind::Escalator && er.flags & (EF_ONEWAY_AB | EF_ONEWAY_BA) == 0
            && ef.kind == EdgeKind::Escalator && ef.flags & EF_ONEWAY_AB != 0 && cw(&[("highway", "steps"), ("incline", "-12%")]).incline == -1);

        let pa = classify_way(&tg(&[("highway", "pedestrian"), ("area", "yes")]), true, false);
        let pl = classify_way(&tg(&[("railway", "platform"), ("ref", "7;8"), ("level", "0")]), true, false);
        let pw = cw(&[("public_transport", "platform"), ("highway", "footway")]);
        let lf = classify_way(&tg(&[("highway", "elevator"), ("indoor", "yes"), ("level", "-1;0;1")]), true, false);
        let bu = cw(&[("highway", "service"), ("access", "no"), ("bus", "yes")]);
        let ic = classify_way(&tg(&[("indoor", "corridor"), ("level", "1")]), true, false);
        assert!(pa.roles & (R_AREA | R_WALK) == (R_AREA | R_WALK) && pa.kind == EdgeKind::Pedestrian
            && cw(&[("highway", "pedestrian"), ("area", "yes")]).roles & R_AREA == 0
            && classify_way(&tg(&[("highway", "pedestrian"), ("type", "multipolygon")]), false, true).roles & R_AREA != 0
            && pl.roles & (R_AREA | R_WALK | R_PLATFORM) == (R_AREA | R_WALK | R_PLATFORM) && pl.kind == EdgeKind::Platform
            && pw.kind == EdgeKind::Platform && pw.roles & R_AREA == 0 && lf.roles & R_LIFT != 0 && lf.roles & R_WALK == 0
            && cw(&[("railway", "tram")]).roles == R_CARR_TRAM && bu.roles & R_CARR_ROAD != 0 && bu.roles & R_WALK == 0
            && ic.roles == R_AREA && ic.kind == EdgeKind::Corridor);

        let cn = |kv: &[(&str, &str)]| classify_node(&tg(kv));
        for (kv, nf, extra) in [
            (&[("highway", "elevator"), ("wheelchair", "yes"), ("level", "0;-1")][..], NF_ELEVATOR, X_WC_YES),
            (&[("highway", "crossing"), ("crossing", "traffic_signals")], NF_CROSSING_SIGNALS, 0),
            (&[("highway", "crossing"), ("crossing", "zebra")], NF_CROSSING, X_MARKED),
            (&[("barrier", "stile")], NF_NO_WHEELCHAIR, 0), (&[("barrier", "bollard")], 0, 0),
            (&[("barrier", "gate"), ("access", "private")], 0, X_BLOCK), (&[("barrier", "gate")], 0, 0),
            (&[("barrier", "fence")], 0, X_BLOCK), (&[("barrier", "cycle_barrier"), ("maxwidth", "0.8")], NF_NO_WHEELCHAIR, 0),
            (&[("barrier", "cycle_barrier")], 0, 0), (&[("kerb", "raised")], NF_NO_WHEELCHAIR, 0),
            (&[("entrance", "main"), ("door", "hinged")], NF_ENTRANCE | NF_DOOR, 0),
        ] {
            assert_eq!(cn(kv), NodeClass { nf, extra }, "{kv:?}");
        }
    }

    #[test]
    fn attrs_sidewalks_kerbs_roads_hours() {
        for (t, want) in [
            (&[("highway", "primary"), ("sidewalk", "separate")][..], true), (&[("highway", "residential"), ("sidewalk:both", "separate")], true),
            (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "no")], true), (&[("highway", "tertiary"), ("foot", "use_sidepath")], true),
            (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "yes")], false),
            (&[("highway", "secondary"), ("sidewalk", "right"), ("sidewalk:left", "separate")], false),
            (&[("highway", "primary"), ("sidewalk", "both")], false), (&[("highway", "footway"), ("sidewalk", "separate")], false),
        ] {
            assert_eq!(way_attrs(t).0 & EA_SIDEWALK_SEPARATE != 0, want);
        }

        for (t, want) in [
            (&[("highway", "secondary"), ("lanes", "2")][..], 0), (&[("highway", "residential"), ("sidewalk", "both")], KB_TAGGED | KB_LEFT | KB_RIGHT),
            (&[("highway", "residential"), ("sidewalk", "right")], KB_TAGGED | KB_RIGHT), (&[("highway", "residential"), ("sidewalk", "no")], KB_TAGGED),
            (&[("highway", "tertiary"), ("sidewalk:both", "no"), ("sidewalk:left", "yes")], KB_TAGGED | KB_LEFT),
            (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "yes")], KB_TAGGED | KB_RIGHT),
            (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "no")], KB_TAGGED | KB_LEFT),
        ] {
            assert_eq!(way_kerb(t) & (KB_LEFT | KB_RIGHT | KB_TAGGED), want);
        }
        for (t, w) in [
            (&[("highway", "secondary"), ("width", "6,5 m")][..], 7),
            (&[("highway", "secondary"), ("lanes", "2")], 7), (&[("highway", "residential"), ("width", "60")], 0),
        ] {
            assert_eq!((way_kerb(t) & KB_WIDTH) >> KB_WIDTH_SHIFT, w);
        }
        for (t, ng) in [
            (&[("highway", "tertiary"), ("junction", "roundabout")][..], true), (&[("highway", "primary"), ("oneway", "yes")], true),
            (&[("highway", "living_street")], true), (&[("highway", "residential"), ("oneway", "yes")], false),
        ] {
            assert_eq!(way_kerb(t) & KB_NO_GUESS != 0, ng);
        }

        assert_eq!(
            (way_attrs(&[("highway", "primary_link")]).0 & EA_ROAD, way_attrs(&[("highway", "living_street")]).0 & EA_ROAD, way_attrs(&[("highway", "cycleway")]).0 & EA_ROAD),
            (RC_PRIMARY, RC_MINOR, RC_NONE),
        );
        for (t, want) in [
            (&[("highway", "service"), ("service", "parking_aisle")][..], true), (&[("highway", "service"), ("service", "driveway")], true),
            (&[("highway", "service"), ("access", "customers")], true), (&[("highway", "service"), ("access", "customers"), ("foot", "yes")], false),
            (&[("highway", "service"), ("service", "alley")], false), (&[("highway", "residential"), ("service", "driveway")], false),
        ] {
            assert_eq!(way_attrs(t).0 & EA_CAR_ONLY != 0, want);
        }

        for (t, want) in [
            (&[("highway", "footway"), ("opening_hours", "06:00-22:00")][..], Some("oh:06:00-22:00")),
            (&[("highway", "path"), ("access:conditional", "no @ (22:00-06:00)")], Some("no:no @ (22:00-06:00)")),
            (&[("highway", "path"), ("foot", "yes"), ("access:conditional", "no @ (22:00-06:00)")], None),
            (&[("highway", "service"), ("access:conditional", "delivery @ (Mo-Fr 06:00-11:00)")], None),
            (&[("highway", "path"), ("access:conditional", "no@(22:00-06:00)")], Some("no:no@(22:00-06:00)")),
            (&[("highway", "path"), ("foot:conditional", "private  @ (Su)")], Some("no:private  @ (Su)")),
            (&[("highway", "service"), ("access:conditional", "delivery@(Mo-Fr 06:00-11:00)")], None),
        ] {
            assert_eq!(way_attrs(t).1.as_deref(), want);
        }
        assert_eq!(area_kind(&[("leisure", "park"), ("opening_hours", "Mo-Su 07:00-21:00")]), Some((AreaKind::Park, Some("oh:Mo-Su 07:00-21:00".into()))));
        assert_eq!(area_kind(&[("building", "train_station"), ("opening_hours", "Mo-Su 05:00-24:00")]), None);
        assert_eq!(area_kind(&[("leisure", "park")]), Some((AreaKind::Park, None)));
        assert_eq!(area_kind(&[("shop", "mall")]), None);
    }
}
