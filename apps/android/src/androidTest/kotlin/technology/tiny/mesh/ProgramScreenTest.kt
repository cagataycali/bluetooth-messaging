package technology.tiny.mesh

import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.os.SystemClock
import android.view.MotionEvent
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.text.AnnotatedString
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.*
import java.util.Base64
import kotlin.math.PI
import kotlin.math.sin

/** A private loopback program, one relay away. No external radio or provider calls. */
class ProgramScreenTest : DisplayTest(displaySize("width", 390f), displaySize("height", 844f), scale = 2f, font = displaySize("font", 1f)) {
    private val local = LoopbackTransport()
    override fun people() = AppModel(context, local).also { it.rename("Demo") }
    private fun see(words: String) = until(words, 10) { nodes().any { words in it.words() } }

    // The inbox is lazy. On short screens an announced program can be below the public room
    // and not yet composed. Exercise the same scrolling a person needs before tapping it.
    private fun pressVisible(words: String) {
        repeat(12) {
            val visible = main {
                nodes().any {
                    it.config.contains(SemanticsActions.OnClick) && words in it.words() &&
                        it.boundsInRoot.height >= minOf(it.size.height, 96) - 1 // 48 dp at this display's scale
                }
            }
            if (visible) return press(words)
            if (!scrollDown()) Thread.sleep(100)
        }
        throw AssertionError("Could not scroll to $words")
    }

