import 'dart:async';
import 'dart:typed_data';

import 'package:tk_music/domain/security/file_inspector.dart';
import 'package:tk_music/domain/security/security_finding.dart';
import 'package:tk_music/domain/security/threat_engine.dart';
import 'package:tk_music/services/security/security_platform.dart';

/// En qué va la revisión.
class SecurityScanProgress {
  const SecurityScanProgress({
    required this.phase,
    required this.done,
    required this.total,
    required this.current,
    required this.findings,
  });

  final SecurityScanPhase phase;
  final int done;

  /// 0 mientras se buscan los archivos (todavía no se sabe cuántos son).
  final int total;
  final String current;
  final List<SecurityFinding> findings;

  double? get fraction => total == 0 ? null : done / total;
}

enum SecurityScanPhase { listing, inspecting, measuring, done }

/// Arma la revisión de seguridad con el motor propio de la app: recorre lo
/// elegido, lee cada archivo, busca su huella en la lista de virus
/// conocidos, mira por dentro programas, scripts y apps, mide los audios y
/// decide ([evaluateFile]) qué tiene de peligroso o de roto. No usa ningún
/// antivirus externo.
class SecurityScanner {
  SecurityScanner(this.platform,
      {String? Function(String sha256)? knownMalware})
      : _knownMalware = knownMalware ?? ((_) => null);

  final SecurityPlatform platform;
  final String? Function(String sha256) _knownMalware;
  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// Cuánto se lee de cada archivo: alcanza para reconocer el formato y
  /// encontrar el primer cuadro de un MP3 con basura adelante.
  static const headBytes = 4096;

  /// Un acceso directo se lee entero (son chicos) para ver qué ejecuta.
  static const shortcutBytes = 16384;

  /// De un programa se mira hasta esto por dentro (secciones, funciones y
  /// textos están al principio); de un script, hasta [scriptBytes].
  static const programBytes = 16 * 1024 * 1024;
  static const scriptBytes = 2 * 1024 * 1024;

  Stream<SecurityScanProgress> scan(List<ScanTarget> targets) async* {
    _cancelled = false;
    final findings = <SecurityFinding>[];
    SecurityScanProgress progress(
            SecurityScanPhase phase, int done, int total, String current) =>
        SecurityScanProgress(
          phase: phase,
          done: done,
          total: total,
          current: current,
          findings: List.unmodifiable(findings),
        );

    // 1) Qué hay que revisar.
    final entries = <ScanEntry>[];
    final seen = <String>{};
    var lastReport = DateTime.now();
    bool due() {
      final now = DateTime.now();
      if (now.difference(lastReport).inMilliseconds < 150) return false;
      lastReport = now;
      return true;
    }

    for (final target in targets) {
      if (_cancelled) break;
      switch (target) {
        case LibraryTarget(:final songs):
          for (final song in songs) {
            if (_cancelled) break;
            if (!seen.add(song.path)) continue;
            entries.add(await platform.describe(song.path,
                knownDurationMs: song.durationMs));
            if (due()) {
              yield progress(SecurityScanPhase.listing, entries.length, 0,
                  _folderOf(song.path));
            }
          }
        case FolderTarget():
          try {
            await for (final entry in platform.list(target)) {
              if (_cancelled) break;
              if (!seen.add(entry.id)) continue;
              entries.add(entry);
              if (due()) {
                yield progress(SecurityScanPhase.listing, entries.length, 0,
                    entry.location);
              }
            }
          } catch (_) {
            // Una carpeta que no se puede leer no frena las demás.
          }
      }
    }

    // 2) Mirar cada archivo con el motor. Lo que no es un audio a medir se
    // decide en el momento y se suelta (no se guarda su contenido: con
    // miles de archivos se llenaría la memoria).
    final total = entries.length;
    final pending = <int, EngineInput>{};
    final audioToProbe = <int>[];
    for (var i = 0; i < total && !_cancelled; i++) {
      final entry = entries[i];
      final input = await _inspect(entry);
      final head = input.facts.head;
      final waitsForProbe = !entry.isDirectory &&
          input.knownMalware == null &&
          input.body == null &&
          platform.probeableExtensions.contains(input.facts.extension) &&
          head.isNotEmpty &&
          executableKindOf(head) == null;
      if (waitsForProbe) {
        pending[i] = input;
        audioToProbe.add(i);
      } else {
        findings.addAll(evaluateFile(input));
      }
      if (due()) {
        yield progress(SecurityScanPhase.inspecting, i + 1, total, entry.name);
      }
    }

    // 3) Medir los audios (duración y bitrate), de a tandas.
    const batch = 40;
    for (var start = 0;
        start < audioToProbe.length && !_cancelled;
        start += batch) {
      final indexes = audioToProbe.sublist(
          start, (start + batch).clamp(0, audioToProbe.length));
      final List<AudioProbe?> probes;
      try {
        probes = await platform.probe([
          for (final i in indexes) entries[i].id,
        ]);
      } catch (_) {
        // El sistema no puede medir: no se marca nada como dañado por eso.
        break;
      }
      for (var k = 0; k < indexes.length; k++) {
        final i = indexes[k];
        final probe = k < probes.length ? probes[k] : null;
        final input = pending[i]!;
        // Sin datos del decodificador: se intentó y no pudo leerlo.
        final facts = probe == null
            ? input.facts.checked()
            : input.facts.copyWith(
                durationMs: probe.durationMs ?? 0,
                bitrate: probe.bitrate,
              );
        pending[i] = EngineInput(facts: facts);
      }
      yield progress(
          SecurityScanPhase.measuring,
          (start + indexes.length).clamp(0, audioToProbe.length),
          audioToProbe.length,
          entries[indexes.last].name);
    }

    // 4) El veredicto de los audios.
    for (final input in pending.values) {
      findings.addAll(evaluateFile(input));
    }
    // Lo más grave primero.
    findings.sort((a, b) {
      final level = b.level.index.compareTo(a.level.index);
      if (level != 0) return level;
      final kind = a.kind.index.compareTo(b.kind.index);
      return kind != 0 ? kind : a.name.compareTo(b.name);
    });
    yield progress(SecurityScanPhase.done, total, total, '');
  }

