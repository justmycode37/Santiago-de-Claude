package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.isStation
import app.omniroute.santiago.search.distanceLabel
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind

/** Coordinate placeholders stay stable in saved journeys and links. Only their display text changes. */
@Composable
internal fun Place.displayName(): String {
    if (kind == PlaceKind.PLACE_KIND_POI) {
        return app.omniroute.santiago.places.localizedPlaceTitle(this, currentTranslationSnapshot().language)
    }
    if (kind != PlaceKind.PLACE_KIND_COORD || id.isNotBlank()) return name
    return when (name) {
        "Your location" -> tr("Your location")
        "Dropped pin" -> tr("Dropped pin")
        "Map centre" -> tr("Map centre")
        "Start of hike" -> tr("Start of hike")
        "End of hike" -> tr("End of hike")
        else -> name
    }
}

@Composable
internal fun ActionIcon(icon: ImageVector, label: String, active: Boolean = false, action: () -> Unit) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val scale =
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.92f),
            animationSpec = SantiagoMotion.springTween(180, isReducedMotion),
            label = "actionIconScale",
        )
    IconButton(
        onClick = action,
        interactionSource = interaction,
        modifier =
            Modifier.graphicsLayer {
                scaleX = scale.value
                scaleY = scale.value
            },
    ) {
        Icon(
            imageVector = icon,
            contentDescription = tr(label),
            tint = if (active) colors.accentInk else LocalContentColor.current,
        )
    }
}

@Composable
internal fun TopBar(
    title: String,
    back: () -> Unit,
    close: Boolean = false,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 4.dp).heightIn(min = 52.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ActionIcon(
            if (close) Icons.Rounded.Close else Icons.AutoMirrored.Rounded.ArrowBack,
            if (close) "Close" else "Back",
            action = back,
        )
        Text(
            title,
            Modifier.weight(1f).padding(end = 8.dp),
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.Bold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        actions()
    }
}

@Composable
internal fun Section(name: String, actions: @Composable RowScope.() -> Unit = {}) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    Row(
        Modifier.fillMaxWidth()
            .padding(start = hPad + 12.dp, end = hPad, top = 22.dp, bottom = 7.dp)
            .heightIn(min = 22.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            tr(name),
            Modifier.weight(1f).semantics { heading() },
            style = MaterialTheme.typography.bodySmall,
            color = colors.barSecondary,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 0.25.sp,
        )
        actions()
    }
}

