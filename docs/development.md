# Development

## Prerequisites

- **Web & tooling:** Node.js `>= 22.18` (`npm ci`)
- **Engine:** Rust stable toolchain (`cargo test --workspace`)
- **Android:** JDK 21 and Android SDK (`ANDROID_HOME`)
- **iOS:** Xcode on macOS for simulator tests (`apps/ios/scripts/mac-tests.sh`); pure logic tests run with `apps/ios/scripts/test-logic.sh`

## Common commands

```bash
# Web dev server, production build, type/layout checks, and tests
npm run dev
npm run build
npm run check
npm test

# Sync shared derived files (OwnServer.swift, line-colors.json) and format all languages
npm run shared
npm run format
npm run format:check

# Regenerate TypeScript and Python protobuf bindings from engine/proto/
npm run proto

# Rust engine tests and clippy
cd engine/rust && cargo test --workspace --locked && cargo clippy --workspace --all-targets --locked -- -D warnings

# Android unit/UI tests and release APK
cd apps/android && ./gradlew :app:testDebugUnitTest :app:assembleRelease
```

## Shared contracts

- **Server endpoint:** [shared/server.json](../shared/server.json)
- **API schema:** [engine/proto/kante/v1/engine.proto](../engine/proto/kante/v1/engine.proto)
- **Translations:** [shared/i18n/](../shared/i18n/de.json) (`de`, `fr`, `it`, English source keys)
- **Line colours:** [docs/line-colours.md](line-colours.md)
- **Shared trip links:** [docs/shared-trips.md](shared-trips.md)
