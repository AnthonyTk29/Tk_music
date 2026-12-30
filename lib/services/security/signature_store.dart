import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Las firmas (huellas SHA-256) de virus conocidos que usa el motor de la
/// Revisión de seguridad. Trae una base dentro de la app y suma las nuevas
/// que publica MalwareBazaar (abuse.ch, datos libres CC0) al actualizar.
/// No se manda nada: solo se baja la lista pública.
class SignatureStore {
  SignatureStore({
    String? folder,
    Future<String> Function()? loadBase,
    HttpClient Function()? httpClient,
    this.feedUrl = defaultFeedUrl,
  })  : _folder = folder,
        _loadBase = loadBase ??
            (() => rootBundle.loadString('assets/security/firmas_base.tsv')),
        _httpClient = httpClient ?? HttpClient.new;

  static final instance = SignatureStore();

  /// Lo publicado en las últimas 48 h, con el nombre de cada virus.
  static const defaultFeedUrl = 'https://bazaar.abuse.ch/export/csv/recent/';

  /// Tope para no llenar la memoria: se quedan las más nuevas.
  static const maxSignatures = 300000;

  final String? _folder;
  final Future<String> Function() _loadBase;
  final HttpClient Function() _httpClient;
  final String feedUrl;

  final _signatures = <String, String>{};
  DateTime? _updatedAt;
  Future<void>? _loading;

  int get count => _signatures.length;

  /// Cuándo se bajaron firmas nuevas por última vez (null: nunca, solo la
  /// base de la app).
  DateTime? get updatedAt => _updatedAt;

  /// El nombre del virus si [sha256] (hex en minúsculas) es de uno conocido.
  String? lookup(String sha256) => _signatures[sha256.toLowerCase()];

  Future<File> _localFile() async {
    final folder = _folder ?? (await getApplicationSupportDirectory()).path;
    return File(p.join(folder, 'firmas_malware.tsv'));
  }

  /// Carga la base de la app y las bajadas antes (una sola vez).
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      _addTsv(await _loadBase());
    } catch (_) {}
    try {
      final file = await _localFile();
      if (await file.exists()) _addTsv(await file.readAsString());
    } catch (_) {}
  }

  void _addTsv(String text) {
    for (final line in const LineSplitter().convert(text)) {
      if (line.startsWith('# actualizado: ')) {
        _updatedAt = DateTime.tryParse(line.substring(15).trim());
        continue;
      }
      if (line.isEmpty || line.startsWith('#')) continue;
      final tab = line.indexOf('\t');
      final sha =
          (tab < 0 ? line : line.substring(0, tab)).trim().toLowerCase();
      if (sha.length != 64) continue;
      _signatures[sha] = tab < 0 ? 'malware' : line.substring(tab + 1).trim();
    }
  }

  /// Baja las firmas nuevas y las guarda. Devuelve cuántas se sumaron.
  /// Tira [SignatureUpdateException] si no hay internet o la lista no
  /// responde.
  Future<int> update() async {
    await load();
    final client = _httpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    final String csv;
    try {
      final request = await client.getUrl(Uri.parse(feedUrl));
      final response =
          await request.close().timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) {
        throw SignatureUpdateException(
            'La lista de firmas no respondió (código ${response.statusCode}).');
      }
      csv = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 90));
    } on SignatureUpdateException {
      rethrow;
    } catch (e) {
      throw SignatureUpdateException(
          'No se pudieron bajar las firmas: revisá la conexión a internet.');
    } finally {
      client.close(force: true);
    }
    final fresh = parseMalwareBazaarCsv(csv);
    if (fresh.isEmpty) {
      throw const SignatureUpdateException(
          'La lista de firmas vino vacía; probá más tarde.');
    }
    var added = 0;
    for (final entry in fresh.entries) {
      if (_signatures.remove(entry.key) == null) added++;
      _signatures[entry.key] = entry.value;
    }
    while (_signatures.length > maxSignatures) {
      _signatures.remove(_signatures.keys.first);
    }
    _updatedAt = DateTime.now();
    await _save();
    return added;
  }

  Future<void> _save() async {
    final file = await _localFile();
    await file.parent.create(recursive: true);
    final buffer = StringBuffer()
      ..writeln('# Firmas de virus conocidos (MalwareBazaar, abuse.ch, CC0).')
      ..writeln('# actualizado: ${_updatedAt!.toIso8601String()}');
    for (final entry in _signatures.entries) {
      buffer.writeln('${entry.key}\t${entry.value}');
    }
    await file.writeAsString(buffer.toString());
  }

  /// Lee el CSV de MalwareBazaar: huella → nombre del virus (o el tipo de
  /// archivo si no tiene nombre).
  static Map<String, String> parseMalwareBazaarCsv(String csv) {
    final field = RegExp(r'"([^"]*)"');
    final sha = RegExp(r'^[0-9a-f]{64}$');
    final result = <String, String>{};
    for (final line in const LineSplitter().convert(csv)) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final fields = [for (final m in field.allMatches(line)) m.group(1)!];
      if (fields.length < 9) continue;
      final hash = fields[1].trim().toLowerCase();
      if (!sha.hasMatch(hash)) continue;
      final signature = fields[8].trim();
      final type = fields[6].trim();
      result[hash] = signature.isNotEmpty && signature.toLowerCase() != 'n/a'
          ? signature
          : (type.isNotEmpty && type.toLowerCase() != 'n/a'
              ? 'malware ($type)'
              : 'malware');
    }
    return result;
  }
}

class SignatureUpdateException implements Exception {
  const SignatureUpdateException(this.message);
  final String message;

  @override
  String toString() => message;
}