    private fun type(text: String) = main {
        val field = nodes().first { it.config.contains(SemanticsActions.SetText) }
        assertTrue(field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString(text)))
    }

    private fun tap(vararg names: String) = main {
        val button = nodes().single { it.config.contains(SemanticsActions.OnClick) && it.words() in names }
        assertTrue(button.config[SemanticsActions.OnClick].action!!.invoke())
    }

    private fun approve(label: String) {
        see("Share with this program?")
        see("Bluetooth encryption ends at the program")
        pressVisible(label)
    }

    private fun seeMicrophone() = until("microphone control") {
        nodes().any { it.words() in listOf("Hold to talk", "Enable microphone") && it.boundsInRoot.height >= 96 }
    }

    private fun takePhoto() {
        see("Take photo")
        until("camera preview", 12) { nodes().any { "Take photo" in it.words() && !it.config.contains(androidx.compose.ui.semantics.SemanticsProperties.Disabled) } }
        press("Take photo")
        see("Remove photo")
    }

    private fun station(openChatFirst: Boolean = false, longHistory: Boolean = false, test: (Messenger, PeerId) -> Unit) = onDisplay {
        val via = LoopbackTransport()
        val air = LoopbackTransport()
        Messenger(Identity.random(), "Relay", via).use { relay ->
            Messenger(Identity.random(), "Tin", air).use { host ->
                main { model.start() }
                relay.start()
                host.start()
                LoopbackTransport.connect(local, via)
                LoopbackTransport.connect(via, air)
                until("two hops") { model.peers[host.localId]?.hops == 1 }
                if (longHistory) main {
                    repeat(24) { i ->
                        model.conversations.add(Conversation((i + 1).toString().padStart(32, '0'), "Contact ${i + 1}", verified = true))
                    }
                }
                if (openChatFirst) {
                    main {
                        model.open(model.peers.getValue(host.localId))
                        model.drafts[host.localId.hex] = "Personal draft"
                    }
                    see("Personal draft")
                }
                val info = """{"v":1,"name":"Tin Station","does":"Simulated answers, photos and voice","voice":"openai-opus-v1","captions":"text-v1","camera":"jpeg-v1"}"""
                host.publish(info.encodeToByteArray(), "agents/" + host.localId)
                if (openChatFirst) {
                    see("Open program")
                    onePicture("program-in-chat")
                    press("Open program")
                } else {
                    until("program announcement") { model.programs.available[host.localId]?.name == "Tin Station" }
                    if (longHistory) {
                        see("1 program")
                        assertVisibleButton("1 program")
                        onePicture("program-jump")
                        press("1 program")
                        until("program in view after jumping") {
                            nodes().any { "Tin Station" in it.words() && it.boundsInRoot.height >= it.size.height - 1 }
                        }
                        for (label in listOf("Voice", "Photos")) {
                            until("$label is fully visible") {
                                nodes(merged = false).any {
                                    it.words() == label && it.size.width > 0 && it.size.height > 0 &&
                                        it.boundsInRoot.width >= it.size.width - 1 && it.boundsInRoot.height >= it.size.height - 1
                                }
                            }
                        }
                        onePicture("program-list")
                        press("Tin Station")
                    } else pressVisible("Tin Station")
                }
                see("Start a voice chat")
                test(host, main { model.id!! })
            }
        }
    }

    private fun Messenger.request(): JsonObject = runBlocking {
        val event = withTimeout(12000) { events.first { it is MeshEvent.Message && it.message.mime == AGENT_MIME } } as MeshEvent.Message
        Json.parseToJsonElement((event.message.payload as Payload.Data).bytes.decodeToString()).jsonObject
    }

    private fun Messenger.finish(to: PeerId, id: String, answer: String) {
        val json = buildJsonObject {
            put("v", 1); put("type", "answer"); put("id", id); put("text", answer)
            putJsonArray("path") { add(localId.hex) }
        }
        send(json.toString().encodeToByteArray(), to, mime = AGENT_MIME)
        until("final answer") { model.programs.exchanges[localId]?.stage == Stage.ANSWER }
    }

    @Test fun jumpPastSavedChatsWithoutSharing() = station(longHistory = true) { host, _ ->
        main {
            assertNull(model.programs.exchanges[host.localId])
            assertFalse(model.programs.sharing.allows(host.localId, model.programs.available.getValue(host.localId)))
        }
    }

    @Test fun programFromChatKeepsPersonalDraftSeparate() = station(openChatFirst = true) { host, _ ->
        main {
            assertFalse(nodes().any { "Personal draft" in it.words() })
            assertNull(model.programs.exchanges[host.localId])
            model.back()
        }
        see("Personal draft")
    }

    @Test fun notesCanBeCancelledAndPermissionCanBeRevoked() = station { host, _ ->
        type("Save a seat")
        see("Save a seat")
        tap("Note", "Send note")
        see("Allow and send note")
        see("btm:" + host.localId.hex)
        see("Copy program ID")
        assertVisibleButton("Copy program ID")
        onePicture("program-sharing")
        press("Copy program ID")
        see("Copied")
        see("Allow and send note")
        press("Cancel")
        see("Save a seat")
        main {
            val info = model.programs.available.getValue(host.localId)
            assertFalse(model.programs.sharing.allows(host.localId, info))
            assertNull(model.programs.exchanges[host.localId])
        }
        tap("Note", "Send note")
        approve("Allow and send note")
        val note = host.request()
        assertEquals("tell", note.getValue("type").jsonPrimitive.content)
        assertEquals("Save a seat", note.getValue("text").jsonPrimitive.content)
        see("Note delivered to device")
        press("Program details")
        see("btm:" + host.localId.hex)
        see("Copy program ID")
        see("Report")
        see("Block Tin Station")
        onePicture("program-details")
        press("Ask before sharing again")
        press("Done")
        type("What time?")
        see("What time?")
        tap("Ask")
        see("Allow and ask")
        val stale = main { nodes().single { it.words() == "Allow and ask" }.config[SemanticsActions.OnClick].action!! }
        val replacement = """{"v":1,"name":"Tin Station","does":"Text only"}"""
        host.publish(replacement.encodeToByteArray(), "agents/" + host.localId)
        until("old approval was dismissed") {
            model.programs.available[host.localId]?.does == "Text only" && nodes().none { "Allow and ask" in it.words() }
        }
        main {
            stale()
            val updated = model.programs.available.getValue(host.localId)
            assertFalse(model.programs.sharing.allows(host.localId, updated))
            assertEquals(Stage.DELIVERED, model.programs.exchanges[host.localId]?.stage)
        }
        see("What time?")
        tap("Ask")
        see("Allow and ask")
    }

    @Test fun openingVoiceNeverStartsRecording() = station { host, _ ->
        pressVisible("Start a voice chat")
        see("Allow and open Voice")
        press("Cancel")
        pressVisible("Start a voice chat")
        approve("Allow and open Voice")
        seeMicrophone()
        onePicture("voice-on-entry")
        if (main { nodes().any { it.words() == "Enable microphone" } }) press("Enable microphone")
        main {
            assertNull(model.talk.talkingTo)
            assertNull(model.programs.exchanges[host.localId])
        }
        press("Done")
        see("Start a voice chat")
    }

    @Test fun program() = station { host, phone ->
        onePicture("program")
        main {
            assertFalse(model.programs.send(host.localId, "Before approval", false))
            assertFalse(model.programs.send(host.localId, "Note", true))
            assertFalse(model.programs.send(host.localId, "", false, byteArrayOf(1)))
            val info = model.programs.available.getValue(host.localId)
            assertFalse(model.programs.canStartVoice(ProgramVoiceHold(host.localId, info, byteArrayOf(1), 0)))
            assertNull(model.programs.exchanges[host.localId])
        }
        type("What can you do?")
        see("What can you do?")
        tap("Ask")
        approve("Allow and ask")
        val request = host.request()
        val id = request.getValue("id").jsonPrimitive.content
        assertEquals("text-v1", request.getValue("live").jsonPrimitive.content)
        assertFalse(request.containsKey("jpeg"))
        val preview = "## Lab hours\n\nThe **lab** stays open until six.\n\n- One relay\n- Two questions"
        val packet = StreamPacket(Codec.TEXT, StreamPacket.START, id.takeLast(4).toInt(16), 0, (id + ":0000:" + preview).encodeToByteArray())
        host.send(packet, phone)
        see("Answering")
        see("Lab hours")
        see("The lab stays open until six.")
        onePicture("stream")
        host.finish(phone, id, preview + "\n\n> Check the light.\n\n~~~js\nconst open = true\n~~~")
        see("Copy code")
        onePicture("answer")
        val frame = Bitmap.createBitmap(640, 480, Bitmap.Config.ARGB_8888)
        frame.eraseColor(Color.rgb(18, 140, 147))
        val photo = programJpeg(frame)!!
        assertTrue(photo.size <= PHOTO_LIMIT)
        main { assertTrue(model.programs.send(host.localId, "", false, photo)) }
        val ask = host.request()
        assertEquals("What do you see?", ask.getValue("text").jsonPrimitive.content)
        assertArrayEquals(photo, Base64.getDecoder().decode(ask.getValue("jpeg").jsonPrimitive.content))
        host.finish(phone, ask.getValue("id").jsonPrimitive.content, "A **teal** picture.")
        see("A teal picture.")
        onePicture("photo")
        press("Voice")
        seeMicrophone()
        onePicture("voice")
        main {
            val info = model.programs.available.getValue(host.localId)
            val hold = ProgramVoiceHold(host.localId, info, photo, 0)
            val first = StreamPacket(Codec.OPUS, StreamPacket.START, 8, 0, Voice.pack(List(3) { byteArrayOf(1) }))
            val ticket = model.programs.beginVoice(hold, first)!!
            model.programs.released(ticket, true)
        }
        val voice = host.request()
        assertEquals("voice-image", voice.getValue("type").jsonPrimitive.content)
        assertEquals(voice.getValue("id").jsonPrimitive.content, main { model.programs.exchanges[host.localId]?.id })
        host.finish(phone, voice.getValue("id").jsonPrimitive.content, "**Voice** over Bluetooth.")
        see("Voice over Bluetooth.")
        onePicture("caption")
        press("Done")
        see("Voice over Bluetooth.")
        main { assertNull(model.conversation(host.localId.hex)) }
    }

    @Test fun emulatedPhotoApproval() {
        assumeTrue(Build.HARDWARE == "ranchu" && arguments.getString("emulatorMedia") == "yes")
        station { host, phone ->
            pressVisible("Ask about a photo")
            takePhoto()
            type("Describe this")
            see("Describe this")
            tap("Ask")
            see("One attached photo")
            see("Allow and send photo")
            press("Cancel")
            see("Remove photo")
            see("Describe this")
            main { assertNull(model.programs.exchanges[host.localId]) }
            tap("Ask")
            approve("Allow and send photo")
            val image = host.request()
            assertEquals("Describe this", image.getValue("text").jsonPrimitive.content)
            assertTrue(Base64.getDecoder().decode(image.getValue("jpeg").jsonPrimitive.content).size in 1..PHOTO_LIMIT)
            host.finish(phone, image.getValue("id").jsonPrimitive.content, "A **picture**.")
            see("A picture.")
        }
    }

    private fun assertNothingSent(host: Messenger) {
        val unexpected = runBlocking {
            withTimeoutOrNull(500) {
                host.events.first {
                    (it is MeshEvent.Message && it.message.mime == AGENT_MIME) ||
                        (it is MeshEvent.Datagram && it.data.isNotEmpty()) || it is MeshEvent.Stream
                }
            }
        }
        assertNull("No photo, voice packet or stray personal END", unexpected)
        main {
            assertNull(model.talk.talkingTo)
            assertNull(model.programs.exchanges[host.localId])
        }
        see("Remove photo")
    }

    private fun quickTouch(peer: PeerId) = main {
        val center = nodes().single { it.words() == "Hold to talk" }.boundsInRoot.center
        val down = SystemClock.uptimeMillis()
        fun event(action: Int) {
            val e = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, center.x, center.y, 0)
            try { view.dispatchTouchEvent(e) } finally { e.recycle() }
        }
        event(MotionEvent.ACTION_DOWN)
        assertEquals(peer.hex, model.talk.talkingTo)
        event(MotionEvent.ACTION_UP)
        assertNull(model.talk.talkingTo)
    }

    // Explicitly opt in on an isolated AVD with emulated cameras and host audio disabled.
    @Test fun emulatedCameraAndMicrophone() {
        assumeTrue(Build.HARDWARE == "ranchu" && arguments.getString("emulatorMedia") == "yes")
        station { host, phone ->
            pressVisible("Start a voice chat")
            approve("Allow and open Voice")
            see("Hold to talk")
            press("Camera")
            takePhoto()
            onePicture("voice-photo")
            quickTouch(host.localId)
            assertNothingSent(host)
            // Screen-reader toggle actions can arrive within one composition.
            main {
                val toggle = nodes().single { it.words() == "Hold to talk" }.config[SemanticsActions.OnClick].action!!
                toggle()
                assertEquals(host.localId.hex, model.talk.talkingTo)
                toggle()
            }
            assertNothingSent(host)
            tap("Hold to talk")
            main { model.active = false; model.active = true }
            assertNothingSent(host)
            press("Hold to talk")
            until("audio accepted before sending photo", 8) {
                model.talk.onAir && model.programs.exchanges[host.localId]?.stage == Stage.RECORDING &&
                    nodes().none { "Remove photo" in it.words() }
            }
            see("Stop talking")
            press("Stop talking")
            val id = main { model.programs.exchanges.getValue(host.localId).id }
            // Either the reliable JPEG or any of the tagged Opus packets can arrive first.
            var image: JsonObject? = null
            val heard = mutableListOf<StreamPacket>()
            runBlocking {
                withTimeout(12000) {
                    host.events.first { e ->
                        if (e is MeshEvent.Message && e.message.mime == AGENT_MIME) {
                            assertNull(image)
                            image = Json.parseToJsonElement((e.message.payload as Payload.Data).bytes.decodeToString()).jsonObject
                        }
                        if (e is MeshEvent.Datagram && e.data.isNotEmpty()) {
                            assertEquals(phone, e.from)
                            assertArrayEquals(byteArrayOf(66, 84, 77, 86, 2, 1), e.data.copyOfRange(0, 6))
                            assertEquals(id, e.data.decodeToString(6, 22))
                            heard += StreamPacket.decode(e.data.copyOfRange(22, e.data.size))!!
                        }
                        assertFalse(e is MeshEvent.Stream)
                        image != null && heard.any { it.isEnd }
                    }
                }
            }
            assertEquals("voice-image", image!!.getValue("type").jsonPrimitive.content)
            assertEquals(id, image!!.getValue("id").jsonPrimitive.content)
            assertTrue(Base64.getDecoder().decode(image!!.getValue("jpeg").jsonPrimitive.content).size in 1..PHOTO_LIMIT)
            assertTrue(heard.first().isStart)
            assertEquals(listOf(0, 1, 2, 3), heard.take(4).map { it.seq })
            assertTrue(heard.take(4).all { it.codec == Codec.OPUS && Voice.unpack(it.data).size == Voice.FRAMES_PER_PACKET })
            val frames = OpusEncoder().use { encoder ->
                (0 until 55).flatMap { n ->
                    encoder.encode(ShortArray(Voice.FRAME) { (sin(2 * PI * 440 * (n * Voice.FRAME + it) / Voice.RATE) * 8000).toInt().toShort() })
                }
            }.chunked(3)
            frames.forEachIndexed { i, frame ->
                val flags = when (i) { 0 -> StreamPacket.START; frames.lastIndex -> StreamPacket.END; else -> 0 }
                val p = StreamPacket(Codec.OPUS, flags, 300, i, Voice.pack(frame))
                host.datagram(programVoiceDatagram(p, id, true), phone)
                Thread.sleep(60)
                if (i == 5) see("Speaking")
            }
            host.finish(phone, id, "A spoken **answer**.")
            see("A spoken answer.")
        }
    }
}

