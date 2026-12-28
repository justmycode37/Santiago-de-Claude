# Search evaluation

Scores the search bar against about 2,100 queries for 424 real targets, the way people type them, and grades what
the first rows show. It is the before/after measure for changes to the search: offline, the same numbers every run.

```bash
npm run search-eval                                   # score the page's search, and Kante's Search alone
npm run search-eval -- --group stop --show 10         # one group, with ten cases it gets wrong
npm run search-eval -- --update-baseline              # after a change that is meant to move the numbers
npm run search-eval -- --kante http://127.0.0.1:8115 --fresh --check   # gate an engine being worked on
npm run search-eval -- --suite kinds                  # also: --suite reverse, --suite li
```

## How the cases are made

1. **`prepare.mts --targets`** picks 424 targets from data the search does not ask, so where the right answer lies is
   known: stops of every kind, stations and platforms from ATLAS (`data/stops/platforms.js`), addresses, named places and kinds
   of place from OpenStreetMap's amenities across Switzerland (`data/places/ch/osm-amenities.json.gz`, `toilets-ch.json`), towns and postcodes. → `targets.json`
2. **Subagents** (GPT-6.2 Sol, reasoning high, ten batches) write five queries per target as people would type them:
   `exact`, `casual`, `partial` (stopped mid-word), `typo`, `alias` (Genf, HB, Gare de …), `descriptive`
   ("Thun train station", "nächste Apotheke"), and say whether a query only makes sense on the spot. They see the
   names, never the coordinates. → `queries.jsonl` (the batches one after the other)
3. **`prepare.mts --cases`** joins the two: a query that only makes sense on the spot is asked with the map near its
   target, one that says where with the map in another town. → `cases.json`

## How they are scored

- **`eval.mts`** runs every case through the page's own `search()` (`apps/web/src/app/search-places.ts`, the parts of the
  page it imports stubbed, as in `apps/web/tests/test_walk_nav.mts`) and through the Kante engine's `Search` alone.
  The rank of a case is where the first right answer is in the list (within the first ten): **top1**, **top3** (the
  rows shown before "Show more"), **top10**, **MRR**, **empty**; per kind of target and per way of typing.
- **`answers.json.gz`** holds the sources' answers (swisstopo, Photon, the live engine), with only the fields the
  page reads, and a run replays them. `--record` asks for those missing (about 2 minutes; `--shard k/n` for runs
  side by side). An engine's answers are keyed by the whole request (every `SearchRequest` field that is set,
  `Reverse`'s point).
- **`--kante <url>`** asks another engine (the page's requests to the live one go to it too); its answers go to
  `answers.<host>.json.gz` (`answers-<suite>.<host>.json.gz`), so the live engine's stay. `--fresh` asks it again
  for everything the run needs: an engine being worked on answers differently after each build. The page's engine
  client is asked for GetMeta before the first case, so every case sees the engine's features. A full `--record`
  against another engine prunes only that engine's store, never the web answers.
- **Photon is left out** unless `--photon` is given: its public server shuts out a client that asks more than about
  once a second (for the whole machine: tell other tools when you record), so recording it takes hours; its answers
  are recorded for the place and category groups and the `li`, `kinds` and `reverse` suites. Without it the page's
  place names and kinds of place score low, as the page does when Photon does not answer. Wikidata, which the page
  and `enrich()` ask for photos, allows a client like this one 10 requests a minute: it is asked once per 6.5 s.
- **Recording** waits for slow answers: what the page asks depends on how fast they come, so with `--record` a case
  runs again once its requests are answered, until it asks for nothing new (a replay then needs nothing more).
  Answers turned away (429, 5xx) are not kept. The table a recording prints can be off for that reason; run again
  without `--record` for the numbers.
- **`baseline.json`** is the rank of every case at the last `--update-baseline` (with the live engine); a run shows
  the change in top-3 share (Δ) and the cases that left the top 3. **`baseline-photon.json`** is the same with
  Photon, the page as people get it, for the groups whose Photon answers are recorded (`--photon --group
  place,category`). `--update-baseline --group …` replaces only those cases' ranks.
- **`--check`** exits 1 when the page's top-3 share fell below the baseline's, and also when it cannot compare: no
  baseline for these options, a case the baseline has no rank for, or an answer needed that is not recorded.

## The other suites

`--suite` picks one; each has its cases (`cases-<suite>.json`, made by `prepare.mts --suites` from points that
`osm-points.py` reads out of Geofabrik's Switzerland, the engine's, and Liechtenstein), its answers and its
baseline (`baseline-<suite>.json`).
They measure moving the app's place lists, pin labels and Liechtenstein's search onto the engine, against what the
app does today; the engine side needs the features of `engine/proto` at commit 85b26bfe, and an engine without them is
reported as not able to answer (`--check` then fails).

- **`li`**: Liechtenstein's stops, addresses, named places, postcodes 9485–9498 and villages, scored like the main
  cases. Its queries are made by rule (the name; lower case without commas; cut short), not by subagents.
- **`kinds`**: about 300 pairs of a kind of place (`CATEGORIES` of `apps/web/src/places.ts`, the ones a newcomer or driver
  looks for three times as often) and a city, town or village of Switzerland or Liechtenstein (`--group city`, …, or
  a kind's label). The reference is the category's list as the app makes it today: Photon's reverse search by the
  kind's OpenStreetMap tags (1.5 km, 6 km when that finds fewer than six; the town halls' names filter), the 30
  nearest, their details from OpenStreetMap's API and Wikidata (`enrich()`), ranked as `apps/web/src/app/categories.ts` ranks
  them (`PlaceSearch.search(…, { via: 'photon' })`). The candidate is the same call with `via: 'engine'`: the
  engine's `Search` with `tags`, `named`, `near` and `radius_m`, its places listed by `nearestFirst` (one without a
  name as if 250 m further away), the 30 nearest and the 30 nearest with a name (`nearestPool`) ranked alike (by
  `prominence`, else the details it carries; Wikidata's photo when the engine lacks `search-pictures`). Scored:
  **rec40**, the share of the app's places among the engine's answer (the same OpenStreetMap object when both say,
  else the same name within 50 m); **rec10**, of the ten the app shows first; **pool**, among the places
  `categories.ts` ranks (`nearestPool`); **near5**, of the app's five nearest among the
  five the engine's list shows first (**near5 named**: among its first five with a name); **empty**; the share of the
  first ten with a **photo**, **opening hours**, a **website**, and the same for the places both list; how many have
  no name (**unnamed**, **unnamed/5**); and the median distance to the first place listed, for the utility kinds
  (cash machines, toilets, car parks, …) and the others apart.
- **`reverse`**: about 500 dropped pins: 450 a few metres off an address (Switzerland, and 30 in Liechtenstein) and
  50 right on a named place. The reference is `PlaceSearch.reverse()` (Photon: a named place within 30 m, else the
  house or street, "Near …" beyond 80 m; `via: 'photon'`); the candidate is the same call with `via: 'engine'`, the
  engine's `Reverse` with that rule applied to its answer and `dist_m` (an engine without `reverse-poi`: its address
  search, as the app did). Scored: the share of the same label (**exact**) and of the same place or street ("Near" and
  house numbers aside), how often each **says nothing**, and on the named places how often each names it. `--show
  <n>` lists pins labelled differently.

