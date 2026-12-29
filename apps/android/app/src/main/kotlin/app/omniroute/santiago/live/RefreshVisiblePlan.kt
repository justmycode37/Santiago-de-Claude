package app.omniroute.santiago.live

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.DepartureRefreshOutcome
import app.omniroute.santiago.NOT_REACHED
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.keptDeparture
import app.omniroute.santiago.refreshKeptDeparture
import app.omniroute.santiago.tracking.FollowState
import kotlin.random.Random
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive

internal const val PLAN_REFRESH_INTERVAL_MS = 30_000L
internal const val PLAN_REFRESH_MAX_BACKOFF_MS = 120_000L

/**
 * Polls live timetable updates only while a route is available. Going offline cancels any in-flight fan-out
 * immediately; reconnecting forces a fresh read; repeated online failures back off exponentially with jitter instead of
 * hammering up to 16 RPCs every 30 s.
 */
internal suspend fun runVisiblePlanRefresh(
    online: Flow<Boolean>,
    intervalMs: Long = PLAN_REFRESH_INTERVAL_MS,
    maxBackoffMs: Long = PLAN_REFRESH_MAX_BACKOFF_MS,
    randomUnit: () -> Double = { Random.nextDouble() },
    refresh: suspend (force: Boolean) -> Boolean,
) {
    var wasOffline = false
    online.distinctUntilChanged().collectLatest { connected ->
        if (!connected) {
            wasOffline = true
            return@collectLatest
        }
        var force = wasOffline
        wasOffline = false
        var failures = 0
        while (currentCoroutineContext().isActive) {
            val ok = refresh(force)
            force = false
            val waitMs =
                if (ok) {
                    failures = 0
                    intervalMs
                } else {
                    val ms = backoffWithJitterMs(failures, intervalMs, maxBackoffMs, randomUnit = randomUnit)
                    failures = (failures + 1).coerceAtMost(4)
                    ms
                }
            delay(waitMs)
        }
    }
}

@Composable
internal fun RefreshVisiblePlan(model: Planner, follow: FollowState?) {
    val visible = model.panel
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    WatchNetworkReturns { model.networkReturns++ }
    val localState = model.client.sides?.local?.state?.collectAsStateWithLifecycle()?.value
    val again = visible == Panel.Results && model.routeWaitsForNetwork
    LaunchedEffect(again) { if (again) model.routeAgain() }
    // Keep any set departure bell up to date across every screen, not only while JourneyDetails is open.
    LaunchedEffect(lifecycle, model.reminderRevision) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (currentCoroutineContext().isActive) {
                val kept = context.keptDeparture()
                if (kept == null || kept.delivered) break
                val outcome = context.refreshKeptDeparture(model.client, notifyIfCancelled = false)
                when (outcome) {
                    DepartureRefreshOutcome.CANCELLED -> {
                        model.reminderRevision++
                        model.tell("Reminder cancelled because boarding is no longer possible.")
                        break
                    }
                    DepartureRefreshOutcome.RESCHEDULED -> model.reminderRevision++
                    DepartureRefreshOutcome.UNCHANGED -> Unit
                }
                delay(60_000L)
            }
        }
    }
    val readyAgain =
        visible == Panel.Results &&
            !model.loading &&
            model.planError == TIMETABLE_LATER &&
            localState == LocalEngine.State.Open
    LaunchedEffect(readyAgain) { if (readyAgain) model.routeAgain() }
    if (model.loading || model.active == null || visible != Panel.Results && visible != Panel.Details) return
    // The following service is already retrieving this journey. Don't issue
    // a second set of live requests when opening its step-by-step view.
    if (visible == Panel.Details && follow != null && follow.journey.sameAs(model.active)) {
        LaunchedEffect(follow.engineJourney) { model.active = follow.engineJourney }
        return
    }
    if (model.timetable == null) return
    LaunchedEffect(lifecycle, visible, model.timetable, model.active?.id) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            runVisiblePlanRefresh(networkAvailability(context)) { force -> model.refreshTimes(force) }
        }
    }
}
