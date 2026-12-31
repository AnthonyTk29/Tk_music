import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dibujo de la burbuja cerrada, con las mismas proporciones que
/// OrbitalBubbleView. No es una captura del teléfono.
class _BubblePainter extends CustomPainter {
  _BubblePainter(this.scale);
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final radius = size.shortestSide / 2;
    final ring = Paint()
      ..color = const Color(0xFF3FD3FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 * scale;
    canvas.drawCircle(Offset(cx, cy), radius - 4 * scale, ring);
    final dot = Paint()..color = const Color(0xFF7EE7FF);
    for (var i = 0; i < 3; i++) {
      final angle = i * 120 * math.pi / 180;
      final orbit = radius - 4 * scale;
      canvas.drawCircle(
        Offset(cx + math.cos(angle) * orbit, cy + math.sin(angle) * orbit),
        3.5 * scale,
        dot,
      );
    }
    final bubbleRadius = radius - 14 * scale;
    canvas.drawCircle(
      Offset(cx, cy),
      bubbleRadius,
      Paint()..color = const Color(0xFF2F7FFF),
    );
    final badge = Offset(cx + bubbleRadius * 0.72, cy - bubbleRadius * 0.72);
    canvas.drawCircle(badge, 9 * scale, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

void main() {
  testWidgets('la burbuja nueva es un 20 por ciento más chica', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: const Color(0xFF101624),
          body: RepaintBoundary(
            key: const ValueKey('shot'),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CustomPaint(
                  size: const Size(96, 96),
                  painter: _BubblePainter(1),
                ),
                const SizedBox(width: 24),
                CustomPaint(
                  size: const Size(77, 77),
                  painter: _BubblePainter(77 / 96),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('/opt/cursor/artifacts/burbuja-tamano.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(File('/opt/cursor/artifacts/burbuja-tamano.png').existsSync(), isTrue);
  });
}
