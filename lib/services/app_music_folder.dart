import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// La música en el iPhone/iPad: iOS no deja leer los archivos de otras apps
/// ni tiene un índice como MediaStore, así que la biblioteca es la carpeta
/// propia de la app. Se llena desde el botón "Agregar canciones", desde la
/// app Archivos (En mi iPhone → TK Music) o por cable desde la PC.
class AppMusicFolder {
  AppMusicFolder({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationDocumentsDirectory;

  static final instance = AppMusicFolder();

  /// Lo que reproduce el sistema de Apple (sin OGG, OPUS ni WMA).
  static const extensions = {
    '.mp3',
    '.m4a',
    '.aac',
    '.wav',
    '.flac',
    '.aif',
    '.aiff',
  };

  final Future<Directory> Function() _directory;

  /// Sube cada vez que cambia el contenido (para recargar la biblioteca).
  final revision = ValueNotifier<int>(0);

  Set<String>? _known;

  Future<Directory> root() => _directory();

  /// La ruta de [path] adentro de la carpeta. iOS mueve la carpeta de la app
  /// en cada actualización: lo que se guarde en disco (ids de favoritos,
  /// listas) tiene que salir de esta ruta y no de la completa.
  static String relativePath(String root, String path) =>
      p.split(p.relative(path, from: root)).join('/');

  /// Todas las canciones de la carpeta, con su fecha.
  Future<List<(String path, DateTime modified)>> files() async {
    final found = <(String, DateTime)>[];
    try {
      final dir = await root();
      await for (final entity in dir.list(recursive: true)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.') ||
            !extensions.contains(p.extension(name).toLowerCase())) {
          continue;
        }
        found.add((entity.path, (await entity.stat()).modified));
      }
    } on FileSystemException catch (e) {
      debugPrint('No se pudo leer la carpeta de música: $e');
    }
    _known = {for (final (path, _) in found) path};
    return found;
  }

  /// Vuelve a mirar la carpeta (al volver a la app) y avisa si cambió.
  Future<void> refresh() async {
    final before = _known;
    await files();
    if (before == null || !setEquals(before, _known)) revision.value++;
  }

  /// Avisa que se sumaron [paths].
  Future<void> added(List<String> paths) async => revision.value++;

  /// Deja elegir canciones y las copia a la carpeta. Devuelve cuántas.
  Future<int> addFromPicker() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [for (final e in extensions) e.substring(1)],
      allowMultiple: true,
    );
    return addFiles([
      for (final file in picked?.files ?? const <PlatformFile>[])
        if (file.path != null) file.path!,
    ]);
  }

  /// Copia [paths] a la carpeta, sin pisar las que ya estén con ese nombre.
  Future<int> addFiles(List<String> paths) async {
    if (paths.isEmpty) return 0;
    final dir = await root();
    var count = 0;
    for (final path in paths) {
      final base = p.basenameWithoutExtension(path);
      final ext = p.extension(path);
      var target = p.join(dir.path, '$base$ext');
      for (var n = 2; await File(target).exists(); n++) {
        target = p.join(dir.path, '$base ($n)$ext');
      }
      try {
        await File(path).copy(target);
        count++;
      } on FileSystemException catch (e) {
        debugPrint('No se pudo copiar $path: $e');
      }
    }
    if (count > 0) revision.value++;
    return count;
  }
}
