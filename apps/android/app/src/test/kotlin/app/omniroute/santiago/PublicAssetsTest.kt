package app.omniroute.santiago

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.i18n.TranslationAssetSource
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.journeys.shelterScript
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
    private val shipped = listOf("i18n-new", "platforms-new.bin", "shelter-new.js")

    private fun table(vararg names: String) = names.joinToString(",", "[", "]") { "\"$it\"" }

    @Test
    fun aCurrentTableNeedsNoListing() {
        val assets = FakeAssets(shipped, table(*shipped.toTypedArray()))
        assertEquals("shelter-new.js", assets.pick(::shelterScript))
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
                table("public/shelter-new.js", "public/platforms-new.bin", "public/i18n-new"),
                table("i18n-old", "platforms-old.bin", "shelter-old.js"),
            )
        for (text in unusable) {
            val assets = FakeAssets(shipped, text)
            assertEquals(text, "shelter-new.js", assets.pick(::shelterScript))
            assertEquals(text, "platforms-new.bin", assets.pick(::platformPack))
            assertEquals(text, "public/i18n-new/de.json", assets.dictionary())
            assertEquals(text, 3, assets.lists)
        }
    }

    @Test
    fun absenceOrderAndDuplicatesStayAsBefore() {
        assertNull(FakeAssets(emptyList(), "[]").pick(::shelterScript))
        assertNull(FakeAssets(emptyList()).dictionary())
        val two = listOf("platforms-a.bin", "platforms-b.bin", "shelter-a.js", "shelter-b.js")
        val assets = FakeAssets(two, table(*two.toTypedArray()))
        assertNull(assets.pick(::platformPack))
        assertEquals("shelter-a.js", assets.pick(::shelterScript))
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
        assertNotNull(shelterScript(names))
        assertNotNull(platformPack(names))
        assertTrue(names.any { it.startsWith("i18n-") })
    }
}