/** Large text pushes programs below the first screen even when there are only a few chats. */
class LargeTextProgramTest : DisplayTest(displaySize("width", 390f), displaySize("height", 844f), scale = 2f, font = 2f) {
    private val local = LoopbackTransport()
    override fun people() = AppModel(context, local).also { it.rename("Demo") }

    @Test fun jumpFromAShortInbox() = onDisplay {
        val air = LoopbackTransport()
        Messenger(Identity.random(), "Tin", air).use { host ->
            main { model.start() }
            host.start()
            LoopbackTransport.connect(local, air)
            until("in reach") { host.localId in model.peers }
            val info = """{"v":1,"name":"Tin Station","does":"Simulated answers"}"""
            host.publish(info.encodeToByteArray(), "agents/" + host.localId)
            until("program announcement") { model.programs.available[host.localId]?.name == "Tin Station" }
            until("a way to the programs") { nodes().any { "1 program" in it.words() } }
            assertVisibleButton("1 program")
            onePicture("program-jump-large-text")
            press("1 program")
            until("program in view after jumping") {
                nodes().any { "Tin Station" in it.words() && it.boundsInRoot.height >= it.size.height - 1 }
            }
            main {
                assertEquals(listOf<Screen>(Screen.Chats), model.stack.toList())
                assertNull(model.programs.exchanges[host.localId])
                assertFalse(model.programs.sharing.allows(host.localId, model.programs.available.getValue(host.localId)))
            }
        }
    }
}
