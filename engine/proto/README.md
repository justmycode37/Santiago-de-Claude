# engine/proto

The engine's API, as one schema: [`kante/v1/engine.proto`](kante/v1/engine.proto). It is the source of truth for every
call the app and the scripts make to the engine; its header says the conventions (times, coordinates, errors).

The engine serves it over gRPC and gRPC-Web (for browsers) on its one port, beside the app's files.

## Code from the schema

| Language | Where | How it is made |
|---|---|---|
| Rust (the engine) | built with the engine, not checked in | `engine/rust/crates/server/build.rs`, at every `cargo build` (protox: no `protoc` needed) |
| TypeScript (the app, the tools) | `apps/web/src/gen/`, checked in | `npm run proto:ts`: protobuf-es through `buf generate` ([`buf.gen.yaml`](buf.gen.yaml)), then `engine_api.js` ([`tools/proto-enums.mts`](../../tools/proto-enums.mts)): the enums as plain objects, so the page can load them without the schema's descriptors (`apps/web/src/kante-api.ts` gives the page these and the types; code that needs a message's schema imports `engine_pb.js`) |
| Python (the scripts) | `engine/tools/pb/`, checked in | `npm run proto:py`: protoc 21 (grpcio-tools 1.51, through [uv](https://docs.astral.sh/uv/)), so that the code runs on Debian's python3-protobuf (3.21) as well as on newer ones |

`npm run proto` makes both checked-in sets. Change the schema, run it, and commit what it changed: CI
(`.github/workflows/engine.yml`) fails when the checked-in code is not what the schema makes.

The app calls the engine through `apps/web/src/engine.ts` (Connect, gRPC-Web, binary), with the types re-exported and the
app's helpers in `apps/web/src/kante-api.ts`. The Python scripts call it through
[`engine/tools/kante_client.py`](../tools/kante_client.py) (gRPC-Web over the standard library; the messages, or a
dict view for scripts that keep answers as JSON).

## Checks

```sh
npx buf lint engine/proto       # the schema's style (buf.yaml)
```

To try a call by hand against a running engine:

```sh
npx -y @bufbuild/buf@1.76.0 curl --schema engine/proto --protocol grpcweb \
  -d '{"q":"Bern"}' http://127.0.0.1:8080/kante.v1.Engine/Search
kante probe --url http://127.0.0.1:8080 --meta      # what deploy/ reads: key=value lines
```
