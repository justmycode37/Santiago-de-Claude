# The Rust client

Android and iOS link the native library. The browser and Node tools run the Rust engine compiled to WebAssembly. All three apps run transit queries in a [session](../rust/crates/client/src/session.rs). Only metadata and train formations have network RPCs.

Build the browser program with `engine/client/build.sh` before building the site. The server needs files written by `kante client --data DATA --out DATA/client` after `kante build`. The packer writes immutable files and metadata before publishing `release.json`. The top-level header and files still serve format 3 clients. Updated clients use format 3 until the server publishes the nested `v4` header, then download the new timetable. Publishing both formats takes about twice the server storage.

## Who answers

The host supplies file reads, timers and cancellation. Rust checks the release, opens the timetable, queues requests and applies the live feed. If startup fails, the UI reports a local loading or availability error. A plan has a longer opening and computation budget than an ordinary query. The [limits](../rust/crates/rules/src/transport.rs) are shared.

The [vehicle rule](../rust/crates/rules/src/vehicle_feed.rs) schedules snapshot queries. Vehicle views and ride refreshes require live data. The planner uses the station graphs embedded in the client when checking transfer times.

A plan can request endpoint files while waiting for live data. The engine collects missing files in batches as it works. A piece that cannot be had leaves a plan
[estimated](#without-the-map) and ends any other question. The lines are only drawn: without them a ride goes straight from stop to stop.

A phone releases the engine when the app leaves the screen. While the operating system lets guidance run,
a ride refresh can briefly reopen a previously active timetable. Concurrent refreshes share it.
The session closes as soon as the last one finishes. A missing timetable or repeated memory warnings
stop background updates until the app returns. Nothing else wakes it in the background, and it loads no pieces of the map then: they cannot be written while the phone is locked.

### Not ready yet

A question that is asked while the release is checked or the timetable is on its way waits for it: a plan
55 s at most, any other 8 s. Then it ends in one of these ways:

| | Meaning | Library (`kante_next`, `KANTE_NOT_NOW`) | WebAssembly (`Task`, `kind` "none") |
| --- | --- | --- | --- |
| cannot be had | asking again changes nothing by itself | `code` 0 | `code` "" |
| not ready yet | the timetable is still on its way or could not be reached so far: ask again in a moment | `code` 1 | `code` "Later" |

The website asks a plan again by itself for up to a minute, then says what is still loading.

Why it could not be opened (storage, another format, nothing on the server, a bad timetable, broken twice) may be over by the time the app comes back to the
front: the release is asked for at once then, who asks waits for that, and it ends open or with another "closed". Only a timetable that is no good is not loaded
again for half an hour. Where the server has just replaced a release while its timetable was being loaded (404), the newest one is looked up once more at once.

Where a newer release is no good, the one of before is opened again for that half hour, if it is still on the device (it is not fetched) and its last day is not
over. The app is not told "closed" then, only "open" once more. Otherwise it is closed.

### Live data

`Departures`, `GetTrip` and `Refresh` wait up to 4.5 s for live data that is on its way, and renew what is older than 25 s. Only departure boards and trip details may then use the timetable alone. These answers identify their source (`KANTE_SAID`, `Task` "done"):

| | Library, `code` | WebAssembly |
| --- | --- | --- |
| with live data | 1 | `live` |
| the server has none for this timetable | 0 | neither |
| there may be some: it was too slow, or the server did not answer | 2 | `code` "Late" |

### Files that are slow or cannot be kept

The timetable has no limit in all: it fails once nothing has come for as long as `Do::Get` says (`pause`), which the app looks after. A file that came
but could not be written is told with status 507, with its content. Of the timetable or a square that means it is used now and loaded again another time.

### Without the map

A plan for which squares of the map are missing here, or which needs more ways than the device has room for, is still answered by
the timetable (`Engine::estimate`):

- Rides, times and changes are the timetable's, live data comes in as ever. Every walk is guessed from the distance, a quarter longer than usual so that a train is
  rather waited for than missed.
- Such a walk has `Walk.approximate`, a straight line and `step_free` false. With "no stairs" or "few stairs" that also means: nobody checked it for stairs. The
  apps have to say so.
- The changes between stops without stairs come from their files. Without these files there is no such answer, never a guessed one.
- Once the squares can be had, the same question gets the exact answer.

## How it works

Every app has the engine and what goes on round it from here (`client/src/session.rs`): when it opens, rests, sleeps and closes, whose question is next,
which files are fetched and which are no good, how old live data may be. The session does nothing by itself: the app tells it what happened and does what it
says. In the browser that is `apps/web/src/local-engine.ts`, in a worker (`engine-worker.ts`) that has the network and the kept files. The page runs the
shared decision through `rules.ts` and handles transport in `engine-rpc.ts`.

`ask` runs the question over what is loaded. Every look at a place on the map notes the squares it needed
(`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is
asked again, so an answer never rests on a piece that is not there. (Where a
piece cannot be had, a plan [does without the map](#without-the-map).) Searches in the timetable are kept from one round to
the next (`raptor/src/memo.rs`), and walks round a place for later questions (`ReachCache::move_to`).

Most of it happens before a trip is asked for: `prepare` loads and works out what is round the traveller and round the
first place in the list of a search (`apps/web/src/app/ahead.ts`).

For a first departure search with ordinary walking preferences, the planner computes exact walks inside the requested limit. It uses optimistic times for the extended walking range. If a longer walk appears on the frontier of possible journeys, or service is sparse, it repeats the search with exact walks throughout. Estimates from this probe never appear in the response.

| Format 4 files | Contents |
| --- | --- |
| `release.json` | format, release and feed, checked at startup and every half hour |
| `<release>/base.bin` | timetable, links, footpaths and routing bounds, loaded once per release |
| `<release>/ground/…`, `detail/…` | walkable streets and their geometry, with buildings, entrances and rail barriers stored separately |
| `<release>/near/…`, `search/…`, `footpaths/…`, `shapes/…` | nearby places, text search, alternate walking profiles and route geometry. Dense place tiles split into 8 × 8 smaller squares |
| `<release>/kinds/{y}_{x}.bin` | optional category squares on newer releases, fetched on demand |
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | delays, learned times and the format 3 forecast. Format 4 uses `/live/v4/occupancy/<day>` |

[Suggestion pages](../rust/crates/client/src/suggest.rs) are optional. The packer uses station names and
weights to select up to 16,384 names and prefixes, without using passenger history. It asks the full search
index for the exact 10 and 18 result lists separately. Pages hold up to 64 keys. The client keeps four decoded
pages and reuses resident answers when offline. A request with a location bias, a bounding box, tags or another
limit cannot use these pages. A missing page causes a local shard lookup. Requests for numbered pages omit raw search text, but
a party with the catalog could infer a group of possible prefixes.

The [category tiles](../rust/crates/search/src/near/kinds.rs) include secondary tags, unnamed places and searchable words. Their URLs reveal a geographic square. They
carry no query text or selected tag. At most 12 catalog
squares may be involved. Every required square must be present before the device can answer, even an empty one.
A missing file or larger area ends the query without returning a partial list.

The files are kept in Cache Storage (`docs/storage.md`) until the next release. A change to what is in them needs
`FORMAT` in `client/src/lib.rs` to go up by one: a program that finds files of another format does not start.

## Memory

| Measured on a desktop, 95 mixed questions with live data | Browser | Library on a phone's settings (`compact`, 4 threads) |
| --- | --- | --- |
| open | 164 MB | 43 MB, and 104 MB in a file that the system reads as it needs it |
| in a pause | does not shrink | 115 to 190 MB |
| at most | 390 to 430 MB | 360 to 430 MB |

- `rest` gives back what only makes a next question quicker: the searches' working memory, squares beyond the last places, lines of rides. The worker
  calls it 5 s after the last question.
- A browser never takes memory back from a program. When it has grown beyond 300 MB and nothing was asked for a minute, the
  worker ends and another one takes its place, from the files that are kept (half a second). What is asked meanwhile waits for it, within its deadline.
- A question that needs more than 300,000 ways of the map (one trip in a hundred, mostly right across two cities) reaches the local memory limit.
- `Engine::in_folder` (the phones') keeps what is unpacked of the timetable in `base.kept` and maps it into memory, where it does not count as
  the app's own. A browser has nothing of the kind.

```sh
node engine/client/questions.mjs http://127.0.0.1:8080 /tmp/questions
node engine/client/memory.mjs engine/data/client engine/client/program /tmp/questions
cd engine/rust && cargo run --release -p kante-client --features mem,kante-raptor/compact --example memory -- \
  ../data/client /tmp/questions                          # KEEP=folder REST=1 as on a phone, SIZES=1 what it is made of
```

## Building and testing

```sh
rustup target add wasm32-unknown-unknown
rustup toolchain install nightly --profile minimal --component rust-src
cargo install wasm-bindgen-cli --locked --version "$(engine/client/build.sh --wants)"
engine/client/build.sh                                   # → engine/client/program/ (not in git)
kante client --data engine/data --out engine/data/client  # after `kante build`
kante serve --data engine/data
node engine/client/two.mjs …                             # compares two local releases (see its first lines)
```

### WASM threads

The build compiles Rust’s standard library for both versions of the planner. Node uses two threads by default. The browser shares WASM memory between the engine worker and one additional worker when the page is cross-origin isolated. It falls back to the single-threaded program if shared memory or nested workers are unavailable or the pool fails to start.

Both development servers enable isolation. Other hosts need HTTPS, `Cross-Origin-Opener-Policy: same-origin` on the page and `Cross-Origin-Embedder-Policy: credentialless` on the page and workers. GitHub Pages serves the single-threaded fallback without these headers.

To compare the single-threaded and threaded builds, choose a day in the packed timetable. `THREADS` counts the engine worker too. The Node benchmark includes pool startup and reads both programs locally.

```sh
p=engine/client/program
DAY=2026-12-07 THREADS=2 node engine/client/cold.mjs engine/data/client,$p engine/data/client,$p/threads
```

### Cold comparisons

Run `DAY=2026-12-07 node engine/client/cold.mjs FILES_A,WASM_A FILES_B,WASM_B` with a date covered by both releases. Each pair names the packed release directory and the directory containing the generated WASM module. Each route starts a new worker with empty storage. The tool times opening the local program and timetable separately from the first plan and fails on any response difference except `tookMs`.

Set `RTT=70 MBIT=20` to simulate 70 ms round trips and a shared 20 Mbps download link for data files. The WASM program itself is read locally. For live comparisons append `,LIVE` to each pair, using directories with the same `now` snapshot and the corresponding occupancy files.

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
The decision tests run in `kante-rules`. `apps/web/tests/test_engine_browser.mts` checks the browser transport and worker.
