// Private agent traffic is separate from chat history and attachments. Only the last eight turns
// with each reachable program are kept. A receipt can never complete a question.
package technology.tiny.mesh

import android.os.SystemClock
import androidx.compose.runtime.mutableStateMapOf
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import technology.tiny.bluetoothmessaging.*
import java.security.SecureRandom
import java.util.Base64

internal const val AGENT_MIME = "application/x-btm-agent+json"
internal const val AGENT_LIMIT = 16384
internal const val PHOTO_LIMIT = 10240
private val codec = Json { ignoreUnknownKeys = true }
private val hex = Regex("[0-9a-f]{32}")
private val random = SecureRandom()

@Serializable internal data class ProgramInfo(
    val v: Int, val name: String, val does: String, val voice: String? = null, val camera: String? = null, val captions: String? = null,
    @Transient val session: Long = 0, // Local only. A publisher cannot choose or reuse a permission.
) {
    val openAIVoice get() = voice == "openai-opus-v1"
    val photos get() = camera == "jpeg-v1"
    val liveVoice get() = openAIVoice && captions == "text-v1"
}

/** Repeated announcements can arrive via several relays. A changed description, capability or
 * connection gets a fresh local session, even if the original description is later reused. */
internal class ProgramSharing {
    private val current = mutableStateMapOf<PeerId, ProgramInfo>()
    private val approved = mutableStateMapOf<PeerId, Long>()
    private var nextSession = 0L
    val available: Map<PeerId, ProgramInfo> = current

    fun publish(peer: PeerId, info: ProgramInfo) {
        if (current[peer]?.copy(session = info.session) == info) return
        revoke(peer)
        current[peer] = info.copy(session = ++nextSession)
    }

    fun allows(peer: PeerId, info: ProgramInfo) = approved[peer] == info.session && current[peer] == info

    fun allow(peer: PeerId, info: ProgramInfo): Boolean {
        if (current[peer] != info) return false
        approved[peer] = info.session
        return true
    }

    fun revoke(peer: PeerId) { approved.remove(peer) }
    fun forget(peer: PeerId) { revoke(peer); current.remove(peer) }
}

// A normal chat or walkie-talkie packet must never open a model session.
internal data class ProgramVoice(val peer: PeerId, val id: String?, val photo: Boolean)

/** Keep the first words locally until a deliberate hold has produced at least 240 ms of Opus.
 * An unready private session keeps the START packet at the head of the queue for the next try. */
internal class ProgramVoiceHold(val peer: PeerId, val info: ProgramInfo, val photo: ByteArray?, private val pressedAt: Long) {
    fun start(now: Long, audio: ArrayDeque<StreamPacket>, sendFirst: (StreamPacket) -> Boolean): Boolean {
        // Each program packet is three complete 20 ms frames, independent of recorder startup time.
        if (now - pressedAt < 240 || audio.size < 4) return false
        val first = audio.first()
        if (!first.isStart || first.isEnd || first.codec != Codec.OPUS || first.seq != 0 || first.data.isEmpty()) return false
        if (!sendFirst(first)) return false
        audio.removeFirst()
        return true
    }
}

private fun voiceHeader(id: String?, photo: Boolean) =
    if (id == null) byteArrayOf(66, 84, 77, 86, 1)
    else byteArrayOf(66, 84, 77, 86, 2, if (photo) 1 else 0) + id.encodeToByteArray()

internal fun programVoiceDatagram(packet: StreamPacket, id: String? = null, photo: Boolean = false) =
    voiceHeader(id, photo) + packet.encode()

@Serializable private data class Packet(
    val v: Int, val type: String, val id: String, val path: List<String>, val text: String,
    val stream: Boolean = false, val seq: Int? = null, val live: String? = null, val jpeg: String? = null,
)

internal fun programRequest(id: String, from: PeerId, text: String, tell: Boolean, photo: ByteArray? = null, voice: Boolean = false): ByteArray? {
    if (photo != null && (tell || photo.size !in 1..PHOTO_LIMIT)) return null
    if (voice && (photo == null || text.isNotEmpty())) return null
    val type = if (voice) "voice-image" else if (tell) "tell" else "ask"
    val packet = Packet(1, type, id, listOf(from.hex), text, stream = type == "ask", live = if (type == "ask") "text-v1" else null,
        jpeg = photo?.let { Base64.getEncoder().encodeToString(it) })
    return codec.encodeToString(packet).encodeToByteArray().takeIf { it.size <= AGENT_LIMIT }
}

