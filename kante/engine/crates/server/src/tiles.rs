//! Static platform tiles (`kante-tiles`, docs/engine-contract.md): build step (`tiles`) and file-mapped HTTP serving.
//! `GET`/`HEAD /tiles/<kind>/<hash>/<z>/<x>/<y>.<format>`: **200** precompressed br/gzip/raw (`immutable`), **204**
//! empty tile (`immutable`), **404** (`no-store`) unknown hash/zoom/format/kind, **400** invalid or out-of-grid x/y.

use crate::{manifest::{self, Check, Manifest}, pb};
use anyhow::Result;
use axum::{body::Body, extract::Path as UrlPath, http::{header, HeaderMap, HeaderValue, StatusCode}, response::{IntoResponse, Response}};
use kante_core::{io, LinkData, Timetable, LINKS_SCHEMA, TIMETABLE_SCHEMA};
use kante_tiles::{platforms, Store};
use std::{path::Path, sync::{Arc, OnceLock}};

/// The build step: the `platforms` set from `timetable.bin`, with the floors of `links.bin` where it is usable and
/// made for this timetable.
pub fn build(m: &Manifest, built: &Path) -> Result<()> {
    let tt: Timetable = io::load(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)?;
    let links = match m.check_file(manifest::LINKS) {
        Check::Stale(why) => { eprintln!("   {why}: the tiles say no floors"); None }
        _ => match io::load::<LinkData>(&built.join(manifest::LINKS), LINKS_SCHEMA) {
            Ok(l) if l.links.len() == tt.stops.len() && l.timetable == tt.stops_fingerprint() => Some(l),
            Ok(_) => { eprintln!("   links.bin was made for other boarding points: the tiles say no floors"); None }
            Err(e) => { eprintln!("   warning: {e:#}: the tiles say no floors"); None }
        },
    };
    // (the map's floor of the platform it was matched to, else the floor its feed gives it)
    let level = |s: u32| links.as_ref().and_then(|l| crate::state::level_f(l.links[s as usize].level)).or_else(|| tt.stop_level(s));
    let s = platforms::build(&tt, &level, &built.join(manifest::PLATFORM_TILES), 11)?;
    let h = &s.head;
    eprintln!("   {} stations with {} boarding points in {} tiles at zoom {} ({} stations and {} boarding points no trip calls at left out; {} stations without a place)", s.stations, s.quays, h.tiles, h.zoom, s.idle_stations, s.idle_quays, s.placeless_stations);
    eprintln!("   {} kB as they are, {} kB gzipped, {} kB brotli; largest tile {}/{}/{}: {} kB; {}", h.raw_bytes / 1000, h.gzip_bytes / 1000, h.brotli_bytes / 1000, h.zoom, s.largest.0, s.largest.1, s.largest.2 / 1000, h.path());
    Ok(())
}

