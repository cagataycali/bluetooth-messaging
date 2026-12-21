package technology.tiny.mesh

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.LocationOn
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.Place
import technology.tiny.bluetoothmessaging.Position
import kotlin.math.PI
import kotlin.math.asinh
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sinh
import kotlin.math.tan

/** A view of the map: what is in the middle, and how far we are zoomed in (0 shows the world in one tile). */
data class MapPart(val latitude: Double, val longitude: Double, val zoom: Double) {
    /** Web Mercator, as used by the map pictures: the world is a square from 0 to 1. */
    val x get() = (longitude + 180) / 360
    val y get() = mercator(latitude)
    val metresPerTile get() = 40_075_016.7 * cos(Math.toRadians(latitude)) / 2.0.pow(zoom)

    /** Moved by a part of a tile, keeping the poles out of sight. */
    fun moved(dx: Double, dy: Double, by: Double): MapPart {
        val world = 2.0.pow(zoom)
        val nx = (x - dx / world).mod(1.0)
        val ny = (y - dy / world).coerceIn(0.001, 0.999)
        return MapPart(Math.toDegrees(atan(sinh(PI * (1 - 2 * ny)))), nx * 360 - 180, (zoom + ln(by) / ln(2.0)).coerceIn(2.0, 19.0))
    }
    companion object {
        fun mercator(latitude: Double) = (1 - asinh(tan(Math.toRadians(latitude.coerceIn(-85.05, 85.05)))) / PI) / 2
        /** Shows [place] in the middle and, if it is not too far away, also [me]. */
        fun around(place: Position.Fix, me: Position.Fix?, tilesWide: Double): MapPart {
            val close = MapPart(place.latitude, place.longitude, 16.0)
            val distance = me?.let { place.directionTo(it).distance } ?: return close
            if (distance > 30_000) return close
            // Half the width must hold the distance, with some air around it.
            val zoom = ln(close.copy(zoom = 0.0).metresPerTile * tilesWide / (2 * 1.35 * maxOf(distance, 50.0))) / ln(2.0)
            return close.copy(zoom = minOf(17.0, zoom))
        }
    }
}

/**
 * A map with our own position and a pin. Without pictures of the map the same space shows a plain drawing
 * with the points, the scale and north up. Pictures are only requested while the map is visible.
 *
 * @param move null for a picture that does not move
 */
