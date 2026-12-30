//! Public station-to-station journey cards. No share records or route searches.
use crate::{
    card::{self, escape, Card, Stop},
    moment::now_unix,
    pb,
    state::App,
};
use axum::{
    extract::{Path, State},
    http::{header, StatusCode},
    response::{Html, IntoResponse, Response},
    routing::get,
    Router,
};
use kante_answer::plan::restore::{line_of, Known};
use kante_core::time::{fmt_date, from_unix, to_unix, weekday};
use kante_share::{End, Ride, Trip};
use std::sync::{Arc, LazyLock};

/// Where the apps and the message apps find this server (shared/server.json).
static SERVER: LazyLock<String> = LazyLock::new(|| {
    let said: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/server.json")).expect("shared/server.json");
    said["engine"].as_str().expect("the engine's address").to_owned()
});

pub fn routes(app: Arc<App>) -> Router {
    Router::new().route("/j/{key}", get(page)).with_state(app)
}

/// "Tue 29 Dec"
fn day(t: i64) -> String {
    const DAYS: [&str; 7] = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let date = from_unix(t).0;
    let said = fmt_date(date);
    let part = |at: std::ops::Range<usize>| said.get(at).and_then(|s| s.parse::<usize>().ok()).unwrap_or(1);
    format!("{} {} {}", DAYS[weekday(date) as usize % 7], part(8..10), MONTHS[(part(5..7) + 11) % 12])
}
fn clock(t: i64) -> String {
    let minute = kante_core::WalkTime::from_unix(t).minute;
    format!("{:02}:{:02}", minute / 60, minute % 60)
}

/// What is said of a trip: the title and the line below it, and the picture where its rides are known.
struct Said {
    title: String,
    description: String,
    card: Option<Card>,
}

fn said(app: &App, trip: &Trip) -> Option<Said> {
    let station = |e: &End| {
        let id = app.station_by_id(e.id.as_deref()?.strip_prefix("st:")?)?;
        Some(&app.tt.stations[id as usize].name)
    };
    let title = format!("{} → {}", station(&trip.from)?, station(&trip.to)?);
    let rides = Ride::read(trip.rides.as_deref()?)?;
    if rides.is_empty() {
        let at = i64::from(trip.at);
        return Some(Said { title, description: format!("{} · {} · On foot", day(at), clock(at)), card: None });
    }
    // Use the very same matching as Plan, including moved departures and renamed lines.
    let Some(found) = app.wanted(&rides).rides else {
        let description = format!("{} · Check the current timetable in Santiago", day(rides[0].dep.into()));
        return Some(Said { title, description, card: None });
    };
    let last = found.last()?;
    // Where one stays seated it is one ride.
    let on = |i: usize| i > 0 && app.goes_on(&found[i - 1], &found[i]);
    let found: Vec<&Known> = found.iter().enumerate().filter(|&(i, _)| !on(i)).map(|(_, k)| k).collect();
    let first = found.first()?;
    let dep = to_unix(first.date, app.tt.dep(first.trip, first.from as usize));
    let arr = to_unix(last.date, app.tt.arr(last.trip, last.to as usize));
    let name = |k: &Known, at: u16| {
        app.tt.stations[app.stop_station(app.trip_stops(k.trip)[at as usize]) as usize].name.clone()
    };
    let mut stops: Vec<Stop> = found
        .iter()
        .map(|k| Stop { time: clock(to_unix(k.date, app.tt.dep(k.trip, k.from as usize))), name: name(k, k.from) })
        .collect();
    stops.push(Stop { time: clock(arr), name: name(last, last.to) });
    let lines: Vec<card::Ride> = found.iter().map(|k| ride(app, k)).collect();
    let next = if day(dep) == day(arr) { String::new() } else { format!("{} ", day(arr)) };
    let labels = lines.iter().map(|r| &*r.label).collect::<Vec<_>>().join(" → ");
    let description = format!("{} · {} – {next}{} · {labels}", day(dep), clock(dep), clock(arr));
    Some(Said { title, description, card: Some(Card { day: day(dep), stops, rides: lines }) })
}

