import 'package:flutter/foundation.dart';

import 'package:tk_music/services/party_sync_engine.dart';

import 'live_stream_session.dart';

/// Sesión de sincronización que puede seguir viva al salir de la pantalla,
/// para que la burbuja siga encima de otras apps.
class PartySession extends ChangeNotifier {
  PartySession._();
  static final instance = PartySession._();

  PartySyncEngine? engine;
  BubbleLiveSession? live;

  /// La pantalla deja la sesión acá cuando el modo flotante la mantiene.
  bool heldForBubble = false;

  void attach(PartySyncEngine engine, BubbleLiveSession live) {
    this.engine = engine;
    this.live = live;
    notifyListeners();
  }

  void hold() {
    heldForBubble = engine != null &&
        engine!.status != PartySyncStatus.idle;
    notifyListeners();
  }

  Future<void> release() async {
    heldForBubble = false;
    final currentLive = live;
    final currentEngine = engine;
    live = null;
    engine = null;
    if (currentLive is LiveStreamSession) currentLive.dispose();
    if (currentEngine != null) {
      await currentEngine.stop();
      currentEngine.dispose();
    }
    notifyListeners();
  }
}
