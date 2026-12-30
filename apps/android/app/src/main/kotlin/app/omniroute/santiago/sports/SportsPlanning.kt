package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.PlanSource
import app.omniroute.santiago.kante.PublicPlan
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse

internal suspend fun KanteClient.sportsAlternative(
    original: PlanRequest,
    publicTrip: Boolean,
    from: PlaceRef,
    to: PlaceRef,
    timeS: Int?,
): PlanResponse {
    val request =
        PlanRequest.newBuilder()
            .setFrom(from)
            .setTo(to)
            .setOptions(original.options)
            .apply { timeS?.let { setTime(it) } }
            .build()
    // A valley chosen from a private point stays private even after replacing the endpoint.
    val approved = if (publicTrip) PublicPlan.check(request, PlanSource.DIRECTORY) else null
    return if (approved == null) cachedPlan(request) else plan(approved)
}
