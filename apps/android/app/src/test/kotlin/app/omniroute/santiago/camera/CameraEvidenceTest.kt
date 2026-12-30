package app.omniroute.santiago.camera

import kante.v1.Place
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraEvidenceTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val first = Place.newBuilder().setName("Bern").setId("a").build()
    private val second = Place.newBuilder().setName("Thun").setId("b").build()
    private val credit = PhotoCredit("c:d/d9/Example.jpg/500px-Example.jpg", "Author", "CC BY-SA")
    private val reference = PhotoReference(credit, null, false, byteArrayOf(3, 4))
    private val data = listOf(reference)
    private val same = floatArrayOf(.6f, .8f)

    @Test
    fun photoEvidenceNeedsDistinctiveMatchesAndThreeSuccessiveFrames() {
        val votes = PhotoVotes()
        val candidates = mapOf(first to data)
        assertNull(votes.select(candidates, same, null, false))
        assertNull(votes.select(candidates, same, null, false))
        assertEquals(first, votes.select(candidates, same, null, false)?.place)
        assertNull(votes.select(candidates, floatArrayOf(0f, -1f), null, false))
        assertNull(votes.select(candidates, same, null, false))
        assertEquals(first, votes.select(candidates, same, null, true)?.place)
        // A reference published against multiple stops cannot distinguish them.
        assertNull(votes.select(mapOf(first to data, second to data), same, null, true))
        val duplicate = PhotoReference(credit.copy(ref = "m:42"), null, false, byteArrayOf(3, 4))
        assertNull(
            votes.select(mapOf(first to data, second to listOf(duplicate)), same, null, true),
        )
    }

    @Test
    fun photoCreditsLinkToTheSourceAndOnlyUsePackagedThumbnails() {
        assertEquals("https://commons.wikimedia.org/wiki/File:Example.jpg", credit.source)
        assertNull(credit.localThumbnail)
        val local =
            credit.copy(
                ref = "t:1234567890abcdef:p:https://panoramax.openstreetmap.fr/derivates/aa/bb/cc/dd/ab12-34/sd.jpg",
            )
        assertEquals("public/stop-images/thumbs/1234567890abcdef.webp", local.localThumbnail)
        assertEquals("https://api.panoramax.xyz/#focus=pic&pic=aabbccdd-ab12-34", local.source)
        assertNull(credit.copy(ref = "file:/etc/passwd").source)
    }

    @Test
    fun fieldDiagnosticsExpireAndContainOnlyRelativeTimingsAndDecisions() {
        val log = CameraLog()
        assertNull(log.export(10_000))
        val frame =
            CameraSample(
                at = 200_000,
                width = 1280,
                height = 720,
                detector = "tiny",
                detectionMs = 80,
                objects = listOf(Detection(ViewBox.Full, .95f)),
                readMs = 180,
                readKind = "display",
                lines = 2,
                sign = null,
                photoMs = 0,
                totalMs = 300,
                boardAgeMs = 550,
                complete = true,
                decisions = listOf(CameraSample.Decision(ViewBox.Full, Verdict.YOURS, 2, .92f)),
                reduced = false,
            )
        log.add(frame)
        log.add(frame)
        log.add(frame.copy(at = 206_000))
        log.add(frame.copy(at = 212_000))
        val json = log.export(212_500)!!
        val rows = JSONObject(json).getJSONArray("samples")
        assertEquals(2, rows.length())
        assertEquals(0, rows.getJSONObject(0).getLong("elapsedMs"))
        assertEquals(6000, rows.getJSONObject(1).getLong("elapsedMs"))
        assertTrue("YOURS" in json)
        for (field in listOf("206000", "212000", "tripId", "latitude", "destination", "image", "ocrText")) {
            assertFalse(field in json)
        }
        assertNull(log.export(222_001))
    }
}
