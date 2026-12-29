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
pub use build::{area, buildings, BuildStats};
use kante_core::{
    geo::BBox,
    walk::{OsmExtract, WalkGraph},
};
use std::{path::PathBuf, time::Instant};
pub use tags::attrs;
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
pub(crate) fn bbox_of<'a>(pts: impl IntoIterator<Item = &'a kante_core::geo::LatLon>) -> BBox {
    let mut bb = BBox::empty();
    for p in pts {
        bb.extend(p);
    }
    bb
}
pub struct OsmOptions {
    pub pbfs: Vec<PathBuf>,
    pub bbox: Option<BBox>,
}
pub fn import(opts: &OsmOptions) -> Result<(WalkGraph, OsmExtract)> {
    let (g, x, _) = import_with_stats(opts)?;
    Ok((g, x))
}
pub fn import_with_stats(opts: &OsmOptions) -> Result<(WalkGraph, OsmExtract, BuildStats)> {
    import_full(opts, None)
}
fn timed<T>(phase: &str, f: impl FnOnce() -> Result<T>) -> Result<(T, f32)> {
    let t = Instant::now();
    let v = f()?;
    rss(phase);
    Ok((v, t.elapsed().as_secs_f32()))
}
pub fn import_full(
    opts: &OsmOptions,
    buildings: Option<&buildings::BuildingsRaw>,
) -> Result<(WalkGraph, OsmExtract, BuildStats)> {
    let (obstacles, mut stats) = (buildings.map(build::Obstacles::new), BuildStats::default());
    let (rels, s) = timed("relations", || read::read_relations(&opts.pbfs))?;
    (stats.relations_read, stats.secs_relations) = (rels.n_relations, s);
    let (mut ways, s) = timed("ways", || read::read_ways(&opts.pbfs, &rels))?;
    (stats.ways_read, stats.secs_ways) = (ways.n_ways, s);
    let (nodes, s) = timed("nodes", || read::read_nodes(&opts.pbfs, &ways.node_ids, opts.bbox.as_ref()))?;
    (stats.nodes_read, stats.secs_nodes, ways.node_ids) = (nodes.n_nodes, s, Vec::new());
    let (mut built, s) =
        timed("build", || build::build_owned(rels, ways, nodes, opts.bbox.as_ref(), obstacles.as_ref(), stats))?;
    built.stats.secs_build = s;
    Ok((built.graph, built.extract, built.stats))
}
fn rss(phase: &str) {
    if std::env::var_os("KANTE_OSM_DEBUG").is_some() {
        if let Ok(s) = std::fs::read_to_string("/proc/self/status") {
            let get = |k: &str| {
                s.lines()
                    .find(|l| l.starts_with(k))
                    .and_then(|l| l.split_whitespace().nth(1)?.parse::<u64>().ok())
                    .unwrap_or(0)
                    / 1024
            };
            eprintln!("after {phase}: RSS {} MB, peak {} MB", get("VmRSS:"), get("VmHWM:"));
        }
    }
}

