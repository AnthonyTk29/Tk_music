/// Una medición de reloj al estilo NTP.
class ClockSample {
  const ClockSample({required this.offsetMs, required this.rttMs});

  /// Reloj remoto menos reloj local, en milisegundos.
  final int offsetMs;
  final int rttMs;
}

/// Estima la diferencia entre dos relojes.
///
/// Se queda con las mediciones de menor demora: una respuesta que viajó
/// detrás de otro dato tarda más y falsearía el resultado. El desfase es
/// el promedio de las tres más rápidas.
class ClockOffsetEstimator {
  final _samples = <ClockSample>[];

  int? offsetMs;
  int? rttMs;

  bool get measured => offsetMs != null;

  bool addRoundTrip({
    required int t0,
    required int t1,
    required int t2,
    required int t3,
  }) {
    final rtt = (t3 - t0) - (t2 - t1);
    if (rtt < 0) return false;
    _samples.add(ClockSample(
      offsetMs: ((t1 - t0) + (t2 - t3)) ~/ 2,
      rttMs: rtt,
    ));
    return true;
  }

  /// Cierra la ronda. `null` si no hubo ninguna medición usable.
  ClockSample? finish() {
    if (_samples.isEmpty) return null;
    final best = [..._samples]..sort((a, b) => a.rttMs.compareTo(b.rttMs));
    _samples.clear();
    final top = best.take(3).toList();
    final offset =
        (top.map((sample) => sample.offsetMs).reduce((a, b) => a + b) /
                top.length)
            .round();
    offsetMs = offset;
    rttMs = top.first.rttMs;
    return ClockSample(offsetMs: offset, rttMs: top.first.rttMs);
  }

  /// Empieza otra ronda sin olvidar la última medición buena.
  void beginRound() => _samples.clear();

  void reset() {
    _samples.clear();
    offsetMs = null;
    rttMs = null;
  }
}

/// Acerca el desfase aplicado al medido, de a pocos milisegundos.
///
/// Un salto grande (reconexión) se aplica de una vez. Un cambio chico se
/// reparte para que el audio no dé un tirón.
class OffsetSmoother {
  int? appliedMs;

  int nudge(int measuredMs, {int stepMs = 2, int snapMs = 80}) {
    final current = appliedMs;
    if (current == null || (measuredMs - current).abs() > snapMs) {
      appliedMs = measuredMs;
      return measuredMs;
    }
    final delta = measuredMs - current;
    if (delta.abs() <= stepMs) {
      appliedMs = measuredMs;
      return measuredMs;
    }
    appliedMs = current + (delta.isNegative ? -stepMs : stepMs);
    return appliedMs!;
  }

  void reset() => appliedMs = null;
}
