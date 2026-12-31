package app.omniroute.santiago.map

import android.Manifest
import android.app.Application
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.tracking.TestTrips
import java.io.File
import java.io.IOException
import java.util.Collections
import kante.v1.Journey
import kante.v1.Leg
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The trip is followed by [Follow] itself, as the app does it: it tells of its ways once, and nobody tells again. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowKeepsMapTest {
    @get:Rule val rules = SharedRules.use()
    @get:Rule val folder = TemporaryFolder()

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val online = MutableStateFlow(true)
    private var savesData = false
    private val asked = Collections.synchronizedList(mutableListOf<String>())
    private val network =
        OkHttpClient.Builder()
            .addInterceptor { chain ->
                if (!online.value) throw IOException("no connection")
                asked += chain.request().url.toString()
                Response.Builder()
                    .request(chain.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("")
                    .body("a tile".toResponseBody())
                    .build()
            }
            .build()

    private fun shelf() = File(folder.root, "map-files/journey").list().orEmpty().size

    private fun TestScope.keep() =
        MapKeep(
            MapFiles(File(folder.root, "map-files"), { false }, network),
            { savesData || !online.value },
            online,
            backgroundScope,
            StandardTestDispatcher(testScheduler),
        )

    private fun follow() {
        val ride = TestTrips.ride(System.currentTimeMillis() / 1000 - TestTrips.T)
        val journey =
            Journey.newBuilder()
                .setId("test")
                .setDep(ride.from.dep)
                .setArr(ride.to.arr)
                .addLegs(Leg.newBuilder().setRide(ride))
                .build()
        Follow.start(app, journey, "Alpha", "Gamma")
    }

    @Before
    fun setUp() {
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        Follow.setAppVisible(false)
    }

    @After
    fun stop() {
        Follow.stop(app)
        Follow.onWays = {}
    }

    @Test
    fun begunWithoutANetworkTheWaysAreLoadedOnceThereIsOne() = runTest {
        online.value = false
        Follow.onWays = keep()::journey
        follow()
        advanceTimeBy(60_000)
        assertTrue(asked.isEmpty() && shelf() == 0)
        online.value = true
        advanceTimeBy(5_000)
        assertTrue("${asked.size}", asked.size > 10)
        assertEquals(asked.size, shelf())
    }

    @Test
    fun begunWithDataSaverTheWaysAreLoadedOnceItIsOff() = runTest {
        savesData = true
        Follow.onWays = keep()::journey
        follow()
        advanceTimeBy(60_000)
        assertTrue(asked.isEmpty())
        savesData = false
        advanceTimeBy(300_000)
        assertTrue(shelf() > 10)
    }

    @Test
    fun aTripThatIsStoppedIsNotTriedAgain() = runTest {
        online.value = false
        Follow.onWays = keep()::journey
        follow()
        advanceTimeBy(5_000)
        Follow.stop(app)
        online.value = true
        advanceTimeBy(4_000_000)
        assertTrue(asked.isEmpty())
    }
}
