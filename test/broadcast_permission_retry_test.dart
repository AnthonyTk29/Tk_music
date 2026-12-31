import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tk_music/presentation/pages/broadcast_screen.dart';
import 'package:tk_music/services/broadcast/broadcast_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Reintentar tras el permiso vuelve a crear el enlace', (tester) async {
    SharedPreferences.setMockInitialValues({'broadcast.useWifi': false});
    await BroadcastSettings.instance.load();
    var granted = false;
    var hosting = 0;
    const channel = MethodChannel('tk_music/bluetooth_sync');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getCapacity') {
        return {'supported': true, 'maxConcurrent': 6, 'enabled': true};
      }
      if (call.method == 'startHosting') {
        hosting++;
        return null;
      }
      if (call.method == 'getLocalAdapter') {
        return {'name': 'Sala', 'address': null};
      }
      if (call.method == 'disconnect') return null;
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(MaterialApp(
      home: BroadcastScreen(debugPermissionGranted: () async => granted),
    ));
    await tester.pump();
    await tester.tap(find.text('Bluetooth'));
    await tester.pump();
    await tester.tap(find.text('Crear enlace'));
    await tester.pump();
    expect(find.textContaining('permiso de Bluetooth'), findsOneWidget);
    expect(hosting, 0);

    granted = true;
    await tester.tap(find.text('Reintentar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(hosting, 1);
  });
}
