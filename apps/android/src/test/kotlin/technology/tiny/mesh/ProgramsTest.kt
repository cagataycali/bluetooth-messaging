package technology.tiny.mesh

import org.junit.Assert.*
import org.junit.Test
import technology.tiny.bluetoothmessaging.*

class ProgramsTest {
    private val lab = PeerId.parse("ab".repeat(16))!!
    private val other = PeerId.parse("cd".repeat(16))!!
    private val ask = Exchange("0123456789abcdef", "Open?", false, 42, 100L)
    private fun packet(type: String, seq: Int = 1, id: String = ask.id, version: Int = 1) =
        """{"type":"$type","id":"$id","path":["$lab"],"text":"reply $seq","seq":$seq,"v":$version}""".encodeToByteArray()

    @Test fun programIdShowsEveryDigitInTwoRows() {
        val id = PeerId.parse("0123456789abcdefedcba98765432100")!!
        assertEquals("0123 4567 89ab cdef\nedcb a987 6543 2100", id.comparisonCode)
    }

    @Test fun sharingIsLocalToTheCurrentSignedProgramAndConnection() {
        val sharing = ProgramSharing()
        val info = ProgramInfo(1, "Lab", "Tin agent")
        fun publish(peer: PeerId, next: ProgramInfo): ProgramInfo {
            sharing.publish(peer, next)
            return sharing.available.getValue(peer)
        }
        val first = publish(lab, info)
        assertFalse(sharing.allows(lab, first))
        assertTrue(sharing.allow(lab, first))
        assertTrue(sharing.allows(lab, publish(lab, info)))
        val second = publish(other, info)
        assertFalse(sharing.allows(other, second))
        assertFalse(sharing.allow(other, first))
        assertFalse(sharing.allow(lab, second))
        assertTrue(sharing.allows(lab, first))
        var old = first
        for (next in listOf(info.copy(name = "Other"), info.copy(does = "Action"), info.copy(camera = "jpeg-v1"),
                info.copy(voice = "openai-opus-v1"), info.copy(voice = "openai-opus-v1", captions = "text-v1"), info)) {
            val current = publish(lab, next)
            assertFalse(sharing.allows(lab, current))
            assertFalse(sharing.allow(lab, old))
            assertTrue(sharing.allow(lab, current))
            old = current
        }
        assertFalse(sharing.allow(lab, first))
        sharing.revoke(lab)
        assertFalse(sharing.allows(lab, old))
        assertTrue(sharing.allow(lab, old))
        sharing.forget(lab)
        val returned = publish(lab, info)
        assertFalse(sharing.allows(lab, returned))
        assertFalse(sharing.allow(lab, old))
        val signed = """{"v":1,"name":"Lab","does":"Tin agent","session":${first.session}}""".encodeToByteArray()
        assertEquals(0L, announcement(lab, "agents/$lab", signed)!!.session)
    }

    @Test fun approvalIsForTheReviewedActionDraftAndPhoto() {
        val info = ProgramInfo(1, "Lab", "Tin agent", "openai-opus-v1", "jpeg-v1", "text-v1", 7)
        val photo = byteArrayOf(1, 2, 3)
        val image = ProgramRequest(lab, info, ProgramAction.ASK, "Where?", photo)
        assertTrue(image.matches(lab, info, "Where?", photo))
        assertFalse(image.matches(other, info, "Where?", photo))
        assertFalse(image.matches(lab, info.copy(session = 9), "Where?", photo))
        assertFalse(image.matches(lab, info, "Different", photo))
        assertFalse(image.matches(lab, info, "Where?", null))
        photo[0] = 9
        assertFalse(image.matches(lab, info, "Where?", photo))
        val note = ProgramRequest(lab, info, ProgramAction.NOTE, "Hello", photo)
        assertFalse(note.matches(lab, info, "Hello", photo))
        val legacy = info.copy(captions = null)
        val voice = ProgramRequest(lab, legacy, ProgramAction.VOICE, "", photo)
        assertFalse(voice.matches(lab, legacy, "", photo))
        assertTrue(ProgramRequest(lab, info, ProgramAction.VOICE, "", photo).matches(lab, info, "", photo))
    }

