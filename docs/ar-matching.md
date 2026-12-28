# What the AR camera reads, matched once for all apps

`engine/rust/crates/sight` answers two questions about one picture: **which stop does this sign name** (`sign`), and **which departure does this vehicle's display
show** (`display`). The app gives the text with its place in the picture, and the stops or departures nearby; it gets the match and how sure it is. Nothing in it asks
a network, a clock or a file, and it needs none of the engine's data, so it also works where the engine does not.

The website, the iPhone and Android all use it and have no matching of their own. Following a vehicle from picture to picture, and what is said to the person, are not in it.

## How good it is

The same text and the same truth, with what each app did itself before December 2026 (the iPhone's rules were a copy of the website's).

| | Website and iPhone, before | Android, before | Shared |
| --- | --- | --- | --- |
| 162 photos of signs: the right stop | 106 | 118 | 118 |
| ... a wrong stop | 0 | 0 | 0 |
| ... of the 10 that show their bay or platform, read | 0 | 0 | 2 |
| 903 pictures of trams in Bern: the right departure / a wrong one | 316 / 2 | 313 / 2 | 334 / 2 |
| 836 more, kept apart and only looked at to check | 204 / 8 | 200 / 8 | 261 / 8 |

What these pictures cannot show: they were all taken beside the stop, and the displays are all German. The rules for a missing position, for signs of other places and for
other languages rest on written cases (`shared/ar-cases`) and on the same photos with the position taken away or moved 30 km: without one, 59 are named and none wrong.
A wrong departure in Bern is nearly always a second vehicle in the same picture. The departures of these pictures have no stops on the way, so the rules for "via" rest on written cases too.

One picture takes well below 0.1 ms on a PC, a photo or a bus full of adverts up to 30 ms (`cargo run --release -p kante-sight --example speed`). The list of the whole
country's stops takes about 50 ms once.

## Where the three answered differently

| | Website and iPhone | Android | Shared, and why |
| --- | --- | --- | --- |
| **A name in several pieces of text** side by side | not joined | joined, however far apart | Joined up to a gap of two letter heights: the reader often cuts a name, but two signs beside each other are not one |
| **"Roche VD"** when the sign says "Roche" | not found | found within 80 m | Android's. Signs leave the canton out |
| **Two nearby names fit one text** ("Centro Studi 1" and "2") | the nearer stop | the nearer stop | The one that fits better, and a number in the name must be the same. The nearer one was simply wrong |
| **Names of up to 5 letters** | one wrong letter allowed | must be exact | Android's. One letter makes another name of them, and all short names in the photos were read exactly |
| **Is the name large enough?** | larger than most text | or nearly the largest | Either is enough |
| **ß, "Bhf", "HB"** on signs | left as they are | written out | Written out, as for displays |
| **A sign with a bay** ("Kante B", "Quai A") | letters only after "Kante", A to H; the first of two counts | after any such word; two of them say nothing | Android's, and also above the name, as in Geneva. A list ("A und B", "31/32") says nothing |
| **Two stops with one name** beside each other | the nearer one | the nearer one | The one that has the bay or the destination on the sign; both stay possible if that does not tell them apart |
| **"Gleis 7B"** where the posts say 7A or 7A-D | platform 7, whatever the letter | only the same label | 7B can be 7A-D, but not 7A |
| **The bay from a destination** on the sign | some wrong letters allowed; most votes win | exact; any contradiction says nothing | Some wrong letters allowed, but a contradiction says nothing, and the stop's own name is no destination (a train may end here) |
| **A sign of another place** than the position says | from 1500 m | from 500 m, but only for a name that stands alone | 1500 m, and only for a name that stands alone in the picture. Else signs that list destinations raise a false alarm |
| **No position** | the best name if it leads clearly | only a nearly exact one; sure of it only if exact and the only one | The best name if it leads clearly; sure of it only if nearly exact, alone, and no other place has it ("Kehlhof" and "Stäfa, Kehlhof"). The others are given too |
| **"Out of service"** | in German and English; "Depot" and "Garage" anywhere in the text | also French and Italian; "Depot", "Garage", "Dienstfahrt" and "Extrafahrt" only alone | Android's. The website takes the advert "Garage Wenger AG" on a tram for it. Where "Winterthur, Depot" leaves, "Depot" is a destination, and "9 Depot" is a tram that still takes people |
| **"9 via Bern"** | taken for the 9 to Bern | the way counts less, but still just enough | Not enough on its own |
| **A stop on the way** of the wanted departure stands on the display | taken for the wanted ride | not compared | It counts only behind "via". "10 Zytglogge" is a 10 that ends there: taken for the wanted ride, it would send people onto the wrong tram |
| **Two displays in one vehicle's box** ("9 Rüti" above "10 Wabern") | nothing, if both are read whole | the 9 may go with Wabern | A number goes with the destination in its own row |
| **Two displays side by side**, read as one row | the numbers and names mix | the numbers and names mix | Split at the widest gap where both sides have a number and a name, also where the board does not have that line. In one single text no number is trusted |
| **Another word beside the name** ("Kreuzlingen Hafen" for Kreuzlingen) | taken for it | taken for it | A word behind the name makes another place of it. One before it does not (the 12 to Holligen shows "Inselspital-Holligen"), unless the name is only "gare" or "Bahnhof". "Ost" is never "West", on signs too |
| **Two towns with a stop of one name** ("Bern, Markt", "Thun, Markt"), same line | either | either | The one whose town is read; without it, unclear |
| **"061"** | no line | no line | A line, where the board has it (Arosa) |
| **"S 7"** written apart | the 7 | the 7 | The S7 |
| **Only one departure** to compare with | unsure text left out (below 0.7) | all text from 0.3 | Left out: nothing else could prove a misreading wrong |
| **The wanted line ends early**, and that is not in the timetable | said after two pictures | said after two | The match says so for the one picture; how many are needed is for the next step |

