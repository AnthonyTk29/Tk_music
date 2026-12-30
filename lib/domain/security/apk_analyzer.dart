import 'pe_analyzer.dart' show Indicator;

/// Busca en el AndroidManifest.xml de una app (el binario, tal como viene
/// dentro del APK) los permisos que suelen pedir las apps maliciosas:
/// leer y mandar SMS (fraude, robo de códigos), controlar el teléfono con
/// accesibilidad (troyanos bancarios), administrador del dispositivo…
List<Indicator> apkIndicators(List<int> manifest) {
  final strings = manifestStrings(manifest);
  // En la tabla de textos cada uno lleva su largo adelante, que a veces
  // cae en un carácter legible: se busca adentro, no igual.
  bool has(String permission) {
    final needle = 'android.permission.$permission';
    return strings.any((s) => s.endsWith(needle));
  }

  final found = <Indicator>[];

  if (has('SEND_SMS') || has('RECEIVE_SMS') || has('READ_SMS')) {
    found.add((weight: 3, reason: 'lee o manda SMS (robo de códigos, cobros)'));
  }
  if (has('BIND_ACCESSIBILITY_SERVICE')) {
    found.add(
        (weight: 3, reason: 'pide controlar el teléfono con "Accesibilidad"'));
  }
  if (has('BIND_DEVICE_ADMIN')) {
    found.add((
      weight: 3,
      reason: 'quiere ser administrador del teléfono (difícil de borrar)'
    ));
  }
  if (has('BIND_NOTIFICATION_LISTENER_SERVICE')) {
    found.add((weight: 2, reason: 'lee todas tus notificaciones'));
  }
  if (has('SYSTEM_ALERT_WINDOW')) {
    found.add((
      weight: 1,
      reason: 'puede dibujar encima de otras apps (pantallas falsas)'
    ));
  }
  if (has('REQUEST_INSTALL_PACKAGES')) {
    found.add((weight: 1, reason: 'puede instalar otras apps'));
  }
  if (has('READ_CALL_LOG') || has('PROCESS_OUTGOING_CALLS')) {
    found.add((weight: 1, reason: 'lee tus llamadas'));
  }
  if (has('READ_CONTACTS') && has('INTERNET') && found.isNotEmpty) {
    found.add((weight: 1, reason: 'lee tus contactos y usa internet'));
  }
  if (has('RECEIVE_BOOT_COMPLETED') && found.isNotEmpty) {
    found.add((weight: 1, reason: 'arranca sola al prender el teléfono'));
  }
  return found;
}

/// Los textos que tiene un AndroidManifest.xml binario (AXML): vienen en
/// UTF-16 o UTF-8 dentro de una tabla de textos. Se sacan todas las
/// secuencias legibles de las dos formas.
Set<String> manifestStrings(List<int> bytes) {
  final found = <String>{};
  final ascii = StringBuffer();
  final utf16 = StringBuffer();
  void flush(StringBuffer buffer) {
    if (buffer.length >= 4) found.add(buffer.toString());
    buffer.clear();
  }

  bool printable(int b) => b >= 0x20 && b < 0x7F;
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    if (printable(b)) {
      ascii.writeCharCode(b);
    } else {
      flush(ascii);
    }
  }
  flush(ascii);
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    if (printable(bytes[i]) && bytes[i + 1] == 0) {
      utf16.writeCharCode(bytes[i]);
    } else {
      flush(utf16);
    }
  }
  flush(utf16);
  // También con el desfase de un byte (la tabla puede empezar impar).
  for (var i = 1; i + 1 < bytes.length; i += 2) {
    if (printable(bytes[i]) && bytes[i + 1] == 0) {
      utf16.writeCharCode(bytes[i]);
    } else {
      flush(utf16);
    }
  }
  flush(utf16);
  return found;
}
