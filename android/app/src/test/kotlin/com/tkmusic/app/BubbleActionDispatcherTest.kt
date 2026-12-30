package com.tkmusic.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BubbleActionDispatcherTest {
    private class RecordingSink : OverlayActionSink {
        val events = mutableListOf<String>()
        override fun emit(type: String, payload: Map<String, Any?>) {
            events.add(type)
        }
    }

    @Test
    fun sinBridgeActivoElToqueReabreLaApp() {
        var opened = 0
        val dispatcher = BubbleActionDispatcher(openApp = { opened++ }, hideAndDisable = {})
        dispatcher.dispatch("tap")
        assertEquals(1, opened)
    }

    @Test
    fun alReabrirElSiguienteToqueLlegaAlBridgeNuevo() {
        val oldSink = RecordingSink()
        val newSink = RecordingSink()
        var opened = 0
        val dispatcher = BubbleActionDispatcher(openApp = { opened++ }, hideAndDisable = {})
        val oldToken = dispatcher.attach(oldSink)
        dispatcher.detach(oldSink, oldToken)
        dispatcher.dispatch("tap")
        assertEquals(1, opened)

        dispatcher.attach(newSink)
        dispatcher.dispatch("tap")
        assertEquals(listOf("tap"), newSink.events)
        assertTrue(oldSink.events.isEmpty())
        assertEquals(1, opened)
    }

    @Test
    fun elOnDestroyViejoNoBorraElEnlaceNuevo() {
        val oldSink = RecordingSink()
        val newSink = RecordingSink()
        val dispatcher = BubbleActionDispatcher(openApp = {}, hideAndDisable = {})
        val oldToken = dispatcher.attach(oldSink)
        dispatcher.attach(newSink)

        val cleared = dispatcher.detach(oldSink, oldToken)
        assertFalse(cleared)
        dispatcher.dispatch("tap")
        assertEquals(listOf("tap"), newSink.events)
        assertTrue(oldSink.events.isEmpty())
    }

    @Test
    fun recrearLaActivityDejaUnSoloDestino() {
        val first = RecordingSink()
        val second = RecordingSink()
        val dispatcher = BubbleActionDispatcher(openApp = {}, hideAndDisable = {})
        dispatcher.attach(first)
        dispatcher.attach(second)
        dispatcher.dispatch("closePanel")
        dispatcher.dispatch("dismiss")
        assertEquals(listOf("closePanel", "dismiss"), second.events)
        assertTrue(first.events.isEmpty())
    }
}
