package app.omniroute.santiago.ui

import android.app.UiModeManager
import android.content.Context
import android.os.Build
import android.provider.Settings as SystemSettings

/** `UiModeManager.getContrast()` reports 0.0 (standard), 0.5 (medium) or 1.0 (high). */
private const val HIGH_CONTRAST_THRESHOLD = 0.5f

private const val SECURE_HIGH_TEXT_CONTRAST = "high_text_contrast_enabled"

/** Whether Android's high contrast text or, from Android 14 on, a raised contrast level is switched on. */
internal fun readSystemHighContrast(context: Context): Boolean {
    val highTextContrast = runCatching {
        SystemSettings.Secure.getInt(context.contentResolver, SECURE_HIGH_TEXT_CONTRAST, 0) == 1
    }
        .getOrDefault(false)
    if (highTextContrast) return true
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
    val contrast = runCatching { context.getSystemService(UiModeManager::class.java)?.contrast ?: 0f }.getOrDefault(0f)
    return contrast >= HIGH_CONTRAST_THRESHOLD
}
