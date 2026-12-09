# Santiago (native iOS)

The Santiago de Claude app rewritten in Swift: SwiftUI, MapKit and the team's Kante engine over gRPC-Web.

Open `Santiago.xcodeproj` in Xcode 26 and run the **Santiago** scheme (iOS 18+). The project is generated from
`project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`xcodegen` in this folder); source folders are
synced, so new files in `Santiago/` need no project change.

| Folder | What it is |
|---|---|
| `Santiago/App` | Entry point, shared state, the sheet's navigation |
| `Santiago/Kante` | The engine client; `Generated/` is made from `kante/proto` (see below) |
| `Santiago/Core`, `Design` | Settings, location, places, the colour palette |
| `Santiago/Map`, `Search`, `Journey`, `Live`, `Addons`, `Settings`, `Onboarding`, `Station3D`, `AR` | The features |
| `SantiagoTests` | Unit tests |
| `docs` | Notes on single features ([AR camera](docs/ar.md)) |

Details of settings, add-ons, events, places, fares and language: [docs/settings-addons.md](docs/settings-addons.md). Live vehicles and
following a journey: [docs/live.md](docs/live.md).

Regenerate the engine's Swift code after a change to `kante/proto/kante/v1/engine.proto`:

```bash
cd kante/proto && ../../node_modules/.bin/buf generate --template ../../ios/buf.gen.swift.yaml
```
