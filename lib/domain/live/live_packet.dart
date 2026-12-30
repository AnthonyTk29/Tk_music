import 'dart:typed_data';

/// Un trozo de audio en vivo. Viaja en el frame binario 6 del mismo canal
/// que ya usa la sesión (TCP en Wi-Fi, RFCOMM en Bluetooth).
///
/// Las versiones anteriores descartan un frame de tipo desconocido sin
/// cortar la conexión, así que un invitado viejo no se cae: simplemente no
/// suena el vivo.
///
/// ```
/// [0..3]  'T' 'K' 'L' '1'
/// [4..7]  secuencia (uint32, big-endian)
/// [8..11] instante de captura en el reloj del emisor, ms (uint32)
/// [12..13] frecuencia (uint16)
/// [14]    canales
/// [15]    reservado (0)
/// [16..]  PCM s16le
/// ```
class LivePacket {
  const LivePacket({
    required this.sequence,
    required this.captureMs,
    required this.sampleRate,
    required this.channels,
    required this.pcm,
  });

  static const magic0 = 0x54; // T
  static const magic1 = 0x4B; // K
  static const magic2 = 0x4C; // L
  static const magic3 = 0x31; // 1
  static const headerSize = 16;

  /// Tope de un paquete: 20 ms de estéreo a 48 kHz son 3840 bytes; se deja
  /// margen y se rechaza cualquier cosa más grande.
  static const maxPcmBytes = 16 * 1024;

  final int sequence;
  final int captureMs;
  final int sampleRate;
  final int channels;
  final Uint8List pcm;

  Uint8List encode() {
    final out = Uint8List(headerSize + pcm.length);
    final data = ByteData.sublistView(out);
    out[0] = magic0;
    out[1] = magic1;
    out[2] = magic2;
    out[3] = magic3;
    data.setUint32(4, sequence);
    data.setUint32(8, captureMs);
    data.setUint16(12, sampleRate);
    out[14] = channels;
    out[15] = 0;
    out.setRange(headerSize, out.length, pcm);
    return out;
  }

  /// `null` si los bytes no son un paquete de esta versión.
  static LivePacket? tryDecode(Uint8List bytes) {
    if (bytes.length < headerSize) return null;
    if (bytes[0] != magic0 ||
        bytes[1] != magic1 ||
        bytes[2] != magic2 ||
        bytes[3] != magic3) {
      return null;
    }
    final data = ByteData.sublistView(bytes);
    final pcmLength = bytes.length - headerSize;
    if (pcmLength == 0 || pcmLength > maxPcmBytes || pcmLength.isOdd) {
      return null;
    }
    final channels = bytes[14];
    final sampleRate = data.getUint16(12);
    if (channels != 1 && channels != 2) return null;
    if (sampleRate < 8000 || sampleRate > 48000) return null;
    if (pcmLength % (channels * 2) != 0) return null;
    return LivePacket(
      sequence: data.getUint32(4),
      captureMs: data.getUint32(8),
      sampleRate: sampleRate,
      channels: channels,
      pcm: Uint8List.sublistView(bytes, headerSize),
    );
  }
}