  /// Lee lo necesario de un archivo para el motor: el principio siempre; la
  /// huella, el contenido y el manifiesto solo si hace falta.
  Future<EngineInput> _inspect(ScanEntry entry) async {
    final ext = _extensionOf(entry.name);
    final head = entry.isDirectory
        ? const <int>[]
        : await platform.readHead(
            entry.id, ext == 'lnk' ? shortcutBytes : headBytes);
    final facts = FileFacts(
      id: entry.id,
      name: entry.name,
      location: entry.location,
      size: entry.size,
      head: head,
      durationMs: entry.knownDurationMs,
      durationChecked:
          entry.knownDurationMs != null && entry.knownDurationMs! > 0,
      isDirectory: entry.isDirectory,
      hidden: entry.hidden,
      system: entry.system,
      atRoot: entry.atRoot,
    );
    if (entry.isDirectory || head.isEmpty) return EngineInput(facts: facts);

    String? malware;
    if (needsSignature(entry.name, head, size: entry.size)) {
      final sha = await platform.sha256Of(entry.id);
      if (sha != null) malware = _knownMalware(sha);
    }
    if (malware != null) {
      return EngineInput(facts: facts, knownMalware: malware);
    }

    Uint8List? body;
    List<int>? manifest;
    if (needsDeepAnalysis(entry.name, head)) {
      final isProgram = head.length >= 2 && head[0] == 0x4D && head[1] == 0x5A;
      final kind = executableKindOf(head) ?? '';
      if (ext == 'apk' || kind.contains('APK')) {
        manifest = await platform.apkManifest(entry.id);
      } else {
        final wanted = isProgram ? programBytes : scriptBytes;
        final bytes = entry.size > 0 && entry.size <= head.length
            ? head
            : await platform.readHead(entry.id, wanted);
        body = Uint8List.fromList(bytes);
      }
    }
    return EngineInput(
      facts: facts,
      body: body,
      apkManifest: manifest,
    );
  }

  static String _folderOf(String id) {
    final decoded = id.startsWith('content://') ? Uri.decodeFull(id) : id;
    final cut = decoded.lastIndexOf(RegExp(r'[/\\]'));
    return cut <= 0 ? decoded : decoded.substring(0, cut);
  }

  static String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }
}
