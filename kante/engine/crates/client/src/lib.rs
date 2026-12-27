//! Scheduled transit and local walking shared by native clients and the browser worker.
use anyhow::{ensure, Context, Result};
use kante_core::{time, Footpaths, ScheduledTrip, StopIdx};
use kante_raptor::{Leg, Query, Router};
use serde_json::{json, Value};
use std::sync::Arc;

mod options;
pub mod search;
mod snapshot;
pub mod tiles;
use options::Options;
pub use snapshot::{pack, pack_paths};

pub struct Planner {
    router: Router<ScheduledTrip>,
    paths: Footpaths,
    ids: snapshot::TripIds,
    alternate: Option<(bool, Footpaths)>,
}

impl Planner {
    pub fn load(snapshot: impl AsRef<[u8]>) -> Result<Self> {
        let (tt, paths, ids) = snapshot::load(snapshot.as_ref())?;
        // Reuse the input allocation for route indices before growing WASM memory.
        drop(snapshot);
        let router = Router::new(Arc::new(tt));
        router.prepare_footpaths(&paths);
        Ok(Self {
            router,
            paths,
            ids,
            alternate: None,
        })
    }

    fn station(&self, id: &str) -> Result<&kante_core::Station> {
        let gtfs = id.strip_prefix("st:").context("expected a station ID")?;
        self.router
            .timetable()
            .stations
            .iter()
            .find(|s| s.gtfs_id == gtfs)
            .context("unknown station")
    }

    fn stop(&self, id: StopIdx) -> Value {
        let tt = self.router.timetable();
        let s = &tt.stops[id as usize];
        let st = &tt.stations[s.station as usize];
        json!({"id": s.gtfs_id, "station": format!("st:{}", st.gtfs_id), "name": st.name, "platform": s.label,
            "pos":s.pos,"precision":s.precision as u8 + 1,"access":s.access as u8,"modes":s.modes})
    }

    fn call(&self, index: u32, date: i32, i: usize) -> Value {
        let tt = self.router.timetable();
        let pattern = tt.trips[index as usize].pattern;
        let flags = tt.pattern_flags(pattern)[i];
        json!({
            "seq":i,"stop":self.stop(tt.pattern_stops(pattern)[i]), "arr":time::to_unix(date,tt.arr(index,i)), "dep":time::to_unix(date,tt.dep(index,i)),
            "pickup":flags & kante_core::FLAG_NO_PICKUP == 0, "dropoff":flags & kante_core::FLAG_NO_DROPOFF == 0,
            "pickupOnRequest":flags & kante_core::FLAG_PICKUP_ON_REQUEST != 0,"dropoffOnRequest":flags & kante_core::FLAG_DROPOFF_ON_REQUEST != 0
        })
    }

    pub fn departures(&self, station: &str, at: &str, limit: usize) -> Result<Value> {
        ensure!((1..=200).contains(&limit), "invalid departure limit");
        let tt = self.router.timetable();
        let (date, secs) = time::from_unix(time::parse_iso(at).context("invalid departure time")?);
        ensure!(
            (tt.start_date..=tt.end_date()).contains(&date),
            "departure outside timetable"
        );
        let tt_stop = station
            .strip_prefix("quay:")
            .map(|id| {
                tt.stops
                    .iter()
                    .position(|s| s.gtfs_id == id)
                    .context("unknown quay")
            })
            .transpose()?;
        let stops = if let Some(i) = tt_stop {
            vec![i as u32]
        } else {
            self.station(station)?.stops.clone()
        };
        let quays: Vec<_> = stops.iter().map(|&s| self.stop(s)).collect();
        let mut rows = Vec::new();
        for event in self.router.departures(&stops, date, secs, limit, None) {
            let trip = event.trip;
            let line = tt.trip_line(trip);
            let pattern = tt.trips[trip as usize].pattern;
            let terminal = *tt.pattern_stops(pattern).last().context("empty pattern")?;
            rows.push(json!({
                "trip":self.ids.id(trip)?, "tripIndex":trip, "serviceDate":time::fmt_date(event.date),
                "category":line.category,"operator":tt.agencies[line.agency as usize].name,"line":line.name, "mode":line.mode.as_str(), "dep":time::to_unix(date, event.dep),
                "stop":self.stop(event.stop), "position":event.pos, "terminal":self.stop(terminal)
            }));
        }
        Ok(json!({"feed":tt.feed_version, "departures":rows,"quays":quays}))
    }

