# The Rust client

Android and iOS link the native library. The browser and Node tools run the Rust engine compiled to WebAssembly. All three apps run transit queries in a [session](../rust/crates/client/src/session.rs). Only metadata and train formations have network RPCs.

Build the browser program with `engine/client/build.sh` before building the site. The server needs files written by `kante client --data DATA --out DATA/client` after `kante build`. The packer writes immutable files and metadata before publishing `release.json`. A program accepts only its own format. When upgrading to format 3, make sure users can download a new timetable.

## Who answers

The host supplies file reads, timers and cancellation. Rust checks the release, opens the timetable, queues requests and applies the live feed. If startup fails, the UI reports a local loading or availability error. A plan has a longer opening and computation budget than an ordinary query. The [shared limits](../rust/crates/rules/src/transport.rs) also define which methods support restricted file reads.

The [vehicle rule](../rust/crates/rules/src/vehicle_feed.rs) schedules snapshot queries. Vehicle views and ride refreshes require live data. The planner uses the station graphs embedded in the client when checking transfer times.

Personal questions use the local session. It can reopen the stored timetable and ask for the same live feed and
profiles as everyone else. It reads geographic files only from storage, and what is missing there changes nothing in what
is fetched. A plan is then [estimated](#without-the-map), any other question ends. It omits unloaded occupancy forecasts because those requests would identify the travel date.

A phone releases the engine when the app leaves the screen. While the operating system lets guidance run,
a private ride refresh can briefly reopen a previously active timetable. Concurrent refreshes share it.
The session closes as soon as the last one finishes. A missing timetable or repeated memory warnings
stop background updates until the app returns. Other private questions cannot wake it in the background.

### Not ready yet

A personal question (`Cached…`) that is asked while the release is checked or the timetable is on its way waits for it: a plan
55 s at most, any other 8 s. It also waits for the footpaths without stairs if it needs them, and never for lines. Then it ends in one of these ways:

| | Meaning | Library (`kante_next`, `KANTE_NOT_NOW`) | WebAssembly (`Task`, `kind` "none") |
| --- | --- | --- | --- |
| cannot be had | asking again changes nothing by itself | `code` 0 | `code` "" |
| not ready yet | the timetable is still on its way or could not be reached so far: ask again in a moment | `code` 1 | `code` "Later" |
| footpaths on their way | all that is missing are the two files for few stairs and none: ask again in a moment | `code` 2 | `code` "PathsLater" |
| footpaths missing | the same, but they are not being loaded now: that failed, or there is no room | `code` 3 | `code` "PathsHeld" |

While it is open or asleep the session also says how those two files stand, each time that it changes: kind 14 (`KANTE_PATHS`, `code` 0 held, 1 loading, 2 there), as
`Task` "paths" with "Held", "Loading" or "There". With "there" a trip is worth asking for again.

The website asks a plan again by itself for up to a minute, then says what is still loading.

Why it could not be opened (storage, another format, nothing on the server, a bad timetable, broken twice) may be over by the time the app comes back to the
front: the release is asked for at once then, who asks waits for that, and it ends open or with another "closed". Only a timetable that is no good is not loaded
again for half an hour. Where the server has just replaced a release while its timetable was being loaded (404), the newest one is looked up once more at once.

Where a newer release is no good, the one of before is opened again for that half hour, if it is still on the device (it is not fetched) and its last day is not
over. The app is not told "closed" then, only "open" once more. Otherwise it is closed.

### Live data

`CachedDepartures`, `CachedGetTrip` and `CachedRefresh` wait up to 4.5 s for live data that is on its way, and renew what is older than 25 s. Only departure boards and trip details may then use the timetable alone. These answers identify their source (`KANTE_SAID`, `Task` "done"):

| | Library, `code` | WebAssembly |
| --- | --- | --- |
| with live data | 1 | `live` |
| the server has none for this timetable | 0 | neither |
| there may be some: it was too slow, or the server did not answer | 2 | `code` "Late" |

### Files that are slow or cannot be kept

The timetable and the set have no limit in all: they fail once nothing has come for as long as `Do::Get` says (`pause`), which the app looks after. A file that came
but could not be written is told with status 507, with its content. Of the timetable or a square that means it is used now and loaded again another time. One of the
set counts as not loaded: the rest waits until the app is in front again, or half an hour.

### Without the map

A plan for which squares of the map are missing here, or which needs more ways than the device has room for, is still answered by
the timetable (`Engine::estimate`):

- Rides, times and changes are the timetable's, live data comes in as ever. Every walk is guessed from the distance, a quarter longer than usual so that a train is
  rather waited for than missed.
- Such a walk has `Walk.approximate`, a straight line and `step_free` false. With "no stairs" or "few stairs" that also means: nobody checked it for stairs. The
  apps have to say so.
- The changes between stops without stairs come from their files. Without these files there is no such answer, never a guessed one.
- It fetches nothing. Once the squares are there for another reason, the same question gets the exact answer.

## How it works

Every app has the engine and what goes on round it from here (`client/src/session.rs`): when it opens, rests, sleeps and closes, whose question is next,
which files are fetched and which are no good, how old live data may be. The session does nothing by itself: the app tells it what happened and does what it
says. In the browser that is `apps/web/src/local-engine.ts`, in a worker (`engine-worker.ts`) that has the network and the kept files. The page runs the
shared decision through `rules.ts` and handles transport in `engine-rpc.ts`.

`ask` runs the question over what is loaded. Every look at a place on the map notes the squares it needed
(`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is
asked again, so an answer never rests on a piece that is not there. (But for one: a trip known by its rides, where the server is away and a
piece cannot be had, [is told without the map](../../docs/shared-trips.md#without-the-map).) Searches in the timetable are kept from one round to
the next (`raptor/src/memo.rs`), and walks round a place for later questions (`ReachCache::move_to`).

Most of it happens before a trip is asked for: `prepare` loads and works out what is round the traveller and round the
first place in the list of a search (`apps/web/src/app/ahead.ts`).

| Files, by feed 20261219 | |
| --- | --- |
| `release.json` | format, release and feed; asked for at the start and every half hour |
| `<release>/base.bin` | timetable, links, footpaths, 14 MB, loaded once for each release |
| `<release>/ground/…`, `near/…`, `search/…`, `footpaths/…`, `shapes/…` | squares and shards, 2 to 3 MB for a new trip |
| `<release>/kinds/{y}_{x}.bin` | optional category squares on newer releases, fetched on demand |
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | from the running server: delays, learned times, forecast |

One set of files is the same for everybody (`Engine::set`: 68 files, 17 MB): the footpaths without stairs and with few, then the lines
(`shapes/…`, 66 pieces). It begins by itself once the timetable is open in front, four at a time and always in the same order, whatever is asked, and stays
until the next release. When all of it is there the note says `"set":true` and it is not looked at again. Where one of these files is
gone after all (the system clears what apps keep), all of the set is asked for once more in a session, and the app takes from its storage what is still there.

[Suggestion pages](../rust/crates/client/src/suggest.rs) are optional. The packer uses station names and
weights to select up to 16,384 names and prefixes, without using passenger history. It asks the full search
index for the exact 10 and 18 result lists separately. Pages hold up to 64 keys. The client keeps four decoded
pages and reuses resident answers when offline. A request with a location bias, a bounding box, tags or another
limit cannot use these pages. A missing page causes a local shard lookup. Requests for numbered pages omit raw search text, but
a party with the catalog could infer a group of possible prefixes.

The [category tiles](../rust/crates/search/src/near/kinds.rs) are separate from that automatic download.
They include secondary tags, unnamed places and searchable words. Their URLs reveal a geographic square. They
carry no query text or selected tag. Only a public map selection may initiate this lookup. At most 12 catalog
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
cargo install wasm-bindgen-cli --locked --version "$(engine/client/build.sh --wants)"
engine/client/build.sh                                   # → engine/client/program/ (not in git)
kante client --data engine/data --out engine/data/client  # after `kante build`
kante serve --data engine/data
node engine/client/two.mjs …                             # compares two local releases (see its first lines)
```

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
The decision tests run in `kante-rules`. `apps/web/tests/test_engine_browser.mts` checks the browser transport and worker.