@Composable
fun MapView(part: MapPart, pin: Place?, me: Position.Fix?, modifier: Modifier, move: ((MapPart) -> Unit)? = null) = BoxWithConstraints(modifier.clipToBounds()) {
    val tiles = LocalModel.current.tiles
    val density = LocalDensity.current.density
    val colors = MaterialTheme.colorScheme
    val width = constraints.maxWidth.toFloat()
    val height = constraints.maxHeight.toFloat()
    var visible by remember { mutableStateOf(false) }
    val shown = remember { mutableStateMapOf<Tiles.Id, ImageBitmap>() }

    // The pictures are made for old screens: on a sharp one they would be tiny.
    val tile = 256f * maxOf(1f, density / 1.6f)
    val level = floor(part.zoom + .35).toInt().coerceIn(0, 19)
    val size = tile * 2.0.pow(part.zoom - level).toFloat()
    val count = 1 shl level
    val left = part.x * count - width / 2 / size
    val top = part.y * count - height / 2 / size
    val wanted = buildList {
        for (x in floor(left).toInt()..floor(left + width / size).toInt()) for (y in floor(top).toInt()..floor(top + height / size).toInt())
            if (y in 0 until count) add(Tiles.Id(level, x.mod(count), y) to IntOffset(x, y))
    }
    val ids = wanted.map { it.first }.toSet()
    LaunchedEffect(ids, visible) {
        if (!visible) return@LaunchedEffect
        shown.keys.retainAll { it in ids || it.zoom != level } // older zoom levels stay below until the new one is there
        for (id in ids) launch { tiles.load(id)?.let { shown[id] = it } }.invokeOnCompletion { if (ids.all { i -> i in shown }) shown.keys.retainAll(ids) }
    }
    val now by rememberUpdatedState(part)
    val gestures = if (move == null) Modifier else Modifier
        .pointerInput(Unit) {
            detectTransformGestures { centre, pan, zoom, _ ->
                // Zooming keeps the place between the fingers where it is.
                val away = centre - Offset(width / 2, height / 2)
                val d = pan + away * (1 - zoom)
                move(now.moved((d.x / tile).toDouble(), (d.y / tile).toDouble(), zoom.toDouble()))
            }
        }
        .pointerInput(Unit) { detectTapGestures(onDoubleTap = { move(now.moved(0.0, 0.0, 2.0)) }) }

    fun screen(f: Position.Fix): Offset {
        var dx = (f.longitude + 180) / 360 - part.x
        if (dx > .5) dx -= 1 else if (dx < -.5) dx += 1 // the short way around the world
        return Offset((width / 2 + dx * count * size).toFloat(), (height / 2 + (MapPart.mercator(f.latitude) - part.y) * count * size).toFloat())
    }
    val metresPerPixel = part.metresPerTile / tile
    val measure = rememberTextMeasurer()
    val plain = shown.keys.none { it in ids }
    // The pictures are light in dark mode too, so what is drawn on them keeps its colours.
    val ink = if (plain) colors.onSurfaceVariant else Color(0xFF30383A)
    val accent = if (plain) colors.primary else Color(0xFF0F6B73)
    Canvas(Modifier.fillMaxSize().background(colors.surfaceContainerHigh).onGloballyPositioned { visible = it.isAttached && !it.boundsInWindow().isEmpty }.then(gestures)) {
        for ((id, image) in shown) if (id.zoom != level) { // stretched or shrunk until the sharp ones arrive
            val s = size * 2.0.pow(level - id.zoom).toFloat()
            val x = (id.x - part.x * (1 shl id.zoom)).toFloat() * s + width / 2
            val y = (id.y - part.y * (1 shl id.zoom)).toFloat() * s + height / 2
            drawImage(image, dstOffset = IntOffset(floor(x).toInt(), floor(y).toInt()), dstSize = IntSize(s.roundToInt() + 1, s.roundToInt() + 1))
        }
        for ((id, at) in wanted) shown[id]?.let {
            drawImage(it, dstOffset = IntOffset(floor((at.x - left) * size).toInt(), floor((at.y - top) * size).toInt()), dstSize = IntSize(size.roundToInt() + 1, size.roundToInt() + 1))
        }
        val here = me?.let(::screen)
        val there = pin?.let { screen(it.fix) }
        if (plain && here != null && there != null) drawLine(colors.outline, here, there, 1.5.dp.toPx())
        fun circle(at: Offset, metres: Double, c: Color) {
            val r = (metres / metresPerPixel).toFloat()
            if (r > 6.dp.toPx()) { drawCircle(c.copy(alpha = .14f), r, at); drawCircle(c.copy(alpha = .5f), r, at, style = Stroke(1.dp.toPx())) }
        }
        if (pin?.accuracy != null) circle(there!!, pin.accuracy!!, accent)
        if (here != null) {
            circle(here, me!!.accuracy, Color(0xFF2F7DE1))
            drawCircle(Color.White, 8.dp.toPx(), here)
            drawCircle(Color(0xFF2F7DE1), 6.dp.toPx(), here)
        }
        // Scale, and north for the plain drawing.
        val metres = niceLength(metresPerPixel * 90.dp.toPx())
        val w = (metres / metresPerPixel).toFloat()
        val credit = if (plain || fontScale <= 1f) 0f else 18.dp.toPx() // large text: side by side they would cover each other
        val base = Offset(12.dp.toPx(), height - 12.dp.toPx() - credit)
        drawLine(ink, base, base + Offset(w, 0f), 2.dp.toPx())
        for (x in listOf(0f, w)) drawLine(ink, base + Offset(x, 0f), base + Offset(x, -5.dp.toPx()), 2.dp.toPx())
        val label = measure.measure(metres(metres), TextStyle(ink, 11.sp, FontWeight.Medium))
        drawText(label, topLeft = base + Offset(4.dp.toPx(), -label.size.height - 3.dp.toPx()))
        if (plain) {
            val n = Offset(width - 18.dp.toPx(), 12.dp.toPx())
            drawPath(Path().apply { moveTo(n.x, n.y); lineTo(n.x + 5.dp.toPx(), n.y + 12.dp.toPx()); lineTo(n.x - 5.dp.toPx(), n.y + 12.dp.toPx()); close() }, ink)
            val t = measure.measure("N", TextStyle(ink, 11.sp, FontWeight.Bold))
            drawText(t, topLeft = n + Offset(-t.size.width / 2f, 13.dp.toPx()))
        }
    }
    if (pin != null) {
        val at = screen(pin.fix)
        Icon(Icons.Rounded.LocationOn, null, Modifier.offset { IntOffset((at.x - 20.dp.toPx()).roundToInt(), (at.y - 37.dp.toPx()).roundToInt()) }.size(40.dp), accent)
    }
    if (!plain) Box(Modifier.align(Alignment.BottomEnd)) {
        Limited(1.3f) {
            Text(Tiles.ATTRIBUTION, Modifier.background(Color.White.copy(alpha = .75f), RoundedCornerShape(topStart = 6.dp)).padding(5.dp, 1.dp),
                color = Color(0xFF30383A), fontSize = 10.sp, lineHeight = 13.sp)
        }
    }
}

/** 1, 2 or 5 times a power of ten, at most [max]. */
private fun niceLength(max: Double): Double {
    val p = 10.0.pow(floor(log10(max)))
    return p * if (max >= 5 * p) 5 else if (max >= 2 * p) 2 else 1
}
