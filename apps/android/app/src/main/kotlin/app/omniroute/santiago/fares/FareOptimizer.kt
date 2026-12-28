package app.omniroute.santiago.fares

import java.time.LocalDate

internal object SbbOffers {
    const val TICKETS = "https://www.sbb.ch/en/tickets-offers/tickets.html"
    const val HALF_FARE = "https://www.sbb.ch/en/offers/half-fare-travelcard"
    const val REGULAR_DAY = "https://www.sbb.ch/en/offers/day-pass-for-the-half-fare-travelcard"
    const val SAVER_DAY = "https://www.sbb.ch/en/offers/saver-day-pass"
    const val FRIENDS = "https://www.sbb.ch/en/offers/friends-day-pass-youth"
    const val MONTH_GA = "https://www.sbb.ch/en/offers/ga-1-month"
    const val GA = "https://www.sbb.ch/en/offers/ga-travelcard"
    const val SENIOR_GA = "https://www.sbb.ch/en/offers/ga-travelcard-senior"
    const val REGIONAL_TRAVELCARDS = "https://www.sbb.ch/en/offers/point-to-point-modular-regional-travelcards"
}

enum class FareOfferId(val wireId: String) {
    TICKETS("tickets"),
    BUY_HALF_FARE("buy-half-fare"),
    ONE_MONTH_GA("one-month-ga"),
    ANNUAL_GA("annual-ga"),
    MONTHLY_GA("monthly-ga"),
}

data class FareOffer(
    val id: FareOfferId,
    val label: String,
    val cost: Double,
    val detail: String,
    val url: String,
)

data class RepeatedFareRoute(
    val from: String,
    val to: String,
    val dayCount: Int,
)

data class FareDay(
    val fare: Double? = null,
    val halfFare: Double? = null,
    val estimatedHalfFare: Boolean = false,
    val groupSize: Int? = null,
    val allUnder25: Boolean? = null,
)

data class FareRecommendation(
    val ranked: List<FareOffer>,
    val dayCount: Int,
    val tripCount: Int,
    val repeatedRoute: RepeatedFareRoute?,
    val missingCount: Int,
    val monthlySpend: Double,
)

private data class DailyChoice(
    val cost: Double,
    val label: String,
    val url: String,
)

private data class DailyFareOptions(
    val age: Int?,
    val covered: Boolean,
    val halfFare: Boolean,
    val saver: SaverQuotes?,
    val dayPassPrice: Double,
)

internal fun routeTicketFare(fare: Double?, halfFare: Double?, useHalfFare: Boolean): Double {
    if (!useHalfFare) return fare!!
    return if (isValidFare(halfFare)) halfFare!! else fare!! / 2.0
}

private fun bestDailyFare(day: FareDay, options: DailyFareOptions): DailyChoice {
    val ticketCost = routeTicketFare(day.fare, day.halfFare, options.halfFare)
    val choices =
        mutableListOf(
            DailyChoice(cost = ticketCost, label = "route tickets", url = SbbOffers.TICKETS),
        )
    if (options.covered) {
        if (options.halfFare && isValidFare(options.dayPassPrice)) {
            choices.add(
                DailyChoice(
                    cost = options.dayPassPrice,
                    label = "Half Fare Day Pass",
                    url = SbbOffers.REGULAR_DAY,
                ),
            )
        }
        val saverPrice = if (options.halfFare) options.saver?.half else options.saver?.full
        if (isValidFare(saverPrice) && saverPrice!! > 0.0) {
            choices.add(
                DailyChoice(
                    cost = saverPrice,
                    label = "Saver Day Pass",
                    url = SbbOffers.SAVER_DAY,
                ),
            )
        }
        val age = options.age
        val groupSize = day.groupSize
        if (age != null && age < 25 && day.allUnder25 == true && groupSize in listOf(2, 3, 4)) {
            choices.add(
                DailyChoice(
                    cost = 80.0 / groupSize!!,
                    label = "Friends Day Pass for Youth (CHF 80 per group, shared equally)",
                    url = SbbOffers.FRIENDS,
                ),
            )
        }
    }
    var best = choices.first()
    for (i in 1 until choices.size) {
        if (choices[i].cost < best.cost) best = choices[i]
    }
    return best
}

