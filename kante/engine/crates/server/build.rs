//! Generates the API's wire types and the gRPC service from `kante/proto` (prost and tonic; protox compiles the
//! `.proto` in Rust, so the build needs no `protoc`). The code lands in OUT_DIR and is included by `src/pb.rs`.

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
    let file = root.join("kante/v1/engine.proto");
    println!("cargo:rerun-if-changed={}", file.display());
    let fds = protox::compile([&file], [&root])?;
    // requests are decoded by grpc.rs's codec, which leaves out the numbers that are no numbers
    tonic_prost_build::configure().build_client(false).codec_path("crate::grpc::Codec").compile_fds(fds)?;
    Ok(())
}
