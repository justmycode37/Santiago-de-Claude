# What the AR camera reads, matched once for all apps

`engine/rust/crates/sight` answers two questions about one picture: **which stop does this sign name** (`sign`), and **which departure does this vehicle's display
show** (`display`). The app gives the text with its place in the picture, and the stops or departures nearby; it gets the match and how sure it is. Nothing in it asks
a network, a clock or a file, and it needs none of the engine's data, so it also works where the engine does not.

No app uses it yet: the website, the iPhone and Android still have their own rules. Following a vehicle from picture to picture, and what is said to the person, are not in it.

## How good it is

The same text and the same truth for all three. The iPhone's rules are a copy of the website's.

| | Website and iPhone | Android | Shared |
| --- | --- | --- | --- |
| 162 photos of signs: the right stop | 106 | 118 | 118 |
| ... a wrong stop | 0 | 0 | 0 |
| ... of the 10 that show their bay or platform, read | 0 | 0 | 2 |
| 903 pictures of trams in Bern: the right departure / a wrong one | 316 / 2 | 313 / 2 | 316 / 2 |
| 836 more, never used for choosing the rules | 204 / 8 | 200 / 8 | 204 / 8 |

What these pictures cannot show: they were all taken beside the stop, and the displays are all German. The rules for a missing position, for signs of other places and for
other languages rest on written cases (`shared/ar-cases`) and on the same photos with the position taken away or moved 30 km: without one, 64 are named and none wrong.
A wrong departure in Bern is nearly always a second vehicle in the same picture.

One picture takes well below 0.1 ms on a PC, a photo or a bus full of adverts up to 30 ms (`cargo run --release -p kante-sight --example speed`). The list of the whole
country's stops takes about 50 ms once.

## Where the three answered differently

| | Website and iPhone | Android | Shared, and why |
| --- | --- | --- | --- |
| **A name in several pieces of text** side by side | not joined | joined, however far apart | Joined up to a gap of two letter heights: the reader often cuts a name, but two signs beside each other are not one |
| **"Roche VD"** when the sign says "Roche" | not found | found within 80 m | Android's. Signs leave the canton out |
| **Names of up to 5 letters** | one wrong letter allowed | must be exact | Android's. One letter makes another name of them, and all short names in the photos were read exactly |
| **Is the name large enough?** | larger than most text | or nearly the largest | Either is enough |
| **ß, "Bhf", "HB"** on signs | left as they are | written out | Written out, as for displays |
| **A sign with a bay** ("Kante B", "Quai A") | letters only after "Kante", A to H; the first of two counts | after any such word; two of them say nothing | Android's, and also above the name, as in Geneva. A list ("A und B", "31/32") says nothing |
| **The bay from a destination** on the sign | some wrong letters allowed; most votes win | exact; any contradiction says nothing | Some wrong letters allowed, but a contradiction says nothing |
| **A sign of another place** than the position says | from 1500 m | from 500 m, but only for a name that stands alone | 1500 m, and only for a name that stands alone in the picture. Else signs that list destinations raise a false alarm |
| **No position** | the best name if it leads clearly | only a nearly exact one, marked as uncertain | The best name if it leads clearly; sure of it only if nearly exact and alone. The others are given too |
| **"Out of service"** | in German and English; "Depot" and "Garage" anywhere in the text | also French and Italian; those two only alone | Android's. The website takes the advert "Garage Wenger AG" on a tram for it. And where "Winterthur, Depot" leaves, "Depot" is a destination |
| **"9 via Bern"** | taken for the 9 to Bern | the way counts less, but still just enough | Not enough on its own |
| **The way there** of a departure ("via") | compared too | not compared | Compared, for a little less |
| **Only one departure** to compare with | unsure text left out (below 0.7) | all text from 0.3 | Left out: nothing else could prove a misreading wrong |
| **The wanted line ends early**, and that is not in the timetable | said after two pictures | said after one | The match says so for the one picture; how many are needed is for the next step |

## Choices for the owner

These are not right or wrong. What stands first is built in now.

1. **From how far away does a sign contradict the position?** 1500 m (website) or 500 m (Android). Nearer finds more mistakes of the position, but also more signs that only point to the next village.
2. **Two bays' destinations on one sign:** say nothing (Android) or take the one with more votes (website).
3. **Is one picture enough for "not in service" and "ends before your stop"?** For the next step, following a vehicle. Android asks for two of "not in service" and one of the other, the website the other way round.
4. **"Extrawagen"** is not taken for out of service, as in all three apps today.

## What it still cannot do

A name written over two rows ("Petit-Lancy-" above "Place"), names of two or three letters ("Zug", "Au"), and a platform number that stands alone without a word like "Gleis" are not
read, as in all three apps. Of the 44 photos not named, most were read too badly.

## How the apps will call it

- `sign::Nearby::new(stops)` once when the stops around change, `sign::Country::new(names)` once; then `sign::read(texts, width / height, here, country)` for each picture.
- `display::Board::new(departures, wanted, before)` when the departures change; then for each vehicle in each picture `display::observe(...)`, which can be kept, and
  `display::compare(observation, board)`. So what was seen a second ago can be compared with newer departures.
- Everything is counted by its place in the lists the app gave, and places in the picture are shares of its width and height from the top left.
- How long something read stays valid, the compass, and which stop is likely without a sign stay with the app until the next step.
- The parser for signs inside stations (`signloc.ts`: sectors, exits, arrows) belongs to indoor positioning and is not in here.
