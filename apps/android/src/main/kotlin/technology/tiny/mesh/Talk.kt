package technology.tiny.mesh

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import androidx.camera.core.ImageProxy
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import technology.tiny.bluetoothmessaging.Codec
import technology.tiny.bluetoothmessaging.JitterBuffer
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.StreamPacket
import kotlin.random.Random

/**
 * Walkie-talkie: live voice, small video and text as it is typed. Only one side talks at a time, so the
 * loudspeaker never gets back into the microphone. Nothing is recorded. docs/APP.md has the rules.
 *
 * A conversation is the hex ID of a person, or [Conversation.PUBLIC].
 */
class Talk(private val context: Context, private val model: AppModel) {
    data class Speaker(val from: PeerId, val name: String)
    data class Typed(val text: String, val live: Boolean)

    /** Who is talking right now, per conversation. */
    val speakers = mutableStateMapOf<String, Speaker>()
    /** The conversation we are talking to, or null. */
    var talkingTo by mutableStateOf<String?>(null); private set
    var level by mutableStateOf(0f); private set
    var onAir by mutableStateOf(false); private set
    private var startedAt = 0L
    /** Chats whose live voice plays aloud even when their walkie-talkie is not on screen. */
    val listening = mutableStateMapOf<String, Boolean>()
    /** What others are typing. */
    val typed = mutableStateMapOf<String, Typed>()
    /** People whose video is on screen now. */
    val watching = mutableStateMapOf<String, Boolean>()
    var camera by mutableStateOf(false)

    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val mesh: Messenger? get() = model.mesh

    @Volatile private var onScreen: String? = null
    @Volatile private var programScreen = false
    @Volatile private var taggedVoice = false
    @Volatile private var visible = false
    @Volatile private var audible = emptySet<String>() // the same as listening, for other threads
    private val goneSince = HashMap<String, Long>()

    private val voices = HashMap<String, VoiceIn>()  // guarded by this
    private val ended = LinkedHashSet<String>()      // streams whose last packets may still arrive; guarded by this
    private var videoIn: VideoIn? = null             // guarded by this
    @Volatile private var voiceOut: VoiceOut? = null
    @Volatile private var videoOut: VideoOut? = null

    // ---- The screen ----

    fun open(conversation: String, program: Boolean = false, captions: Boolean = false) {
        onScreen = conversation
        programScreen = program
        taggedVoice = program && captions
        if (program) PeerId.parse(conversation)?.let { peer ->
            runCatching { mesh?.datagram(byteArrayOf(), peer) } // establish the private session before the first word
        }
    }
    internal fun closeProgram(peer: PeerId) {
        if (programScreen) close(peer.hex)
    }
    fun close(conversation: String) {
        if (onScreen != conversation) return
        onScreen = null
        programScreen = false
        taggedVoice = false
        stop()
        camera = false
        stopTyping()
    }
    /** The app came to the front or left it. */
    fun visible(on: Boolean) { visible = on; if (!on) stop() }

    fun listen(conversation: String, on: Boolean) {
        if (on) listening[conversation] = true else listening.remove(conversation)
        audible = listening.keys.toSet()
    }
    /** "Keep listening" ends when the person was away for ten minutes. */
    fun inRange(id: PeerId, here: Boolean) {
        if (!here && programScreen && talkingTo == id.hex) stop()
        for (c in listOf(id.hex, Conversation.PUBLIC)) {
            if (here) goneSince.remove(c) else if (c == id.hex || model.peers.isEmpty()) {
                val t = now()
                goneSince[c] = t
                main.postDelayed({ if (goneSince[c] == t) listen(c, false) }, 600_000)
            }
        }
    }
    private fun mayPlay(conversation: String) = (visible && onScreen == conversation) || conversation in audible

    // ---- Talking ----

    /** The caller has made sure that we may use the microphone. */
    fun start(conversation: String) = start(conversation, null) {}

    internal fun startProgram(peer: PeerId, info: ProgramInfo, photo: ByteArray?, photoSent: () -> Unit): Boolean {
        val hold = ProgramVoiceHold(peer, info, photo, now())
        if (onScreen != peer.hex || !visible || !context.granted(Manifest.permission.RECORD_AUDIO) ||
            !model.programs.canStartVoice(hold)) return false
        return start(peer.hex, hold, photoSent)
    }

