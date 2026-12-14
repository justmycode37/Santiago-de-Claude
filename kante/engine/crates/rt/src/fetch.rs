//! Polling the live sources.
//!
//! Each source of the region table (`kante_core::region::LiveSource`) is a plain `GET` of its address, with
//! `Authorization: Bearer <key>` where it needs a key (the host's: opentransportdata.swiss gives one per subscribed
//! API in its API manager). How often it may be asked is the source's too (`LiveSource::poll`): [`Poller`] keeps to
//! it and backs off on errors; it is a small state machine with an injected clock so that the server can drive it
//! from a background thread ([`Poller::run`]) and tests can drive it without sleeping.

use crate::model::FeedKind;
use std::collections::VecDeque;
use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

pub const USER_AGENT: &str = "kante-prototype/0.1";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FetchError {
    /// No key configured; no request was sent.
    MissingKey,
    /// The key contains characters that cannot go into a header; no request was sent.
    InvalidKey,
    /// HTTP 401: the key is missing, mistyped or expired.
    Unauthorized,
    /// HTTP 403: the key is valid but not subscribed to this API.
    Forbidden,
    /// HTTP 429: quota exceeded. `retry_after` is the server's `Retry-After`, if sent.
    RateLimited { retry_after: Option<Duration> },
    /// Any other non-2xx status.
    Status(u16),
    /// DNS, TLS, connection, timeout or body errors.
    Transport(String),
}

impl fmt::Display for FetchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FetchError::MissingKey => write!(f, "no API key configured for this source; its real-time data is off"),
            FetchError::InvalidKey => write!(f, "the API key contains characters that are not allowed in an HTTP header"),
            FetchError::Unauthorized => {
                write!(f, "HTTP 401 Unauthorized: the API key was rejected (missing, mistyped or expired)")
            }
            FetchError::Forbidden => write!(
                f,
                "HTTP 403 Forbidden: the API key is not subscribed to this API (each API needs its own subscription in the API manager)"
            ),
            FetchError::RateLimited { retry_after: Some(d) } => {
                write!(f, "HTTP 429 Too Many Requests: quota exceeded, retry after {} s", d.as_secs())
            }
            FetchError::RateLimited { retry_after: None } => write!(f, "HTTP 429 Too Many Requests: quota exceeded"),
            FetchError::Status(code) => write!(f, "unexpected HTTP status {code}"),
            FetchError::Transport(e) => write!(f, "transport error: {e}"),
        }
    }
}

impl std::error::Error for FetchError {}

impl FetchError {
    /// The key itself is the problem; retrying soon cannot help.
    pub fn is_auth(&self) -> bool {
        matches!(self, FetchError::MissingKey | FetchError::InvalidKey | FetchError::Unauthorized | FetchError::Forbidden)
    }
}

/// HTTP client for the live sources. Cheap to clone (shares the connection pool).
#[derive(Clone)]
pub struct Fetcher {
    agent: ureq::Agent,
    max_body: u64,
}

impl Default for Fetcher {
    fn default() -> Self {
        Self::new()
    }
}

impl Fetcher {
    pub fn new() -> Self {
        let config = ureq::Agent::config_builder()
            .user_agent(USER_AGENT)
            // We map statuses ourselves to keep `Retry-After`.
            .http_status_as_error(false)
            .max_redirects(5)
            // The platform asks clients to follow redirects; keep the bearer
            // token only when the redirect stays on the same host.
            .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
            .timeout_connect(Some(Duration::from_secs(15)))
            .timeout_global(Some(Duration::from_secs(180)))
            .build();
        Fetcher { agent: ureq::Agent::new_with_config(config), max_body: 1 << 30 }
    }

    /// Download one document of a source completely (already un-gzipped): `url`, with its key where it has one.
    pub fn fetch(&self, url: &str, kind: FeedKind, api_key: Option<&str>) -> Result<Vec<u8>, FetchError> {
        let accept = match kind {
            FeedKind::SiriEt => "application/xml",
            FeedKind::GtfsRt => "application/octet-stream",
        };
        let mut req = self.agent.get(url).header("Accept", accept);
        if let Some(raw_key) = api_key {
            let key = raw_key.trim();
            if key.is_empty() {
                return Err(FetchError::MissingKey);
            }
            if !key.bytes().all(|b| (0x21..0x7f).contains(&b)) {
                return Err(FetchError::InvalidKey);
            }
            req = req.header("Authorization", format!("Bearer {key}"));
        }
        // `Accept-Encoding: gzip` is added by ureq, which also unpacks the body.
        let resp = req.call().map_err(|e| FetchError::Transport(e.to_string()))?;
        let body = match resp.status().as_u16() {
            200..=299 => resp.into_body(),
            401 => return Err(FetchError::Unauthorized),
            403 => return Err(FetchError::Forbidden),
            429 => {
                let retry_after = resp
                    .headers()
                    .get("retry-after")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.trim().parse::<u64>().ok())
                    .map(Duration::from_secs);
                return Err(FetchError::RateLimited { retry_after });
            }
            code => return Err(FetchError::Status(code)),
        };
        body.into_with_config().limit(self.max_body).read_to_vec().map_err(|e| FetchError::Transport(e.to_string()))
    }
}

