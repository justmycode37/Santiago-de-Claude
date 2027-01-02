//! Generates the API's wire types from `engine/proto` (protox compiles the `.proto` in Rust, so the build needs no
//! `protoc`). The code lands in OUT_DIR and is included by `src/lib.rs`; the server adds the gRPC service.

use flate2::{write::DeflateEncoder, Compression};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Write;
use std::path::PathBuf;

#[path = "src/station_model.rs"]
mod station_model;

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

// Embed only routing models. Loading a graph must not identify a passenger’s transfer to a server.
fn stations() -> Result<(), Box<dyn std::error::Error>> {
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
    for name in stations.values().collect::<BTreeSet<_>>() {
        if name.is_empty() || !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return Err("invalid station model name".into());
        }
        let data = read(name).map_err(|e| format!("read {name}.js: {e}"))?;
        let mut compressed = DeflateEncoder::new(fs::File::create(out.join(name))?, Compression::best());
        let model = station_model::Model::read(name, &data)?;
        compressed.write_all(&bincode::serialize(&model)?)?;
        compressed.finish()?;
        entries.push_str(&format!("(\"{name}\", include_bytes!(\"{name}\")),\n"));
    }
    fs::write(out.join("stations.rs"), entries + "];")?;
    Ok(())
}
