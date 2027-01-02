# Tests without a simulator

No check, script or nightly run starts an iPhone simulator or an Android emulator to test something. This page says where each of those tests went, what is no longer
seen by any of them, and what is tried by hand instead.

## What tests what

| Where | What | How |
|---|---|---|
| Rust | What is decided: plans, trips under way, departures, search, the map's pictures and fingers. [Somebody uses Santiago for a day](../engine/rust/crates/client/src/traveller/mod.rs) in days that are made up by a seed, can be played again and are made shorter when one fails | `cargo test` |
| Swift package | What is Swift and needs no app: files with the line `// LOGIC_TEST` | `apps/ios/scripts/test-logic.sh` |
| The app on a Mac | Windows, pages, stores and views in the app itself, built for macOS (Mac Catalyst) | `apps/ios/scripts/test-app.sh` |
| The iPhone's build | That the app, its widgets and the Share extension compile for iOS. Nothing of it is run | GitHub, `compile` |
| Android | JVM tests, and that the app is built | Gradle |

Somebody has to be logged in at the screen of the Mac that runs the app's tests. GitHub's Macs are; they have Reduce Motion turned on, with which the map flies
nowhere, so the job turns it off where UIKit reads it (`com.apple.Accessibility`), and `test-app.sh` asks UIKit before it builds anything. What the app does with
Reduce Motion is therefore checked by no test in the app; where the map goes with it is, in `crates/map`.