internal fun announcement(from: PeerId, topic: String, data: ByteArray): ProgramInfo? {
    if (topic != "agents/${from.hex}" || data.size > 320) return null
    return runCatching { codec.decodeFromString<ProgramInfo>(data.decodeToString(throwOnInvalidSequence = true)) }
        .getOrNull()?.takeIf { it.v == 1 && it.name.isNotBlank() }
}

// Keep ordinary live typing on its own path, including the empty end packet.
internal fun StreamPacket.isProgramFrame(): Boolean =
    codec == Codec.TEXT && data.size >= 22 && data[16] == 58.toByte() && data[21] == 58.toByte() &&
        (0..20).all { it == 16 || data[it].toInt() in 48..57 || data[it].toInt() in 97..102 }

internal enum class Stage(val title: String) {
    RECORDING("Listening…"),
    SENDING("Sending…"), WAITING("Waiting for an answer…"), STREAMING("Answering…"),
    ANSWER("Answer"), DELIVERED("Note delivered to device"), FAILED("Couldn’t complete request")
}

internal data class Exchange(
    val id: String, val question: String, val tell: Boolean, val transfer: Int?, val deadline: Long,
    val stage: Stage = Stage.SENDING, val response: String = "", val sequence: Int = 0, val lastPacket: Int = -1,
    val photo: ByteArray? = null, val voice: Boolean = false, val photoPercent: Int = 0, val failure: String? = null,
) {
    val active get() = stage == Stage.RECORDING || stage == Stage.SENDING || stage == Stage.WAITING || stage == Stage.STREAMING
    val sendingPhoto get() = photo != null && transfer != null && photoPercent < 100 && active && stage != Stage.STREAMING
    val status get() = when {
        sendingPhoto -> "Sending photo…"
        stage == Stage.FAILED && response.isNotEmpty() -> "Incomplete answer"
        else -> stage.title
    }
    // Progress counts acknowledged bytes. Keep the last percent for the delivery receipt.
    fun sent(transfer: Int, bytes: Long, size: Long): Exchange {
        if (this.transfer != transfer || !sendingPhoto || size !in 1L..AGENT_LIMIT.toLong() || bytes !in 0L..size) return this
        return copy(photoPercent = (bytes * 100 / size).toInt().coerceIn(photoPercent, 99))
    }
    // Leave the last preview readable when the final transfer fails.
    fun failed(reason: String) = copy(stage = Stage.FAILED, failure = reason)
    fun expire(now: Long) = if (active && now >= deadline) failed("Timed out. The program may have received your message.") else this
    fun speech(data: ByteArray): StreamPacket? {
        if (!voice || !active) return null
        val header = voiceHeader(id, photo != null)
        if (data.size <= header.size || !header.indices.all { data[it] == header[it] }) return null
        return StreamPacket.decode(data.copyOfRange(header.size, data.size))?.takeIf { it.codec == Codec.OPUS }
    }
    fun released(hasAudio: Boolean) = when {
        stage != Stage.RECORDING -> this
        hasAudio -> copy(stage = Stage.WAITING)
        else -> failed("Hold the microphone a little longer to speak.")
    }
    fun receipt(success: Boolean) = when {
        voice && sendingPhoto -> if (success) copy(photoPercent = 100) else failed("The photo didn’t reach the program. Try again.")
        stage != Stage.SENDING -> this
        !success -> failed("Delivery could not be confirmed.")
        tell -> copy(stage = Stage.DELIVERED)
        else -> copy(stage = Stage.WAITING, photoPercent = if (photo != null) 100 else photoPercent)
    }
    // A datagram repeats recent text. Append only a matching overlap. A reliable
    // snapshot or the final answer fills any gap larger than the window.
    fun receive(packet: StreamPacket): Exchange {
        val frame = packet.data
        if (!active || tell || packet.codec != Codec.TEXT || packet.seq <= lastPacket ||
            packet.stream != id.takeLast(4).toIntOrNull(16) || frame.size !in 23..312 ||
            frame.decodeToString(0, 17) != "$id:" || frame[21] != 58.toByte()) return this
        val offset = frame.decodeToString(17, 21).toIntOrNull(16) ?: return this
        val prior = response.encodeToByteArray()
        if (offset !in 0..prior.size || offset + frame.size - 22 > AGENT_LIMIT) return this
        val overlap = prior.size - offset
        if (22 + overlap >= frame.size || (0 until overlap).any { frame[22 + it] != prior[offset + it] }) return this
        val delta = runCatching { frame.decodeToString(22 + overlap, throwOnInvalidSequence = true) }.getOrNull() ?: return this
        return copy(stage = Stage.STREAMING, response = response + delta, lastPacket = packet.seq)
    }

    fun receive(from: PeerId, bytes: ByteArray): Exchange {
        if (!active || tell || bytes.size > AGENT_LIMIT) return this
        val msg = runCatching { codec.decodeFromString<Packet>(bytes.decodeToString(throwOnInvalidSequence = true)) }.getOrNull() ?: return this
        if (msg.v != 1 || msg.id != id || msg.path.size !in 1..4 || msg.path.last() != from.hex || !msg.path.all(hex::matches)) return this
        return when (msg.type) {
            "progress" -> if (msg.seq != null && msg.seq > sequence && msg.text.encodeToByteArray().size >= response.encodeToByteArray().size)
                copy(stage = Stage.STREAMING, response = msg.text, sequence = msg.seq) else this
            "answer" -> copy(stage = Stage.ANSWER, response = msg.text)
            "error" -> failed(when (msg.text) {
                "busy" -> "The program is busy."
                "too long" -> "The message was too long."
                "photo" -> "The program couldn’t use this photo. Try taking another one."
                "loop" -> "The program stopped a loop."
                else -> "The program could not answer."
            })
            else -> this
        }
    }
}

