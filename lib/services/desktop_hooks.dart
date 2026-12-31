import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:tk_music/domain/entities/song.dart';
import 'package:tk_music/domain/repositories/audio_import_repository.dart';
import 'package:tk_music/domain/repositories/song_repository.dart';
import 'package:tk_music/services/basic_player_engine.dart';
import 'package:tk_music/services/security/security_platform.dart';

/// Enganches que solo registra el arranque de escritorio (y, los de la
/// biblioteca, el de iOS: ver `registerIosFeatures`).
///
/// El APK de Android entra por [main_android.dart] y no importa el Modo DJ,
/// media_kit ni el escáner de discos de la PC. En Windows, [main.dart]
/// registra estas funciones antes de abrir la app.
class DesktopHooks {
  DesktopHooks._();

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

  static BasicPlayerEngine Function()? createPlayer;
}
