//! The questions of the API and their answers: what is asked is checked, and answered from the `App`.

use crate::moment::Moment;
use crate::plan::restore::Wanted;
use crate::{identify, liveapi, pb, said, wire, App, Status};
use kante_core::geo::{BBox, LatLon};
use kante_core::{time, *};
use kante_share::Ride;
use std::sync::OnceLock;

const NIGHT_AFTER_S: i32 = 6 * 3600;
const TAG_LIMIT: usize = 40;
const TAG_RADIUS_M: u32 = 1_500;
const TAG_RADIUS_MAX_M: u32 = 25_000;
const MAX_TAGS: usize = 24;
/// Of all the journeys brought up to date at once.
const MAX_HELD_LEGS: usize = 100;
/// Rides of one journey to be found again: more than any has.
const MAX_WANTED: usize = 20;
/// From one of them to the next: as in a link.
const MAX_APART_S: u32 = 3 * 86_400;

fn valid_lat(lat: f64) -> bool {
    lat.is_finite() && (-85.0..=85.0).contains(&lat)
}
fn coord_of(c: pb::Coord) -> Option<LatLon> {
    let (lat, lon) = (c.lat(), c.lon());
    (valid_lat(lat) && lon.is_finite() && (-180.0..=180.0).contains(&lon)).then(|| LatLon::from_deg(lat, lon))
}
fn middle(b: &BBox) -> LatLon {
    LatLon {
        lat: ((b.min.lat as i64 + b.max.lat as i64) / 2) as i32,
        lon: ((b.min.lon as i64 + b.max.lon as i64) / 2) as i32,
    }
}
pub fn onboard_of(app: &App, ob: &pb::OnboardRef) -> Result<(TripIdx, time::Date), Status> {
    let s = ob.service_date.as_bytes();
    let well_formed = match s.len() {
        8 => s.iter().all(u8::is_ascii_digit),
        10 => s.iter().enumerate().all(|(i, c)| if i == 4 || i == 7 { *c == b'-' } else { c.is_ascii_digit() }),
        _ => false,
    };
    let date = time::parse_date(&ob.service_date)
        .filter(|_| well_formed)
        .ok_or_else(|| Status::invalid_argument("serviceDate must be YYYY-MM-DD"))?;
    Moment::try_from(i64::from(date) * 86_400 + 43_200).map_err(|e| Status::invalid_argument(e.to_string()))?;
    let trip = app.router.find_trip(&ob.trip_id).ok_or_else(|| Status::not_found("unknown trip"))?;
    if !app.tt.trip_active(trip, date) {
        return Err(Status::not_found("the trip does not run on that date"));
    }
    Ok((trip, date))
}

fn bbox_of(b: Option<pb::BBox>) -> Result<BBox, Status> {
    let Some(pb::BBox { south_west: Some(sw), north_east: Some(ne) }) = b else {
        return Err(Status::invalid_argument("bbox must be west,south,east,north"));
    };
    let (w, s, e, n) = (sw.lon(), sw.lat(), ne.lon(), ne.lat());
    if w > e
        || s > n
        || ![w, s, e, n].iter().all(|x| x.is_finite())
        || !valid_lat(s)
        || !valid_lat(n)
        || w < -180.0
        || e > 180.0
    {
        return Err(Status::invalid_argument("bbox must be west,south,east,north"));
    }
    Ok(BBox::from_deg(s, w, n, e))
}

pub fn vehicle_box(b: Option<pb::BBox>) -> Result<BBox, Status> {
    let bbox = bbox_of(b)?;
    (bbox.min.dist_m(&bbox.max) <= 120_000.0).then_some(bbox).ok_or_else(|| Status::invalid_argument("bbox too large"))
}

