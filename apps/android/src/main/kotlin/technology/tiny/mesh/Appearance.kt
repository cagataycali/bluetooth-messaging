package technology.tiny.mesh

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/** Save the choice, never the phone's current night mode. */
internal enum class Appearance(val label: String) {
    SYSTEM("System"), LIGHT("Light"), DARK("Dark");

    fun dark(systemDark: Boolean) = when (this) {
        SYSTEM -> systemDark
        LIGHT -> false
        DARK -> true
    }

    companion object {
        fun stored(value: String?) = entries.firstOrNull { it.name == value } ?: SYSTEM
    }
}

@Composable
internal fun AppearancePicker(selected: Appearance, choose: (Appearance) -> Unit) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Appearance", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall, color = colors.primary)
        BoxWithConstraints(Modifier.fillMaxWidth().selectableGroup()) {
            val rows = maxWidth < 268.dp * LocalDensity.current.fontScale
            @Composable fun option(choice: Appearance, modifier: Modifier) {
                val active = choice == selected
                val shape = RoundedCornerShape(16.dp)
                val button = modifier.clip(shape)
                    .background(if (active) colors.primaryContainer else colors.surfaceContainerLow)
                    .border(if (active) 2.dp else 1.dp, if (active) colors.primary else colors.outlineVariant, shape)
                    .selectable(active, role = Role.RadioButton) { choose(choice) }
                    .padding(horizontal = if (rows) 14.dp else 4.dp, vertical = 12.dp)
                @Composable fun mark() {
                    Icon(if (active) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked, null,
                        Modifier.size(18.dp), tint = if (active) colors.primary else colors.outline)
                }
                @Composable fun label(mod: Modifier = Modifier) {
                    Text(choice.label, mod, style = MaterialTheme.typography.labelLarge,
                        color = if (active) colors.onPrimaryContainer else colors.onSurface)
                }
                if (rows) {
                    Row(button, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        ChatSample(choice)
                        label(Modifier.weight(1f))
                        mark()
                    }
                } else {
                    Column(button, Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
                        ChatSample(choice)
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            mark()
                            label()
                        }
                    }
                }
            }
            if (rows) Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                for (choice in Appearance.entries) option(choice, Modifier.fillMaxWidth())
            } else Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (choice in Appearance.entries) option(choice, Modifier.weight(1f))
            }
        }
        Text("System follows your phone’s appearance.", style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
}

/** A miniature incoming and outgoing message. System previews both palettes. */
@Composable
private fun ChatSample(choice: Appearance) {
    val shape = RoundedCornerShape(10.dp)
    Canvas(Modifier.size(64.dp, 42.dp).clip(shape).border(1.dp, MaterialTheme.colorScheme.outlineVariant, shape)) {
        val split = when (choice) {
            Appearance.SYSTEM -> size.width / 2
            Appearance.LIGHT -> size.width
            Appearance.DARK -> 0f
        }
        fun drawChat(dark: Boolean) {
            val colors = meshPalette(dark)
            drawRect(colors.surface)
            val radius = CornerRadius(6.dp.toPx())
            drawCircle(colors.primary, 4.dp.toPx(), Offset(11.dp.toPx(), 13.dp.toPx()))
            drawRoundRect(colors.surfaceContainerHighest, Offset(18.dp.toPx(), 7.dp.toPx()), Size(26.dp.toPx(), 12.dp.toPx()), radius)
            drawRoundRect(colors.primary, Offset(23.dp.toPx(), 23.dp.toPx()), Size(34.dp.toPx(), 12.dp.toPx()), radius)
        }
        if (split > 0) clipRect(right = split) { drawChat(false) }
        if (split < size.width) clipRect(left = split) { drawChat(true) }
    }
}
