import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tk_music/data/repositories/app_folder_song_repository.dart';
import 'package:tk_music/services/app_music_folder.dart';
import 'package:tk_music/services/desktop_media_service.dart';
import 'package:tk_music/services/dj/music_files.dart';

/// Biblioteca del iPhone (la carpeta de la app) y discos de Linux/macOS.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tk_folder');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('tk_music/desktop_media'), (_) async => null);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  File song(String root, String relative) => File(p.join(root, relative))
    ..createSync(recursive: true)
    ..writeAsBytesSync([1, 2, 3]);

  test('lee las canciones de la carpeta y sus subcarpetas', () async {
    song(temp.path, 'Uno.mp3');
    song(temp.path, 'Descargas/Dos.m4a');
    song(temp.path, 'nota.txt');
    song(temp.path, 'Tres.wma'); // iOS no lo reproduce
    song(temp.path, '.oculto.mp3');
    final repo = AppFolderSongRepository(
        folder: AppMusicFolder(directory: () async => temp));
    expect((await repo.getSongs()).map((s) => s.title), ['Dos', 'Uno']);
  });

  test('el id no cambia cuando iOS mueve la carpeta de la app', () async {
    final a = p.join(temp.path, 'AAA', 'Documents');
    final b = p.join(temp.path, 'BBB', 'Documents');
    Future<int> idIn(String root) async {
      song(root, 'Descargas/Tema.mp3');
      return (await AppFolderSongRepository(
                  folder:
                      AppMusicFolder(directory: () async => Directory(root)))
              .getSongs())
          .single
          .mediaStoreId;
    }

    expect(await idIn(a), await idIn(b));
  });

  test('agregar copia sin pisar y avisa; volver a mirar solo si cambió',
      () async {
    final outside = song(temp.path, 'afuera/Tema.mp3').path;
    final root = Directory(p.join(temp.path, 'app'))..createSync();
    final folder = AppMusicFolder(directory: () async => root);
    expect(await folder.addFiles([outside, outside]), 2);
    expect(folder.revision.value, 1);
    expect((await folder.files()).map((f) => p.basename(f.$1)).toSet(),
        {'Tema.mp3', 'Tema (2).mp3'});
    await folder.refresh();
    expect(folder.revision.value, 1);
    song(root.path, 'Otra.mp3');
    await folder.refresh();
    expect(folder.revision.value, 2);
  });

  test('lee las etiquetas de un MP3 sin código nativo', () async {
    List<int> frame(String id, String text) => [
          ...id.codeUnits,
          0, 0, 0, text.length + 1, //
          0, 0, 0,
          ...text.codeUnits,
        ];
    final frames = [...frame('TIT2', 'Titulo'), ...frame('TPE1', 'Artista')];
    final file = File(p.join(temp.path, 'x.mp3'))
      ..writeAsBytesSync(Uint8List.fromList(
          [...'ID3'.codeUnits, 3, 0, 0, 0, 0, 0, frames.length, ...frames]));
    final tags = await DesktopMediaService.readMp3Tags(file.path);
    expect(tags['title'], 'Titulo');
    expect(tags['artist'], 'Artista');
    expect(tags['album'], isNull);
    expect(await DesktopMediaService.readMp3Tags('${file.path}.no'), isEmpty);
  });

  test('en Linux/macOS: la carpeta personal y los discos enchufados', () {
    Directory(p.join(temp.path, 'media', 'USB')).createSync(recursive: true);
    song(temp.path, 'media/archivo.txt');
    final drives = unixDrives(
      home: '/home/ana',
      mounts: [p.join(temp.path, 'media'), p.join(temp.path, 'no-existe')],
    );
    expect(drives.map((d) => d.path),
        ['/home/ana', p.join(temp.path, 'media', 'USB')]);
  });

  test('mover a la papelera no pisa lo que ya estaba', () async {
    final trash = Directory(p.join(temp.path, 'trash'))..createSync();
    song(trash.path, 'Tema.mp3');
    await moveInto(trash.path, song(temp.path, 'Tema.mp3').path);
    expect(File(p.join(trash.path, 'Tema 2.mp3')).existsSync(), isTrue);
    expect(File(p.join(temp.path, 'Tema.mp3')).existsSync(), isFalse);
  });
}
