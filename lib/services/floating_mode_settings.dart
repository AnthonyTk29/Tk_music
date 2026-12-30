import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ajuste "Modo flotante" de TK Music. Global del dispositivo.
class FloatingModeSettings extends ChangeNotifier {
  FloatingModeSettings._();
  static final instance = FloatingModeSettings._();

  static const _key = 'settings.floatingMode';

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
