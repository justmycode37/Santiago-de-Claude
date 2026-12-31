package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.KanteClient
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse

internal suspend fun KanteClient.sportsAlternative(
    original: PlanRequest,
    from: PlaceRef,
    to: PlaceRef,
    timeS: Int?,
): PlanResponse =
    plan(
        PlanRequest.newBuilder()
            .setFrom(from)
            .setTo(to)
            .setOptions(original.options)
            .apply { timeS?.let { setTime(it) } }
            .build(),
    )
