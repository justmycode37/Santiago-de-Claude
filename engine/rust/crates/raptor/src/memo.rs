//! For a question that is asked again until all of the map it needs is loaded: the searches it has made already.
use crate::{Journey, Query, RideBounds, Via};
use kante_core::{Footpaths, StopIdx};
use parking_lot::Mutex;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};

type PlanEntry = (Vec<i64>, Vec<Journey>, bool);

#[derive(Default)]
pub(crate) struct Memo {
    on: AtomicBool,
    plans: Mutex<Vec<PlanEntry>>,
    rides: Mutex<Vec<(Vec<i64>, Arc<RideBounds>)>>,
}

fn put_all<T: Copy>(k: &mut Vec<i64>, all: &[T], f: impl Fn(T) -> i64) {
    k.push(all.len() as i64);
    k.extend(all.iter().map(|&x| f(x)));
}
fn put_walks(k: &mut Vec<i64>, w: &[(StopIdx, i32)]) {
    put_all(k, w, |(s, secs)| ((s as i64) << 32) | i64::from(secs as u32));
}
/// By where they are; while they are not loaded yet they are empty.
fn put_paths(k: &mut Vec<i64>, f: &Footpaths) {
    k.extend([std::ptr::from_ref(f) as usize as i64, f.off.len() as i64, f.edges.len() as i64]);
}
fn put_vias(k: &mut Vec<i64>, vias: &[Via]) {
    k.push(vias.len() as i64);
    for v in vias {
        let Via { stops, stay, arrive, leave, from_origin, to_dest } = *v;
        put_all(k, stops, i64::from);
        k.extend([stay.into(), from_origin.map_or(i64::MIN, i64::from), to_dest.map_or(i64::MIN, i64::from)]);
        put_walks(k, arrive);
        put_walks(k, leave);
    }
}

impl Memo {
    /// Kept until this is called again. The live data has to stay the same meanwhile.
    pub fn start(&self, on: bool) {
        self.on.store(on, Ordering::Relaxed);
        self.plans.lock().clear();
        self.rides.lock().clear();
    }

    pub fn plan(&self, q: &Query, search: impl Fn(&Query) -> Vec<Journey>) -> Vec<Journey> {
        if !self.on.load(Ordering::Relaxed) {
            return search(q);
        }
        // `rides` only makes a search quicker.
        let Query {
            date,
            from,
            window,
            max_arr,
            access,
            access_late,
            egress,
            onboard,
            footpaths,
            walk_speed,
            transfer_margin,
            max_walk,
            max_transfers,
            modes,
            live,
            via,
            rides: _,
            known,
            eve,
        } = *q;
        let mut k = vec![
            date.into(),
            from.into(),
            window.into(),
            max_arr.map_or(i64::MIN, i64::from),
            walk_speed.to_bits().into(),
            transfer_margin.into(),
            max_walk.into(),
            max_transfers.into(),
            modes.into(),
            live.map_or(0, |l| (std::ptr::from_ref(l) as *const () as usize) as i64),
        ];
        k.extend(onboard.map_or([i64::MIN; 3], |o| [o.trip.into(), o.date.into(), o.next_pos.into()]));
        put_walks(&mut k, access);
        put_all(&mut k, access_late, i64::from);
        put_walks(&mut k, egress);
        put_vias(&mut k, via);
        k.push(known.len() as i64);
        k.extend(known.iter().flat_map(|&(dep, arr, n)| [i64::from(dep), i64::from(arr), i64::from(n)]));
        put_paths(&mut k, footpaths);
        let known = self.plans.lock().iter().find(|m| m.0 == k).map(|m| (m.1.clone(), m.2));
        let (journeys, was_eve) = known.unwrap_or_else(|| {
            let flag = AtomicBool::new(false);
            let found = search(&Query { eve: Some(&flag), ..*q });
            self.plans.lock().push((k, found.clone(), flag.load(Ordering::Relaxed)));
            (found, flag.into_inner())
        });
        if let Some(e) = eve.filter(|_| was_eve) {
            e.store(true, Ordering::Relaxed);
        }
        journeys
    }

    pub fn rides(
        &self,
        footpaths: &Footpaths,
        egress: &[(StopIdx, i32)],
        via: &[Via],
        make: impl Fn() -> RideBounds,
    ) -> Arc<RideBounds> {
        if !self.on.load(Ordering::Relaxed) {
            return Arc::new(make());
        }
        let mut k = Vec::new();
        put_paths(&mut k, footpaths);
        put_walks(&mut k, egress);
        put_vias(&mut k, via);
        if let Some(m) = self.rides.lock().iter().find(|m| m.0 == k) {
            return m.1.clone();
        }
        let made = Arc::new(make());
        self.rides.lock().push((k, made.clone()));
        made
    }
}