/// Interpretation of OSM tags (ways, nodes, levels, platforms) and extra route-choice attributes (`pub mod attrs`, `walkattr.bin`).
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
        if set(t.door) || t.indoor == "door" {
            c.nf |= NF_DOOR;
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
    pub mod attrs {
        use crate::{
            area::assemble_i64_rings,
            read::{for_each_block, load_coords},
        };
        use anyhow::Result;
        use kante_core::{
            geo::{in_rings_deg, polyline, BBox, CellGrid, LatLon},
            walk::*,
        };
        use rayon::prelude::*;
        use rustc_hash::FxHashMap;
        use std::{
            path::Path,
            sync::atomic::{AtomicBool, Ordering},
        };
        const CYCLEWAY: u8 = 1 << 7;
        fn get<'a>(tags: &[(&str, &'a str)], k: &str) -> &'a str {
            tags.iter().find(|t| t.0 == k).map_or("", |t| t.1)
        }
        pub fn way_attrs(tags: &[(&str, &str)]) -> (u8, Option<String>) {
            let (bits, hours, _) = way_attrs_full(tags);
            (bits, hours)
        }
        fn way_attrs_full(tags: &[(&str, &str)]) -> (u8, Option<String>, bool) {
            let hw = get(tags, "highway");
            let mut bits = match hw {
                "residential" | "unclassified" | "living_street" | "road" => RC_MINOR,
                "service" => RC_SERVICE,
                "tertiary" | "tertiary_link" => RC_TERTIARY,
                "secondary" | "secondary_link" => RC_SECONDARY,
                "primary" | "primary_link" => RC_PRIMARY,
                "trunk" | "trunk_link" => RC_TRUNK,
                _ => RC_NONE,
            };
            let (foot, side) = (
                get(tags, "foot"),
                ["sidewalk", "sidewalk:both", "sidewalk:left", "sidewalk:right"].map(|k| get(tags, k)),
            );
            let (foot_yes, on_road) =
                (super::yes(foot), matches!(side[0], "both" | "left" | "right" | "yes") || side[1..].contains(&"yes"));
            if (bits != RC_NONE && side.contains(&"separate") && !on_road) || foot == "use_sidepath" {
                bits |= EA_SIDEWALK_SEPARATE;
            }
            if hw == "service"
                && (matches!(get(tags, "service"), "parking_aisle" | "driveway" | "drive-through")
                    || (!foot_yes
                        && matches!(
                            get(tags, "access"),
                            "destination"
                                | "customers"
                                | "delivery"
                                | "permit"
                                | "agricultural"
                                | "forestry"
                                | "residents"
                        )))
            {
                bits |= EA_CAR_ONLY;
            }
            let (oh, fc, ac) =
                (get(tags, "opening_hours"), get(tags, "foot:conditional"), get(tags, "access:conditional"));
            let hours = if !oh.is_empty() {
                Some(format!("oh:{oh}"))
            } else if !fc.is_empty() {
                Some(format!("no:{fc}"))
            } else if !ac.is_empty() && !foot_yes {
                Some(format!("no:{ac}"))
            } else {
                None
            }
            .filter(|h| {
                let s: String = h.split_whitespace().collect();
                !s.starts_with("no:") || s.contains("no@") || s.contains("private@")
            });
            (bits, hours, hw == "cycleway")
        }
        pub fn way_kerb(tags: &[(&str, &str)]) -> u8 {
            let mut side = match get(tags, "sidewalk") {
                "both" | "yes" => [Some("yes"); 2],
                "separate" => [Some("separate"); 2],
                "left" => [Some("yes"), Some("no")],
                "right" => [Some("no"), Some("yes")],
                "no" | "none" => [Some("no"); 2],
                _ => [None; 2],
            };
            let norm = |v: &str| match v {
                "yes" => Some("yes"),
                "separate" => Some("separate"),
                "no" | "none" => Some("no"),
                _ => None,
            };
            if let Some(v) = norm(get(tags, "sidewalk:both")) {
                side = [Some(v); 2];
            }
            for (i, k) in ["sidewalk:left", "sidewalk:right"].into_iter().enumerate() {
                if let Some(v) = norm(get(tags, k)) {
                    side[i] = Some(v);
                }
            }
            let on_road = side.map(|s| s == Some("yes"));
            let sides = if on_road.contains(&true) { on_road } else { side.map(|s| s == Some("separate")) };
            let width = get(tags, "width")
                .trim()
                .trim_end_matches('m')
                .trim()
                .replace(',', ".")
                .parse::<f32>()
                .ok()
                .filter(|w| (2.0..=15.0).contains(w))
                .or_else(|| {
                    get(tags, "lanes")
                        .trim()
                        .parse::<u8>()
                        .ok()
                        .filter(|l| (1..=4).contains(l))
                        .map(|l| l as f32 * 3.25)
                });
            let mut k = width.map_or(0, |w| w.round().clamp(1.0, 15.0) as u8) << KB_WIDTH_SHIFT;
            if side.iter().any(Option::is_some) {
                k |= KB_TAGGED | if sides[0] { KB_LEFT } else { 0 } | if sides[1] { KB_RIGHT } else { 0 };
            }
            let hw = get(tags, "highway");
            let major = matches!(
                hw,
                "tertiary"
                    | "secondary"
                    | "primary"
                    | "trunk"
                    | "tertiary_link"
                    | "secondary_link"
                    | "primary_link"
                    | "trunk_link"
            );
            if matches!(get(tags, "junction"), "roundabout" | "circular")
                || (major && matches!(get(tags, "oneway"), "yes" | "-1" | "true" | "1"))
                || hw == "living_street"
            {
                k |= KB_NO_GUESS;
            }
            k
        }
        #[derive(Clone, Copy, PartialEq, Eq, Debug)]
        pub enum AreaKind {
            Park,
            Indoor,
        }
        pub fn area_kind(tags: &[(&str, &str)]) -> Option<(AreaKind, Option<String>)> {
            if !get(tags, "highway").is_empty() {
                return None;
            }
            let oh = get(tags, "opening_hours");
            let hours = (!oh.is_empty()).then(|| format!("oh:{oh}"));
            if matches!(get(tags, "leisure"), "park" | "garden") {
                Some((AreaKind::Park, hours))
            } else if (get(tags, "shop") == "mall" || matches!(get(tags, "indoor"), "area" | "yes" | "corridor"))
                && hours.is_some()
            {
                Some((AreaKind::Indoor, hours))
            } else {
                None
            }
        }
        fn closes(kind: AreaKind, e: &WalkEdge) -> bool {
            match kind {
                AreaKind::Park => {
                    matches!(e.kind, EdgeKind::Footway | EdgeKind::Path | EdgeKind::Pedestrian | EdgeKind::Steps)
                        && e.flags & EF_INDOOR == 0
                }
                AreaKind::Indoor => e.flags & EF_INDOOR != 0 || e.kind == EdgeKind::Corridor,
            }
        }
        #[derive(Clone, Debug, Default)]
        pub struct AttrStats {
            pub separate_edges: usize,
            pub separate_m: f64,
            pub car_only_edges: usize,
            pub favoured_edges: usize,
            pub hours_edges: usize,
            pub hours_by_area: usize,
            pub hours: usize,
            pub hours_readable: usize,
            pub areas: usize,
            pub crossing_no_nodes: usize,
            pub kerb_tagged_edges: usize,
            pub kerb_sided_edges: usize,
        }
        struct Area {
            kind: AreaKind,
            hours: u32,
            rings: Vec<Vec<LatLon>>,
            bbox: (i32, i32, i32, i32),
        }
        type AreaPiece = (i64, i64, bool, Vec<i64>, Option<(AreaKind, Option<String>)>);
        pub fn import_attrs<P: AsRef<Path>>(
            pbfs: &[P],
            g: &WalkGraph,
            bbox: Option<&BBox>,
        ) -> Result<(WalkAttrs, AttrStats)> {
            let mut st = AttrStats::default();
            let rel_chunks = for_each_block(pbfs, |block| {
                let out: Vec<_> = block
                    .groups()
                    .flat_map(|grp| grp.relations())
                    .filter_map(|r| {
                        let tags: Vec<_> = r.tags().collect();
                        let (kind, hours) =
                            tags.contains(&("type", "multipolygon")).then(|| area_kind(&tags)).flatten()?;
                        let ms: Vec<_> = r
                            .members()
                            .filter(|m| m.member_type == osmpbf::RelMemberType::Way)
                            .map(|m| (m.member_id, m.role().unwrap_or("") == "inner"))
                            .collect();
                        (!ms.is_empty()).then_some((r.id(), kind, hours, ms))
                    })
                    .collect();
                (!out.is_empty()).then_some(out)
            })?;
            let (mut member_of, mut rel_info) = (
                FxHashMap::<i64, Vec<(i64, bool)>>::default(),
                FxHashMap::<i64, (AreaKind, Option<String>)>::default(),
            );
            for (r, kind, hours, ms) in rel_chunks.into_iter().flatten() {
                if let std::collections::hash_map::Entry::Vacant(e) = rel_info.entry(r) {
                    e.insert((kind, hours));
                    for (w, inner) in ms {
                        member_of.entry(w).or_default().push((r, inner));
                    }
                }
            }
            for v in member_of.values_mut() {
                crate::sort_dedup(v);
            }
            let ways_owned: Vec<i64>;
            let ways_in_graph: &[i64] = if g.way_ids.len() > 1 {
                &g.way_ids[1..]
            } else {
                let mut v: Vec<i64> = (0..g.edges.len() as u32).map(|e| g.osm_way(e)).filter(|&w| w != 0).collect();
                crate::par_dedup(&mut v);
                ways_owned = v;
                &ways_owned
            };
            let seen_walk: Vec<AtomicBool> = (0..ways_in_graph.len()).map(|_| AtomicBool::new(false)).collect();
            struct WayOut {
                attrs: Vec<(i64, u8, Option<String>)>,
                kerb: Vec<(i64, u8)>,
                pieces: Vec<AreaPiece>,
            }
            let way_chunks = for_each_block(pbfs, |block| {
                let mut out = WayOut { attrs: Vec::new(), kerb: Vec::new(), pieces: Vec::new() };
                for w in block.groups().flat_map(|grp| grp.ways()) {
                    let rels = member_of.get(&w.id());
                    let walk = ways_in_graph
                        .binary_search(&w.id())
                        .ok()
                        .is_some_and(|i| !seen_walk[i].swap(true, Ordering::Relaxed));
                    if !walk
                        && rels.is_none()
                        && !w
                            .tags()
                            .any(|(k, v)| k == "opening_hours" || (k == "leisure" && matches!(v, "park" | "garden")))
                    {
                        continue;
                    }
                    let tags: Vec<_> = w.tags().collect();
                    if walk {
                        let (bits, hours, cw) = way_attrs_full(&tags);
                        if bits != 0 || hours.is_some() || cw {
                            out.attrs.push((w.id(), bits | if cw { CYCLEWAY } else { 0 }, hours));
                        }
                        if bits & EA_ROAD != RC_NONE {
                            let k = way_kerb(&tags);
                            if k != 0 {
                                out.kerb.push((w.id(), k));
                            }
                        }
                    }
                    if let Some(a) = area_kind(&tags) {
                        let refs: Vec<i64> = w.refs().collect();
                        if refs.len() >= 4 && refs.first() == refs.last() {
                            out.pieces.push((w.id(), 0, false, refs, Some(a)));
                        }
                    }
                    for &(rel, inner) in rels.map(Vec::as_slice).unwrap_or(&[]) {
                        out.pieces.push((w.id(), rel, inner, w.refs().collect(), None));
                    }
                }
                (!out.attrs.is_empty() || !out.kerb.is_empty() || !out.pieces.is_empty()).then_some(out)
            })?;
            let (mut hours_ix, mut hours) = (FxHashMap::default(), Vec::<String>::new());
            let mut intern = |h: String| *hours_ix.entry(h.clone()).or_insert_with(|| crate::push_idx(&mut hours, h));
            let (mut way_bits, mut way_kerb_bits, mut pieces) =
                (FxHashMap::default(), FxHashMap::default(), Vec::new());
            for ch in way_chunks {
                for (w, bits, h) in ch.attrs {
                    way_bits.entry(w).or_insert_with(|| (bits, h.map(&mut intern).unwrap_or(u32::MAX)));
                }
                for (w, k) in ch.kerb {
                    way_kerb_bits.entry(w).or_insert(k);
                }
                pieces.extend(ch.pieces);
            }
            drop(seen_walk);
            crate::sort_dedup_by(&mut pieces, |p| (p.1, p.0, p.2));
            let mut ids: Vec<i64> = pieces.iter().flat_map(|p| p.3.iter().copied()).collect();
            crate::par_dedup(&mut ids);
            let (coords, mut no_cross) =
                load_coords(pbfs, &ids, |_, lat, lon, mut tags, out: &mut Vec<(i32, i32)>| {
                    if Iterator::any(&mut tags, |t| t == ("crossing", "no")) {
                        out.push((lat, lon));
                    }
                })?;
            let pos = |id: i64| ids.binary_search(&id).map_or(LatLon::NONE, |i| coords[i]);
            let (mut areas, mut by_rel) = (Vec::new(), FxHashMap::<i64, Vec<(bool, Vec<i64>)>>::default());
            let mut push_area = |kind: AreaKind, h: Option<String>, rings: Vec<Vec<LatLon>>, areas: &mut Vec<Area>| {
                let rings: Vec<_> =
                    rings.into_iter().filter(|r| r.len() >= 3 && r.iter().all(|p| !p.is_none())).collect();
                if rings.is_empty() || bbox.is_some_and(|b| !rings.iter().flatten().any(|p| b.contains(p))) {
                    return;
                }
                let bb = crate::bbox_of(rings.iter().flatten());
                areas.push(Area {
                    kind,
                    hours: h.map_or(u32::MAX, &mut intern),
                    rings,
                    bbox: (bb.min.lat, bb.min.lon, bb.max.lat, bb.max.lon),
                });
            };
            for (_, rel, inner, refs, area) in pieces {
                if rel == 0 {
                    if let Some((kind, h)) = area {
                        push_area(kind, h, vec![refs[..refs.len() - 1].iter().map(|&i| pos(i)).collect()], &mut areas);
                    }
                } else {
                    by_rel.entry(rel).or_default().push((inner, refs));
                }
            }
            let mut rels: Vec<i64> = by_rel.keys().copied().collect();
            rels.sort_unstable();
            for rel in rels {
                let Some((kind, h)) = rel_info.get(&rel).cloned() else { continue };
                let rings = [false, true]
                    .into_iter()
                    .flat_map(|inner| {
                        let ps: Vec<&[i64]> =
                            by_rel[&rel].iter().filter(|p| p.0 == inner).map(|p| p.1.as_slice()).collect();
                        assemble_i64_rings(&ps).into_iter().map(|r| r.into_iter().map(&pos).collect())
                    })
                    .collect();
                push_area(kind, h, rings, &mut areas);
            }
            st.areas = areas.len();
            let mut grid = CellGrid::new(100_000.0);
            for (i, a) in areas.iter().enumerate() {
                grid.insert_box(a.bbox.1 as f64, a.bbox.0 as f64, a.bbox.3 as f64, a.bbox.2 as f64, i as u32);
            }
            let per: Vec<(u8, u32, bool)> = g
                .edges
                .par_iter()
                .enumerate()
                .map(|(i, e)| {
                    let osm_w = g.osm_way(i as u32);
                    let (mut bits, mut h) = if e.flags & EF_AREA != 0 {
                        (0, way_bits.get(&osm_w).map_or(u32::MAX, |x| x.1))
                    } else {
                        way_bits.get(&osm_w).copied().unwrap_or((0, u32::MAX))
                    };
                    let cycleway = bits & CYCLEWAY != 0;
                    bits &= !CYCLEWAY;
                    if !matches!(e.kind, EdgeKind::Road | EdgeKind::RoadBusy) {
                        bits &= !(EA_ROAD | EA_SIDEWALK_SEPARATE | EA_CAR_ONLY);
                    }
                    if (e.kind == EdgeKind::Footway && !cycleway) || e.kind == EdgeKind::Pedestrian {
                        bits |= EA_FAVOURED;
                    }
                    let geom = g.edge_geom(i as u32);
                    let cum = polyline::cum_m(geom);
                    let pts = [0.25, 0.5, 0.75].map(|f| polyline::point_at(geom, &cum, f * cum[cum.len() - 1]));
                    let mut by_area = false;
                    for &ai in grid.cell(grid.cell_of(pts[1].lon as f64, pts[1].lat as f64)) {
                        let a = &areas[ai as usize];
                        if closes(a.kind, e)
                            && pts.iter().all(|p| {
                                p.lat >= a.bbox.0
                                    && p.lat <= a.bbox.2
                                    && p.lon >= a.bbox.1
                                    && p.lon <= a.bbox.3
                                    && in_rings_deg(*p, &a.rings)
                            })
                        {
                            if a.kind == AreaKind::Park
                                && matches!(e.kind, EdgeKind::Footway | EdgeKind::Path | EdgeKind::Pedestrian)
                            {
                                bits |= EA_FAVOURED;
                            }
                            if h == u32::MAX && a.hours != u32::MAX {
                                (h, by_area) = (a.hours, true);
                            }
                        }
                    }
                    if h != u32::MAX {
                        bits |= EA_HOURS;
                    }
                    (bits, h, by_area)
                })
                .collect();
            let kerb: Vec<u8> = g
                .edges
                .iter()
                .enumerate()
                .map(|(i, e)| {
                    let road = matches!(e.kind, EdgeKind::Road | EdgeKind::RoadBusy)
                        && e.flags & (EF_AREA | EF_INDOOR) == 0
                        && per[i].0 & EA_ROAD != RC_NONE;
                    if road {
                        way_kerb_bits.get(&g.osm_way(i as u32)).copied().unwrap_or(0)
                    } else {
                        0
                    }
                })
                .collect();
            (st.kerb_sided_edges, st.kerb_tagged_edges) = (
                kerb.iter().filter(|&&k| (k & KB_LEFT != 0) != (k & KB_RIGHT != 0)).count(),
                kerb.iter().filter(|&&k| k & KB_TAGGED != 0).count(),
            );
            let mut h_order: Vec<u32> = (0..hours.len() as u32).collect();
            h_order.sort_unstable_by(|&a, &b| hours[a as usize].cmp(&hours[b as usize]));
            let mut h_remap = vec![0u32; hours.len()];
            for (new_i, &old_i) in h_order.iter().enumerate() {
                h_remap[old_i as usize] = new_i as u32;
            }
            let hours: kante_core::flat::Strs = h_order.into_iter().map(|i| hours[i as usize].as_str()).collect();
            let (mut edge_hours, mut edge_bits) = (Vec::new(), Vec::with_capacity(per.len()));
            for (i, &(bits, h, by_area)) in per.iter().enumerate() {
                edge_bits.push(bits);
                if h != u32::MAX {
                    edge_hours.push([i as u32, h_remap[h as usize]]);
                    (st.hours_edges, st.hours_by_area) = (st.hours_edges + 1, st.hours_by_area + by_area as usize);
                }
                if bits & EA_SIDEWALK_SEPARATE != 0 {
                    (st.separate_edges, st.separate_m) =
                        (st.separate_edges + 1, st.separate_m + g.edge_len_m(i as u32) as f64);
                }
                (st.car_only_edges, st.favoured_edges) = (
                    st.car_only_edges + (bits & EA_CAR_ONLY != 0) as usize,
                    st.favoured_edges + (bits & EA_FAVOURED != 0) as usize,
                );
            }
            let mut attrs = WalkAttrs {
                graph: graph_fingerprint(g),
                edge: edge_bits.into(),
                node: vec![0; g.nodes.len()].into(),
                hours,
                edge_hours: edge_hours.into(),
                kerb: kerb.into(),
            };
            crate::sort_dedup(&mut no_cross);
            for (n, _) in g.nodes.iter().enumerate().filter(|(_, p)| no_cross.binary_search(&(p.lat, p.lon)).is_ok()) {
                (attrs.node[n], st.crossing_no_nodes) = (attrs.node[n] | NA_CROSSING_NO, st.crossing_no_nodes + 1);
            }
            (st.hours, st.hours_readable) =
                (attrs.hours.len(), attrs.hours.iter().filter(|h| parse_hours_entry(h).is_some()).count());
            Ok((attrs, st))
        }
    }

    #[cfg(test)]
    mod tests {
        use super::{attrs::*, *};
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
                (&[("entrance", "main"), ("door", "hinged")], NF_ENTRANCE | NF_DOOR, 0),
            ] {
                assert_eq!(classify_node(&tg(kv)), NodeClass { nf, extra }, "{kv:?}");
            }
        }
        #[test]
        fn attrs_sidewalks_kerbs_roads_hours() {
            for (t, want) in [
                (&[("highway", "primary"), ("sidewalk", "separate")][..], true),
                (&[("highway", "residential"), ("sidewalk:both", "separate")], true),
                (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "no")], true),
                (&[("highway", "tertiary"), ("foot", "use_sidepath")], true),
                (&[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "yes")], false),
                (&[("highway", "secondary"), ("sidewalk", "right"), ("sidewalk:left", "separate")], false),
                (&[("highway", "primary"), ("sidewalk", "both")], false),
                (&[("highway", "footway"), ("sidewalk", "separate")], false),
            ] {
                assert_eq!(way_attrs(t).0 & EA_SIDEWALK_SEPARATE != 0, want);
            }
            for (t, want) in [
                (&[("highway", "secondary"), ("lanes", "2")][..], 0),
                (&[("highway", "residential"), ("sidewalk", "both")], KB_TAGGED | KB_LEFT | KB_RIGHT),
                (&[("highway", "residential"), ("sidewalk", "right")], KB_TAGGED | KB_RIGHT),
                (&[("highway", "residential"), ("sidewalk", "no")], KB_TAGGED),
                (&[("highway", "tertiary"), ("sidewalk:both", "no"), ("sidewalk:left", "yes")], KB_TAGGED | KB_LEFT),
                (
                    &[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "yes")],
                    KB_TAGGED | KB_RIGHT,
                ),
                (
                    &[("highway", "secondary"), ("sidewalk:left", "separate"), ("sidewalk:right", "no")],
                    KB_TAGGED | KB_LEFT,
                ),
            ] {
                assert_eq!(way_kerb(t) & (KB_LEFT | KB_RIGHT | KB_TAGGED), want);
            }
            for (t, w) in [
                (&[("highway", "secondary"), ("width", "6,5 m")][..], 7),
                (&[("highway", "secondary"), ("lanes", "2")], 7),
                (&[("highway", "residential"), ("width", "60")], 0),
            ] {
                assert_eq!((way_kerb(t) & KB_WIDTH) >> KB_WIDTH_SHIFT, w);
            }
            for (t, ng) in [
                (&[("highway", "tertiary"), ("junction", "roundabout")][..], true),
                (&[("highway", "primary"), ("oneway", "yes")], true),
                (&[("highway", "living_street")], true),
                (&[("highway", "residential"), ("oneway", "yes")], false),
            ] {
                assert_eq!(way_kerb(t) & KB_NO_GUESS != 0, ng);
            }
            assert_eq!(
                (
                    way_attrs(&[("highway", "primary_link")]).0 & EA_ROAD,
                    way_attrs(&[("highway", "living_street")]).0 & EA_ROAD,
                    way_attrs(&[("highway", "cycleway")]).0 & EA_ROAD
                ),
                (RC_PRIMARY, RC_MINOR, RC_NONE)
            );
            for (t, want) in [
                (&[("highway", "service"), ("service", "parking_aisle")][..], true),
                (&[("highway", "service"), ("service", "driveway")], true),
                (&[("highway", "service"), ("access", "customers")], true),
                (&[("highway", "service"), ("access", "customers"), ("foot", "yes")], false),
                (&[("highway", "service"), ("service", "alley")], false),
                (&[("highway", "residential"), ("service", "driveway")], false),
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
            assert_eq!(
                area_kind(&[("leisure", "park"), ("opening_hours", "Mo-Su 07:00-21:00")]),
                Some((AreaKind::Park, Some("oh:Mo-Su 07:00-21:00".into())))
            );
            assert_eq!(
                (
                    area_kind(&[("building", "train_station"), ("opening_hours", "Mo-Su 05:00-24:00")]),
                    area_kind(&[("leisure", "park")]),
                    area_kind(&[("shop", "mall")])
                ),
                (None, Some((AreaKind::Park, None)), None)
            );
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
    pub(crate) fn load_coords<P: AsRef<Path>, T: Send>(
        pbfs: &[P],
        ids: &[i64],
        f: impl Fn(i64, i32, i32, &mut dyn Iterator<Item = (&str, &str)>, &mut Vec<T>) + Sync + Send,
    ) -> Result<(Vec<LatLon>, Vec<T>)> {
        let coords: Vec<AtomicU64> = (0..ids.len()).into_par_iter().map(|_| AtomicU64::new(UNSET)).collect();
        let chunks = for_each_block(pbfs, |block| {
            let mut out = Vec::new();
            for_each_node(block, |id, lat, lon, tags| {
                if let Ok(i) = ids.binary_search(&id) {
                    let _ =
                        coords[i].compare_exchange(UNSET, pack_coord(lat, lon), Ordering::Relaxed, Ordering::Relaxed);
                }
                f(id, lat, lon, tags, &mut out);
            });
            (!out.is_empty()).then_some(out)
        })?;
        Ok((
            coords.into_par_iter().map(|a| unpack_coord(a.into_inner())).collect(),
            chunks.into_iter().flatten().collect(),
        ))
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

/// Cuts a neighbouring region's PBF extract down to discs around stops (`kante clip`).
pub mod clip {
    use crate::read::{for_each_node, mtype};
    use anyhow::{bail, Context, Result};
    use kante_core::geo::LatLon;
    use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::{io::Write, path::Path};
    pub struct Discs {
        cell_m: f64,
        cells: FxHashMap<(i32, i32), Vec<(LatLon, f32)>>,
    }
    impl Discs {
        pub fn new(discs: impl IntoIterator<Item = (LatLon, f32)>) -> Discs {
            let discs: Vec<_> = discs.into_iter().filter(|(p, r)| !p.is_none() && *r > 0.0).collect();
            let (cell_m, mut cells) = (
                discs.iter().map(|d| d.1 as f64).fold(100.0, f64::max),
                FxHashMap::<(i32, i32), Vec<(LatLon, f32)>>::default(),
            );
            for (p, r) in discs {
                cells.entry(cell(&p, cell_m)).or_default().push((p, r));
            }
            Discs { cell_m, cells }
        }
        pub fn is_empty(&self) -> bool {
            self.cells.is_empty()
        }
        pub fn contains(&self, p: &LatLon) -> bool {
            let (cx, cy) = cell(p, self.cell_m);
            (-2..=2).any(|dx| {
                (-1..=1).any(|dy| {
                    self.cells.get(&(cx + dx, cy + dy)).is_some_and(|v| v.iter().any(|(c, r)| c.dist_m(p) <= *r))
                })
            })
        }
    }
    fn cell(p: &LatLon, cell_m: f64) -> (i32, i32) {
        let lat = p.lat_deg();
        (
            ((p.lon_deg() * 111_320.0 * lat.to_radians().cos()) / cell_m).floor() as i32,
            (lat * 111_320.0 / cell_m).floor() as i32,
        )
    }
    fn used<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
        tags.into_iter().any(|(k, _)| {
            matches!(
                k,
                "highway"
                    | "railway"
                    | "public_transport"
                    | "indoor"
                    | "building"
                    | "building:part"
                    | "room"
                    | "area:highway"
                    | "opening_hours"
                    | "leisure"
                    | "shop"
                    | "amenity"
                    | "route"
                    | "aerialway"
            )
        })
    }
    fn completes<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>) -> bool {
        let (mut mp, mut kind) = (false, false);
        for (k, v) in tags {
            if k == "type" {
                mp = v == "multipolygon";
            } else if matches!(
                k,
                "highway"
                    | "railway"
                    | "public_transport"
                    | "building"
                    | "building:part"
                    | "indoor"
                    | "area:highway"
                    | "amenity"
                    | "leisure"
                    | "man_made"
                    | "tourism"
                    | "shop"
                    | "room"
                    | "opening_hours"
            ) {
                kind = true;
            }
        }
        mp && kind
    }
    #[derive(Debug, Default)]
    pub struct ClipStats {
        pub nodes_read: u64,
        pub nodes: u64,
        pub ways: u64,
        pub relations: u64,
        pub bytes: u64,
    }
    fn blocks<T: Send>(
        pbf: &Path,
        mut each: impl FnMut(T) -> Result<()>,
        f: impl Fn(&PrimitiveBlock) -> T + Sync + Send,
    ) -> Result<()> {
        let mut reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
        loop {
            let batch: Vec<_> = reader
                .by_ref()
                .take(256)
                .map(|b| b.with_context(|| format!("read {}", pbf.display())))
                .collect::<Result<_>>()?;
            if batch.is_empty() {
                return Ok(());
            }
            let out: Vec<Option<T>> = batch
                .par_iter()
                .map(|b| {
                    Ok(match b.decode()? {
                        BlobDecode::OsmData(block) => Some(f(&block)),
                        _ => None,
                    })
                })
                .collect::<Result<_>>()?;
            for x in out.into_iter().flatten() {
                each(x)?;
            }
        }
    }
    fn is_sorted(pbf: &Path) -> Result<bool> {
        let Some(b) =
            BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?.next().transpose()?
        else {
            return Ok(false);
        };
        Ok(
            matches!(b.decode()?, BlobDecode::OsmHeader(h) if h.optional_features().iter().any(|x| x == "Sort.Type_then_ID")),
        )
    }
    fn sorted_unique(mut v: Vec<i64>) -> Vec<i64> {
        crate::par_dedup(&mut v);
        v
    }
    fn has(set: &[i64], id: i64) -> bool {
        set.binary_search(&id).is_ok()
    }
    pub fn clip(pbf: &Path, discs: &Discs, out: &Path) -> Result<ClipStats> {
        let mut st = ClipStats::default();
        if discs.is_empty() {
            bail!("no stops to cut {} round", pbf.display());
        }
        let mut inside = Vec::new();
        for (n, ids) in crate::read::for_each_block(&[pbf], |block| {
            let (mut n, mut ids) = (0u64, Vec::new());
            for_each_node(block, |id, lat, lon, _| {
                n += 1;
                if discs.contains(&LatLon { lat, lon }) {
                    ids.push(id);
                }
            });
            Some((n, ids))
        })? {
            st.nodes_read += n;
            inside.extend(ids);
        }
        let inside = sorted_unique(inside);
        let (mut touch, mut ways, mut refs) = (Vec::new(), Vec::new(), Vec::new());
        for (t, w, r) in crate::read::for_each_block(&[pbf], |block| {
            let (mut t, mut w, mut r) = (Vec::new(), Vec::new(), Vec::new());
            for x in block.groups().flat_map(|g| g.ways()).filter(|x| x.refs().any(|id| has(&inside, id))) {
                t.push(x.id());
                if used(x.tags()) {
                    w.push(x.id());
                    r.extend(x.refs());
                }
            }
            (!t.is_empty()).then_some((t, w, r))
        })? {
            touch.extend(t);
            ways.extend(w);
            refs.extend(r);
        }
        let (touch, mut ways) = (sorted_unique(touch), sorted_unique(ways));
        let (mut rels, mut more_ways) = (Vec::new(), Vec::new());
        for (r, w) in crate::read::for_each_block(&[pbf], |block| {
            let (mut r, mut w) = (Vec::new(), Vec::new());
            for x in block.groups().flat_map(|g| g.relations()).filter(|x| {
                x.members().any(|m| match m.member_type {
                    RelMemberType::Node => has(&inside, m.member_id),
                    RelMemberType::Way => has(&touch, m.member_id),
                    RelMemberType::Relation => false,
                })
            }) {
                r.push(x.id());
                if completes(x.tags()) && x.members().len() <= 4000 {
                    w.extend(
                        x.members()
                            .filter(|m| m.member_type == RelMemberType::Way && !has(&ways, m.member_id))
                            .map(|m| m.member_id),
                    );
                }
            }
            (!r.is_empty()).then_some((r, w))
        })? {
            rels.extend(r);
            more_ways.extend(w);
        }
        let (rels, more_ways) = (sorted_unique(rels), sorted_unique(more_ways));
        if !more_ways.is_empty() {
            refs.extend(
                crate::read::for_each_block(&[pbf], |block| {
                    Some(
                        block
                            .groups()
                            .flat_map(|g| g.ways())
                            .filter(|x| has(&more_ways, x.id()))
                            .flat_map(|x| x.refs())
                            .collect::<Vec<_>>(),
                    )
                })?
                .into_iter()
                .flatten(),
            );
            ways.extend_from_slice(&more_ways);
            ways = sorted_unique(ways);
        }
        drop((inside, touch));
        let (nodes, part) = (sorted_unique(refs), out.with_extension("pbf.part"));
        if let Some(dir) = out.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let mut w = PbfWriter::create(&part)?;
        w.header(is_sorted(pbf)?)?;
        type EncodedBlock = (Option<(usize, Vec<u8>)>, (u64, u64, u64));
        blocks(
            pbf,
            |(block, n): EncodedBlock| {
                (st.nodes, st.ways, st.relations) = (st.nodes + n.0, st.ways + n.1, st.relations + n.2);
                block.map_or(Ok(()), |(raw, z)| w.blob("OSMData", raw, &z))
            },
            |block| {
                let (b, n) = encode_kept(block, discs, &nodes, &ways, &rels);
                (b.map(|b| (b.len(), zlib(&b))), n)
            },
        )?;
        st.bytes = w.finish()?;
        std::fs::rename(&part, out).with_context(|| format!("rename {} to {}", part.display(), out.display()))?;
        Ok(st)
    }
    fn encode_kept(
        block: &PrimitiveBlock,
        discs: &Discs,
        nodes: &[i64],
        ways: &[i64],
        rels: &[i64],
    ) -> (Option<Vec<u8>>, (u64, u64, u64)) {
        let mut b = BlockWriter::default();
        for_each_node(block, |id, lat, lon, tags| {
            let first = tags.next();
            if has(nodes, id) || (first.is_some() && discs.contains(&LatLon { lat, lon })) {
                b.node(id, lat, lon, first.into_iter().chain(tags));
            }
        });
        for g in block.groups() {
            for x in g.ways() {
                if has(ways, x.id()) {
                    b.way(x.id(), x.refs(), x.tags());
                }
            }
            for x in g.relations() {
                if has(rels, x.id()) {
                    b.relation(
                        x.id(),
                        x.members().map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap_or(""))),
                        x.tags(),
                    );
                }
            }
        }
        let n = (b.nodes.id.len() as u64, b.n_ways, b.n_rels);
        (b.finish(), n)
    }
    fn varint(buf: &mut Vec<u8>, mut v: u64) {
        while v >= 0x80 {
            buf.push(v as u8 | 0x80);
            v >>= 7;
        }
        buf.push(v as u8);
    }
    fn key(buf: &mut Vec<u8>, field: u32, wire: u32) {
        varint(buf, ((field << 3) | wire) as u64);
    }
    fn kv_varint(buf: &mut Vec<u8>, field: u32, v: u64) {
        key(buf, field, 0);
        varint(buf, v);
    }
    fn zigzag(v: i64) -> u64 {
        ((v << 1) ^ (v >> 63)) as u64
    }
    fn bytes(buf: &mut Vec<u8>, field: u32, data: &[u8]) {
        key(buf, field, 2);
        varint(buf, data.len() as u64);
        buf.extend_from_slice(data);
    }
    fn packed(buf: &mut Vec<u8>, field: u32, vals: impl Iterator<Item = u64>) {
        let mut tmp = Vec::new();
        for v in vals {
            varint(&mut tmp, v);
        }
        if !tmp.is_empty() {
            bytes(buf, field, &tmp);
        }
    }
    fn deltas(vals: &[i64]) -> impl Iterator<Item = u64> + '_ {
        let mut prev = 0i64;
        vals.iter().map(move |&v| {
            let d = zigzag(v - prev);
            prev = v;
            d
        })
    }
    #[derive(Default)]
    struct Dense {
        id: Vec<i64>,
        lat: Vec<i64>,
        lon: Vec<i64>,
        keys_vals: Vec<u32>,
    }
    #[derive(Default)]
    struct BlockWriter {
        strings: Vec<Vec<u8>>,
        index: FxHashMap<Vec<u8>, u32>,
        nodes: Dense,
        ways: Vec<u8>,
        rels: Vec<u8>,
        n_ways: u64,
        n_rels: u64,
    }
    impl BlockWriter {
        fn s(&mut self, s: &str) -> u32 {
            if self.strings.is_empty() {
                self.strings.push(Vec::new());
            }
            *self
                .index
                .entry(s.as_bytes().to_vec())
                .or_insert_with(|| crate::push_idx(&mut self.strings, s.as_bytes().to_vec()))
        }
        fn node<'a>(&mut self, id: i64, lat: i32, lon: i32, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            let d = &mut self.nodes;
            d.id.push(id);
            d.lat.push(lat as i64);
            d.lon.push(lon as i64);
            for (k, v) in tags {
                let (k, v) = (self.s(k), self.s(v));
                self.nodes.keys_vals.extend([k, v]);
            }
            self.nodes.keys_vals.push(0);
        }
        fn tags<'a>(&mut self, m: &mut Vec<u8>, tags: impl Iterator<Item = (&'a str, &'a str)>) {
            let (ks, vs): (Vec<_>, Vec<_>) = tags.map(|(k, v)| (self.s(k) as u64, self.s(v) as u64)).unzip();
            packed(m, 2, ks.into_iter());
            packed(m, 3, vs.into_iter());
        }
        fn way<'a>(
            &mut self,
            id: i64,
            refs: impl Iterator<Item = i64>,
            tags: impl Iterator<Item = (&'a str, &'a str)>,
        ) {
            let (mut m, refs) = (Vec::new(), refs.collect::<Vec<_>>());
            kv_varint(&mut m, 1, id as u64);
            self.tags(&mut m, tags);
            packed(&mut m, 8, deltas(&refs));
            bytes(&mut self.ways, 3, &m);
            self.n_ways += 1;
        }
        fn relation<'a>(
            &mut self,
            id: i64,
            members: impl Iterator<Item = (u8, i64, &'a str)>,
            tags: impl Iterator<Item = (&'a str, &'a str)>,
        ) {
            let (mut m, (mut roles, mut ids, mut types)) = (Vec::new(), (Vec::new(), Vec::new(), Vec::new()));
            kv_varint(&mut m, 1, id as u64);
            self.tags(&mut m, tags);
            for (t, id, role) in members {
                roles.push(self.s(role) as u64);
                ids.push(id);
                types.push(t as u64);
            }
            packed(&mut m, 8, roles.into_iter());
            packed(&mut m, 9, deltas(&ids));
            packed(&mut m, 10, types.into_iter());
            bytes(&mut self.rels, 4, &m);
            self.n_rels += 1;
        }
        fn finish(mut self) -> Option<Vec<u8>> {
            if self.nodes.id.is_empty() && self.ways.is_empty() && self.rels.is_empty() {
                return None;
            }
            self.s("");
            let (mut table, mut block) = (Vec::new(), Vec::new());
            for s in &self.strings {
                bytes(&mut table, 1, s);
            }
            bytes(&mut block, 1, &table);
            if !self.nodes.id.is_empty() {
                let (d, mut dense, mut group) = (&self.nodes, Vec::new(), Vec::new());
                for (f, vs) in [(1, &d.id), (8, &d.lat), (9, &d.lon)] {
                    packed(&mut dense, f, deltas(vs));
                }
                packed(&mut dense, 10, d.keys_vals.iter().map(|&x| x as u64));
                bytes(&mut group, 2, &dense);
                bytes(&mut block, 2, &group);
            }
            if !self.ways.is_empty() {
                bytes(&mut block, 2, &self.ways);
            }
            if !self.rels.is_empty() {
                bytes(&mut block, 2, &self.rels);
            }
            Some(block)
        }
    }
    fn zlib(raw: &[u8]) -> Vec<u8> {
        let mut z = flate2::write::ZlibEncoder::new(Vec::with_capacity(raw.len() / 3), flate2::Compression::default());
        z.write_all(raw).expect("writing to memory");
        z.finish().expect("writing to memory")
    }
    pub struct PbfWriter {
        out: std::io::BufWriter<std::fs::File>,
        bytes: u64,
    }
    impl PbfWriter {
        fn create(path: &Path) -> Result<PbfWriter> {
            Ok(PbfWriter {
                out: std::io::BufWriter::new(
                    std::fs::File::create(path).with_context(|| format!("create {}", path.display()))?,
                ),
                bytes: 0,
            })
        }
        fn blob(&mut self, kind: &str, raw: usize, z: &[u8]) -> Result<()> {
            let (mut blob, mut head) = (Vec::new(), Vec::new());
            kv_varint(&mut blob, 2, raw as u64);
            bytes(&mut blob, 3, z);
            bytes(&mut head, 1, kind.as_bytes());
            kv_varint(&mut head, 3, blob.len() as u64);
            for part in [&(head.len() as u32).to_be_bytes()[..], &head, &blob] {
                self.out.write_all(part)?;
            }
            self.bytes += 4 + head.len() as u64 + blob.len() as u64;
            Ok(())
        }
        fn header(&mut self, sorted: bool) -> Result<()> {
            let mut h = Vec::new();
            for (f, b) in [(4, &b"OsmSchema-V0.6"[..]), (4, b"DenseNodes"), (16, b"kante clip")] {
                bytes(&mut h, f, b);
            }
            if sorted {
                bytes(&mut h, 5, b"Sort.Type_then_ID");
            }
            self.blob("OSMHeader", h.len(), &zlib(&h))
        }
        #[cfg(test)]
        fn data(&mut self, block: &[u8]) -> Result<()> {
            self.blob("OSMData", block.len(), &zlib(block))
        }
        fn finish(mut self) -> Result<u64> {
            self.out.flush()?;
            Ok(self.bytes)
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        fn write_pbf(path: &Path, b: BlockWriter) {
            let mut w = PbfWriter::create(path).unwrap();
            w.header(true).unwrap();
            w.data(&b.finish().unwrap()).unwrap();
            w.finish().unwrap();
        }
        #[test]
        fn writes_clips_and_merges_pbfs() {
            let dir = std::env::temp_dir().join(format!("kante-clip-{}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            let (mut b, path) = (BlockWriter::default(), dir.join("t.osm.pbf"));
            for (id, la, lo, t) in [
                (5, 471_234_567, 85_432_100, &[("highway", "bus_stop"), ("name", "Dorf")][..]),
                (9, -10, 20, &[]),
                (12, 471_234_600, 85_432_000, &[("entrance", "main")]),
            ] {
                b.node(id, la, lo, t.iter().copied());
            }
            b.way(100, [5i64, 9, 12, 5].into_iter(), [("highway", "footway")].into_iter());
            b.relation(
                7,
                [(1u8, 100i64, "outer"), (0, 5, "platform")].into_iter(),
                [("type", "multipolygon"), ("highway", "pedestrian")].into_iter(),
            );
            write_pbf(&path, b);
            let (mut nodes, mut ways, mut rels) = (Vec::new(), Vec::new(), Vec::new());
            let fmt = |it: Vec<(&str, &str)>| it.into_iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>();
            osmpbf::ElementReader::from_path(&path)
                .unwrap()
                .for_each(|e| match e {
                    osmpbf::Element::DenseNode(n) => {
                        nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), fmt(n.tags().collect())))
                    }
                    osmpbf::Element::Node(n) => {
                        nodes.push((n.id(), n.decimicro_lat(), n.decimicro_lon(), fmt(n.tags().collect())))
                    }
                    osmpbf::Element::Way(w) => {
                        ways.push((w.id(), w.refs().collect::<Vec<_>>(), fmt(w.tags().collect())))
                    }
                    osmpbf::Element::Relation(r) => rels.push((
                        r.id(),
                        r.members()
                            .map(|m| (mtype(&m.member_type), m.member_id, m.role().unwrap().to_string()))
                            .collect::<Vec<_>>(),
                        fmt(r.tags().collect()),
                    )),
                })
                .unwrap();
            assert_eq!(
                nodes,
                vec![
                    (5, 471_234_567, 85_432_100, vec!["highway=bus_stop".into(), "name=Dorf".into()]),
                    (9, -10, 20, vec![]),
                    (12, 471_234_600, 85_432_000, vec!["entrance=main".into()])
                ]
            );
            assert_eq!(
                (ways, rels),
                (
                    vec![(100, vec![5, 9, 12, 5], vec!["highway=footway".into()])],
                    vec![(
                        7,
                        vec![(1, 100, "outer".into()), (0, 5, "platform".into())],
                        vec!["type=multipolygon".into(), "highway=pedestrian".into()]
                    )]
                )
            );
            let mut b = BlockWriter::default();
            for (id, la, t) in
                [(5, 471_234_567, &[][..]), (9, 471_334_567, &[]), (99, 481_234_567, &[("amenity", "bench")])]
            {
                b.node(id, la, 85_432_100, t.iter().copied());
            }
            for (id, rs, t) in [
                (100, [5, 9], ("highway", "footway")),
                (101, [99, 99], ("highway", "footway")),
                (102, [5, 9], ("landuse", "grass")),
            ] {
                b.way(id, rs.into_iter(), [t].into_iter());
            }
            b.relation(7, [(1, 100, "")].into_iter(), [("type", "route")].into_iter());
            let (src, out) = (dir.join("src.osm.pbf"), dir.join("out.osm.pbf"));
            write_pbf(&src, b);
            let st = clip(&src, &Discs::new([(LatLon { lat: 471_234_000, lon: 85_432_000 }, 500.0)]), &out).unwrap();
            let d = Discs::new([(LatLon::from_deg(47.0, 9.0), 3000.0), (LatLon::from_deg(45.5, 9.2), 500.0)]);
            assert!(
                (st.nodes, st.ways, st.relations) == (2, 1, 1)
                    && d.contains(&LatLon::from_deg(47.02, 9.0))
                    && !d.contains(&LatLon::from_deg(47.03, 9.0))
                    && d.contains(&LatLon::from_deg(47.0, 9.035))
                    && !d.contains(&LatLon::from_deg(47.0, 9.045))
                    && d.contains(&LatLon::from_deg(45.503, 9.2))
                    && !d.contains(&LatLon::from_deg(45.506, 9.2))
            );
            let write_net = |name: &str, ns: &[(i64, i32)], ws: &[(i64, &[i64])]| {
                let mut b = BlockWriter::default();
                for &(id, lon) in ns {
                    b.node(id, 470_000_000, lon, std::iter::empty());
                }
                for &(id, refs) in ws {
                    b.way(id, refs.iter().copied(), [("highway", "footway")].into_iter());
                }
                let p = dir.join(name);
                write_pbf(&p, b);
                p
            };
            let lon = |id: i64| 90_000_000 + id as i32 * 16_000;
            let a = write_net("a.osm.pbf", &[(1, lon(1)), (2, lon(2)), (3, lon(3))], &[(10, &[1, 2, 3])]);
            let b = write_net(
                "b.osm.pbf",
                &[(1, lon(1)), (2, lon(2)), (3, lon(3)), (4, lon(4))],
                &[(10, &[1, 2, 3]), (11, &[3, 4])],
            );
            let one = write_net(
                "one.osm.pbf",
                &[(1, lon(1)), (2, lon(2)), (3, lon(3)), (4, lon(4))],
                &[(10, &[1, 2, 3]), (11, &[3, 4])],
            );
            let ((g2, _), (g1, _)) = (
                crate::import(&crate::OsmOptions { pbfs: vec![a, b], bbox: None }).unwrap(),
                crate::import(&crate::OsmOptions { pbfs: vec![one], bbox: None }).unwrap(),
            );
            assert!(
                !g1.edges.is_empty()
                    && (g2.nodes.len(), g2.edges.len(), &g2.edge_way, &g2.way_ids)
                        == (g1.nodes.len(), g1.edges.len(), &g1.edge_way, &g1.way_ids)
            );
            let new =
                write_net("new.osm.pbf", &[(1, 90_000_000), (2, 90_016_000), (3, 90_032_000)], &[(10, &[1, 2, 3])]);
            let old = write_net(
                "old.osm.pbf",
                &[(1, 90_000_000), (2, 90_020_000), (4, 90_048_000)],
                &[(5, &[2, 4]), (10, &[1, 2])],
            );
            let rd = |pbfs: &[&Path]| {
                let rels = crate::read::read_relations(pbfs).unwrap();
                let ways = crate::read::read_ways(pbfs, &rels).unwrap();
                let nodes = crate::read::read_nodes(pbfs, &ways.node_ids, None).unwrap();
                let w = ways.recs.iter().find(|r| r.id == 10).unwrap();
                let refs: Vec<i64> = ways.refs_of(w).iter().map(|&i| ways.node_ids[i as usize]).collect();
                (
                    refs,
                    nodes.coords[ways.node_ids.binary_search(&2).unwrap()].lon,
                    ways.recs.iter().filter(|r| r.id == 10).count(),
                )
            };
            for _ in 0..3 {
                assert_eq!(
                    (rd(&[&new, &old]), rd(&[&old, &new])),
                    ((vec![1, 2, 3], 90_016_000, 1), (vec![1, 2], 90_020_000, 1))
                );
            }
            std::fs::remove_dir_all(&dir).ok();
        }
    }
}

