//! A level as a plan, for a map that lies flat: outlines in the map's metres.
use super::field::{area, Field, Ring};
use super::plan::{Floor, Plan};
use super::*;

#[derive(Serialize, Deserialize)]
struct Slab {
    rings: Vec<Line>,
    /// Trains stop at it.
    platform: bool,
}
#[derive(Serialize, Deserialize)]
struct Flight {
    kind: String,
    ring: Line,
}
#[derive(Serialize, Deserialize)]
pub struct Flat {
    /// What one looks into, each with its holes.
    ground: Vec<Vec<Line>>,
    floors: Vec<Slab>,
    rooms: Vec<Line>,
    stairs: Vec<Flight>,
    lifts: Vec<Line>,
    walls: Vec<Line>,
    tracks: Vec<Line>,
}
impl Flat {
    pub fn new(l: &Floor, plan: &Plan, field: &Field, rings: &[Ring], scale: Point) -> Self {
        let s = &plan.solid;
        // (a plan needs no more than centimetres)
        let cm = |p: Point| p.map(|v| (v * 100.).round() / 100.);
        let on = |r: &[Point]| -> Line { r.iter().map(|p| cm([p[0] * scale[0], p[1] * scale[1]])).collect() };
        let survey = || s.av.iter();
        let floors = plan
            .slabs(l.id)
            .filter(|b| b.rings[0].first().is_some_and(|p| field.at([p[0] * scale[0], p[1] * scale[1]]) > -0.5))
            .map(|b| {
                let r = &b.rings[0];
                let mid = r.iter().fold([0., 0.], |a, &p| self::add(a, p, 1.)).map(|v| v / r.len() as f64);
                // (what trains stop at has a platform of the model over most of it)
                let platform = plan.model.platforms(l.id).any(|p| inside(mid, p));
                Slab { rings: b.rings.iter().map(|r| on(r)).collect(), platform }
            });
        let fills = survey().flat_map(|a| &a.fills).filter(|f| f.level == l.id);
        let walls = s.walls.iter().filter(|w| w.kind == "wall").chain(survey().flat_map(|a| &a.walls));
        let flights = s.connectors.iter().filter(|c| !c.is_lift() && c.pts.len() > 1);
        let lifts = s.connectors.iter().filter(|c| c.is_lift() && c.zs.iter().any(|z| (z - l.z).abs() < 0.8));
        Self {
            ground: grouped(rings)
                .into_iter()
                .map(|g| g.into_iter().map(|r| r.into_iter().map(cm).collect()).collect())
                .collect(),
            floors: floors.chain(fills.map(|f| Slab { rings: vec![on(&f.ring)], platform: false })).collect(),
            rooms: s.rooms.iter().filter(|r| r.level == l.id && r.ring.len() > 2).map(|r| on(&r.ring)).collect(),
            stairs: flights
                .filter(|c| c.pts.iter().any(|p| (p[2] - l.z).abs() < 0.6))
                .map(|c| Flight { kind: c.kind.clone(), ring: on(&wide(&c.line(), c.wide() / 2.)) })
                .collect(),
            lifts: lifts.filter_map(|c| c.xy).map(|p| on(&mesh::square(p, 1.2))).collect(),
            walls: walls.filter(|w| w.level == l.id).map(|w| on(&w.line)).collect(),
            tracks: s.tracks.iter().filter(|t| !t.is_tram() && t.level == l.id).map(|t| on(&t.line)).collect(),
        }
    }
}
/// A line as an area, so far to either side.
fn wide(line: &[Point], half: f64) -> Line {
    let side = |i: usize, k: f64| {
        let d = sub(line[(i + 1).min(line.len() - 1)], line[i.saturating_sub(1)]);
        let l = len(d).max(1e-9);
        add(line[i], [-d[1], d[0]], k * half / l)
    };
    (0..line.len()).map(|i| side(i, 1.)).chain((0..line.len()).rev().map(|i| side(i, -1.))).collect()
}
/// Each outline, with the holes that lie in it.
fn grouped(rings: &[Ring]) -> Vec<Vec<Line>> {
    let all: Vec<_> = rings.iter().map(|r| thin(&r.points)).collect();
    let (mut whole, holes): (Vec<_>, Vec<_>) = all.into_iter().partition(|r| area(r) > 0.);
    whole.sort_by(|a, b| area(a).total_cmp(&area(b)));
    let mut out: Vec<_> = whole.into_iter().map(|r| vec![r]).collect();
    for h in holes {
        if let Some(around) = out.iter_mut().find(|w| inside(h[0], &w[0])) {
            around.push(h);
        }
    }
    out
}
/// Without the points on a straight line: a metre's steps are more than a plan needs.
fn thin(r: &Line) -> Line {
    let mut out = vec![r[0]];
    let mut last = r[0];
    for i in 1..r.len() {
        let d = sub(r[(i + 1) % r.len()], last);
        let l = len(d);
        if l < 1e-6 || cross(d, sub(r[i], last)).abs() / l > 0.12 {
            last = r[i];
            out.push(last);
        }
    }
    out
}
