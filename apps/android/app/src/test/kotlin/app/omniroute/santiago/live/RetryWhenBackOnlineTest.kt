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
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import okhttp3.OkHttpClient
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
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

    private val host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    private val network = shadowOf(host.get().getSystemService(ConnectivityManager::class.java))
    private val others = network.networkCallbacks.toSet()
    private val asked = CopyOnWriteArrayList<PlanRequest>()
    @Volatile private var hold: CountDownLatch? = null
    private val model =
        Planner(
            host.get().application,
            KanteClient(
                http =
                    OkHttpClient.Builder()
                        .addInterceptor { chain ->
                            if (chain.request().url.pathSegments.last() == "Plan") {
                                val raw = Buffer()
                                chain.request().body!!.writeTo(raw)
                                raw.skip(5)
                                asked += PlanRequest.parseFrom(raw.readByteArray())
                                hold?.await(20, TimeUnit.SECONDS)
                            }
                            throw IOException("No network")
                        }
                        .build(),
            ),
        )
    private val bern = Place.newBuilder().setId("st:8507000").setName("Bern").setPos(coord(46.9488, 7.4391)).build()
    private val thun = Place.newBuilder().setId("st:8507100").setName("Thun").setPos(coord(46.7548, 7.6296)).build()

    @Before
    fun offline() {
        network.setActiveNetworkInfo(null)
        model.origin = bern
        model.destination = thun
        host.get().setContent { RefreshVisiblePlan(model, null) }
        ui.waitForIdle()
    }

    @After
    fun close() {
        hold?.countDown()
        host.pause().stop().destroy()
    }

    private fun until(done: () -> Boolean) =
        ui.waitUntil(15_000) {
            shadowOf(Looper.getMainLooper()).idle()
            done()
        }

    /** Fails, and everything that follows from that has happened. */
    private fun failed() {
        until { !model.loading && model.planError == NOT_REACHED }
        settle()
    }

    private fun settle() =
        repeat(3) {
            shadowOf(Looper.getMainLooper()).idle()
            ui.waitForIdle()
        }

    private fun networkIs(back: Boolean) = ui.runOnUiThread { networkIsNow(back) }

    private fun networkIsNow(back: Boolean) {
        val one = ShadowNetwork.newInstance(7)
        (network.networkCallbacks - others).forEach { if (back) it.onAvailable(one) else it.onLost(one) }
    }

    @Test
    fun aTripThatFailedWithoutANetworkIsAskedForAgainOnce() {
        ui.runOnUiThread { model.route() }
        failed()
        assertEquals(Panel.Results, model.panel)
        val before = asked.size
        networkIs(back = true)
        until { asked.size > before }
        failed()
        assertEquals("Its own failure is not a new network", before * 2, asked.size)
    }

    @Test
    fun aNetworkThatIsBackBeforeTheFailureCountsToo() {
        val gate = CountDownLatch(1)
        hold = gate
        ui.runOnUiThread { model.route() }
        until { asked.isNotEmpty() }
        settle()
        networkIs(back = true)
        settle()
        hold = null
        gate.countDown()
        val one = asked.size
        until { asked.size > one }
        failed()
    }

    @Test
    fun evenOneThatIsBackInTheSameMoment() {
        val gate = CountDownLatch(1)
        hold = gate
        ui.runOnUiThread {
            model.route()
            networkIsNow(back = true)
        }
        until { asked.isNotEmpty() }
        hold = null
        gate.countDown()
        val one = asked.size
        until { asked.size > one }
        failed()
    }

    @Test
    fun underAnotherPageItWaitsUntilOneIsBack() {
        ui.runOnUiThread { model.route() }
        failed()
        val before = asked.size
        ui.runOnUiThread { model.push(Panel.Time) }
        settle()
        networkIs(back = true)
        settle()
        assertEquals("Nobody sees the trips", before, asked.size)
        ui.runOnUiThread { model.back() }
        until { asked.size > before }
        failed()
    }

    @Test
    fun itIsTheSameQuestion() {
        val options = PlanOptions.newBuilder().setMaxTransfers(1).setTransferMarginS(420).build()
        ui.runOnUiThread { model.route(custom = options) }
        failed()
        val before = asked.size
        assertEquals(options, asked.last().options)
        networkIs(back = true)
        until { asked.size > before }
        failed()
        assertEquals(options, asked.last().options)
    }
}
