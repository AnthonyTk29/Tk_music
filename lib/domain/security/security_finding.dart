import 'package:meta/meta.dart';

/// Qué tipo de problema se encontró en un archivo.
enum ThreatKind {
  /// Coincide con la huella de un virus conocido (lista de firmas).
  knownMalware,

  /// Un programa de Windows que hace cosas típicas de virus (inyectarse en
  /// otros procesos, registrar teclas, esconderse empaquetado…).
  suspiciousProgram,

  /// Un script (VBS, JS, PowerShell, .bat) ofuscado o que se copia a los
  /// pendrives, baja cosas de internet, desactiva la protección…
  suspiciousScript,

  /// Una app de Android (APK) que pide permisos típicos de apps maliciosas.
  suspiciousApp,

  /// Audio vacío, que no se puede leer o que está incompleto.
  damaged,

  /// Un programa (o script) con nombre o extensión de canción.
  disguisedExecutable,

  /// Un programa o script suelto en una carpeta de música/pendrive, o con
  /// doble extensión ("tema.mp3.exe").
  dangerousFile,

  /// Acceso directo que ejecuta un programa: el "virus de acceso directo"
  /// de los pendrives.
  shortcutVirus,

  /// autorun.inf: puede ejecutar algo al conectar el pendrive.
  autorun,

  /// Carpeta escondida (oculta y de sistema), como las que deja el virus de
  /// acceso directo.
  hiddenFolder,

  /// El audio es de otro formato que el de su extensión (no es peligroso).
  wrongFormat,
}

/// Qué tan grave es.
enum ThreatLevel { info, warning, danger }

/// Algo que encontró la revisión de seguridad.
@immutable
class SecurityFinding {
  const SecurityFinding({
    required this.id,
    required this.name,
    required this.location,
    required this.kind,
    required this.level,
    required this.detail,
    this.size = 0,
  });

  /// Ruta (desktop, biblioteca de Android) o uri content:// (carpeta
  /// habilitada en Android). Es lo que se usa para actuar sobre el archivo.
  final String id;
  final String name;

  /// Carpeta donde está, para mostrar.
  final String location;
  final ThreatKind kind;
  final ThreatLevel level;

  /// Qué se encontró, en palabras.
  final String detail;
  final int size;

  bool get isFolder => kind == ThreatKind.hiddenFolder;

  @override
  bool operator ==(Object other) =>
      other is SecurityFinding && other.id == id && other.kind == kind;

  @override
  int get hashCode => Object.hash(id, kind);
}

/// Qué se recomienda hacer con cada tipo de problema.
String recommendationFor(ThreatKind kind) => switch (kind) {
      ThreatKind.knownMalware =>
        'Es un virus conocido: mandalo a cuarentena o borralo ya.',
      ThreatKind.suspiciousProgram =>
        'Si no sabés de dónde salió, no lo abras: mandalo a cuarentena.',
      ThreatKind.suspiciousScript =>
        'No lo abras: mandalo a cuarentena o borralo.',
      ThreatKind.suspiciousApp =>
        'No la instales: borrala. Las apps se bajan de Play Store.',
      ThreatKind.damaged =>
        'No se puede escuchar bien. Si tenés otra copia, borrá esta.',
      ThreatKind.disguisedExecutable =>
        'No lo abras. Mandalo a cuarentena o borralo.',
      ThreatKind.dangerousFile =>
        'Si no lo pusiste vos, no lo abras y borralo.',
      ThreatKind.shortcutVirus =>
        'No lo abras: borrá el acceso directo y mostrá las carpetas '
            'escondidas para recuperar tus archivos.',
      ThreatKind.autorun => 'Borralo: un pendrive de música no lo necesita.',
      ThreatKind.hiddenFolder =>
        'Tus archivos siguen ahí: tocá "Mostrar carpetas" para recuperarlos.',
      ThreatKind.wrongFormat =>
        'No es peligroso: solo tiene la extensión cambiada. Se escucha igual.',
    };

/// Nombre corto de cada tipo, para los títulos de grupo.
String titleFor(ThreatKind kind) => switch (kind) {
      ThreatKind.knownMalware => 'Virus conocidos',
      ThreatKind.suspiciousProgram => 'Programas con comportamiento de virus',
      ThreatKind.suspiciousScript => 'Scripts peligrosos',
      ThreatKind.suspiciousApp => 'Apps de Android peligrosas',
      ThreatKind.damaged => 'Archivos dañados',
      ThreatKind.disguisedExecutable => 'Programas disfrazados de canción',
      ThreatKind.dangerousFile => 'Programas o scripts sueltos',
      ThreatKind.shortcutVirus => 'Virus de acceso directo',
      ThreatKind.autorun => 'Arranque automático (autorun.inf)',
      ThreatKind.hiddenFolder => 'Carpetas escondidas',
      ThreatKind.wrongFormat => 'Formato cambiado',
    };