fn fallback_station_search(app: &App, q: &str, near: Option<LatLon>, limit: usize) -> Vec<pb::Place> {
    let q = text::normalize(q);
    if q.is_empty() {
        return vec![];
    }
    let tokens: Vec<&str> = q.split(' ').collect();
    let mut hits: Vec<(f32, u32)> = app
        .station_norm
        .iter()
        .enumerate()
        .filter(|(_, name)| tokens.iter().all(|t| name.split(' ').any(|w| w.starts_with(t))))
        .map(|(i, name)| {
            let st = &app.tt.stations[i];
            let mut score = (st.weight as f32 + 1.0).ln()
                + if name == &q {
                    6.0
                } else if name.starts_with(&q) {
                    3.0
                } else {
                    0.0
                };
            if let Some(n) = near {
                score += 3.0 / (1.0 + st.pos.dist_m(&n) / 3000.0);
            }
            (score, i as u32)
        })
        .collect();
    hits.sort_by(|a, b| b.0.total_cmp(&a.0));
    hits.truncate(limit);
    hits.into_iter()
        .map(|(_, i)| {
            let mut p = app.station_place(i);
            p.dist_m = near.map(|n| n.dist_m(&app.tt.stations[i as usize].pos) as u32);
            p
        })
        .collect()
}

fn board_of(app: &App, station: Option<&str>, quay: Option<&str>) -> Result<(StationIdx, Vec<StopIdx>), Status> {
    if let Some(q) = quay {
        let stops = app.quays_of(q);
        let first = *stops.first().ok_or_else(|| Status::invalid_argument("unknown quay"))?;
        Ok((app.stop_station(first), stops))
    } else if let Some(id) = station {
        let st = app
            .station_by_id(id)
            .or_else(|| liveapi::station_of(app, id))
            .ok_or_else(|| Status::invalid_argument("unknown station"))?;
        Ok((st, app.tt.stations[st as usize].stops.clone()))
    } else {
        Err(Status::invalid_argument("station or quay is required"))
    }
}

fn board(
    app: &App,
    is_station: bool,
    time: Option<Moment>,
    limit: Option<usize>,
    top_up: Option<usize>,
    (station, stops): (StationIdx, Vec<StopIdx>),
) -> pb::DeparturesResponse {
    let (tt, at) = (&app.tt, time.unwrap_or_else(Moment::now));
    let ((date, secs), live_arc, limit) = (at.service_time(), app.live_view(), limit.unwrap_or(40).clamp(1, 200));
    let live = live_arc.as_deref();
    let mut departures: Vec<pb::Departure> = app
        .router
        .departures(&stops, date, secs, limit, live)
        .iter()
        .map(|e| {
            let (t, tl) = (&tt.trips[e.trip as usize], live.and_then(|l| l.trip(e.date, e.trip)));
            let actual = tl.map(|l| l.quay_at(e.pos as usize)).filter(|&q| q != NONE && q != e.stop);
            let (number, next) = (tt.str(t.short_name), tt.pattern_stops(t.pattern).get(e.pos as usize + 1).copied());
            pb::Departure {
                line: Some(app.line_badge(e.trip)),
                headsign: tt.str(t.headsign).to_string(),
                number: (!number.is_empty()).then(|| number.to_string()),
                trip_id: tt.trip_gtfs_id(e.trip).to_string(),
                service_date: time::fmt_date(e.date),
                seq: e.pos.into(),
                dep: wire::ts(time::to_unix(date, if tl.is_some() { e.live_dep } else { e.dep })),
                aimed_dep: Some(wire::ts(time::to_unix(date, e.dep))),
                live: tl.is_some(),
                cancelled: e.cancelled,
                quay_id: tt.stops[actual.unwrap_or(e.stop) as usize].gtfs_id.clone(),
                planned_label: actual.map(|_| tt.stops[e.stop as usize].label.clone()),
                towards: next.map(|n| app.stop_name(n).to_string()),
                bearing: next.map(|n| tt.stops[e.stop as usize].pos.bearing_deg(&tt.stops[n as usize].pos).round()),
                headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(u32::from(t.headway_s)),
            }
        })
        .collect();
    if let Some(l) = live.filter(|l| !l.extras().is_empty()) {
        let from = time::to_unix(date, secs);
        let until =
            if departures.len() >= limit { departures.last().map_or(from, |d| i64::from(d.dep)) } else { from + 7200 };
        departures.extend(liveapi::extra_departures(app, l, &stops, from, until));
        departures.sort_by_key(|d| d.dep);
    }
    let quays: Vec<pb::Quay> = tt.stations[station as usize].stops.iter().map(|&s| app.quay(s)).collect();
    let mut top_ups = Vec::new();
    if let (Some(n), true) = (top_up.map(|n| n.clamp(1, 10)), is_station) {
        let key = |d: &pb::Departure| (d.trip_id.clone(), d.service_date.clone(), d.seq);
        let have: std::collections::HashSet<_> = departures.iter().map(key).collect();
        for q in &quays {
            if departures.iter().filter(|d| !d.cancelled && d.quay_id == q.id).count() >= n {
                continue;
            }
            if let Ok(here) = board_of(app, None, Some(&q.id)) {
                let own = board(app, false, Some(at), Some(n), None, here)
                    .departures
                    .into_iter()
                    .filter(|d| !have.contains(&key(d)))
                    .collect();
                top_ups.push(pb::QuayDepartures { quay_id: q.id.clone(), departures: own });
            }
        }
    }
    pb::DeparturesResponse {
        station: Some(app.station_place(station)),
        quays,
        departures,
        realtime: live.is_some(),
        top_ups,
    }
}

