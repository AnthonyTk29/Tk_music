import 'dart:async';

import 'package:tk_music/desktop/register_desktop_features.dart';

/// Las pruebas corren en la PC: registran el Modo DJ, el escáner de discos
/// y media_kit, igual que el arranque de escritorio.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  registerDesktopFeatures();
  await testMain();
}