private fun compareTickets(
    days: List<FareDay>,
    months: Int,
    options: DailyFareOptions,
    cardCost: Int = 0,
): FareOffer {
    var total = 0.0
    var usingEstimatedHalfFare = false
    val counts = LinkedHashMap<String, Int>()
    val links = LinkedHashSet<String>()

    for (day in days) {
        val best = bestDailyFare(day, options)
        total += best.cost
        counts[best.label] = (counts[best.label] ?: 0) + 1
        links.add(best.url)
        if (
            options.halfFare && best.url == SbbOffers.TICKETS && (!isValidFare(day.halfFare) || day.estimatedHalfFare)
        ) {
            usingEstimatedHalfFare = true
        }
    }

    val onlyOffer = if (counts.size == 1) counts.keys.first() else null
    val ticketLabel =
        when {
            onlyOffer?.startsWith("Friends Day Pass") == true -> "Friends Day Pass for Youth"
            onlyOffer == "route tickets" -> "Point-to-point tickets"
            onlyOffer != null -> onlyOffer
            else -> "A mix of tickets and day passes"
        }
    val summary = counts.entries.joinToString(", ") { (label, count) -> "${count * months} × $label" }
    val cardNote = if (cardCost > 0) " Includes CHF $cardCost for the annual Half Fare Travelcard." else ""
    val saverNote =
        if (SbbOffers.SAVER_DAY in links) {
            " Saver Day Pass prices assume the quoted fare is available each time."
        } else ""
    val estimationNote =
        if (usingEstimatedHalfFare) {
            " Missing discounted fares are estimated at 50% of the full fare."
        } else ""

    return FareOffer(
        id = if (cardCost > 0) FareOfferId.BUY_HALF_FARE else FareOfferId.TICKETS,
        label = if (cardCost > 0) "Half Fare Travelcard + tickets" else ticketLabel,
        cost = roundMoney(total * months + cardCost),
        detail = "$summary.$cardNote$saverNote$estimationNote",
        url =
            when {
                cardCost > 0 -> SbbOffers.HALF_FARE
                links.size == 1 -> links.first()
                else -> SbbOffers.TICKETS
            },
    )
}

/**
 * Compares personal second-class costs in CHF over `profile.months` (default 1, 1..12), matching `recommendFares` in
 * `src/extensions/fares/pricing-panel.ts`.
 */
internal fun recommendFares(
    days: List<FareDay>,
    profile: PricingProfile = PricingProfile(),
    date: String? = null,
): List<FareOffer> {
    val months = profile.months ?: 1
    if (months !in 1..12) return emptyList()
    val hasHalfFare = profile.hasHalfFare == true
    val covered = profile.covered == true

    val pricedDays = days.filter { day ->
        isValidFare(day.fare) || (hasHalfFare && isValidFare(day.halfFare))
    }
    if (pricedDays.isEmpty()) return emptyList()

    val validAge = profile.age?.takeIf { it in 16..130 }
    val newTariff = date != null && date >= "2026-12-13"
    val options =
        DailyFareOptions(
            age = validAge,
            covered = covered,
            halfFare = hasHalfFare,
            saver = profile.saver,
            dayPassPrice = if (newTariff) 81.0 else 78.0,
        )

    val results = mutableListOf(compareTickets(pricedDays, months, options))

    if (!hasHalfFare && validAge != null) {
        val cardPrice =
            when {
                validAge < 25 -> 120
                newTariff -> 195
                else -> 190
            }
        results.add(compareTickets(pricedDays, months, options.copy(halfFare = true), cardPrice))
    }

    if (covered && validAge != null) {
        val monthPrice =
            if (validAge < 25) {
                if (newTariff) 310 else 295
            } else {
                if (newTariff) 465 else 440
            }
        results.add(
            FareOffer(
                id = FareOfferId.ONE_MONTH_GA,
                label = "1-month GA Travelcard",
                cost = (monthPrice * months).toDouble(),
                detail = "CHF $monthPrice per month of travel, purchased separately for each month.",
                url = SbbOffers.MONTH_GA,
            ),
        )

        if (validAge != 64 || profile.seniorEligibility != null) {
            val senior = validAge >= 65 || (validAge == 64 && profile.seniorEligibility == true)
            val (yearPrice, monthlyPrice) =
                if (newTariff) {
                    when {
                        senior -> 3260 to 295
                        validAge < 25 -> 2875 to 265
                        validAge == 25 -> 3535 to 315
                        else -> 4095 to 365
                    }
                } else {
                    when {
                        senior -> 3040 to 275
                        validAge < 25 -> 2780 to 260
                        validAge == 25 -> 3495 to 310
                        else -> 3995 to 355
                    }
                }
            val gaName = if (senior) "GA Travelcard for Seniors" else "GA Travelcard"
            val gaUrl = if (senior) SbbOffers.SENIOR_GA else SbbOffers.GA
            val travelSpan = if (months == 1) "one month" else "$months months"
            results.add(
                FareOffer(
                    id = FareOfferId.ANNUAL_GA,
                    label = "$gaName, annual payment",
                    cost = yearPrice.toDouble(),
                    detail = "Full year paid upfront, including the $travelSpan of travel compared here.",
                    url = gaUrl,
                ),
            )
            val billedMonths = maxOf(6, months)
            results.add(
                FareOffer(
                    id = FareOfferId.MONTHLY_GA,
                    label = "$gaName, monthly payment",
                    cost = (monthlyPrice * billedMonths).toDouble(),
                    detail =
                        "CHF $monthlyPrice per month for $billedMonths months. Six-month minimum term. Check SBB’s cancellation deadline.",
                    url = gaUrl,
                ),
            )
        }
    }

    return results.sortedBy { it.cost }
}

