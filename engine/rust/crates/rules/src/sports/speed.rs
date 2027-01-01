//! How fast someone skis each kind of run or rides each kind of trail, from the phone's own fixes: which one each fix is on, and how far along it they came
//! since the last. Nothing but the sums of a day is kept, and only on the device.
use super::area::{distance, Area, Beside, Sight};
use super::network::{bike_seconds, smooth};
use super::wire::{Fix, Ll, Pace, Sport, Stat, Stats, Tally};
use serde_json::{Map, Value};
use std::collections::BTreeMap;

/// Fixes less accurate than this are left out (m).
const MAX_ACC: f64 = 25.;
/// Slower than this is standing still (km/h). It is waited out so long before the stretch ends (s), and a crawl within the fixes' error longer.
const MIN_KMH: f64 = 3.;
const HOLD_S: f64 = 5.;
const HOLD_ERROR_S: f64 = 60.;
/// A longer gap between two fixes is not measured (s): the GPS was lost.
const MAX_GAP_S: f64 = 20.;
/// The top speed is the average over so long (s).
const TOP_S: f64 = 5.;
/// The most a rider climbs in an hour (m), and the slope under which a trail is flat.
const MAX_CLIMB: f64 = 1800.;
const FLAT: f64 = 0.03;
/// The steepest climb ridden, by difficulty. Steeper is pushed.
pub(super) const STEEPEST: [f64; 6] = [0.2, 0.15, 0.12, 0.05, 0., 0.];
const MAX_DAYS: usize = 100;
/// Measured for so long, their own speed can be used (s).
const ENOUGH_S: f64 = 600.;
const WORDS: [&str; 6] = ["novice", "easy", "intermediate", "advanced", "expert", "freeride"];
/// The share of the speed on an easy run.
pub(super) const SKI_PACE: [f64; 6] = [1., 1., 0.9, 0.75, 0.65, 0.6];

pub(super) fn word_grade(word: &str) -> Option<i32> {
    WORDS.iter().position(|w| *w == word).map(|i| i as i32)
}

impl Sport {
    /// A fix this near a run or trail is on it (m).
    pub(super) fn snap_m(self) -> f64 {
        if self == Self::Ski { 40. } else { 25. }
    }
    /// Faster than this is an error (km/h).
    fn max_kmh(self) -> f64 {
        if self == Self::Ski { 120. } else { 80. }
    }
}

/// From one fix to a later one on the same run or trail. `kind`: its key in the history.
pub(super) struct Stretch {
    pub kind: String,
    pub sum: Tally,
}

#[derive(Clone)]
struct Mark {
    t: f64,
    p: Ll,
    acc: f64,
    way: Option<usize>,
    along: f64,
    height: f64,
    /// Metres gone up to here, straight from fix to fix.
    gone: f64,
}
enum Counted {
    Hold,
    Nothing,
    Stretch(Stretch),
}
enum Jump {
    No,
    Drop,
    Anew,
}

#[derive(Clone, Default)]
pub(super) struct Tracker {
    area: String,
    last: Option<Mark>,
    /// Where the stretch being held began.
    base: Option<Mark>,
    window: Vec<(f64, f64)>,
    jump: Option<(f64, Ll)>,
}

impl Tracker {
    /// The stretch that ends at this fix, if one does.
    pub(super) fn step(&mut self, sport: Sport, area: &Area, fix: &Fix, sight: &Sight) -> Option<Stretch> {
        if fix.simulated || fix.acc.is_nan() || fix.acc > MAX_ACC {
            return None;
        }
        let before = self.last.clone().filter(|_| self.area == area.id);
        let dt = before.as_ref().map_or(f64::INFINITY, |b| (fix.t - b.t) / 1000.);
        if dt <= 0. {
            return None;
        }
        let moved = before.as_ref().map_or(0., |b| distance(b.p, fix.ll));
        let is_anew = match self.jumps(sport, fix, dt, moved) {
            Jump::Drop => return None,
            j => matches!(j, Jump::Anew),
        };
        // (not a run or trail under a lift that is nearer)
        let on = sight.way.filter(|w| w.1.d <= sight.lift);
        let (along, height) = on.map_or((0., 0.), |(i, b)| (b.along, height(sport, area, i, b)));
        let way = on.filter(|_| !is_anew).map(|w| w.0);
        let gone = self.last.as_ref().map_or(0., |l| l.gone) + moved;
        let to = Mark { t: fix.t, p: fix.ll, acc: fix.acc, way, along, height, gone };
        let from = self.base.take().filter(|_| before.is_some()).or(before);
        self.area.clone_from(&area.id);
        self.last = Some(to.clone());
        let counted = match (&from, way) {
            (Some(f), Some(i)) if f.way == Some(i) && dt <= MAX_GAP_S => match sport {
                Sport::Ski => ski(area, i, f, &to),
                Sport::Mtb => bike(area, i, f, &to, fix.speed),
            },
            _ => Counted::Nothing,
        };
        match counted {
            Counted::Hold => {
                self.base = from;
                None
            }
            Counted::Nothing => {
                self.window = vec![(fix.t, along)];
                None
            }
            Counted::Stretch(mut x) => {
                x.sum.top = self.top(sport, fix, along, x.sum.m / x.sum.s * 3.6);
                Some(x)
            }
        }
    }

