package technology.tiny.mesh

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.content.Intent
import android.text.format.DateFormat
import android.text.format.DateUtils
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.AccountCircle
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.QrCode
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Sos
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Badge
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import java.util.Date
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.BluetoothState
import technology.tiny.bluetoothmessaging.Peer
import technology.tiny.bluetoothmessaging.SafeNotice

@Composable
fun ChatsScreen() {
    val model = LocalModel.current
    var searching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    fun toggleSearch() { searching = !searching; query = "" }
    BackHandler(searching, ::toggleSearch)
    val conversations = model.conversations.filter { it.isPublic || it.verified || it.messages.isNotEmpty() || it.id in model.drafts }
    val known = conversations.map { it.id }.toSet()
    val term = query.trim()
    val chats = conversations.filter { it.name.contains(term, ignoreCase = true) }
        .sortedByDescending { it.messages.lastOrNull()?.date ?: 0 }
    val programs = model.programs.available.entries.filter { it.value.name.contains(term, true) || it.value.does.contains(term, true) }
        .sortedBy { it.value.name.lowercase() }
    val others = model.peers.values.filter { it.id !in model.programs.available && it.id.hex !in known && it.name.contains(term, ignoreCase = true) }
        .sortedWith(compareBy({ it.hops }, { it.name }, { it.id.hex }))
    val colors = MaterialTheme.colorScheme
    val context = LocalContext.current
    val unavailable = model.bluetooth in listOf(BluetoothState.OFF, BluetoothState.UNAUTHORIZED, BluetoothState.UNSUPPORTED)
        || (!context.bluetoothAllowed && !model.running)
    Scaffold(
        topBar = {
            Column(Modifier.statusBarsPadding()) {
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val compact = maxWidth < 370.dp || LocalDensity.current.fontScale > 1.15f
                    Row(Modifier.fillMaxWidth().padding(16.dp, 8.dp, 4.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Limited(1.25f) {
                            Text("Chats", Modifier.weight(1f).semantics { heading() }, style = if (compact) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.headlineLarge,
                                fontWeight = FontWeight.Bold)
                        }
                        if (compact) {
                            IconButton({ model.go(Screen.Emergency) }) { Icon(Icons.Rounded.Sos, "Emergency", tint = colors.error) }
                        } else {
                            TextButton({ model.go(Screen.Emergency) }) { Text("Emergency", color = colors.error) }
                        }
                        IconButton(::toggleSearch) {
                            if (searching) Icon(Icons.Rounded.Close, "Close search") else Icon(Icons.Rounded.Search, "Search")
                        }
                        IconButton({ model.go(Screen.Find()) }) { Icon(Icons.Outlined.Explore, "Find people") }
                        IconButton({ model.go(Screen.Status) }) { Icon(Icons.Outlined.AccountCircle, "You and the mesh") }
                    }
                }
                if (searching) {
                    val focus = remember { FocusRequester() }
                    OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(16.dp, 0.dp, 16.dp, 8.dp).focusRequester(focus),
                        label = { Text("Search chats and people") }, shape = RoundedCornerShape(16.dp), singleLine = true,
                        trailingIcon = { if (query.isNotEmpty()) IconButton({ query = "" }) { Icon(Icons.Rounded.Close, "Clear") } })
                    LaunchedEffect(Unit) { focus.requestFocus() }
                }
            }
        },
    ) { pad ->
        val list = rememberLazyListState()
        val scope = rememberCoroutineScope()
        LazyColumn(Modifier.fillMaxSize().padding(pad), state = list) {
            // Keep a stable first item. Otherwise restoring the position of
            // the reach card can hide a new call above it on return from chat.
            item(key = "top") {
                for (call in model.emergency.calls) key(call.from) {
                    HelpBanner(call) { model.go(Screen.Incoming(call.from)) }
                }
                ActiveCall()
                BluetoothWarning()
                if (!searching && !unavailable) {
                    // Large text can push the programs off the first screen with fewer chats.
                    val below = chats.size >= 3 || LocalDensity.current.fontScale >= 1.5f
                    ReachSummary(if (below) programs.size else 0) {
                        // One top item, then the chats, then the Programs heading.
                        scope.launch { list.animateScrollToItem(1 + chats.size) }
                    }
                }
            }
            items(chats, { it.id }) { ChatRow(it) }
            if (programs.isNotEmpty()) item(key = "programs") {
                Text("Programs", Modifier.padding(16.dp, 22.dp, 16.dp, 8.dp).semantics { heading() },
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            }
            items(programs, { "program " + it.key.hex }) { ProgramRow(it.key, it.value) }
            if (others.isNotEmpty()) item(key = "people") {
                Text("Start a chat", Modifier.padding(16.dp, 22.dp, 16.dp, 8.dp).semantics { heading() },
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            }
            items(others, { it.id.hex }) { ChatContact(it) }
            if (chats.isEmpty() && others.isEmpty() && programs.isEmpty() && searching) item(key = "empty") {
                Text("No chats or people found.", Modifier.padding(24.dp), color = colors.onSurfaceVariant)
            }
            if (model.peers.isEmpty() && !searching) item(key = "invite") {
                Column(Modifier.padding(16.dp, 24.dp), Arrangement.spacedBy(10.dp)) {
                    Text("Start a private chat", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    Text("Open Mesh on a friend’s phone nearby. When their name appears here, tap it to say hello.",
                        style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
                    FilledTonalButton({ model.go(Screen.Invite) }, Modifier.heightIn(min = 48.dp)) {
                        Icon(Icons.Rounded.QrCode, null, Modifier.padding(end = 8.dp))
                        Text("Invite a friend")
                    }
                    TextButton({ model.go(Screen.Guide) }) { Text("Try the Bluetooth demo") }
                }
            }
        }
    }
}

@Composable
private fun ActiveCall() {
    val model = LocalModel.current
    val mine = model.emergency.state.mine ?: return
    FilledTonalButton({ model.go(Screen.Emergency) }, Modifier.fillMaxWidth().padding(16.dp, 8.dp).heightIn(min = 56.dp),
        colors = ButtonDefaults.buttonColors(if (mine.practice) Practice else MaterialTheme.colorScheme.error,
            if (mine.practice) Color.White else MaterialTheme.colorScheme.onError)) {
        Icon(Icons.Rounded.Sos, null, Modifier.padding(end = 10.dp))
        Text(if (mine.practice) "Practice: your call is on" else "Your call for help is on", fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun ReachSummary(programCount: Int, showPrograms: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().padding(16.dp, 4.dp, 16.dp, 12.dp).clip(RoundedCornerShape(24.dp))
        .background(colors.primary.copy(alpha = .10f))) {
        ReachDetails()
        if (programCount > 0) {
            HorizontalDivider(Modifier.padding(horizontal = 16.dp), color = colors.primary.copy(alpha = .17f))
            Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "Jump to programs in the list", onClick = showPrograms)
                .heightIn(min = 48.dp).padding(horizontal = 16.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                ProgramMark(24.dp)
                Text(if (programCount == 1) "1 program" else "$programCount programs", Modifier.weight(1f),
                    style = MaterialTheme.typography.titleSmall, color = colors.primary)
                Icon(Icons.Rounded.ArrowDownward, null, Modifier.size(20.dp), tint = colors.primary)
            }
        }
    }
}

@Composable
private fun ReachDetails() {
    val model = LocalModel.current
    val colors = MaterialTheme.colorScheme
    val total = model.peers.size
    val direct = model.peers.values.count { it.hops == 0 }
    val title = when {
        total > 0 -> "$total reachable"
        model.bluetooth == BluetoothState.STARTING -> "Starting Bluetooth"
        else -> "Looking for people"
    }
    val detail = when {
        total == 0 -> "Keep Mesh open on both phones."
        total == direct -> if (total == 1) "Direct connection" else "All nearby"
        else -> "$direct nearby · ${total - direct} through others"
    }
    Row(Modifier.fillMaxWidth()
        .clickable(onClickLabel = "See the Bluetooth network") { model.go(Screen.Find(network = true)) }.padding(16.dp),
        Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        if (LocalDensity.current.fontScale < 1.5f) ReachGlyph(direct, total - direct)
        Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
            Text("Bluetooth mesh", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, color = colors.primary)
            Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
        }
        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = colors.primary)
    }
}

/** Each ring fills as more peers appear. Individual links are on the full network view. */
@Composable
private fun ReachGlyph(nearby: Int, beyond: Int) {
    val colors = MaterialTheme.colorScheme
    Canvas(Modifier.size(60.dp)) {
        for ((radius, count) in listOf(16 to minOf(6, nearby), 27 to minOf(10, beyond))) {
            val near = radius == 16
            drawCircle(colors.primary.copy(alpha = .25f), radius.dp.toPx(), style = Stroke(1.dp.toPx()))
            for (i in 0 until count) {
                val angle = 2 * PI * i / count - PI / 2 + if (near) 0.0 else .4
                val p = center + Offset(cos(angle).toFloat(), sin(angle).toFloat()) * radius.dp.toPx()
                if (near) drawLine(colors.primary.copy(alpha = .65f), center, p, 1.5.dp.toPx())
                drawCircle(colors.primary, (if (near) 4.dp else 3.dp).toPx(), p)
            }
        }
        drawCircle(colors.primary, 7.dp.toPx())
        drawCircle(colors.surface, 2.5.dp.toPx())
    }
}

@SuppressLint("MissingPermission")
@Composable
private fun BluetoothWarning() {
    val model = LocalModel.current
    val context = LocalContext.current
    var refused by remember { mutableStateOf(false) }
    val enable = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {}
    val allow = rememberConnect { refused = true }
    val reason = if (android.os.Build.VERSION.SDK_INT >= 31) "Allow nearby devices to find people and send messages."
                 else "Android needs location access to find Bluetooth devices."
    if (refused) Refused(reason) { refused = false }
    when (model.bluetooth) {
        BluetoothState.OFF -> Warn("Bluetooth is off", "Turn it on to find people.", "Turn on") { enable.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)) }
        BluetoothState.UNAUTHORIZED -> Warn("Bluetooth access needed", reason, "Allow", allow)
        BluetoothState.UNSUPPORTED -> Warn("No Bluetooth", "This device doesn't support Bluetooth LE.", null) {}
        else -> if (!context.bluetoothAllowed && !model.running) Warn("Bluetooth access needed", reason, "Allow", allow)
    }
    model.otherVersion()?.let {
        if (it.newer) Warn("Mesh needs an update", "Somebody nearby has a newer version. You cannot reach each other until you update.", null) {}
        else Warn("Somebody nearby has an old version", "You cannot reach each other until they update Mesh.", null) {}
    }
}
@Composable
private fun Warn(title: String, text: String, button: String?, action: () -> Unit) = Card(Modifier.fillMaxWidth().padding(16.dp, 8.dp)) {
    Row(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Icon(Icons.Rounded.Warning, null, tint = Warning)
        Column(Modifier.weight(1f)) {
            Text(title, fontWeight = FontWeight.SemiBold)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (button != null) TextButton(action) { Text(button) }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ChatRow(c: Conversation) {
    val model = LocalModel.current
    var menu by remember { mutableStateOf(false) }
    val last = c.messages.lastOrNull()
    val draft = model.drafts[c.id]
    val accent = MaterialTheme.colorScheme.primary
    Box {
        Row(
            Modifier.fillMaxWidth().combinedClickable(
                onLongClick = if (c.isPublic) null else ({ menu = true }), onLongClickLabel = "Delete chat", onClick = { model.openChat(c.id) },
            ).padding(16.dp, 10.dp),
            Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
        ) {
            val here = c.peer?.let { it in model.peers } == true
            Avatar(c.name, c.id, 48.dp, inRange = here)
            Column(Modifier.weight(1f)) {
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val crowded = LocalDensity.current.fontScale > 1.15f || maxWidth < 270.dp
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                                Text(c.name, Modifier.weight(1f, fill = false).semantics { if (here) contentDescription = "${c.name}, in range" },
                                    fontWeight = FontWeight.SemiBold, maxLines = if (crowded) 3 else 1, overflow = TextOverflow.Ellipsis)
                                if (c.verified) Icon(Icons.Rounded.Verified, "Verified", Modifier.padding(start = 4.dp).size(16.dp), MaterialTheme.colorScheme.primary)
                                if (c.isPublic && !crowded) PublicLabel()
                            }
                            if (!crowded && last != null) ChatTime(last.date, c.unread > 0)
                        }
                        if (crowded && (last != null || c.isPublic)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                if (c.isPublic) PublicLabel()
                                if (last != null) ChatTime(last.date, c.unread > 0)
                            }
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val who = when { last == null || last.note -> ""; last.mine -> "You: "; last.authorName.isEmpty() -> ""; else -> last.authorName + ": " }
                    val safe = model.emergency.safe(c.id)
                    Text(buildAnnotatedString {
                        if (safe != null) withStyle(SpanStyle(InRange, fontWeight = FontWeight.SemiBold)) { append(safeWords(safe)) }
                        if (safe != null && last != null) append("  ")
                        if (draft != null) {
                            withStyle(SpanStyle(accent, fontWeight = FontWeight.SemiBold)) { append("Draft  ") }
                            append(draft)
                        } else if (last != null) {
                            if (last.mine && last.state == ChatMessage.State.WAITING) append("Waiting  ")
                            if (last.mine && last.state == ChatMessage.State.FAILED) append("Not delivered  ")
                            append(who + last.summary)
                        } else if (c.isPublic) append("Say hello to everyone on the mesh")
                        else if (safe == null) append(reach(c.peer?.let { model.peers[it] }))
                    }, Modifier.weight(1f),
                        style = MaterialTheme.typography.bodyMedium, color = if (c.unread > 0) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (c.unread > 0) Badge(Modifier.padding(start = 8.dp).semantics { contentDescription = "${c.unread} unread" },
                        containerColor = MaterialTheme.colorScheme.primary, contentColor = MaterialTheme.colorScheme.onPrimary) { Text("${c.unread}") }
                }
            }
        }
        DropdownMenu(menu, { menu = false }) { DropdownMenuItem({ Text("Delete chat") }, { menu = false; model.delete(c.id) }) }
    }
}

@Composable
private fun PublicLabel() {
    val colors = MaterialTheme.colorScheme
    Text("Public", Modifier.padding(start = 6.dp).background(colors.primary.copy(alpha = .12f), RoundedCornerShape(30.dp)).padding(7.dp, 2.dp),
        color = colors.primary, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold)
}

@Composable
private fun ChatTime(time: Long, unread: Boolean) {
    val colors = MaterialTheme.colorScheme
    Text(date(time), Modifier.padding(start = 6.dp), style = MaterialTheme.typography.bodySmall,
        fontWeight = if (unread) FontWeight.SemiBold else FontWeight.Normal,
        color = if (unread) colors.primary else colors.onSurfaceVariant)
}

@Composable
fun safeWords(n: SafeNotice): String {
    val word = when (n.kind) { SafeNotice.Kind.SAFE -> "Safe"; SafeNotice.Kind.NEEDS_SOMETHING -> "Safe, needs something"; SafeNotice.Kind.AT_SHELTER -> "At a shelter" }
    return (if (n.practice) "Practice: " else "") + word + (n.time?.let { ", " + date(it * 1000) } ?: "")
}

@Composable
internal fun ChatContact(p: Peer, detail: String = reach(p)) {
    val model = LocalModel.current
    Row(Modifier.fillMaxWidth().clickable { model.open(p) }.padding(16.dp, 8.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Avatar(p.name, p.id.hex, 48.dp)
        Column(Modifier.weight(1f)) {
            Text(p.name, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Icon(Icons.Outlined.ChatBubbleOutline, null, tint = MaterialTheme.colorScheme.primary)
    }
}

/** The time for today, the day for anything older. */
@Composable
private fun date(ms: Long): String {
    val context = LocalContext.current
    return if (DateUtils.isToday(ms)) DateFormat.getTimeFormat(context).format(Date(ms))
    else DateUtils.formatDateTime(context, ms, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH or DateUtils.FORMAT_NO_YEAR)
}