    @Test fun deliberateVoiceHoldRequiresElapsedTimeAndCompleteAudio() {
        val info = ProgramInfo(1, "Lab", "Tin agent", "openai-opus-v1", "jpeg-v1", "text-v1")
        val hold = ProgramVoiceHold(lab, info, byteArrayOf(42), 1_000)
        val queue = ArrayDeque<StreamPacket>()
        fun append() {
            val i = queue.size
            queue += StreamPacket(Codec.OPUS, if (i == 0) StreamPacket.START else 0, 5, i,
                Voice.pack(List(Voice.FRAMES_PER_PACKET) { byteArrayOf(i.toByte()) }))
        }
        fun premature(@Suppress("UNUSED_PARAMETER") p: StreamPacket): Boolean = error("Voice or photo sent early")
        assertFalse(hold.start(1_800, queue, ::premature)) // no microphone output
        repeat(3) { append() }
        assertFalse(hold.start(1_800, queue, ::premature)) // slow encoder
        append()
        assertFalse(hold.start(1_239, queue, ::premature)) // quick tap
        assertFalse(hold.start(1_240, queue) { false }) // private session not ready
        append()
        val sent = mutableListOf<Int>()
        assertTrue(hold.start(1_300, queue) { sent += it.seq; true })
        sent += queue.map { it.seq }
        assertEquals(listOf(0, 1, 2, 3, 4), sent)
        assertFalse(hold.start(1_400, queue, ::premature)) // no second transfer for this turn
    }

    @Test fun emptyOrUntaggedEndCannotStartProgramVoice() {
        val hold = ProgramVoiceHold(lab, ProgramInfo(1, "Lab", "", "openai-opus-v1"), null, 0)
        for (first in listOf(
            StreamPacket(Codec.OPUS, StreamPacket.START, 5, 0, byteArrayOf()),
            StreamPacket(Codec.OPUS, StreamPacket.END, 5, 0, byteArrayOf(1, 2)),
            StreamPacket(Codec.TEXT, StreamPacket.START, 5, 0, byteArrayOf(1, 2)),
        )) {
            val queue = ArrayDeque(List(4) { first })
            assertFalse(hold.start(500, queue) { error("invalid first packet") })
        }
    }

    @Test fun voiceNeedsExplicitCapabilityAndTaggedAudio() {
        fun supports(voice: String) = announcement(lab, "agents/${lab.hex}",
            """{"v":1,"name":"Tin","does":"Voice","voice":"$voice"}""".encodeToByteArray())?.openAIVoice
        assertEquals(false, supports("other"))
        assertEquals(true, supports("openai-opus-v1"))
        val packet = StreamPacket(Codec.OPUS, StreamPacket.START, 42, 0, byteArrayOf(1, 7))
        assertArrayEquals(byteArrayOf(66, 84, 77, 86, 1, 2, 1, 1, 0, 42, 0, 0, 0, 1, 7), programVoiceDatagram(packet))
    }

