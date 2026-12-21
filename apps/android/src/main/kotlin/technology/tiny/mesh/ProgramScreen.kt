// Program replies and media stay separate from personal chats and attachments.
package technology.tiny.mesh

import android.Manifest
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Chat
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.PeerId

@Composable internal fun ProgramMark(edge: Dp) {
    Canvas(Modifier.size(edge).clip(RoundedCornerShape(31))
        .background(Brush.linearGradient(listOf(Color(0xFF148289), Color(0xFF05424C))))) {
        val unit = size.width
        fun line(color: Color, x: Float, y: Float, endX: Float, endY: Float) =
            drawLine(color, Offset(unit * x, unit * y), Offset(unit * endX, unit * endY), unit * .052f, StrokeCap.Round)
        line(Color.White, .20f, .38f, .32f, .50f)
        line(Color.White, .32f, .50f, .20f, .62f)
        listOf(.16f, .38f, .25f, .09f).forEachIndexed { i, h ->
            val x = .46f + i * .105f
            line(Color(0xFF99FFE5), x, .5f - h / 2, x, .5f + h / 2)
        }
    }
}

// The station can become reachable before it announces a program. Keep the personal draft in chat.
@Composable internal fun ProgramShortcut(peer: PeerId, info: ProgramInfo, chatName: String) {
    val model = LocalModel.current
    val colors = MaterialTheme.colorScheme
    Surface({ model.go(Screen.Program(peer)) }, Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp),
        shape = RoundedCornerShape(17.dp), color = colors.primary.copy(alpha = .09f), contentColor = colors.primary) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
            Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            ProgramMark(34.dp)
            Column(Modifier.weight(1f)) {
                Text("Open program", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                if (info.name != chatName) Text(info.name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
            }
            if (info.photos) Icon(Icons.Outlined.PhotoCamera, "Photos", Modifier.size(20.dp))
            if (info.openAIVoice) Icon(Icons.Rounded.GraphicEq, "Voice", Modifier.size(20.dp))
            Icon(Icons.Rounded.ChevronRight, null, Modifier.size(18.dp))
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable internal fun ProgramRow(peer: PeerId, info: ProgramInfo) {
    val model = LocalModel.current
    Row(Modifier.fillMaxWidth().clickable { model.go(Screen.Program(peer)) }.padding(16.dp, 10.dp),
        Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        ProgramMark(48.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(info.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val call = model.programs.exchanges[peer]
            if (call?.active == true) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 2.dp)
                    Text(call.status, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodyMedium)
                }
            } else if (info.does.isNotBlank()) {
                Text(info.does, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
            }
            Text(reach(model.peers[peer]) + " · " + peer.short, style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (info.openAIVoice || info.photos) {
                val accent = MaterialTheme.colorScheme.primary
                FlowRow(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (info.openAIVoice) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(Icons.Rounded.GraphicEq, null, Modifier.size(16.dp), tint = accent)
                        Text("Voice", color = accent, style = MaterialTheme.typography.labelMedium)
                    }
                    if (info.photos) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(Icons.Outlined.PhotoCamera, null, Modifier.size(16.dp), tint = accent)
                        Text("Photos", color = accent, style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }
    }
}

@Composable internal fun ProgramScreen(peer: PeerId) {
    val model = LocalModel.current
    val info = model.programs.available[peer]
    val call = model.programs.exchanges[peer]
    val sharing = model.programs.sharing
    var draft by remember(peer) { mutableStateOf("") }
    // Keep the draft on cancellation. A new session cannot inherit a pending photo, camera or permission prompt.
    var photo by remember(peer, info?.session) { mutableStateOf<ByteArray?>(null) }
    var request by remember(peer, info?.session) { mutableStateOf<ProgramRequest?>(null) }
    var voice by remember(peer, info?.session) { mutableStateOf(false) }
    var camera by remember(peer, info?.session) { mutableStateOf(false) }
    var details by remember(peer, info?.session) { mutableStateOf(false) }
    val field = remember { FocusRequester() }
    val focus = LocalFocusManager.current
    val permission = rememberPermission(Manifest.permission.CAMERA, "Allow camera access for Mesh in Settings to attach a photo.")
    val busy = call?.active == true || peer !in model.peers
    val openCamera: () -> Unit = {
        focus.clearFocus()
        permission {
            if (info?.photos == true && sharing.available[peer] == info && model.stack.lastOrNull() == Screen.Program(peer)) camera = true
        }
    }
    fun proceed(item: ProgramRequest, approve: Boolean) {
        val current = model.programs.exchanges[peer]
        val listening = item.action == ProgramAction.VOICE && current?.voice == true
        if (model.stack.lastOrNull() != Screen.Program(peer) || peer !in model.peers || peer.hex in model.blocked ||
            (current?.active == true && !listening) || !item.matches(peer, sharing.available[peer], draft, photo)) return
        if (approve && !sharing.allow(peer, item.info)) return
        if (!sharing.allows(peer, item.info)) {
            request = item
        } else if (item.action == ProgramAction.VOICE) {
            voice = true
        } else if (model.programs.send(peer, item.draft, item.action == ProgramAction.NOTE, item.photo)) {
            draft = ""
            photo = null
        }
    }
    fun start(action: ProgramAction) {
        if (info == null) return
        focus.clearFocus()
        proceed(ProgramRequest(peer, info, action, draft, photo), approve = false)
    }
    val openVoice = { start(ProgramAction.VOICE) }
    BackHandler(camera || voice) { if (camera) camera = false else voice = false }
    if (camera && info?.photos == true) {
        ProgramCamera(close = { camera = false }, capture = { photo = it; camera = false })
        return
    }
    if (voice && info?.openAIVoice == true && sharing.allows(peer, info)) {
        ProgramVoiceScreen(peer, info, photo, openCamera, clearPhoto = { photo = null }, done = { voice = false })
        return
    }
    val pending = request
    if (pending != null) {
        ProgramPermission(pending, cancel = { request = null }) {
            // A route, capability or draft may have changed while this screen was open.
            if (request === pending) {
                request = null
                proceed(pending, approve = true)
            }
        }
        return
    }
    if (details && info != null) {
        ProgramDetails(peer, info) { details = false }
        return
    }
    Page(if (call == null) "Program" else info?.name ?: "Program", reach(model.peers[peer]), actions = {
        if (info != null) IconButton({ details = true }) { Icon(Icons.Outlined.Info, "Program details") }
    }) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
            if (info == null) {
                Text("Program out of reach", Modifier.padding(22.dp), style = MaterialTheme.typography.titleMedium)
                Text("Bring the program or a relay closer, then reopen it in Chats.", Modifier.padding(horizontal = 22.dp))
                return@Column
            }
            ProgramFeed(call, Modifier.weight(1f)) {
                if (call == null) {
                    ProgramWelcome(info, busy, draft.isEmpty() && photo == null, { details = true }, {
                        draft = "What can you help me with?"
                        field.requestFocus()
                    }, openCamera, openVoice)
                } else {
                    for (turn in model.programs.history[peer].orEmpty() + call) key(turn.id) { ProgramTurn(turn, info.name) }
                }
            }
            Composer(info, busy, call?.voice == true && call.active, draft, { draft = it }, field, photo, { photo = null }, openCamera, openVoice) {
                start(if (it) ProgramAction.NOTE else ProgramAction.ASK)
            }
        }
    }
}

@Composable private fun ProgramWelcome(info: ProgramInfo, busy: Boolean, suggestions: Boolean, details: () -> Unit, suggest: () -> Unit,
                                        camera: () -> Unit, voice: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val compact = LocalConfiguration.current.screenHeightDp < 710 || LocalDensity.current.fontScale > 1.25f
    Column(Modifier.fillMaxWidth().padding(top = if (compact) 0.dp else 22.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 14.dp)) {
        if (compact) {
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                ProgramMark(48.dp)
                Column {
                    Text(info.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    if (info.does.isNotBlank()) Text(info.does, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                }
            }
        } else {
            ProgramMark(78.dp)
            Text(info.name, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            if (info.does.isNotBlank()) Text(info.does, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
        }
        FilledTonalButton(details, colors = ButtonDefaults.filledTonalButtonColors(containerColor = colors.primary.copy(alpha = .09f), contentColor = colors.primary)) {
            Icon(Icons.Outlined.Badge, null, Modifier.size(19.dp))
            Text("Check program ID", Modifier.padding(horizontal = 8.dp))
            Icon(Icons.Rounded.ChevronRight, null, Modifier.size(16.dp))
        }
        if (suggestions) Surface(Modifier.widthIn(max = 450.dp).padding(top = if (compact) 0.dp else 16.dp), color = colors.surfaceContainerLow, shape = RoundedCornerShape(22.dp)) {
            Column {
                Suggestion("What can you help me with?", Icons.AutoMirrored.Outlined.Chat, !busy, suggest)
                if (info.photos) {
                    HorizontalDivider(Modifier.padding(start = 56.dp, end = 16.dp))
                    Suggestion("Ask about a photo", Icons.Outlined.PhotoCamera, !busy, camera)
                }
                if (info.openAIVoice) {
                    HorizontalDivider(Modifier.padding(start = 56.dp, end = 16.dp))
                    Suggestion("Start a voice chat", Icons.Rounded.GraphicEq, !busy, voice)
                }
            }
        }
        Text("Check the ID before sending. Programs can go online or take actions.", textAlign = TextAlign.Center,
            style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
}

@Composable private fun Suggestion(title: String, icon: ImageVector, enabled: Boolean, action: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = action).padding(16.dp),
        Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
        Icon(Icons.Rounded.NorthEast, null, Modifier.size(17.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable private fun Composer(info: ProgramInfo, busy: Boolean, listen: Boolean, draft: String, edit: (String) -> Unit, field: FocusRequester,
                                 photo: ByteArray?, clearPhoto: () -> Unit, camera: () -> Unit, voice: () -> Unit, send: (Boolean) -> Unit) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.widthIn(max = 680.dp).padding(horizontal = 14.dp, vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Surface(shape = RoundedCornerShape(25.dp), color = colors.surfaceContainer) {
            Column(Modifier.fillMaxWidth().padding(8.dp)) {
                if (photo != null) Box(Modifier.padding(8.dp)) { ProgramAttachment(photo, clearPhoto) }
                BasicTextField(draft, edit, Modifier.fillMaxWidth().focusRequester(field).padding(10.dp),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    maxLines = 4, cursorBrush = SolidColor(colors.primary), textStyle = MaterialTheme.typography.bodyLarge.copy(color = colors.onSurface),
                    decorationBox = { text ->
                        Box {
                            if (draft.isEmpty()) Text(if (photo == null) "Message" else "What do you see?", color = colors.onSurfaceVariant)
                            text()
                        }
                    })
                Limited(1.25f) {
                    BoxWithConstraints(Modifier.fillMaxWidth()) {
                        val compact = info.photos && info.openAIVoice && maxWidth < (300 + (LocalDensity.current.fontScale - 1) * 160).dp
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            if (info.photos) IconButton(camera, enabled = !busy) { Icon(Icons.Outlined.PhotoCamera, "Camera") }
                            if (photo == null) TextButton({ send(true) }, enabled = !busy && draft.isNotBlank(),
                                contentPadding = PaddingValues(horizontal = 4.dp)) {
                                Text(if (compact) "Note" else "Send note")
                            }
                            Spacer(Modifier.weight(1f))
                            if (info.openAIVoice) {
                                FilledTonalButton(voice, enabled = (!busy || listen) && (photo == null || info.liveVoice),
                                    colors = ButtonDefaults.filledTonalButtonColors(containerColor = colors.primary.copy(alpha = .13f), contentColor = colors.primary),
                                    contentPadding = PaddingValues(horizontal = if (compact) 8.dp else 12.dp)) {
                                    Icon(Icons.Rounded.GraphicEq, null, Modifier.size(20.dp))
                                    Text(if (listen) "Listen" else "Voice", Modifier.padding(start = 5.dp), maxLines = 1)
                                }
                                Spacer(Modifier.width(7.dp))
                            }
                            Button({ send(false) }, enabled = !busy && (photo != null || draft.isNotBlank()),
                                contentPadding = PaddingValues(horizontal = if (compact) 8.dp else 12.dp)) {
                                Text("Ask", fontWeight = FontWeight.Bold)
                                Icon(Icons.Rounded.ArrowUpward, null, Modifier.padding(start = 4.dp).size(18.dp))
                            }
                        }
                    }
                }
            }
        }
        Text(when {
            info.openAIVoice && info.photos -> "Sends questions, notes, photos and voice to OpenAI."
            info.openAIVoice -> "Sends questions, notes and voice to OpenAI."
            else -> "Ask for a reply or send a one-way note."
        }, color = colors.onSurfaceVariant, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodySmall)
    }
}

@Composable internal fun ProgramTurn(turn: Exchange, name: String) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(Modifier.fillMaxWidth().padding(start = 32.dp), horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(5.dp)) {
            if (turn.photo != null) ProgramAttachment(turn.photo)
            Surface(shape = RoundedCornerShape(21.dp, 21.dp, 6.dp, 21.dp), color = colors.primary.copy(alpha = .12f)) {
                Row(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(7.dp), Alignment.CenterVertically) {
                    if (turn.voice) Icon(Icons.Rounded.GraphicEq, null, Modifier.size(18.dp))
                    SelectionContainer { Text(turn.question) }
                }
            }
        }
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            if (turn.tell) Icon(Icons.AutoMirrored.Rounded.Send, null, Modifier.size(18.dp)) else ProgramMark(30.dp)
            Column(Modifier.weight(1f)) {
                if (!turn.tell) Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (turn.active) CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 2.dp)
                    Text(turn.status, color = if (turn.stage == Stage.FAILED) colors.error else colors.onSurfaceVariant,
                        style = MaterialTheme.typography.labelMedium)
                }
            }
            if (turn.stage == Stage.ANSWER && turn.response.isNotEmpty()) ProgramCopy(turn.response, "Copy answer")
        }
        if (turn.sendingPhoto) LinearProgressIndicator(progress = { turn.photoPercent / 100f },
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Sending photo" })
        if (turn.failure != null) Text(turn.failure, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        when {
            turn.response.isNotEmpty() -> ProgramMarkdown(turn.response)
            turn.voice && turn.stage == Stage.ANSWER -> Text("Voice reply ended without captions.", color = colors.onSurfaceVariant)
        }
    }
}

@Composable internal fun ProgramFeed(call: Exchange?, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val scroll = rememberScrollState()
    val dragged by scroll.interactionSource.collectIsDraggedAsState()
    val scope = rememberCoroutineScope()
    var follow by remember(call?.id) { mutableStateOf(true) }
    LaunchedEffect(dragged, scroll.isScrollInProgress) {
        if (dragged) follow = false
        else if (!scroll.isScrollInProgress && !scroll.canScrollForward) follow = true
    }
    LaunchedEffect(call?.id, scroll.maxValue, follow) {
        if (call != null && follow && !dragged) scroll.scrollTo(scroll.maxValue)
    }
    Box(modifier.widthIn(max = 680.dp).fillMaxWidth()) {
        Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = 20.dp, vertical = 18.dp),
            verticalArrangement = Arrangement.spacedBy(30.dp), content = content)
        if (call != null && !follow && scroll.canScrollForward) {
            FilledTonalIconButton({ scope.launch { scroll.animateScrollTo(scroll.maxValue); follow = true } },
                Modifier.align(Alignment.BottomCenter).padding(4.dp).shadow(2.dp, CircleShape)) {
                Icon(Icons.Rounded.ArrowDownward, "Latest answer")
            }
        }
    }
}
