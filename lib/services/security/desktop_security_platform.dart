import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:tk_music/services/dj/audio_quality.dart';
import 'package:tk_music/services/dj/music_files.dart'
    show skippedSystemFolders;
import 'package:tk_music/services/security/security_platform.dart';

/// Revisión de seguridad en la PC: lee el disco directo, mide los audios
/// con el sistema de propiedades de Windows (desktop_media_plugin.cpp), y
/// usa la Papelera y `attrib` para las carpetas escondidas. Qué es un virus
/// lo decide el motor propio de la app, no un antivirus externo.
class DesktopSecurityPlatform implements SecurityPlatform {
  DesktopSecurityPlatform({
    AudioQualityService? quality,
    MethodChannel? media,
    this.runProcess = Process.run,
  })  : _quality = quality ?? AudioQualityService.instance,
        _media = media ?? const MethodChannel('tk_music/desktop_media');

  final AudioQualityService _quality;
  final MethodChannel _media;

  /// Para los tests.
  final Future<ProcessResult> Function(String, List<String>) runProcess;

  /// Hasta dónde se baja en carpetas (un pendrive o una carpeta de música
  /// no tienen más).
  static const maxDepth = 14;

  @override
  Set<String> get probeableExtensions =>
      const {'mp3', 'wav', 'wma', 'm4a', 'mp4', 'aac', 'flac'};

  @override
  Future<ScanEntry> describe(String path, {int? knownDurationMs}) async {
    var size = 0;
    try {
      size = (await File(path).stat()).size;
    } catch (_) {}
    return ScanEntry(
      id: path,
      name: p.basename(path),
      location: p.dirname(path),
      size: size,
      knownDurationMs: knownDurationMs,
    );
  }

  @override
  Stream<ScanEntry> list(FolderTarget target) async* {
    final root = target.id;
    final attributes = await _rootAttributes(root);
    final pending = <(Directory, int)>[(Directory(root), 0)];
    while (pending.isNotEmpty) {
      final (dir, depth) = pending.removeLast();
      final atRoot = depth == 0;
      List<FileSystemEntity> children;
      try {
        children = await dir.list(followLinks: false).toList();
      } catch (_) {
        continue; // Sin permiso o un disco que no responde.
      }
      for (final entity in children) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          final lower = name.toLowerCase();
          final attrs = atRoot ? attributes[lower] : null;
          if (atRoot) {
            yield ScanEntry(
              id: entity.path,
              name: name,
              location: dir.path,
              size: 0,
              isDirectory: true,
              hidden: attrs?.hidden ?? false,
              system: attrs?.system ?? false,
              atRoot: true,
            );
          }
          if (depth < maxDepth &&
              !lower.startsWith(r'$') &&
              !(depth > 0 && lower.startsWith('.')) &&
              lower != 'system volume information' &&
              !skippedSystemFolders.contains(lower)) {
            pending.add((entity, depth + 1));
          }
        } else if (entity is File) {
          int size;
          try {
            size = (await entity.stat()).size;
          } catch (_) {
            continue;
          }
          yield ScanEntry(
            id: entity.path,
            name: name,
            location: dir.path,
            size: size,
            atRoot: atRoot,
          );
        }
      }
    }
  }

  /// Atributos (oculto/sistema) de lo que hay en la raíz: Dart no los ve,
  /// se piden a `attrib`. Vacío fuera de Windows o si falla.
  Future<Map<String, ({bool hidden, bool system})>> _rootAttributes(
      String root) async {
    if (!Platform.isWindows) return const {};
    try {
      final result = await runProcess('attrib', ['/d', p.join(root, '*')]);
      return parseAttribOutput('${result.stdout}', root);
    } catch (_) {
      return const {};
    }
  }

  /// Lee la salida de `attrib /d carpeta\*`: "A  SH   E:\Musica" → Musica
  /// oculta y de sistema. Claves en minúsculas.
  static Map<String, ({bool hidden, bool system})> parseAttribOutput(
      String output, String root) {
    final result = <String, ({bool hidden, bool system})>{};
    final prefix = root.endsWith(r'\') ? root : '$root\\';
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final at = line.toLowerCase().indexOf(prefix.toLowerCase());
      if (at < 0) continue;
      final flags = line.substring(0, at);
      final name = line.substring(at + prefix.length).trim();
      if (name.isEmpty || name.contains(r'\')) continue;
      result[name.toLowerCase()] =
          (hidden: flags.contains('H'), system: flags.contains('S'));
    }
    return result;
  }

  @override
  Future<List<int>> readHead(String id, int count) async {
    RandomAccessFile? file;
    try {
      file = await File(id).open();
      return await file.read(count);
    } catch (_) {
      return const [];
    } finally {
      await file?.close();
    }
  }

  @override
  Future<List<AudioProbe?>> probe(List<String> ids) async {
    // Si el sistema no puede medir (no es Windows, el plugin falló), tira:
    // el que revisa no marca nada como dañado por eso.
    if (!Platform.isWindows) throw UnsupportedError('Sin medición');
    final list =
        await _media.invokeListMethod<Object?>('audioInfo', {'paths': ids});
    if (list == null) throw StateError('Sin respuesta');
    return [
      for (var i = 0; i < ids.length; i++)
        if (i < list.length && list[i] is Map)
          _probeOf(list[i]! as Map)
        else
          null,
    ];
  }

  static AudioProbe? _probeOf(Map<Object?, Object?> map) {
    final duration = (map['durationMs'] as num?)?.toInt();
    if (duration == null || duration <= 0) return null;
    return (durationMs: duration, bitrate: (map['bitrate'] as num?)?.toInt());
  }

  // ---- Motor propio ----

  @override
  Future<String?> sha256Of(String id) async {
    try {
      final digest = await sha256.bind(File(id).openRead()).first;
      return digest.toString();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<int>?> apkManifest(String id) async {
    InputFileStream? input;
    try {
      input = InputFileStream(id);
      final archive = ZipDecoder().decodeStream(input);
      return archive.findFile('AndroidManifest.xml')?.readBytes();
    } catch (_) {
      return null;
    } finally {
      input?.closeSync();
    }
  }

  // ---- Acciones ----

  @override
  bool get supportsQuarantine => true;

  @override
  bool get supportsUnhide => Platform.isWindows;

  @override
  Future<Set<String>> delete(List<String> ids) => _quality.recycle(ids);

  @override
  Future<bool> unhide(String folderId) async {
    try {
      final folder = await runProcess('attrib', ['-h', '-s', '-r', folderId]);
      // Lo de adentro también suele quedar escondido.
      await runProcess(
          'attrib', ['-h', '-s', '-r', p.join(folderId, '*'), '/s', '/d']);
      return folder.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
