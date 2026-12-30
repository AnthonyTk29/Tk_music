import 'security_finding.dart';

/// Lo que se sabe de un archivo para revisarlo. Lo arma la plataforma
/// (leyendo el disco); acá solo se decide qué significa.
class FileFacts {
  const FileFacts({
    required this.id,
    required this.name,
    required this.location,
    required this.size,
    this.head = const [],
    this.durationMs,
    this.durationChecked = false,
    this.bitrate,
    this.isDirectory = false,
    this.hidden = false,
    this.system = false,
    this.atRoot = false,
  });

  /// Ruta o uri para actuar sobre el archivo.
  final String id;
  final String name;
  final String location;
  final int size;

  /// Los primeros bytes (hasta unos KB; un acceso directo, entero).
  final List<int> head;

  /// Duración que pudo leer el decodificador del sistema.
  final int? durationMs;

  /// Si se intentó leer la duración (si no, [durationMs] null no dice nada).
  final bool durationChecked;

  /// Bits por segundo, si se sabe.
  final int? bitrate;

  final bool isDirectory;

  /// Atributos de Windows (oculto / de sistema).
  final bool hidden;
  final bool system;

  /// Si está en la raíz de lo que se revisa (p. ej. la raíz del pendrive).
  final bool atRoot;

  FileFacts copyWith({int? size, int? durationMs, int? bitrate}) => FileFacts(
        id: id,
        name: name,
        location: location,
        size: size ?? this.size,
        head: head,
        durationMs: durationMs ?? this.durationMs,
        durationChecked: durationChecked || durationMs != null,
        bitrate: bitrate ?? this.bitrate,
        isDirectory: isDirectory,
        hidden: hidden,
        system: system,
        atRoot: atRoot,
      );

  /// Marca que ya se intentó medir la duración (aunque no se haya podido).
  FileFacts checked() => FileFacts(
        id: id,
        name: name,
        location: location,
        size: size,
        head: head,
        durationMs: durationMs,
        durationChecked: true,
        bitrate: bitrate,
        isDirectory: isDirectory,
        hidden: hidden,
        system: system,
        atRoot: atRoot,
      );

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }
}

/// Extensiones de audio que maneja la app.
const securityAudioExtensions = {
  'mp3', 'wav', 'm4a', 'mp4', 'aac', 'flac', 'ogg', 'oga', 'opus', 'wma', //
  'amr', 'webm', 'weba', 'aif', 'aiff', 'ape', '3gp', 'm4b',
};

/// Extensiones "inofensivas" que se usan para disfrazar un programa
/// ("tema.mp3.exe", "foto.jpg.scr").
const _harmlessLooking = {
  ...securityAudioExtensions,
  'jpg', 'jpeg', 'png', 'gif', 'pdf', 'doc', 'docx', 'txt', 'mkv', 'avi', //
  'mov',
};

/// Casi nunca legítimos en un pendrive o una carpeta de música.
const _alwaysSuspicious = {'scr', 'pif'};

/// Programas y scripts que pueden ser legítimos (instaladores…).
/// El motor los mira por dentro y decide; por su tipo solo se avisa.
const _programs = {
  'exe', 'com', 'bat', 'cmd', 'ps1', 'apk', 'reg', 'vbs', 'vbe', 'jse', //
  'wsf', 'wsh', 'hta',
};

/// Librerías de Java e instaladores: normales en carpetas de trabajo y
/// descargas; solo llaman la atención en la raíz de un pendrive.
const _packages = {'jar', 'msi'};

/// Extensiones de audio e imagen: un archivo comprimido con este nombre sí
/// es un disfraz (un .docx o un .xlsx son zip por dentro, y está bien).
const _mediaExtensions = {
  ...securityAudioExtensions,
  'jpg',
  'jpeg',
  'png',
  'gif',
};

