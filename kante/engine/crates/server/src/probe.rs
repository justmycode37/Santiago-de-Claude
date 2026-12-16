//! `kante probe`: asks a running engine (gRPC-Web, kante/proto) what the deploy scripts need to know, and prints it
//! as `key=value` lines a shell script can read (deploy/deploy.sh, status.sh, refresh-data.sh).
//!
//! ```text
//! kante probe [--url http://127.0.0.1:8080] --meta          → valid_from=… valid_to=… trips=… doors=… … features=a,b,…
//! kante probe [--url http://127.0.0.1:8080] --search Bern   → results=3
//! ```
//! Exits non-zero when the engine does not answer.

use crate::pb;
use crate::Args;
use anyhow::{bail, Context, Result};
use prost::Message;
use std::time::Duration;

pub fn run(args: &Args) -> Result<()> {
    let url = args.get("url").unwrap_or("http://127.0.0.1:8080").trim_end_matches('/').to_string();
    if args.has("meta") {
        let m: pb::Meta = call(&url, "GetMeta", &pb::MetaRequest {}, 5)?;
        for (k, v) in meta_lines(&m) {
            println!("{k}={v}");
        }
    } else if let Some(q) = args.get("search") {
        let r: pb::SearchResponse = call(&url, "Search", &pb::SearchRequest { q: q.to_string(), ..Default::default() }, 10)?;
        println!("results={}", r.results.len());
    } else {
        bail!("kante probe [--url URL] --meta | --search QUERY");
    }
    Ok(())
}

fn meta_lines(m: &pb::Meta) -> Vec<(&'static str, String)> {
    let c = m.counts.unwrap_or_default();
    let r = m.realtime.clone().unwrap_or_default();
    let one_line = |s: &str| s.replace(['\n', '\r'], " ");
    vec![
        ("valid_from", m.valid_from.clone()),
        ("valid_to", m.valid_to.clone()),
        ("stations", c.stations.to_string()),
        ("trips", c.trips.to_string()),
        ("doors", c.doors.to_string()),
        ("register_doors", c.register_doors.to_string()),
        ("sloped_edges", c.sloped_edges.to_string()),
        ("realtime_enabled", u8::from(r.enabled).to_string()),
        ("realtime_trips", r.trips.unwrap_or(0).to_string()),
        ("realtime_updated_at", r.updated_at.map(|t| t.to_string()).unwrap_or_default()),
        ("realtime_error", one_line(r.error.as_deref().unwrap_or(""))),
        ("commit", m.commit.clone().unwrap_or_default()),
        ("regions", m.regions.iter().map(|r| r.id.as_str()).collect::<Vec<_>>().join(",")),
        // (deploy.sh: a new release must list every one of them, `kante features`)
        ("features", m.features.join(",")),
    ]
}

/// One unary call over gRPC-Web: the request as one frame; the answer is its one data frame, taken only when the
/// trailers that end it say grpc-status 0.
fn call<Q: Message, R: Message + Default>(url: &str, method: &str, req: &Q, timeout_s: u64) -> Result<R> {
    let msg = req.encode_to_vec();
    let mut body = Vec::with_capacity(5 + msg.len());
    body.push(0);
    body.extend_from_slice(&(msg.len() as u32).to_be_bytes());
    body.extend_from_slice(&msg);
    let agent: ureq::Agent = ureq::Agent::config_builder().http_status_as_error(false).timeout_global(Some(Duration::from_secs(timeout_s))).build().into();
    let mut res = agent
        .post(format!("{url}/kante.v1.Engine/{method}"))
        .header("content-type", "application/grpc-web+proto")
        .header("x-grpc-web", "1")
        .send(&body[..])
        .with_context(|| format!("{url}: no answer"))?;
    if !res.status().is_success() {
        bail!("{url}: HTTP {}", res.status());
    }
    // an answer without a message (an error, as a rule) comes as headers only
    let header = |k: &str| res.headers().get(k).and_then(|v| v.to_str().ok()).map(str::to_string);
    let (mut status, mut message) = (header("grpc-status"), header("grpc-message"));
    let bytes = res.body_mut().read_to_vec()?;
    let (answer, trailers) = frames(&bytes)?;
    if let Some(t) = trailers {
        let field = |k: &str| t.lines().find_map(|l| l.trim().strip_prefix(k)).map(|v| v.trim().to_string());
        (status, message) = (field("grpc-status:"), field("grpc-message:"));
    }
    match status.as_deref() {
        Some("0") => R::decode(answer.context("an answer without a message")?).context("an answer that is not the message asked for"),
        Some(s) => bail!("{method}: grpc-status {s}: {}", message.unwrap_or_default()),
        None => bail!("{method}: no grpc-status (the answer was cut short)"),
    }
}

/// A gRPC-Web body's data frame (at most one) and its trailers (as text), if they came.
fn frames(mut rest: &[u8]) -> Result<(Option<&[u8]>, Option<String>)> {
    let (mut data, mut trailers) = (None, None);
    while !rest.is_empty() {
        let head = rest.get(..5).context("a frame cut short")?;
        let len = u32::from_be_bytes([head[1], head[2], head[3], head[4]]) as usize;
        let frame = rest.get(5..5 + len).context("a frame cut short")?;
        if head[0] & 1 != 0 {
            bail!("a compressed frame (none was asked for)");
        }
        if head[0] & 0x80 != 0 {
            trailers = Some(String::from_utf8_lossy(frame).into_owned());
        } else if data.replace(frame).is_some() {
            bail!("more than one answer to a unary call");
        }
        rest = &rest[5 + len..];
    }
    Ok((data, trailers))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(flag: u8, b: &[u8]) -> Vec<u8> {
        let mut f = vec![flag];
        f.extend_from_slice(&(b.len() as u32).to_be_bytes());
        f.extend_from_slice(b);
        f
    }

    #[test]
    fn an_answer_counts_only_with_its_trailers() {
        let ok = [frame(0, b"abc"), frame(0x80, b"grpc-status: 0\r\n")].concat();
        assert_eq!(frames(&ok).unwrap(), (Some(&b"abc"[..]), Some("grpc-status: 0\r\n".to_string())));
        // cut short after the message: no trailers, so no status (`call` refuses it)
        assert_eq!(frames(&frame(0, b"abc")).unwrap(), (Some(&b"abc"[..]), None));
        assert!(frames(&ok[..ok.len() - 2]).is_err());
        assert!(frames(&[frame(1, b"abc"), frame(0x80, b"grpc-status: 0")].concat()).is_err());
        assert!(frames(&[frame(0, b"a"), frame(0, b"b")].concat()).is_err());
    }

    #[test]
    fn meta_is_one_line_per_key() {
        let m = pb::Meta {
            valid_to: "2026-12-12".into(),
            counts: Some(pb::Counts { trips: 5, ..Default::default() }),
            realtime: Some(pb::RealtimeMeta { enabled: true, error: Some("a\nb".into()), ..Default::default() }),
            features: vec!["match".into(), "walks-abroad".into()],
            regions: vec![pb::Region { id: "ch".into(), ..Default::default() }, pb::Region { id: "de".into(), ..Default::default() }],
            ..Default::default()
        };
        let lines = meta_lines(&m);
        let get = |k: &str| lines.iter().find(|l| l.0 == k).map(|l| l.1.clone()).unwrap();
        assert_eq!((get("valid_to"), get("trips"), get("realtime_enabled"), get("realtime_error")), ("2026-12-12".into(), "5".into(), "1".into(), "a b".into()));
        assert_eq!((get("regions"), get("features")), ("ch,de".into(), "match,walks-abroad".into()));
    }
}
