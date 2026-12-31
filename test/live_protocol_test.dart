import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/domain/live/live_packet.dart';
import 'package:tk_music/domain/live/live_protocol.dart';

void main() {
  test('un paquete de vivo se arma y se vuelve a leer igual', () {
    final pcm = Uint8List.fromList(List<int>.generate(8, (i) => i));
    final packet = LivePacket(
      sequence: 42,
      captureMs: 840,
      sampleRate: 48000,
      channels: 2,
      pcm: pcm,
    );
    final decoded = LivePacket.tryDecode(packet.encode());
    expect(decoded, isNotNull);
    expect(decoded!.sequence, 42);
    expect(decoded.captureMs, 840);
    expect(decoded.sampleRate, 48000);
    expect(decoded.channels, 2);
    expect(decoded.pcm, pcm);
  });

  test('bytes que no son de TK Music se descartan', () {
    expect(LivePacket.tryDecode(Uint8List.fromList([1, 2, 3])), isNull);
    final bad = Uint8List(20);
    expect(LivePacket.tryDecode(bad), isNull);
  });

  test('un start viejo o incompleto no se acepta', () {
    expect(LiveProtocol.parseStart({'type': 'live_start'}), isNull);
    expect(
      LiveProtocol.parseStart({
        'type': 'live_start',
        'v': 99,
        'streamId': 'a',
        'format': LiveAudioFormat.wifi.toJson(),
      }),
      isNull,
    );
  });

  test('el start de esta versión se lee con formato y destinos', () {
    final message = LiveProtocol.startMessage(
      streamId: 's1',
      format: LiveAudioFormat.wifi,
      targetIds: ['host', '10.0.0.2:1'],
    );
    final start = LiveProtocol.parseStart(message);
    expect(start, isNotNull);
    expect(start!.streamId, 's1');
    expect(start.format, LiveAudioFormat.wifi);
    expect(start.targetIds, ['host', '10.0.0.2:1']);
  });

  test('un mensaje que no es de vivo no se confunde', () {
    expect(LiveProtocol.isLiveType('play_at'), isFalse);
    expect(LiveProtocol.isLiveType('live_caps'), isTrue);
    expect(LiveProtocol.parseCapsVersion({'type': 'hello'}), isNull);
    expect(
      LiveProtocol.parseCapsVersion(LiveProtocol.capsMessage(name: 'PC')),
      LiveProtocol.version,
    );
  });

  test('live_status se lee y un tipo desconocido no se confunde', () {
    final message = LiveProtocol.statusMessage(
      streamId: 's1',
      packets: true,
      playing: true,
      level: 40,
    );
    final status = LiveProtocol.parseStatus(message);
    expect(status, isNotNull);
    expect(status!.streamId, 's1');
    expect(status.packets, isTrue);
    expect(status.level, 40);
    expect(LiveProtocol.parseStatus({'type': 'live_caps'}), isNull);
    expect(LiveProtocol.isLiveType('live_status'), isTrue);
  });

  test('Bluetooth usa mono a 24 kHz y Wi-Fi estéreo a 48 kHz', () {
    expect(LiveAudioFormat.forTransport('Bluetooth'), LiveAudioFormat.bluetooth);
    expect(LiveAudioFormat.forTransport('Wi-Fi'), LiveAudioFormat.wifi);
    expect(LiveAudioFormat.wifi.packetBytes, 48000 * 20 ~/ 1000 * 4);
  });
}
