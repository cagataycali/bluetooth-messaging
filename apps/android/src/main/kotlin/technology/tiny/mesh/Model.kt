package technology.tiny.mesh

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.AtomicFile
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import technology.tiny.bluetoothmessaging.BleTransport
import technology.tiny.bluetoothmessaging.BluetoothState
import technology.tiny.bluetoothmessaging.HelpAnswer
import technology.tiny.bluetoothmessaging.HelpCall
import technology.tiny.bluetoothmessaging.Identity
import technology.tiny.bluetoothmessaging.LinkTransport
import technology.tiny.bluetoothmessaging.MeshEvent
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.MessageKind
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.MessengerOptions
import technology.tiny.bluetoothmessaging.Offer
import technology.tiny.bluetoothmessaging.Payload
import technology.tiny.bluetoothmessaging.Peer
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Place
import technology.tiny.bluetoothmessaging.ReceivedMessage
import technology.tiny.bluetoothmessaging.SafeNotice
import technology.tiny.bluetoothmessaging.StreamPacket
import technology.tiny.bluetoothmessaging.TransferFailure

/** For measuring, in debug builds only: what happened and when, never contents, names or IDs. */
fun record(line: () -> String) { if (BuildConfig.DEBUG) Log.d("Mesh", line()) }

@Serializable
data class ChatMessage(
    val mine: Boolean,
    val kind: MessageKind,
    val state: State,
    val id: String = UUID.randomUUID().toString(),
    val author: String = "",
    val authorName: String = "",
    val date: Long = System.currentTimeMillis(),
    val text: String = "",
    /** Inside [Files.attachments]. */
    val file: String? = null,
    val fileName: String = "",
    val mime: String = "",
    val size: Long = 0,
    /** A line about the chat, such as "Ada was talking", not something that was sent. */
    val note: Boolean = false,
    /** Public messages: how many phones in direct contact took it. */
    val passedTo: Int = 0,
) {
    /** A public message is PASSED on at best: nobody confirms that it was read. */
    enum class State { WAITING, SENDING, DELIVERED, PASSED, FAILED, RECEIVING, RECEIVED }

    /** A text that is nothing but a valid `geo:` URI is shown as a map. */
    val place: Place? by lazy { if (kind == MessageKind.TEXT && !note) Place.parse(text) else null }

    val summary: String
        get() = when (kind) {
            MessageKind.TEXT -> place?.let { if (it.label.isEmpty()) "Location" else "Location: ${it.label}" } ?: text
            MessageKind.IMAGE -> "Photo"
            MessageKind.VIDEO -> "Video"
            MessageKind.AUDIO -> "Voice message"
            else -> fileName.ifEmpty { "File" }
        }
}

@Serializable
data class Conversation(
    val id: String, val name: String, val verified: Boolean = false, val unread: Int = 0,
    val messages: List<ChatMessage> = emptyList(),
) {
    val peer: PeerId? get() = PeerId.parse(id)
    val isPublic get() = id == PUBLIC
    companion object {
        const val PUBLIC = "public"
        const val PUBLIC_BYTE_LIMIT = 320
    }
}

/** All conversations share the same transfer slots. Give each waiting peer one turn at a time. */
internal class WaitingPeers {
    enum class Step { EMPTY, ADVANCED, FULL }
    private val order = linkedSetOf<String>()
    fun remove(id: String) { order.remove(id) }
    fun drain(adding: String? = null, sendOne: (String) -> Step) {
        if (adding != null) order.add(adding)
        while (order.isNotEmpty()) {
            val id = order.first()
            when (sendOne(id)) {
                Step.FULL -> return
                Step.EMPTY -> order.remove(id)
                Step.ADVANCED -> { order.remove(id); order.add(id) }
            }
        }
    }
}

