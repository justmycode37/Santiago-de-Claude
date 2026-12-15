//! The engine's answers to the API's calls (kante/proto), before they are made messages (`wire.rs`): each checks what
//! it is asked, calls into `App`, and answers the engine's own shapes (`model.rs`). `grpc.rs` calls them.

use crate::liveapi;
use crate::model;
use crate::moment::Moment;
use crate::state::App;
use axum::http::StatusCode;
use kante_core::geo::{BBox, LatLon};
use kante_core::time;
use kante_core::*;
use std::sync::Arc;

pub struct ApiError(pub StatusCode, pub String);

fn bad(msg: impl Into<String>) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, msg.into())
}

/// A latitude the grid and the metric approximations can work with.
fn valid_lat(lat: f64) -> bool {
    lat.is_finite() && (-85.0..=85.0).contains(&lat)
}


// ------------------------------------------------------------------ meta

/// The commit the engine was built from, if the build was told (`KANTE_COMMIT=<sha> cargo build`; cargo builds again
/// when it changes); None for a build without it.
const BUILD_COMMIT: Option<&str> = option_env!("KANTE_COMMIT");

/// The folder the running executable is in: the release, for an engine `deploy/` built.
fn release() -> Option<String> {
    static RELEASE: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    RELEASE
        .get_or_init(|| std::env::current_exe().ok()?.parent()?.file_name()?.to_str().map(str::to_string))
        .clone()
}

/// The optional parts this engine has (`Meta.features`): those it always has, and those whose data loaded. An app
/// uses one only when it is listed, and keeps its own source otherwise.
pub fn features(app: &App) -> Vec<&'static str> {
    let mut f = vec!["match", "due", "stream", "extras", "gtfs-rt", "identify", "quay-sloid", "hills"];
    if app.any_feed_has(kante_core::region::feature::FORMATION) {
        f.extend(["formation", "formation-stops"]);
    }
    f.push("departures-top-up");
    if app.any_feed_has(kante_core::region::feature::OCCUPANCY) && app.occupancy.read().loaded() {
        f.push("occupancy");
    }
    // the regions' public and school holidays and where each holds (GetHolidays)
    if app.holidays.is_some() {
        f.push("holidays");
    }
    // a tariff of zones the engine prices (GetFare): its stops' zones loaded
    if app.fares.is_some() {
        f.push("fare");
    }
    // the walking network has the maps of the countries around: walks abroad and across the border have ways
    if app.walks_abroad {
        f.push("walks-abroad");
    }
    // the search index built with the official address register, and with swissNAMES3D (kante-search's official.rs)
    let sources = app.search.as_ref().map(|s| s.sources()).unwrap_or(&[]);
    // a search index with places by kind, and a named place under a pin first (tags.rs); with Liechtenstein's places
    // too, as the geocoders an app asks without them have
    if app.search.as_ref().is_some_and(|s| s.has_tags()) && sources.iter().any(|s| s == "liechtenstein") {
        f.extend(["search-tags", "reverse-poi"]);
    }
    if sources.iter().any(|s| s == "register") {
        f.push("search-register");
    }
    // (with the directory of localities and postcodes too: an app that has both features asks swisstopo no more)
    if sources.iter().any(|s| s == "names") && sources.iter().any(|s| s == "localities") {
        f.push("search-names");
    }
    // every place's photo and logo from Wikidata that it has is in the index (kante-search's pictures.rs)
    if sources.iter().any(|s| s == "pictures") {
        f.push("search-pictures");
    }
    f
}

