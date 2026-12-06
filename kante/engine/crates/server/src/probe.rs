//! `kante probe`: asks a running engine (gRPC-Web, kante/proto) what the deploy scripts need to know, and prints it
//! as `key=value` lines a shell script can read (deploy/deploy.sh, status.sh, refresh-data.sh).
//!
//! ```text
//! kante probe [--url http://127.0.0.1:8080] --meta          → valid_from=… valid_to=… trips=… doors=… …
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
    ]
}

/// One unary call over gRPC-Web: the request as one frame, the answer's first data frame decoded.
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
    // an error without a message comes as headers only
    if let Some(s) = res.headers().get("grpc-status").and_then(|v| v.to_str().ok()).filter(|s| *s != "0") {
        bail!("{method}: grpc-status {s}");
    }
    let bytes = res.body_mut().read_to_vec()?;
    let mut rest = &bytes[..];
    while rest.len() >= 5 {
        let len = u32::from_be_bytes([rest[1], rest[2], rest[3], rest[4]]) as usize;
        let (flag, frame) = (rest[0], rest.get(5..5 + len).context("a frame cut short")?);
        if flag & 0x80 == 0 {
            return Ok(R::decode(frame)?);
        }
        let trailers = String::from_utf8_lossy(frame);
        if let Some(s) = trailers.lines().find_map(|l| l.trim().strip_prefix("grpc-status:")).map(str::trim).filter(|s| *s != "0") {
            bail!("{method}: grpc-status {s}: {}", trailers.lines().find_map(|l| l.trim().strip_prefix("grpc-message:")).unwrap_or("").trim());
        }
        rest = &rest[5 + len..];
    }
    bail!("{method}: no answer in the response")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn meta_is_one_line_per_key() {
        let m = pb::Meta {
            valid_to: "2026-12-12".into(),
            counts: Some(pb::Counts { trips: 5, ..Default::default() }),
            realtime: Some(pb::RealtimeMeta { enabled: true, error: Some("a\nb".into()), ..Default::default() }),
            ..Default::default()
        };
        let lines = meta_lines(&m);
        let get = |k: &str| lines.iter().find(|l| l.0 == k).map(|l| l.1.clone()).unwrap();
        assert_eq!((get("valid_to"), get("trips"), get("realtime_enabled"), get("realtime_error")), ("2026-12-12".into(), "5".into(), "1".into(), "a b".into()));
    }
}
