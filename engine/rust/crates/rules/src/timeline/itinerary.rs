//! A whole journey by its legs, for a host that keeps no rows of its own: the rows of `Layout`, timed as in `Clock`,
//! judged as in `Connection` and looked through as in `Visit`.
use super::*;

/// How a leg came with the plan. What was measured or moved since is told by it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone, Copy)]
#[serde(rename_all = "camelCase", default)]
struct Offered {
    dep: f64,
    arr: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Stretch {
    leg: Leg,
    /// The station of each call.
    stations: Vec<String>,
    board: Option<End>,
    alight: Option<End>,
    offered: Option<Offered>,
    /// When a walk routed again from under way ends.
    eta: Option<f64>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Wish {
    place: End,
    stay_s: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Whereabouts {
    leg: usize,
    km_in: f64,
    /// How far along the leg each of its calls is.
    stop_km: Vec<f64>,
    /// The vehicle of the leg is on its way with them.
    moved_off: bool,
    here: Option<Point>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub struct Itinerary {
    legs: Vec<Stretch>,
    vias: Vec<Wish>,
    leave: Option<f64>,
    be_there: Option<f64>,
    free_at: Option<f64>,
    changes: Vec<Assessment>,
    /// They are on their way: the first walk stays where it is.
    set_out: bool,
    /// Seconds to keep free at each change, in `Window::slack` only.
    margin: f64,
    /// Not set: when the last walk routed again began.
    now: Option<f64>,
    place: Option<Whereabouts>,
    origin: Option<String>,
    destination: Option<String>,
    asking: Asking,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Course {
    /// One for each leg. Only those of walks say something.
    legs: Vec<Window>,
    changes: Vec<Switch>,
    /// One for each via. None: the journey does not go through it (any more).
    vias: Vec<Option<Visited>>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Window {
    start: f64,
    /// When they are at its end. `until` waits for what follows, too.
    finish: f64,
    until: f64,
    eta: Option<f64>,
    /// The leg of the ride it leads to.
    next: Option<usize>,
    final_walk: bool,
    slack: Option<f64>,
    /// It leaves no time for the next ride.
    missed: bool,
    move_first: bool,
    retime: bool,
}

/// From one ride to the next: `before` and `after` are parts, `gap` is without the stay on the way.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Switch {
    before: usize,
    after: usize,
    stay_s: f64,
    gap: f64,
    spare: f64,
    level: String,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Visited {
    /// The part of the ride it is said beside: at `row`, else before or after it (`before`).
    ride: Option<usize>,
    /// The ride stops there, and one stays on it.
    stop: Option<usize>,
    row: Option<Row>,
    before: bool,
    behind: bool,
    ask: bool,
    remaining: f64,
}

fn arrival(p: &Part) -> Option<f64> {
    p.stops.last().and_then(|s| s.arr.or(s.aimed_arr)).map(f64::from)
}
fn departure(p: &Part) -> Option<f64> {
    p.stops.first().and_then(|s| s.dep.or(s.aimed_dep)).map(f64::from)
}

/// The rows with what each stands on.
struct Rows<'a> {
    q: &'a Itinerary,
    parts: Vec<Part>,
    rows: Vec<Step>,
    frames: Vec<Frame>,
    vias: Vec<Via>,
}

impl Itinerary {
    pub(super) fn course(self) -> Course {
        let mut r = Rows::new(&self);
        let place = self.place.as_ref().and_then(|p| r.place(p));
        let clock = Clock {
            steps: r.frames.clone(),
            vias: r.vias.clone(),
            place: place.as_ref().map(|p| p.0),
            now: self.now(),
        };
        let times = clock.retime();
        for (f, t) in r.frames.iter_mut().zip(&times) {
            (f.t0, f.t1) = (t.t0, t.t1);
        }
        let changes = r.changes(&times);
        Course { legs: r.windows(&times, &changes), vias: r.visits(place), changes }
    }
    fn walk(&self, leg: usize) -> &Foot {
        self.legs[leg].leg.walk.as_ref().unwrap()
    }
    /// The walk to the first ride ends when the engine says, however long it is as measured here.
    fn moves_first(&self) -> Option<f64> {
        let w = self.legs.first()?.leg.walk.as_ref()?;
        let leave = self.leave.filter(|&t| !self.set_out && t > 0. && w.dep > 0. && w.kind != TO_VIA)?;
        let offered = self.legs[0].offered.map_or(w.duration_s, |o| o.arr - o.dep);
        Some(self.be_there.unwrap_or(leave + offered) - w.duration_s)
    }
    fn now(&self) -> f64 {
        let mut routed = self.legs.iter().filter_map(|l| Some(l.eta? - l.leg.walk.as_ref()?.duration_s));
        self.now.or(routed.next_back()).unwrap_or_default()
    }
    fn start(&self, leg: usize) -> f64 {
        self.moves_first().filter(|_| leg == 0).unwrap_or(self.walk(leg).dep)
    }
}

impl<'a> Rows<'a> {
    fn new(q: &'a Itinerary) -> Self {
        let parts = Plan { legs: q.legs.iter().map(|l| l.leg.clone()).collect(), ..Default::default() }.parts().parts;
        let vias: Vec<_> = q
            .vias
            .iter()
            .map(|v| Via { station: v.place.id.clone(), stay_s: v.stay_s, point: v.place.point.clone() })
            .collect();
        let sections: Vec<_> = parts
            .iter()
            .enumerate()
            .map(|(i, p)| match p.ride {
                Some(_) => Section {
                    stops: p
                        .stops
                        .iter()
                        .map(|s| Station {
                            id: q.legs[p.first + s.leg].stations.get(s.call).cloned().unwrap_or_default(),
                            skipped: s.skipped,
                        })
                        .collect(),
                    ..Default::default()
                },
                None => {
                    let end = |p: &Part| q.legs[p.last].offered.map(|o| o.arr).or_else(|| arrival(p));
                    let before = parts[..i].last().filter(|_| parts[..i].iter().any(|p| p.ride.is_some()));
                    let dep = q.legs[p.first].offered.map(|o| o.dep);
                    // (by the plan: a delay is no wait)
                    let wait = dep.zip(before.and_then(end)).map_or(p.wait_s, |(dep, end)| (dep - end).max(0.));
                    let walk = Foot { wait_s: wait, ..q.walk(p.first).clone() };
                    Section { walk: Some(walk), ..Default::default() }
                }
            })
            .collect();
        let rows = Layout { parts: sections.clone(), vias: vias.clone() }.build();
        let rides: Vec<_> = (0..parts.len()).filter(|&i| parts[i].ride.is_some()).collect();
        let frames = rows
            .iter()
            .map(|r| {
                let part = |n: Option<usize>| n.map(|n| rides[n]);
                let foot = |i: usize| q.walk(parts[i].first);
                let (from, next) = (part(r.ride.or(r.from)), part(r.ride.or(r.next)));
                let took: f64 = r.walks.iter().map(|&i| foot(i).duration_s).sum();
                let t0 = r.walks.first().map(|&i| q.start(parts[i].first));
                // (one on foot all the way is there when the plan says)
                let there = r.walks.last().filter(|_| rides.is_empty()).map(|&i| foot(i).arr).filter(|&t| t > 0.);
                let eta = r.walks.iter().fold(None, |t: Option<f64>, &i| {
                    let eta = q.legs[parts[i].first].eta.filter(|_| !foot(i).unavailable);
                    eta.or(t.map(|t| t + foot(i).duration_s))
                });
                // A stay nobody told of is in the engine's time only.
                let untold = q.vias.is_empty() && r.final_walk && q.free_at.is_some();
                Frame {
                    kind: r.kind,
                    via: r.via.filter(|_| !untold),
                    stops: part(r.ride).map(|i| sections[i].stops.clone()).unwrap_or_default(),
                    off: part(r.from).and_then(|i| sections[i].stops.last().cloned()),
                    on: part(r.next).and_then(|i| sections[i].stops.first().cloned()),
                    stations: r.walks.iter().map(|&i| foot(i).station.clone()).collect(),
                    minutes: r.minutes,
                    anchors: (vias.len() > 1).then(|| r.vias.clone()),
                    t0,
                    t1: there.or(t0.map(|t| t + took)),
                    // (the row of a walk on from a place names no ride before it)
                    arrival: from.or(rides.last().copied().filter(|_| untold)).and_then(|i| arrival(&parts[i])),
                    departure: next.and_then(|i| departure(&parts[i])),
                    walk_s: (!r.walks.is_empty()).then_some(took),
                    wait_s: r.walks.first().and_then(|&i| sections[i].walk.as_ref()).map_or(0., |w| w.wait_s),
                    final_walk: r.final_walk,
                    planned_end: r.walks.last().map(|&i| q.legs[parts[i].first].offered.map_or(foot(i).arr, |o| o.arr)),
                    free_at: q.free_at,
                    eta,
                    // (where they were seen to arrive, as far as is known here)
                    point: match part(r.ride) {
                        Some(i) => q.legs[parts[i].last].alight.as_ref().and_then(|e| e.point.clone()),
                        None => r.walks.last().and_then(|&i| foot(i).to.clone()),
                    },
                    board: part(r.ride).and_then(|i| q.legs[parts[i].first].board.clone()),
                    alight: part(r.ride).and_then(|i| q.legs[parts[i].last].alight.clone()),
                    ..Default::default()
                }
            })
            .collect();
        Self { q, parts, rows, frames, vias }
    }

    fn ride(&self, row: usize) -> Option<usize> {
        self.rows[row].ride.and_then(|n| self.parts.iter().position(|p| p.ride == Some(n)))
    }
    fn legs_between(&self, a: usize, b: usize) -> impl Iterator<Item = usize> + '_ {
        (self.parts[a].last + 1..self.parts[b].first).filter(|&i| self.q.legs[i].leg.walk.is_some())
    }

    /// The row of a leg, how far along it they are, and whether its vehicle is on its way.
    fn place(&mut self, p: &Whereabouts) -> Option<(usize, f64, bool)> {
        let part = self.parts.iter().position(|x| (x.first..=x.last).contains(&p.leg));
        let row = part.and_then(|k| {
            let ride = self.parts[k].ride;
            self.rows.iter().position(|r| ride.is_some() && r.ride == ride || r.walks.contains(&k))
        });
        let Some(row) = row else {
            // (steps along the platform have no row: they are where the ride before them ended)
            let before = (0..self.rows.len()).rev().find(|&r| self.ride(r).is_some_and(|k| self.parts[k].last < p.leg));
            return before.map(|r| (r, f64::MAX, true));
        };
        let part = &self.parts[part?];
        self.frames[row].stop_km = part
            .stops
            .iter()
            .map(|s| match (part.first + s.leg).cmp(&p.leg) {
                std::cmp::Ordering::Less => f64::MIN,
                std::cmp::Ordering::Equal => p.stop_km.get(s.call).copied().unwrap_or(f64::MAX),
                std::cmp::Ordering::Greater => f64::MAX,
            })
            .collect();
        Some((row, p.km_in, p.moved_off && part.ride.is_some()))
    }

    fn changes(&self, times: &[Time]) -> Vec<Switch> {
        let rides: Vec<_> = (0..self.rows.len()).filter(|&r| self.rows[r].ride.is_some()).collect();
        rides.windows(2).enumerate().filter_map(|(n, w)| self.change(n, w[0], w[1], times)).collect()
    }
    fn change(&self, n: usize, a: usize, b: usize, times: &[Time]) -> Option<Switch> {
        let (before, after) = (self.ride(a)?, self.ride(b)?);
        let (arr, dep) = self.frames[a].arrival.zip(self.frames[b].departure)?;
        let said = self.q.changes.get(n).cloned();
        let legs: Vec<_> = self.legs_between(before, after).collect();
        let took: f64 = legs.iter().map(|&i| self.q.walk(i).duration_s).sum();
        let offered: f64 =
            legs.iter().map(|&i| self.q.legs[i].offered.map_or(self.q.walk(i).duration_s, |o| o.arr - o.dep)).sum();
        // (a stay nobody told of, as above)
        let untold = said.as_ref().filter(|_| self.vias.is_empty()).map_or(0., |c| c.stay_s);
        let dep = dep - untold;
        let mut out = Switch { before, after, stay_s: 0., gap: 0., spare: 0., level: String::new() };
        let change = (a + 1..b).find(|&r| self.rows[r].kind == Kind::Change);
        let mut judged = None;
        if let Some(r) = change {
            let f = &self.frames[r];
            let walk_s = f.walk_s.or((offered > 0.).then_some(0.));
            let t = Connection {
                step: Frame { departure: Some(dep), walk_s, ..f.clone() },
                vias: self.vias.clone(),
                previous_end: times[a].end,
                end: times[r].end,
                now: self.q.now(),
                extra_s: 0.,
                engine_s: walk_s.map(|_| offered),
                said: said.clone(),
            }
            .timing()?;
            out.stay_s = t.stay_s;
            judged = t.spare.map(|s| (s, t.level));
        } else {
            // By way of a place: the stays at every row from one ride to the other.
            let mut seen = Vec::new();
            for r in a..=b {
                let last = self.frames[r].stops.len().saturating_sub(1);
                for v in &self.rows[r].vias {
                    let here = r != a && r != b || r == a && v.stop == Some(last) || r == b && v.stop == Some(0);
                    if here && !seen.contains(&v.n) {
                        seen.push(v.n);
                        out.stay_s += self.vias[self.vias.len() - v.n].stay_s;
                    }
                }
            }
        }
        out.gap = dep - arr - out.stay_s;
        let unknown = legs.iter().any(|&i| self.q.walk(i).unavailable);
        if unknown || judged.is_none() {
            let eta = (a + 1..b).any(|r| self.frames[r].eta.is_some());
            let spare = times[a + 1..b].iter().rev().find_map(|t| t.via_spare).map(|s| s - untold);
            let spare = spare.filter(|_| !unknown).unwrap_or(out.gap - took);
            let planned = !eta && took == offered;
            let known = said.as_ref().filter(|c| planned && !unknown && c.level != 0);
            judged = Some(match known.and_then(|c| c.station_spare.or(c.spare_s).zip(Some(c.word()))) {
                Some((spare, word)) => (spare, word.into()),
                None if change.is_none() && !unknown && said.is_none() => (spare, times::by_way(spare).into()),
                None => {
                    let t = kante_ways::Change {
                        room_s: out.gap,
                        walk_s: if unknown { 0. } else { out.gap - spare },
                        stay_s: out.stay_s,
                        seen: eta,
                        said: said.as_ref().map(Assessment::limits),
                        ..Default::default()
                    }
                    .timing();
                    // Nobody knows how long the way is now. Only a ride that has gone, or the engine, rules it out.
                    let word = if unknown && t.level != "missed" { said.map_or("ok", |c| c.word()) } else { t.level };
                    (spare, word.into())
                }
            });
        }
        (out.spare, out.level) = judged?;
        out.stay_s += untold;
        Some(out)
    }

    fn windows(&self, times: &[Time], changes: &[Switch]) -> Vec<Window> {
        let q = self.q;
        let n = q.legs.len();
        let ride = |i: &usize| q.legs[*i].leg.walk.is_none();
        let part = |i: usize| self.parts.iter().find(|p| (p.first..=p.last).contains(&i));
        let ends = |i: usize| part(i).filter(|p| p.last == i).and_then(arrival);
        let leaves = |i: usize| part(i).filter(|p| p.first == i).and_then(departure);
        let mut spans = vec![None; n];
        for (r, t) in self.rows.iter().zip(times) {
            let mut at = t.t0;
            for &k in &r.walks {
                let i = self.parts[k].first;
                let w = q.walk(i);
                let start = at.unwrap_or(w.dep);
                let eta = q.legs[i].eta.filter(|_| !w.unavailable);
                let there = Some(w.arr).filter(|&t| q.set_out && r.via != Some(Side::From) && t > start);
                let finish = eta.or(there.filter(|_| (0..n).all(|i| !ride(&i)))).unwrap_or(start + w.duration_s);
                spans[i] = Some((start, finish));
                at = Some(finish);
            }
        }
        for i in (0..n).filter(|i| !ride(i)) {
            if spans[i].is_none() {
                let start = (0..i).rev().find(ride).and_then(ends).unwrap_or(q.start(i));
                spans[i] = Some((start, start + q.walk(i).duration_s));
            }
        }
        (0..n)
            .map(|i| {
                let Some((start, finish)) = spans[i] else { return Window::default() };
                let w = q.walk(i);
                let before = (0..i).rev().find(ride);
                let next = (i + 1..n).find(ride);
                let after = Some(i + 1).filter(|&k| k < n && ride(&k)).and_then(leaves);
                let change = changes.iter().find(|c| self.parts[c.before].last < i && i < self.parts[c.after].first);
                let stay = change.map_or(0., |c| c.stay_s);
                let reserved = if w.kind == TRANSFER { q.margin + stay } else { 0. };
                let follows = match spans.get(i + 1) {
                    Some(Some((t, _))) => Some(*t),
                    _ => after.filter(|_| before.is_some()),
                };
                let moved = i == 0 && q.moves_first().is_some();
                Window {
                    start,
                    finish,
                    until: follows.map_or(finish, |t| t.max(finish)).max(start),
                    eta: q.legs[i].eta.filter(|_| !w.unavailable),
                    next,
                    final_walk: next.is_none() && (matches!(w.kind, 3 | 4) || before.is_some()),
                    slack: after.filter(|_| !w.unavailable).map(|d| d - finish - reserved),
                    missed: !w.unavailable && change.is_some_and(|c| c.level == "missed"),
                    move_first: moved,
                    retime: (before.is_some() || after.is_some() || moved) && start > 0. && finish >= start,
                }
            })
            .collect()
    }

    fn visits(&self, place: Option<(usize, f64, bool)>) -> Vec<Option<Visited>> {
        let q = self.q;
        let see = |(j, v): (usize, &Wish)| {
            let spot = Visit {
                steps: self.frames.clone(),
                vias: self.vias.clone(),
                station: v.place.id.clone(),
                n: self.vias.len() - j,
                stay_s: v.stay_s,
                place: place.map(|p| p.0),
                now: q.now(),
                here: q.place.as_ref().and_then(|p| p.here.clone()),
                km_in: place.map_or(0., |p| p.1),
                moved_off: place.is_some_and(|p| p.2),
                about: Some(v.place.clone()),
                origin: q.origin.clone(),
                destination: q.destination.clone(),
                asking: q.asking,
            }
            .locate()?;
            let i = spot.i;
            let host = spot.host.as_ref().filter(|h| matches!(h.row, Row::Board | Row::Alight));
            let row = match host {
                Some(h) => Some(h.step),
                None => (0..=i).rev().chain(i..self.rows.len()).find(|&r| self.rows[r].ride.is_some()),
            };
            Some(Visited {
                ride: row.and_then(|r| self.ride(r)),
                stop: spot.stop.filter(|_| spot.seated),
                before: match host {
                    Some(h) => h.row == Row::Board,
                    None => row.is_some_and(|r| i < r) || spot.stop == Some(0),
                },
                row: spot.host.map(|h| h.row),
                behind: spot.behind,
                ask: spot.ask,
                remaining: spot.remaining,
            })
        };
        q.vias.iter().enumerate().map(see).collect()
    }
}