class Files(context: Context, demo: Boolean) {
    private val root = if (demo) File(context.cacheDir, "demo-${System.currentTimeMillis()}") else context.filesDir
    val emergency = File(root, "emergency.json")
    val attachments = File(root, "Attachments").apply { mkdirs() }
    val database = AtomicFile(File(root, "conversations.json"))
    fun new(extension: String) = File(attachments, "${UUID.randomUUID()}.$extension")
    /** Keeps only what is safe of a name that somebody else chose. */
    fun extensionOf(name: String) = name.substringAfterLast('.', "").filter { it.isLetterOrDigit() }.take(8).ifEmpty { "bin" }
}

/** Where the user is. The last element of [AppModel.stack] is on screen. */
sealed interface Screen {
    data object Chats : Screen
    data class Program(val peer: PeerId) : Screen
    data class Chat(val id: String) : Screen
    data class Verify(val id: String) : Screen
    /** Points to a person or to a fixed place. */
    data class Find(val selected: PeerId? = null, val place: Place? = null, val network: Boolean = false) : Screen
    data class Talk(val id: String) : Screen
    data class PickPlace(val conversation: String) : Screen
    data class ShowPlace(val place: Place) : Screen
    data object Status : Screen
    data object Guide : Screen
    data object Invite : Screen
    data object Emergency : Screen
    data class Incoming(val from: String? = null) : Screen
}

