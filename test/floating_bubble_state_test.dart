import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/floating_bubble_state.dart';
import 'package:tk_music/domain/live/silence_detector.dart';
import 'dart:typed_data';

void main() {
  test('prender el modo muestra la burbuja en espera', () {
    final bubble = FloatingBubbleState();
    bubble.setMode(true);
    expect(bubble.visible, isTrue);
    expect(bubble.phase, BubblePhase.idle);
  });

  test('tocar abre el panel y transmitir deja el anillo', () {
    final bubble = FloatingBubbleState()..setMode(true);
    bubble.openPanel();
    expect(bubble.phase, BubblePhase.panel);
    bubble.startTransmitting();
    expect(bubble.phase, BubblePhase.transmitting);
    bubble.closePanel();
    expect(bubble.panelOpen, isFalse);
    expect(bubble.phase, BubblePhase.transmitting);
  });

  test('arrastrar a la X oculta la burbuja y apaga el modo', () {
    final bubble = FloatingBubbleState()..setMode(true);
    bubble.startTransmitting();
    expect(bubble.dismissByDrag(), isTrue);
    expect(bubble.modeEnabled, isFalse);
    expect(bubble.visible, isFalse);
    expect(bubble.phase, BubblePhase.hidden);
    expect(bubble.dismissByDrag(), isFalse);
  });

  test('el silencio sostenido avisa una sola vez', () {
    final detector = SilenceDetector(
      threshold: 0.01,
      hold: const Duration(milliseconds: 40),
    );
    final silent = Uint8List(8);
    expect(detector.addPcm(silent, frameMs: 20), isFalse);
    expect(detector.addPcm(silent, frameMs: 20), isTrue);
    expect(detector.addPcm(silent, frameMs: 20), isFalse);
    expect(detector.isSilent, isTrue);

    final loud = Uint8List(4);
    ByteData.sublistView(loud).setInt16(0, 8000, Endian.little);
    ByteData.sublistView(loud).setInt16(2, -8000, Endian.little);
    expect(detector.addPcm(loud, frameMs: 20), isFalse);
    expect(detector.isSilent, isFalse);
  });
}
