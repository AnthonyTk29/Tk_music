import 'dart:convert';
import 'dart:typed_data';

import 'apk_analyzer.dart';
import 'file_inspector.dart';
import 'pe_analyzer.dart';
import 'script_analyzer.dart';
import 'security_finding.dart';

/// Desde cuántos puntos de sospecha un archivo es peligroso o "a revisar".
const dangerScore = 5;
const warningScore = 3;

/// Todo lo que se sabe de un archivo para que el motor decida.
class EngineInput {
  const EngineInput({
    required this.facts,
    this.body,
    this.knownMalware,
    this.apkManifest,
  });

  final FileFacts facts;

  /// El contenido (hasta varios MB) de programas y scripts, para mirarlos
  /// por dentro. null en audios y demás.
  final Uint8List? body;

  /// Nombre del virus si la huella (SHA-256) está en la lista de firmas.
  final String? knownMalware;

  /// El AndroidManifest.xml de un APK.
  final List<int>? apkManifest;
}

/// Si vale la pena mirar un archivo por dentro (programa, script, app).
bool needsDeepAnalysis(String name, List<int> head) {
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  // Un .js casi siempre es código de una página web: solo se analiza si
  // usa las herramientas de Windows (así son los virus en JavaScript).
  if (ext == 'js') return usesWindowsScriptHost(head);
  if (scriptExtensions.contains(ext)) return true;
  if (const {'exe', 'dll', 'scr', 'com', 'pif', 'cpl', 'sys', 'ocx', 'apk'}
      .contains(ext)) {
    return true;
  }
  // Por el contenido: programas de Windows, scripts y apps de Android (un
  // zip común no se abre: no hay nada que analizar adentro).
  final kind = executableKindOf(head);
  return kind != null &&
      (kind.contains('Windows (.exe)') ||
          kind.contains('script') ||
          kind.contains('HTA') ||
          kind.contains('APK'));
}

/// Si hace falta la huella completa: las listas de virus son de
/// programas, scripts, comprimidos y documentos (casi siempre chicos). A
/// audios, imágenes y videos no se les saca: tardaría mucho y no aparecen
/// en las listas. [size] en bytes.
bool needsSignature(String name, List<int> head, {int size = 0}) {
  if (size > maxSignatureBytes) return false;
  if (needsDeepAnalysis(name, head)) return true;
  bool starts(List<int> magic) =>
      head.length >= magic.length &&
      List.generate(magic.length, (i) => head[i] == magic[i])
          .every((same) => same);
  const risky = [
    [0x50, 0x4B, 0x03, 0x04], // ZIP (también Office nuevo, APK, JAR)
    [0x52, 0x61, 0x72, 0x21], // RAR
    [0x37, 0x7A, 0xBC, 0xAF], // 7z
    [0x1F, 0x8B], // gzip
    [0x4D, 0x53, 0x43, 0x46], // CAB
    [0x25, 0x50, 0x44, 0x46], // PDF
    [0xD0, 0xCF, 0x11, 0xE0], // Office viejo (macros)
    [0x7B, 0x5C, 0x72, 0x74], // RTF
    [0x4C, 0x00, 0x00, 0x00], // acceso directo
  ];
  if (risky.any(starts)) return true;
  if (audioContainerOf(head) != null) return false;
  const media = [
    [0xFF, 0xD8, 0xFF], // JPEG
    [0x89, 0x50, 0x4E, 0x47], // PNG
    [0x47, 0x49, 0x46, 0x38], // GIF
    [0x52, 0x49, 0x46, 0x46], // RIFF (AVI, WEBP)
    [0x00, 0x00, 0x01, 0xBA], // MPEG
  ];
  if (media.any(starts)) return false;
  // Contenido desconocido: solo si es chico.
  return size <= 32 * 1024 * 1024;
}

/// Más grandes que esto no se les saca la huella.
const maxSignatureBytes = 64 * 1024 * 1024;