/// How often a feed may be polled.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PollPolicy {
    /// Time between the starts of two successful polls.
    pub interval: Duration,
    /// Hard floor between any two requests (the per-minute limit).
    pub min_interval: Duration,
    /// Requests allowed in any 24 h window.
    pub max_per_day: u32,
    /// Ceiling for the error backoff, also used when the key is rejected.
    pub max_backoff: Duration,
    /// Ceiling for the backoff after a passing error (network, server, a broken
    /// document): the feed is back soon, and a long wait would leave the data
    /// stale long after it is.
    pub max_transient_backoff: Duration,
}

impl PollPolicy {
    /// What a source's publisher allows ([`kante_core::region::LiveSource::poll`]); after errors it waits up to
    /// 15 minutes (a rejected key), or 2 after a passing error.
    pub fn of(limits: &kante_core::region::PollLimits) -> Self {
        PollPolicy {
            interval: Duration::from_secs(limits.interval_s as u64),
            min_interval: Duration::from_secs(limits.min_interval_s as u64),
            max_per_day: limits.per_day,
            max_backoff: Duration::from_secs(900),
            max_transient_backoff: Duration::from_secs(120),
        }
    }
}

const DAY: Duration = Duration::from_secs(86_400);

/// Rate limiter and backoff for one feed.
///
/// ```no_run
/// # use kante_rt::{FeedKind, Fetcher, PollPolicy, Poller};
/// # let stop = std::sync::atomic::AtomicBool::new(false);
/// let source = &kante_core::region::CH.live[0];
/// let mut poller = Poller::new(FeedKind::SiriEt, PollPolicy::of(&source.poll));
/// poller.run(&Fetcher::new(), source.url, Some("key"), &stop, |bytes| { /* parse, match, swap snapshot */ }, |err| eprintln!("{err}"));
/// ```
#[derive(Debug)]
pub struct Poller {
    kind: FeedKind,
    policy: PollPolicy,
    /// Start times of the requests of the last 24 h.
    sent: VecDeque<Instant>,
    /// Earliest time for the next request as decided by the last outcome.
    next_at: Option<Instant>,
    failures: u32,
    last_error: Option<FetchError>,
}

impl Poller {
    pub fn new(kind: FeedKind, mut policy: PollPolicy) -> Self {
        policy.interval = policy.interval.max(policy.min_interval);
        policy.max_backoff = policy.max_backoff.max(policy.interval);
        Poller { kind, policy, sent: VecDeque::new(), next_at: None, failures: 0, last_error: None }
    }

    pub fn kind(&self) -> FeedKind {
        self.kind
    }
    pub fn policy(&self) -> &PollPolicy {
        &self.policy
    }
    /// Consecutive failed polls.
    pub fn failures(&self) -> u32 {
        self.failures
    }
    pub fn last_error(&self) -> Option<&FetchError> {
        self.last_error.as_ref()
    }
    /// The last poll failed because of the key (401/403/missing).
    pub fn auth_failed(&self) -> bool {
        self.last_error.as_ref().is_some_and(FetchError::is_auth)
    }

    /// How long to wait at `now` before the next request may be sent.
    pub fn wait(&self, now: Instant) -> Duration {
        let mut at = self.next_at.unwrap_or(now);
        if let Some(&last) = self.sent.back() {
            at = at.max(last + self.policy.min_interval);
        }
        // Daily budget: with `max_per_day` requests inside the last 24 h, the
        // next one has to wait until the oldest of them leaves the window.
        let in_window = self.sent.iter().filter(|&&t| now.saturating_duration_since(t) < DAY).count();
        if in_window >= self.policy.max_per_day as usize && self.policy.max_per_day > 0 {
            let oldest = self.sent[self.sent.len() - self.policy.max_per_day as usize];
            at = at.max(oldest + DAY);
        }
        at.saturating_duration_since(now)
    }