// A valid signed announcement can arrive over a relay before the route to its sender.
internal class EarlyAnnouncements {
    private val pending = linkedMapOf<PeerId, Pair<ProgramInfo, Long>>()
    fun remember(peer: PeerId, info: ProgramInfo, now: Long) {
        pending.remove(peer)
        if (pending.size >= 64) pending.remove(pending.keys.first())
        pending[peer] = info to now + 120_000L
    }

    fun take(peer: PeerId, now: Long): ProgramInfo? =
        pending.remove(peer)?.takeIf { now < it.second }?.first

    fun forget(peer: PeerId) { pending.remove(peer) }
    fun clear() = pending.clear()
}

internal class Programs(private val model: AppModel, private val scope: CoroutineScope) {
    private val early = EarlyAnnouncements()
    val sharing = ProgramSharing()
    val available = sharing.available
    val history = mutableStateMapOf<PeerId, List<Exchange>>()
    val exchanges = mutableStateMapOf<PeerId, Exchange>()

    fun announce(event: MeshEvent.Published) {
        val info = announcement(event.from, event.topic, event.data) ?: return
        if (event.from == model.mesh?.localId) return
        if (event.from !in model.peers) return early.remember(event.from, info, SystemClock.elapsedRealtime())
        early.forget(event.from)
        publish(event.from, info)
    }

    fun connected(peer: PeerId) {
        early.take(peer, SystemClock.elapsedRealtime())?.let { publish(peer, it) }
    }

    private fun publish(peer: PeerId, info: ProgramInfo) {
        val previous = available[peer]
        sharing.publish(peer, info)
        if (previous != null && previous != available[peer]) model.talk.closeProgram(peer)
    }

    fun clear() {
        early.clear()
        available.keys.toList().forEach(::forget)
    }

