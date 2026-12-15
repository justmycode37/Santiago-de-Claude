//! The app's static tiles (kante/docs/ARCHITECTURE.md, "kante-tiles"; docs/engine-contract.md, "Platform tiles"): the build step that writes
//! them (`kante build`'s `tiles`), and the engine serving them as files.
//!
//! `GET <path>/<z>/<x>/<y>.<format>` (and `HEAD`), `path` being `/tiles/<kind>/<hash>` as `Meta.tiles` lists it:
//!
//! - **200** with the tile, brotli- or gzip-compressed as the client accepts (compressed by the build, not per
//!   request), as it is otherwise; `Cache-Control: public, max-age=31536000, immutable`: nothing under a path ever
//!   changes, the hash names the content.
//! - **204** for an empty tile of the set (cached as long: it stays empty under that path).
//! - **404** with `Cache-Control: no-store` for a path this engine does not serve: another hash (a set an older
//!   build made, asked for by an app that read an older `Meta`), another zoom or format, a kind it has not got. The
//!   app then reads `GetMeta` again and takes the path it lists now; what it kept of the old set was right for that
//!   set and may be dropped.
//! - **400** for an x or y that is not a tile of the grid at the set's zoom, or not a number.
//!
//! CORS and `server-timing` are the API's (the layers round the whole router). The stores are mapped files
//! (`kante_tiles::Store`): serving holds nothing on the heap sized by the network.

use crate::manifest::{self, Check, Manifest};
use crate::pb;
use anyhow::Result;
use axum::body::Body;
use axum::extract::Path as UrlPath;
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use kante_core::{io, LinkData, Timetable, LINKS_SCHEMA, TIMETABLE_SCHEMA};
use kante_tiles::{platforms, Store};
use std::path::Path;
use std::sync::{Arc, OnceLock};

