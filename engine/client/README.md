# The engine in the browser

The server's own answering code (`kante-answer`), compiled to WebAssembly, answers in a worker of the web app. It loads
the country's timetable once and only those squares of the map that a question needs, and takes the delays from the
server. Its answers are the server's (`two.mjs` compares them field by field), but for
`Search`, which finds a little less by name (short or misspelt words) and nothing by kind; it is the server's while there is one.

It is used wherever there is room for it: not on devices with under 4 GB of memory or where the page ended twice in a
week with it open, on slow connections or with data saving. `?engine=browser` and `?engine=server` decide for a visit,
`kanteInBrowser: false` in `config.js` switches it off for everybody. It needs both of:

- the program in the site: `engine/client/build.sh` before `npm run build` (`pages.yml` does so);
- its files on the engine's server: `kante client --data DATA --out DATA/client` (`deploy.sh` does it for every release), 0.8 GB for each release.

Without either of them every question goes to the server, as always.

## Who answers

The [shared Rust rule](../rust/crates/rules/src/sides.rs) chooses when to ask each side. The apps keep the
requests and answers, run timers and cancel outstanding work. The rule needs the method, number of waypoints,
availability and outcome of each attempt. It never sees coordinates or saved places.

| Question | When the server is available |
| --- | --- |
| Ordinary `Plan` | Start on the server. After 343 ms start a local plan with live data too. Allow a timetable answer after 7 s. |
| `Plan` through one or more places | Start on the server. Allow a local answer after 12 s for one waypoint or 22 s for more. |
| `Search` | Give the server 700 ms for its wider vocabulary, then try locally. A slow search alone never puts the app offline. |
| `PlanWalk`, `Reach`, `Departures`, `GetTrip`, `Refresh`, `Reverse` | Start both. Allow a timetable answer after 3.5 s, or 1.2 s for `Reverse`. |
| Vehicles, formations and other server methods | Ask the server only. |

An app that has just been started, perhaps by a link, opens its engine a few seconds later. When the server cannot be
reached before that, the engine is opened at once and the question waits for it, 15 s at most.

In [30 phone measurements](../../apps/android/docs/engine.md#measured) on the same network, the server won every plan and
answered 90% within 343 ms. Giving it that time avoids fetching and rebuilding a walking graph for a plan
that already has an answer. The search deadline follows the existing phone typing budget.

A failed connection lets the device try the timetable immediately. For 30 seconds the device starts first
and the server joins after half the normal wait or a local miss. A successful server request or a restored
connection clears that preference. A busy server remains eligible for the next request.

The first usable answer wins. A refusal on one side still leaves the other side a chance. A known delay
and a live refresh always need live data. A timetable answer cannot replace them. Without a connection,
the device needs the relevant map files already in storage.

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

`CachedDepartures`, `CachedGetTrip` and `CachedRefresh` wait up to 4.5 s for live data that is on its way, and renew what is older than 25 s. Then they are
answered by the timetable alone, and say why (`KANTE_SAID`, `Task` "done"):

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
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | from the running server: delays, learned times, forecast |

One set of files is the same for everybody (`Engine::set`: 68 files, 17 MB): the footpaths without stairs and with few, then the lines
(`shapes/…`, 66 pieces). It begins by itself once the timetable is open in front, four at a time and always in the same order, whatever is asked, and stays
until the next release. When all of it is there the note says `"set":true` and it is not looked at again. Where one of these files is
gone after all (the system clears what apps keep), all of the set is asked for once more in a session, and the app takes from its storage what is still there.

Not in it: places by kind (`Search` with `tags`), which only the server's index has. For them `kante client` would have to write one more file for each
release, `kinds.bin` with id, name, kinds and position of every such place, which then goes at the end of the set.

The files are kept in Cache Storage (`docs/storage.md`) until the next release. A change to what is in them needs
`FORMAT` in `client/src/lib.rs` to go up by one: a program that finds files of another format does not start.

Measured on a desktop, for journeys between places all over the country: 0.25 s (90 %: 0.6 s) in two rounds of loading
once both ends are prepared, else 0.3 s and four rounds, against 0.1 to 0.2 s on the server.

## Memory

| Measured on a desktop | Browser (95 mixed questions, live data) | Library on a phone's settings (1,260 made-up questions, Linux, 4 threads) |
| --- | --- | --- |
| open | 164 MB | 4 MB of its own, and what the system reads from files as it needs it |
| at most while the timetable is unpacked, once for each release | – | 54 MB, and `base.bin` itself |
| after all questions | does not shrink | 15 MB (the system counts 20 MB) |
| at most | 390 to 430 MB | 39 to 67 MB, by kind of question; with a place on the way 73 MB (the system counts up to 69, and 81 MB) |

- `rest` gives back what only makes a next question quicker: the searches' working memory, squares beyond the last places, lines of rides. The worker
  calls it 5 s after the last question.
- A browser never takes memory back from a program. When it has grown beyond 300 MB and nothing was asked for a minute, the
  worker ends and another one takes its place, from the files that are kept (half a second). What is asked meanwhile waits for it, with the server beside it.
- In a browser a question that needs more than 300,000 ways of the map (one trip in a hundred, mostly right across two cities) is left to the server.
  In the apps there is no limit: what the opened timetable is made of (`apart`), squares, places, network and doors lie in files without a name (`Aside`), which do not count as the app's own memory.
  Once something of that finds no room on the disk (`Aside::fell_back`), it stays in memory, and a question that needs more than 300,000 ways is for the server
  (150,000 on a phone with less than 6 GB). The timetable itself is not unpacked into memory on a phone: with a full disk it is not opened.
- The allocators of iOS and Android keep large blocks that were freed, and they count as the app's memory. The library has one of its own there
  that gives them back at once (`kante_core::large::Straight`; examples/memory.rs has it with the feature `straight`).
- `Engine::in_folder` (the phones') keeps what is unpacked of the timetable in `base.kept` and maps it into memory, where it does not count as
  the app's own. A browser has nothing of the kind. While it is unpacked, each large array goes into that file as soon as it
  is read (`Arr::settle`). The file is checked from end to end when it is made and once in each run of the app.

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
node engine/client/two.mjs …                             # compares a server with the files (see its first lines)
```

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
The decision tests run in `kante-rules`. `apps/web/tests/test_engine_browser.mts` checks the browser transport and worker.
