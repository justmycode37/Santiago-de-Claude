# Santiago (native iOS)

Santiago uses SwiftUI. The shared Rust engine runs on the iPhone and draws its map, flat and in 3D, from swisstopo's data. Only service metadata and train formations use the engine’s gRPC-Web API.

Install Xcode 26, [Rust](https://rustup.rs) and Node.js 24 with npm. From `apps/ios`, run
`scripts/build-engine.sh` before opening `Santiago.xcodeproj`. This generates the Swift messages and builds
[the Rust library](docs/engine.md) required by the app and both extensions. Run the **Santiago** scheme on
iOS 26 or later. [XcodeGen](https://github.com/yonaskolb/XcodeGen) regenerates the project from `project.yml`
with `scripts/dev.sh gen`. Xcode discovers Swift files in the synced source folders automatically.

| Folder | What it is |
|---|---|
| `Santiago/App` | Entry point, shared state, the frame with the pages, tabs and side menu ([layout](docs/layout.md)) |
| `Santiago/Kante`, `KanteEngine` | The engine: its client (`Generated/` is made from `engine/proto`, see below), and [the engine in the app itself](docs/engine.md) |
| `Santiago/Core`, `Design` | Settings, location, places, the colour palette |
| `Santiago/Now`, `Explore`, `Map`, `Search`, `Journey`, `Live`, `Addons`, `Settings`, `Onboarding`, `Station3D`, `AR` | The features |
| `Santiago/Outside`, `SantiagoShared`, `SantiagoWidgets`, `SantiagoShare` | What stands outside the app: links, Siri, widgets, controls, the share sheet |
| `SantiagoTests` | Unit tests |
| `docs` | One page per feature: [search](docs/search.md), [journeys](docs/journeys.md), [live tracking](docs/live.md), [settings, language, privacy](docs/settings.md), [add-ons, events, fares](docs/addons.md), [the tour](docs/tour.md), [3D stations](docs/station3d.md), [AR camera](docs/ar.md), [widgets, Siri, sharing, links](docs/outside.md) |

## Building and testing

No test needs a simulator. `scripts/test-logic.sh` runs what needs no app, `scripts/test-app.sh` the rest in the app built for macOS
([how](docs/architecture.md#working-on-it), and [what that does not see](../../docs/no-simulator.md)).
`scripts/dev.sh build` compiles for the iPhone's simulator, which `scripts/dev.sh shot` takes pictures in; `scripts/typecheck.sh` compiles
the sources without its runtime.

## Swift messages

The build scripts, type check and logic tests run [the generator](scripts/generate-proto.mjs) before source
discovery. It converts [the engine schema](../../engine/proto/kante/v1/engine.proto) into
`Santiago/Kante/Generated/engine.pb.swift`. Git ignores the output. After a schema change, run
`scripts/build-engine.sh` again before building directly in Xcode. To generate just the messages, run
`node scripts/generate-proto.mjs`.

Generation runs locally. Buf reads the schema on this machine and invokes `protoc-gen-swift` with
[the checked-in options](buf.gen.swift.yaml). The script uses the Buf version pinned in the root
`package.json` from `node_modules`, your PATH or the npm cache. On first use, npm can download that
version. If the Swift plugin on PATH does not match SwiftProtobuf in `Package.resolved`, the script
builds the pinned revision in isolation and caches the executable under `~/Library/Caches/Santiago`.
For an existing custom toolchain, set `PROTOC_GEN_SWIFT` to the executable path to override this pin.
