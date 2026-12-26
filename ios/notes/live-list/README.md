# The live journey's list beside its step (for version 13)

Not to be merged: a log, two scenes and a wider cure to go on from. State of 26 Dec 2026.

## What is seen
On a followed journey at half height the list ends beside its step, and nothing puts it right.

| on the iPhone 17 Pro simulator | wrong |
|---|---|
| fixed journey (`tracking-pull:long`), the tests' red round | 1 of 5: first line cut by about 13 points |
| real journey Thun to Winterthur, 8 openings with the second go of #533 | 2 of 8: about 18 points too low, a faint rest of the line before above it |
| the same, 7 openings of 11 s, with #533 | 1 of 7: about 25 points too high, first line cut, for all 11 s |
| the same without #533 | 0 of 7 |

Too few to say whether #533 makes it more or less frequent.

## What is known
- **While the list still scrolls, iOS can drop the order to go to the next step.** A scroll of a third of a point is enough. Forced scene (`forced-step-change.patch`): 3 of 30 wrong without a cure, 0 of 30 with a second go 0.7 s later (#533).
- A line that comes or goes over the list at rest is followed by iOS itself, in one frame. The same during a scroll, in a small probe (`Probe.swift.txt`, ten moments from 0 to 600 ms).
- At the lowest height nothing may be sent: with 8 points of list to be seen `TripList.top(seen:)` is 0.72, and iOS keeps to that when the sheet rises.
- `alignmentGuide` on the step's mark did not move where `scrollTo` goes (456 instead of 450: the room was gone).
- The step's frame in XCUITest differs by 10 points between pictures that are the same: measure in the pictures.

## The guess
The second fault is about one line of what to do now (18 to 26 points). Perhaps a line such as "Live times unavailable" comes or goes while the list scrolls. Not proven: no log of a wrong opening yet.

## What is here
- `RiseLog` in `TrackingScreen` writes every order, line and height to Documents/rise.txt. **The app with it has not been compiled.**
- Scene `tracking-lines:Thun>Winterthur`: a line comes and goes at ten moments of a scroll. It needs a journey with live times.
- A wider cure, launch argument `-cure 2`: it looks again after every change of the step, the rows or the visible height, once nothing has changed for 0.7 s.
- `Look.swift.txt`: UI tests that open a scene again and again and keep pictures.

## Next
1. The log of one wrong opening of the real journey, then the cure for what it shows.
2. At least 40 openings with the cure and 40 without: at 1 in 10 fewer say nothing.
3. Instead of 0.7 s, the list coming to rest (scroll phase `idle`), if that proves as good.
