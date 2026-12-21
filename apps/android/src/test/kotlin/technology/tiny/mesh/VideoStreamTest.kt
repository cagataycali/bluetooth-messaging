package technology.tiny.mesh

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.Codec
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.StreamPacket

class VideoStreamTest {
    private fun picture(type: Int, size: Int) = ByteArray(size) { (it * 7 or 1).toByte() }.also { byteArrayOf(0, 0, 0, 1, type.toByte()).copyInto(it) }
    private fun key(size: Int = 1000) = picture(0x67, size)
    private fun other(size: Int = 400) = picture(0x41, size)
    private fun packets(frame: ByteArray, key: Boolean, first: Int) = frame.toList().chunked(StreamPacket.MAX).let { c ->
        c.mapIndexed { i, b -> StreamPacket(Codec.H264, (if (key) StreamPacket.KEY else 0) or (if (i < c.size - 1) StreamPacket.MORE else 0), 1, (first + i) and 0xffff, b.toByteArray()) }
    }

    @Test fun aNewKeyFrameReplacesOneThatWasGivenUp() {
        val a = FrameAssembler()
        for (p in packets(key(3000), true, 0).take(4)) assertNull(a.add(p))
        // The sender used the number of the first packet that it did not send again, so there is no gap.
        val new = key(900)
        assertArrayEquals(new, packets(new, true, 4).mapNotNull(a::add).single())
        // The same when a small frame was given up.
        a.add(packets(other(900), false, 7).first())
        assertArrayEquals(new, packets(new, true, 8).mapNotNull(a::add).single())
    }
    @Test fun afterALossItWaitsForAKeyFrame() {
        val a = FrameAssembler()
        assertTrue(packets(other(), false, 0).mapNotNull(a::add).isEmpty() && a.needsKey) // joined in the middle
        assertEquals("the numbers start again at 0", 1, packets(key(), true, 65534).mapNotNull(FrameAssembler()::add).size)
        assertEquals(1, packets(key(), true, 2).mapNotNull(a::add).size)
        val damaged = packets(key(), true, 6)
        assertTrue((damaged.take(1) + damaged.drop(2)).mapNotNull(a::add).isEmpty() && a.needsKey)
        assertNull(a.add(damaged[1])) // too late
        assertTrue(packets(other(), false, 10).mapNotNull(a::add).isEmpty())
        assertEquals(1, packets(key(), true, 12).mapNotNull(a::add).size)
        assertEquals(1, packets(other(), false, 16).mapNotNull(a::add).size)
    }

    /** A queue for the radio that has room for [room] packets. */
    private class Radio(var room: Int) : (StreamPacket) -> Unit {
        val sent = mutableListOf<StreamPacket>()
        override fun invoke(p: StreamPacket) { if (room == 0) throw MeshException(MeshException.FULL); room--; sent += p }
    }
    @Test fun aLargeKeyFrameGoesOutInPortions() {
        val radio = Radio(9)
        val s = VideoSender(1, radio)
        s.add(other(), false, 0)
        assertTrue("begins with a key frame", radio.sent.isEmpty())
        val large = key(8000)
        s.add(large, true, 0)
        assertTrue(s.busy && radio.sent.size == 9)
        radio.room = 9; s.pump(100)
        radio.room = 9; s.pump(200)
        assertTrue(!s.busy && !s.needsKey && s.bitRate == Video.BITS)
        assertArrayEquals(large, radio.sent.mapNotNull(FrameAssembler()::add).single())
    }
    @Test fun givesUpAFrameAfterOneSecond() {
        val radio = Radio(9)
        val s = VideoSender(1, radio)
        s.add(key(8000), true, 0)
        s.pump(999)
        assertTrue(s.busy && !s.needsKey)
        s.pump(1000)
        assertTrue(!s.busy && s.needsKey && s.bitRate == Video.BITS * 2 / 3)
        // The receiver gets the next key frame whole, and nothing of the one before.
        radio.room = 99
        val small = key(700)
        s.add(small, true, 1100)
        assertEquals(9, radio.sent[9].seq)
        assertArrayEquals(small, radio.sent.mapNotNull(FrameAssembler()::add).single())
        assertEquals(12, s.finish().seq)
    }
    @Test fun waitingForEncryptionIsNotASlowRadio() {
        var ready = false
        val s = VideoSender(1) { if (!ready) throw MeshException(MeshException.NO_SESSION) }
        s.add(key(), true, 0)
        assertTrue(!s.busy && s.needsKey && s.bitRate == Video.BITS)
        ready = true
        s.add(key(), true, 100)
        assertTrue(!s.busy && !s.needsKey && s.finish().seq == 4)
    }
    @Test fun oneKeyFrameForManyRequests() {
        val s = VideoSender(1, Radio(99))
        s.add(key(), true, 0)
        s.keyRequested(100)
        assertTrue(s.needsKey)
        s.add(key(), true, 200)
        s.keyRequested(300)
        assertTrue(!s.needsKey)
        s.keyRequested(700)
        assertTrue(s.needsKey)
    }
}