    // A ride or board row carries its snapshot index. Verify the external ID
    // before using it so a saved row cannot resolve to a different trip.
    pub fn trip(&self, index: u32, id: &str, service_date: &str) -> Result<Value> {
        let tt = self.router.timetable();
        let date = time::parse_date(service_date).context("invalid service date")?;
        let trip = tt.trips.get(index as usize).context("unknown trip")?;
        ensure!(self.ids.id(index)? == id, "trip does not match timetable");
        ensure!(
            tt.trip_active(index, date),
            "trip does not run on service date"
        );
        let line = tt.trip_line(index);
        let calls: Vec<_> = (0..tt.pattern_stops(trip.pattern).len())
            .map(|i| self.call(index, date, i))
            .collect();
        Ok(
            json!({"feed":tt.feed_version,"trip":id,"serviceDate":time::fmt_date(date),"category":line.category,"operator":tt.agencies[line.agency as usize].name,"line":line.name,"mode":line.mode.as_str(),"calls":calls}),
        )
    }

    pub fn plan(&self, from: &str, to: &str, at: &str) -> Result<Value> {
        self.plan_local(from, to, at, None, None)
    }

    pub fn plan_local(
        &self,
        from: &str,
        to: &str,
        at: &str,
        origin: Option<&tiles::Area>,
        destination: Option<&tiles::Area>,
    ) -> Result<Value> {
        self.route(
            from,
            to,
            at,
            (origin, destination),
            &[],
            &Options::default(),
        )
    }

