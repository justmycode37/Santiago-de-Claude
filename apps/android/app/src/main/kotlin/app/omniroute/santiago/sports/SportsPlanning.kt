package app.omniroute.santiago.sports

import android.content.Context
import app.omniroute.santiago.journeys.choosing
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.planJourneys
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.transfers.refineTransfers
import java.io.IOException
import kante.v1.Choice
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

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
): PlanResponse {
    // Sports alternatives need raw journeys. Ski day also asks for the engine's choice and station walks.
    if (publicTrip) {
        if (lessOutside == null) return plan(request)
        return planJourneys(request, lessOutside, shown = shown, context = context)
    }

    return withContext(Dispatchers.Default) {
        val query = if (lessOutside == null) request else choosing(request, lessOutside, shown = shown)
        val answer =
            withTimeoutOrNull(8_000) {
                sides?.local?.takeIf { it.isReady }?.ask("CachedPlan", query.toByteArray(), alone = true)
            }
                as? LocalEngine.Answer.Done ?: throw IOException("No cached journey")
        val result = PlanResponse.parseFrom(answer.data).held()
        // This overload uses bundled station models without a PlanWalk client.
        if (context == null) result else refineTransfers(context, result, request.options)
    }
}