    /// Record that a request is being sent at `now`.
    pub fn on_request(&mut self, now: Instant) {
        while self.sent.front().is_some_and(|&t| now.saturating_duration_since(t) >= DAY) {
            self.sent.pop_front();
        }
        self.sent.push_back(now);
    }

    /// Record the outcome of the request started at `started` and schedule the next one.
    pub fn on_result(&mut self, started: Instant, now: Instant, result: Result<(), &FetchError>) {
        let p = &self.policy;
        match result {
            Ok(()) => {
                self.failures = 0;
                self.last_error = None;
                // Fixed cadence measured from the start of the request, so a
                // slow download does not stretch the period.
                self.next_at = Some(started + p.interval);
            }
            Err(e) => {
                self.failures += 1;
                let exp = p.interval.saturating_mul(1u32 << self.failures.min(8)).min(p.max_backoff);
                let delay = match e {
                    // A rejected key stays rejected: slowest pace.
                    e if e.is_auth() => p.max_backoff,
                    // Over quota: at least a full minute so the sliding window clears.
                    FetchError::RateLimited { retry_after } => {
                        retry_after.unwrap_or(Duration::ZERO).max(exp).max(Duration::from_secs(60)).min(DAY)
                    }
                    _ => exp.min(p.max_transient_backoff.max(p.interval)),
                };
                self.next_at = Some(now + delay);
                self.last_error = Some(e.clone());
            }
        }
    }

    /// Wait until a request is allowed (checking `stop` four times a second), fetch `url` once (with `api_key` where
    /// the source has one) and record the outcome. `None` when stopped while waiting.
    pub fn poll_once(&mut self, fetcher: &Fetcher, url: &str, api_key: Option<&str>, stop: &AtomicBool) -> Option<Result<Vec<u8>, FetchError>> {
        loop {
            if stop.load(Ordering::Relaxed) {
                return None;
            }
            let wait = self.wait(Instant::now());
            if wait.is_zero() {
                break;
            }
            std::thread::sleep(wait.min(Duration::from_millis(250)));
        }
        let started = Instant::now();
        self.on_request(started);
        let res = fetcher.fetch(url, self.kind, api_key);
        self.on_result(started, Instant::now(), res.as_ref().map(|_| ()));
        Some(res)
    }

