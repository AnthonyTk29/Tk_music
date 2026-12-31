import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/ios/register_ios_features.dart';
import 'package:tk_music/services/platform_hooks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('el registro de iOS no instala el reproductor de escritorio', () async {
    final temp = Directory.systemTemp.createTempSync('tk_ios_hooks');
    addTearDown(() => temp.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => temp.path,
    );
    PlatformHooks.createPlayer = () => throw StateError('escritorio');
    await registerIosFeatures();
    expect(PlatformHooks.createPlayer, isNull);
    expect(PlatformHooks.songRepository, isNotNull);
    expect(PlatformHooks.addSongs, isNotNull);
  });
}
