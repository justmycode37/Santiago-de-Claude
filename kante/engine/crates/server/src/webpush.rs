//! Web Push, the sending side: a message encrypted for one browser (RFC 8291, the `aes128gcm` content coding of
//! RFC 8188) and posted to its push service (RFC 8030), signed with the engine's VAPID key (RFC 8292). What is sent
//! and when is `push.rs`; this is only the envelope.
//!
//! The VAPID key is the engine's own P-256 key pair, made once with `kante vapid --subject mailto:…` and kept in
//! `<data>/secrets/vapid.json` as `{"public": "…", "private": "…", "subject": "mailto:…"}` (base64url, the same
//! form the `web-push` tools of other languages write): the public key is what a browser subscribes with (GetMeta's
//! `push_key`), so a new key makes every subscription made before useless. Without the file the engine sends no
//! push messages, and GetMeta says so (no "push" feature).
//!
//! The crypto is `ring`'s (already in the engine for TLS): ECDH on P-256 with a key made for each message, HMAC-SHA-256
//! for the key derivation (written out as RFC 8291 §3.4 has it), AES-128-GCM, and ECDSA P-256 for the VAPID token.

use anyhow::{bail, Context, Result};
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use base64::Engine as _;
use ring::rand::{SecureRandom, SystemRandom};
use ring::signature::{EcdsaKeyPair, ECDSA_P256_SHA256_FIXED_SIGNING};
use ring::{aead, agreement, hmac};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::OnceLock;
use std::time::Duration;

/// The record size written in the header: the whole message is one record (a push message is at most 4 kB).
const RECORD_SIZE: u32 = 4096;
/// The longest message a push service must take (RFC 8030 §7.2: 4096 bytes of payload body); the plaintext may be
/// this less the header (86 bytes), the padding delimiter (1) and the tag (16).
pub const MAX_PLAINTEXT: usize = 4096 - 86 - 1 - 16;
/// How long a VAPID token is valid (at most 24 hours: RFC 8292 §2).
const TOKEN_S: i64 = 12 * 3600;

/// The push services a subscription may name, by the end of their host: the browsers' own (Chrome, Edge's and
/// Samsung's are Google's FCM or Microsoft's WNS, Firefox's Mozilla's autopush, Safari's Apple's). The engine posts to
/// the address a browser gives it; only these hosts, so a request cannot make it post anywhere else.
pub const PUSH_HOSTS: &[&str] = &["fcm.googleapis.com", "push.services.mozilla.com", "push.apple.com", "notify.windows.com"];

/// The engine's VAPID key.
pub struct Vapid {
    key: EcdsaKeyPair,
    /// The public key, base64url of the uncompressed point (65 bytes): what browsers subscribe with.
    public: String,
    /// Who runs this engine, for a push service to get in touch ("mailto:…" or an https address): the token's `sub`.
    subject: String,
    rng: SystemRandom,
    /// The last tokens made, by audience (a push service's origin) → (token, when it expires).
    tokens: parking_lot::Mutex<rustc_hash::FxHashMap<String, (String, i64)>>,
}

#[derive(Serialize, Deserialize)]
struct VapidFile {
    public: String,
    private: String,
    subject: String,
}

