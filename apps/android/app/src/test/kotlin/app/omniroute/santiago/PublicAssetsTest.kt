package app.omniroute.santiago

import android.content.Context
import androidx.compose.ui.graphics.Color
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.i18n.TranslationAssetSource
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.journeys.JourneyData
import app.omniroute.santiago.journeys.badgeEdgeColor
import app.omniroute.santiago.map.platformPack
import java.io.FileNotFoundException
import java.io.InputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Assets in memory. [table] is the text of public-files.json; list() is counted. */
private class FakeAssets(
    private val names: List<String>,
    private val table: String? = null,
) : TranslationAssetSource {
    var lists = 0

    override fun list(path: String): List<String> {
        lists++
        return if (path == "public") names else emptyList()
    }

    override fun open(path: String): InputStream {
        val text =
            when {
                path == "public-files.json" -> table
                path.startsWith("public/i18n-") ->
                    path
                        .removePrefix("public/")
                        .takeIf { it.substringBefore('/') in names }
                        ?.let { """{"Fixture":"$path"}""" }
                path.startsWith("public/") -> path.removePrefix("public/").takeIf { it in names }
                else -> null
            } ?: throw FileNotFoundException(path)
        return text.byteInputStream()
    }

    fun pick(choose: (List<String>) -> String?): String? =
        openPublic(::open, { list(it).toTypedArray() }, choose)?.bufferedReader()?.use { it.readText() }

    fun dictionary(): String? = TranslationAssets.loadOfflineDictionary(this, "de")["Fixture"]
}

class PublicAssetsTest {
    private val shipped = listOf("i18n-new", "platforms-new.bin")

    private fun table(vararg names: String) = names.joinToString(",", "[", "]") { "\"$it\"" }

    @Test
    fun aCurrentTableNeedsNoListing() {
        val assets = FakeAssets(shipped, table(*shipped.toTypedArray()))
        assertEquals("platforms-new.bin", assets.pick(::platformPack))
        assertEquals("public/i18n-new/de.json", assets.dictionary())
        assertEquals(0, assets.lists)
    }

    @Test
    fun anUnusableTableFallsBackToListing() {
        val unusable =
            listOf(
                null,
                "",
                "not json",
                "{}",
                "[]",
                table("public/platforms-new.bin", "public/i18n-new"),
                table("i18n-old", "platforms-old.bin"),
            )
        for (text in unusable) {
            val assets = FakeAssets(shipped, text)
            assertEquals(text, "platforms-new.bin", assets.pick(::platformPack))
            assertEquals(text, "public/i18n-new/de.json", assets.dictionary())
            assertEquals(text, 2, assets.lists)
        }
    }

    @Test
    fun absenceOrderAndDuplicatesStayAsBefore() {
        assertNull(FakeAssets(emptyList(), "[]").pick(::platformPack))
        assertNull(FakeAssets(emptyList()).dictionary())
        val two = listOf("platforms-a.bin", "platforms-b.bin")
        val assets = FakeAssets(two, table(*two.toTypedArray()))
        assertNull(assets.pick(::platformPack))
    }
}

/** Against the merged assets. Skips only when `tools/assets.mjs` has produced none of them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GeneratedPublicAssetsTest {
    @Test
    fun theTableNamesWhatIsPackaged() {
        val assets = ApplicationProvider.getApplicationContext<Context>().assets
        // A test APK may list the files below a directory instead of the directory.
        val packaged = assets.list("public").orEmpty().map { it.substringBefore('/') }.distinct().sorted()
        val rootFiles = listOf("public-files.json", "languages.json", "categories.json", "line-colors.json")
        assumeTrue(
            "Generate the Android assets for this check",
            packaged.isNotEmpty() || rootFiles.any { runCatching { assets.open(it).close() }.isSuccess },
        )
        val names = publicNames { assets.open(it) }
        assertTrue("public-files.json is missing or unreadable", names.isNotEmpty())
        assertEquals(packaged, names)
        val lines = JourneyData.readColors(assets)
        assertEquals("#FDC300", lines.getValue("städtische verkehrsbetriebe bern").getValue("9").single().color.bg)
        val choices = lines.values.flatMap { it.values }.flatten()
        assertTrue(choices.any { "Bülach" in it.ends })
        val white = choices.first { it.color.bg == "#FFFFFF" }.color
        val black = choices.first { it.color.bg == "#000000" }.color
        assertEquals(Color(149, 150, 152), badgeEdgeColor(white, dark = false))
        assertNull(badgeEdgeColor(white, dark = true))
        assertEquals(Color(115, 115, 115), badgeEdgeColor(black, dark = true))
        assertNull(badgeEdgeColor(black, dark = false))
        assertNotNull(platformPack(names))
        assertTrue(names.any { it.startsWith("i18n-") })
    }
}
