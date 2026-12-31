//! What there is to read on a level: its platforms' numbers and sectors, what its passages are called, its shops and
//! its ways out, as the station's model has them.
use super::plan::{Floor, Plan, Slab, Stop};
use super::*;
use std::collections::{BTreeMap, BTreeSet};

/// Metres from the top of a flight to the place or the way out it is called after, and between two signs with the same
/// words.
const BESIDE: f64 = 45.;
const APART: f64 = 90.;
/// From this zoom on each side of an island has its own number.
const EDGES: f64 = 18.;

#[derive(Serialize)]
pub(super) struct Sign {
    /// Which of the levels one can look at.
    pub floor: usize,
    /// `island`: two platforms with one floor between their tracks, as they are written on site ("41/42"). `up`: a
    /// flight from under the street that comes out there.
    pub kind: String,
    pub text: String,
    pub xy: Point,
    /// Of a platform: the number of its stop (UIC).
    #[serde(skip_serializing_if = "Option::is_none")]
    stop: Option<String>,
    /// The zooms it is read at.
    from: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    to: Option<f64>,
}

fn far(a: Point, b: Point) -> f64 {
    len(sub(a, b))
}
fn words(name: &str) -> String {
    name.split('(').next().unwrap_or_default().trim().into()
}

struct Place {
    level: f64,
    name: String,
    xy: Point,
}
struct Up {
    away: f64,
    place: Place,
}

#[derive(Default)]
struct Signs {
    out: Vec<Sign>,
    said: HashMap<(usize, bool, String), Line>,
}
impl Signs {
    fn add(&mut self, floors: &[&Floor], kind: &str, text: &str, level: f64, xy: Point, stop: Option<&str>) {
        let Some(floor) = floors.iter().position(|f| f.id == level) else { return };
        // (a passage of three pieces has its name three times: once is enough; and a sector is the same on both sides
        // of an island)
        if matches!(kind, "passage" | "up" | "exit" | "sector") {
            let is_sector = kind == "sector";
            let known = self.said.entry((floor, is_sector, text.into())).or_default();
            if known.iter().any(|&p| far(p, xy) < if is_sector { 15. } else { APART }) {
                return;
            }
            known.push(xy);
        }
        let from = match kind {
            "platform" | "island" | "passage" => 16.2,
            "exit" | "up" => 16.8,
            "shop" => 17.6,
            "sector" => 17.8,
            "tickets" => 18.6,
            _ => 17.4,
        };
        let to = (kind == "island").then_some(EDGES);
        self.out.push(Sign { floor, kind: kind.into(), text: text.into(), xy, stop: stop.map(Into::into), from, to });
    }
}

