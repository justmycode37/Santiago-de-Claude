//! Train runs over surveyed speed limits. The three arrays are also the on-disk
//! ride log format. The host keeps a handle while a run is in its display cache.
use crate::own::motion::HopMotion;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Mutex;

pub(crate) type Table = [Vec<f64>; 3];
static RUNS: Mutex<Vec<Option<Table>>> = Mutex::new(Vec::new());

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Query {
    Make { motion: HopMotion, seconds: f64, known: Option<Survey> },
    Restore(Table),
    Close(usize),
    Share { id: usize, f: f64 },
    Times { likely: bool, standing: bool, now: Timing, next: Option<Timing> },
}

#[derive(Deserialize)]
pub struct Survey {
    from: f64,
    to: f64,
    step: f64,
    limits: Vec<u8>,
}
#[derive(Deserialize)]
pub struct Timing {
    dep: f64,
    arr: f64,
    motion: Option<HopMotion>,
}
fn fastest(m: HopMotion) -> f64 {
    if m.accel < 0.7 {
        200. / 3.6
    } else {
        160. / 3.6
    }
}
impl Timing {
    fn arrival(&self, likely: bool) -> f64 {
        let Some(m) = self.motion.filter(|m| likely && m.len_m > 0. && m.accel > 0. && m.brake > 0.) else {
            return self.arr;
        };
        let c = 0.5 / m.accel + 0.5 / m.brake;
        let v = fastest(m).min((m.len_m / (2. * c)).sqrt());
        let least = m.len_m / v + v * c;
        self.arr.max((self.dep + least).min(self.arr + (self.arr - self.dep) * 0.1))
    }
}
impl Query {
    pub fn answer(self) -> Value {
        let table = match self {
            Self::Make { motion, seconds, known } => {
                let Some(table) = profile(motion, seconds, known) else { return Value::Null };
                table
            }
            Self::Restore(t) => {
                let n = t[0].len();
                if n < 2 || t[1].len() != n || t[2].len() != n || t[0].windows(2).any(|p| p[1] < p[0]) {
                    return Value::Null;
                }
                t
            }
            Self::Close(id) => {
                if let Some(r) = RUNS.lock().unwrap().get_mut(id) {
                    *r = None
                }
                return json!(true);
            }
            Self::Share { id, f } => return json!(share(id, f)),
            Self::Times { likely, standing, now, next } => {
                let arr = now.arrival(likely && !standing);
                let Some(mut o) = next else { return json!([arr]) };
                if likely && !standing {
                    let later = (arr + (o.dep - now.arr).clamp(0., 20.) - o.dep).max(0.);
                    o.dep += later;
                    o.arr += later;
                }
                return json!([arr, o.dep, o.arrival(likely).max(o.dep + 1.)]);
            }
        };
        let mut runs = RUNS.lock().unwrap();
        let id = runs.iter().position(Option::is_none).unwrap_or(runs.len());
        if id == runs.len() {
            runs.push(None)
        }
        runs[id] = Some(table);
        json!({"id":id,"table":runs[id]})
    }
}

pub fn share(id: usize, f: f64) -> Option<f64> {
    let runs = RUNS.lock().unwrap();
    sample(runs.get(id)?.as_ref()?, f)
}

pub(crate) fn sample([times, places, speeds]: &Table, f: f64) -> Option<f64> {
    if times.len() < 2 || times.len() != speeds.len() || times.len() != places.len() {
        return None;
    }
    if f <= 0. || f >= 1. {
        return Some(f.clamp(0., 1.));
    }
    let i = times.partition_point(|t| *t < f).clamp(1, times.len() - 1);
    let dt = times[i] - times[i - 1];
    let x = f - times[i - 1];
    let a = if dt > 0. { (speeds[i] - speeds[i - 1]) / dt } else { 0. };
    Some((places[i - 1] + speeds[i - 1] * x + a * x * x / 2.).max(places[i - 1]).min(places[i]))
}

