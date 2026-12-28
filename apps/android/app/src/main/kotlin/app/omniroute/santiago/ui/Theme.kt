package app.omniroute.santiago.ui

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.DeferredEmojiCompat
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.i18n.TranslateRules
import app.omniroute.santiago.i18n.TranslationSnapshot
import app.omniroute.santiago.i18n.isRtlLanguage
import app.omniroute.santiago.ui.glass.GlassHost

val Tang = Color(0xFFFF7241)
val Sun = Color(0xFFFFD34B)
val Navy = Color(0xFF344D77)
val Rose = Color(0xFFC55A82)

private val Light =
    lightColorScheme(
        primary = Navy,
        onPrimary = Color.White,
        primaryContainer = Color(0xFFE1EBFD),
        onPrimaryContainer = Color(0xFF1C345B),
        secondary = Color(0xFF455E84),
        secondaryContainer = Color(0xFFECEEF1),
        onSecondaryContainer = Color(0xFF1C345B),
        tertiary = Color(0xFFA64826),
        error = Color(0xFFA8456B),
        background = Color(0xFFF2F2F7),
        onBackground = Color(0xFF1C1C1E),
        surface = Color.White,
        onSurface = Color(0xFF1C1C1E),
        surfaceVariant = Color(0xFFF2F2F7),
        surfaceContainer = Color(0xFFF2F2F7),
        surfaceContainerLow = Color(0xFFFCFCFC),
        surfaceContainerLowest = Color.White,
        surfaceContainerHigh = Color(0xFFECEEF1),
        surfaceContainerHighest = Color(0xFFDFE2E7),
        onSurfaceVariant = Color(0xFF6C6C70),
        outline = Color(0xFF8B919C),
        outlineVariant = Color(0xFFE3E5E9),
    )

private val Dark =
    darkColorScheme(
        primary = Color(0xFF9DB4DD),
        onPrimary = Color(0xFF102447),
        primaryContainer = Color(0xFF4A6AA3),
        onPrimaryContainer = Color.White,
        secondary = Color(0xFF9DB4DD),
        secondaryContainer = Color(0xFF2C3B55),
        onSecondaryContainer = Color(0xFFE3ECFD),
        tertiary = Color(0xFFFF7241),
        error = Color(0xFFE28CAD),
        background = Color(0xFF1C1F24),
        onBackground = Color.White,
        surface = Color(0xFF1C1C1E),
        onSurface = Color.White,
        surfaceVariant = Color(0xFF3A3A3C),
        surfaceContainer = Color(0xFF2C2C2E),
        surfaceContainerLow = Color(0xFF1F2329),
        surfaceContainerLowest = Color(0xFF16191E),
        surfaceContainerHigh = Color(0xFF262A31),
        surfaceContainerHighest = Color(0xFF333842),
        onSurfaceVariant = Color(0xFFAEAEB2),
        outline = Color(0xFF666D78),
        outlineVariant = Color(0xFF2C3139),
    )

private val SantiagoTypography =
    Typography(
        headlineLarge =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Bold,
                fontSize = 32.sp,
                lineHeight = 36.sp,
                letterSpacing = (-0.2).sp,
            ),
        headlineMedium =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Bold,
                fontSize = 26.sp,
                lineHeight = 31.sp,
            ),
        headlineSmall =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Bold,
                fontSize = 22.sp,
                lineHeight = 28.sp,
            ),
        titleLarge =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Bold,
                fontSize = 20.sp,
                lineHeight = 26.sp,
            ),
        titleMedium =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Bold,
                fontSize = 18.sp,
                lineHeight = 24.sp,
            ),
        titleSmall =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.SemiBold,
                fontSize = 16.sp,
                lineHeight = 21.sp,
            ),
        bodyLarge =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Normal,
                fontSize = 16.sp,
                lineHeight = 21.sp,
            ),
        bodyMedium =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Normal,
                fontSize = 14.sp,
                lineHeight = 19.sp,
            ),
        bodySmall =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Normal,
                fontSize = 13.sp,
                lineHeight = 18.sp,
            ),
        labelLarge =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.SemiBold,
                fontSize = 14.sp,
                lineHeight = 19.sp,
            ),
        labelMedium =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Medium,
                fontSize = 12.5.sp,
                lineHeight = 16.sp,
            ),
        labelSmall =
            TextStyle(
                fontFamily = FontFamily.Default,
                fontWeight = FontWeight.Medium,
                fontSize = 11.sp,
                lineHeight = 15.sp,
            ),
    )

