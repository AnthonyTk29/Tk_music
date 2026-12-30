/// Estado visible de la burbuja y del modo flotante.
enum BubblePhase {
  /// Modo apagado: no hay burbuja.
  hidden,

  /// Burbuja quieta, sin transmitir.
  idle,

  /// Panel compacto abierto.
  panel,

  /// Mandando el sonido de este equipo a los dispositivos elegidos.
  transmitting,
}

/// Transiciones de la burbuja. Sin Flutter: se puede probar sola.
class FloatingBubbleState {
  FloatingBubbleState();

  bool modeEnabled = false;
  BubblePhase phase = BubblePhase.hidden;
  bool panelOpen = false;

  /// Arrastrar hasta la X: oculta la burbuja y apaga el modo.
  bool dismissedByDrag = false;

  bool get visible => modeEnabled && phase != BubblePhase.hidden;

  /// Prende o apaga el modo desde Ajustes. Al apagarlo se corta todo.
  void setMode(bool enabled) {
    modeEnabled = enabled;
    dismissedByDrag = false;
    panelOpen = false;
    phase = enabled ? BubblePhase.idle : BubblePhase.hidden;
  }

  void openPanel() {
    if (!visible) return;
    panelOpen = true;
    if (phase != BubblePhase.transmitting) phase = BubblePhase.panel;
  }

  void closePanel() {
    if (!visible) return;
    panelOpen = false;
    phase = phase == BubblePhase.transmitting
        ? BubblePhase.transmitting
        : BubblePhase.idle;
  }

  void startTransmitting() {
    if (!modeEnabled) return;
    phase = BubblePhase.transmitting;
  }

  void stopTransmitting() {
    if (!modeEnabled) return;
    phase = panelOpen ? BubblePhase.panel : BubblePhase.idle;
  }

  /// Soltar la burbuja sobre la X. Devuelve `true` si hay que apagar el
  /// modo (el llamador persiste el ajuste y corta la transmisión).
  bool dismissByDrag() {
    if (!modeEnabled) return false;
    dismissedByDrag = true;
    modeEnabled = false;
    panelOpen = false;
    phase = BubblePhase.hidden;
    return true;
  }
}