/// Revisa un archivo (o carpeta) y devuelve lo que tenga de raro.
List<SecurityFinding> inspectFile(FileFacts f) {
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

  if (f.isDirectory) {
    if (f.hidden && f.system) {
      return [
        finding(
            ThreatKind.hiddenFolder,
            ThreatLevel.warning,
            'Carpeta escondida como archivo del sistema: así esconde tus '
            'carpetas el virus de acceso directo.'),
      ];
    }
    return const [];
  }

  final ext = f.extension;
  final lower = f.name.toLowerCase();

  if (lower == 'autorun.inf') {
    return [
      finding(
          ThreatKind.autorun,
          f.atRoot ? ThreatLevel.danger : ThreatLevel.warning,
          'Le dice a Windows qué ejecutar al conectar el pendrive; los '
          'virus de pendrive lo usan para arrancar solos.'),
    ];
  }

  // Letra invisible (U+202E) que da vuelta el texto: un
  // "cancion[U+202E]3pm.exe" se ve como "cancionexe.mp3".
  if (f.name.contains('\u{202E}')) {
    return [
      finding(
          ThreatKind.dangerousFile,
          ThreatLevel.danger,
          'El nombre usa un carácter invisible para esconder su extensión '
          'real: es un truco típico de virus.'),
    ];
  }

  if (ext == 'lnk') {
    final command = shortcutCommand(f.head);
    if (command != null) {
      return [
        finding(
            ThreatKind.shortcutVirus,
            ThreatLevel.danger,
            'Es un acceso directo que ejecuta $command en vez de abrir una '
            'carpeta o un archivo.'),
      ];
    }
    return const [];
  }

  final executable = executableKindOf(f.head);
  final parts = lower.split('.');
  final doubleExtension = parts.length >= 3 &&
      _harmlessLooking.contains(parts[parts.length - 2]) &&
      (_alwaysSuspicious.contains(ext) || _programs.contains(ext));

  if (doubleExtension) {
    return [
      finding(
          ThreatKind.dangerousFile,
          ThreatLevel.danger,
          'Tiene doble extensión (.${parts[parts.length - 2]}.$ext): parece '
          'un ${parts[parts.length - 2].toUpperCase()} pero es un programa.'),
    ];
  }

  if (securityAudioExtensions.contains(ext) || _harmlessLooking.contains(ext)) {
    final isArchive = executable == 'un archivo comprimido (.zip)';
    if (executable != null && (!isArchive || _mediaExtensions.contains(ext))) {
      return [
        finding(ThreatKind.disguisedExecutable, ThreatLevel.danger,
            'Se llama .$ext pero por dentro es $executable. No lo abras.'),
      ];
    }
    if (securityAudioExtensions.contains(ext)) return _inspectAudio(f, finding);
    return const [];
  }

  if (_alwaysSuspicious.contains(ext)) {
    return [
      finding(ThreatKind.dangerousFile, ThreatLevel.danger,
          'Archivo .$ext: un tipo de programa que casi siempre es un virus.'),
    ];
  }
  if (_packages.contains(ext)) {
    if (!f.atRoot) return const [];
    return [
      finding(
          ThreatKind.dangerousFile,
          ThreatLevel.info,
          'Programa o instalador (.$ext) en la raíz del pendrive. Si no lo '
          'pusiste vos, no lo abras.'),
    ];
  }
  if (_programs.contains(ext)) {
    return [
      finding(
          ThreatKind.dangerousFile,
          ThreatLevel.warning,
          f.atRoot
              ? 'Programa o script (.$ext) en la raíz: así se esparcen los '
                  'virus de pendrive. Revisalo si no lo pusiste vos.'
              : 'Programa o script (.$ext). Revisalo si no lo pusiste vos.'),
    ];
  }
  return const [];
}

