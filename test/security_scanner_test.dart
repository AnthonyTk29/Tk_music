import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:tk_music/domain/security/security_finding.dart';
import 'package:tk_music/services/dj/audio_quality.dart';
import 'package:tk_music/services/security/desktop_security_platform.dart';
import 'package:tk_music/services/security/quarantine_store.dart';
import 'package:tk_music/services/security/security_platform.dart';
import 'package:tk_music/services/security/security_scanner.dart';

import 'security_engine_test.dart' show buildPe;

/// Cuadros MP3 válidos (MPEG-1 capa III).
final _mp3 = [
  for (var i = 0; i < 8; i++) ...[
    0xFF,
    0xFB,
    0x90,
    0x64,
    ...List.filled(60, 1)
  ],
];

class _FakePlatform implements SecurityPlatform {
  _FakePlatform({
    required this.files,
    this.probes = const {},
    this.manifests = const {},
  });

  /// id -> contenido.
  final Map<String, List<int>> files;
  final Map<String, AudioProbe?> probes;
  final Map<String, List<int>> manifests;
  final probed = <String>[];
  final hashed = <String>[];

  @override
  Set<String> get probeableExtensions => const {'mp3'};

  @override
  Future<ScanEntry> describe(String path, {int? knownDurationMs}) async =>
      ScanEntry(
        id: path,
        name: p.basename(path),
        location: p.dirname(path),
        size: files[path]?.length ?? 0,
        knownDurationMs: knownDurationMs,
      );

  @override
  Stream<ScanEntry> list(FolderTarget target) async* {
    for (final entry in files.entries) {
      if (!entry.key.startsWith(target.id)) continue;
      yield ScanEntry(
        id: entry.key,
        name: p.basename(entry.key),
        location: p.dirname(entry.key),
        size: entry.value.length,
        atRoot: p.dirname(entry.key) == target.id,
      );
    }
  }

  @override
  Future<List<int>> readHead(String id, int count) async {
    final bytes = files[id] ?? const [];
    return bytes.length > count ? bytes.sublist(0, count) : bytes;
  }

  @override
  Future<List<AudioProbe?>> probe(List<String> ids) async {
    probed.addAll(ids);
    return [
      for (final id in ids)
        probes.containsKey(id)
            ? probes[id]
            : (durationMs: 60000, bitrate: null),
    ];
  }

  @override
  Future<String?> sha256Of(String id) async {
    hashed.add(id);
    final bytes = files[id];
    return bytes == null ? null : sha256.convert(bytes).toString();
  }

  @override
  Future<List<int>?> apkManifest(String id) async => manifests[id];

  @override
  bool get supportsQuarantine => true;
  @override
  bool get supportsUnhide => true;
  @override
  Future<Set<String>> delete(List<String> ids) async => ids.toSet();
  @override
  Future<bool> unhide(String folderId) async => true;
}

