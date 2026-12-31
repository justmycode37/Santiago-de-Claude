//! Where the rides of a journey go through a tunnel, as shares of their ways on the map. Which rails are in one is the
//! same for them and the vehicles (kante-tunnel).
use super::*;
use kante_line::LineMode;
use kante_tunnel::{Rails, Track};
use std::hash::{Hash, Hasher};

/// The parts of a ride in tunnels, in shares of its length on the map. `bores`: as the leg's, if it is known there.
pub(super) fn tunnels(rails: &Rails, path: &[Point], bores: &[u8], mode: LineMode) -> Vec<(f64, f64)> {
    let track = match mode {
        // (a funicular's too)
        LineMode::Train | LineMode::Cable => Track::Train,
        LineMode::Tram => Track::Tram,
        _ => return vec![],
    };
    if path.len() < 2 {
        return vec![];
    }
    let along: Vec<_> = route::distances(path, 0.).iter().map(|km| km * 1000.).collect();
    let mut done = vec![0.];
    for p in path.windows(2) {
        done.push(done[done.len() - 1] + world(p[0]).distance(world(p[1])));
    }
    let share = |m: f64| {
        let i = along.partition_point(|&a| a < m).clamp(1, along.len() - 1);
        let t = ((m - along[i - 1]) / (along[i] - along[i - 1]).max(1e-9)).clamp(0., 1.);
        ((done[i - 1] + (done[i] - done[i - 1]) * t) / done[done.len() - 1]).min(1.)
    };
    let found =
        if bores.len() == path.len() { kante_tunnel::known(bores, &along) } else { rails.tunnels(path, &along, track) };
    found.into_iter().map(|[a, b]| (share(a), share(b))).collect()
}

/// The tunnels of the rides shown, kept while their ways are the same: a journey is told anew with each live time.
#[derive(Default)]
pub(super) struct Known(FxHashMap<u64, Vec<(f64, f64)>>);
impl Known {
    pub(super) fn of(&mut self, rides: &mut [Leg]) {
        let mut now = FxHashMap::default();
        for ride in rides {
            let Some(mode) = ride.mode.filter(|m| !matches!(m, LineMode::Bus | LineMode::Boat)) else { continue };
            if ride.path.len() < 2 || !ride.path.iter().copied().all(valid) {
                continue;
            }
            let mut h = rustc_hash::FxHasher::default();
            (mode == LineMode::Tram).hash(&mut h);
            ride.path.iter().flatten().for_each(|v| v.to_bits().hash(&mut h));
            ride.bores.hash(&mut h);
            let key = h.finish();
            let found = self.0.remove(&key).unwrap_or_else(|| tunnels(Rails::all(), &ride.path, &ride.bores, mode));
            ride.tunnels.clone_from(&found);
            now.insert(key, found);
        }
        self.0 = now;
    }
}
