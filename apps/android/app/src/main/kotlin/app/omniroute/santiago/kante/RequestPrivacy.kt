package app.omniroute.santiago.kante

import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.ReverseRequest
import kante.v1.Via
import org.json.JSONArray
import org.json.JSONObject

/** A grant from the selection owner. A saved object or a matching coordinate cannot grant directory access. */
internal enum class PlanSource {
    STATIONS,
    LINK,
    DIRECTORY,
}

/** Bind a successful check to this immutable protobuf. A page or retry gets its own check. */
internal class PublicPlan private constructor(val request: PlanRequest) {
    companion object {
        fun check(request: PlanRequest, source: PlanSource): PublicPlan? {
            if (!request.hasFrom() || !request.hasTo() || !request.hasKnownPayload()) return null
            val via = JSONArray()
            for (v in request.viaList) {
                // Compare the full envelope so missing places and unknown fields stay local.
                val known = Via.newBuilder().setPlace(v.place).setStayS(v.stayS).build()
                via.put(v.place.facts(v != known))
            }
            val plan =
                JSONObject()
                    .put("source", source.name.lowercase())
                    .put("from", request.from.facts())
                    .put("to", request.to.facts())
                    .put("via", via)
                    .put("wanted", request.choose.hasWanted())
            return if (Rules.ask(RuleName.PRIVACY, JSONObject().put("plan", plan)) == true) PublicPlan(request)
            else null
        }

        private fun PlaceRef.facts(extra: Boolean = false): JSONObject {
            // Whitelist fields, including presence, so new fields fail closed in protobuf-lite too.
            val known = PlaceRef.newBuilder().setExact(exact)
            if (hasId()) known.id = id
            if (hasPos()) known.pos = Coord.newBuilder().setLatE7(pos.latE7).setLonE7(pos.lonE7).build()
            return JSONObject()
                .put("id", id)
                .put("exact", exact)
                .put("positioned", hasPos())
                .put("extra", extra || known.build() != this)
        }
    }
}

// Protobuf lite does not expose unknown fields. Clear the understood fields of each
// envelope and reject anything left. PlaceRef and Via are checked separately above.
private fun PlanRequest.hasKnownPayload(): Boolean {
    if (
        toBuilder()
            .clearStart()
            .clearTo()
            .clearTime()
            .clearArriveBy()
            .clearOptions()
            .clearPage()
            .clearVia()
            .clearChoose()
            .build()
            .serializedSize != 0
    )
        return false
    if (
        hasOptions() &&
            options
                .toBuilder()
                .clearWalkSpeed()
                .clearStairs()
                .clearEscalators()
                .clearWheelchair()
                .clearHills()
                .clearFlatterChanges()
                .clearTransferMarginS()
                .clearMaxWalkMin()
                .clearModes()
                .clearMaxTransfers()
                .build()
                .serializedSize != 0
    )
        return false
    if (!hasChoose()) return true
    val selection = choose
    if (
        selection
            .toBuilder()
            .clearLessOutside()
            .clearWanted()
            .clearShown()
            .clearAfterSeq()
            .clearWindowS()
            .clearLessWalking()
            .clearFlatter()
            .clearFewerChanges()
            .clearStrictWalk()
            .build()
            .serializedSize != 0
    )
        return false
    if (selection.hasWanted() && selection.wanted.toBuilder().clearRides().build().serializedSize != 0) return false
    if (!selection.hasShown()) return true
    val shown = selection.shown
    if (
        shown.toBuilder().clearOffers().clearBest().clearWanted().clearChanges().clearRanked().build().serializedSize !=
            0
    )
        return false
    if (
        shown.changesList.any {
            it.toBuilder().clearStop().clearDep().clearDepNow().clearLineNow().build().serializedSize != 0
        }
    )
        return false
    return shown.offersList.all {
        it.toBuilder()
            .clearId()
            .clearRides()
            .clearDep()
            .clearArr()
            .clearTransfers()
            .clearCancelled()
            .clearLongWalk()
            .clearOutsideMs()
            .build()
            .serializedSize == 0
    }
}

internal fun ReverseRequest.canLoadStationData(): Boolean {
    if (this != ReverseRequest.newBuilder().setStation(station).build()) return false
    val lookup = JSONObject().put("id", station).put("positioned", hasPos())
    return Rules.ask(RuleName.PRIVACY, JSONObject().put("reverse", lookup)) == true
}

/** Identity comparisons belong to the owner of the original UI objects. No names or coordinates cross this bridge. */
internal class TripEnds(val from: Place?, val to: Place?, val publicTrip: Boolean) {
    fun boundTo(start: Place?, end: Place?): Boolean? {
        val evidence =
            JSONObject()
                .put("granted", publicTrip)
                .put("original", start == from && end == to)
                .put("reversed", start == to && end == from)
                .put("retained", start == from || start == to || end == from || end == to)
        val bound = Rules.ask(RuleName.PRIVACY, JSONObject().put("binding", evidence)) as? Boolean ?: return false
        return publicTrip.takeIf { bound }
    }
}

internal class CatalogueSelection(
    private val start: Place?,
    private val end: Place?,
    private val stops: List<Via>,
    private val prior: Boolean?,
    private val saved: (Place) -> Boolean,
) {
    private fun fact(place: Place) = JSONObject().put("id", place.id).put("attested", true).put("saved", saved(place))

    private fun fact(via: Via): JSONObject {
        val ref = via.place
        val stop = Place.newBuilder().setId(ref.id).setName(ref.name)
        if (ref.hasPos()) stop.pos = ref.pos
        return fact(stop.build())
    }

    private fun ask(use: String, fields: JSONObject, extra: List<Via> = emptyList()): Boolean {
        val from = start ?: return false
        val to = end ?: return false
        // A saved-place lookup also uses the local rules bridge. A failed lookup gives no provenance.
        return runCatching {
                val selection =
                    JSONObject()
                        .put("evidence", "catalogue")
                        .put("from", fact(from))
                        .put("to", fact(to))
                        .put("via", JSONArray((stops + extra).distinct().map { fact(it) }))
                        .put("prior", prior)
                        .put("intent", JSONObject().put(use, fields))
                Rules.ask(RuleName.PRIVACY, JSONObject().put("selection", selection)) == true
            }
            .getOrDefault(false)
    }

    fun query(onboard: Boolean, retry: Boolean, granted: Boolean): Boolean =
        ask("query", JSONObject().put("onboard", onboard).put("retry", retry).put("granted", granted))

    fun resume(granted: Boolean, vias: List<Via>): Boolean = ask("resume", JSONObject().put("granted", granted), vias)

    fun journey(
        granted: Boolean,
        current: Boolean,
        held: Boolean,
        listed: Boolean,
        vias: List<Via>,
        follow: Pair<Boolean, Boolean>? = null,
    ): Boolean {
        val access = JSONObject().put("publicPlan", granted).put("current", current).put("held", held)
        val facts = JSONObject().put("access", access).put("listed", listed)
        if (follow == null) return ask("journey", facts, vias)
        return ask("follow", facts.put("active", follow.first).put("matches", follow.second), vias)
    }

    fun sports(granted: Boolean, matches: Boolean, direct: Boolean): Boolean =
        ask("sports", JSONObject().put("granted", granted).put("matches", matches).put("direct", direct))
}
