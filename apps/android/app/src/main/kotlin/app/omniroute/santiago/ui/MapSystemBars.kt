package app.omniroute.santiago.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsBottomHeight
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/** Keep the clock and gesture handle legible without changing the renderer's projection or tap origin. */
@Composable
internal fun BoxScope.MapSystemBars() {
    val barColor = santiagoColors.pageBg
    // The full-screen terrain and station dialogs have their own window. Their
    // system icons otherwise follow Android's theme even when the app overrides it.
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window
    val dark = santiagoColors.isDark
    if (window != null)
        LaunchedEffect(window, dark) {
            WindowCompat.getInsetsController(window, window.decorView).apply {
                isAppearanceLightStatusBars = !dark
                isAppearanceLightNavigationBars = !dark
            }
        }
    Spacer(
        Modifier.align(Alignment.TopCenter)
            .fillMaxWidth()
            .windowInsetsTopHeight(WindowInsets.statusBars)
            .background(barColor),
    )
    Spacer(
        Modifier.align(Alignment.BottomCenter)
            .fillMaxWidth()
            .windowInsetsBottomHeight(WindowInsets.navigationBars)
            .background(barColor),
    )
}
