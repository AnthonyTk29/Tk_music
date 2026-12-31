import 'dart:typed_data';

import 'package:tk_music/domain/live/live_audio_format.dart';

/// Captura lo que el equipo está reproduciendo. Nunca el micrófono.
abstract class SystemAudioCapture {
  /// Arranca y devuelve el formato real, o un error en español.
  Future<CaptureStart> start();

  /// Bloques PCM s16le del tamaño que vaya entregando el sistema.
  Stream<Uint8List> get chunks;

  Future<void> stop();
}

class CaptureStart {
  const CaptureStart.ok(this.format) : error = null;
  const CaptureStart.fail(this.error) : format = null;

  final LiveAudioFormat? format;
  final String? error;

  bool get ok => format != null;
}

/// Reproduce el audio en vivo con poca demora.
abstract class LiveAudioSink {
  Future<void> start(LiveAudioFormat format);
  Future<void> write(Uint8List pcm);
  Future<void> setVolume(double volume);
  Future<void> stop();

  /// Latencia de salida que informa la plataforma. `null` si no se puede medir.
  Future<int?> readOutputLatencyMs() async => null;

  /// Cuadros ya presentados por el parlante. `null` si no se puede medir.
  Future<int?> readPresentedFrames() async => null;

  /// Marca emparejada del parlante. `null` si la plataforma no la entrega.
  Future<PlayTiming?> readTiming() async => null;
}

/// Posición y hora del cuadro que está sonando.
class PlayTiming {
  const PlayTiming({
    required this.framePosition,
    required this.sampleRate,
    required this.confident,
    this.outputLatencyMs,
    this.stampNs,
    this.monoNs,
    this.wallMs,
  });

  final int framePosition;
  final int sampleRate;

  /// `true` solo si la posición viene del reloj de presentación.
  final bool confident;
  final int? outputLatencyMs;
  final int? stampNs;
  final int? monoNs;
  final int? wallMs;
}

/// Burbuja encima de otras apps. La implementación es nativa.
abstract class FloatingOverlay {
  Stream<OverlayAction> get actions;

  Future<OverlayPermission> permission();
  Future<void> requestPermission();
  Future<void> show(OverlaySnapshot snapshot);
  Future<void> hide();

  /// Pide lo necesario para que la burbuja siga visible al minimizar
  /// o al quitar la app de recientes (servicio y notificación).
  Future<void> prepareToStayVisible() async {}
}

enum OverlayPermission { granted, denied, unavailable }

class OverlayAction {
  const OverlayAction(this.type, [this.payload = const {}]);
  final String type;
  final Map<String, Object?> payload;
}

/// Lo que la burbuja nativa tiene que dibujar.
class OverlaySnapshot {
  const OverlaySnapshot({
    required this.transmitting,
    required this.panelOpen,
    required this.receivingCount,
    required this.sourceLabel,
    required this.devices,
    required this.status,
    required this.canTransmit,
    this.showConnect = false,
    this.transportLabel = '',
    this.receivingFrom,
    this.receiveLevel = 0,
    this.listenText = '',
    this.listening = false,
    this.showSync = false,
    this.autoSync = true,
  });

  final bool transmitting;
  final bool panelOpen;
  final int receivingCount;
  final String sourceLabel;
  final List<OverlayDevice> devices;
  final String status;
  final bool canTransmit;

  /// Sin dispositivos: el panel muestra "Conectar dispositivos".
  final bool showConnect;

  /// Bluetooth o Wi-Fi. Vacío si todavía no hay enlace.
  final String transportLabel;

  /// En el receptor: de quién llega el sonido.
  final String? receivingFrom;

  /// Nivel 0–100 del sonido que está llegando.
  final int receiveLevel;

  /// Texto del receptor, por ejemplo "Escuchando la transmisión de Sala".
  final String listenText;
  final bool listening;

  /// Controles de sincronía: solo en quien transmite.
  final bool showSync;
  final bool autoSync;
}

class OverlayDevice {
  const OverlayDevice({
    required this.id,
    required this.name,
    required this.enabled,
    required this.volume,
    required this.supportsLive,
    required this.connected,
    this.switchEnabled = true,
    this.receiveLabel = '',
    this.delayMs = 0,
    this.syncLabel = '',
    this.channels,
    this.showChannels = false,
  });

  final String id;
  final String name;
  final bool enabled;
  final int volume;
  final bool supportsLive;
  final bool connected;
  final bool switchEnabled;
  final String receiveLabel;
  final int delayMs;
  final String syncLabel;

  /// both, left o right. `null` si ese equipo no puede separar los lados.
  final String? channels;
  final bool showChannels;
}

/// Captura que no hace nada: Linux/macOS, tests, o un equipo sin soporte.
class UnavailableCapture implements SystemAudioCapture {
  UnavailableCapture(this.reason);
  final String reason;

  @override
  Stream<Uint8List> get chunks => const Stream.empty();

  @override
  Future<CaptureStart> start() async => CaptureStart.fail(reason);

  @override
  Future<void> stop() async {}
}

class SilentSink implements LiveAudioSink {
  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> start(LiveAudioFormat format) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> write(Uint8List pcm) async {}

  @override
  Future<int?> readOutputLatencyMs() async => null;

  @override
  Future<int?> readPresentedFrames() async => null;

  @override
  Future<PlayTiming?> readTiming() async => null;
}

class NoOverlay implements FloatingOverlay {
  @override
  Stream<OverlayAction> get actions => const Stream.empty();

  @override
  Future<void> hide() async {}

  @override
  Future<OverlayPermission> permission() async => OverlayPermission.unavailable;

  @override
  Future<void> requestPermission() async {}

  @override
  Future<void> show(OverlaySnapshot snapshot) async {}

  @override
  Future<void> prepareToStayVisible() async {}
}
