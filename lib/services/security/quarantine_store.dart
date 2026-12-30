import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Un archivo en cuarentena.
class QuarantineItem {
  const QuarantineItem({
    required this.originalPath,
    required this.storedPath,
    required this.reason,
    required this.date,
  });

  factory QuarantineItem.fromJson(Map<String, Object?> json) => QuarantineItem(
        originalPath: json['original'] as String,
        storedPath: json['stored'] as String,
        reason: json['reason'] as String? ?? '',
        date:
            DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime(2000),
      );

  final String originalPath;
  final String storedPath;
  final String reason;
  final DateTime date;

  String get name => p.basename(originalPath);

  Map<String, Object?> toJson() => {
        'original': originalPath,
        'stored': storedPath,
        'reason': reason,
        'date': date.toIso8601String(),
      };
}

/// Cuarentena (desktop): el archivo sospechoso se saca de donde estaba y
/// se guarda en una carpeta de la app con la extensión `.cuarentena`, así
/// no se puede abrir con doble clic. Se puede restaurar a su lugar o
/// mandar a la Papelera.
class QuarantineStore {
  QuarantineStore({String? folder}) : _folder = folder;

  final String? _folder;

  /// %LOCALAPPDATA%\TK Music\Cuarentena
  String get folder =>
      _folder ??
      p.join(
          Platform.environment['LOCALAPPDATA'] ??
              Platform.environment['HOME'] ??
              Directory.systemTemp.path,
          'TK Music',
          'Cuarentena');

  File get _index => File(p.join(folder, 'cuarentena.json'));

  Future<List<QuarantineItem>> items() async {
    try {
      final raw = jsonDecode(await _index.readAsString());
      return [
        for (final item in raw as List)
          QuarantineItem.fromJson(Map<String, Object?>.from(item as Map)),
      ]..sort((a, b) => b.date.compareTo(a.date));
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<QuarantineItem> items) async {
    await Directory(folder).create(recursive: true);
    await _index
        .writeAsString(jsonEncode([for (final item in items) item.toJson()]));
  }

  /// Mueve [path] a la cuarentena. false si no se pudo (en uso, sin
  /// permiso).
  Future<bool> add(String path, {required String reason}) async {
    try {
      await Directory(folder).create(recursive: true);
      final stored = p.join(folder,
          '${DateTime.now().microsecondsSinceEpoch}_${p.basename(path)}.cuarentena');
      await _move(path, stored);
      final all = await items();
      all.add(QuarantineItem(
        originalPath: path,
        storedPath: stored,
        reason: reason,
        date: DateTime.now(),
      ));
      await _save(all);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Lo devuelve a su lugar (con otro nombre si ahí ya hay uno igual).
  /// Devuelve dónde quedó, o null si no se pudo.
  Future<String?> restore(QuarantineItem item) async {
    try {
      var target = item.originalPath;
      final base = p.basenameWithoutExtension(target);
      final ext = p.extension(target);
      for (var n = 2; await File(target).exists(); n++) {
        target = p.join(p.dirname(item.originalPath), '$base ($n)$ext');
      }
      await Directory(p.dirname(target)).create(recursive: true);
      await _move(item.storedPath, target);
      await forget(item);
      return target;
    } catch (_) {
      return null;
    }
  }

  /// Lo saca de la lista (después de mandarlo a la Papelera).
  Future<void> forget(QuarantineItem item) async {
    final all = await items();
    all.removeWhere((i) => i.storedPath == item.storedPath);
    await _save(all);
  }

  /// Mover entre discos (del pendrive a C:) no se puede con rename: se
  /// copia y se borra el original.
  static Future<void> _move(String from, String to) async {
    try {
      await File(from).rename(to);
    } on FileSystemException {
      await File(from).copy(to);
      await File(from).delete();
    }
  }
}