fn trip_of(
    app: &App,
    id: String,
    date: &str,
    t: Option<Moment>,
    live: Option<&dyn LiveView>,
) -> Result<pb::Trip, Status> {
    let (tt, now) = (&app.tt, t.unwrap_or_else(Moment::now).unix());
    let date = time::parse_date(date).ok_or_else(|| Status::invalid_argument("date must be YYYY-MM-DD"))?;
    let (trip_id, service_date, line, headsign, number, calls, run, state, cancelled, headway_s, extra) =
        if id.starts_with("extra:") {
            let x = live
                .and_then(|l| l.extra(&id))
                .filter(|x| x.date == date)
                .ok_or_else(|| Status::not_found("unknown or expired extra journey"))?;
            let run = liveapi::Run::of_extra(x);
            let calls = run
                .calls
                .iter()
                .enumerate()
                .map(|(i, c)| {
                    let xc = &x.calls[i];
                    wire::stop_call(
                        i as u16,
                        app.quay(c.stop),
                        c.arr.map(|a| xc.aimed_arr.unwrap_or(a)),
                        c.dep.map(|d| xc.aimed_dep.unwrap_or(d)),
                        c.arr.zip(xc.aimed_arr).map(|(a, s)| (a - s) as i32),
                        c.dep.zip(xc.aimed_dep).map(|(d, s)| (d - s) as i32),
                        None,
                        c.skipped,
                        false,
                        true,
                        None,
                    )
                })
                .collect::<Vec<_>>();
            let state = if x.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted };
            (
                x.id.clone(),
                time::fmt_date(x.date),
                liveapi::extra_badge(x),
                x.headsign.clone(),
                None,
                calls,
                run,
                state,
                x.cancelled,
                None,
                true,
            )
        } else {
            let trip = app.router.find_trip(&id).ok_or_else(|| Status::not_found("unknown trip"))?;
            if !tt.trip_active(trip, date) {
                return Err(Status::not_found("the trip does not run on that date"));
            }
            let tl = live.and_then(|l| l.trip(date, trip));
            let (run, tr) = (liveapi::Run::of_trip(app, trip, date, tl), &tt.trips[trip as usize]);
            let calls: Vec<_> =
                (0..tt.pattern_stops(tr.pattern).len()).map(|pos| app.stop_call(trip, date, pos, tl)).collect();
            let number = tt.str(tr.short_name);
            (
                id,
                time::fmt_date(date),
                app.line_badge(trip),
                tt.str(tr.headsign).to_string(),
                (!number.is_empty()).then(|| number.to_string()),
                calls,
                run,
                App::live_state_pb(tl),
                tl.is_some_and(|l| l.cancelled),
                (tr.flags & TRIP_FREQUENCY != 0).then_some(u32::from(tr.headway_s)),
                false,
            )
        };
    let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
    let (path, path_at, straight_hops) =
        liveapi::run_path(app, &run, 0, calls.len().saturating_sub(1)).unwrap_or_default();
    Ok(pb::Trip {
        trip_id,
        service_date,
        line: Some(line),
        headsign,
        number,
        calls,
        geometry,
        path,
        path_at,
        straight_hops,
        live: state as i32,
        cancelled,
        headway_s,
        live_info: Some(liveapi::live_info(&run.facts, liveapi::feed_age(app), now)),
        position: liveapi::position(app, &run, now),
        extra,
        from_seq: None,
        to_seq: None,
    })
}

