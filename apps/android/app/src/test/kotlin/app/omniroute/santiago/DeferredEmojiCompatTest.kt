package app.omniroute.santiago

import android.annotation.SuppressLint
import android.graphics.Typeface
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.Text
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.emoji2.text.EmojiCompat
import androidx.emoji2.text.MetadataRepo
import app.omniroute.santiago.ui.SantiagoTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class DeferredEmojiCompatTest {
    @get:Rule val ui = createEmptyComposeRule()
    private val host = Robolectric.buildActivity(ComponentActivity::class.java)

    @After
    fun cleanUp() {
        host.pause().stop().destroy()
        DeferredEmojiCompat.resetForTest()
    }

    /** Newer emoji in a text that was on the screen first, on an Android without them. */
    @Test @Config(sdk = [26]) fun olderAndroidLaysTextOutAgain() = assertTrue(layoutsAfterLoading() > 0)

    @Test fun recentAndroidDoesNotLayEveryTextOutAgain() = assertEquals(0, layoutsAfterLoading())

    @SuppressLint("RestrictedApi")
    private fun layoutsAfterLoading(): Int {
        DeferredEmojiCompat.resetForTest()
        var layouts = 0
        host.setup().get().setContent {
            SantiagoTheme("en", false) { Text("Zürich 🏔️", onTextLayout = { layouts++ }) }
        }
        ui.waitForIdle()
        ui.onNodeWithText("Zürich 🏔️").assertIsDisplayed()
        val before = layouts
        assertTrue(before > 0)

        val config =
            object :
                EmojiCompat.Config(
                    EmojiCompat.MetadataRepoLoader { callback ->
                        callback.onLoaded(MetadataRepo.create(Typeface.DEFAULT))
                    },
                ) {}
        val compat = EmojiCompat.reset(config)
        DeferredEmojiCompat.initializeWith(config)
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        assertTrue(EmojiCompat.isConfigured())
        assertEquals(EmojiCompat.LOAD_STATE_SUCCEEDED, compat.loadState)
        assertTrue(DeferredEmojiCompat.ready.value)
        ui.onNodeWithText("Zürich 🏔️").assertIsDisplayed()
        return layouts - before
    }
}
