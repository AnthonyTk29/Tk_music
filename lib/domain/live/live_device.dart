/// Un dispositivo de la sesión, visto desde la burbuja.
class LiveDevice {
  LiveDevice({
    required this.id,
    required this.name,
    required this.supportsLive,
    this.enabled = true,
    this.volume = 80,
    this.connected = true,
    String? linkState,
    String? receiveLabel,
  })  : linkState = linkState ?? (supportsLive ? 'ready' : 'checking'),
        receiveLabel =
            receiveLabel ?? (supportsLive ? 'Listo' : 'Comprobando...');

  /// Dirección de la conexión (anfitrión) o `host` / id del roster (invitado).
  final String id;
  final String name;

  /// `false` si esa versión de TK Music no anunció el audio en vivo.
  final bool supportsLive;

  /// Interruptor del panel: si está apagado, no recibe el vivo.
  bool enabled;

  /// Volumen con el que ese dispositivo reproduce el vivo (0–100).
  int volume;

  bool connected;

  /// checking, ready o incompatible.
  String linkState;

  /// Texto del panel: Listo, Recibiendo sonido, etc.
  String receiveLabel;

  /// El interruptor se puede tocar mientras el equipo esté conectado y
  /// no haya respondido con una versión incompatible.
  bool get switchEnabled => connected && linkState != 'incompatible';

  /// Recibe audio solo si está conectado, la versión lo entiende y el
  /// interruptor está prendido.
  bool get receivesLive =>
      connected && supportsLive && enabled && linkState == 'ready';

  LiveDevice copy() => LiveDevice(
        id: id,
        name: name,
        supportsLive: supportsLive,
        enabled: enabled,
        volume: volume,
        connected: connected,
        linkState: linkState,
        receiveLabel: receiveLabel,
      );
}

/// Selección de a quién le llega el audio en vivo.
///
/// El servidor Wi-Fi acepta a cualquiera que salude, así que el audio no
/// se manda a "todos los conectados": solo a los que el usuario dejó
/// prendidos y cuya versión anunció el protocolo de vivo.
class LiveDeviceSelection {
  LiveDeviceSelection([List<LiveDevice>? devices])
      : _devices = {for (final device in devices ?? const <LiveDevice>[]) device.id: device};

  final Map<String, LiveDevice> _devices;

  List<LiveDevice> get devices =>
      _devices.values.toList(growable: false)
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  int get connectedCount =>
      _devices.values.where((device) => device.connected).length;

  /// Cuántos van a recibir el vivo si se transmite ahora.
  int get receivingCount =>
      _devices.values.where((device) => device.receivesLive).length;

  List<LiveDevice> get receivers =>
      _devices.values.where((device) => device.receivesLive).toList();

  LiveDevice? operator [](String id) => _devices[id];

  /// Actualiza la lista con los conectados ahora. Conserva interruptor y
  /// volumen de los que ya estaban; los nuevos entran prendidos al 80 %.
  /// Los que se fueron quedan marcados como desconectados y no reciben.
  void syncConnected(List<LiveDevice> connected) {
    final seen = <String>{};
    for (final incoming in connected) {
      seen.add(incoming.id);
      final current = _devices[incoming.id];
      if (current == null) {
        _devices[incoming.id] = incoming.copy()..connected = true;
      } else {
        _devices[incoming.id] = LiveDevice(
          id: incoming.id,
          name: incoming.name,
          supportsLive: incoming.supportsLive,
          enabled: current.enabled,
          volume: current.volume,
          connected: true,
          linkState: incoming.linkState,
          receiveLabel: incoming.receiveLabel,
        );
      }
    }
    for (final device in _devices.values) {
      if (!seen.contains(device.id)) device.connected = false;
    }
  }

  void setEnabled(String id, bool enabled) {
    final device = _devices[id];
    // La intención se guarda aunque todavía falte la confirmación.
    // Solo se ignora si la otra versión ya respondió y no sirve.
    if (device == null || !device.connected) return;
    if (device.linkState == 'incompatible') return;
    device.enabled = enabled;
  }

  void setVolume(String id, int volume) {
    final device = _devices[id];
    if (device == null) return;
    device.volume = volume.clamp(0, 100);
  }

  /// Ids a los que hay que mandar cada paquete.
  Set<String> get receiverIds =>
      {for (final device in receivers) device.id};
}