Their baselines hold each case's scores at `--update-baseline` and the engine they came from; `--check` exits 1
when the baseline or an answer is missing, the engine cannot answer, or its mean (rec40; the same-place share) fell
below the baseline's. `--parallel <n>` runs n of their cases at once (6 when recording); each server is still asked
no more often than above.

### Recorded on 2026-12-09 (the live engine, before the move)

| | top-1 / top-3 / top-10 % |
|---|---|
| place, with Photon (`baseline-photon.json`) | 89.0 / 93.0 / 94.0 (without Photon 83.9 / 87.6 / 88.6) |
| category, with Photon | 54.0 / 59.2 / 61.2 (without 50.8 / 54.8 / 56.8) |
| `li`, with Photon (`baseline-li-photon.json`) | 87.9 / 95.7 / 98.6; Kante alone 42.9 / 46.4 / 47.9 |

- `kinds`: the live engine cannot search by tag. The app's lists are empty for 0 % of the cities' pairs, 9.5 % of
  towns', 29 % of villages', 13 % of Liechtenstein's; of their first ten, 18 / 6 / 10 / 8 % have a photo.
- `reverse`: the engine's label is the same place or street as the app's for 75.4 % of the pins (houses 88.6 %,
  Liechtenstein 0 %, on a named place 10 %; the app names that place 80 %, the engine never).
- Liechtenstein: the engine's OpenStreetMap extract (Geofabrik's Switzerland) has only a strip of it along the
  Rhine, so its search finds no address and few places there; `osm-points.py` also reads Geofabrik's Liechtenstein
  for the cases.

## The judges

A rank says whether the right answer is there; the judges say how good the list is to the person (the town instead
of the stop, a nearer branch, a pharmacy 4 km away). `--judge-out <file>` writes the lists not graded yet: the
query, what was wanted, where the map is and the first three rows, each keyed by all of that. Subagents grade each
0–3, appended to `judged.jsonl` (a later grade of the same list wins), and every run shows the mean grade per group. A change to the search changes only some
lists, so only those need grading again: run, `--judge-out`, have them graded, run.

## Rebuilding

New targets: `node tools/search-eval/prepare.mts --targets --out <dir>` (the subagents' batches go to `<dir>`), queries
from the subagents into `queries.jsonl`, `node tools/search-eval/prepare.mts --cases`, then `--record` and
`--update-baseline`. A full `--record` drops the answers no case asks for.

The other suites: `uv run --no-project --with osmium python -I tools/search-eval/osm-points.py <switzerland-latest.osm.pbf>
<liechtenstein-latest.osm.pbf> <points.json.gz>` (about 15 minutes), `node tools/search-eval/prepare.mts --suites --osm <points.json.gz>`, then
`--suite <s> --record` (Photon: at most one request per 1.5 s, `--pace`) and `--update-baseline`.
