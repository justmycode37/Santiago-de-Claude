//! Generates the API's messages from `kante/proto` (prost; protox compiles the `.proto` in Rust, so the build needs
//! no `protoc`). The code lands in OUT_DIR and is included by `src/lib.rs`. The gRPC service is the server's
//! (`kante-server`'s build.rs), made over these messages.

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
    let file = root.join("kante/v1/engine.proto");
    println!("cargo:rerun-if-changed={}", file.display());
    let fds = protox::compile([&file], [&root])?;
    prost_build::Config::new().compile_fds(fds)?;
    Ok(())
}
