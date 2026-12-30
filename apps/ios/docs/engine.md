# The engine in the app

The iPhone runs the [Rust client](../../../engine/client/README.md). The client opens timetable and map files,
runs searches, plans journeys, computes departures and vehicle positions and applies live updates.

| Component | Responsibility |
|---|---|
| `KanteEngine/include/kante_engine.h` | C interface to `engine/rust/crates/client/src/ffi.rs` |
| `Santiago/Kante/EngineLibrary.swift` | Session bindings and memory budgets |
| `Santiago/Kante/LocalEngine.swift` | Rust session events, file downloads, storage in `Caches/Kante` and cancellation |
| `Santiago/Kante/LocalQueries.swift` | Local deadlines, timetable readiness and live-data requirements |
| `Santiago/Kante/KanteClient.swift` | Protobuf conversion and the two remote services |
| `Santiago/App/EngineInFront.swift` | Foreground lifecycle, preloading and the timetable-only notice |

## Building it

```bash
apps/ios/scripts/build-engine.sh
```

This builds `KanteEngine/KanteEngine.xcframework` using [Rust](https://rustup.rs). Rebuild after changes under
`engine/rust`. Debug and release builds require the library, including when building the share and widget extensions.

## Who answers

Only `GetMeta` and `GetFormation` can make a network RPC. Cold starts, timeouts, missing files, unavailable rules
and local errors never redirect a query to another service. The client may download timetable files, live data
and selected index or map files. The requested files may reveal a search prefix or an area of interest.

A station-only plan may request extra files when the shared privacy rules approve the selection.
Personal plans and walks use cached files. Held rides, reminders and tracking all use `CachedRefresh`.
Only a response with live data can update a known delay. A new journey or board may show timetable times alone.
The vehicle layer polls local snapshots. With a personal view or missing rules it uses only cached data.

## Not ready yet, or not to be had

`EngineWatch` finds out of what the session asks for, and what comes of it, how the engine stands (`EngineStand`); `EngineStanding` holds that for the screens.

- **On its way** (`opening`, `loading`) shows progress when available. A plan waits up to four minutes for the
  initial timetable, with up to three retries for release data. Now, the last way home and Explore ask again when it opens.
- **Not to be had**: each cause has its words and, where one can do something, a button (`EngineWords`): Low Data Mode, too little storage, closed
  for want of memory, left alone after it ended the app, a form of the files this version does not know, and one for the rest.
- **Where the stairs are** (`EngineWatch.ways`: `waysComing`, `waysHeldBack`, `waysFailed`) comes after the timetable. A plan with few stairs or none that has
  no answer for want of it (`KANTE_NOT_NOW`, code 2 and 3) says so, and is planned again once it is there (`KANTE_PATHS`, `plansAgain`); so are the cards on Now
  and the last way home. A file of a release that came but cannot be written is told as status 507, with what is in it.
- `KANTE_NOT_NOW` with code 1 is "not yet" as well (`KanteError.Reason.notYet`), with code 0 there will be no answer (`private`).
- **An estimated walk** (`Walk.approximate`): "walk estimated" in the list and on the step, only direction and distance instead of turns, and the note
  that it was not checked for stairs where few or none are wanted. It is looked for again as the journey opens and every five minutes. A change's
  time is the timetable's, so nothing is said of it.

## Memory, data, battery

- The app opens its local session on the first foreground event and releases it in the background.
  A held ride refresh can reopen the stored timetable just for that request.
- What it unpacks of the timetable is in files (`base.kept`, 104 MB, in `Caches/Kante`; checked as a whole before each use) that iOS reads as they are needed, which does not count as memory
  of the app. 5 s after the last question it gives back what it can, and after a minute without one everything: it sleeps, and opens again with the next
  question, or when a trip is being chosen. How much it takes: [`engine/client/README.md`](../../../engine/client/README.md#memory).
- When iOS says that memory is short, it gives back what it can; when iOS says so again within a minute, it closes until the app comes to the front again.
- `EngineRoom` limits the number of map ways per query. Phones with 6 GB or more use the engine default.
  The limit is 150,000 on a 4 GB phone and 75,000 on a 3 GB phone. iOS must report at least 450 MB of
  available memory when it provides a reading. Storage and repeated low-memory shutdowns can still block startup.
- When the app ended twice within a week with the engine open on the screen, it stays off for the rest of the week, or until the next build (`EngineEnds`).
- The timetable is loaded once for each release (14 MB; where the stairs are, two more files of 2 MB each), a new trip takes 3 to 4 MB of map. In Low Data Mode only the small files are
  loaded (which release there is, the delays of now); the timetable after a tap on "Load 18 MB", with where the stairs are; these alone after "Load 4 MB". A load that breaks off starts from the beginning.
- It gets ready for a trip from where you are (not on a ride) and to the first place a search finds.

The whole app on an iPhone 16 Pro Max, measured with the scene `engine-bench` (ten trips across the country, a debug build, 28 December 2026):

| | Whole app |
| --- | --- |
| without the engine | 452 to 474 MB, of it the map's graphics 260 to 289 MB |
| after each of the ten trips | 766 to 829 MB (before it unpacked into files and gave back memory: 724 to 904 MB in two runs) |
| at most | 833 MB |
| in a pause | 663 MB |
| engine closed | 470 MB |
| opened again, in 0.1 s | 498 MB |

iOS would have given the app another 2.7 GB. Phones with 4 GB have not been measured. In the simulator, which does not count the graphics, the same
trips took at most 578 MB before and 473 MB now, and 507 and 415 MB in a pause.

The lower map budget on 3 GB phones has not been measured on hardware.