    private fun start(conversation: String, hold: ProgramVoiceHold?, photoSent: () -> Unit): Boolean {
        if (talkingTo != null || conversation in speakers || (hold != null) != programScreen) return false
        val peer = PeerId.parse(conversation)
        val v = VoiceOut(conversation, hold, photoSent)
        if (hold != null) main.postDelayed(v.timeout, 30_000)
        voiceOut = v
        talkingTo = conversation
        startedAt = now()
        if (hold == null && camera && peer != null) videoOut = VideoOut(peer)
        record { "call out ${if (videoOut != null) "video" else "voice"} talking 0" }
        v.start()
        return true
    }
    fun stop() {
        if (talkingTo != null) record { "call out ${if (videoOut != null) "video" else "voice"} ended ${now() - startedAt}" }
        talkingTo = null
        voiceOut?.let { v ->
            v.stopping = true
            if (v.hold != null) main.removeCallbacks(v.timeout)
            v.ticket?.let { model.programs.released(it, v.hasAudio) }
        }
        voiceOut = null
        onAir = false
        level = 0f
        videoOut?.let { v -> Thread({ v.finish() }, "mesh-video-end").start() }
        videoOut = null
    }

    private fun send(p: StreamPacket, conversation: String, ticket: ProgramVoice? = null) {
        if (ticket != null) {
            mesh?.datagram(programVoiceDatagram(p, ticket.id, ticket.photo), ticket.peer)
            return
        }
        if (conversation == Conversation.PUBLIC) mesh?.publish(p, PUBLIC_TOPIC) else PeerId.parse(conversation)?.let { mesh?.send(p, it) }
    }
    /** Three times, because nobody repeats it if it gets lost. */
    private fun sendEnd(p: StreamPacket, conversation: String, ticket: ProgramVoice? = null) = repeat(3) {
        try { send(p, conversation, ticket) } catch (_: MeshException) {}
        Thread.sleep(30)
    }

    private inner class VoiceOut(val conversation: String, val hold: ProgramVoiceHold?, private val photoSent: () -> Unit) : Thread("mesh-voice-out") {
        val timeout = Runnable { if (voiceOut === this) this@Talk.stop() }
        @Volatile var ticket: ProgramVoice? = null
        @Volatile var stopping = false
        @Volatile var hasAudio = false
        private val stream = Random.nextInt(65536)
        private var seq = 0
        /** Speech from the moment in which encryption is still being set up. */
        private val early = ArrayDeque<StreamPacket>()

        @SuppressLint("MissingPermission")
        override fun run() {
            priority = MAX_PRIORITY
            val focus = focus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            val size = maxOf(AudioRecord.getMinBufferSize(Voice.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), Voice.FRAME * 8)
            val mic = try {
                AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, Voice.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
            } catch (e: RuntimeException) { null }
            if (mic?.state != AudioRecord.STATE_INITIALIZED) {
                mic?.release()
                audio.abandonAudioFocusRequest(focus)
                main.post { if (voiceOut === this) { this@Talk.stop(); model.alert = "The microphone can't be used right now." } }
                return
            }
            val frames = ArrayList<ByteArray>()
            val pcm = ShortArray(Voice.FRAME)
            var interrupted = false
            try {
                OpusEncoder().use { encoder ->
                    mic.startRecording()
                    if (hold != null) check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                    while (!stopping) {
                        if (mic.read(pcm, 0, pcm.size) != pcm.size) { interrupted = true; break }
                        if (hold != null) {
                            if (stopping) break
                            val sample = Voice.amplitude(pcm)
                            main.post { if (voiceOut === this) level = sample }
                        }
                        // The Tin program accepts up to three length-prefixed 100-byte frames.
                        for (frame in encoder.encode(pcm)) if (hold == null || frame.size in 1..100) frames += frame
                        while (frames.size >= Voice.FRAMES_PER_PACKET) {
                            packet(frames.take(Voice.FRAMES_PER_PACKET))
                            frames.subList(0, Voice.FRAMES_PER_PACKET).clear()
                        }
                    }
                }
            } catch (_: Exception) {
                // Permission, audio focus or the hardware codec can disappear after a press.
                interrupted = true
            } finally {
                runCatching { mic.stop() }
                mic.release()
                audio.abandonAudioFocusRequest(focus)
            }
            // An abandoned program hold must not fall through to personal voice, even for END.
            if (seq > 0 && (hold == null || ticket != null)) {
                sendEnd(StreamPacket(Codec.OPUS, StreamPacket.END, stream, seq and 0xffff, Voice.pack(frames)), conversation, ticket)
            }
            main.post {
                if (voiceOut === this) {
                    this@Talk.stop()
                    if (interrupted) model.alert = "Microphone interrupted. Try again when it’s available."
                }
            }
        }
        // Only the recorder waits for the main thread. Commit the first packet and the photo in
        // one main-thread turn with release, backgrounding and permission/capability changes.
        private fun commit(hold: ProgramVoiceHold, first: StreamPacket): Boolean = runBlocking(Dispatchers.Main) {
            if (voiceOut !== this@VoiceOut || stopping) return@runBlocking false
            if (!visible || !programScreen || onScreen != conversation || conversation in speakers ||
                !context.granted(Manifest.permission.RECORD_AUDIO)) {
                this@Talk.stop()
                return@runBlocking false
            }
            val started = try { model.programs.beginVoice(hold, first) } catch (e: MeshException) {
                // Keep the start of the sentence, up to the same 1.5 seconds as personal voice.
                if (early.size < 25 && (e.code == MeshException.NO_SESSION || e.code == MeshException.FULL)) return@runBlocking false
                model.alert = "Couldn’t reach the program. Check the connection and try again."
                null
            }
            if (started == null) {
                this@Talk.stop()
                return@runBlocking false
            }
            ticket = started
            hasAudio = true
            onAir = true
            if (started.photo) photoSent()
            true
        }

        private fun packet(frames: List<ByteArray>) {
            early += StreamPacket(Codec.OPUS, if (seq == 0) StreamPacket.START else 0, stream, seq++ and 0xffff, Voice.pack(frames))
            if (hold != null && ticket == null) {
                if (stopping || !hold.start(now(), early) { first -> commit(hold, first) }) return
            }
            if (early.size > 25) early.removeFirst()
            try {
                while (early.isNotEmpty()) { send(early.first(), conversation, ticket); hasAudio = true; early.removeFirst() }
            } catch (e: MeshException) {
                if (e.code != MeshException.NO_SESSION) early.removeFirst() // lost, as on any radio
            }
        }
    }

