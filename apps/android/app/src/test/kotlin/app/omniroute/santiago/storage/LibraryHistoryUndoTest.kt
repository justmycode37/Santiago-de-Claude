package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.Place
import kante.v1.PlaceKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LibraryHistoryUndoTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private fun station(name: String, id: String, lat: Double) =
        Place.newBuilder()
            .setId(id)
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setIcon("station")
            .setName(name)
            .setPos(coord(lat, 7.4391))
            .build()

    private fun seeded(): Library {
        val library = Library(NativeStorage(app)).apply { load() }
        library.remember(station("Bern", "st:1", 46.94))
        Thread.sleep(2)
        library.remember(station("Thun", "st:2", 46.75))
        Thread.sleep(2)
        library.remember(station("Biel", "st:3", 47.13))
        return library
    }

    @Test
    fun forgetDeletesAtOnceAndUndoRestoresTheExactRecordAndPosition() {
        val library = seeded()
        val before = library.recents
        val middle = before[1]
        library.forget(middle.id)
        assertFalse(library.recents.any { it.id == middle.id })
        // Already persisted: a fresh load (process death) does not bring it back.
        assertEquals(2, Library(NativeStorage(app)).apply { load() }.recents.size)

        assertTrue(library.undoForget())
        assertEquals(before, library.recents)
        assertNull(library.removedRecent)
        val reloaded = Library(NativeStorage(app)).apply { load() }.recents
        assertEquals(before.map { it.id to it.time }, reloaded.map { it.id to it.time })
        assertEquals(middle.score, reloaded[1].score, 0.0)
    }

    @Test
    fun reRecordingTheRemovedPlaceIsNeverLostAndUndoCannotOverwriteIt() {
        val library = seeded()
        val bern = library.recents.first { it.destination?.id == "st:1" }
        library.forget(bern.id)
        library.remember(station("Bern", "st:1", 46.94))
        val fresh = library.recents.first { it.destination?.id == "st:1" }
        assertNotEquals(bern.id, fresh.id)
        assertNull(library.removedRecent)

        // Neither a stale Undo nor a late dismiss touches the newer record.
        assertFalse(library.undoForget())
        library.dismissForget()
        assertEquals(listOf(fresh), library.recents.filter { it.destination?.id == "st:1" })
        assertTrue(Library(NativeStorage(app)).apply { load() }.recents.any { it.id == fresh.id })
    }

    @Test
    fun clearOrReloadMakesAnEarlierUndoInert() {
        val library = seeded()
        val first = library.recents.first()
        library.forget(first.id)
        val token = library.removedRecent
        library.clear()
        assertNull(library.removedRecent)
        assertFalse(library.undoForget(token))
        assertTrue(library.recents.isEmpty())

        val again = seeded()
        again.forget(again.recents.first().id)
        val stale = again.removedRecent
        again.load()
        assertFalse(again.undoForget(stale))
    }

    @Test
    fun aSecondRemovalReplacesTheOfferAndStaleTokensAreIgnored() {
        val library = seeded()
        val (a, b) = library.recents
        library.forget(a.id)
        val firstToken = library.removedRecent
        library.forget(b.id)
        val secondToken = library.removedRecent
        // The first timer firing late must not end the second offer.
        library.dismissForget(firstToken)
        assertEquals(secondToken, library.removedRecent)
        assertFalse(library.undoForget(firstToken))
        assertTrue(library.undoForget())
        assertTrue(library.recents.any { it.id == b.id })
        assertFalse(library.recents.any { it.id == a.id })
    }
}
