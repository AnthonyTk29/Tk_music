import 'dart:async';

import 'package:media_kit/media_kit.dart' as mk;

import 'package:tk_music/domain/entities/audio_channels.dart';

import 'basic_player.dart';
import 'basic_player_engine.dart';

/// Reproductor de Sincronizar y del Mezclador en la PC. Solo lo registra
/// el arranque de escritorio.
class DesktopBasicPlayer implements BasicPlayerEngine {
  DesktopBasicPlayer() {
    final player = mk.Player();
    _player = player;
    _subs.addAll([
      player.stream.position.listen((p) => _stamp(p)),
      player.stream.playing.listen((_) => _stamp(player.state.position)),
      player.stream.rate.listen((_) => _stamp(position)),
    ]);
  }

  late final mk.Player _player;
  final List<StreamSubscription<Object?>> _subs = [];
  final _clock = Stopwatch()..start();
  Duration _marked = Duration.zero;
  int _stampUs = 0;

  void _stamp(Duration position) {
    _marked = position;
    _stampUs = _clock.elapsedMicroseconds;
  }

  @override
  Future<void> setFilePath(String path) =>
      _player.open(mk.Media(path), play: false);

  @override
  Future<void> setUrl(Uri url) =>
      _player.open(mk.Media(url.toString()), play: false);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) {
    _stamp(position);
    return _player.seek(position);
  }

  @override
  Future<void> setSpeed(double speed) => _player.setRate(speed);

  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume((volume * 100).clamp(0, 130).toDouble());

  @override
  Future<void> setChannels(AudioChannels channels) async {
    final platform = _player.platform;
    if (platform is mk.NativePlayer) {
      await platform.setProperty('af', channelSideFilter(channels));
    }
  }

  @override
  bool get playing => _player.state.playing;

  @override
  bool get buffering => _player.state.buffering;

  @override
  Duration get position {
    final state = _player.state;
    if (!state.playing || state.buffering) return _marked;
    final elapsedUs = _clock.elapsedMicroseconds - _stampUs;
    var estimate =
        _marked + Duration(microseconds: (elapsedUs * state.rate).round());
    if (state.duration > Duration.zero && estimate > state.duration) {
      estimate = state.duration;
    }
    return estimate;
  }

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Duration? get duration {
    final duration = _player.state.duration;
    return duration == Duration.zero ? null : duration;
  }

  @override
  double get speed => _player.state.rate;

  @override
  Stream<void> get completed =>
      _player.stream.completed.where((done) => done);

  @override
  Future<void> dispose() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    await _player.dispose();
  }
}
