package app.omniroute.santiago.sports

import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/**
 * Reads LiftRadar's JSON (https://liftradar.eu, CC BY 4.0, from infosnow): only that host, GET, a few kilobytes at a
 * time, nothing about the person. Switched on by the person (Lift status), never in the background.
 */
internal class LiftRadarFetcher(client: OkHttpClient = SharedHttp.client) : JsonFetcher {
    private val http = client.newBuilder().callTimeout(8, TimeUnit.SECONDS).build()

    override suspend fun get(url: String): Any? {
        if (!url.startsWith(LiftRadar.RADAR + "/")) return null
        val response =
            try {
                http.newCall(Request.Builder().url(url).header("Accept", "application/json").build()).await()
            } catch (e: IOException) {
                return null
            }
        return response.use { r ->
            if (!r.isSuccessful) null
            else
                r.body?.source()?.let { s ->
                    s.request(MAX_BYTES + 1)
                    if (s.buffer.size > MAX_BYTES) null else MiniJson.parse(s.buffer.readUtf8())
                }
        }
    }

    private suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { cancel() }
        enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (!cont.isCancelled) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    cont.resume(response)
                }
            },
        )
    }

    private companion object {
        const val MAX_BYTES = 2_000_000L
    }
}
