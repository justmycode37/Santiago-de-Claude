package app.omniroute.santiago.widget

import android.app.AlarmManager
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.BoardWidget
import app.omniroute.santiago.kante.SharedRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BoardWidgetAlarmTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun deletingTheEarliestBoardReschedulesTheSharedAlarm() {
        val app = ApplicationProvider.getApplicationContext<Context>()
        val manager = AppWidgetManager.getInstance(app)
        val provider = ComponentName(app, BoardWidget::class.java)
        val alarms = shadowOf(requireNotNull(app.getSystemService(AlarmManager::class.java)))
        val widget = BoardWidget()
        val now = System.currentTimeMillis() / 1000
        val store = app.getSharedPreferences("board-widget", 0)
        val editor = store.edit().clear()
        for ((id, seconds) in listOf(17 to 120, 18 to 3600)) {
            shadowOf(manager).bindAppWidgetId(id, provider)
            editor.putString("stop.$id", """{"id":"8507000","name":"Bern"}""")
            editor.putString("data.$id", """[{"dep":${now + seconds},"line":"S7","to":"Thun"}]""")
        }
        editor.commit()
        fun remove(id: Int) =
            widget.onReceive(
                app,
                Intent(AppWidgetManager.ACTION_APPWIDGET_DELETED).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id),
            )

        ShadowAlarmManager.setAutoSchedule(false)
        try {
            widget.onUpdate(app, manager, intArrayOf(17, 18))
            assertEquals((now + 151) * 1000L, alarms.scheduledAlarms.single().triggerAtMs)
            remove(17)
            assertEquals((now + 3631) * 1000L, alarms.scheduledAlarms.single().triggerAtMs)
            assertEquals(AlarmManager.RTC, alarms.scheduledAlarms.single().type)
            remove(18)
            widget.onDisabled(app)
            assertTrue(alarms.scheduledAlarms.isEmpty())
        } finally {
            ShadowAlarmManager.setAutoSchedule(true)
        }
    }
}
