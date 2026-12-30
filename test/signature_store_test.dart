import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:tk_music/services/security/signature_store.dart';

const _nanoCore =
    '8a7d3b3fbb7d5fe439ac545ab3eb9d5cc6c81bfc30967a3d174b5dbc1e0e1f44';
const _unnamed =
    '837ffd60d165a52d0555ed15e1e9dafcb421f82c7519026e9a555f1572c544c7';

/// Dos filas con el formato real del CSV de MalwareBazaar.
const _csv = '''
################################################################
# MalwareBazaar recent malware samples (CSV)                   #
################################################################
#
# "first_seen_utc","sha256_hash","md5_hash","sha1_hash","reporter","file_name","file_type_guess","mime_type","signature","clamav","vtpercent","imphash","ssdeep","tlsh"
"2026-09-29 02:35:05", "$_nanoCore", "9fca", "fde3", "abuse_ch", "x.exe", "exe", "application/x-dosexec", "NanoCore", "n/a", "n/a", "f34d", "6144:s", "T1AE"
"2026-09-29 02:26:24", "$_unnamed", "5b17", "a1b2", "abuse_ch", "y.zip", "zip", "application/zip", "n/a", "n/a", "n/a", "n/a", "n/a", "n/a"
''';

void main() {
  late Directory temp;
  setUp(() async => temp = await Directory.systemTemp.createTemp('tk_firmas'));
  tearDown(() => temp.delete(recursive: true));

  test('lee el CSV de MalwareBazaar', () {
    final parsed = SignatureStore.parseMalwareBazaarCsv(_csv);
    expect(parsed, {_nanoCore: 'NanoCore', _unnamed: 'malware (zip)'});
  });

  test('la base de la app trae firmas y la de prueba EICAR', () async {
    final base = await File('assets/security/firmas_base.tsv').readAsString();
    final store = SignatureStore(folder: temp.path, loadBase: () async => base);
    await store.load();
    expect(store.count, greaterThan(1000));
    expect(
        store.lookup(
            '275A021BBFB6489E54D471899F7DB9D1663FC695EC2FE2A2C4538AABF651FD0F'),
        contains('EICAR'));
    expect(store.lookup('0' * 64), isNull);
    expect(store.updatedAt, isNull);
  });

  test('actualiza desde internet, guarda y recuerda', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) {
      requests++;
      request.response
        ..headers.contentType = ContentType.text
        ..write(_csv)
        ..close();
    });
    addTearDown(() => server.close(force: true));
    final url = 'http://127.0.0.1:${server.port}/recent/';

    final store = SignatureStore(
        folder: temp.path, loadBase: () async => '', feedUrl: url);
    expect(await store.update(), 2);
    expect(store.lookup(_nanoCore), 'NanoCore');
    expect(store.updatedAt, isNotNull);
    // La segunda vez no hay nuevas.
    expect(await store.update(), 0);
    expect(requests, 2);

    // Otra sesión: lo bajado sigue ahí.
    final again = SignatureStore(
        folder: temp.path, loadBase: () async => '', feedUrl: url);
    await again.load();
    expect(again.lookup(_unnamed), 'malware (zip)');
    expect(again.updatedAt, isNotNull);
    expect(File(p.join(temp.path, 'firmas_malware.tsv')).existsSync(), isTrue);
  });

  test('sin internet avisa con un mensaje claro', () async {
    final store = SignatureStore(
      folder: temp.path,
      loadBase: () async => '',
      feedUrl: 'http://127.0.0.1:1/nada/',
    );
    await expectLater(
        store.update(),
        throwsA(isA<SignatureUpdateException>()
            .having((e) => e.message, 'message', contains('conexión'))));
  });
}
