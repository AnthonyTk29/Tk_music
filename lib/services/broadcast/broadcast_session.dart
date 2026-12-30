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
    this.handshakeRetry = const Duration(seconds: 1),
    this.handshakeAttempts = 8,
  }) : _bridge = transport;

  /// Sesión que sigue viva al salir de la pantalla con la burbuja activa.
  static BroadcastSession? held;

  /// Sesión abierta ahora, aunque su pantalla siga visible.
  static BroadcastSession? active;

  static const _hello = 'live_hello';
  static const _helloAck = 'live_hello_ack';

  final SyncTransport _bridge;
  final String localName;
  final Duration handshakeRetry;
  final int handshakeAttempts;

  @override
  final liveVersions = <String, int>{};

  final _guests = <String, LivePeer>{};
  final _pendingGuests = <String, LivePeer>{};
  final _heard = <String>{};
  final _acked = <String>{};
  final _pendingLive = <({Map<String, dynamic> message, String from})>[];
  StreamSubscription<BluetoothSyncEvent>? _events;
  Future<void> _eventChain = Future.value();
  Timer? _handshakeTimer;
  int _handshakeTries = 0;
  bool _host = false;
  bool _guest = false;
  bool _open = false;
  String? _hostAddress;
  String? _hostName;
  String? statusMessage;

  /// Paso del saludo, para el registro visible.
  String handshakeStep = 'sin enlace';

  /// Último error corto, sin datos privados.
  String? lastError;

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
      void Function(Map<String, dynamic> message, String from)? value) {
    _onLiveControl = value;
    if (value == null) return;
    final pending = List.of(_pendingLive);
    _pendingLive.clear();
    for (final item in pending) {
      value(item.message, item.from);
    }
  }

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

  /// Registro corto para una captura: saludo, transporte y último error.
  String get diagnostic =>
      'Saludo: $handshakeStep · $transportLabel · ${lastError ?? 'sin error'}';

  Future<void> startHost() async {
    _host = true;
    _guest = false;
    handshakeStep = 'enlace abierto';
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
    handshakeStep = 'conectando';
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
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    if (live?.transmitting == true) await live!.stopTransmit();
    live?.dispose();
    live = null;
    await _events?.cancel();
    _events = null;
    try {
      await _bridge.disconnect();
    } catch (_) {}
    _guests.clear();
    _pendingGuests.clear();
    _heard.clear();
    _acked.clear();
    _pendingLive.clear();
    _open = false;
    hostingReady = false;
    handshakeStep = 'sin enlace';
    statusMessage = null;
    if (identical(held, this)) held = null;
    if (identical(active, this)) active = null;
    notifyListeners();
  }

  void _listen() {
    _events ??= _bridge.events.listen((event) {
      _eventChain = _eventChain.then((_) => _onEvent(event));
    });
  }

  Future<void> _onEvent(BluetoothSyncEvent event) async {
    switch (event) {
      case ConnectedEvent(:final deviceName, :final address):
        if (_host) {
          _pendingGuests[address] = LivePeer(address: address, name: deviceName);
          handshakeStep = 'esperando saludo';
          statusMessage = 'Comprobando el otro dispositivo...';
          notifyListeners();
          await _sendHelloTo(address);
          _armHandshake();
        } else {
          _hostAddress = address;
          _hostName ??= deviceName;
          active = this;
          handshakeStep = 'esperando respuesta';
          statusMessage = 'Comprobando el enlace...';
          notifyListeners();
          await _sendHello();
          _armHandshake();
        }
      case DisconnectedEvent(:final address):
        _heard.remove(address);
        _acked.remove(address);
        _pendingGuests.remove(address);
        if (_host) {
          _guests.remove(address);
          liveVersions.remove(address);
          handshakeStep = _guests.isEmpty ? 'enlace abierto' : 'enlazado';
          statusMessage = _guests.isEmpty
              ? 'Enlace abierto. Los demás pueden unirse.'
              : '${_guests.length} dispositivos enlazados';
        } else {
          _open = false;
          handshakeStep = 'cortado';
          lastError = 'se cortó el enlace';
          statusMessage = 'Se cortó el enlace con el anfitrión.';
        }
        notifyListeners();
      case MessageEvent(:final payload, :final address):
        await _onMessage(payload, address);
      case LiveFrameEvent():
        _onLiveFrame?.call(event);
      case ErrorEvent(:final message):
        lastError = message;
        notifyListeners();
      default:
        break;
    }
  }

  Future<void> _onMessage(Map<String, dynamic> payload, String from) async {
    final type = payload['type'];
    if (type == 'hello' || type == 'add_tracks') {
      await sendControlToGuest(from, {
        'type': 'wrong_module',
        'module': 'live',
      });
      lastError = 'llegó un saludo de Sincronizar';
      statusMessage =
          'Ese dispositivo intentó unirse desde Sincronizar. Usa Transmitir sonido.';
      notifyListeners();
      return;
    }
    if (type == 'wrong_module') {
      notice = payload['module'] == 'sync'
          ? 'Ese anfitrión es de Sincronizar, no de Transmitir sonido.'
          : 'Ese anfitrión es de otro módulo.';
      lastError = 'módulo equivocado';
      statusMessage = notice;
      notifyListeners();
      await stop();
      return;
    }
    if (type == _hello) {
      final name = payload['name'] as String?;
      _heard.add(from);
      if (_host) {
        final previous = _pendingGuests[from] ?? _guests[from];
        final peerName = (name != null && name.isNotEmpty)
            ? name
            : (previous?.name ?? from);
        _pendingGuests[from] = LivePeer(address: from, name: peerName);
        await sendControlToGuest(from, {
          'type': _helloAck,
          'module': 'live',
          'name': localName,
        });
      } else {
        await _bridge.sendControl({
          'type': _helloAck,
          'module': 'live',
          'name': localName,
        });
      }
      _promoteIfReady(from);
      return;
    }
    if (type == _helloAck) {
      _acked.add(from);
      final name = payload['name'] as String?;
      if (!_host && name != null && name.isNotEmpty) _hostName = name;
      _promoteIfReady(from);
      return;
    }
    if (type is String && type.startsWith('live_')) {
      final listener = _onLiveControl;
      if (listener != null) {
        listener(payload, from);
      } else {
        _pendingLive.add((message: payload, from: from));
      }
    }
  }

  void _promoteIfReady(String from) {
    if (!_heard.contains(from) || !_acked.contains(from)) {
      handshakeStep = 'saludo a medias';
      notifyListeners();
      return;
    }
    if (_host) {
      final peer = _pendingGuests.remove(from) ??
          _guests[from] ??
          LivePeer(address: from, name: from);
      _guests[from] = peer;
      _open = true;
      handshakeStep = 'enlazado';
      lastError = null;
      statusMessage = _guests.length == 1
          ? '1 dispositivo enlazado'
          : '${_guests.length} dispositivos enlazados';
    } else {
      _open = true;
      handshakeStep = 'enlazado';
      lastError = null;
      statusMessage = 'Enlazado con ${_hostName ?? 'el anfitrión'}';
    }
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    notifyListeners();
  }

  void _armHandshake() {
    _handshakeTimer?.cancel();
    _handshakeTries = 0;
    _handshakeTimer = Timer.periodic(handshakeRetry, (_) {
      unawaited(_retryHandshake());
    });
  }

  Future<void> _retryHandshake() async {
    if (_host) {
      final waiting = _pendingGuests.keys.toList();
      if (waiting.isEmpty) {
        _handshakeTimer?.cancel();
        _handshakeTimer = null;
        return;
      }
      _handshakeTries++;
      for (final address in waiting) {
        if (!_heard.contains(address) || !_acked.contains(address)) {
          await _sendHelloTo(address);
        }
      }
      if (_handshakeTries >= handshakeAttempts) {
        lastError = 'el otro equipo no respondió el saludo';
        handshakeStep = 'sin respuesta';
        statusMessage =
            'El otro dispositivo no confirmó el enlace. Cierra y vuelve a unirte.';
        final expired = _pendingGuests.keys.toList();
        _pendingGuests.clear();
        _handshakeTimer?.cancel();
        _handshakeTimer = null;
        for (final address in expired) {
          _heard.remove(address);
          _acked.remove(address);
          try {
            await _bridge.disconnectGuest(address);
          } catch (_) {}
        }
        notifyListeners();
      }
      return;
    }
    if (_open) {
      _handshakeTimer?.cancel();
      _handshakeTimer = null;
      return;
    }
    _handshakeTries++;
    await _sendHello();
    if (_handshakeTries >= handshakeAttempts) {
      lastError = 'el anfitrión no respondió el saludo';
      handshakeStep = 'sin respuesta';
      statusMessage =
          'El anfitrión no confirmó el enlace. Revisa que los dos tengan esta versión.';
      _handshakeTimer?.cancel();
      _handshakeTimer = null;
      notifyListeners();
      await stop();
    }
  }

  Future<void> _sendHello() async {
    try {
      await _bridge.sendControl({
        'type': _hello,
        'module': 'live',
        'name': localName,
      });
    } catch (e) {
      lastError = 'no se pudo mandar el saludo';
      debugPrint('Saludo de Transmitir sonido omitido: $e');
    }
  }

  Future<void> _sendHelloTo(String address) async {
    await sendControlToGuest(address, {
      'type': _hello,
      'module': 'live',
      'name': localName,
    });
  }

  @override
  Future<void> sendControlToGuest(
      String address, Map<String, dynamic> payload) async {
    try {
      await _bridge.sendControlTo(address, payload);
    } catch (e) {
      lastError = 'falló un mensaje de control';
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
      lastError = 'falló un mensaje de control';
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
