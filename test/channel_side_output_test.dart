import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/services/basic_player.dart';

/// Usa la libmpv real que deja el build de Windows; sin ella se saltea.
const _libmpv = r'build\windows\x64\runner\Debug\libmpv-2.dll';
const _rate = 44100;

/// Estéreo por tramos, como una canción que pasa de un lado al otro: el
/// primer segundo solo suena la izquierda y el segundo solo la derecha.
File _alternatingWav(Directory dir) {
  const frames = _rate * 2;
  final data = ByteData(44 + frames * 4);
  void text(int o, String v) {
    for (var i = 0; i < v.length; i++) {
      data.setUint8(o + i, v.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + frames * 4, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 2, Endian.little);
  data.setUint32(24, _rate, Endian.little);
  data.setUint32(28, _rate * 4, Endian.little);
  data.setUint16(32, 4, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, frames * 4, Endian.little);
  for (var i = 0; i < frames; i++) {
    final v = (math.sin(2 * math.pi * 440 * i / _rate) * 12000).round();
    data.setInt16(44 + i * 4 + (i < _rate ? 0 : 2), v, Endian.little);
  }
  return File('${dir.path}${Platform.pathSeparator}in.wav')
    ..writeAsBytesSync(data.buffer.asUint8List());
}

/// Nivel (RMS) de cada parlante en el medio del segundo [second].
({double left, double right}) _level(Uint8List pcm, int second) {
  final data = ByteData.sublistView(pcm);
  var l = 0.0, r = 0.0, n = 0;
  final from = second * _rate + _rate ~/ 5;
  for (var i = from; i < from + _rate ~/ 2; i++) {
    final a = data.getInt16(i * 4, Endian.little).toDouble();
    final b = data.getInt16(i * 4 + 2, Endian.little).toDouble();
    l += a * a;
    r += b * b;
    n++;
  }
  return (left: math.sqrt(l / n), right: math.sqrt(r / n));
}

Future<Uint8List> _play(File input, File output, AudioChannels side) async {
  final player = Player();
  final native = player.platform as NativePlayer;
  await native.setProperty('ao', 'pcm');
  await native.setProperty('ao-pcm-file', output.path);
  await native.setProperty('ao-pcm-waveheader', 'no');
  await native.setProperty('audio-channels', 'stereo');
  await native.setProperty('audio-format', 's16');
  await native.setProperty('af', channelSideFilter(side));
  await player.open(Media(input.path), play: true);
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  await player.dispose();
  await Future<void>.delayed(const Duration(milliseconds: 300));
  return output.readAsBytesSync();
}

void main() {
  final hasMpv = Platform.isWindows && File(_libmpv).existsSync();

  test('cada lado suena solo en sus tramos, en los dos parlantes', () async {
    MediaKit.ensureInitialized(libmpv: File(_libmpv).absolute.path);
    final dir = Directory.systemTemp.createTempSync('tk_side_out');
    addTearDown(() => dir.deleteSync(recursive: true));
    final input = _alternatingWav(dir);
    const full = 12000 / math.sqrt2;

    final left =
        await _play(input, File('${dir.path}/l.pcm'), AudioChannels.left);
    final right =
        await _play(input, File('${dir.path}/r.pcm'), AudioChannels.right);
    final both =
        await _play(input, File('${dir.path}/b.pcm'), AudioChannels.both);

    for (final (pcm, sounding) in [(left, 0), (right, 1)]) {
      final on = _level(pcm, sounding);
      final off = _level(pcm, 1 - sounding);
      expect(on.left, closeTo(full, full * 0.02));
      expect(on.right, closeTo(full, full * 0.02));
      expect(off.left, lessThan(2));
      expect(off.right, lessThan(2));
    }
    // Con los dos, la canción tal cual.
    expect(_level(both, 0).left, closeTo(full, full * 0.02));
    expect(_level(both, 0).right, lessThan(2));
    expect(_level(both, 1).left, lessThan(2));
    expect(_level(both, 1).right, closeTo(full, full * 0.02));
  }, skip: !hasMpv, timeout: const Timeout(Duration(minutes: 1)));

  test('el audio en vivo estéreo se queda con el lado elegido', () {
    final pcm = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
    expect(keepStereoSide(pcm, AudioChannels.both), same(pcm));
    expect(keepStereoSide(pcm, AudioChannels.left), [1, 2, 1, 2, 5, 6, 5, 6]);
    expect(keepStereoSide(pcm, AudioChannels.right), [3, 4, 3, 4, 7, 8, 7, 8]);
  });

  test('en mono los dos lados son la misma señal', () {
    final pcm = Uint8List.fromList([1, 2, 3, 4]);
    expect(keepChannelSide(pcm, AudioChannels.left, 1), same(pcm));
    expect(keepChannelSide(pcm, AudioChannels.right, 1), same(pcm));
    expect(keepChannelSide(pcm, AudioChannels.left, 2), [1, 2, 1, 2]);
  });
}
