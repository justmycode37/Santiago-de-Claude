package app.omniroute.santiago

import android.content.Intent
import android.net.Uri
import app.omniroute.santiago.community.repoRoot
import app.omniroute.santiago.kante.ENGINE
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The one address the app asks (shared/server.json), and the one whose links open it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = android.app.Application::class)
class ServerAddressTest {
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
    fun theAppAsksTheServerOfAllThreeApps() {
        assertEquals(JSONObject(File(repoRoot(), "shared/server.json").readText()).getString("engine"), ENGINE)
    }

    @Test
    fun onlyJourneyPathsOnTheServerOpenTheApp() {
        assertEquals(MainActivity::class.java.name, opens("$SITE#Jsru3aQDnx5"))
        assertEquals("https://localhost/#Jsru3aQDnx5", WebActivity.appLink(Uri.parse("$SITE#Jsru3aQDnx5")))
        assertEquals(MainActivity::class.java.name, opens("$ENGINE/j/Jsru3aQDnx5"))
        assertEquals("https://localhost/#Jsru3aQDnx5", WebActivity.appLink(Uri.parse("$ENGINE/j/Jsru3aQDnx5")))
        assertNull(opens("$ENGINE/s/Ab3dE6fG9h"))
        assertNull(WebActivity.appLink(Uri.parse("$ENGINE/s/Ab3dE6fG9h")))
    }
}
