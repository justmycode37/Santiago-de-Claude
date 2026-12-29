package app.omniroute.santiago.api

import com.google.protobuf.InvalidProtocolBufferException
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink

/**
 * Error raised by the Kante gRPC-Web client.
 *
 * [code] holds the canonical gRPC status code (0..16). [refused] is true when the server cleanly declined a request
 * (such as invalid arguments or no route found) rather than being unreachable.
 */
class KanteException(
    val code: Int,
    message: String,
    cause: Throwable? = null,
) : IOException(message, cause) {
    val refused: Boolean = code == 3 || code == 5 || code == 9 || code == 11

    companion object {
        const val STATUS_OK = 0
        const val STATUS_CANCELLED = 1
        const val STATUS_UNKNOWN = 2
        const val STATUS_INVALID_ARGUMENT = 3
        const val STATUS_DEADLINE_EXCEEDED = 4
        const val STATUS_NOT_FOUND = 5
        const val STATUS_PERMISSION_DENIED = 7
        const val STATUS_FAILED_PRECONDITION = 9
        const val STATUS_OUT_OF_RANGE = 11
        const val STATUS_UNIMPLEMENTED = 12
        const val STATUS_INTERNAL = 13
        const val STATUS_UNAVAILABLE = 14
        const val STATUS_DATA_LOSS = 15
        const val STATUS_UNAUTHENTICATED = 16

        fun from(error: IOException): KanteException =
            when (error) {
                is KanteException -> error
                is InvalidProtocolBufferException -> KanteException(STATUS_DATA_LOSS, "Invalid journey data.", error)
                is EOFException -> KanteException(STATUS_DATA_LOSS, "The response was cut off.", error)
                is InterruptedIOException -> KanteException(STATUS_DEADLINE_EXCEEDED, "The request timed out.", error)
                else -> KanteException(STATUS_UNAVAILABLE, "Unable to connect to the journey planner.", error)
            }
    }
}

internal const val GRPC_WEB_CONTENT_TYPE = "application/grpc-web+proto"
internal const val GRPC_WEB_FALLBACK_TYPE = "application/grpc-web"
internal const val MAX_GRPC_MESSAGE_BYTES = 16 * 1024 * 1024
internal const val MAX_GRPC_TRAILERS_BYTES = 16 * 1024

internal const val FRAME_DATA = 0x00
internal const val FRAME_TRAILERS = 0x80

/** Single uncompressed binary gRPC-Web frame wrapping a protobuf message. */
internal class GrpcWebRequestBody(
    private val message: MessageLite,
) : RequestBody() {
    override fun contentType(): MediaType = GRPC_WEB_CONTENT_TYPE.toMediaType()

    override fun contentLength(): Long = 5L + message.serializedSize

    override fun writeTo(sink: BufferedSink) {
        sink.writeByte(FRAME_DATA)
        sink.writeInt(message.serializedSize)
        message.writeTo(sink.outputStream())
    }
}

internal object GrpcWeb {
    fun validateBaseUrl(rawUrl: String, requireHttps: Boolean = true): HttpUrl {
        val trimmed = rawUrl.trim().trimEnd('/')
        val parsed = trimmed.toHttpUrlOrNull() ?: throw IllegalArgumentException("Invalid Kante server URL: $rawUrl")
        if (requireHttps && !parsed.isHttps) {
            throw IllegalArgumentException("Kante server URL must use HTTPS: $rawUrl")
        }
        if (parsed.username.isNotEmpty() || parsed.password.isNotEmpty()) {
            throw IllegalArgumentException("Kante server URL must not include credentials.")
        }
        if (parsed.query != null || parsed.fragment != null) {
            throw IllegalArgumentException("Kante server URL must not include a query or fragment.")
        }
        return parsed
    }

    fun parseTrailers(block: String): Headers {
        val builder = Headers.Builder()
        if (block.isEmpty()) return builder.build()
        val lines = block.removeSuffix("\r\n").split("\r\n")
        for (line in lines) {
            val colon = line.indexOf(':')
            if (colon < 1) {
                malformed("invalid trailer header")
            }
            val name = line.substring(0, colon).trim()
            val value = line.substring(colon + 1).trim()
            try {
                builder.add(name, value)
            } catch (_: IllegalArgumentException) {
                malformed("invalid trailer header")
            }
        }
        return builder.build()
    }

