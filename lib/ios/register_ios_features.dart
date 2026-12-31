import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:tk_music/data/repositories/app_folder_song_repository.dart';
import 'package:tk_music/data/repositories/desktop_audio_import_repository.dart';
import 'package:tk_music/services/app_music_folder.dart';
import 'package:tk_music/services/platform_hooks.dart';

/// Registra lo propio del iPhone/iPad: la biblioteca es la carpeta de la app
/// y se vuelve a mirar cada vez que se vuelve a ella (pudieron sumar
/// canciones desde Archivos o desde la PC).
Future<void> registerIosFeatures() async {
  final folder = AppMusicFolder.instance;
  final root = (await folder.root()).path;
  PlatformHooks.songRepository = AppFolderSongRepository.new;
  PlatformHooks.audioImportRepository = () =>
      DesktopAudioImportRepository(musicFolder: root, onAdded: folder.added);
  PlatformHooks.libraryRevision = folder.revision;
  PlatformHooks.addSongs = folder.addFromPicker;
  // El reproductor de iOS es just_audio: no se instala el de media_kit.
  PlatformHooks.createPlayer = null;
  AppLifecycleListener(onResume: () => unawaited(folder.refresh()));
}
