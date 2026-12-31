import 'package:path/path.dart' as p;

import 'package:tk_music/domain/entities/song.dart';
import 'package:tk_music/domain/entities/song_id.dart';
import 'package:tk_music/domain/repositories/song_repository.dart';
import 'package:tk_music/services/app_music_folder.dart';
import 'package:tk_music/services/desktop_media_service.dart';

/// Biblioteca del iPhone/iPad: las canciones de la carpeta de la app (ver
/// [AppMusicFolder]). No hay permiso que pedir para leerla.
class AppFolderSongRepository implements SongRepository {
  AppFolderSongRepository({AppMusicFolder? folder, DesktopMediaService? tags})
      : _folder = folder ?? AppMusicFolder.instance,
        _tags = tags ?? DesktopMediaService.instance;

  final AppMusicFolder _folder;
  final DesktopMediaService _tags;

  @override
  Future<List<Song>> getSongs() async {
    final root = (await _folder.root()).path;
    final files = await _folder.files();
    final tags = await _tags.tagsFor(files);
    final songs = <Song>[
      for (final (i, (path, modified)) in files.indexed)
        Song(
          mediaStoreId: stableSongId(AppMusicFolder.relativePath(root, path)),
          title: _nonEmpty(tags[i]?.title) ?? p.basenameWithoutExtension(path),
          filePath: path,
          artist: _nonEmpty(tags[i]?.artist),
          album: _nonEmpty(tags[i]?.album),
          genre: _nonEmpty(tags[i]?.genre),
          dateAdded: modified,
        ),
    ];
    songs
        .sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return songs;
  }

  static String? _nonEmpty(String? value) =>
      value == null || value.trim().isEmpty ? null : value.trim();

  /// iOS no deja ver los archivos de WhatsApp.
  @override
  Future<List<Song>> getWhatsAppAudios() async => const [];

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<bool> get hasPermission async => true;
}
