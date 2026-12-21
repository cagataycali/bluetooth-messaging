package technology.tiny.mesh

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.Base64
import technology.tiny.bluetoothmessaging.HelpCall

class ModelTest {
    @Test fun delayedAnswersOnlyCountForTheActiveCallEvenAcrossCounterWrap() {
        val mine = Emergency.Mine(false, 100, firstCounter = 65535)
        val state = Emergency.State(counter = 0, mine = mine)
        assertFalse(state.acceptsOwnAnswer(65534))
        assertTrue(state.acceptsOwnAnswer(65535))
        assertTrue(state.acceptsOwnAnswer(0))
        assertFalse(state.acceptsOwnAnswer(1))
        assertFalse(state.copy(mine = null).acceptsOwnAnswer(0))
        val call = HelpCall(HelpCall.Kind.UPDATE, 0, since = 100)
        fun received(packet: HelpCall) = Emergency.Call("caller", "Caller",
            Base64.getEncoder().encodeToString(packet.encode()), System.currentTimeMillis(), firstCounter = 65535)
        assertTrue(received(call).accepts(65535))
        assertFalse(received(call).accepts(65534))
        assertFalse(received(call.copy(kind = HelpCall.Kind.OVER)).accepts(0))
        assertFalse(received(call).copy(at = 0).accepts(0))
        assertFalse(received(call).copy(firstCounter = null).accepts(65535))
    }

    @Test fun aFreedSlotGoesToTheNextWaitingConversation() {
        val waiting = WaitingPeers()
        val sends = mutableListOf<String>()
        var slots = 0
        fun sendOne(id: String): WaitingPeers.Step {
            if (id == "offline") return WaitingPeers.Step.EMPTY
            if (slots == 0) return WaitingPeers.Step.FULL
            slots--
            sends += id
            return WaitingPeers.Step.ADVANCED
        }
        for (id in listOf("a", "a", "offline", "b")) waiting.drain(id, ::sendOne)
        repeat(4) {
            slots++
            waiting.drain(sendOne = ::sendOne)
        }
        assertEquals(listOf("a", "b", "a", "b"), sends)
        waiting.remove("a") // timed out, wait for a new peer event
        slots++
        waiting.drain(sendOne = ::sendOne)
        assertEquals("b", sends.last())
    }

    @Test fun onlyMissingHistoryStartsAnEmptyDatabase() {
        val dir = kotlin.io.path.createTempDirectory().toFile()
        val file = File(dir, "conversations.json")
        try {
            assertEquals(emptyList<Conversation>(), AppModel.readHistory(file, file::readBytes))
            file.writeText("""[{"unknownSchema":true}]""")
            assertThrows(IllegalArgumentException::class.java) { AppModel.readHistory(file, file::readBytes) }
            assertThrows(FileNotFoundException::class.java) { AppModel.readHistory(file) { throw FileNotFoundException() } }
            assertThrows(IOException::class.java) { AppModel.readHistory(file) { throw IOException() } }
            file.writeText("""[{"id":"public","name":"Kept"}]""")
            assertEquals("Kept", AppModel.readHistory(file, file::readBytes).single().name)
        } finally {
            file.delete()
            dir.delete()
        }
    }
}
