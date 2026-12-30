/// Qué módulo tiene el enlace ahora. Los dos no pueden usar Bluetooth a la
/// vez: el puente nativo es uno solo. Wi-Fi usa puertos distintos, pero se
/// avisa igual para que el usuario elija.
enum LinkModule { sync, broadcast }

/// Sincronizar marca acá si tiene una sesión abierta.
class LinkActivity {
  static bool syncActive = false;
  static Future<void> Function()? stopSync;

  static Future<void> closeSync() async {
    await stopSync?.call();
    syncActive = false;
    stopSync = null;
  }
}

class LinkConflict {
  const LinkConflict({required this.active, required this.requested});

  final LinkModule active;
  final LinkModule requested;

  String get message {
    final activeName =
        active == LinkModule.sync ? 'Sincronizar' : 'Transmitir sonido';
    final requestedName =
        requested == LinkModule.sync ? 'Sincronizar' : 'Transmitir sonido';
    return '$activeName tiene una sesión abierta. $requestedName usa otro '
        'enlace y no puede compartir el Bluetooth con esa sesión. Puedes '
        'cerrar $activeName y continuar, o volver sin cambiar nada.';
  }
}
