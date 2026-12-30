package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips
import app.omniroute.santiago.tracking.buildModel
import java.io.File
import java.io.IOException
import java.util.Collections
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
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

/** What the position and the followed trip bring onto the shelves of [MapFiles]. */
@OptIn(ExperimentalCoroutinesApi::class)
class MapKeepTest {
    @get:Rule val rules = SharedRules.use()
    @get:Rule val folder = TemporaryFolder()

    @Volatile private var isOnline = true
    @Volatile private var located = true
    private var isDear = false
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
                    .code(200)
                    .message("")
                    .body("a tile".toResponseBody())
                    .build()
            }
            .build()
    private val files by lazy { MapFiles(File(folder.root, "map-files"), { located }, network) }

    private fun shelf(name: String) = File(folder.root, "map-files/$name").list().orEmpty().toList()

    private fun TestScope.keep() = MapKeep(files, { isDear }, this, StandardTestDispatcher(testScheduler), { now })

    private fun MapKeep.bern(speed: Float = 1f) = place(46.9488, 7.4391, speed, isKept = true)

    @Test
    fun theMapRoundThemIsLoadedOnceAndAfterWhatIsSeen() = runTest {
        val keep = keep()
        keep.bern()
        advanceTimeBy(7_000)
        assertTrue(asked.isEmpty())
        advanceUntilIdle()
        val all = asked.size
        assertTrue("$all", all > 50 && shelf("place").size == all)
        now = 60.0
        keep.bern()
        advanceUntilIdle()
        assertEquals(all, asked.size)
    }

    @Test
    fun notOnARideNorAbroadNorWithDataSaver() = runTest {
        val keep = keep()
        keep.bern(speed = 30f)
        keep.place(48.85, 2.35, 1f, isKept = false)
        advanceUntilIdle()
        isDear = true
        now = 1000.0
        keep.bern()
        now = 1200.0
        keep.bern()
        advanceUntilIdle()
        assertTrue(asked.isEmpty())
        isDear = false
        now = 1201.0
        keep.bern()
        advanceUntilIdle()
        assertTrue("it is tried again", shelf("place").isNotEmpty())
    }

    @Test
    fun withoutThePermissionThePlaceGoesAndDoesNotCome() = runTest {
        val keep = keep()
        keep.bern()
        advanceUntilIdle()
        assertTrue(shelf("place").isNotEmpty())
        now = 5000.0
        keep.place(47.3779, 8.5403, 1f, isKept = true)
        located = false
        keep.forgetPlace()
        advanceUntilIdle()
        files.flushForTests()
        assertTrue(shelf("place").isEmpty() && asked.none { "/14/8580/" in it })
    }

    @Test
    fun theWaysOfTheFollowedTripAreThereWithoutANetworkAndWithoutThePermission() = runTest {
        located = false
        val keep = keep()
        val trip = buildModel(TestTrips.journey(), emptyMap(), emptyMap(), 0)
        isOnline = false
        keep.journey(trip)
        advanceUntilIdle()
        isOnline = true
        keep.journey(trip)
        advanceUntilIdle()
        val all = asked.size
        assertTrue("$all", all > 10 && shelf("journey").size == all)
        assertTrue("near where they board", asked.any { "/14/" in it })
        keep.journey(trip)
        keep.forgetPlace()
        advanceUntilIdle()
        files.flushForTests()
        assertEquals(all, asked.size)
        assertEquals(all, shelf("journey").size)
    }
}