void main() {
  test('revisa biblioteca y pendrive: encuentra y ordena por gravedad',
      () async {
    final platform = _FakePlatform(
      files: {
        '/musica/bien.mp3': _mp3,
        '/musica/roto.mp3': _mp3,
        '/musica/vacio.mp3': const [],
        '/pendrive/Tema.mp3.exe': 'MZ....'.codeUnits,
        '/pendrive/fiesta.mp3': 'MZ....'.codeUnits,
        '/pendrive/autorun.inf': '[autorun]'.codeUnits,
        '/pendrive/tema.opus': 'OggS'.codeUnits,
      },
      probes: {'/musica/roto.mp3': null},
    );
    final progress = await SecurityScanner(platform).scan([
      const LibraryTarget([
        (path: '/musica/bien.mp3', durationMs: null),
        (path: '/musica/roto.mp3', durationMs: null),
        (path: '/musica/vacio.mp3', durationMs: null),
      ]),
      const FolderTarget('/pendrive', 'Pendrive'),
    ]).toList();

    final last = progress.last;
    expect(last.phase, SecurityScanPhase.done);
    final byName = {for (final f in last.findings) f.name: f};
    expect(byName.keys.toSet(), {
      'roto.mp3',
      'vacio.mp3',
      'Tema.mp3.exe',
      'fiesta.mp3',
      'autorun.inf',
    });
    expect(byName['fiesta.mp3']!.kind, ThreatKind.disguisedExecutable);
    expect(byName['roto.mp3']!.kind, ThreatKind.damaged);
    // Lo peligroso primero.
    expect(last.findings.first.level, ThreatLevel.danger);
    expect(last.findings.last.level, ThreatLevel.warning);
    // Solo se mide lo que la plataforma sabe medir, y no los programas.
    expect(platform.probed.toSet(), {'/musica/bien.mp3', '/musica/roto.mp3'});
    // Hubo avance con porcentaje.
    expect(progress.any((p) => p.fraction != null && p.fraction! > 0), isTrue);
  });

  test('si la plataforma no puede medir, no marca nada como dañado', () async {
    final platform = _ThrowingProbe(files: {'/m/tema.mp3': _mp3});
    final last = await SecurityScanner(platform).scan([
      const LibraryTarget([(path: '/m/tema.mp3', durationMs: null)]),
    ]).last;
    expect(last.findings, isEmpty);
  });

  test('motor propio: virus conocido por su huella (EICAR)', () async {
    // El archivo de prueba estándar se arma al revés, en memoria: nunca
    // queda escrito entero en el código ni en el disco.
    final eicar = String.fromCharCodes(
            r'*H+H$!ELIF-TSET-SURIVITNA-DRADNATS-RACIE$}7)CC7)^P(45XZP\4[PA@%P!O5X'
                .codeUnits
                .reversed)
        .codeUnits;
    final platform = _FakePlatform(files: {
      '/pendrive/prueba.com': eicar,
      '/pendrive/tema.mp3': _mp3,
    });
    final signatures = {
      '275a021bbfb6489e54d471899f7db9d1663fc695ec2fe2a2c4538aabf651fd0f':
          'EICAR (archivo de prueba de antivirus)',
    };
    final last =
        await SecurityScanner(platform, knownMalware: (sha) => signatures[sha])
            .scan([const FolderTarget('/pendrive', 'Pendrive')]).last;
    final hit = last.findings.single;
    expect(hit.kind, ThreatKind.knownMalware);
    expect(hit.name, 'prueba.com');
    expect(hit.detail, contains('EICAR'));
    // A los audios sanos no se les saca la huella (no hace falta).
    expect(platform.hashed, ['/pendrive/prueba.com']);
  });

  test('motor propio: programa con comportamiento de virus y app peligrosa',
      () async {
    final platform = _FakePlatform(
      files: {
        '/pendrive/juego.exe': buildPe(imports: const [
          'OpenProcess',
          'VirtualAllocEx',
          'WriteProcessMemory',
          'CreateRemoteThread',
        ], sections: const [
          'UPX0',
          'UPX1'
        ]),
        '/pendrive/WhatsApp Plus.apk':
            'PK\x03\x04 AndroidManifest.xml'.codeUnits,
      },
      manifests: {
        '/pendrive/WhatsApp Plus.apk': [
          for (final p in [
            'android.permission.SEND_SMS',
            'android.permission.BIND_ACCESSIBILITY_SERVICE',
          ]) ...[
            p.length,
            0,
            for (final unit in p.codeUnits) ...[unit, 0],
            0,
            0,
          ],
        ],
      },
    );
    final last = await SecurityScanner(platform)
        .scan([const FolderTarget('/pendrive', 'Pendrive')]).last;
    final byName = {for (final f in last.findings) f.name: f};
    expect(byName['juego.exe']!.kind, ThreatKind.suspiciousProgram);
    expect(byName['juego.exe']!.level, ThreatLevel.danger);
    expect(byName['WhatsApp Plus.apk']!.kind, ThreatKind.suspiciousApp);
  });

  group('Windows / desktop', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('tk_sec'));
    tearDown(() => temp.delete(recursive: true));

    test('recorre la carpeta real, lee el principio y ve la raíz', () async {
      await File(p.join(temp.path, 'Musica', 'tema.mp3'))
          .create(recursive: true)
          .then((f) => f.writeAsBytes(_mp3));
      await File(p.join(temp.path, 'Musica.lnk')).writeAsBytes([
        0x4C, 0, 0, 0, 0x01, 0x14, 0x02, 0x00, //
        ...r'C:\Windows\System32\cmd.exe /c start x.vbs'.codeUnits,
      ]);
      final platform = DesktopSecurityPlatform(
        quality: AudioQualityService(),
        runProcess: (exe, args) async => ProcessResult(0, 0, '', ''),
      );
      final entries =
          await platform.list(FolderTarget(temp.path, 'Temp')).toList();
      final names = {for (final e in entries) e.name: e};
      expect(names.keys, containsAll(['Musica', 'tema.mp3', 'Musica.lnk']));
      expect(names['Musica']!.isDirectory, isTrue);
      expect(names['Musica.lnk']!.atRoot, isTrue);
      expect(names['tema.mp3']!.atRoot, isFalse);
      expect(await platform.readHead(names['tema.mp3']!.id, 4),
          [0xFF, 0xFB, 0x90, 0x64]);

      final last = await SecurityScanner(platform)
          .scan([FolderTarget(temp.path, 'Temp')]).last;
      expect(last.findings.single.kind, ThreatKind.shortcutVirus);
    });

    test('lee la salida de attrib', () {
      final attrs = DesktopSecurityPlatform.parseAttribOutput(
          'A                    E:\\autorun.inf\r\n'
              '     SH               E:\\Musica\r\n'
              '      H               E:\\Fotos\r\n',
          r'E:\');
      expect(attrs['musica'], (hidden: true, system: true));
      expect(attrs['fotos'], (hidden: true, system: false));
      expect(attrs['autorun.inf'], (hidden: false, system: false));
    });

    test('huella SHA-256 de un archivo real', () async {
      final file = File(p.join(temp.path, 'hola.txt'));
      await file.writeAsString('hola');
      expect(await DesktopSecurityPlatform().sha256Of(file.path),
          'b221d9dbb083a7f33428d7c2a3c3198ae925614d70210e28716ccaa7cd4ddb79');
    });

    test('cuarentena: guarda sin extensión ejecutable y restaura', () async {
      final store = QuarantineStore(folder: p.join(temp.path, 'Cuarentena'));
      final virus = File(p.join(temp.path, 'Tema.mp3.exe'));
      await virus.writeAsString('MZ');

      expect(await store.add(virus.path, reason: 'Doble extensión'), isTrue);
      expect(await virus.exists(), isFalse);
      final items = await store.items();
      expect(items.single.name, 'Tema.mp3.exe');
      expect(items.single.storedPath, endsWith('.cuarentena'));
      expect(await File(items.single.storedPath).exists(), isTrue);

      // Si en el lugar original ya hay otro, se restaura con otro nombre.
      await virus.writeAsString('otro');
      final restored = await store.restore(items.single);
      expect(p.basename(restored!), 'Tema.mp3 (2).exe');
      expect(await File(restored).readAsString(), 'MZ');
      expect(await store.items(), isEmpty);
    });
  });
}

class _ThrowingProbe extends _FakePlatform {
  _ThrowingProbe({required super.files});

  @override
  Future<List<AudioProbe?>> probe(List<String> ids) =>
      throw UnsupportedError('sin medición');
}
