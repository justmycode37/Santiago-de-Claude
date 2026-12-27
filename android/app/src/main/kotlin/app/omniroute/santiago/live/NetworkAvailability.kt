package app.omniroute.santiago.live

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged

/**
 * Availability of a default route, not proof that the timetable service answered.
 * A caller collecting this for a visible trip can cancel network work immediately
 * on loss, and retry as soon as a route exists. Cancelling removes the listener.
 */
internal fun networkAvailability(context: Context): Flow<Boolean> = callbackFlow {
    val manager = context.getSystemService(ConnectivityManager::class.java)
    val listener = object : ConnectivityManager.NetworkCallback() {
        private var reported = false
        private var current: Network? = null

        @Synchronized fun initial(network: Network?) {
            // Registration can report a change before activeNetwork returns.
            if (!reported) {
                current = network
                trySend(network != null)
            }
        }

        @Synchronized override fun onAvailable(network: Network) {
            reported = true
            current = network
            trySend(true)
        }

        @Synchronized override fun onLost(network: Network) {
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
}.distinctUntilChanged()