fn in_timetable(tt: &Timetable, t: Moment) -> Result<(), Status> {
    let (day, secs) = t.service_time();
    if day < tt.start_date || day > tt.end_date() + 1 || (day == tt.end_date() + 1 && secs >= NIGHT_AFTER_S) {
        let (from, to, day) = (time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), time::fmt_date(day));
        return Err(Status::out_of_range(format!("no timetable for {day}: it runs from {from} to {to}")));
    }
    Ok(())
}

// ------------------------------------------------------------------ one function per question
//
// Each checks what it is asked, which is quick, and gives back the work itself, which may take a while: a server does
// that part on a thread of its own once it is the request's turn.

fn at(t: u32) -> Result<Moment, Status> {
    Moment::try_from(i64::from(t)).map_err(|e| Status::invalid_argument(e.to_string()))
}
fn at_opt(t: Option<u32>) -> Result<Option<Moment>, Status> {
    t.map(at).transpose()
}

pub fn search(app: &App, r: pb::SearchRequest) -> Result<pb::SearchResponse, Status> {
    let (within, near) = (r.within.map(|b| bbox_of(Some(b))).transpose()?, r.near.and_then(coord_of));
    if !r.tags.is_empty() {
        let idx = app.search.as_ref().filter(|s| s.has_tags()).ok_or_else(|| {
            Status::invalid_argument(
                "this engine's search index has no places by kind (no \"search-tags\" in its features)",
            )
        })?;
        if r.tags.len() > MAX_TAGS {
            return Err(Status::invalid_argument(format!("at most {MAX_TAGS} tags")));
        }
        let tags: Vec<&str> = r.tags.iter().map(String::as_str).map(str::trim).collect();
        if let Some(t) =
            tags.iter().find(|t| t.len() > 80 || t.split_once(':').is_none_or(|(k, v)| k.is_empty() || v.is_empty()))
        {
            return Err(Status::invalid_argument(format!("a tag is key:value (\"amenity:pharmacy\"), not {t:?}")));
        }
        let from = near
            .or_else(|| within.as_ref().map(middle))
            .ok_or_else(|| Status::invalid_argument("a search by tags needs near or within"))?;
        let (limit, radius, named) = (
            r.limit.map_or(10, |n| n as usize).clamp(1, TAG_LIMIT),
            r.radius_m.unwrap_or(TAG_RADIUS_M).clamp(1, TAG_RADIUS_MAX_M) as f32,
            r.named.unwrap_or(0).min(TAG_LIMIT as u32) as usize,
        );
        let results = idx
            .search_tags_named(&tags, &r.q, from, within, radius, limit, named)
            .iter()
            .map(|h| app.hit_place(h, near))
            .collect();
        return Ok(pb::SearchResponse { results });
    }
    let limit = r.limit.map_or(10, |n| n as usize).clamp(1, 30);
    let results = match (&app.search, within) {
        (Some(idx), Some(b)) => idx
            .search_within(&r.q, Some(near.unwrap_or_else(|| middle(&b))), Some(b), limit)
            .iter()
            .filter(|h| b.contains(&h.pos))
            .map(|h| app.hit_place(h, near))
            .collect(),
        (Some(idx), None) => {
            idx.search_within(&r.q, near, None, limit).iter().map(|h| app.hit_place(h, near)).collect()
        }
        (None, within) => {
            let mut res = fallback_station_search(app, &r.q, near, if within.is_some() { 150 } else { limit });
            if let Some(b) = within {
                res.retain(|pl| pl.pos.is_some_and(|p| b.contains(&p.lat_lon())));
                res.truncate(limit);
            }
            res
        }
    };
    Ok(pb::SearchResponse { results })
}

