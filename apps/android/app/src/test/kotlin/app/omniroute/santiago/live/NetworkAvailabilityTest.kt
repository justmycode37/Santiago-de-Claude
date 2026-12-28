package app.omniroute.santiago.live

import android.content.Context
import android.net.ConnectivityManager
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowNetwork

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class NetworkAvailabilityTest {
    @Test
    fun offlineStartupHandoverAndDisposal() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<Context>()
        val cm = requireNotNull(app.getSystemService(ConnectivityManager::class.java))
        val shadow = shadowOf(cm)
        shadow.setActiveNetworkInfo(null)
        val before = shadow.networkCallbacks.toSet()
        val received = Channel<Boolean>(Channel.UNLIMITED)
        val collection = launch { networkAvailability(app).collect { received.send(it) } }
        try {
            withTimeout(3000L) {
                assertFalse(received.receive())
                val callback = (shadow.networkCallbacks - before).single()
                val cell = ShadowNetwork.newInstance(7)
                val wifi = ShadowNetwork.newInstance(9)
                callback.onAvailable(cell)
                assertTrue(received.receive())
                callback.onAvailable(wifi)
                callback.onLost(cell) // handover, Wi-Fi is still usable
                callback.onLost(wifi)
                assertFalse(received.receive())
                callback.onAvailable(cell)
                assertTrue(received.receive())
            }
        } finally {
            collection.cancelAndJoin()
        }
        assertEquals(before, shadow.networkCallbacks)
    }
}
