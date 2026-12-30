import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/live_packet.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/wifi_sync_transport.dart';

void main() {
  test('el audio en vivo llega solo al dispositivo elegido', () async {
    final dir = await Directory.systemTemp.createTemp('live_wifi');
    addTearDown(() => dir.delete(recursive: true));
    final host = WifiSyncService(
      deviceName: 'Anfitrión',
      receiveDir: () async => Directory('${dir.path}/host'),
      bindAddress: InternetAddress.loopbackIPv4,
      announce: false,
    );
    final guestA = WifiSyncService(
      deviceName: 'Sala',
      receiveDir: () async => Directory('${dir.path}/a'),
    );
    final guestB = WifiSyncService(
      deviceName: 'PC',
      receiveDir: () async => Directory('${dir.path}/b'),
    );
    addTearDown(() async {
      await host.disconnect();
      await guestA.disconnect();
      await guestB.disconnect();
    });

    final hostEvents = <BluetoothSyncEvent>[];
    final aEvents = <BluetoothSyncEvent>[];
    final bEvents = <BluetoothSyncEvent>[];
    host.events.listen(hostEvents.add);
    guestA.events.listen(aEvents.add);
    guestB.events.listen(bEvents.add);

    await host.startHosting();
    await guestA.connectToDevice('127.0.0.1:${host.hostingPort}');
    await guestB.connectToDevice('127.0.0.1:${host.hostingPort}');
    await _until(() => hostEvents.whereType<ConnectedEvent>().length == 2);

    final addressA = hostEvents
        .whereType<ConnectedEvent>()
        .firstWhere((event) => event.deviceName == 'Sala')
        .address;

    final packet = LivePacket(
      sequence: 1,
      captureMs: 0,
      sampleRate: 48000,
      channels: 2,
      pcm: Uint8List.fromList([1, 0, 2, 0]),
    ).encode();
    await host.sendLiveTo(addressA, packet);

    await _until(() => aEvents.whereType<LiveFrameEvent>().isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(bEvents.whereType<LiveFrameEvent>(), isEmpty);

    final received = aEvents.whereType<LiveFrameEvent>().single;
    final decoded = LivePacket.tryDecode(received.packet);
    expect(decoded?.sequence, 1);
    expect(decoded?.pcm, [1, 0, 2, 0]);
  });

  test('un frame de vivo no corta los mensajes de control', () async {
    final dir = await Directory.systemTemp.createTemp('live_wifi_ctrl');
    addTearDown(() => dir.delete(recursive: true));
    final host = WifiSyncService(
      deviceName: 'Anfitrión',
      receiveDir: () async => Directory('${dir.path}/host'),
      bindAddress: InternetAddress.loopbackIPv4,
      announce: false,
    );
    final guest = WifiSyncService(
      deviceName: 'Invitado',
      receiveDir: () async => Directory('${dir.path}/guest'),
    );
    addTearDown(() async {
      await host.disconnect();
      await guest.disconnect();
    });
    final guestEvents = <BluetoothSyncEvent>[];
    guest.events.listen(guestEvents.add);
    final hostEvents = <BluetoothSyncEvent>[];
    host.events.listen(hostEvents.add);

    await host.startHosting();
    await guest.connectToDevice('127.0.0.1:${host.hostingPort}');
    final address = (await _untilEvent<ConnectedEvent>(hostEvents)).address;

    await host.sendLiveTo(
      address,
      LivePacket(
        sequence: 7,
        captureMs: 20,
        sampleRate: 24000,
        channels: 1,
        pcm: Uint8List.fromList([9, 0]),
      ).encode(),
    );
    await host.sendControlTo(address, {'type': 'live_caps', 'v': 1});
    await _until(() => guestEvents.whereType<MessageEvent>().any(
        (event) => event.payload['type'] == 'live_caps'));
    expect(guestEvents.whereType<LiveFrameEvent>(), isNotEmpty);
  });
}

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('No llegó el evento esperado');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<T> _untilEvent<T extends BluetoothSyncEvent>(
    List<BluetoothSyncEvent> events) async {
  await _until(() => events.whereType<T>().isNotEmpty);
  return events.whereType<T>().first;
}
