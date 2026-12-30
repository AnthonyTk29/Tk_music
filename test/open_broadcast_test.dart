import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/presentation/navigation/open_broadcast.dart';

void main() {
  testWidgets('Conectar dispositivos no apila otra pantalla de Transmitir sonido',
      (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Text('Inicio')),
    ));

    openBroadcastScreen(nav.currentState!);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    openBroadcastScreen(nav.currentState!);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Transmitir sonido'), findsOneWidget);
    expect(nav.currentState!.canPop(), isTrue);
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Inicio'), findsOneWidget);
  });
}