    /** One picture from the camera, upright. Called on the camera's thread. */
    fun frame(image: ImageProxy) { videoOut?.frame(image) }

    private inner class VideoOut(val peer: PeerId) {
        private val sender = VideoSender(Random.nextInt(65536)) { send(it, peer.hex) }
        private var encoder: H264Encoder? = null
        private var rate = Video.BITS
        private var last = 0L
        private var finished = false
        val number get() = sender.stream

        /** Comes about 30 times a second: 10 of these pictures are sent, the others give the time to send the rest of a large frame. */
        @Synchronized fun frame(i: ImageProxy) {
            val t = now()
            if (finished) return
            sender.pump(t)
            if (sender.busy || t - last < 1000 / Video.FPS - 10) return
            last = t
            val e = encoder ?: H264Encoder().also { encoder = it }
            if (rate != sender.bitRate) { rate = sender.bitRate; e.bitRate(rate) }
            if (sender.needsKey) e.keyFrame()
            val planes = Array(3) { p -> i.planes[p].let { Plane(it.buffer, it.rowStride, it.pixelStride) } }
            for (f in e.encode(t * 1000) { out -> copyScaled(planes, i.cropRect, out) }) sender.add(f.data, f.key, t)
        }
        @Synchronized fun keyFrame() = sender.keyRequested(now())
        @Synchronized fun finish() {
            finished = true
            encoder?.close()
            encoder = null
            if (sender.started) sendEnd(sender.finish(), peer.hex)
        }
    }

    // ---- Typing ----

    private var typingTo: String? = null
    private var draft = ""
    private var typeStream = 0
    private var typeSeq = 0
    private var typeAt = 0L

    /** Shows the other side what is in the text field now. */
    fun type(text: String, conversation: String) {
        if (typingTo != conversation) {
            stopTyping()
            if (text.isEmpty()) return
            typingTo = conversation
            typeStream = Random.nextInt(65536)
            typeSeq = 0
        }
        draft = text
        main.removeCallbacks(typeTick)
        main.postDelayed(typeTick, (typeAt + 200 - now()).coerceAtLeast(0))
    }
    /** Also repeats an unchanged text now and then: a packet may have been lost, and streams end after 2 s of silence. */
    private val typeTick = object : Runnable {
        override fun run() {
            val to = typingTo ?: return
            typeAt = now()
            val p = StreamPacket(Codec.TEXT, if (typeSeq == 0) StreamPacket.START else 0, typeStream, typeSeq and 0xffff, tail(draft))
            try { send(p, to); typeSeq++ } catch (_: MeshException) {}
            main.postDelayed(this, 1500)
        }
    }
    fun stopTyping() {
        val to = typingTo ?: return
        typingTo = null
        main.removeCallbacks(typeTick)
        val p = StreamPacket(Codec.TEXT, StreamPacket.END, typeStream, typeSeq and 0xffff, ByteArray(0))
        if (typeSeq > 0) Thread({ sendEnd(p, to) }, "mesh-text-end").start()
    }

