package app.omniroute.santiago.i18n

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream

class NativeOfflineDictionaryTest {
    private val placeholder = Regex("\\{\\d+\\}")
    private val languages = listOf("de", "fr", "it")

    /** Terms `TranslateRules.FIXES` rewrites in machine output because Swiss usage differs (Gleis, Kante/quai, Velo...). */
    private val bannedTerms = mapOf(
        "de" to listOf("Bucht", "Buchten", "Fahrkarte", "Fahrkarten", "Fahrrad", "Fahrräder", "Bahnsteig"),
        "fr" to listOf("Baie", "baie", "plate-forme", "Plate-forme"),
        "it" to listOf("Baia", "baia", "piattaforma", "Piattaforma"),
    )

    private fun placeholders(text: String): List<String> = placeholder.findAll(text).map { it.value }.sorted().toList()

    private class MapAssets(private val files: Map<String, String>) : TranslationAssetSource {
        override fun list(path: String): List<String> =
            files.keys.filter { it.startsWith("$path/") }.map { it.removePrefix("$path/").substringBefore('/') }.distinct()

        override fun open(path: String): InputStream =
            ByteArrayInputStream((files[path] ?: throw FileNotFoundException(path)).toByteArray(Charsets.UTF_8))
    }

    @Test
    fun everyLineParsesAndNoEnglishKeyIsDefinedTwice() {
        assertTrue("Malformed lines: ${NativeOfflineDictionary.malformedLines()}", NativeOfflineDictionary.malformedLines().isEmpty())
        val rows = NativeOfflineDictionary.rows
        assertTrue("Expected substantial coverage, got ${rows.size}", rows.size >= 400)
        val duplicates = rows.groupBy { it.english }.filter { it.value.size > 1 }.keys
        assertTrue("Duplicate keys: $duplicates", duplicates.isEmpty())
        assertEquals(rows.size, NativeOfflineDictionary.keys.size)
    }

    @Test
    fun placeholdersSurviveInEveryLanguage() {
        for (row in NativeOfflineDictionary.rows) {
            for (lang in languages) {
                val text = row.forLanguage(lang)!!
                assertEquals("${row.english} [$lang] -> $text", placeholders(row.english), placeholders(text))
                assertTrue("Blank $lang for ${row.english}", text.isNotBlank())
            }
        }
    }

    @Test
    fun keysAreStaticAllowlistableUiTextOnly() {
        for (key in NativeOfflineDictionary.keys) {
            assertTrue("Unsafe static key: $key", TranslateRules.isSafeStaticKey(key))
            assertFalse("Digits must be written as {1}: $key", Regex("(?<![\\p{L}\\d{])\\d+(?![\\p{L}\\d}])").containsMatchIn(key))
            assertFalse("Dynamic text must not be a key: $key", key.contains('$'))
        }
    }

    @Test
    fun translationsAreRealTranslationsFollowingSwissTerminology() {
        val rows = NativeOfflineDictionary.rows
        // Same-as-English is allowed for names and loanwords (Live, Details, Menu, Navigation, Name, Satellite) but must be rare.
        for (lang in languages) {
            val same = rows.count { it.forLanguage(lang) == it.english }
            assertTrue("$lang: $same of ${rows.size} entries are untranslated", same <= rows.size / 12)
        }
        for (row in rows) {
            assertFalse("Swiss German writes ss, not ß: ${row.de}", row.de.contains('ß'))
            for (lang in languages) {
                val text = row.forLanguage(lang)!!
                for (banned in bannedTerms.getValue(lang)) {
                    assertFalse("Non-Swiss term '$banned' in ${row.english} [$lang]: $text", Regex("\\b$banned\\b").containsMatchIn(text))
                }
                assertFalse("Raw HTML entity in $lang: $text", text.contains("&amp;") || text.contains("&#"))
                assertFalse("No leading/trailing space: '$text'", text != text.trim())
            }
        }
    }

