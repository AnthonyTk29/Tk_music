import 'dart:math' as math;
import 'dart:typed_data';

/// Avisa cuando la captura lleva un rato en silencio.
///
/// En Android, una app puede impedir que se capture lo que reproduce
/// (YouTube a veces lo hace, y otras apps también). El sistema entrega
/// ceros y el usuario escucharía silencio del otro lado sin saber por qué.
/// Esto no afirma que YouTube bloquee: solo detecta silencio sostenido.
class SilenceDetector {
  SilenceDetector({
    this.threshold = 0.004,
    this.hold = const Duration(milliseconds: 2500),
  });

  /// RMS por debajo de esto (escala 0..1) se considera silencio.
  final double threshold;

  /// Cuánto silencio seguido hace falta para avisar.
  final Duration hold;

  Duration _silentFor = Duration.zero;
  bool _announced = false;

  bool get isSilent => _announced;

  void reset() {
    _silentFor = Duration.zero;
    _announced = false;
  }

  /// Procesa un bloque PCM s16le. Devuelve `true` solo en el momento en
  /// que el silencio pasa a ser sostenido (para avisar una vez).
  bool addPcm(Uint8List pcm, {required int frameMs}) {
    final silent = rms(pcm) < threshold;
    if (!silent) {
      _silentFor = Duration.zero;
      _announced = false;
      return false;
    }
    _silentFor += Duration(milliseconds: frameMs);
    if (!_announced && _silentFor >= hold) {
      _announced = true;
      return true;
    }
    return false;
  }

  /// RMS de un bloque PCM s16le, en escala 0..1.
  static double rms(Uint8List pcm) {
    if (pcm.length < 2) return 0;
    final samples = pcm.length ~/ 2;
    final data = ByteData.sublistView(pcm);
    var sum = 0.0;
    for (var i = 0; i < samples; i++) {
      final sample = data.getInt16(i * 2, Endian.little) / 32768.0;
      sum += sample * sample;
    }
    return math.sqrt(sum / samples);
  }
}