/// The regions this engine covers (`Meta.regions`): those of `kante_core::region` whose feeds the timetable was made
/// from, in the table's order. `features` are the engine's own ([`features`]). A region lists a feature the table
/// says it can have when what the build made and the live pollers hold has it for that region: one rule for every
/// region.
pub fn regions_of(tt: &Timetable, features: &[&'static str], app: Option<&App>) -> Vec<model::Region> {
    use kante_core::region::{self, feature};
    let loaded = |r: &region::Region| -> Vec<&Feed> { tt.feeds.iter().filter(|f| r.feeds.iter().any(|s| s.id == f.id)).collect() };
    let by_feed = app.map(|a| a.live.read().by_feed.clone());
    region::ALL
        .iter()
        .filter(|r| !loaded(r).is_empty())
        .map(|r| {
            let feeds = loaded(r);
            // the first to the last day one of its feeds covers (each feed's own are in `feeds`)
            let from = feeds.iter().map(|f| f.start_date).min().expect("a loaded feed");
            let to = feeds.iter().map(|f| f.end_date).max().expect("a loaded feed");
            // the tariffs of zones the engine prices here: those whose stops' zones are loaded
            let zones = |id: &str| app.and_then(|a| a.fares.as_ref()).and_then(|f| f.network(id));
            let fare_networks: Vec<&'static str> = r.zone_tariffs().filter(|(n, _)| zones(n.id).is_some()).map(|(n, _)| n.id).collect();
            let occupancy = app.map(|a| a.occupancy.read().clone());
            let has = |name: &str| -> bool {
                let Some(app) = app else { return false };
                let search = app.search.as_ref();
                match name {
                    feature::SEARCH => search.is_some_and(|ix| ix.covers(r.id)),
                    feature::ADDRESSES => search.is_some_and(|ix| ix.has_register(r.id)) || app.door_regions.contains(&r.id),
                    feature::LIVE => by_feed.as_ref().is_some_and(|bf| feeds.iter().any(|f| bf.get(&f.id).is_some_and(|m| m.enabled))),
                    feature::WALK => app.walk.is_some() && app.walk_regions.contains(&r.id),
                    // (the tiles hold every station of the timetable they were made from, which is the one loaded)
                    feature::PLATFORMS => app.platform_tiles,
                    feature::HILLS => app.walk_regions.contains(&r.id) && app.hill_regions.iter().any(|h| h == r.id),
                    // Region eligibility for formation/occupancy/fare is already declared by `r.features`.
                    feature::FORMATION => features.contains(&"formation"),
                    // one of its own occupancy inputs loaded
                    feature::OCCUPANCY => occupancy.as_ref().is_some_and(|o| o.loaded_in(r.id)),
                    // an outside service's fare always (Switzerland's, as the app has always asked it); a
                    // network's while its zones are loaded
                    feature::FARE => !fare_networks.is_empty() || r.fare_networks.iter().any(|n| matches!(n.pricing, region::Pricing::Service { .. })),
                    _ => false,
                }
            };
            let mut attribution: Vec<String> = r.credit_lines().into_iter().map(str::to_string).collect();
            // (not the credit of a feed the table lists and this timetable was made without: Austria's national
            // feeds are there only where the host has the account)
            let credits = |with: bool| -> Vec<&str> { r.feeds.iter().filter(|s| feeds.iter().any(|f| f.id == s.id) == with).map(|s| s.credit).collect() };
            let (with, left_out) = (credits(true), credits(false));
            attribution.retain(|c| !left_out.contains(&c.as_str()) || with.contains(&c.as_str()));
            for f in &feeds {
                if !f.attribution.is_empty() && !attribution.contains(&f.attribution) {
                    attribution.push(f.attribution.clone());
                }
            }
            // a network's fare zones: credited while loaded, with the file's date and the day it was taken (its
            // terms ask for both: SOURCE)
            for (n, t) in r.zone_tariffs() {
                let Some(s) = r.fares.iter().find(|s| s.id == t.stops) else { continue };
                attribution.retain(|c| c != s.credit);
                match zones(n.id) {
                    Some(z) if !z.source.is_empty() => attribution.push(format!("{} ({})", s.credit, z.source)),
                    Some(_) => attribution.push(s.credit.to_string()),
                    None => {}
                }
            }
            // an occupancy input with a credit of its own: credited while loaded, with its SOURCE where it has one
            for s in r.occupancy.iter().filter(|s| !s.credit.is_empty()) {
                attribution.retain(|c| c != s.credit);
                match occupancy.as_ref().and_then(|o| o.input(s)).map(|l| &l.data) {
                    Some(crate::occupancy::Data::Lines(l)) if !l.source.is_empty() => attribution.push(format!("{} ({})", s.credit, l.source)),
                    Some(_) => attribution.push(s.credit.to_string()),
                    None => {}
                }
            }
            model::Region {
                id: r.id,
                name: r.name,
                countries: r.countries.to_vec(),
                bounds: r.bounds,
                valid_from: time::fmt_date(from),
                valid_to: time::fmt_date(to),
                features: r.features.iter().copied().filter(|f| has(f)).collect(),
                attribution,
                fare_networks,
                feeds: feeds
                    .iter()
                    .map(|f| model::FeedInfo {
                        id: f.id.clone(),
                        name: f.name.clone(),
                        version: f.version.clone(),
                        valid_from: time::fmt_date(f.start_date),
                        valid_to: time::fmt_date(f.end_date),
                        // per-feed live status where the region table defines live sources for this feed;
                        // never falls back to another feed's live state; None for feeds without live data.
                        realtime: r.live.iter().any(|l| l.feed == f.id).then(|| {
                            by_feed.as_ref().and_then(|bf| bf.get(&f.id).cloned()).unwrap_or_default()
                        }),
                    })
                    .collect(),
            }
        })
        .collect()
}

pub fn meta_of(app: &App) -> model::MetaResponse {
    let tt = &app.tt;
    let b = &app.walk_bbox;
    let realtime = app.live.read().meta.clone();
    let features = features(app);
    let regions = regions_of(tt, &features, Some(app));
    // whom the engine credits as a whole: its regions' lines, each once
    let mut attribution: Vec<String> = Vec::new();
    for line in regions.iter().flat_map(|r| &r.attribution) {
        if !attribution.contains(line) {
            attribution.push(line.clone());
        }
    }
    model::MetaResponse {
        feed_version: tt.feed_version.clone(),
        valid_from: time::fmt_date(tt.start_date),
        valid_to: time::fmt_date(tt.end_date()),
        walk_bbox: [b.min.lon_deg(), b.min.lat_deg(), b.max.lon_deg(), b.max.lat_deg()],
        realtime,
        features,
        counts: model::Counts {
            stations: tt.stations.len(),
            quays: tt.stops.len(),
            trips: tt.trips.len(),
            walk_edges: app.walk.as_ref().map(|w| w.graph().edges.len()).unwrap_or(0),
            doors: app.doors.as_ref().map(|d| d.doors.doors.len()).unwrap_or(0),
            register_doors: app.doors.as_ref().map(|d| d.register_doors).unwrap_or(0),
            sloped_edges: *app.sloped_edges.get_or_init(|| app.walk.as_ref().map(|w| w.graph().slopes.iter().filter(|s| s.up_dm > 0 || s.down_dm > 0).count()).unwrap_or(0)),
        },
        attribution,
        commit: BUILD_COMMIT,
        release: release(),
        regions,
    }
}

// ------------------------------------------------------------------ search

pub struct SearchParams {
    pub q: String,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub limit: Option<usize>,
    /// Places of these kinds ("amenity:pharmacy"), nearest first (the "search-tags" feature).
    pub tags: Vec<String>,
    /// Only results inside this box.
    pub within: Option<BBox>,
    /// With `tags` and no `within`: how far from the position to look, metres.
    pub radius_m: Option<u32>,
    /// With `tags`: after the `limit` nearest, the nearest with a name until this many have one.
    pub named: Option<u32>,
}

/// A search by kind: at most this many places (`SearchRequest.limit`, else the usual 10), within this far of `near`
/// unless a box is given (default, most), and at most this many kinds.
const TAG_LIMIT: usize = 40;
const TAG_RADIUS_M: u32 = 1_500;
const TAG_RADIUS_MAX_M: u32 = 25_000;
const MAX_TAGS: usize = 24;

pub fn search_of(app: &App, p: SearchParams) -> Result<model::SearchResponse, ApiError> {
    let near = match (p.lat, p.lon) {
        (Some(a), Some(b)) if valid_lat(a) && b.is_finite() && (-180.0..=180.0).contains(&b) => Some(LatLon::from_deg(a, b)),
        _ => None,
    };
    if !p.tags.is_empty() {
        return search_tags(app, &p, near);
    }
    let limit = p.limit.unwrap_or(10).clamp(1, 30);
    let results = match (&app.search, p.within) {
        // a box: the best matches inside it, ranked as if from its middle when no position is given
        (Some(idx), Some(b)) => {
            let from = near.unwrap_or_else(|| middle(&b));
            idx.search_within(&p.q, Some(from), Some(b), limit).iter().filter(|h| b.contains(&h.pos)).map(|h| app.hit_place(h, near)).collect()
        }
        (Some(idx), None) => idx.search(&p.q, near, limit).iter().map(|h| app.hit_place(h, near)).collect(),
        (None, within) => {
            let mut r = fallback_station_search(app, &p.q, near, if within.is_some() { 150 } else { limit });
            if let Some(b) = within {
                r.retain(|pl| b.contains(&LatLon::from_deg(pl.lat, pl.lon)));
                r.truncate(limit);
            }
            r
        }
    };
    Ok(model::SearchResponse { results })
}

fn middle(b: &BBox) -> LatLon {
    LatLon { lat: ((b.min.lat as i64 + b.max.lat as i64) / 2) as i32, lon: ((b.min.lon as i64 + b.max.lon as i64) / 2) as i32 }
}

/// Places of the kinds `p.tags`, nearest to the position (or the box's middle) first.
fn search_tags(app: &App, p: &SearchParams, near: Option<LatLon>) -> Result<model::SearchResponse, ApiError> {
    let Some(idx) = app.search.as_ref().filter(|s| s.has_tags()) else {
        return Err(bad("this engine's search index has no places by kind (no \"search-tags\" in its features)"));
    };
    if p.tags.len() > MAX_TAGS {
        return Err(bad(format!("at most {MAX_TAGS} tags")));
    }
    let tags: Vec<&str> = p.tags.iter().map(|t| t.trim()).collect();
    if let Some(t) = tags.iter().find(|t| t.len() > 80 || t.split_once(':').is_none_or(|(k, v)| k.is_empty() || v.is_empty())) {
        return Err(bad(format!("a tag is key:value (\"amenity:pharmacy\"), not {t:?}")));
    }
    let from = match (near, p.within) {
        (Some(n), _) => n,
        (None, Some(b)) => middle(&b),
        (None, None) => return Err(bad("a search by tags needs near or within")),
    };
    let limit = p.limit.unwrap_or(10).clamp(1, TAG_LIMIT);
    let radius = p.radius_m.unwrap_or(TAG_RADIUS_M).clamp(1, TAG_RADIUS_MAX_M) as f32;
    let named = p.named.unwrap_or(0).min(TAG_LIMIT as u32) as usize;
    let hits = idx.search_tags_named(&tags, &p.q, from, p.within, radius, limit, named);
    Ok(model::SearchResponse { results: hits.iter().map(|h| app.hit_place(h, near)).collect() })
}

/// Station-only search used until the full index has been built.
fn fallback_station_search(app: &App, q: &str, near: Option<LatLon>, limit: usize) -> Vec<model::Place> {
    let q = text::normalize(q);
    if q.is_empty() {
        return vec![];
    }
    let tokens: Vec<&str> = q.split(' ').collect();
    let mut hits: Vec<(f32, u32)> = Vec::new();
    for i in 0..app.tt.stations.len() {
        let name = app.idx.station_norm.get(i).unwrap_or("");
        let all = tokens.iter().all(|t| name.split(' ').any(|w| w.starts_with(t)));
        if !all {
            continue;
        }
        let st = &app.tt.stations[i];
        let mut score = (st.weight as f32 + 1.0).ln();
        if name == q {
            score += 6.0;
        } else if name.starts_with(&q) {
            score += 3.0;
        }
        if let Some(n) = near {
            score += 3.0 / (1.0 + st.pos.dist_m(&n) / 3000.0);
        }
        hits.push((score, i as u32));
    }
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

/// What is at a point: its place (named by what is there), with `dist_m` the metres from the point to that.
pub fn reverse_of(app: &App, lat: f64, lon: f64) -> Result<model::Place, ApiError> {
    if !valid_lat(lat) || !lon.is_finite() || !(-180.0..=180.0).contains(&lon) {
        return Err(bad("pos is not a coordinate"));
    }
    let (end, dist) = app.pinned(lat, lon, None).map_err(bad)?;
    Ok(model::Place { dist_m: dist, ..end.place })
}

// ------------------------------------------------------------------ bounding boxes

/// A box from [west, south, east, north].
pub fn bbox_of(v: &[f64]) -> Result<BBox, ApiError> {
    if v.len() != 4 || v[0] > v[2] || v[1] > v[3] || !v.iter().all(|x| x.is_finite()) || !valid_lat(v[1]) || !valid_lat(v[3]) || v[0] < -180.0 || v[2] > 180.0 {
        return Err(bad("bbox must be west,south,east,north"));
    }
    Ok(BBox::from_deg(v[1], v[0], v[3], v[2]))
}

// ------------------------------------------------------------------ departures / trip

pub struct DepParams {
    pub station: Option<String>,
    pub quay: Option<String>,
    pub time: Option<Moment>,
    pub limit: Option<usize>,
    /// With `station`: each quay with fewer departures than this on the board (not cancelled) gets its own
    /// (`DeparturesResponse::top_ups`).
    pub top_up: Option<usize>,
}

/// A station's or quay's board, off the request threads: a date not asked of lately builds that day's index first.
pub async fn departures_of(app: Arc<App>, p: DepParams) -> Result<model::DeparturesResponse, ApiError> {
    // (a place not known is refused at once, without waiting for a slot)
    let at = board_of(&app, &p)?;
    let a = app.clone();
    liveapi::run_heavy(&app.due_slots, move || board(&a, p, at)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

/// The station a board is of, and the quays on it.
fn board_of(app: &App, p: &DepParams) -> Result<(StationIdx, Vec<StopIdx>), ApiError> {
    let tt = &app.tt;
    Ok(if let Some(q) = &p.quay {
        let stops = app.quays_of(q);
        let first = *stops.first().ok_or_else(|| bad("unknown quay"))?;
        (tt.stops[first as usize].station, stops)
    } else if let Some(id) = &p.station {
        let st = app.station_by_id(id).or_else(|| liveapi::station_of(app, id)).ok_or_else(|| bad("unknown station"))?;
        (st, tt.station_stops(st).to_vec())
    } else {
        return Err(bad("station or quay is required"));
    })
}

fn board(app: &App, p: DepParams, (station, stops): (StationIdx, Vec<StopIdx>)) -> model::DeparturesResponse {
    let tt = &app.tt;
    let at = p.time.unwrap_or_else(Moment::now);
    let (date, secs) = at.service_time();
    let live_arc = app.live_view();
    let live = live_arc.as_deref();
    let limit = p.limit.unwrap_or(40).clamp(1, 200);
    let evs = app.router.departures(&stops, date, secs, limit, live);
    let departures = evs
        .iter()
        .map(|e| {
            let t = &tt.trips[e.trip as usize];
            let pstops = tt.pattern_stops(t.pattern);
            let tl = live.and_then(|l| l.trip(e.date, e.trip));
            let actual = tl.and_then(|l| l.quay.get(e.pos as usize).copied()).filter(|&q| q != NONE && q != e.stop);
            let number = tt.str(t.short_name);
            model::Departure {
                line: app.line_badge(e.trip),
                headsign: tt.str(t.headsign).to_string(),
                number: (!number.is_empty()).then(|| number.to_string()),
                trip_id: tt.trip_gtfs_id(e.trip).to_string(),
                service_date: time::fmt_date(e.date),
                seq: e.pos,
                dep: time::to_unix(date, e.dep),
                live: tl.is_some(),
                delay_s: tl.map(|_| e.live_dep - e.dep),
                cancelled: e.cancelled,
                quay_id: tt.stop_gtfs_id(actual.unwrap_or_else(|| app.call_quay(e.trip, e.date, e.pos as usize))).to_string(),
                planned_label: actual.map(|_| tt.stop_label(e.stop).to_string()),
                towards: pstops.get(e.pos as usize + 1).map(|&n| tt.station_name(tt.stops[n as usize].station).to_string()),
                bearing: pstops.get(e.pos as usize + 1).map(|&n| tt.stops[e.stop as usize].pos.bearing_deg(&tt.stops[n as usize].pos).round()),
                headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(t.headway_s),
                feed: app.api_feed(e.trip),
            }
        })
        .collect::<Vec<_>>();
    let mut departures = departures;
    if let Some(l) = live.filter(|l| !l.extras().is_empty()) {
        // Extra journeys leaving here before the last departure listed (or within two hours).
        let from = time::to_unix(date, secs);
        let until = if departures.len() >= limit { departures.last().map(|d| d.dep + d.delay_s.unwrap_or(0) as i64).unwrap_or(from) } else { from + 7200 };
        departures.extend(liveapi::extra_departures(app, l, &stops, from, until));
        departures.sort_by_key(|d| d.dep + d.delay_s.unwrap_or(0) as i64);
    }
    let quays: Vec<model::Quay> = tt.station_stops(station).iter().map(|&s| app.quay(s)).collect();
    // each quay with few departures on the board: its own, as a request for it alone answers them (the app's board of
    // one platform, src/engine-departures.ts addOwn(), in the same answer)
    let mut top_ups = Vec::new();
    if let (Some(n), Some(_)) = (p.top_up.map(|n| n.clamp(1, 10)), &p.station) {
        let key = |d: &model::Departure| (d.trip_id.clone(), d.service_date.clone(), d.seq);
        let have: std::collections::HashSet<_> = departures.iter().map(key).collect();
        for q in &quays {
            if departures.iter().filter(|d| !d.cancelled && d.quay_id == q.id).count() >= n {
                continue;
            }
            let own = DepParams { station: None, quay: Some(q.id.clone()), time: Some(at), limit: Some(n), top_up: None };
            if let Ok(here) = board_of(app, &own) {
                top_ups.push((q.id.clone(), board(app, own, here).departures.into_iter().filter(|d| !have.contains(&key(d))).collect()));
            }
        }
    }
    let realtime = live.is_some() && app.departures_realtime(&departures, &top_ups, station);
    model::DeparturesResponse { station: app.station_place(station), quays, departures, realtime, top_ups }
}

pub fn trip_of(app: &App, id: String, date: &str, t: Option<Moment>) -> Result<model::TripResponse, ApiError> {
    let tt = &app.tt;
    let now = t.unwrap_or_else(Moment::now).unix();
    let live_arc = app.live_view();
    let date = time::parse_date(date).ok_or_else(|| bad("date must be YYYY-MM-DD"))?;
    if id.starts_with("extra:") {
        let x = live_arc
            .as_deref()
            .and_then(|l| l.extra(&id))
            .filter(|x| x.date == date)
            .ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown or expired extra journey".into()))?;
        return Ok(extra_trip(app, x, now));
    }
    let trip = app.router.find_trip(&id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown trip".into()))?;
    if !tt.trip_active(trip, date) {
        return Err(ApiError(StatusCode::NOT_FOUND, "the trip does not run on that date".into()));
    }
    let tl = live_arc.as_deref().and_then(|l| l.trip(date, trip));
    let run = liveapi::Run::of_trip(app, trip, date, tl);
    let t = &tt.trips[trip as usize];
    let n = tt.pattern_stops(t.pattern).len();
    let calls: Vec<model::StopCall> = (0..n).map(|pos| app.stop_call(trip, date, pos, tl)).collect();
    let number = tt.str(t.short_name);
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, n.saturating_sub(1)).unwrap_or_default();
    Ok(model::TripResponse {
        trip_id: id,
        service_date: time::fmt_date(date),
        line: app.line_badge(trip),
        headsign: tt.str(t.headsign).to_string(),
        number: (!number.is_empty()).then(|| number.to_string()),
        geometry: calls.iter().map(|c| [c.quay.lon, c.quay.lat]).collect(),
        path,
        path_at,
        straight_hops,
        calls,
        live: App::live_state(tl),
        cancelled: tl.map(|l| l.cancelled).unwrap_or(false),
        headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(t.headway_s),
        live_info: liveapi::live_info(&run.facts, &liveapi::Fresh::load(app), now),
        position: liveapi::position(app, &run, now),
        extra: false,
        feed: app.api_feed(trip),
    })
}

/// GetTrip for a journey that is not in the timetable.
fn extra_trip(app: &App, x: &ExtraTrip, now: i64) -> model::TripResponse {
    let run = liveapi::Run::of_extra(x);
    let calls: Vec<model::StopCall> = run
        .calls
        .iter()
        .enumerate()
        .map(|(i, c)| {
            let x = &x.calls[i];
            model::StopCall {
                seq: i as u16,
                quay: app.quay(c.stop),
                arr: c.arr.map(|a| x.aimed_arr.unwrap_or(a)),
                dep: c.dep.map(|d| x.aimed_dep.unwrap_or(d)),
                arr_delay_s: c.arr.zip(x.aimed_arr).map(|(a, s)| (a - s) as i32),
                dep_delay_s: c.dep.zip(x.aimed_dep).map(|(d, s)| (d - s) as i32),
                planned_label: None,
                skipped: c.skipped,
                on_request: false,
                live: true,
                occupancy: None,
            }
        })
        .collect();
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, calls.len().saturating_sub(1)).unwrap_or_default();
    model::TripResponse {
        trip_id: x.id.clone(),
        service_date: time::fmt_date(x.date),
        line: liveapi::extra_badge(x),
        headsign: x.headsign.clone(),
        number: None,
        geometry: calls.iter().map(|c| [c.quay.lon, c.quay.lat]).collect(),
        path,
        path_at,
        straight_hops,
        calls,
        live: if x.observed_pos >= 0 { "observed" } else { "predicted" },
        cancelled: x.cancelled,
        headway_s: None,
        live_info: liveapi::live_info(&run.facts, &liveapi::Fresh::load(app), now),
        position: liveapi::position(app, &run, now),
        extra: true,
        feed: String::new(),
    }
}

// ------------------------------------------------------------------ vehicles

/// A box not too large to list the vehicles in.
pub fn vehicle_box(bbox: BBox) -> Result<BBox, ApiError> {
    if bbox.min.dist_m(&bbox.max) > 120_000.0 {
        return Err(bad("bbox too large"));
    }
    Ok(bbox)
}

pub async fn vehicles_of(app: Arc<App>, bbox: BBox, t: Option<Moment>) -> Result<model::VehiclesResponse, ApiError> {
    let bbox = vehicle_box(bbox)?;
    let t = t.unwrap_or_else(Moment::now).unix();
    let a = app.clone();
    liveapi::run_heavy(&app.heavy, move || liveapi::vehicles(&a, &bbox, t)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

#[derive(Default)]
pub struct DueParams {
    pub quay: Option<String>,
    pub station: Option<String>,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub radius: Option<f32>,
    pub t: Option<Moment>,
    pub before: Option<i64>,
    pub after: Option<i64>,
    pub limit: Option<usize>,
    /// The rider's stop (as `station`): each entry says whether it calls there (`servesTo`).
    pub to: Option<String>,
}

pub async fn due_of(app: Arc<App>, p: DueParams) -> Result<model::DueResponse, ApiError> {
    let tt = &app.tt;
    let stops: Vec<StopIdx> = if let Some(q) = &p.quay {
        let stops = app.quays_of(q);
        if stops.is_empty() {
            return Err(bad("unknown quay"));
        }
        stops
    } else if let Some(id) = &p.station {
        let st = liveapi::station_of(&app, id).ok_or_else(|| bad("unknown station"))?;
        tt.station_stops(st).to_vec()
    } else if let (Some(lat), Some(lon)) = (p.lat, p.lon) {
        if !valid_lat(lat) || !lon.is_finite() || lon.abs() > 180.0 {
            return Err(bad("lat/lon out of range"));
        }
        let here = LatLon::from_deg(lat, lon);
        let r = p.radius.filter(|r| r.is_finite()).unwrap_or(150.0).clamp(10.0, 400.0);
        let mut v = Vec::new();
        app.idx.stops_around(here, r, |s| {
            if tt.stops[s as usize].pos.dist_m(&here) <= r {
                v.push(s);
            }
        });
        v
    } else {
        return Err(bad("quay, station or lat+lon is required"));
    };
    let q = liveapi::DueQuery {
        stops,
        t: p.t.unwrap_or_else(Moment::now).unix(),
        before: p.before.unwrap_or(120).clamp(0, 3600),
        after: p.after.unwrap_or(900).clamp(0, 7200),
        limit: p.limit.unwrap_or(30).clamp(1, 200),
        to: match &p.to {
            Some(id) => Some(liveapi::station_of(&app, id).ok_or_else(|| bad("unknown station in to"))?),
            None => None,
        },
    };
    let a = app.clone();
    liveapi::run_heavy(&app.due_slots, move || liveapi::due(&a, &q)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

pub struct IdentifyParams {
    pub lat: f64,
    pub lon: f64,
    pub t: Option<Moment>,
    pub line: String,
    pub headsign: String,
    pub bearing: Option<f32>,
    pub radius: Option<f32>,
    pub quay: Option<String>,
}

pub async fn identify_of(app: Arc<App>, p: IdentifyParams) -> Result<model::IdentifyResponse, ApiError> {
    if !valid_lat(p.lat) || !p.lon.is_finite() || p.lon.abs() > 180.0 {
        return Err(bad("lat/lon out of range"));
    }
    if p.line.len() > 40 || p.headsign.len() > 200 {
        return Err(bad("line or headsign too long"));
    }
    let stops = match &p.quay {
        Some(q) => {
            let s = app.quays_of(q);
            if s.is_empty() {
                return Err(bad("unknown quay"));
            }
            Some(s)
        }
        None => None,
    };
    let q = crate::identify::IdentifyQuery {
        pos: LatLon::from_deg(p.lat, p.lon),
        t: p.t.unwrap_or_else(Moment::now).unix(),
        line: p.line,
        headsign: p.headsign,
        bearing: p.bearing.filter(|b| b.is_finite()).map(|b| b.rem_euclid(360.0)),
        radius: p.radius.filter(|r| r.is_finite()).unwrap_or(120.0).clamp(20.0, 400.0),
        stops,
    };
    let a = app.clone();
    liveapi::run_heavy(&app.heavy, move || crate::identify::identify(&a, &q)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

pub struct MatchParams {
    pub from: String,
    pub dep: Moment,
    pub to: Option<String>,
    pub arr: Option<Moment>,
    pub line: String,
    pub number: String,
}

/// Off the request threads, as a board: the departures scanned may build a day's index first.
pub async fn match_of(app: Arc<App>, p: MatchParams) -> Result<model::MatchResponse, ApiError> {
    let from = liveapi::station_of(&app, &p.from).ok_or_else(|| bad("unknown station"))?;
    let to = match &p.to {
        Some(t) => Some(liveapi::station_of(&app, t).ok_or_else(|| bad("unknown station"))?),
        None => None,
    };
    let (dep, arr) = (p.dep.unix(), p.arr.map(Moment::unix));
    let a = app.clone();
    liveapi::run_heavy(&app.due_slots, move || liveapi::match_trip(&a, &liveapi::MatchQuery { from, dep, to, arr, line: &p.line, number: &p.number }))
        .await
        .ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

// ------------------------------------------------------------------ planning

/// The trip an on-board plan starts on and its service date: a date written `YYYY-MM-DD` or `YYYYMMDD`, within the
/// range every time a request carries is held to (moment.rs), on which the trip runs.
pub fn onboard_of(app: &App, ob: &model::OnboardRef) -> Result<(TripIdx, time::Date), ApiError> {
    let s = ob.service_date.as_bytes();
    let well_formed = match s.len() {
        8 => s.iter().all(u8::is_ascii_digit),
        10 => s.iter().enumerate().all(|(i, c)| if i == 4 || i == 7 { *c == b'-' } else { c.is_ascii_digit() }),
        _ => false,
    };
    let date = time::parse_date(&ob.service_date).filter(|_| well_formed).ok_or_else(|| bad("serviceDate must be YYYY-MM-DD"))?;
    // (noon UTC of that date: within two hours of the service day's noon)
    Moment::try_from(i64::from(date) * 86_400 + 43_200).map_err(|e| bad(e.to_string()))?;
    let trip = app.router.find_trip(&ob.trip_id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown trip".into()))?;
    if !app.tt.trip_active(trip, date) {
        return Err(ApiError(StatusCode::NOT_FOUND, "the trip does not run on that date".into()));
    }
    Ok((trip, date))
}

pub async fn plan_of(app: Arc<App>, req: model::PlanRequest) -> Result<model::PlanResponse, ApiError> {
    // (checked here too for its status: the plan's own errors are all the client's mistake)
    if let Some(ob) = &req.onboard {
        onboard_of(&app, ob)?;
    }
    let a = app.clone();
    let res = liveapi::run_heavy(&app.plan_slots, move || a.plan(&req)).await.ok_or_else(failed)?;
    res.map_err(bad)
}

pub struct ReachRequest {
    pub from: model::PlaceRef,
    pub options: model::PlanOptions,
}

/// The boarding points within reach: [quay id, seconds, how: station | point | door | line].
pub async fn reach_of(app: Arc<App>, req: ReachRequest) -> Result<Vec<(String, time::Secs, &'static str)>, ApiError> {
    let a = app.clone();
    let res = liveapi::run_heavy(&app.plan_slots, move || -> Result<Vec<(String, time::Secs, &'static str)>, String> {
        let app = a;
        let profile = crate::plan::profile_from(&req.options);
        let ep = app.resolve(&req.from)?;
        let max_s = (req.options.max_walk_min.clamp(1.0, 90.0) * 60.0) as time::Secs;
        let r = app.reach(&ep, &profile, max_s, false);
        // [quay id, seconds, how: station | point | door | line]
        Ok(r.stops.iter().map(|&(s, t)| (app.tt.stop_gtfs_id(s).to_string(), t, r.via.get(&s).copied().unwrap_or(""))).collect())
    })
    .await
    .ok_or_else(failed)?;
    res.map_err(bad)
}

pub async fn walk_of(app: Arc<App>, req: model::WalkRequest) -> Result<model::WalkLeg, ApiError> {
    let a = app.clone();
    let res = liveapi::run_heavy(&app.plan_slots, move || a.walk_direct(&req)).await.ok_or_else(failed)?;
    res.map_err(bad)
}

/// The work of a plan, walk or reach did not finish (it panicked).
fn failed() -> ApiError {
    ApiError(StatusCode::INTERNAL_SERVER_ERROR, "the request failed".into())
}

#[cfg(test)]
mod region_tests {
    use super::*;

    /// A timetable is the regions of its feeds, with what they give: Switzerland's feed alone is one region,
    /// Switzerland and Liechtenstein; a timetable without a feed table covers none (the engine does not serve one).
    #[test]
    fn the_regions_are_those_of_the_feeds() {
        let mut tt = Timetable { start_date: 20_000, n_days: 365, ..Default::default() };
        assert!(regions_of(&tt, &[], None).is_empty());

        let src = &kante_core::region::CH.feeds[0];
        tt.feeds = vec![Feed { id: src.id.into(), name: src.name.into(), version: "v".into(), start_date: 20_010, end_date: 20_300, attribution: src.credit.into(), ..Default::default() }];
        let r = regions_of(&tt, &[], None);
        assert_eq!(r.len(), 1);
        assert_eq!((r[0].valid_from.as_str(), r[0].valid_to.as_str()), (time::fmt_date(20_010).as_str(), time::fmt_date(20_300).as_str()));
        assert_eq!((r[0].id, r[0].countries.as_slice(), r[0].bounds), ("ch", &["ch", "li"][..], [5.7, 45.6, 10.7, 48.0]));
        assert_eq!(r[0].feeds.len(), 1);
        assert_eq!((r[0].feeds[0].id.as_str(), r[0].feeds[0].version.as_str()), ("ch", "v"));
        // the Swiss feed has live feeds in the table: their state is said (here: not enabled)
        assert!(r[0].feeds[0].realtime.as_ref().is_some_and(|m| !m.enabled));
        // the attribution the engine has always given, and the holidays' (their calendars on the map's boundaries)
        assert_eq!(
            r[0].attribution,
            ["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo", kante_core::region::HOLIDAYS_CREDIT]
        );

        // a second feed's region (Germany) is listed after it with its own live feed entry (disabled here);
        // Austria has no live feeds at all (`realtime: None`).
        tt.feeds.push(Feed { id: "delfi".into(), start_date: 20_100, end_date: 20_200, ..Default::default() });
        tt.feeds.push(Feed { id: "mvo-rail".into(), start_date: 20_100, end_date: 20_200, ..Default::default() });
        let r = regions_of(&tt, &["formation"], None);
        assert_eq!(r.iter().map(|r| r.id).collect::<Vec<_>>(), ["ch", "de", "at"]);
        assert!(r[1].features.is_empty() && r[1].feeds[0].realtime.as_ref().is_some_and(|m| !m.enabled));
        assert!(r[2].features.is_empty() && r[2].feeds[0].realtime.is_none());
        // a region's days run from its first feed's first day to its last feed's last, however the feeds overlap
        tt.feeds.push(Feed { id: "mvo-vor".into(), start_date: 20_250, end_date: 20_400, ..Default::default() });
        let r = regions_of(&tt, &[], None);
        assert_eq!((r[2].valid_from.as_str(), r[2].valid_to.as_str()), (time::fmt_date(20_100).as_str(), time::fmt_date(20_400).as_str()));
        tt.feeds.retain(|f| f.id != "mvo-rail");
        let r = regions_of(&tt, &[], None);
        assert_eq!((r[2].valid_from.as_str(), r[2].valid_to.as_str()), (time::fmt_date(20_250).as_str(), time::fmt_date(20_400).as_str()));
    }

    /// A timetable of the feeds of a selection covers exactly those regions, in the table's order, each with the
    /// features the table lets it have and the engine holds, and none of another.
    #[test]
    fn a_selection_is_its_regions() {
        use kante_core::region;
        for list in ["ch", "de", "at", "de,at", "at,de", "ch,de,at", "at,de,ch"] {
            let regions = region::parse(list).unwrap();
            let mut tt = Timetable { start_date: 20_000, n_days: 30, ..Default::default() };
            tt.feeds = regions.iter().map(|r| Feed { id: r.feeds[0].id.into(), start_date: 20_000, end_date: 20_029, ..Default::default() }).collect();
            let mut app = App::bare(tt);
            app.platform_tiles = true;
            let features = features(&app);
            let got = regions_of(&app.tt, &features, Some(&app));
            assert_eq!(got.iter().map(|r| r.id).collect::<Vec<_>>(), regions.iter().map(|r| r.id).collect::<Vec<_>>(), "{list}");
            for (g, r) in got.iter().zip(&regions) {
                assert!(g.features.iter().all(|f| r.features.contains(f)), "{list}: {}: {:?}", r.id, g.features);
                assert!(g.features.contains(&"platforms"), "{list}: {}", r.id);
            }
            // the coach order is the engine's where a region of it has one, and only then
            assert_eq!(features.contains(&"formation"), regions.iter().any(|r| r.features.contains(&region::feature::FORMATION)), "{list}");
        }
    }

    /// The engine credits its regions as a whole: their lines, each once, and none of a region it was not built for.
    #[test]
    fn the_engine_credits_its_regions() {
        let feed = |id: &str| {
            let (_, src) = kante_core::region::of_feed(id).unwrap();
            Feed { id: id.into(), attribution: src.credit.into(), start_date: 20_000, end_date: 20_029, ..Default::default() }
        };
        let credits = |ids: &[&str]| {
            let mut tt = Timetable { start_date: 20_000, n_days: 30, ..Default::default() };
            tt.feeds = ids.iter().map(|id| feed(id)).collect();
            meta_of(&App::bare(tt)).attribution
        };
        assert_eq!(credits(&["ch"]), kante_core::region::CH.credit_lines());
        let de_at = credits(&["delfi", "mvo-rail"]);
        assert!(!de_at.iter().any(|c| c.contains("swiss")), "{de_at:?}");
        assert!(de_at.iter().any(|c| c.contains("DELFI")) && de_at.iter().any(|c| c.contains("Mobilitätsverbünde")));
        let all = credits(&["ch", "delfi", "mvo-rail"]);
        assert_eq!(all[..4], kante_core::region::CH.credit_lines()[..]);
        let once = |line: &str| all.iter().filter(|c| c.contains(line)).count() == 1;
        assert!(de_at.iter().all(|c| all.contains(c)) && once("Walking network: © OpenStreetMap") && once(kante_core::region::HOLIDAYS_CREDIT));
    }

    #[test]
    fn region_meta_and_departures_report_live_per_feed() {
        let mut tt = Timetable { start_date: 20_000, n_days: 30, ..Default::default() };
        tt.feeds = vec![
            Feed { id: "ch".into(), name: "CH".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
            Feed { id: "delfi".into(), name: "DE".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
            Feed { id: "mvo-rail".into(), name: "AT".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
        ];
        let mut ms = kante_core::flat::Strs::new();
        ms.push("");
        let mut push = |s: &str| -> u32 {
            let idx = ms.len() as u32;
            ms.push(s);
            idx
        };
        let mut stations = Vec::new();
        let mut stops = Vec::new();
        let mut st_off = Vec::new();
        let mut st_stops = Vec::new();
        for (i, (gid, name)) in [("Parentch:1:sloid:7000", "Bern"), ("de:11000:900003201", "Berlin Hbf"), ("at:49:1349", "Wien Hbf")].into_iter().enumerate() {
            let i = i as u32;
            st_off.push(st_stops.len() as u32);
            st_stops.push(i);
            stations.push(Station {
                gtfs_id: push(gid),
                name: push(name),
                pos: LatLon::from_deg(47.0, 8.0),
                didok: 0,
                weight: 0,
                modes: Mode::Rail.bit(),
                pad: 0,
            });
            stops.push(Stop {
                gtfs_id: push(&format!("{gid}:1")),
                sloid: 0,
                station: i,
                pos: LatLon::from_deg(47.0, 8.0),
                label: 0,
                sectors: 0,
                compass: -1,
                modes: Mode::Rail.bit(),
                precision: Precision::Edge,
                access: QuayAccess::Unknown,
                pad: [0; 2],
            });
        }
        st_off.push(st_stops.len() as u32);
        tt.meta_strings = ms;
        tt.stations = stations.into();
        tt.stops = stops.into();
        tt.station_stops_off = st_off.into();
        tt.station_stops = st_stops.into();
        tt.station_feed = vec![0, 1, 2].into();
        tt.stop_feed = vec![0, 1, 2].into();

        let app = App::bare(tt);
        let ch_rt = model::RealtimeMeta { enabled: true, source: Some("siri-et".into()), updated_at: Some(1_700_000_000), ..Default::default() };
        let de_rt_pending = model::RealtimeMeta { enabled: true, source: None, updated_at: None, ..Default::default() };
        let de_rt_live = model::RealtimeMeta { enabled: true, source: Some("gtfs-rt".into()), updated_at: Some(1_700_000_050), ..Default::default() };
        {
            let mut live = app.live.write();
            live.meta = ch_rt.clone();
            live.by_feed.insert("ch".into(), ch_rt.clone());
            live.by_feed.insert("delfi".into(), de_rt_pending);
        }
        let meta = meta_of(&app);
        let ch = meta.regions.iter().find(|r| r.id == "ch").unwrap();
        let de = meta.regions.iter().find(|r| r.id == "de").unwrap();
        let at = meta.regions.iter().find(|r| r.id == "at").unwrap();
        assert!(ch.features.contains(&"live"));
        assert!(de.features.contains(&"live"));
        assert!(!at.features.contains(&"live"));
        assert_eq!(ch.feeds[0].realtime.as_ref().and_then(|m| m.updated_at), Some(1_700_000_000));
        assert_eq!(de.feeds[0].realtime.as_ref().and_then(|m| m.updated_at), None);
        assert!(at.feeds[0].realtime.is_none());

        // Departures.realtime follows per-feed live state of the board's departures (or station owner feed when empty).
        assert!(app.departures_realtime(&[], &[], 0), "CH has live data");
        assert!(!app.departures_realtime(&[], &[], 1), "DE has no snapshot yet");
        assert!(!app.departures_realtime(&[], &[], 2), "AT has no live feed");

        app.live.write().by_feed.insert("delfi".into(), de_rt_live);
        assert!(app.departures_realtime(&[], &[], 1), "DE live once its snapshot arrives");
        assert!(!app.departures_realtime(&[], &[], 2), "AT still false");

        // Formation is Swiss-only; occupancy only where a region's own input is loaded (none here for DE or AT).
        assert!(ch.features.contains(&"formation"));
        assert!(!de.features.contains(&"formation") && !de.features.contains(&"occupancy"));
        assert!(!at.features.contains(&"formation") && !at.features.contains(&"occupancy"));

        // An engine without the Swiss feed does not advertise formation, nor occupancy without MVV's file.
        let mut de_only = Timetable { start_date: 20_000, n_days: 30, ..Default::default() };
        de_only.feeds = vec![Feed { id: "delfi".into(), name: "DE".into(), start_date: 20_000, end_date: 20_029, ..Default::default() }];
        let de_app = App::bare(de_only);
        let de_meta = meta_of(&de_app);
        assert!(!de_meta.features.contains(&"formation") && !de_meta.features.contains(&"formation-stops") && !de_meta.features.contains(&"occupancy"));
        assert_eq!(de_meta.regions.len(), 1);
        assert_eq!(de_meta.regions[0].id, "de");
        assert!(!de_meta.regions[0].features.contains(&"formation") && !de_meta.regions[0].features.contains(&"occupancy"));
    }

    /// Every region's features and feed live state come from what the build and pollers actually hold for that
    /// region/feed — no "first region" fallback: DE and AT report `walk` and `platforms` when built, `hills` follows
    /// `terrain.json` per region, and German `delfi-rt` never leaks into `ch.feeds[0].realtime`.
    #[test]
    fn meta_features_and_live_are_per_region_without_first_region_fallback() {
        let mut tt = Timetable { start_date: 20_000, n_days: 30, ..Default::default() };
        tt.feeds = vec![
            Feed { id: "ch".into(), name: "CH".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
            Feed { id: "delfi".into(), name: "DE".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
            Feed { id: "mvo-rail".into(), name: "AT".into(), start_date: 20_000, end_date: 20_029, ..Default::default() },
        ];
        let mut app = App::bare(tt);
        // Minimal walk graph with a slope entry so `walk` and `slopes` are loaded.
        let mut g = WalkGraph::default();
        g.adj_off = vec![0u32].into();
        g.slopes = vec![EdgeSlope::default()].into();
        app.walk = Some(kante_walk::WalkRouter::new(Arc::new(g)));
        app.walk_regions = vec!["ch", "de", "at"];
        app.platform_tiles = true;
        // the elevation step's report, as the engine reads it with the slopes: Germany and Austria timed flat
        app.hill_regions = vec!["ch".into()];

        // Only Germany's `delfi-rt` is enabled (no Swiss OTD key); engine-wide `live.meta` carries delfi's trips.
        let delfi_rt = model::RealtimeMeta {
            enabled: true,
            source: Some("gtfs-rt".into()),
            updated_at: Some(1_797_277_461),
            trips: Some(123_163),
            extras: Some(0),
            error: None,
            feeds: vec![],
        };
        {
            let mut live = app.live.write();
            live.meta = delfi_rt.clone();
            live.by_feed.insert("delfi".into(), delfi_rt);
        }

        let meta = meta_of(&app);
        let ch = meta.regions.iter().find(|r| r.id == "ch").unwrap();
        let de = meta.regions.iter().find(|r| r.id == "de").unwrap();
        let at = meta.regions.iter().find(|r| r.id == "at").unwrap();

        // 1. All three regions report `walk` and `platforms` from the built caches; `hills` follows terrain.json.
        assert!(ch.features.contains(&"walk") && ch.features.contains(&"platforms") && ch.features.contains(&"hills"));
        assert!(de.features.contains(&"walk") && de.features.contains(&"platforms") && de.features.contains(&"live") && !de.features.contains(&"hills"));
        assert!(at.features.contains(&"walk") && at.features.contains(&"platforms") && !at.features.contains(&"live") && !at.features.contains(&"hills"));
        // 2. German live data must NOT leak into Switzerland's feed realtime or region features.
        assert!(!ch.features.contains(&"live"));
        let ch_feed_rt = ch.feeds[0].realtime.as_ref().expect("ch has live sources in region table");
        assert!(!ch_feed_rt.enabled && ch_feed_rt.trips.is_none() && ch_feed_rt.updated_at.is_none(), "ch.feeds[0].realtime leaked: enabled={} trips={:?}", ch_feed_rt.enabled, ch_feed_rt.trips);
        assert_eq!(de.feeds[0].realtime.as_ref().and_then(|m| m.trips), Some(123_163));
        assert!(at.feeds[0].realtime.is_none());

        // 3. Removing a region from `walk_regions` or dropping platform tiles removes the feature symmetrically (including CH).
        app.walk_regions = vec!["ch", "at"];
        app.platform_tiles = false;
        let meta2 = meta_of(&app);
        let ch2 = meta2.regions.iter().find(|r| r.id == "ch").unwrap();
        let de2 = meta2.regions.iter().find(|r| r.id == "de").unwrap();
        let at2 = meta2.regions.iter().find(|r| r.id == "at").unwrap();
        assert!(!de2.features.contains(&"walk") && ch2.features.contains(&"walk") && at2.features.contains(&"walk"));
        assert!(!ch2.features.contains(&"platforms") && !de2.features.contains(&"platforms") && !at2.features.contains(&"platforms"));

    }
}
