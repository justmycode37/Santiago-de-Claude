//! How long a journey keeps you outside, and what is over each Swiss boarding point (`shelter.json`). docs/less-outside.md.

use crate::pb;
use kante_core::geo::{polyline, LatLon};
use rustc_hash::FxHashMap;
use std::sync::OnceLock;

/// From `tools/build_platforms.py --shelter`. The one copy: `npm run shared` makes those of the apps from it.
const SHELTER: &str = include_str!("shelter.json");
const REFUGE_MARGIN_S: i64 = 60;
/// How often a change is missed with at least so many seconds in hand, as measured (engine/tools/outside/RESULTS.md).
const MISSED: [(i64, f64); 6] = [(480, 0.03), (240, 0.06), (120, 0.12), (60, 0.2), (30, 0.32), (i64::MIN, 0.49)];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Cover {
    Open,
    Roof,
    Under,
    Indoor,
}
impl Cover {
    /// What a second there weighs against one in the open.
    fn weight(self) -> f64 {
        match self {
            Cover::Open => 1.0,
            Cover::Roof => 0.5,
            Cover::Under => 0.25,
            Cover::Indoor => 0.0,
        }
    }
    fn is_outside(self) -> bool {
        matches!(self, Cover::Open | Cover::Roof)
    }
}
impl From<Cover> for pb::StopCover {
    fn from(c: Cover) -> Self {
        match c {
            Cover::Open => Self::Open,
            Cover::Roof => Self::Roof,
            Cover::Under => Self::Underground,
            Cover::Indoor => Self::Indoors,
        }
    }
}

/// Seconds: outside, the same weighed by what is over you, and what missing the changes is expected to cost, in time and outside.
#[derive(Clone, Debug, Default)]
pub struct Outside {
    pub secs: f64,
    pub cost: f64,
    pub risk: f64,
    pub risk_cost: f64,
    pub waits: Vec<pb::OutsideWait>,
}
impl Outside {
    fn add(&mut self, secs: f64, cover: Cover) {
        if secs <= 0.0 {
            return;
        }
        if cover.is_outside() {
            self.secs += secs;
        }
        self.cost += secs * cover.weight();
    }
    pub fn cost_ms(&self) -> u32 {
        (self.cost * 1000.0).round() as u32
    }
}

type Shelter = FxHashMap<String, (Cover, Option<u32>)>;

/// "delta point,point;…": the stop's number less the one before, then of each of its boarding points the rest of its id, what is over it (o, r, u
/// or i) and the seconds to the nearest place indoors.
fn unpack(packed: &str) -> Shelter {
    let (mut out, mut stop) = (Shelter::default(), 0u32);
    for line in packed.split(';') {
        let Some((delta, points)) = line.split_once(' ') else { continue };
        stop += delta.parse::<u32>().unwrap_or(0);
        for p in points.split(',') {
            let Some(at) = p.find(|c: char| c.is_ascii_lowercase()) else { continue };
            let cover = match p.as_bytes()[at] {
                b'r' => Cover::Roof,
                b'u' => Cover::Under,
                b'i' => Cover::Indoor,
                _ => Cover::Open,
            };
            let id = if at == 0 { stop.to_string() } else { format!("{stop}:{}", &p[..at]) };
            out.insert(id, (cover, p[at + 1..].parse().ok()));
        }
    }
    out
}

fn shelter() -> &'static Shelter {
    static S: OnceLock<Shelter> = OnceLock::new();
    S.get_or_init(|| {
        let v: serde_json::Value = serde_json::from_str(SHELTER).unwrap_or_default();
        unpack(v["s"].as_str().unwrap_or(""))
    })
}

fn over(shelter: &Shelter, quay: &str) -> (Cover, Option<u32>) {
    let id = quay.strip_prefix("ch:1:sloid:").unwrap_or(quay);
    shelter.get(id).or_else(|| shelter.get(id.split(':').next().unwrap_or(id))).copied().unwrap_or((Cover::Open, None))
}