@Composable
internal fun Muted(text: String, modifier: Modifier = Modifier, lines: Int = Int.MAX_VALUE) {
    Text(
        text,
        modifier,
        style = MaterialTheme.typography.bodySmall,
        color = santiagoColors.barSecondary,
        maxLines = lines,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
internal fun Group(content: @Composable ColumnScope.() -> Unit) {
    val hPad = settingsHorizontalPadding()
    Surface(
        Modifier.fillMaxWidth().padding(horizontal = hPad),
        shape = RoundedCornerShape(20.dp),
        color = santiagoColors.settingsCard,
    ) {
        Column(Modifier.padding(vertical = 2.dp), content = content)
    }
}

@Composable
internal fun Glyph(icon: ImageVector, color: Color = MaterialTheme.colorScheme.primary) {
    val colors = santiagoColors
    val tileColor = if (color == MaterialTheme.colorScheme.primary) colors.userBlue else color
    val tint = colors.iconTintFor(tileColor)
    Box(
        Modifier.size(32.dp).background(tileColor, RoundedCornerShape(9.dp)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, Modifier.size(19.dp), tint = tint)
    }
}

@Composable
internal fun Entry(
    title: String,
    icon: ImageVector? = null,
    detail: String = "",
    onClick: (() -> Unit)? = null,
    end: (@Composable RowScope.() -> Unit)? = null,
) {
    SettingsEntry(
        title = title,
        icon = icon,
        detail = detail,
        onClick = onClick,
        end = end,
    )
}

@Composable
internal fun SettingsEntry(
    title: String,
    icon: ImageVector? = null,
    iconColor: Color = santiagoColors.userBlue,
    detail: String = "",
    value: String? = null,
    onClick: (() -> Unit)? = null,
    end: (@Composable RowScope.() -> Unit)? = null,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg =
        animateColorAsState(
            targetValue = if (pressed && onClick != null) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "entryBg",
        )
    Row(
        Modifier.fillMaxWidth()
            .drawBehind { drawRect(bg.value) }
            .then(
                if (onClick != null)
                    Modifier.clickable(
                        role = Role.Button,
                        interactionSource = interaction,
                        indication = null,
                        onClick = onClick,
                    )
                else Modifier,
            )
            .heightIn(min = 56.dp)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (icon != null) Glyph(icon, iconColor)
        Column(Modifier.weight(1f).padding(vertical = 2.dp)) {
            Text(
                title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Normal,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (detail.isNotBlank()) Muted(detail, Modifier.padding(top = 1.dp), lines = 3)
        }
        if (end != null) {
            end()
        } else if (onClick != null) {
            if (!value.isNullOrBlank()) {
                Text(
                    value,
                    modifier = Modifier.widthIn(max = 150.dp),
                    style = MaterialTheme.typography.bodyLarge,
                    color = colors.barSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Icon(
                Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                null,
                tint = colors.barSecondary.copy(alpha = 0.7f),
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

@Composable
internal fun Toggle(
    title: String,
    enabled: Boolean,
    detail: String = "",
    icon: ImageVector? = null,
    onChange: (Boolean) -> Unit,
) {
    SettingsToggle(
        title = title,
        enabled = enabled,
        detail = detail,
        icon = icon,
        onChange = onChange,
    )
}

@Composable
internal fun SettingsToggle(
    title: String,
    enabled: Boolean,
    detail: String = "",
    icon: ImageVector? = null,
    iconColor: Color = santiagoColors.userBlue,
    switchEnabled: Boolean = true,
    onChange: (Boolean) -> Unit,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg =
        animateColorAsState(
            targetValue = if (pressed && switchEnabled) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "toggleBg",
        )
    Row(
        Modifier.fillMaxWidth()
            .drawBehind { drawRect(bg.value) }
            .toggleable(
                value = enabled,
                enabled = switchEnabled,
                role = Role.Switch,
                interactionSource = interaction,
                indication = null,
                onValueChange = onChange,
            )
            .heightIn(min = 56.dp)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (icon != null) Glyph(icon, iconColor)
        Column(Modifier.weight(1f).padding(vertical = 2.dp)) {
            Text(
                tr(title),
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Normal,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (detail.isNotBlank()) Muted(tr(detail), Modifier.padding(top = 1.dp), lines = 3)
        }
        SantiagoSwitch(
            checked = enabled,
            onCheckedChange = null,
            enabled = switchEnabled,
            pressed = pressed,
        )
    }
}

@Composable
internal fun Notice(message: String, link: String? = null, onClick: () -> Unit = {}) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Muted(tr(message))
        if (link != null) {
            TextButton(onClick = onClick) {
                Text(tr(link), color = santiagoColors.accentInk)
            }
        }
    }
}

@Composable
internal fun Pending(message: String) {
    Row(
        Modifier.fillMaxWidth().padding(20.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        CircularProgressIndicator(
            Modifier.size(22.dp),
            strokeWidth = 2.dp,
            color = santiagoColors.userBlue,
        )
        Muted(tr(message))
    }
}

internal fun placeIcon(place: Place): ImageVector =
    when {
        place.isStation ->
            when (place.modesList.firstOrNull()) {
                Mode.MODE_BUS -> Icons.Rounded.DirectionsBus
                Mode.MODE_TRAM -> Icons.Rounded.Tram
                Mode.MODE_BOAT -> Icons.Rounded.DirectionsBoat
                else -> Icons.Rounded.Train
            }
        else -> categoryIcon(place.icon)
    }

internal fun categoryIcon(category: String): ImageVector =
    with(Icons.Rounded) {
        when (category.lowercase().removeSuffix("s")) {
            "restaurant",
            "food",
            "fast_food" -> Restaurant
            "cafe",
            "café",
            "coffee" -> LocalCafe
            "bakery",
            "bakerie" -> BakeryDining
            "bar",
            "pub" -> LocalBar
            "supermarket",
            "shop",
            "grocerie" -> ShoppingCart
            "hospital",
            "clinic",
            "health",
            "doctor" -> LocalHospital
            "pharmacie",
            "pharmacy" -> LocalPharmacy
            "drinking water",
            "water" -> WaterDrop
            "toilet",
            "wc" -> Wc
            "atm",
            "cash" -> LocalAtm
            "bank" -> AccountBalance
            "hotel",
            "hostel" -> Hotel
            "park",
            "nature" -> Park
            "museum" -> Museum
            "library",
            "librarie" -> LocalLibrary
            "university",
            "school" -> School
            "playground" -> ChildFriendly
            "post office",
            "post" -> LocalPostOffice
            "parking",
            "car park" -> LocalParking
            "address",
            "home" -> Home
            "cinema" -> LocalMovies
            "fuel",
            "petrol station" -> LocalGasStation
            "swimming pool" -> Pool
            "station" -> Train
            "airport" -> Flight
            "sport",
            "gym" -> FitnessCenter
            else -> Place
        }
    }

@Composable
internal fun PlaceRow(
    place: Place,
    choose: () -> Unit,
    inspect: (() -> Unit)? = null,
    alias: String? = null,
    icon: ImageVector = placeIcon(place),
) {
    val description = buildList {
        if (alias != null && alias != place.name) add(place.name)
        if (place.detail.isNotBlank() && place.detail != place.name) add(place.detail)
        if (place.hasDistM()) add(distanceLabel(place.distM))
    }
        .joinToString(" · ")
    Entry(alias ?: place.displayName(), icon, description, choose) {
        if (inspect != null)
            ActionIcon(
                if (place.isStation) Icons.Rounded.DepartureBoard else Icons.Rounded.Info,
                if (place.isStation) "Departures" else "Details",
                true,
                inspect,
            )
    }
}

internal fun addonIcon(id: String): ImageVector =
    with(Icons.Rounded) {
        when (id) {
            "ar" -> ViewInAr
            "station-3d" -> Apartment
            "events" -> Event
            "places" -> Explore
            "hiking" -> Hiking
            "ski" -> DownhillSkiing
            "mtb" -> DirectionsBike
            "fares" -> ConfirmationNumber
            else -> Extension
        }
    }