## Choices for the owner

These are not right or wrong. What stands first is built in now.

1. **From how far away does a sign contradict the position?** 1500 m (website) or 500 m (Android). Nearer finds more mistakes of the position, but also more signs that only point to the next village.
2. **Two bays' destinations on one sign:** say nothing (Android) or take the one with more votes (website).
3. **Is one picture enough for "not in service"?** For the next step, following a vehicle. The website says it after one, Android after two.
4. **"Extrawagen"** is not taken for out of service, as in all three apps today.

## What it still cannot do

A name written over two rows ("Petit-Lancy-" above "Place"), names of two or three letters ("Zug", "Au"), and a platform number that stands alone without a word like "Gleis" are not
read, as in all three apps. Of the 44 photos not named, most were read too badly.

A display is only compared with what the app gave. A test shows the lines and destinations of every hundredth stop of the timetable, each in three ways (in one piece, cut into
words, beside another line's display). With the departure on the board, 74 of 100 are named and none wrong. Without it, 37 different ones pass for another with nearly the same
name ("Pont Chauderon" for "Chauderon"). So the apps must not say "get on" from an incomplete list.
Two displays read as one never gave the number of one with the name of the other, but for lines without a number ("EXT", "R"): those cannot be told from a name.

## What the apps must still do themselves

- **Only one vehicle can be the wanted one.** If two in a picture seem to be, neither is (Android). The match looks at one vehicle at a time.
- **"Get on" needs more than the display.** Android also asks that the list of departures is complete and fresh, and that every departure with this display stops here and where one gets off.
  `departures` in the answer names all of them, so this can be checked.
- **How the answer moves from picture to picture**: two pictures that contradict each other, when a new text takes back an old "get on"
  (`contradicts` in the website's `artrack.ts`), and how long a picture counts.

The next step, following a vehicle, will take these over.

## How the apps call it

Through the one door to all shared rules ([`crates/rules`](../engine/rust/crates/rules/README.md)): `{"sight": {"camera": 1, "ask": "sign", "with": {…}}}`. `camera` is a number the app
chooses. For each of them it keeps what is made ready once (stops, country, departures), so a picture brings only its text; `forget` frees that. Two cameras can be asked at the same time.
A text is `[text, how sure, x, y, width, height]`, a box `[x, y, width, height]`: shares of the picture from the top left. Positions are longitude, latitude.
What is counted ("stop", "edge", a departure) is its place in the list the app gave, from 0.

| Asked | With | Answer |
| --- | --- | --- |
| `reach` | `accuracy` of the position in metres | `metres`: how far away a stop can be |
| `stops`, when those around change | `stops`: `{name, distance, edges: [label], services: [{edge, lines, destinations}]}`, at most 40, the nearest first. `edge` null: not known. What leaves by the live departures is a service too | `{}` |
| `country`, once | `names`, `at`: longitude and latitude of each, one after the other | `{}` |
| `sign`, for each picture | `texts`, `aspect` (width / height), `position` (null: not known), `likely`: the stop the app takes for the one here while no name is read | `stop`: `{stop, score, distinctive, at, name}` (its place in the country without a position), `sure`, `others`, `plate`, `edge`: `{edge, destination, maybe}` (`destination` null: its label was read), `lines`, `elsewhere`: `{hit, distance}` (its place in the country) |
| `departures`, when they change | `departures`: `{line, destination, vias}`, `wanted`, `before`: the wanted ride's stops before one gets off | `displays`: for each a name of what its display shows. The same name: the same display, also on another board. null: line or destination missing |
| `display`, for each vehicle in each picture | `texts`, `vehicle` (a box), `score`, `others`: the boxes of the other vehicles | `texts` on its display, `quality`. To be kept, and compared again when the departures change |
| `compare` | the answer of `display` | `shows`, `sure`, `departures`: for each display it can be, all departures that have it; `endsBefore`: the stop where the wanted line ends too early |

`shows` is `nothing` (too little text), `outOfService`, `wanted`, `other` (surely not the wanted one: one or up to three displays, or `endsBefore` alone),
`unlisted` (a number and a name that do not leave here) or `unclear`.

A call costs next to nothing beside reading the text, which takes 50 ms and more (`cargo run --release -p kante-sight --example speed`). On the website, through
WebAssembly, on a desktop: a sign 0.1 ms (at most 27), a display 0.1 ms (at most 15); making the country's 27,000 stops ready 100 ms, once.

**In the apps' tests**, which run on a computer without the engine's library, the same code answers through a pipe: `cargo build -p kante-rules --example door` makes a program that
takes a question as a line and gives the answer as a line. An app that is built without the library, or runs on a phone with 32 bits, has no matching: its camera then names nothing.

How long something read stays valid, the compass, and which stop is likely without a sign stay with the app until the next step. So does what follows from several pictures.
The parser for signs inside stations (`signloc.ts`: sectors, exits, arrows) belongs to indoor positioning and is not in here.
