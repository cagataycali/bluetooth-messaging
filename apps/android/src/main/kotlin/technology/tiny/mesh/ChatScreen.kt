package technology.tiny.mesh

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.os.SystemClock
import android.text.format.DateUtils
import android.text.format.Formatter
import android.widget.MediaController
import android.widget.VideoView
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.InsertDriveFile
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.LocationOn
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.SettingsVoice
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.MessageKind
import technology.tiny.bluetoothmessaging.PeerId
import java.io.File

/** A chat stays silent, so it says who is talking and where to listen. */
@Composable
private fun Talking(name: String, listen: () -> Unit) = Surface(color = MaterialTheme.colorScheme.surfaceContainerHigh) {
    Row(Modifier.fillMaxWidth().padding(16.dp, 4.dp, 8.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("$name is talking", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
        TextButton(listen) { Text("Listen") }
    }
}

@Composable
fun ChatScreen(id: String) {
    val model = LocalModel.current
    val chat = model.conversation(id) ?: return
    val program = chat.peer
    var viewing by remember { mutableStateOf<ChatMessage?>(null) }
    LaunchedEffect(chat.messages.size) { if (model.active) model.markRead(id) }
    DisposableEffect(id) { onDispose { Player.stop() } }
    Page(
        chat.name, if (chat.isPublic) "Public · ${model.peers.size} in range" else listOfNotNull(if (chat.verified) "Verified" else null, reach(chat.peer?.let { model.peers[it] }), model.emergency.safe(id)?.let { safeWords(it) }).joinToString(" · "),
        actions = {
            IconButton({ model.go(Screen.Talk(id)) }) { Icon(Icons.Rounded.SettingsVoice, "Walkie-talkie") }
            if (!chat.isPublic) {
                var more by remember { mutableStateOf(false) }
                Box {
                    IconButton({ more = true }) { Icon(Icons.Rounded.MoreVert, "More") }
                    DropdownMenu(more, { more = false }) {
                        DropdownMenuItem({ Text("Find") }, { more = false; model.go(Screen.Find(chat.peer)) },
                            leadingIcon = { Icon(Icons.Outlined.Explore, null) })
                        DropdownMenuItem({ Text(if (chat.verified) "Verified" else "Verify") }, { more = false; model.go(Screen.Verify(id)) })
                        chat.peer?.let { SafetyItems(it, chat.name) { more = false } }
                    }
                }
            }
        },
        bottom = {
            Column {
                model.talk.speakers[id]?.let { Talking(it.name) { model.go(Screen.Talk(id)) } }
                if (program != null) model.programs.available[program]?.let { ProgramShortcut(program, it, chat.name) }
                Composer(chat)
            }
        },
    ) { pad ->
        val messages = chat.messages.asReversed()
        val lastMine = chat.messages.lastOrNull { it.mine }?.id
        BoxWithConstraints(Modifier.fillMaxSize().padding(pad)) {
            val room = maxHeight
            LazyColumn(Modifier.fillMaxSize(), reverseLayout = true, verticalArrangement = Arrangement.Top,
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)) {
                if (!chat.isPublic) {
                    model.talk.typed[id]?.let { incoming ->
                        item { Text(incoming.text, Modifier.padding(12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
                itemsIndexed(messages, { _, m -> m.id }) { i, m ->
                    val before = messages.getOrNull(i + 1)
                    Column {
                        if (before == null || m.date - before.date > 30 * 60_000) Caption(DateUtils.formatDateTime(LocalContext.current, m.date,
                            DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_WEEKDAY))
                        if (m.note) { if (m.author != model.talk.speakers[id]?.from?.hex) Caption(m.text) } else { // "was talking" only when it is over
                            if (chat.isPublic && !m.mine && before?.author != m.author) Text(m.authorName, Modifier.padding(12.dp, 8.dp, 12.dp, 2.dp),
                                style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Bubble(m, id, m.id == lastMine) { viewing = m }
                        }
                    }
                }
                item {
                    Box(Modifier.heightIn(min = if (messages.isEmpty()) maxOf(0.dp, room - 16.dp) else 0.dp), Alignment.Center) {
                        ChatIntro(chat)
                    }
                }
            }
        }
    }
    viewing?.let { m -> model.fileOf(m)?.let { Viewer(m, it) { viewing = null } } }
}

@Composable
private fun ChatIntro(chat: Conversation) {
    val model = LocalModel.current
    val empty = chat.messages.isEmpty()
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().padding(18.dp, if (empty) 28.dp else 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        if (empty) {
            Avatar(chat.name, chat.id, 68.dp)
            Text(chat.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        }
        Row(Modifier.background(colors.primary.copy(alpha = .09f), RoundedCornerShape(16.dp)).padding(12.dp, 7.dp),
            Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
            Icon(if (chat.isPublic) Icons.Rounded.Groups else Icons.Rounded.Lock, null, Modifier.size(16.dp), colors.primary)
            Text(if (chat.isPublic) "Public chat" else "End-to-end encrypted", style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold, color = colors.primary)
        }
        if (empty || chat.isPublic) Text(
            if (chat.isPublic) "Everyone connected to this mesh can read and share what you send."
            else "Phones in between can see who’s chatting. They can’t read your messages.",
            Modifier.widthIn(max = 360.dp), style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
        if (empty && (if (chat.isPublic) model.peers.isEmpty() else chat.peer !in model.peers)) Text(
            if (chat.isPublic) "Your message will wait here until someone connects." else "Your message will wait here until you can reach ${chat.name}.",
            Modifier.widthIn(max = 360.dp), style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
        if (empty && !chat.isPublic && !chat.verified) {
            TextButton({ model.go(Screen.Verify(chat.id)) }) { Text("Verify device") }
        }
    }
}

@Composable
private fun Caption(text: String) = Text(text, Modifier.fillMaxWidth().padding(28.dp, 12.dp), style = MaterialTheme.typography.bodySmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)

// ---- Messages ----

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Bubble(m: ChatMessage, conversation: String, isLastMine: Boolean, view: () -> Unit) {
    val model = LocalModel.current
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val file = model.fileOf(m)
    var menu by remember { mutableStateOf(false) }
    val ready = file != null && m.state != ChatMessage.State.RECEIVING
    fun open() {
        when {
            m.place != null -> model.go(Screen.ShowPlace(m.place!!))
            m.kind == MessageKind.TEXT || !ready -> {}
            m.kind == MessageKind.AUDIO -> Player.toggle(file!!)
            m.kind == MessageKind.IMAGE || m.kind == MessageKind.VIDEO -> view()
            else -> context.open(file!!, m)
        }
    }
    Column(Modifier.fillMaxWidth().padding(vertical = 2.dp), horizontalAlignment = if (m.mine) Alignment.End else Alignment.Start) {
        Box(Modifier.padding(start = if (m.mine) 56.dp else 0.dp, end = if (m.mine) 0.dp else 56.dp)) {
            val media = m.kind == MessageKind.IMAGE || m.kind == MessageKind.VIDEO || m.place != null
            val outgoing = m.mine && !media
            val colors = MaterialTheme.colorScheme
            Surface(
                Modifier.clip(RoundedCornerShape(18.dp)).combinedClickable(
                    onClick = ::open, onLongClick = { haptic.performHapticFeedback(HapticFeedbackType.LongPress); menu = true }, onLongClickLabel = "Options"),
                color = if (outgoing) colors.primary else colors.surfaceContainerHigh,
                contentColor = if (outgoing) colors.onPrimary else colors.onSurface,
            ) {
                when (m.kind) {
                    MessageKind.TEXT -> m.place?.let { PlaceBubble(it) } ?: Text(m.text, Modifier.padding(14.dp, 9.dp))
                    MessageKind.IMAGE, MessageKind.VIDEO -> Thumb(m, file)
                    MessageKind.AUDIO -> Row(Modifier.padding(12.dp, 9.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                        val playing = file != null && Player.playing == file
                        Icon(if (playing) Icons.Rounded.Stop else Icons.Rounded.PlayArrow, if (playing) "Stop" else "Play")
                        Text("Voice message")
                    }
                    else -> Row(Modifier.padding(12.dp, 9.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                        Icon(Icons.AutoMirrored.Rounded.InsertDriveFile, null)
                        Column {
                            Text(m.fileName.ifEmpty { "File" }, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(Formatter.formatShortFileSize(context, m.size), style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
            DropdownMenu(menu, { menu = false }) {
                @Composable fun item(text: String, action: () -> Unit) = DropdownMenuItem({ Text(text) }, { menu = false; action() })
                if (m.kind == MessageKind.TEXT) item("Copy") { context.copy(m.text) } else if (ready) item("Share") { context.share(file!!, m) }
                if (m.mine && m.state == ChatMessage.State.FAILED) item("Try again") { model.retry(m, conversation) }
                if (m.state in listOf(ChatMessage.State.SENDING, ChatMessage.State.RECEIVING, ChatMessage.State.WAITING)) item("Stop") { model.cancel(m, conversation) }
                if (!m.mine) PeerId.parse(m.author.ifEmpty { conversation })?.let { SafetyItems(it, m.authorName.ifEmpty { model.nameOf(it) }, m.text.ifEmpty { null }) { menu = false } }
            }
        }
        Status(m, isLastMine, conversation)
    }
}

@Composable
private fun Status(m: ChatMessage, isLast: Boolean, conversation: String) {
    val isPublic = conversation == Conversation.PUBLIC
    val model = LocalModel.current
    val p = model.progress[m.id]
    val grey = MaterialTheme.colorScheme.onSurfaceVariant
    @Composable fun line(text: String, color: Color = grey, before: @Composable () -> Unit = {}) = Row(Modifier.padding(6.dp, 2.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
        before()
        Text(text, style = MaterialTheme.typography.bodySmall, color = color)
    }
    @Composable fun bar(verb: String, p: Float) = line("$verb ${(p * 100).toInt()}% of ${Formatter.formatShortFileSize(LocalContext.current, m.size)}") { LinearProgressIndicator({ p }, Modifier.width(72.dp)) }
    when (m.state) {
        ChatMessage.State.WAITING -> line(if (isPublic) "Waiting for someone to connect" else "Sends when back in range") { Icon(Icons.Rounded.Schedule, null, Modifier.size(14.dp), grey) }
        ChatMessage.State.SENDING -> if (p != null && m.size > 0) bar("Sending", p) else line("Sending")
        ChatMessage.State.RECEIVING -> bar("Receiving", p ?: 0f)
        ChatMessage.State.DELIVERED -> if (isLast && !isPublic) line("Delivered")
        ChatMessage.State.PASSED -> if (isLast) line(if (m.passedTo == 1) "Passed to 1 phone" else "Passed to ${m.passedTo} phones")
        ChatMessage.State.FAILED -> if (m.mine) TextButton({ model.retry(m, conversation) }) {
            Icon(Icons.Rounded.Refresh, null, Modifier.padding(end = 4.dp).size(18.dp))
            Text("Not delivered · Try again")
        } else line("Interrupted", MaterialTheme.colorScheme.error) {
            Icon(Icons.Rounded.ErrorOutline, null, Modifier.size(14.dp), MaterialTheme.colorScheme.error)
        }
        ChatMessage.State.RECEIVED -> {}
    }
}

@Composable
private fun Thumb(m: ChatMessage, file: File?) {
    var image by remember(m.file) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(m.file, m.state) { if (file != null && m.state != ChatMessage.State.RECEIVING) image = if (m.kind == MessageKind.VIDEO) Media.poster(file) else Media.picture(file, 800) }
    Box(contentAlignment = Alignment.Center) {
        val b = image
        if (b == null) Box(Modifier.size(220.dp, 160.dp), Alignment.Center) {
            Icon(if (m.kind == MessageKind.VIDEO) Icons.Outlined.Videocam else Icons.Outlined.Image, m.summary, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            val w = minOf(260f, 340f * b.width / b.height).dp
            Image(b.asImageBitmap(), m.summary, Modifier.size(w, w * b.height / b.width))
            if (m.kind == MessageKind.VIDEO) Icon(Icons.Rounded.PlayCircle, null,
                Modifier.size(52.dp).background(Color.Black.copy(alpha = .6f), CircleShape), Color.White)
        }
    }
}

// ---- Writing ----

@Composable
private fun Composer(chat: Conversation) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val draft = model.drafts[chat.id].orEmpty()
    val bytes = remember(draft, chat.isPublic) { if (chat.isPublic) draft.trim().encodeToByteArray().size else 0 }
    val limit = Conversation.PUBLIC_BYTE_LIMIT
    fun edit(text: String) { if (text.isEmpty()) model.drafts.remove(chat.id) else model.drafts[chat.id] = text }
    var menu by remember { mutableStateOf(false) }
    var preparing by remember { mutableIntStateOf(0) }
    val recorder = remember { Recorder(context) }
    val microphone = rememberPermission(Manifest.permission.RECORD_AUDIO, "Allow the microphone for Mesh in Settings to record voice messages.")
    DisposableEffect(Unit) { onDispose { recorder.finish(keep = false) } }

    fun prepare(problem: String, work: suspend () -> Boolean) { preparing++; scope.launch { try { if (!work()) model.alert = problem } finally { preparing-- } } }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(10)) { picked ->
        for (u in picked) if (context.contentResolver.getType(u)?.startsWith("video/") == true) prepare("That video couldn't be converted.") {
            Media.video(context, u, model.files)?.let { model.send(it, MessageKind.VIDEO, "video/mp4", "video.mp4", chat.id) } != null
        } else prepare("That photo couldn't be opened.") {
            Media.image(context, u, model.files)?.let { model.send(it, MessageKind.IMAGE, "image/jpeg", "photo.jpg", chat.id) } != null
        }
    }
    val documents = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { picked ->
        for (u in picked) prepare("That file couldn't be opened.") {
            Media.copy(context, u, model.files)?.let { model.send(it.file, MessageKind.FILE, it.mime, it.name, chat.id) } != null
        }
    }

    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding(), horizontalAlignment = Alignment.End) {
            if (bytes >= limit * 4 / 5) Text(if (bytes > limit) "Shorten message · $bytes/$limit bytes" else "$bytes/$limit bytes",
                Modifier.padding(top = 8.dp, end = 16.dp), style = MaterialTheme.typography.bodySmall,
                color = if (bytes > limit) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
            Row(Modifier.fillMaxWidth().padding(8.dp), Arrangement.spacedBy(4.dp), Alignment.Bottom) {
                val started = recorder.started
                if (started != null) {
                    IconButton({ recorder.finish(keep = false) }) { Icon(Icons.Rounded.Delete, "Discard") }
                    var seconds by remember { mutableLongStateOf(0) }
                    LaunchedEffect(started) { while (true) { seconds = (SystemClock.elapsedRealtime() - started) / 1000; delay(200) } }
                    Row(Modifier.weight(1f).padding(vertical = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Icon(Icons.Rounded.Mic, null, tint = MaterialTheme.colorScheme.error)
                        Text("Recording ${DateUtils.formatElapsedTime(seconds)}")
                    }
                    Round("Send voice message") { recorder.finish(keep = true)?.let { model.send(it, MessageKind.AUDIO, "audio/mp4", "voice.m4a", chat.id) } }
                } else {
                    Box {
                        IconButton({ menu = true }) {
                            if (preparing > 0) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp) else Icon(Icons.Rounded.Add, "Attach")
                        }
                        DropdownMenu(menu, { menu = false }) {
                            if (!chat.isPublic) DropdownMenuItem({ Text("Photos and videos") }, { menu = false; photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) },
                                leadingIcon = { Icon(Icons.Outlined.Image, null) })
                            if (!chat.isPublic) DropdownMenuItem({ Text("File") }, { menu = false; documents.launch(arrayOf("*/*")) }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.InsertDriveFile, null) })
                            DropdownMenuItem({ Text("Location") }, { menu = false; model.go(Screen.PickPlace(chat.id)) }, leadingIcon = { Icon(Icons.Outlined.LocationOn, null) })
                        }
                    }
                    val large = LocalDensity.current.fontScale >= 1.4f
                    val hint = if (!chat.isPublic) "Message" else if (large) "To all" else "Message everyone"
                    TextField(draft, ::edit, Modifier.weight(1f), placeholder = { Text(hint) }, maxLines = if (large) 3 else 6,
                        shape = RoundedCornerShape(24.dp), keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences),
                        colors = TextFieldDefaults.colors(focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                            focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHighest, unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHighest))
                    if (draft.isBlank() && !chat.isPublic) IconButton({
                        microphone { Player.stop(); if (!recorder.start(model.files)) model.alert = "The microphone can't be used right now." }
                    }) { Icon(Icons.Outlined.Mic, "Record voice message") }
                    else Round("Send", enabled = draft.isNotBlank() && bytes <= limit) { if (model.send(draft, chat.id)) edit("") }
                }
            }
        }
    }
}

@Composable
fun Round(label: String, enabled: Boolean = true, action: () -> Unit) = FilledIconButton(action, Modifier.padding(4.dp), enabled = enabled,
    colors = IconButtonDefaults.filledIconButtonColors()) { Icon(Icons.Rounded.ArrowUpward, label) }

// ---- Looking at attachments ----

@Composable
private fun Viewer(m: ChatMessage, file: File, close: () -> Unit) = MediaDialog(close) {
    val context = LocalContext.current
    if (m.kind == MessageKind.VIDEO) AndroidView({ c ->
        VideoView(c).apply { setMediaController(MediaController(c).also { it.setAnchorView(this) }); setVideoPath(file.path); setOnErrorListener { _, _, _ -> close(); context.open(file, m); true }; start() }
    }) else {
        var image by remember { mutableStateOf<Bitmap?>(null) }
        var scale by remember { mutableFloatStateOf(1f) }
        var offset by remember { mutableStateOf(Offset.Zero) }
        LaunchedEffect(file) { image = Media.picture(file, 2400) }
        image?.let {
            Image(it.asImageBitmap(), "Photo", Modifier.fillMaxSize()
                .pointerInput(Unit) { detectTransformGestures { _, pan, zoom, _ -> scale = (scale * zoom).coerceIn(1f, 6f); offset = if (scale == 1f) Offset.Zero else offset + pan } }
                .graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y })
        }
    }
    Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().padding(4.dp), Arrangement.SpaceBetween) {
        MediaButton(Icons.Rounded.Close, "Close", action = close)
        MediaButton(Icons.Rounded.Share, "Share") { context.share(file, m) }
    }
}

fun Context.copy(text: String) = getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Mesh", text))
private fun Context.uri(f: File, m: ChatMessage) = FileProvider.getUriForFile(this, "technology.tiny.mesh.files", f, m.fileName.ifEmpty { f.name })
private fun Context.share(f: File, m: ChatMessage) {
    val u = uri(f, m)
    startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(m.mime.ifEmpty { Media.mimeOf(f.name) }).putExtra(Intent.EXTRA_STREAM, u)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).also { it.clipData = ClipData.newRawUri(null, u) }, null))
}
/** Opens a received file with another app. The type comes from the name: the sender could claim anything. */
private fun Context.open(f: File, m: ChatMessage) = try {
    startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri(f, m), Media.mimeOf(m.fileName.ifEmpty { f.name })).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
} catch (_: ActivityNotFoundException) { share(f, m) }
