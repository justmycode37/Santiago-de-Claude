# Santiago (native iOS)

The Santiago de Claude app rewritten in Swift: SwiftUI, swisstopo's map drawn by MapLibre, and the team's Kante engine over gRPC-Web.

Open `Santiago.xcodeproj` in Xcode 26 and run the **Santiago** scheme (iOS 26 or later). The project is generated from
`project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`xcodegen` in this folder); source folders are
synced, so new files in `Santiago/` need no project change. Run `scripts/build-engine.sh` before building a release.
Debug builds warn when [the engine](docs/engine.md) is missing. The watch app is inside, so Xcode needs the watchOS platform:
`xcodebuild -downloadPlatform watchOS`.

| Folder | What it is |
|---|---|
| `Santiago/App` | Entry point, shared state, the frame with the pages, tabs and side menu ([layout](docs/layout.md)) |
| `Santiago/Kante`, `KanteEngine` | The engine: its client (`Generated/` is made from `engine/proto`, see below), and [the engine in the app itself](docs/engine.md) |
| `Santiago/Core`, `Design` | Settings, location, places, the colour palette |
| `Santiago/Now`, `Explore`, `Map`, `Search`, `Journey`, `Live`, `Addons`, `Settings`, `Onboarding`, `Station3D`, `AR` | The features |
| `Santiago/Outside`, `SantiagoShared`, `SantiagoWidgets`, `SantiagoShare` | What stands outside the app: links, Siri, widgets, controls, the share sheet |
| `SantiagoWatch`, `SantiagoWatchWidgets` | The [Apple Watch](docs/watch.md) app and its complications |
| `SantiagoTests` | Unit tests |
| `docs` | One page per feature: [search](docs/search.md), [journeys](docs/journeys.md), [live tracking](docs/live.md), [settings, language, privacy](docs/settings.md), [add-ons, events, fares](docs/addons.md), [the tour](docs/tour.md), [3D stations](docs/station3d.md), [AR camera](docs/ar.md), [widgets, Siri, sharing, links](docs/outside.md) |

Checks without the iOS Simulator: `scripts/typecheck.sh` compiles the app for it, and `scripts/test-logic.sh` runs
the unit tests of its logic on the Mac (it needs Rust too). With the
simulator installed: `xcodebuild -scheme Santiago test`.

Regenerate the engine's Swift code after a change to `engine/proto/kante/v1/engine.proto`:

```bash
cd engine/proto && ../../node_modules/.bin/buf generate --template ../../apps/ios/buf.gen.swift.yaml
```