    /// A fix too far from the last one is an error, unless the next one is beside it: then the last one was.
    fn jumps(&mut self, sport: Sport, fix: &Fix, dt: f64, moved: f64) -> Jump {
        let max = sport.max_kmh();
        let Some(j) = (dt <= MAX_GAP_S && moved / dt * 3.6 > max).then(|| self.jump.replace((fix.t, fix.ll))) else {
            self.jump = None;
            return Jump::No;
        };
        let beside = j.is_some_and(|(t, p)| {
            let s = (fix.t - t) / 1000.;
            s > 0. && s <= MAX_GAP_S && distance(p, fix.ll) / s * 3.6 <= max
        });
        if !beside || moved - max / 3.6 * dt < sport.snap_m() {
            return Jump::Drop;
        }
        self.jump = None;
        Jump::Anew
    }

    /// The phone's own speed where it fits the stretch, else the average over the last seconds.
    fn top(&mut self, sport: Sport, fix: &Fix, along: f64, average: f64) -> f64 {
        self.window.push((fix.t, along));
        let old = |w: &(f64, f64)| fix.t - w.0 >= TOP_S * 1000.;
        if let Some(i) = self.window[..self.window.len() - 1].iter().rposition(old) {
            self.window.drain(..i);
        }
        let most = sport.max_kmh().min((1.5 * average).max(average + 15.));
        if let Some(own) = fix.speed.map(|v| v * 3.6).filter(|v| *v > 0. && *v <= most) {
            return own;
        }
        let w = self.window[0];
        if !old(&w) {
            return 0.;
        }
        let m = along - w.1;
        (if sport == Sport::Mtb { m.abs() } else { m }) / (fix.t - w.0) * 3600.
    }
}

fn height(sport: Sport, area: &Area, i: usize, b: Beside) -> f64 {
    if sport == Sport::Ski {
        return 0.;
    }
    let z = smooth(&area.ways[i]);
    z[b.i - 1] + (z[b.i] - z[b.i - 1]) * b.t
}

fn ski(area: &Area, i: usize, from: &Mark, to: &Mark) -> Counted {
    let (s, m) = ((to.t - from.t) / 1000., to.along - from.along);
    let kmh = m / s * 3.6;
    if kmh < MIN_KMH && m > -Sport::Ski.snap_m() && s < HOLD_S {
        return Counted::Hold;
    }
    let Some(grade) = area.ways[i].grade else { return Counted::Nothing };
    // (further along than across the ground: it is on the run's other leg)
    if !(MIN_KMH..=Sport::Ski.max_kmh()).contains(&kmh) || m > distance(from.p, to.p) * 1.3 + 5. {
        return Counted::Nothing;
    }
    Counted::Stretch(Stretch { kind: WORDS[grade as usize].into(), sum: Tally { s, m, dz: 0., top: 0. } })
}

fn bike(area: &Area, i: usize, from: &Mark, to: &Mark, speed: Option<f64>) -> Counted {
    if speed == Some(0.) {
        return Counted::Nothing;
    }
    let trail = &area.ways[i];
    let (s, forward) = ((to.t - from.t) / 1000., to.along - from.along);
    let (m, kmh) = (forward.abs(), forward.abs() / s * 3.6);
    let in_error = m <= from.acc + to.acc;
    let slow = in_error || kmh < MIN_KMH;
    if slow && s < (if in_error { HOLD_ERROR_S } else { HOLD_S }) && (trail.two || forward > -Sport::Mtb.snap_m()) {
        return Counted::Hold;
    }
    let other_leg = m > (to.gone - from.gone) * 1.3 + 5.;
    if slow || kmh > Sport::Mtb.max_kmh() || (!trail.two && forward < 0.) || other_leg {
        return Counted::Nothing;
    }
    let dz = to.height - from.height;
    let (slope, grade) = (dz / m, trail.counted(Sport::Mtb));
    if slope > 0. && (slope > STEEPEST[grade as usize] || dz / s * 3600. > MAX_CLIMB) {
        return Counted::Nothing;
    }
    let way = if slope < -FLAT { "down" } else if slope > FLAT { "up" } else { "flat" };
    Counted::Stretch(Stretch { kind: format!("{way}{grade}:{}", percent(slope)), sum: Tally { s, m, dz, top: 0. } })
}

