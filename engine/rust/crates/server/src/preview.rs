//! Public station-to-station journey cards. No share records or route searches.
use crate::{moment::now_unix, state::App};
use axum::{
    extract::{Path, State},
    http::{header, StatusCode},
    response::{Html, IntoResponse, Response},
    routing::get,
    Router,
};
use kante_answer::plan::restore::line_of;
use kante_core::time::{fmt_date, from_unix, to_unix};
use kante_share::{End, Ride, Trip};
use std::sync::Arc;

pub fn routes(app: Arc<App>) -> Router {
    Router::new().route("/j/{key}", get(page)).with_state(app)
}

fn day(t: i64) -> String {
    fmt_date(from_unix(t).0)
}
fn clock(t: i64) -> String {
    let minute = kante_core::WalkTime::from_unix(t).minute;
    format!("{:02}:{:02}", minute / 60, minute % 60)
}

fn card(app: &App, trip: &Trip) -> Option<(String, String)> {
    let station = |e: &End| {
        let id = app.station_by_id(e.id.as_deref()?.strip_prefix("st:")?)?;
        Some(&app.tt.stations[id as usize].name)
    };
    let title = format!("{} → {}", station(&trip.from)?, station(&trip.to)?);
    let rides = Ride::read(trip.rides.as_deref()?)?;
    if rides.is_empty() {
        let at = i64::from(trip.at);
        return Some((title, format!("{} · {} · On foot", day(at), clock(at))));
    }
    // Use the very same matching as Plan, including moved departures and renamed lines.
    let Some(found) = app.wanted(&rides).rides else {
        return Some((title, format!("{} · Check the current timetable in Santiago", day(rides[0].dep.into()))));
    };
    let (first, last) = (found.first()?, found.last()?);
    let dep = to_unix(first.date, app.tt.dep(first.trip, first.from as usize));
    let arr = to_unix(last.date, app.tt.arr(last.trip, last.to as usize));
    let lines = found.iter().map(|r| line_of(&app.line_badge(r.trip)).to_owned()).collect::<Vec<_>>().join(" → ");
    let next = if day(dep) == day(arr) { String::new() } else { format!("{} ", day(arr)) };
    Some((title, format!("{} · {} – {next}{} · {lines}", day(dep), clock(dep), clock(arr))))
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

fn page_for(app: &App, key: &str) -> Option<String> {
    if !key.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return None;
    }
    let trip = kante_share::read(key, now_unix() as u32)?;
    let (title, description) = card(app, &trip).unwrap_or_else(|| ("Shared journey".into(), "Open in Santiago".into()));
    let (title, description) = (escape(&title), escape(&description));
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
<meta property="og:image" content="https://justmycode37.github.io/Santiago-de-Claude/icons/icon-512.png">
<meta name="twitter:card" content="summary">
<meta name="description" content="{description}">
<meta name="robots" content="noindex,nofollow">
</head><body><h1>{title}</h1><p>{description}</p>
<a href="https://justmycode37.github.io/Santiago-de-Claude/#{key}">Open in Santiago</a>
<script>const a=document.links[0];if(/^#[a-zA-Z0-9]+$/.test(location.hash))a.hash=location.hash;location.replace(a.href)</script>
</body></html>"#
    ))
}

async fn page(State(app): State<Arc<App>>, Path(key): Path<String>) -> Response {
    let slots = app.plan_slots.clone();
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
