package app.omniroute.santiago.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.view.View
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.BoardWidget
import app.omniroute.santiago.R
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
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val mgr: AppWidgetManager
        get() = AppWidgetManager.getInstance(app)

    private val stop = """{"engine":"https://engine.example","station":"Parent8507000","id":"8507000","name":"Bern"}"""
    private val id = 17

    @Before
    fun place() {
        app.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        app.getSharedPreferences("board-widget", 0).edit().clear().commit()
        // Bind an existing widget. createWidget also fires an initial refresh on a background
        // thread, which could overwrite the fixture and contact the stub engine in this test.
        shadowOf(mgr).bindAppWidgetId(id, ComponentName(app, BoardWidget::class.java))
    }

    private fun language(code: String?) {
        app.getSharedPreferences("santiago.shared", 0)
            .edit()
            .apply { if (code == null) remove("app-language") else putString("app-language", code) }
            .commit()
    }

    private fun keep(kind: String?, fails: Int = 0, at: Long = 1_700_000_000_000L, rows: Boolean = true) {
        val soon = System.currentTimeMillis() / 1000 + 3600
        val data =
            """[{"dep":$soon,"aimed":${soon - 300},"live":true,"cancelled":false,"line":"S7","to":"Thun","plat":"12","planned":"11"},""" +
                """{"dep":${soon + 600},"aimed":${soon + 600},"live":false,"cancelled":true,"line":"IC 8","to":"Chur","plat":"","planned":""}]"""
        app.getSharedPreferences("board-widget", 0)
            .edit()
            .apply {
                putString("stop.$id", stop)
                if (rows) putString("data.$id", data) else remove("data.$id")
                putLong("at.$id", at).putInt("fail.$id", fails)
                if (kind != null) putString("kind.$id", kind) else remove("kind.$id")
            }
            .commit()
    }

    private fun view(): View = shadowOf(mgr).getViewFor(id)

    private fun text(res: Int) = view().findViewById<TextView>(res).text.toString()

    private fun said(res: Int) = view().findViewById<View>(res).contentDescription?.toString()

    @Test
    fun drawsInTheSavedAppLanguageAfterAColdStart() {
        keep("ok")
        language("de")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Stand "))
        assertEquals("Bern", text(R.id.w_name)) // the stop's name, as the page gave it
        assertEquals("Fällt aus", text(R.id.w_note1))
        assertEquals("Abfahrten erneut abfragen", said(R.id.w_refresh))
        assertTrue(said(R.id.w_row0), said(R.id.w_row0)!!.contains("S7 nach Thun, 5 Minuten Verspätung, 12 statt 11"))
        assertTrue(said(R.id.w_row1), said(R.id.w_row1)!!.endsWith("IC 8 nach Chur, fällt aus"))
        assertEquals("+5′", text(R.id.w_note0))
    }

    @Test
    fun aChangeOfLanguageRedrawsEveryWordAndKeepsTheRest() {
        keep("fail", fails = 2)
        language("en")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("No connection · as at "))
        val before = app.getSharedPreferences("board-widget", 0).all.toMap()

        language("fr")
        WidgetLocalization.onLanguageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Pas de connexion · à "))
        assertEquals("Supprimé", text(R.id.w_note1))
        assertTrue(said(R.id.w_row0)!!.contains("S7 vers Thun, 5 minutes de retard"))

        language("it")
        WidgetLocalization.onLanguageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Nessuna connessione · alle "))

        // nothing the widget kept was rewritten by drawing it again
        assertEquals(before, app.getSharedPreferences("board-widget", 0).all.toMap())
    }

    @Test
    fun anUnsupportedOrMissingLanguageStaysEnglish() {
        keep("ok")
        for (code in listOf(null, "es", "zh-CN", "")) {
            language(code)
            BoardWidget.languageChanged(app)
            assertTrue("$code: " + text(R.id.w_status), text(R.id.w_status).startsWith("At "))
            assertEquals("Cancelled", text(R.id.w_note1))
            assertEquals("Ask for the departures again", said(R.id.w_refresh))
        }
    }

    @Test
    fun emptyStatesAndAWidgetWithoutAStopAreTranslatedToo() {
        keep("refused", fails = 1, rows = false)
        language("de")
        BoardWidget.languageChanged(app)
        assertEquals("Dem Dienst unbekannt", text(R.id.w_status))
        assertEquals("Der Dienst von Santiago hat keine Abfahrten für diese Haltestelle.", text(R.id.w_empty))

        keep(null, rows = false, at = 0)
        BoardWidget.languageChanged(app)
        assertEquals("Wird aktualisiert…", text(R.id.w_status))
        assertEquals("Abfahrten werden geladen…", text(R.id.w_empty))

        app.getSharedPreferences("board-widget", 0).edit().clear().commit()
        BoardWidget.languageChanged(app)
        assertEquals(
            "Öffne zuerst die Abfahrten einer Haltestelle in Santiago: Sie erscheinen dann hier.",
            text(R.id.w_empty),
        )
        assertEquals("Abfahrten", text(R.id.w_name))
    }

    @Test
    fun aWidgetKeptByAnOlderAppIsRecognisedWithoutAKind() {
        // no "kind.": the older app kept the words, the failures and the time of its last answer
        keep(null, fails = 1)
        app.getSharedPreferences("board-widget", 0).edit().putString("said.$id", "No connection · as at 12:00").commit()
        language("de")
        BoardWidget.languageChanged(app)
        assertTrue(text(R.id.w_status), text(R.id.w_status).startsWith("Keine Verbindung · Stand "))
    }

    @Test
    fun theLauncherPreviewHelpersFollowTheAppLanguage() {
        language("it")
        assertEquals("Caricamento delle partenze…", BoardWidget.loadingText(app))
        assertTrue(BoardWidget.atText(app, 0L).startsWith("Alle "))
        language(null)
        assertEquals("Loading departures…", BoardWidget.loadingText(app))
    }
}