    @Test fun photosAndVoiceAreBoundToOneTurn() {
        val hello = """{"v":1,"name":"Tin","does":"","camera":"jpeg-v1","voice":"openai-opus-v1","captions":"text-v1"}"""
        val info = announcement(lab, "agents/$lab", hello.encodeToByteArray())!!
        assertTrue(info.photos && info.liveVoice)
        val photo = ByteArray(PHOTO_LIMIT) { -1 }
        val voice = programRequest(ask.id, lab, "", false, photo, voice = true)!!
        assertTrue(voice.size <= AGENT_LIMIT)
        assertTrue(voice.decodeToString().contains("\"type\":\"voice-image\""))
        assertTrue(voice.decodeToString().contains(java.util.Base64.getEncoder().encodeToString(photo)))
        assertNull(programRequest(ask.id, lab, "Question", false, ByteArray(PHOTO_LIMIT + 1)))
        assertNull(programRequest(ask.id, lab, "Note", true, photo))
        assertNull(programRequest(ask.id, lab, "", false, null, voice = true))
        val sound = StreamPacket(Codec.OPUS, StreamPacket.START, 42, 0, byteArrayOf(1, 7))
        val data = programVoiceDatagram(sound, ask.id, true)
        assertArrayEquals(byteArrayOf(66, 84, 77, 86, 2, 1) + ask.id.encodeToByteArray(), data.copyOfRange(0, 22))
        val mic = ask.copy(voice = true, photo = photo, stage = Stage.RECORDING)
        assertEquals(mic.copy(photoPercent = 100), mic.receipt(true))
        assertEquals(Stage.FAILED, mic.released(false).stage)
        val waiting = mic.released(true)
        assertEquals(Stage.WAITING, waiting.stage)
        assertEquals(42, waiting.speech(data)?.stream)
        assertNull(waiting.speech(programVoiceDatagram(sound, "1123456789abcdef", true)))
        assertNull(waiting.speech(programVoiceDatagram(sound, ask.id, false)))
        assertNull(waiting.speech(programVoiceDatagram(sound)))
        assertNull(waiting.receive(lab, packet("answer")).speech(data))
        assertEquals(0f, Voice.amplitude(ShortArray(200)))
        assertEquals(1f, Voice.amplitude(ShortArray(200) { Short.MAX_VALUE }))
    }

    @Test fun onlyMatchingPhotoReceiptsFinishTheTransferAndLeaveTheQuestionOpen() {
        val call = ask.copy(photo = byteArrayOf(1, 2))
        assertEquals(call, call.sent(17, 9, 10))
        val progress = call.sent(42, 5, 10).sent(42, 3, 10)
        assertEquals(50, progress.photoPercent)
        val sent = progress.sent(42, 10, 10)
        assertTrue(sent.sendingPhoto)
        assertEquals(99, sent.photoPercent)
        val voice = sent.copy(voice = true, stage = Stage.RECORDING).released(true)
        assertTrue(voice.sendingPhoto)
        assertEquals(Stage.FAILED, voice.receipt(false).stage)
        assertFalse(voice.receipt(false).sendingPhoto)
        val waiting = sent.receipt(true)
        assertFalse(waiting.sendingPhoto)
        assertEquals(Stage.WAITING, waiting.stage)
        assertEquals(Stage.ANSWER, waiting.receive(lab, packet("answer")).stage)
    }

    @Test fun markdownParsesLiveBlocksAndNeverLoadsExternalMedia() {
        val blocks = programBlocks("# Signals\n\n1. **Green**\n2. Red\n\n> Wait\n\n[Unsafe](file:///tmp/example) ![remote](https://example.org/image)\n\n~~~swift\nprint(1)")
        assertEquals(6, blocks.size)
        assertEquals(1, blocks.first().heading)
        assertEquals("Green", blocks[1].text.text)
        assertEquals("1.", blocks[1].marker)
        assertTrue(blocks[1].text.spanStyles.isNotEmpty())
        assertTrue(blocks[3].quote)
        assertEquals("Unsafe remote", blocks[4].text.text)
        assertTrue(blocks[4].text.getLinkAnnotations(0, blocks[4].text.length).isEmpty())
        assertEquals("swift", blocks.last().code)
        assertEquals(2, programBlocks("| A | B |\n| --- | --- |\n| 🙂 | 4 |").single().rows.size)
        assertTrue(programBlocks("a **partial").isNotEmpty())
    }

