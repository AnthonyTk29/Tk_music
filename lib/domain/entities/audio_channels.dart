import 'dart:typed_data';

/// Qué lado de una canción estéreo suena en un dispositivo. Siempre queda al
/// menos uno. El orden importa: el índice viaja al reproductor de Android.
enum AudioChannels {
  both,
  left,
  right;

  bool get hasLeft => this != right;
  bool get hasRight => this != left;

  /// `null` si [raw] no es un valor conocido.
  static AudioChannels? tryParse(Object? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// PCM estéreo s16le con solo el lado [channels], copiado a los dos
/// parlantes. Con [AudioChannels.both] devuelve [pcm] tal cual.
Uint8List keepStereoSide(Uint8List pcm, AudioChannels channels) {
  if (channels == AudioChannels.both) return pcm;
  final out = Uint8List(pcm.length);
  final from = channels == AudioChannels.left ? 0 : 2;
  for (var i = 0; i + 3 < pcm.length; i += 4) {
    out[i] = out[i + 2] = pcm[i + from];
    out[i + 1] = out[i + 3] = pcm[i + from + 1];
  }
  return out;
}