    // ---- Receiving (on the mesh's event thread) ----

    fun received(p: StreamPacket, from: PeerId, conversation: String, name: String?) {
        if (taggedVoice && conversation == onScreen) return
        when (p.codec) {
            Codec.OPUS -> voice(p, from, conversation, name)
            Codec.H264 -> if (conversation != Conversation.PUBLIC) video(p, from)
            Codec.TEXT -> if (conversation != Conversation.PUBLIC) text(p, conversation)
            Codec.CONTROL -> videoOut?.takeIf { it.peer == from && it.number == p.stream && p.data.firstOrNull() == 1.toByte() }?.keyFrame()
        }
    }

    internal fun programReply(from: PeerId, data: ByteArray) {
        if (!visible || !programScreen || !taggedVoice || onScreen != from.hex) return
        val info = model.programs.available[from] ?: return
        val p = model.programs.exchanges[from]?.speech(data) ?: return
        voice(p, from, from.hex, info.name)
    }

    private fun voice(p: StreamPacket, from: PeerId, conversation: String, name: String?) {
        val key = "${from.hex}/${p.stream}"
        val fresh = synchronized(this) {
            if (key in ended) return
            val v = voices[conversation]
            if (v != null) { if (v.key == key) v.push(p); return } // somebody else is talking already
            if (p.isEnd) return
            VoiceIn(key, from, name, conversation).also { voices[conversation] = it; it.push(p) }
        }
        main.post { if (synchronized(this) { voices[conversation] } === fresh) speakers[conversation] = Speaker(from, name ?: model.nameOf(from)) }
        if (!mayPlay(conversation)) model.missedVoice(from, name, conversation)
        fresh.start()
    }

