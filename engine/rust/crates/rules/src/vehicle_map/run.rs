//! How a train goes from one stop to the next, as those who drive it do: away from the platform as its engine can, as fast
//! as the line lets it, slower where that is slower, and braking into the stop. All of it is as much slower than the
//! fastest run as the timetable leaves (measured on 820 hops: some 9 %, the same on short and long ones).
//!
//! Nobody asks for one: the fleet and the vehicle someone sits in work it out from what is known of the hop. Without speed
//! limits it goes as on most lines.
use super::rails;
use crate::own::motion::HopMotion;
use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, PoisonError};

/// Shares of the time, the shares of the way at them, and how fast it is there (ways a time).
pub type Table = [Vec<f64>; 3];

/// Metres between two speed limits along a way.
pub const STEP: f64 = 40.;
/// So many are kept, and as many of those before.
const MOST: usize = 600;

#[derive(Clone, PartialEq, Eq, Hash)]
struct Name {
    numbers: [u64; 5],
    seconds: u64,
    limits: Option<Arc<Vec<u8>>>,
}
type Made = HashMap<Name, Option<Arc<Table>>>;
static RUNS: LazyLock<Mutex<[Made; 2]>> = LazyLock::new(Mutex::default);

/// What is known of the way: which part of it, and the speed limits from the start of that to its end, every `STEP` metres
/// in steps of 5 km/h; 0: not known.
#[derive(Clone, Copy)]
pub struct Known<'a> {
    pub start: f64,
    pub end: f64,
    pub limits: &'a Arc<Vec<u8>>,
}

/// The run of one of a mode over a hop that takes so many seconds. None: it is too short for one, or does not run on rails.
pub fn of(mode: i32, motion: Option<HopMotion>, seconds: f64, known: Option<Known>) -> Option<Arc<Table>> {
    let m = motion.filter(|_| rails(mode))?;
    if !seconds.is_finite() {
        return None;
    }
    // (what a second changes of an hour is not seen)
    let round = (seconds / 100.).floor().max(1.);
    let seconds = (seconds / round).round() * round;
    let (start, end) = known.map_or((0., 1.), |k| (k.start, k.end));
    let name = Name {
        numbers: [m.len_m, m.accel, m.brake, start, end].map(f64::to_bits),
        seconds: seconds.to_bits(),
        limits: known.map(|k| k.limits.clone()),
    };
    let lock = || RUNS.lock().unwrap_or_else(PoisonError::into_inner);
    let had = {
        let [new, old] = &*lock();
        new.get(&name).or_else(|| old.get(&name)).cloned()
    };
    let run = had.unwrap_or_else(|| profile(m, seconds, known).map(Arc::new));
    let [new, old] = &mut *lock();
    // (in turn: those of the trains in the picture are asked for with each answer)
    if new.len() >= MOST {
        *old = std::mem::take(new)
    }
    new.insert(name, run.clone());
    run
}

pub fn fastest(m: HopMotion) -> f64 {
    if m.accel < 0.7 {
        200. / 3.6
    } else {
        160. / 3.6
    }
}

pub fn sample([times, places, speeds]: &Table, f: f64) -> Option<f64> {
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

fn profile(m: HopMotion, seconds: f64, known: Option<Known>) -> Option<Table> {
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
    if let Some(s) = known.filter(|s| s.end > s.start && s.limits.len() > 1) {
        let mut samples = s.limits.to_vec();
        let count = samples.len();
        // Bridge short holes in the survey with the last known speed limit.
        let mut last = None;
        for i in 0..count {
            if samples[i] == 0 {
                continue;
            }
            let from = last.map_or(0, |k| k + 1);
            if (i - from) as f64 * STEP <= 300. {
                let value = samples[last.unwrap_or(i)];
                samples[from..i].fill(value)
            }
            last = Some(i);
        }
        if let Some(k) = last.filter(|&k| (count - 1 - k) as f64 * STEP <= 300.) {
            let value = samples[k];
            samples[k + 1..].fill(value)
        }
        for (i, limit) in limits.iter_mut().enumerate() {
            let u = (i as f64 / n as f64 - s.start) / (s.end - s.start);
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
    const M: HopMotion = HopMotion { accel: 0.5, brake: 0.6, cruise: 30., len_m: 11_000. };

    #[test]
    fn a_slow_platform_does_not_set_the_speed_of_the_whole_line() {
        let mut limits = vec![0; 276];
        limits[..10].fill(8);
        let limits = Arc::new(limits);
        let run = of(1, Some(M), 480., Some(Known { start: 0., end: 1., limits: &limits })).unwrap();
        let sample = |second: i32| sample(&run, second as f64 / 480.).unwrap();
        assert!(sample(240) < 0.5 && sample(275) > 0.5);
        assert!((sample(41) - sample(40)) * M.len_m < 45. / 3.6);
        assert_eq!((sample(0), sample(480)), (0., 1.));
    }

    #[test]
    fn it_is_slow_where_the_line_is() {
        // 160 km/h, and 60 in the second quarter: it needs some 530 s
        let limits = Arc::new((0..=275).map(|i| if (69..138).contains(&i) { 12 } else { 32 }).collect::<Vec<u8>>());
        let run = of(1, Some(M), 560., Some(Known { start: 0., end: 1., limits: &limits })).unwrap();
        let free = of(1, Some(M), 560., None).unwrap();
        let most = |t: &Table| {
            let at = |i: i32| sample(t, f64::from(i) / 560.).unwrap();
            let slow = (0..560).filter(|&i| at(i) > 0.27 && at(i + 1) < 0.48);
            slow.map(|i| (at(i + 1) - at(i)) * M.len_m * 3.6).fold(0., f64::max)
        };
        assert!(most(&run) <= 60.5, "{}", most(&run));
        assert!(most(&free) > 80., "{}", most(&free));
    }

    #[test]
    fn what_is_too_short_or_no_train_has_none() {
        assert!(of(1, Some(M), 20., None).is_none());
        assert!(of(1, Some(HopMotion { len_m: 100., ..M }), 100., None).is_none());
        assert!(of(1, Some(M), f64::NAN, None).is_none());
        assert!(of(1, None, 480., None).is_none());
        assert!(of(3, Some(M), 480., None).is_none(), "a bus");
        let one = of(1, Some(M), 480., None).unwrap();
        assert!(Arc::ptr_eq(&one, &of(1, Some(M), 480.4, None).unwrap()), "worked out once");
    }
}