impl Vapid {
    /// The key in `path`; None when there is no file (push is off), an error when it cannot be read.
    pub fn load(path: &Path) -> Result<Option<Vapid>> {
        let text = match std::fs::read_to_string(path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e).with_context(|| format!("read {}", path.display())),
        };
        let f: VapidFile = serde_json::from_str(&text).with_context(|| format!("{}: not a VAPID key file", path.display()))?;
        Vapid::of(&f).map(Some).with_context(|| path.display().to_string())
    }

    fn of(f: &VapidFile) -> Result<Vapid> {
        let (public, private) = (B64.decode(f.public.trim())?, B64.decode(f.private.trim())?);
        let rng = SystemRandom::new();
        let key = EcdsaKeyPair::from_private_key_and_public_key(&ECDSA_P256_SHA256_FIXED_SIGNING, &private, &public, &rng)
            .map_err(|e| anyhow::anyhow!("not a P-256 key pair: {e}"))?;
        if !(f.subject.starts_with("mailto:") || f.subject.starts_with("https://")) {
            bail!("subject must be mailto:… or https://…");
        }
        Ok(Vapid { key, public: B64.encode(public), subject: f.subject.clone(), rng, tokens: Default::default() })
    }

    /// A new key pair for `subject`, as the file keeps it (`kante vapid`).
    pub fn generate(subject: &str) -> Result<String> {
        let rng = SystemRandom::new();
        let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &rng).map_err(|_| anyhow::anyhow!("no key made"))?;
        let doc = pkcs8.as_ref();
        // the private scalar is the ECPrivateKey's OCTET STRING (version 1, then 04 20 and its 32 bytes); the public
        // key the uncompressed point at the end
        let at = doc.windows(5).position(|w| w == [0x02, 0x01, 0x01, 0x04, 0x20]).context("unexpected PKCS#8")? + 5;
        let f = VapidFile { public: B64.encode(&doc[doc.len() - 65..]), private: B64.encode(&doc[at..at + 32]), subject: subject.to_string() };
        Vapid::of(&f)?; // (the two halves belong together, and the subject is one)
        Ok(serde_json::to_string_pretty(&f)? + "\n")
    }

    pub fn public_key(&self) -> &str {
        &self.public
    }

    /// The `Authorization` header for a message to `endpoint` (RFC 8292 §3: `vapid t=<JWT>, k=<public key>`); a token
    /// is made again an hour before it expires.
    pub fn authorization(&self, endpoint: &str, now: i64) -> Result<String> {
        let aud = origin(endpoint).context("endpoint is not an https address")?;
        let mut tokens = self.tokens.lock();
        if let Some((t, _)) = tokens.get(&aud).filter(|(_, exp)| *exp - 3600 > now) {
            return Ok(format!("vapid t={t}, k={}", self.public));
        }
        let exp = now + TOKEN_S;
        let t = self.jwt(&aud, exp)?;
        if tokens.len() > 64 {
            tokens.clear();
        }
        tokens.insert(aud, (t.clone(), exp));
        Ok(format!("vapid t={t}, k={}", self.public))
    }

    /// An ES256 JSON Web Token for `aud` until `exp` (RFC 8292 §2).
    fn jwt(&self, aud: &str, exp: i64) -> Result<String> {
        let header = B64.encode(br#"{"typ":"JWT","alg":"ES256"}"#);
        let claims = B64.encode(serde_json::to_vec(&serde_json::json!({ "aud": aud, "exp": exp, "sub": self.subject }))?);
        let signed = format!("{header}.{claims}");
        let sig = self.key.sign(&self.rng, signed.as_bytes()).map_err(|_| anyhow::anyhow!("signing failed"))?;
        Ok(format!("{signed}.{}", B64.encode(sig.as_ref())))
    }

    #[cfg(test)]
    fn verify(&self, token: &str) -> bool {
        let Some((signed, sig)) = token.rsplit_once('.') else { return false };
        let key = ring::signature::UnparsedPublicKey::new(&ring::signature::ECDSA_P256_SHA256_FIXED, ring::signature::KeyPair::public_key(&self.key).as_ref());
        B64.decode(sig).is_ok_and(|s| key.verify(signed.as_bytes(), &s).is_ok())
    }
}

/// The host of an https address, lower case, if it is one a message may be posted to: parsed as a URI (`http::Uri`),
/// https, no user name or password, no port but 443, a host of DNS labels (letters, digits, '-' inside; no IP
/// address, no empty label).
fn host_of(url: &str) -> Option<String> {
    let uri: axum::http::Uri = url.parse().ok()?;
    if uri.scheme_str() != Some("https") {
        return None;
    }
    let auth = uri.authority()?;
    let host = auth.host().to_ascii_lowercase();
    // (the authority as written: "host" or "host:443", nothing else; '@' is a user, any other port is not the service's)
    let written = auth.as_str().to_ascii_lowercase();
    if written != host && written != format!("{host}:443") {
        return None;
    }
    let label = |l: &str| !l.is_empty() && l.len() <= 63 && !l.starts_with('-') && !l.ends_with('-') && l.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
    let labels: Vec<&str> = host.split('.').collect();
    // (the last label a name, not a number: no IP address)
    let named = labels.last().is_some_and(|l| l.bytes().any(|b| b.is_ascii_alphabetic()));
    (host.len() <= 253 && labels.len() >= 2 && named && labels.iter().all(|l| label(l))).then_some(host)
}

