package com.tkmusic.app

/// Posición de la burbuja cerrada: entra en la pantalla y se pega al borde.
object BubblePlacement {
    fun clamp(value: Int, size: Int, screen: Int): Int {
        val max = (screen - size).coerceAtLeast(0)
        return value.coerceIn(0, max)
    }

    fun snapX(x: Int, size: Int, screen: Int): Int {
        val max = (screen - size).coerceAtLeast(0)
        return if (x + size / 2 < screen / 2) 0 else max
    }
}
