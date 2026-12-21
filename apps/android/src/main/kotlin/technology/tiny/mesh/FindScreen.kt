package technology.tiny.mesh

import android.Manifest
import android.content.Intent
import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.LocationOff
import androidx.compose.material.icons.rounded.LocationOn
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import technology.tiny.bluetoothmessaging.Peer
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Place
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.sin

@Composable
fun FindScreen(selected: PeerId?, place: Place?, network: Boolean = false) {
    // Each shortcut opens its own tab. Restoring a previous compass tab
    // here would ask for location on the route from the Bluetooth card.
    var tab by remember { mutableIntStateOf(if (network) 1 else 0) }
    val view = LocalView.current
    DisposableEffect(Unit) { view.keepScreenOn = true; onDispose { view.keepScreenOn = false } }
    Page("Find people") { pad ->
        Column(Modifier.fillMaxSize().padding(top = pad.calculateTopPadding()), horizontalAlignment = Alignment.CenterHorizontally) {
            SingleChoiceSegmentedButtonRow(Modifier.widthIn(max = 360.dp).fillMaxWidth().padding(24.dp, 4.dp)) {
                listOf("Compass", "Network").forEachIndexed { i, name ->
                    SegmentedButton(tab == i, { tab = i }, SegmentedButtonDefaults.itemShape(i, 2)) { Limited(1.3f) { Text(name) } }
                }
            }
            if (tab == 0) CompassView(selected, place, pad.calculateBottomPadding()) else Network(pad.calculateBottomPadding())
        }
    }
}

// ---- Compass ----

