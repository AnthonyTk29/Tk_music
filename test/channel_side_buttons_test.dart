import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/presentation/widgets/channel_side_buttons.dart';

void main() {
  Future<List<AudioChannels>> pump(
      WidgetTester tester, AudioChannels? initial) async {
    final changes = <AudioChannels>[];
    var value = initial;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ListTile(
            title: const Text('Teléfono'),
            trailing: ChannelSideButtons(
              value: value,
              onChanged: (v) => setState(() => changes.add(value = v)),
            ),
          ),
        ),
      ),
    ));
    return changes;
  }

  testWidgets('L y R se prenden y apagan, y siempre queda uno', (tester) async {
    final changes = await pump(tester, AudioChannels.both);
    await tester.tap(find.text('L')); // apaga L
    await tester.pumpAndSettle();
    await tester.tap(find.text('R')); // el único prendido: no se apaga
    await tester.pumpAndSettle();
    await tester.tap(find.text('L')); // los dos otra vez
    await tester.pumpAndSettle();
    await tester.tap(find.text('R'));
    await tester.pumpAndSettle();
    expect(changes,
        [AudioChannels.right, AudioChannels.both, AudioChannels.left]);
  });

  testWidgets('deshabilitados si el dispositivo no lo soporta', (tester) async {
    final changes = await pump(tester, null);
    await tester.tap(find.text('L'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
  });
}
