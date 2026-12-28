package app.omniroute.santiago.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Translate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.i18n.BUNDLED_LANGUAGES
import app.omniroute.santiago.i18n.DEFAULT_LANGUAGES
import app.omniroute.santiago.i18n.LanguageEntry
import app.omniroute.santiago.i18n.buildLanguageEntries
import app.omniroute.santiago.i18n.foldLanguageSearch
import app.omniroute.santiago.i18n.isBundledLanguage
import app.omniroute.santiago.i18n.isRtlLanguage
import app.omniroute.santiago.i18n.languageDisplayName
import app.omniroute.santiago.i18n.languageSelfName
import app.omniroute.santiago.i18n.resolveLanguageCode
import app.omniroute.santiago.i18n.suggestedLanguageCodes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val MACHINE_TRANSLATION_DISCLOSURE =
    "English, German, French and Italian are included in the app and work offline. " +
        "Other languages translate static app labels with Google Translate and cache them on this device. " +
        "Stop, line and place names and anything you type are never sent."

private const val MACHINE_TRANSLATION_UNREACHABLE =
    "Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself."

@Composable
internal fun LanguageScreen(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current.applicationContext
    val engine = remember(context) { AppLocalization.engine(context) }
    val snapshot = currentTranslationSnapshot()
    val rawSelected = model.settings.language
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()

    val catalog by
        produceState(DEFAULT_LANGUAGES, engine) {
            value = withContext(Dispatchers.IO) { engine.languageCatalog() }
        }

    val configuration = LocalConfiguration.current
    val deviceTags =
        remember(configuration) {
            val locales = configuration.locales
            (0 until locales.size()).map { locales[it].toLanguageTag() }
        }

    val activeCode =
        remember(rawSelected, catalog) {
            resolveLanguageCode(rawSelected, catalog.keys) ?: rawSelected
        }
    val allEntries =
        remember(catalog, activeCode) {
            buildLanguageEntries(catalog, activeCode)
        }
    val byCode = remember(allEntries) { allEntries.associateBy { it.code } }

    val activeEntry =
        byCode[activeCode]
            ?: remember(activeCode, catalog) {
                val localized = languageDisplayName(activeCode, activeCode, catalog)
                val self = languageSelfName(activeCode, catalog)
                LanguageEntry(
                    code = activeCode,
                    englishName = catalog[activeCode] ?: activeCode,
                    localizedName = localized,
                    selfName = self,
                    bundled = isBundledLanguage(activeCode),
                    rtl = isRtlLanguage(activeCode),
                    searchKey = foldLanguageSearch("$activeCode $localized $self"),
                )
            }

    var query by rememberSaveable { mutableStateOf("") }
    var pendingNonBundled by remember { mutableStateOf<LanguageEntry?>(null) }

    val foldedQuery = remember(query) { foldLanguageSearch(query.trim()) }
    val suggestedCodes =
        remember(catalog, activeCode, deviceTags) {
            suggestedLanguageCodes(catalog, activeCode, deviceTags)
        }

    val bundledOrdered =
        remember(allEntries, suggestedCodes, foldedQuery) {
            val baseOrder =
                (suggestedCodes.filter { it in BUNDLED_LANGUAGES } + BUNDLED_LANGUAGES).distinct().mapNotNull {
                    byCode[it]
                }
            if (foldedQuery.isEmpty()) baseOrder else baseOrder.filter { it.searchKey.contains(foldedQuery) }
        }

    val suggestedNonBundled =
        remember(byCode, suggestedCodes, foldedQuery) {
            if (foldedQuery.isNotEmpty()) emptyList()
            else suggestedCodes.filter { it !in BUNDLED_LANGUAGES }.mapNotNull { byCode[it] }
        }

    val nonBundledMatches =
        remember(allEntries, foldedQuery) {
            val pool = allEntries.filter { !it.bundled }
            if (foldedQuery.isEmpty()) pool else pool.filter { it.searchKey.contains(foldedQuery) }
        }

    fun applyLanguageChoice(code: String) {
        model.settings.chooseLanguage(code)
        AppLocalization.setLanguage(context, code)
        model.back()
    }

    fun onLanguageTapped(entry: LanguageEntry) {
        if (entry.bundled || snapshot.optIn) {
            applyLanguageChoice(entry.code)
        } else {
            pendingNonBundled = entry
        }
    }

    Box(
        modifier = modifier.fillMaxSize().background(colors.settingsBg),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 632.dp).fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Language"),
                onBack = { model.back() },
            )

            OutlinedTextField(
                value = query,
                onValueChange = { query = it.take(80) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().padding(horizontal = hPad, vertical = 6.dp),
                placeholder = {
                    Text(
                        tr("Search languages"),
                        color = colors.barSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                leadingIcon = { Icon(Icons.Rounded.Search, null, tint = colors.barSecondary) },
                trailingIcon = {
                    if (query.isNotEmpty()) {
                        IconButton(onClick = { query = "" }) {
                            Icon(Icons.Rounded.Close, tr("Clear"), tint = colors.barSecondary)
                        }
                    }
                },
                shape = RoundedCornerShape(12.dp),
                colors =
                    OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = colors.settingsFill,
                        unfocusedContainerColor = colors.settingsFill,
                        focusedBorderColor = colors.userBlue,
                        unfocusedBorderColor = Color.Transparent,
                        focusedTextColor = colors.barText,
                        unfocusedTextColor = colors.barText,
                        cursorColor = colors.userBlue,
                    ),
            )

            LazyColumn(
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(bottom = 28.dp),
            ) {
                if (foldedQuery.isEmpty()) {
                    item(key = "active-head") { Section("Active language") }
                    item(key = "active-card") {
                        ActiveLanguageCard(
                            entry = activeEntry,
                            optedIn = snapshot.optIn,
                            onEnableMachineTranslation = {
                                AppLocalization.setMachineTranslationOptIn(context, true)
                            },
                        )
                    }
                    item(key = "offline-notice") {
                        AnimatedVisibility(
                            visible = snapshot.failed && !activeEntry.bundled && snapshot.optIn,
                            enter =
                                if (reduced) fadeIn(tween(150))
                                else expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(160)),
                            exit =
                                if (reduced) fadeOut(tween(120))
                                else shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(120)),
                        ) {
                            Notice(MACHINE_TRANSLATION_UNREACHABLE)
                        }
                    }
                }

                if (bundledOrdered.isNotEmpty()) {
                    item(key = "bundled-head") { Section("Included offline") }
                    item(key = "bundled-group") {
                        Group {
                            bundledOrdered.forEachIndexed { index, entry ->
                                if (index > 0) GroupDivider(insetWithIcon = false)
                                LanguageRowContent(
                                    entry = entry,
                                    selected = entry.code == activeCode,
                                    onClick = { onLanguageTapped(entry) },
                                )
                            }
                        }
                    }
                }

                // Disclosure appears strictly before all non-bundled (Google Translate) languages.
                if (suggestedNonBundled.isNotEmpty() || nonBundledMatches.isNotEmpty()) {
                    item(key = "gt-disclosure") {
                        Spacer(Modifier.height(14.dp))
                        MachineTranslationDisclosureCard(
                            optedIn = snapshot.optIn,
                            onTurnOff = {
                                AppLocalization.setMachineTranslationOptIn(context, false)
                                if (!isBundledLanguage(activeCode)) {
                                    model.settings.chooseLanguage("en")
                                    AppLocalization.setLanguage(context, "en")
                                }
                            },
                        )
                    }
                }

                if (suggestedNonBundled.isNotEmpty()) {
                    item(key = "suggested-head") { Section("Suggested") }
                    item(key = "suggested-group") {
                        Group {
                            suggestedNonBundled.forEachIndexed { index, entry ->
                                if (index > 0) GroupDivider(insetWithIcon = false)
                                LanguageRowContent(
                                    entry = entry,
                                    selected = entry.code == activeCode,
                                    onClick = { onLanguageTapped(entry) },
                                )
                            }
                        }
                    }
                }

                if (nonBundledMatches.isNotEmpty()) {
                    item(key = "all-head") {
                        Section(if (foldedQuery.isEmpty()) "Other languages" else "All languages")
                    }
                    itemsIndexed(
                        items = nonBundledMatches,
                        key = { _, entry -> "lang-${entry.code}" },
                    ) { index, entry ->
                        val shape =
                            when {
                                nonBundledMatches.size == 1 -> RoundedCornerShape(20.dp)
                                index == 0 -> RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp)
                                index == nonBundledMatches.lastIndex ->
                                    RoundedCornerShape(bottomStart = 20.dp, bottomEnd = 20.dp)
                                else -> RoundedCornerShape(0.dp)
                            }
                        Surface(
                            modifier = Modifier.fillMaxWidth().padding(horizontal = hPad),
                            shape = shape,
                            color = colors.settingsCard,
                        ) {
                            Column {
                                if (index > 0) GroupDivider(insetWithIcon = false)
                                LanguageRowContent(
                                    entry = entry,
                                    selected = entry.code == activeCode,
                                    onClick = { onLanguageTapped(entry) },
                                )
                            }
                        }
                    }
                }

                if (bundledOrdered.isEmpty() && nonBundledMatches.isEmpty()) {
                    item(key = "empty-search") {
                        Notice("No language found.")
                    }
                }
            }
        }
    }

    pendingNonBundled?.let { target ->
        val languageTitle =
            if (foldLanguageSearch(target.selfName) != foldLanguageSearch(target.localizedName)) {
                "${target.localizedName} (${target.selfName})"
            } else {
                target.selfName
            }
        AlertDialog(
            onDismissRequest = { pendingNonBundled = null },
            icon = { Icon(Icons.Rounded.Translate, null, tint = colors.accentInk) },
            title = { Text(tr("Use Google Translate?")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = languageTitle,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        text = tr(MACHINE_TRANSLATION_DISCLOSURE),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val chosen = target.code
                        pendingNonBundled = null
                        AppLocalization.setMachineTranslationOptIn(context, true)
                        applyLanguageChoice(chosen)
                    },
                ) {
                    Text(tr("Use Google Translate"), color = colors.accentInk, fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingNonBundled = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }
}

@Composable
private fun ActiveLanguageCard(
    entry: LanguageEntry,
    optedIn: Boolean,
    onEnableMachineTranslation: () -> Unit,
) {
    val colors = santiagoColors
    val primaryTitle =
        if (foldLanguageSearch(entry.selfName) != foldLanguageSearch(entry.localizedName)) {
            "${entry.selfName} · ${entry.localizedName}"
        } else {
            entry.selfName
        }
    val statusDetail =
        when {
            entry.bundled -> tr("Included in the app · works offline")
            optedIn -> tr("Static UI labels via Google Translate · cached on this device")
            else -> tr("Google Translate is off · showing English")
        }
    Group {
        SettingsEntry(
            title = primaryTitle,
            icon = Icons.Rounded.Translate,
            iconColor = colors.navy,
            detail = statusDetail,
        ) {
            if (!entry.bundled && !optedIn) {
                FilledTonalButton(
                    onClick = onEnableMachineTranslation,
                    shape = RoundedCornerShape(18.dp),
                    colors =
                        ButtonDefaults.filledTonalButtonColors(
                            containerColor = colors.settingsFill,
                            contentColor = colors.accentInk,
                        ),
                ) {
                    Text(tr("Use Google Translate"), fontWeight = FontWeight.SemiBold)
                }
            } else {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    tint = colors.accentInk,
                    modifier = Modifier.size(22.dp),
                )
            }
        }
    }
}

@Composable
private fun MachineTranslationDisclosureCard(
    optedIn: Boolean,
    onTurnOff: () -> Unit,
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = hPad),
        shape = RoundedCornerShape(20.dp),
        color = colors.settingsCard,
    ) {
        Column(modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp)) {
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Glyph(Icons.Rounded.Info, colors.navy)
                Text(
                    text = tr(MACHINE_TRANSLATION_DISCLOSURE),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    modifier = Modifier.weight(1f),
                )
            }
            if (optedIn) {
                Spacer(Modifier.height(6.dp))
                Row(Modifier.padding(start = 38.dp)) {
                    SantiagoMiniButton(
                        text = tr("Turn off Google Translate"),
                        onClick = onTurnOff,
                    )
                }
            }
        }
    }
}

@Composable
private fun LanguageRowContent(
    entry: LanguageEntry,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "langRowBg",
        )
    val subtitle =
        when {
            foldLanguageSearch(entry.selfName) != foldLanguageSearch(entry.localizedName) -> entry.selfName
            foldLanguageSearch(entry.englishName) != foldLanguageSearch(entry.localizedName) -> entry.englishName
            else -> ""
        }
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .clickable(
                    role = Role.RadioButton,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { this.selected = selected }
                .heightIn(min = 54.dp)
                .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = entry.localizedName,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotBlank()) {
                Muted(text = subtitle, modifier = Modifier.padding(top = 1.dp), lines = 1)
            }
        }
        if (selected) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = colors.accentInk,
                modifier = Modifier.size(22.dp),
            )
        }
    }
}
