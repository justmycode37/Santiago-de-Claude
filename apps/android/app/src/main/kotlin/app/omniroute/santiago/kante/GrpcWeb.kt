package app.omniroute.santiago.kante

import com.google.protobuf.InvalidProtocolBufferException
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URLDecoder
import okhttp3.Headers
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink

/** The code of a [KanteException] where the engine in the app is not ready yet (gRPC: aborted, try again). */
internal const val NOT_READY = 10

/**
 * The same, of the app's own: only the footpaths for few stairs and none are missing; they are on their way, or not.
 */
internal const val PATHS_NOT_READY = 1010
internal const val NO_PATHS = 1014

/** gRPC status code. A refused request (e.g. no route) does not mean the engine is down. */
class KanteException
internal constructor(
    val code: Int,
    message: String,
    cause: Throwable? = null,
    streaming: Boolean = false,
    internal val closedReason: LocalEngine.ClosedReason = LocalEngine.ClosedReason.None,
) : IOException(message, cause) {
    // If the engine runs out of stream slots, polling Vehicles is still available.
    val refused: Boolean = code == 3 || code == 5 || code == 9 || code == 11 || (streaming && code == 8)

    /** What the engine in the app needs is still on its way: worth asking again soon. */
    internal val notReady: Boolean
        get() = code == NOT_READY || code == PATHS_NOT_READY

    internal companion object {
        fun from(e: IOException): KanteException =
            when (e) {
                is KanteException -> e
                is InvalidProtocolBufferException -> KanteException(15, "Invalid journey data.", e)
                is EOFException -> KanteException(15, "The journey data was cut off.", e)
                is InterruptedIOException -> KanteException(4, "The journey request timed out.", e)
                else -> KanteException(14, "Unable to connect to the journey planner.", e)
            }
    }
}

internal const val GRPC_WEB = "application/grpc-web+proto"
private const val MAX_MESSAGE = 16 * 1024 * 1024
private const val MAX_TRAILERS = 16 * 1024

/** One uncompressed protobuf message. OkHttp handles any HTTP compression separately. */
internal class GrpcBody(private val message: MessageLite) : RequestBody() {
    override fun contentType() = GRPC_WEB.toMediaType()

    override fun contentLength() = 5L + message.serializedSize

    override fun writeTo(sink: BufferedSink) {
        sink.writeByte(0).writeInt(message.serializedSize)
        message.writeTo(sink.outputStream())
    }
}

private fun malformed(reason: String): Nothing = throw KanteException(15, "Invalid Kante response: $reason.")

private fun status(headers: Headers, streaming: Boolean) {
    val raw = headers.values("grpc-status").singleOrNull() ?: malformed("missing or duplicate status")
    val code = raw.toIntOrNull()?.takeIf { it in 0..16 && it.toString() == raw } ?: malformed("invalid status")
    if (code == 0) return
    val encoded = headers["grpc-message"].orEmpty()
    // grpc-message uses percent escaping. A literal + is a plus, unlike a form parameter.
    val message =
        try {
            URLDecoder.decode(encoded.replace("+", "%2B"), "UTF-8")
        } catch (_: IllegalArgumentException) {
            encoded
        }
    throw KanteException(code, message.ifBlank { "Journey request failed (gRPC $code)." }, streaming = streaming)
}

private fun trailers(block: String): Headers {
    val headers = Headers.Builder()
    for (line in block.removeSuffix("\r\n").split("\r\n")) {
        val colon = line.indexOf(':')
        if (colon < 1) malformed("invalid trailer")
        try {
            headers.add(line.substring(0, colon), line.substring(colon + 1))
        } catch (_: IllegalArgumentException) {
            malformed("invalid trailer")
        }
    }
    return headers.build()
}

private fun httpError(code: Int) =
    KanteException(
        when (code) {
            400 -> 13
            401 -> 16
            403 -> 7
            404 -> 12
            429,
            502,
            503,
            504 -> 14
            else -> 2
        },
        "The journey planner returned HTTP $code.",
    )

/**
 * Called on OkHttp's worker. A status is mandatory, either on a trailers-only HTTP response or in the last frame. Don't
 * deliver a unary result until its trailers have been verified. Return false from [receive] to stop reading when a
 * downstream collector has gone away.
 */
internal fun <T : MessageLite> Response.readGrpc(
    parser: Parser<T>,
    streaming: Boolean,
    receive: (T) -> Boolean,
) {
    val headerStatus = header("grpc-status") != null
    if (headerStatus) status(headers, streaming)
    if (code != 200) throw httpError(code)
    val type = header("Content-Type")?.substringBefore(';')?.trim()?.lowercase()
    if (type != GRPC_WEB && type != "application/grpc-web") malformed("expected binary gRPC-Web")
    val source = body?.source() ?: malformed("empty body")
    if (headerStatus) {
        if (!source.exhausted()) malformed("body after final status")
        if (!streaming) malformed("missing result")
        return
    }

    var result: T? = null
    while (!source.exhausted()) {
        val flag = source.readByte().toInt() and 0xff
        val size = source.readInt()
        when (flag) {
            0 -> {
                if (size !in 0..MAX_MESSAGE) malformed("oversized message")
                if (result != null) malformed("multiple unary results")
                val item = parser.parseFrom(source.readByteArray(size.toLong()))
                if (streaming) {
                    if (!receive(item)) return
                } else {
                    result = item
                }
            }
            0x80 -> {
                if (size !in 0..MAX_TRAILERS) malformed("oversized trailers")
                status(trailers(source.readUtf8(size.toLong())), streaming)
                if (!source.exhausted()) malformed("data after trailers")
                if (!streaming) receive(result ?: malformed("missing result"))
                return
            }
            else -> malformed("unsupported frame")
        }
    }
    malformed("missing trailers")
}
