# Disruptions (the operators' service alerts)

Works, strikes, closures, replacement buses: what the operators announce beyond a single trip's delay. They come
from opentransportdata.swiss's **SIRI-SX** feed (Swiss profile of SIRI-SX 2.1 / VDV 736), which the Kante engine
reads, ties to its stations and lines, and hands to the app. The engine side is in
[`kante/docs/LIVE-API.md`](../kante/docs/LIVE-API.md#situations--the-operators-service-alerts); the key is set up as in
[`deploy/README.md`](../deploy/README.md#live-data-keys).

## In the engine

- **Feed.** `GET https://api.opentransportdata.swiss/la/siri-sx` (XML, `Authorization: Bearer <key>`), every 2 minutes
  (`kante/engine/crates/rt/src/fetch.rs`, `FeedKind::SiriSx`). The portal publishes no limit of its own for it; the
  engine keeps to SIRI-ET's (at least 30 s apart, at most 1500 a day) and backs off as for the other feeds. The key:
  `KANTE_OTD_SX_KEY`, else `"siri-sx"` in `otd.json`, else the SIRI-ET key. `KANTE_RT_SX_FILE=<file>` loads a saved
  document instead (offline, tests: `kante/engine/crates/rt/testdata/siri-sx.xml`).
- **Parsing** (`rt/src/situations.rs`, `parse_siri_sx`). Each `PtSituationElement` published and not `closed` (a
  `draft` or `pendingApproval` is left out; a number given twice counts in its highest version, and is left out when
  that one is closed): its id and version, validity periods, severity (the situation's, raised by a consequence's),
  priority, cause, planned, the stops it affects (`StopPointRef`, `StopPlaceRef` under `Affects`, its consequences'
  too) and the lines (`AffectedLine` and `AffectedVehicleJourney`: `LineRef`, `PublishedLineName`, with their
  operator). Its texts per language (`de-CH` read as `de`) come from the `PassengerInformationAction` with the
  `general` perspective among its `Perspective`s, which holds one `TextualContent` per size (S, M, L): the summary of
  the largest that has one in that language, the rest (reason, description, consequence, recommendation, duration)
  of the largest that has any, never sizes mixed; else SIRI 2.0's own `Summary` / `Description` / `Detail` /
  `Advice`. An answer without a `SituationExchangeDelivery`, or whose delivery says `Status` false, is an error:
  the situations already there stay (until they expire) and the feed's status says why.
- **Matching** (`SituationKeys`, `SituationIndex`). A stop ref becomes a station by its SLOID number
  (`ch:1:sloid:7000[:…]`), its UIC/didok number or the timetable's own stop id. A line by its name and agency:
  `ch:1:Line:<agency>:<name>` names it outright; an `slnid` with an `sboid` operator is matched through the agencies
  learned from SIRI-ET's journeys (`OperatorRef` → the timetable's agencies; the line's own operator, the
  situation's only for a line naming none); a line named with no operator known is taken only where it calls at the
  situation's stations. Each situation keeps its stations, lines and the box around its stations (naming none: its
  lines'). A ride gets a situation naming no line when it is boarded or left at one of its stations, and one naming
  lines only when on one of them (and, naming stations too, boarding, leaving or passing one). An area gets those
  with a station in it (their box only first). The index is sorted once and indexed by station and line; it is
  rebuilt with each answer and dropped 30 minutes after the feed stops answering.
- **API.** `Situations` (filter by stations, lines or a bbox, at a time or window, in a language; or by `ids`,
  whenever they hold); `Departures` and each ride of `Plan` carry the situations that apply as `SituationRef` (id,
  severity, summary, version). An engine without
  the feed gives none, and `SituationsResponse.available` is false. `GetMeta` lists the feature `situations` always
  (the deploy compares feature lists without live data); the feed's status is `FEED_SIRI_SX` in `realtime.feeds`.

## In the app

- `src/engine.ts`: `KANTE.situations()`; `Departures` and `Plan` ask in the app's language (German, French,
  Italian, else English, which the page's translation turns into the app's).
- `src/disruptions.ts` (pure, `tools/test_disruptions.mts`): whether the feed is up (`sxAvailable`: the feature
  and a `FEED_SIRI_SX` status with a count), a journey's alerts merged, "valid until" / "valid from" / "until
  further notice" (their own translation keys: a bare "From" is a place's word elsewhere).
- `src/app/disruptions-ui.ts` draws them:
  - **A stop's departure board** (`platforms.ts`): a banner under the stop's name with the most severe alert's
    summary and "+n" for the others. A tap opens the whole text of each, asked from `Situations` by their ids (an
    alert starting later in the hour, or during a ride later today, is found too) and kept by language, id and
    version for 5 minutes; "no more details" when the engine no longer has it.
  - **A journey's row** (`sheet-content.ts`): one line, the most severe alert on any of its rides.
  - **A journey's rides**: the same banner as the board, at the top of each ride with alerts.
  - **"Disruptions"** from the menu (and the map bar's layers): the alerts within 5 km of you, or in the map's area,
    as a page of its own (a layer `disruptions`, [back.md](back.md); it does not come back on reload). The page
    behind it is inert while it is up, as under Settings.
- Tang (`--warn`) for most alerts, rose (`--alert`) for severe and very severe ones, always with the icon. Texts
  in the app's own language are marked `translate="no"`: they stay as the operator wrote them.
- Nothing shows without the feed: the menu button appears only once the engine's meta names a working feed (the
  meta is asked again a few times, 3 minutes apart, while the feature is there and the feed is not yet). An older
  engine sends no alerts and is asked for none.
