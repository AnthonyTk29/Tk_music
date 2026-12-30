import 'package:flutter_test/flutter_test.dart';

import 'package:tk_music/domain/security/file_inspector.dart';
import 'package:tk_music/domain/security/security_finding.dart';

List<int> _bytes(String text) => text.codeUnits;

/// Cuadro MP3 real (MPEG-1 capa III, 128 kbps, 44,1 kHz) repetido.
final _mp3Frames = [
  for (var i = 0; i < 4; i++) ...[
    0xFF,
    0xFB,
    0x90,
    0x64,
    ...List.filled(60, 0x55)
  ],
];

List<SecurityFinding> _check(
  String name, {
  List<int> head = const [],
  int size = 5000000,
  int? durationMs,
  bool durationChecked = false,
  int? bitrate,
  bool atRoot = false,
  bool isDirectory = false,
  bool hidden = false,
  bool system = false,
}) =>
    inspectFile(FileFacts(
      id: 'E:/$name',
      name: name,
      location: 'E:',
      size: size,
      head: head,
      durationMs: durationMs,
      durationChecked: durationChecked,
      bitrate: bitrate,
      atRoot: atRoot,
      isDirectory: isDirectory,
      hidden: hidden,
      system: system,
    ));

ThreatKind? _kind(List<SecurityFinding> findings) =>
    findings.isEmpty ? null : findings.single.kind;

void main() {
  test('un audio sano no da nada', () {
    expect(_check('tema.mp3', head: [..._bytes('ID3'), 3, 0, 0]), isEmpty);
    expect(_check('tema.mp3', head: _mp3Frames), isEmpty);
    // MP3 con ceros antes del primer cuadro.
    expect(_check('tema.mp3', head: [...List.filled(40, 0), ..._mp3Frames]),
        isEmpty);
    expect(
        _check('nota.opus',
            head: _bytes('OggS'), durationMs: 5000, durationChecked: true),
        isEmpty);
    expect(_check('tema.m4a', head: [0, 0, 0, 32, ..._bytes('ftypM4A ')]),
        isEmpty);
    expect(_check('voz.aac', head: [0xFF, 0xF1, 0x50, 0x80]), isEmpty);
  });

  test('programas disfrazados de canción', () {
    final exe = _check('Bad Bunny - Titi.mp3', head: _bytes('MZ\x90\x00'));
    expect(_kind(exe), ThreatKind.disguisedExecutable);
    expect(exe.single.level, ThreatLevel.danger);
    expect(exe.single.detail, contains('programa de Windows'));

    expect(_kind(_check('tema.wav', head: [0x7F, ..._bytes('ELF')])),
        ThreatKind.disguisedExecutable);
    expect(
        _check('tema.mp3', head: _bytes('PK\x03\x04....AndroidManifest.xml'))
            .single
            .detail,
        contains('APK'));
    expect(
        _kind(_check('tema.mp3',
            head: _bytes('Set s = CreateObject("WScript.Shell")\r\n'))),
        ThreatKind.disguisedExecutable);
  });

  test('doble extensión, trucos de nombre y scripts sueltos', () {
    final double = _check('Tema nuevo.mp3.exe', head: _bytes('MZ'));
    expect(_kind(double), ThreatKind.dangerousFile);
    expect(double.single.level, ThreatLevel.danger);
    expect(double.single.detail, contains('.mp3.exe'));

    expect(_check('cancion\u{202E}3pm.exe').single.level, ThreatLevel.danger);
    expect(_check('protector.scr').single.level, ThreatLevel.danger);
    // Un script se avisa por su tipo; lo decide el análisis por dentro.
    expect(_check('lanzador.vbs').single.level, ThreatLevel.warning);
    // Un Word es un zip por dentro: no es un disfraz. Un "mp3" zip sí.
    final zip = [0x50, 0x4B, 0x03, 0x04, ...'word/document.xml'.codeUnits];
    expect(_check('Curriculum.docx', head: zip), isEmpty);
    expect(
        _kind(_check('tema.mp3', head: zip)), ThreatKind.disguisedExecutable);
    // Librerías de Java e instaladores: solo en la raíz del pendrive.
    expect(_check('gradle-wrapper.jar'), isEmpty);
    expect(_check('setup.msi', atRoot: true).single.level, ThreatLevel.info);
    expect(_check('instalador.exe').single.level, ThreatLevel.warning);
    // En la raíz del pendrive se avisa de dónde está.
    expect(
        _check('instalador.exe', atRoot: true).single.detail, contains('raíz'));
    // Una foto o un documento no dan nada.
    expect(_check('portada.jpg', head: [0xFF, 0xD8, 0xFF]), isEmpty);
    expect(_check('notas.txt', head: _bytes('hola')), isEmpty);
  });

  test('virus de acceso directo, autorun y carpetas escondidas', () {
    const lnkHeader = [0x4C, 0, 0, 0, 0x01, 0x14, 0x02, 0x00];
    List<int> utf16(String text) => [
          for (final unit in text.codeUnits) ...[unit, 0],
        ];
    final virus = _check('Musica.lnk', head: [
      ...lnkHeader,
      ...utf16(r'%windir%\system32\cmd.exe /c start wscript /e:VBScript x'),
    ]);
    expect(_kind(virus), ThreatKind.shortcutVirus);
    expect(virus.single.detail, contains('cmd'));
    // Un acceso directo normal (a una carpeta) no es un problema.
    expect(_check('Musica.lnk', head: [...lnkHeader, ...utf16(r'E:\Musica')]),
        isEmpty);

    expect(
        _check('autorun.inf', atRoot: true).single.level, ThreatLevel.danger);
    expect(
        _kind(_check('Musica', isDirectory: true, hidden: true, system: true)),
        ThreatKind.hiddenFolder);
    expect(_check('Musica', isDirectory: true, hidden: true), isEmpty);
  });

  test('audios dañados', () {
    expect(_check('vacio.mp3', size: 0).single.detail, contains('vacío'));
    expect(_check('blanco.mp3', head: List.filled(64, 0)).single.detail,
        contains('ceros'));
    expect(
        _kind(_check('roto.mp3',
            head: _mp3Frames, durationChecked: true, durationMs: 0)),
        ThreatKind.damaged);
    expect(
        _kind(_check('raro.mp3', head: _bytes('esto no es audio, es texto'))),
        ThreatKind.damaged);
    // 128 kbps × 4 min = ~3,8 MB; con 1 MB está cortado.
    final cut = _check('cortado.mp3',
        head: _mp3Frames,
        size: 1000000,
        durationMs: 240000,
        durationChecked: true,
        bitrate: 128000);
    expect(_kind(cut), ThreatKind.damaged);
    expect(cut.single.detail, contains('incompleto'));
    // El mismo archivo entero está bien.
    expect(
        _check('entero.mp3',
            head: _mp3Frames,
            size: 3900000,
            durationMs: 240000,
            durationChecked: true,
            bitrate: 128000),
        isEmpty);
  });

  test('formato cambiado: solo aviso, no peligro', () {
    final renamed =
        _check('tema.mp3', head: [0, 0, 0, 32, ..._bytes('ftypM4A ')]);
    expect(_kind(renamed), ThreatKind.wrongFormat);
    expect(renamed.single.level, ThreatLevel.info);
  });
}