    fn route(
        &self,
        from: &str,
        to: &str,
        at: &str,
        (origin, destination): (Option<&tiles::Area>, Option<&tiles::Area>),
        areas: &[Option<&tiles::Area>],
        opt: &Options,
    ) -> Result<Value> {
        let tt = self.router.timetable();
        let timestamp = time::parse_iso(at).context("invalid departure time")?;
        let (date, secs) = time::from_unix(timestamp);
        ensure!(
            (tt.start_date..=tt.end_date()).contains(&date),
            "departure outside timetable"
        );
        ensure!(from != to, "choose two different endpoints");
        let first = origin
            .map(|area| {
                area.with_profile(tiles::point(from)?, timestamp, opt.profile(), opt.limit())
            })
            .transpose()?;
        let last = destination
            .map(|area| area.with_profile(tiles::point(to)?, timestamp, opt.profile(), opt.limit()))
            .transpose()?;
        let ends = |id: &str, end: Option<&tiles::End>, backwards| -> Result<Vec<_>> {
            if let Some(end) = end {
                return end.reach(tt, backwards);
            }
            let station = self.station(id)?;
            Ok(station.stops.iter().map(|&s| (s, 0)).collect())
        };
        let (access, egress) = (
            if opt.onboard.is_some() {
                vec![]
            } else {
                ends(from, first.as_ref(), false)?
            },
            ends(to, last.as_ref(), true)?,
        );
        let paths = match opt.profile().stairs {
            kante_core::StairsPref::Ok if opt.profile().escalators => &self.paths,
            pref => {
                &self
                    .alternate
                    .as_ref()
                    .filter(|(free, _)| *free == (pref == kante_core::StairsPref::Never))
                    .context("missing alternate transfers")?
                    .1
            }
        };
        let mut q = Query::new(date, secs, &access, &egress, paths);
        q.window = opt.window.unwrap_or(0).clamp(0, 7200);
        q.walk_speed = opt.profile().speed_mps;
        q.transfer_margin = opt
            .transfer_margin_s
            .unwrap_or(q.transfer_margin)
            .clamp(0, 1800);
        q.max_walk = opt.limit().min(1500);
        q.max_transfers = opt
            .max_transfers
            .unwrap_or(q.max_transfers)
            .min(kante_raptor::MAX_RIDES as u8 - 1);
        if !opt.modes.is_empty() {
            q.modes = opt
                .modes
                .iter()
                .filter(|m| (1..=11).contains(*m))
                .fold(0, |mask, m| mask | (1 << (m - 1)));
        }
        ensure!(
            opt.via.len() <= kante_raptor::MAX_VIA,
            "too many via stations"
        );
        let mut points = Vec::new();
        let mut tables = Vec::new();
        for (i, (id, _)) in opt.via.iter().enumerate() {
            let at_end = |end: &str| {
                id == end
                    || tiles::point(end)
                        .is_ok_and(|p| tiles::point(id).is_ok_and(|v| p.dist_m(&v) < 10.))
            };
            ensure!(
                !at_end(from) && !at_end(to),
                "a via station or place is an end of the journey"
            );
            if id.starts_with("st:") {
                points.push(None);
                tables.push((vec![], vec![]));
            } else {
                let area = areas
                    .get(i)
                    .copied()
                    .flatten()
                    .context("missing via network")?;
                let end =
                    area.with_profile(tiles::point(id)?, timestamp, opt.profile(), opt.limit())?;
                tables.push((end.reach(tt, true)?, end.reach(tt, false)?));
                points.push(Some(end));
            }
        }
        let first_walk = match (&first, points.first()) {
            (Some(start), Some(Some(_))) => start.direct(tiles::point(&opt.via[0].0)?),
            _ => None,
        };
        let last_walk = match (points.last(), &last) {
            (Some(Some(end)), Some(_)) => end.direct(tiles::point(to)?),
            _ => None,
        };
        let via = opt
            .via
            .iter()
            .enumerate()
            .map(|(i, (id, stay))| {
                Ok(kante_raptor::Via {
                    stops: if points[i].is_none() {
                        &self.station(id)?.stops
                    } else {
                        &[]
                    },
                    stay: (*stay).clamp(0, 86400),
                    arrive: &tables[i].0,
                    leave: &tables[i].1,
                    from_origin: first_walk.as_ref().filter(|_| i == 0).map(|w| w.0),
                    to_dest: last_walk
                        .as_ref()
                        .filter(|_| i + 1 == opt.via.len())
                        .map(|w| w.0),
                })
            })
            .collect::<Result<Vec<_>>>()?;
        q.via = &via;
        if let Some((id, day, seq)) = &opt.onboard {
            let trip = self.ids.find(id).context("unknown trip")?;
            let day = time::parse_date(day).context("invalid service date")?;
            ensure!(tt.trip_active(trip, day), "inactive trip");
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            let next_pos = seq.unwrap_or_else(|| {
                (1..n)
                    .find(|&i| time::to_unix(day, tt.arr(trip, i)) >= timestamp)
                    .unwrap_or(n) as u16
            });
            ensure!((1..n).contains(&(next_pos as usize)), "invalid next stop");
            q.onboard = Some(kante_raptor::Onboard {
                trip,
                date: day,
                next_pos,
            });
            q.window = 0;
        }
        let mut journeys;
        if opt.arrive_by || opt.earlier {
            q.max_arr = opt.arrive_by.then_some(secs);
            let mut back = 3600;
            loop {
                q.from = secs - back;
                q.window = back;
                journeys = self.router.plan(&q);
                journeys.retain(|j| {
                    if opt.arrive_by {
                        j.arr <= secs
                    } else {
                        j.dep <= secs
                    }
                });
                if back >= 86400
                    || journeys
                        .iter()
                        .map(|j| j.dep)
                        .max()
                        .is_some_and(|d| d >= q.from + 900)
                {
                    break;
                }
                back = (back * 2).min(86400);
            }
            journeys.sort_by_key(|j| std::cmp::Reverse(j.dep));
        } else {
            journeys = self.router.plan(&q);
        }
        journeys.truncate(24);
        let unix = |s| time::to_unix(date, s);
        let stop = |id| self.stop(id);
        let mut results = Vec::new();
        if let (Some(start), Some(_), true) = (&first, &last, via.is_empty()) {
            if let Some((duration, path)) = start.direct(tiles::point(to)?) {
                let arr = timestamp + duration as i64;
                results.push(json!({"dep":timestamp,"arr":arr,"transfers":0,"legs":[
                    {"kind":"walk","dep":timestamp,"arr":arr,"path":path}
                ]}));
            }
        }
        for j in journeys {
            let mut legs = Vec::new();
            for leg in j.legs {
                match leg {
                    Leg::Ride { trip, date: day, from_pos, to_pos, dep, arr, stay_seated, onboard } => {
                        let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
                        let line = tt.trip_line(trip);
                        legs.push(json!({
                            "kind": "ride", "tripIndex":trip, "trip": self.ids.id(trip)?, "serviceDate": time::fmt_date(day),
                            "category":line.category,"operator":tt.agencies[line.agency as usize].name,"line": line.name, "mode": line.mode.as_str(), "staySeated": stay_seated, "onboard":onboard,
                            "calls":(from_pos..=to_pos).map(|i|self.call(trip,day,i as usize)).collect::<Vec<_>>(),
                            "terminal":stop(*stops.last().context("empty pattern")?),
                            "from": stop(stops[from_pos as usize]), "to": stop(stops[to_pos as usize]),
                            "dep": unix(dep), "arr": unix(arr),
                        }));
                    }
                    Leg::Transfer { from, to, dep, arr, .. } => legs.push(json!({
                        "kind": "transfer", "from": stop(from), "to": stop(to), "dep": unix(dep), "arr": unix(arr),
                    })),
                    Leg::Access { to, dep, arr } => {
                        if let Some(start) = &first {
                            legs.push(json!({
                                "kind":"access","to":stop(to),"dep":unix(dep),"arr":unix(arr),
                                "path":start.path(to, false)?,
                            }))
                        }
                    }
                    Leg::Egress { from, dep, arr } => {
                        if let Some(end) = &last {
                            legs.push(json!({
                                "kind":"egress","from":stop(from),"dep":unix(dep),"arr":unix(arr),
                                "path":end.path(from, true)?,
                            }))
                        }
                    }
                    Leg::ToVia {via,from,dep,arr} => {
                        let end = points[via as usize].as_ref().context("missing via point")?;
                        let (s,path) = if from == u32::MAX {
                            (None,first_walk.as_ref().context("no walk to via")?.1.clone())
                        } else { (Some(stop(from)),end.path(from,true)?) };
                        legs.push(json!({"kind":"toVia","via":via,"from":s,"path":path,"dep":unix(dep),"arr":unix(arr)}));
                    }
                    Leg::FromVia {via,to,dep,arr} => {
                        let end = points[via as usize].as_ref().context("missing via point")?;
                        let (s,path) = if to == u32::MAX {
                            (None,last_walk.as_ref().context("no walk from via")?.1.clone())
                        } else { (Some(stop(to)),end.path(to,false)?) };
                        legs.push(json!({"kind":"fromVia","via":via,"to":s,"path":path,"dep":unix(dep),"arr":unix(arr)}));
                    }
                }
            }
            results.push(json!({"dep": unix(j.dep), "arr": unix(j.arr), "transfers": j.transfers, "legs": legs}));
        }
        Ok(json!({"feed": tt.feed_version, "journeys": results}))
    }
}

