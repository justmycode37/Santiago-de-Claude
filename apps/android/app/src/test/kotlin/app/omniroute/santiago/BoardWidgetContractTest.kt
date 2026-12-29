package app.omniroute.santiago

import android.app.AlarmManager
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Bundle
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import java.io.ByteArrayOutputStream
import java.io.IOException
import kante.v1.Departure
import kante.v1.DeparturesResponse
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/**
 * Baseline contracts for [BoardWidget]: stop validation, protobuf decoding, scheduling, sizing, restore and legacy
 * phases.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BoardWidgetContractTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val mgr: AppWidgetManager
        get() = AppWidgetManager.getInstance(app)

    private val alarms
        get() = shadowOf(app.getSystemService(AlarmManager::class.java)!!)

    private val bernStop =
        """{"engine":"https://engine.example","station":"Parent8507000","id":"8507000","name":"Bern"}"""
    private val zurichStop =
        """{"engine":"https://engine.example","station":"Parent8503000","id":"8503000","name":"Zürich HB"}"""
    private val baselStop =
        """{"engine":"https://engine.example","station":"Parent8500010","id":"8500010","name":"Basel SBB"}"""

    @Before
    fun setUp() {
        RuntimeEnvironment.setFontScale(1.0f)
        app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        BoardWidget.prefs(app).edit().clear().commit()
        ShadowAlarmManager.setAutoSchedule(false)
    }

    @After
    fun tearDown() {
        ShadowAlarmManager.setAutoSchedule(true)
        RuntimeEnvironment.setFontScale(1.0f)
    }

    private fun bindWidget(id: Int) {
        shadowOf(mgr).bindAppWidgetId(id, ComponentName(app, BoardWidget::class.java))
    }

    @Test
    fun checkedStopAcceptsValidStopsAndRejectsMalformedInput() {
        val https = BoardWidget.checkedStop(bernStop)
        assertNotNull(https)
        assertEquals("8507000", https!!.getString("id"))
        assertEquals("Parent8507000", https.getString("station"))
        assertEquals("https://engine.example", https.getString("engine"))

        val http =
            BoardWidget.checkedStop(
                """{"engine":"http://localhost:8080","station":"8503000","id":"8503000","name":"Zürich"}""",
            )
        assertNotNull(http)

        val invalid =
            listOf(
                null,
                "",
                "{not-json",
                "[]",
                """{"engine":"https://engine.example","station":"","id":"8507000"}""",
                """{"engine":"https://engine.example","station":"Parent8507000","id":"850700"}""",
                """{"engine":"https://engine.example","station":"Parent8507000","id":"85070001"}""",
                """{"engine":"https://engine.example","station":"Parent8507000","id":"850700a"}""",
                """{"engine":"https://engine.example","station":"Parent8507000"}""",
                """{"engine":"ftp://engine.example","station":"Parent8507000","id":"8507000"}""",
                """{"engine":"javascript:alert(1)","station":"Parent8507000","id":"8507000"}""",
                """{"engine":"https://bad host/api","station":"Parent8507000","id":"8507000"}""",
                """{"engine":"","station":"Parent8507000","id":"8507000"}""",
            )
        for (raw in invalid) {
            assertNull("Expected null for: $raw", BoardWidget.checkedStop(raw))
        }
    }

    @Test
    fun parseResponseAndDepParseDecodeProtobufFieldsAndResolvePlatforms() {
        val response =
            DeparturesResponse.newBuilder()
                .setRealtime(true)
                .addQuays(
                    Quay.newBuilder()
                        .setId("q12")
                        .setSloid("ch:1:sloid:7000:0:12")
                        .setStationName("Bern")
                        .setLabel("12 A-C")
                        .setLevel(1.5f),
                )
                .addQuays(Quay.newBuilder().setId("qB").setLabel("Kante B"))
                .addDepartures(
                    // Late rail departure with genuine platform change and extra skipped fields (seq, tripId, bearing)
                    Departure.newBuilder()
                        .setLine(
                            Line.newBuilder().setName("S7").setCategory("S").setMode(Mode.MODE_RAIL).setOperator("SBB"),
                        )
                        .setHeadsign("Thun")
                        .setNumber("12345")
                        .setTripId("trip-1")
                        .setSeq(4)
                        .setDep(1_700_000_600)
                        .setAimedDep(1_700_000_300)
                        .setLive(true)
                        .setCancelled(false)
                        .setQuayId("q12")
                        .setPlannedLabel("11")
                        .setTowards("Worb Dorf")
                        .setBearing(135.0f),
                )
                .addDepartures(
                    // Sector-only change (Gleis 12 D-F vs 12 A-C) clears planned; empty headsign falls back to towards;
                    // empty rail name falls back to train number with leading zeros stripped.
                    Departure.newBuilder()
                        .setLine(Line.newBuilder().setName("").setCategory("IR").setMode(Mode.MODE_RAIL))
                        .setHeadsign("")
                        .setNumber("000015")
                        .setDep(1_700_001_200)
                        .setAimedDep(1_700_001_200)
                        .setLive(false)
                        .setCancelled(true)
                        .setQuayId("q12")
                        .setPlannedLabel("Gleis 12 D-F")
                        .setTowards("Luzern"),
                )
                .addDepartures(
                    // Bus departure with missing quay fallback and no train-number fallback for road mode
                    Departure.newBuilder()
                        .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
                        .setHeadsign("Köniz")
                        .setNumber("999")
                        .setDep(1_700_001_800)
                        .setAimedDep(1_700_001_500)
                        .setLive(false)
                        .setQuayId("qB")
                        .setPlannedLabel("Kante A"),
                )
                .build()

        val deps = BoardWidget.parseResponse(response.toByteArray())
        assertEquals(3, deps.size)

        val first = deps[0]
        assertEquals("S7", first.line)
        assertEquals("Thun", first.to)
        assertEquals(1_700_000_600L, first.dep)
        assertEquals(1_700_000_300L, first.aimed)
        assertTrue(first.live)
        assertFalse(first.cancelled)
        assertEquals(5, first.late())
        assertEquals("12 A-C", first.plat)
        assertEquals("11", first.planned)

        val second = deps[1]
        assertEquals("IR 15", second.line)
        assertEquals("Luzern", second.to)
        assertTrue(second.cancelled)
        assertEquals(0, second.late())
        assertEquals("12 A-C", second.plat)
        assertEquals("", second.planned)

        val third = deps[2]
        assertEquals("10", third.line)
        assertEquals("Köniz", third.to)
        assertEquals(0, third.late()) // not live
        assertEquals("Kante B", third.plat)
        assertEquals("Kante A", third.planned)

        // Direct Dep.parse with unknown quay leaves plat empty
        val unknownQuayBytes =
            Departure.newBuilder()
                .setLine(Line.newBuilder().setName("").setCategory("B").setMode(Mode.MODE_BUS))
                .setNumber("777")
                .setHeadsign("Ostermundigen")
                .setDep(1_700_002_000)
                .setQuayId("missing")
                .build()
                .toByteArray()
        val parsedDirect = BoardWidget.Dep.parse(BoardWidget.Pb(unknownQuayBytes, 0, unknownQuayBytes.size), emptyMap())
        assertEquals("B", parsedDirect.line)
        assertEquals("", parsedDirect.plat)
        assertEquals("Ostermundigen", parsedDirect.to)
    }

    @Test
    fun parseResponseSkipsUnknownWireTypesAndRejectsTruncatedOrInvalidFrames() {
        val departureBytes =
            Departure.newBuilder()
                .setLine(Line.newBuilder().setName("S1").setCategory("S").setMode(Mode.MODE_RAIL))
                .setHeadsign("Thun")
                .setDep(1_700_002_400)
                .build()
                .toByteArray()
        val out = ByteArrayOutputStream()
        // Unknown field 10, wire type 0 (varint) = 300
        BoardWidget.varint(out, (10L shl 3) or 0L)
        BoardWidget.varint(out, 300L)
        // Unknown field 11, wire type 1 (64-bit) = 8 bytes
        BoardWidget.varint(out, (11L shl 3) or 1L)
        repeat(8) { out.write(it) }
        // Unknown field 12, wire type 2 (length-delimited) = 3 bytes
        BoardWidget.varint(out, (12L shl 3) or 2L)
        BoardWidget.varint(out, 3L)
        out.write(byteArrayOf(1, 2, 3))
        // Unknown field 13, wire type 5 (32-bit) = 4 bytes
        BoardWidget.varint(out, (13L shl 3) or 5L)
        repeat(4) { out.write(it) }
        // Field 3 (departures), wire type 2 (length-delimited)
        BoardWidget.varint(out, (3L shl 3) or 2L)
        BoardWidget.varint(out, departureBytes.size.toLong())
        out.write(departureBytes)

        val decoded = BoardWidget.parseResponse(out.toByteArray())
        assertEquals(1, decoded.size)
        assertEquals("S1", decoded[0].line)
        assertEquals("Thun", decoded[0].to)
        assertEquals(1_700_002_400L, decoded[0].dep)

        val malformed =
            listOf(
                // Truncated departure submessage (field 3, wire type 2)
                byteArrayOf(((3 shl 3) or 2).toByte(), 10, 1, 2),
                // Truncated quay submessage (field 2, wire type 2)
                byteArrayOf(((2 shl 3) or 2).toByte(), 10, 1, 2),
                // Truncated skipped length-delimited field (field 12, wire type 2)
                byteArrayOf(((12 shl 3) or 2).toByte(), 10, 1, 2),
                // Truncated nested line submessage inside a departure (field 3 -> field 1)
                byteArrayOf(((3 shl 3) or 2).toByte(), 4, ((1 shl 3) or 2).toByte(), 10, 1, 2),
                // Truncated nested label string inside a quay (field 2 -> field 5)
                byteArrayOf(((2 shl 3) or 2).toByte(), 4, ((5 shl 3) or 2).toByte(), 10, 65, 66),
                // Truncated fixed64 field (wire type 1)
                byteArrayOf(((11 shl 3) or 1).toByte(), 1, 2, 3),
                // Truncated fixed32 field (wire type 5)
                byteArrayOf(((13 shl 3) or 5).toByte(), 1, 2),
                // Unsupported group and reserved wire types (3, 4, 6, 7)
                byteArrayOf(((10 shl 3) or 3).toByte()),
                byteArrayOf(((10 shl 3) or 4).toByte()),
                byteArrayOf(((10 shl 3) or 6).toByte()),
                byteArrayOf(((10 shl 3) or 7).toByte()),
            )
        for (payload in malformed) {
            assertInvalidProtobuf { BoardWidget.parseResponse(payload) }
        }
    }

    @Test
    fun pbSkipsKnownWireTypesAndRejectsTruncatedOrInvalidFrames() {
        val out = ByteArrayOutputStream()
        // Field 1, wire type 0 (varint) = 300
        BoardWidget.varint(out, (1L shl 3) or 0L)
        BoardWidget.varint(out, 300L)
        // Field 2, wire type 1 (64-bit) = 8 bytes
        BoardWidget.varint(out, (2L shl 3) or 1L)
        repeat(8) { out.write(it) }
        // Field 3, wire type 2 (length-delimited) = 3 bytes
        BoardWidget.varint(out, (3L shl 3) or 2L)
        BoardWidget.varint(out, 3L)
        out.write(byteArrayOf(1, 2, 3))
        // Field 4, wire type 5 (32-bit) = 4 bytes
        BoardWidget.varint(out, (4L shl 3) or 5L)
        repeat(4) { out.write(it) }
        // Field 5, wire type 2 (string "ok")
        BoardWidget.varint(out, (5L shl 3) or 2L)
        BoardWidget.varint(out, 2L)
        out.write("ok".toByteArray(Charsets.UTF_8))

        val bytes = out.toByteArray()
        val pb = BoardWidget.Pb(bytes, 0, bytes.size)
        var found = ""
        while (pb.more()) {
            val tag = pb.tag()
            if (tag == ((5 shl 3) or 2)) found = pb.string() else pb.skip(tag)
        }
        assertEquals("ok", found)

        // Truncated length-delimited submessage throws IllegalStateException
        val truncatedSub = byteArrayOf(((1 shl 3) or 2).toByte(), 10, 1, 2)
        assertInvalidProtobuf {
            val p = BoardWidget.Pb(truncatedSub, 0, truncatedSub.size)
            p.tag()
            p.sub()
        }

        // Truncated fixed64 throws IllegalStateException
        val truncated64 = byteArrayOf(((1 shl 3) or 1).toByte(), 1, 2, 3)
        assertInvalidProtobuf {
            val p = BoardWidget.Pb(truncated64, 0, truncated64.size)
            p.skip(p.tag())
        }

        // Truncated fixed32 throws IllegalStateException
        val truncated32 = byteArrayOf(((1 shl 3) or 5).toByte(), 1, 2)
        assertInvalidProtobuf {
            val p = BoardWidget.Pb(truncated32, 0, truncated32.size)
            p.skip(p.tag())
        }

        // Group wire types (3 and 4) are rejected
        for (wireType in listOf(3, 4)) {
            val groupBytes = byteArrayOf(((1 shl 3) or wireType).toByte())
            assertInvalidProtobuf {
                val p = BoardWidget.Pb(groupBytes, 0, groupBytes.size)
                p.skip(p.tag())
            }
        }
    }

    @Test
    fun depListOfDecodesHistoricalSavedJsonFixture() {
        // Hardcoded JSON matching persisted `data.<id>` entries written by previous releases (independent of
        // Dep.toJson).
        val historicalJson =
            """
            [
              {
                "dep": 1700000600,
                "aimed": 1700000300,
                "live": true,
                "cancelled": false,
                "line": "S7",
                "to": "Thun",
                "plat": "12 A-C",
                "planned": "11"
              },
              {
                "dep": 1700001200,
                "aimed": 1700001200,
                "live": false,
                "cancelled": true,
                "line": "IC 8",
                "to": "Zürich HB",
                "plat": "4",
                "planned": ""
              },
              {
                "dep": 1700001800,
                "line": "10"
              }
            ]
            """
                .trimIndent()

        val deps = BoardWidget.Dep.listOf(historicalJson)
        assertEquals(3, deps.size)

        val delayed = deps[0]
        assertEquals(1_700_000_600L, delayed.dep)
        assertEquals(1_700_000_300L, delayed.aimed)
        assertTrue(delayed.live)
        assertFalse(delayed.cancelled)
        assertEquals("S7", delayed.line)
        assertEquals("Thun", delayed.to)
        assertEquals("12 A-C", delayed.plat)
        assertEquals("11", delayed.planned)
        assertEquals(5, delayed.late())

        val cancelled = deps[1]
        assertEquals(1_700_001_200L, cancelled.dep)
        assertEquals(1_700_001_200L, cancelled.aimed)
        assertFalse(cancelled.live)
        assertTrue(cancelled.cancelled)
        assertEquals("IC 8", cancelled.line)
        assertEquals("Zürich HB", cancelled.to)
        assertEquals("4", cancelled.plat)
        assertEquals("", cancelled.planned)
        assertEquals(0, cancelled.late())

        // Missing optional keys fall back to zero/false/empty defaults without failing decode
        val minimal = deps[2]
        assertEquals(1_700_001_800L, minimal.dep)
        assertEquals(0L, minimal.aimed)
        assertFalse(minimal.live)
        assertFalse(minimal.cancelled)
        assertEquals("10", minimal.line)
        assertEquals("", minimal.to)
        assertEquals("", minimal.plat)
        assertEquals("", minimal.planned)
        assertEquals(0, minimal.late())

        // Verify Dep.toJson also preserves the persisted JSON key names expected by saved widgets
        val encoded = JSONArray(BoardWidget.Dep.toJson(listOf(delayed))).getJSONObject(0)
        assertEquals(1_700_000_600L, encoded.getLong("dep"))
        assertEquals(1_700_000_300L, encoded.getLong("aimed"))
        assertTrue(encoded.getBoolean("live"))
        assertFalse(encoded.getBoolean("cancelled"))
        assertEquals("S7", encoded.getString("line"))
        assertEquals("Thun", encoded.getString("to"))
        assertEquals("12 A-C", encoded.getString("plat"))
        assertEquals("11", encoded.getString("planned"))
    }

    @Test
    fun depHelpersAndGrpcStatusClassifyEdgeCases() {
        assertEquals("7", BoardWidget.Dep.platformKey("7A-D"))
        assertEquals("12", BoardWidget.Dep.platformKey("Gleis 12 A-C"))
        assertEquals("3", BoardWidget.Dep.platformKey("Gl. 3"))
        assertEquals("H", BoardWidget.Dep.platformKey("Kante H"))
        assertEquals("4", BoardWidget.Dep.platformKey("Quai 4B"))
        assertEquals("2", BoardWidget.Dep.platformKey("Voie 2"))
        assertEquals("5", BoardWidget.Dep.platformKey("Binario 5"))
        assertEquals("C", BoardWidget.Dep.platformKey("Perron C"))

        assertEquals("S7", BoardWidget.Dep.lineLabel("S7", "S", "", Mode.MODE_RAIL_VALUE))
        assertEquals("SN1", BoardWidget.Dep.lineLabel("SN1", "SN", "", Mode.MODE_RAIL_VALUE))
        assertEquals("IC 8", BoardWidget.Dep.lineLabel("IC8", "IC", "", Mode.MODE_RAIL_VALUE))
        assertEquals("RE 33", BoardWidget.Dep.lineLabel("", "RE", "0033", Mode.MODE_RAIL_VALUE))
        assertEquals("IC", BoardWidget.Dep.lineLabel("?", "IC", "?", Mode.MODE_RAIL_VALUE))
        assertEquals("9", BoardWidget.Dep.lineLabel("9", "T", "999", Mode.MODE_TRAM_VALUE))
        assertEquals("B", BoardWidget.Dep.lineLabel("", "B", "999", Mode.MODE_BUS_VALUE))

        // JSON round-trip preserves all fields
        val dep =
            BoardWidget.Dep().apply {
                dep = 1_700_000_600L
                aimed = 1_700_000_300L
                live = true
                cancelled = false
                line = "S7"
                to = "Thun"
                plat = "12"
                planned = "11"
            }
        val restored = BoardWidget.Dep.listOf(BoardWidget.Dep.toJson(listOf(dep))).single()
        assertEquals(dep.dep, restored.dep)
        assertEquals(dep.aimed, restored.aimed)
        assertEquals(dep.live, restored.live)
        assertEquals(dep.cancelled, restored.cancelled)
        assertEquals(dep.line, restored.line)
        assertEquals(dep.to, restored.to)
        assertEquals(dep.plat, restored.plat)
        assertEquals(dep.planned, restored.planned)
        assertTrue(BoardWidget.Dep.listOf("not-json").isEmpty())
        assertTrue(BoardWidget.Dep.listOf(null).isEmpty())

        // gRPC status codes: 0/null succeed, 3/5/9/11 throw Refused, others throw plain IOException
        BoardWidget.status(null)
        BoardWidget.status("0")
        BoardWidget.status(" 0 ")
        for (refused in listOf("3", "5", "9", "11")) {
            try {
                BoardWidget.status(refused)
                fail("Expected Refused for grpc-status $refused")
            } catch (_: BoardWidget.Refused) {
                // expected
            }
        }
        for (transient in listOf("2", "4", "14", "16")) {
            try {
                BoardWidget.status(transient)
                fail("Expected IOException for grpc-status $transient")
            } catch (e: IOException) {
                assertFalse("Should not be Refused for grpc-status $transient", e is BoardWidget.Refused)
            }
        }
    }

    @Test
    fun scheduleNextAppliesFailureBackoffDepartureBoundsAndCancelsWhenEmpty() {
        val am = app.getSystemService(AlarmManager::class.java)!!
        // No placed widgets: cancels any existing refresh alarm
        am.set(AlarmManager.RTC, System.currentTimeMillis() + 60_000L, BoardWidget.refreshAll(app))
        assertEquals(1, alarms.scheduledAlarms.size)
        BoardWidget.scheduleNext(app)
        assertTrue(alarms.scheduledAlarms.isEmpty())

        val id = 41
        bindWidget(id)
        val prefs = BoardWidget.prefs(app)

        // Exponential failure backoff: 1 -> 3m, 2 -> 6m, 3 -> 12m, 4+ -> capped at 20m.
        // Also verifies cached old rows are ignored while fail > 0.
        val cachedSoonSec = System.currentTimeMillis() / 1000L + 4 * 60L
        val cachedSoon =
            BoardWidget.Dep.toJson(
                listOf(
                    BoardWidget.Dep().apply {
                        dep = cachedSoonSec
                        line = "S1"
                        to = "Thun"
                    },
                ),
            )
        for ((fails, expectedMinutes) in listOf(1 to 3L, 2 to 6L, 3 to 12L, 4 to 20L, 9 to 20L)) {
            prefs.edit().putInt("fail.$id", fails).putString("data.$id", cachedSoon).commit()
            val before = System.currentTimeMillis()
            BoardWidget.scheduleNext(app)
            val after = System.currentTimeMillis()
            val alarm = alarms.scheduledAlarms.single()
            assertEquals(AlarmManager.RTC, alarm.getType())
            val expectedMs = expectedMinutes * 60_000L
            assertTrue(
                "fails=$fails expected ${expectedMinutes}m (${alarm.triggerAtMs - before}ms)",
                alarm.triggerAtMs in (before + expectedMs)..(after + expectedMs),
            )
        }

        // Healthy widget with departure in 8 min -> schedules at dep + 30s
        val depIn8m = System.currentTimeMillis() / 1000L + 8 * 60L
        prefs
            .edit()
            .remove("fail.$id")
            .putString(
                "data.$id",
                BoardWidget.Dep.toJson(listOf(BoardWidget.Dep().apply { dep = depIn8m })),
            )
            .commit()
        BoardWidget.scheduleNext(app)
        assertEquals(depIn8m * 1000L + 30_000L, alarms.scheduledAlarms.single().triggerAtMs)

        // Healthy widget with imminent departure (1 min) -> clamped to minimum 3 min
        val depIn1m = System.currentTimeMillis() / 1000L + 60L
        prefs
            .edit()
            .putString(
                "data.$id",
                BoardWidget.Dep.toJson(listOf(BoardWidget.Dep().apply { dep = depIn1m })),
            )
            .commit()
        val beforeMin = System.currentTimeMillis()
        BoardWidget.scheduleNext(app)
        val afterMin = System.currentTimeMillis()
        assertTrue(
            alarms.scheduledAlarms.single().triggerAtMs in (beforeMin + 3 * 60_000L)..(afterMin + 3 * 60_000L),
        )

        // Healthy widget with far departure (45 min) -> capped at 20 min
        val depIn45m = System.currentTimeMillis() / 1000L + 45 * 60L
        prefs
            .edit()
            .putString(
                "data.$id",
                BoardWidget.Dep.toJson(listOf(BoardWidget.Dep().apply { dep = depIn45m })),
            )
            .commit()
        val beforeMax = System.currentTimeMillis()
        BoardWidget.scheduleNext(app)
        val afterMax = System.currentTimeMillis()
        assertTrue(
            alarms.scheduledAlarms.single().triggerAtMs in (beforeMax + 20 * 60_000L)..(afterMax + 20 * 60_000L),
        )
    }

    @Test
    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    fun rowsInAndRowsFitRespectWholeRowsAndOrientationFallbacks() {
        org.robolectric.RuntimeEnvironment.setFontScale(1.0f)
        try {
            // Non-positive heights yield all 8 rows
            assertEquals(8, BoardWidget.rowsIn(app, 0))
            assertEquals(8, BoardWidget.rowsIn(app, -10))
            // Clamped to [1, 8] and strictly monotonic by whole-row steps (>= 26 dp per row)
            assertEquals(1, BoardWidget.rowsIn(app, 62))
            assertEquals(8, BoardWidget.rowsIn(app, 400))
            val h2 = (63..200).first { BoardWidget.rowsIn(app, it) == 2 }
            val h3 = (h2 + 1..250).first { BoardWidget.rowsIn(app, it) == 3 }
            assertEquals(1, BoardWidget.rowsIn(app, h2 - 1))
            assertEquals(2, BoardWidget.rowsIn(app, h3 - 1))
            assertTrue("each row needs at least 26 dp (got ${h3 - h2})", h3 - h2 >= 26)

            // Preview widget id 0 ignores options and returns all rows in both orientations
            assertArrayEquals(intArrayOf(8, 8), BoardWidget.rowsFit(app, 0))

            val id = 52
            bindWidget(id)
            // No options set -> [8, 8]
            assertArrayEquals(intArrayOf(8, 8), BoardWidget.rowsFit(app, id))

            // Distinct landscape and portrait heights
            mgr.updateAppWidgetOptions(
                id,
                Bundle().apply {
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h2)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 240)
                },
            )
            val expectedPort = BoardWidget.rowsIn(app, 240)
            assertTrue(expectedPort > 2)
            assertArrayEquals(intArrayOf(2, expectedPort), BoardWidget.rowsFit(app, id))

            // Only portrait height provided -> landscape falls back to portrait
            val portOnlyId = 53
            bindWidget(portOnlyId)
            mgr.updateAppWidgetOptions(
                portOnlyId,
                Bundle().apply { putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h3) },
            )
            assertArrayEquals(intArrayOf(3, 3), BoardWidget.rowsFit(app, portOnlyId))

            // Only landscape height provided -> portrait falls back to landscape
            val landOnlyId = 54
            bindWidget(landOnlyId)
            mgr.updateAppWidgetOptions(
                landOnlyId,
                Bundle().apply { putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, h2) },
            )
            assertArrayEquals(intArrayOf(2, 2), BoardWidget.rowsFit(app, landOnlyId))

            // Larger font scale (2.0x) fits fewer rows in the same height
            val rowsAt1x = BoardWidget.rowsIn(app, 220)
            org.robolectric.RuntimeEnvironment.setFontScale(2.0f)
            val rowsAt2x = BoardWidget.rowsIn(app, 220)
            assertTrue("2x font scale should fit fewer rows ($rowsAt2x < $rowsAt1x)", rowsAt2x < rowsAt1x)
        } finally {
            org.robolectric.RuntimeEnvironment.setFontScale(1.0f)
        }
    }

    @Test
    fun onRestoredRemapsOverlappingAndSwappedIdsWithoutDataLossAndOnDeletedClearsState() {
        val p = BoardWidget.prefs(app)
        p.edit()
            .putString("last", bernStop)
            .putString("stop.99", baselStop)
            // Widget 1 -> 2
            .putString("stop.1", bernStop)
            .putString("data.1", """[{"dep":100}]""")
            .putLong("at.1", 1111L)
            .putInt("fail.1", 2)
            .putString("said.1", "No connection")
            .putString("none.1", "Departures could not be loaded.")
            .putString("kind.1", "fail")
            // Widget 2 -> 3
            .putString("stop.2", zurichStop)
            .putString("data.2", """[{"dep":200}]""")
            .putLong("at.2", 2222L)
            .putInt("fail.2", 0)
            .putString("kind.2", "ok")
            // Stale keys at destination 3 that should be wiped because widget 2 has no said./none.
            .putString("stop.3", baselStop)
            .putString("said.3", "stale")
            .putString("none.3", "stale-none")
            .commit()

        val provider = BoardWidget()
        provider.onRestored(app, intArrayOf(1, 2), intArrayOf(2, 3))

        // Old slot 1 cleared
        for (prefix in listOf("stop.", "data.", "at.", "fail.", "said.", "none.", "kind.")) {
            assertFalse("Expected $prefix" + "1 removed", p.contains(prefix + "1"))
        }
        // Slot 2 now holds widget 1's state
        assertEquals(bernStop, p.getString("stop.2", null))
        assertEquals("""[{"dep":100}]""", p.getString("data.2", null))
        assertEquals(1111L, p.getLong("at.2", -1L))
        assertEquals(2, p.getInt("fail.2", -1))
        assertEquals("No connection", p.getString("said.2", null))
        assertEquals("Departures could not be loaded.", p.getString("none.2", null))
        assertEquals("fail", p.getString("kind.2", null))

        // Slot 3 now holds widget 2's state with stale destination keys removed
        assertEquals(zurichStop, p.getString("stop.3", null))
        assertEquals("""[{"dep":200}]""", p.getString("data.3", null))
        assertEquals(2222L, p.getLong("at.3", -1L))
        assertEquals(0, p.getInt("fail.3", -1))
        assertEquals("ok", p.getString("kind.3", null))
        assertFalse(p.contains("said.3"))
        assertFalse(p.contains("none.3"))

        // Unrelated entries untouched
        assertEquals(bernStop, p.getString("last", null))
        assertEquals(baselStop, p.getString("stop.99", null))

        // Direct ID swap [2, 3] -> [3, 2]
        provider.onRestored(app, intArrayOf(2, 3), intArrayOf(3, 2))
        assertEquals(zurichStop, p.getString("stop.2", null))
        assertEquals(bernStop, p.getString("stop.3", null))

        // onDeleted removes every key for the deleted ID while keeping siblings intact
        provider.onDeleted(app, intArrayOf(3))
        for (prefix in listOf("stop.", "data.", "at.", "fail.", "said.", "none.", "kind.")) {
            assertFalse("Expected $prefix" + "3 removed", p.contains(prefix + "3"))
        }
        assertEquals(zurichStop, p.getString("stop.2", null))
        assertEquals(baselStop, p.getString("stop.99", null))
    }

    @Test
    fun redrawInfersLegacyPhasesFromSaidAndFailKeysWhenKindIsMissing() {
        val id = 63
        bindWidget(id)
        val p = BoardWidget.prefs(app)
        app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
            .edit()
            .putString("app-language", "de")
            .commit()

        fun viewText(res: Int): String = shadowOf(mgr).getViewFor(id).findViewById<TextView>(res).text.toString()

        // Legacy REFUSED inferred from exact English "said." string even without "kind."
        p.edit()
            .clear()
            .putString("stop.$id", bernStop)
            .putString("said.$id", "Not known to the engine")
            .putInt("fail.$id", 1)
            .putLong("at.$id", 0L)
            .commit()
        BoardWidget.redraw(app, mgr, id, false)
        assertEquals("Dem Dienst unbekannt", viewText(R.id.w_status))
        assertEquals("Der Dienst von Santiago hat keine Abfahrten für diese Haltestelle.", viewText(R.id.w_empty))

        // Legacy FAILED inferred from fail > 0 without "kind."
        p.edit()
            .clear()
            .putString("stop.$id", bernStop)
            .putString("said.$id", "No connection")
            .putInt("fail.$id", 2)
            .putLong("at.$id", 1_700_000_000_000L)
            .commit()
        BoardWidget.redraw(app, mgr, id, false)
        assertTrue(viewText(R.id.w_status).startsWith("Keine Verbindung · Stand "))
        assertEquals("Abfahrten konnten nicht geladen werden.", viewText(R.id.w_empty))

        // Legacy OK inferred from at > 0 and fail == 0 without "kind."
        p.edit()
            .clear()
            .putString("stop.$id", bernStop)
            .putString("said.$id", "At 10:00")
            .putInt("fail.$id", 0)
            .putLong("at.$id", 1_700_000_000_000L)
            .commit()
        BoardWidget.redraw(app, mgr, id, false)
        assertTrue(viewText(R.id.w_status).startsWith("Stand "))
        assertEquals("Keine Abfahrten in den nächsten Stunden.", viewText(R.id.w_empty))

        // Legacy LOADING inferred from at == 0 and fail == 0 without "kind."
        p.edit().clear().putString("stop.$id", bernStop).commit()
        BoardWidget.redraw(app, mgr, id, false)
        assertEquals("Wird aktualisiert…", viewText(R.id.w_status))
        assertEquals("Abfahrten werden geladen…", viewText(R.id.w_empty))

        // Without a stop: withoutStop=false leaves view alone; withoutStop=true draws the no-stop prompt
        val unconfigured = 64
        bindWidget(unconfigured)
        BoardWidget.redraw(app, mgr, unconfigured, false)
        assertNull(shadowOf(mgr).getViewFor(unconfigured))
        BoardWidget.redraw(app, mgr, unconfigured, true)
        assertEquals(
            "Öffne zuerst die Abfahrten einer Haltestelle in Santiago: Sie erscheinen dann hier.",
            shadowOf(mgr).getViewFor(unconfigured).findViewById<TextView>(R.id.w_empty).text.toString(),
        )
    }

    private fun assertInvalidProtobuf(block: () -> Unit) {
        try {
            block()
            fail("Expected IllegalStateException for malformed protobuf input")
        } catch (_: IllegalStateException) {
            // expected
        }
    }
}
