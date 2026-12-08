# Less time outside: results

Run on 7 December 2026: 3 000 trips (1 670 within a city, 846 between a city and its suburbs, 480 between cities)
on eight weekdays from 16 November to 3 December 2026, the engine built from the timetable and OpenStreetMap of
3 December. Replayed against the Ist-Daten of the same days: 2 501 trips whose every ride was found in them.
Weights `cold` (open 1, roof 0.5, underground 0.25, indoors and in a vehicle 0). Figures are means per trip unless
said otherwise.

## Where the minutes outside are

| | by the timetable | as it went |
|---|---:|---:|
| outside, fastest journey | 16.1 min | 19.8 min |
| of it walking | 14.6 | 14.3 |
| of it waiting | 1.5 | 5.5 |

Walking to the first stop and from the last is most of it. Waiting is small on paper and grows threefold in reality:
vehicles late, and a quarter of trips (25 %) miss a change.

## What a mode could save (as the trips went)

| policy | outside | walking | waiting | later than fastest | missed a change |
|---|---:|---:|---:|---:|---:|
| fastest (today) | 19.8 | 14.3 | 5.5 | – | 25 % |
| fastest + live departures | 16.6 | 14.3 | 2.4 | 0 | 25 % |
| less outside, plain | 17.9 | 11.2 | 6.7 | +3.0 | 31 % |
| less outside, plain + live | 14.0 | 11.2 | 2.8 | +3.0 | 31 % |
| **less outside, risk-aware** | 17.8 | 11.3 | 6.5 | +1.8 | 19 % |
| **less outside, risk-aware + live** | **14.0** | 11.3 | 2.7 | **+1.8** | 19 % |

- *less outside*: of every journey found, the least `arrival + 2 × weighted minutes outside`, arriving at most 10
  minutes after the fastest. *Risk-aware* also counts each change's chance of being missed (below) times the next
  ride's headway, in time and outside. *Live*: leave home when the first vehicle really leaves, and wait out a change
  at the nearest indoor space when there is time to walk there and back.
- **Risk-aware + live: −5.8 min outside (−29 %) for +1.8 min.** Per trip: 29 % save 5 minutes or more (13 % save 10 or
  more), 18 % save 2–5, 18 % save 0.5–2, 30 % about the same, 5 % are worse. 64 % arrive at the same time, 13 % earlier, 23 % later
  (10 % by more than 6 minutes).
- **Live departures alone: −3.2 min, at no cost**, but concentrated: 62 % of trips gain nothing, 5 % gain 5 minutes or
  more (the late and cancelled vehicles).
- Where the route changes, it is nearly always by riding closer to the door: about 6 minutes less walking to and from
  the stops, for half a change more.
- By the timetable alone the mode saves 3.5 min at w = 2 and a 10-minute cap (2.9 at w = 1 and 5 minutes; 4.0 at
  w = 4 and 15 minutes): the trade flattens quickly.

## Other weights

Risk-aware + live against the fastest journey, as the trips went (`--weights`):

| weights | outside today | with the mode | saved | 5 min or more | later |
|---|---:|---:|---:|---:|---:|
| cold (roof 0.5, underground 0.25) | 19.8 | 14.0 | −5.8 (−29 %) | 29 % | +1.8 |
| rain (roof 0.1, underground 0) | 16.5 | 12.4 | −4.1 (−25 %) | 31 % | +2.3 |
| only indoors counts (heat without shade data) | 24.1 | 15.8 | −8.3 (−34 %) | 31 % | +1.7 |

## Changes break more than the engine assumes

| time to spare at the change | changes | missed |
|---|---:|---:|
| 0–29 s | 590 | 49 % |
| 30–59 s | 330 | 32 % |
| 1–2 min | 562 | 20 % |
| 2–4 min | 706 | 12 % |
| 4–8 min | 369 | 6 % |
| 8 min or more | 99 | 3 % |

The engine plans changes with no margin by default, and a third of its changes leave less than a minute. Replacing
a walk with a ride adds a change, so a mode that only counts minutes outside misses more (31 % of trips) and arrives
3.0 minutes later; counting the risk brings misses below today's (19 %) and the cost to 1.8 minutes. This holds
whatever the weather: the planner's own reliability would gain from it.

## Caveats

- Shelter data is OpenStreetMap's: 27 % of Swiss boarding points are known to have a roof, 6 % an indoor space
  within 4 minutes. Unknown counts as open, so waits are, if anything, counted as more exposed than they are.
- A walk's covered share is what the engine's chosen way has; the walk itself was not routed to prefer cover (the
  engine cannot yet), so walking savings are a lower bound.
- The replay follows the plan with timetable replanning on a miss; a traveller with live data would sometimes do
  better. Rides not found in the Ist-Daten (17 % of trips) are left out.
- One season, weekdays, 06:30–20:30; no weather data: the weights stand in for "it is cold".
