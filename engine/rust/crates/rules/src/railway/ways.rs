use super::{geometry::*, routing::*, survey::*};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Deserialize)]
pub(super) struct Way {
    pub text: String,
    pub start: f64,
    pub end: f64,
    pub line: Option<Line>,
    #[serde(default)]
    pub fixed: bool,
}
impl Way {
    fn raw(&self) -> Line {
        self.line.clone().and_then(Line::checked).unwrap_or_else(|| {
            Line::measured(crate::geo::decode(&self.text).iter().map(|p| Point(p.lon, p.lat)).collect())
        })
    }
}
#[derive(Deserialize)]
pub(super) struct Vehicle {
    pub mode: i32,
    pub from: Point,
    pub to: Point,
    pub standing: bool,
    pub point: Option<Point>,
    pub behind: Option<Way>,
    pub way: Option<Way>,
    pub onward: Option<Way>,
    #[serde(default)]
    pub sides: [usize; 2],
}
#[derive(Deserialize)]
pub(super) struct StopTimes {
    pub trip: String,
    pub mode: i32,
    pub from: Point,
    pub to: Point,
    pub standing: bool,
    pub dep: f64,
    pub arr: f64,
    pub t: Option<f64>,
    pub next: Option<f64>,
    #[serde(default)]
    pub paths: Vec<Option<String>>,
    #[serde(default)]
    pub sides: [usize; 2],
}
#[derive(Serialize)]
pub(super) struct Assignment {
    pub sides: [usize; 2],
    pub starts: Vec<Option<Point>>,
}
struct Berth {
    side: usize,
    from: f64,
    to: f64,
}
type Key = (i32, String, Option<(u64, u64)>);
#[derive(Default)]
pub(super) struct Session {
    paths: HashMap<Key, (Line, i64)>,
    starts: HashMap<(i32, String), (Point, i64)>,
    berths: HashMap<(u64, u64), HashMap<String, Berth>>,
    /// Whole hops, for a host that leaves their ways here (`placement`).
    pub placed: super::placement::Kept,
    /// The latest one that was told.
    pub turn: i64,
}
fn key(p: Point) -> (u64, u64) {
    (p.0.to_bits(), p.1.to_bits())
}
impl Session {
    pub fn keep(&mut self, since: i64, most: Option<usize>) -> usize {
        fn trim<K: Eq + std::hash::Hash + Clone, V>(map: &mut HashMap<K, (V, i64)>, since: i64, most: Option<usize>) {
            map.retain(|_, (_, used)| *used >= since);
            if let Some(n) = most.filter(|&n| map.len() > n) {
                let mut keys: Vec<_> = map.iter().map(|(k, v)| (k.clone(), v.1)).collect();
                keys.sort_by_key(|x| x.1);
                for (k, _) in keys.into_iter().take(map.len() - n) {
                    map.remove(&k);
                }
            }
        }
        trim(&mut self.paths, since, most);
        trim(&mut self.starts, since, most);
        self.paths.len()
    }
    /// What is used now was not last used earlier, whoever asks.
    fn told(&mut self, turn: i64) -> i64 {
        self.turn = self.turn.max(turn);
        self.turn
    }
    pub fn count(&self) -> usize {
        self.paths.len()
    }
    pub fn assign(&mut self, hops: &[StopTimes], platforms: Option<&Platforms>, turn: i64) -> Vec<Assignment> {
        let turn = self.told(turn);
        let mut out: Vec<_> = hops
            .iter()
            .map(|v| {
                let starts = v
                    .paths
                    .iter()
                    .map(|path| {
                        self.starts.get_mut(&(v.mode, path.as_ref()?.clone())).map(|(p, used)| {
                            *used = turn;
                            *p
                        })
                    })
                    .collect();
                Assignment { sides: v.sides, starts }
            })
            .collect();
        let Some(platforms) = platforms else { return out };
        let mut ids: Vec<_> = (0..hops.len()).collect();
        let time = |v: &StopTimes| if v.standing { 0. } else { v.arr };
        ids.sort_by(|&a, &b| time(&hops[a]).total_cmp(&time(&hops[b])).then(hops[a].trip.cmp(&hops[b].trip)));
        for i in ids {
            let v = &hops[i];
            if v.mode != 1 || v.trip.is_empty() {
                continue;
            }
            let mut choose = |p, from, to| {
                if platforms.get(p).len() < 2 {
                    return 0;
                }
                let at = self.berths.entry(key(p)).or_default();
                let side = at.get(&v.trip).map(|b| b.side).unwrap_or_else(|| {
                    let mut counts = [0, 0];
                    for b in at.values().filter(|b| b.from < to && b.to > from) {
                        counts[b.side] += 1
                    }
                    usize::from(counts[0] > counts[1])
                });
                at.insert(v.trip.clone(), Berth { from, to, side });
                side
            };
            out[i].sides = if v.standing {
                [choose(v.from, v.t.unwrap_or(v.dep).min(v.dep) - 60., v.dep + 30.); 2]
            } else {
                [
                    choose(v.from, v.dep - 60., v.dep + 30.),
                    choose(v.to, v.arr - 60., v.next.unwrap_or(v.arr + 60.) + 30.),
                ]
            };
        }
        if let Some(now) = hops.iter().filter_map(|v| v.t).max_by(f64::total_cmp) {
            self.berths.retain(|_, at| {
                at.retain(|_, b| b.to > now - 300.);
                !at.is_empty()
            });
        }
        out
    }
    /// A way is first seen as the next one. Remember where it joined the preceding track when that hop disappears.
    pub fn path(
        &mut self,
        g: &Graph,
        w: &Way,
        mode: i32,
        turn: i64,
        after: Option<Option<Point>>,
    ) -> (Line, Option<Point>) {
        // Passing loops have two sides with the same encoded centre line. Preserve the rendered side.
        if w.fixed {
            return (w.raw(), None);
        }
        let turn = self.told(turn);
        let name = (mode, w.text.clone());
        let (own, used) = self.paths.entry((mode, w.text.clone(), None)).or_insert_with(|| {
            let line = w.raw();
            let matched = g.match_line(&line, mode, None);
            (matched.unwrap_or(line), turn)
        });
        *used = turn;
        let own = own.clone();
        if w.start > 0. {
            return (own, None);
        }
        let from = after.unwrap_or_else(|| self.starts.get(&name).map(|s| s.0));
        let Some(end) = from.filter(|e| {
            own.pts.first().is_some_and(|&p| {
                let d = e.distance(p);
                d > 0.5 && d < 30.
            })
        }) else {
            self.starts.remove(&name);
            return (own, None);
        };
        let (led, used) = self.paths.entry((mode, w.text.clone(), Some(key(end)))).or_insert_with(|| {
            let led = g
                .match_line(&w.raw(), mode, Some(end))
                .filter(|l| l.pts.first().is_some_and(|p| p.distance(end) < 0.5));
            (led.unwrap_or_else(|| own.clone()), turn)
        });
        *used = turn;
        if led.pts.first().is_some_and(|p| p.distance(end) < 0.5) {
            self.starts.insert(name, (end, turn));
            (led.clone(), Some(end))
        } else {
            self.starts.remove(&name);
            (own, None)
        }
    }
    pub fn vehicle(&mut self, g: &Graph, platforms: &Platforms, v: &Vehicle, turn: i64) -> Output {
        if !matches!(v.mode, 1 | 2 | 4 | 6 | 8) {
            return Output::default();
        }
        let mut previous = None;
        let mut read = |way: Option<&Way>| {
            let Some(w) = way else {
                previous = None;
                return None;
            };
            let (line, start) = self.path(g, w, v.mode, turn, previous);
            previous = Some(if w.end >= 1. { line.pts.last().copied() } else { None });
            if line.pts.len() < 2 {
                return None;
            }
            Some(Section { line, start, fixed: w.fixed, span: (w.start, w.end) })
        };
        let behind = read(v.behind.as_ref());
        let now = if v.standing { None } else { read(v.way.as_ref()) };
        let next = read(v.onward.as_ref());
        let track = |p, a: Option<&Section>, b: Option<&Section>, side| {
            if v.mode != 1 {
                return None;
            }
            let parts: Vec<_> =
                [a.and_then(|w| w.part(true)), b.and_then(|w| w.part(false))].into_iter().flatten().collect();
            g.track(p, &parts, side, platforms)
        };
        let from = track(v.from, behind.as_ref(), if v.standing { next.as_ref() } else { now.as_ref() }, v.sides[0]);
        let to = if v.standing { from.clone() } else { track(v.to, now.as_ref(), next.as_ref(), v.sides[1]) };
        let point = if !v.standing {
            None
        } else if v.mode == 1 {
            from.as_ref().map(|t| t.at)
        } else if v.point.is_some() {
            behind
                .as_ref()
                .filter(|w| w.span.1 >= 1.)
                .and_then(|w| w.line.pts.last())
                .or_else(|| next.as_ref().filter(|w| w.span.0 <= 0.).and_then(|w| w.line.pts.first()))
                .copied()
                .filter(|p| p.distance(v.from) < 60.)
        } else {
            None
        };
        let finish = |section: Option<Section>, a: Option<&Track>, b: Option<&Track>| {
            let w = section?;
            if w.fixed {
                return None;
            }
            let aligned = align(&w.line, a, b);
            let (side_from, side_to) =
                if aligned.is_some() { (a.map(|t| t.at), b.map(|t| t.at)) } else { (w.start, None) };
            let line = aligned.unwrap_or(w.line);
            let beyond = (v.mode != 6).then(|| {
                let start = g.beyond(&line.pts.iter().rev().copied().collect::<Vec<_>>()).reversed();
                let end = g.beyond(&line.pts);
                Beyond {
                    start: start.pts,
                    end: end.pts,
                    before: start.ends,
                    after: end.ends,
                    levels: [start.tunnel, end.tunnel],
                }
            });
            Some(Laid { line, side_from, side_to, beyond })
        };
        Output {
            behind: finish(behind, None, from.as_ref()),
            way: finish(now, from.as_ref(), to.as_ref()),
            onward: finish(next, to.as_ref(), None),
            point,
        }
    }
}
struct Section {
    line: Line,
    fixed: bool,
    start: Option<Point>,
    span: (f64, f64),
}
impl Section {
    fn part(&self, into: bool) -> Option<Part> {
        let (a, b) = self.span;
        if b <= a {
            return None;
        }
        let whole = self.line.len() * 1000. / (b - a);
        let (left, right) = (a * whole, (1. - b) * whole);
        let (before, beyond) = if into { (right, left) } else { (left, right) };
        Some(Part { line: self.line.clone(), before, beyond, into })
    }
}
#[derive(Serialize)]
pub(super) struct Beyond {
    pub start: Vec<Point>,
    pub end: Vec<Point>,
    pub before: Option<f64>,
    pub after: Option<f64>,
    /// As `Line::tunnel`, of its start and its end.
    pub levels: [Option<Vec<u8>>; 2],
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Laid {
    #[serde(flatten)]
    pub line: Line,
    pub side_from: Option<Point>,
    pub side_to: Option<Point>,
    pub beyond: Option<Beyond>,
}
#[derive(Default, Serialize)]
pub(super) struct Output {
    pub behind: Option<Laid>,
    pub way: Option<Laid>,
    pub onward: Option<Laid>,
    pub point: Option<Point>,
}

#[derive(Deserialize)]
pub(super) struct Ride {
    pts: Vec<Point>,
    mode: i32,
    stops: Vec<(usize, Point)>,
    looped: Option<Line>,
}
impl Ride {
    pub fn lay(self, g: &Graph, platforms: &Platforms) -> Option<Line> {
        let stops = self.stops;
        if stops.len() < 2 || stops.windows(2).any(|s| s[0].0 >= s[1].0) || stops.last()?.0 >= self.pts.len() {
            return None;
        }
        let own = Line::measured(self.pts);
        if let Some(mut l) = self.looped.and_then(Line::checked).filter(|l| l.len() > 0. && self.mode == 6) {
            let scale = own.len() / l.len();
            for d in &mut l.cum {
                *d *= scale
            }
            return Some(l);
        }
        let matched = g.match_line(&own, self.mode, None);
        if self.mode != 1 {
            return matched;
        }
        let way = matched.as_ref().unwrap_or(&own);
        let distances: Vec<_> = stops.iter().map(|s| own.cum[s.0]).collect();
        let hops: Vec<_> = distances.windows(2).map(|d| way.part(d[0], d[1])).collect();
        let tracks: Vec<_> = stops
            .iter()
            .enumerate()
            .map(|(i, &(_, p))| {
                let mut parts = Vec::new();
                if i > 0 {
                    parts.push(Part { line: hops[i - 1].clone(), before: 0., beyond: 0., into: true })
                }
                if let Some(h) = hops.get(i) {
                    parts.push(Part { line: h.clone(), before: 0., beyond: 0., into: false })
                }
                g.track(p, &parts, 0, platforms)
            })
            .collect();
        if tracks.iter().all(Option::is_none) {
            return matched;
        }
        let mut out = Line::default();
        for (&p, &d) in way.pts.iter().zip(&way.cum).take_while(|&(_, d)| *d < distances[0]) {
            out.add(p, d)
        }
        let mut add = |l: &Line, base: f64| {
            for (&p, &d) in l.pts.iter().zip(&l.cum) {
                out.push(p, d + base, 0.)
            }
        };
        for (i, h) in hops.iter().enumerate() {
            add(align(h, tracks[i].as_ref(), tracks[i + 1].as_ref()).as_ref().unwrap_or(h), distances[i]);
        }
        let last = *distances.last()?;
        add(&way.part(last, way.len()), last);
        let level = |t: &Vec<u8>, d| t.get(crate::geo::seg_at(&way.cum, d)).copied().unwrap_or(0);
        out.tunnel = way.tunnel.as_ref().map(|t| out.cum.iter().map(|&d| level(t, d)).collect());
        Some(out)
    }
}