@Composable
private fun CompassView(first: PeerId?, place: Place?, bottom: androidx.compose.ui.unit.Dp) {
    val model = LocalModel.current
    val context = LocalContext.current
    val finder = model.finder
    var selected by rememberSaveable { mutableStateOf(first?.hex) }
    var toPlace by rememberSaveable { mutableStateOf(place != null) }
    val location = rememberPermission(Manifest.permission.ACCESS_FINE_LOCATION, "Allow location for Mesh in Settings to see directions and to be found.")
    var asked by rememberSaveable { mutableStateOf(false) }
    DisposableEffect(Unit) { finder.watch(true); onDispose { finder.watch(false) } }
    LaunchedEffect(Unit) { if (!asked && !finder.allowed) { asked = true; location { finder.refresh() } } }

    val people = model.peers.values.sortedWith(compareBy({ it.name }, { it.id.hex }))
    val target = if (toPlace) null else people.firstOrNull { it.id.hex == selected } ?: people.firstOrNull { finder.theirs[it.id]?.fix != null }
    finder.ticks // ages in the texts below grow
    LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = bottom + 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        item {
            Dial(people, target?.id, place.takeIf { toPlace })
            Headline(if (toPlace && place != null) placeWords(place, finder) else target?.let { personWords(it, finder) })
        }
        if (!finder.allowed) item {
            Notice("Allow location for Mesh in Settings to see directions and to be found.", "Allow") { location { finder.refresh() } }
        } else if (finder.locationOff) item {
            Notice("Location is switched off on this phone.", "Turn on") { context.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)) }
        }
        item {
            Text("People in range", Modifier.fillMaxWidth().padding(16.dp, 16.dp, 16.dp, 4.dp).semantics { heading() }, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
            Text(if (people.isEmpty()) "Nobody is in range yet." else "Use a switch to share your live location for one hour.",
                Modifier.fillMaxWidth().padding(16.dp, 4.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (place != null) item {
            Row(Modifier.fillMaxWidth().clickable { toPlace = true }.padding(16.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Icon(Icons.Rounded.LocationOn, null, Modifier.size(40.dp).padding(4.dp), MaterialTheme.colorScheme.primary)
                Text(place.label.ifEmpty { "Shared place" }, Modifier.weight(1f), fontWeight = if (toPlace) FontWeight.SemiBold else null)
            }
        }
        items(people, { it.id.hex }) { p ->
            PersonRow(p, p.id == target?.id, finder, { selected = p.id.hex; toPlace = false }) { on -> if (on) location { finder.share(p.id, true) } else finder.share(p.id, false) }
        }
        if (people.isNotEmpty()) item {
            Text("Only the person you choose gets your live location. You can stop sharing at any time.",
                Modifier.padding(16.dp, 12.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Notice(text: String, button: String, action: () -> Unit) = Row(Modifier.fillMaxWidth().padding(16.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
    Icon(Icons.Outlined.LocationOff, null, tint = Warning)
    Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
    TextButton(action) { Text(button) }
}

/** Name, answer, explanation. */
private class Words(val name: String, val where: String, val detail: String)

private fun whereText(d: Finder.Direction) = if (d.tooClose) "Within ${metres(maxOf(d.uncertainty, 5.0))}" else "${metres(d.distance)} ${compassPoint(d.bearing)}"
private fun personWhere(p: Peer, f: Finder): String {
    f.directionTo(p.id)?.let { return whereText(it) }
    return f.bars(p.id)?.let { listOf("Far away", "In the area", "Close", "Very close")[it - 1] } ?: reach(p)
}
private fun personWords(p: Peer, f: Finder): Words {
    val t = f.theirs[p.id]
    val fix = t?.fix
    val d = f.directionTo(p.id)
    val age = if (fix == null) 0.0 else fix.age + (Finder.now() - t.received) / 1000.0
    val detail = when {
        fix == null -> "${p.name} isn't sharing a location, so there is no direction."
        f.me == null -> "Waiting for your own position."
        age > 30 -> "Last position ${duration(age)} ago"
        d == null -> ""
        d.tooClose -> "Too close for GPS. Follow the signal bars."
        else -> "Accurate to about ${metres(d.uncertainty)}"
    }
    return Words(p.name, personWhere(p, f), detail)
}
private fun placeWords(p: Place, f: Finder): Words {
    val d = f.directionTo(p.fix)
    return Words(p.label.ifEmpty { "Shared place" }, d?.let { whereText(it) } ?: p.coordinates, when {
        d == null -> "Waiting for your own position."
        d.tooClose -> "You are there, as far as GPS can tell."
        else -> "Accurate to about ${metres(d.uncertainty)}"
    })
}
private fun duration(s: Double) = when {
    s < 90 -> "${s.roundToInt()} seconds"
    s < 5400 -> "${(s / 60).roundToInt()} minutes"
    else -> "${(s / 3600).roundToInt()} hours"
}

@Composable
private fun Headline(w: Words?) = Column(Modifier.fillMaxWidth().padding(24.dp, 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    val grey = MaterialTheme.colorScheme.onSurfaceVariant
    if (w == null) return@Column Text("When someone shares their location with you, the compass points to them.", color = grey, textAlign = TextAlign.Center)
    Text(w.name, style = MaterialTheme.typography.titleMedium)
    Text(w.where, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
    Text(w.detail, color = grey, textAlign = TextAlign.Center)
}

@Composable
private fun PersonRow(p: Peer, isTarget: Boolean, finder: Finder, select: () -> Unit, share: (Boolean) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val sharing = p.id in finder.sharing
    @Composable fun person(modifier: Modifier) {
        Row(modifier.clickable(onClickLabel = "Point to ${p.name}", onClick = select).padding(vertical = 8.dp),
            Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            Avatar(p.name, p.id.hex, 40.dp)
            Column(Modifier.weight(1f)) {
                Text(p.name, fontWeight = if (isTarget) FontWeight.SemiBold else null, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(if (finder.theirs[p.id]?.fix == null) reach(p) else personWhere(p, finder),
                    style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
            }
            finder.bars(p.id)?.let { SignalBars(it) }
        }
    }
    @Composable fun toggle() = Switch(sharing, share,
        Modifier.semantics { contentDescription = "Share my location with ${p.name} for one hour" })
    BoxWithConstraints(Modifier.fillMaxWidth().padding(16.dp, 6.dp)) {
        if (LocalDensity.current.fontScale > 1.25f || maxWidth < 300.dp) {
            Column {
                person(Modifier.fillMaxWidth())
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(if (sharing) "Sharing location" else "Share location for 1 hour",
                        Modifier.weight(1f).clearAndSetSemantics {}, style = MaterialTheme.typography.bodyMedium,
                        color = if (sharing) colors.primary else colors.onSurfaceVariant)
                    toggle()
                }
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                person(Modifier.weight(1f))
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    toggle()
                    Text(if (sharing) "Sharing" else "Share for 1 hr", Modifier.clearAndSetSemantics {},
                        style = MaterialTheme.typography.labelSmall, color = if (sharing) colors.primary else colors.onSurfaceVariant)
                }
            }
        }
    }
}

/** A compass with everybody on it. Up is where the phone points; farther out means farther away. */
@Composable
private fun Dial(people: List<Peer>, target: PeerId?, place: Place?) {
    val finder = LocalModel.current.finder
    val turn = finder.heading ?: 0f
    val colors = MaterialTheme.colorScheme
    val measure = rememberTextMeasurer()
    val letter = MaterialTheme.typography.labelLarge
    // The headline says the same in words.
    Column(Modifier.padding(16.dp, 8.dp).clearAndSetSemantics {}, horizontalAlignment = Alignment.CenterHorizontally) {
        // Points in the drawing are canvas coordinates in both layout directions.
        BoxWithConstraints(Modifier.widthIn(max = 300.dp).fillMaxWidth().aspectRatio(1f), contentAlignment = AbsoluteAlignment.TopLeft) {
            val r = constraints.maxWidth / 2f
            Canvas(Modifier.fillMaxSize()) {
                for (f in listOf(.36f, .64f, .92f)) drawCircle(colors.outline.copy(alpha = if (f > .9f) .6f else .3f), r * f, style = Stroke(1.dp.toPx()))
                rotate(-turn) {
                    for (d in 0 until 360 step 15) rotate(d.toFloat()) {
                        drawLine(if (d == 0) colors.primary else colors.outline, Offset(r, r * .08f), Offset(r, r * if (d % 90 == 0) .16f else .12f), (if (d == 0) 4.dp else 1.dp).toPx())
                    }
                }
                "NESW".forEachIndexed { i, c ->
                    val t = measure.measure("$c", letter.copy(color = if (i == 0) colors.primary else colors.onSurfaceVariant, fontWeight = FontWeight.Bold))
                    drawText(t, topLeft = at(i * 90f - turn, r * .75f, r) - Offset(t.size.width / 2f, t.size.height / 2f))
                }
                val d = place?.let { finder.directionTo(it.fix) } ?: target?.let(finder::directionTo)
                if (d != null && !d.tooClose) rotate(d.bearing.toFloat() - turn) {
                    val w = r * .13f
                    val h = r * .31f
                    drawPath(Path().apply { moveTo(r, r - h); lineTo(r + w, r + h); lineTo(r, r + h * .68f); lineTo(r - w, r + h); close() }, colors.primary)
                } else drawCircle(colors.primary, 8.dp.toPx())
            }
            for (p in people) finder.directionTo(p.id)?.let { d ->
                key(p.id.hex) { OnDial(at(d.bearing.toFloat() - turn, r * ring(d.distance), r), if (p.id == target) 40 else 30) { Avatar(p.name, p.id.hex, (if (p.id == target) 36 else 26).dp) } }
            }
            place?.let { finder.directionTo(it.fix) }?.let { d ->
                OnDial(at(d.bearing.toFloat() - turn, r * ring(d.distance), r), 40) { Icon(Icons.Rounded.LocationOn, null, Modifier.size(32.dp), colors.primary) }
            }
        }
        if (finder.heading == null) Text("No compass here: north is up", style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        else if (finder.poorCompass) Text("The compass is unsure. Move the phone in a figure of eight.", style = MaterialTheme.typography.bodySmall, color = Warning)
    }
}
@Composable
private fun OnDial(at: Offset, size: Int, content: @Composable () -> Unit) {
    val half = with(LocalDensity.current) { (size / 2).dp.roundToPx() }
    Box(Modifier.absoluteOffset { IntOffset(at.x.roundToInt() - half, at.y.roundToInt() - half) }.size(size.dp).background(MaterialTheme.colorScheme.background, CircleShape), Alignment.Center) { content() }
}
private fun at(degrees: Float, r: Float, centre: Float): Offset {
    val a = degrees * PI.toFloat() / 180
    return Offset(centre + r * sin(a), centre - r * cos(a))
}
/** 10 m sits on the inner ring, 100 m on the middle one, 1 km or more on the outer one. */
private fun ring(metres: Double) = (.36 + .28 * log10(maxOf(metres, 1.0) / 10)).coerceIn(.3, .92).toFloat()

// ---- Network ----

/** A square map leaves room for the list of people on tall screens. */
@Composable
private fun Network(bottom: androidx.compose.ui.unit.Dp) {
    val model = LocalModel.current
    var map by remember { mutableStateOf(NetworkMap(emptyList(), emptyList())) }
    var selected by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(model.networkVersion) {
        val peers = model.peers.values.toList()
        map = withContext(Dispatchers.Default) {
            val mesh = model.mesh ?: return@withContext NetworkMap(emptyList(), emptyList())
            networkMap(mesh.localId.hex, peers.associate { it.id.hex to it.hops }, peers.associate { it.id.hex to mesh.neighbors(it.id).map { n -> n.hex } } + (mesh.localId.hex to mesh.neighbors().map { it.hex }))
        }
    }
    fun distance(peer: Peer): String {
        val path = map.paths[peer.id.hex] ?: return reach(peer)
        if (peer.hops == 0 || path.size != peer.hops + 2) return reach(peer)
        val names = path.subList(1, path.lastIndex).map { id ->
            PeerId.parse(id)?.let { model.peers[it]?.name } ?: return reach(peer)
        }
        return "Via " + names.joinToString(" → ")
    }
    val highlighted = selected?.let { map.paths[it] }.orEmpty().zipWithNext { a, b ->
        if (a < b) a to b else b to a
    }.toSet()
    val people = model.peers.size
    val direct = model.peers.values.count { it.hops == 0 }
    val colors = MaterialTheme.colorScheme
    LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = bottom)) {
        item {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(if (people == 0) "Nobody is in range yet." else "$people ${if (people == 1) "person" else "people"}, $direct in your own range",
                    Modifier.padding(16.dp, 12.dp, 16.dp, 0.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                Text(when {
                    people == 0 -> "Open Mesh on another phone nearby to make your first Bluetooth connection."
                    people > direct -> "Phones in between extend your Bluetooth range."
                    else -> "You’re connected directly over Bluetooth."
                }, Modifier.padding(horizontal = 16.dp), color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
                val size = when (people) { 0 -> 260.dp; in 1..4 -> 360.dp; else -> 540.dp }
                BoxWithConstraints(Modifier.widthIn(max = size).fillMaxWidth().aspectRatio(1f).padding(8.dp),
                    contentAlignment = AbsoluteAlignment.TopLeft) {
                    val centre = Offset(constraints.maxWidth / 2f, constraints.maxHeight / 2f)
                    val rings = maxOf(1, map.nodes.maxOfOrNull { it.ring } ?: 1)
                    val most = if (map.nodes.size > 40) 26.dp else if (map.nodes.size > 16) 34.dp else 44.dp
                    val node = (minOf(maxWidth, maxHeight) / 2 / (rings + 1)).coerceIn(26.dp, most) // neighbouring rings do not overlap on a small screen
                    val nodePx = with(LocalDensity.current) { node.toPx() }
                    val step = (minOf(centre.x, centre.y) - nodePx * .9f) / rings
                    fun place(n: NetworkMap.Node) = centre + Offset(cos(n.angle).toFloat(), sin(n.angle).toFloat()) * (step * n.ring)
                    // Nodes glide to their new places when the network changes.
                    val places = map.nodes.associate { n ->
                        key(n.id) {
                            val goal = place(n)
                            val a = remember { Animatable(goal, Offset.VectorConverter) }
                            LaunchedEffect(goal) { a.animateTo(goal, tween(600)) }
                            n.id to a
                        }
                    }
                    Canvas(Modifier.fillMaxSize()) {
                        for (i in 1..rings) drawCircle(colors.outlineVariant.copy(alpha = .6f), step * i, centre, style = Stroke(1.dp.toPx()))
                        for ((a, b) in map.lines) {
                            val from = places[a]?.value ?: centre
                            val to = places[b]?.value ?: centre
                            val mine = a !in places || b !in places
                            val onPath = (a to b) in highlighted
                            val color = if (mine || onPath) colors.primary else colors.outline
                            val thickness = if (onPath) 4.dp else if (mine) 2.5.dp else 1.5.dp
                            drawLine(color, from, to, thickness.toPx(), StrokeCap.Round,
                                alpha = if (highlighted.isEmpty() || onPath) 1f else .35f)
                        }
                    }
                    Box(Modifier.absoluteOffset { IntOffset((centre.x - nodePx / 2).roundToInt(), (centre.y - nodePx / 2).roundToInt()) }.size(node).background(colors.primary, CircleShape), Alignment.Center) {
                        Limited(1f) { Text("You", color = colors.onPrimary, softWrap = false, fontSize = (node.value * .32f).sp, fontWeight = FontWeight.Bold) }
                    }
                    for (n in map.nodes) key(n.id) {
                        val p = PeerId.parse(n.id)?.let { model.peers[it] }
                        val name = p?.name ?: "Unknown"
                        val detail = p?.let(::distance) ?: reach(null)
                        val big by animateFloatAsState(if (selected == n.id) 1.15f else 1f, label = "size")
                        Box(
                            Modifier.absoluteOffset { places.getValue(n.id).value.let { IntOffset((it.x - nodePx / 2).roundToInt(), (it.y - nodePx / 2).roundToInt()) } }
                                .size(node).clickable(onClickLabel = "Select") { selected = if (selected == n.id) null else n.id }
                                .semantics { contentDescription = "$name, $detail" },
                            Alignment.Center,
                        ) {
                            Box(if (selected == n.id) Modifier.size(node * big).border(3.dp, colors.primary, CircleShape) else Modifier.size(node), Alignment.Center) { Avatar(name, n.id, node * .9f) }
                        }
                        // Keep text legible across links and inside the drawing, even at the ends of a ring.
                        if (map.nodes.size <= 16 && maxWidth >= 340.dp && LocalDensity.current.fontScale <= 1.3f) {
                            Text(name, Modifier.absoluteOffset {
                                val point = places.getValue(n.id).value
                                val x = (point.x - 48.dp.toPx()).coerceIn(0f, centre.x * 2 - 96.dp.toPx())
                                val y = if (point.y < centre.y - 1) point.y - nodePx / 2 - 16.sp.toPx() else point.y + nodePx / 2
                                IntOffset(x.roundToInt(), y.roundToInt())
                            }.width(96.dp).wrapContentWidth().background(colors.background, CircleShape)
                                .padding(horizontal = 3.dp).clearAndSetSemantics {},
                                style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                val p = selected?.let(PeerId::parse)?.let { model.peers[it] }
                Row(Modifier.fillMaxWidth().heightIn(min = 72.dp).padding(16.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    if (p != null) {
                        Avatar(p.name, p.id.hex, 44.dp)
                        Column(Modifier.weight(1f)) {
                            Text(p.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(distance(p), color = colors.onSurfaceVariant)
                        }
                        Button({ model.open(p) }) { Text("Open chat") }
                    } else if (people > 0) {
                        Text("Lines show Bluetooth connections. Tap a person to see more.", Modifier.fillMaxWidth(), color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
                    } else {
                        Button({ model.go(Screen.Invite) }, Modifier.fillMaxWidth()) { Text("Invite a friend") }
                    }
                }
            }
        }
        if (people > 0) {
            item {
                Text("People in range", Modifier.fillMaxWidth().padding(16.dp, 12.dp).semantics { heading() },
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            }
            items(model.peers.values.sortedWith(compareBy({ it.hops }, { it.name }, { it.id.hex })), { it.id.hex }) { ChatContact(it, distance(it)) }
        }
    }
}
