//! Dynamic programming over directed tracks and a fallback to the timetable path.
//! A disconnected jump costs much more than following a switch, even across a gap in the survey.
use super::{geometry::*, survey::*};
use crate::geo::seg_at;
use std::collections::HashMap;

#[derive(Clone, Default)]
struct State {
    course: Option<Course>,
    at: f64,
    left: f64,
    cost: f64,
    prev: Option<usize>,
    // None marks a discontinuity. An empty list means the two tracks meet.
    via: Option<Vec<Course>>,
    level: u8,
}
struct Lead {
    to: Course,
    via: Vec<Course>,
    metres: f64,
    cost: f64,
}

impl Graph {
    fn leads(&self, c: Course, limit: f64) -> Vec<Lead> {
        fn visit(
            g: &Graph,
            c: Course,
            limit: f64,
            metres: f64,
            cost: f64,
            path: &mut Vec<Course>,
            out: &mut Vec<Lead>,
        ) {
            for (next, slip) in g.exits(c, true) {
                if path.contains(&next) {
                    continue;
                }
                out.push(Lead { to: next, via: path.clone(), metres, cost: cost + slip });
                let d = metres + g.length(next);
                if d < limit && path.len() < 6 {
                    path.push(next);
                    visit(g, next, limit, d, cost + slip, path, out);
                    path.pop();
                }
            }
        }
        let mut leads = Vec::new();
        visit(self, c, limit, 0., 0., &mut Vec::new(), &mut leads);
        leads
    }
    fn position(&self, c: Course, d: f64) -> Point {
        let dist = if c.back { self.length(c) - d } else { d };
        let cum = self.cum(c.line);
        let k = seg_at(cum, dist);
        let pts = self.samples(c.line);
        pts[k - 1].point().mix(pts[k].point(), fraction(cum[k - 1], cum[k], dist))
    }
    pub fn match_line(&self, line: &Line, mode: i32, start: Option<Point>) -> Option<Line> {
        let length = line.len() * 1000.;
        if line.pts.len() < 2 || length <= 1. || length >= 500000. {
            return None;
        }
        let tram = mode == 2;
        let n = (length / if tram { 10. } else { 20. }).ceil() as usize;
        let step = length / n as f64;
        let limit = step * 2.5;
        let samples: Vec<_> = (0..=n).map(|i| line.at((step * i as f64).min(length) / 1000.)).collect();
        let mut states = Vec::<State>::with_capacity(n * 3);
        let mut leads = HashMap::new();
        let mut previous = 0..0;
        let mut cheapest = None::<usize>;
        for (i, &q) in samples.iter().enumerate() {
            let v = samples[i.saturating_sub(1)].local(samples[(i + 1).min(n)]);
            let toward = v * (1. / v.norm().max(0.01));
            let first = states.len();
            let mut near = self.near(q, 9.);
            if near.is_empty() || previous.clone().any(|j| states[j].level == 1) {
                for p in self.near(q, 45.) {
                    if p.kind & UNDER != 0 && !near.iter().any(|other| other.line == p.line) {
                        near.push(p);
                    }
                }
            }
            for p in &near {
                let along = p.toward.dot(toward).abs();
                if along <= 0.85 || if mode == 6 { p.kind & (ROPE | RACK) == 0 } else { p.kind & ROPE != 0 } {
                    continue;
                }
                let c = p.course(toward);
                let cum = self.cum(p.line);
                let len = self.length(c);
                let at = cum[p.point] + (cum[p.point + 1] - cum[p.point]) * p.t;
                if (at <= 0. || at >= len) && p.at.local(q).dot(p.toward).abs() > 3f64.max(p.away * 0.3) {
                    continue;
                }
                let own = if c.back { len - at } else { at };
                let tunnel = p.kind & UNDER != 0;
                let side = if tunnel { 0.25 * (p.away / 6.).powi(2).min(1.) } else { (p.away / 1.5).powi(2).min(4.) };
                let cost =
                    (side + (1. - along) * 10. + if (p.kind & TRAM != 0) == tram { 0. } else { 0.1 }) * step / 10.;
                let mut best = State {
                    course: Some(c),
                    at: own,
                    left: len - own,
                    level: if tunnel {
                        1
                    } else if p.kind & 1 != 0 {
                        2
                    } else {
                        0
                    },
                    cost: if i > 0 {
                        f64::INFINITY
                    } else {
                        cost + if start.is_some_and(|s| s.distance(p.at) >= 0.5) { 1000. } else { 0. }
                    },
                    ..State::default()
                };
                for j in previous.clone() {
                    let s = &states[j];
                    let Some(was) = s.course else { continue };
                    if s.cost + cost >= best.cost {
                        continue;
                    }
                    if was == c && own - s.at > -3. && own - s.at < limit {
                        best.at = own.max(s.at);
                        best.left = len - best.at;
                        best.cost = s.cost + cost;
                        best.prev = Some(j);
                        best.via = Some(vec![]);
                    }
                    if s.left + own >= limit {
                        continue;
                    }
                    for lead in leads.entry(was).or_insert_with(|| self.leads(was, limit)).iter() {
                        let sum = s.cost + cost + lead.cost + 0.05;
                        if lead.to == c && s.left + lead.metres + own < limit && sum < best.cost {
                            best.at = own;
                            best.left = len - own;
                            best.cost = sum;
                            best.prev = Some(j);
                            best.via = Some(lead.via.clone());
                        }
                    }
                }
                if let Some(j) = cheapest {
                    let sum = states[j].cost + cost + if tunnel { 250. } else { 120. };
                    if sum < best.cost {
                        best.at = own;
                        best.left = len - own;
                        best.cost = sum;
                        best.prev = Some(j);
                        best.via = None;
                    }
                }
                states.push(best);
            }
            let none = if near.iter().any(|p| p.kind & UNDER != 0) { 5. } else { 3.9 };
            let base = cheapest.map_or(if start.is_some() { 1000. } else { 0. }, |j| states[j].cost);
            states.push(State { cost: base + none * step / 10., prev: cheapest, ..State::default() });
            previous = first..states.len();
            cheapest = previous.clone().min_by(|&a, &b| states[a].cost.total_cmp(&states[b].cost));
        }
        let mut chosen = Vec::with_capacity(n + 1);
        while let Some(i) = cheapest {
            cheapest = states[i].prev;
            chosen.push(std::mem::take(&mut states[i]));
        }
        if chosen.len() != n + 1 || chosen.iter().all(|s| s.course.is_none()) {
            return None;
        }
        chosen.reverse();
        let bridged = self.bridge(chosen, &samples, step);
        Some(self.draw(line, &bridged, &samples, step))
    }

