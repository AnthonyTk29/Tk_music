package com.tkmusic.app

import android.content.Context
import android.view.View
import android.view.WindowManager

/// Vistas de la burbuja que sobreviven si se destruye la actividad.
object BubbleOverlayStore {
    var bubble: View? = null
    var panel: View? = null
    var closeTarget: View? = null
    var bubbleParams: WindowManager.LayoutParams? = null
    var onHideRequested: (() -> Unit)? = null
    var openApp: (() -> Unit)? = null
    var hideAndDisable: (() -> Unit)? = null
    val dispatcher = BubbleActionDispatcher(
        openApp = { openApp?.invoke() },
        hideAndDisable = { hideAndDisable?.invoke() },
    )

    fun hideAll(context: Context) {
        val wm = context.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        panel?.let { runCatching { wm.removeView(it) } }
        closeTarget?.let { runCatching { wm.removeView(it) } }
        (bubble as? OrbitalBubbleView)?.release()
        bubble?.let { runCatching { wm.removeView(it) } }
        panel = null
        closeTarget = null
        bubble = null
        bubbleParams = null
    }
}