fn walk(w: &pb::Walk, out: &mut Outside) {
    let (secs, pts) = (i64::from(w.arr) - i64::from(w.dep), polyline::decode(&w.geometry));
    if secs <= 0 {
        return;
    }
    let floor = |i: usize| w.levels.get(i).and_then(|l| l.level).unwrap_or(0.0);
    let segs: Vec<(f64, Cover)> = pts
        .windows(2)
        .enumerate()
        .map(|(i, p)| {
            let kind =
                w.covered.iter().rev().find(|c| (c.from as usize..c.to as usize).contains(&i)).map(pb::Covered::kind);
            let cover = match kind {
                Some(pb::CoverKind::Indoors) => Cover::Indoor,
                Some(pb::CoverKind::Underpass) => Cover::Under,
                _ if floor(i) + floor(i + 1) < 0.0 => Cover::Under,
                Some(pb::CoverKind::Arcade | pb::CoverKind::Passage) => Cover::Roof,
                _ => Cover::Open,
            };
            let ll = |(lat, lon)| LatLon { lat, lon };
            (f64::from(ll(p[0]).dist_m(&ll(p[1]))), cover)
        })
        .collect();
    let total: f64 = segs.iter().map(|s| s.0).sum();
    if w.approximate || total <= 0.0 {
        return out.add(secs as f64, Cover::Open);
    }
    for (m, cover) in segs {
        out.add(secs as f64 * m / total, cover);
    }
}

/// Until the next vehicle of the line, when this one is missed.
fn headway(r: &pb::RideLeg) -> f64 {
    let (line, own) = (r.line.as_ref(), r.headway_s.filter(|&s| s > 0));
    f64::from(own.map_or_else(
        || match line.map(pb::Line::mode) {
            Some(pb::Mode::Tram | pb::Mode::Metro) => 450,
            Some(pb::Mode::Bus) => 600,
            Some(pb::Mode::Rail)
                if !line.is_some_and(|l| ["S", "SN"].iter().any(|s| l.category.eq_ignore_ascii_case(s))) =>
            {
                1800
            }
            _ => 900,
        },
        |s| s.min(1800),
    ))
}

pub fn outside(j: &pb::Journey) -> Outside {
    outside_with(shelter(), j)
}

fn outside_with(shelter: &Shelter, j: &pb::Journey) -> Outside {
    let dep_of = |c: Option<&pb::StopCall>| c.and_then(|c| c.dep.or(c.aimed_dep)).map(i64::from);
    let arr_of = |c: Option<&pb::StopCall>| c.and_then(|c| c.arr.or(c.aimed_arr)).map(i64::from);
    // `at`: when you got to where you are now.
    let (mut out, mut at, mut rides, mut k) = (Outside::default(), None::<i64>, 0, 0);
    while let Some(leg) = j.legs.get(k) {
        k += 1;
        let first = match &leg.kind {
            Some(pb::leg::Kind::Ride(r)) => r,
            Some(pb::leg::Kind::Walk(w)) => {
                // (a change on the same platform is no walk)
                if w.kind() == pb::WalkKind::Transfer && w.distance_m == 0 && w.duration_s <= 0 && w.steps.is_empty() {
                    continue;
                }
                walk(w, &mut out);
                at = Some(i64::from(w.arr));
                continue;
            }
            None => continue,
        };
        // Staying seated while it goes on as another trip is one ride.
        let mut last = first;
        while let Some(pb::Leg { kind: Some(pb::leg::Kind::Ride(r)) }) =
            j.legs.get(k).filter(|l| matches!(&l.kind, Some(pb::leg::Kind::Ride(r)) if r.stay_on_board))
        {
            (last, k) = (r, k + 1);
        }
        let (from, dep) = (first.from.as_ref(), dep_of(first.from.as_ref()));
        let (cover, refuge_s) = over(shelter, from.and_then(|c| c.quay.as_ref()).map_or("", |q| q.id.as_str()));
        if let (Some(dep), Some(t)) = (dep, at) {
            if dep > t {
                let standing = arr_of(from).filter(|&a| a < dep).map_or(0, |a| dep - t.max(a));
                let secs = dep - t - standing.max(0);
                let refuge =
                    refuge_s.is_some_and(|s| cover != Cover::Indoor && secs >= 2 * i64::from(s) + REFUGE_MARGIN_S);
                if secs > 0 {
                    out.waits.push(pb::OutsideWait {
                        ride: rides,
                        secs: secs as u32,
                        cover: pb::StopCover::from(cover) as i32,
                        refuge_s,
                        refuge,
                    });
                    if refuge {
                        out.add(2.0 * f64::from(refuge_s.unwrap_or(0)), Cover::Open);
                        out.add(REFUGE_MARGIN_S as f64, cover);
                    } else {
                        out.add(secs as f64, cover);
                    }
                }
            }
            if rides > 0 {
                let risk = MISSED.iter().find(|m| dep - t >= m.0).map_or(0.49, |m| m.1) * headway(first);
                (out.risk, out.risk_cost) = (out.risk + risk, out.risk_cost + risk * cover.weight());
            }
        }
        if let (Some(_), Some(arr)) = (dep, arr_of(last.to.as_ref())) {
            at = Some(arr);
        }
        rides += 1;
    }
    out
}

