//! How vehicles speed up, travel and brake between stops.

use kante_core::Mode;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Motion {
    pub accel: f32,
    pub brake: f32,
    pub cruise: f32,
    pub vmax: f32,
    pub dwell: i64,
}

pub const BORROW_S: i64 = 60;

pub fn of(mode: Option<Mode>, category: &str) -> Option<Motion> {
    let long = matches!(
        category,
        "IC" | "ICE" | "ICN" | "IR" | "IRE" | "EC" | "EN" | "NJ" | "TGV" | "RJ" | "RJX" | "PE" | "EXT"
    );
    let m = |accel, brake, cruise, vmax, dwell| Motion { accel, brake, cruise, vmax, dwell };
    Some(match mode? {
        Mode::Tram => m(1.2, 1.2, 9.0, 19.5, 15),
        Mode::Bus | Mode::OnDemand => m(1.0, 1.1, 9.0, 22.0, 12),
        Mode::Rail if long => m(0.5, 0.6, 30.0, 55.0, 45),
        Mode::Rail => m(0.9, 0.8, 18.0, 44.0, 25),
        Mode::Metro => m(1.1, 1.1, 12.0, 22.0, 20),
        Mode::RackRail => m(0.5, 0.5, 7.0, 20.0, 25),
        Mode::Funicular | Mode::Cableway => m(0.5, 0.5, 5.0, 12.0, 20),
        Mode::Boat => m(0.2, 0.3, 7.0, 15.0, 45),
        Mode::Lift | Mode::Other => return None,
    })
}

impl Motion {
    fn c(&self) -> f32 {
        0.5 / self.accel + 0.5 / self.brake
    }
    pub fn cruise(&self, len: f32, t: f32) -> Option<f32> {
        let (c, disc) = (self.c(), t * t - 4.0 * self.c() * len);
        (len > 0.0 && t > 0.0 && disc >= -0.01).then(|| (t - disc.max(0.0).sqrt()) / (2.0 * c))
    }
    pub fn profile(&self, len: f32, t: f32) -> Option<[f32; 3]> {
        if len <= 0.0 || t <= 0.0 {
            return None;
        }
        match self.cruise(len, t) {
            Some(v) if v > 0.0 && v <= self.vmax => Some([self.accel, self.brake, v]),
            _ => {
                let v = len / (0.75 * t);
                Some([v / (0.25 * t), v / (0.25 * t), v])
            }
        }
    }
    fn least(&self, len: f32) -> i64 {
        (len / (0.75 * self.vmax)).ceil() as i64
    }
    fn unhurried(&self, len: f32) -> i64 {
        let (v, c) = (0.5 * self.cruise, self.c());
        (if len >= v * v * c { len / v + v * c } else { 2.0 * (len * c).sqrt() }).ceil() as i64
    }
}

pub fn share_at(accel: f32, brake: f32, v: f32, len: f32, t: f32, tau: f32) -> f32 {
    if len <= 0.0 || t <= 0.0 {
        return 1.0;
    }
    let (t1, t3) = (v / accel, v / brake);
    let d = if tau < t1 {
        0.5 * accel * tau * tau
    } else if tau < t - t3 {
        0.5 * v * t1 + v * (tau - t1)
    } else {
        len - 0.5 * brake * (t - tau).powi(2)
    };
    (d / len).clamp(0.0, 1.0)
}

/// Seconds after its timetabled time a train leaves at the earliest: the published time is when its doors close, and forecasts without a delay repeat it.
pub fn earliest(mode: Option<Mode>, m: &Motion) -> i64 {
    match mode {
        Some(Mode::Rail) if m.dwell >= 45 => 45,
        Some(Mode::Rail) => 30,
        _ => 0,
    }
}

