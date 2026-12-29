//! kante-osm — OpenStreetMap PBF → [`WalkGraph`] + [`OsmExtract`].
//!
//! ```no_run
//! # use kante_osm::*;
//! let (graph, extract) = import(&OsmOptions { pbfs: vec!["switzerland-latest.osm.pbf".into()], bbox: None })?;
//! # anyhow::Ok(())
//! ```
//! Three parallel passes over the files (relations → ways → nodes, [`read`]), then [`build`]
//! cuts walkable ways into a Z-order compact graph with lifts, visibility spanners, stitched platforms, and pruned crumbs.

pub mod build;
use anyhow::Result;
pub use build::area;
use kante_core::{
    geo::BBox,
    walk::{OsmExtract, WalkGraph},
};
use std::path::PathBuf;
macro_rules! cdef { ($v:vis $t:ty; $($n:ident = $e:expr),+ $(,)?) => { $($v const $n: $t = $e;)+ }; }
pub(crate) fn sort_dedup<T: Ord>(v: &mut Vec<T>) {
    v.sort_unstable();
    v.dedup();
}
pub(crate) fn sort_dedup_by<T, K: Ord>(v: &mut Vec<T>, mut f: impl FnMut(&T) -> K) {
    v.sort_by_key(&mut f);
    v.dedup_by_key(|x| f(x));
}
pub(crate) fn par_dedup<T: Ord + Send>(v: &mut Vec<T>) {
    rayon::prelude::ParallelSliceMut::par_sort_unstable(v.as_mut_slice());
    v.dedup();
}
pub(crate) fn push_idx<T>(v: &mut Vec<T>, x: T) -> u32 {
    v.push(x);
    v.len() as u32 - 1
}
pub struct OsmOptions {
    pub pbfs: Vec<PathBuf>,
    pub bbox: Option<BBox>,
}
pub fn import(opts: &OsmOptions) -> Result<(WalkGraph, OsmExtract)> {
    let rels = read::read_relations(&opts.pbfs)?;
    let mut ways = read::read_ways(&opts.pbfs, &rels)?;
    let nodes = read::read_nodes(&opts.pbfs, &ways.node_ids, opts.bbox.as_ref())?;
    ways.node_ids = Vec::new();
    let built = build::build_owned(rels, ways, nodes, opts.bbox.as_ref())?;
    Ok((built.graph, built.extract))
}

