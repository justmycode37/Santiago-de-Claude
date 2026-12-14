# Line modes, colours and vehicle lengths in Germany and Austria (stream I)

## Categories (`categoryMode`, `src/line-colors.ts`)

The page takes a ride's mode from its category, and any category it does not know counts as a bus. Added:

| Mode | Categories added |
| --- | --- |
| train | ECE, ECM, FLX (FlixTrain), WB (WESTbahn), MEX, RS, CJX, REX, D. ICE, IC, EC, EN, NJ, RJ, RJX, RE, RB, IRE, R and S were already known. |
| tram | U (U-Bahn: the page draws a metro as a tram, as `engine-journey.ts` maps `Mode.METRO`), STR |
| boat | Fähre, FAEHRE, SCH |
| bus | unchanged. Bus, on-demand (ALT, AST, RUF), rail replacement (SEV, EV), N, X and EXB all fall to bus as before. |

**The engine (stream B or H) must set `Line.category`.** DELFI's `route_desc` is empty (feed-profile.md), so nothing
there gives the category. Seen in DELFI's `routes.txt` (December 2026):

- DB Fernverkehr's own routes have only a number as `route_short_name` ("42"). The kind is in `route_type`: 101 is
  ICE, 102 is IC/EC.
- ÖBB's routes are named by category ("RJX", "NJ", "ICE", "REX").
- FlixTrain is "FLX10" (route type 102). WESTbahn is "DRF" (route type 106).
- "DB Fernverkehr (Codesharing)" IC routes have route type 106: these ICs carry regional tickets.
- Regional routes start with the category: RE, RB, RS, MEX, S, U, …

Proposal for the engine:

1. Take the category as the letters before the number in `route_short_name`.
2. Where there are none: route type 101 gives ICE and 102 gives IC.
3. Otherwise use the basic mode's plain category, as `PLAIN_CATEGORY` in `engine-journey.ts` does.

## Colours (`lineColorOf`, `src/line-colors.ts`)

A line that is not in the colour table used to fall back to SBB red if it is long-distance or fast regional, and to
grey otherwise. In Germany and Austria that would put SBB's colour on DB's and ÖBB's trains. The fallback now goes by
operator:

| Operator, as the timetable names it | Colour | Applies to | Source (seen 14 Dec 2026) |
| --- | --- | --- | --- |
| `DB …`, `Deutsche Bahn …` | #EC0016 | long-distance and fast regional | bahn.de page CSS |
| `Österreichische Bundesbahnen`, `ÖBB …` | #E2002A | long-distance and fast regional | oebb.at page CSS (13 uses) |
| `WESTbahn` | #008FC8 | every line | westbahn.at `theme-color` |
| `FlixTrain…` | #73D700 | every line | DELFI `route_color` of FlixTrain's routes (flixtrain.de's own `theme-color` is #97D700) |

DB and ÖBB S-Bahn and other plain lines stay grey unless the table lists them. In the Swiss feed, DB Regio's RE lines
(Basel, Schaffhausen) are now DB red instead of SBB red. No other Swiss line changes.

## Labels: proposal for stream H (`src/app/journey-steps.ts`, not changed here)

The smallest edit:

```ts
// 174–175: the red of the kind, and the operator fallback above, for the new long-distance and fast regional categories
const LONG_DISTANCE = /^(IC|ICE|ICN|EC|ECE|ECM|IR|RJ|RJX|TGV|NJ|EN|PE|GEX|BEX|VAE|EXT|FLX|WB|D)$/;
const FAST_REGIONAL = /^(RE|IRE|RB|TER|MEX|CJX|REX|RS)$/;
// 231–232: U-Bahn lines are written like S-Bahn ones ("U2"); a tram as STR is a bare number like T/TRAM
if (/^(S|SN|U|R|RE|IR|IC|EC|ICE)$/.test(c)) return /^(S|SN|U)$/.test(c) ? c + n : `${c} ${n}`;
if (c === 'B' || c === 'T' || c === 'BUS' || c === 'TRAM' || c === 'STR') return n;
```

Everything else already reads right: "RJX 860", "FLX 10", "CJX 5" and "MEX 13" come from the last line,
`${c} ${n}`.

## Coach order and occupancy

Plan decision 12: Germany and Austria publish neither a coach order nor an occupancy forecast in the open.

- `loadTrain` (`src/train-formation.ts`) does not ask for either at a station in those countries.
- The journey's boarding strip (`src/app/boarding-strip.ts`) is not shown there at all.
- The station view gets "no coach order" and shows the platform's sectors only.
- The check is `hasAtStation` / `hasAtStop` (`src/stop-region.ts`). It looks up the station's country
  (`countryOf`, `src/station-id.ts`), then that country's region and its features (`src/regions.ts`). A country no
  region lists, or a station whose id does not say its country, counts as the first region (Switzerland). So the
  Swiss timetable's stations abroad (Milano Centrale) keep what they had.
- Once the answers carry `feed` (stream C), going by the trip's feed (`feedHas(leg.feed, 'formation')`) is the better
  key: a Swiss-feed ICE at a German station would then keep its SBB coach order.

**Option for the project owner:** ÖBB's coach order exists only on an unofficial web backend (data-sources.md
section 8). The app does not use it, because it is not an open interface and could change or close without notice.

## Vehicle lengths (`makeOfLine`, `src/live-layout.ts`)

These lengths are used for the live vehicles drawn on the map. Germany has live data; Austria has none (plan
decision 12).

| Vehicle | Length | Source |
| --- | --- | --- |
| ICE 4 | 7 cars 202 m, 12 cars 346 m, 13 cars 374 m; middle car 28.75 m | de.wikipedia "ICE 4" infobox |
| ICE 3 (BR 403/406, 407/408) | 200.84 m / 200.72 m | de.wikipedia "ICE 3" infobox |
| ICE T (BR 411 / 415) | 184.4 m / 132.6 m | de.wikipedia "ICE T" infobox |
| Railjet coach (Viaggio Comfort) | 25.98 m; a Railjet is 7 coaches and a Taurus (~19.3 m, not checked) | en.wikipedia "Siemens Viaggio Comfort" |
| Stadler KISS car | 25 m | en.wikipedia "Stadler KISS" |
| S-Bahn ET 423 / ET 430 unit | 67.4 m / 68.3 m (often two or three coupled) | de.wikipedia "DB-Baureihe 423/430" |
| Munich U-Bahn C | 115 m, 6 cars (19.78 m end, 18.82 m middle) | en.wikipedia "MVG Class C" |
| Trams, buses | default stays: tram about 41 m in 5 sections; articulated bus 18 m; PostAuto 12 m | — |

What the code draws:

- RJ, RJX: 19.3 m + 7 × 25.98 m (207.5 m with gaps).
- WB: 6 × 25 m.
- ECE, ECM, FLX, D: the long-distance default.
- An ICE is 133–374 m depending on the type, and the category does not say which, so it stays at the long-distance
  default of 12 × 25 m (300 m).
- A metro (U-Bahn) is 6 × 19 m. It used to be 3 × 20 m. No Swiss line is affected, because Lausanne's m1 and m2 have
  their own entry.
- A German S-Bahn stays at the regional default of 100 m, because the category S is shared with Switzerland.
- Not checked: Vienna U-Bahn (Type V/X), German trams, Austrian Cityjet. The page's defaults are close to them.
