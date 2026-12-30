import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/jitter_buffer.dart';
import 'package:tk_music/domain/live/live_packet.dart';

LivePacket _packet(int sequence) => LivePacket(
      sequence: sequence,
      captureMs: sequence * 20,
      sampleRate: 48000,
      channels: 2,
      pcm: Uint8List.fromList([sequence, 0, sequence, 0]),
    );

void main() {
  test('no entrega nada hasta juntar el colchón', () {
    final buffer = JitterBuffer(targetPackets: 3, maxPackets: 8);
    buffer.push(_packet(1));
    buffer.push(_packet(2));
    expect(buffer.pull().kind, JitterPullKind.waiting);
    buffer.push(_packet(3));
    final first = buffer.pull();
    expect(first.kind, JitterPullKind.ready);
    expect(first.sequence, 1);
  });

  test('reordena paquetes que llegan cambiados', () {
    final buffer = JitterBuffer(targetPackets: 3, maxPackets: 8);
    buffer.push(_packet(2));
    buffer.push(_packet(1));
    buffer.push(_packet(3));
    expect(buffer.pull().sequence, 1);
    expect(buffer.pull().sequence, 2);
    expect(buffer.pull().sequence, 3);
  });

  test('un hueco se marca como faltante y no frena el siguiente', () {
    final buffer = JitterBuffer(targetPackets: 2, maxPackets: 8);
    buffer.push(_packet(1));
    buffer.push(_packet(3));
    expect(buffer.pull().sequence, 1);
    final gap = buffer.pull();
    expect(gap.kind, JitterPullKind.missing);
    expect(gap.sequence, 2);
    expect(buffer.pull().sequence, 3);
    expect(buffer.missing, 1);
  });

  test('un paquete atrasado se descarta', () {
    final buffer = JitterBuffer(targetPackets: 2, maxPackets: 8);
    buffer.push(_packet(1));
    buffer.push(_packet(2));
    expect(buffer.pull().sequence, 1);
    expect(buffer.push(_packet(1)), isFalse);
    expect(buffer.droppedLate, 1);
  });

  test('si se acumula de más, tira lo más viejo', () {
    final buffer = JitterBuffer(targetPackets: 2, maxPackets: 3);
    for (var i = 1; i <= 5; i++) {
      buffer.push(_packet(i));
    }
    expect(buffer.bufferedPackets, 3);
    expect(buffer.droppedOverflow, 2);
    expect(buffer.pull().sequence, 3);
  });
}
