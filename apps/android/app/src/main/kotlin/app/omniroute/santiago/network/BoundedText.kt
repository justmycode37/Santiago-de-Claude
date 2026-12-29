package app.omniroute.santiago.network

import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** Read a small UTF-8 response on OkHttp's network thread, limiting the decompressed size too. */
internal suspend fun OkHttpClient.boundedText(request: Request, maxBytes: Long): String {
    require(maxBytes in 1..16_777_216L)
    return suspendCancellableCoroutine { cont ->
        val call = newCall(request)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val text =
                        try {
                            response.use { res ->
                                if (!res.isSuccessful) throw IOException("HTTP ${res.code}")
                                val body = res.body ?: throw IOException("Empty response")
                                val source = body.source()
                                if (body.contentLength() > maxBytes || source.request(maxBytes + 1)) {
                                    throw IOException("Response exceeds limit ($maxBytes bytes)")
                                }
                                source.readUtf8()
                            }
                        } catch (e: Exception) {
                            if (cont.isActive) cont.resumeWithException(e)
                            return
                        }
                    if (cont.isActive) cont.resume(text)
                }
            },
        )
    }
}