    @Test fun announcementBeforeRouteWaitsForSamePeerAndExpires() {
        val early = EarlyAnnouncements()
        val info = ProgramInfo(1, "Lab", "Tin agent")
        early.remember(lab, info, 0)
        assertNull(early.take(other, 1))
        assertEquals(info, early.take(lab, 40_000))
        assertNull(early.take(lab, 41_000))
        early.remember(lab, info, 0)
        assertNull(early.take(lab, 120_000))
        early.remember(lab, info, 0)
        early.forget(lab)
        assertNull(early.take(lab, 1))
    }

    @Test fun liveWindowRecoversGapsWithUnicodeOverlap() {
        fun live(seq: Int, text: String) = StreamPacket(Codec.TEXT, 0, 0xcdef, seq, (ask.id + ":" + text).encodeToByteArray())
        assertFalse(StreamPacket(Codec.TEXT, StreamPacket.END, 1, 3, byteArrayOf()).isProgramFrame())
        assertFalse(StreamPacket(Codec.TEXT, 0, 1, 1, "ordinary live typing".encodeToByteArray()).isProgramFrame())
        assertTrue(live(0, "0000:Hi 🙂").isProgramFrame())
        val second = ask.receive(live(0, "0000:Hi 🙂")).receive(live(2, "0003:🙂 there"))
        assertEquals("Hi 🙂 there", second.response)
        assertEquals(second, second.receive(live(1, "0000:stale")))
        assertEquals(second, second.receive(live(3, "0010:gap")))
        assertEquals(second, second.receive(live(4, "0003:conflicting text")))
        val final = second.receive(lab, packet("answer"))
        assertEquals(final, final.receive(live(9, "0000:reply 1 late")))
    }

    @Test fun onlyThePublisherCanAnnounceItsOwnProgram() {
        val data = """{"v":1,"name":"Workshop","does":"Tin agent"}""".encodeToByteArray()
        assertEquals("Workshop", announcement(lab, "agents/$lab", data)?.name)
        assertNull(announcement(other, "agents/$lab", data))
        assertNull(announcement(lab, "agents/$lab", data + ByteArray(321)))
        assertNull(announcement(lab, "agents/$lab", byteArrayOf(0)))
    }

    @Test fun snapshotsAdvanceOnlyThisQuestionAndTheFinalAnswerWins() {
        val first = ask.receive(lab, packet("progress", 3))
        assertEquals("reply 3", first.response)
        assertEquals(first, first.receipt(true))
        assertEquals(first, first.receive(lab, packet("progress", 2)))
        assertEquals(first, first.receive(other, packet("answer")))
        assertEquals(first, first.receive(lab, packet("answer", id = "0000000000000000")))
        assertEquals(first, first.receive(lab, packet("answer", version = 2)))
        assertEquals(first, first.receive(lab, byteArrayOf(3)))
        val answer = first.receive(lab, packet("answer", 4))
        assertEquals(Stage.ANSWER, answer.stage)
        assertEquals(answer, answer.receive(lab, packet("progress", 5)))
        assertEquals(answer, answer.receive(lab, packet("error")))
    }

    @Test fun receiptTimeoutFailureAndOneWayNotes() {
        assertEquals(Stage.WAITING, ask.receipt(true).stage)
        assertEquals(Stage.FAILED, ask.receipt(false).stage)
        val note = ask.copy(tell = true)
        assertEquals(note, note.receive(lab, packet("answer")))
        assertEquals(Stage.DELIVERED, note.receipt(true).stage)
        val expired = ask.expire(100)
        assertEquals(Stage.FAILED, expired.stage)
        assertEquals(expired, expired.receive(lab, packet("answer")))
        assertFalse(ask.receive(lab, packet("error")).active)
    }

    @Test fun interruptedReplyKeepsItsPreviewWithAnExplicitWarning() {
        val call = ask.receive(lab, packet("progress")).expire(100)
        assertEquals(Stage.FAILED, call.stage)
        assertEquals("Incomplete answer", call.status)
        assertNotNull(call.failure)
        assertEquals("reply 1", call.receive(lab, packet("answer", 2)).response)
    }
}
