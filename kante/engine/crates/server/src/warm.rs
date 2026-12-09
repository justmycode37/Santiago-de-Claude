//! The stop searches of the busiest stations, searched ahead: a journey to or from Zürich HB or Bern asked first
//! after a start waits some 130 ms less for its walk search (`App::reach`, up to 200 ms around a big station). For
//! the app's default walker (its settings as it sends them), to and from each station, within the longest walk and
//! twice as far: the searches a first plan of a journey from now on makes. Kept apart from the other answers, so
//! they stay; searched again when the ways with opening hours they can meet open or close.

use crate::model;
use crate::moment::Moment;
use crate::plan::{far_reach, longest_walk, profile_from};
use crate::state::App;
use kante_core::StationIdx;
use kante_core::WalkProfile;
use std::sync::Arc;
use std::time::{Duration, Instant};

/// How many of the busiest stations are searched ahead, without `KANTE_WARM_STATIONS`.
const STATIONS: usize = 40;
/// At most this many stations (some 6 MB, a minute's searches).
const MOST: usize = 500;
/// How often the searches are checked against the ways closed now.
const EVERY: Duration = Duration::from_secs(10 * 60);

/// The app's default settings (src/settings-store.ts) as it sends them (src/engine-journey.ts `options()`).
pub fn app_options() -> model::PlanOptions {
    use crate::pb;
    pb::PlanOptions {
        walk_speed: Some(1.306),
        stairs: pb::Stairs::Ok as i32,
        escalators: Some(true),
        wheelchair: Some(false),
        hills: pb::Hills::Normal as i32,
        flatter_changes: Some(true),
        transfer_margin_s: Some(0),
        max_walk_min: Some(20.0),
        ..Default::default()
    }
    .into()
}

/// The `n` stations with the most departures (`Station::weight`), the busiest first.
fn busiest(app: &App, n: usize) -> Vec<StationIdx> {
    let mut st: Vec<StationIdx> = (0..app.tt.stations.len() as StationIdx).collect();
    st.sort_by_key(|&s| (std::cmp::Reverse(app.tt.stations[s as usize].weight), s));
    st.truncate(n);
    st
}

/// Searches ahead the stations' stop searches for the app's walker at `at`, those that do not hold then: how many.
pub fn warm(app: &App, stations: &[StationIdx], at: Moment) -> usize {
    let opt = app_options();
    let profile = WalkProfile { at: Some(at.walk_time()), ..profile_from(&opt) };
    let reach = longest_walk(&opt);
    let far = far_reach(false, &profile, reach, reach);
    let mut n = 0;
    for &st in stations {
        for to_here in [true, false] {
            for max_s in [reach, far] {
                // one of the plans' slots, so the plans asked meanwhile take turns with these
                let Some(_slot) = slot(app) else { return n };
                n += app.warm_station(st, &profile, max_s, to_here) as usize;
            }
        }
    }
    n
}

/// A slot of [`App::plan_slots`] once one is free (as a plan takes one: `liveapi::run_heavy`); none when they are
/// closed.
fn slot(app: &App) -> Option<tokio::sync::OwnedSemaphorePermit> {
    loop {
        match app.plan_slots.clone().try_acquire_owned() {
            Ok(p) => return Some(p),
            Err(tokio::sync::TryAcquireError::NoPermits) => std::thread::sleep(Duration::from_millis(20)),
            Err(tokio::sync::TryAcquireError::Closed) => return None,
        }
    }
}

/// Starts searching ahead in a thread of its own: `KANTE_WARM_STATIONS` stations (0: none).
pub fn start(app: Arc<App>) {
    let n = match std::env::var("KANTE_WARM_STATIONS") {
        Ok(v) => match v.trim().parse() {
            Ok(n) => n,
            Err(_) => {
                eprintln!("warm: KANTE_WARM_STATIONS={v:?} is not a number; {STATIONS} stations");
                STATIONS
            }
        },
        Err(_) => STATIONS,
    };
    if n > MOST {
        eprintln!("warm: KANTE_WARM_STATIONS={n} is more than {MOST}; {MOST} stations");
    }
    let n = n.min(MOST);
    if n == 0 || app.walk.is_none() {
        return;
    }
    let stations = busiest(&app, n);
    let spawned = std::thread::Builder::new().name("warm".into()).spawn(move || loop {
        let t0 = Instant::now();
        // (a search that panics is told, and the next round goes on)
        let searched = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| warm(&app, &stations, Moment::now()))) {
            Ok(n) => n,
            Err(_) => {
                eprintln!("warm: a search panicked; again in {} minutes", EVERY.as_secs() / 60);
                0
            }
        };
        if searched > 0 {
            let (kept, bytes) = app.reaches.lock().warm_size();
            eprintln!("warm: {searched} stop searches of {} stations in {:.1} s ({kept} kept, about {} kB)", stations.len(), t0.elapsed().as_secs_f64(), bytes / 1024);
        }
        std::thread::sleep(EVERY);
    });
    if let Err(e) = spawned {
        eprintln!("warm: no thread: {e}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_searches_are_those_of_a_first_plan_with_the_app_s_settings() {
        let opt = app_options();
        let p = profile_from(&opt);
        assert!((p.speed_mps - 1.306).abs() < 1e-6, "4.7 km/h");
        assert!(p.escalators && !p.wheelchair && !p.is_step_free());
        let reach = longest_walk(&opt);
        assert_eq!((reach, far_reach(false, &p, reach, reach)), (1200, 2400));
    }
}