pub(super) fn signs(plan: &Plan) -> Vec<Sign> {
    let (m, s) = (&plan.model, &plan.solid);
    let floors = plan.offered();
    let mut out = Signs::default();
    let level_at = |z: f64| {
        let nearest = s.levels.iter().min_by(|a, b| (a.z - z).abs().total_cmp(&(b.z - z).abs()));
        nearest.filter(|l| (l.z - z).abs() < 1.).map(|l| l.id)
    };
    let trains: Vec<_> = m.trains().collect();
    let islands = islands(&trains, &s.slabs);
    let other = |n: usize| {
        islands.iter().find_map(|&(a, b)| if a == n { Some(b) } else { (b == n).then_some(a) })
    };
    let numbers: Vec<_> = trains
        .iter()
        .enumerate()
        .map(|(n, (t, _))| Number { level: t.level, xy: t.xy, other: other(n) })
        .collect();
    let (edges, middles) = sign_places(&numbers, plan);
    for ((t, platform), xy) in trains.iter().zip(edges) {
        out.add(&floors, "platform", platform, t.level, xy, Some(&t.uic));
    }
    for (a, b) in islands {
        let ((t, one), (_, two)) = (trains[a], trains[b]);
        out.add(&floors, "island", &format!("{one}/{two}"), t.level, middles[a], Some(&t.uic));
    }
    for c in &m.sectors {
        if let (Some(name), Some(xy), Some(platform)) = (&c.name, c.xy, &c.platform) {
            if let Some((t, _)) = trains.iter().find(|t| t.1 == platform && !name.is_empty()) {
                out.add(&floors, "sector", name, t.level, xy, None);
            }
        }
    }
    let exits: Vec<_> = m
        .entrances
        .iter()
        .filter_map(|e| Some(Place { level: e.level, name: words(e.name.as_ref().filter(|n| !n.is_empty())?), xy: e.xy }))
        .collect();
    for e in &exits {
        out.add(&floors, "exit", &e.name, e.level, e.xy, None);
    }
    let places: Vec<_> = s
        .labels
        .iter()
        .filter(|l| l.kind == "place" && !l.text.is_empty())
        .filter_map(|l| Some(Place { level: level_at(l.z)?, name: words(&l.text), xy: [l.x, l.y] }))
        .collect();
    for l in &places {
        if !exits.iter().any(|e| e.level == l.level && e.name == l.name) {
            out.add(&floors, "passage", &l.name, l.level, l.xy, None);
        }
    }
    // (where one comes out: the nearest way out or square at the top of the flight, the best flight for each)
    let mut ups = BTreeMap::<String, Up>::new();
    for c in s.connectors.iter().filter(|c| !c.is_lift()) {
        let Some(lo) = c.pts.iter().min_by(|a, b| a[2].total_cmp(&b[2])) else { continue };
        let hi = c.pts.iter().fold(lo, |a, b| if b[2] > a[2] { b } else { a });
        let Some(from) = level_at(lo[2]).filter(|&l| l < 0.) else { continue };
        if level_at(hi[2]) != Some(0.) {
            continue;
        }
        for e in exits.iter().chain(&places).filter(|e| e.level == 0.) {
            let id = format!("{from} {}", e.name);
            let away = far(e.xy, [hi[0], hi[1]]);
            if away < ups.get(&id).map_or(BESIDE, |u| u.away) {
                let place = Place { level: from, name: e.name.clone(), xy: [lo[0], lo[1]] };
                ups.insert(id, Up { away, place });
            }
        }
    }
    for Up { place: p, .. } in ups.values() {
        out.add(&floors, "up", &p.name, p.level, p.xy, None);
    }
    // (a shop that stands empty has no name one looks for)
    for r in s.rooms.iter().filter(|r| r.ring.len() > 2) {
        let name = r.name.as_deref().unwrap_or_default();
        if !["", "vacant", "toilets", "bahnhof"].contains(&name.to_lowercase().as_str()) {
            let sum = r.ring.iter().fold([0., 0.], |a, &p| add(a, p, 1.));
            out.add(&floors, "shop", name, r.level, sum.map(|v| v / r.ring.len() as f64), None);
        }
    }
    for p in &m.pois {
        if matches!(p.kind.as_str(), "toilets" | "lockers" | "info" | "meeting-point" | "tickets") {
            out.add(&floors, &p.kind, p.name.as_deref().unwrap_or_default(), p.level, p.xy, None);
        }
    }
    // (an island has one sign from afar, and one at each edge from near)
    let island = |s: &&Sign| s.kind == "island";
    let paired: Vec<(usize, String)> = out
        .out
        .iter()
        .filter(island)
        .flat_map(|s| s.text.split('/').map(|t| (s.floor, t.into())).collect::<Vec<_>>())
        .collect();
    for s in out.out.iter_mut().filter(|s| s.kind == "platform") {
        if paired.iter().any(|(f, t)| *f == s.floor && *t == s.text) {
            s.from = EDGES;
        }
    }
    out.out
}

/// Platforms one after the other whose people stand on the same floor: by the ways to them, in a plan (it has none) by
/// the floor itself. Returns the two of each, by their places in `trains`.
fn islands(trains: &[(&Stop, &str)], slabs: &[Slab]) -> Vec<(usize, usize)> {
    let next = |i: usize| {
        let (a, platform) = trains[i];
        if !platform.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        let next = (platform.parse::<u64>().ok()? + 1).to_string();
        let k = trains.iter().position(|(b, p)| *p == next && b.level == a.level && b.uic == a.uic)?;
        let b = trains[k].0;
        let is_one = if a.nodes.is_empty() && b.nodes.is_empty() {
            slabs.iter().any(|s| s.level == a.level && is_on(s, a.xy) && is_on(s, b.xy))
        } else {
            let (own, others): (BTreeSet<_>, BTreeSet<_>) = (a.nodes.iter().collect(), b.nodes.iter().collect());
            let both = own.intersection(&others).count();
            both > 0 && both * 2 >= own.len().min(others.len())
        };
        is_one.then_some((i, k))
    };
    (0..trains.len()).filter_map(next).collect()
}
/// On it, or at its edge, where a platform's own place is.
fn is_on(s: &Slab, p: Point) -> bool {
    s.rings.first().is_some_and(|r| r.len() > 2 && (inside(p, r) || edges(r).any(|e| distance(p, e) < 2.)))
}

