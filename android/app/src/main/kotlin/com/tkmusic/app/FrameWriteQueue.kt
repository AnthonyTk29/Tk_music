package com.tkmusic.app

import java.io.DataOutputStream
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/// Único camino de salida de una conexión Bluetooth.
///
/// Cada frame se escribe entero, uno detrás de otro. Un trozo de archivo,
/// un mensaje de control y un paquete de audio pueden pedirse a la vez,
/// pero nunca se mezclan sus bytes. El control puede colarse entre dos
/// trozos porque cada trozo es un frame aparte.
class FrameWriteQueue(
    output: OutputStream,
    private val maxPendingLive: Int = 8,
) {
    private val out = DataOutputStream(output)
    private val queue = LinkedBlockingQueue<Item>()
    private val pendingLive = AtomicInteger(0)
    @Volatile private var running = true
    private val writer = thread(name = "frame-writer", isDaemon = true) { loop() }

    fun write(type: Int, payload: ByteArray, live: Boolean = false) {
        if (!running) throw IOException("La conexión se cerró")
        // El audio no puede atascar el control: si ya hay paquetes en cola,
        // se tira el nuevo y el siguiente llega a tiempo.
        if (live && pendingLive.get() >= maxPendingLive) return
        val done = CountDownLatch(1)
        val item = Item(type, payload, live, done)
        if (live) pendingLive.incrementAndGet()
        queue.put(item)
        if (!running) {
            fail(item, IOException("La conexión se cerró"))
        }
        done.await()
        item.error?.let { throw it }
    }

    fun close() {
        running = false
        writer.interrupt()
        while (true) {
            val item = queue.poll() ?: break
            fail(item, IOException("La conexión se cerró"))
        }
    }

    private fun loop() {
        while (running) {
            val item = try {
                queue.poll(200, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                null
            } ?: continue
            if (!running) {
                fail(item, IOException("La conexión se cerró"))
                continue
            }
            try {
                out.writeByte(item.type)
                out.writeInt(item.payload.size)
                out.write(item.payload)
                out.flush()
                item.complete(null)
            } catch (e: Exception) {
                item.complete(e)
            }
        }
        while (true) {
            val item = queue.poll() ?: break
            fail(item, IOException("La conexión se cerró"))
        }
    }

    private fun fail(item: Item, error: IOException) {
        item.complete(error)
    }

    private inner class Item(
        val type: Int,
        val payload: ByteArray,
        val live: Boolean,
        val done: CountDownLatch,
    ) {
        var error: Exception? = null
        private val finished = AtomicBoolean(false)

        fun complete(failure: Exception?) {
            if (!finished.compareAndSet(false, true)) return
            error = failure
            if (live) pendingLive.decrementAndGet()
            done.countDown()
        }
    }
}