#[cfg(test)]
pub mod tests {
    use super::*;

    pub fn quay_call(quay: &str, arr: Option<u32>, dep: Option<u32>) -> pb::StopCall {
        pb::StopCall {
            quay: Some(pb::Quay { id: format!("ch:1:sloid:{quay}"), ..Default::default() }),
            arr,
            dep,
            aimed_arr: arr,
            aimed_dep: dep,
            ..Default::default()
        }
    }
    pub fn ride(quay: &str, dep: u32, arr: u32, mode: pb::Mode) -> pb::RideLeg {
        pb::RideLeg {
            line: Some(pb::Line { mode: mode as i32, category: "S".into(), ..Default::default() }),
            from: Some(quay_call(quay, None, Some(dep))),
            to: Some(quay_call("9999:0:1", Some(arr), None)),
            ..Default::default()
        }
    }
    pub fn ride_leg(r: pb::RideLeg) -> pb::Leg {
        pb::Leg { kind: Some(pb::leg::Kind::Ride(r)) }
    }
    /// 75 m a stretch, each under what `covers` says.
    pub fn walk_leg(dep: u32, secs: u32, covers: &[Option<pb::CoverKind>], floors: &[f32]) -> pb::Leg {
        let n = covers.len() as i32;
        pb::Leg {
            kind: Some(pb::leg::Kind::Walk(pb::Walk {
                kind: pb::WalkKind::Transfer as i32,
                dep,
                arr: dep + secs,
                duration_s: secs as i32,
                distance_m: 75 * n as u32,
                geometry: polyline::encode((0..=n).map(|i| (473_700_000, 85_000_000 + i * 10_000))),
                covered: covers
                    .iter()
                    .enumerate()
                    .filter_map(|(i, c)| Some(pb::Covered { kind: (*c)? as i32, from: i as u32, to: i as u32 + 1 }))
                    .collect(),
                levels: floors.iter().map(|&l| pb::Floor { level: Some(l) }).collect(),
                ..Default::default()
            })),
        }
    }
    fn of(legs: Vec<pb::Leg>) -> Outside {
        outside_with(&unpack("1000 0:1r;1000 0:1r60;1000 0:1u;1000 0:1o"), &pb::Journey { legs, ..Default::default() })
    }
    fn near(got: f64, want: f64) {
        assert!((got - want).abs() < 0.5, "{got}, not {want}");
    }
    const TRAM: pb::Mode = pb::Mode::Tram;

