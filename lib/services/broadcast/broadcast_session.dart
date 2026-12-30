import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/live/live_link.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/sync_transport.dart';
import 'package:tk_music/services/wifi_sync_transport.dart';

/// Sesión de Transmitir sonido. Enlaza dispositivos sin canciones y deja
/// el audio en vivo encima de ese enlace.
class BroadcastSession extends LiveLink {
  BroadcastSession({
    required SyncTransport transport,
    required this.localName,
  }) : _bridge = transport;

  /// Sesión que sigue viva al salir de la pantalla con la burbuja activa.
  static BroadcastSession? held;

  /// Sesión abierta ahora, aunque su pantalla siga visible.
  static BroadcastSession? active;

  final SyncTransport _bridge;
  final String localName;

  @override
  final liveVersions = <String, int>{};

  final _guests = <String, LivePeer>{};
  StreamSubscription<BluetoothSyncEvent>? _events;
  bool _host = false;
  bool _guest = false;
  bool _open = false;
  String? _hostAddress;
  String? _hostName;
  String? statusMessage;

  /// Aviso que debe seguir visible después de cortar un enlace equivocado.
  String? notice;
  bool hostingReady = false;
  int? wifiPort;

  LiveStreamSession? live;

  void Function(LiveFrameEvent event)? _onLiveFrame;

  @override
  void Function(LiveFrameEvent event)? get onLiveFrame => _onLiveFrame;

  @override
  set onLiveFrame(void Function(LiveFrameEvent event)? value) =>
      _onLiveFrame = value;

  void Function(Map<String, dynamic> message, String from)? _onLiveControl;

  @override
  void Function(Map<String, dynamic> message, String from)? get onLiveControl =>
      _onLiveControl;

  @override
  set onLiveControl(
          void Function(Map<String, dynamic> message, String from)? value) =>
      _onLiveControl = value;

  @override
  bool get isHost => _host;

  @override
  bool get isGuest => _guest;

  @override
  bool get isWifi => _bridge.label == 'Wi-Fi';

  @override
  bool get linkOpen => _open;

  @override
  String get transportLabel => _bridge.label;

  @override
  String? get hostAddress => _hostAddress;

  @override
  String? get hostName => _hostName;

  @override
  int get latencyMs => 0;

  @override
  int get connectedGuestCount => _guests.length;

  @override
  List<LivePeer> get guests => _guests.values.toList(growable: false);

  bool get isActive => _open;

  Future<void> startHost() async {
    _host = true;
    _guest = false;
    statusMessage = 'Esperando dispositivos...';
    notifyListeners();
    _listen();
    await _bridge.startHosting();
    final bridge = _bridge;
    if (bridge is WifiSyncService) wifiPort = bridge.hostingPort;
    hostingReady = true;
    _open = true;
    active = this;
    statusMessage = 'Enlace abierto. Los demás pueden unirse.';
    notifyListeners();
  }

  Future<void> join(String address, {String? hostName}) async {
    _host = false;
    _guest = true;
    _hostName = hostName;
    statusMessage = 'Conectando...';
    notifyListeners();
    active = this;
    _listen();
    await _bridge.connectToDevice(address);
  }

  void attachLive(LiveStreamSession session) {
    live = session;
  }

  /// Deja la sesión viva para la burbuja.
  void hold() {
    held = this;
  }

  /// La pantalla volvió a abrirse: otra vez es la dueña de la sesión.
  void reclaim() {
    if (identical(held, this)) held = null;
  }

  Future<void> stop() async {
    if (live?.transmitting == true) await live!.stopTransmit();
    live?.dispose();
    live = null;
    await _events?.cancel();
    _events = null;
    try {
      await _bridge.disconnect();
    } catch (_) {}
    _guests.clear();
    _open = false;
    hostingReady = false;
    statusMessage = null;
    if (identical(held, this)) held = null;
    if (identical(active, this)) active = null;
    notifyListeners();
  }