struct Number {
    level: f64,
    xy: Point,
    /// The other of its island.
    other: Option<usize>,
}
/// Where the numbers of a level's platforms stand: each platform's own, and that of its island (its own, where it is
/// none). A platform has its place in its middle, and side by side they are a few metres apart: from a little further
/// off one number would lie on the next. So every other one goes along its platform until it has room beside the next.
fn sign_places(all: &[Number], plan: &Plan) -> (Line, Line) {
    /// Metres one goes to either side of its middle, and how far from the others it has to be then; how far the two
    /// numbers at an island's edges go apart.
    const ASIDE: f64 = 45.;
    const ROOM: f64 = 45.;
    const SPREAD: f64 = 6.;
    let mut middles: Line =
        all.iter().map(|p| p.other.map_or(p.xy, |o| add(p.xy, sub(all[o].xy, p.xy), 0.5))).collect();
    let mut places: Line = all.iter().map(|p| p.xy).collect();
    for floor in &plan.solid.levels {
        // (an island once, by the lower of its two)
        let mut row: Vec<_> = (0..all.len())
            .filter(|&n| all[n].level == floor.id && all[n].other.is_none_or(|o| n < o))
            .collect();
        let tracks: Vec<&Line> = plan
            .solid
            .tracks
            .iter()
            .filter(|t| !t.is_tram() && t.line.len() > 1 && (t.z + 0.5 - floor.z).abs() < 1.6)
            .map(|t| &t.line)
            .collect();
        let slabs: Vec<_> = plan.solid.slabs.iter().filter(|s| s.level == floor.id).collect();
        let Some(along) = row.first().and_then(|&n| way_at(middles[n], &tracks)) else { continue };
        // (from one side of the station to the other)
        row.sort_by(|&a, &b| cross(along, middles[a]).total_cmp(&cross(along, middles[b])));
        let moved = |p: Point, by: f64| moved_along(p, by, along, &tracks, &slabs);
        for (k, &n) in row.iter().enumerate() {
            // (the first stays in the middle, the next goes to one side, the one after that to the other)
            let mut best = (f64::NEG_INFINITY, 0.);
            for by in [0., 1., -1., 0.5, -0.5, 1.5, -1.5].map(|f| f * ASIDE) {
                let p = moved(middles[n], by);
                let room = row[..k].iter().map(|&m| far(middles[m], p)).fold(f64::INFINITY, f64::min);
                if room > best.0 {
                    best = (room, by);
                }
                if room >= ROOM {
                    break;
                }
            }
            let by = best.1;
            middles[n] = moved(middles[n], by);
            let Some(other) = all[n].other else {
                places[n] = middles[n];
                continue;
            };
            let spread = if dot(sub(places[other], places[n]), along) < 0. { SPREAD } else { -SPREAD };
            places[n] = moved(places[n], by + spread);
            places[other] = moved(places[other], by - spread);
            middles[other] = middles[n];
        }
    }
    (places, middles)
}
/// The way the nearest track goes there.
fn way_at(p: Point, tracks: &[&Line]) -> Option<Point> {
    let all = tracks.iter().flat_map(|t| t.windows(2)).map(|s| [s[0], s[1]]);
    let [a, b] = all
        .filter(|[a, b]| a != b)
        .map(|s| (distance(p, s), s))
        .reduce(|best, s| if s.0 < best.0 { s } else { best })?
        .1;
    let l = far(a, b);
    Some(sub(b, a).map(|v| v / l))
}
/// Along the nearest track, as far beside it as it was; less far where its platform ends before that.
fn moved_along(p: Point, by: f64, along: Point, tracks: &[&Line], slabs: &[&Slab]) -> Point {
    if by == 0. {
        return p;
    }
    let gone = |d: f64| {
        // (a few metres at a time: platforms are bent)
        (0..10).try_fold(p, |q, _| {
            let w = way_at(q, tracks)?;
            let d = if dot(w, along) < 0. { -d } else { d };
            Some(add(q, w, d / 10.))
        })
    };
    let own: Vec<_> = slabs.iter().filter(|s| is_on(s, p)).collect();
    [1., 0.6, 0.3]
        .iter()
        .map(|share| gone(by * share).unwrap_or(p))
        .find(|&q| own.is_empty() || own.iter().any(|s| is_on(s, q)))
        .unwrap_or(p)
}

// What a level is called

/// "1", "−1", "0".
pub(super) fn signed(level: f64) -> String {
    let r = (level * 10.).round() / 10.;
    format!("{}{}", if r < 0. { "−" } else { "" }, r.abs())
}
/// "3–18", "1–13, 49–50": numbers far apart are two groups. A platform without a number stands by itself.
fn range(platforms: BTreeSet<&str>) -> String {
    let number = |p: &str| p[..p.bytes().take_while(u8::is_ascii_digit).count()].parse::<u64>().ok();
    let mut out: Vec<(u64, u64)> = vec![];
    for k in platforms.iter().filter_map(|p| number(p)).collect::<BTreeSet<_>>() {
        match out.last_mut() {
            Some(last) if k - last.1 <= 9 => last.1 = k,
            _ => out.push((k, k)),
        }
    }
    let said = out.into_iter().map(|(a, b)| if a == b { a.to_string() } else { format!("{a}–{b}") });
    let others = platforms.iter().filter(|p| number(p).is_none()).map(|p| p.to_string());
    said.chain(others).collect::<Vec<_>>().join(", ")
}
/// What a level is called in a list: by its platforms, which is what one looks for; else as the station calls it. The
/// host has the words for it.
#[derive(Serialize)]
pub(super) struct Name {
    /// `platform` and `platforms` with their numbers, `place` with its name as the model has it, or `level` with its
    /// number.
    kind: &'static str,
    text: String,
}
pub(super) fn name(l: &Floor, plan: &Plan) -> Name {
    let own: BTreeSet<_> = plan.model.trains().filter(|(s, _)| s.level == l.id).map(|t| t.1).collect();
    let (kind, text) = match own.len() {
        0 if l.name.is_empty() => ("level", signed(l.number())),
        0 => ("place", l.name.clone()),
        1 => ("platform", own.into_iter().collect()),
        _ => ("platforms", range(own)),
    };
    Name { kind, text }
}
