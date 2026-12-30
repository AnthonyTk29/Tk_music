/// Qué se revisa.
sealed class ScanTarget {
  const ScanTarget(this.label);

  /// Para mostrar ("Biblioteca", "Pendrive E:"…).
  final String label;
}

/// Las canciones de la biblioteca (rutas y la duración que ya se sabe).
class LibraryTarget extends ScanTarget {
  const LibraryTarget(this.songs) : super('Biblioteca');

  final List<({String path, int? durationMs})> songs;
}

/// Una carpeta, un disco o un pendrive: ruta en desktop, uri content://
/// (carpeta habilitada) en Android. Se revisa todo lo que tiene, no solo
/// el audio.
class FolderTarget extends ScanTarget {
  const FolderTarget(this.id, super.label);

  final String id;
}

/// Un archivo (o una carpeta de la raíz) encontrado al recorrer un
/// [ScanTarget].
class ScanEntry {
  const ScanEntry({
    required this.id,
    required this.name,
    required this.location,
    required this.size,
    this.isDirectory = false,
    this.hidden = false,
    this.system = false,
    this.atRoot = false,
    this.knownDurationMs,
  });

  final String id;
  final String name;
  final String location;
  final int size;
  final bool isDirectory;
  final bool hidden;
  final bool system;
  final bool atRoot;

  /// Duración que ya se conoce (la de la biblioteca), para no medirla.
  final int? knownDurationMs;
}

/// Duración y bitrate que leyó el decodificador del sistema.
typedef AudioProbe = ({int? durationMs, int? bitrate});

/// Lo que la revisión de seguridad necesita de cada sistema operativo: leer
/// archivos, medir audios y las acciones sobre lo encontrado. La detección
/// la hace el motor propio de la app (dominio), no un antivirus externo.
abstract class SecurityPlatform {
  /// Un archivo de la biblioteca como [ScanEntry] (con su tamaño).
  Future<ScanEntry> describe(String path, {int? knownDurationMs});

  /// Lo que hay en [target]: todos los archivos (en subcarpetas también) y
  /// las carpetas de la raíz (para ver si están escondidas).
  Stream<ScanEntry> list(FolderTarget target);

  /// Los primeros [count] bytes (vacío si no se puede leer).
  Future<List<int>> readHead(String id, int count);

  /// Formatos que [probe] sabe medir: si uno de estos no da duración, está
  /// dañado. Los demás no se miden (no se puede saber si no la dan porque
  /// están rotos o porque el sistema no los entiende).
  Set<String> get probeableExtensions;

  /// Duración y bitrate de cada audio (null si no se pudo leer).
  Future<List<AudioProbe?>> probe(List<String> ids);

  /// La huella SHA-256 (hex en minúsculas) del archivo entero, para
  /// buscarlo en la lista de virus conocidos. null si no se puede leer.
  Future<String?> sha256Of(String id);

  /// El AndroidManifest.xml de una app (APK), para ver qué permisos pide.
  /// null si no es un APK válido.
  Future<List<int>?> apkManifest(String id);

  /// Mandar a cuarentena y mostrar carpetas escondidas (solo desktop).
  bool get supportsQuarantine;
  bool get supportsUnhide;

  /// Borra [ids] (en desktop a la Papelera). Devuelve los que se borraron.
  Future<Set<String>> delete(List<String> ids);

  /// Vuelve a mostrar una carpeta escondida y lo que tiene adentro.
  Future<bool> unhide(String folderId);
}
