package app.omniroute.santiago.ui

import android.content.Context
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.produceState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

val Tang = Color(0xFFFF7241)
val Sun = Color(0xFFFFD34B)
val Navy = Color(0xFF344D77)

private val Light = lightColorScheme(
    primary = Navy, onPrimary = Color.White, primaryContainer = Color(0xFFE1EBFD),
    onPrimaryContainer = Color(0xFF1C345B), secondary = Color(0xFF455E84),
    secondaryContainer = Color(0xFFE9EFF9), onSecondaryContainer = Color(0xFF243F68),
    tertiary = Color(0xFFA64826), error = Color(0xFFA8456B),
    background = Color(0xFFF2F2F7), onBackground = Color(0xFF151A22),
    surface = Color.White, onSurface = Color(0xFF151A22), surfaceVariant = Color(0xFFF2F2F7),
    surfaceContainer = Color(0xFFF2F2F7), surfaceContainerLow = Color(0xFFF6F7FB),
    surfaceContainerLowest = Color.White, surfaceContainerHigh = Color(0xFFEBEDF2),
    surfaceContainerHighest = Color(0xFFE6E8EF), onSurfaceVariant = Color(0xFF565E6B),
    outline = Color(0xFF787E88), outlineVariant = Color(0xFFE1E3EA),
)
private val Dark = darkColorScheme(
    primary = Color(0xFFB5CDF7), onPrimary = Color(0xFF132E59),
    primaryContainer = Color(0xFF344D77), onPrimaryContainer = Color(0xFFE3ECFD),
    secondary = Color(0xFFB2C8EC), secondaryContainer = Color(0xFF324260),
    onSecondaryContainer = Color(0xFFE1ECFF), tertiary = Color(0xFFFFA283), error = Color(0xFFE994B6),
    background = Color(0xFF131619), onBackground = Color(0xFFF4F5F9),
    surface = Color(0xFF1C1F24), onSurface = Color(0xFFF4F5F9), surfaceVariant = Color(0xFF30343B),
    surfaceContainer = Color(0xFF2C3037), surfaceContainerLow = Color(0xFF252830),
    surfaceContainerLowest = Color(0xFF17191D), surfaceContainerHigh = Color(0xFF353943),
    surfaceContainerHighest = Color(0xFF40444E), onSurfaceVariant = Color(0xFFBCBFCA),
    outline = Color(0xFF9297A3), outlineVariant = Color(0xFF3B4049),
)

private val LocalWords = staticCompositionLocalOf<Map<String, String>> { emptyMap() }

@Composable
fun tr(english: String): String = LocalWords.current[english] ?: english

private fun readDictionary(context: Context, language: String): Map<String, String> {
    if (language !in setOf("de", "fr", "it")) return emptyMap()
    val assets = context.assets
    val folder = assets.list("public")?.firstOrNull { it.startsWith("i18n-") } ?: return emptyMap()
    val words = assets.open("public/$folder/$language.json").bufferedReader().use { JSONObject(it.readText()) }
    return words.keys().asSequence().associateWith { words.optString(it, it) }
}

@Composable
fun SantiagoTheme(
    language: String = "en",
    dark: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current.applicationContext
    val dictionary by produceState<Map<String, String>>(emptyMap(), language) {
        value = withContext(Dispatchers.IO) { runCatching { readDictionary(context, language) }.getOrDefault(emptyMap()) }
    }
    CompositionLocalProvider(LocalWords provides dictionary) {
        MaterialTheme(colorScheme = if (dark) Dark else Light, content = content)
    }
}
