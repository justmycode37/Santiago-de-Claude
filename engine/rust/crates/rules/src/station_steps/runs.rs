use super::*;
use std::f64::consts::PI;

#[derive(Clone, Copy)]
pub(super) struct Run {
    pub kind: Kind,
    pub dir: Option<&'static str>,
    pub a: usize,
    pub b: usize,
    pub len: f64,
}

fn direction(s: &Segment) -> Option<&'static str> {
    if s.kind == Walk {
        return None;
    }
    let dl = s.l1 - s.l0;
    let rise = if dl.abs() > 1e-6 {
        dl
    } else if s.dz.abs() > 0.2 {
        s.dz
    } else {
        return None;
    };
    Some(if rise > 0. { "up" } else { "down" })
}

fn runs(segs: &[Segment]) -> Vec<Run> {
    let mut runs: Vec<Run> = Vec::new();
    for (i, s) in segs.iter().enumerate() {
        let dir = direction(s);
        if let Some(prev) = runs.last_mut().filter(|p| p.kind == s.kind && p.dir == dir) {
            prev.b += 1;
            prev.len += s.len;
        } else {
            runs.push(Run { kind: s.kind, dir, a: i, b: i + 1, len: s.len });
        }
    }
    // A short landing belongs to both flights if they continue in the same direction.
    while runs.len() > 1 {
        let Some(i) = runs.iter().position(|r| r.kind == Walk && r.len < 10.) else { break };
        let r = runs.remove(i);
        if i == 0 {
            runs[0].a = r.a;
            runs[0].len += r.len;
        } else {
            runs[i - 1].b = r.b;
            runs[i - 1].len += r.len;
            if i < runs.len() && runs[i - 1].kind == runs[i].kind && runs[i - 1].dir == runs[i].dir {
                let next = runs.remove(i);
                runs[i - 1].b = next.b;
                runs[i - 1].len += next.len;
            }
        }
    }
    runs
}

fn by_place(run: Run, segs: &[Segment], places: &[Place]) -> Vec<Run> {
    let mut parts: Vec<Run> = Vec::new();
    for i in run.a..run.b {
        if let Some(p) = parts.last_mut().filter(|p| places[p.a].key == places[i].key) {
            p.b += 1;
            p.len += segs[i].len;
        } else {
            parts.push(Run { a: i, b: i + 1, len: segs[i].len, ..run });
        }
    }
    // Keep the winning place key even when the short stretch came first.
    let mut keys: Vec<_> = parts.iter().map(|p| &places[p.a].key).collect();
    while parts.len() > 1 {
        let Some((i, _)) =
            parts.iter().enumerate().filter(|(_, p)| p.len < 15.).min_by(|a, b| a.1.len.total_cmp(&b.1.len))
        else {
            break;
        };
        let left = i > 0 && (i + 1 == parts.len() || parts[i - 1].len >= parts[i + 1].len);
        let p = parts.remove(i);
        keys.remove(i);
        let into = if left { i - 1 } else { i };
        parts[into].a = parts[into].a.min(p.a);
        parts[into].b = parts[into].b.max(p.b);
        parts[into].len += p.len;
        if i > 0 && i < parts.len() && keys[i - 1] == keys[i] {
            let right = parts.remove(i);
            keys.remove(i);
            parts[i - 1].b = right.b;
            parts[i - 1].len += right.len;
        }
    }
    parts
}

fn heading(r: &Route, i: usize, limit: usize, window: f64) -> Option<f64> {
    let back = limit < i;
    let mut j = i;
    let mut d = 0.;
    while j != limit && d < window {
        let s = &r.segs[if back { j - 1 } else { j }];
        if s.kind == Elevator {
            break;
        }
        j = if back { j - 1 } else { j + 1 };
        d += s.hlen;
    }
    if d < window.min(2.) {
        return None;
    }
    let (a, b) = (r.pts[i.min(j)], r.pts[i.max(j)]);
    Some((b[1] - a[1]).atan2(b[0] - a[0]))
}

fn bend(r: &Route, i: usize, a: usize, b: usize, walk: bool) -> Option<f64> {
    let before = heading(r, i, a, 10.)?;
    let after = if walk { heading(r, i, b, 10.)? } else { heading(r, i, i + 1, 0.3)? };
    let diff = after - before;
    let angle = if diff > PI {
        diff - 2. * PI
    } else if diff <= -PI {
        diff + 2. * PI
    } else {
        diff
    };
    Some(angle * 180. / PI)
}

pub(super) fn turn(r: &Route, prev: Option<&Run>, run: &Run) -> Option<&'static str> {
    let prev = prev?;
    if prev.kind == Elevator || run.kind == Elevator {
        return None;
    }
    let deg = bend(r, run.a, prev.a, run.b, run.kind == Walk)?;
    let a = deg.abs();
    Some(if a < 30. {
        "straight"
    } else if a > 150. {
        "around"
    } else if a < 60. {
        if deg > 0. {
            "bear-left"
        } else {
            "bear-right"
        }
    } else if deg > 0. {
        "left"
    } else {
        "right"
    })
}

fn split(r: &Route, p: Run, out: &mut Vec<Run>) {
    let total: f64 = r.segs[p.a..p.b].iter().map(|s| s.len).sum();
    let (mut start, mut along, mut acc, mut i) = (p.a, 0., 0., p.a + 1);
    while i < p.b {
        acc += r.segs[i - 1].len;
        let at = i;
        i += 1;
        if acc - along < 20. || total - acc < 20. {
            continue;
        }
        let angle = |k| bend(r, k, p.a, p.b, true).map_or(0., f64::abs);
        let mut best = angle(at);
        if best < 45. {
            continue;
        }
        // Pick the strongest corner in the next ten metres, retaining 20 m on either side.
        let (mut cut, mut distance, mut scan) = (at, acc, acc);
        for j in i..p.b {
            scan += r.segs[j - 1].len;
            if scan - acc > 10. || total - scan < 20. {
                break;
            }
            let a = angle(j);
            if a > best {
                best = a;
                cut = j;
                distance = scan
            }
        }
        out.push(Run { a: start, b: cut, ..p });
        start = cut;
        along = distance;
        acc = distance;
        i = cut + 1;
    }
    out.push(Run { a: start, ..p });
}

pub(super) fn instructions(r: &Route, places: &[Place]) -> Vec<Run> {
    let mut out = Vec::new();
    for run in runs(&r.segs) {
        if run.kind != Walk {
            out.push(run);
            continue;
        }
        for p in by_place(run, &r.segs, places) {
            split(r, p, &mut out)
        }
    }
    // Use differences of unrounded running distances, not the rounded shape distances.
    let mut sum = 0.;
    for run in &mut out {
        let before = sum;
        for s in &r.segs[run.a..run.b] {
            sum += s.len
        }
        run.len = sum - before;
    }
    out
}

pub(super) fn best<'a>(run: &Run, segs: &[Segment], places: &'a [Place]) -> &'a Place {
    let mut lengths: Vec<(&Place, f64)> = Vec::new();
    for i in run.a..run.b {
        let p = &places[i];
        if let Some((_, d)) = lengths.iter_mut().find(|(q, _)| q.key == p.key) {
            *d += segs[i].len
        } else {
            lengths.push((p, segs[i].len))
        }
    }
    lengths.into_iter().min_by(|a, b| b.1.total_cmp(&a.1)).unwrap().0
}
