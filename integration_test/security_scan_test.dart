import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'package:tk_music/domain/security/security_finding.dart';
import 'package:tk_music/services/security/desktop_security_platform.dart';
import 'package:tk_music/services/security/security_platform.dart';
import 'package:tk_music/services/security/security_scanner.dart';
import 'package:tk_music/services/security/signature_store.dart';

/// Revisión de seguridad dentro de la app real de Windows, con el motor
/// propio (sin antivirus externo): plugin nativo, `attrib` y las firmas.
///   flutter test integration_test/security_scan_test.dart -d windows
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('revisa una carpeta armada a mano', (tester) async {
    await tester.runAsync(_crafted);
  }, timeout: const Timeout(Duration(minutes: 10)));

  testWidgets('pasada de solo lectura por las carpetas reales del usuario',
      (tester) async {
    await tester.runAsync(_realFolders);
  }, timeout: const Timeout(Duration(minutes: 30)));
}

void _log(String line) {
  // ignore: avoid_print
  print(line);
}

Future<void> _crafted() async {
  final temp = await Directory.systemTemp.createTemp('tk_sec_real');
  final music =
      Directory(p.join(Platform.environment['USERPROFILE']!, 'Music'));
  File? realMp3;
  if (await music.exists()) {
    await for (final e in music.list(recursive: true)) {
      if (e is File && e.path.toLowerCase().endsWith('.mp3')) {
        realMp3 = e;
        break;
      }
    }
  }
  if (realMp3 != null) await realMp3.copy(p.join(temp.path, 'sano.mp3'));
  await File(p.join(temp.path, 'roto.mp3')).writeAsBytes([
    for (var i = 0; i < 400; i++) ...[0xFF, 0xFB, 0x90, 0x64],
  ]);
  // Programas "disfrazados" inofensivos: solo empiezan con MZ.
  await File(p.join(temp.path, 'fiesta.mp3')).writeAsString('MZ inofensivo');
  await File(p.join(temp.path, 'Tema nuevo.mp3.exe'))
      .writeAsString('MZ inofensivo');
  // Un programa legítimo de verdad: no tiene que salir como peligroso.
  await File(r'C:\Windows\System32\notepad.exe')
      .copy(p.join(temp.path, 'notepad.exe'));
  final hidden = Directory(p.join(temp.path, 'Mis canciones'));
  await hidden.create();
  await Process.run('attrib', ['+h', '+s', hidden.path]);

  final base = await File('assets/security/firmas_base.tsv').readAsString();
  final signatures = SignatureStore(
      folder: p.join(temp.path, '_firmas'), loadBase: () async => base);
  await signatures.load();

  final platform = DesktopSecurityPlatform();
  final stopwatch = Stopwatch()..start();
  final last = await SecurityScanner(platform, knownMalware: signatures.lookup)
      .scan([FolderTarget(temp.path, 'Prueba')]).last;
  stopwatch.stop();

  _log('Revisión en ${stopwatch.elapsedMilliseconds} ms, '
      '${signatures.count} firmas');
  for (final f in last.findings) {
    _log('  ${f.level.name} ${f.kind.name} ${f.name}: ${f.detail}');
  }
  final byName = {for (final f in last.findings) f.name: f};
  expect(byName['fiesta.mp3']?.kind, ThreatKind.disguisedExecutable);
  expect(byName['Tema nuevo.mp3.exe']?.kind, ThreatKind.dangerousFile);
  expect(byName['roto.mp3']?.kind, ThreatKind.damaged);
  expect(byName['Mis canciones']?.kind, ThreatKind.hiddenFolder);
  expect(byName.containsKey('sano.mp3'), isFalse);
  expect(byName['notepad.exe']?.level, isNot(ThreatLevel.danger));

  expect(await platform.unhide(hidden.path), isTrue);
  final again = await SecurityScanner(platform)
      .scan([FolderTarget(temp.path, 'Prueba')]).last;
  expect(again.findings.any((f) => f.kind == ThreatKind.hiddenFolder), isFalse);
  await temp.delete(recursive: true);
}

/// No toca nada: solo cuenta qué marcaría el motor en Descargas, Escritorio
/// y Música, para ver falsas alarmas en archivos reales.
Future<void> _realFolders() async {
  final home = Platform.environment['USERPROFILE']!;
  final targets = [
    for (final name in ['Downloads', 'Desktop', 'Music'])
      if (Directory(p.join(home, name)).existsSync())
        FolderTarget(p.join(home, name), name),
  ];
  final base = await File('assets/security/firmas_base.tsv').readAsString();
  final temp = await Directory.systemTemp.createTemp('tk_sec_firmas');
  final signatures =
      SignatureStore(folder: temp.path, loadBase: () async => base);
  await signatures.load();
  final stopwatch = Stopwatch()..start();
  SecurityScanProgress? last;
  await for (final progress in SecurityScanner(DesktopSecurityPlatform(),
          knownMalware: signatures.lookup)
      .scan(targets)) {
    last = progress;
  }
  stopwatch.stop();
  final findings = last!.findings;
  final byKind = <ThreatKind, int>{};
  for (final f in findings) {
    byKind[f.kind] = (byKind[f.kind] ?? 0) + 1;
  }
  _log('REAL: ${last.total} archivos en ${stopwatch.elapsed.inSeconds} s; '
      'peligrosos=${findings.where((f) => f.level == ThreatLevel.danger).length} '
      'a revisar=${findings.where((f) => f.level == ThreatLevel.warning).length} '
      'avisos=${findings.where((f) => f.level == ThreatLevel.info).length}');
  _log('REAL por tipo: $byKind');
  _log('REAL memoria máxima: ${ProcessInfo.maxRss ~/ (1024 * 1024)} MB');
  for (final f in findings.where((f) => f.level != ThreatLevel.info).take(40)) {
    _log('REAL  ${f.level.name} ${f.kind.name} ${f.location}\\${f.name}: '
        '${f.detail}');
  }
  await temp.delete(recursive: true);
}
