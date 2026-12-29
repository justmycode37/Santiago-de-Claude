# Line colours

Swiss transit operator line colours are stored once in [apps/web/src/line-color-data.ts](../apps/web/src/line-color-data.ts) (`LINE_COLOR_DATA`), keyed by lowercase operator name and line number (`"RRGGBB"`, `"RRGGBB TTTTTT"` for explicit text colour, `"*"` for operator defaults, or `"COLOUR@HEADSIGN;HEADSIGN|..."` for multi-region line disambiguation).

- **Web:** imports `LINE_COLOR_DATA` directly.
- **Android:** Gradle extracts the JSON object into `assets/line-colors.json` at build time.
- **iOS & Engine:** `npm run shared` (`tools/shared.mts`) syncs the JSON copy at `engine/rust/crates/server/src/line-colors.json`, which Xcode bundles into the iOS app.
