/// Cuándo tiene que sonar un paquete en este receptor.
///
/// [captureHostMs] viene en el reloj del anfitrión. [offsetMs] es ese
/// reloj menos el local. [targetDelayMs] es el colchón común para que
/// todos los receptores suenen juntos. [manualDelayMs] es el ajuste fino
/// de este equipo. [outputLatencyMs] adelanta la escritura lo que el
/// parlante tarda en sonar, si la plataforma lo informa.
class LivePlaySchedule {
  const LivePlaySchedule({
    required this.targetDelayMs,
    this.manualDelayMs = 0,
    this.offsetMs = 0,
    this.outputLatencyMs = 0,
  });

  final int targetDelayMs;
  final int manualDelayMs;
  final int offsetMs;
  final int outputLatencyMs;

  /// Instante local en el que hay que entregar el PCM.
  int localPlayMs(int captureHostMs) =>
      captureHostMs +
      targetDelayMs +
      manualDelayMs -
      outputLatencyMs -
      offsetMs;

  /// Negativo si todavía falta; positivo si ya llegó tarde.
  int latenessMs(int captureHostMs, int localNowMs) =>
      localNowMs - localPlayMs(captureHostMs);
}
