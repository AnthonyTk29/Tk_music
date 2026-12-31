import 'package:flutter/material.dart';

import 'package:tk_music/data/repositories/desktop_audio_import_repository.dart';
import 'package:tk_music/data/repositories/desktop_song_repository_impl.dart';
import 'package:tk_music/presentation/pages/dj_screen.dart';
import 'package:tk_music/presentation/widgets/desktop_scan_progress.dart';
import 'package:tk_music/presentation/widgets/dj/dj_file_browser.dart';
import 'package:tk_music/services/desktop_basic_player.dart';
import 'package:tk_music/services/desktop_hooks.dart';
import 'package:tk_music/services/desktop_library_scanner.dart';
import 'package:tk_music/services/desktop_media_service.dart';
import 'package:tk_music/services/security/desktop_security_platform.dart';

/// Registra lo que solo existe en la PC: Modo DJ, escáner de discos,
/// media_kit y la revisión de seguridad de escritorio.
void registerDesktopFeatures() {
  DesktopHooks.firstScanProgress = () => const DesktopScanProgress();
  DesktopHooks.libraryFilesPane = ({
    required librarySongs,
    required onPlay,
    required onFilesDeleted,
  }) =>
      DjFileBrowser.forPlayer(
        librarySongs: librarySongs,
        onPlay: onPlay,
        onFilesDeleted: onFilesDeleted,
      );
  DesktopHooks.libraryRevision = DesktopLibraryScanner.instance.revision;
  DesktopHooks.removeLibraryFiles =
      (paths) => DesktopLibraryScanner.instance.removeFiles(paths);
  DesktopHooks.openDj = (context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const DjScreen()),
    );
  };
  DesktopHooks.songRepository = DesktopSongRepositoryImpl.new;
  DesktopHooks.audioImportRepository = DesktopAudioImportRepository.new;
  DesktopHooks.securityPlatform = DesktopSecurityPlatform.new;
  DesktopHooks.artwork = (path, size) =>
      DesktopMediaService.instance.artwork(path, size: size);
  DesktopHooks.createPlayer = DesktopBasicPlayer.new;
}
