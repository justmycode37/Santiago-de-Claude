# What lives where, and how we work

One shared transit routing engine (`engine/`), and one lean native app for each platform around it.

| Place | What it is |
| --- | --- |
| `apps/web/` | The website PWA (`src/` TypeScript, `styles/app.css`, `index.html`, `scripts/`, `tests/`, `icons/`). Built into `apps/web/dist/`. [More](development.md) |
| `apps/ios/` | The iPhone app in SwiftUI + MapKit + SwiftProtobuf. [More](../apps/ios/README.md) |
| `apps/android/` | The Android app in Kotlin + Compose + MapLibre Native. [More](../apps/android/README.md) |
| `engine/` | The Kante routing engine: `rust/` (GTFS, OSM walk routing, McRAPTOR, route shapes, GTFS-RT/SIRI-ET live feeds, search, gRPC-Web server), `proto/` (`kante.v1.Engine` API schema), `scripts/`, `tools/`. [More](../engine/README.md) |
| `shared/` | Data written once and shared by all three apps |
| `shared/server.json` | Address of the hosted Kante engine server |
| `shared/i18n/` | German, French, and Italian UI translations (`de.json`, `fr.json`, `it.json`) |
| `shared/fixtures/` | Cross-platform test fixtures (shared trip link vectors) |
| `tools/` | Checks, test runner, formatter, proto enum helper, and shared-copy sync (`npm run check`, `npm test`, `npm run format`, `npm run shared`) |
| `deploy/` | Server deployment and readiness check scripts. [More](../deploy/README.md) |
| `docs/` | Repository-wide documentation |
| `.github/` | GitHub Actions checks and Pages deploy |

At the top are only the files that have to be there: `README.md`, `AGENTS.md`, `package.json`, `package-lock.json`, `.gitignore`, `.gitattributes`, `.git-blame-ignore-revs`, and the formatters' `biome.json` and `ruff.toml`.

## The rules

1. **`main` is the only truth.** Every branch starts from it and merges by pull request once checks pass.
2. **Branches are short.** One focused scope per branch; keep `main` up to date.
3. **One engine.** Journey planning, real-time matching, walking routes, and search live in `engine/`.
4. **Native screens.** Each app uses its platform's native UI stack while sharing the Kante protobuf API, translations, and trip link format.
5. **Written once.** Shared server config, translations, and fixtures live in `shared/`. Derived copies are kept in sync by `npm run shared`.
6. **Done means all three.** Keep Web, iOS, and Android aligned, or document any platform gap in the pull request.
7. **Tested on your own machine.** Run the tests available on your machine before opening a PR. iPhone simulator tests need a Mac (`apps/ios/scripts/mac-tests.sh`); when working without one, note that in the pull request.
8. **Layout checked automatically.** `npm run check` runs `tools/check-layout.mts` to verify folder placement, workflow `paths:`, `.gitattributes` globs, and Markdown links.
