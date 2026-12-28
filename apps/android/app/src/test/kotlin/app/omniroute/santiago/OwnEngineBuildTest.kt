package app.omniroute.santiago

import android.content.Intent
import android.net.Uri
import app.omniroute.santiago.kante.ENGINE
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** "Santiago Test" (the build type `own`) is the only build with another engine, app id or links. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = android.app.Application::class)
class OwnEngineBuildTest {
    private val app = RuntimeEnvironment.getApplication()

    private fun opens(link: String) =
        app.packageManager
            .resolveActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(link))
                    .addCategory(Intent.CATEGORY_BROWSABLE)
                    .setPackage(app.packageName),
                0,
            )
            ?.activityInfo
            ?.name

    @Test
    fun everyOtherBuildAsksTheHostedEngine() {
        assertEquals("https://kante.omniroute.app", ENGINE)
        assertEquals("app.omniroute.santiago", app.packageName)
        assertEquals(MainActivity::class.java.name, opens("https://kante.omniroute.app/s/Ab3dE6fG9h"))
        assertNull(opens("https://engine.example/s/Ab3dE6fG9h"))
    }

    @Test
    fun itsShortcutsAreTheAppsOwn() {
        fun shortcuts(build: String) =
            File("src/$build/res/xml/shortcuts.xml")
                .readText()
                .replace("\r\n", "\n")
                .replace(Regex("<!--.*?-->\\s*", RegexOption.DOT_MATCHES_ALL), "")
        assertEquals(
            shortcuts("main")
                .replace("targetPackage=\"app.omniroute.santiago\"", "targetPackage=\"app.omniroute.santiago.test\""),
            shortcuts("own"),
        )
    }
}
