import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/live/live_audio_io.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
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
  Future<void> disconnectGuest(String address) async {}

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
  _Capture({this.silent = false, this.distinctSides = false});
  bool silent;
  final bool distinctSides;
  final _chunks = StreamController<Uint8List>.broadcast();
  Timer? _timer;

  @override
  Stream<Uint8List> get chunks => _chunks.stream;

  @override
  Future<CaptureStart> start() async {
    _timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final pcm = Uint8List(LiveAudioFormat.wifi.packetBytes);
      if (!silent) {
        for (var i = 0; i < pcm.length; i += 4) {
          pcm[i] = 0x00;
          pcm[i + 1] = 0x30;
          pcm[i + 2] = distinctSides ? 0x00 : 0x00;
          pcm[i + 3] = distinctSides ? 0x10 : 0x30;
        }
      }
      if (!_chunks.isClosed) _chunks.add(pcm);
    });
    return const CaptureStart.ok(LiveAudioFormat.wifi);
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
  }
}

class _Sink implements LiveAudioSink {
  int starts = 0;
  int stops = 0;
  Uint8List? lastWrite;

  @override
  Future<void> start(LiveAudioFormat format) async => starts++;

  @override
  Future<void> write(Uint8List pcm) async => lastWrite = pcm;

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stop() async => stops++;

  @override
  Future<int?> readOutputLatencyMs() async => null;

  @override
  Future<int?> readPresentedFrames() async => null;

  @override
  Future<PlayTiming?> readTiming() async => null;
}

Future<void> _wait(Duration duration) => Future<void>.delayed(duration);

