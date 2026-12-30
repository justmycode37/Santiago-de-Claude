# engine/proto

The engine's API, as one schema: [`kante/v1/engine.proto`](kante/v1/engine.proto). It is the source of truth for every
call the app and the scripts make to the engine; its header says the conventions (times, coordinates, errors).

Only `Engine.GetMeta` and `Engine.GetFormation` are registered with gRPC and gRPC-Web. `LocalEngine` describes the in-process methods for native and WebAssembly adapters. Registering a network route for any of them would expose private queries. The server test exercises both service paths.

## Code from the schema

| Language | Where | How it is made |
|---|---|---|
| Rust (the engine) | built with the engine, not checked in | `engine/rust/crates/server/build.rs`, at every `cargo build` (protox: no `protoc` needed) |
| TypeScript (the app, the tools) | `apps/web/src/gen/`, checked in | `npm run proto:ts`: protobuf-es through `buf generate` ([`buf.gen.yaml`](buf.gen.yaml)), then `engine_api.js` ([`tools/proto-enums.mts`](../../tools/proto-enums.mts)): the enums as plain objects, so the page can load them without the schema's descriptors (`apps/web/src/kante-api.ts` gives the page these and the types; code that needs a message's schema imports `engine_pb.js`) |
| Python (the scripts) | `engine/tools/pb/`, checked in | `npm run proto:py`: protoc 21 (grpcio-tools 1.51, through [uv](https://docs.astral.sh/uv/)), so that the code runs on Debian's python3-protobuf (3.21) as well as on newer ones |

`npm run proto` makes both checked-in sets. Change the schema, run it, and commit what it changed: CI
(`.github/workflows/engine.yml`) fails when the checked-in code is not what the schema makes.

The browser runs queries in a WebAssembly worker. [Python tools](../tools/kante_client.py) run a local Node process using the same program. Build it with `engine/client/build.sh`. Supply the current packed client directory or its site origin. Local requests can fetch release files and live overlays. Query protobufs stay in the local process or its pipe.

## Checks

```sh
npx buf lint engine/proto       # the schema's style (buf.yaml)
```

To try a call by hand against a running engine:

```sh
npx -y @bufbuild/buf@1.76.0 curl --schema engine/proto --protocol grpcweb \
  -d '{}' http://127.0.0.1:8080/kante.v1.Engine/GetMeta
kante probe --url http://127.0.0.1:8080 --meta      # what deploy/ reads: key=value lines
```
