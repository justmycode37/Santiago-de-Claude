package app.omniroute.santiago.map

import android.Manifest
import android.app.Application
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.tracking.TestTrips
import app.omniroute.santiago.tracking.buildModel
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
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** What the position and the followed trip bring onto the shelves of [MapFiles]. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class MapKeepTest {
    @get:Rule val rules = SharedRules.use()
    @get:Rule val folder = TemporaryFolder()

    @Volatile private var isOnline = true
    @Volatile private var located = true
    private var isDear = false
    /** What the service cannot give just now. */
    @Volatile private var broken: String? = null
    private val online = MutableStateFlow(true)
    private var now = 0.0
    private val asked = Collections.synchronizedList(mutableListOf<String>())
    private val network =
        OkHttpClient.Builder()
            .addInterceptor { chain ->
                if (!isOnline) throw IOException("no connection")
                asked += chain.request().url.toString()
                Response.Builder()
                    .request(chain.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(if (chain.request().url.toString() == broken) 503 else 200)
                    .message("")
                    .body("a tile".toResponseBody())
                    .build()
            }
            .build()
    private val files by lazy { MapFiles(File(folder.root, "map-files"), { located }, network) }

    private fun shelf(name: String) = File(folder.root, "map-files/$name").list().orEmpty().toList()

    private fun TestScope.keep() =
        MapKeep(files, { isDear }, online, backgroundScope, StandardTestDispatcher(testScheduler), { now })

    /** (what waits for another try waits in the background: nobody asks for it) */
    private fun TestScope.pass(seconds: Int) = advanceTimeBy(seconds * 1000L)

    private fun MapKeep.bern() = place(46.9488, 7.4391, 1f, isKept = true)

    @Test
    fun theMapRoundThemIsLoadedOnceAndAfterWhatIsSeen() = runTest {
        val keep = keep()
        keep.place(48.85, 2.35, 1f, isKept = false)
        pass(60)
        assertTrue("not abroad", asked.isEmpty())
        keep.bern()
        pass(7)
        assertTrue(asked.isEmpty())
        pass(3)
        val all = asked.size
        assertTrue("$all", all > 50 && shelf("place").size == all)
        now = 60.0
        keep.bern()
        pass(60)
        assertEquals(all, asked.size)
    }

    @Test
    fun withoutThePermissionThePlaceGoesAndDoesNotCome() = runTest {
        val keep = keep()
        keep.bern()
        pass(10)
        assertTrue(shelf("place").isNotEmpty())
        now = 5000.0
        keep.place(47.3779, 8.5403, 1f, isKept = true)
        located = false
        keep.forgetPlace()
        online.value = false
        pass(1)
        online.value = true
        pass(4000)
        files.flushForTests()
        assertTrue(shelf("place").isEmpty() && asked.none { "/14/8580/" in it })
    }

    private fun trip(journey: Journey = TestTrips.journey()) = buildModel(journey, emptyMap(), emptyMap(), 0)

    @Test
    fun oneTileThatFailsIsTriedAgainAndTheOthersDoNotWaitForIt() = runTest {
        val keep = keep()
        keep.journey(trip())
        pass(3)
        val all = asked.toList()
        assertTrue("${all.size}", all.size > 10 && all.any { "/14/" in it })
        keep.journey(null)
        File(folder.root, "map-files").deleteRecursively()
        asked.clear()
        broken = all[3]
        keep.journey(trip())
        pass(3)
        assertEquals(all.size - 1, shelf("journey").size)
        assertEquals(all, asked)
        broken = null
        pass(31)
        assertEquals(all.size, shelf("journey").size)
        assertEquals("the one alone is asked for again", all + all[3], asked)
    }

    /** [Follow] tells of its ways once, and nobody tells again. */
    @Test
    fun aTripFollowedWithoutANetworkIsLoadedOnceThereIsOneUnlessItWasStopped() = runTest {
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        Follow.setAppVisible(false)
        Follow.onWays = keep()::journey
        fun network(isThere: Boolean) {
            isOnline = isThere
            isDear = !isThere
            online.value = isThere
        }
        fun follow() {
            network(false)
            val ride = TestTrips.ride(System.currentTimeMillis() / 1000 - TestTrips.T)
            val journey = Journey.newBuilder().setId("test").setDep(ride.from.dep).setArr(ride.to.arr)
            Follow.start(app, journey.addLegs(Leg.newBuilder().setRide(ride)).build(), "Alpha", "Gamma")
            pass(60)
        }
        try {
            follow()
            Follow.stop(app)
            network(true)
            pass(4_000)
            assertTrue(asked.isEmpty())
            follow()
            assertTrue(asked.isEmpty())
            network(true)
            pass(5)
            assertTrue("${asked.size}", asked.size > 10)
            assertEquals(asked.size, shelf("journey").size)
        } finally {
            Follow.stop(app)
            Follow.onWays = {}
        }
    }
}