/// Tile sets served (set once by [`open`]) for `Meta.tiles`.
static SERVED: OnceLock<Arc<Vec<Store>>> = OnceLock::new();
/// Open usable tile sets in `<data>/built` per the manifest; missing or stale sets are logged and skipped.
pub fn open(data: &Path) -> Arc<Vec<Store>> {
    let (built, mut sets) = (data.join("built"), Vec::new());
    match Manifest::read(&built).check_file(manifest::PLATFORM_TILES) {
        Check::Stale(why) => eprintln!("  no platform tiles: {why} (run `kante build`)"),
        _ => match Store::open(&built.join(manifest::PLATFORM_TILES)) {
            Ok(s) => { eprintln!("  platform tiles: {} tiles at {}", s.len(), s.head().path()); sets.push(s); }
            Err(e) => eprintln!("  no platform tiles: {e:#}"),
        },
    }
    let sets = Arc::new(sets); let _ = SERVED.set(sets.clone()); sets
}
/// `Meta.tiles`: the sets served that have a tile.
pub fn listed() -> Vec<pb::TileSet> { SERVED.get().map_or_else(Vec::new, |sets| sets.iter().filter(|s| !s.is_empty()).map(tile_set).collect()) }
fn tile_set(s: &Store) -> pb::TileSet {
    let (h, [w, so, e, n]) = (s.head(), s.head().bounds);
    pb::TileSet { kind: h.kind.clone(), path: h.path(), zoom: h.zoom as u32, format: h.format.clone(), bounds: Some(pb::BBox { south_west: Some(pb::Coord { lat_e7: so, lon_e7: w }), north_east: Some(pb::Coord { lat_e7: n, lon_e7: e }) }) }
}
/// The tiles' routes. Anything else under `/tiles/` is a 404 (not the app's page).
pub fn router(sets: Arc<Vec<Store>>) -> axum::Router {
    let get = move |UrlPath(rest): UrlPath<String>, headers: HeaderMap| {
        let sets = sets.clone();
        async move { match rest.split('/').collect::<Vec<_>>()[..] { [kind, hash, z, x, file] => tile(&sets, kind, hash, z, x, file, &headers), _ => not_here() } }
    };
    let other = || async { not_here() };
    axum::Router::new().route("/tiles/{*rest}", axum::routing::get(get).fallback(other)).route("/tiles", axum::routing::any(other))
}
const IMMUTABLE: &str = "public, max-age=31536000, immutable";
fn not_here() -> Response { (StatusCode::NOT_FOUND, [(header::CACHE_CONTROL, "no-store")]).into_response() }
fn tile(sets: &[Store], kind: &str, hash: &str, z: &str, x: &str, file: &str, headers: &HeaderMap) -> Response {
    let Some(set) = sets.iter().find(|s| s.head().kind == kind && s.head().hash == hash) else { return not_here() };
    let h = set.head();
    let Some((y, _)) = file.split_once('.').filter(|&(_, f)| f == h.format) else { return not_here() };
    let (Ok(z), Ok(x), Ok(y)) = (z.parse::<u8>(), x.parse::<u64>(), y.parse::<u64>()) else { return StatusCode::BAD_REQUEST.into_response() };
    if z != h.zoom { return not_here(); }
    if !kante_tiles::in_grid(z, x, y) { return StatusCode::BAD_REQUEST.into_response(); }
    let Some(t) = set.get(x as u32, y as u32) else { return (StatusCode::NO_CONTENT, [(header::CACHE_CONTROL, IMMUTABLE)]).into_response() };
    let accept = headers.get(header::ACCEPT_ENCODING).and_then(|v| v.to_str().ok()).unwrap_or("");
    let (bytes, coding) = if accepts(accept, "br") { (t.brotli, Some("br")) } else if accepts(accept, "gzip") { (t.gzip, Some("gzip")) } else { (t.raw, None) };
    let mut res = Response::new(Body::from(bytes.to_vec()));
    let hd = res.headers_mut();
    for (k, v) in [(header::CONTENT_TYPE, "application/x-protobuf"), (header::CACHE_CONTROL, IMMUTABLE), (header::VARY, "accept-encoding")] { hd.insert(k, HeaderValue::from_static(v)); }
    hd.insert(header::CONTENT_LENGTH, HeaderValue::from(bytes.len()));
    // (the compression layer leaves an answer that has an encoding as it is)
    if let Some(c) = coding { hd.insert(header::CONTENT_ENCODING, HeaderValue::from_static(c)); }
    res
}
/// Whether an `Accept-Encoding` takes `coding` (named, with no `q=0`).
fn accepts(header: &str, coding: &str) -> bool {
    header.split(',').any(|p| { let mut it = p.split(';'); it.next().is_some_and(|n| n.trim().eq_ignore_ascii_case(coding)) && it.all(|q| q.trim().strip_prefix("q=").is_none_or(|v| v.trim().parse::<f32>().is_ok_and(|x| x > 0.0))) })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::testutil::Dir;
    use kante_core::{geo::LatLon, timetable::{Mode, Precision, QuayAccess, Station, Stop, StopPattern}};
    use prost::Message;
    use std::io::Read;
    use tower::ServiceExt;

    async fn get(sets: &Arc<Vec<Store>>, method: &str, uri: &str, accept: Option<&str>) -> (StatusCode, HeaderMap, Vec<u8>) {
        let mut req = axum::http::Request::builder().method(method).uri(uri);
        if let Some(a) = accept { req = req.header("accept-encoding", a); }
        let (parts, body) = router(sets.clone()).oneshot(req.body(Body::empty()).unwrap()).await.unwrap().into_parts();
        (parts.status, parts.headers, http_body_util::BodyExt::collect(body).await.unwrap().to_bytes().to_vec())
    }

    /// Served tiles: schema decoding, brotli/gzip/HEAD negotiation, status codes, and `Meta.tiles` bounds.
    #[tokio::test]
    async fn tiles_schema_compression_codes_and_meta() {
        let mut tt = Timetable::default();
        for (id, label, lat, lon, compass, precision) in [("ch:1:sloid:7000:3:5", "5", 46.94897, 7.43800, 250, Precision::Edge), ("ch:1:sloid:7000", "", 46.948832, 7.439131, -1, Precision::Station)] {
            let (gi, lb, sc) = (tt.push_meta_str(id), tt.push_meta_str(label), tt.push_meta_str("AB"));
            tt.stops.push(Stop { gtfs_id: gi, sloid: gi, station: 0, pos: LatLon::from_deg(lat, lon), label: lb, sectors: sc, precision, compass, access: QuayAccess::Unknown, modes: Mode::Rail.bit(), pad: [0; 2] });
        }
        let (gi, nm) = (tt.push_meta_str("Parentch:1:sloid:7000"), tt.push_meta_str("Bern"));
        tt.stations.push(Station { gtfs_id: gi, name: nm, pos: LatLon::from_deg(46.948832, 7.439131), didok: 8507000, weight: 0, modes: 0, pad: 0 });
        tt.set_station_stops(&[vec![0, 1]]);
        (tt.stop_patterns, tt.stop_pattern_off) = (vec![StopPattern::new(0, 0), StopPattern::new(0, 1)].into(), vec![0u32, 1, 2].into());
        let d = Dir::new("tiles");
        platforms::build(&tt, &|s| (s == 0).then_some(-2.0), &d.0.join("p.tiles"), 5).unwrap();
        let sets = Arc::new(vec![Store::open(&d.0.join("p.tiles")).unwrap()]);
        let (path, url) = (sets[0].head().path(), format!("{}/12/2132/1441.pf1", sets[0].head().path()));
        // 1. Raw tile decodes as engine.proto's `PlatformTile`.
        let (s, h, raw) = get(&sets, "GET", &url, None).await;
        assert_eq!((s, &h[header::CACHE_CONTROL], &h[header::CONTENT_TYPE], h.get(header::CONTENT_ENCODING).is_none()), (StatusCode::OK, &HeaderValue::from_static(IMMUTABLE), &HeaderValue::from_static("application/x-protobuf"), true));
        let t = pb::PlatformTile::decode(&raw[..]).unwrap();
        let st = &t.stations[0];
        assert_eq!((t.stations.len(), st.id.as_str(), st.name.as_str(), st.pos.map(|p| (p.lat_e7, p.lon_e7)), st.modes().collect::<Vec<_>>(), st.edges[1].modes().collect::<Vec<_>>()), (1, "st:Parentch:1:sloid:7000", "Bern", Some((469_488_320, 74_391_310)), vec![pb::Mode::Rail], vec![pb::Mode::Rail]));
        assert_eq!(st.edges.iter().map(|q| (q.id.as_str(), q.label.as_str(), q.sectors.as_str(), q.bearing, q.level, q.precision(), q.source.as_str(), q.sloid == q.id)).collect::<Vec<_>>(), vec![("ch:1:sloid:7000", "", "AB", None, None, pb::QuayPrecision::Station, "", true), ("ch:1:sloid:7000:3:5", "5", "AB", Some(250.0), Some(-2.0), pb::QuayPrecision::Edge, "", true)]);
        // 2. Brotli, gzip (with br;q=0), and HEAD.
        let ((s, h, br), mut un) = (get(&sets, "GET", &url, Some("gzip, deflate, br, zstd")).await, Vec::new());
        brotli::Decompressor::new(&br[..], 4096).read_to_end(&mut un).unwrap();
        assert_eq!((s, &h[header::CONTENT_ENCODING], &h[header::VARY], un.as_slice()), (StatusCode::OK, &HeaderValue::from_static("br"), &HeaderValue::from_static("accept-encoding"), raw.as_slice()));
        let (_, h, gz) = get(&sets, "GET", &url, Some("gzip, br;q=0")).await;
        un.clear(); flate2::read::GzDecoder::new(&gz[..]).read_to_end(&mut un).unwrap();
        assert_eq!((&h[header::CONTENT_ENCODING], h[header::CONTENT_LENGTH].to_str().unwrap(), un.as_slice()), (&HeaderValue::from_static("gzip"), gz.len().to_string().as_str(), raw.as_slice()));
        let (s, h, body) = get(&sets, "HEAD", &url, Some("gzip")).await;
        assert_eq!((s, body.len(), h[header::CONTENT_LENGTH].to_str().unwrap()), (StatusCode::OK, 0, gz.len().to_string().as_str()));
        // 3. Empty (204), unknown/wrong path (404 no-store), and out-of-grid (400).
        let (s, h, b) = get(&sets, "GET", &format!("{path}/12/2133/1441.pf1"), None).await;
        assert_eq!((s, &h[header::CACHE_CONTROL], b.len()), (StatusCode::NO_CONTENT, &HeaderValue::from_static(IMMUTABLE), 0));
        for u in ["/tiles/platforms/0123456789abcdef/12/2132/1441.pf1".into(), format!("{path}/13/2132/1441.pf1"), format!("{path}/12/2132/1441.pf2"), format!("{path}/12/2132/1441"), "/tiles/lines/x/12/1/1.ln1".into(), "/tiles/platforms".into(), format!("{path}/12/2132")] {
            let (s, h, b) = get(&sets, "GET", &u, None).await; assert_eq!((s, &h[header::CACHE_CONTROL], b.len()), (StatusCode::NOT_FOUND, &HeaderValue::from_static("no-store"), 0), "{u}");
        }
        for u in [format!("{path}/12/4096/1.pf1"), format!("{path}/12/1/-1.pf1"), format!("{path}/12/x/1.pf1"), format!("{path}/12/1/99999999999.pf1")] { assert_eq!(get(&sets, "GET", &u, None).await.0, StatusCode::BAD_REQUEST, "{u}"); }
        // 4. `Meta.tiles` bounds & `Accept-Encoding` parsing.
        let (ts, [w, so, e, n]) = (tile_set(&sets[0]), kante_tiles::tile_box(12, 2132, 1441));
        let b = ts.bounds.unwrap(); let (sw, ne) = (b.south_west.unwrap(), b.north_east.unwrap());
        assert!(ts.kind == "platforms" && ts.zoom == 12 && ts.format == "pf1" && ts.path.starts_with("/tiles/platforms/") && ts.path.len() == "/tiles/platforms/".len() + 16 && sw.lon_e7 as f64 <= w * 1e7 && sw.lat_e7 as f64 <= so * 1e7 && ne.lon_e7 as f64 >= e * 1e7 && ne.lat_e7 as f64 >= n * 1e7 && (ne.lon_e7 as f64 - e * 1e7) < 1.0 && (w * 1e7 - sw.lon_e7 as f64) < 1.0);
        for (hdr, enc, want) in [("gzip, deflate, br", "br", true), ("gzip, deflate, br", "gzip", true), ("gzip, deflate", "br", false), ("br;q=0, gzip", "br", false), ("br;q=0.5", "br", true), ("", "gzip", false), ("GZIP", "gzip", true), ("x-gzip-not", "gzip", false)] { assert_eq!(accepts(hdr, enc), want, "{hdr} / {enc}"); }
        drop(sets); // Drop mmap'd store before `Dir` removes the directory (required on Windows).
    }
}
