import 'package:just_audio/just_audio.dart';

class EqualizerBandInfo {
  const EqualizerBandInfo({
    required this.index,
    required this.centerFrequency,
    required this.gain,
  });

  final int index;

  /// En Hz.
  final double centerFrequency;

  /// En dB.
  final double gain;
}

class EqualizerParameters {
  const EqualizerParameters({
    required this.minDecibels,
    required this.maxDecibels,
    required this.bands,
  });

  final double minDecibels;
  final double maxDecibels;
  final List<EqualizerBandInfo> bands;
}

/// Ecualizador del reproductor principal, igual para las dos plataformas —
/// la pantalla del Ecualizador habla con esto y no sabe si abajo está el
/// efecto nativo de Android o el filtro de mpv de desktop.
abstract class EqualizerController {
  bool get enabled;
  Future<void> setEnabled(bool enabled);
  Future<EqualizerParameters> get parameters;
  Future<void> setBandGain(int index, double gain);
}

/// iOS: el reproductor no trae ecualizador (la pantalla no se ofrece).
class UnavailableEqualizerController implements EqualizerController {
  const UnavailableEqualizerController();

  @override
  bool get enabled => false;

  @override
  Future<void> setEnabled(bool enabled) async {}

  @override
  Future<EqualizerParameters> get parameters =>
      Future.error(UnsupportedError('Sin ecualizador en este dispositivo'));

  @override
  Future<void> setBandGain(int index, double gain) async {}
}

/// Android: el efecto Equalizer nativo que trae just_audio.
class AndroidEqualizerController implements EqualizerController {
  AndroidEqualizerController(this._equalizer);

  final AndroidEqualizer _equalizer;

  @override
  bool get enabled => _equalizer.enabled;

  @override
  Future<void> setEnabled(bool enabled) => _equalizer.setEnabled(enabled);

  @override
  Future<EqualizerParameters> get parameters async {
    final params = await _equalizer.parameters;
    return EqualizerParameters(
      minDecibels: params.minDecibels,
      maxDecibels: params.maxDecibels,
      bands: [
        for (final band in params.bands)
          EqualizerBandInfo(
            index: band.index,
            centerFrequency: band.centerFrequency,
            gain: band.gain,
          ),
      ],
    );
  }

  @override
  Future<void> setBandGain(int index, double gain) async {
    final params = await _equalizer.parameters;
    for (final band in params.bands) {
      if (band.index == index) await band.setGain(gain);
    }
  }
}
