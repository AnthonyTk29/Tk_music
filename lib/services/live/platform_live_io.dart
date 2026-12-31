import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:tk_music/domain/live/live_audio_format.dart';

import 'live_audio_io.dart';

/// Implementación por canal nativo. En Windows el canal existe; en Android
/// se registra en el commit de Android. Si el canal no está, la captura
/// avisa y no se cae la app.
class ChannelLiveIo {
  ChannelLiveIo();

  static const _methods = MethodChannel('tk_music/floating_live');
  static const _events = EventChannel('tk_music/floating_live/events');

  late final SystemAudioCapture capture = _ChannelCapture(_methods);
  late final LiveAudioSink sink = _ChannelSink(_methods);
  late final FloatingOverlay overlay = _ChannelOverlay(_methods, _events);
}

class _ChannelCapture implements SystemAudioCapture {
  _ChannelCapture(this._channel);
  final MethodChannel _channel;
  final _chunks = StreamController<Uint8List>.broadcast();
  Timer? _poll;
  bool _running = false;

  @override
  Stream<Uint8List> get chunks => _chunks.stream;

  @override
  Future<CaptureStart> start() async {
    try {
      final raw = await _channel.invokeMethod<Map>('captureStart');
      final map = Map<String, dynamic>.from(raw ?? const {});
      final rate = (map['sampleRate'] as num?)?.toInt() ?? 48000;
      final channels = (map['channels'] as num?)?.toInt() ?? 2;
      _running = true;
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(milliseconds: 20), (_) async {
        if (!_running) return;
        try {
          final bytes = await _channel.invokeMethod<Uint8List>('capturePoll');
          if (bytes != null && bytes.isNotEmpty && !_chunks.isClosed) {
            _chunks.add(bytes);
          }
        } catch (_) {}
      });
      return CaptureStart.ok(LiveAudioFormat(sampleRate: rate, channels: channels));
    } on MissingPluginException {
      return CaptureStart.fail(_missingMessage());
    } on PlatformException catch (e) {
      return CaptureStart.fail(e.message ?? 'No se pudo capturar el sonido.');
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    _poll?.cancel();
    _poll = null;
    try {
      await _channel.invokeMethod('captureStop');
    } catch (_) {}
  }

  String _missingMessage() {
    if (Platform.isAndroid) {
      return 'Este teléfono todavía no tiene la captura de sonido. Hace falta Android 10 o superior.';
    }
    return 'La captura del sonido de la PC no está disponible en este equipo.';
  }
}

class _ChannelSink implements LiveAudioSink {
  _ChannelSink(this._channel);
  final MethodChannel _channel;

  @override
  Future<void> start(LiveAudioFormat format) async {
    try {
      await _channel.invokeMethod('playStart', {
        'sampleRate': format.sampleRate,
        'channels': format.channels,
      });
    } catch (_) {}
  }

  @override
  Future<void> write(Uint8List pcm) async {
    try {
      await _channel.invokeMethod('playWrite', {'pcm': pcm});
    } catch (_) {}
  }

  @override
  Future<void> setVolume(double volume) async {
    try {
      await _channel.invokeMethod('playVolume', {'volume': volume});
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod('playStop');
    } catch (_) {}
  }

  @override
  Future<int?> readOutputLatencyMs() async {
    try {
      final raw = await _channel.invokeMethod<Map>('playTiming');
      return (raw?['outputLatencyMs'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int?> readPresentedFrames() async {
    final timing = await readTiming();
    return timing?.framePosition;
  }

  @override
  Future<PlayTiming?> readTiming() async {
    try {
      final raw = await _channel.invokeMethod<Map>('playTiming');
      if (raw == null) return null;
      final frames = (raw['presentedFrames'] as num?)?.toInt();
      final rate = (raw['sampleRate'] as num?)?.toInt();
      if (frames == null || rate == null) return null;
      return PlayTiming(
        framePosition: frames,
        sampleRate: rate,
        confident: raw['confident'] == true,
        outputLatencyMs: (raw['outputLatencyMs'] as num?)?.toInt(),
        stampNs: (raw['stampNs'] as num?)?.toInt(),
        monoNs: (raw['monoNs'] as num?)?.toInt(),
        wallMs: (raw['wallMs'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

class _ChannelOverlay implements FloatingOverlay {
  _ChannelOverlay(this._channel, this._events);
  final MethodChannel _channel;
  final EventChannel _events;

  @override
  Stream<OverlayAction> get actions => _events.receiveBroadcastStream().map((raw) {
        final map = Map<String, dynamic>.from(raw as Map);
        final type = map.remove('type') as String? ?? '';
        return OverlayAction(type, map);
      });

  @override
  Future<OverlayPermission> permission() async {
    try {
      final value = await _channel.invokeMethod<String>('overlayPermission');
      return switch (value) {
        'granted' => OverlayPermission.granted,
        'denied' => OverlayPermission.denied,
        _ => OverlayPermission.unavailable,
      };
    } catch (_) {
      return OverlayPermission.unavailable;
    }
  }

  @override
  Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod('overlayRequest');
    } catch (_) {}
  }

  @override
  Future<void> show(OverlaySnapshot snapshot) async {
    try {
      await _channel.invokeMethod('overlayShow', {
        'transmitting': snapshot.transmitting,
        'panelOpen': snapshot.panelOpen,
        'receivingCount': snapshot.receivingCount,
        'sourceLabel': snapshot.sourceLabel,
        'status': snapshot.status,
        'canTransmit': snapshot.canTransmit,
        'showConnect': snapshot.showConnect,
        'transportLabel': snapshot.transportLabel,
        'receivingFrom': snapshot.receivingFrom,
        'receiveLevel': snapshot.receiveLevel,
        'listenText': snapshot.listenText,
        'listening': snapshot.listening,
        'showSync': snapshot.showSync,
        'autoSync': snapshot.autoSync,
        'devices': [
          for (final device in snapshot.devices)
            {
              'id': device.id,
              'name': device.name,
              'enabled': device.enabled,
              'volume': device.volume,
              'supportsLive': device.supportsLive,
              'connected': device.connected,
              'switchEnabled': device.switchEnabled,
              'receiveLabel': device.receiveLabel,
              'delayMs': device.delayMs,
              'syncLabel': device.syncLabel,
              'channels': device.channels,
              'showChannels': device.showChannels,
            },
        ],
      });
    } catch (_) {}
  }

  @override
  Future<void> hide() async {
    try {
      await _channel.invokeMethod('overlayHide');
    } catch (_) {}
  }

  @override
  Future<void> prepareToStayVisible() async {
    try {
      await _channel.invokeMethod('overlayKeepAlive');
    } catch (_) {}
  }
}

/// Elige la captura, la reproducción y la burbuja de esta plataforma.
({SystemAudioCapture capture, LiveAudioSink sink, FloatingOverlay overlay})
    createLiveIo() {
  if (Platform.isWindows || Platform.isAndroid) {
    final io = ChannelLiveIo();
    return (capture: io.capture, sink: io.sink, overlay: io.overlay);
  }
  return (
    capture: UnavailableCapture(
        'El modo flotante está disponible en Android y Windows.'),
    sink: SilentSink(),
    overlay: NoOverlay(),
  );
}
