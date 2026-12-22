package app.omniroute.santiago

import android.annotation.SuppressLint
import android.graphics.Typeface
import android.os.Looper
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.text.EmojiSupportMatch
import androidx.emoji2.text.EmojiCompat
import androidx.emoji2.text.MetadataRepo
import app.omniroute.santiago.ui.SantiagoTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class DeferredEmojiCompatTest {
    @get:Rule val ui = createComposeRule()

    @After fun cleanUp() {
        DeferredEmojiCompat.resetForTest()
    }

    @SuppressLint("RestrictedApi")
    @Test fun deferredEmojiCompatInitializesAndUpdatesAlreadyComposedText() {
        DeferredEmojiCompat.resetForTest()
        var capturedMatch: EmojiSupportMatch? = null

        ui.setContent {
            SantiagoTheme("en", false) {
                capturedMatch = LocalTextStyle.current.platformStyle?.paragraphStyle?.emojiSupportMatch
                Text("Zürich 🏔️")
            }
        }
        ui.waitForIdle()
        ui.onNodeWithText("Zürich 🏔️").assertIsDisplayed()
        assertNull("Before deferred init completes, default typography carries no extra PlatformTextStyle", capturedMatch)

        val config = object : EmojiCompat.Config(
            EmojiCompat.MetadataRepoLoader { callback -> callback.onLoaded(MetadataRepo.create(Typeface.DEFAULT)) },
        ) {}
        val compat = EmojiCompat.reset(config)
        DeferredEmojiCompat.initializeWith(config)
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        assertTrue(EmojiCompat.isConfigured())
        assertEquals(EmojiCompat.LOAD_STATE_SUCCEEDED, compat.loadState)
        assertTrue(DeferredEmojiCompat.ready.value)
        assertEquals(EmojiSupportMatch.Default, capturedMatch)
        ui.onNodeWithText("Zürich 🏔️").assertIsDisplayed()
    }
}
