import 'dart:io';

import 'package:flutter/services.dart';

import 'package:tk_music/services/security/security_platform.dart';

/// Revisión de seguridad en Android (canal `tk_music/security`, ver
/// SecurityBridge.kt): la biblioteca por su ruta, las carpetas habilitadas
/// (pendrive, WhatsApp) por uri content://. Qué es un virus lo decide el
/// motor propio de la app. No hay cuarentena ni carpetas "de sistema".
class AndroidSecurityPlatform implements SecurityPlatform {
  AndroidSecurityPlatform({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('tk_music/security');

  final MethodChannel _channel;

  @override
  Set<String> get probeableExtensions => const {
        'mp3', 'wav', 'm4a', 'mp4', 'aac', 'flac', 'ogg', 'oga', 'opus', //
        'amr', '3gp', 'webm', 'weba',
      };

  @override
  Future<ScanEntry> describe(String path, {int? knownDurationMs}) async {
    var size = 0;
    try {
      size = await File(path).length();
    } catch (_) {}
    final cut = path.lastIndexOf('/');
    return ScanEntry(
      id: path,
      name: cut < 0 ? path : path.substring(cut + 1),
      location: cut <= 0 ? path : path.substring(0, cut),
      size: size,
      knownDurationMs: knownDurationMs,
    );
  }

  @override
  Stream<ScanEntry> list(FolderTarget target) async* {
    final raw = await _channel.invokeListMethod<Object?>(
        'listAllFiles', {'uri': target.id, 'maxDepth': 14});
    for (final item in raw ?? const []) {
      final map = Map<String, Object?>.from(item as Map);
      yield ScanEntry(
        id: map['id'] as String,
        name: map['name'] as String? ?? '',
        location: map['location'] as String? ?? target.label,
        size: (map['size'] as num?)?.toInt() ?? 0,
        isDirectory: map['isDirectory'] == true,
        atRoot: map['atRoot'] == true,
      );
    }
  }

  @override
  Future<List<int>> readHead(String id, int count) async {
    // Los audios de la biblioteca se leen directo; si Android no deja,
    // por el sistema.
    if (!id.startsWith('content://')) {
      RandomAccessFile? file;
      try {
        file = await File(id).open();
        return await file.read(count);
      } catch (_) {
        // Sigue abajo.
      } finally {
        await file?.close();
      }
    }
    try {
      return await _channel.invokeMethod<Uint8List>(
              'readHead', {'id': id, 'count': count}) ??
          const [];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AudioProbe?>> probe(List<String> ids) async {
    final raw =
        await _channel.invokeListMethod<Object?>('probeAudio', {'ids': ids});
    return [
      for (final item in raw ?? const [])
        if (item is Map)
          (
            durationMs: (item['durationMs'] as num?)?.toInt(),
            bitrate: (item['bitrate'] as num?)?.toInt(),
          )
        else
          null,
    ];
  }

  @override
  Future<String?> sha256Of(String id) async {
    try {
      return await _channel.invokeMethod<String>('sha256', {'id': id});
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<int>?> apkManifest(String id) async {
    try {
      return await _channel.invokeMethod<Uint8List>('apkManifest', {'id': id});
    } catch (_) {
      return null;
    }
  }

  @override
  bool get supportsQuarantine => false;

  @override
  bool get supportsUnhide => false;

  @override
  Future<Set<String>> delete(List<String> ids) async {
    final uris = [
      for (final id in ids)
        if (id.startsWith('content://')) id
    ];
    final paths = [
      for (final id in ids)
        if (!id.startsWith('content://')) id
    ];
    final deleted = <String>{};
    if (uris.isNotEmpty) {
      deleted.addAll(await _channel
              .invokeListMethod<String>('deleteUris', {'uris': uris}) ??
          const []);
    }
    if (paths.isNotEmpty) {
      // En Android 11+ el sistema muestra su propia confirmación.
      deleted.addAll(await _channel
              .invokeListMethod<String>('deleteMediaFiles', {'paths': paths}) ??
          const []);
    }
    return deleted;
  }

  @override
  Future<bool> unhide(String folderId) async => false;
}
