# Santiago (iOS)

Native SwiftUI iOS 26 client for Santiago de Claude using Apple `MapKit` and the hosted Kante engine over gRPC-Web (`SwiftProtobuf` is the sole external dependency).

Open `Santiago.xcodeproj` in Xcode 26 and run the **Santiago** scheme. The project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`cd apps/ios && xcodegen`).

## Structure

| Path | Role |
| --- | --- |
| `Santiago/Kante/` | gRPC-Web framing (`GrpcWeb.swift`), `KanteClient.swift`, `OwnServer.swift`, and generated `engine.pb.swift` |
| `Santiago/Model/` | Pure Foundation state & logic (`TransitModels.swift`, `Format.swift`, `ShareLink.swift`, `Storage.swift`, `I18n.swift`, `AppStore.swift`) |
| `Santiago/Views/` | SwiftUI + `MapKit` screens (`ContentView`, `MapScreen`, `SearchSheet`, `PlannerView`, `JourneyDetailView`, `BoardView`, `SavedSettingsView`, `DesignSystem`) |
| `Santiago/App/` | `@main` entry point and `CoreLocation` coordinator (`SantiagoApp.swift`) |
| `SantiagoTests/` | Logic and behavioral unit tests (all tagged `// LOGIC_TEST`) |
| `scripts/` | `check-strings.mjs`, `test-logic.sh`, `mac-tests.sh` |

## Testing

- String key check (any OS): `node apps/ios/scripts/check-strings.mjs`
- Pure Swift logic tests without a simulator (macOS / Linux): `apps/ios/scripts/test-logic.sh`
- Full macOS + iOS Simulator suite: `apps/ios/scripts/mac-tests.sh`

## Scope & Gaps

Compared to the web client, this lean native iOS client focuses on core Swiss public-transport planning, native `MapKit` route/stop/vehicle display, departure boards, live refresh, saved places/journeys, and cross-platform share links. Widgets, Share Extension, Live Activities, offline embedded engine, 3D station models, and AR camera are intentionally omitted.

Regenerate `Santiago/Kante/Generated/engine.pb.swift` after editing `engine/proto/kante/v1/engine.proto`:

```bash
cd engine/proto && ../../node_modules/.bin/buf generate --template ../../apps/ios/buf.gen.swift.yaml
```
