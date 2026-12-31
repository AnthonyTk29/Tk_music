import 'package:shared_preferences/shared_preferences.dart';

/// Ajuste fino de demora, recordado por dispositivo.
class LiveDelayStore {
  LiveDelayStore({SharedPreferences? prefs}) : _prefs = prefs;

  SharedPreferences? _prefs;
  static const _prefix = 'live.delay.';

  Future<SharedPreferences> _ready() async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<int> read(String deviceId) async {
    try {
      final prefs = await _ready();
      return prefs.getInt('$_prefix$deviceId') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> write(String deviceId, int delayMs) async {
    try {
      final prefs = await _ready();
      await prefs.setInt('$_prefix$deviceId', delayMs);
    } catch (_) {}
  }

  Future<bool> readAutoSync() async {
    try {
      final prefs = await _ready();
      return prefs.getBool('live.autoSync') ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> writeAutoSync(bool on) async {
    try {
      final prefs = await _ready();
      await prefs.setBool('live.autoSync', on);
    } catch (_) {}
  }
}