    #[test]
    fn walks_waits_and_refuges_are_counted_by_what_is_over_you() {
        let (open, roof, inside) = (None, Some(pb::CoverKind::Arcade), Some(pb::CoverKind::Indoors));
        near(of(vec![walk_leg(0, 400, &[open, open, inside, inside], &[])]).secs, 200.0);
        let under = of(vec![walk_leg(0, 300, &[open; 3], &[0.0, 0.0, 0.0, -1.0])]);
        near(under.secs, 200.0);
        near(under.cost, 225.0);
        let arcade = of(vec![walk_leg(0, 200, &[roof, open], &[])]);
        near(arcade.secs, 200.0);
        near(arcade.cost, 150.0);
        let guessed = of(vec![pb::Leg {
            kind: Some(pb::leg::Kind::Walk(pb::Walk {
                dep: 0,
                arr: 90,
                distance_m: 100,
                approximate: true,
                ..Default::default()
            })),
        }]);
        near(guessed.cost, 90.0);

        let to = |quay: &str, dep: u32| of(vec![walk_leg(0, 60, &[open], &[]), ride_leg(ride(quay, dep, 2000, TRAM))]);
        let wait = |o: &Outside| (o.waits[0].secs, o.waits[0].cover(), o.waits[0].refuge);
        let (roofed, unknown, indoors, short) =
            (to("1000:0:1", 240), to("5555:0:1", 240), to("2000:0:1", 660), to("2000:0:1", 200));
        assert_eq!(
            (wait(&roofed), wait(&unknown)),
            ((180, pb::StopCover::Roof, false), (180, pb::StopCover::Open, false))
        );
        assert_eq!((wait(&indoors), wait(&short).2), ((600, pb::StopCover::Roof, true), false));
        near(roofed.cost, 150.0);
        near(unknown.cost, 240.0);
        near(indoors.secs, 60.0 + 120.0 + 60.0);

        let mut standing = ride("1000:0:1", 300, 900, TRAM);
        standing.from.as_mut().unwrap().arr = Some(200);
        assert_eq!(of(vec![walk_leg(0, 120, &[open], &[]), ride_leg(standing)]).waits[0].secs, 80);
    }

    #[test]
    fn a_change_costs_what_missing_it_would() {
        let change = |quay: &str, dep: u32, mode| {
            of(vec![
                ride_leg(ride("1000:0:1", 0, 600, mode)),
                walk_leg(600, 60, &[None], &[]),
                ride_leg(ride(quay, dep, 1900, mode)),
            ])
        };
        let (tight, easy) = (change("4000:0:1", 660, TRAM), change("3000:0:1", 960, TRAM));
        near(tight.risk, 0.49 * 450.0);
        near(tight.risk_cost, 0.49 * 450.0);
        near(easy.risk, 0.06 * 450.0);
        near(easy.risk_cost, 0.06 * 450.0 * 0.25);
        near(change("4000:0:1", 660, pb::Mode::Rail).risk, 0.49 * 900.0);
        let mut on = ride("4000:0:1", 700, 1900, TRAM);
        on.stay_on_board = true;
        let seated = of(vec![
            ride_leg(ride("1000:0:1", 0, 600, TRAM)),
            ride_leg(on),
            walk_leg(1900, 60, &[None], &[]),
            ride_leg(ride("1000:0:1", 2100, 2500, TRAM)),
        ]);
        assert_eq!(seated.waits.iter().map(|w| w.ride).collect::<Vec<_>>(), [1]);
        near(seated.risk, 0.12 * 450.0);
    }

    #[test]
    fn the_shelter_data_is_read_whole() {
        let q = unpack("10 0:1751r43,i,1:1o42;5 A:1:2u;8500000 r");
        for (id, want) in [
            ("ch:1:sloid:10:0:1751", (Cover::Roof, Some(43))),
            ("10", (Cover::Indoor, None)),
            ("10:9:9", (Cover::Indoor, None)),
            ("10:1:1", (Cover::Open, Some(42))),
            ("15:A:1:2", (Cover::Under, None)),
            ("8500015", (Cover::Roof, None)),
            ("7", (Cover::Open, None)),
        ] {
            assert_eq!(over(&q, id), want, "{id}");
        }
        assert!(shelter().len() > 15_000);
    }
}
