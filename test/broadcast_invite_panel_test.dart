import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/core/theme/app_theme.dart';
import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/presentation/pages/broadcast_screen.dart';
import 'package:tk_music/presentation/widgets/invite_qr.dart';
import 'package:tk_music/services/broadcast/broadcast_invite_loader.dart';
import 'package:tk_music/services/qr_image_decoder.dart';

Future<void> _loadFonts() async {
  final roboto = File(
    '/opt/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
  if (!roboto.existsSync()) return;
  final loader = FontLoader('Roboto')
    ..addFont(Future.value(ByteData.sublistView(roboto.readAsBytesSync())));
  await loader.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(File(
      '/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    ).readAsBytesSync())));
  await icons.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('el QR tiene fondo blanco y el código se ve', (tester) async {
    const invite = BroadcastInvite(
      transport: BroadcastTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47820,
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: Column(
          children: [
            InviteQr(data: invite.encode()),
            const Text('192.168.1.10:47820', key: ValueKey('join-code')),
          ],
        ),
      ),
    ));
    final box = tester.widget<Container>(find.byKey(const ValueKey('invite-qr')));
    final decoration = box.decoration! as BoxDecoration;
    expect(decoration.color, Colors.white);
    expect(find.text('192.168.1.10:47820'), findsOneWidget);
  });

  testWidgets('capturas de anfitrión y el QR se puede leer', (tester) async {
    await _loadFonts();
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);

    const wifi = BroadcastInvite(
      transport: BroadcastTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47820,
    );
    const bluetooth = BroadcastInvite(
      transport: BroadcastTransport.bluetooth,
      room: 'Sala',
      bluetoothName: 'Infinix',
      bluetoothChannel: 23,
    );

    Future<void> shot(String name, Widget child) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          fontFamily: 'Roboto',
          colorScheme: AppTheme.dark.colorScheme,
          scaffoldBackgroundColor: AppTheme.dark.scaffoldBackgroundColor,
        ),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: child,
        ),
      ));
      await tester.pump();
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('/opt/cursor/artifacts/$name');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot(
      'anfitrion-wifi.png',
      Scaffold(
        backgroundColor: AppTheme.dark.scaffoldBackgroundColor,
        appBar: AppBar(title: const Text('Transmitir sonido')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text('Falta que el otro dispositivo se una. Muéstrale el QR o el código.'),
            const SizedBox(height: 16),
            BroadcastHostInvite(
              result: BroadcastInviteResult.ok(wifi, '192.168.1.10:47820'),
              onRetry: () async {},
            ),
          ],
        ),
      ),
    );
    await shot(
      'anfitrion-bluetooth.png',
      Scaffold(
        backgroundColor: AppTheme.dark.scaffoldBackgroundColor,
        appBar: AppBar(title: const Text('Transmitir sonido')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text('Falta que el otro dispositivo se una. Muéstrale el QR o el código.'),
            const SizedBox(height: 16),
            BroadcastHostInvite(
              result: BroadcastInviteResult.ok(bluetooth, 'Infinix'),
              onRetry: () async {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        fontFamily: 'Roboto',
        colorScheme: AppTheme.dark.colorScheme,
        scaffoldBackgroundColor: AppTheme.dark.scaffoldBackgroundColor,
      ),
      home: const RepaintBoundary(
        key: ValueKey('shot'),
        child: BroadcastScreen(),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('Unirme a un enlace'));
    await tester.pump();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('/opt/cursor/artifacts/unirse-enlace.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(find.text('Código o enlace'), findsOneWidget);

    final wifiPng = File('/opt/cursor/artifacts/anfitrion-wifi.png');
    if (wifiPng.existsSync()) {
      final decoded = decodeQrImage(wifiPng.readAsBytesSync());
      expect(BroadcastInvite.parse(decoded)?.port, 47820);
    }
    final btPng = File('/opt/cursor/artifacts/anfitrion-bluetooth.png');
    if (btPng.existsSync()) {
      final decoded = decodeQrImage(btPng.readAsBytesSync());
      expect(BroadcastInvite.parse(decoded)?.bluetoothName, 'Infinix');
    }
  });
}
