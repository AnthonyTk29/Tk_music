import 'package:flutter/material.dart';

import 'package:tk_music/presentation/pages/broadcast_screen.dart';

const broadcastRoute = '/broadcast';

/// Abre Transmitir sonido. Si esa pantalla ya está en la pila, vuelve a
/// ella y no apila otra copia.
void openBroadcastScreen(NavigatorState nav) {
  var found = false;
  nav.popUntil((route) {
    if (route.settings.name == broadcastRoute) {
      found = true;
      return true;
    }
    return route.isFirst;
  });
  if (found) return;
  nav.push(MaterialPageRoute<void>(
    settings: const RouteSettings(name: broadcastRoute),
    builder: (_) => const BroadcastScreen(),
  ));
}
