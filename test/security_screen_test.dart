import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:tk_music/presentation/pages/security_screen.dart';
import 'package:tk_music/services/security/quarantine_store.dart';
import 'package:tk_music/services/security/security_platform.dart';
import 'package:tk_music/services/security/signature_store.dart';

final _mp3 = [
  for (var i = 0; i < 8; i++) ...[
    0xFF,
    0xFB,
    0x90,
    0x64,
    ...List.filled(60, 1)
  ],
];

/// Una "biblioteca" en memoria: lo borrado desaparece de verdad.
class _Platform implements SecurityPlatform {
  _Platform(this.files);

  final Map<String, List<int>> files;
  final deleted = <String>[];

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
  Stream<ScanEntry> list(FolderTarget target) => const Stream.empty();

  @override
  Future<List<int>> readHead(String id, int count) async =>
      files[id] ?? const [];

  @override
  Future<List<AudioProbe?>> probe(List<String> ids) async => [
        for (final _ in ids) (durationMs: 180000, bitrate: null),
      ];

  @override
  Future<String?> sha256Of(String id) async => null;

  @override
  Future<List<int>?> apkManifest(String id) async => null;

  @override
  bool get supportsQuarantine => true;

  @override
  bool get supportsUnhide => true;

  @override
  Future<Set<String>> delete(List<String> ids) async {
    deleted.addAll(ids);
    return ids.toSet();
  }

  @override
  Future<bool> unhide(String folderId) async => true;
}

void main() {
  testWidgets('revisar, mandar a cuarentena y a la papelera', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);

    final temp = Directory.systemTemp.createTempSync('tk_sec_ui');
    addTearDown(() => temp.deleteSync(recursive: true));
    final virusPath = p.join(temp.path, 'fiesta.mp3');
    File(virusPath).writeAsStringSync('MZ');
    final platform = _Platform({
      '/musica/bien.mp3': _mp3,
      virusPath: 'MZ....'.codeUnits,
      '/musica/vacio.mp3': const [],
    });
    final quarantine = QuarantineStore(folder: p.join(temp.path, 'Q'));

    await tester.pumpWidget(MaterialApp(
      home: SecurityScreen(
        platform: platform,
        quarantine: quarantine,
        signatures: SignatureStore(
          folder: p.join(temp.path, 'firmas'),
          loadBase: () async => '',
        ),
        librarySongs: [
          (path: '/musica/bien.mp3', durationMs: 180000),
          (path: virusPath, durationMs: null),
          (path: '/musica/vacio.mp3', durationMs: null),
        ],
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('3 canciones'), findsOneWidget);

    await tester.tap(find.text('Revisar ahora'));
    // Carga las firmas del disco: tiempo real.
    for (var i = 0;
        i < 60 &&
            find
                .text('Programas disfrazados de canción (1)')
                .evaluate()
                .isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();

    expect(find.text('Programas disfrazados de canción (1)'), findsOneWidget);
    expect(find.text('Archivos dañados (1)'), findsOneWidget);
    expect(find.text('1 peligrosos'), findsOneWidget);
    // Lo peligroso ya viene marcado.
    expect(find.text('Marcados: 1'), findsOneWidget);

    // Cuarentena: alerta, avance y resumen.
    await tester.tap(find.text('Cuarentena'));
    await tester.pumpAndSettle();
    expect(find.text('¿Mandar 1 a cuarentena?'), findsOneWidget);
    await tester.tap(find.text('Mandar a cuarentena'));
    await tester.pump();
    expect(find.text('Mandando a cuarentena…'), findsOneWidget);
    // Mueve archivos de verdad: hay que dejar correr el tiempo real.
    for (var i = 0;
        i < 60 && find.text('Listo: 1 en cuarentena').evaluate().isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Listo: 1 en cuarentena'), findsOneWidget);
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();
    expect(File(virusPath).existsSync(), isFalse);
    expect(find.text('Programas disfrazados de canción (1)'), findsNothing);

    // Papelera del dañado.
    await tester.tap(find.text('vacio.mp3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Papelera'));
    await tester.pumpAndSettle();
    expect(find.text('¿Mandar 1 a la Papelera?'), findsOneWidget);
    await tester.tap(find.text('Mandar a la Papelera'));
    await tester.pump();
    expect(find.text('Mandando a la Papelera…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Listo: 1 a la Papelera'), findsOneWidget);
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();
    expect(platform.deleted, ['/musica/vacio.mp3']);
    expect(find.text('Todo en orden'), findsOneWidget);
  });
}
