import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ajuste "Canales por dispositivo" de Sincronizar: el anfitrión elige qué
/// lado (L/R) de la canción suena en cada dispositivo. Apagado de fábrica:
/// todos reproducen la canción completa.
class ChannelSplitSettings extends ChangeNotifier {
  ChannelSplitSettings._();
  static final instance = ChannelSplitSettings._();

  static const _key = 'settings.syncChannelSplit';

  bool enabled = false;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_key) ?? false;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {}
  }
}
