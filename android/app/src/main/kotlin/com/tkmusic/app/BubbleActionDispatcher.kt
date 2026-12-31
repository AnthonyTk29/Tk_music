package com.tkmusic.app

/// Recibe las acciones de la burbuja, el panel y la zona X.
fun interface OverlayActionSink {
    fun emit(type: String, payload: Map<String, Any?>)
}

/// Las vistas sobreviven a la Activity. Las acciones se resuelven siempre
/// contra el bridge activo, no contra el que creó la vista.
class BubbleActionDispatcher(
    private val openApp: () -> Unit,
    private val hideAndDisable: () -> Unit,
) {
    private var active: OverlayActionSink? = null
    private var token = 0

    @Synchronized
    fun attach(sink: OverlayActionSink): Int {
        token += 1
        active = sink
        return token
    }

    /// Un onDestroy viejo no borra el enlace de la Activity nueva.
    @Synchronized
    fun detach(sink: OverlayActionSink, attachedToken: Int): Boolean {
        if (active !== sink || token != attachedToken) return false
        active = null
        return true
    }

    @Synchronized
    fun isActive(sink: OverlayActionSink, attachedToken: Int): Boolean {
        return active === sink && token == attachedToken
    }

    @Synchronized
    fun dispatch(type: String, payload: Map<String, Any?> = emptyMap()) {
        val sink = active
        if (sink != null) {
            sink.emit(type, payload)
            return
        }
        when (type) {
            "tap", "connect" -> openApp()
            "dismiss", "hide" -> hideAndDisable()
        }
    }
}
