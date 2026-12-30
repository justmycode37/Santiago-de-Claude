package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.map.Platforms
import java.io.File
import java.util.zip.GZIPInputStream
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test

/**
 * What was read on 162 photos of stop signs (shared/ar-cases), through the stop reader with the stops and services the
 * app is packed with. That what the shared rules name is right is what their own test checks
 * (engine/rust/crates/sight/tests/signs.rs); here it is that this app asks them right.
 */
class SignPhotosTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun theRecordedSignsNameTheirStops() {
        val assets =
            listOf("build/santiagoAssets", "app/build/santiagoAssets").map(::File).firstOrNull(File::isDirectory)
        assumeTrue("npm run assets makes the app's files", assets != null)
        val pack =
            File(assets, "public").listFiles()!!.single { it.name.startsWith("platforms-") && it.extension == "bin" }
        val platforms = Platforms.decode(GZIPInputStream(pack.inputStream()).use { it.readBytes() })
        val reader = StopReader(platforms, StopReferences { File(assets, it).readBytes() })
        val cases =
            generateSequence(File(".").canonicalFile) { it.parentFile }
                .map { File(it, "shared/ar-cases/signs.json") }
                .first(File::isFile)
        var right = 0
        var edges = 0
        JSONArray(cases.readText())
            .each { getJSONObject(it) }
            .forEach { photo ->
                val id = photo.getString("id")
                val gps = photo.getJSONArray("gps")
                val text =
                    photo.getJSONArray("lines").each { i ->
                        val item = getJSONArray(i)
                        val (x, y, w, h) = List(4) { side -> item.getDouble(side + 2).toFloat() }
                        Reading(item.getString(0), item.getDouble(1).toFloat(), ViewBox(x, y, x + w, y + h))
                    }
                val fix = CameraFix(coord(gps.getDouble(1), gps.getDouble(0)), 15f)
                val aspect = photo.getInt("width").toFloat() / photo.getInt("height")
                reader.clearSigns() // Each recorded photo has its own camera history.
                val seen = reader.scan(text, aspect, fix, null, null)!!
                assertTrue("$id is where the phone is", seen.evidence != StopEvidence.CONFLICT)
                val named = if (seen.evidence == StopEvidence.SIGN) uicOf(seen.place.id) else null
                val expected = photo.getJSONArray("recognised").each { getInt(it).toString() }.singleOrNull()
                assertEquals(id, expected, named)
                if (named == null) {
                    assertNull(id, seen.signEdge)
                    return@forEach
                }
                right++
                val edge = seen.signEdge?.label?.takeIf { it.isNotEmpty() } ?: return@forEach
                assertEquals(id, photo.getString("edge"), edge)
                edges++
            }
        println("$right signs named, $edges of them with their bay")
        assertTrue("$right named", right >= 118)
        assertTrue("$edges bays", edges >= 2)
    }
}
