/// Formato del audio en vivo que viaja entre dispositivos de TK Music.
///
/// Wi-Fi lleva estéreo a 48 kHz (la red local lo banca). Bluetooth clásico
/// reparte ~100–200 KB/s entre todos los invitados, así que ahí va mono a
/// 24 kHz: se entiende la música y no tapa los mensajes de control.
class LiveAudioFormat {
  const LiveAudioFormat({
    required this.sampleRate,
    required this.channels,
  });

  /// PCM firmado de 16 bits, little-endian. Único formato del protocolo v1.
  static const int bitsPerSample = 16;

  /// Cada paquete lleva 20 ms: equilibrio entre demora y cantidad de envíos.
  static const int frameMs = 20;

  static const wifi = LiveAudioFormat(sampleRate: 48000, channels: 2);
  static const bluetooth = LiveAudioFormat(sampleRate: 24000, channels: 1);

  final int sampleRate;
  final int channels;

  int get bytesPerFrame => channels * (bitsPerSample ~/ 8);

  /// Muestras (por canal) en un paquete de [frameMs].
  int get samplesPerPacket => sampleRate * frameMs ~/ 1000;

  /// Bytes de PCM en un paquete de [frameMs].
  int get packetBytes => samplesPerPacket * bytesPerFrame;

  /// Wi-Fi o Bluetooth, según la etiqueta del transporte de la sesión.
  static LiveAudioFormat forTransport(String transportLabel) =>
      transportLabel == 'Bluetooth' ? bluetooth : wifi;

  Map<String, int> toJson() => {
        'sampleRate': sampleRate,
        'channels': channels,
        'frameMs': frameMs,
      };

  /// `null` si el mapa no describe un formato que esta versión reproduce.
  static LiveAudioFormat? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final rate = (raw['sampleRate'] as num?)?.toInt();
    final channels = (raw['channels'] as num?)?.toInt();
    if (rate == null || channels == null) return null;
    if (rate < 8000 || rate > 48000) return null;
    if (channels != 1 && channels != 2) return null;
    return LiveAudioFormat(sampleRate: rate, channels: channels);
  }

  @override
  bool operator ==(Object other) =>
      other is LiveAudioFormat &&
      other.sampleRate == sampleRate &&
      other.channels == channels;

  @override
  int get hashCode => Object.hash(sampleRate, channels);
}
