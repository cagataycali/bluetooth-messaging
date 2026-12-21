package technology.tiny.mesh

import android.graphics.SurfaceTexture
import android.util.Log
import android.view.Surface
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt

/** The phone's own codecs must produce what docs/APP.md promises to other phones. */
class CodecTest {
    private fun say(s: String) = Log.i("CodecTest", s)

    @Test fun opus() {
        val encoder = OpusEncoder()
        val frames = (0 until 100).flatMap { n -> encoder.encode(ShortArray(Voice.FRAME) { (sin(2 * PI * 440 * (n * Voice.FRAME + it) / Voice.RATE) * 8000).toInt().toShort() }) }
        encoder.close()
        say("${frames.size} frames, sizes ${frames.map { it.size }.distinct()}, first bytes ${frames.map { it[0].toInt() and 0xff }.distinct()}")
        assertTrue(frames.size in 97..100)
        for (f in frames) {
            val toc = f[0].toInt() and 0xff
            assertEquals("one frame per packet", 0, toc and 3)
            assertEquals("mono", 0, toc and 4)
            val config = toc shr 3 // RFC 6716: which lengths stand for 20 ms
            assertTrue("config $config is not 20 ms", if (config < 12) config % 4 == 1 else if (config < 16) config % 2 == 1 else config % 4 == 3)
        }
        assertTrue("about 16 kbit/s", frames.sumOf { it.size } / frames.size in 20..80)

        val decoder = OpusDecoder()
        val pcm = frames.chunked(3).flatMap { p -> decoder.decode(Voice.unpack(Voice.pack(p))).toList() }
        decoder.close()
        say("${pcm.size} samples")
        assertTrue(abs(pcm.size - frames.size * Voice.OUT_FRAME) <= 3 * Voice.OUT_FRAME)
        val middle = pcm.subList(Voice.OUT_RATE / 2, Voice.OUT_RATE)
        val level = sqrt(middle.sumOf { it.toDouble() * it } / middle.size)
        val crossings = middle.zipWithNext().count { (a, b) -> a < 0 && b >= 0 }
        say("level $level, frequency ${crossings * 2}")
        assertTrue("loudness survives", level in 3000.0..8000.0)
        assertTrue("pitch survives", crossings * 2 in 420..460)
    }

    @Test fun h264() {
        val encoder = H264Encoder()
        val frames = (0 until 60).flatMap { n -> if (n == 30) encoder.keyFrame(); if (n == 40) encoder.bitRate(24_000); encoder.encode(n * 100_000L) { testPicture(it, n * 5) } }
        encoder.close()
        say("${frames.size} frames, sizes ${frames.map { (if (it.key) "K" else "") + it.data.size }}")
        assertTrue(frames.size in 57..60)
        assertTrue(frames[0].key && Video.startsKeyFrame(frames[0].data))
        for (f in frames) {
            assertEquals("starts with a start code", 0, f.data[0].toInt())
            val types = Video.units(f.data).map { f.data[it].toInt() and 31 }
            assertEquals(if (f.key) setOf(7, 8, 5) else setOf(1), types.toSet() - 9 - 6)
        }
        val sps = Video.units(frames[0].data).first()
        assertEquals("Baseline", 66, frames[0].data[sps + 1].toInt())
        assertTrue("a key frame on request", frames.drop(28).take(6).any { it.key })
        say("bytes per second ${frames.sumOf { it.data.size } / 6}")

        val texture = SurfaceTexture(0).apply { setDefaultBufferSize(Video.WIDTH, Video.HEIGHT); detachFromGLContext() }
        var failed = false
        val decoder = H264Decoder(Surface(texture)) { failed = true }
        for (f in frames) { decoder.decode(f.data); Thread.sleep(20) }
        Thread.sleep(500)
        say("shown ${decoder.shown}")
        decoder.close()
        assertTrue(!failed && decoder.shown >= frames.size - 2)
    }

    @Test fun packing() {
        val frames = listOf(byteArrayOf(1, 2), ByteArray(200) { it.toByte() }, byteArrayOf(9))
        Voice.unpack(Voice.pack(frames)).forEachIndexed { i, f -> assertArrayEquals(frames[i], f) }
        assertEquals(1, Voice.unpack(byteArrayOf(1, 7, 50, 3)).size) // damaged: keeps what is complete
    }
}
