package app.omniroute.santiago

import app.omniroute.santiago.api.GRPC_WEB_CONTENT_TYPE
import app.omniroute.santiago.api.GrpcWeb
import app.omniroute.santiago.api.GrpcWebRequestBody
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.MAX_GRPC_MESSAGE_BYTES
import app.omniroute.santiago.api.readGrpcWebUnary
import com.google.protobuf.InvalidProtocolBufferException
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import kante.v1.Meta
import kante.v1.SearchRequest
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class GrpcWebTest {
    @Test
    fun requestBodyUsesFiveByteLengthPrefixedFrame() {
        val msg = SearchRequest.newBuilder().setQ("Bern").setLimit(10).build()
        val body = GrpcWebRequestBody(msg)
        val buffer = Buffer()
        body.writeTo(buffer)

        assertEquals(GRPC_WEB_CONTENT_TYPE, body.contentType().toString())
        assertEquals(5L + msg.serializedSize, body.contentLength())
        assertEquals(0, buffer.readByte().toInt())
        assertEquals(msg.serializedSize, buffer.readInt())
        assertArrayEquals(msg.toByteArray(), buffer.readByteArray())
    }

    @Test
    fun decodesValidUnaryResponseWithTrailers() {
        val expected = Meta.newBuilder().setFeedVersion("2026-12-29").setValidFrom("2026-12-14").build()
        val framed = TestFixtures.frameUnaryResponse(expected)
        val response = buildResponse(body = framed)

        val decoded = response.readGrpcWebUnary(Meta.parser())
        assertEquals("2026-12-29", decoded.feedVersion)
        assertEquals("2026-12-14", decoded.validFrom)
    }

    @Test
    fun decodesFallbackGrpcWebContentTypeWithCharset() {
        val expected = Meta.newBuilder().setFeedVersion("v2").build()
        val response =
            buildResponse(
                body = TestFixtures.frameUnaryResponse(expected),
                contentType = "application/grpc-web; charset=utf-8",
            )
        assertEquals("v2", response.readGrpcWebUnary(Meta.parser()).feedVersion)
    }

    @Test
    fun rejectsNonZeroTrailerStatusAndPercentDecodesMessage() {
        val framed =
            TestFixtures.frameUnaryResponse(
                message = null,
                grpcStatus = KanteException.STATUS_NOT_FOUND,
                grpcMessage = "No%20route%20for%20A+B",
            )
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = framed).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_NOT_FOUND, err.code)
        assertEquals("No route for A+B", err.message)
        assertTrue(err.refused)
    }

    @Test
    fun rejectsTrailersOnlyErrorInHttpHeaders() {
        val response =
            buildResponse(
                body = ByteArray(0),
                headers = mapOf("grpc-status" to "3", "grpc-message" to "Bad%20coordinate"),
            )
        val err =
            assertThrows(KanteException::class.java) {
                response.readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_INVALID_ARGUMENT, err.code)
        assertEquals("Bad coordinate", err.message)
        assertTrue(err.refused)
    }

    @Test
    fun rejectsTrailersOnlyOkWithoutMessageForUnaryCall() {
        val response =
            buildResponse(
                body = ByteArray(0),
                headers = mapOf("grpc-status" to "0"),
            )
        val err =
            assertThrows(KanteException::class.java) {
                response.readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun mapsHttpErrorsToCanonicalGrpcStatusCodes() {
        val cases =
            listOf(
                400 to KanteException.STATUS_INTERNAL,
                401 to KanteException.STATUS_UNAUTHENTICATED,
                403 to KanteException.STATUS_PERMISSION_DENIED,
                404 to KanteException.STATUS_UNIMPLEMENTED,
                429 to KanteException.STATUS_UNAVAILABLE,
                502 to KanteException.STATUS_UNAVAILABLE,
                503 to KanteException.STATUS_UNAVAILABLE,
                504 to KanteException.STATUS_UNAVAILABLE,
                500 to KanteException.STATUS_UNKNOWN,
            )
        for ((httpCode, expectedGrpc) in cases) {
            val err =
                assertThrows(KanteException::class.java) {
                    buildResponse(code = httpCode, body = ByteArray(0)).readGrpcWebUnary(Meta.parser())
                }
            assertEquals("HTTP $httpCode", expectedGrpc, err.code)
            assertFalse(err.refused)
        }
    }

    @Test
    fun rejectsNonGrpcWebContentType() {
        val response =
            buildResponse(
                body = TestFixtures.frameUnaryResponse(Meta.getDefaultInstance()),
                contentType = "application/json",
            )
        val err =
            assertThrows(KanteException::class.java) {
                response.readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun rejectsMissingTrailers() {
        val msg = Meta.newBuilder().setFeedVersion("x").build().toByteArray()
        val raw =
            ByteArrayOutputStream()
                .apply {
                    DataOutputStream(this).apply {
                        writeByte(0x00)
                        writeInt(msg.size)
                        write(msg)
                    }
                }
                .toByteArray()
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = raw).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun rejectsMultipleUnaryDataFrames() {
        val msg = Meta.newBuilder().setFeedVersion("x").build().toByteArray()
        val raw =
            ByteArrayOutputStream()
                .apply {
                    DataOutputStream(this).apply {
                        writeByte(0x00)
                        writeInt(msg.size)
                        write(msg)
                        writeByte(0x00)
                        writeInt(msg.size)
                        write(msg)
                        val trailers = "grpc-status:0\r\n".toByteArray()
                        writeByte(0x80)
                        writeInt(trailers.size)
                        write(trailers)
                    }
                }
                .toByteArray()
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = raw).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun rejectsOversizedMessageAbove16MbCap() {
        val raw =
            ByteArrayOutputStream()
                .apply {
                    DataOutputStream(this).apply {
                        writeByte(0x00)
                        writeInt(MAX_GRPC_MESSAGE_BYTES + 1)
                    }
                }
                .toByteArray()
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = raw).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun rejectsUnsupportedFrameFlag() {
        val raw =
            ByteArrayOutputStream()
                .apply {
                    DataOutputStream(this).apply {
                        writeByte(0x01) // compressed frame flag unsupported
                        writeInt(0)
                    }
                }
                .toByteArray()
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = raw).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun rejectsTrailingBytesAfterTrailersFrame() {
        val framed = TestFixtures.frameUnaryResponse(Meta.getDefaultInstance()) + byteArrayOf(1, 2, 3)
        val err =
            assertThrows(KanteException::class.java) {
                buildResponse(body = framed).readGrpcWebUnary(Meta.parser())
            }
        assertEquals(KanteException.STATUS_DATA_LOSS, err.code)
    }

    @Test
    fun enforcesHttpsAndRejectsCredentialsOrQueriesInBaseUrl() {
        assertEquals(
            "https://engine.example.ch:10000/",
            GrpcWeb.validateBaseUrl("https://engine.example.ch:10000/").toString(),
        )
        assertThrows(IllegalArgumentException::class.java) {
            GrpcWeb.validateBaseUrl("http://engine.example.ch:10000", requireHttps = true)
        }
        assertThrows(IllegalArgumentException::class.java) {
            GrpcWeb.validateBaseUrl("https://user:pass@engine.example.ch")
        }
        assertThrows(IllegalArgumentException::class.java) {
            GrpcWeb.validateBaseUrl("https://engine.example.ch?debug=1")
        }
    }

    @Test
    fun translatesIoExceptionsToKanteException() {
        assertEquals(KanteException.STATUS_DATA_LOSS, KanteException.from(InvalidProtocolBufferException("bad")).code)
        assertEquals(KanteException.STATUS_DATA_LOSS, KanteException.from(EOFException("eof")).code)
        assertEquals(
            KanteException.STATUS_DEADLINE_EXCEEDED,
            KanteException.from(InterruptedIOException("timeout")).code,
        )
        assertEquals(KanteException.STATUS_UNAVAILABLE, KanteException.from(IOException("offline")).code)
    }

    private fun buildResponse(
        body: ByteArray,
        code: Int = 200,
        contentType: String = GRPC_WEB_CONTENT_TYPE,
        headers: Map<String, String> = emptyMap(),
    ): Response {
        val req = Request.Builder().url("https://engine.example.test/kante.v1.Engine/GetMeta").build()
        val builder =
            Response.Builder()
                .request(req)
                .protocol(Protocol.HTTP_2)
                .code(code)
                .message("OK")
                .header("Content-Type", contentType)
                .body(body.toResponseBody(contentType.toMediaType()))
        for ((k, v) in headers) {
            builder.header(k, v)
        }
        return builder.build()
    }
}
