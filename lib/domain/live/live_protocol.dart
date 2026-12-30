import 'live_audio_format.dart';

/// Mensajes de control del audio en vivo. Viajan como JSON por el mismo
/// canal que el resto de la sesión. Una versión vieja ignora un `type`
/// que no conoce, así que no se rompe: solo no participa del vivo.
class LiveProtocol {
  LiveProtocol._();

  /// Versión de este protocolo. El saludo lleva `live: 1`.
  static const int version = 1;

  static const caps = 'live_caps';
  static const roster = 'live_roster';
  static const start = 'live_start';
  static const stop = 'live_stop';
  static const targets = 'live_targets';
  static const volume = 'live_volume';

  static bool isLiveType(Object? type) =>
      type is String && type.startsWith('live_');

  static Map<String, dynamic> capsMessage({required String name}) => {
        'type': caps,
        'v': version,
        'name': name,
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
  }) =>
      {
        'type': start,
        'v': version,
        'streamId': streamId,
        'format': format.toJson(),
        'targets': targetIds,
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
    return LiveStart(streamId: streamId, format: format, targetIds: targets);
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

class LiveStart {
  const LiveStart({
    required this.streamId,
    required this.format,
    required this.targetIds,
  });

  final String streamId;
  final LiveAudioFormat format;
  final List<String> targetIds;
}