    /// Poll until `stop` is set. Meant to be the body of a background thread.
    pub fn run(
        &mut self,
        fetcher: &Fetcher,
        url: &str,
        api_key: Option<&str>,
        stop: &AtomicBool,
        mut on_data: impl FnMut(Vec<u8>),
        mut on_error: impl FnMut(&FetchError),
    ) {
        while let Some(res) = self.poll_once(fetcher, url, api_key, stop) {
            match res {
                Ok(bytes) => on_data(bytes),
                Err(e) => on_error(&e),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;

    /// A throwaway HTTP/1.1 server on localhost: answers each connection with
    /// the next canned response and reports the request head it received.
    fn serve(responses: Vec<Vec<u8>>) -> (String, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for resp in responses {
                let Ok((mut sock, _)) = listener.accept() else { return };
                let mut head = String::new();
                let mut r = BufReader::new(sock.try_clone().unwrap());
                loop {
                    let mut line = String::new();
                    if r.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    head.push_str(&line);
                }
                let _ = tx.send(head);
                let _ = sock.write_all(&resp);
                let _ = sock.flush();
            }
        });
        (format!("http://{addr}"), rx)
    }

    fn response(status: &str, headers: &[(&str, &str)], body: &[u8]) -> Vec<u8> {
        let mut out = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n", body.len()).into_bytes();
        for (k, v) in headers {
            out.extend_from_slice(format!("{k}: {v}\r\n").as_bytes());
        }
        out.extend_from_slice(b"\r\n");
        out.extend_from_slice(body);
        out
    }

    fn header<'a>(head: &'a str, name: &str) -> Option<&'a str> {
        head.lines().find_map(|l| {
            let (k, v) = l.split_once(':')?;
            k.eq_ignore_ascii_case(name).then_some(v.trim())
        })
    }

    #[test]
    fn request_shape_and_gzip() {
        let xml = b"<Siri><ServiceDelivery/></Siri>".repeat(100);
        let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        enc.write_all(&xml).unwrap();
        let gz = enc.finish().unwrap();
        let (base, rx) = serve(vec![
            response("200 OK", &[("Content-Encoding", "gzip"), ("Content-Type", "application/xml")], &gz),
            response("200 OK", &[], b"\x0a\x00"),
        ]);
        let f = Fetcher::new();
        let body = f.fetch(&format!("{base}/la/siri-et"), FeedKind::SiriEt, Some(" secret-key-123\n")).unwrap();
        assert_eq!(body, xml, "gzip body is unpacked");
        let head = rx.recv().unwrap();
        assert!(head.starts_with("GET /la/siri-et HTTP/1.1\r\n"), "{head}");
        assert_eq!(header(&head, "authorization"), Some("Bearer secret-key-123"));
        assert_eq!(header(&head, "user-agent"), Some(USER_AGENT));
        assert!(header(&head, "accept-encoding").unwrap().contains("gzip"));

        // a source without a key: no Authorization header
        assert_eq!(f.fetch(&format!("{base}/gtfsrt"), FeedKind::GtfsRt, None).unwrap(), b"\x0a\x00");
        let head = rx.recv().unwrap();
        assert!(head.starts_with("GET /gtfsrt HTTP/1.1\r\n") && header(&head, "authorization").is_none(), "{head}");
    }

    #[test]
    fn status_mapping() {
        let (base, _rx) = serve(vec![
            response("401 Unauthorized", &[], b"no"),
            response("403 Forbidden", &[], b"no"),
            response("429 Too Many Requests", &[("Retry-After", "17")], b"slow down"),
            response("429 Too Many Requests", &[], b""),
            response("503 Service Unavailable", &[], b""),
        ]);
        let f = Fetcher::new();
        let get = || f.fetch(&base, FeedKind::SiriEt, Some("k")).unwrap_err();
        assert_eq!(get(), FetchError::Unauthorized);
        assert_eq!(get(), FetchError::Forbidden);
        assert_eq!(get(), FetchError::RateLimited { retry_after: Some(Duration::from_secs(17)) });
        assert_eq!(get(), FetchError::RateLimited { retry_after: None });
        assert_eq!(get(), FetchError::Status(503));
        // Server gone: a transport error, not a panic.
        assert!(matches!(get(), FetchError::Transport(_)));
        assert!(FetchError::Unauthorized.to_string().contains("401"));
        assert!(FetchError::Forbidden.to_string().contains("403"));
        assert!(FetchError::RateLimited { retry_after: Some(Duration::from_secs(17)) }.to_string().contains("17 s"));
    }

    #[test]
    fn redirect_keeps_the_token_on_the_same_host() {
        let (base, rx) = serve(vec![response("302 Found", &[("Location", "/v2/siri-et")], b""), response("200 OK", &[], b"ok")]);
        let f = Fetcher::new();
        assert_eq!(f.fetch(&format!("{base}/la/siri-et"), FeedKind::SiriEt, Some("k")).unwrap(), b"ok");
        assert!(rx.recv().unwrap().starts_with("GET /la/siri-et "));
        let second = rx.recv().unwrap();
        assert!(second.starts_with("GET /v2/siri-et "), "{second}");
        assert_eq!(header(&second, "authorization"), Some("Bearer k"));
    }

    #[test]
    fn no_request_without_a_usable_key() {
        // Port 9 on localhost is closed: a request would give Transport.
        let (f, url) = (Fetcher::new(), "http://127.0.0.1:9");
        assert_eq!(f.fetch(url, FeedKind::SiriEt, Some("  ")).unwrap_err(), FetchError::MissingKey);
        assert_eq!(f.fetch(url, FeedKind::SiriEt, Some("a b")).unwrap_err(), FetchError::InvalidKey);
        assert_eq!(f.fetch(url, FeedKind::SiriEt, Some("a\r\nX-Evil: 1")).unwrap_err(), FetchError::InvalidKey);
    }

    /// The region table's limits of a source.
    fn policy(id: &str) -> PollPolicy {
        PollPolicy::of(&kante_core::region::live_sources().find(|l| l.id == id).unwrap().poll)
    }

    const S: Duration = Duration::from_secs(1);

    #[test]
    fn poller_cadence_and_backoff() {
        let t0 = Instant::now();
        let mut p = Poller::new(FeedKind::SiriEt, policy("siri-et"));
        assert_eq!(p.wait(t0), Duration::ZERO, "first poll is immediate");
        p.on_request(t0);
        // The download took 8 s; the period still counts from the start.
        p.on_result(t0, t0 + 8 * S, Ok(()));
        assert_eq!(p.wait(t0 + 8 * S), 52 * S);
        assert_eq!(p.wait(t0 + 61 * S), Duration::ZERO);

        // Passing errors (server, network): 120 s and no more, so the data is fresh again
        // within two minutes of the feed coming back (3,000 requests a day allow it).
        let t1 = t0 + 60 * S;
        p.on_request(t1);
        p.on_result(t1, t1 + S, Err(&FetchError::Status(503)));
        assert_eq!(p.wait(t1 + S), 120 * S);
        let t2 = t1 + 121 * S;
        p.on_request(t2);
        p.on_result(t2, t2, Err(&FetchError::Transport("x".into())));
        assert_eq!(p.wait(t2), 120 * S);
        assert_eq!(p.failures(), 2);
        for _ in 0..10 {
            p.on_result(t2, t2, Err(&FetchError::Status(500)));
        }
        assert_eq!(p.wait(t2), 120 * S);
        // A rejected key still waits the full 15 min.
        p.on_result(t2, t2, Err(&FetchError::Unauthorized));
        assert_eq!(p.wait(t2), 900 * S);

        // Success resets the backoff.
        let t3 = t2 + 1000 * S;
        p.on_request(t3);
        p.on_result(t3, t3 + S, Ok(()));
        assert_eq!((p.failures(), p.wait(t3 + S)), (0, 59 * S));
        assert!(p.last_error().is_none());
    }

    #[test]
    fn poller_rate_limit_and_auth() {
        let t0 = Instant::now();
        let mut p = Poller::new(FeedKind::GtfsRt, policy("gtfs-rt"));
        p.on_request(t0);
        p.on_result(t0, t0, Err(&FetchError::RateLimited { retry_after: Some(300 * S) }));
        assert_eq!(p.wait(t0), 300 * S, "Retry-After is honoured");
        p.on_result(t0, t0, Ok(()));
        p.on_result(t0, t0, Err(&FetchError::RateLimited { retry_after: None }));
        assert_eq!(p.wait(t0), 64 * S, "at least a minute, here 2 × 32 s");
        assert!(!p.auth_failed());

        p.on_result(t0, t0, Err(&FetchError::Unauthorized));
        assert!(p.auth_failed());
        assert_eq!(p.wait(t0), 900 * S, "a rejected key is retried at the slowest pace");
    }

    #[test]
    fn poller_never_exceeds_the_limits() {
        // A policy that asks for far too much is clamped by the per-minute
        // floor and the daily budget.
        let policy =
            PollPolicy { interval: S, min_interval: 30 * S, max_per_day: 3, max_backoff: 900 * S, max_transient_backoff: 120 * S };
        let mut p = Poller::new(FeedKind::SiriEt, policy);
        assert_eq!(p.policy().interval, 30 * S);
        let t0 = Instant::now();
        let mut now = t0;
        let mut times = Vec::new();
        for _ in 0..5 {
            now += p.wait(now);
            p.on_request(now);
            p.on_result(now, now, Ok(()));
            times.push(now.duration_since(t0).as_secs());
        }
        assert_eq!(times, vec![0, 30, 60, 86_400, 86_430]);

        // Every source of the table: never two requests within 30 s, at most 3,000 a day.
        for l in kante_core::region::live_sources() {
            let mut p = Poller::new(FeedKind::GtfsRt, PollPolicy::of(&l.poll));
            let (mut now, mut n) = (t0, 0u32);
            let mut last: Option<Instant> = None;
            while now.duration_since(t0) < DAY {
                now += p.wait(now);
                if let Some(l) = last {
                    assert!(now.duration_since(l) >= 30 * S);
                }
                last = Some(now);
                p.on_request(now);
                p.on_result(now, now, Ok(()));
                n += 1;
            }
            assert!(n <= 3000 && n <= l.poll.per_day, "{}: {n} requests in a day", l.id);
        }
    }

    #[test]
    fn poller_run_stops() {
        let (base, _rx) = serve(vec![response("200 OK", &[], b"one")]);
        let f = Fetcher::new();
        let stop = AtomicBool::new(false);
        let mut p = Poller::new(FeedKind::SiriEt, policy("siri-et"));
        let mut got = Vec::new();
        p.run(
            &f,
            &base,
            Some("k"),
            &stop,
            |b| {
                got.push(b);
                stop.store(true, Ordering::Relaxed);
            },
            |_| {},
        );
        assert_eq!(got, vec![b"one".to_vec()]);
    }
}
