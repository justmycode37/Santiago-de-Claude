package app.omniroute.santiago.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.LayoutInflater
import android.view.View
import android.view.View.MeasureSpec
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.BoardWidget
import app.omniroute.santiago.R
import java.io.File
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The departures widget on a normal 4x3 home screen at larger font sizes, left-to-right and right-to-left: time, line
 * and platform stay whole beside a long destination, each row is read once by a screen reader, and the layouts (and the
 * launcher's preview) carry no left/right attributes and no words of their own.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BoardWidgetLayoutTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val mgr: AppWidgetManager
        get() = AppWidgetManager.getInstance(app)

    private val stop =
        """{"engine":"https://engine.example","station":"Parent8507000","id":"8507000","name":"Bern Hauptbahnhof"}"""
    private val id = 23
    private val widgetW = 300 // dp: a 4x3 widget
    private val widgetH = 220

    @Before
    fun place() {
        app.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        app.getSharedPreferences("board-widget", 0).edit().clear().commit()
        shadowOf(mgr).bindAppWidgetId(id, ComponentName(app, BoardWidget::class.java))
        val soon = System.currentTimeMillis() / 1000 + 3600
        // row 0: late, platform changed, a long destination; row 1: cancelled, plain platform
        val data =
            """[{"dep":$soon,"aimed":${soon - 300},"live":true,"cancelled":false,"line":"IR 15","to":"Zürich Flughafen Bahnhof Nord","plat":"12","planned":"11"},""" +
                """{"dep":${soon + 600},"aimed":${soon + 600},"live":false,"cancelled":true,"line":"S7","to":"Thun","plat":"8","planned":""}]"""
        app.getSharedPreferences("board-widget", 0)
            .edit()
            .putString("stop.$id", stop)
            .putString("data.$id", data)
            .putLong("at.$id", 1_700_000_000_000L)
            .putInt("fail.$id", 0)
            .putString("kind.$id", "ok")
            .commit()
    }

    private fun drawn(fontScale: Float, rtl: Boolean): View {
        RuntimeEnvironment.setFontScale(fontScale)
        BoardWidget.languageChanged(app)
        val root = shadowOf(mgr).getViewFor(id)
        val d = app.resources.displayMetrics.density
        root.layoutDirection = if (rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        val w = (widgetW * d).toInt()
        val h = (widgetH * d).toInt()
        root.measure(
            MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY),
        )
        root.layout(0, 0, w, h)
        return root
    }

    private fun View.v(res: Int): View = findViewById(res)

    private fun assertWithin(row: View, child: View, what: String) {
        assertEquals("$what is drawn", View.VISIBLE, child.visibility)
        assertTrue("$what has a width", child.width > 0)
        assertTrue("$what starts inside its row (${child.left})", child.left >= 0)
        assertTrue("$what ends inside its row (${child.right} of ${row.width})", child.right <= row.width)
    }

    private fun check(fontScale: Float, rtl: Boolean, platformToo: Boolean) {
        val root = drawn(fontScale, rtl)
        val row = root.v(R.id.w_row0)
        val time = root.v(R.id.w_time0)
        val line = root.v(R.id.w_line0)
        val dest = root.v(R.id.w_dest0)
        val note = root.v(R.id.w_note0)
        val platx = root.v(R.id.w_platx0)
        val tag = "font $fontScale, ${if (rtl) "rtl" else "ltr"}"
        assertWithin(row, time, "$tag: time")
        assertWithin(row, line, "$tag: line")
        assertWithin(row, dest, "$tag: destination")
        if (platformToo) {
            assertWithin(row, note, "$tag: delay")
            assertWithin(row, platx, "$tag: platform")
        }
        // the order follows the reading direction: time first, then line, destination, delay, platform
        if (rtl) {
            assertTrue("$tag: time at the start", time.left >= line.right)
            assertTrue("$tag: line before destination", line.left >= dest.right)
            assertTrue("$tag: platform at the end", platx.right <= note.left)
        } else {
            assertTrue("$tag: time at the start", time.right <= line.left)
            assertTrue("$tag: line before destination", line.right <= dest.left)
            assertTrue("$tag: platform at the end", platx.left >= note.right)
        }
        // the destination is what gives way: it is still shown (ellipsised), never pushed out
        assertTrue("$tag: destination keeps some room (${dest.width})", dest.width > 0)
        // the platform of a row without a change is the plain one, at the end too
        val plain = root.v(R.id.w_plat1)
        assertEquals(View.VISIBLE, plain.visibility)
        assertEquals(View.GONE, root.v(R.id.w_platx1).visibility)
    }

    @Test
    fun normalSizeFitsLeftToRightAndRightToLeft() {
        check(1.0f, rtl = false, platformToo = true)
        check(1.0f, rtl = true, platformToo = true)
    }

    @Test
    fun largerFontsKeepEveryPartOfARowInsideTheWidget() {
        for (scale in listOf(1.3f, 1.5f)) {
            check(scale, rtl = false, platformToo = true)
            check(scale, rtl = true, platformToo = true)
        }
    }

    @Test
    fun theLargestFontKeepsTimeAndLineWholeBesideALongDestination() {
        // 200 %: the destination gives way first; time and line are never cut
        check(2.0f, rtl = false, platformToo = false)
        check(2.0f, rtl = true, platformToo = false)
    }

    @Test
    fun eachRowIsReadOnceByAScreenReader() {
        val root = drawn(1.0f, rtl = false)
        for (r in listOf(R.id.w_row0, R.id.w_row1)) {
            val row = root.v(r)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, row.importantForAccessibility)
            assertTrue("a spoken row", !row.contentDescription.isNullOrEmpty())
        }
        // (the parts of a row are not read again one by one)
        for (part in
            listOf(
                R.id.w_time0,
                R.id.w_line0,
                R.id.w_dest0,
                R.id.w_note0,
                R.id.w_plat0,
                R.id.w_platx0,
                R.id.w_time1,
                R.id.w_line1,
                R.id.w_dest1,
                R.id.w_plat1,
            )) {
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, root.v(part).importantForAccessibility)
        }
        assertTrue(root.v(R.id.w_refresh).contentDescription.toString().isNotEmpty())
        // numbers and the delay keep their own left-to-right order in a right-to-left phone
        for (part in listOf(R.id.w_time0, R.id.w_line0, R.id.w_note0, R.id.w_plat1)) {
            assertEquals(View.TEXT_DIRECTION_LTR, root.v(part).textDirection)
        }
    }

    /** Use the real preview layout to regenerate the legacy launcher image with -PsantiagoScreens. */
    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [35], qualifiers = "en-rUS-notnight-xhdpi")
    fun legacyPickerPreview() {
        val view = LayoutInflater.from(app).inflate(R.layout.widget_board_preview, null)
        val width = (widgetW * app.resources.displayMetrics.density).toInt()
        view.measure(
            MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        val height = view.measuredHeight
        view.layout(0, 0, width, height)
        assertTrue(height in (width / 3)..width)
        assertTrue(view.v(R.id.w_name).width > 0)
        val dest = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dest.mkdirs()
        val image = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(image))
        File(dest, "board_preview.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test
    fun thePreviewShowsFixedExamplesFromStringsInTheAppsOwnLanguages() {
        val view = LayoutInflater.from(app).inflate(R.layout.widget_board_preview, null)
        assertEquals(app.getString(R.string.widget_preview_stop), (view.v(R.id.w_name) as TextView).text.toString())
        assertEquals("At 05:00", (view.v(R.id.w_status) as TextView).text.toString())
        for (r in listOf(R.id.w_row0, R.id.w_row1, R.id.w_row2, R.id.w_row3, R.id.w_row4)) assertEquals(
            View.VISIBLE,
            view.v(r).visibility,
        )
        for (r in listOf(R.id.w_row5, R.id.w_row6, R.id.w_row7)) assertEquals(View.GONE, view.v(r).visibility)
        assertEquals("+2′", (view.v(R.id.w_note1) as TextView).text.toString())
        assertEquals("6", (view.v(R.id.w_platx4) as TextView).text.toString())
        assertEquals(View.GONE, view.v(R.id.w_plat4).visibility)
        fun status(l: Locale): String {
            val c = Configuration(app.resources.configuration).apply { setLocale(l) }
            return app.createConfigurationContext(c).getString(R.string.widget_preview_status)
        }
        assertEquals("Stand 05:00", status(Locale.GERMAN))
        assertEquals("À 05:00", status(Locale.FRENCH))
        assertEquals("Alle 05:00", status(Locale.ITALIAN))
    }

    @Test
    fun theLayoutsUseStartAndEndAndHaveNoWordsOfTheirOwn() {
        val dir = listOf(File("src/main/res/layout"), File("app/src/main/res/layout")).first { it.isDirectory }
        for (name in listOf("widget_board.xml", "widget_board_preview.xml")) {
            val xml = File(dir, name).readText()
            for (bad in
                listOf(
                    "layout_marginLeft",
                    "layout_marginRight",
                    "android:paddingLeft",
                    "android:paddingRight",
                    "drawableLeft",
                    "drawableRight",
                    "gravity=\"right",
                    "gravity=\"left",
                )) {
                assertFalse("$name has $bad", xml.contains(bad))
            }
            // (every android:text is a string resource)
            val literal =
                Regex("""android:text="([^"]*)"""")
                    .findAll(xml)
                    .map { it.groupValues[1] }
                    .filterNot { it.startsWith("@string/") }
                    .toList()
            assertTrue("$name has words of its own: $literal", literal.isEmpty())
        }
    }
}
