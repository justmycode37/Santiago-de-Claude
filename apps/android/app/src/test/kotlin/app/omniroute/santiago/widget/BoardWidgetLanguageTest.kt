package app.omniroute.santiago.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.view.View
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.BoardWidget
import app.omniroute.santiago.R
import app.omniroute.santiago.board.BoardUiState
import app.omniroute.santiago.board.toBoardRow
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.widgetStop
import kante.v1.Departure
import kante.v1.Place
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * The departures widget draws in the app's language (cold start included: no AppLocalization engine is made here), a
 * change of language redraws it from what it has, and nothing it kept is rewritten.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BoardWidgetLanguageTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val mgr: AppWidgetManager
        get() = AppWidgetManager.getInstance(app)

    private val stop = """{"id":"8507000","name":"Bern"}"""
    private val id = 17

    @Before
    fun place() {
        app.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        app.getSharedPreferences("board-widget", 0).edit().clear().commit()
        // Bind an existing widget without triggering an initial redraw.
        shadowOf(mgr).bindAppWidgetId(id, ComponentName(app, BoardWidget::class.java))
    }

    private fun language(code: String?) {
        app.getSharedPreferences("santiago.shared", 0)
            .edit()
            .apply { if (code == null) remove("app-language") else putString("app-language", code) }
            .commit()
    }

    private fun keep(at: Long = 1_700_000_000_000L, rows: Boolean = true) {
        val soon = System.currentTimeMillis() / 1000 + 3600
        val data =
            """[{"dep":$soon,"aimed":${soon - 300},"live":true,"cancelled":false,"line":"S7","to":"Thun","plat":"12","planned":"11"},""" +
                """{"dep":${soon + 600},"aimed":${soon + 600},"live":false,"cancelled":true,"line":"IC 8","to":"Chur","plat":"","planned":""}]"""
        app.getSharedPreferences("board-widget", 0)
            .edit()
            .putString("stop.$id", stop)
            .putString("data.$id", if (rows) data else "[]")
            .putLong("at.$id", at)
            .commit()
    }

    private fun view(): View = shadowOf(mgr).getViewFor(id)

    private fun text(res: Int) = view().findViewById<TextView>(res).text.toString()

    private fun said(res: Int) = view().findViewById<View>(res).contentDescription?.toString()

    @Test
    fun publicBoardsPublishSnapshotsAndRedrawsNeverRenewTheirTimestamp() {
        val station = Place.newBuilder().setId("st:Parentch:1:sloid:7000").setName("Bern").build()
        val now = System.currentTimeMillis()
        val departure = Departure.newBuilder().setHeadsign("Thun").setDep((now / 1000 + 90).toInt()).build()
        val board = BoardUiState(allRows = listOf(toBoardRow(departure, null)), lastLoadedMs = now)
        val saved = app.getSharedPreferences("board-widget", 0)
        app.widgetStop(station, board)
        assertEquals("Thun", text(R.id.w_dest0))
        assertEquals(now, saved.getLong("at.$id", 0))
        assertTrue(!saved.getString("stop.$id", null)!!.contains("engine"))
        app.widgetStop(station, board.copy(allRows = emptyList(), lastLoadedMs = now - 1))
        app.widgetStop(station.toBuilder().setId("st:Parentch:1:sloid:7100").build(), board.copy(allRows = emptyList()))
        BoardWidget().onUpdate(app, mgr, intArrayOf(id))
        assertEquals("Bern", text(R.id.w_name))
        assertEquals("Thun", text(R.id.w_dest0))
        assertEquals(now, saved.getLong("at.$id", 0))
        app.widgetStop(station, board.copy(allRows = emptyList(), lastLoadedMs = now + 1))
        assertEquals("Tap for current departures", text(R.id.w_empty))
        assertEquals(now + 1, saved.getLong("at.$id", 0))
    }

    @Test
    fun drawsInTheSavedAppLanguageAfterAColdStart() {
        keep()
        language("de")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Stand "))
        assertEquals("Bern", text(R.id.w_name)) // the stop's name, as the page gave it
        assertEquals("Fällt aus", text(R.id.w_note1))
        assertEquals("Für aktuelle Abfahrten antippen", said(R.id.w_refresh))
        assertTrue(said(R.id.w_row0), said(R.id.w_row0)!!.contains("S7 nach Thun, 5 Minuten Verspätung, 12 statt 11"))
        assertTrue(said(R.id.w_row1), said(R.id.w_row1)!!.endsWith("IC 8 nach Chur, fällt aus"))
        assertEquals("+5′", text(R.id.w_note0))
    }

    @Test
    fun aChangeOfLanguageRedrawsEveryWordAndKeepsTheRest() {
        keep()
        language("en")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("At "))
        val before = app.getSharedPreferences("board-widget", 0).all.toMap()

        language("fr")
        WidgetLocalization.onLanguageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("À "))
        assertEquals("Supprimé", text(R.id.w_note1))
        assertTrue(said(R.id.w_row0)!!.contains("S7 vers Thun, 5 minutes de retard"))

        language("it")
        WidgetLocalization.onLanguageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Alle "))

        // nothing the widget kept was rewritten by drawing it again
        assertEquals(before, app.getSharedPreferences("board-widget", 0).all.toMap())
    }

    @Test
    fun anUnsupportedOrMissingLanguageStaysEnglish() {
        keep()
        for (code in listOf(null, "es", "zh-CN", "")) {
            language(code)
            BoardWidget.languageChanged(app)
            assertTrue("$code: " + text(R.id.w_status), text(R.id.w_status).startsWith("At "))
            assertEquals("Cancelled", text(R.id.w_note1))
            assertEquals("Tap for current departures", said(R.id.w_refresh))
        }
    }

    @Test
    fun emptyStatesAndAWidgetWithoutAStopAreTranslatedToo() {
        keep(rows = false)
        language("de")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status).startsWith("Stand "))
        assertEquals("Für aktuelle Abfahrten antippen", text(R.id.w_empty))

        keep(rows = false, at = 0)
        BoardWidget.languageChanged(app)
        assertEquals(View.GONE, view().findViewById<View>(R.id.w_status).visibility)
        assertEquals("Für aktuelle Abfahrten antippen", text(R.id.w_empty))

        app.getSharedPreferences("board-widget", 0).edit().clear().commit()
        BoardWidget.languageChanged(app)
        assertEquals(
            "Öffne zuerst die Abfahrten einer Haltestelle in Santiago: Sie erscheinen dann hier.",
            text(R.id.w_empty),
        )
        assertEquals("Abfahrten", text(R.id.w_name))
    }

    @Test
    fun damagedStoredRowsDoNotDisplaceValidDepartures() {
        val saved = app.getSharedPreferences("board-widget", 0)
        saved
            .edit()
            .putString("data.$id", """[{"dep":-1},null,{"dep":240,"line":"IC 8"},{"dep":4294967296}]""")
            .putString("data.18", "[")
            .commit()
        val snapshots = WidgetSnapshots(saved, 200_000L)
        assertEquals("IC 8", snapshots.rows(id).single().line)
        assertTrue(snapshots.rows(18).isEmpty())
    }

    @Test
    fun snapshotsKeepRowIdentityAndShareOneLauncherAlarm() {
        val saved = app.getSharedPreferences("board-widget", 0)
        saved
            .edit()
            .putString(
                "data.$id",
                """[{"dep":300,"aimed":1,"line":"later"},{"dep":120,"line":"gone"},
                    {"dep":121,"aimed":119,"live":true,"line":"first"},{"dep":121,"line":"second"}]""",
            )
            .putString("data.18", """[{"dep":210,"line":"other"}]""")
            .commit()
        val ids = intArrayOf(18, id)
        val snapshot = WidgetSnapshots(saved, 151_000L)
        assertEquals(listOf("first", "second", "later"), snapshot.rows(id).map { it.line })
        assertEquals(listOf(1, 0, 0), snapshot.rows(id).map { it.delay })
        assertEquals(152_000L, snapshot.nextWake(ids))
        assertEquals(241_000L, WidgetSnapshots(saved, 151_001L).nextWake(ids))
        assertEquals(null, WidgetSnapshots(saved, 331_000L).nextWake(ids))
    }

    @Test
    fun snapshotsKeepNegativeDelayForEarlyDepartures() {
        val saved = app.getSharedPreferences("board-widget", 0)
        saved
            .edit()
            .putString("data.$id", """[{"dep":5400,"aimed":5520,"live":true,"line":"10","to":"Ostermundigen"}]""")
            .commit()
        val row = WidgetSnapshots(saved, 5_000_000L).rows(id).single()
        assertEquals(-2, row.delay)
    }
}
