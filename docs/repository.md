# What lives where, and how we work

One shared engine, and an app of its own for each platform around it.

| Place | What it is |
| --- | --- |
| `apps/web/` | The website: `src/` (TypeScript), `styles/`, the pages, `scripts/` (its build), `tests/`, `icons/`, `demo/`, `preview/` and `profile-website/` (pages of their own). Built into `apps/web/dist/`. [More](development.md) |
| `apps/ios/` | The iPhone app, in Swift. [More](../apps/ios/README.md) |
| `apps/android/` | The Android app, in Kotlin. [More](../apps/android/README.md) |
| `engine/` | The journey planner all of them use, called Kante. `rust/`: its program, for the server, the browser, the iPhone and Android. `proto/`: its API, from which every app's code for it is made (`npm run proto`). `client/`: the browser's build. `scripts/`, `tools/`: its data and its checks. [More](../engine/README.md) |
| `shared/` | What the apps share, written once |
| `shared/server.json` | The address of the one server all of them ask |
| `shared/lines/` | Operators, tram aliases and the colours of line badges, maps and journey cards |
| `shared/catalogs/` | Place categories, map layers, languages and event listings used by the apps and their build scripts |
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
| `data/bridges/`, `data/landmarks3d/`, `data/vehicles3d/` | Bridges, landmarks and vehicles in 3D |
| `data/ski/`, `data/mtb/`, `data/explore/` | Ski areas, bike areas, and what Explore shows |
| `data/events/`, `data/event-images/` | The community events and their pictures |
| `data/stop-images/`, `data/models/` | What Scan and the AR camera recognise with |

## The rules

1. **`main` is the only truth.** Every branch starts from it and goes back into it by a pull request. Nothing is kept only on a branch. `main` is also what people use: the website is published from it, and the hosted engine follows it by itself. So a pull request is merged only when its tests have passed (rule 8) and no check on GitHub has failed because of it. (`next`, where December's work was gathered, is merged and no longer used.)
2. **Branches are short.** A few days, one thing each. Bring `main` in often.
3. **One engine.** How a journey is found or a delay is counted is written once, in `engine/`. An app asks; it does not work it out itself.
4. **Native screens.** Each app is built with what its platform gives. They share data and words, not screens.
5. **Written once.** What two apps need goes to `shared/` or `data/`. Where an app needs a copy in a form of its own, `npm run shared` writes it.
6. **Done means all three.** A change is finished when the website, the iPhone app and the Android app have it, or when the gap is written down: in the pull request, and in [android-parity.md](android-parity.md) or the [iPhone app's README](../apps/ios/README.md).
7. **Addresses stay.** Installed apps fetch files from the website by their address. A file may move here, never there.
8. **Tested on your own machine.** While writing, run the tests for the change. Follow the [merge checklist](#merge-checklist) before merging.
9. **Tested together, merged together.** Parts that build on each other become one branch on the newest `main`, get one full test, and are merged once. When `main` itself fails a test, that is repaired before anything else is merged.
10. **Finish before starting.** Nothing new while a part is open. A part is done when its old code is deleted, in all three apps. What stands still for ten minutes is looked at, and the cause is measured, not guessed.

`npm run check` fails when a file is in a place this page does not name (`tools/check-layout.mts`).

## Merge checklist

1. Test the affected parts together on current `main`. Run all their tests your machine supports. For iPhone changes on a Mac, run [`apps/ios/scripts/mac-tests.sh`](../apps/ios/docs/architecture.md#working-on-it). Otherwise say in the PR which tests could only run on GitHub. No other machine or SSH access is required.
2. Link the issue, describe any platform gaps (rule 6) and check the results for the latest commit. Fix failures caused by the PR. Anyone with write access can [retry a failed or cancelled run](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs) in Actions.
3. Merge once the applicable tests pass. The hosted Mac queue may finish later. Maintainers fix any later failure there or in `mac-tests.sh main` before the next merge.

| PR check | What starts it |
| --- | --- |
| [Layout and format](../.github/workflows/format.yml) | Every PR checks file locations and links. Formatters check changed source files, or all files when their configuration changes. |
| [Site build and tests](../tools/pr-checks.mts) | Web, shared data, engine and other build inputs. Tools, web tests and native files used by the checks run tests without a release build. |
| [Android tests and APK](../.github/workflows/android.yml) | Android, engine, shared inputs and the web packers and data used by the APK. |
| [iPhone logic and simulator](../.github/workflows/ios.yml) | iPhone, shared inputs used by iOS and the Rust crates listed in the workflow. |
| [Engine and schema](../.github/workflows/engine.yml) | Rust, protocol, clients, engine data, fixtures and deployment inputs. |

Markdown documentation alone needs only the layout and link checks. Files shipped as data, including model notices, still exercise their builds. Each workflow also runs for changes to its own definition.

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
