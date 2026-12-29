package app.omniroute.santiago.i18n

import org.json.JSONArray
import org.json.JSONObject

/**
 * Bounded on-device cache of machine-translated static UI labels (`apps/web/src/translate.ts` `CACHE_KEY` /
 * `CACHE_MAX`).
 *
 * Only keys present in the static allowlist are ever stored or restored, and cached values pass through
 * [TranslateRules.applyFixes] on read.
 */
internal class TranslationCache(
    private val store: TranslationKeyValueStore,
    private val maxEntriesPerLanguage: Int = CACHE_MAX,
    private val maxCachedLanguages: Int = MAX_LANGUAGES,
) {
    companion object {
        const val CACHE_MAX = 4000
        const val MAX_LANGUAGES = 6
        private const val PREFIX = "cache:"
        private const val ORDER_KEY = "cache_languages"
        private const val LEGACY_WEB_KEY = "app-translations"
    }

    private val lock = Any()

    fun load(language: String, allowlist: Set<String>): Map<String, String> =
        synchronized(lock) {
            if (language in BUNDLED_LANGUAGES || allowlist.isEmpty()) return emptyMap()
            val out = LinkedHashMap<String, String>()

            // Optional web-format cache (`{ "lang": "es", "items": [["en", "tr"], ...] }`) if present in store.
            store[LEGACY_WEB_KEY]?.let { legacy ->
                runCatching {
                    val obj = JSONObject(legacy)
                    if (obj.optString("lang") == language) {
                        readPairs(obj.optJSONArray("items"), language, allowlist, out)
                    }
                }
            }

            store[PREFIX + language]?.let { raw ->
                runCatching {
                    readPairs(JSONArray(raw), language, allowlist, out)
                }
            }
            trimToMax(out)
            return HashMap(out)
        }

    fun save(language: String, entries: Map<String, String>, allowlist: Set<String>) =
        synchronized(lock) {
            if (language in BUNDLED_LANGUAGES || allowlist.isEmpty()) return@synchronized
            val bounded = LinkedHashMap<String, String>()
            for ((en, tr) in entries) {
                if (en in allowlist && TranslateRules.isSafeStaticKey(en) && tr.isNotEmpty()) {
                    bounded[en] = tr
                }
            }
            trimToMax(bounded)
            val array = JSONArray()
            for ((en, tr) in bounded) {
                array.put(JSONArray().put(en).put(tr))
            }
            store.put(PREFIX + language, array.toString())
            touchLanguageOrder(language)
        }

    fun clearAll() =
        synchronized(lock) {
            for (key in store.keys()) {
                if (key.startsWith(PREFIX) || key == ORDER_KEY || key == LEGACY_WEB_KEY) {
                    store.put(key, null)
                }
            }
        }

    private fun readPairs(
        items: JSONArray?,
        language: String,
        allowlist: Set<String>,
        out: LinkedHashMap<String, String>,
    ) {
        if (items == null) return
        for (i in 0 until items.length()) {
            val pair = items.optJSONArray(i) ?: continue
            if (pair.length() < 2) continue
            val en = pair.optString(0, "")
            val translated = pair.optString(1, "")
            if (en in allowlist && TranslateRules.isSafeStaticKey(en) && translated.isNotEmpty()) {
                out.remove(en)
                out[en] = TranslateRules.applyFixes(language, translated)
            }
        }
    }

    private fun trimToMax(map: LinkedHashMap<String, String>) {
        val excess = map.size - maxEntriesPerLanguage
        if (excess <= 0) return
        val iter = map.entries.iterator()
        var removed = 0
        while (iter.hasNext() && removed < excess) {
            iter.next()
            iter.remove()
            removed++
        }
    }

    private fun touchLanguageOrder(language: String) {
        val order = ArrayList<String>()
        store[ORDER_KEY]?.let { raw ->
            runCatching {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val code = arr.optString(i, "")
                    if (code.isNotEmpty() && code != language) order.add(code)
                }
            }
        }
        order.add(language)
        while (order.size > maxCachedLanguages) {
            val evicted = order.removeAt(0)
            store.put(PREFIX + evicted, null)
        }
        store.put(ORDER_KEY, JSONArray(order).toString())
    }
}