    /// Recover a continuous route across a missing stretch only when both its length and location agree.
    fn bridge(&self, states: Vec<State>, samples: &[Point], step: f64) -> Vec<(usize, State)> {
        struct Search<'a> {
            graph: &'a Graph,
            samples: &'a [Point],
            step: f64,
            start: usize,
            goal: Course,
            end: f64,
            length: f64,
            error: f64,
            visited: usize,
            best: Option<Vec<Course>>,
        }
        impl Search<'_> {
            fn visit(&mut self, c: Course, d: f64, path: &mut Vec<Course>) {
                let i = self.start + (d / self.step).round() as usize;
                if self.visited >= 300
                    || i >= self.samples.len()
                    || self.graph.position(c, self.graph.length(c)).distance(self.samples[i]) >= 60.
                {
                    return;
                }
                self.visited += 1;
                for (next, _) in self.graph.exits(c, true) {
                    if path.contains(&next) {
                        continue;
                    }
                    let error = (d + self.end - self.length).abs();
                    if next == self.goal && error < self.error {
                        self.best = Some(path.clone());
                        self.error = error;
                    }
                    let len = d + self.graph.length(next);
                    if len < self.length * 1.08 + 20. && path.len() < 12 {
                        path.push(next);
                        self.visit(next, len, path);
                        path.pop();
                    }
                }
            }
        }
        let mut out = Vec::<(usize, State)>::new();
        let mut last = None::<usize>;
        for (i, mut s) in states.into_iter().enumerate() {
            if let (Some(goal), None, Some(k)) = (s.course, &s.via, last) {
                let (start, a) = &out[k];
                let length = (i - start) as f64 * step;
                if i - start > 1 && length < 3000. {
                    let mut search = Search {
                        graph: self,
                        samples,
                        step,
                        start: *start,
                        goal,
                        end: s.at,
                        length,
                        error: length * 0.08 + 20.,
                        visited: 0,
                        best: None,
                    };
                    if let Some(from) = a.course {
                        if from == goal && (s.at - a.at - length).abs() < search.error {
                            search.best = Some(vec![])
                        } else {
                            search.visit(from, a.left, &mut vec![]);
                        }
                    }
                    if search.best.is_some() {
                        out.truncate(k + 1);
                        s.via = search.best;
                    }
                }
            }
            if s.course.is_some() {
                last = Some(out.len())
            }
            out.push((i, s));
        }
        out
    }
    fn draw(&self, line: &Line, states: &[(usize, State)], samples: &[Point], step: f64) -> Line {
        let km = |i: usize| (i as f64 * step / 1000.).min(line.len());
        let mut runs = Vec::<(bool, Line)>::new();
        let mut levels = vec![0; samples.len()];
        let mut own = 0;
        for (k, (i, s)) in states.iter().enumerate() {
            let i = *i;
            let prev = k.checked_sub(1).map(|j| &states[j]);
            let b = km(i);
            levels[i] = s.level;
            let Some(c) = s.course else {
                if let Some((last, _)) = prev.filter(|(_, p)| p.course.is_none()) {
                    while own < line.pts.len() && line.cum[own] < b {
                        if line.cum[own] > km(*last) {
                            runs.last_mut().unwrap().1.push(line.pts[own], line.cum[own], 1e-6);
                        }
                        own += 1;
                    }
                } else {
                    runs.push((false, Line::default()));
                }
                runs.last_mut().unwrap().1.push(samples[i], b, 1e-6);
                continue;
            };
            let Some((j, p, from, via)) = prev.and_then(|(j, p)| Some((*j, p, p.course?, s.via.as_ref()?))) else {
                let mut run = Line::default();
                run.add(self.position(c, s.at), b);
                runs.push((true, run));
                continue;
            };
            levels[j + 1..i].fill(if s.level != 0 { s.level } else { p.level });
            let a = km(j);
            let run = &mut runs.last_mut().unwrap().1;
            // Retain all intervening survey vertices, with their share of the original timetable distance.
            let mut pass = |course: Course, lo: f64, hi: f64, gone: f64, whole: f64| {
                let len = self.length(course);
                let cum = self.cum(course.line);
                let pts = self.samples(course.line);
                let (min, max) = if course.back { (len - hi, len - lo) } else { (lo, hi) };
                let start = cum.partition_point(|&x| x < min);
                let end = cum.partition_point(|&x| x <= max);
                for index in start..end {
                    let idx = if course.back { end - 1 - (index - start) } else { index };
                    let d = if course.back { len - cum[idx] } else { cum[idx] };
                    run.push(pts[idx].point(), a + (b - a) * ((gone + d - lo) / whole.max(0.01)).clamp(0., 1.), 1e-6);
                }
            };
            if from == c && via.is_empty() && s.at >= p.at {
                pass(c, p.at, s.at, 0., s.at - p.at);
            } else {
                let total = p.left + via.iter().map(|&v| self.length(v)).sum::<f64>() + s.at;
                pass(from, p.at, p.at + p.left, 0., total);
                let mut gone = p.left;
                for &v in via {
                    let len = self.length(v);
                    pass(v, 0., len, gone, total);
                    gone += len;
                }
                pass(c, 0., s.at, gone, total);
            }
            if i % 10 == 0 || states.get(k + 1).is_none_or(|(_, s)| s.course.is_none() || s.via.is_none()) {
                run.push(self.position(c, s.at), b, 1e-6);
            }
        }
        for (track, run) in &mut runs {
            if *track {
                even(run, step);
            }
        }
        for k in 1..runs.len() {
            let (left, right) = runs.split_at_mut(k);
            let (on, a) = &mut left[k - 1];
            let (next, b) = &mut right[0];
            let i = ((b.cum[0] * 1000. / step).round() as usize).min(samples.len() - 1);
            let off = a.pts.last().unwrap().local(b.pts[0]) - samples[i.saturating_sub(1)].local(samples[i]);
            if off.norm() <= 0.05 {
                continue;
            }
            let share = if on == next {
                0.5
            } else if *on {
                0.
            } else {
                1.
            };
            let far = (off.norm() * 10.).max(60.) / 1000.;
            bend(a, *on, off * share, true, far);
            bend(b, *next, off * (share - 1.), false, far);
        }
        let mut out = Line::default();
        for (_, r) in runs {
            out.pts.extend(r.pts);
            out.cum.extend(r.cum);
        }
        if levels.iter().any(|&v| v != 0) {
            out.tunnel = Some(
                out.cum.iter().map(|&d| levels[((d * 1000. / step).round() as usize).min(levels.len() - 1)]).collect(),
            );
        }
        out
    }
}
fn interpolate(cum: &[f64], values: &[f64], d: f64) -> f64 {
    let i = seg_at(cum, d);
    values[i - 1] + (values[i] - values[i - 1]) * fraction(cum[i - 1], cum[i], d)
}
/// Redistribute timetable distances around corners cut by the timetable polyline.
fn even(run: &mut Line, step: f64) {
    let first = run.cum[0];
    let length = run.len() - first;
    if run.pts.len() < 3 || length <= 0. {
        return;
    }
    let own = cumulative(&run.pts, |a, b| crate::geo::dist_km(a.geo(), b.geo()));
    let n = ((length * 1000. / step).round() as usize).max(1);
    let far = ((150. / step).round() as usize).max(1);
    let at: Vec<_> = (0..=n).map(|i| interpolate(&run.cum, &own, first + length * i as f64 / n as f64)).collect();
    let mut spans = Vec::<(f64, f64)>::new();
    for i in 0..n {
        if ((at[i + 1] - at[i]) * 1000. / step - 1.).abs() <= 0.25 {
            continue;
        }
        let (a, b) = (at[i.saturating_sub(far)], at[(i + 1 + far).min(n)]);
        if let Some(last) = spans.last_mut().filter(|p| p.1 >= a) {
            last.1 = b;
        } else {
            spans.push((a, b))
        }
    }
    for (a, b) in spans {
        let lo = interpolate(&own, &run.cum, a);
        let hi = interpolate(&own, &run.cum, b);
        let start = own.partition_point(|&x| x <= a);
        for (out, &x) in run.cum[start..].iter_mut().zip(&own[start..]) {
            if x >= b {
                break;
            }
            *out = lo + (hi - lo) * fraction(a, b, x);
        }
    }
}
fn bend(run: &mut Line, track: bool, by: Point, end: bool, far: f64) {
    let (a, b) = (run.cum[0], run.len());
    if by.norm() <= 0.01 || b <= a {
        return;
    }
    let far = far.min((b - a) * if track { 1. } else { 0.5 });
    let mut marks = run.cum.clone();
    for i in 0..=12 {
        let d = far * i as f64 / 12.;
        marks.push(if end { b - d } else { a + d });
    }
    marks.sort_by(f64::total_cmp);
    marks.dedup();
    run.pts = marks.iter().map(|&m| run.at(m).back(by * smooth(1. - if end { b - m } else { m - a } / far))).collect();
    run.cum = marks;
}
