import 'live_audio_format.dart';
import 'jitter_buffer.dart';

/// Estimación honesta de la demora del audio en vivo.
///
/// No es una medición de punta a punta en un teléfono real: suma los
/// colchones que el código sí fija, más una red local típica. En el
/// informe hay que decir que es una estimación.
class LiveDelayEstimate {
  const LiveDelayEstimate({
    required this.captureMs,
    required this.jitterMs,
    required this.playbackMs,
    required this.networkMs,
  });

  /// Un paquete de captura (20 ms) más el margen del hilo de audio.
  final int captureMs;

  /// Colchón del búfer de fluctuación.
  final int jitterMs;

  /// Búfer de reproducción nativo (unos dos períodos).
  final int playbackMs;

  /// Ida de la red. Wi-Fi local suele estar en pocos ms; Bluetooth, más.
  final int networkMs;

  int get totalMs => captureMs + jitterMs + playbackMs + networkMs;

  /// Wi-Fi: ~20 + 60 + 40 + 15 ≈ 135 ms.
  static LiveDelayEstimate wifi({JitterBuffer? buffer}) {
    final jitter = buffer ?? JitterBuffer();
    return LiveDelayEstimate(
      captureMs: LiveAudioFormat.frameMs + 8,
      jitterMs: jitter.targetDelayMs(LiveAudioFormat.frameMs),
      playbackMs: 40,
      networkMs: 15,
    );
  }

  /// Bluetooth: el mismo colchón, con una red más lenta (~40 ms).
  static LiveDelayEstimate bluetooth({JitterBuffer? buffer}) {
    final jitter = buffer ?? JitterBuffer();
    return LiveDelayEstimate(
      captureMs: LiveAudioFormat.frameMs + 8,
      jitterMs: jitter.targetDelayMs(LiveAudioFormat.frameMs),
      playbackMs: 40,
      networkMs: 40,
    );
  }
}
