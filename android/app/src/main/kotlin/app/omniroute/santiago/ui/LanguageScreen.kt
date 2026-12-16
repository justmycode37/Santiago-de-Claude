package app.omniroute.santiago.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Translate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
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

    val catalog by produceState(DEFAULT_LANGUAGES, engine) {
        value = withContext(Dispatchers.IO) { engine.languageCatalog() }
    }

    val configuration = LocalConfiguration.current
    val deviceTags = remember(configuration) {
        val locales = configuration.locales
        (0 until locales.size()).map { locales[it].toLanguageTag() }
    }

    val activeCode = remember(rawSelected, catalog) {
        resolveLanguageCode(rawSelected, catalog.keys) ?: rawSelected
    }
    val allEntries = remember(catalog, activeCode) {
        buildLanguageEntries(catalog, activeCode)
    }
    val byCode = remember(allEntries) { allEntries.associateBy { it.code } }

    val activeEntry = byCode[activeCode] ?: remember(activeCode, catalog) {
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
    val suggestedCodes = remember(catalog, activeCode, deviceTags) {
        suggestedLanguageCodes(catalog, activeCode, deviceTags)
    }

    val bundledOrdered = remember(allEntries, suggestedCodes, foldedQuery) {
        val baseOrder = (suggestedCodes.filter { it in BUNDLED_LANGUAGES } + BUNDLED_LANGUAGES).distinct()
            .mapNotNull { byCode[it] }
        if (foldedQuery.isEmpty()) baseOrder else baseOrder.filter { it.searchKey.contains(foldedQuery) }
    }

    val suggestedNonBundled = remember(byCode, suggestedCodes, foldedQuery) {
        if (foldedQuery.isNotEmpty()) emptyList()
        else suggestedCodes.filter { it !in BUNDLED_LANGUAGES }.mapNotNull { byCode[it] }
    }

    val nonBundledMatches = remember(allEntries, foldedQuery) {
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

    Column(modifier.fillMaxSize()) {
        TopBar(tr("Language"), { model.back() })

        OutlinedTextField(
            value = query,
            onValueChange = { query = it.take(80) },
            singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
            placeholder = { Text(tr("Search languages"), maxLines = 1, overflow = TextOverflow.Ellipsis) },
            leadingIcon = { Icon(Icons.Rounded.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty()) {
                    IconButton(onClick = { query = "" }) {
                        Icon(Icons.Rounded.Close, tr("Clear"))
                    }
                }
            },
            shape = RoundedCornerShape(16.dp),
        )

        LazyColumn(
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(bottom = 24.dp),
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
                if (snapshot.failed && !activeEntry.bundled && snapshot.optIn) {
                    item(key = "offline-notice") {
                        Notice(MACHINE_TRANSLATION_UNREACHABLE)
                    }
                }
            }

            if (bundledOrdered.isNotEmpty()) {
                item(key = "bundled-head") { Section("Included offline") }
                item(key = "bundled-group") {
                    Group {
                        bundledOrdered.forEachIndexed { index, entry ->
                            if (index > 0) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(horizontal = 14.dp),
                                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
                                )
                            }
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
                    Spacer(Modifier.height(10.dp))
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
                            if (index > 0) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(horizontal = 14.dp),
                                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
                                )
                            }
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
                    val shape = when {
                        nonBundledMatches.size == 1 -> RoundedCornerShape(19.dp)
                        index == 0 -> RoundedCornerShape(topStart = 19.dp, topEnd = 19.dp)
                        index == nonBundledMatches.lastIndex -> RoundedCornerShape(bottomStart = 19.dp, bottomEnd = 19.dp)
                        else -> RoundedCornerShape(0.dp)
                    }
                    Surface(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                        shape = shape,
                        color = MaterialTheme.colorScheme.surface,
                    ) {
                        Column {
                            if (index > 0) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(horizontal = 14.dp),
                                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
                                )
                            }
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

    pendingNonBundled?.let { target ->
        val languageTitle = if (foldLanguageSearch(target.selfName) != foldLanguageSearch(target.localizedName)) {
            "${target.localizedName} (${target.selfName})"
        } else {
            target.selfName
        }
        AlertDialog(
            onDismissRequest = { pendingNonBundled = null },
            icon = { Icon(Icons.Rounded.Translate, null, tint = MaterialTheme.colorScheme.primary) },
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
                    Text(tr("Use Google Translate"), fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingNonBundled = null }) {
                    Text(tr("Cancel"))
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
    val primaryTitle = if (foldLanguageSearch(entry.selfName) != foldLanguageSearch(entry.localizedName)) {
        "${entry.selfName} · ${entry.localizedName}"
    } else {
        entry.selfName
    }
    val statusDetail = when {
        entry.bundled -> tr("Included in the app · works offline")
        optedIn -> tr("Static UI labels via Google Translate · cached on this device")
        else -> tr("Google Translate is off · showing English")
    }
    Group {
        Entry(
            title = primaryTitle,
            icon = Icons.Rounded.Translate,
            detail = statusDetail,
        ) {
            if (!entry.bundled && !optedIn) {
                FilledTonalButton(onClick = onEnableMachineTranslation) {
                    Text(tr("Use Google Translate"))
                }
            } else {
                RadioButton(selected = true, onClick = null)
            }
        }
    }
}

@Composable
private fun MachineTranslationDisclosureCard(
    optedIn: Boolean,
    onTurnOff: () -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
        shape = RoundedCornerShape(19.dp),
        color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.7f),
    ) {
        Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.Info,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSecondaryContainer,
                    modifier = Modifier.padding(top = 2.dp).size(20.dp),
                )
                Text(
                    text = tr(MACHINE_TRANSLATION_DISCLOSURE),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                )
            }
            if (optedIn) {
                TextButton(
                    onClick = onTurnOff,
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                ) {
                    Text(
                        text = tr("Turn off Google Translate"),
                        style = MaterialTheme.typography.labelLarge,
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
    val subtitle = when {
        foldLanguageSearch(entry.selfName) != foldLanguageSearch(entry.localizedName) -> entry.selfName
        foldLanguageSearch(entry.englishName) != foldLanguageSearch(entry.localizedName) -> entry.englishName
        else -> ""
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.RadioButton, onClick = onClick)
            .heightIn(min = 54.dp)
            .padding(horizontal = 14.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = entry.localizedName,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotBlank()) {
                Muted(text = subtitle, lines = 1)
            }
        }
        RadioButton(selected = selected, onClick = null)
    }
}