/** The state of the whole app. Use it on the main thread. [transport] is only given for the demo. */
class AppModel(private val context: Context, transport: LinkTransport? = null) {
    private val prefs = context.getSharedPreferences(if (transport != null) "demo" else "mesh", Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val notifier = Notifier(context)
    private val isDemo = transport != null

    val files = Files(context, isDemo)
    /** Unsent text survives switching chats, but never goes on disk or over the mesh. */
    val drafts = mutableStateMapOf<String, String>()
    val conversations = mutableStateListOf<Conversation>()
    internal val programs = Programs(this, scope)
    val peers = mutableStateMapOf<PeerId, Peer>()
    val progress = mutableStateMapOf<String, Float>()
    val stack = mutableStateListOf<Screen>(Screen.Chats)
    var bluetooth by mutableStateOf(BluetoothState.STARTING); private set
    /** Somebody next to us whose Mesh is too new or too old for ours, and when we noticed. */
    class OtherVersion(val newer: Boolean, val at: Long)
    private var lastOtherVersion by mutableStateOf<OtherVersion?>(null)
    /** Nobody tells us when that phone leaves, so this holds for ten minutes after the last contact. */
    fun otherVersion() = lastOtherVersion?.takeIf { SystemClock.elapsedRealtime() - it.at < 600_000 }
    var startupError by mutableStateOf<String?>(null); private set
    var alert by mutableStateOf<String?>(null)
    /** The person whom we are asked to confirm blocking. */
    var blocking by mutableStateOf<Pair<PeerId, String>?>(null)
    /** Grows when the map of the network may have changed. */
    var networkVersion by mutableStateOf(0); private set
    /** The app is on screen. */
    var active = false
        set(on) {
            field = on
            talk.visible(on)
            if (on) (stack.last() as? Screen.Chat)?.let { markRead(it.id) } else saveNow()
        }
    internal var appearance by mutableStateOf(Appearance.stored(prefs.getString("appearance", null))); private set
    internal fun chooseAppearance(choice: Appearance) {
        if (choice == appearance) return
        appearance = choice
        prefs.edit().putString("appearance", choice.name).apply()
    }

    var name by mutableStateOf(prefs.getString("name", "") ?: ""); private set

    var mesh: Messenger? = null; private set
    val id: PeerId? get() = mesh?.localId
    val finder = Finder(context) { updateService() }
    val talk = Talk(context, this)
    val tiles by lazy { Tiles(context) }
    val emergency = Emergency(context, this, notifier, files.emergency)

    private data class Transfer(val peer: PeerId, val number: Int, val outgoing: Boolean)
    private val transfers = HashMap<Transfer, String>()
    private val waitingPeers = WaitingPeers()
    private var saving: Job? = null
    var running = false; private set
    private val historyLoaded = try {
        load()
        true
    } catch (_: Exception) {
        startupError = "Mesh couldn’t read your chat history. The original file has been kept. Try reopening Mesh after unlocking your phone or updating the app."
        false
    }

    init {
        if (historyLoaded) try {
            val m = Messenger(
                if (isDemo) Identity.random() else Identity.keystore(context), displayName, transport ?: BleTransport(context),
                MessengerOptions(autoAcceptLimit = 100 shl 20, downloads = files.attachments, storeDataAsFiles = true),
            )
            mesh = m
            finder.mesh = m
            m.subscribe("agents/*")
            m.subscribe(PUBLIC_TOPIC)
            m.subscribe(Talk.PUBLIC_TOPIC)
            for (t in listOf(HelpCall.TOPIC, HelpAnswer.TOPIC, SafeNotice.TOPIC)) m.subscribe(t)
            scope.launch(Dispatchers.Default) { m.events.collect(::dispatch) }
        } catch (e: Exception) {
            startupError = "Could not open this device's identity: ${e.message}"
        }
    }

    /** People whose messages, calls and positions this phone ignores: code and the name they had. */
    var blocked by mutableStateOf(prefs.getString("blocked", null)?.let { json.decodeFromString<Map<String, String>>(it) }.orEmpty()); private set
    private fun keepBlocked(now: Map<String, String>) { blocked = now; prefs.edit().putString("blocked", json.encodeToString(now)).apply() }
    fun block(p: PeerId, name: String) {
        programs.forget(p)
        keepBlocked(blocked + (p.hex to name))
        if (stack.any { (it is Screen.Chat && it.id == p.hex) || (it is Screen.Program && it.peer == p) }) stack.removeRange(1, stack.size)
        finder.share(p, false)
        finder.theirs.remove(p)
        emergency.drop(p.hex)
        peers.remove(p)
        networkVersion++
        talk.inRange(p, false)
        notifier.clear(p.hex)
        delete(p.hex)
        val i = conversations.indexOfFirst { it.id == Conversation.PUBLIC }
        if (i >= 0) conversations[i] = conversations[i].let { c -> c.copy(messages = c.messages.filter { it.mine || it.author != p.hex }) }
        save()
    }
    fun unblock(id: String) {
        keepBlocked(blocked - id)
        mesh?.peers?.firstOrNull { it.id.hex == id }?.let(::seen)
    }
    /** True if the event comes from a blocked person and must not be shown. */
    private fun ignores(e: MeshEvent): Boolean {
        val from = when (e) {
            is MeshEvent.PeerUp -> e.peer.id
            is MeshEvent.PeerUpdated -> e.peer.id
            is MeshEvent.Offered -> e.offer.from
            is MeshEvent.Message -> e.message.from
            is MeshEvent.Published -> e.from
            is MeshEvent.Stream -> e.from
            is MeshEvent.Datagram -> e.from
            is MeshEvent.Located -> e.from
            is MeshEvent.Signal -> e.from
            else -> return false
        }
        if (from.hex !in blocked) return false
        if (e is MeshEvent.Offered) try {
            if (e.offer.accepted) mesh?.cancel(e.offer.transfer, e.offer.from, false) else mesh?.reject(e.offer)
        } catch (_: MeshException) {}
        if (e is MeshEvent.Message) (e.message.payload as? Payload.Stored)?.file?.delete()
        return true
    }

    private val displayName get() = name.ifEmpty { "Phone" }

    fun rename(to: String) {
        val n = to.trim()
        if (n.isEmpty() || n == name) return
        name = n
        prefs.edit().putString("name", n).apply()
        mesh?.rename(n)
    }

    /** Needs the Bluetooth permissions. Can be called any time, for example after they were granted. */
    fun start() {
        if (name.isEmpty() || startupError != null) return
        running = true
        prefs.edit().putBoolean(ON, true).apply()
        mesh?.start()
        updateService()
        if (!isDemo) ClosedReminder.plan(context)
        emergency.resume()
    }
    /** The user turned the mesh off. It stays off until the app is opened, also after a restart of the phone. */
    fun stop() {
        running = false
        prefs.edit().putBoolean(ON, false).apply()
        if (!isDemo) ClosedReminder.cancel(context)
        finder.stopSharing()
        mesh?.stop()
        programs.clear()
        peers.clear()
        networkVersion++
        saveNow()
    }
    /** The service keeps us running in the background. Its type depends on whether we share our position. */
    private fun updateService() { if (running && !isDemo) MeshService.update(context, withLocation = sharesLocation) }
    val sharesLocation get() = finder.sharing.isNotEmpty() || emergency.state.mine != null
    fun emergencyChanged() = updateService()

    // ---- Navigation ----

    fun go(s: Screen) { if (stack.last() != s) stack += s }
    fun back() { if (stack.size > 1) stack.removeAt(stack.size - 1) }
    fun openChat(id: String) {
        stack.removeRange(1, stack.size)
        stack += Screen.Chat(id)
        markRead(id)
    }
    fun open(p: Peer) { index(p.id.hex, p.name); openChat(p.id.hex) }

    // ---- Conversations ----

    fun conversation(id: String) = conversations.firstOrNull { it.id == id }
    fun nameOf(id: PeerId) = peers[id]?.name ?: conversation(id.hex)?.name ?: id.short
    private fun index(id: String, name: String? = null): Int {
        val i = conversations.indexOfFirst { it.id == id }
        if (i >= 0) return i
        conversations += Conversation(id, name ?: PeerId.parse(id)?.let { peers[it]?.name } ?: "Unknown")
        return conversations.size - 1
    }
    fun markRead(id: String) {
        val i = conversations.indexOfFirst { it.id == id }
        notifier.clear(id)
        if (i < 0 || conversations[i].unread == 0) return
        conversations[i] = conversations[i].copy(unread = 0)
        save()
    }
    fun delete(id: String) {
        drafts.remove(id)
        val c = conversation(id) ?: return
        c.messages.forEach { m -> fileOf(m)?.delete() }
        conversations.remove(c)
        save()
    }
    fun fileOf(m: ChatMessage): File? = m.file?.let { File(files.attachments, it) }
    /** True if the scanned code belongs to the person of this chat. */
    fun verify(scanned: String, expecting: String): Boolean {
        val i = conversations.indexOfFirst { it.id == expecting }
        if (i < 0 || scanned != "btm:$expecting") return false
        conversations[i] = conversations[i].copy(verified = true)
        save()
        return true
    }
    private fun edit(message: String, conversation: String, change: (ChatMessage) -> ChatMessage): ChatMessage? {
        val c = conversations.indexOfFirst { it.id == conversation }
        if (c < 0) return null
        val m = conversations[c].messages.indexOfLast { it.id == message }
        if (m < 0) return null
        val old = conversations[c].messages[m]
        val new = change(old)
        if (new.state != old.state) record(new, conversation)
        conversations[c] = conversations[c].copy(messages = conversations[c].messages.toMutableList().also { it[m] = new })
        save()
        return new
    }

    // ---- Sending ----

    /** False if it was not taken: keep the text, so that the person can change it. */
    fun send(text: String, to: String): Boolean {
        val t = text.trim()
        if (t.isEmpty()) return false
        if (to == Conversation.PUBLIC) {
            val bytes = t.encodeToByteArray().size
            if (bytes > Conversation.PUBLIC_BYTE_LIMIT) {
                alert = "Public messages can be up to ${Conversation.PUBLIC_BYTE_LIMIT} bytes. Shorten this message to send it."
                return false
            }
            append(ChatMessage(true, MessageKind.TEXT, ChatMessage.State.WAITING, text = t), to)
            publishWaiting()
        } else {
            append(ChatMessage(true, MessageKind.TEXT, ChatMessage.State.WAITING, text = t), to)
            transmitWaiting(to)
        }
        return true
    }
    /** If no phone took a message, it waits until somebody comes. */
    /** Publications of the last minute: the library still hands them to neighbours that have only just connected, so we do not send them again. */
    private class Held(val message: String, val until: Long)
    private val held = HashMap<Int, Held>()
    private fun publishWaiting() {
        val mesh = mesh ?: return
        main.removeCallbacks(publishAgain)
        if (mesh.stats.links == 0) return // see seen()
        val t = SystemClock.elapsedRealtime()
        held.values.removeAll { it.until <= t }
        for (m in conversation(Conversation.PUBLIC)?.messages.orEmpty()) {
            if (!m.mine || m.state != ChatMessage.State.WAITING || held.values.any { it.message == m.id }) continue
            try {
                val p = mesh.publish(m.text.encodeToByteArray(), PUBLIC_TOPIC)
                held[p.number] = Held(m.id, t + 60_000)
                if (p.passedTo > 0) edit(m.id, Conversation.PUBLIC) { it.copy(state = ChatMessage.State.PASSED, passedTo = p.passedTo) }
            } catch (e: MeshException) {
                if (e.code == MeshException.FULL) { main.postDelayed(publishAgain, 2000); return }
                edit(m.id, Conversation.PUBLIC) { it.copy(state = ChatMessage.State.FAILED) }
            }
        }
    }
    private fun passedOn(e: MeshEvent.PassedOn) {
        held[e.publication]?.let { h -> edit(h.message, Conversation.PUBLIC) { it.copy(state = ChatMessage.State.PASSED, passedTo = e.neighbors) } }
        emergency.passedOn(e)
    }
    private val publishAgain = Runnable { publishWaiting() }
    /** The library keeps only a few publications. One that still waits although somebody came is not among them. */
    private val publishForgotten = Runnable { held.clear(); publishWaiting() }
    /** [file] must be inside [Files.attachments]. */
    fun send(file: File, kind: MessageKind, mime: String, name: String, to: String) {
        append(ChatMessage(true, kind, ChatMessage.State.WAITING, file = file.name, fileName = name, mime = mime, size = file.length()), to)
        transmitWaiting(to)
    }
    fun retry(m: ChatMessage, conversation: String) {
        edit(m.id, conversation) { it.copy(state = ChatMessage.State.WAITING) }
        if (conversation == Conversation.PUBLIC) publishWaiting() else transmitWaiting(conversation)
    }
    fun cancel(m: ChatMessage, conversation: String) {
        val transfer = transfers.entries.firstOrNull { it.value == m.id }?.key
        transfer?.let {
            transfers.remove(it)
            try { mesh?.cancel(it.number, it.peer, it.outgoing) } catch (_: MeshException) {} // it ended just now
        }
        progress.remove(m.id)
        edit(m.id, conversation) { it.copy(state = ChatMessage.State.FAILED) }
        if (transfer?.outgoing == true) waitingPeers.drain(sendOne = ::sendOne)
    }
    private fun append(m: ChatMessage, to: String, name: String? = null) {
        val i = index(to, name)
        val c = conversations[i]
        if (!m.note) record(m, to)
        val seen = m.mine || (active && (stack.last() as? Screen.Chat)?.id == to)
        conversations[i] = c.copy(messages = c.messages + m, unread = if (seen) c.unread else c.unread + 1)
        save()
    }
    /** entry <out or in> <type> <bytes> <state> <milliseconds since it was created here> <reach> */
    private fun record(m: ChatMessage, conversation: String) = record {
        val type = when (m.kind) {
            MessageKind.TEXT -> if (m.place != null) "place" else "text"
            MessageKind.IMAGE -> "photo"; MessageKind.VIDEO -> "video"; MessageKind.AUDIO -> "voice"; else -> "file"
        }
        val bytes = if (m.kind == MessageKind.TEXT) m.text.encodeToByteArray().size.toLong() else m.size
        val hops = PeerId.parse(conversation)?.let { peers[it]?.hops }
        val reach = when { conversation == Conversation.PUBLIC -> "everyone"; hops == null -> "unknown"; hops == 0 -> "direct"; else -> "via $hops" }
        "entry ${if (m.mine) "out" else "in"} $type $bytes ${m.state.name.lowercase()} ${System.currentTimeMillis() - m.date} $reach"
    }
    /** Hand over everything queued for a peer that is in range now. */
    private fun transmitWaiting(id: String) {
        waitingPeers.drain(id, ::sendOne)
    }
    private fun sendOne(id: String): WaitingPeers.Step {
        val peer = PeerId.parse(id)?.takeIf { it in peers } ?: return WaitingPeers.Step.EMPTY
        val mesh = mesh ?: return WaitingPeers.Step.EMPTY
        val m = conversation(id)?.messages?.firstOrNull { it.state == ChatMessage.State.WAITING }
            ?: return WaitingPeers.Step.EMPTY
        try {
            val f = fileOf(m)
            val x = if (f != null) mesh.send(f, peer, m.kind, m.mime, m.fileName) else mesh.send(m.text, peer)
            transfers[Transfer(peer, x, true)] = m.id
            edit(m.id, id) { it.copy(state = ChatMessage.State.SENDING) }
        } catch (e: Exception) {
            if ((e as? MeshException)?.code == MeshException.FULL) return WaitingPeers.Step.FULL
            edit(m.id, id) { it.copy(state = ChatMessage.State.FAILED) }
        }
        return WaitingPeers.Step.ADVANCED
    }

    // ---- Events ----

    /** Runs on a background thread. Live packets must not wait for the screen. */
    private fun dispatch(e: MeshEvent) {
        if (ignores(e)) return
        when {
            e is MeshEvent.Stream && e.packet.isProgramFrame() -> main.post { handle(e) }
            e is MeshEvent.Stream -> talk.received(e.packet, e.from, e.from.hex, null)
            e is MeshEvent.Published && e.topic == Talk.PUBLIC_TOPIC ->
                StreamPacket.decode(e.data)?.let { talk.received(it, e.from, Conversation.PUBLIC, e.name.ifEmpty { null }) }
            else -> main.post { handle(e) }
        }
    }
    internal fun handle(e: MeshEvent) {
        if (ignores(e)) return // somebody may have been blocked since it arrived
        when (e) {
            is MeshEvent.Bluetooth -> bluetooth = e.state
            is MeshEvent.PeerUp -> seen(e.peer)
            is MeshEvent.PeerUpdated -> seen(e.peer)
            is MeshEvent.PeerDown -> { programs.disconnected(e.id); peers.remove(e.id); networkVersion++; talk.inRange(e.id, false) }
            is MeshEvent.Secured -> {}
            is MeshEvent.Located -> finder.received(e.position, e.from)
            is MeshEvent.Signal -> finder.heard(e.from, e.rssi)
            is MeshEvent.Offered -> offered(e.offer)
            is MeshEvent.Receiving -> setProgress(Transfer(e.from, e.transfer, false), e.bytes, e.size)
            is MeshEvent.Sending -> {
                programs.sent(e)
                setProgress(Transfer(e.to, e.transfer, true), e.bytes, e.size)
            }
            is MeshEvent.Message -> received(e.message)
            is MeshEvent.Delivered -> {
                programs.receipt(e.to, e.transfer, true)
                finish(Transfer(e.to, e.transfer, true)) { it.copy(state = ChatMessage.State.DELIVERED) }
                waitingPeers.drain(sendOne = ::sendOne)
            }
            // A timeout means the peer went away: keep the message and send it when they return.
            is MeshEvent.Failed -> {
                if (e.outgoing) programs.receipt(e.peer, e.transfer, false)
                finish(Transfer(e.peer, e.transfer, e.outgoing)) {
                    it.copy(state = if (e.outgoing && e.reason == TransferFailure.TIMEOUT) ChatMessage.State.WAITING else ChatMessage.State.FAILED)
                }
                if (e.outgoing) {
                    if (e.reason == TransferFailure.TIMEOUT) waitingPeers.remove(e.peer.hex)
                    waitingPeers.drain(sendOne = ::sendOne)
                }
            }
            is MeshEvent.Published -> if (e.topic.startsWith("agents/")) programs.announce(e) else if (e.topic != PUBLIC_TOPIC) emergency.received(e) else {
                val author = e.name.ifEmpty { nameOf(e.from) } // somebody we have never heard of before
                val m = ChatMessage(false, MessageKind.TEXT, ChatMessage.State.RECEIVED, author = e.from.hex, authorName = author, text = e.data.decodeToString())
                append(m, Conversation.PUBLIC)
                notify(author, "Public: ${m.summary}", Conversation.PUBLIC)
            }
            is MeshEvent.PassedOn -> passedOn(e)
            is MeshEvent.OtherVersion -> lastOtherVersion = OtherVersion(e.newer, SystemClock.elapsedRealtime())
            is MeshEvent.Stream -> programs.received(e)
            is MeshEvent.Datagram -> talk.programReply(e.from, e.data)
        }
    }
    private fun seen(p: Peer) {
        val wasNear = peers[p.id]?.hops == 0
        peers[p.id] = p
        programs.connected(p.id)
        networkVersion++
        talk.inRange(p.id, true)
        val i = conversations.indexOfFirst { it.id == p.id.hex }
        if (i >= 0 && conversations[i].name != p.name) { conversations[i] = conversations[i].copy(name = p.name); save() }
        transmitWaiting(p.id.hex)
        if (p.hops == 0 && !wasNear) { publishWaiting(); main.removeCallbacks(publishForgotten); main.postDelayed(publishForgotten, 5000); emergency.someoneCame() }
    }
    private fun offered(o: Offer) {
        if (o.kind == MessageKind.TEXT) return
        if (!o.accepted) { try { mesh?.reject(o) } catch (_: MeshException) {}; return }
        if (o.kind == MessageKind.DATA && o.mime == AGENT_MIME) {
            if (o.size > AGENT_LIMIT) runCatching { mesh?.cancel(o.transfer, o.from, false) }
            return
        }
        if (o.mime == BENCHMARK) return
        val m = ChatMessage(false, o.kind, ChatMessage.State.RECEIVING, author = o.from.hex, fileName = o.name, mime = o.mime, size = o.size)
        transfers[Transfer(o.from, o.transfer, false)] = m.id
        append(m, o.from.hex)
    }
    private fun setProgress(t: Transfer, bytes: Long, size: Long) {
        val id = transfers[t] ?: return
        if (size > 0) progress[id] = bytes.toFloat() / size
    }
    private fun finish(t: Transfer, change: (ChatMessage) -> ChatMessage): ChatMessage? {
        val id = transfers.remove(t) ?: return null
        progress.remove(id)
        return edit(id, t.peer.hex, change)
    }
    private fun received(m: ReceivedMessage) {
        if (m.kind == MessageKind.DATA && m.mime == AGENT_MIME) return programs.received(m)
        val stored = (m.payload as? Payload.Stored)?.file
        if (m.mime == BENCHMARK) { stored?.delete(); return }
        val c = m.from.hex
        val text = m.text
        val summary = if (text != null) {
            talk.typed.remove(c)
            ChatMessage(false, MessageKind.TEXT, ChatMessage.State.RECEIVED, author = c, text = text).also { append(it, c) }.summary
        } else {
            val f = stored ?: return
            val known = finish(Transfer(m.from, m.transfer, false)) { it.copy(file = f.name, state = ChatMessage.State.RECEIVED) }
            (known ?: ChatMessage(false, m.kind, ChatMessage.State.RECEIVED, author = c, file = f.name, fileName = m.name, mime = m.mime, size = m.size)
                .also { append(it, c) }).summary
        }
        notify(conversation(c)?.name ?: "Mesh", summary, c)
    }
    fun notify(title: String, body: String, conversation: String) { if (!active) notifier.message(title, body, conversation) }

    private val lastVoice = mutableMapOf<String, Long>()
    /** Somebody talks and this phone stays silent. A chat gets one line for the turns of five minutes, and at most one notification a minute. */
    fun missedVoice(from: PeerId, name: String?, conversation: String) = main.post {
        val who = name ?: nameOf(from)
        val last = conversation(conversation)?.messages?.lastOrNull()
        val date = System.currentTimeMillis()
        if (last?.note == true && last.author == from.hex && date - last.date < 300_000) edit(last.id, conversation) { it.copy(date = date) }
        else append(ChatMessage(false, MessageKind.TEXT, ChatMessage.State.RECEIVED, author = from.hex, text = "$who was talking", note = true), conversation, who)
        val t = SystemClock.elapsedRealtime()
        if (t - (lastVoice[conversation] ?: -60_000L) < 60_000) return@post
        lastVoice[conversation] = t
        if (active && (stack.last() as? Screen.Chat)?.id == conversation) return@post // the chat itself shows it
        notifier.message("$who is talking", (if (conversation == Conversation.PUBLIC) "To everyone nearby. " else "") + "Open the walkie-talkie to listen.", conversation)
    }

    // ---- Storage ----

    private fun load() {
        val stored = readHistory(files.database.baseFile, files.database::readFully)
        conversations += stored.map { c ->
            c.copy(messages = c.messages.map { // whatever was in flight when the app ended
                when (it.state) {
                    ChatMessage.State.SENDING -> it.copy(state = ChatMessage.State.WAITING)
                    ChatMessage.State.RECEIVING -> it.copy(state = ChatMessage.State.FAILED)
                    else -> it
                }
            })
        }
        if (conversation(Conversation.PUBLIC) == null) conversations.add(0, Conversation(Conversation.PUBLIC, "Everyone nearby"))
    }
    private fun save() {
        saving?.cancel()
        saving = scope.launch {
            delay(300)
            val copy = conversations.toList()
            withContext(Dispatchers.IO) { write(copy) }
        }
    }
    private fun saveNow() { saving?.cancel(); val copy = conversations.toList(); scope.launch(Dispatchers.IO) { write(copy) } }
    @Synchronized private fun write(c: List<Conversation>) {
        if (!historyLoaded) return
        val out = try { files.database.startWrite() } catch (_: java.io.IOException) { return }
        try {
            out.write(json.encodeToString(c).encodeToByteArray())
            files.database.finishWrite(out)
        } catch (_: java.io.IOException) { files.database.failWrite(out) }
    }

    companion object {
        const val PUBLIC_TOPIC = "chat/public"
        private const val ON = "on"
        fun wasOn(context: Context) = context.getSharedPreferences("mesh", Context.MODE_PRIVATE).getBoolean(ON, false)
        const val BENCHMARK = "application/x-benchmark" // speed tests: receive and discard
        private val json = Json { ignoreUnknownKeys = true }
        internal fun readHistory(file: File, read: () -> ByteArray): List<Conversation> {
            val data = try { read() } catch (e: FileNotFoundException) {
                // AtomicFile also looks for a legacy backup. An inaccessible file is not a first run.
                if (java.nio.file.Files.notExists(file.toPath()) &&
                    java.nio.file.Files.notExists(File(file.path + ".bak").toPath())) return emptyList()
                throw e
            }
            return json.decodeFromString(data.decodeToString(throwOnInvalidSequence = true))
        }
    }
}

/** "Nearby", "Via 2 devices" and so on. */
fun reach(p: Peer?) = when (p?.hops) {
    null -> "Out of range"
    0 -> "Nearby"
    1 -> "Via 1 device"
    else -> "Via ${p.hops} devices"
}