#[cfg(target_arch = "wasm32")]
mod web {
    use super::*;
    use wasm_bindgen::prelude::*;

    fn opts(s: &str) -> Result<Options, JsError> {
        serde_json::from_str(s).map_err(|e| JsError::new(&e.to_string()))
    }
    fn js(e: anyhow::Error) -> JsError {
        JsError::new(&e.to_string())
    }

    #[wasm_bindgen]

    pub struct Walking(tiles::Catalog);

    #[wasm_bindgen]
    impl Walking {
        #[wasm_bindgen(constructor)]
        pub fn new(bytes: &[u8]) -> Result<Walking, JsError> {
            tiles::Catalog::load(bytes).map(Walking).map_err(js)
        }
        pub fn keys(&self, point: &str, options: &str) -> Result<Vec<String>, JsError> {
            let opt = opts(options)?;
            let radius = (opt.limit() as f32 * opt.profile().speed_mps + 130.).max(1300.);
            self.0
                .with_radius(tiles::point(point).map_err(js)?, radius)
                .map_err(js)
        }
    }

    #[wasm_bindgen]
    #[derive(Default)]
    pub struct Neighborhood(tiles::Builder, Option<tiles::Area>);

    #[wasm_bindgen]
    impl Neighborhood {
        #[wasm_bindgen(constructor)]
        pub fn new() -> Neighborhood {
            Self::default()
        }
        pub fn walk(
            &self,
            from: &str,
            to: &str,
            at: &str,
            options: &str,
        ) -> Result<String, JsError> {
            let opt = opts(options)?;
            let route = || -> Result<_> {
                let time = time::parse_iso(at).context("invalid departure time")?;
                let start = self
                    .1
                    .as_ref()
                    .context("missing walking network")?
                    .with_profile(tiles::point(from)?, time, opt.profile(), opt.limit())?;
                let (duration, path) = start
                    .direct(tiles::point(to)?)
                    .context("no local walking path")?;
                Ok(
                    json!({"kind":"walk","dep":time,"arr":time+duration as i64,"path":path})
                        .to_string(),
                )
            };
            route().map_err(js)
        }