/// `https://host` of a push service's address (the VAPID token's audience, and all that is logged of an address:
/// its path and query are the subscription's secret).
pub fn origin(url: &str) -> Option<String> {
    host_of(url).map(|h| format!("https://{h}"))
}

/// Whether `host` is one of PUSH_HOSTS or a host under one.
fn known(host: &str) -> bool {
    PUSH_HOSTS.iter().any(|h| host == *h || host.strip_suffix(h).is_some_and(|sub| sub.ends_with('.')))
}

/// A browser's push subscription (PushSubscription: its endpoint, and its keys as `getKey()` gives them, base64url).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Subscription {
    pub endpoint: String,
    /// The browser's ECDH public key (65 bytes, uncompressed P-256).
    pub p256dh: String,
    /// Its authentication secret (16 bytes).
    pub auth: String,
}

impl Subscription {
    /// Why it cannot be sent to: the endpoint not an https address of a known push service (PUSH_HOSTS), or keys of the
    /// wrong size; None when it can.
    pub fn problem(&self) -> Option<&'static str> {
        if self.endpoint.len() > 1024 || self.endpoint.chars().any(|c| c.is_control() || c.is_whitespace()) {
            return Some("endpoint is not an address");
        }
        let Some(host) = host_of(&self.endpoint) else { return Some("endpoint must be an https address (no user, no port)") };
        if !known(&host) {
            return Some("endpoint is not a known push service");
        }
        if B64.decode(self.p256dh.trim_end_matches('=')).map_or(true, |k| k.len() != 65 || k[0] != 4) {
            return Some("p256dh must be a P-256 public key");
        }
        if B64.decode(self.auth.trim_end_matches('=')).map_or(true, |k| k.len() != 16) {
            return Some("auth must be 16 bytes");
        }
        None
    }
}