/// Interpretation of OSM tags (ways, nodes, levels, platforms).
pub mod tags {
    use kante_core::walk::*;
    kante_core::osm_tags! {
        /// Tags the importer looks at, by key. Empty string = tag absent.
        pub struct Tags<'a> {
            highway: "highway", railway: "railway", public_transport: "public_transport", footway: "footway", cycleway: "cycleway",
            crossing: "crossing", crossing_signals: "crossing:signals", crossing_markings: "crossing:markings", foot: "foot", access: "access",
            area: "area", indoor: "indoor", level: "level", tunnel: "tunnel", bridge: "bridge", covered: "covered", wheelchair: "wheelchair",
            surface: "surface", smoothness: "smoothness", tracktype: "tracktype", sac_scale: "sac_scale", step_count: "step_count",
            ramp: "ramp", ramp_wheelchair: "ramp:wheelchair", incline: "incline", conveying: "conveying", sidewalk: "sidewalk",
            sidewalk_both: "sidewalk:both", sidewalk_left: "sidewalk:left", sidewalk_right: "sidewalk:right", segregated: "segregated",
            name: "name", ref_: "ref", local_ref: "local_ref", sloid: "ref:sloid", ifopt: "ref:IFOPT", uic_ref: "uic_ref",
            bus: "bus", trolleybus: "trolleybus", tram: "tram", train: "train", subway: "subway", light_rail: "light_rail", monorail: "monorail",
            ferry: "ferry", aerialway: "aerialway", funicular: "funicular", service: "service", motor_vehicle: "motor_vehicle", psv: "psv",
            motorroad: "motorroad", building_part: "building:part" | "building_part", elevator: "elevator", room: "room", type_: "type",
            route: "route", entrance: "entrance", door: "door", barrier: "barrier", kerb: "kerb", locked: "locked",
            maxwidth: "maxwidth" | "maxwidth:physical", width: "width", amenity: "amenity", station: "station", layer: "layer",
        }
    }
    impl<'a> Tags<'a> {
        #[inline]
        pub fn is_platform(&self) -> bool {
            self.highway == "platform" || self.railway == "platform" || self.public_transport == "platform"
        }
    }
    #[inline]
    fn yes(v: &str) -> bool {
        matches!(v, "yes" | "designated" | "permissive" | "official")
    }
    #[inline]
    fn set(v: &str) -> bool {
        !v.is_empty() && v != "no"
    }
    #[inline]
    fn wc_flags(v: &str) -> u16 {
        if v == "no" {
            EF_WHEELCHAIR_NO
        } else if matches!(v, "yes" | "designated") {
            EF_WHEELCHAIR_YES
        } else {
            0
        }
    }

    /// Parsed `level=*`, values ×2 (see [`Level2`]). `first`/`last` follow tag order.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub struct LevelSpec {
        pub first: Level2,
        pub last: Level2,
        pub min: Level2,
        pub max: Level2,
    }
    impl LevelSpec {
        pub const NONE: LevelSpec = LevelSpec { first: LEVEL_NONE, last: LEVEL_NONE, min: LEVEL_NONE, max: LEVEL_NONE };
        #[inline]
        pub fn is_none(&self) -> bool {
            self.first == LEVEL_NONE
        }
        #[inline]
        pub fn is_multi(&self) -> bool {
            !self.is_none() && self.min != self.max
        }
        pub fn single(v: Level2) -> Self {
            LevelSpec { first: v, last: v, min: v, max: v }
        }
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
            } else if let Some((a, end)) = (1..tok.len())
                .filter(|&i| tok.as_bytes()[i] == b'-')
                .find_map(|i| level_num(&tok[..i]).zip(level_num(&tok[i + 1..])))
            {
                if (end as i32 - a as i32).abs() <= 40 {
                    let (step, mut v) = (if end >= a { 2 } else { -2 }, a as i32);
                    while (step > 0 && v <= end as i32) || (step < 0 && v >= end as i32) {
                        out.push(v as Level2);
                        v += step;
                    }
                    if out.last() != Some(&end) {
                        out.push(end);
                    }
                }
            }
        }
        out
    }
    pub fn level_spec(levels: &[Level2]) -> LevelSpec {
        if levels.is_empty() {
            return LevelSpec::NONE;
        }
        LevelSpec {
            first: levels[0],
            last: *levels.last().unwrap(),
            min: *levels.iter().min().unwrap(),
            max: *levels.iter().max().unwrap(),
        }
    }
    pub fn parse_level(s: &str) -> LevelSpec {
        if s.is_empty() {
            LevelSpec::NONE
        } else {
            level_spec(&parse_levels(s))
        }
    }
    cdef!(pub u16;
        R_WALK = 1 << 0, R_AREA = 1 << 1, R_PLATFORM = 1 << 2, R_LIFT = 1 << 3, R_LIFT_PRIVATE = 1 << 4,
        R_CARR_ROAD = 1 << 5, R_CARR_TRAM = 1 << 6, R_CARR_RAIL = 1 << 7, R_PLATFORM_EDGE = 1 << 8,
        R_MEMBER = 1 << 9, R_INHERITED = 1 << 10, R_OFF_GROUND = 1 << 11,
    );
    #[derive(Clone, Copy, Debug)]
    pub struct WayClass {
        pub roles: u16,
        pub kind: EdgeKind,
        pub flags: u16,
        pub level: LevelSpec,
        pub incline: i8,
        pub step_count: u16,
        pub layer: i8,
    }
    impl WayClass {
        pub const NONE: WayClass = WayClass {
            roles: 0,
            kind: EdgeKind::Footway,
            flags: 0,
            level: LevelSpec::NONE,
            incline: 0,
            step_count: 0,
            layer: 0,
        };
    }
    fn paved(s: &str) -> bool {
        matches!(
            s,
            "asphalt"
                | "paved"
                | "concrete"
                | "paving_stones"
                | "concrete:plates"
                | "concrete:lanes"
                | "metal"
                | "wood"
                | "bricks"
                | "brick"
        )
    }
    fn rough(t: &Tags) -> bool {
        matches!(
            t.surface,
            "gravel"
                | "ground"
                | "dirt"
                | "earth"
                | "grass"
                | "sand"
                | "unpaved"
                | "cobblestone"
                | "unhewn_cobblestone"
                | "sett"
                | "pebblestone"
                | "mud"
                | "rock"
                | "stone"
                | "woodchips"
                | "grass_paver"
                | "snow"
                | "ice"
                | "scree"
        ) || matches!(t.smoothness, "bad" | "very_bad" | "horrible" | "very_horrible" | "impassable")
            || matches!(t.tracktype, "grade3" | "grade4" | "grade5")
            || !matches!(t.sac_scale, "" | "hiking" | "strolling")
    }
    fn has_sidewalk(t: &Tags) -> bool {
        matches!(t.sidewalk, "both" | "left" | "right" | "yes")
            || t.sidewalk_both == "yes"
            || t.sidewalk_left == "yes"
            || t.sidewalk_right == "yes"
    }
    fn incline(v: &str) -> i8 {
        match v {
            "" => 0,
            "up" => 1,
            "down" => -1,
            _ => {
                let n = v.bytes().take_while(|b| b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.')).count();
                match v[..n].parse::<f32>() {
                    Ok(x) if x > 0.0 => 1,
                    Ok(x) if x < 0.0 => -1,
                    _ => 0,
                }
            }
        }
    }
    fn lift_area(t: &Tags) -> bool {
        t.highway == "elevator"
            || (t.highway.is_empty()
                && (t.building_part == "elevator"
                    || t.indoor == "elevator"
                    || t.room == "elevator"
                    || (t.elevator == "yes"
                        && (matches!(t.indoor, "room" | "area" | "yes") || !t.building_part.is_empty()))))
    }

    /// Classify a way (or, with `relation = true`, the tags of a multipolygon).
    pub fn classify_way(t: &Tags, closed: bool, relation: bool) -> WayClass {
        let mut c = WayClass::NONE;
        let (hw, foot_yes, foot_no, platform) =
            (t.highway, yes(t.foot), matches!(t.foot, "no" | "private"), t.is_platform());
        let access_no = matches!(t.access, "no" | "private" | "military") && !foot_yes;
        if !relation && t.area != "yes" {
            let road = matches!(
                hw,
                "motorway"
                    | "motorway_link"
                    | "trunk"
                    | "trunk_link"
                    | "primary"
                    | "primary_link"
                    | "secondary"
                    | "secondary_link"
                    | "tertiary"
                    | "tertiary_link"
                    | "unclassified"
                    | "residential"
                    | "living_street"
                    | "service"
                    | "road"
                    | "busway"
                    | "bus_guideway"
            );
            let transit_ok = yes(t.bus) || yes(t.psv) || yes(t.motor_vehicle);
            if road {
                if !(matches!(t.access, "no" | "private" | "military") && !transit_ok)
                    && !matches!(t.service, "parking_aisle" | "driveway")
                {
                    c.roles |= R_CARR_ROAD;
                }
            } else if hw == "pedestrian" && transit_ok {
                c.roles |= R_CARR_ROAD;
            }
            c.roles |= match t.railway {
                "tram" => R_CARR_TRAM,
                "rail" | "light_rail" | "narrow_gauge" | "subway" => R_CARR_RAIL,
                "platform_edge" => R_PLATFORM_EDGE,
                _ => 0,
            };
        }
        if platform {
            c.roles |= R_PLATFORM;
        }
        c.level = parse_level(t.level);
        c.layer = t.layer.trim().parse().unwrap_or_else(|_| {
            if set(t.bridge) {
                1
            } else if set(t.tunnel) && t.tunnel != "building_passage" && t.covered != "arcade" {
                -1
            } else {
                0
            }
        });
        if c.roles & (R_CARR_ROAD | R_CARR_TRAM | R_CARR_RAIL) != 0
            && ((set(t.tunnel) && t.tunnel != "building_passage")
                || set(t.bridge)
                || c.layer != 0
                || (!c.level.is_none() && c.level.first != 0))
        {
            c.roles |= R_OFF_GROUND;
        }
        if lift_area(t) && !platform {
            (c.roles, c.kind, c.flags) = (
                c.roles | R_LIFT | if access_no { R_LIFT_PRIVATE } else { 0 },
                EdgeKind::Lift,
                c.flags | wc_flags(t.wheelchair),
            );
            return c;
        }
        let (conveying, indoor, sidewalk) = (set(t.conveying), set(t.indoor), has_sidewalk(t));
        let crossing = t.footway == "crossing" || t.cycleway == "crossing" || set(t.crossing);
        let sw_bit = if sidewalk { EF_HAS_SIDEWALK } else { 0 };
        let kind_extra = if foot_no || access_no {
            None
        } else if platform {
            Some((EdgeKind::Platform, 0u16))
        } else {
            match hw {
                "steps" => Some((if conveying { EdgeKind::Escalator } else { EdgeKind::Steps }, 0)),
                "footway" | "path" if conveying => Some((EdgeKind::Escalator, 0)),
                "footway" | "path" => Some((
                    if t.footway == "sidewalk" {
                        EdgeKind::Sidewalk
                    } else if crossing {
                        EdgeKind::Crossing
                    } else if indoor {
                        EdgeKind::Corridor
                    } else if hw == "footway" || paved(t.surface) {
                        EdgeKind::Footway
                    } else {
                        EdgeKind::Path
                    },
                    0,
                )),
                "cycleway" => Some((
                    if crossing {
                        EdgeKind::Crossing
                    } else if foot_yes || !t.segregated.is_empty() {
                        EdgeKind::Footway
                    } else {
                        EdgeKind::Road
                    },
                    0,
                )),
                "bridleway" if foot_yes => Some((EdgeKind::Path, 0)),
                "pedestrian" => Some((EdgeKind::Pedestrian, 0)),
                "corridor" => Some((EdgeKind::Corridor, EF_INDOOR)),
                "track" => {
                    Some((if t.tracktype == "grade1" || paved(t.surface) { EdgeKind::Road } else { EdgeKind::Path }, 0))
                }
                "living_street" | "residential" | "service" | "unclassified" | "road" => Some((EdgeKind::Road, sw_bit)),
                "tertiary" | "tertiary_link" | "secondary" | "secondary_link" | "primary" | "primary_link"
                | "trunk" | "trunk_link" => {
                    if (t.motorroad == "yes" || (hw.starts_with("trunk") && !sidewalk)) && !foot_yes {
                        None
                    } else if sidewalk {
                        Some((EdgeKind::Road, EF_HAS_SIDEWALK))
                    } else {
                        Some((EdgeKind::RoadBusy, 0))
                    }
                }
                _ => None,
            }
        };
        let area_ok = closed || relation;
        if let Some((mut kind, extra)) = kind_extra {
            c.roles |= R_WALK;
            let ped_area = matches!(hw, "pedestrian" | "footway") && (t.area == "yes" || relation) && !platform;
            if area_ok && (ped_area || (platform && t.area != "no")) {
                c.roles |= R_AREA;
                if ped_area {
                    kind = EdgeKind::Pedestrian;
                }
            }
            (c.kind, c.flags) = (kind, c.flags | extra | wc_flags(t.wheelchair));
            if set(t.tunnel) && !(t.covered == "arcade" && t.tunnel != "building_passage") {
                c.flags |= EF_TUNNEL | if t.tunnel == "building_passage" { EF_COVERED } else { 0 };
            }
            for (ok, bit) in
                [(set(t.bridge), EF_BRIDGE), (set(t.covered), EF_COVERED), (indoor, EF_INDOOR), (rough(t), EF_ROUGH)]
            {
                if ok {
                    c.flags |= bit;
                }
            }
            match kind {
                EdgeKind::Crossing => {
                    if t.crossing == "traffic_signals" || t.crossing_signals == "yes" {
                        c.flags |= EF_SIGNALS;
                    } else if matches!(t.crossing, "zebra" | "marked" | "uncontrolled") || set(t.crossing_markings) {
                        c.flags |= EF_MARKED;
                    }
                }
                EdgeKind::Steps | EdgeKind::Escalator => {
                    if kind == EdgeKind::Steps && (t.ramp == "yes" || t.ramp_wheelchair == "yes") {
                        c.flags |= EF_RAMP;
                    }
                    if kind == EdgeKind::Escalator {
                        c.flags |= match t.conveying {
                            "forward" => EF_ONEWAY_AB,
                            "backward" => EF_ONEWAY_BA,
                            _ => 0,
                        };
                    }
                    c.step_count = t.step_count.trim().parse().unwrap_or(0);
                }
                _ => {}
            }
            c.incline = incline(t.incline);
        } else if area_ok
            && hw.is_empty()
            && !platform
            && matches!(t.indoor, "corridor" | "area")
            && !foot_no
            && !access_no
        {
            (c.roles, c.kind, c.flags) = (c.roles | R_AREA, EdgeKind::Corridor, c.flags | EF_INDOOR);
        }
        c
    }
    cdef!(pub u8;
        X_BLOCK = 1 << 0, X_MARKED = 1 << 1, X_LIFT_PRIVATE = 1 << 2, X_WC_YES = 1 << 3, X_WC_NO = 1 << 4,
        M_BUS = 1 << 0, M_TRAM = 1 << 1, M_TRAIN = 1 << 2, M_SUBWAY = 1 << 3, M_FERRY = 1 << 4, M_AERIAL = 1 << 5,
    );
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub struct NodeClass {
        pub nf: u8,
        pub extra: u8,
    }
    fn metres(v: &str) -> Option<f32> {
        let s = v.trim();
        let x: f32 = s[..s.bytes().take_while(|b| b.is_ascii_digit() || *b == b'.').count()].parse().ok()?;
        Some(if v.contains("cm") { x / 100.0 } else { x })
    }
    pub fn classify_node(t: &Tags) -> NodeClass {
        let (mut c, foot_yes) = (NodeClass::default(), yes(t.foot));
        if t.highway == "elevator" {
            c.nf |= NF_ELEVATOR;
            if matches!(t.access, "no" | "private") && !foot_yes {
                c.extra |= X_LIFT_PRIVATE;
            }
            if t.wheelchair == "no" {
                c.extra |= X_WC_NO;
            } else if matches!(t.wheelchair, "yes" | "designated") {
                c.extra |= X_WC_YES;
            }
        }
        if t.highway == "crossing" || (t.highway == "traffic_signals" && set(t.crossing)) {
            if t.crossing == "traffic_signals" || t.crossing_signals == "yes" || t.highway == "traffic_signals" {
                c.nf |= NF_CROSSING_SIGNALS;
            } else {
                c.nf |= NF_CROSSING;
                if matches!(t.crossing, "zebra" | "marked" | "uncontrolled") || set(t.crossing_markings) {
                    c.extra |= X_MARKED;
                }
            }
        }
        if set(t.entrance) {
            c.nf |= NF_ENTRANCE;
        }
        let wc_ok = matches!(t.wheelchair, "yes" | "designated");
        if set(t.barrier) {
            let closed = (matches!(t.access, "no" | "private" | "military") && !foot_yes)
                || matches!(t.foot, "no" | "private")
                || t.locked == "yes";
            let solid = matches!(
                t.barrier,
                "wall" | "fence" | "hedge" | "retaining_wall" | "city_wall" | "guard_rail" | "handrail" | "ditch"
            );
            if closed || (solid && !foot_yes) {
                c.extra |= X_BLOCK;
            }
            let narrow =
                t.barrier == "cycle_barrier" && metres(t.maxwidth).or_else(|| metres(t.width)).is_some_and(|w| w < 0.9);
            let no_wc = matches!(
                t.barrier,
                "stile"
                    | "turnstile"
                    | "full-height_turnstile"
                    | "kissing_gate"
                    | "steps"
                    | "step"
                    | "horse_stile"
                    | "squeeze_stile"
                    | "log"
                    | "debris"
            ) || narrow
                || (t.barrier == "kerb" && t.kerb == "raised")
                || t.wheelchair == "no";
            if no_wc && !wc_ok {
                c.nf |= NF_NO_WHEELCHAIR;
            }
        }
        if t.kerb == "raised" && !wc_ok {
            c.nf |= NF_NO_WHEELCHAIR;
        }
        c
    }
    pub fn route_modes(route: &str) -> u8 {
        match route {
            "bus" | "trolleybus" | "coach" | "share_taxi" => M_BUS,
            "tram" => M_TRAM,
            "train" | "railway" => M_TRAIN,
            "subway" | "light_rail" | "monorail" => M_SUBWAY,
            "ferry" => M_FERRY,
            "funicular" | "aerialway" | "gondola" | "cable_car" => M_AERIAL,
            _ => 0,
        }
    }
    pub fn mode_hints(t: &Tags) -> u8 {
        [
            (yes(t.bus) || yes(t.trolleybus) || t.highway == "bus_stop", M_BUS),
            (yes(t.tram) || t.railway == "tram_stop", M_TRAM),
            (yes(t.train) || t.railway == "halt", M_TRAIN),
            (
                yes(t.subway) || yes(t.light_rail) || yes(t.monorail) || matches!(t.station, "subway" | "light_rail"),
                M_SUBWAY,
            ),
            (yes(t.ferry) || t.amenity == "ferry_terminal", M_FERRY),
            (yes(t.aerialway) || yes(t.funicular) || t.aerialway == "station" || t.station == "funicular", M_AERIAL),
        ]
        .into_iter()
        .fold(0, |m, (ok, b)| m | if ok { b } else { 0 })
    }
    pub fn node_platform_kind(t: &Tags) -> Option<PlatformKind> {
        if t.public_transport == "platform"
            || t.highway == "bus_stop"
            || t.highway == "platform"
            || t.railway == "platform"
        {
            Some(PlatformKind::PlatformNode)
        } else if t.public_transport == "stop_position" || matches!(t.railway, "tram_stop" | "stop" | "halt") {
            Some(PlatformKind::StopPosition)
        } else if t.amenity == "ferry_terminal" || t.aerialway == "station" {
            Some(PlatformKind::PlatformNode)
        } else {
            None
        }
    }
    /// `ref` then `local_ref`, split on `;` `/` `,`, trimmed, de-duplicated.
    pub fn split_refs(ref_: &str, local_ref: &str) -> Vec<String> {
        let mut out = Vec::new();
        for p in [ref_, local_ref].into_iter().flat_map(|s| s.split([';', '/', ','])).map(str::trim) {
            if !p.is_empty() && p.len() <= 24 && !out.iter().any(|x| x == p) {
                out.push(p.to_string());
            }
        }
        out
    }
    #[derive(Clone, Debug, Default)]
    pub struct PlatInfo {
        pub refs: Vec<String>,
        pub name: String,
        pub sloid: String,
        pub uic_ref: u32,
        pub modes: u8,
        pub level: Level2,
    }
    pub fn plat_info(t: &Tags) -> PlatInfo {
        let sloid = if !t.sloid.is_empty() {
            t.sloid
        } else if t.ifopt.contains("sloid") {
            t.ifopt
        } else {
            ""
        };
        PlatInfo {
            refs: split_refs(t.ref_, t.local_ref),
            name: t.name.to_string(),
            sloid: sloid.trim().to_string(),
            uic_ref: t.uic_ref.trim().parse().unwrap_or(0),
            modes: mode_hints(t),
            level: parse_level(t.level).first,
        }
    }

    /// Route-choice attributes beyond edge kind/flags (`walkattr.bin`).
    #[cfg(test)]
    mod tests {
        use super::*;
        fn tg<'a>(kv: &[(&'a str, &'a str)]) -> Tags<'a> {
            Tags::collect(kv.iter().copied())
        }
        #[test]
        fn levels_and_platforms() {
            for (s, exp) in [
                ("-1", vec![-2]),
                ("0;1", vec![0, 2]),
                ("-1;0", vec![-2, 0]),
                ("0.5", vec![1]),
                ("1-3", vec![2, 4, 6]),
                ("-2--1", vec![-4, -2]),
                ("-1-1", vec![-2, 0, 2]),
                (" 0 ; -1 ", vec![0, -2]),
                ("EG", vec![]),
                ("999", vec![]),
            ] {
                assert_eq!(parse_levels(s), exp, "{s}");
            }
            let l = parse_level("0;-1");
            let p = plat_info(&tg(&[
                ("ref", "7;8"),
                ("local_ref", "7 / 8"),
                ("uic_ref", "8507000"),
                ("level", "-2"),
                ("train", "yes"),
                ("name", "Bern"),
            ]));
            let t = tg(&[("highway", "bus_stop")]);
            assert!(
                (l.first, l.last, l.min, l.max) == (0, -2, -2, 0)
                    && l.is_multi()
                    && parse_level("").is_none()
                    && !parse_level("2").is_multi()
            );
            assert_eq!(
                (p.refs, p.uic_ref, p.level, p.modes, p.name.as_str()),
                (vec!["7".into(), "8".into()], 8507000, -4, M_TRAIN, "Bern")
            );
            assert_eq!(
                (
                    split_refs("K1", ""),
                    split_refs("A, B", "C"),
                    node_platform_kind(&t),
                    mode_hints(&t),
                    node_platform_kind(&tg(&[("public_transport", "stop_position")]))
                ),
                (
                    vec!["K1".into()],
                    vec!["A".into(), "B".into(), "C".into()],
                    Some(PlatformKind::PlatformNode),
                    M_BUS,
                    Some(PlatformKind::StopPosition)
                )
            );
        }
        #[test]
        fn stop_positions_win_over_terminals() {
            for kv in [
                [("amenity", "ferry_terminal"), ("public_transport", "stop_position")],
                [("aerialway", "station"), ("railway", "halt")],
            ] {
                assert_eq!(node_platform_kind(&tg(&kv)), Some(PlatformKind::StopPosition));
            }
        }
        #[test]
        fn way_and_node_classification() {
            let cw = |kv: &[(&str, &str)]| classify_way(&tg(kv), false, false);
            let (sw, c1, c2, c3) = (
                cw(&[("highway", "footway"), ("footway", "sidewalk")]),
                cw(&[("highway", "footway"), ("footway", "crossing"), ("crossing", "traffic_signals")]),
                cw(&[("highway", "footway"), ("crossing", "zebra")]),
                cw(&[("highway", "footway"), ("indoor", "yes"), ("level", "-1"), ("tunnel", "yes")]),
            );
            assert!(
                sw.roles & R_WALK != 0
                    && sw.kind == EdgeKind::Sidewalk
                    && c1.kind == EdgeKind::Crossing
                    && c1.flags & EF_SIGNALS != 0
                    && c1.flags & EF_MARKED == 0
                    && c2.kind == EdgeKind::Crossing
                    && c2.flags & EF_MARKED != 0
                    && c3.kind == EdgeKind::Corridor
                    && c3.flags & EF_INDOOR != 0
                    && c3.flags & EF_TUNNEL != 0
                    && c3.level.first == -2
            );
            for kv in [
                &[("highway", "motorway")][..],
                &[("highway", "construction")],
                &[("highway", "footway"), ("foot", "no")],
                &[("highway", "service"), ("access", "private")],
                &[("highway", "bridleway")],
                &[("highway", "trunk")],
            ] {
                assert_eq!(cw(kv).roles & R_WALK, 0);
            }
            assert!(
                cw(&[("highway", "construction")]).roles == 0
                    && cw(&[("highway", "service"), ("access", "private")]).roles == 0
                    && cw(&[("highway", "service"), ("access", "private"), ("foot", "yes")]).roles & R_WALK != 0
                    && classify_way(&tg(&[("indoor", "room"), ("shop", "bakery")]), true, false).roles == 0
            );
            let (tr, se, te, pa) = (
                cw(&[("highway", "trunk"), ("sidewalk", "right")]),
                cw(&[("highway", "secondary")]),
                cw(&[("highway", "tertiary"), ("sidewalk", "both")]),
                cw(&[("highway", "path"), ("surface", "gravel")]),
            );
            assert!(
                tr.roles & R_WALK != 0
                    && tr.kind == EdgeKind::Road
                    && tr.flags & EF_HAS_SIDEWALK != 0
                    && se.kind == EdgeKind::RoadBusy
                    && se.roles & R_CARR_ROAD != 0
                    && te.kind == EdgeKind::Road
                    && te.flags & EF_HAS_SIDEWALK != 0
                    && pa.kind == EdgeKind::Path
                    && pa.flags & EF_ROUGH != 0
            );
            let (st, eb, er, ef) = (
                cw(&[
                    ("highway", "steps"),
                    ("step_count", "24"),
                    ("incline", "up"),
                    ("ramp", "yes"),
                    ("level", "-1;0"),
                ]),
                cw(&[("highway", "steps"), ("conveying", "backward"), ("incline", "down")]),
                cw(&[("highway", "steps"), ("conveying", "reversible")]),
                cw(&[("highway", "footway"), ("conveying", "forward")]),
            );
            assert!(
                st.kind == EdgeKind::Steps
                    && (st.step_count, st.incline) == (24, 1)
                    && st.flags & EF_RAMP != 0
                    && st.level.is_multi()
                    && eb.kind == EdgeKind::Escalator
                    && eb.flags & EF_ONEWAY_BA != 0
                    && eb.flags & EF_ONEWAY_AB == 0
                    && eb.incline == -1
                    && er.kind == EdgeKind::Escalator
                    && er.flags & (EF_ONEWAY_AB | EF_ONEWAY_BA) == 0
                    && ef.kind == EdgeKind::Escalator
                    && ef.flags & EF_ONEWAY_AB != 0
                    && cw(&[("highway", "steps"), ("incline", "-12%")]).incline == -1
            );
            let (pa, pl, pw) = (
                classify_way(&tg(&[("highway", "pedestrian"), ("area", "yes")]), true, false),
                classify_way(&tg(&[("railway", "platform"), ("ref", "7;8"), ("level", "0")]), true, false),
                cw(&[("public_transport", "platform"), ("highway", "footway")]),
            );
            let (lf, bu, ic) = (
                classify_way(&tg(&[("highway", "elevator"), ("indoor", "yes"), ("level", "-1;0;1")]), true, false),
                cw(&[("highway", "service"), ("access", "no"), ("bus", "yes")]),
                classify_way(&tg(&[("indoor", "corridor"), ("level", "1")]), true, false),
            );
            assert!(
                pa.roles & (R_AREA | R_WALK) == (R_AREA | R_WALK)
                    && pa.kind == EdgeKind::Pedestrian
                    && cw(&[("highway", "pedestrian"), ("area", "yes")]).roles & R_AREA == 0
                    && classify_way(&tg(&[("highway", "pedestrian"), ("type", "multipolygon")]), false, true).roles
                        & R_AREA
                        != 0
                    && pl.roles & (R_AREA | R_WALK | R_PLATFORM) == (R_AREA | R_WALK | R_PLATFORM)
                    && pl.kind == EdgeKind::Platform
                    && pw.kind == EdgeKind::Platform
                    && pw.roles & R_AREA == 0
                    && lf.roles & R_LIFT != 0
                    && lf.roles & R_WALK == 0
                    && cw(&[("railway", "tram")]).roles == R_CARR_TRAM
                    && bu.roles & R_CARR_ROAD != 0
                    && bu.roles & R_WALK == 0
                    && ic.roles == R_AREA
                    && ic.kind == EdgeKind::Corridor
            );
            for (kv, nf, extra) in [
                (&[("highway", "elevator"), ("wheelchair", "yes"), ("level", "0;-1")][..], NF_ELEVATOR, X_WC_YES),
                (&[("highway", "crossing"), ("crossing", "traffic_signals")], NF_CROSSING_SIGNALS, 0),
                (&[("highway", "crossing"), ("crossing", "zebra")], NF_CROSSING, X_MARKED),
                (&[("barrier", "stile")], NF_NO_WHEELCHAIR, 0),
                (&[("barrier", "bollard")], 0, 0),
                (&[("barrier", "gate"), ("access", "private")], 0, X_BLOCK),
                (&[("barrier", "gate")], 0, 0),
                (&[("barrier", "fence")], 0, X_BLOCK),
                (&[("barrier", "cycle_barrier"), ("maxwidth", "0.8")], NF_NO_WHEELCHAIR, 0),
                (&[("barrier", "cycle_barrier")], 0, 0),
                (&[("kerb", "raised")], NF_NO_WHEELCHAIR, 0),
                (&[("entrance", "main"), ("door", "hinged")], NF_ENTRANCE, 0),
            ] {
                assert_eq!(classify_node(&tg(kv)), NodeClass { nf, extra }, "{kv:?}");
            }
        }
    }
}