    fun verifyStatus(headers: Headers) {
        val raw = headers.values("grpc-status").singleOrNull() ?: malformed("missing or duplicate grpc-status")
        val code = raw.toIntOrNull()?.takeIf { it in 0..16 && it.toString() == raw } ?: malformed("invalid grpc-status")
        if (code == KanteException.STATUS_OK) return
        val encoded = headers["grpc-message"].orEmpty()
        val message = decodeGrpcMessage(encoded)
        throw KanteException(code, message.ifBlank { "Request failed (gRPC $code)." })
    }

    fun decodeGrpcMessage(encoded: String): String {
        if (encoded.isEmpty()) return ""
        return try {
            URLDecoder.decode(encoded.replace("+", "%2B"), StandardCharsets.UTF_8.name())
        } catch (_: IllegalArgumentException) {
            encoded
        }
    }

    fun httpStatusToException(httpCode: Int): KanteException {
        val grpcCode =
            when (httpCode) {
                400 -> KanteException.STATUS_INTERNAL
                401 -> KanteException.STATUS_UNAUTHENTICATED
                403 -> KanteException.STATUS_PERMISSION_DENIED
                404 -> KanteException.STATUS_UNIMPLEMENTED
                429,
                502,
                503,
                504 -> KanteException.STATUS_UNAVAILABLE
                else -> KanteException.STATUS_UNKNOWN
            }
        return KanteException(grpcCode, "The journey planner returned HTTP $httpCode.")
    }

    private fun malformed(reason: String): Nothing =
        throw KanteException(KanteException.STATUS_DATA_LOSS, "Invalid Kante response: $reason.")
}

/**
 * Decodes a single unary gRPC-Web binary response.
 *
 * Enforces HTTP 200, binary gRPC-Web content type, 16 MB message cap, and mandatory trailing status verification before
 * returning the parsed message.
 */
internal fun <T : MessageLite> Response.readGrpcWebUnary(parser: Parser<T>): T {
    val hasHeaderStatus = header("grpc-status") != null
    if (hasHeaderStatus) {
        GrpcWeb.verifyStatus(headers)
    }
    if (code != 200) {
        throw GrpcWeb.httpStatusToException(code)
    }
    val contentType = header("Content-Type")?.substringBefore(';')?.trim()?.lowercase()
    if (contentType != GRPC_WEB_CONTENT_TYPE && contentType != GRPC_WEB_FALLBACK_TYPE) {
        throw KanteException(
            KanteException.STATUS_DATA_LOSS,
            "Invalid Kante response: expected binary gRPC-Web.",
        )
    }
    val source =
        body?.source()
            ?: throw KanteException(
                KanteException.STATUS_DATA_LOSS,
                "Invalid Kante response: empty body.",
            )
    if (hasHeaderStatus) {
        if (!source.exhausted()) {
            throw KanteException(
                KanteException.STATUS_DATA_LOSS,
                "Invalid Kante response: body after final status.",
            )
        }
        throw KanteException(
            KanteException.STATUS_DATA_LOSS,
            "Invalid Kante response: missing unary result.",
        )
    }

    var result: T? = null
    while (!source.exhausted()) {
        val flag = source.readByte().toInt() and 0xff
        val length = source.readInt()
        when (flag) {
            FRAME_DATA -> {
                if (length !in 0..MAX_GRPC_MESSAGE_BYTES) {
                    throw KanteException(
                        KanteException.STATUS_DATA_LOSS,
                        "Invalid Kante response: oversized message.",
                    )
                }
                if (result != null) {
                    throw KanteException(
                        KanteException.STATUS_DATA_LOSS,
                        "Invalid Kante response: multiple unary results.",
                    )
                }
                val bytes = source.readByteArray(length.toLong())
                result = parser.parseFrom(bytes)
            }
            FRAME_TRAILERS -> {
                if (length !in 0..MAX_GRPC_TRAILERS_BYTES) {
                    throw KanteException(
                        KanteException.STATUS_DATA_LOSS,
                        "Invalid Kante response: oversized trailers.",
                    )
                }
                val trailerBlock = source.readUtf8(length.toLong())
                GrpcWeb.verifyStatus(GrpcWeb.parseTrailers(trailerBlock))
                if (!source.exhausted()) {
                    throw KanteException(
                        KanteException.STATUS_DATA_LOSS,
                        "Invalid Kante response: data after trailers.",
                    )
                }
                return result
                    ?: throw KanteException(
                        KanteException.STATUS_DATA_LOSS,
                        "Invalid Kante response: missing unary result.",
                    )
            }
            else -> {
                throw KanteException(
                    KanteException.STATUS_DATA_LOSS,
                    "Invalid Kante response: unsupported frame flag $flag.",
                )
            }
        }
    }
    throw KanteException(
        KanteException.STATUS_DATA_LOSS,
        "Invalid Kante response: missing trailers.",
    )
}
