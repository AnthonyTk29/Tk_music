import 'dart:typed_data';

import 'package:tk_music/domain/live/live_audio_format.dart';

/// Junta bytes de captura hasta completar paquetes de 20 ms, y convierte
/// el formato del sistema al formato que viaja por la sesión.
class PcmFramer {
  PcmFramer({required this.input, required this.output});

  final LiveAudioFormat input;
  final LiveAudioFormat output;

  final BytesBuilder _pending = BytesBuilder(copy: false);

  /// Devuelve cero o más paquetes listos para mandar.
  List<Uint8List> add(Uint8List chunk) {
    _pending.add(chunk);
    final converted = _convert(_pending.takeBytes());
    final packetBytes = output.packetBytes;
    final packets = <Uint8List>[];
    var offset = 0;
    while (converted.length - offset >= packetBytes) {
      packets.add(Uint8List.sublistView(converted, offset, offset + packetBytes));
      offset += packetBytes;
    }
    if (offset < converted.length) {
      _pending.add(Uint8List.sublistView(converted, offset));
    }
    return packets;
  }

  void reset() => _pending.clear();

  Uint8List _convert(Uint8List pcm) {
    if (input.sampleRate == output.sampleRate &&
        input.channels == output.channels) {
      return pcm;
    }
    final inFrames = pcm.length ~/ input.bytesPerFrame;
    if (inFrames == 0) return Uint8List(0);
    final ratio = input.sampleRate / output.sampleRate;
    final outFrames = (inFrames / ratio).floor();
    final out = Uint8List(outFrames * output.bytesPerFrame);
    final src = ByteData.sublistView(pcm);
    final dst = ByteData.sublistView(out);
    for (var i = 0; i < outFrames; i++) {
      final srcIndex = (i * ratio).floor().clamp(0, inFrames - 1);
      final left = src.getInt16(srcIndex * input.bytesPerFrame, Endian.little);
      final right = input.channels > 1
          ? src.getInt16(srcIndex * input.bytesPerFrame + 2, Endian.little)
          : left;
      if (output.channels == 1) {
        dst.setInt16(i * 2, ((left + right) ~/ 2), Endian.little);
      } else {
        dst.setInt16(i * 4, left, Endian.little);
        dst.setInt16(i * 4 + 2, right, Endian.little);
      }
    }
    return out;
  }
}

/// Silencio del tamaño de un paquete, para tapar un hueco del búfer.
Uint8List silentPacket(LiveAudioFormat format) =>
    Uint8List(format.packetBytes);
