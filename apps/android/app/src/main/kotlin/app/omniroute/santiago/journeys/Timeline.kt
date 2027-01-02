package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.TimelineWire as Wire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Journey
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.RideLeg
import kante.v1.Trip

// The live times of journeys that nobody follows: what to ask the engine, and what becomes of them by its answer, is
// for
// the shared rules to say (docs/shared-logic.md#a-journey-and-its-live-times).

/** [journey] by an answer. [live]: all its live times are of now. */
internal class Heard(val journey: Journey, private val by: Wire.Updated) {
    val live
        get() = by.live

    /** The engine has live data, and what the journey says is by that. */
    val checked
        get() = by.checked

    /** Of which of its vehicles the engine had something. */
    val news
        get() = by.news
}

/** These by the [answer] (`RefreshResponse`) to the question that was about them. Null: nobody can read it. */
internal fun List<Journey>.hear(answer: String, nowMs: Long, options: PlanOptions): List<Heard?> =
    Wire.hear(Wire.Hear(answer, map { it.told() }, nowMs / 1000.0))?.mapIndexed { i, by ->
        by?.let {
            val now = it.shown.journey?.let(::journeyIn)?.relaid(options) ?: get(i)
            Heard(if (now == get(i)) get(i) else now, it)
        }
    } ?: map { null }

/** All that there is to ask of it, whenever it runs. Null: there is nothing. */
internal suspend fun Journey.refreshed(nowMs: Long, options: PlanOptions, ask: suspend (String) -> String): Heard? =
    Wire.ask(Wire.Ask(journeys = listOf(told()), now = nowMs / 1000.0, whole = true))?.requests?.firstOrNull()?.let {
        listOf(this).hear(ask(it.question), nowMs, options).single()
    }

/** The ride [leg] of [trip] from its call [from] on. Null: the trip does not have it. */
internal fun boarded(leg: RideLeg, trip: Trip, from: Int): RideLeg? =
    Wire.board(Wire.Board(from.toUInt().toLong(), leg.words(), trip.words()))?.let {
        RideLeg.parseFrom(java.util.Base64.getDecoder().decode(it))
    }

/** A plan from on board [trip], asked for [at] then (ms), which has passed its call [from] last. */
internal fun Journey.aboard(trip: Trip, at: Long, from: Int, options: PlanOptions): Journey =
    Wire.aboard(Wire.Aboard(at / 1000.0, from.toUInt().toLong(), told(), trip.words()))
        ?.journey
        ?.let(::journeyIn)
        ?.relaid(options) ?: this

private fun PlaceRef.end() =
    Wire.End(id = id, point = if (hasPos()) Wire.Point(pos.lat, pos.lon) else null, title = name)

/** Which of [places] to name one after the other: not a station again right after itself, under whatever name. */
internal fun distinct(places: List<PlaceRef>): List<Int> =
    Wire.distinct(Wire.Distinct(places.map { it.end() })) ?: places.indices.toList()