List<SecurityFinding> _inspectAudio(
  FileFacts f,
  SecurityFinding Function(ThreatKind, ThreatLevel, String) finding,
) {
  if (f.size == 0) {
    return [
      finding(ThreatKind.damaged, ThreatLevel.warning,
          'Está vacío (0 bytes): no tiene sonido.'),
    ];
  }
  final container = audioContainerOf(f.head);
  if (f.head.isNotEmpty && f.head.every((b) => b == 0)) {
    return [
      finding(
          ThreatKind.damaged,
          ThreatLevel.warning,
          'Está en blanco por dentro (solo ceros): se cortó al copiarlo o '
          'al descargarlo.'),
    ];
  }
  if (f.durationChecked && (f.durationMs == null || f.durationMs! <= 0)) {
    return [
      finding(
          ThreatKind.damaged,
          ThreatLevel.warning,
          container == null
              ? 'No es un audio que se pueda leer: el contenido no '
                  'corresponde a ningún formato de audio.'
              : 'No se puede reproducir: el archivo está dañado.'),
    ];
  }
  if (container == null && !f.durationChecked && f.head.isNotEmpty) {
    return [
      finding(ThreatKind.damaged, ThreatLevel.warning,
          'El contenido no parece audio: puede estar dañado.'),
    ];
  }
  final bitrate = f.bitrate;
  final duration = f.durationMs;
  if (bitrate != null && bitrate > 0 && duration != null && duration > 0) {
    final expected = bitrate / 8 * duration / 1000;
    if (expected > 200 * 1024 && f.size < expected * 0.6) {
      return [
        finding(
            ThreatKind.damaged,
            ThreatLevel.warning,
            'Está incompleto: tiene ${(f.size * 100 / expected).round()} % '
            'de lo que debería (descarga o copia cortada).'),
      ];
    }
  }
  if (container != null && !_extensionFits(f.extension, container)) {
    return [
      finding(
          ThreatKind.wrongFormat,
          ThreatLevel.info,
          'Es $container por dentro con extensión .${f.extension}. No es '
          'peligroso.'),
    ];
  }
  return const [];
}

bool _extensionFits(String ext, String container) => switch (container) {
      'MP3' => {'mp3', 'aac'}.contains(ext),
      'MP4' => {'m4a', 'mp4', 'aac', '3gp', 'm4b'}.contains(ext),
      'WAV' => ext == 'wav',
      'OGG' => {'ogg', 'oga', 'opus'}.contains(ext),
      'FLAC' => ext == 'flac',
      'WMA' => ext == 'wma',
      'AMR' => ext == 'amr',
      'WEBM' => {'webm', 'weba'}.contains(ext),
      'AIFF' => {'aif', 'aiff'}.contains(ext),
      'APE' => ext == 'ape',
      _ => true,
    };

