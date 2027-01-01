# The Rust client

Android and iOS link the native library. The browser and Node tools run the Rust engine compiled to WebAssembly. All three apps run transit queries in a [session](../rust/crates/client/src/session.rs). Only metadata and train formations have network RPCs.

Build the browser program with `engine/client/build.sh` before building the site. The server needs files written by `kante client --data DATA --out DATA/client` after `kante build`. The packer writes immutable files and metadata before publishing `release.json`. A program accepts only its own format (currently format 4; see [ROUTING-50X.md](../docs/ROUTING-50X.md) for the format-3 → format-4 dual-manifest cutover plan).

## Who answers

The host supplies file reads, timers and cancellation. Rust checks the release, opens the timetable, queues requests and applies the live feed. If startup fails, the UI reports a local loading or availability error. A plan has a longer opening and computation budget than an ordinary query. The [limits](../rust/crates/rules/src/transport.rs) are shared.

The [vehicle rule](../rust/crates/rules/src/vehicle_feed.rs) schedules snapshot queries. Vehicle views and ride refreshes require live data. The planner uses the station graphs embedded in the client when checking transfer times.

A question loads the pieces of the map that it misses, and none that it does not need. A piece that cannot be had leaves a plan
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

`ask` runs the question over what is loaded. Before the first round, `prefetch` predicts the missing endpoint tiles (`near/`, `w/`, `d/`), speculative ride shape blocks (`shapes/`), and occupancy day file (`occupancy/<day>`) so they download in parallel with live data on the very first round trip. Every look at a place on the map notes the squares it needed (`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is asked again, so an answer never rests on a piece that is not there. (Where a piece cannot be had, a plan [does without the map](#without-the-map).)

Walk routing runs directly over loaded tile-native walk squares (`w/`) without runtime graph joining, while detailed turn geometry, street names, and building doors live in separate `d/` tiles loaded only for endpoints and drawn walks. `LazyReach` avoids full 360° walking searches by verifying only the stops that can compete in the timetable search via clustered corridor A*, caching verified stop distances (`ReachCache`) and drawn walks (`WalkCache`) across repeated and `+10 min` queries. Searches in the timetable use precomputed station-graph bounds and a contraction hierarchy embedded in `base.bin`, plus memoisation across rounds (`raptor/src/memo.rs`).

Most of it happens before a trip is asked for: `prepare` loads and works out what is round the traveller and round the first place in the list of a search (`apps/web/src/app/ahead.ts`).

| Files, format 4 (by feed 20261219) | |
| --- | --- |
| `release.json` | format, release and feed (plus dual-manifest `v4` block during cutover); asked for at the start and every half hour |
| `<release>/base.bin` | timetable, links, footpaths, precomputed lower-bound graph + CH (`KANTE-B2` varint/deflate), 13.4 MB, loaded once for each release |
| `<release>/w/…`, `d/…`, `near/…`, `search/…`, `footpaths/…`, `shapes/…` | split walk/detail tiles and shards (`KANTE-B2`/`KANTE-R2`), ~0.6 to 2.7 MB cold, 0 B on repeated queries |
| `<release>/kinds/{y}_{x}.bin` | optional category squares on newer releases, fetched on demand |
| `/live/v4/now`, `/live/profiles`, `/live/v4/occupancy/<day>` | from the running server: delays (`KANTE-B2`, ~210 KB), learned times, forecast (~77 KB/day); `/live/now` and `/live/occupancy/<day>` remain alongside for format-3 apps |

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

| Measured on a laptop (`lapdell1`), 30 mixed questions | Browser (WASM) | Library on a phone's settings (`compact`, 4 threads, warm `KEEP`) |
| --- | --- | --- |
| open | 145 MB (was 167 MB) | 43 MB in 0.13 s (was 44 MB in 0.31 s), plus 104 MB mmap `base.kept` |
| in a pause | does not shrink | 100 MB heap (was 227 MB) |
| at most | 296 MB (was 375 MB) | 239 MB peak heap / 452 MB VmHWM (was 464 MB / 736 MB) |

- `rest` gives back what only makes a next question quicker: the searches' working memory, excess walk/detail tiles beyond the LRU budget (`REST_WALK_EDGES = 40,000`, `REST_DETAIL_TILES = 16`), cached walks, and older shape blocks (`SHAPES_AT_REST = 32`). The worker calls it 5 s after the last question.
- A browser never takes memory back from a program. When it has grown beyond 300 MB and nothing was asked for a minute, the
  worker ends and another one takes its place, from the files that are kept (~0.35 s). What is asked meanwhile waits for it, within its deadline.
- A question that needs more than 300,000 loaded walk edges (`WAYS_AT_MOST`) reaches the local memory limit; because walk tiles are loaded on demand without joining whole cities, typical queries stay well below this cap.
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
cargo install wasm-bindgen-cli --locked --version "$(engine/client/build.sh --wants)"
engine/client/build.sh                                   # → engine/client/program/ (not in git)
kante client --data engine/data --out engine/data/client  # after `kante build`
kante serve --data engine/data
node engine/client/bench.mjs engine/data/client engine/client/program         # fast + simulated 4G WASM benchmark
node engine/client/quality.mjs OLD_DIR,OLD_WASM NEW_DIR,NEW_WASM              # 297-case quality & option comparison
node engine/client/two.mjs …                             # compares two local releases (see its first lines)
```

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
The decision tests run in `kante-rules`. `apps/web/tests/test_engine_browser.mts` checks the browser transport and worker.
