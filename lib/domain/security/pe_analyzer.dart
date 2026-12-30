import 'dart:math' as math;
import 'dart:typed_data';

/// Una sección de un programa de Windows (.text, .data, UPX0…).
class PeSection {
  const PeSection({
    required this.name,
    required this.virtualAddress,
    required this.virtualSize,
    required this.rawOffset,
    required this.rawSize,
    required this.characteristics,
    required this.entropy,
  });

  final String name;
  final int virtualAddress;
  final int virtualSize;
  final int rawOffset;
  final int rawSize;
  final int characteristics;

  /// Entropía de Shannon de su contenido (0 a 8 bits por byte): cerca de 8
  /// es contenido cifrado o comprimido.
  final double entropy;

  bool get executable => characteristics & 0x20000000 != 0;
  bool get writable => characteristics & 0x80000000 != 0;
}

/// Lo que se leyó de un programa de Windows (formato PE: .exe, .dll, .scr).
class PeInfo {
  const PeInfo({
    required this.is64,
    required this.isDll,
    required this.timestamp,
    required this.entryPoint,
    required this.sections,
    required this.imports,
    required this.signed,
  });

  final bool is64;
  final bool isDll;

  /// Segundos desde 1970 (fecha de compilación que dice el archivo).
  final int timestamp;
  final int entryPoint;
  final List<PeSection> sections;

  /// Funciones del sistema que usa, en minúsculas ("kernel32.dll!virtualallocex").
  final Set<String> imports;

  /// Si trae firma digital adentro (Authenticode). Los de Windows suelen
  /// estar firmados por catálogo aparte, así que no tenerla no dice mucho
  /// sola.
  final bool signed;

  Set<String> get functionNames =>
      {for (final i in imports) i.substring(i.indexOf('!') + 1)};

  PeSection? sectionAt(int rva) {
    for (final s in sections) {
      final size = math.max(s.virtualSize, s.rawSize);
      if (rva >= s.virtualAddress && rva < s.virtualAddress + size) return s;
    }
    return null;
  }
}

/// Lee un programa de Windows. null si [bytes] no es un PE válido (o está
/// tan roto que no se puede leer). Nunca tira: un archivo malformado a
/// propósito no rompe la revisión.
PeInfo? parsePe(Uint8List bytes) {
  try {
    return _parse(ByteData.sublistView(bytes), bytes);
  } catch (_) {
    return null;
  }
}

