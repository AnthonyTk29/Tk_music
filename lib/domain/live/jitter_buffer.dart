import 'dart:typed_data';

import 'live_packet.dart';

/// Qué hacer con el próximo hueco del búfer.
enum JitterPullKind {
  /// Todavía no hay audio suficiente para empezar (o para seguir).
  waiting,

  /// Hay un paquete listo en [JitterPull.pcm].
  ready,

  /// Faltó el paquete que tocaba: hay que rellenar con silencio del mismo
  /// tamaño para no atrasar el resto.
  missing,
}

class JitterPull {
  const JitterPull._(this.kind, this.pcm, this.sequence, [this.captureMs]);

  const JitterPull.waiting() : this._(JitterPullKind.waiting, null, null);
  const JitterPull.ready(Uint8List pcm, int sequence, [int? captureMs])
      : this._(JitterPullKind.ready, pcm, sequence, captureMs);
  const JitterPull.missing(int sequence)
      : this._(JitterPullKind.missing, null, sequence);

  final JitterPullKind kind;
  final Uint8List? pcm;
  final int? sequence;
  final int? captureMs;
}

/// Búfer de fluctuación para el audio en vivo.
///
/// Guarda los paquetes por número de secuencia y no entrega nada hasta
/// juntar [targetPackets] (el colchón contra la red). Si un paquete llega
/// tarde, se descarta: reproducirlo atrasaría todo lo que sigue. Si el
/// búfer crece más de [maxPackets], se tiran los más viejos para volver a
/// la demora objetivo.
class JitterBuffer {
  JitterBuffer({
    this.targetPackets = 3,
    this.maxPackets = 12,
  }) : assert(targetPackets >= 1),
       assert(maxPackets >= targetPackets);

  /// 3 paquetes de 20 ms = 60 ms de colchón.
  final int targetPackets;

  /// Si no es null, arranca con esta cantidad en vez de [targetPackets].
  int? startPackets;

  /// Más de esto, la demora ya se nota y conviene saltar.
  final int maxPackets;

  final Map<int, LivePacket> _packets = {};
  int? _nextSequence;
  bool _started = false;

  int droppedLate = 0;
  int droppedOverflow = 0;
  int missing = 0;
  int received = 0;

  int get bufferedPackets => _packets.length;

  /// El siguiente paquete, sin sacarlo. `null` si todavía no arrancó.
  LivePacket? get nextPacket {
    if (!_started) return null;
    final next = _nextSequence;
    if (next == null) return null;
    return _packets[next];
  }

  /// Tira el siguiente paquete porque llegó tarde.
  void dropNext() {
    final next = _nextSequence;
    if (next == null) return;
    if (_packets.remove(next) != null) droppedLate++;
    _nextSequence = next + 1;
  }

  bool get started => _started;

  /// Demora objetivo en milisegundos, según el tamaño de paquete.
  int targetDelayMs(int frameMs) => targetPackets * frameMs;

  void reset() {
    _packets.clear();
    _nextSequence = null;
    _started = false;
    droppedLate = 0;
    droppedOverflow = 0;
    missing = 0;
    received = 0;
  }

  /// Mete un paquete. Devuelve `false` si llegó tarde o repetido.
  bool push(LivePacket packet) {
    received++;
    final next = _nextSequence;
    if (_started && next != null && packet.sequence < next) {
      droppedLate++;
      return false;
    }
    if (_packets.containsKey(packet.sequence)) {
      droppedLate++;
      return false;
    }
    _packets[packet.sequence] = packet;
    _nextSequence ??= packet.sequence;
    _dropOverflow();
    return true;
  }

  /// Saca el siguiente paquete en orden. Antes de arrancar espera a tener
  /// [targetPackets]; después, si falta el que toca, avisa [missing] y
  /// avanza igual.
  JitterPull pull() {
    if (!_started) {
      final need = startPackets ?? targetPackets;
      if (_packets.length < need) return const JitterPull.waiting();
      _started = true;
      _nextSequence = _lowestSequence();
    }
    final next = _nextSequence;
    if (next == null) return const JitterPull.waiting();

    final packet = _packets.remove(next);
    _nextSequence = next + 1;
    if (packet != null) {
      return JitterPull.ready(packet.pcm, packet.sequence, packet.captureMs);
    }
    // Si no queda nada, no inventamos silencio para siempre: esperamos.
    if (_packets.isEmpty) {
      _started = false;
      _nextSequence = null;
      return const JitterPull.waiting();
    }
    missing++;
    return JitterPull.missing(next);
  }

  void _dropOverflow() {
    while (_packets.length > maxPackets) {
      final oldest = _lowestSequence();
      if (oldest == null) return;
      _packets.remove(oldest);
      droppedOverflow++;
      final next = _nextSequence;
      if (next != null && oldest >= next) {
        _nextSequence = oldest + 1;
      }
    }
  }

  int? _lowestSequence() {
    if (_packets.isEmpty) return null;
    var lowest = _packets.keys.first;
    for (final sequence in _packets.keys) {
      if (sequence < lowest) lowest = sequence;
    }
    return lowest;
  }
}
