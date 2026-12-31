import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/services/basic_player_engine.dart';
import 'package:tk_music/services/platform_hooks.dart';

/// Filtro de mpv que deja sonar solo [channels], copiado a los dos parlantes
/// y al mismo volumen que el original (vacío = la canción tal cual).
///
/// La libmpv de la app solo trae el filtro `equalizer`, sin `pan`: con un
/// ancho enorme su ganancia es pareja en todo el rango audible, así que
/// -200 dB apagan el lado que sobra. El otro sube 6,02 dB porque pasar a mono
/// lo deja a la mitad. Medido con la salida real en
/// test/channel_side_output_test.dart.
String channelSideFilter(AudioChannels channels) {
  if (channels == AudioChannels.both) return '';
  final (keep, mute) =
      channels == AudioChannels.left ? ('FL', 'FR') : ('FR', 'FL');
  String gain(String side, String db) =>
      'equalizer=f=1000:t=q:w=0.001:g=$db:c=$side';
  return 'format=doublep,format=channels=stereo,'
      'lavfi=[${gain(mute, '-200')},${gain(keep, '6.0206')}],'
      'format=channels=mono,format=channels=stereo';
}

/// Reproductor mínimo para los motores que manejan su propio audio aparte
/// del reproductor principal ("Sincronizar con otro dispositivo" y el
/// Mezclador automático).
class BasicPlayer {
  BasicPlayer() : _desktop = PlatformHooks.createPlayer?.call() {
    if (_desktop == null) _jaPlayer = ja.AudioPlayer();
  }

  final BasicPlayerEngine? _desktop;
  ja.AudioPlayer? _jaPlayer;

  Future<void> setFilePath(String path) async {
    final desktop = _desktop;
    if (desktop != null) return desktop.setFilePath(path);
    await _jaPlayer!.setAudioSource(ja.AudioSource.uri(Uri.file(path)));
  }

  /// Carga un id de la cola del reproductor principal: una ruta de archivo o
  /// un URI `content://` (pendrive en Android).
  Future<void> setSource(String id) =>
      id.startsWith('content://') ? setUrl(Uri.parse(id)) : setFilePath(id);

  /// Carga una URL (p. ej. el servidor local de streaming mientras la
  /// canción todavía está llegando por Bluetooth).
  Future<void> setUrl(Uri url) async {
    final desktop = _desktop;
    if (desktop != null) return desktop.setUrl(url);
    await _jaPlayer!.setAudioSource(ja.AudioSource.uri(url));
  }

  /// Vuelve apenas arranca. Ojo: en just_audio el Future de `play()` recién
  /// se completa cuando la reproducción se pausa o termina — esperarlo
  /// dejaba trabado a quien lo llamaba durante toda la canción.
  Future<void> play() async {
    final desktop = _desktop;
    if (desktop != null) return desktop.play();
    unawaited(_jaPlayer!.play().catchError((Object e) {
      debugPrint('BasicPlayer.play falló: $e');
    }));
  }

  Future<void> pause() => _desktop?.pause() ?? _jaPlayer!.pause();

  Future<void> stop() => _desktop?.stop() ?? _jaPlayer!.stop();

  Future<void> seek(Duration position) =>
      _desktop?.seek(position) ?? _jaPlayer!.seek(position);

  Future<void> setSpeed(double speed) =>
      _desktop?.setSpeed(speed) ?? _jaPlayer!.setSpeed(speed);

  /// 1.0 = volumen normal; hasta ~1.3 amplifica (el Automix lo usa para
  /// emparejar temas grabados más bajos).
  Future<void> setVolume(double volume) =>
      _desktop?.setVolume(volume) ?? _jaPlayer!.setVolume(volume);

  /// ¿Se puede elegir qué lado de la canción suena en esta plataforma?
  static bool get supportsChannels =>
      isDesktopPlatform || Platform.isAndroid || Platform.isIOS;

  /// Qué lado de la canción suena. Se puede cambiar mientras suena y se
  /// conserva al cargar otra.
  Future<void> setChannels(AudioChannels channels) async {
    if (!supportsChannels) return;
    final desktop = _desktop;
    if (desktop != null) return desktop.setChannels(channels);
    await _jaPlayer!.tkSetChannelSide(channels.index);
  }

  bool get playing => _desktop?.playing ?? _jaPlayer!.playing;

  /// Esperando datos (p. ej. la parte de la canción que todavía no llegó).
  bool get buffering {
    final desktop = _desktop;
    if (desktop != null) return desktop.buffering;
    final state = _jaPlayer!.processingState;
    return state == ja.ProcessingState.buffering ||
        state == ja.ProcessingState.loading;
  }

  Duration get position => _desktop?.position ?? _jaPlayer!.position;

  Stream<Duration> get positionStream =>
      _desktop?.positionStream ?? _jaPlayer!.positionStream;

  Duration? get duration => _desktop?.duration ?? _jaPlayer!.duration;

  double get speed => _desktop?.speed ?? _jaPlayer!.speed;

  /// Emite cada vez que la canción cargada termina de sonar.
  Stream<void> get completed =>
      _desktop?.completed ??
      _jaPlayer!.processingStateStream
          .where((state) => state == ja.ProcessingState.completed);

  Future<void> dispose() => _desktop?.dispose() ?? _jaPlayer!.dispose();
}