bool _at(List<int> head, int offset, String text) {
  if (head.length < offset + text.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (head[offset + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}

bool _bytesAt(List<int> head, int offset, List<int> bytes) {
  if (head.length < offset + bytes.length) return false;
  for (var i = 0; i < bytes.length; i++) {
    if (head[offset + i] != bytes[i]) return false;
  }
  return true;
}

/// El formato de audio por los primeros bytes ("MP3", "MP4", "WAV",
/// "OGG", "FLAC", "WMA", "AMR", "WEBM", "AIFF", "APE") o null. Los MP3
/// pueden tener basura antes del primer cuadro: se busca en todo [head].
String? audioContainerOf(List<int> head) {
  if (_at(head, 0, 'ID3')) return 'MP3';
  if (_at(head, 0, 'RIFF') && _at(head, 8, 'WAVE')) return 'WAV';
  if (_at(head, 4, 'ftyp')) return 'MP4';
  if (_at(head, 0, 'OggS')) return 'OGG';
  if (_at(head, 0, 'fLaC')) return 'FLAC';
  if (_at(head, 0, '#!AMR')) return 'AMR';
  if (_at(head, 0, 'FORM') && (_at(head, 8, 'AIFF') || _at(head, 8, 'AIFC'))) {
    return 'AIFF';
  }
  if (_at(head, 0, 'MAC ')) return 'APE';
  if (_bytesAt(
      head, 0, const [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11])) {
    return 'WMA';
  }
  if (_bytesAt(head, 0, const [0x1A, 0x45, 0xDF, 0xA3])) return 'WEBM';
  // Cuadro MPEG (MP3/AAC ADTS): 11 bits de sincronía y una versión y capa
  // válidas; se buscan dos seguidos para no confundirlo con ruido.
  for (var i = 0; i + 2 < head.length; i++) {
    if (head[i] != 0xFF || (head[i + 1] & 0xE0) != 0xE0) continue;
    final b1 = head[i + 1];
    // AAC "ADTS": FFF1 / FFF9.
    if ((b1 & 0xF6) == 0xF0) return 'MP3';
    final version = (b1 >> 3) & 0x03; // 1 = reservado
    final layer = (b1 >> 1) & 0x03; // 0 = reservado
    final bitrateIndex = head[i + 2] >> 4; // 0 = libre, 15 = inválido
    final rateIndex = (head[i + 2] >> 2) & 0x03; // 3 = reservado
    if (version != 1 &&
        layer != 0 &&
        bitrateIndex != 0 &&
        bitrateIndex != 0x0F &&
        rateIndex != 3) {
      return 'MP3';
    }
  }
  return null;
}

/// Si los primeros bytes son de un programa o script, qué es (para
/// mostrar: "un programa de Windows (.exe)"). null si no lo es.
String? executableKindOf(List<int> head) {
  if (_at(head, 0, 'MZ')) return 'un programa de Windows (.exe)';
  if (_bytesAt(head, 0, const [0x7F]) && _at(head, 1, 'ELF')) {
    return 'un programa de Linux/Android';
  }
  if (_at(head, 0, 'dex\n')) return 'código de una app de Android';
  if (head.length >= 4) {
    final magic = (head[0] << 24) | (head[1] << 16) | (head[2] << 8) | head[3];
    if (magic == 0xCAFEBABE ||
        magic == 0xFEEDFACE ||
        magic == 0xFEEDFACF ||
        magic == 0xCFFAEDFE ||
        magic == 0xCEFAEDFE) {
      return 'un programa de Mac/Java';
    }
  }
  if (_at(head, 0, 'PK\x03\x04')) {
    final text = String.fromCharCodes(head.where((b) => b >= 32 && b < 127));
    if (text.contains('AndroidManifest.xml') || text.contains('classes.dex')) {
      return 'una app de Android (APK)';
    }
    if (text.contains('META-INF/MANIFEST.MF')) {
      return 'un programa Java (.jar)';
    }
    return 'un archivo comprimido (.zip)';
  }
  if (_bytesAt(
      head, 0, const [0x4C, 0x00, 0x00, 0x00, 0x01, 0x14, 0x02, 0x00])) {
    return 'un acceso directo de Windows';
  }
  return _scriptKindOf(head);
}

/// Scripts de texto (VBScript, lotes .bat, PowerShell, HTA).
String? _scriptKindOf(List<int> head) {
  var sample = head.length > 512 ? head.sublist(0, 512) : head;
  // Marca UTF-8 al principio.
  if (sample.length >= 3 &&
      sample[0] == 0xEF &&
      sample[1] == 0xBB &&
      sample[2] == 0xBF) {
    sample = sample.sublist(3);
  }
  if (sample.length < 8) return null;
  final printable = sample
      .where((b) => (b >= 32 && b < 127) || b == 9 || b == 10 || b == 13)
      .length;
  if (printable < sample.length * 0.95) return null;
  final text = String.fromCharCodes(sample).trimLeft().toLowerCase();
  if (text.startsWith('#!amr')) return null;
  if (text.startsWith('#!')) return 'un script';
  if (text.contains('<hta:application') || text.contains('<script')) {
    return 'una página con código (HTA/script)';
  }
  const windowsScript = [
    '@echo',
    'wscript.shell',
    'createobject(',
    'shell.application',
    'powershell',
    'cmd /c',
    'cmd.exe',
    'on error resume next',
  ];
  if (windowsScript.any(text.contains)) return 'un script de Windows';
  return null;
}

/// Qué ejecuta un acceso directo (.lnk) si llama a un programa de los que
/// usan los virus (cmd, wscript, powershell…). null si apunta a algo
/// normal. [bytes]: el .lnk entero (son chicos).
String? shortcutCommand(List<int> bytes) {
  // Las rutas vienen en ASCII o en UTF-16: sacando los ceros quedan igual.
  final text = String.fromCharCodes(
      bytes.where((b) => b != 0).map((b) => b < 128 ? b : 32)).toLowerCase();
  const programs = {
    'cmd.exe': 'la consola de comandos (cmd)',
    'wscript': 'un script (wscript)',
    'cscript': 'un script (cscript)',
    'powershell': 'PowerShell',
    'rundll32': 'rundll32',
    'mshta': 'una página con código (mshta)',
    'regsvr32': 'regsvr32',
    '.vbs': 'un script VBS',
    '.vbe': 'un script VBS',
    '.jse': 'un script JS',
    '.wsf': 'un script de Windows',
  };
  for (final entry in programs.entries) {
    if (text.contains(entry.key)) return entry.value;
  }
  return null;
}
