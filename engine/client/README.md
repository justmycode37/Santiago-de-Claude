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
once both ends are prepared, else 0.3 s and four rounds, against 0.1 to 0.2 s on the server; 165 MB of memory at the
start, up to 360 MB after dozens of them.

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
