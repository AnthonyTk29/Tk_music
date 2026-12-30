import 'pe_analyzer.dart' show Indicator;

/// Extensiones de scripts que se analizan por dentro.
const scriptExtensions = {
  'vbs', 'vbe', 'js', 'jse', 'wsf', 'wsh', 'hta', 'ps1', 'psm1', 'bat', //
  'cmd', 'sh',
};

/// Busca en un script lo que suelen hacer los virus: esconderse ofuscado,
/// bajar cosas de internet, copiarse a los pendrives, arrancar solo con
/// Windows, desactivar la protección…
List<Indicator> scriptIndicators(String source) {
  final text = source.toLowerCase();
  final found = <Indicator>[];
  void add(int weight, String reason) {
    if (found.every((f) => f.reason != reason)) {
      found.add((weight: weight, reason: reason));
    }
  }

  int count(Pattern pattern) => pattern.allMatches(text).length;

  // Contexto de Windows (WSH o PowerShell): varias señales solo cuentan
  // ahí; en una librería de JavaScript web son normales.
  final windowsHost = text.contains('wscript') ||
      text.contains('activexobject') ||
      text.contains('createobject(') ||
      text.contains('powershell') ||
      text.contains('cmd /c') ||
      text.contains('cmd.exe');

  // Ofuscación: el código escondido para que no se entienda.
  if (text.contains('#@~^')) {
    add(3, 'está codificado para que no se pueda leer (script cifrado)');
  }
  final hasBlob = RegExp(r'[a-z0-9+/]{300,}={0,2}').hasMatch(text);
  final decodes = text.contains('frombase64string') ||
      RegExp(r'\batob\s*\(').hasMatch(text) ||
      text.contains('base64decode');
  final runsBuilt = RegExp(r'\b(execute|executeglobal)\b').hasMatch(text) ||
      RegExp(r'\beval\s*\(').hasMatch(text) ||
      RegExp(r'\b(iex|invoke-expression)\b').hasMatch(text);
  if (hasBlob && decodes && runsBuilt) {
    add(3, 'descifra y ejecuta código escondido');
  } else if (hasBlob && windowsHost) {
    add(1, 'tiene un bloque de código escondido (base64)');
  }
  if (count(RegExp(r'chrw?\s*\(')) > 25 ||
      count(RegExp(r'\[char\]\s*\d')) > 15) {
    add(2, 'arma su código letra por letra para esconderlo');
  }
  if (runsBuilt && windowsHost) {
    add(1, 'ejecuta código que arma mientras corre');
  }
  if (RegExp(r'\s-(e|en|enc|encodedcommand)\s+[a-z0-9+/=]{20,}')
      .hasMatch(text)) {
    add(3, 'ejecuta comandos de PowerShell escondidos');
  }

  // Bajar y ejecutar cosas de internet.
  const downloaders = [
    'downloadstring', 'downloadfile', 'invoke-webrequest', 'net.webclient', //
    'msxml2.xmlhttp', 'msxml2.serverxmlhttp', 'winhttp.winhttprequest',
    'bitsadmin /transfer', 'certutil -urlcache', 'start-bitstransfer',
    'adodb.stream',
  ];
  const runners = [
    'start-process', 'shellexecute', 'wscript.shell', 'shell.application', //
    'invoke-item', 'iex', '.exe',
  ];
  if (downloaders.any(text.contains) && runners.any(text.contains)) {
    add(3, 'baja programas de internet y los ejecuta');
  }

  // El virus de acceso directo: se copia a los pendrives, esconde las
  // carpetas y deja accesos directos en su lugar.
  final touchesDrives = text.contains('drivetype') ||
      text.contains('.drives') ||
      text.contains('removable') ||
      text.contains('getdrive');
  final hidesThings = text.contains('attrib +h') ||
      text.contains('attrib +s') ||
      RegExp(r'\.attributes\s*=').hasMatch(text);
  final makesShortcuts =
      text.contains('createshortcut') || text.contains('.lnk');
  if (touchesDrives &&
      (hidesThings || makesShortcuts || text.contains('copyfile'))) {
    add(
        4,
        'se copia a los pendrives y esconde sus carpetas (virus de '
        'acceso directo)');
  } else if (hidesThings && makesShortcuts) {
    add(3, 'esconde carpetas y crea accesos directos en su lugar');
  }

  // Arrancar solo con Windows.
  if (text.contains(r'\currentversion\run') ||
      text.contains(r'\startup\') ||
      text.contains('startup folder') ||
      text.contains('schtasks /create') ||
      text.contains('register-scheduledtask')) {
    add(2, 'se agrega para arrancar solo con Windows');
  }

  // Desactivar la protección o destruir copias de seguridad.
  if (text.contains('set-mppreference') && text.contains('disable') ||
      text.contains('disableantispyware') ||
      text.contains('disablerealtimemonitoring') ||
      text.contains('add-mppreference -exclusionpath')) {
    add(4, 'desactiva la protección de Windows');
  }
  if (text.contains('vssadmin delete shadows') ||
      text.contains('shadowcopy delete') ||
      text.contains('recoveryenabled no')) {
    add(4, 'borra las copias de seguridad de Windows');
  }
  if (RegExp(r'taskkill\s+/f\s+/im').hasMatch(text) &&
      RegExp(r'(defender|msmpeng|avast|avg|norton|mcafee|kaspersky|eset)')
          .hasMatch(text)) {
    add(3, 'cierra antivirus');
  }

  // Ventana escondida: corre sin que se vea.
  if (windowsHost &&
      (RegExp(r'\.run\s*\(?[^\n]*,\s*0\b').hasMatch(text) ||
          text.contains('-windowstyle hidden') ||
          text.contains('-w hidden'))) {
    add(1, 'se ejecuta con la ventana escondida');
  }
  if (text.contains('del /f /s /q') && text.contains(r'c:\')) {
    add(3, 'borra archivos del disco en masa');
  }
  return found;
}
