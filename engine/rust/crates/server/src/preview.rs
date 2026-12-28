//! Optional unfurl endpoint. No storage, engine state, timetable or lookups.
use axum::{
    extract::Path,
    http::{header, StatusCode},
    response::{Html, IntoResponse},
};
use kante_core::util::time::{fmt_date, from_unix};
use kante_core::WalkTime;
use kante_share::snapshot::open;

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#39;")
}

fn html(token: &str) -> Option<String> {
    let s = open(token)?.schedule;
    let date = |t: u32| fmt_date(from_unix(t.into()).0);
    let day = date(s.dep);
    let clock = |t: u32| {
        let minute = WalkTime::from_unix(t.into()).minute;
        format!("{:02}:{:02}", minute / 60, minute % 60)
    };
    let title = escape(&format!("{} → {}", s.from, s.to));
    let lines = if s.rides.is_empty() {
        "On foot".into()
    } else {
        s.rides.iter().map(|r| r.line.as_str()).collect::<Vec<_>>().join(" → ")
    };
    let next = if date(s.arr) == day { String::new() } else { format!("{} ", date(s.arr)) };
    let description = escape(&format!("{day} · {} – {next}{} · {lines}", clock(s.dep), clock(s.arr)));
    // open accepts only a canonical ASCII token. Never take a redirect target from the sender.
    let url = format!("https://justmycode37.github.io/Santiago-de-Claude/#{token}");
    Some(format!(
        r#"<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title>
<meta property="og:type" content="website">
<meta property="og:title" content="{title}">
<meta property="og:description" content="{description}">
<meta name="description" content="{description}">
<meta name="robots" content="noindex,nofollow">
<meta http-equiv="refresh" content="0;url={url}">
</head><body><h1>{title}</h1><p>{description}</p><a href="{url}">Open in Santiago</a></body></html>"#
    ))
}

pub async fn page(Path(token): Path<String>) -> impl IntoResponse {
    let response = match html(&token) {
        Some(body) => Html(body).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    };
    (
        [
            (header::CACHE_CONTROL, "private, no-store"),
            (header::REFERRER_POLICY, "no-referrer"),
            (header::CONTENT_SECURITY_POLICY, "default-src 'none'; base-uri 'none'; frame-ancestors 'none'"),
        ],
        response,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_share::{
        snapshot::{pack, Schedule, Walk},
        End, Trip,
    };
    #[tokio::test]
    async fn a_preview_without_a_timetable() {
        let point = End { lat: Some(47.), lon: Some(8.), ..End::default() };
        let trip = Trip {
            from: point.clone(),
            to: End { lat: Some(46.), ..point },
            via: vec![],
            rides: Some(String::new()),
            at: 1798757880,
            arrive_by: false,
        };
        let schedule = Schedule {
            from: "A & B".into(),
            to: "\"><script>".into(),
            dep: trip.at,
            arr: trip.at + 600,
            rides: vec![],
            walks: vec![Walk { after: 0, metres: 800, seconds: 600 }],
            via: vec![],
        };
        let token = pack(&trip, &schedule).unwrap();
        let body = html(&token).unwrap();
        assert!(body.contains(r#"property="og:title" content="A &amp; B → &quot;&gt;&lt;script&gt;""#));
        assert!(body.contains("2026-12-31 · 23:58 – 2027-01-01 00:08 · On foot"), "{body}");
        assert!(body.contains(&format!("Santiago-de-Claude/#{token}")));
        let response = page(Path(token)).await.into_response();
        assert_eq!(response.headers()["referrer-policy"], "no-referrer");
        assert_eq!(page(Path("j1.bad".into())).await.into_response().status(), StatusCode::NOT_FOUND);
    }
}
