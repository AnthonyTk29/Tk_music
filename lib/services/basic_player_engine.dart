/// Operaciones del reproductor mínimo, sin atarlo a just_audio ni a media_kit.
abstract class BasicPlayerEngine {
  Future<void> setFilePath(String path);
  Future<void> setUrl(Uri url);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);
  bool get playing;
  bool get buffering;
  Duration get position;
  Stream<Duration> get positionStream;
  Duration? get duration;
  double get speed;
  Stream<void> get completed;
  Future<void> dispose();
}
