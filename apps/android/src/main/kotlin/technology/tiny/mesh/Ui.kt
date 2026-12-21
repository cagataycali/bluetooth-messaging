package technology.tiny.mesh

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.Window
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.SignalCellularAlt
import androidx.compose.material.icons.rounded.SignalCellularAlt1Bar
import androidx.compose.material.icons.rounded.SignalCellularAlt2Bar
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

val LocalModel = staticCompositionLocalOf<AppModel> { error("no model") }

private val Light = lightColorScheme(
    primary = Color(0xFF0F6B73), onPrimary = Color.White, primaryContainer = Color(0xFFCFE9EA), onPrimaryContainer = Color(0xFF00363B),
    secondary = Color(0xFF4A6365), onSecondary = Color.White, secondaryContainer = Color(0xFFDCE9EA), onSecondaryContainer = Color(0xFF1C3537),
    background = Color(0xFFFAFBFB), onBackground = Color(0xFF181C1D), surface = Color(0xFFFAFBFB), onSurface = Color(0xFF181C1D),
    surfaceVariant = Color(0xFFE3E9E9), onSurfaceVariant = Color(0xFF505B5C), outline = Color(0xFF74807F), outlineVariant = Color(0xFFCBD4D4),
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFF3F6F6), surfaceContainer = Color(0xFFEEF2F2),
    surfaceContainerHigh = Color(0xFFE8EDED), surfaceContainerHighest = Color(0xFFE2E8E8),
)
private val Dark = darkColorScheme(
    primary = Color(0xFF4DC2C2), onPrimary = Color(0xFF00302F), primaryContainer = Color(0xFF0E4A4F), onPrimaryContainer = Color(0xFFBDEBEA),
    secondary = Color(0xFFB1CBCC), onSecondary = Color(0xFF1C3537), secondaryContainer = Color(0xFF27393B), onSecondaryContainer = Color(0xFFCFE4E5),
    background = Color(0xFF101415), onBackground = Color(0xFFE1E5E5), surface = Color(0xFF101415), onSurface = Color(0xFFE1E5E5),
    surfaceVariant = Color(0xFF333B3C), onSurfaceVariant = Color(0xFFA9B5B6), outline = Color(0xFF7E8A8B), outlineVariant = Color(0xFF3A4344),
    surfaceContainerLowest = Color(0xFF0B0F10), surfaceContainerLow = Color(0xFF171C1D), surfaceContainer = Color(0xFF1B2122),
    surfaceContainerHigh = Color(0xFF232A2B), surfaceContainerHighest = Color(0xFF2D3536),
)
internal fun meshPalette(dark: Boolean) = if (dark) Dark else Light
internal val meshDark: Boolean @Composable get() = LocalModel.current.appearance.dark(isSystemInDarkTheme())
val Warning: Color @Composable get() = if (meshDark) Color(0xFFFFB86B) else Color(0xFF9A5200)
/** In range, and safe. */
val InRange: Color @Composable get() = if (meshDark) Color(0xFF5CCB8A) else Color(0xFF1E7A45)

// Keep the normal layout direction for navigation. A message, a name, or
// a count followed by English words may read in the opposite direction.
private fun TextStyle.byContent() = copy(textDirection = TextDirection.Content)
private val meshType = Typography().run {
    copy(
        headlineLarge = headlineLarge.byContent(), headlineMedium = headlineMedium.byContent(), headlineSmall = headlineSmall.byContent(),
        titleLarge = titleLarge.byContent(), titleMedium = titleMedium.byContent(), titleSmall = titleSmall.byContent(),
        bodyLarge = bodyLarge.byContent(), bodyMedium = bodyMedium.byContent(), bodySmall = bodySmall.byContent(),
        labelLarge = labelLarge.byContent(), labelMedium = labelMedium.byContent(), labelSmall = labelSmall.byContent(),
    )
}

@Composable
fun MeshTheme(content: @Composable () -> Unit) =
    MaterialTheme(meshPalette(meshDark), typography = meshType, content = content)

/** The app draws its own background under both bars, including on a three-button phone. */
internal fun Window.meshBars(dark: Boolean) {
    isNavigationBarContrastEnforced = false
    WindowCompat.getInsetsController(this, decorView).apply {
        isAppearanceLightStatusBars = !dark
        isAppearanceLightNavigationBars = !dark
    }
}

/** Keep status icons off the photo or video, even when zooming into a white image. */
@Composable
internal fun MediaDialog(close: () -> Unit, content: @Composable BoxScope.() -> Unit) {
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        SideEffect { window?.meshBars(dark = true) }
        Box(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding().clipToBounds(), Alignment.Center, content = content)
    }
}

@Composable
internal fun MediaButton(icon: ImageVector, label: String, modifier: Modifier = Modifier, action: () -> Unit) {
    IconButton(action, modifier) {
        Icon(icon, label, Modifier.background(Color.Black.copy(alpha = .60f), CircleShape).padding(8.dp), tint = Color.White)
    }
}