        pub fn add(&mut self, index: &Walking, name: &str, data: &[u8]) -> Result<(), JsError> {
            self.0.add(&index.0, name, data).map_err(js)
        }
        pub fn build(&mut self) -> Result<(), JsError> {
            self.1 = Some(std::mem::take(&mut self.0).build().map_err(js)?);
            Ok(())
        }
    }

    #[wasm_bindgen]
    pub struct Transit(Planner);

    #[wasm_bindgen]
    impl Transit {
        #[wasm_bindgen(constructor)]
        pub fn new(snapshot: Vec<u8>) -> Result<Transit, JsError> {
            Planner::load(snapshot)
                .map(Transit)
                .map_err(|e| JsError::new(&e.to_string()))
        }

        pub fn departures(&self, station: &str, at: &str, limit: usize) -> Result<String, JsError> {
            self.0
                .departures(station, at, limit)
                .map(|v| v.to_string())
                .map_err(js)
        }

        pub fn transfers(&mut self, free: bool, data: &[u8]) -> Result<(), JsError> {
            let paths = snapshot::read_paths(data, self.0.router.timetable()).map_err(js)?;
            self.0.alternate = Some((free, paths));
            Ok(())
        }

        pub fn trip(&self, index: Option<u32>, id: &str, date: &str) -> Result<String, JsError> {
            let index = index
                .or_else(|| self.0.ids.find(id))
                .context("unknown trip")
                .map_err(js)?;
            self.0
                .trip(index, id, date)
                .map(|v| v.to_string())
                .map_err(js)
        }

        #[allow(clippy::too_many_arguments)]
        pub fn local(
            &self,
            from: &str,
            to: &str,
            at: &str,
            a: &Neighborhood,
            b: &Neighborhood,
            c: &Neighborhood,
            d: &Neighborhood,
            e: &Neighborhood,
            options: &str,
        ) -> Result<String, JsError> {
            self.0
                .route(
                    from,
                    to,
                    at,
                    (a.1.as_ref(), b.1.as_ref()),
                    &[c.1.as_ref(), d.1.as_ref(), e.1.as_ref()],
                    &opts(options)?,
                )
                .map(|v| v.to_string())
                .map_err(js)
        }

        pub fn plan(
            &self,
            from: &str,
            to: &str,
            at: &str,
            options: &str,
        ) -> Result<String, JsError> {
            self.0
                .route(from, to, at, (None, None), &[], &opts(options)?)
                .map(|v| v.to_string())
                .map_err(|e| JsError::new(&e.to_string()))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::Timetable;

    #[test]
    fn snapshot_round_trip_and_bad_downloads() {
        let tt = Timetable {
            start_date: time::parse_date("2026-12-21").unwrap(),
            n_days: 1,
            stop_pattern_off: vec![0].into(),
            ..Default::default()
        };
        let paths = Footpaths {
            off: vec![0].into(),
            ..Default::default()
        };
        let mut bytes = Vec::new();
        pack(&mut bytes, &tt, &paths).unwrap();
        let planner = Planner::load(&bytes).unwrap();
        let err = planner
            .plan("st:a", "st:b", "2026-12-20T08:00")
            .unwrap_err();
        assert_eq!(err.to_string(), "departure outside timetable");
        let err = planner
            .plan("st:a", "st:b", "2026-12-21T08:00")
            .unwrap_err();
        assert_eq!(err.to_string(), "unknown station");
        let len = bytes.len();
        assert!(Planner::load(&bytes[..len - 1]).is_err());
        bytes[len - 8] ^= 1; // gzip CRC
        assert!(Planner::load(&bytes).is_err());
    }
}

#[cfg(test)]
mod real;
