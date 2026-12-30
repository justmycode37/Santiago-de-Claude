package app.omniroute.santiago

import android.content.Intent
import android.net.Uri
import app.omniroute.santiago.community.repoRoot
import app.omniroute.santiago.incoming.appFragment
import app.omniroute.santiago.kante.ENGINE
import app.omniroute.santiago.kante.SharedRules
import java.io.File
import java.net.URI
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The one address the app asks (shared/server.json), and the one whose links open it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = android.app.Application::class)
class ServerAddressTest {
    @get:Rule val rules = SharedRules.use()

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
    fun publishedTripLinksAndTheEnginesTripPathsOpenTheApp() {
        val host = URI(ENGINE).host
        assertEquals(MainActivity::class.java.name, opens("$SITE#Jsru3aQDnx5"))
        assertEquals(MainActivity::class.java.name, opens("$ENGINE/j/Jsru3aQDnx5"))
        // (a filter can name a port, but not that there must be none: `appFragment` refuses the others, below)
        if (URI(ENGINE).port != -1) assertNull(opens("https://$host:8481/j/Jsru3aQDnx5"))
        assertNull(opens("$ENGINE/s/Ab3dE6fG9h"))
        assertNull(opens("https://$host:8481/s/Ab3dE6fG9h"))
        assertNull(opens("https://engine.example/s/Ab3dE6fG9h"))
        assertNull(opens("$ENGINE/kante.v1.Engine/Plan"))
    }

    @Test
    fun onlyThePublishedSiteAndTheEnginesTripPathsSupplyTrips() {
        assertEquals("Jsru3aQDnx5", appFragment("$SITE#Jsru3aQDnx5"))
        assertEquals("Jsru3aQDnx5", appFragment("$ENGINE/j/Jsru3aQDnx5"))
        assertEquals("RFZc5nLA2Kx5D4nM", appFragment("$ENGINE/j/Jsru3aQDnx5#RFZc5nLA2Kx5D4nM"))
        assertNull(appFragment("https://engine.example/j/Jsru3aQDnx5"))
        assertNull(appFragment("https://${URI(ENGINE).host}:8481/j/Jsru3aQDnx5"))
        assertNull(appFragment("$ENGINE/s/Ab3dE6fG9h"))
        assertNull(appFragment("https://${URI(ENGINE).host}:8481/s/Ab3dE6fG9h"))
        assertNull(appFragment("https://engine.example/s/Ab3dE6fG9h"))
    }
}
