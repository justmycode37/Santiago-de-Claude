# Prices

Which ticket or travelcard is cheapest for somebody is worked out once for all three apps, in `engine/rust/crates/fares` (`kante-fares`), from the trips they confirmed. The apps ask it on the device
through the [door for small rules](../engine/rust/crates/rules/README.md). The [example fares](../shared/example-fares/README.md) say what must come out.

It is only functions: trips, profile and time go in, an answer comes out. No network, clock, file or word of text, and nothing of the engine's data. What somebody travelled and which travelcards they
have never leaves the device: this is never asked of a server. An app without the rules (an Android build made without their library) shows no prices and suggests nothing.

| Function | Answers |
| --- | --- |
| `advise` | Every way to pay for travelling on as in the last 30 days, the cheapest first; what it saves; the way travelled most |
| `spending` | What each of the last 30 days cost |
| `last_paid` | What the last trip from here to there cost |
| `shown` | The price beside a journey's ticket |
| `connection`, `quote` | What transport.opendata.ch answered: the one connection that is exactly this journey, and its fare |

The apps keep the storage, the requests to transport.opendata.ch, the switch "Trip history", and all words:

| App | Asks | Says it in words |
| --- | --- | --- |
| Website | `src/fare-rules.ts`, `src/pricing-history.ts` | `src/extensions/fares/`, `src/app/fare-words.ts` |
| iPhone | `Addons/Model/FareRecommender.swift`, `FareStore.swift`, `Journey/Model/FareQuote.swift` | `Addons/Model/FareWords.swift`, `FareQuote.swift`, `Addons/Fares/` |
| Android | `fares/FareOptimizer.kt`, `FareHistoryStore.kt`, `PublicFareLookup.kt` | `FareOptimizer.kt`, `JourneyFare.kt`, `FaresScreen.kt` |

## The rules

- **Prices** are SBB's, second class, in `tariff.rs`, by the day from which they hold. Checked on sbb.ch on 28 December 2026. A new tariff is a new entry there and new examples.
- **The last 30 days** are Swiss days, today among them. Trips that have not left yet or are marked as not `confirmed` do not count; a trip kept twice counts once. A day on which a fare is missing is left out and counted as missing.
- **A reduced fare nobody knows** is half the full one, and the answer says so.
- **Passes and the GA** only where all routes are within the GA's area. Each day takes the cheapest of tickets, Day Pass for the Half Fare Travelcard, Saver Day Pass (at the price the traveller expects)
  and Friends Day Pass for Youth (CHF 80 for one to four, all under 25).
- **A day pass holds until 05:00 of the next day**: the way home after midnight is in it. It counts when the train leaves, as the apps do not keep when it arrives.
- **Age** decides: under 25, exactly 25, adults, seniors. At 64 the GA for seniors is for women, so it is asked. Without an age no travelcard and no pass for young people is
  suggested.
- **A GA paid monthly** runs at least six months.
- **At the same price** the first of tickets, Half Fare Travelcard, GA for a month, GA for a year, GA paid monthly.
- **A value that cannot be read** (an age of -1, a fare that is a word) counts as not said; the rest stays.
- **Amounts** are whole numbers inside, rounded to the Rappen once, half a one up.

## Choices

Not rules of SBB but ours; they can be changed.

- Somebody with a GA is advised to buy nothing, and sees "GA" where a price would be. Only the iPhone app asks whether they have one.
- Who has not said which travelcard they have sees both prices, because sbb.ch shows everybody the reduced one.
- Beside a journey stands today's fare at the traveller's rate, else what they paid the last time, else today's fare at the other rate, named as such.
- One month is compared unless the traveller says more, but a Half Fare Travelcard or a GA for a year counts with its whole price: for one month it rarely pays.
- Who has the Half Fare Travelcard is not told what renewing it costs (CHF 175, under 25 CHF 100).