/// HMAC-SHA-256(key, parts…).
fn mac(key: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    let mut c = hmac::Context::with_key(&hmac::Key::new(hmac::HMAC_SHA256, key));
    for p in parts {
        c.update(p);
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(c.sign().as_ref());
    out
}

/// The content encryption key and nonce of RFC 8291 §3.4, from the ECDH secret, both public keys, the browser's
/// authentication secret and the salt.
fn keys(ecdh_secret: &[u8], ua_public: &[u8], as_public: &[u8], auth: &[u8], salt: &[u8]) -> ([u8; 16], [u8; 12]) {
    let prk_key = mac(auth, &[ecdh_secret]);
    let ikm = mac(&prk_key, &[b"WebPush: info\0", ua_public, as_public, &[1]]);
    let prk = mac(salt, &[&ikm]);
    let (mut cek, mut nonce) = ([0u8; 16], [0u8; 12]);
    cek.copy_from_slice(&mac(&prk, &[b"Content-Encoding: aes128gcm\0", &[1]])[..16]);
    nonce.copy_from_slice(&mac(&prk, &[b"Content-Encoding: nonce\0", &[1]])[..12]);
    (cek, nonce)
}

/// The message as one `aes128gcm` record: the header (salt, record size, the sender's public key) and `plaintext`
/// with its padding delimiter, sealed.
fn seal(ecdh_secret: &[u8], ua_public: &[u8], as_public: &[u8], auth: &[u8], salt: &[u8; 16], plaintext: &[u8]) -> Result<Vec<u8>> {
    let (cek, nonce) = keys(ecdh_secret, ua_public, as_public, auth, salt);
    let key = aead::LessSafeKey::new(aead::UnboundKey::new(&aead::AES_128_GCM, &cek).map_err(|_| anyhow::anyhow!("bad key"))?);
    let mut body = Vec::with_capacity(plaintext.len() + 17);
    body.extend_from_slice(plaintext);
    body.push(2); // the last (and only) record
    key.seal_in_place_append_tag(aead::Nonce::assume_unique_for_key(nonce), aead::Aad::empty(), &mut body).map_err(|_| anyhow::anyhow!("sealing failed"))?;
    let mut out = Vec::with_capacity(86 + body.len());
    out.extend_from_slice(salt);
    out.extend_from_slice(&RECORD_SIZE.to_be_bytes());
    out.push(as_public.len() as u8);
    out.extend_from_slice(as_public);
    out.extend_from_slice(&body);
    Ok(out)
}

/// `plaintext` encrypted for the browser of `sub` (RFC 8291): with a key pair and salt of its own.
pub fn encrypt(sub: &Subscription, plaintext: &[u8]) -> Result<Vec<u8>> {
    if plaintext.len() > MAX_PLAINTEXT {
        bail!("message too long ({} bytes)", plaintext.len());
    }
    let ua_public = B64.decode(sub.p256dh.trim_end_matches('='))?;
    let auth = B64.decode(sub.auth.trim_end_matches('='))?;
    let rng = SystemRandom::new();
    let mut salt = [0u8; 16];
    rng.fill(&mut salt).map_err(|_| anyhow::anyhow!("no randomness"))?;
    let mine = agreement::EphemeralPrivateKey::generate(&agreement::ECDH_P256, &rng).map_err(|_| anyhow::anyhow!("no key made"))?;
    let as_public = mine.compute_public_key().map_err(|_| anyhow::anyhow!("no key made"))?;
    let peer = agreement::UnparsedPublicKey::new(&agreement::ECDH_P256, &ua_public);
    agreement::agree_ephemeral(mine, &peer, |secret| seal(secret, &ua_public, as_public.as_ref(), &auth, &salt, plaintext))
        .map_err(|_| anyhow::anyhow!("the browser's key is not on the curve"))?
}

/// How a message went.
#[derive(Debug, PartialEq)]
pub enum Sent {
    /// The push service took it.
    Ok,
    /// The subscription is no more (404, 410): it is to be dropped.
    Gone,
    /// Anything else: tried again with the next message, not this one.
    Failed(String),
}

fn agent() -> &'static ureq::Agent {
    static A: OnceLock<ureq::Agent> = OnceLock::new();
    A.get_or_init(|| {
        let config = ureq::Agent::config_builder()
            .user_agent(kante_rt::fetch::USER_AGENT)
            .http_status_as_error(false)
            .max_redirects(0)
            .timeout_connect(Some(Duration::from_secs(5)))
            .timeout_global(Some(Duration::from_secs(10)))
            .build();
        ureq::Agent::new_with_config(config)
    })
}