fn profile(m: HopMotion, seconds: f64, known: Option<Survey>) -> Option<Table> {
    if m.len_m <= 300. || m.len_m >= 500_000. || seconds <= 20. || m.accel <= 0. || m.brake <= 0. {
        return None;
    }
    let n = (m.len_m / 25.).ceil() as usize;
    let ds = m.len_m / n as f64;
    let long = m.accel < 0.7;
    let most = fastest(m);
    let (power, half, calm, usual) = if long { (8., 150., 0.8, 140. / 3.6) } else { (11., 75., 0.9, 110. / 3.6) };
    let half = (half / ds) as usize;
    let mut limits = vec![0.; n + 1];
    if let Some(s) = known.filter(|s| s.to > s.from && s.limits.len() > 1) {
        let mut samples = s.limits;
        let count = samples.len();
        // Bridge short holes in the survey with the last known speed limit.
        let mut last = None;
        for i in 0..count {
            if samples[i] == 0 {
                continue;
            }
            let from = last.map_or(0, |k| k + 1);
            if (i - from) as f64 * s.step <= 300. {
                let value = samples[last.unwrap_or(i)];
                samples[from..i].fill(value)
            }
            last = Some(i);
        }
        if let Some(k) = last.filter(|&k| (count - 1 - k) as f64 * s.step <= 300.) {
            let value = samples[k];
            samples[k + 1..].fill(value)
        }
        for (i, limit) in limits.iter_mut().enumerate() {
            let u = (i as f64 / n as f64 - s.from) / (s.to - s.from);
            if (-1e-6..=1. + 1e-6).contains(&u) {
                let j = (u.clamp(0., 1.) * (count - 1) as f64).round() as usize;
                *limit = most.min(f64::from(samples[j]) * 5. / 3.6);
            }
        }
    }
    let open = limits.contains(&0.);
    // The slowest section under the entire train applies until its tail clears.
    let under: Vec<_> = (0..=n)
        .map(|i| {
            let track = &limits[i.saturating_sub(half)..=(i + half).min(n)];
            (track.iter().copied().filter(|&x| x > 0.).fold(most, f64::min), track.contains(&0.))
        })
        .collect();
    let mut speed = vec![0.; n + 1];
    let mut run = |unknown: f64| {
        for (v, &(limit, part)) in speed.iter_mut().zip(&under) {
            *v = if part { limit.min(unknown) } else { limit }
        }
        speed[0] = 0.;
        for i in 1..=n {
            let v = speed[i - 1];
            speed[i] = speed[i].min((v * v + 2. * (m.accel * calm).min(power / v.max(1.)) * ds).sqrt())
        }
        speed[n] = 0.;
        for i in (0..n).rev() {
            let v = speed[i + 1];
            speed[i] = speed[i].min((v * v + 2. * m.brake * calm * ds).sqrt())
        }
        speed.windows(2).map(|p| 2. * ds / (p[0] + p[1])).sum::<f64>()
    };
    let mut whole = run(if open { usual } else { most });
    if open && !(1.03..=1.25).contains(&(seconds / whole)) {
        let ease = if seconds < whole { 1.03 } else { 1.25 };
        let (mut low, mut high) = (8., most);
        for _ in 0..8 {
            let mid = (low + high) / 2.;
            if run(mid) * ease > seconds {
                low = mid
            } else {
                high = mid
            }
        }
        whole = run(high)
    }
    let (mut times, mut places, mut speeds) = (vec![0.], vec![0.], vec![0.]);
    let mut t = 0.;
    for i in 1..=n {
        t += 2. * ds / (speed[i - 1] + speed[i]);
        if i < n && (speed[i] - speed[i - 1]).abs() < 1e-9 && (speed[i + 1] - speed[i]).abs() < 1e-9 {
            continue;
        }
        times.push(t / whole);
        places.push(i as f64 / n as f64);
        speeds.push(speed[i] * whole / m.len_m)
    }
    Some([times, places, speeds])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_slow_platform_does_not_set_the_speed_of_the_whole_line() {
        let m = HopMotion { accel: 0.5, brake: 0.6, cruise: 30., len_m: 11_000. };
        let mut limits = vec![0; 551];
        limits[..20].fill(8);
        let known = Some(Survey { from: 0., to: 1., step: 40., limits });
        let data = Query::Make { motion: m, seconds: 480., known }.answer();
        let id = data["id"].as_u64().unwrap() as usize;
        let sample = |second: i32| share(id, second as f64 / 480.).unwrap();
        assert!(sample(240) < 0.5 && sample(275) > 0.5);
        assert!((sample(41) - sample(40)) * m.len_m < 45. / 3.6);
        assert_eq!(sample(0), 0.);
        assert_eq!(sample(480), 1.);
        Query::Close(id).answer();
        assert!(profile(m, 20., None).is_none());
        assert!(profile(HopMotion { len_m: 100., ..m }, 100., None).is_none());
    }
}
