# What lives where, and how we work

One shared engine, and an app of its own for each platform around it.

| Place | What it is |
| --- | --- |
| `apps/web/` | The website: `src/` (TypeScript), `styles/`, the pages, `scripts/` (its build), `tests/`, `icons/`, `demo/`, `preview/` and `profile-website/` (pages of their own). Built into `apps/web/dist/`. [More](development.md) |
| `apps/ios/` | The iPhone app, in Swift. [More](../apps/ios/README.md) |
| `apps/android/` | The Android app, in Kotlin. [More](../apps/android/README.md) |
| `engine/` | The journey planner all of them use, called Kante. `rust/`: its program, for the server, the browser, the iPhone and Android. `proto/`: its API, from which every app's code for it is made (`npm run proto`). `client/`: the browser's build. `scripts/`, `tools/`: its data and its checks. [More](../engine/README.md) |
| `shared/` | What the apps share, written once |
| `shared/map-glyphs.json` | The line drawings of the signs on the map, by name: the map's engine draws them |
| `shared/rail-tunnels.txt`, `shared/open-tracks.txt` | Switzerland's rail tunnels, and the tracks in the open right over one: [one crate](../engine/rust/crates/tunnel/src/lib.rs) finds by them where rides and vehicles are in a tunnel, and how deep |
| `shared/plan-flow.json` | Ordered planner events and which of them are accepted, for the three app adapters |
| `shared/search-aliases.json` | Shared search synonyms and multilingual forms |
| `shared/search-categories.json` | Search categories used by the Rust client |
| `shared/server.json` | The address of the one server all of them ask |
| `shared/i18n/` | The translations: German, French, Italian |
| `shared/fixtures/` | Files that tests of more than one app read |
| `shared/example-trips/` | The same trips for all three apps: what the engine answered, and what each app has to show of it. [More](../shared/example-trips/README.md) |
| `shared/example-fares/` | The same for what travelling costs: trips, and which ticket or travelcard is cheapest. [More](../shared/example-fares/README.md) |
| `shared/ar-cases/` | What the AR camera read on signs and vehicles, and what follows from it. [More](../shared/ar-cases/README.md) |
| `data/` | The files the apps show, made from open data. [More](../data/README.md) |
| `tools/` | Programs that make the data, and what runs the checks (`npm test`, `npm run check`); the website's tests are in `apps/web/tests/` |
| `deploy/` | How our server gets the engine. [More](../deploy/README.md) |
| `docs/` | Everything written about the apps; what concerns only one of them is in that app's folder |
| `.github/` | GitHub's checks, and the publishing of the website |

At the top are only the files that have to be there: `README.md`, `AGENTS.md`, `package.json`, `package-lock.json`, `.gitignore`, `.gitattributes`, `.git-blame-ignore-revs`, and the formatters' `biome.json` and `ruff.toml`.

In `data/`:

| Folder | What it holds |
| --- | --- |
| `data/map/` | The stations' buildings and the slopes of streets |
| `data/map-places/`, `data/places/` | The places on the map as tiles, and the lists they are made from |
| `data/stops/` | Platforms and stop edges |
| `data/stations3d/` | The stations in 3D |
| `data/bridges/`, `data/vehicles3d/` | Bridges and vehicles in 3D |
| `data/ski/`, `data/mtb/`, `data/explore/` | Ski areas, bike areas, and what Explore shows |
| `data/events/`, `data/event-images/` | The community events and their pictures |
| `data/stop-images/`, `data/models/` | What Scan and the AR camera recognise with |

## Working across platforms

[One engine](map-engine.md) is to draw the map of all three apps.

The [architecture and parity report](shared-logic.md) explains shared behavior and the remaining differences.
The public site and hosted engine follow `main`. Installed apps depend on stable asset URLs and compatible data formats.
Keep fixtures for old versions when those formats change.

`npm run check` verifies the layout, TypeScript and shared data. Run `npm test` for web,
`cargo test --workspace --locked --features kante-rules/bindings` in `engine/rust` for Rust and the generated contracts, and `./gradlew :app:testDebugUnitTest`
in `apps/android` for Android after [setup](../apps/android/README.md).
The [iOS tests](../apps/ios/docs/architecture.md#working-on-it) run on macOS.

GitHub runs all of it for a pull request, with the engine built in the faster settings of a test. `main` builds it as it is shipped, and keeps what it
built: a pull request then builds only what depends on the files it changed. So a check that is slow on one pull request may just be the first after a new Rust or `Cargo.lock`.

## Before the new layout

Until December 2026 the engine was in `kante/`, the apps in `ios/`, `android/` and `src/`, and the data in folders at the top. `git log --follow <file>` goes on across the move.

**A branch from before** takes the move in so (the script knows every old place; it is in the last commit before the move, `491dfc228`):

```sh
git fetch origin && git worktree add --detach ../layout-script 491dfc228
node ../layout-script/layout/carry.mjs . --next origin/main     # on your branch, with everything committed
```

It brings the last state before the move into your branch, moves your files too, and records the move as merged. After that `git merge origin/main` works as always. (The script is from when `next` was in use and calls it that; `--next origin/main` tells it where to look now.)

Files that git does not know (built programs, the engine's data, keys) stay in the old folders, where git goes on ignoring them. `node ../layout-script/layout/local.mjs .` moves them to the new ones, in any checkout from before. On Windows, stop Gradle first (`./gradlew --stop`): it holds its files.

**The archive** (old experiments, research notes, the pitch film; 193 MB, read by nothing) is no longer in the tree. It too is in that commit:

```sh
git show 491dfc228:archive/README.md               # what there is
git archive 491dfc228 archive/docs | tar -x        # takes a part of it out again
```
