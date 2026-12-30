//! Generates the gRPC service from `engine/proto` (tonic; protox compiles the `.proto` in Rust, so the build needs no
//! `protoc`). The code lands in OUT_DIR and is included by `src/grpc.rs`; its messages are those of `kante-answer`.

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
    let file = root.join("kante/v1/engine.proto");
    println!("cargo:rerun-if-changed={}", file.display());
    let mut fds = protox::compile([&file], [&root])?;
    // The local descriptor gives JS and tooling typed messages. It is not a network API.
    for file in &mut fds.file {
        file.service.retain(|svc| svc.name() == "Engine");
        for svc in &file.service {
            assert_eq!(svc.method.iter().map(|m| m.name()).collect::<Vec<_>>(), ["GetMeta", "GetFormation"]);
        }
    }
    // requests are decoded by grpc.rs's codec, which leaves out the numbers that are no numbers
    tonic_prost_build::configure()
        .build_client(false)
        .codec_path("crate::grpc::Codec")
        .extern_path(".kante.v1", "::kante_answer::pb")
        .compile_fds(fds)?;
    Ok(())
}