**How many need the app.** 541 tests, held in [app-tests.max](../apps/ios/scripts/app-tests.max): a check lets that number only fall. About 100 is the aim, once what they
check is in Rust ([below](#what-goes-next)).

**What still uses a simulator or an emulator, and tests nothing.** `scripts/dev.sh shot` and the jobs for pictures of both apps, by hand; `apps/android/tools/perf` and the making
of Android's start profile measure. `EngineAnswersTest` is a measurement on a real phone.

## Where the 50 robots went

They tapped through the app in a simulator (`SantiagoUITests`).

**Pressed**: the app is opened in a window of the test and its buttons are pressed by the names VoiceOver has for them (`PressedTests`). No finger is in it, so it says nothing of
where a tap lands.

| Robot | Now |
|---|---|
| Audit (6) | The `testNamesOf…` of `PressedTests`: everything that can be pressed has a name in words, and not just that of its symbol, on 36 pages. Without what needs the network: a stop's board, a vehicle, a line, the places the engine finds and the last way home. The inner parts of the system's date picker are not looked at |
| Tour (8) | `testTheTourGoesToTheSearch`, `testTheTourIsLeftAtOnce`, `testTheFilmCanBeStopped`, `testTheMessageToGetOffComesByItselfAndGoes`, `testHomeIsWhereTheyStand`, `testNamesOfTheTour`. When it comes by itself: `OnboardingTests.testItComesByItselfOnTheVeryFirstStartOnly`, which has the link on the first start too |
| SearchRow (5) | `testAPlaceThatIsFoundIsPlannedTo`, `testAStopsDepartures`, `testTheStarSavesAPlaceAndTakesItAway` |
| SavePlace (2) | `testTheStarOfACardIsKeptForTheNextStart` |
| Timetable (2) | `testAPickedDestinationIsPlannedAndTheArrowBackEndsTheTrip`, `testAPageIsAsItWasLeft` (a saved place is one press) |
| SkiDay (1) | `testFromTheSearchToTheSkiDayOfAnAreaAndBack` |

**Covered** by a test that was there:

| Robot | Test |
|---|---|
| NowSwipe (6): pin, also after a start | `NowStoreTests.testAPinnedCardStaysOnTopAfterAStartAndWithoutTheHistory`, `testUnpinnedItGoesBackAmongTheOthers` |
| … bin and Undo | `NowStoreTests.testWhatIsRemovedLeavesNothingBehind`, `testUndoBringsTheCardBackAtOnce`, `testDeletingTakesThePinAndUndoBringsBothBack`; `PressedTests.testACardIsPinnedRemovedAndComesBack` |
| … how far is how much, whose movement it is | `NowModelTests.testWhatComesOfASwipe`, `testWhichMovementsAreTheCards` |
| … the menu from the edge, one card open at a time, Undo while it leaves | `MenuSwipeTests.testACardGoesFirstButNotFromTheEdge`, `testAnOpenCardThatGoesLeavesNoneOpen`, `testACardThatComesBackBeginsAnew`, `testFromTheEdgeAndFromTheMiddle` |
| HapticTouch (4): felt once | `HapticTests.oneTouchOneAnswer`, `ofOneTurnOnlyTheStrongestIsFelt`; `HapticsPlayTests.aDragBlocksNothingWithoutAFinger` |
| Pages (4): the front page has the taps, each is as it was left | `ShellHostTests.testOnlyWhatIsInFrontIsThereForVoiceOver`, `PressedTests.testAPageIsAsItWasLeft` |
| SheetPull (5): at the step under way, and where they read | `LiveSessionTests.testWhatTheSheetShowsUnderWay`, `testATappedStepIsInView`; `TripListTests.keepsWhatTheyReadWhenTheSheetChangesItsHeight`, `followsTheTripButNotOutOfAHand` |
| OpenPlace (2): a pin above its card | In `crates/map`, over thousands of screens and late cards, also with Reduce Motion: `what_is_opened_stands_above_its_card_however_late_that_comes`, `with_reduce_motion_it_comes_to_the_middle_too` |
| WidgetLook (2), LiveActivityLook (1) | Only the views, drawn in the app: `OutsideViewsTests.noCardOfATripIsCutOff`, `theCardOfATripIsTheSameByDayAndByNight`, `noWidgetTakesLongToDraw` |
| Photo (1): satellite and back | `ShellHostTests.testABlurOverAPhotoCanGoAtAnyTime` |

## What is lost

| What no test sees | Goes wrong unnoticed |
|---|---|
| To which of button, list, sheet, card and page iOS gives a finger | A scroll opens a journey, a sheet or a card does not go, the swipe back does nothing, "Departures" in a row opens the trip, a shelf of Explore does not move under a slow finger |
| That a swipe on a card is joined to its pin and its bin | The swipe does nothing. What both do, and when a swipe counts, is tested |
| Two taps on the map, all the way from the finger | It does not tilt. The touch itself is tested in Rust |
| Widgets, Lock Screen and Dynamic Island as iOS draws them in the extension | An empty card. It happened once: a running clock without a width of its own |
| Large text. On a Mac every text has one size, whatever the test asks for: six tests of `RowTests` and three of `ShellHostTests` are gone, and those that still go through the sizes see one | A word is cut, a button covers a line |
| The glass and edges of iOS: a card's words in the middle of its lowest sheet, and nothing seen behind its head while it scrolls | It looks wrong |
| Pages that come as a sheet or a cover, as sheets | In a test's window on a Mac such a sheet does not get the app's stores. `AppOnStage` shows the page without its sheet, so that it opens and goes as one is not seen |
| The optimised build in its first seconds (`dev.sh starts`) | The app ends after each start. It happened on 27 December 2026 |
| The system's questions, links from other apps, the iPhone turned | The question does not come, a link opens nothing, the app turns |
| VoiceOver as it reads and moves on a phone | An order nobody can follow. Names are tested |
| Metal on an iPhone | A shader is missing or slow. `scripts/shaders/check.sh` sees only that each is in the pack |
| What an iOS does otherwise than macOS, also after an update | Any of these |
| Android: the map gets a new surface after the app was away (`MapEngineTest`, which no check ran) | The map stays empty |

Gone without a loss: `FirstUnlockFilesTests` asked iOS for files of a locked phone, which no simulator has; `FirstUnlockTests` has the app's own part. One test of `JourneyStoreTests`
was never compiled.

## By hand, with a TestFlight build

Five minutes, before each release and with each new iOS.

1. Start it in a town with Home and Work saved, wait half a minute, close it and start it again.
2. On Now, swipe a card to the left until the bin stands, tap elsewhere, swipe it all the way, tap Undo. Swipe another to the right: it is pinned. Scroll with a finger that starts on a card: no journey opens.
3. Swipe from the left edge over a card: the menu comes. On Explore, move a shelf slowly.
4. Search a stop, tap "Departures" in its row, swipe back from the edge.
5. Open a place, pull its card up and down, let it rest at its lowest, pull it away. Tap the map twice: it tilts. Satellite and back.
6. Start a journey. Pull the sheet up, scroll the steps, pull it down. Lock the phone: the Live Activity has words in every part, also in the island.
7. Put a widget on the Home Screen and one on the Lock Screen: neither is empty.
8. Set the largest text and look at Now, a journey and a place's card. Turn the phone: nothing turns.
9. Open a link to a journey from another app.
10. With VoiceOver, plan a trip from Now and go through its first card.

On Android: open the map, go to another app and come back.

## What goes next

What these tests of the app check is going to be decided in Rust, and becomes arithmetic there or a day of the traveller.

| | Tests in the app today | Where it goes |
|---|---:|---|
| Trips: following, another way, restarts, late answers | `LiveSession` 122 | Days of the traveller. About 13 stay. When it is asked for, over, and goes on after a start is done |
| Journeys, search, departures, Now | `JourneyStore` 94, `NowStore` 41, `SearchStore` 35, `NearbyDepartures` 25, `LastWayStore` 13 | Each with the branch that moves it to Rust. About 6 stay |

`traveller/phone.rs` does by itself what all three apps still do. What of it decides something, and could be a rule:

- When each leg begins and ends by what is known now (`times`), and the steps and lines of a journey as the rules want them (`steps`, `lines`).
- What a vehicle's live times change in the followed journey (`hear`), and whether another vehicle can take a ride's place (`swap`).
- From where another way is asked for: the position, a stop or the vehicle, and how long a position is waited for (`replan`).
- Which of the vehicles around are asked for, and when all of them have come (`around`), and what an offer that was taken still has to come to (`accept`, `owed`).