pub fn reverse(app: &App, r: pb::ReverseRequest) -> Result<pb::Place, Status> {
    if let Some(id) = &r.station {
        let st = id.strip_prefix("st:").and_then(|id| app.station_by_id(id));
        return st.map(|st| app.station_place(st)).ok_or_else(|| Status::not_found("unknown station"));
    }
    let pos = r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
    if coord_of(pos).is_none() {
        return Err(Status::invalid_argument("pos is not a coordinate"));
    }
    let (mut end, dist) = app.pinned(pos.lat(), pos.lon(), None).map_err(Status::invalid_argument)?;
    end.place.dist_m = dist;
    Ok(end.place)
}

/// The trips asked for, and a second search beside them where the request asks to choose among them.
pub struct Plan {
    req: pb::PlanRequest,
    second: Option<pb::PlanRequest>,
    time: Option<Moment>,
    page: Option<crate::plan::Page>,
    /// Looked up with the trips.
    wanted: OnceLock<Option<Wanted>>,
}

impl Plan {
    pub fn asked(app: &App, mut req: pb::PlanRequest) -> Result<Plan, Status> {
        if req.via.iter().any(|v| v.place.is_none()) {
            return Err(Status::invalid_argument("via.place is required"));
        }
        let stays: u64 = req.via.iter().map(|v| u64::from(v.stay_s)).sum();
        if req.via.len() > kante_raptor::MAX_VIA || stays > u64::from(crate::plan::MAX_VIA_STAY_S) {
            return Err(Status::invalid_argument(format!(
                "via: at most {} places (a place, or a station st:…), stayed at for at most {} s together",
                kante_raptor::MAX_VIA,
                crate::plan::MAX_VIA_STAY_S
            )));
        }
        let time = at_opt(req.time)?;
        let page = req.page.as_deref().map(crate::plan::Page::parse).transpose().map_err(Status::invalid_argument)?;
        if let Some(pb::plan_request::Start::Onboard(ob)) = &req.start {
            onboard_of(app, ob)?;
        } else if page.is_none() {
            in_timetable(&app.tt, time.unwrap_or_else(Moment::now))?;
        }
        if let Some(why) = crate::choose::refused(&req) {
            return Err(Status::invalid_argument(why));
        }
        if let Some(c) = &req.choose {
            if c.window_s > 0 {
                let end = req.time.and_then(|t| {
                    if req.arrive_by {
                        t.checked_sub(c.window_s)
                    } else {
                        t.checked_add(c.window_s)
                    }
                });
                if c.window_s > 25 * 3600
                    || page.is_some()
                    || !matches!(req.start, Some(pb::plan_request::Start::From(_)))
                {
                    return Err(Status::invalid_argument(
                        "use a window of at most one day from a place without paging",
                    ));
                }
                in_timetable(
                    &app.tt,
                    at(end.ok_or_else(|| Status::invalid_argument("missing or invalid time window"))?)?,
                )?;
            }
            if c.flatter {
                req.options.get_or_insert_default().hills = pb::Hills::Avoid as i32;
            }
        }
        Ok(Plan { second: crate::choose::closer(&req), req, time, page, wanted: OnceLock::new() })
    }
    /// Not all of it is asked yet: what is there already is made ready.
    pub fn prepare(app: &App, req: &pb::PlanRequest) -> Result<(), Status> {
        app.prepare(req, at_opt(req.time)?);
        Ok(())
    }
    fn trips(&self, app: &App) -> Result<pb::PlanResponse, Status> {
        self.trips_with(app, None)
    }
    fn trips_with(&self, app: &App, memo: Option<&crate::plan::PlanMemo>) -> Result<pb::PlanResponse, Status> {
        let wanted = self.wanted.get_or_init(|| {
            // (on foot, and what nobody can read: no rides)
            let rides = Ride::read(&self.req.choose.as_ref()?.wanted.as_ref()?.rides)?;
            let near = rides.windows(2).all(|r| r[1].dep.checked_sub(r[0].dep).is_some_and(|s| s <= MAX_APART_S));
            (near && (1..=MAX_WANTED).contains(&rides.len())).then(|| app.wanted(&rides))
        });
        app.plan_with_memo(&self.req, self.time, self.page, wanted.as_ref(), memo).map_err(Status::invalid_argument)
    }
    /// More trips to choose among. If this search fails, the list is only shorter.
    fn second(&self, app: &App, memo: Option<&crate::plan::PlanMemo>) -> Vec<pb::Journey> {
        self.second
            .as_ref()
            .and_then(|q| app.plan_with_memo(q, self.time, None, None, memo).ok())
            .map(|r| r.journeys)
            .unwrap_or_default()
    }
    /// The whole answer.
    pub fn whole(&self, app: &App) -> Result<pb::PlanResponse, Status> {
        // Both passes use the same endpoints and walking preferences; share only the per-question walk memo.
        let memo = self.second.as_ref().map(|_| crate::plan::PlanMemo::default());
        let trips = self.trips_with(app, memo.as_ref())?;
        let second = if app.short() { Vec::new() } else { self.second(app, memo.as_ref()) };
        Ok(self.answer(trips, second))
    }
    /// Only the journey that is asked for by its rides, if they still run: for an engine without the map, whose walks are guessed
    /// (`Walk.approximate`). They do for a trip somebody already has, not to choose one by.
    pub fn known(&self, app: &App) -> Option<pb::PlanResponse> {
        let mut res = self.answer(self.trips(app).ok()?, Vec::new());
        let choice = res.choice.as_mut()?;
        let id = choice.wanted.clone()?;
        choice.offers.retain(|o| o.id == id);
        res.journeys.retain(|j| j.id == id);
        (res.walk_only, res.earlier, res.later) = (None, None, None);
        (!res.journeys.is_empty()).then_some(res)
    }
    fn answer(&self, trips: pb::PlanResponse, besides: Vec<pb::Journey>) -> pb::PlanResponse {
        if self.req.choose.is_some() {
            crate::choose::choose(&self.req, trips, besides, self.wanted.get().and_then(Option::as_ref))
        } else {
            trips
        }
    }
}

