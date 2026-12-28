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

| Question | First | Else |
| --- | --- | --- |
| `Plan`, `PlanWalk`, `Reach`, `Departures`, `GetTrip`, `Reverse` | browser | server, when the browser cannot; beside it when it takes long (0.9 s for a trip, 0.5 s, 0.3 s for `Reverse`): the first answer counts |
| `Plan` through other places, `Search` | server | browser, when the server does not answer (12 s and more for such a trip, 1.8 s for a search) |
| vehicles, `Due`, formations, camera, shared journeys | server | — |

When the server was first three times in a row, the browser has a rest of five minutes. A server that did not answer is
left alone for 30 s. Live data is at most a minute old. When it cannot be had and the server does not answer either, the browser answers by the
timetable, and the app says so once. Without a connection it can answer where the squares of the map are kept from
before; elsewhere the question fails as it does without this engine.

## How it works

`ask` runs the question over what is loaded. Every look at a place on the map notes the squares it needed
(`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is
asked again, so an answer never rests on a piece that is not there. Searches in the timetable are kept from one round to
the next (`raptor/src/memo.rs`), and walks round a place for later questions (`ReachCache::move_to`).

`prepare` loads nearby data for the traveller and the first search suggestion before the trip request
(`apps/web/src/app/ahead.ts`).

The web, iOS and Android clients share format 3. Each square can have two files under `ground/`. Walking through a
square needs its streets. Checking a building entrance, wall or railway crossing requests the matching `access_`
file as well. Both layers use the same grid. Node positions and building origins are stored as differences from
the previous position within the file. Rebuild the client data with `kante client` when deploying the new engine.
Clients on an older format use the server when they cannot open the release.

| Files | |
| --- | --- |
| `release.json` | format, release and feed; asked for at the start and every half hour |
| `<release>/base.bin` | timetable, links, footpaths, 14 MB, loaded once for each release |
| `<release>/ground/…`, `near/…`, `search/…`, `footpaths/…`, `shapes/…` | squares and shards loaded on demand |
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | from the running server: delays, learned times, forecast |

The files are kept in Cache Storage (`docs/storage.md`) until the next release. A change to what is in them needs
`FORMAT` in `client/src/lib.rs` to go up by one: a program that finds files of another format does not start.

On 16 Swiss coordinate pairs with a 20-minute walking limit and feed 20261215, the median download for two
unprepared endpoints fell from 6.74 MB to 4.69 MB. The median stayed at four rounds of network requests.
On one i7-10750H core in Node, the median immediate repeat fell from 766 ms to 59 ms. These measurements
exclude opening the timetable and racing the server. A repeat after idle cleanup may need to rebuild the graph.

## Memory

| Measured on a desktop, 95 mixed questions with live data | Browser | Library on a phone's settings (`compact`, 4 threads) |
| --- | --- | --- |
| open | 164 MB | 43 MB, and 104 MB in a file that the system reads as it needs it |
| in a pause | does not shrink | 115 to 190 MB |
| at most | 390 to 430 MB | 360 to 430 MB |

- An immediate repeat can use the assembled walking network, even for a large trip. When new pieces require a
  rebuild, the engine keeps the current question's pieces first. It keeps older pieces within a total budget of
  15,000 features in the network and 40,000 unpacked. Edges, buildings, doors and rail segments count toward these
  budgets. A pause applies the same limits without reserving the last trip.
- `rest` gives back what only makes a next question quicker: the searches' working memory, squares beyond the last places, lines of rides. The worker
  calls it 5 s after the last question.
- A browser never takes memory back from a program. When it has grown beyond 300 MB and nothing was asked for a minute, the
  worker ends and another one takes its place, from the files that are kept (half a second). What is asked meanwhile waits for it, with the server beside it.
- A question that needs more than 300,000 ways of the map (one trip in a hundred, mostly right across two cities) is left to the server.
- `Engine::in_folder` (`kante_open` in C) keeps what is unpacked of the timetable in `base.kept` and maps it into memory, where it does not count as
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
