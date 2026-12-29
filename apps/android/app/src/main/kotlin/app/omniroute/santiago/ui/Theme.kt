package app.omniroute.santiago.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.api.LineStyle
import app.omniroute.santiago.api.PlatformLabel
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.data.ThemePreference

object SantiagoColors {
    val SwissRed = Color(0xFFD61F26)
    val SwissRedDark = Color(0xFFFF6B6B)
    val LiveGreen = Color(0xFF1B8A5A)
    val LiveGreenDark = Color(0xFF4CD996)
    val DelayAmber = Color(0xFFC25E00)
    val DelayAmberDark = Color(0xFFFFB259)
    val CancelledRed = Color(0xFFB3261E)
    val CancelledRedDark = Color(0xFFF2B8B5)
    val WalkBlue = Color(0xFF3E6B94)
}

private val LightColors =
    lightColorScheme(
        primary = SantiagoColors.SwissRed,
        onPrimary = Color.White,
        primaryContainer = Color(0xFFFFDAD6),
        onPrimaryContainer = Color(0xFF410002),
        secondary = Color(0xFF3B536E),
        onSecondary = Color.White,
        secondaryContainer = Color(0xFFD7E3F3),
        onSecondaryContainer = Color(0xFF102033),
        tertiary = SantiagoColors.LiveGreen,
        onTertiary = Color.White,
        background = Color(0xFFF7F8FA),
        onBackground = Color(0xFF15181E),
        surface = Color(0xFFFFFFFF),
        onSurface = Color(0xFF15181E),
        surfaceVariant = Color(0xFFEBEEF2),
        onSurfaceVariant = Color(0xFF4A5260),
        outline = Color(0xFFCFD6DF),
        outlineVariant = Color(0xFFE2E6EC),
        error = SantiagoColors.CancelledRed,
        onError = Color.White,
    )

private val DarkColors =
    darkColorScheme(
        primary = SantiagoColors.SwissRedDark,
        onPrimary = Color(0xFF5C0A0C),
        primaryContainer = Color(0xFF8C141A),
        onPrimaryContainer = Color(0xFFFFDAD6),
        secondary = Color(0xFFAEC7E6),
        onSecondary = Color(0xFF162B42),
        secondaryContainer = Color(0xFF283E57),
        onSecondaryContainer = Color(0xFFD7E3F3),
        tertiary = SantiagoColors.LiveGreenDark,
        onTertiary = Color(0xFF003822),
        background = Color(0xFF13161B),
        onBackground = Color(0xFFECEFF4),
        surface = Color(0xFF1B1F26),
        onSurface = Color(0xFFECEFF4),
        surfaceVariant = Color(0xFF272C35),
        onSurfaceVariant = Color(0xFFB5BDC9),
        outline = Color(0xFF3D4452),
        outlineVariant = Color(0xFF2E3440),
        error = SantiagoColors.CancelledRedDark,
        onError = Color(0xFF601410),
    )

private val SantiagoTypography =
    Typography(
        titleLarge = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.SemiBold, lineHeight = 26.sp),
        titleMedium = TextStyle(fontSize = 16.sp, fontWeight = FontWeight.SemiBold, lineHeight = 22.sp),
        titleSmall = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.SemiBold, lineHeight = 20.sp),
        bodyLarge = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.Normal, lineHeight = 21.sp),
        bodyMedium = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Normal, lineHeight = 19.sp),
        bodySmall = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Normal, lineHeight = 16.sp),
        labelLarge = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold, lineHeight = 18.sp),
        labelMedium = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium, lineHeight = 16.sp),
        labelSmall = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.Medium, lineHeight = 14.sp),
    )

@Composable
fun SantiagoTheme(
    preference: ThemePreference = ThemePreference.SYSTEM,
    content: @Composable () -> Unit,
) {
    val dark =
        when (preference) {
            ThemePreference.SYSTEM -> isSystemInDarkTheme()
            ThemePreference.LIGHT -> false
            ThemePreference.DARK -> true
        }
    MaterialTheme(
        colorScheme = if (dark) DarkColors else LightColors,
        typography = SantiagoTypography,
        content = content,
    )
}

@Composable
fun LineBadge(
    label: String,
    style: LineStyle,
    modifier: Modifier = Modifier,
    cancelled: Boolean = false,
) {
    val bg = if (cancelled) MaterialTheme.colorScheme.errorContainer else Color(style.backgroundArgb)
    val fg = if (cancelled) MaterialTheme.colorScheme.onErrorContainer else Color(style.foregroundArgb)
    val needsBorder = !cancelled && (style.backgroundRgb and 0xFFFFFF) == 0xFFFFFF

    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(6.dp),
        color = bg,
        border = if (needsBorder) BorderStroke(1.dp, MaterialTheme.colorScheme.outline) else null,
    ) {
        Text(
            text = label.ifBlank { "•" },
            color = fg,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp),
        )
    }
}

@Composable
fun PlatformBadge(
    platform: PlatformLabel,
    modifier: Modifier = Modifier,
) {
    val bg =
        if (platform.changed) {
            MaterialTheme.colorScheme.errorContainer
        } else {
            MaterialTheme.colorScheme.surfaceVariant
        }
    val fg =
        if (platform.changed) {
            MaterialTheme.colorScheme.onErrorContainer
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        }

    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(6.dp),
        color = bg,
    ) {
        Text(
            text = platform.text,
            color = fg,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

@Composable
fun DelayBadge(
    delayMinutes: Int,
    modifier: Modifier = Modifier,
) {
    if (delayMinutes == 0) return
    val isDark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val tint =
        when {
            delayMinutes >= 5 -> MaterialTheme.colorScheme.error
            delayMinutes > 0 -> if (isDark) SantiagoColors.DelayAmberDark else SantiagoColors.DelayAmber
            else -> if (isDark) SantiagoColors.LiveGreenDark else SantiagoColors.LiveGreen
        }
    Text(
        text = SwissFormat.formatDelay(delayMinutes),
        color = tint,
        style = MaterialTheme.typography.labelMedium,
        fontWeight = FontWeight.Bold,
        modifier = modifier,
    )
}

@Composable
fun StatusPill(
    text: String,
    containerColor: Color,
    contentColor: Color,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier =
            modifier.background(containerColor, RoundedCornerShape(999.dp)).padding(horizontal = 8.dp, vertical = 3.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = contentColor,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}

@Composable
fun SectionHeader(
    title: String,
    modifier: Modifier = Modifier,
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier = modifier.padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        trailing?.invoke()
    }
}