pub fn plan_walk(
    _: &App,
    r: pb::WalkRequest,
) -> Result<impl FnOnce(&App) -> Result<pb::Walk, Status> + Send + 'static, Status> {
    let time = at_opt(r.time)?;
    Ok(move |app: &App| app.walk_direct(&r, time).map_err(Status::invalid_argument))
}

pub fn reach(
    _: &App,
    r: pb::ReachRequest,
) -> Result<impl FnOnce(&App) -> Result<pb::ReachResponse, Status> + Send + 'static, Status> {
    let (from, options): (wire::PlaceRef, wire::PlanOptions) =
        (r.from.map(Into::into).unwrap_or_default(), wire::options(r.options.as_ref()));
    Ok(move |app: &App| {
        let (profile, ep) =
            (crate::plan::profile_from(&options), app.resolve(&from).map_err(Status::invalid_argument)?);
        let reach = app.reach(&ep, &profile, (options.max_walk_min.clamp(1.0, 90.0) * 60.0) as time::Secs, false);
        let stops = reach
            .stops
            .iter()
            .map(|&(s, secs)| pb::ReachStop {
                quay_id: app.tt.stops[s as usize].gtfs_id.clone(),
                secs,
                via: wire::reach_via(reach.via.get(&s).copied().unwrap_or("")),
            })
            .collect();
        Ok(pb::ReachResponse { stops })
    })
}