/// Halves up, as JavaScript rounds: what is kept was first written there.
fn round(x: f64, k: f64) -> f64 {
    (x * k + 0.5).floor() / k
}
/// "-10": the slope in percent, in steps of two.
fn percent(slope: f64) -> String {
    format!("{}{}", if slope > 0. { '+' } else { '-' }, round(slope.abs() * 50., 1.) * 2.)
}

/// From slow to fast.
pub(super) fn presets(sport: Sport) -> [Pace; 3] {
    let all = if sport == Sport::Ski { [[15., 0.], [25., 0.], [40., 0.]] } else { [[12., 400.], [16., 600.], [22., 900.]] };
    all.map(|[kmh, climb]| Pace { kmh, climb })
}

// MARK: What was measured

type Day = BTreeMap<String, Tally>;
#[derive(Clone, Default)]
pub(super) struct History(pub BTreeMap<String, Day>);

fn add(day: &mut Day, kind: &str, x: Tally, sport: Sport) {
    let t = day.entry(kind.into()).or_default();
    *t = Tally { s: t.s + x.s, m: t.m + x.m, dz: t.dz + x.dz, top: t.top.max(x.top) };
    if sport == Sport::Mtb {
        *t = Tally { s: round(t.s, 10.), m: round(t.m, 10.), dz: round(t.dz, 100.), top: round(t.top, 10.) };
    }
}

fn is_kind(k: &str, sport: Sport) -> bool {
    if sport == Sport::Ski {
        return WORDS.contains(&k);
    }
    let Some((way, slope)) = k.split_once(':') else { return false };
    let grade = way.strip_prefix("down").or(way.strip_prefix("flat")).map(|g| (g, b'5'));
    let Some((grade, most)) = grade.or(way.strip_prefix("up").map(|g| (g, b'3'))) else { return false };
    let digits = slope.strip_prefix(['+', '-']).unwrap_or_default();
    matches!(grade.as_bytes(), [g] if (b'0'..=most).contains(g))
        && (1..=3).contains(&digits.len())
        && digits.bytes().all(|b| b.is_ascii_digit())
}

/// The web's first bike histories had the slope without its sign, or none.
fn migrated(k: &str, t: &Tally) -> Option<String> {
    let way = k.split(':').next()?;
    let old = k[way.len()..].strip_prefix(':').is_none_or(|s| {
        let s = s.strip_prefix('-').unwrap_or(s);
        !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
    });
    let new = format!("{way}:{}", percent(t.dz / t.m));
    (old && is_kind(&new, Sport::Mtb)).then_some(new)
}

