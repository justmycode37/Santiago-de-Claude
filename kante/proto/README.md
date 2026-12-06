# kante/proto

The engine's API, as one schema: [`kante/v1/engine.proto`](kante/v1/engine.proto). It is the source of truth for every
call the app and the scripts make to the engine; its header says the conventions (times, coordinates, errors).

The engine serves it over gRPC and gRPC-Web (for browsers) on its one port, beside the app's files.

## Code from the schema

| Language | Where | How it is made |
|---|---|---|
| Rust (the engine) | built with the engine, not checked in | `kante/engine/crates/server/build.rs`, at every `cargo build` (protox: no `protoc` needed) |

## Checks

```sh
npx -y @bufbuild/buf@1.76.0 lint kante/proto       # the schema's style (buf.yaml)
```

To try a call by hand against a running engine:

```sh
npx -y @bufbuild/buf@1.76.0 curl --schema kante/proto --protocol grpcweb \
  -d '{"q":"Bern"}' http://127.0.0.1:8080/kante.v1.Engine/Search
kante probe --url http://127.0.0.1:8080 --meta      # what deploy/ reads: key=value lines
```