/** Large text stops growing here, for places of a fixed size that would cut it off. Never for what people write or need to read. */
@Composable
fun Limited(most: Float, content: @Composable () -> Unit) {
    val d = LocalDensity.current
    CompositionLocalProvider(LocalDensity provides Density(d.density, minOf(d.fontScale, most)), content = content)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Page(
    title: String, subtitle: String? = null, actions: @Composable () -> Unit = {}, bottom: @Composable () -> Unit = {},
    content: @Composable (PaddingValues) -> Unit,
) {
    val model = LocalModel.current
    Scaffold(
        topBar = {
            CenterAlignedTopAppBar(
                title = {
                    Limited(1.3f) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                            if (subtitle != null) Text(subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                },
                navigationIcon = { IconButton(model::back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") } },
                actions = { actions() },
            )
        },
        bottomBar = bottom, content = content,
    )
}

/** Three connected nodes: the app's mark. */
@Composable
fun MeshMark(modifier: Modifier) {
    val c = MaterialTheme.colorScheme.primary
    Canvas(modifier) {
        val p = listOf(Offset(.2f, .74f), Offset(.5f, .2f), Offset(.82f, .66f)).map { Offset(it.x * size.width, it.y * size.height) }
        val line = Path().apply { moveTo(p[0].x, p[0].y); lineTo(p[1].x, p[1].y); lineTo(p[2].x, p[2].y) }
        drawPath(line, c, style = Stroke(size.width * .07f, cap = StrokeCap.Round, join = StrokeJoin.Round))
        p.forEachIndexed { i, o -> drawCircle(c, size.width * if (i == 1) .15f else .12f, o) }
    }
}

@Composable
fun Avatar(name: String, id: String, size: Dp, inRange: Boolean = false) = Box(Modifier.size(size).clearAndSetSemantics {}) {
    val color = if (id == Conversation.PUBLIC) MaterialTheme.colorScheme.primary
    else Color.hsv((id.take(4).toIntOrNull(16) ?: 0) / 65536f * 360f, .5f, .46f)
    Box(Modifier.size(size).background(color, CircleShape), Alignment.Center) {
        if (id == Conversation.PUBLIC) Icon(Icons.Rounded.Groups, null, Modifier.size(size * .56f), MaterialTheme.colorScheme.onPrimary)
        else Limited(1f) { Text(name.split(' ').filter { it.isNotEmpty() }.take(2).joinToString("") { it.take(it.offsetByCodePoints(0, 1)) }.uppercase(),
            color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = (size.value * .36f).sp, maxLines = 1) }
    }
    if (inRange) Box(Modifier.align(Alignment.BottomEnd).size(size * .29f).background(MaterialTheme.colorScheme.surface, CircleShape), Alignment.Center) {
        Box(Modifier.size(size * .21f).background(InRange, CircleShape))
    }
}

/** [bars] from 1 to 4. */
@Composable
fun SignalBars(bars: Int) {
    val words = listOf("Far away", "In the area", "Close", "Very close")[bars - 1]
    val icon = when (bars) { 1 -> Icons.Rounded.SignalCellularAlt1Bar; 2 -> Icons.Rounded.SignalCellularAlt2Bar; else -> Icons.Rounded.SignalCellularAlt }
    Icon(icon, "Signal: $words", tint = if (bars == 3) MaterialTheme.colorScheme.primary.copy(alpha = .75f) else MaterialTheme.colorScheme.primary)
}

/**
 * Returns a function that runs its argument once we hold [permission], asking the user if necessary.
 * After a refusal a dialog says what it would be good for and leads to the settings.
 */
@Composable
fun rememberPermission(permission: String, why: String): (() -> Unit) -> Unit {
    val context = LocalContext.current
    var then by remember { mutableStateOf<(() -> Unit)?>(null) }
    var refused by remember { mutableStateOf(false) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r ->
        // An approximate location is better than none.
        if (r.values.any { it }) then?.invoke() else refused = true
        then = null
    }
    if (refused) Refused(why) { refused = false }
    return { action ->
        if (context.granted(permission)) action() else {
            then = action
            ask.launch(if (permission == Manifest.permission.ACCESS_FINE_LOCATION) arrayOf(permission, Manifest.permission.ACCESS_COARSE_LOCATION) else arrayOf(permission))
        }
    }
}

@Composable
fun Refused(why: String, done: () -> Unit) {
    val context = LocalContext.current
    AlertDialog(onDismissRequest = done, title = { Text("Permission needed") }, text = { Text(why) },
        confirmButton = { TextButton({ done(); context.openSettings() }) { Text("Open settings") } },
        dismissButton = { TextButton(done) { Text("Not now") } })
}
fun Context.openSettings() = startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
