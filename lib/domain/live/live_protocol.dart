import 'live_audio_format.dart';

/// Mensajes de control del audio en vivo. Viajan como JSON por el mismo
/// canal que el resto de la sesión. Una versión vieja ignora un `type`
/// que no conoce, así que no se rompe: solo no participa del vivo.
class LiveProtocol {
  LiveProtocol._();

  /// Versión de este protocolo. La 2 agenda cada paquete con el reloj
  /// del anfitrión. La 1 sigue pudiendo sonar, sin esa alineación.
  static const int version = 2;

  static const caps = 'live_caps';
  static const roster = 'live_roster';
  static const start = 'live_start';
  static const stop = 'live_stop';
  static const targets = 'live_targets';
  static const volume = 'live_volume';
  static const status = 'live_status';
  static const clockPing = 'live_clock_ping';
  static const clockPong = 'live_clock_pong';
  static const delay = 'live_delay';
  static const resync = 'live_resync';
  static const autosync = 'live_autosync';
  static const channels = 'live_channels';

  static bool isLiveType(Object? type) =>
      type is String && type.startsWith('live_');

  static Map<String, dynamic> capsMessage({required String name}) => {
        'type': caps,
        'v': version,
        'name': name,
        'channels': true,
      };

  static Map<String, dynamic> rosterMessage(
          List<({String id, String name, bool live})> devices) =>
      {
        'type': roster,
        'devices': [
          for (final device in devices)
            {'id': device.id, 'name': device.name, 'live': device.live},
        ],
      };

  static Map<String, dynamic> startMessage({
    required String streamId,
    required LiveAudioFormat format,
    required List<String> targetIds,
    int? hostEpochMs,
    bool autoSync = true,
  }) =>
      {
        'type': start,
        'v': version,
        'streamId': streamId,
        'format': format.toJson(),
        'targets': targetIds,
        if (hostEpochMs != null) 'hostEpochMs': hostEpochMs,
        'autoSync': autoSync,
      };

  static Map<String, dynamic> stopMessage(String streamId) => {
        'type': stop,
        'streamId': streamId,
      };

  static Map<String, dynamic> targetsMessage({
    required String streamId,
    required List<String> targetIds,
  }) =>
      {
        'type': targets,
        'streamId': streamId,
        'targets': targetIds,
      };

  static Map<String, dynamic> volumeMessage({
    required String streamId,
    required int volume,
  }) =>
      {
        'type': volume,
        'streamId': streamId,
        'volume': volume.clamp(0, 100),
      };

  /// Lee `live_caps`. `null` si no es un anuncio usable.
  static int? parseCapsVersion(Map<String, dynamic> message) {
    if (message['type'] != caps) return null;
    final version = (message['v'] as num?)?.toInt();
    if (version == null || version < 1) return null;
    return version;
  }

  static LiveStart? parseStart(Map<String, dynamic> message) {
    if (message['type'] != start) return null;
    final version = (message['v'] as num?)?.toInt() ?? 0;
    if (version < 1 || version > LiveProtocol.version) return null;
    final streamId = message['streamId'] as String?;
    final format = LiveAudioFormat.tryParse(message['format']);
    if (streamId == null || streamId.isEmpty || format == null) return null;
    final targets = (message['targets'] as List? ?? const [])
        .whereType<String>()
        .toList();
    return LiveStart(
      streamId: streamId,
      format: format,
      targetIds: targets,
      hostEpochMs: (message['hostEpochMs'] as num?)?.toInt(),
      autoSync: message['autoSync'] != false,
    );
  }

  static Map<String, dynamic> clockPingMessage(int t0) => {
        'type': clockPing,
        't0': t0,
      };

  static Map<String, dynamic> clockPongMessage({
    required int t0,
    required int t1,
    required int t2,
  }) =>
      {
        'type': clockPong,
        't0': t0,
        't1': t1,
        't2': t2,
      };

  static Map<String, dynamic> delayMessage({
    required String streamId,
    required int delayMs,
  }) =>
      {
        'type': delay,
        'streamId': streamId,
        'delayMs': delayMs,
      };

  static Map<String, dynamic> resyncMessage() => {'type': resync};

  static Map<String, dynamic> autosyncMessage(bool on) => {
        'type': autosync,
        'on': on,
      };

  static Map<String, dynamic> channelsMessage(String value) => {
        'type': channels,
        'value': value,
      };

  static Map<String, dynamic> statusMessage({
    required String streamId,
    required bool packets,
    required bool playing,
    required int level,
  }) =>
      {
        'type': status,
        'streamId': streamId,
        'packets': packets,
        'playing': playing,
        'level': level.clamp(0, 100),
      };

  static Map<String, dynamic> statusMessageWithOffset({
    required String streamId,
    required bool packets,
    required bool playing,
    required int level,
    int? offsetMs,
    int? playoutErrorMs,
  }) =>
      {
        ...statusMessage(
          streamId: streamId,
          packets: packets,
          playing: playing,
          level: level,
        ),
        if (offsetMs != null) 'offsetMs': offsetMs,
        if (playoutErrorMs != null) 'playoutErrorMs': playoutErrorMs,
      };

  static LiveStatus? parseStatus(Map<String, dynamic> message) {
    if (message['type'] != status) return null;
    final streamId = message['streamId'] as String?;
    if (streamId == null || streamId.isEmpty) return null;
    return LiveStatus(
      streamId: streamId,
      packets: message['packets'] == true,
      playing: message['playing'] == true,
      level: ((message['level'] as num?)?.toInt() ?? 0).clamp(0, 100),
    );
  }

  static String? parseStopId(Map<String, dynamic> message) {
    if (message['type'] != stop) return null;
    final streamId = message['streamId'] as String?;
    if (streamId == null || streamId.isEmpty) return null;
    return streamId;
  }

  static List<({String id, String name, bool live})>? parseRoster(
      Map<String, dynamic> message) {
    if (message['type'] != roster) return null;
    final raw = message['devices'];
    if (raw is! List) return null;
    final devices = <({String id, String name, bool live})>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id'] as String?;
      final name = item['name'] as String?;
      if (id == null || id.isEmpty) continue;
      devices.add((
        id: id,
        name: (name == null || name.isEmpty) ? id : name,
        live: item['live'] == true,
      ));
    }
    return devices;
  }
}

class LiveStatus {
  const LiveStatus({
    required this.streamId,
    required this.packets,
    required this.playing,
    required this.level,
  });

  final String streamId;
  final bool packets;
  final bool playing;
  final int level;
}

class LiveStart {
  const LiveStart({
    required this.streamId,
    required this.format,
    required this.targetIds,
    this.hostEpochMs,
    this.autoSync = true,
  });

  final String streamId;
  final LiveAudioFormat format;
  final List<String> targetIds;

  /// Reloj del anfitrión al arrancar el vivo. Los paquetes cuentan desde acá.
  final int? hostEpochMs;
  final bool autoSync;
}