pub fn departures(
    app: &App,
    r: pb::DeparturesRequest,
) -> Result<impl FnOnce(&App) -> pb::DeparturesResponse + Send + 'static, Status> {
    use pb::departures_request::At;
    let (station, quay) = match r.at {
        Some(At::Station(s)) => (Some(s), None),
        Some(At::Quay(q)) => (None, Some(q)),
        None => (None, None),
    };
    let (time, limit, top_up) = (at_opt(r.time)?, r.limit.map(|n| n as usize), r.top_up.map(|n| n as usize));
    let (at_st, is_station) = (board_of(app, station.as_deref(), quay.as_deref())?, station.is_some());
    Ok(move |app: &App| board(app, is_station, time, limit, top_up, at_st))
}

pub fn get_trip(app: &App, r: pb::TripRequest) -> Result<pb::Trip, Status> {
    let (t, live) = (at_opt(r.t)?, app.live_view());
    if !r.id.starts_with("st:") {
        return trip_of(app, r.id, &r.date, t, live.as_deref());
    }
    let ride = Ride::read(&r.id).and_then(|r| <[Ride; 1]>::try_from(r).ok());
    let [ride] = ride.ok_or_else(|| Status::invalid_argument("not a ride"))?;
    let (k, ..) = app.known_ride(&ride, None).ok_or_else(|| Status::not_found("the ride does not run"))?;
    let id = app.tt.trip_gtfs_id(k.trip).to_string();
    let trip = trip_of(app, id, &time::fmt_date(k.date), t, live.as_deref())?;
    Ok(pb::Trip { from_seq: Some(k.from.into()), to_seq: Some(k.to.into()), ..trip })
}

/// Refresh known rides from one live snapshot. For missing trips or changed stop
/// sequences, said::news preserves the last observation for just that ride.
pub fn refresh(
    _: &App,
    mut r: pb::RefreshRequest,
) -> Result<impl FnOnce(&App) -> Result<pb::RefreshResponse, Status> + Send + 'static, Status> {
    let t = at_opt(r.t)?;
    if r.journeys.iter().map(|j| j.legs.len().max(1)).sum::<usize>() > MAX_HELD_LEGS {
        return Err(Status::invalid_argument(format!("at most {MAX_HELD_LEGS} legs at once")));
    }
    // (the same trip is found again however its day is written)
    for l in r.journeys.iter_mut().flat_map(|j| &mut j.legs) {
        if let Some(pb::held_leg::Kind::Ride(h)) = &mut l.kind {
            h.service_date = time::parse_date(&h.service_date).map_or_else(String::new, time::fmt_date);
        }
    }
    Ok(move |app: &App| {
        let mut r = r;
        // (all by one state of the live data, at one moment)
        let (live, t) = (app.live_view(), t.or_else(|| Some(Moment::now())));
        let mut trips: Vec<pb::Trip> = Vec::new();
        for l in r.journeys.iter().flat_map(|j| &j.legs) {
            let Some(pb::held_leg::Kind::Ride(h)) = &l.kind else { continue };
            if said::is_over(h) {
                continue;
            }
            let is_it = |t: &pb::Trip| t.trip_id == h.trip_id && t.service_date == h.service_date;
            if !trips.iter().any(is_it) {
                trips.extend(trip_of(app, h.trip_id.clone(), &h.service_date, t, live.as_deref()));
            }
        }
        for j in &mut r.journeys {
            said::fill(j, &trips);
        }
        let said = r.journeys.iter().map(|j| said::held(j, &trips).unwrap_or_default()).collect();
        let news: Vec<(&str, &str)> = r
            .journeys
            .iter()
            .flat_map(|j| j.legs.iter().enumerate().map(move |(i, l)| (j, i, l)))
            .filter_map(|(j, i, l)| match &l.kind {
                Some(pb::held_leg::Kind::Ride(h)) => said::news(j, i, h, &trips).map(|_| h),
                _ => None,
            })
            .map(|h| (h.trip_id.as_str(), h.service_date.as_str()))
            .collect();
        trips.retain(|t| news.contains(&(t.trip_id.as_str(), t.service_date.as_str())));
        Ok(pb::RefreshResponse { trips, said, realtime: live.is_some() })
    })
}