/// El veredicto sobre un archivo: como mucho un hallazgo, con el tipo más
/// informativo y todos los motivos juntos.
List<SecurityFinding> evaluateFile(EngineInput input) {
  final f = input.facts;
  SecurityFinding finding(ThreatKind kind, ThreatLevel level, String detail) =>
      SecurityFinding(
        id: f.id,
        name: f.name,
        location: f.location,
        kind: kind,
        level: level,
        detail: detail,
        size: f.size,
      );

  final malware = input.knownMalware;
  if (malware != null) {
    return [
      finding(
          ThreatKind.knownMalware,
          ThreatLevel.danger,
          'Es un virus conocido: $malware. Su huella coincide con la lista '
          'de firmas.'),
    ];
  }

  final base = inspectFile(f);
  var indicators = <Indicator>[];
  ThreatKind? kind;
  PeInfo? pe;
  final body = input.body;
  if (body != null) {
    pe = parsePe(body);
    if (pe != null) {
      indicators = peIndicators(pe, body);
      kind = ThreatKind.suspiciousProgram;
    } else if (_looksLikeScript(f.extension, body)) {
      indicators = scriptIndicators(latin1.decode(body, allowInvalid: true));
      kind = ThreatKind.suspiciousScript;
    }
  }
  final manifest = input.apkManifest;
  if (manifest != null) {
    indicators = apkIndicators(manifest);
    kind = ThreatKind.suspiciousApp;
  }

  final score = indicators.fold<int>(0, (sum, i) => sum + i.weight);
  if (kind == null || score < warningScore) {
    // Un programa que por dentro no hace nada raro no es "sospechoso" solo
    // por estar en la carpeta: firmado por su fabricante no se muestra; si
    // no, queda un aviso suave.
    // Un programa o script que por dentro no hace nada raro no se muestra
    // (en una carpeta de trabajo hay miles). En la raíz de un pendrive, que
    // es donde dejan sus copias los virus de pendrive, queda un aviso suave
    // (salvo que esté firmado por su fabricante).
    final looseProgram = kind != null &&
        base.length == 1 &&
        base.single.kind == ThreatKind.dangerousFile &&
        base.single.level == ThreatLevel.warning;
    if (looseProgram) {
      if (!f.atRoot || (pe?.signed ?? false)) return const [];
      return [
        finding(
            ThreatKind.dangerousFile,
            ThreatLevel.info,
            '${pe != null ? 'Programa' : 'Script'} (.${f.extension}) en la '
            'raíz: por dentro no se le ve nada raro. Si no lo pusiste vos, '
            'no lo abras.'),
      ];
    }
    return base;
  }

  final level = score >= dangerScore ? ThreatLevel.danger : ThreatLevel.warning;
  final reasons = [
    for (final i in [...indicators]..sort((a, b) => b.weight - a.weight))
      i.reason,
  ];
  final detail =
      '${level == ThreatLevel.danger ? 'Hace cosas típicas de virus' : 'Tiene señales de virus'}: '
      '${reasons.join('; ')}.';
  final heuristic = finding(kind, level, detail);
  if (base.isEmpty) return [heuristic];

  // Un solo hallazgo por archivo: el más grave manda, con los dos motivos.
  final other = base.first;
  final primary = other.level.index > heuristic.level.index ? other : heuristic;
  final secondary = identical(primary, heuristic) ? other : heuristic;
  return [
    finding(primary.kind, primary.level,
        '${primary.detail} También: ${_lowerFirst(secondary.detail)}'),
  ];
}

/// Si un texto usa Windows Script Host (así corren los virus en .js/.vbs
/// fuera del navegador).
bool usesWindowsScriptHost(List<int> bytes) {
  final text = String.fromCharCodes(
          bytes.length > 65536 ? bytes.sublist(0, 65536) : bytes)
      .toLowerCase();
  return text.contains('activexobject') ||
      text.contains('wscript.') ||
      text.contains('wscript.shell') ||
      text.contains('scripting.filesystemobject') ||
      text.contains('getobject(');
}

bool _looksLikeScript(String ext, List<int> body) =>
    scriptExtensions.contains(ext) ||
    (executableKindOf(body)?.contains('script') ?? false) ||
    (executableKindOf(body)?.contains('HTA') ?? false);

String _lowerFirst(String text) =>
    text.isEmpty ? text : text[0].toLowerCase() + text.substring(1);