PeInfo? _parse(ByteData data, Uint8List bytes) {
  if (bytes.length < 0x40 || bytes[0] != 0x4D || bytes[1] != 0x5A) return null;
  final peOffset = data.getUint32(0x3C, Endian.little);
  if (peOffset + 24 > bytes.length ||
      data.getUint32(peOffset, Endian.little) != 0x00004550) {
    return null;
  }
  final coff = peOffset + 4;
  final sectionCount = data.getUint16(coff + 2, Endian.little);
  final timestamp = data.getUint32(coff + 4, Endian.little);
  final optionalSize = data.getUint16(coff + 16, Endian.little);
  final characteristics = data.getUint16(coff + 18, Endian.little);
  final optional = coff + 20;
  final magic = data.getUint16(optional, Endian.little);
  final is64 = magic == 0x20B;
  if (magic != 0x10B && !is64) return null;
  final entryPoint = data.getUint32(optional + 16, Endian.little);
  final dirCountOffset = optional + (is64 ? 108 : 92);
  final dirCount = data.getUint32(dirCountOffset, Endian.little);
  final dirs = dirCountOffset + 4;
  (int, int) dir(int index) => index < dirCount
      ? (
          data.getUint32(dirs + index * 8, Endian.little),
          data.getUint32(dirs + index * 8 + 4, Endian.little),
        )
      : (0, 0);

  final sections = <PeSection>[];
  final table = optional + optionalSize;
  for (var i = 0; i < math.min(sectionCount, 96); i++) {
    final at = table + i * 40;
    if (at + 40 > bytes.length) break;
    final nameBytes = bytes.sublist(at, at + 8).takeWhile((b) => b != 0);
    final rawOffset = data.getUint32(at + 20, Endian.little);
    final rawSize = data.getUint32(at + 16, Endian.little);
    final start = math.min(rawOffset, bytes.length);
    final end = math.min(rawOffset + rawSize, bytes.length);
    sections.add(PeSection(
      name: String.fromCharCodes(nameBytes),
      virtualSize: data.getUint32(at + 8, Endian.little),
      virtualAddress: data.getUint32(at + 12, Endian.little),
      rawSize: rawSize,
      rawOffset: rawOffset,
      characteristics: data.getUint32(at + 36, Endian.little),
      entropy: end > start ? shannonEntropy(bytes, start, end) : 0,
    ));
  }

  int? fileOffset(int rva) {
    for (final s in sections) {
      final size = math.max(s.virtualSize, s.rawSize);
      if (rva >= s.virtualAddress && rva < s.virtualAddress + size) {
        final offset = rva - s.virtualAddress + s.rawOffset;
        return offset < bytes.length ? offset : null;
      }
    }
    return null;
  }

  String? cString(int offset) {
    if (offset < 0 || offset >= bytes.length) return null;
    var end = offset;
    while (end < bytes.length && end - offset < 256 && bytes[end] != 0) {
      end++;
    }
    return String.fromCharCodes(bytes, offset, end);
  }

  final imports = <String>{};
  final (importRva, _) = dir(1);
  var descriptor = importRva == 0 ? null : fileOffset(importRva);
  for (var d = 0; descriptor != null && d < 256; d++, descriptor += 20) {
    if (descriptor + 20 > bytes.length) break;
    final lookup = data.getUint32(descriptor, Endian.little);
    final nameRva = data.getUint32(descriptor + 12, Endian.little);
    final firstThunk = data.getUint32(descriptor + 16, Endian.little);
    if (nameRva == 0 && lookup == 0 && firstThunk == 0) break;
    final dllOffset = fileOffset(nameRva);
    final dll = (dllOffset == null ? null : cString(dllOffset))?.toLowerCase();
    if (dll == null) continue;
    var thunk = fileOffset(lookup != 0 ? lookup : firstThunk);
    final step = is64 ? 8 : 4;
    for (var n = 0; thunk != null && n < 2048; n++, thunk += step) {
      if (thunk + step > bytes.length) break;
      final value = is64
          ? data.getUint64(thunk, Endian.little)
          : data.getUint32(thunk, Endian.little);
      if (value == 0) break;
      final byOrdinal =
          is64 ? value & 0x8000000000000000 != 0 : value & 0x80000000 != 0;
      if (byOrdinal) continue;
      final hintName = fileOffset(value & 0x7FFFFFFF);
      final name = hintName == null ? null : cString(hintName + 2);
      if (name != null && name.isNotEmpty) {
        imports.add('$dll!${name.toLowerCase()}');
      }
    }
  }

  final (securityOffset, securitySize) = dir(4);
  return PeInfo(
    is64: is64,
    isDll: characteristics & 0x2000 != 0,
    timestamp: timestamp,
    entryPoint: entryPoint,
    sections: sections,
    imports: imports,
    signed: securitySize > 0 && securityOffset > 0,
  );
}

/// Entropía de Shannon de bytes[start, end), en bits por byte.
double shannonEntropy(List<int> bytes, [int start = 0, int? end]) {
  final stop = end ?? bytes.length;
  final total = stop - start;
  if (total <= 0) return 0;
  final counts = List<int>.filled(256, 0);
  for (var i = start; i < stop; i++) {
    counts[bytes[i]]++;
  }
  var entropy = 0.0;
  for (final c in counts) {
    if (c == 0) continue;
    final p = c / total;
    entropy -= p * math.log(p) / math.ln2;
  }
  return entropy;
}

/// Un motivo de sospecha y cuánto pesa.
typedef Indicator = ({int weight, String reason});

