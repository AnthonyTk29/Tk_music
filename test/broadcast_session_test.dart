import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/broadcast/broadcast_settings.dart';
import 'package:tk_music/services/broadcast/link_conflict.dart';
import 'package:tk_music/services/live/live_audio_io.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/sync_invite.dart';
import 'package:tk_music/services/sync_transport.dart';

class _Net {
  _Net(this.label);
  final String label;
  late _Endpoint host;
  final guests = <String, _Endpoint>{};

  _Endpoint endpoint({required bool hosting}) {
    final endpoint = _Endpoint(this, hosting: hosting);
    if (hosting) host = endpoint;
    return endpoint;
  }
}

class _Endpoint implements SyncTransport {
  _Endpoint(this.net, {required this.hosting});

  final _Net net;
  final bool hosting;
  final _events = StreamController<BluetoothSyncEvent>.broadcast();
  String? address;
  final disconnectedGuests = <String>[];

  @override
  String get label => net.label;

  @override
  int get maxGuests => 6;

  @override
  Stream<BluetoothSyncEvent> get events => _events.stream;

  @override
  Future<void> startHosting() async {}

  @override
  Future<void> connectToDevice(String address) async {
    this.address = address;
    net.guests[address] = this;
    scheduleMicrotask(() {
      net.host._events.add(ConnectedEvent('Invitado', address));
      _events.add(ConnectedEvent('Anfitrión', 'host'));
    });
  }

  @override
  Future<void> sendControl(Map<String, dynamic> message) async {
    net.host._events.add(MessageEvent(message, address ?? 'guest'));
  }

  @override
  Future<void> sendControlTo(String address, Map<String, dynamic> message) async {
    net.guests[address]?._events.add(MessageEvent(message, 'host'));
  }

  @override
  Future<void> sendSongFileTo({
    required String address,
    required String path,
    required String title,
    String? artist,
    int? durationMs,
    required String transferId,
    Map<String, dynamic>? extra,
  }) async {}

  @override
  Future<void> cancelTransfer(String address) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> disconnectGuest(String address) async {
    disconnectedGuests.add(address);
  }

  @override
  Future<void> sendLiveTo(String address, List<int> packet) async {
    final target = address == 'host' ? null : net.guests[address];
    final event = LiveFrameEvent(Uint8List.fromList(packet), address);
    if (target != null) {
      target._events.add(event);
    } else {
      net.host._events.add(LiveFrameEvent(Uint8List.fromList(packet), 'guest'));
    }
  }
}

class _Capture implements SystemAudioCapture {
  final _chunks = StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get chunks => _chunks.stream;

  @override
  Future<CaptureStart> start() async =>
      const CaptureStart.ok(LiveAudioFormat.wifi);

  @override
  Future<void> stop() async {}
}

class _Sink implements LiveAudioSink {
  int starts = 0;

  @override
  Future<void> start(LiveAudioFormat format) async => starts++;

  @override
  Future<void> write(Uint8List pcm) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<int?> readOutputLatencyMs() async => null;

  @override
  Future<int?> readPresentedFrames() async => null;

