//! Generates the API's wire types from `engine/proto` (protox compiles the `.proto` in Rust, so the build needs no
//! `protoc`). The code lands in OUT_DIR and is included by `src/lib.rs`; the server adds the gRPC service.

use flate2::{write::DeflateEncoder, Compression};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Write;
use std::path::PathBuf;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
    let file = root.join("kante/v1/engine.proto");
    println!("cargo:rerun-if-changed={}", file.display());
    // Don't reserve space for two platform records on every unmeasured change.
    prost_build::Config::new()
        .boxed(".kante.v1.SaidChange.station_walk")
        .compile_fds(protox::compile([&file], [&root])?)?;
    stations()
}

// Embed pre-compiled binary routing models (no 3D viewer meshes or runtime JSON parsing).
// Loading a graph must not identify a passenger’s transfer to a server.
fn stations() -> Result<(), Box<dyn std::error::Error>> {
    use serde_json::Value;
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
    let out = PathBuf::from(std::env::var_os("OUT_DIR").unwrap());
    let read = |name: &str| {
        let path = root.join(format!("{name}.js"));
        println!("cargo:rerun-if-changed={}", path.display());
        fs::read_to_string(path)
    };
    let index = read("index")?;
    let (_, json) = index.split_once("window.STATION3D_INDEX = ").ok_or("missing station index")?;
    let stations: BTreeMap<String, String> = serde_json::from_str(json.trim().trim_end_matches(';'))?;
    if stations.is_empty() {
        return Err("empty station index".into());
    }
    let mut entries = String::from("const INDEX: &[(&str, &str)] = &[\n");
    for (uic, key) in &stations {
        entries.push_str(&format!("({uic:?}, {key:?}),\n"));
    }
    entries.push_str("];\nconst MODELS: &[(&str, &[u8])] = &[\n");
    let put_u32 = |o: &mut Vec<u8>, mut v: u32| {
        while v >= 0x80 {
            o.push((v as u8) | 0x80);
            v >>= 7;
        }
        o.push(v as u8);
    };
    let put_str = |o: &mut Vec<u8>, s: &str| {
        put_u32(o, s.len() as u32);
        o.extend_from_slice(s.as_bytes());
    };
    for name in stations.values().collect::<BTreeSet<_>>() {
        if name.is_empty() || !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return Err("invalid station model name".into());
        }
        let data = read(name).map_err(|e| format!("read {name}.js: {e}"))?;
        let m = kante_ways::file::payload(&data)
            .and_then(|v| kante_ways::file::model(v, name))
            .map_err(|e| format!("parse {name}.js: {e}"))?;
        let origin: [f64; 2] = serde_json::from_value(m["origin"].clone())?;
        let mut tracks: BTreeMap<(String, String), Option<usize>> = BTreeMap::new();
        let stops = m["stops"].as_array().ok_or("missing stops")?;
        for (i, s) in stops.iter().enumerate() {
            let (Some(uic), Some(label)) = (s["uic"].as_str(), s["ref"].as_str()) else { continue };
            if s["mode"] == "train" && !label.is_empty() && label.bytes().all(|c| c.is_ascii_digit()) {
                tracks.entry((uic.into(), label.into())).and_modify(|p| *p = None).or_insert(Some(i));
            }
        }
        for area in m["areas"].as_array().into_iter().flatten().filter(|a| a["kind"] == "platform") {
            let Some([a, b]) = area["refs"].as_array().map(Vec::as_slice) else { continue };
            let (Some(a), Some(b)) = (a.as_str(), b.as_str()) else { continue };
            for uic in m["uics"].as_array().into_iter().flatten().filter_map(Value::as_str) {
                let open = |label: &str| {
                    tracks.get(&(uic.into(), label.into())).copied().flatten().filter(|&i| stops[i]["closed"].is_null())
                };
                if let (Some(i), Some(_)) = (open(a), open(b)) {
                    tracks.insert((uic.into(), format!("{a}/{b}")), Some(i));
                }
            }
        }
        let graph = kante_ways::Station::new(&m).map_err(|e| format!("station {name}: {e}"))?;
        if !graph.has_complete_edges() {
            return Err(format!("station {name}: missing or invalid station edges").into());
        }
        let gbin = graph.encode_bin();
        let mut buf = Vec::with_capacity(64 + gbin.len());
        buf.extend_from_slice(&origin[0].to_le_bytes());
        buf.extend_from_slice(&origin[1].to_le_bytes());
        put_u32(&mut buf, tracks.len() as u32);
        for ((uic, label), idx) in &tracks {
            put_str(&mut buf, uic);
            put_str(&mut buf, label);
            put_u32(&mut buf, idx.map_or(u32::MAX, |i| i as u32));
        }
        buf.extend_from_slice(&gbin);
        let mut compressed = DeflateEncoder::new(fs::File::create(out.join(name))?, Compression::best());
        compressed.write_all(&buf)?;
        compressed.finish()?;
        entries.push_str(&format!("(\"{name}\", include_bytes!(\"{name}\")),\n"));
    }
    fs::write(out.join("stations.rs"), entries + "];")?;
    Ok(())
}