/**
 * [SantiagoTypography] under another name: text already on the screen is laid out again, and finds EmojiCompat, only
 * when its style differs. Simple is what an unspecified line break means anyway, so nothing else changes.
 */
private val SantiagoTypographyWithEmoji =
    with(SantiagoTypography) {
        fun TextStyle.again() = copy(lineBreak = LineBreak.Simple)
        Typography(
            headlineLarge = headlineLarge.again(),
            headlineMedium = headlineMedium.again(),
            headlineSmall = headlineSmall.again(),
            titleLarge = titleLarge.again(),
            titleMedium = titleMedium.again(),
            titleSmall = titleSmall.again(),
            bodyLarge = bodyLarge.again(),
            bodyMedium = bodyMedium.again(),
            bodySmall = bodySmall.again(),
            labelLarge = labelLarge.again(),
            labelMedium = labelMedium.again(),
            labelSmall = labelSmall.again(),
        )
    }

private class ComposeTranslationSession(
    val snapshot: TranslationSnapshot,
    val fallbackLookup: (String) -> String,
) : (String) -> String {
    override fun invoke(english: String): String {
        if (english.isEmpty() || snapshot.language == "en") return english
        return TranslateRules.resolveTranslation(english, snapshot.words) ?: fallbackLookup(english)
    }
}

private val DefaultTranslationSession =
    ComposeTranslationSession(
        snapshot = TranslationSnapshot(),
        fallbackLookup = { it },
    )

private val LocalTranslationSession = compositionLocalOf { DefaultTranslationSession }

@Composable internal fun currentTranslationSnapshot(): TranslationSnapshot = LocalTranslationSession.current.snapshot

@Composable internal fun currentTranslator(): (String) -> String = LocalTranslationSession.current

@Composable fun tr(english: String): String = LocalTranslationSession.current(english)

@Composable
fun SantiagoTheme(
    language: String = "en",
    dark: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current.applicationContext
    val engine = remember(context) { AppLocalization.initialize(context, language) }
    LaunchedEffect(engine, language) {
        AppLocalization.setLanguage(context, language)
    }
    val snapshot by engine.state.collectAsState()
    // Another typography lays every text out again. Only Android 12 and older lack so many emoji that this is worth it
    // for the text already on the screen; what appears later finds EmojiCompat ready in any case.
    val emojiReady = if (Build.VERSION.SDK_INT >= 33) false else DeferredEmojiCompat.ready.collectAsState().value
    val session =
        remember(snapshot, engine) {
            ComposeTranslationSession(snapshot = snapshot, fallbackLookup = engine::translate)
        }
    val direction = if (isRtlLanguage(language)) LayoutDirection.Rtl else LayoutDirection.Ltr
    val colors = if (dark) DarkSantiagoColors else LightSantiagoColors
    val reducedMotion = rememberSystemReducedMotion()
    CompositionLocalProvider(
        LocalTranslationSession provides session,
        LocalLayoutDirection provides direction,
        LocalSantiagoColors provides colors,
        LocalReducedMotion provides reducedMotion,
    ) {
        MaterialTheme(
            colorScheme = if (dark) Dark else Light,
            typography = if (emojiReady) SantiagoTypographyWithEmoji else SantiagoTypography,
            // One glass registry for the window: the map and its chrome meet in it.
            content = { GlassHost(content) },
        )
    }
}
