import 'package:media_kit/media_kit.dart';

import 'equalizer_controller.dart';
import 'equalizer_store.dart';

/// Desktop: un filtro `equalizer` de FFmpeg por banda, aplicado sobre el
/// audio de media_kit (mpv) — las mismas 5 bandas que suele traer el
/// efecto de Android, así los presets se ven y suenan parecido.
class MpvEqualizerController implements EqualizerController {
  MpvEqualizerController(this._player);

  final Player _player;
  final _store = EqualizerStore();

  static const _frequencies = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static const _minDb = -15.0;
  static const _maxDb = 15.0;

  bool _enabled = false;
  final List<double> _gains = List.filled(_frequencies.length, 0.0);

  /// Restaura lo guardado la última vez (como hace MyAudioHandler con el
  /// efecto de Android al arrancar).
  Future<void> restore() async {
    _enabled = await _store.getEnabled();
    final saved = await _store.getGains();
    for (final entry in saved.entries) {
      if (entry.key >= 0 && entry.key < _gains.length) {
        _gains[entry.key] = entry.value.clamp(_minDb, _maxDb).toDouble();
      }
    }
    await _apply();
  }

  @override
  bool get enabled => _enabled;

  @override
  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    await _apply();
  }

  @override
  Future<EqualizerParameters> get parameters async => EqualizerParameters(
        minDecibels: _minDb,
        maxDecibels: _maxDb,
        bands: [
          for (var i = 0; i < _frequencies.length; i++)
            EqualizerBandInfo(
              index: i,
              centerFrequency: _frequencies[i],
              gain: _gains[i],
            ),
        ],
      );

  @override
  Future<void> setBandGain(int index, double gain) async {
    if (index < 0 || index >= _gains.length) return;
    _gains[index] = gain.clamp(_minDb, _maxDb).toDouble();
    await _apply();
  }

  Future<void> _apply() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    final active = _enabled && _gains.any((g) => g.abs() >= 0.05);
    final filter = active
        ? 'lavfi=[${[
            for (var i = 0; i < _frequencies.length; i++)
              'equalizer=f=${_frequencies[i].round()}:t=o:w=1.4:g=${_gains[i].toStringAsFixed(1)}',
          ].join(',')}]'
        : '';
    await platform.setProperty('af', filter);
  }
}