/// A ride's line as the apps write and colour it (`lineLabel` of apps/web/src/app/journey-steps.ts).
fn ride(app: &App, k: &Known) -> card::Ride {
    use pb::Mode as M;
    let line = app.line_badge(k.trip);
    let name = line_of(&line).trim();
    let category = line.category.to_uppercase();
    let number =
        name.get(..category.len()).filter(|c| c.eq_ignore_ascii_case(&category)).map_or(name, |c| &name[c.len()..]);
    let number = number.trim();
    let shown = match number.trim_start_matches('0') {
        n if n.starts_with(|c: char| c.is_ascii_digit()) => n,
        _ => number,
    };
    let label = match &*category {
        _ if shown.is_empty() => category.clone(),
        "" | "B" | "T" | "BUS" | "TRAM" => shown.to_owned(),
        "S" | "SN" => format!("{category}{shown}"),
        _ => format!("{category} {shown}"),
    };
    let tram = matches!(line.mode(), M::Tram | M::Metro);
    let to = app.tt.str(app.tt.trips[k.trip as usize].headsign);
    let color = card::color_of(&line.operator, &category, number, tram, to);
    card::Ride { label, color }
}

fn page_for(app: &App, key: &str) -> Option<String> {
    if !key.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return None;
    }
    let trip = kante_share::read(key, now_unix() as u32)?;
    let said = said(app, &trip);
    let (title, description) =
        said.as_ref().map_or(("Shared journey", "Open in Santiago"), |s| (&*s.title, &*s.description));
    let (title, description) = (escape(title), escape(description));
    let picture = if said.is_some_and(|s| s.card.is_some()) {
        let (w, h, own) = (card::W, card::H, &*SERVER);
        format!(
            r#"<meta property="og:image" content="{own}/j/{key}.png">
<meta property="og:image:type" content="image/png">
<meta property="og:image:width" content="{w}">
<meta property="og:image:height" content="{h}">
<meta property="og:image:alt" content="{title}, {description}">
<meta name="twitter:card" content="summary_large_image">"#
        )
    } else {
        r#"<meta property="og:image" content="https://justmycode37.github.io/Santiago-de-Claude/icons/icon-512.png">
<meta name="twitter:card" content="summary">"#
            .into()
    };
    // Only the browser sees the complete key when a journey includes points. The destination
    // is fixed. The script below is the only one allowed by the page's content security policy.
    Some(format!(
        r#"<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title>
<meta property="og:type" content="website">
<meta property="og:site_name" content="Santiago">
<meta property="og:title" content="{title}">
<meta property="og:description" content="{description}">
{picture}
<meta name="description" content="{description}">
<meta name="robots" content="noindex,nofollow">
</head><body><h1>{title}</h1><p>{description}</p>
<a href="https://justmycode37.github.io/Santiago-de-Claude/#{key}">Open in Santiago</a>
<script>const a=document.links[0];if(/^#[a-zA-Z0-9]+$/.test(location.hash))a.hash=location.hash;location.replace(a.href)</script>
</body></html>"#
    ))
}

/// None: no picture, as the link is none or its rides are not in the timetable.
fn picture_for(app: &App, key: &str) -> Option<Vec<u8>> {
    let trip = kante_share::read(key, now_unix() as u32)?;
    card::png(&said(app, &trip)?.card?)
}

async fn page(State(app): State<Arc<App>>, Path(key): Path<String>) -> Response {
    let slots = app.preview_slots.clone();
    if let Some(key) = key.strip_suffix(".png").map(str::to_owned) {
        return match crate::liveapi::run_heavy(&slots, move || picture_for(&app, &key)).await {
            Some(Some(png)) => {
                ([(header::CONTENT_TYPE, "image/png"), (header::CACHE_CONTROL, "public, max-age=3600")], png)
                    .into_response()
            }
            Some(None) => StatusCode::NOT_FOUND.into_response(),
            None => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
        };
    }
    match crate::liveapi::run_heavy(&slots, move || page_for(&app, &key)).await {
        Some(Some(body)) => (
            [
                (header::CACHE_CONTROL, "private, no-store"),
                (header::REFERRER_POLICY, "no-referrer"),
                (header::CONTENT_SECURITY_POLICY, "default-src 'none'; script-src 'sha256-A4+RsYAIbCMI1mFGWjQGuZKI3wWdi03CWvuzuJJvQIM='; base-uri 'none'; frame-ancestors 'none'"),
            ],
            Html(body),
        )
            .into_response(),
        Some(None) => StatusCode::NOT_FOUND.into_response(),
        None => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
    }
}
