import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:tk_music/domain/entities/song.dart';
import 'package:tk_music/domain/repositories/audio_import_repository.dart';
import 'package:tk_music/domain/repositories/song_repository.dart';
import 'package:tk_music/services/basic_player_engine.dart';
import 'package:tk_music/services/security/security_platform.dart';

/// Enganches que registra el arranque de cada plataforma.
///
/// El APK de Android entra por `main_android.dart` y no registra nada de
/// esto: usa just_audio y MediaStore. Windows, macOS y Linux registran el
/// reproductor de media_kit y la biblioteca de la PC. iOS registra solo la
/// biblioteca de la carpeta de la app; su reproductor sigue siendo just_audio.
class PlatformHooks {
  PlatformHooks._();

  static Widget Function()? firstScanProgress;

  static Widget Function({
    required List<Song> librarySongs,
    required Future<void> Function(Song song, List<Song> queue) onPlay,
    required void Function(List<String> paths) onFilesDeleted,
  })? libraryFilesPane;

  static Listenable? libraryRevision;

  static Future<void> Function(List<String> paths)? removeLibraryFiles;

  /// Deja elegir canciones para sumarlas a la biblioteca (iOS). Devuelve
  /// cuántas se sumaron.
  static Future<int> Function()? addSongs;

  static void Function(BuildContext context)? openDj;

  static SongRepository Function()? songRepository;

  static AudioImportRepository Function()? audioImportRepository;

  static SecurityPlatform Function()? securityPlatform;

  static Future<Uint8List?> Function(String path, int size)? artwork;

  /// Reproductor de media_kit. Solo lo registra el escritorio. Si queda
  /// vacío, [BasicPlayer] usa just_audio.
  static BasicPlayerEngine Function()? createPlayer;
}
