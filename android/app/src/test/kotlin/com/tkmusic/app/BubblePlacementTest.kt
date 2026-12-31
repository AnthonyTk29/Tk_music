package com.tkmusic.app

import org.junit.Assert.assertEquals
import org.junit.Test

class BubblePlacementTest {
    @Test
    fun unaPosicionGuardadaConLaBurbujaGrandeSeAcomodaAlTamanoNuevo() {
        assertEquals(0, BubblePlacement.clamp(-12, 77, 400))
        assertEquals(323, BubblePlacement.clamp(390, 77, 400))
        assertEquals(40, BubblePlacement.clamp(40, 77, 400))
    }

    @Test
    fun alGirarLaPantallaLaBurbujaVuelveAEntrar() {
        // Guardada en horizontal, cerca del borde derecho de 800.
        assertEquals(323, BubblePlacement.clamp(700, 77, 400))
        assertEquals(323, BubblePlacement.clamp(390, 77, 400))
    }

    @Test
    fun alSoltarSePegaAlBordeMasCercano() {
        assertEquals(0, BubblePlacement.snapX(20, 77, 400))
        assertEquals(323, BubblePlacement.snapX(300, 77, 400))
    }
}