  @override
  Future<PlayTiming?> readTiming() async => null;
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 80));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final label in ['Wi-Fi', 'Bluetooth']) {
    test('anfitrión e invitado se enlazan por $label sin canciones', () async {
      final net = _Net(label);
      final hostTransport = net.endpoint(hosting: true);
      final guestTransport = net.endpoint(hosting: false);
      final host = BroadcastSession(transport: hostTransport, localName: 'Sala');
      final guest = BroadcastSession(transport: guestTransport, localName: 'Invitado');
      addTearDown(() async {
        await guest.stop();
        await host.stop();
      });

      await host.startHost();
      await guest.join('guest-1', hostName: 'Sala');
      await _settle();

      expect(host.isActive, isTrue);
      expect(host.connectedGuestCount, 1);
      expect(guest.isActive, isTrue);
      expect(guest.statusMessage, contains('Enlazado'));
      expect(BroadcastSession.active, same(guest));
      expect(BroadcastSession.held, isNull);
    });
  }

  test('transmitir sin canción, invitado tardío, detener y seguir enlazado',
      () async {
    final net = _Net('Wi-Fi');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final first = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Uno');
    addTearDown(() async {
      await first.stop();
      await host.stop();
    });

    await host.startHost();
    await first.join('guest-1', hostName: 'Sala');
    await _settle();

    final hostSink = _Sink();
    final guestSink = _Sink();
    final hostLive = LiveStreamSession(
      link: host,
      capture: _Capture(),
      sink: hostSink,
      localName: 'Sala',
      playoutDelayMs: 0,
    );
    final guestLive = LiveStreamSession(
      link: first,
      capture: _Capture(),
      sink: guestSink,
      localName: 'Uno',
      playoutDelayMs: 0,
    );
    host.attachLive(hostLive);
    first.attachLive(guestLive);
    await _settle();
    await hostLive.refreshDevices();
    await hostLive.startTransmit();
    await _settle();

    expect(hostLive.transmitting, isTrue);
    expect(guestSink.starts, 1);

    final lateTransport = net.endpoint(hosting: false);
    final late = BroadcastSession(transport: lateTransport, localName: 'Dos');
    final lateSink = _Sink();
    addTearDown(late.stop);
    await late.join('guest-2', hostName: 'Sala');
    await _settle();
    final lateLive = LiveStreamSession(
      link: late,
      capture: _Capture(),
      sink: lateSink,
      localName: 'Dos',
      playoutDelayMs: 0,
    );
    late.attachLive(lateLive);
    await _settle();
    await hostLive.refreshDevices();
    await _settle();

    expect(lateSink.starts, 1);
    expect(hostLive.hostEpochMs, isNot(0));
    expect(lateLive.hostEpochMs, hostLive.hostEpochMs);
    expect(host.isActive, isTrue);

    await hostLive.stopTransmit();
    await _settle();
    expect(hostLive.transmitting, isFalse);
    expect(host.isActive, isTrue);
    expect(first.isActive, isTrue);
    expect(late.isActive, isTrue);
  });

  test('un QR de Sincronizar no se lee como Transmitir sonido', () {
    const sync = SyncInvite(
      transport: InviteTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47810,
    );
    const live = BroadcastInvite(
      transport: BroadcastTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47820,
    );
    expect(BroadcastInvite.parse(sync.encode()), isNull);
    expect(BroadcastInvite.isSyncInvite(sync.encode()), isTrue);
    expect(SyncInvite.parse(live.encode()), isNull);
    expect(BroadcastInvite.parse(live.encode())?.port, 47820);
  });

  test('cerrar Sincronizar detiene la sesión de cualquier rol', () async {
    var stopped = 0;
    LinkActivity.syncActive = true;
    LinkActivity.stopSync = () async => stopped++;
    await LinkActivity.closeSync();
    expect(stopped, 1);
    expect(LinkActivity.syncActive, isFalse);
    expect(LinkActivity.stopSync, isNull);
  });

  test('recuerda el último transporte de Transmitir sonido', () async {
    SharedPreferences.setMockInitialValues({});
    await BroadcastSettings.instance.load();
    await BroadcastSettings.instance.setUseWifi(false);
    await BroadcastSettings.instance.load();
    expect(BroadcastSettings.instance.useWifi, isFalse);
    await BroadcastSettings.instance.setUseWifi(true);
  });

  test('el saludo de Sincronizar no entra al enlace de Transmitir sonido',
      () async {
    final net = _Net('Wi-Fi');
    final hostTransport = net.endpoint(hosting: true);
    final host = BroadcastSession(transport: hostTransport, localName: 'Sala');
    addTearDown(host.stop);
    await host.startHost();
    hostTransport._events.add(MessageEvent({'type': 'hello', 'have': []}, 'ajeno'));
    await _settle();
    expect(host.statusMessage, contains('Sincronizar'));
  });

  test('un invitado que recibe wrong_module se desconecta', () async {
    final net = _Net('Wi-Fi');
    net.endpoint(hosting: true);
    final guestTransport = net.endpoint(hosting: false);
    final guest = BroadcastSession(transport: guestTransport, localName: 'Invitado');
    addTearDown(guest.stop);
    await guest.join('guest-1', hostName: 'Sala');
    await _settle();
    guestTransport._events.add(
      MessageEvent({'type': 'wrong_module', 'module': 'sync'}, 'host'),
    );
    await _settle();
    expect(guest.isActive, isFalse);
    expect(BroadcastSession.active, isNull);
    expect(guest.notice, contains('Sincronizar'));
  });

  test('si el saludo caduca, se cierra solo ese invitado', () async {
    final net = _Net('Bluetooth');
    final hostTransport = net.endpoint(hosting: true);
    final host = BroadcastSession(
      transport: hostTransport,
      localName: 'Sala',
      handshakeRetry: const Duration(milliseconds: 20),
      handshakeAttempts: 2,
    );
    addTearDown(host.stop);
    await host.startHost();

    final silent = net.endpoint(hosting: false);
    silent.address = 'mudo';
    net.guests['mudo'] = silent;
    hostTransport._events.add(ConnectedEvent('Mudo', 'mudo'));
    await _settle();
    expect(host.connectedGuestCount, 0);

    final guestTransport = net.endpoint(hosting: false);
    final guest = BroadcastSession(
      transport: guestTransport,
      localName: 'Bueno',
      handshakeRetry: const Duration(milliseconds: 20),
      handshakeAttempts: 2,
    );
    addTearDown(guest.stop);
    await guest.join('bueno', hostName: 'Sala');
    await _settle();
    expect(host.connectedGuestCount, 1);
    expect(guest.isActive, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(hostTransport.disconnectedGuests, ['mudo']);
    expect(host.connectedGuestCount, 1);
    expect(guest.isActive, isTrue);
    expect(host.isActive, isTrue);
  });

  test('al retomar la pantalla, la sesión deja de estar guardada para la burbuja',
      () async {
    final net = _Net('Wi-Fi');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    addTearDown(host.stop);
    await host.startHost();
    host.hold();
    expect(BroadcastSession.held, same(host));
    host.reclaim();
    expect(BroadcastSession.held, isNull);
    expect(host.isActive, isTrue);
  });
}