/// Import statistics, structural invariant checks, and a simple test Dijkstra.
pub mod stats {
    use kante_core::{
        geo::{project_on_segment, BBox, LatLon},
        walk::*,
        Dsu,
    };
    use std::{
        collections::{BTreeMap, BinaryHeap},
        fmt::Write,
    };
    pub const KIND_NAMES: [&str; 12] = [
        "Footway",
        "Sidewalk",
        "Crossing",
        "Path",
        "Pedestrian",
        "Steps",
        "Escalator",
        "Lift",
        "Corridor",
        "Platform",
        "Road",
        "RoadBusy",
    ];
    pub fn level_str(l: Level2) -> String {
        if l == LEVEL_NONE {
            "-".into()
        } else if l % 2 == 0 {
            format!("{}", l / 2)
        } else {
            format!("{:.1}", l as f32 / 2.0)
        }
    }
    pub fn edge_in_box(g: &WalkGraph, e: u32, b: &BBox) -> bool {
        g.edge_geom(e).iter().any(|p| b.contains(p))
    }
    pub struct Components {
        pub comp: Vec<u32>,
        pub edges: Vec<u32>,
        pub len_m: Vec<f64>,
    }
    pub fn components(g: &WalkGraph) -> Components {
        let (n, mut dsu) = (g.nodes.len(), Dsu::new(g.nodes.len()));
        for e in &g.edges {
            dsu.union(e.a, e.b);
        }
        let (mut id, mut comp, mut k) = (vec![u32::MAX; n], vec![0u32; n], 0u32);
        for i in 0..n as u32 {
            let r = dsu.find(i) as usize;
            if id[r] == u32::MAX {
                (id[r], k) = (k, k + 1);
            }
            comp[i as usize] = id[r];
        }
        let (mut edges, mut len_m) = (vec![0u32; k as usize], vec![0f64; k as usize]);
        for (ei, e) in g.edges.iter().enumerate() {
            let c = comp[e.a as usize] as usize;
            (edges[c], len_m[c]) = (edges[c] + 1, len_m[c] + g.edge_len_m(ei as u32) as f64);
        }
        Components { comp, edges, len_m }
    }
    fn flat_levels_at(g: &WalkGraph, n: u32) -> Vec<(Level2, i64, EdgeKind)> {
        let mut lv: Vec<(Level2, i64, EdgeKind)> = Vec::new();
        for &ei in g.incident(n) {
            let e = &g.edges[ei as usize];
            if e.level_a == e.level_b
                && !matches!(e.kind, EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift)
                && e.level_a != LEVEL_NONE
                && !lv.iter().any(|x| x.0 == e.level_a)
            {
                lv.push((e.level_a, g.osm_way(ei), e.kind));
            }
        }
        lv
    }
    pub fn report(g: &WalkGraph, x: &OsmExtract, bbox: Option<&BBox>, list_platforms: bool) -> String {
        let mut s = String::new();
        let sel: Vec<u32> = (0..g.edges.len() as u32).filter(|&e| bbox.is_none_or(|b| edge_in_box(g, e, b))).collect();
        let ((mut n_kind, mut m_kind, mut lv_hist), mut st) =
            (([0u64; 12], [0f64; 12], BTreeMap::<(i16, i16), (u64, f64)>::new()), [0u64; 14]);
        for &ei in &sel {
            let (e, len) = (&g.edges[ei as usize], g.edge_len_m(ei) as f64);
            (n_kind[e.kind as usize], m_kind[e.kind as usize]) =
                (n_kind[e.kind as usize] + 1, m_kind[e.kind as usize] + len);
            for (k, ok) in [
                (0, e.flags & EF_AREA != 0),
                (1, e.flags & EF_INDOOR != 0),
                (2, e.flags & EF_WHEELCHAIR_NO != 0),
                (3, e.flags & EF_WHEELCHAIR_YES != 0),
                (4, e.flags & EF_ROUGH != 0),
                (5, e.level_a != LEVEL_NONE || e.level_b != LEVEL_NONE),
            ] {
                st[k] += ok as u64;
            }
            let h = lv_hist.entry((e.level_a.min(e.level_b) as i16, e.level_a.max(e.level_b) as i16)).or_default();
            (h.0, h.1) = (h.0 + 1, h.1 + len);
            if e.kind == EdgeKind::Escalator {
                let idx = match (e.flags & EF_ONEWAY_AB != 0, e.flags & EF_ONEWAY_BA != 0) {
                    (true, false) => 6,
                    (false, true) => 7,
                    _ => 8,
                };
                (st[idx], st[9]) = (st[idx] + 1, st[9] + (e.flags & (EF_UP_AB | EF_UP_BA) != 0) as u64);
            } else if e.kind == EdgeKind::Steps {
                (st[10], st[11], st[12], st[13]) = (
                    st[10] + 1,
                    st[11] + e.steps as u64,
                    st[12] + (e.flags & (EF_UP_AB | EF_UP_BA) != 0) as u64,
                    st[13] + (e.flags & EF_RAMP != 0) as u64,
                );
            }
        }
        let conn: Vec<f32> = sel
            .iter()
            .filter(|&&e| g.edge_way[e as usize] == 0 && g.edges[e as usize].kind == EdgeKind::Footway)
            .map(|&e| g.edge_len_m(e))
            .collect();
        let _ = writeln!(s, "edges {}  length {:.1} km", sel.len(), m_kind.iter().sum::<f64>() / 1000.0);
        for k in 0..12 {
            if n_kind[k] > 0 {
                let _ = writeln!(s, "  {:<10} {:>9} edges {:>10.2} km", KIND_NAMES[k], n_kind[k], m_kind[k] / 1000.0);
            }
        }
        let _ = writeln!(
            s,
            "connector edges {}: mean {:.1} m, {} longer than 10 m, {} longer than 20 m\n\
            synthetic area edges {}; indoor {}; wheelchair=no {} yes {}; rough {}\n\
            escalator edges: one-way a→b {}, one-way b→a {}, both ways {}; up direction known on {}\n\
            steps edges {}: {} steps, up direction known on {}, with ramp {}",
            conn.len(),
            conn.iter().sum::<f32>() / conn.len().max(1) as f32,
            conn.iter().filter(|&&l| l > 10.0).count(),
            conn.iter().filter(|&&l| l > 20.0).count(),
            st[0],
            st[1],
            st[2],
            st[3],
            st[4],
            st[6],
            st[7],
            st[8],
            st[9],
            st[10],
            st[11],
            st[12],
            st[13]
        );
        let (mut nf, mut n_nodes, mut odd) = ([0u64; 8], 0u64, 0u64);
        for n in 0..g.nodes.len() as u32 {
            if bbox.is_some_and(|b| !b.contains(&g.nodes[n as usize])) {
                continue;
            }
            n_nodes += 1;
            let f = g.node_flags[n as usize];
            for (b, c) in nf.iter_mut().enumerate() {
                *c += (f & (1 << b) != 0) as u64;
            }
            if f & NF_ELEVATOR == 0 && flat_levels_at(g, n).len() >= 2 {
                odd += 1;
            }
        }
        let _ = writeln!(s, "nodes {n_nodes}: lift ports {} entrance {} door {} no-wheelchair {} crossing {} crossing-with-signals {}\n\
            nodes where flat ways of different levels meet without a lift: {odd}\nedges with a level: {}", nf[0], nf[1], nf[5], nf[2], nf[4], nf[3], st[5]);
        for (&(lo, hi), &(n, m)) in &lv_hist {
            let name = if lo == LEVEL_NONE as i16 && hi == LEVEL_NONE as i16 {
                "none".into()
            } else if lo == hi {
                level_str(lo as Level2)
            } else if lo == LEVEL_NONE as i16 {
                format!("?..{}", level_str(hi as Level2))
            } else {
                format!("{}..{}", level_str(lo as Level2), level_str(hi as Level2))
            };
            let _ = writeln!(s, "  level {:<9} {:>8} edges {:>9.2} km", name, n, m / 1000.0);
        }
        let ps: Vec<&OsmPlatform> = x.platforms.iter().filter(|p| bbox.is_none_or(|b| b.contains(&p.pos))).collect();
        let cnt = |f: fn(&OsmPlatform) -> bool| ps.iter().filter(|p| f(p)).count();
        let _ = writeln!(s, "platform objects {}: ways/areas {} (with walk edges {}), nodes {}, stop positions {}; with refs {}, sloid {}, uic_ref {}, level {}, mode hint {}",
            ps.len(), cnt(|p| p.kind == PlatformKind::PlatformWay), cnt(|p| !p.edges.is_empty()),
            cnt(|p| p.kind == PlatformKind::PlatformNode), cnt(|p| p.kind == PlatformKind::StopPosition),
            cnt(|p| !p.refs.is_empty()), cnt(|p| !p.sloid.is_empty()), cnt(|p| p.uic_ref != 0), cnt(|p| p.level != LEVEL_NONE), cnt(|p| p.modes != 0));
        if list_platforms {
            let mut rows: Vec<String> = ps
                .iter()
                .filter(|p| p.kind != PlatformKind::StopPosition)
                .map(|p| {
                    format!(
                        "  {:<22} refs {:<10} level {:<3} {} {:<11} modes {:06b} uic {:<8} edges {:<3} {:.6},{:.6} {}",
                        p.name,
                        p.refs.join(";"),
                        level_str(p.level),
                        ["node", "way ", "rel "][p.osm_type as usize],
                        p.osm_id,
                        p.modes,
                        p.uic_ref,
                        p.edges.len(),
                        p.pos.lat_deg(),
                        p.pos.lon_deg(),
                        p.sloid
                    )
                })
                .collect();
            rows.sort();
            for r in rows {
                let _ = writeln!(s, "{r}");
            }
        }
        s
    }
    pub fn connectivity(g: &WalkGraph, c: &Components, bbox: Option<&BBox>, list: usize) -> String {
        let mut s = String::new();
        let main = (0..c.edges.len()).max_by_key(|&i| c.edges[i]).unwrap_or(0) as u32;
        let (mut per, mut total, mut total_m) = (BTreeMap::<u32, (u32, f64, u32)>::new(), 0u64, 0.0);
        for (ei, e) in g.edges.iter().enumerate() {
            if bbox.is_some_and(|b| !edge_in_box(g, ei as u32, b)) {
                continue;
            }
            let len = g.edge_len_m(ei as u32) as f64;
            (total, total_m) = (total + 1, total_m + len);
            let p = per.entry(c.comp[e.a as usize]).or_insert((0, 0.0, ei as u32));
            (p.0, p.1) = (p.0 + 1, p.1 + len);
        }
        let (me, mm, _) = per.get(&main).copied().unwrap_or((0, 0.0, 0));
        let _ = writeln!(s, "components touching the selection: {}; largest holds {:.3}% of edges ({me} of {total}) and {:.3}% of length",
            per.len(), 100.0 * me as f64 / total.max(1) as f64, 100.0 * mm / total_m.max(1e-9));
        let mut others: Vec<_> = per.into_iter().filter(|(k, _)| *k != main).collect();
        others.sort_by_key(|a| std::cmp::Reverse(a.1 .0));
        for (_, (n, m, ei)) in others.iter().take(list) {
            let (e, p) = (&g.edges[*ei as usize], g.nodes[g.edges[*ei as usize].a as usize]);
            let _ = writeln!(
                s,
                "  fragment: {n:>4} edges {m:>7.1} m  e.g. way {} {} level {} at {:.6},{:.6} name {:?}",
                g.osm_way(*ei),
                KIND_NAMES[e.kind as usize],
                level_str(e.level_a),
                p.lat_deg(),
                p.lon_deg(),
                g.edge_name(*ei)
            );
        }
        s
    }
    fn level_or_ground(l: Level2) -> Level2 {
        if l == LEVEL_NONE {
            0
        } else {
            l
        }
    }
    fn usable(e: &WalkEdge, step_free: bool) -> bool {
        !step_free
            || match e.kind {
                EdgeKind::Steps => e.flags & EF_RAMP != 0,
                EdgeKind::Escalator => false,
                _ => e.flags & EF_WHEELCHAIR_NO == 0,
            }
    }
    pub fn snap(
        g: &WalkGraph,
        p: LatLon,
        level: Option<Level2>,
        step_free: bool,
        only: Option<(&Components, u32)>,
    ) -> Option<(u32, f32, f32)> {
        let (mut best, reach): (Option<(u32, f32, f32)>, _) = (None, BBox::around(p, 150.0));
        for (ei, e) in g.edges.iter().enumerate() {
            if e.kind == EdgeKind::Lift
                || !usable(e, step_free)
                || level.is_some_and(|l| level_or_ground(e.level_a) != l && level_or_ground(e.level_b) != l)
                || only.is_some_and(|(c, id)| c.comp[e.a as usize] != id)
            {
                continue;
            }
            let geom = g.edge_geom(ei as u32);
            if !crate::bbox_of(geom).intersects(&reach) {
                continue;
            }
            let (mut done, len) = (0f32, g.edge_len_m(ei as u32).max(0.01));
            for w in geom.windows(2) {
                let (seg, (t, d)) = (w[0].dist_m(&w[1]), project_on_segment(&p, &w[0], &w[1]));
                if best.is_none_or(|b| d < b.2) {
                    best = Some((ei as u32, ((done + t * seg) / len).clamp(0.0, 1.0), d));
                }
                done += seg;
            }
        }
        best
    }
    #[derive(Clone, Debug)]
    pub struct TestLeg {
        pub way: i64,
        pub kind: EdgeKind,
        pub level_a: Level2,
        pub level_b: Level2,
        pub len_m: f32,
        pub name: String,
        pub flags: u16,
    }
    #[derive(Clone, Debug)]
    pub struct TestRoute {
        pub dist_m: f32,
        pub snap_from_m: f32,
        pub snap_to_m: f32,
        pub lifts: u32,
        pub steps: u32,
        pub escalators: u32,
        pub legs: Vec<TestLeg>,
    }
    #[derive(PartialEq)]
    struct QItem(f32, u32);
    impl Eq for QItem {}
    impl PartialOrd for QItem {
        fn partial_cmp(&self, o: &Self) -> Option<std::cmp::Ordering> {
            Some(self.cmp(o))
        }
    }
    impl Ord for QItem {
        fn cmp(&self, o: &Self) -> std::cmp::Ordering {
            o.0.partial_cmp(&self.0).unwrap().then(o.1.cmp(&self.1))
        }
    }
    pub fn route(g: &WalkGraph, from: (u32, f32, f32), to: (u32, f32, f32), step_free: bool) -> Option<TestRoute> {
        let (mut dist, mut prev, mut heap) =
            (vec![f32::INFINITY; g.nodes.len()], vec![u32::MAX; g.nodes.len()], BinaryHeap::new());
        let (fe, te, fe_len, te_len) =
            (&g.edges[from.0 as usize], &g.edges[to.0 as usize], g.edge_len_m(from.0), g.edge_len_m(to.0));
        let can = |e: &WalkEdge, from_a: bool| {
            usable(e, step_free)
                && !(from_a && e.flags & EF_ONEWAY_BA != 0)
                && !(!from_a && e.flags & EF_ONEWAY_AB != 0)
        };
        for (ok, node, d) in [(can(fe, false), fe.a, fe_len * from.1), (can(fe, true), fe.b, fe_len * (1.0 - from.1))] {
            if ok && d < dist[node as usize] {
                dist[node as usize] = d;
                heap.push(QItem(d, node));
            }
        }
        let (mut best, mut best_end) = (f32::INFINITY, u32::MAX);
        if from.0 == to.0 && can(fe, to.1 >= from.1) {
            best = fe_len * (to.1 - from.1).abs();
        }
        while let Some(QItem(d, u)) = heap.pop() {
            if d > dist[u as usize] {
                continue;
            }
            if d >= best {
                break;
            }
            if step_free && g.node_flags[u as usize] & NF_NO_WHEELCHAIR != 0 {
                continue;
            }
            for (ok, f) in [(u == te.a && can(te, true), to.1), (u == te.b && can(te, false), 1.0 - to.1)] {
                if ok && d + te_len * f < best {
                    (best, best_end) = (d + te_len * f, u);
                }
            }
            for &ei in g.incident(u) {
                let e = &g.edges[ei as usize];
                if !can(e, e.a == u) {
                    continue;
                }
                let (v, nd) = (e.other(u), d + g.edge_len_m(ei));
                if nd < dist[v as usize] {
                    (dist[v as usize], prev[v as usize]) = (nd, ei);
                    heap.push(QItem(nd, v));
                }
            }
        }
        if !best.is_finite() {
            return None;
        }
        let mut chain = Vec::new();
        if best_end == u32::MAX {
            chain.push((from.0, best));
        } else {
            chain.push((to.0, if best_end == te.a { te_len * to.1 } else { te_len * (1.0 - to.1) }));
            let mut u = best_end;
            while prev[u as usize] != u32::MAX {
                let ei = prev[u as usize];
                chain.push((ei, g.edge_len_m(ei)));
                u = g.edges[ei as usize].other(u);
            }
            chain.push((from.0, if u == fe.a { fe_len * from.1 } else { fe_len * (1.0 - from.1) }));
        }
        chain.reverse();
        let mut r = TestRoute {
            dist_m: best,
            snap_from_m: from.2,
            snap_to_m: to.2,
            lifts: 0,
            steps: 0,
            escalators: 0,
            legs: Vec::new(),
        };
        for (ei, m) in chain {
            let (e, way) = (&g.edges[ei as usize], g.osm_way(ei));
            match e.kind {
                EdgeKind::Lift => r.lifts += 1,
                EdgeKind::Steps => r.steps += e.steps as u32,
                EdgeKind::Escalator => r.escalators += 1,
                _ => {}
            }
            match r.legs.last_mut() {
                Some(l) if l.way == way && l.kind == e.kind && way != 0 && e.kind != EdgeKind::Lift => {
                    (l.len_m, l.level_b) = (l.len_m + m, if e.level_a == l.level_b { e.level_b } else { e.level_a });
                }
                _ => r.legs.push(TestLeg {
                    way,
                    kind: e.kind,
                    level_a: e.level_a,
                    level_b: e.level_b,
                    len_m: m,
                    name: g.edge_name(ei).to_string(),
                    flags: e.flags,
                }),
            }
        }
        Some(r)
    }
    pub fn describe(r: &TestRoute) -> String {
        let mut s = String::new();
        let _ = writeln!(
            s,
            "    {:.0} m (snap {:.1} m / {:.1} m), lifts {}, steps {}, escalators {}",
            r.dist_m, r.snap_from_m, r.snap_to_m, r.lifts, r.steps, r.escalators
        );
        for l in &r.legs {
            let lv = if l.level_a == l.level_b {
                level_str(l.level_a)
            } else {
                format!("{}→{}", level_str(l.level_a), level_str(l.level_b))
            };
            let _ = writeln!(
                s,
                "      {:>6.1} m  {:<10} level {:<6} way {:<11} {}{}",
                l.len_m,
                KIND_NAMES[l.kind as usize],
                lv,
                l.way,
                l.name,
                if l.flags & EF_AREA != 0 { " [area]" } else { "" }
            );
        }
        s
    }
    pub fn check(g: &WalkGraph, x: &OsmExtract) -> Vec<String> {
        let (mut bad, n) = (Vec::new(), g.nodes.len());
        if g.node_flags.len() != n || g.edge_way.len() != g.edges.len() {
            return vec!["array lengths disagree".into()];
        }
        if g.names.first().is_none_or(|s| !s.is_empty()) {
            bad.push("names[0] is not the empty string".into());
        }
        let mut deg = vec![0u32; n];
        for (i, e) in g.edges.iter().enumerate() {
            if bad.len() > 50 {
                break;
            }
            if e.a as usize >= n || e.b as usize >= n {
                bad.push(format!("edge {i}: node out of range"));
                continue;
            }
            (deg[e.a as usize], deg[e.b as usize]) = (deg[e.a as usize] + 1, deg[e.b as usize] + 1);
            if e.a == e.b {
                bad.push(format!("edge {i}: self loop"));
            }
            let (lo, hi) = (e.geom_off as usize, g.edges.get(i + 1).map_or(g.geom.len(), |n| n.geom_off as usize));
            if hi < lo + 2 || hi > g.geom.len() {
                bad.push(format!("edge {i}: bad geometry range"));
                continue;
            }
            let geom = g.edge_geom(i as u32);
            if geom[0] != g.nodes[e.a as usize] || geom[geom.len() - 1] != g.nodes[e.b as usize] {
                bad.push(format!("edge {i}: geometry does not start/end at its nodes"));
            }
            let (len, edge_m) = (kante_core::geo::polyline::length_m(geom), g.edge_len_m(i as u32));
            if (len - edge_m).abs() > 0.2 + len * 0.001 {
                bad.push(format!("edge {i}: len_dm {} but geometry is {len:.1} m", g.edge_len_dm(i as u32)));
            }
            for (ok, msg) in [
                (e.name as usize >= g.names.len(), "name out of range"),
                (e.flags & EF_ONEWAY_AB != 0 && e.flags & EF_ONEWAY_BA != 0, "one-way in both directions"),
                (e.flags & EF_UP_AB != 0 && e.flags & EF_UP_BA != 0, "up in both directions"),
                (e.kind == EdgeKind::Steps && e.steps == 0, "steps without step count"),
                (
                    (e.level_a == LEVEL_NONE) != (e.level_b == LEVEL_NONE) && e.kind != EdgeKind::Lift,
                    "level known at one end only",
                ),
            ] {
                if ok {
                    bad.push(format!("edge {i}: {msg}"));
                }
            }
        }
        for v in 0..n as u32 {
            if bad.len() > 50 {
                break;
            }
            let inc = g.incident(v);
            if inc.len() as u32 != deg[v as usize] || inc.is_empty() {
                bad.push(format!("node {v}: adjacency has {} edges, expected {}", inc.len(), deg[v as usize]));
            }
            for &e in inc {
                if g.edges[e as usize].a != v && g.edges[e as usize].b != v {
                    bad.push(format!("node {v}: adjacency lists edge {e} which does not touch it"));
                }
            }
        }
        for (i, p) in x.platforms.iter().enumerate() {
            if p.edges.iter().any(|&e| e as usize >= g.edges.len()) {
                bad.push(format!("platform {i}: edge index out of range"));
            }
            if p.pos.is_none() {
                bad.push(format!("platform {i}: no position"));
            }
        }
        for (i, c) in x.carriageways.iter().enumerate() {
            if c.geom_len < 2
                || c.geom_off as usize + c.geom_len as usize > x.carriageway_geom.len()
                || c.name as usize >= x.carriageway_names.len()
            {
                bad.push(format!("carriageway {i}: bad range"));
                break;
            }
        }
        bad
    }
    pub fn odd_junctions(g: &WalkGraph, bbox: Option<&BBox>) -> String {
        let mut s = String::new();
        for n in 0..g.nodes.len() as u32 {
            if bbox.is_some_and(|b| !b.contains(&g.nodes[n as usize])) || g.node_flags[n as usize] & NF_ELEVATOR != 0 {
                continue;
            }
            let lv = flat_levels_at(g, n);
            if lv.len() >= 2 {
                let d: Vec<String> = lv
                    .iter()
                    .map(|x| format!("level {} way {} {}", level_str(x.0), x.1, KIND_NAMES[x.2 as usize]))
                    .collect();
                let _ = writeln!(
                    s,
                    "  {:.6},{:.6}: {}",
                    g.nodes[n as usize].lat_deg(),
                    g.nodes[n as usize].lon_deg(),
                    d.join(" | ")
                );
            }
        }
        s
    }
}
