import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:tk_music/data/repositories/app_folder_song_repository.dart';
import 'package:tk_music/data/repositories/desktop_audio_import_repository.dart';
import 'package:tk_music/services/app_music_folder.dart';
import 'package:tk_music/services/desktop_hooks.dart';

/// Registra lo propio del iPhone/iPad: la biblioteca es la carpeta de la app
/// y se vuelve a mirar cada vez que se vuelve a ella (pudieron sumar
/// canciones desde Archivos o desde la PC).
Future<void> registerIosFeatures() async {
  final folder = AppMusicFolder.instance;
  final root = (await folder.root()).path;
  DesktopHooks.songRepository = AppFolderSongRepository.new;
  DesktopHooks.audioImportRepository = () =>
      DesktopAudioImportRepository(musicFolder: root, onAdded: folder.added);
  DesktopHooks.libraryRevision = folder.revision;
  DesktopHooks.addSongs = folder.addFromPicker;
  AppLifecycleListener(onResume: () => unawaited(folder.refresh()));
}