    @Test
    fun representativeCommonScreensAreCoveredInAllThreeLanguages() {
        val expected = mapOf(
            // Onboarding and settings
            "Get started" to Triple("Los geht’s", "Commencer", "Inizia"),
            "Privacy" to Triple("Datenschutz", "Confidentialité", "Privacy"),
            "Compact controls" to Triple("Kompakte Bedienelemente", "Commandes compactes", "Controlli compatti"),
            // Accessibility
            "Not accessible" to Triple("Nicht barrierefrei", "Non accessible", "Non accessibile"),
            "Wheelchair" to Triple("Rollstuhl", "Fauteuil roulant", "Sedia a rotelle"),
            // Trains and stations (Swiss: Gleis / voie / binario)
            "Change at the same platform" to Triple("Am gleichen Gleis umsteigen", "Changement sur la même voie", "Cambio sullo stesso binario"),
            "Platform changed" to Triple("Gleis geändert", "Voie modifiée", "Binario modificato"),
            "All floors" to Triple("Alle Ebenen", "Tous les étages", "Tutti i piani"),
            "Straight on" to Triple("Geradeaus", "Tout droit", "Dritto"),
            // Camera
            "Allow camera access" to Triple("Kamerazugriff erlauben", "Autoriser l’accès à la caméra", "Consenti l’accesso alla fotocamera"),
            "Turn on flashlight" to Triple("Taschenlampe einschalten", "Allumer la lampe de poche", "Accendi la torcia"),
            // Hiking, ski, MTB
            "Export GPX" to Triple("GPX exportieren", "Exporter le GPX", "Esporta GPX"),
            "Height profile" to Triple("Höhenprofil", "Profil d’altitude", "Profilo altimetrico"),
            "Ski areas" to Triple("Skigebiete", "Domaines skiables", "Comprensori sciistici"),
            "Push the bike" to Triple("Velo schieben", "Pousser le vélo", "Spingi la bici"),
            "Lift status" to Triple("Bahnstatus", "État des remontées", "Stato degli impianti"),
            // Notifications and reminders
            "Allow notifications to receive a reminder" to Triple("Benachrichtigungen erlauben, um eine Erinnerung zu erhalten", "Autorisez les notifications pour recevoir un rappel", "Consenti le notifiche per ricevere un promemoria"),
            "Trip in the background" to Triple("Reise im Hintergrund", "Trajet en arrière-plan", "Viaggio in background"),
            // Planner messages
            "Stop not found" to Triple("Haltestelle nicht gefunden", "Arrêt introuvable", "Fermata non trovata"),
        )
        for (lang in languages) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for ((english, triple) in expected) {
                val want = when (lang) { "de" -> triple.first; "fr" -> triple.second; else -> triple.third }
                assertEquals("$english [$lang]", want, TranslateRules.resolveTranslation(english, words))
            }
        }
    }

    @Test
    fun numberTemplatesResolveFromMaskedKeysAndKeepTheNumber() {
        val de = TranslationAssets.immediateOfflineDictionary("de")
        assertEquals("In 40 m", TranslateRules.resolveTranslation("In 40 m", de))
        assertEquals("3 Stufen abwärts", TranslateRules.resolveTranslation("3 steps down", de))
        assertEquals("Schritt 2 von 7", TranslateRules.resolveTranslation("Step 2 of 7", de))
        val fr = TranslationAssets.immediateOfflineDictionary("fr")
        assertEquals("Dans 40 m", TranslateRules.resolveTranslation("In 40 m", fr))
        assertEquals("Étape 2 sur 7", TranslateRules.resolveTranslation("Step 2 of 7", fr))
        val itWords = TranslationAssets.immediateOfflineDictionary("it")
        assertEquals("Passo 2 di 7", TranslateRules.resolveTranslation("Step 2 of 7", itWords))
        assertEquals("Tra 40 m", TranslateRules.resolveTranslation("In 40 m", itWords))
        assertEquals("1 gradino in salita", TranslateRules.resolveTranslation("1 step up", itWords))
    }

    @Test
    fun stopLineAndPlaceNamesAndUserTextAreNeverTranslated() {
        for (lang in languages) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for (private in listOf("Zürich HB", "Bern, Bahnhof", "Genève-Aéroport", "S12", "IC 8", "620 m", "Grandma’s home", "46.94800, 7.44740")) {
                assertNull("$private must stay as written [$lang]", TranslateRules.resolveTranslation(private, words))
            }
        }
    }

    @Test
    fun dictionaryIsOnlyForOfflineLanguagesAndMergesWithWebAssetsWinning() {
        assertTrue(NativeOfflineDictionary.words("en").isEmpty())
        assertTrue(NativeOfflineDictionary.words("es").isEmpty())
        for (lang in languages) assertEquals(NativeOfflineDictionary.keys, NativeOfflineDictionary.words(lang).keys)

        // The hand-written supplement keeps priority over the native tables…
        assertEquals("Verbindung gespeichert", TranslationAssets.immediateOfflineDictionary("de")["Journey saved"])
        // …and the web JSON asset beats both.
        val assets = MapAssets(
            mapOf(
                "public/i18n-test/de.json" to JSONObject(mapOf("Reset all settings?" to "Web gewinnt", "Journey saved" to "Web: gespeichert")).toString(),
            ),
        )
        val merged = TranslationAssets.loadOfflineDictionary(assets, "de")
        assertEquals("Web gewinnt", merged["Reset all settings?"])
        assertEquals("Web: gespeichert", merged["Journey saved"])
        assertEquals("Datenschutz", merged["Privacy"])
        // Without any asset the bundled text alone is enough (fully offline).
        assertEquals("Datenschutz", TranslationAssets.loadOfflineDictionary(MapAssets(emptyMap()), "de")["Privacy"])
    }

    @Test
    fun staticAllowlistIncludesNativeKeysButNothingDynamic() {
        val allowlist = TranslationAssets.loadStaticAllowlist(MapAssets(emptyMap()))
        assertTrue("Privacy" in allowlist)
        assertTrue("Step {1} of {2}" in allowlist)
        assertTrue(allowlist.all { TranslateRules.isSafeStaticKey(it) })
        assertTrue("Zürich HB" !in allowlist)
    }

    @Test
    fun repositoryLiteralsAreMostlyCoveredByWebAndNativeDictionaries() {
        val root = generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .firstOrNull { File(it, "src/i18n/de.json").isFile && File(it, "android/app/src/main/kotlin").isDirectory }
            ?: return
        val web = languages.associateWith { lang ->
            val obj = JSONObject(File(root, "src/i18n/$lang.json").readText(Charsets.UTF_8))
            obj.keys().asSequence().toSet()
        }
        // Plain `tr("literal")` calls only (no interpolation, no escapes) from every native source outside the i18n package.
        val literal = Regex("""\btr\("([^"\\$]+)"\)""")
        val sources = File(root, "android/app/src/main/kotlin").walkTopDown()
            .filter { it.isFile && it.extension == "kt" && !it.path.replace('\\', '/').contains("/santiago/i18n/") }
        val keys = sources.flatMap { file -> literal.findAll(file.readText(Charsets.UTF_8)).map { it.groupValues[1] } }
            .filter { TranslateRules.isSafeStaticKey(it) && !TranslateRules.isUnitsOrCodeOnly(it) }
            .toSet()
        assertNotNull(keys)
        assertTrue("Expected to find tr(...) literals", keys.size > 300)
        val mask = { text: String -> TranslateRules.maskNumbers(text).masked }
        for (lang in languages) {
            val native = NativeOfflineDictionary.keys + SUPPLEMENTARY_OFFLINE_WORDS.getValue(lang).keys
            val missing = keys.filter { it !in web.getValue(lang) && it !in native && mask(it) !in web.getValue(lang) && mask(it) !in native }
            val share = 1.0 - missing.size.toDouble() / keys.size
            assertTrue("$lang covers ${"%.1f".format(share * 100)} % of ${keys.size} tr() literals; missing: ${missing.take(25)}", share >= 0.95)
        }
    }
}
