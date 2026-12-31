import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tk_music/services/floating_mode_settings.dart';
import 'package:tk_music/services/live/floating_bubble_controller.dart';
import 'package:tk_music/services/live/live_audio_io.dart';
import 'package:tk_music/domain/live/live_device.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/sync_transport.dart';

class _IdleTransport implements SyncTransport {
  final _events = StreamController<BluetoothSyncEvent>.broadcast();

  @override
  String get label => 'Wi-Fi';

  @override
  int get maxGuests => 4;

  @override
  Stream<BluetoothSyncEvent> get events => _events.stream;

  @override
  Future<void> startHosting() async {}

  @override
  Future<void> connectToDevice(String address) async {}

  @override
  Future<void> sendControl(Map<String, dynamic> message) async {}

  @override
  Future<void> sendControlTo(String address, Map<String, dynamic> message) async {}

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
  Future<void> sendLiveTo(String address, List<int> packet) async {}
}

class _FakeLiveSession extends BubbleLiveSession {
  @override
  final selection = LiveDeviceSelection();

  @override
  bool transmitting = false;

  @override
  String? statusMessage;

  @override
  String get sourceLabel => 'Sonido del teléfono';

  @override
  String get transportLabel => 'Wi-Fi';

  @override
  bool get receiving => false;

  @override
  String? get receivingFrom => null;

  @override
  int get receiveLevel => 0;

  @override
  String get transmitHint => '';

  @override
  String get listenLabel => '';

  @override
  bool get listening => false;

  @override
  Future<void> refreshDevices() async {}

  @override
  Future<void> setDeviceEnabled(String id, bool enabled) async {}

  @override
  Future<void> setDeviceVolume(String id, int volume) async {}

  @override
  Future<void> startTransmit() async {}

  @override
  Future<void> stopTransmit() async {}
}

class FakeOverlay implements FloatingOverlay {
  final _actions = StreamController<OverlayAction>.broadcast();
  OverlayPermission permissionState = OverlayPermission.denied;
  int permissionRequests = 0;
  int shows = 0;
  int hides = 0;
  OverlaySnapshot? last;

  @override
  Stream<OverlayAction> get actions => _actions.stream;

  void emit(String type, [Map<String, Object?> payload = const {}]) {
    _actions.add(OverlayAction(type, payload));
  }

  @override
  Future<void> hide() async {
    hides++;
    last = null;
  }

  @override
  Future<OverlayPermission> permission() async => permissionState;

  @override
  Future<void> prepareToStayVisible() async {}

  @override
  Future<void> requestPermission() async {
    permissionRequests++;
  }

  @override
  Future<void> show(OverlaySnapshot snapshot) async {
    shows++;
    last = snapshot;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeOverlay overlay;
  late FloatingBubbleController controller;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await FloatingModeSettings.instance.load();
    await FloatingModeSettings.instance.setEnabled(false);
    overlay = FakeOverlay();
    controller = FloatingBubbleController(overlay: overlay);
  });

  tearDown(() async {
    controller.dispose();
    await FloatingModeSettings.instance.setEnabled(false);
  });

  test('activar el modo sin sesión muestra la burbuja si hay permiso', () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.setEnabled(true);

    expect(FloatingModeSettings.instance.enabled, isTrue);
    expect(overlay.shows, greaterThan(0));
    expect(overlay.last?.showConnect, isTrue);
    expect(overlay.last?.canTransmit, isFalse);
    expect(overlay.last?.status, 'No hay dispositivos conectados.');
  });

  test('si falta el permiso, lo pide y al volver con permiso muestra la burbuja',
      () async {
    overlay.permissionState = OverlayPermission.denied;
    await controller.setEnabled(true);

    expect(overlay.permissionRequests, 1);
    expect(overlay.shows, 0);
    expect(controller.permissionMissing, isTrue);

    overlay.permissionState = OverlayPermission.granted;
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);

    expect(controller.permissionMissing, isFalse);
    expect(overlay.shows, greaterThan(0));
  });

  test('si el permiso sigue negado al volver, el ajuste lo refleja', () async {
    overlay.permissionState = OverlayPermission.denied;
    await controller.setEnabled(true);
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);

    expect(FloatingModeSettings.instance.enabled, isTrue);
    expect(controller.permissionMissing, isTrue);
    expect(controller.permissionMessage, contains('Mostrar sobre otras apps'));
    expect(overlay.shows, 0);
  });

  test('la sesión se conecta y se desconecta de la misma burbuja', () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.start();
    await controller.setEnabled(true);
    final showsBefore = overlay.shows;

    final live = _FakeLiveSession();
    controller.attachLive(live);
    await Future<void>.delayed(Duration.zero);

    expect(controller.live, same(live));
    expect(overlay.shows, greaterThan(showsBefore));

    controller.attachLive(null);
    await Future<void>.delayed(Duration.zero);

    expect(controller.live, isNull);
    expect(overlay.last?.showConnect, isTrue);
    expect(FloatingModeSettings.instance.enabled, isTrue);
  });

  test('apagar el modo oculta la burbuja', () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.setEnabled(true);
    await controller.setEnabled(false);

    expect(FloatingModeSettings.instance.enabled, isFalse);
    expect(overlay.hides, greaterThan(0));
    expect(overlay.last, isNull);
  });

  test('apagar la burbuja cierra la sesión guardada en segundo plano', () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.setEnabled(true);
    final session = BroadcastSession(
      transport: _IdleTransport(),
      localName: 'Sala',
    );
    await session.startHost();
    session.hold();
    controller.attachLive(null);

    await controller.setEnabled(false);

    expect(session.isActive, isFalse);
    expect(BroadcastSession.held, isNull);
    expect(BroadcastSession.active, isNull);
  });

  test('si la pantalla retomó la sesión, apagar la burbuja no corta el enlace',
      () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.setEnabled(true);
    final session = BroadcastSession(
      transport: _IdleTransport(),
      localName: 'Sala',
    );
    await session.startHost();
    session.hold();
    session.reclaim();

    await controller.setEnabled(false);

    expect(session.isActive, isTrue);
    expect(BroadcastSession.held, isNull);
    await session.stop();
  });

  test('arrastrar a la X oculta la burbuja y apaga el modo', () async {
    overlay.permissionState = OverlayPermission.granted;
    await controller.setEnabled(true);
    overlay.emit('dismiss');
    await Future<void>.delayed(Duration.zero);

    expect(FloatingModeSettings.instance.enabled, isFalse);
    expect(controller.bubble.visible, isFalse);
    expect(overlay.last, isNull);
  });
}
