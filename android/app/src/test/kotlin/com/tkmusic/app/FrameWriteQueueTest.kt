package com.tkmusic.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class FrameWriteQueueTest {
    /// Escribe de a un byte y cede el hilo, para que dos escritores sin
    /// orden mezclarían el frame si no hubiera una sola cola.
    private class SlowStream : OutputStream() {
        val bytes = ByteArrayOutputStream()
        override fun write(b: Int) {
            bytes.write(b)
            Thread.yield()
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            for (i in 0 until len) write(b[off + i].toInt())
        }
    }

    @Test
    fun archivoControlYAudioLleganCadaUnoEntero() {
        val stream = SlowStream()
        val queue = FrameWriteQueue(stream)
        val pool = Executors.newFixedThreadPool(3)
        val start = CountDownLatch(1)
        val fileChunk = ByteArray(8 + 64) { index -> (index * 3).toByte() }
        val control = """{"type":"play"}""".toByteArray()
        val live = ByteArray(40) { index -> (index + 7).toByte() }

        val jobs = listOf(
            pool.submit {
                start.await()
                repeat(12) { queue.write(4, fileChunk) }
            },
            pool.submit {
                start.await()
                repeat(12) { queue.write(1, control) }
            },
            pool.submit {
                start.await()
                repeat(12) { queue.write(6, live, live = true) }
            },
        )
        start.countDown()
        jobs.forEach { it.get(10, TimeUnit.SECONDS) }
        pool.shutdown()
        queue.close()

        val frames = readFrames(stream.bytes.toByteArray())
        assertTrue(frames.isNotEmpty())
        for (frame in frames) {
            when (frame.type) {
                4 -> assertTrue(frame.payload.contentEquals(fileChunk))
                1 -> assertTrue(frame.payload.contentEquals(control))
                6 -> assertTrue(frame.payload.contentEquals(live))
                else -> throw AssertionError("tipo inesperado ${frame.type}")
            }
        }
        assertEquals(12, frames.count { it.type == 4 })
        assertEquals(12, frames.count { it.type == 1 })
        assertTrue(frames.count { it.type == 6 } in 1..12)
    }

    private data class Frame(val type: Int, val payload: ByteArray)

    private fun readFrames(bytes: ByteArray): List<Frame> {
        val frames = mutableListOf<Frame>()
        var offset = 0
        while (offset < bytes.size) {
            assertTrue("frame cortado", offset + 5 <= bytes.size)
            val type = bytes[offset].toInt() and 0xFF
            val length = ((bytes[offset + 1].toInt() and 0xFF) shl 24) or
                ((bytes[offset + 2].toInt() and 0xFF) shl 16) or
                ((bytes[offset + 3].toInt() and 0xFF) shl 8) or
                (bytes[offset + 4].toInt() and 0xFF)
            offset += 5
            assertTrue("payload cortado", offset + length <= bytes.size)
            frames.add(Frame(type, bytes.copyOfRange(offset, offset + length)))
            offset += length
        }
        return frames
    }
}