/// Busca en un programa de Windows lo que suelen hacer los virus. Cada
/// indicador suma; el que lo usa decide con el total.
///
/// Calibrado contra ~2400 programas legítimos de Windows y de Archivos de
/// programa: se dejaron afuera señales que también tienen los programas
/// normales (fecha de compilación rara, detectar el depurador, leer el
/// teclado), y un programa firmado por su fabricante solo se marca si hace
/// algo grave (secuestrar archivos, desactivar la protección…).
List<Indicator> peIndicators(PeInfo pe, Uint8List bytes) {
  final found = <Indicator>[];
  final functions = pe.functionNames;
  bool usesAny(List<String> names) => names.any(functions.contains);

  // Empaquetadores: comprimen/cifran el programa para que no se vea qué
  // hace. Los usan también programas legítimos, pero es muy común en virus.
  const packers = {
    'upx0': 'UPX', 'upx1': 'UPX', 'upx2': 'UPX', '.aspack': 'ASPack', //
    '.adata': 'ASPack', '.petite': 'Petite', '.mpress1': 'MPRESS',
    '.mpress2': 'MPRESS', '.nsp0': 'NsPack', '.nsp1': 'NsPack',
    '.themida': 'Themida', '.vmp0': 'VMProtect', '.vmp1': 'VMProtect',
    '.enigma1': 'Enigma', '.perplex': 'Perplex', 'pec2': 'PECompact',
    '.yp': 'Y0da', 'mew': 'MEW', '.packed': 'desconocido',
  };
  final packer = pe.sections
      .map((s) => packers[s.name.toLowerCase()])
      .whereType<String>()
      .firstOrNull;
  if (packer != null) {
    // Cifrado y arranque raro son consecuencia del empaquetado: una sola
    // señal, no tres.
    found.add((
      weight: 2,
      reason: 'está empaquetado con $packer para esconder su contenido'
    ));
  } else {
    final encrypted = pe.sections
        .where((s) => s.rawSize > 8192 && s.entropy > 7.4 && s.executable);
    if (encrypted.isNotEmpty) {
      found.add((
        weight: 2,
        reason: 'su código está cifrado o comprimido (${encrypted.first.name})'
      ));
    }
    final entry = pe.sectionAt(pe.entryPoint);
    if (pe.entryPoint != 0 && pe.sections.isNotEmpty) {
      if (entry == null) {
        found
            .add((weight: 2, reason: 'arranca fuera de sus propias secciones'));
      } else if (entry.writable && entry.executable) {
        found.add((
          weight: 1,
          reason: 'arranca en una sección que se modifica a sí misma'
        ));
      }
    }
  }

  final loadsByHand = functions.contains('getprocaddress') &&
      usesAny(
          ['loadlibrarya', 'loadlibraryw', 'loadlibraryexa', 'loadlibraryexw']);
  if (!pe.isDll && loadsByHand && functions.length < 8) {
    found.add((
      weight: 2,
      reason: 'esconde qué funciones del sistema usa (las carga a mano)'
    ));
  }

  if (usesAny(['writeprocessmemory', 'ntwritevirtualmemory']) &&
      usesAny([
        'createremotethread',
        'ntcreatethreadex',
        'queueuserapc',
        'setthreadcontext',
        'ntunmapviewofsection',
        'zwunmapviewofsection',
      ])) {
    found.add((
      weight: 3,
      reason: 'puede meterse dentro de otros programas en ejecución'
    ));
  }
  // Un keylogger: engancha el teclado de todo el sistema y lee las teclas
  // una por una. Leer el teclado solo (GetKeyState) lo hace cualquier
  // programa con ventanas.
  if (usesAny(['setwindowshookexa', 'setwindowshookexw']) &&
      functions.contains('getasynckeystate')) {
    found.add((weight: 2, reason: 'puede registrar lo que escribís'));
  }
  if (usesAny(['urldownloadtofilea', 'urldownloadtofilew']) &&
      usesAny(['winexec', 'shellexecutea', 'shellexecutew'])) {
    found.add((weight: 2, reason: 'baja archivos de internet y los ejecuta'));
  }

  // Textos que casi solo aparecen en virus.
  final text = _asciiLower(bytes);
  const strong = {
    'vssadmin delete shadows': 'borra las copias de seguridad de Windows',
    'vssadmin.exe delete shadows': 'borra las copias de seguridad de Windows',
    'wmic shadowcopy delete': 'borra las copias de seguridad de Windows',
    'bcdedit /set {default} recoveryenabled no':
        'desactiva la recuperación de Windows',
    'your files have been encrypted':
        'tiene un mensaje de secuestro de archivos',
    'your files are encrypted': 'tiene un mensaje de secuestro de archivos',
    'decrypt your files': 'tiene un mensaje de secuestro de archivos',
    'set-mppreference -disablerealtimemonitoring':
        'desactiva la protección de Windows',
  };
  const weak = {
    'schtasks /create': 'crea tareas programadas',
    'keylogger': 'menciona un registrador de teclas',
  };
  final strongReasons = {
    for (final e in strong.entries)
      if (text.contains(e.key)) e.value,
  };
  final weakReasons = {
    for (final e in weak.entries)
      if (text.contains(e.key)) e.value,
  };
  for (final reason in strongReasons) {
    found.add((weight: 3, reason: reason));
  }
  for (final reason in weakReasons) {
    found.add((weight: 1, reason: reason));
  }

  // Firmado por su fabricante y sin nada grave: no se marca.
  if (pe.signed && strongReasons.isEmpty) return const [];
  return found;
}

String _asciiLower(Uint8List bytes) {
  // Texto ASCII (y UTF-16 sacando los ceros), en minúsculas.
  final buffer = StringBuffer();
  final limit = math.min(bytes.length, 8 * 1024 * 1024);
  for (var i = 0; i < limit; i++) {
    final b = bytes[i];
    if (b == 0) continue;
    buffer.writeCharCode(b >= 65 && b <= 90 ? b + 32 : (b < 128 ? b : 32));
  }
  return buffer.toString();
}