  void _listen() {
    _events ??= _bridge.events.listen(_onEvent);
  }

  Future<void> _onEvent(BluetoothSyncEvent event) async {
    switch (event) {
      case ConnectedEvent(:final deviceName, :final address):
        if (_host) {
          _guests[address] = LivePeer(address: address, name: deviceName);
          _open = true;
          statusMessage = _guests.length == 1
              ? '1 dispositivo enlazado'
              : '${_guests.length} dispositivos enlazados';
          notifyListeners();
        } else {
          _hostAddress = address;
          _hostName ??= deviceName;
          _open = true;
          active = this;
          statusMessage = 'Enlazado con ${_hostName ?? deviceName}';
          notifyListeners();
          await _bridge.sendControl({
            'type': 'live_hello',
            'module': 'live',
            'name': localName,
          });
        }
      case DisconnectedEvent(:final address):
        if (_host) {
          _guests.remove(address);
          liveVersions.remove(address);
          statusMessage = _guests.isEmpty
              ? 'Enlace abierto. Los demás pueden unirse.'
              : '${_guests.length} dispositivos enlazados';
        } else {
          _open = false;
          statusMessage = 'Se cortó el enlace con el anfitrión.';
        }
        notifyListeners();
      case MessageEvent(:final payload, :final address):
        await _onMessage(payload, address);
      case LiveFrameEvent():
        _onLiveFrame?.call(event);
      default:
        break;
    }
  }

  Future<void> _onMessage(Map<String, dynamic> payload, String from) async {
    final type = payload['type'];
    if (type == 'hello' || type == 'add_tracks') {
      // Un invitado de Sincronizar llegó a este anfitrión.
      await sendControlToGuest(from, {
        'type': 'wrong_module',
        'module': 'live',
      });
      statusMessage =
          'Ese dispositivo intentó unirse desde Sincronizar. Usa Transmitir sonido.';
      notifyListeners();
      return;
    }
    if (type == 'wrong_module') {
      notice = payload['module'] == 'sync'
          ? 'Ese anfitrión es de Sincronizar, no de Transmitir sonido.'
          : 'Ese anfitrión es de otro módulo.';
      statusMessage = notice;
      notifyListeners();
      await stop();
      return;
    }
    if (type == 'live_hello' && _host) {
      final name = payload['name'] as String?;
      if (name != null && name.isNotEmpty) {
        _guests[from] = LivePeer(address: from, name: name);
      }
      notifyListeners();
    }
    if (type is String && type.startsWith('live_')) {
      _onLiveControl?.call(payload, from);
    }
  }

  @override
  Future<void> sendControlToGuest(
      String address, Map<String, dynamic> payload) async {
    try {
      await _bridge.sendControlTo(address, payload);
    } catch (e) {
      debugPrint('Control de Transmitir sonido omitido: $e');
    }
  }

  @override
  Future<void> sendLiveControlTo(
      String address, Map<String, dynamic> payload) async {
    if (_host) {
      await sendControlToGuest(address, payload);
      return;
    }
    try {
      await _bridge.sendControl(payload);
    } catch (e) {
      debugPrint('Control de Transmitir sonido omitido: $e');
    }
  }

  @override
  Future<void> sendLivePacketTo(String address, List<int> packet) async {
    try {
      await _bridge.sendLiveTo(address, packet);
    } catch (e) {
      debugPrint('Audio en vivo omitido: $e');
    }
  }
}

/// Transporte del módulo, con puertos y servicio Bluetooth propios.
SyncTransport broadcastTransport({
  required bool wifi,
  required String deviceName,
}) {
  if (wifi) {
    return WifiSyncService(
      deviceName: deviceName,
      serverPort: WifiSyncService.liveServerPort,
      discoveryPort: WifiSyncService.liveDiscoveryPort,
      module: 'live',
    );
  }
  return BluetoothSyncService(
    serviceUuid: BluetoothSyncService.liveServiceUuid,
    serviceName: 'tk_music_live',
    windowsChannel: 23,
  );
}
