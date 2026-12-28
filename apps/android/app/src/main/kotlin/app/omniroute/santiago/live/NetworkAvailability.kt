package app.omniroute.santiago.live

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged

/**
 * Availability of a default route, not proof that the timetable service answered. A caller collecting this for a
 * visible trip can cancel network work immediately on loss, and retry as soon as a route exists. Cancelling removes the
 * listener.
 */
internal fun networkAvailability(context: Context): Flow<Boolean> = callbackFlow {
    val manager = context.getSystemService(ConnectivityManager::class.java)
    val listener =
        object : ConnectivityManager.NetworkCallback() {
            private var reported = false
            private var current: Network? = null

            @Synchronized
            fun initial(network: Network?) {
                // Registration can report a change before activeNetwork returns.
                if (!reported) {
                    current = network
                    trySend(network != null)
                }
            }

            @Synchronized
            override fun onAvailable(network: Network) {
                reported = true
                current = network
                trySend(true)
            }

            @Synchronized
            override fun onLost(network: Network) {
                if (current != null && current != network) return
                reported = true
                current = null
                trySend(false)
            }
        }
    val registered = manager != null && runCatching { manager.registerDefaultNetworkCallback(listener) }.isSuccess
    if (registered && manager != null) {
        runCatching { listener.initial(manager.activeNetwork) }.onFailure { trySend(true) }
    } else {
        // Some devices refuse another callback. Do not permanently suspend live requests.
        trySend(true)
    }
    awaitClose {
        if (registered && manager != null) runCatching { manager.unregisterNetworkCallback(listener) }
    }
}
    .distinctUntilChanged()

/** Tells [returned] each time a network is there again, also one that came back while the app was away. */
@Composable
internal fun WatchNetworkReturns(returned: () -> Unit) {
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val tell by rememberUpdatedState(returned)
    LaunchedEffect(lifecycle) {
        var gone = false
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            networkAvailability(context).collect { online ->
                if (online && gone) tell()
                gone = !online
            }
        }
    }
}
