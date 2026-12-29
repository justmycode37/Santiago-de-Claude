package app.omniroute.santiago.map

import java.io.IOException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Timeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MapStyleNetworkTest {
    /** Simulate OkHttp callbacks and cache policy without a server or a real map. */
    private class FakeCall(
        private val input: Request,
        private val answer: (FakeCall, Callback) -> Unit,
    ) : Call {
        var cancelled = false
        var started = false

        override fun request() = input

        override fun cancel() {
            cancelled = true
        }

        override fun isCanceled() = cancelled

        override fun isExecuted() = started

        override fun timeout() = Timeout.NONE

        override fun clone(): Call = FakeCall(input, answer)

        override fun execute(): Response = error("Style downloads must be cancellable")

        override fun enqueue(responseCallback: Callback) {
            started = true
            answer(this, responseCallback)
        }

        fun response(code: Int, body: String) =
            Response.Builder()
                .request(input)
                .protocol(Protocol.HTTP_1_1)
                .message("Test")
                .code(code)
                .body(body.toResponseBody())
                .build()
    }

    @Test
    fun anOfflineMapTriesTheStaleCopyAndForcedRetriesBypassBadCacheEntries() = runBlocking {
        val requests = mutableListOf<Request>()
        val factory = Call.Factory { request ->
            requests.add(request)
            FakeCall(request) { call, callback ->
                if (request.cacheControl.onlyIfCached) callback.onResponse(call, call.response(200, "cached"))
                else callback.onFailure(call, IOException("offline"))
            }
        }
        assertEquals("cached", MapStyles.fetch(factory, BaseMap.DAY, false))
        assertEquals(2, requests.size)
        assertFalse(requests.first().cacheControl.noCache)
        assertTrue(requests.last().cacheControl.onlyIfCached)
        requests.clear()
        assertEquals("cached", MapStyles.fetch(factory, BaseMap.NIGHT, true))
        assertTrue(requests.first().cacheControl.noCache)
        assertEquals(BaseMap.DAY.url, requests.first().url.toString())
    }

    @Test
    fun largeResponsesAndHttpErrorsAreRejectedBeforeParsing() {
        for (code in listOf(200, 503)) {
            val factory = Call.Factory { request ->
                FakeCall(request) { call, callback ->
                    val body = if (code == 200) "x".repeat(2 * 1024 * 1024) else "maintenance"
                    callback.onResponse(call, call.response(code, body))
                }
            }
            assertThrows(IOException::class.java) {
                runBlocking { MapStyles.fetch(factory, BaseMap.DAY, false) }
            }
        }
    }

    @Test
    fun leavingTheMapCancelsOutstandingWorkWithoutASecondRequest() = runBlocking {
        val calls = mutableListOf<FakeCall>()
        val factory = Call.Factory { request -> FakeCall(request) { _, _ -> }.also { calls.add(it) } }
        val pending = launch(start = CoroutineStart.UNDISPATCHED) { MapStyles.fetch(factory, BaseMap.AERIAL, false) }
        assertTrue(calls.single().started)
        pending.cancelAndJoin()
        assertTrue(calls.single().cancelled)
    }

    @Test
    fun aSuccessfulRetryClearsErrorsAfterTheFirstMapWasReady() {
        val recovery = StyleRecovery()
        assertTrue(recovery.loaded())
        assertFalse(recovery.loaded())
        val backoff = List(7) { recovery.failed() }
        assertEquals(listOf(2000L, 4000L, 8000L, 16000L, 32000L, 32000L, 32000L), backoff)
        assertTrue(recovery.retrying)
        assertTrue(recovery.loaded())
        assertFalse(recovery.retrying)
        assertFalse(recovery.loaded())
        assertEquals(2000L, recovery.failed())
    }
}