impl History {
    /// As it was kept by any version. None: it is no history at all. Days and sums that cannot be are left out.
    pub(super) fn read(text: &str, sport: Sport) -> Option<Self> {
        let raw: Map<String, Value> = serde_json::from_str(text).ok()?;
        let mut h = Self::default();
        for (day, kinds) in raw {
            let (Some(_), Value::Object(kinds)) = (kante_fares::day::read(&day), kinds) else { continue };
            for (kind, t) in kinds {
                let n = |k: &str| t.get(k).and_then(Value::as_f64);
                let (Some(s), Some(m)) = (n("s"), n("m")) else { continue };
                let t = Tally { s, m, dz: n("dz").unwrap_or(0.), top: n("top").unwrap_or(0.) };
                let is_sound = t.s > 0. && t.s <= 1e6 && (0.0..=1e8).contains(&m) && t.dz.abs() <= 1e7;
                if !is_sound || !(0.0..=1000.).contains(&t.top) || (sport == Sport::Mtb && m <= 0.) {
                    continue;
                }
                let kind = if is_kind(&kind, sport) { Some(kind) } else { migrated(&kind, &t) };
                if let Some(kind) = kind.filter(|k| is_kind(k, sport)) {
                    add(h.0.entry(day.clone()).or_default(), &kind, t, sport);
                }
            }
        }
        h.prune();
        Some(h)
    }
    pub(super) fn add(&mut self, day: &str, x: &Stretch, sport: Sport) {
        add(self.0.entry(day.into()).or_default(), &x.kind, x.sum, sport);
        self.prune();
    }
    fn prune(&mut self) {
        while self.0.len() > MAX_DAYS {
            self.0.pop_first();
        }
    }
    /// The sums of a day or of all: of each difficulty, or for bikes of each direction and difficulty ("down2"), `slopes`: and slope.
    fn tally(&self, day: Option<&str>, slopes: bool, sport: Sport) -> Day {
        let mut out = Day::new();
        for (_, kinds) in self.0.iter().filter(|(d, _)| day.is_none_or(|x| x == *d)) {
            for (k, t) in kinds {
                add(&mut out, if slopes { k } else { k.split(':').next().unwrap_or(k) }, *t, sport);
            }
        }
        out
    }
    /// The last day beside all of them, a row for each kind. None: nothing was measured.
    pub(super) fn stats(&self, sport: Sport) -> Option<Stats> {
        let day = self.0.keys().next_back()?.clone();
        let (last, all) = (self.tally(Some(&day), false, sport), self.tally(None, false, sport));
        let place = |k: &str| {
            let way = ["down", "flat", "up"].iter().position(|w| k.starts_with(w));
            (way, word_grade(k), k.to_string())
        };
        let mut rows: Vec<_> = all.into_iter().map(|(k, all)| Stat { day: last.get(&k).copied(), all, kind: k }).collect();
        rows.sort_by_key(|r| place(&r.kind));
        Some(Stats { day, rows })
    }

    /// Their own pace, once enough was measured.
    pub(super) fn pace(&self, sport: Sport) -> Option<Pace> {
        if sport == Sport::Ski {
            let sums = self.tally(None, false, sport);
            let s: f64 = sums.values().map(|t| t.s).sum();
            let easy: f64 = sums.iter().filter_map(|(k, t)| Some(t.m / SKI_PACE[word_grade(k)? as usize])).sum();
            return (s >= ENOUGH_S).then(|| Pace { kmh: round(easy / s * 3.6, 1.).clamp(5., 80.), climb: 0. });
        }
        let sums = self.tally(None, true, sport);
        let of = |ways: &[&str]| -> Vec<[f64; 3]> {
            let all = sums.iter().filter(|(k, _)| ways.iter().any(|w| k.starts_with(w)));
            all.filter_map(|(k, t)| Some([t.m, t.dz, f64::from(k.split(':').next()?.chars().last()?.to_digit(10)?)])).collect()
        };
        let took = |ways: &[&str]| -> f64 { sums.iter().filter(|(k, _)| ways.iter().any(|w| k.starts_with(w))).map(|x| x.1.s).sum() };
        let time = |ridden: &[[f64; 3]], kmh: f64, climb: f64| ridden.iter().map(|s| bike_seconds(*s, kmh, climb)).sum::<f64>();
        let (ridden, climbed) = (of(&["down", "flat"]), of(&["up"]));
        let (s, up_s) = (took(&["down", "flat"]), took(&["up"]));
        if s < ENOUGH_S {
            return None;
        }
        if up_s < ENOUGH_S {
            let kmh = solve(s, 6., 40., 1., |v| time(&ridden, v, v * CLIMB_PER_KMH));
            return Some(Pace { kmh, climb: round(kmh * CLIMB_PER_KMH / 50., 1.) * 50. });
        }
        let climb_at = |kmh: f64| solve(up_s, 100., 2000., 10., |c| time(&climbed, kmh, c));
        let mut kmh = 16.;
        for _ in 0..3 {
            let climb = climb_at(kmh);
            kmh = solve(s, 6., 40., 1., |v| time(&ridden, v, climb));
        }
        Some(Pace { kmh, climb: climb_at(kmh) })
    }
}
const CLIMB_PER_KMH: f64 = 37.5;

/// The x at which `time` is s, to the nearest step.
fn solve(s: f64, mut lo: f64, mut hi: f64, step: f64, time: impl Fn(f64) -> f64) -> f64 {
    for _ in 0..30 {
        let mid = (lo + hi) / 2.;
        if time(mid) > s { lo = mid } else { hi = mid }
    }
    round((lo + hi) / 2. / step, 1.) * step
}
