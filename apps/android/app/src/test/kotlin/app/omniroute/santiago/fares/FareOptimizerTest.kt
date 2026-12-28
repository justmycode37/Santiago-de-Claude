package app.omniroute.santiago.fares

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FareOptimizerTest {

    @Test
    fun recommendsNewAndLegacyTariffPassesAndHalfFareBreakEven() {
        // 10 travel days in a month at CHF 56 full / CHF 28 Half Fare
        val days = List(10) { FareDay(fare = 56.0, halfFare = 28.0) }
        val adultProfile = PricingProfile(age = 30, months = 1, covered = true, hasHalfFare = false)

        // Post-2026-12-13 tariff:
        // - Point-to-point full tickets: 10 * 56 = 560
        // - Half Fare card (195) + 10 * 28 = 475
        // - 1-month GA (adult new tariff): 465
        // - Monthly GA (6-month min * 365): 2190
        // - Annual GA (adult new tariff): 4095
        val newRanked = recommendFares(days = days, profile = adultProfile, date = "2026-12-16")
        assertEquals(5, newRanked.size)
        assertEquals(FareOfferId.ONE_MONTH_GA, newRanked[0].id)
        assertEquals(465.0, newRanked[0].cost, 0.001)
        assertEquals(FareOfferId.BUY_HALF_FARE, newRanked[1].id)
        assertEquals(475.0, newRanked[1].cost, 0.001)
        assertTrue(newRanked[1].detail.contains("CHF 195"))
        assertEquals(FareOfferId.TICKETS, newRanked[2].id)
        assertEquals(560.0, newRanked[2].cost, 0.001)
        assertEquals(FareOfferId.MONTHLY_GA, newRanked[3].id)
        assertEquals(2190.0, newRanked[3].cost, 0.001)
        assertEquals(FareOfferId.ANNUAL_GA, newRanked[4].id)
        assertEquals(4095.0, newRanked[4].cost, 0.001)

        // Pre-2026-12-13 tariff:
        // - 1-month GA: 440, Half Fare card: 190 + 280 = 470, Monthly GA: 6 * 355 = 2130, Annual GA: 3995
        val oldRanked = recommendFares(days = days, profile = adultProfile, date = "2026-12-01")
        assertEquals(440.0, oldRanked.first { it.id == FareOfferId.ONE_MONTH_GA }.cost, 0.001)
        assertEquals(470.0, oldRanked.first { it.id == FareOfferId.BUY_HALF_FARE }.cost, 0.001)
        assertEquals(2130.0, oldRanked.first { it.id == FareOfferId.MONTHLY_GA }.cost, 0.001)
        assertEquals(3995.0, oldRanked.first { it.id == FareOfferId.ANNUAL_GA }.cost, 0.001)
    }

    @Test
    fun handlesYouthAge25SeniorAndAge64Eligibility() {
        val heavyDays = List(15) { FareDay(fare = 90.0, halfFare = 45.0, groupSize = 2, allUnder25 = true) }

        // Youth (<25) in group of 2 all under 25 -> Friends Day Pass = CHF 40/day -> 15 * 40 = 600 vs 1-month GA Youth
        // 310
        val youthRanked =
            recommendFares(
                days = heavyDays,
                profile = PricingProfile(age = 22, months = 1, groupSize = 2, allUnder25 = true, covered = true),
                date = "2026-12-16",
            )
        assertEquals(310.0, youthRanked.first { it.id == FareOfferId.ONE_MONTH_GA }.cost, 0.001)
        val youthTickets = youthRanked.first { it.id == FareOfferId.TICKETS }
        assertEquals("Friends Day Pass for Youth", youthTickets.label)
        assertEquals(600.0, youthTickets.cost, 0.001)
        assertEquals(2875.0, youthRanked.first { it.id == FareOfferId.ANNUAL_GA }.cost, 0.001)

        // Exact age 25 tier
        val age25Ranked =
            recommendFares(
                days = heavyDays,
                profile = PricingProfile(age = 25, months = 1, covered = true, hasHalfFare = true),
                date = "2026-12-16",
            )
        assertEquals(3535.0, age25Ranked.first { it.id == FareOfferId.ANNUAL_GA }.cost, 0.001)
        assertEquals(315.0 * 6, age25Ranked.first { it.id == FareOfferId.MONTHLY_GA }.cost, 0.001)

        // Age 64 without seniorEligibility specified -> annual and monthly GA omitted
        val age64Unknown =
            recommendFares(
                days = heavyDays,
                profile =
                    PricingProfile(age = 64, months = 1, covered = true, hasHalfFare = true, seniorEligibility = null),
                date = "2026-12-16",
            )
        assertTrue(age64Unknown.none { it.id == FareOfferId.ANNUAL_GA || it.id == FareOfferId.MONTHLY_GA })

        // Age 64 with seniorEligibility = true -> GA Travelcard for Seniors (3260 / 295)
        val age64Senior =
            recommendFares(
                days = heavyDays,
                profile =
                    PricingProfile(age = 64, months = 1, covered = true, hasHalfFare = true, seniorEligibility = true),
                date = "2026-12-16",
            )
        val seniorAnnual = age64Senior.first { it.id == FareOfferId.ANNUAL_GA }
        assertEquals("GA Travelcard for Seniors, annual payment", seniorAnnual.label)
        assertEquals(3260.0, seniorAnnual.cost, 0.001)
        assertEquals(SbbOffers.SENIOR_GA, seniorAnnual.url)
    }

    @Test
    fun capsExpensiveDayWithHalfFareDayPassAndOptionalSaverQuote() {
        val expensiveDay = listOf(FareDay(fare = 200.0, halfFare = 100.0))

        // With Half Fare + GA area coverage, CHF 81 Half Fare Day Pass beats CHF 100 route tickets
        val withDayPass =
            recommendFares(
                days = expensiveDay,
                profile = PricingProfile(age = 35, months = 1, hasHalfFare = true, covered = true),
                date = "2026-12-16",
            )
        val ticketOffer = withDayPass.first { it.id == FareOfferId.TICKETS }
        assertEquals("Half Fare Day Pass", ticketOffer.label)
        assertEquals(81.0, ticketOffer.cost, 0.001)

        // With Saver Day Pass quote CHF 49, Saver Day Pass wins and includes availability disclaimer
        val withSaver =
            recommendFares(
                days = expensiveDay,
                profile =
                    PricingProfile(
                        age = 35,
                        months = 1,
                        hasHalfFare = true,
                        covered = true,
                        saver = SaverQuotes(full = 70.0, half = 49.0),
                    ),
                date = "2026-12-16",
            )
        val saverOffer = withSaver.first { it.id == FareOfferId.TICKETS }
        assertEquals("Saver Day Pass", saverOffer.label)
        assertEquals(49.0, saverOffer.cost, 0.001)
        assertTrue(saverOffer.detail.contains("Saver Day Pass prices assume the quoted fare is available"))
    }

    @Test
    fun recommendFromHistoryRespects30SwissDaysExcludesUnpricedAndFutureAndFindsCommute() {
        // Now = 2026-12-16T12:00:00Z
        val nowMillis = Instant.parse("2026-12-16T12:00:00Z").toEpochMilli()

        val trips =
            listOf(
                // Day 1: morning + evening commute with full & Half Fare known
                SavedPricingTrip(
                    id = "t1",
                    from = "Bern",
                    to = "Zürich HB",
                    date = "2026-12-10",
                    departure = "2026-12-10T06:32:00.000Z",
                    fare = 56.0,
                    halfFare = 28.0,
                ),
                SavedPricingTrip(
                    id = "t2",
                    from = "zürich hb",
                    to = "BERN",
                    date = "2026-12-10",
                    departure = "2026-12-10T16:32:00.000Z",
                    fare = 56.0,
                    halfFare = 28.0,
                ),
                // Duplicate of t2 -> must be ignored
                SavedPricingTrip(
                    id = "t2",
                    from = "Zürich HB",
                    to = "Bern",
                    date = "2026-12-10",
                    departure = "2026-12-10T16:32:00.000Z",
                    fare = 56.0,
                    halfFare = 28.0,
                ),
                // Day 2: same route on another day, full fare only (no reduced fare saved -> estimated at 50% with
                // disclaimer)
                SavedPricingTrip(
                    id = "t3",
                    from = "Bern",
                    to = "Zürich HB",
                    date = "2026-12-12",
                    departure = "2026-12-12T07:02:00.000Z",
                    fare = 56.0,
                    halfFare = null,
                ),
                // Day 3: trip recorded on Start with NO known fare -> must NOT be assumed, counted as missingCount = 1
                SavedPricingTrip(
                    id = "t4",
                    from = "Bern",
                    to = "Basel SBB",
                    date = "2026-12-14",
                    departure = "2026-12-14T08:00:00.000Z",
                    fare = null,
                    halfFare = null,
                ),
                // Future trip later today -> ignored
                SavedPricingTrip(
                    id = "t5",
                    from = "Bern",
                    to = "Thun",
                    date = "2026-12-16",
                    departure = "2026-12-16T18:00:00.000Z",
                    fare = 20.0,
                    halfFare = 10.0,
                ),
                // Older than 30 Swiss calendar days (2026-11-16 is 30 days before 2026-12-16; window is Nov 17..Dec 16)
                // -> ignored
                SavedPricingTrip(
                    id = "t6",
                    from = "Bern",
                    to = "Genève",
                    date = "2026-11-16",
                    departure = "2026-11-16T09:00:00.000Z",
                    fare = 60.0,
                    halfFare = 30.0,
                ),
            )

        val rec =
            recommendFromHistory(
                trips = trips,
                profile = PricingProfile(hasHalfFare = true),
                nowEpochMillis = nowMillis,
            )

        assertEquals(4, rec.tripCount) // t1, t2, t3, t4
        assertEquals(2, rec.dayCount) // Dec 10 and Dec 12 have known fares; Dec 14 is missing
        assertEquals(1, rec.missingCount) // Dec 14
        // Dec 10 Half Fare = 28 + 28 = 56; Dec 12 Half Fare estimated 50% of 56 = 28 -> total 84
        assertEquals(84.0, rec.monthlySpend, 0.001)
        assertNotNull(rec.repeatedRoute)
        assertEquals(2, rec.repeatedRoute!!.dayCount)
        assertEquals(1, rec.ranked.size)
        assertTrue(rec.ranked.first().detail.contains("Missing discounted fares are estimated at 50%"))

        // If only unpriced trips exist, ranked must be empty (no fares assumed!)
        val unpricedOnly =
            recommendFromHistory(
                trips = listOf(trips[4]),
                profile = PricingProfile(hasHalfFare = false),
                nowEpochMillis = nowMillis,
            )
        assertTrue(unpricedOnly.ranked.isEmpty())
        assertEquals(0, unpricedOnly.dayCount)
        assertEquals(1, unpricedOnly.missingCount)
        assertNull(unpricedOnly.repeatedRoute)
    }
}
