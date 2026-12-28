# The engine in the browser

The server's own answering code (`kante-answer`), compiled to WebAssembly, answers in a worker of the web app. It loads
the country's timetable once and only those squares of the map that a question needs, and takes the delays from the
server. Its answers are the server's (`two.mjs` compares them field by field), but for
`Search`, which finds a little less by name (short or misspelt words) and nothing by kind; it is the server's while there is one.

It is used wherever there is room for it: not on devices with under 4 GB of memory or where the page ended twice in a
week with it open, on slow connections or with data saving. `?engine=browser` and `?engine=server` decide for a visit,
`kanteInBrowser: false` in `config.js` switches it off for everybody. It needs both of:

- the program in the site: `engine/client/build.sh` before `npm run build` (`pages.yml` does so);
- its files on the engine's server: `kante client --data DATA --out DATA/client` (`KANTE_CLIENT=1` in the host's
  `config.env`), 0.8 GB for each release.

Without either of them every question goes to the server, as always.

## Who answers

| Question | Asked |
| --- | --- |
| `Plan`, `PlanWalk`, `Reach`, `Departures`, `GetTrip`, `Reverse` | browser and server at the same time: the first good answer counts |
| `Plan` through other places, `Search` | server; the browser when it does not answer (12 s and more for such a trip, 1.8 s for a search) |
| vehicles, `Due`, formations, camera, shared journeys | server |

- With both asked, the browser answers only with live data, at most a minute old. When the server is away, or late (7 s for a trip, 3.5 s, 1.2 s for
  `Reverse`), the browser is asked once more, for an answer by the timetable; the app says so once. The server may still be first.
- When one of them has no answer or says no, the other's still counts. There is an error only when neither has one.
- For the next 30 s after it was away or late the server is asked second: after half of those times, or when the browser has no answer. (Any answer of it ends that.)
- When the server is first, the browser stops, but what a trip needs is still loaded after the other questions, for the time without a connection.
- A ride whose delay is known is not answered by the timetable (`liveTrip`).

Without a connection the browser can answer where the squares of the map are kept from
before; elsewhere the question fails as it does without this engine.

## How it works

Every app has the engine and what goes on round it from here (`client/src/session.rs`): when it opens, rests, sleeps and closes, whose question is next,
which files are fetched and which are no good, how old live data may be. The session does nothing by itself: the app tells it what happened and does what it
says. In the browser that is `apps/web/src/local-engine.ts`, in a worker (`engine-worker.ts`) that has the network and the kept files. Who answers, the
device or the server, is decided in each app (`engine-rpc.ts`): a page has none of the program in it.

`ask` runs the question over what is loaded. Every look at a place on the map notes the squares it needed
(`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is
asked again, so an answer never rests on a piece that is not there. Searches in the timetable are kept from one round to
the next (`raptor/src/memo.rs`), and walks round a place for later questions (`ReachCache::move_to`).

Most of it happens before a trip is asked for: `prepare` loads and works out what is round the traveller and round the
first place in the list of a search (`apps/web/src/app/ahead.ts`).

| Files, by feed 20261219 | |
| --- | --- |
| `release.json` | format, release and feed; asked for at the start and every half hour |
| `<release>/base.bin` | timetable, links, footpaths, 14 MB, loaded once for each release |
| `<release>/ground/…`, `near/…`, `search/…`, `footpaths/…`, `shapes/…` | squares and shards, 2 to 3 MB for a new trip |
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | from the running server: delays, learned times, forecast |

The files are kept in Cache Storage (`docs/storage.md`) until the next release. A change to what is in them needs
`FORMAT` in `client/src/lib.rs` to go up by one: a program that finds files of another format does not start.

Measured on a desktop, for journeys between places all over the country: 0.25 s (90 %: 0.6 s) in two rounds of loading
once both ends are prepared, else 0.3 s and four rounds, against 0.1 to 0.2 s on the server.

## Memory

| Measured on a desktop, 95 mixed questions with live data | Browser | Library on a phone's settings (`compact`, 4 threads) |
| --- | --- | --- |
| open | 164 MB | 43 MB, and 104 MB in a file that the system reads as it needs it |
| in a pause | does not shrink | 115 to 190 MB |
| at most | 390 to 430 MB | 360 to 430 MB |

- `rest` gives back what only makes a next question quicker: the searches' working memory, squares beyond the last places, lines of rides. The worker
  calls it 5 s after the last question.
- A browser never takes memory back from a program. When it has grown beyond 300 MB and nothing was asked for a minute, the
  worker ends and another one takes its place, from the files that are kept (half a second). What is asked meanwhile waits for it, with the server beside it.
- A question that needs more than 300,000 ways of the map (one trip in a hundred, mostly right across two cities) is left to the server.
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
node engine/client/two.mjs …                             # compares a server with the files (see its first lines)
```

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
`apps/web/tests/test_engine_browser.mts` tests who answers when.
