package app.omniroute.santiago.live

import android.content.Context
import android.os.PowerManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.DepartureRefreshOutcome
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.TimelineWire
import app.omniroute.santiago.keptDeparture
import app.omniroute.santiago.refreshKeptDeparture
import app.omniroute.santiago.tracking.FollowState
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive

internal fun Context.lowPower() = getSystemService(PowerManager::class.java)?.isPowerSaveMode == true

internal fun TimelineWire.Questions.delayMs() = (delayS * 1000).toLong()

/** Going offline cancels the in-flight read. Reconnection bypasses the successful response cache. */
internal suspend fun runVisiblePlanRefresh(
    online: Flow<Boolean>,
    /** When to ask again, by whether it was answered. Null: never. */
    next: (ok: Boolean) -> Long?,
    onOffline: () -> Unit = {},
    refresh: suspend (force: Boolean) -> Boolean,
) {
    var wasOffline = false
    online.distinctUntilChanged().collectLatest { connected ->
        if (!connected) {
            wasOffline = true
            onOffline()
            return@collectLatest
        }
        var force = wasOffline
        wasOffline = false
        while (currentCoroutineContext().isActive) {
            val ok = refresh(force)
            force = false
            delay(next(ok) ?: return@collectLatest)
        }
    }
}

@Composable
internal fun RefreshVisiblePlan(model: Planner, follow: FollowState?) {
    val visible = model.panel
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    WatchNetworkReturns { model.networkReturns++ }
    val opened = model.client.local?.opened?.collectAsStateWithLifecycle()?.value ?: 0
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
                val next =
                    TimelineWire.ask(
                        TimelineWire.Ask(
                            start = kept.leaveMs / 1000.0,
                            now = EngineClock.nowMs() / 1000.0,
                            early = true,
                            lowPower = context.lowPower(),
                        ),
                    ) ?: break
                delay(next.delayMs())
            }
        }
    }
    val readyAgain = visible == Panel.Results && model.routeIsReady(opened)
    LaunchedEffect(readyAgain) { if (readyAgain) model.routeAgain() }
    if (model.loading || model.active == null || visible != Panel.Results && visible != Panel.Details) return
    // The following service is already retrieving this journey. Don't issue
    // a second set of live requests when opening its step-by-step view.
    if (visible == Panel.Details && follow != null && follow.journey.sameAs(model.active)) {
        LaunchedEffect(follow.journey) { model.active = follow.journey }
        return
    }
    if (model.timetable == null) return
    LaunchedEffect(lifecycle, visible, model.timetable, model.active?.id) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            runVisiblePlanRefresh(
                online = networkAvailability(context),
                next = { ok -> model.liveState(failed = !ok, lowPower = context.lowPower())?.delayMs() },
                onOffline = { model.updateLiveNotice(offline = true) },
            ) { force ->
                model.refreshTimes(force)
            }
        }
    }
}