pub fn vehicles(
    _: &App,
    r: pb::VehiclesRequest,
) -> Result<impl FnOnce(&App) -> pb::VehiclesResponse + Send + 'static, Status> {
    let (bbox, t) = (vehicle_box(r.bbox)?, at_opt(r.t)?.unwrap_or_else(Moment::now).unix());
    Ok(move |app: &App| liveapi::vehicles(app, &bbox, t))
}

pub fn due(app: &App, r: pb::DueRequest) -> Result<impl FnOnce(&App) -> pb::DueResponse + Send + 'static, Status> {
    use pb::due_request::At;
    let t = at_opt(r.t)?.unwrap_or_else(Moment::now).unix();
    let stops = match r.at {
        Some(At::Quay(q)) => {
            Some(app.quays_of(&q)).filter(|s| !s.is_empty()).ok_or_else(|| Status::invalid_argument("unknown quay"))?
        }
        Some(At::Station(id)) => app.tt.stations
            [liveapi::station_of(app, &id).ok_or_else(|| Status::invalid_argument("unknown station"))? as usize]
            .stops
            .clone(),
        Some(At::Near(c)) => {
            let here = coord_of(c).ok_or_else(|| Status::invalid_argument("lat/lon out of range"))?;
            let rad = r.radius.filter(|x| x.is_finite()).unwrap_or(150.0).clamp(10.0, 400.0);
            let mut v = Vec::new();
            app.stop_grid.around(here, rad, |s| {
                if app.tt.stops[s as usize].pos.dist_m(&here) <= rad {
                    v.push(s);
                }
            });
            v
        }
        None => return Err(Status::invalid_argument("quay, station or lat+lon is required")),
    };
    let to =
        r.to.as_deref()
            .map(|id| liveapi::station_of(app, id).ok_or_else(|| Status::invalid_argument("unknown station in to")))
            .transpose()?;
    let q = liveapi::DueQuery {
        stops,
        t,
        before: r.before.map_or(120, i64::from).clamp(0, 3600),
        after: r.after.map_or(900, i64::from).clamp(0, 7200),
        limit: r.limit.map_or(30, |n| n as usize).clamp(1, 200),
        to,
    };
    Ok(move |app: &App| liveapi::due(app, &q))
}

pub fn identify(
    app: &App,
    r: pb::IdentifyRequest,
) -> Result<impl FnOnce(&App) -> pb::IdentifyResponse + Send + 'static, Status> {
    let pos = coord_of(r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?)
        .ok_or_else(|| Status::invalid_argument("lat/lon out of range"))?;
    if r.line.len() > 40 || r.headsign.len() > 200 {
        return Err(Status::invalid_argument("line or headsign too long"));
    }
    let stops = r
        .quay
        .as_deref()
        .map(|q| {
            Some(app.quays_of(q)).filter(|s| !s.is_empty()).ok_or_else(|| Status::invalid_argument("unknown quay"))
        })
        .transpose()?;
    let q = identify::IdentifyQuery {
        pos,
        t: at_opt(r.t)?.unwrap_or_else(Moment::now).unix(),
        line: r.line,
        headsign: r.headsign,
        bearing: r.bearing.filter(|b| b.is_finite()).map(|b| b.rem_euclid(360.0)),
        radius: r.radius.filter(|x| x.is_finite()).unwrap_or(120.0).clamp(20.0, 400.0),
        stops,
    };
    Ok(move |app: &App| identify::identify(app, &q))
}

pub fn match_trip(
    app: &App,
    r: pb::MatchRequest,
) -> Result<impl FnOnce(&App) -> pb::MatchResponse + Send + 'static, Status> {
    let (dep, arr) = (at(r.dep)?.unix(), at_opt(r.arr)?.map(Moment::unix));
    let from = liveapi::station_of(app, &r.from).ok_or_else(|| Status::invalid_argument("unknown station"))?;
    let to =
        r.to.as_deref()
            .map(|t| liveapi::station_of(app, t).ok_or_else(|| Status::invalid_argument("unknown station")))
            .transpose()?;
    Ok(move |app: &App| {
        liveapi::match_trip(app, &liveapi::MatchQuery { from, dep, to, arr, line: &r.line, number: &r.number })
    })
}