    fun disconnected(peer: PeerId) {
        val call = exchanges[peer]
        if (call == null || !call.active) { forget(peer); return }
        scope.launch {
            delay((call.deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
            if (exchanges[peer]?.id == call.id && peer !in model.peers) forget(peer)
        }
    }

    fun forget(peer: PeerId) {
        early.forget(peer)
        sharing.forget(peer)
        model.talk.closeProgram(peer)
        history.remove(peer)
        val call = exchanges.remove(peer) ?: return
        if (call.active && call.transfer != null) runCatching { model.mesh?.cancel(call.transfer, peer, true) }
    }

    private fun newId() = ByteArray(8).also(random::nextBytes).joinToString("") { "%02x".format(it) }

    private fun begin(peer: PeerId, call: Exchange) {
        exchanges[peer]?.let { history[peer] = (history[peer].orEmpty() + it).takeLast(7) }
        exchanges[peer] = call
        val id = call.id
        val deadline = call.deadline
        scope.launch {
            delay((deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
            exchanges[peer]?.takeIf { it.id == id }?.let { exchanges[peer] = it.expire(SystemClock.elapsedRealtime()) }
        }
    }

    fun send(peer: PeerId, message: String, tell: Boolean, photo: ByteArray? = null): Boolean {
        val radio = model.mesh ?: return false
        val info = available[peer] ?: return false
        if (!sharing.allows(peer, info)) return false
        val text = message.trim().ifEmpty { if (photo != null) "What do you see?" else return false }
        if (peer !in model.peers || peer.hex in model.blocked || exchanges[peer]?.active == true || (photo != null && (!info.photos || tell))) return false
        val id = newId()
        val bytes = programRequest(id, radio.localId, text, tell, photo)
        if (bytes == null) { model.alert = "Shorten the message to fit the request in 16 KiB."; return false }
        val transfer = try { radio.send(bytes, peer, mime = AGENT_MIME, timeoutMs = 30000) }
            catch (_: MeshException) { model.alert = "Couldn’t send. Check the connection to the program."; return false }
        val limit = if (tell) 30000L else 120000L
        begin(peer, Exchange(id, text, tell, transfer, SystemClock.elapsedRealtime() + limit, photo = photo))
        return true
    }

    fun canStartVoice(hold: ProgramVoiceHold): Boolean {
        val peer = hold.peer
        val info = hold.info
        return model.mesh != null && sharing.allows(peer, info) && info.openAIVoice && peer in model.peers &&
            peer.hex !in model.blocked && exchanges[peer]?.active != true &&
            (hold.photo == null || (info.photos && info.liveVoice && hold.photo.size in 1..PHOTO_LIMIT))
    }

    /** Recheck the approved session and send the first tagged Opus packet before queuing any
     * attachment. The two may arrive in either order. A failed datagram leaves the photo local. */
    fun beginVoice(hold: ProgramVoiceHold, first: StreamPacket): ProgramVoice? {
        if (!canStartVoice(hold)) return null
        val radio = model.mesh ?: return null
        val peer = hold.peer
        val photo = hold.photo
        val id = if (hold.info.liveVoice) newId() else null
        val ticket = ProgramVoice(peer, id, photo != null)
        radio.datagram(programVoiceDatagram(first, id, ticket.photo), peer)
        if (id == null) return ticket
        val transfer = if (photo != null) {
            val bytes = programRequest(id, radio.localId, "", false, photo, voice = true) ?: return null
            try { radio.send(bytes, peer, mime = AGENT_MIME, timeoutMs = 30000) }
            catch (_: MeshException) { model.alert = "Couldn’t send the photo. Check the connection and try again."; return null }
        } else null
        begin(peer, Exchange(id, "Voice message", false, transfer, SystemClock.elapsedRealtime() + 90000,
            Stage.RECORDING, photo = photo, voice = true))
        return ticket
    }

    fun released(voice: ProgramVoice, hasAudio: Boolean) {
        val call = exchanges[voice.peer]?.takeIf { it.id == voice.id } ?: return
        exchanges[voice.peer] = call.released(hasAudio)
    }

    fun sent(event: MeshEvent.Sending) {
        val call = exchanges[event.to] ?: return
        exchanges[event.to] = call.sent(event.transfer, event.bytes, event.size)
    }

    fun receipt(peer: PeerId, transfer: Int, success: Boolean) {
        val call = exchanges[peer]?.takeIf { it.transfer == transfer } ?: return
        exchanges[peer] = call.expire(SystemClock.elapsedRealtime()).receipt(success)
    }

    fun received(event: MeshEvent.Stream) {
        val call = exchanges[event.from] ?: return
        exchanges[event.from] = call.expire(SystemClock.elapsedRealtime()).receive(event.packet)
    }

    fun received(msg: ReceivedMessage) {
        val file = (msg.payload as? Payload.Stored)?.file
        try {
            val call = exchanges[msg.from] ?: return
            if (msg.size !in 1L..AGENT_LIMIT.toLong()) return
            val data = when (val body = msg.payload) {
                is Payload.Data -> body.bytes
                is Payload.Stored -> body.file.inputStream().use { it.readBytes() }
            }
            exchanges[msg.from] = call.expire(SystemClock.elapsedRealtime()).receive(msg.from, data)
        } catch (_: java.io.IOException) {
            // A missing temporary file cannot complete an outstanding request.
        } finally { file?.delete() }
    }
}
