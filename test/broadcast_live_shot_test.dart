import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tk_music/core/theme/app_theme.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/presentation/pages/broadcast_screen.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/broadcast/broadcast_settings.dart';
import 'package:tk_music/services/live/live_audio_io.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/sync_transport.dart';

class _Net {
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
  String get label => 'Bluetooth';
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
      net.host._events.add(ConnectedEvent('Infinix SMART 9', address));
      _events.add(ConnectedEvent('Sala', 'host'));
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
      net.host._events.add(LiveFrameEvent(Uint8List.fromList(packet), 'guest-1'));
    }
  }
}

class _Capture implements SystemAudioCapture {
  final _chunks = StreamController<Uint8List>.broadcast();
  Timer? _timer;
  @override
  Stream<Uint8List> get chunks => _chunks.stream;
  @override
  Future<CaptureStart> start() async {
    _timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final pcm = Uint8List(LiveAudioFormat.bluetooth.packetBytes);
      for (var i = 0; i < pcm.length; i += 2) {
        pcm[i + 1] = 0x60;
      }
      if (!_chunks.isClosed) _chunks.add(pcm);
    });
    return const CaptureStart.ok(LiveAudioFormat.bluetooth);
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
  }
}

class _Sink implements LiveAudioSink {
  @override
  Future<void> start(LiveAudioFormat format) async {}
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

Future<void> _save(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('/opt/cursor/artifacts/$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('pantalla del emisor y del receptor por Bluetooth', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await BroadcastSettings.instance.load();
    final font = File(
      '/opt/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    );
    if (!font.existsSync()) return;
    final loader = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
    await loader.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(File(
        '/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      ).readAsBytesSync())));
    await icons.load();
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);

    final net = _Net();
    final host = BroadcastSession(
        transport: net.endpoint(hosting: true), localName: 'Sala');
    final guest = BroadcastSession(
        transport: net.endpoint(hosting: false), localName: 'Infinix SMART 9');
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await host.startHost();
    await guest.join('guest-1', hostName: 'Sala');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));

    late final LiveStreamSession hostLive;
    late final LiveStreamSession guestLive;
    await tester.runAsync(() async {
      hostLive = LiveStreamSession(
        link: host,
        capture: _Capture(),
        sink: _Sink(),
        localName: 'Sala',
        statusInterval: const Duration(milliseconds: 120),
        statusTimeout: const Duration(seconds: 5),
        playoutDelayMs: 0,
      );
      guestLive = LiveStreamSession(
        link: guest,
        capture: _Capture(),
        sink: _Sink(),
        localName: 'Infinix SMART 9',
        statusInterval: const Duration(milliseconds: 120),
        statusTimeout: const Duration(seconds: 5),
        playoutDelayMs: 0,
      );
      host.attachLive(hostLive);
      guest.attachLive(guestLive);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await hostLive.refreshDevices();
    });

    Widget app(BroadcastSession session) => MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            fontFamily: 'Roboto',
            colorScheme: AppTheme.dark.colorScheme,
          ),
          home: RepaintBoundary(
            key: const ValueKey('shot'),
            child: BroadcastScreen(
              key: ValueKey(session.localName),
              debugSession: session,
            ),
          ),
        );

    await tester.pumpWidget(app(host));
    await tester.pump();
    expect(find.text('Listo'), findsOneWidget);
    expect(find.textContaining('Bluetooth'), findsWidgets);
    await _save(tester, 'transmitir-bluetooth-listo.png');

    await tester.runAsync(() async {
      await hostLive.startTransmit();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() => hostLive.refreshDevices());
    ChannelSplitSettings.instance.enabled = true;
    await tester.runAsync(() async {
      await hostLive.setDeviceChannels('guest-1', AudioChannels.left);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpWidget(app(host));
    await tester.pump();
    expect(
      hostLive.selection['guest-1']!.receiveLabel,
      startsWith('Recibiendo sonido'),
    );
    expect(find.text('Autosincronizar'), findsOneWidget);
    expect(find.text('Volver a sincronizar'), findsOneWidget);
    expect(find.text('L'), findsWidgets);
    expect(find.text('R'), findsWidgets);
    await _save(tester, 'transmisor-demora.png');
    await _save(tester, 'transmisor-canales.png');

    await tester.pumpWidget(app(guest));
    await tester.pump();
    expect(find.textContaining('Escuchando la transmisión de'), findsOneWidget);
    expect(find.textContaining('lado izquierdo (L)'), findsOneWidget);
    await _save(tester, 'receptor-canales.png');
    expect(find.text('Autosincronizar'), findsNothing);
    expect(find.text('Volver a sincronizar'), findsNothing);
    await _save(tester, 'receptor-escuchando.png');
    await tester.runAsync(() async {
      await hostLive.stopTransmit();
      await guest.stop();
      await host.stop();
    });
  });
}