/// Three parallel passes over PBF files: relations → ways → nodes (first file wins on shared IDs).
pub mod read {
    use crate::tags::*;
    use anyhow::{Context, Result};
    use kante_core::{
        geo::{BBox, LatLon},
        walk::*,
    };
    use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::{
        path::Path,
        sync::atomic::{AtomicU64, Ordering},
    };
    pub(crate) fn for_each_block<T: Send, P: AsRef<Path>>(
        pbfs: &[P],
        f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send,
    ) -> Result<Vec<T>> {
        let mut out = Vec::new();
        for pbf in pbfs {
            let pbf = pbf.as_ref();
            let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
            let res: Result<Vec<Option<T>>> = reader
                .par_bridge()
                .map(|blob| -> Result<Option<T>> {
                    match blob.with_context(|| format!("read {}", pbf.display()))?.decode()? {
                        BlobDecode::OsmData(block) => Ok(f(&block)),
                        _ => Ok(None),
                    }
                })
                .collect();
            out.extend(res?.into_iter().flatten());
        }
        Ok(out)
    }
    pub(crate) fn for_each_node<'a>(
        block: &'a PrimitiveBlock,
        mut f: impl FnMut(i64, i32, i32, &mut dyn Iterator<Item = (&'a str, &'a str)>),
    ) {
        for g in block.groups() {
            for n in g.dense_nodes() {
                f(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
            }
            for n in g.nodes() {
                f(n.id(), n.decimicro_lat(), n.decimicro_lon(), &mut n.tags());
            }
        }
    }
    pub(crate) fn mtype(t: &RelMemberType) -> u8 {
        match t {
            RelMemberType::Node => 0,
            RelMemberType::Way => 1,
            RelMemberType::Relation => 2,
        }
    }
    pub struct RelRec {
        pub id: i64,
        pub class: WayClass,
        pub name: String,
        pub plat: Option<PlatInfo>,
        pub outers: Vec<i64>,
        pub inners: Vec<i64>,
    }
    pub struct StopArea {
        pub members: Vec<(u8, i64)>,
        pub modes: u8,
        pub uic_ref: u32,
        pub name: String,
    }
    #[derive(Default)]
    pub struct Relations {
        pub areas: Vec<RelRec>,
        pub stop_areas: Vec<StopArea>,
        pub route_modes: FxHashMap<(u8, i64), u8>,
        pub member_of: FxHashMap<i64, u32>,
        pub n_relations: u64,
    }
    pub fn read_relations<P: AsRef<Path>>(pbfs: &[P]) -> Result<Relations> {
        let chunks = for_each_block(pbfs, |block| {
            let (mut areas, mut stop_areas, mut rms, mut n) = (Vec::new(), Vec::new(), Vec::new(), 0u64);
            for r in block.groups().flat_map(|g| g.relations()) {
                n += 1;
                let t = Tags::collect(r.tags());
                match t.type_ {
                    "multipolygon" => {
                        let c = classify_way(&t, false, true);
                        if c.roles & R_AREA == 0 {
                            continue;
                        }
                        let (mut outers, mut inners) = (Vec::new(), Vec::new());
                        for m in r.members().filter(|m| m.member_type == RelMemberType::Way) {
                            if m.role().unwrap_or("") == "inner" {
                                inners.push(m.member_id);
                            } else {
                                outers.push(m.member_id);
                            }
                        }
                        if !outers.is_empty() && outers.len() + inners.len() <= 4000 {
                            areas.push(RelRec {
                                id: r.id(),
                                class: c,
                                name: t.name.to_string(),
                                plat: (c.roles & R_PLATFORM != 0).then(|| plat_info(&t)),
                                outers,
                                inners,
                            });
                        }
                    }
                    "public_transport" if t.public_transport == "stop_area" => {
                        let members = r.members().take(2000).map(|m| (mtype(&m.member_type), m.member_id)).collect();
                        stop_areas.push((
                            r.id(),
                            StopArea {
                                members,
                                modes: mode_hints(&t),
                                uic_ref: t.uic_ref.trim().parse().unwrap_or(0),
                                name: t.name.to_string(),
                            },
                        ));
                    }
                    "route" => {
                        let m = route_modes(t.route);
                        if m != 0 {
                            rms.extend(r.members().filter(|mem| matches!(mem.role(), Ok(r) if r.starts_with("platform") || r.starts_with("stop")))
                                .map(|mem| ((mtype(&mem.member_type), mem.member_id), m)));
                        }
                    }
                    _ => {}
                }
            }
            (n > 0).then_some((areas, stop_areas, rms, n))
        })?;
        let (mut out, mut stop_areas) = (Relations::default(), Vec::new());
        for (areas, sas, rms, n) in chunks {
            out.n_relations += n;
            out.areas.extend(areas);
            stop_areas.extend(sas);
            for (k, m) in rms {
                *out.route_modes.entry(k).or_insert(0) |= m;
            }
        }
        crate::sort_dedup_by(&mut out.areas, |r| r.id);
        crate::sort_dedup_by(&mut stop_areas, |r| r.0);
        out.stop_areas = stop_areas.into_iter().map(|r| r.1).collect();
        for (i, r) in out.areas.iter().enumerate() {
            for &w in r.outers.iter().chain(&r.inners) {
                out.member_of.entry(w).or_insert(i as u32);
            }
        }
        Ok(out)
    }
    pub const NO_IDX: u32 = u32::MAX;
    #[derive(Clone, Debug)]
    pub struct WayRec {
        pub id: i64,
        pub class: WayClass,
        pub name: u32,
        pub refs_off: u32,
        pub refs_len: u32,
        pub plat: u32,
        pub rel: u32,
        pub lift: u32,
        pub closed: bool,
    }
    #[derive(Default)]
    pub struct Ways {
        pub recs: Vec<WayRec>,
        pub refs: Vec<u32>,
        pub names: Vec<String>,
        pub plats: Vec<PlatInfo>,
        pub lift_levels: Vec<Vec<Level2>>,
        pub node_ids: Vec<i64>,
        pub n_ways: u64,
    }
    impl Ways {
        #[inline]
        pub fn refs_of(&self, w: &WayRec) -> &[u32] {
            &self.refs[w.refs_off as usize..(w.refs_off + w.refs_len) as usize]
        }
    }
    struct WayChunk {
        first_id: i64,
        recs: Vec<WayRec>,
        refs: Vec<i64>,
        names: Vec<String>,
        plats: Vec<PlatInfo>,
        lift_levels: Vec<Vec<Level2>>,
        n: u64,
    }
    pub fn read_ways<P: AsRef<Path>>(pbfs: &[P], rels: &Relations) -> Result<Ways> {
        let read = |block: &PrimitiveBlock| {
            let mut ch = WayChunk {
                first_id: i64::MAX,
                recs: Vec::new(),
                refs: Vec::new(),
                names: vec![String::new()],
                plats: Vec::new(),
                lift_levels: Vec::new(),
                n: 0,
            };
            for w in block.groups().flat_map(|g| g.ways()) {
                (ch.n, ch.first_id) = (ch.n + 1, ch.first_id.min(w.id()));
                let (member, t) = (rels.member_of.get(&w.id()).copied(), Tags::collect(w.tags()));
                if member.is_none()
                    && t.highway.is_empty()
                    && t.railway.is_empty()
                    && t.public_transport.is_empty()
                    && t.indoor.is_empty()
                    && t.building_part.is_empty()
                    && t.room.is_empty()
                {
                    continue;
                }
                let raw = w.raw_refs();
                if !(2..=20_000).contains(&raw.len()) {
                    continue;
                }
                let (refs_off, mut id, mut prev) = (ch.refs.len() as u32, 0i64, i64::MIN);
                for &d in raw {
                    id += d;
                    if id != prev {
                        ch.refs.push(id);
                    }
                    prev = id;
                }
                let n = ch.refs.len() as u32 - refs_off;
                let closed = n >= 4 && ch.refs[refs_off as usize] == *ch.refs.last().unwrap();
                let (mut class, mut name, mut rel) = (classify_way(&t, closed, false), t.name, NO_IDX);
                if let Some(ri) = member {
                    (rel, class.roles) = (ri, class.roles | R_MEMBER);
                    if class.roles & R_WALK == 0 && rels.areas[ri as usize].class.roles & R_WALK != 0 {
                        let rc = &rels.areas[ri as usize].class;
                        class = WayClass {
                            roles: (class.roles & !R_AREA) | R_WALK | R_INHERITED,
                            incline: 0,
                            step_count: 0,
                            ..*rc
                        };
                        name = &rels.areas[ri as usize].name;
                    }
                }
                if class.roles == 0 || n < 2 {
                    ch.refs.truncate(refs_off as usize);
                    continue;
                }
                let name_idx = if name.is_empty() || name.len() > 200 {
                    0
                } else {
                    crate::push_idx(&mut ch.names, name.to_string())
                };
                let plat = if class.roles & (R_PLATFORM | R_PLATFORM_EDGE) != 0 {
                    crate::push_idx(&mut ch.plats, plat_info(&t))
                } else {
                    NO_IDX
                };
                let lift = if class.roles & R_LIFT != 0 {
                    crate::push_idx(&mut ch.lift_levels, parse_levels(t.level))
                } else {
                    NO_IDX
                };
                ch.recs.push(WayRec {
                    id: w.id(),
                    class,
                    name: name_idx,
                    refs_off,
                    refs_len: n,
                    plat,
                    rel,
                    lift,
                    closed,
                });
            }
            (ch.n > 0).then_some(ch)
        };
        let mut chunks = Vec::new();
        for pbf in pbfs {
            let mut c = for_each_block(std::slice::from_ref(pbf), read)?;
            c.sort_by_key(|c| c.first_id);
            chunks.extend(c);
        }
        let (mut out, mut name_ix) =
            (Ways { names: vec![String::new()], ..Default::default() }, FxHashMap::<String, u32>::default());
        let total_refs: usize = chunks.iter().map(|c| c.refs.len()).sum();
        anyhow::ensure!(total_refs < u32::MAX as usize, "too many way nodes");
        let mut refs64 = Vec::with_capacity(total_refs);
        for ch in chunks {
            out.n_ways += ch.n;
            let (ro, po, lo) = (refs64.len() as u32, out.plats.len() as u32, out.lift_levels.len() as u32);
            refs64.extend_from_slice(&ch.refs);
            let name_map: Vec<u32> = ch
                .names
                .into_iter()
                .enumerate()
                .map(|(i, s)| {
                    if i == 0 {
                        0
                    } else {
                        *name_ix.entry(s.clone()).or_insert_with(|| crate::push_idx(&mut out.names, s))
                    }
                })
                .collect();
            out.plats.extend(ch.plats);
            out.lift_levels.extend(ch.lift_levels);
            for mut r in ch.recs {
                (r.refs_off, r.name) = (r.refs_off + ro, name_map[r.name as usize]);
                if r.plat != NO_IDX {
                    r.plat += po;
                }
                if r.lift != NO_IDX {
                    r.lift += lo;
                }
                out.recs.push(r);
            }
        }
        crate::sort_dedup_by(&mut out.recs, |r| r.id);
        let mut ids = refs64.clone();
        crate::par_dedup(&mut ids);
        ids.shrink_to_fit();
        anyhow::ensure!(ids.len() < u32::MAX as usize - 1, "too many nodes");
        out.refs = refs64.par_iter().map(|id| ids.binary_search(id).unwrap() as u32).collect();
        out.node_ids = ids;
        Ok(out)
    }
    #[derive(Clone, Debug)]
    pub struct NodeTag {
        pub idx: u32,
        pub class: NodeClass,
        pub levels: Vec<Level2>,
    }
    pub struct StopNode {
        pub id: i64,
        pub pos: LatLon,
        pub kind: PlatformKind,
        pub info: PlatInfo,
    }
    pub struct Nodes {
        pub coords: Vec<LatLon>,
        pub tags: Vec<NodeTag>,
        pub stops: Vec<StopNode>,
        pub n_nodes: u64,
    }
    pub(crate) const UNSET: u64 = u64::MAX;
    #[inline]
    pub(crate) fn pack_coord(lat: i32, lon: i32) -> u64 {
        ((lat as u32 as u64) << 32) | lon as u32 as u64
    }
    #[inline]
    pub(crate) fn unpack_coord(v: u64) -> LatLon {
        if v == UNSET {
            LatLon::NONE
        } else {
            LatLon { lat: (v >> 32) as u32 as i32, lon: v as u32 as i32 }
        }
    }
    struct Lookup<'a> {
        ids: &'a [i64],
        cur: usize,
        last: i64,
    }
    impl Lookup<'_> {
        #[inline]
        fn find(&mut self, id: i64) -> Option<usize> {
            if self.cur == usize::MAX || id < self.last {
                self.cur = self.ids.partition_point(|&x| x < id);
            } else {
                let mut steps = 0;
                while self.cur < self.ids.len() && self.ids[self.cur] < id {
                    (self.cur, steps) = (self.cur + 1, steps + 1);
                    if steps > 32 {
                        self.cur += self.ids[self.cur..].partition_point(|&x| x < id);
                        break;
                    }
                }
            }
            self.last = id;
            (self.cur < self.ids.len() && self.ids[self.cur] == id).then_some(self.cur)
        }
    }
    pub fn read_nodes<P: AsRef<Path>>(pbfs: &[P], node_ids: &[i64], bbox: Option<&BBox>) -> Result<Nodes> {
        let coords: Vec<AtomicU64> = (0..node_ids.len()).into_par_iter().map(|_| AtomicU64::new(UNSET)).collect();
        let chunks = for_each_block(pbfs, |block| {
            let ((mut tags, mut stops, mut n), mut lk) =
                ((Vec::new(), Vec::new(), 0u64), Lookup { ids: node_ids, cur: usize::MAX, last: i64::MIN });
            for_each_node(block, |id, lat, lon, it| {
                n += 1;
                let found = lk.find(id).filter(|&i| {
                    coords[i]
                        .compare_exchange(UNSET, pack_coord(lat, lon), Ordering::Relaxed, Ordering::Relaxed)
                        .is_ok()
                });
                let Some(first) = it.next() else { return };
                let t = Tags::collect(std::iter::once(first).chain(it));
                if let Some(kind) = node_platform_kind(&t) {
                    let pos = LatLon { lat, lon };
                    if bbox.is_none_or(|b| b.contains(&pos)) {
                        stops.push(StopNode { id, pos, kind, info: plat_info(&t) });
                    }
                }
                if let Some(i) = found {
                    let class = classify_node(&t);
                    if class != NodeClass::default() {
                        let levels = if class.nf & NF_ELEVATOR != 0 { parse_levels(t.level) } else { Vec::new() };
                        tags.push(NodeTag { idx: i as u32, class, levels });
                    }
                }
            });
            (n > 0).then_some((tags, stops, n))
        })?;
        let (mut tags, mut stops, mut n_nodes) = (Vec::new(), Vec::new(), 0u64);
        for (ts, ss, n) in chunks {
            n_nodes += n;
            tags.extend(ts);
            stops.extend(ss);
        }
        crate::sort_dedup_by(&mut tags, |t| t.idx);
        crate::sort_dedup_by(&mut stops, |s| s.id);
        Ok(Nodes {
            coords: coords.into_par_iter().map(|a| unpack_coord(a.into_inner())).collect(),
            tags,
            stops,
            n_nodes,
        })
    }
}
