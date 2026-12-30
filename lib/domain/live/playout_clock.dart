/// Un paquete ya escrito, con el cuadro en el que termina y la hora
/// local a la que ese cuadro tiene que oírse.
class PlayoutMark {
  const PlayoutMark({
    required this.frameStart,
    required this.frameEnd,
    required this.audibleAtMs,
  });

  final int frameStart;
  final int frameEnd;

  /// Hora local a la que tiene que oírse el último cuadro del paquete.
  final int audibleAtMs;
}

/// Pasa una marca de tiempo monotónica a la hora de pared.
///
/// [monoNs] y [wallMs] se toman juntos. [stampNs] es la marca del
/// parlante, en el mismo reloj monotónico.
int wallMsFromMonotonic({
  required int stampNs,
  required int monoNs,
  required int wallMs,
}) {
  return wallMs - ((monoNs - stampNs) / 1000000).round();
}

/// Error de reproducción en un solo instante.
///
/// [framePosition] es el cuadro que sonaba en [stampWallMs]. Se adelanta
/// hasta [sampleWallMs] con la frecuencia, se busca ese cuadro en el mapa
/// y se compara con la hora a la que tenía que oírse.
class PlayoutClock {
  final _marks = <PlayoutMark>[];

  void reset() => _marks.clear();

  void record(PlayoutMark mark) {
    _marks.add(mark);
    if (_marks.length > 48) _marks.removeAt(0);
  }

  /// Positivo: se oyó tarde. `null` si ese cuadro ya no está en el mapa.
  int? errorMs({
    required int framePosition,
    required int stampWallMs,
    required int sampleWallMs,
    required int sampleRate,
  }) {
    if (sampleRate <= 0 || _marks.isEmpty) return null;
    final elapsedMs = sampleWallMs - stampWallMs;
    final frameNow = framePosition + (elapsedMs * sampleRate / 1000).round();
    final mark = _markFor(frameNow);
    if (mark == null) return null;
    final framesBeforeEnd = mark.frameEnd - frameNow;
    final audibleNow =
        mark.audibleAtMs - (framesBeforeEnd * 1000 / sampleRate).round();
    return sampleWallMs - audibleNow;
  }

  PlayoutMark? _markFor(int frame) {
    for (final mark in _marks) {
      if (frame >= mark.frameStart && frame < mark.frameEnd) return mark;
    }
    return null;
  }
}

/// Corrige el desfase de a poco. Dentro de la zona muerta no toca nada,
/// y cada paso tiene tope para que una muestra mala no dé un salto.
class DriftStepper {
  DriftStepper({
    this.deadbandMs = 8,
    this.maxStepMs = 2,
  });

  final int deadbandMs;
  final int maxStepMs;
  int trimMs = 0;

  /// [errorMs] positivo: se oyó tarde, hay que adelantar la escritura.
  int apply(int errorMs) {
    if (errorMs.abs() <= deadbandMs) return trimMs;
    final step = errorMs.clamp(-maxStepMs, maxStepMs);
    trimMs -= step;
    return trimMs;
  }

  void reset() => trimMs = 0;
}