/// Posts `plaintext` to `sub`'s push service: kept there `ttl_s` while the browser is offline (0: delivered now or
/// never), replacing one not yet delivered of the same `topic` (RFC 8030 §5.4: at most 32 base64url characters).
pub fn send(vapid: &Vapid, sub: &Subscription, plaintext: &[u8], ttl_s: u32, topic: &str, now: i64) -> Sent {
    let body = match encrypt(sub, plaintext) {
        Ok(b) => b,
        Err(e) => return Sent::Failed(format!("{e:#}")),
    };
    let auth = match vapid.authorization(&sub.endpoint, now) {
        Ok(a) => a,
        Err(e) => return Sent::Failed(format!("{e:#}")),
    };
    let req = agent()
        .post(&sub.endpoint)
        .header("TTL", ttl_s.to_string())
        .header("Content-Encoding", "aes128gcm")
        .header("Content-Type", "application/octet-stream")
        .header("Urgency", "high")
        .header("Authorization", auth);
    let req = if topic.is_empty() { req } else { req.header("Topic", topic) };
    match req.send(&body[..]) {
        Ok(res) => match res.status().as_u16() {
            200..=299 => Sent::Ok,
            404 | 410 => Sent::Gone,
            s => Sent::Failed(format!("HTTP {s}")),
        },
        Err(e) => Sent::Failed(e.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn b(s: &str) -> Vec<u8> {
        B64.decode(s.split_whitespace().collect::<String>()).unwrap()
    }

    // RFC 8291, Section 5 and Appendix A
    const AS_PUBLIC: &str = "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIg Dll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8";
    const UA_PUBLIC: &str = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV- JvLexhqUzORcx aOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4";
    const AUTH: &str = "BTBZMqHH6r4Tts7J_aSIgg";
    const SALT: &str = "DGv6ra1nlYgDCS1FRnbzlw";
    const ECDH: &str = "kyrL1jIIOHEzg3sM2ZWRHDRB62YACZhhSlknJ672kSs";

    #[test]
    fn the_keys_are_derived_as_rfc_8291_s_example() {
        let (cek, nonce) = keys(&b(ECDH), &b(UA_PUBLIC), &b(AS_PUBLIC), &b(AUTH), &b(SALT));
        assert_eq!(cek.to_vec(), b("oIhVW04MRdy2XN9CiKLxTg"));
        assert_eq!(nonce.to_vec(), b("4h_95klXJ5E_qnoN"));
        // and the steps between, as the appendix lists them
        let prk_key = mac(&b(AUTH), &[&b(ECDH)]);
        assert_eq!(prk_key.to_vec(), b("Snr3JMxaHVDXHWJn5wdC52WjpCtd2EIEGBykDcZW32k"));
        let ikm = mac(&prk_key, &[b"WebPush: info\0", &b(UA_PUBLIC), &b(AS_PUBLIC), &[1]]);
        assert_eq!(ikm.to_vec(), b("S4lYMb_L0FxCeq0WhDx813KgSYqU26kOyzWUdsXYyrg"));
        assert_eq!(mac(&b(SALT), &[&ikm]).to_vec(), b("09_eUZGrsvxChDCGRCdkLiDXrReGOEVeSCdCcPBSJSc"));
    }

    #[test]
    fn the_message_is_rfc_8291_s_example_to_the_byte() {
        let salt: [u8; 16] = b(SALT).try_into().unwrap();
        let out = seal(&b(ECDH), &b(UA_PUBLIC), &b(AS_PUBLIC), &b(AUTH), &salt, b"When I grow up, I want to be a watermelon").unwrap();
        let want = b("DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml
                      mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT
                      pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN");
        // (144 bytes: the example's "Content-Length: 145" is one too many, the body it shows is 144)
        assert_eq!(out, want);
    }

    /// The browser's side of RFC 8291: the message opened with its own key pair and secret.
    fn open(ua: agreement::EphemeralPrivateKey, ua_public: &[u8], auth: &[u8], msg: &[u8]) -> Vec<u8> {
        let (salt, rs, idlen) = (&msg[..16], u32::from_be_bytes(msg[16..20].try_into().unwrap()), msg[20] as usize);
        assert_eq!((rs, idlen), (RECORD_SIZE, 65));
        let as_public = &msg[21..21 + idlen];
        let peer = agreement::UnparsedPublicKey::new(&agreement::ECDH_P256, as_public);
        let (cek, nonce) = agreement::agree_ephemeral(ua, &peer, |s| keys(s, ua_public, as_public, auth, salt)).unwrap();
        let key = aead::LessSafeKey::new(aead::UnboundKey::new(&aead::AES_128_GCM, &cek).unwrap());
        let mut body = msg[21 + idlen..].to_vec();
        let plain = key.open_in_place(aead::Nonce::assume_unique_for_key(nonce), aead::Aad::empty(), &mut body).unwrap();
        assert_eq!(plain.last(), Some(&2), "one record, the last");
        plain[..plain.len() - 1].to_vec()
    }

    #[test]
    fn a_browser_opens_what_is_encrypted_for_it() {
        let rng = SystemRandom::new();
        let ua = agreement::EphemeralPrivateKey::generate(&agreement::ECDH_P256, &rng).unwrap();
        let ua_public = ua.compute_public_key().unwrap().as_ref().to_vec();
        let mut auth = [0u8; 16];
        rng.fill(&mut auth).unwrap();
        let sub = Subscription { endpoint: "https://fcm.googleapis.com/fcm/send/abc".into(), p256dh: B64.encode(&ua_public), auth: B64.encode(auth) };
        let text = br#"{"title":"Time to leave","body":"Leave now for the IC 6"}"#;
        let msg = encrypt(&sub, text).unwrap();
        assert_eq!(open(ua, &ua_public, &auth, &msg), text);
        assert!(encrypt(&sub, &vec![b'x'; MAX_PLAINTEXT + 1]).is_err(), "longer than a push service takes");
    }

    #[test]
    fn a_key_made_is_read_back_and_signs_tokens_it_verifies() {
        let json = Vapid::generate("mailto:ops@example.org").unwrap();
        let path = std::env::temp_dir().join(format!("kante-vapid-{}.json", std::process::id()));
        std::fs::write(&path, &json).unwrap();
        let v = Vapid::load(&path).unwrap().expect("a key");
        let _ = std::fs::remove_file(&path);
        assert_eq!(b(v.public_key()).len(), 65);
        let h = v.authorization("https://fcm.googleapis.com/fcm/send/abc?x=1", 1_800_000_000).unwrap();
        let (t, k) = h.strip_prefix("vapid t=").unwrap().split_once(", k=").unwrap();
        assert_eq!(k, v.public_key());
        assert!(v.verify(t));
        let claims: serde_json::Value = serde_json::from_slice(&b(t.split('.').nth(1).unwrap())).unwrap();
        assert_eq!(claims["aud"], "https://fcm.googleapis.com");
        assert_eq!(origin("https://Web.Push.Apple.com:443/QGx?token=secret").as_deref(), Some("https://web.push.apple.com"), "the origin alone: no path, no query");
        assert_eq!(claims["exp"], 1_800_000_000 + TOKEN_S);
        assert_eq!(claims["sub"], "mailto:ops@example.org");
        // the same token for the same push service while it has more than an hour left; a new one after
        assert_eq!(v.authorization("https://fcm.googleapis.com/other", 1_800_000_000 + 600).unwrap(), h);
        assert_ne!(v.authorization("https://fcm.googleapis.com/other", 1_800_000_000 + TOKEN_S - 1800).unwrap(), h);
        assert!(Vapid::load(&path).unwrap().is_none(), "no file: push is off");
        assert!(Vapid::generate("ops@example.org").is_err(), "a subject must be mailto: or https:");
    }

    #[test]
    fn only_a_known_push_service_and_keys_of_the_right_size_are_taken() {
        let ok = Subscription { endpoint: "https://fcm.googleapis.com/fcm/send/abc".into(), p256dh: UA_PUBLIC.replace(' ', ""), auth: AUTH.into() };
        assert_eq!(ok.problem(), None);
        for endpoint in ["https://web.push.apple.com/QGx", "https://updates.push.services.mozilla.com/wpush/v2/gA", "https://wns2-par02p.notify.windows.com/w/?token=x"] {
            assert_eq!(Subscription { endpoint: endpoint.into(), ..ok.clone() }.problem(), None, "{endpoint}");
        }
        assert_eq!(Subscription { endpoint: "https://FCM.googleapis.com:443/fcm/send/abc".into(), ..ok.clone() }.problem(), None, "the default port");
        for endpoint in [
            "http://fcm.googleapis.com/x",
            "https://evil.example/fcm.googleapis.com",
            "https://fcm.googleapis.com.evil.example/x",
            "https://127.0.0.1/x",
            "https://user@fcm.googleapis.com/x",
            "https://user:pw@fcm.googleapis.com/x",
            "https://xfcm.googleapis.com/x",
            "https://fcm.googleapis.com:8443/x",
            "https://fcm.googleapis.com:/x",
            "https://a..fcm.googleapis.com/x",
            "https://.fcm.googleapis.com/x",
            "https://-a.fcm.googleapis.com/x",
            "https://a_b.fcm.googleapis.com/x",
            "https://[::1]/fcm.googleapis.com",
            "fcm.googleapis.com/x",
        ] {
            assert!(Subscription { endpoint: endpoint.into(), ..ok.clone() }.problem().is_some(), "{endpoint}");
        }
        assert!(Subscription { auth: "AAAA".into(), ..ok.clone() }.problem().is_some());
        assert!(Subscription { p256dh: AUTH.into(), ..ok.clone() }.problem().is_some());
    }
}
