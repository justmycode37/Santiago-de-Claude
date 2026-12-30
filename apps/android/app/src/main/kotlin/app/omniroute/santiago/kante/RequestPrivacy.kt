package app.omniroute.santiago.kante

import kante.v1.Coord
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
                // A legacy station name and unknown via fields both stay local.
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

        private fun PlaceRef.facts(legacy: Boolean = false): JSONObject {
            // Whitelist fields, including presence, so new fields fail closed in protobuf-lite too.
            val known = PlaceRef.newBuilder().setExact(exact)
            if (hasId()) known.id = id
            if (hasPos()) known.pos = Coord.newBuilder().setLatE7(pos.latE7).setLonE7(pos.lonE7).build()
            return JSONObject()
                .put("id", id)
                .put("exact", exact)
                .put("positioned", hasPos())
                .put("extra", legacy || known.build() != this)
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
