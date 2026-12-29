package app.omniroute.santiago.network

import app.omniroute.santiago.board.OpendataTrainSource
import app.omniroute.santiago.fares.PublicFareLookup
import app.omniroute.santiago.hiking.SwisstopoHikingApi
import app.omniroute.santiago.i18n.GoogleTranslateClient
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.sports.LiftRadarFetcher
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class SharedHttpTest {
    private fun extractClient(instance: Any, fieldName: String = "client"): OkHttpClient {
        val field = runCatching {
            instance.javaClass.getDeclaredField(fieldName)
        }
            .getOrElse { instance.javaClass.getDeclaredField("${fieldName}\$delegate") }
        field.isAccessible = true
        val value = field.get(instance)
        return (if (value is Lazy<*>) value.value else value) as OkHttpClient
    }

    @Test
    fun featureClientsShareOneConnectionPoolAndDispatcher() {
        val clients =
            listOf(
                extractClient(KanteClient()),
                extractClient(OpendataTrainSource()),
                extractClient(PublicFareLookup()),
                extractClient(SwisstopoHikingApi()),
                GoogleTranslateClient.defaultOkHttpClient(),
                extractClient(LiftRadarFetcher(), "http"),
            )
        val pools = clients.mapTo(LinkedHashSet()) { it.connectionPool }
        val dispatchers = clients.mapTo(LinkedHashSet()) { it.dispatcher }
        assertEquals(1, pools.size)
        assertEquals(1, dispatchers.size)
        assertSame(SharedHttp.client.connectionPool, pools.single())
        assertSame(SharedHttp.client.dispatcher, dispatchers.single())
    }

    @Test
    fun derivedClientsKeepIsolatedSecurityAndCachePolicies() {
        val kante = extractClient(KanteClient())
        assertSame(CookieJar.NO_COOKIES, kante.cookieJar)
        assertNull(kante.cache)
        assertEquals(false, kante.followRedirects)
        assertEquals(false, kante.followSslRedirects)
    }
}
