package app.omniroute.santiago.sports

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr

/** `#rrggbb` as a colour; grey for anything else. */
internal fun hexColor(hex: String): Color {
    val v = hex.removePrefix("#").toLongOrNull(16) ?: return Color.Gray
    return Color(0xFF000000L or v)
}

/** Whether the app is drawn dark now (its theme's surface). */
@Composable
internal fun isDark(): Boolean = MaterialTheme.colorScheme.surface.luminance() < .5f

@Composable
internal fun Dot(hex: String, modifier: Modifier = Modifier, size: Int = 12) {
    Box(modifier.size(size.dp).background(hexColor(hex), CircleShape))
}

/** The grip a sheet is dragged by. */
@Composable
internal fun Grip(onDelta: (Float) -> Unit, onStop: (Float) -> Unit, onTap: () -> Unit) {
    val label = tr("Resize")
    Box(
        Modifier.fillMaxWidth().height(32.dp)
            .draggable(rememberDraggableState(onDelta), Orientation.Vertical, onDragStopped = { v -> onStop(v) })
            .clickable(onClick = onTap)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.width(40.dp).height(4.dp).background(MaterialTheme.colorScheme.outline.copy(alpha = .6f), CircleShape))
    }
}

@Composable
internal fun SearchField(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        modifier = modifier.fillMaxWidth(),
        singleLine = true,
        shape = RoundedCornerShape(14.dp),
        placeholder = { Text(placeholder) },
        leadingIcon = { Icon(Icons.Rounded.Search, null) },
        trailingIcon = {
            if (value.isNotEmpty()) IconButton(onClick = { onChange("") }) { Icon(Icons.Rounded.Close, tr("Clear")) }
        },
    )
}

/** A row of chips: scrolls sideways, never wraps, so the sheet keeps its height. */
@Composable
internal fun <T> ChipRow(items: List<T>, modifier: Modifier = Modifier, chip: @Composable (T) -> Unit) {
    LazyRow(modifier, contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        items(items) { chip(it) }
    }
}

@Composable
internal fun Loading(label: String) {
    Row(Modifier.fillMaxWidth().padding(24.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.5.dp)
        Text(label, Modifier.padding(start = 12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
internal fun Failure(message: String, retry: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (retry != null) Button(onClick = retry, modifier = Modifier.padding(top = 12.dp)) { Text(tr("Try again")) }
    }
}

/** Two lines of text, the second smaller and muted. */
@Composable
internal fun TwoLines(title: String, subtitle: String, modifier: Modifier = Modifier) {
    Column(modifier) {
        Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (subtitle.isNotEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}
