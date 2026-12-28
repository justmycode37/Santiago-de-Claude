package app.omniroute.santiago.live

import android.net.ConnectivityManager
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.NOT_REACHED
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Place
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowNetwork

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RetryWhenBackOnlineTest {
    @get:Rule val ui = createEmptyComposeRule()

    @Test fun aTripThatFailedWithoutANetworkIsAskedForAgain() {
        val host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val network = shadowOf(host.get().getSystemService(ConnectivityManager::class.java))
        network.setActiveNetworkInfo(null)
        val before = network.networkCallbacks.toSet()
        val plans = AtomicInteger()
        val model = Planner(host.get().application, KanteClient(http = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.pathSegments.last() == "Plan") plans.incrementAndGet()
            throw IOException("No network")
        }.build()))
        model.origin = Place.newBuilder().setId("st:8507000").setName("Bern").setPos(coord(46.9488, 7.4391)).build()
        model.destination = Place.newBuilder().setId("st:8507100").setName("Thun").setPos(coord(46.7548, 7.6296)).build()
        host.get().setContent { RefreshVisiblePlan(model, null) }
        fun failed() = ui.waitUntil(15_000) { shadowOf(Looper.getMainLooper()).idle(); !model.loading && model.planError == NOT_REACHED }

        ui.runOnUiThread { model.route() }
        failed()
        assertEquals(Panel.Results, model.panel)
        ui.waitForIdle()
        val asked = plans.get()
        ui.runOnUiThread { (network.networkCallbacks - before).forEach { it.onAvailable(ShadowNetwork.newInstance(7)) } }
        ui.waitUntil(15_000) { shadowOf(Looper.getMainLooper()).idle(); plans.get() > asked }
        failed()
        host.pause().stop().destroy()
    }
}