/// Departures nobody has measured yet are no earlier than `earliest` after their timetabled time; what comes after them keeps its order.
/// Gives those that were moved, each with the forecast it had.
pub fn leave(
    served: &mut [(usize, i64, i64)],
    earliest: i64,
    aimed_dep: impl Fn(usize) -> Option<i64>,
    fixed_dep: impl Fn(usize) -> bool,
) -> Vec<(usize, i64)> {
    let mut moved = Vec::new();
    if earliest <= 0 {
        return moved;
    }
    for k in 0..served.len().saturating_sub(1) {
        if fixed_dep(k) {
            continue;
        }
        if let Some(at) = aimed_dep(k).map(|a| a + earliest).filter(|&at| at > served[k].2) {
            moved.push((served[k].0, served[k].2));
            served[k].2 = at;
        }
        served[k + 1].1 = served[k + 1].1.max(served[k].2);
        served[k + 1].2 = served[k + 1].2.max(served[k + 1].1);
    }
    moved
}

pub fn fit(
    served: &mut [(usize, i64, i64)],
    m: &Motion,
    from: i64,
    until: i64,
    mut len: impl FnMut(usize) -> Option<f32>,
    fixed_dep: impl Fn(usize) -> bool,
    fixed_arr: impl Fn(usize) -> bool,
) {
    let n = served.len();
    if n < 2 {
        return;
    }
    let lens: Vec<Option<f32>> =
        (0..n - 1).map(|k| (served[k + 1].1 >= from && served[k].2 <= until).then(|| len(k)).flatten()).collect();
    for k in 0..n - 1 {
        let Some(l) = lens[k] else { continue };
        let mut deficit = m.least(l) - (served[k + 1].1 - served[k].2);
        if deficit <= 0 {
            continue;
        }
        let dwell = served[k].2 - served[k].1;
        let room = if fixed_dep(k) || dwell > BORROW_S { 0 } else { dwell.max(0) };
        let x = room.min((deficit + 1) / 2);
        served[k].2 -= x;
        deficit -= x;
        if !fixed_arr(k + 1) {
            let cap = if fixed_dep(k + 1) { (served[k + 1].2 - served[k + 1].1).max(0) } else { BORROW_S };
            let y = deficit.min(cap);
            served[k + 1].1 += y;
            served[k + 1].2 = served[k + 1].2.max(served[k + 1].1);
            deficit -= y;
        }
        served[k].2 -= (room - x).min(deficit.max(0));
    }
    let room = |s: &[(usize, i64, i64)], k: usize| lens[k].map_or(0, |l| (s[k + 1].1 - s[k].2 - m.least(l)).max(0));
    for k in 1..n - 1 {
        let short = m.dwell - (served[k].2 - served[k].1);
        if (lens[k - 1].is_none() && lens[k].is_none()) || short <= 0 {
            continue;
        }
        let (ra, rd) =
            (if fixed_arr(k) { 0 } else { room(served, k - 1) }, if fixed_dep(k) { 0 } else { room(served, k) });
        let x = ra.min((short + 1) / 2);
        let y = rd.min(short - x);
        served[k].1 -= x + (ra - x).min(short - x - y);
        served[k].2 += y;
    }
    for k in 0..n - 1 {
        if let Some(l) = lens[k].filter(|_| !fixed_dep(k)) {
            let spare = served[k + 1].1 - served[k].2 - m.unhurried(l);
            if spare > 5 {
                served[k].2 += spare;
            }
        }
    }
    for k in 1..n {
        let least = lens[k - 1].map_or(0, |l| m.least(l));
        if !fixed_arr(k) && served[k].1 < served[k - 1].2 + least {
            served[k].1 = served[k - 1].2 + least;
        }
        if !fixed_dep(k) && served[k].2 < served[k].1 {
            served[k].2 = served[k].1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_train_leaves_after_its_time() {
        let (long, regional) = (of(Some(Mode::Rail), "IC").unwrap(), of(Some(Mode::Rail), "S").unwrap());
        assert_eq!((earliest(Some(Mode::Rail), &long), earliest(Some(Mode::Rail), &regional)), (45, 30));
        assert_eq!(earliest(Some(Mode::Tram), &of(Some(Mode::Tram), "T").unwrap()), 0);
        let aimed = |k: usize| [Some(0), Some(300), None][k];
        // on time: moved; the first one is measured: it stays
        let mut s = vec![(0, 0, 10), (3, 240, 300), (4, 600, 600)];
        assert_eq!(leave(&mut s, 30, aimed, |k| k == 0), [(3, 300)]);
        assert_eq!(s, [(0, 0, 10), (3, 240, 330), (4, 600, 600)]);
        // a forecast that is later than that stays, and nothing arrives before it left
        let mut s = vec![(0, 0, 20), (3, 25, 400), (4, 410, 410)];
        assert_eq!(leave(&mut s, 30, aimed, |_| false), [(0, 20)]);
        assert_eq!(s, [(0, 0, 30), (3, 30, 400), (4, 410, 410)]);
        assert!(leave(&mut s, 0, |_| Some(9000), |_| false).is_empty());
        assert_eq!(s[1].2, 400);
    }

    #[test]
    fn profile_and_fit_preserve_physics() {
        let m = of(Some(Mode::Tram), "T").unwrap();
        let [a, b, v] = m.profile(500.0, 60.0).unwrap();
        assert!((a, b) == (1.2, 1.2) && (share_at(a, b, v, 500.0, 60.0, 5.0) * 500.0 - 15.0).abs() < 0.1);
        let [a, b, v] = m.profile(2000.0, 70.0).unwrap();
        assert!(a > 1.2 && b > 1.2 && (v - 2000.0 / 52.5).abs() < 0.01);
        for (len, t) in [(2000.0f32, 70.0f32), (500.0, 60.0), (150.0, 10.0), (400.0, 600.0)] {
            let [a, b, v] = m.profile(len, t).unwrap();
            assert!(share_at(a, b, v, len, t, 0.0) == 0.0 && (share_at(a, b, v, len, t, t) - 1.0).abs() < 1e-3);
            assert!(share_at(a, b, v, len, t, 1.0) * len < 0.6 * a.max(1.0) + 0.01);
            let mut last = 0.0;
            for s in 0..=1000 {
                let x = share_at(a, b, v, len, t, t * s as f32 / 1000.0);
                assert!(x >= last - 1e-6 && (x - last) * len <= v * t / 1000.0 + 0.05);
                last = x;
            }
        }
        assert!(m.profile(500.0, 41.0).unwrap()[2] <= m.vmax + 1e-3);

        let run = |init: &[(usize, i64, i64)], len: f32, fd: Option<usize>, fa: Option<usize>| {
            let mut s = init.to_vec();
            fit(&mut s, &m, i64::MIN, i64::MAX, |_| Some(len), |k| fd == Some(k), |k| fa == Some(k));
            s
        };
        let s = run(&[(0, 0, 0), (1, 120, 120), (2, 240, 240)], 400.0, None, None);
        assert!(s[1].2 - s[1].1 >= m.dwell && s[1].1 < 120 && s[1].2 > 120);
        let s = run(&[(0, 0, 0), (1, 120, 120), (2, 240, 240)], 400.0, None, Some(1));
        assert!(s[1].1 == 120 && s[1].2 - s[1].1 >= m.dwell);
        let s = run(&[(0, 0, 0), (1, 52, 52), (2, 104, 104)], 760.0, None, None);
        assert!(s[1].1 >= 51 && s[1].2 <= 53 && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2));
        let s = run(&[(0, 0, 60), (1, 60, 60), (2, 180, 180)], 300.0, None, None);
        assert!(
            s[1].1 - s[0].2 >= m.least(300.0) && s.windows(2).all(|w| w[0].2 <= w[1].1) && s.iter().all(|x| x.1 <= x.2)
        );
        let s = run(&[(0, 0, 60), (1, 60, 60), (2, 180, 180)], 300.0, Some(0), None);
        assert!(s[0].2 == 60 && s[1].1 - s[0].2 >= m.least(300.0));
        let s = run(&[(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0), (4, 300, 300)], 450.0, None, None);
        assert!(s.windows(2).all(|w| w[1].1 - w[0].2 >= m.least(450.0)) && s.iter().all(|x| x.1 <= x.2));
        let s = run(&[(0, 0, 0), (1, 300, 300)], 300.0, None, None);
        let t = (s[1].1 - s[0].2) as f32;
        assert!(t < 100.0 && s[1].1 == 300 && 300.0 / t > 0.4 * m.cruise);
        assert_eq!(run(&[(0, 0, 0), (1, 300, 300)], 300.0, Some(0), None)[0].2, 0);
    }
}
