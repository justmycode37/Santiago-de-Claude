# The engine in the browser

The server's own answering code (`kante-answer`), compiled to WebAssembly, answers in a worker of the web app. It loads
the country's timetable once and only those squares of the map that a question needs, and takes the delays from the
server. Its answers are the server's (`two.mjs` compares them field by field), but for
`Search`, which finds a little less by name (short or misspelt words) and nothing by kind; it is the server's while there is one.

**Off by default.** `?engine=browser` switches it on for a visit, `kanteInBrowser: true` in `config.js` for everybody
(but not on devices with under 4 GB of memory, slow connections or with data saving). It needs both of:

- the program in the site: `kante/client/build.sh` before `npm run build` (in CI: the repository variable
  `BROWSER_ENGINE` = `1`);
- its files on the engine's server: `kante client --data DATA --out DATA/client` (`KANTE_CLIENT=1` in the host's
  `config.env`), 0.8 GB for each release.

Without either of them every question goes to the server, as always.

## Who answers

| Question | First | Else |
| --- | --- | --- |
| `Plan`, `PlanWalk`, `Reach`, `Departures`, `GetTrip`, `Reverse` | browser | server, when the browser cannot or takes too long (6 s for a trip, 3.5 s, 1.4 s for `Reverse`) |
| `Plan` through other places, `Search` | server | browser, when the server does not answer (12 s and more for such a trip, 1.8 s for a search) |
| vehicles, `Due`, formations, camera, shared journeys | server | — |

After two answers that took too long, the server is asked first. A server that did not answer is left alone for 30 s.
Live data is at most 25 s old. When it cannot be had and the server does not answer either, the browser answers by the
timetable, and the app says so once. Without a connection it can answer where the squares of the map are kept from
before; elsewhere the question fails as it does without this engine.

## How it works

`ask` runs the question over what is loaded. Every look at a place on the map notes the squares it needed
(`kante_core::Ground`). If one was missing, the answer is thrown away, the missing files are loaded and the question is
asked again, so an answer never rests on a piece that is not there. Searches in the timetable are kept from one round to
the next (`raptor/src/memo.rs`).

| Files, by feed 20261219 | |
| --- | --- |
| `release.json` | format, release and feed; asked for at the start and every half hour |
| `<release>/base.bin` | timetable, links, footpaths, 14 MB, loaded once for each release |
| `<release>/ground/…`, `near/…`, `search/…`, `footpaths/…`, `shapes/…` | squares and shards, 3 to 4 MB for a new trip |
| `/live/now`, `/live/profiles`, `/live/occupancy/<day>` | from the running server: delays, learned times, forecast |

The files are kept in Cache Storage (`docs/storage.md`) until the next release. A change to what is in them needs
`FORMAT` in `client/src/lib.rs` to go up by one: a program that finds files of another format does not start.

Measured on a desktop: 0.4 to 0.9 s of computing for a journey (2 to 4 s through another place) in four to six rounds of
loading, against 0.1 to 0.2 s on the server; 165 MB of memory at the start, up to 550 MB after dozens of
journeys across the country.

## Building and testing

```sh
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --locked --version "$(kante/client/build.sh --wants)"
kante/client/build.sh                                   # → kante/client/program/ (not in git)
kante client --data kante/data --out kante/data/client  # after `kante build`
kante serve --data kante/data
node kante/client/two.mjs …                             # compares a server with the files (see its first lines)
```

`delays.mjs` writes a feed with made-up delays, cancellations, platforms and extra trains to compare with.
`tools/test_engine_browser.mts` tests who answers when.