    private inner class VoiceIn(val key: String, val from: PeerId, name: String?, val conversation: String) : Thread("mesh-voice-in") {
        private val jitter = JitterBuffer(3)
        private var last = now()
        private var track: AudioTrack? = null
        private var decoder: OpusDecoder? = null
        private var focus: AudioFocusRequest? = null
        private var tail = ShortArray(0) // what was played last, to conceal a missing packet

        fun push(p: StreamPacket) = synchronized(jitter) { jitter.push(p); last = now() }

        override fun run() {
            priority = MAX_PRIORITY
            val started = now()
            record { "call in voice talking 0" }
            try {
                while (true) {
                    val p = synchronized(jitter) { if (now() - last > 2000) JitterBuffer.Pop.Done else jitter.pop() }
                    if (p == JitterBuffer.Pop.Done) break
                    if (mayPlay(conversation) && voiceOut == null) play(p) else { silence(); sleep(PACKET_MS) }
                }
                track?.run { stop(); sleep(150) } // plays what is still in its buffer
            } catch (e: IllegalStateException) { // the codec failed, for example because the packet was damaged on purpose
                Log.w("Mesh", "live voice ended: $e")
                record { "call in voice failed ${now() - started}" }
            } finally {
                silence()
                record { "call in voice ended ${now() - started}" }
                synchronized(this@Talk) {
                    voices.remove(conversation)
                    ended += key
                    if (ended.size > 64) ended.remove(ended.first())
                }
                main.post {
                    if (synchronized(this@Talk) { conversation !in voices }) {
                        speakers.remove(conversation)
                        if (conversation == onScreen && voiceOut == null) level = 0f
                    }
                }
            }
        }
        private fun play(p: JitterBuffer.Pop) {
            val t = track ?: newTrack().also { track = it; focus = focus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK); it.play() }
            val pcm = when (p) {
                is JitterBuffer.Pop.Packet -> (decoder ?: OpusDecoder().also { decoder = it }).decode(Voice.unpack(p.data))
                JitterBuffer.Pop.Lost -> fade(tail)
                else -> ShortArray(Voice.OUT_FRAME * Voice.FRAMES_PER_PACKET)
            }
            tail = if (p == JitterBuffer.Pop.Wait) ShortArray(0) else pcm
            if (pcm.isEmpty()) return sleep(PACKET_MS)
            if (programScreen && onScreen == conversation) {
                val sample = Voice.amplitude(pcm)
                main.post { if (onScreen == conversation && voiceOut == null) level = sample }
            }
            t.write(pcm, 0, pcm.size) // waits until there is room, which sets the pace
        }
        private fun fade(a: ShortArray) = ShortArray(a.size) { (a[it] * 0.6f * (a.size - it) / a.size).toInt().toShort() }
        private fun silence() {
            track?.release(); track = null
            decoder?.close(); decoder = null
            focus?.let(audio::abandonAudioFocusRequest); focus = null
        }
        private fun newTrack(): AudioTrack {
            val min = AudioTrack.getMinBufferSize(Voice.OUT_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            return AudioTrack.Builder().setAudioAttributes(SPEECH)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(Voice.OUT_RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(maxOf(min, Voice.OUT_FRAME * Voice.FRAMES_PER_PACKET * 2 * 3 / 2)).build()
        }
    }

    private fun focus(gain: Int) = AudioFocusRequest.Builder(gain).setAudioAttributes(SPEECH).build().also(audio::requestAudioFocus)

    /** Where the video goes while the walkie-talkie is on screen. */
    var surface: Surface? = null
        set(s) { synchronized(this) { field = s; if (s == null) videoIn?.release() } }

    private fun video(p: StreamPacket, from: PeerId) {
        if (onScreen != from.hex || !visible) return
        synchronized(this) {
            val key = "${from.hex}/${p.stream}"
            if (key in ended) return
            val v = videoIn?.takeIf { it.key == key } ?: if (p.isEnd) return else VideoIn(key, from, p.stream).also { videoIn?.release(); videoIn = it }
            if (p.isEnd) { v.release(); videoIn = null; ended += key; main.post { watching.remove(from.hex) } } else v.push(p)
        }
    }

    private inner class VideoIn(val key: String, val from: PeerId, val stream: Int) {
        private val frames = FrameAssembler()
        private var decoder: H264Decoder? = null
        private var askedAt = 0L
        private var last = 0L
        private var started = 0L
        private var shown = 0

        fun push(p: StreamPacket) {
            last = now()
            val f = frames.add(p)
            if (frames.needsKey) return askForKeyFrame()
            if (f == null) return
            val d = decoder ?: H264Decoder(surface ?: return frames.drop()) { synchronized(this@Talk) { release() } }.also { decoder = it }
            if (shown++ == 0) { started = last; record { "call in video talking 0" } }
            d.decode(f)
            main.post { watching[from.hex] = true }
            main.postDelayed({ synchronized(this@Talk) { if (videoIn === this && now() - last >= 2000) { release(); videoIn = null; watching.remove(from.hex) } } }, 2100)
        }
        private fun askForKeyFrame() {
            if (now() - askedAt < 1000) return
            askedAt = now()
            try { mesh?.send(StreamPacket(Codec.CONTROL, 0, stream, 0, byteArrayOf(1)), from) } catch (_: MeshException) {}
        }
        fun release() {
            if (shown > 0) record { "call in video ended ${last - started}, $shown pictures" }
            shown = 0
            decoder?.close(); decoder = null; frames.drop()
        }
    }

    private val lastText = HashMap<String, Pair<Int, Int>>()
    private val typedAt = HashMap<String, Long>()
    private fun text(p: StreamPacket, conversation: String) = main.post {
        val key = "$conversation/${p.stream}"
        val previous = lastText[conversation]
        if (p.isEnd) {
            if (previous?.first == p.stream) { typed.remove(conversation); lastText.remove(conversation) }
            synchronized(this) { ended += key }
            return@post
        }
        if (synchronized(this) { key in ended }) return@post
        if (previous?.first == p.stream && (p.seq - previous.second).toShort() <= 0) return@post
        lastText[conversation] = p.stream to p.seq
        val at = now()
        typedAt[conversation] = at
        typed[conversation] = Typed(p.data.decodeToString(), true)
        // The stream is over after 2 s, but the words stay readable a little longer.
        main.postDelayed({ if (typedAt[conversation] == at) typed[conversation]?.let { typed[conversation] = it.copy(live = false) } }, 2000)
        main.postDelayed({ if (typedAt[conversation] == at) { typed.remove(conversation); lastText.remove(conversation) } }, 20_000)
    }

    companion object {
        const val PUBLIC_TOPIC = "live/public"
        private const val PACKET_MS = 60L
        private val SPEECH = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
        private fun now() = SystemClock.elapsedRealtime()


        /** The last [StreamPacket.MAX] bytes of a text, not cutting a character into pieces. */
        fun tail(text: String): ByteArray {
            val b = text.encodeToByteArray()
            var from = maxOf(0, b.size - StreamPacket.MAX)
            while (from > 0 && from < b.size && b[from].toInt() and 0xc0 == 0x80) from++
            return b.copyOfRange(from, b.size)
        }
    }
}
