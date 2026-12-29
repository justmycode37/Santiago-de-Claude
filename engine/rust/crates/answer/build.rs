//! Generates the API's wire types from `engine/proto` (protox compiles the `.proto` in Rust, so the build needs no
//! `protoc`). The code lands in OUT_DIR and is included by `src/lib.rs`; the server adds the gRPC service.

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
    let file = root.join("kante/v1/engine.proto");
    println!("cargo:rerun-if-changed={}", file.display());
    // Don't reserve space for two platform records on every unmeasured change.
    prost_build::Config::new()
        .boxed(".kante.v1.SaidChange.station_walk")
        .compile_fds(protox::compile([&file], [&root])?)?;
    Ok(())
}
