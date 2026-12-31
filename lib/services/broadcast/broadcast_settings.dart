import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Último transporte elegido en Transmitir sonido.
class BroadcastSettings extends ChangeNotifier {
  BroadcastSettings._();
  static final instance = BroadcastSettings._();

  static const _key = 'broadcast.useWifi';

  bool useWifi = true;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      useWifi = prefs.getBool(_key) ?? true;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setUseWifi(bool value) async {
    useWifi = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {}
  }
}