/**
 * Aggregates confirmed trips from the last 30 Swiss calendar dates into complete travel days and ranks fare offers,
 * matching `recommendFromHistory` in `src/extensions/fares/pricing-panel.ts`.
 */
internal fun recommendFromHistory(
    trips: List<SavedPricingTrip>,
    profile: PricingProfile = PricingProfile(),
    nowEpochMillis: Long = System.currentTimeMillis(),
): FareRecommendation {
    val todayDate: LocalDate = swissLocalDate(nowEpochMillis)
    val today = todayDate.toString()
    val recentDates = HashSet<String>(30)
    for (offset in 0..29L) {
        recentDates.add(todayDate.minusDays(29L - offset).toString())
    }

    val byDate = LinkedHashMap<String, MutableList<SavedPricingTrip>>()
    val routeDays = LinkedHashMap<Pair<String, String>, MutableSet<String>>()
    var repeatedRoute: RepeatedFareRoute? = null
    val seenIds = HashSet<String>()
    var tripCount = 0

    for (trip in trips) {
        if (trip.date !in recentDates) continue
        val depMillis = trip.departure?.let(::parseIsoInstantMillis)
        if (depMillis != null && depMillis > nowEpochMillis) continue
        if (trip.id.isNotEmpty() && !seenIds.add(trip.id)) continue

        tripCount++
        byDate.getOrPut(trip.date) { mutableListOf() }.add(trip)

        val normFrom = normalizeRouteKey(trip.from)
        val normTo = normalizeRouteKey(trip.to)
        if (normFrom.isNotEmpty() && normTo.isNotEmpty() && normFrom != normTo) {
            val pairKey = if (normFrom <= normTo) normFrom to normTo else normTo to normFrom
            val dates = routeDays.getOrPut(pairKey) { LinkedHashSet() }
            dates.add(trip.date)
            if (dates.size > (repeatedRoute?.dayCount ?: 1)) {
                repeatedRoute =
                    RepeatedFareRoute(
                        from = trip.from,
                        to = trip.to,
                        dayCount = dates.size,
                    )
            }
        }
    }

    val hasHalfFare = profile.hasHalfFare == true
    val days = mutableListOf<FareDay>()
    for (routes in byDate.values) {
        if (!routes.all { isValidFare(it.fare) || (hasHalfFare && isValidFare(it.halfFare)) }) continue
        val dayFullFare =
            if (routes.all { isValidFare(it.fare) }) {
                routes.sumOf { it.fare!! }
            } else {
                null
            }
        val dayHalfFare = routes.sumOf { routeTicketFare(it.fare, it.halfFare, useHalfFare = true) }
        days.add(
            FareDay(
                fare = dayFullFare,
                halfFare = dayHalfFare,
                estimatedHalfFare = routes.any { !isValidFare(it.halfFare) },
                groupSize = profile.groupSize,
                allUnder25 = profile.allUnder25,
            ),
        )
    }

    val routeSpend = days.sumOf { routeTicketFare(it.fare, it.halfFare, hasHalfFare) }
    return FareRecommendation(
        ranked = recommendFares(days = days, profile = profile, date = today),
        dayCount = days.size,
        tripCount = tripCount,
        repeatedRoute = repeatedRoute,
        missingCount = byDate.size - days.size,
        monthlySpend = roundMoney(routeSpend),
    )
}
