package app.omniroute.santiago.sports

import android.content.Context
import app.omniroute.santiago.journeys.planJourneys
import app.omniroute.santiago.kante.KanteClient
import kante.v1.Choice
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse

internal suspend fun KanteClient.sportsAlternative(
    original: PlanRequest,
    publicTrip: Boolean,
    from: PlaceRef,
    to: PlaceRef,
    timeS: Int?,
) =
    sportsPlan(
        PlanRequest.newBuilder()
            .setFrom(from)
            .setTo(to)
            .setOptions(original.options)
            .apply { timeS?.let { setTime(it) } }
            .build(),
        publicTrip,
    )

/** A valley or top chosen from a private point is private too, even after replacing that endpoint. */
internal suspend fun KanteClient.sportsPlan(
    request: PlanRequest,
    publicTrip: Boolean,
    lessOutside: Boolean? = null,
    shown: Choice? = null,
    context: Context? = null,
): PlanResponse =
    if (lessOutside != null)
        planJourneys(request, lessOutside, shown = shown, context = context, cacheOnly = !publicTrip)
    else if (publicTrip) plan(request) else cachedPlan(request)