/// The build step: the `platforms` set from `timetable.bin`, with the floors of `links.bin` where it is usable and
/// made for this timetable.
pub fn build(m: &Manifest, built: &Path) -> Result<()> {
    let tt: Timetable = io::load(&built.join(manifest::TIMETABLE), TIMETABLE_SCHEMA)?;
    let links = match m.check_file(manifest::LINKS) {
        Check::Stale(why) => {
            eprintln!("   {why}: the tiles say no floors");
            None
        }
        _ => match io::load::<LinkData>(&built.join(manifest::LINKS), LINKS_SCHEMA) {
            Ok(l) if l.links.len() == tt.stops.len() && l.timetable == tt.stops_fingerprint() => Some(l),
            Ok(_) => {
                eprintln!("   links.bin was made for other boarding points: the tiles say no floors");
                None
            }
            Err(e) => {
                eprintln!("   warning: {e:#}: the tiles say no floors");
                None
            }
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

/// The sets this engine serves (set once, by [`open`]): `Meta.tiles` lists them.
static SERVED: OnceLock<Arc<Vec<Store>>> = OnceLock::new();

/// The tile sets in `<data>/built` that belong to the caches the engine loaded (the build's manifest, as the server
/// reads it): those are served and listed. A missing or stale one is said and left out (the app then keeps its own
/// files).
pub fn open(data: &Path) -> Arc<Vec<Store>> {
    let built = data.join("built");
    let mut sets = Vec::new();
    match Manifest::read(&built).check_file(manifest::PLATFORM_TILES) {
        Check::Stale(why) => eprintln!("  no platform tiles: {why} (run `kante build`)"),
        _ => match Store::open(&built.join(manifest::PLATFORM_TILES)) {
            Ok(s) => {
                eprintln!("  platform tiles: {} tiles at {}", s.len(), s.head().path());
                sets.push(s);
            }
            Err(e) => eprintln!("  no platform tiles: {e:#}"),
        },
    }
    let sets = Arc::new(sets);
    let _ = SERVED.set(sets.clone());
    sets
}

/// `Meta.tiles`: the sets served that have a tile.
pub fn listed() -> Vec<pb::TileSet> {
    SERVED.get().map_or_else(Vec::new, |sets| sets.iter().filter(|s| !s.is_empty()).map(tile_set).collect())
}

fn tile_set(s: &Store) -> pb::TileSet {
    let h = s.head();
    let [w, so, e, n] = h.bounds;
    pb::TileSet {
        kind: h.kind.clone(),
        path: h.path(),
        zoom: h.zoom as u32,
        format: h.format.clone(),
        bounds: Some(pb::BBox { south_west: Some(pb::Coord { lat_e7: so, lon_e7: w }), north_east: Some(pb::Coord { lat_e7: n, lon_e7: e }) }),
    }
}

/// The tiles' routes. Anything else under `/tiles/` is a 404 (not the app's page).
pub fn router(sets: Arc<Vec<Store>>) -> axum::Router {
    let get = move |UrlPath(rest): UrlPath<String>, headers: HeaderMap| {
        let sets = sets.clone();
        async move {
            match rest.split('/').collect::<Vec<_>>()[..] {
                [kind, hash, z, x, file] => tile(&sets, kind, hash, z, x, file, &headers),
                _ => not_here(),
            }
        }
    };
    let other = || async { not_here() };
    axum::Router::new().route("/tiles/{*rest}", axum::routing::get(get).fallback(other)).route("/tiles", axum::routing::any(other))
}

const IMMUTABLE: &str = "public, max-age=31536000, immutable";

fn not_here() -> Response {
    (StatusCode::NOT_FOUND, [(header::CACHE_CONTROL, "no-store")]).into_response()
}

fn tile(sets: &[Store], kind: &str, hash: &str, z: &str, x: &str, file: &str, headers: &HeaderMap) -> Response {
    let Some(set) = sets.iter().find(|s| s.head().kind == kind && s.head().hash == hash) else {
        return not_here();
    };
    let h = set.head();
    let Some((y, format)) = file.split_once('.') else {
        return not_here();
    };
    if format != h.format {
        return not_here();
    }
    let (Ok(z), Ok(x), Ok(y)) = (z.parse::<u8>(), x.parse::<u64>(), y.parse::<u64>()) else {
        return StatusCode::BAD_REQUEST.into_response();
    };
    if z != h.zoom {
        return not_here();
    }
    if !kante_tiles::in_grid(z, x, y) {
        return StatusCode::BAD_REQUEST.into_response();
    }
    let Some(t) = set.get(x as u32, y as u32) else {
        return (StatusCode::NO_CONTENT, [(header::CACHE_CONTROL, IMMUTABLE)]).into_response();
    };
    let accept = headers.get(header::ACCEPT_ENCODING).and_then(|v| v.to_str().ok()).unwrap_or("");
    let (bytes, coding) = if accepts(accept, "br") {
        (t.brotli, Some("br"))
    } else if accepts(accept, "gzip") {
        (t.gzip, Some("gzip"))
    } else {
        (t.raw, None)
    };
    let mut res = Response::new(Body::from(bytes.to_vec()));
    let hd = res.headers_mut();
    hd.insert(header::CONTENT_TYPE, HeaderValue::from_static("application/x-protobuf"));
    hd.insert(header::CACHE_CONTROL, HeaderValue::from_static(IMMUTABLE));
    hd.insert(header::VARY, HeaderValue::from_static("accept-encoding"));
    hd.insert(header::CONTENT_LENGTH, HeaderValue::from(bytes.len()));
    if let Some(c) = coding {
        // (the compression layer leaves an answer that has an encoding as it is)
        hd.insert(header::CONTENT_ENCODING, HeaderValue::from_static(c));
    }
    res
}

/// Whether an `Accept-Encoding` takes `coding` (named, with no `q=0`).
fn accepts(header: &str, coding: &str) -> bool {
    header.split(',').any(|part| {
        let mut it = part.split(';');
        it.next().is_some_and(|name| name.trim().eq_ignore_ascii_case(coding))
            && it.all(|p| p.trim().strip_prefix("q=").is_none_or(|q| q.trim().parse::<f32>().is_ok_and(|q| q > 0.0)))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::{geo::LatLon, timetable::{Mode, Precision, QuayAccess, Station, Stop, StopPattern}};
    use prost::Message;
    use tower::ServiceExt;

    struct Dir(std::path::PathBuf);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn store(name: &str) -> (Dir, Arc<Vec<Store>>) {
        let mut tt = Timetable::default();
        for (id, label, lat, lon, compass, precision) in [
            ("ch:1:sloid:7000:3:5", "5", 46.94897, 7.43800, 250, Precision::Edge),
            ("ch:1:sloid:7000", "", 46.948832, 7.439131, -1, Precision::Station),
        ] {
            let (gi, lb, sc) = (tt.push_meta_str(id), tt.push_meta_str(label), tt.push_meta_str("AB"));
            tt.stops.push(Stop { gtfs_id: gi, sloid: gi, station: 0, pos: LatLon::from_deg(lat, lon), label: lb, sectors: sc, precision, compass, access: QuayAccess::Unknown, modes: Mode::Rail.bit(), pad: [0; 2] });
        }
        let (gi, nm) = (tt.push_meta_str("Parentch:1:sloid:7000"), tt.push_meta_str("Bern"));
        tt.stations.push(Station { gtfs_id: gi, name: nm, pos: LatLon::from_deg(46.948832, 7.439131), didok: 8507000, weight: 0, modes: 0, pad: 0 });
        tt.set_station_stops(&[vec![0, 1]]);
        tt.stop_patterns = vec![StopPattern::new(0, 0), StopPattern::new(0, 1)].into();
        tt.stop_pattern_off = vec![0u32, 1, 2].into();
        let d = Dir(std::env::temp_dir().join(format!("kante-srv-tiles-{name}-{}", std::process::id())));
        let _ = std::fs::remove_dir_all(&d.0);
        std::fs::create_dir_all(&d.0).unwrap();
        platforms::build(&tt, &|s| (s == 0).then_some(-2.0), &d.0.join("p.tiles"), 5).unwrap();
        let s = Store::open(&d.0.join("p.tiles")).unwrap();
        (d, Arc::new(vec![s]))
    }

    async fn get(sets: &Arc<Vec<Store>>, method: &str, uri: &str, accept: Option<&str>) -> (StatusCode, HeaderMap, Vec<u8>) {
        let mut req = axum::http::Request::builder().method(method).uri(uri);
        if let Some(a) = accept {
            req = req.header("accept-encoding", a);
        }
        let (parts, body) = router(sets.clone()).oneshot(req.body(Body::empty()).unwrap()).await.unwrap().into_parts();
        (parts.status, parts.headers, http_body_util::BodyExt::collect(body).await.unwrap().to_bytes().to_vec())
    }

    /// A served tile, as a client reads it with engine.proto's `PlatformTile`.
    #[tokio::test]
    async fn a_tile_as_the_schema_reads_it() {
        let (_d, sets) = store("schema");
        let path = sets[0].head().path();
        let url = format!("{path}/12/2132/1441.pf1");
        let (s, h, raw) = get(&sets, "GET", &url, None).await;
        assert_eq!((s, &h[header::CACHE_CONTROL], &h[header::CONTENT_TYPE], h.get(header::CONTENT_ENCODING).is_none()), (StatusCode::OK, &HeaderValue::from_static(IMMUTABLE), &HeaderValue::from_static("application/x-protobuf"), true));
        let t = pb::PlatformTile::decode(&raw[..]).unwrap();
        let st = &t.stations[0];
        assert_eq!((t.stations.len(), st.id.as_str(), st.name.as_str(), st.pos.map(|p| (p.lat_e7, p.lon_e7))), (1, "st:Parentch:1:sloid:7000", "Bern", Some((469_488_320, 74_391_310))));
        assert_eq!((st.modes().collect::<Vec<_>>(), st.edges[1].modes().collect::<Vec<_>>()), (vec![pb::Mode::Rail], vec![pb::Mode::Rail]));
        let q: Vec<_> = st.edges.iter().map(|q| (q.id.as_str(), q.label.as_str(), q.sectors.as_str(), q.bearing, q.level, q.precision(), q.source.as_str())).collect();
        assert_eq!(q, vec![("ch:1:sloid:7000", "", "AB", None, None, pb::QuayPrecision::Station, ""), ("ch:1:sloid:7000:3:5", "5", "AB", Some(250.0), Some(-2.0), pb::QuayPrecision::Edge, "")]);
        // the registry id, written out even where it is the id (the app's reader: empty is none)
        assert!(st.edges.iter().all(|q| q.sloid == q.id));
        drop(sets);
    }

    #[tokio::test]
    async fn compressed_as_the_client_takes_it() {
        use std::io::Read;
        let (_d, sets) = store("compressed");
        let path = sets[0].head().path();
        let url = format!("{path}/12/2132/1441.pf1");
        let (_, _, raw) = get(&sets, "GET", &url, None).await;
        let (s, h, br) = get(&sets, "GET", &url, Some("gzip, deflate, br, zstd")).await;
        assert_eq!((s, &h[header::CONTENT_ENCODING], &h[header::VARY]), (StatusCode::OK, &HeaderValue::from_static("br"), &HeaderValue::from_static("accept-encoding")));
        let mut un = Vec::new();
        brotli::Decompressor::new(&br[..], 4096).read_to_end(&mut un).unwrap();
        assert_eq!(un, raw);
        let (_, h, gz) = get(&sets, "GET", &url, Some("gzip, br;q=0")).await;
        assert_eq!((&h[header::CONTENT_ENCODING], h[header::CONTENT_LENGTH].to_str().unwrap()), (&HeaderValue::from_static("gzip"), gz.len().to_string().as_str()));
        un.clear();
        flate2::read::GzDecoder::new(&gz[..]).read_to_end(&mut un).unwrap();
        assert_eq!(un, raw);
        // HEAD: the headers, no body
        let (s, h, body) = get(&sets, "HEAD", &url, Some("gzip")).await;
        assert_eq!((s, body.len(), h[header::CONTENT_LENGTH].to_str().unwrap()), (StatusCode::OK, 0, gz.len().to_string().as_str()));
        drop(sets);
    }

    #[tokio::test]
    async fn empty_unknown_and_wrong() {
        let (_d, sets) = store("codes");
        let path = sets[0].head().path();
        // an empty tile of the set
        let (s, h, b) = get(&sets, "GET", &format!("{path}/12/2133/1441.pf1"), None).await;
        assert_eq!((s, &h[header::CACHE_CONTROL], b.len()), (StatusCode::NO_CONTENT, &HeaderValue::from_static(IMMUTABLE), 0));
        // a set this engine has not got (an older build's), another zoom or format, a kind it has not got
        for u in ["/tiles/platforms/0123456789abcdef/12/2132/1441.pf1".into(), format!("{path}/13/2132/1441.pf1"), format!("{path}/12/2132/1441.pf2"), format!("{path}/12/2132/1441"), "/tiles/lines/x/12/1/1.ln1".into(), "/tiles/platforms".into(), format!("{path}/12/2132")] {
            let (s, h, b) = get(&sets, "GET", &u, None).await;
            assert_eq!((s, &h[header::CACHE_CONTROL], b.len()), (StatusCode::NOT_FOUND, &HeaderValue::from_static("no-store"), 0), "{u}");
        }
        // not a tile of the grid
        for u in [format!("{path}/12/4096/1.pf1"), format!("{path}/12/1/-1.pf1"), format!("{path}/12/x/1.pf1"), format!("{path}/12/1/99999999999.pf1")] {
            assert_eq!(get(&sets, "GET", &u, None).await.0, StatusCode::BAD_REQUEST, "{u}");
        }
        drop(sets);
    }

    #[test]
    fn accept_encoding() {
        assert!(accepts("gzip, deflate, br", "br"));
        assert!(accepts("gzip, deflate, br", "gzip"));
        assert!(!accepts("gzip, deflate", "br"));
        assert!(!accepts("br;q=0, gzip", "br"));
        assert!(accepts("br;q=0.5", "br"));
        assert!(!accepts("", "gzip"));
        assert!(accepts("GZIP", "gzip"));
        assert!(!accepts("x-gzip-not", "gzip"));
    }

    #[test]
    fn meta_lists_a_set_with_its_bounds() {
        let (_d, sets) = store("meta");
        let ts = tile_set(&sets[0]);
        assert_eq!((ts.kind.as_str(), ts.zoom, ts.format.as_str()), ("platforms", 12, "pf1"));
        assert!(ts.path.starts_with("/tiles/platforms/") && ts.path.len() == "/tiles/platforms/".len() + 16);
        let ([w, so, e, n], b) = (kante_tiles::tile_box(12, 2132, 1441), ts.bounds.unwrap());
        let (sw, ne) = (b.south_west.unwrap(), b.north_east.unwrap());
        assert!(sw.lon_e7 as f64 <= w * 1e7 && sw.lat_e7 as f64 <= so * 1e7 && ne.lon_e7 as f64 >= e * 1e7 && ne.lat_e7 as f64 >= n * 1e7 && (ne.lon_e7 as f64 - e * 1e7) < 1.0 && (w * 1e7 - sw.lon_e7 as f64) < 1.0);
        // Drop the mmap'd store before `Dir` removes the directory (required on Windows).
        drop(sets);
    }
}
