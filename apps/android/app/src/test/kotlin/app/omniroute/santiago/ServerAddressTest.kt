package app.omniroute.santiago

import android.content.Intent
import android.net.Uri
import app.omniroute.santiago.community.repoRoot
import app.omniroute.santiago.incoming.appFragment
import app.omniroute.santiago.kante.ENGINE
import java.io.File
import java.net.URI
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The one address the app asks, and whose short links open it: shared/server.json. */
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
    fun onlyTheServersShortLinksOpenTheApp() {
        val host = URI(ENGINE).host
        assertEquals(MainActivity::class.java.name, opens("$ENGINE/s/Ab3dE6fG9h"))
        assertNull(opens("https://$host:8481/s/Ab3dE6fG9h"))
        assertNull(opens("https://engine.example/s/Ab3dE6fG9h"))
        assertNull(opens("$ENGINE/kante.v1.Engine/Plan"))
    }

    @Test
    fun onlyAcceptShortLinksFromTheServer() {
        fun local(link: String) = appFragment(link)
        assertEquals("s=Ab3dE6fG9h", local("$ENGINE/s/Ab3dE6fG9h"))
        assertNull(local("https://${URI(ENGINE).host}:8481/s/Ab3dE6fG9h"))
        assertNull(local("https://engine.example/s/Ab3dE6fG9h"))
    }
}
