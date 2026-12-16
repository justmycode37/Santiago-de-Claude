package app.omniroute.santiago.live

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.tracking.FollowState
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** A visible timetable should wake up immediately on return or reconnection.
 * No worker, alarm or background polling when the phone is put away. */
private fun refreshSignals(context: Context) = callbackFlow {
    val manager = context.getSystemService(ConnectivityManager::class.java)
    val listener = object : ConnectivityManager.NetworkCallback() {
        private var connected = runCatching { manager?.activeNetwork != null }.getOrDefault(true)
        override fun onLost(network: Network) { connected = false }
        override fun onAvailable(network: Network) {
            if (!connected) trySend(true)
            connected = true
        }
    }
    if (manager != null) runCatching { manager.registerDefaultNetworkCallback(listener) }
    val ticker = launch {
        while (isActive) {
            trySend(false)
            delay(30_000L)
        }
    }
    awaitClose {
        ticker.cancel()
        if (manager != null) runCatching { manager.unregisterNetworkCallback(listener) }
    }
}.conflate()

@Composable
internal fun RefreshVisiblePlan(model: Planner, follow: FollowState?) {
    val visible = model.panel
    if (model.loading || model.active == null || visible != Panel.Results && visible != Panel.Details) return
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // The following service is already retrieving this journey. Don't issue
    // a second set of live requests when opening its step-by-step view.
    if (visible == Panel.Details && follow != null && follow.journey.sameAs(model.active)) {
        LaunchedEffect(follow.journey) { model.active = follow.journey }
        return
    }
    if (model.timetable == null) return
    LaunchedEffect(lifecycle, visible, model.timetable, model.active?.id) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            refreshSignals(context).collect { force -> model.refreshTimes(force) }
        }
    }
}