LiveStreamSession _live(BroadcastSession session, _Capture capture, _Sink sink) {
  return LiveStreamSession(
    link: session,
    capture: capture,
    sink: sink,
    localName: session.localName,
    statusInterval: const Duration(milliseconds: 80),
    statusTimeout: const Duration(milliseconds: 280),
    playoutDelayMs: 0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('el interruptor se puede tocar antes de la confirmación y se activa al llegar',
      () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));

    final hostLive = _live(host, _Capture(), _Sink());
    host.attachLive(hostLive);
    await hostLive.refreshDevices();
    expect(hostLive.selection['guest-1']!.linkState, 'checking');
    await hostLive.setDeviceEnabled('guest-1', false);
    await hostLive.setDeviceEnabled('guest-1', true);
    expect(hostLive.selection['guest-1']!.enabled, isTrue);
    expect(hostLive.selection.receivingCount, 0);
    expect(hostLive.selection['guest-1']!.receiveLabel, 'Comprobando...');

    final guestLive = _live(guest, _Capture(), _Sink());
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    expect(hostLive.selection['guest-1']!.linkState, 'ready');
    expect(hostLive.selection['guest-1']!.enabled, isTrue);
    expect(hostLive.selection.receivingCount, 1);
    expect(hostLive.selection['guest-1']!.receiveLabel, 'Listo');
  });

  test('apagar y encender durante la transmisión corta solo ese dispositivo',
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
    await _wait(const Duration(milliseconds: 80));

    final secondTransport = net.endpoint(hosting: false);
    final second = BroadcastSession(transport: secondTransport, localName: 'Dos');
    addTearDown(second.stop);
    await second.join('guest-2', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));

    final firstSink = _Sink();
    final secondSink = _Sink();
    final hostLive = _live(host, _Capture(), _Sink());
    final firstLive = _live(first, _Capture(), firstSink);
    final secondLive = _live(second, _Capture(), secondSink);
    host.attachLive(hostLive);
    first.attachLive(firstLive);
    second.attachLive(secondLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 120));
    expect(firstSink.starts, 1);
    expect(secondSink.starts, 1);

    await hostLive.setDeviceEnabled('guest-1', false);
    await _wait(const Duration(milliseconds: 80));
    expect(firstLive.receiving, isFalse);
    expect(secondLive.receiving, isTrue);
    expect(hostLive.transmitting, isTrue);

    await hostLive.setDeviceEnabled('guest-1', true);
    await _wait(const Duration(milliseconds: 120));
    expect(firstSink.starts, 2);
    expect(secondLive.receiving, isTrue);
  });

  test('el emisor solo dice Recibiendo cuando llega la confirmación', () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final hostLive = _live(host, _Capture(), _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.startTransmit();
    expect(hostLive.selection['guest-1']!.receiveLabel, isNot('Recibiendo sonido'));
    await _wait(const Duration(milliseconds: 250));
    await hostLive.refreshDevices();
    expect(
      hostLive.selection['guest-1']!.receiveLabel,
      startsWith('Recibiendo sonido'),
    );
    expect(guestLive.listenLabel, 'Escuchando la transmisión de Sala');
    expect(guestLive.receiving, isTrue);
    expect(guestLive.receivingFrom, 'Sala');
    expect(guestLive.receiveLevel, greaterThan(0));
  });

  test('si llega silencio, el emisor lo muestra y no dice que se recibe sonido',
      () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final hostLive = _live(host, _Capture(silent: true), _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 250));
    await hostLive.refreshDevices();
    expect(
      hostLive.selection['guest-1']!.receiveLabel,
      startsWith('Llega sin sonido (silencio)'),
    );
  });

  test('si dejan de llegar confirmaciones, deja de decir que recibe', () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final hostLive = _live(host, _Capture(), _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 250));
    await hostLive.refreshDevices();
    expect(
      hostLive.selection['guest-1']!.receiveLabel,
      startsWith('Recibiendo sonido'),
    );

    guest.live = null;
    guestLive.dispose();
    await _wait(const Duration(milliseconds: 400));
    await hostLive.refreshDevices();
    expect(hostLive.selection['guest-1']!.receiveLabel, 'No está recibiendo');
  });

  test('el receptor avisa en vivo y cambia el texto al cortar el sonido', () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final capture = _Capture();
    final hostLive = _live(host, capture, _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();

    var notices = 0;
    guestLive.addListener(() => notices++);
    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 300));
    expect(guestLive.listenLabel, 'Escuchando la transmisión de Sala');
    expect(guestLive.receiveLevel, greaterThan(0));
    expect(notices, greaterThan(1));

    capture.silent = true;
    await _wait(const Duration(milliseconds: 200));
    expect(guestLive.listenLabel, 'Llega sin sonido de Sala.');

    await capture.stop();
    await _wait(const Duration(milliseconds: 400));
    expect(guestLive.listenLabel, 'No llega la transmisión de Sala.');

    await hostLive.stopTransmit();
    await _wait(const Duration(milliseconds: 80));
    expect(guestLive.listenLabel, isEmpty);

    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 250));
    await hostLive.setDeviceEnabled('guest-1', false);
    await _wait(const Duration(milliseconds: 120));
    expect(guestLive.listening, isFalse);
    expect(guestLive.listenLabel, isNot(contains('Escuchando la transmisión')));

    await guest.stop();
    await _wait(const Duration(milliseconds: 80));
    expect(guestLive.listenLabel, 'Se cortó el enlace.');
  });

  test('con Autosincronizar apagado el adelanto no pasa del colchón', () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final hostLive = _live(host, _Capture(), _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.setAutoSync(false);
    await hostLive.startTransmit();
    await _wait(const Duration(milliseconds: 200));
    await hostLive.setDeviceDelay('guest-1', -200);
    await _wait(const Duration(milliseconds: 80));
    expect(guestLive.appliedManualDelayMs, -guestLive.manualAdvanceLimitMs);
    await hostLive.setDeviceDelay('guest-1', 40);
    await _wait(const Duration(milliseconds: 80));
    expect(guestLive.appliedManualDelayMs, 40);
  });

  test('al apagar Autosincronizar el valor guardado de -200 se muestra como -60',
      () async {
    final net = _Net('Bluetooth');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final hostLive = _live(host, _Capture(), _Sink());
    final guestLive = _live(guest, _Capture(), _Sink());
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 200));
    await hostLive.refreshDevices();
    await hostLive.setDeviceDelay('guest-1', -200);
    expect(hostLive.delayFor('guest-1'), -200);
    await hostLive.setAutoSync(false);
    expect(hostLive.delayFor('guest-1'), -hostLive.manualAdvanceLimitMs);
    await hostLive.setAutoSync(true);
    expect(hostLive.delayFor('guest-1'), -200);
  });

  test('quien transmite deja solo el lado elegido en el receptor', () async {
    ChannelSplitSettings.instance.enabled = true;
    addTearDown(() => ChannelSplitSettings.instance.enabled = false);
    final net = _Net('Wi-Fi');
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Patio');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await _wait(const Duration(milliseconds: 80));
    final guestSink = _Sink();
    final hostLive = _live(host, _Capture(distinctSides: true), _Sink());
    final guestLive = _live(guest, _Capture(), guestSink);
    addTearDown(hostLive.dispose);
    addTearDown(guestLive.dispose);
    host.attachLive(hostLive);
    guest.attachLive(guestLive);
    await _wait(const Duration(milliseconds: 250));
    await hostLive.refreshDevices();
    expect(hostLive.channelsFor('guest-1'), AudioChannels.both);
    await hostLive.startTransmit();
    await hostLive.setDeviceChannels('guest-1', AudioChannels.left);
    await _wait(const Duration(milliseconds: 400));
    expect(guestLive.localChannels, AudioChannels.left);
    expect(guestLive.channelNotice, contains('lado izquierdo (L)'));
    final heard = guestSink.lastWrite;
    expect(heard, isNotNull);
    expect(heard![1], 0x30);
    expect(heard[3], 0x30);
    await hostLive.setDeviceChannels('guest-1', AudioChannels.both);
    await hostLive.setDeviceChannels('guest-1', AudioChannels.right);
    await _wait(const Duration(milliseconds: 200));
    expect(guestLive.channelNotice, contains('lado derecho (R)'));
  });
}
