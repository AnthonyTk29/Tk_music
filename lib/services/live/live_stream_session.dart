import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/domain/live/floating_bubble_state.dart';
import 'package:tk_music/domain/live/jitter_buffer.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/domain/live/live_delay.dart';
import 'package:tk_music/domain/live/live_device.dart';
import 'package:tk_music/domain/live/live_packet.dart';
import 'package:tk_music/domain/live/live_protocol.dart';
import 'package:tk_music/domain/live/silence_detector.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/floating_mode_settings.dart';
import 'package:tk_music/services/party_sync_engine.dart';

import 'live_audio_io.dart';
import 'pcm_frames.dart';

/// Sesión de audio en vivo encima de una sesión de "Sincronizar".
///
/// Reusa la conexión, la lista de invitados y el ajuste de latencia. El
/// audio solo sale hacia los dispositivos que el usuario dejó prendidos y
/// que anunciaron el protocolo de vivo.
class LiveStreamSession extends ChangeNotifier {
  LiveStreamSession({
    required this.engine,
    required SystemAudioCapture capture,
    required LiveAudioSink sink,
    required FloatingOverlay overlay,
    this.localName = 'Este dispositivo',
  })  : _capture = capture,
        _sink = sink,
        _overlay = overlay {
    engine.onLiveFrame = _onLiveFrame;
    engine.onLiveControl = _onLiveControl;
    engine.addListener(_onEngine);
    _overlaySub = _overlay.actions.listen(_onOverlayAction);
    FloatingModeSettings.instance.addListener(_onModeChanged);
    unawaited(_announce());
  }

  final PartySyncEngine engine;
  final String localName;
  final SystemAudioCapture _capture;
  final LiveAudioSink _sink;
  final FloatingOverlay _overlay;

  final bubble = FloatingBubbleState();
  final selection = LiveDeviceSelection();
  final jitter = JitterBuffer();
  final silence = SilenceDetector();

  String? statusMessage;
  String? captureError;
  bool silenceWarning = false;

  StreamSubscription<OverlayAction>? _overlaySub;
  StreamSubscription<Uint8List>? _captureSub;
  Timer? _playTimer;
  PcmFramer? _framer;
  LiveAudioFormat? _wireFormat;
  String? _outgoingStreamId;
  String? _incomingStreamId;
  String? _incomingFrom;
  int _sequence = 0;
  int _captureMs = 0;
  bool _playingLive = false;
  bool _disposed = false;
  final Set<String> _livePeers = {};
  List<({String id, String name, bool live})> _roster = const [];

  bool get transmitting => _outgoingStreamId != null;
  bool get receiving => _incomingStreamId != null;

  LiveDelayEstimate get delayEstimate => engine.isWifi
      ? LiveDelayEstimate.wifi(buffer: jitter)
      : LiveDelayEstimate.bluetooth(buffer: jitter);

  String get sourceLabel =>
      engine.transportLabel == 'Bluetooth' ? 'Sonido del teléfono' : _sourceForPlatform();

  String _sourceForPlatform() {
    // El texto del panel: en la PC la fuente es el sonido de la PC.
    return defaultTargetPlatform == TargetPlatform.windows
        ? 'Sonido de la PC'
        : 'Sonido del teléfono';
  }

  Future<void> setMode(bool enabled) async {
    await FloatingModeSettings.instance.setEnabled(enabled);
    if (!enabled) {
      await stopTransmit();
      bubble.setMode(false);
      await _overlay.hide();
    } else {
      bubble.setMode(true);
      final permission = await _overlay.permission();
      if (permission != OverlayPermission.granted) {
        await _overlay.requestPermission();
        statusMessage =
            'Para ver la burbuja encima de otras apps, permití "Mostrar sobre otras apps".';
      }
      await _refreshOverlay();
    }
    notifyListeners();
  }

  /// Arrastrar la burbuja a la X: oculta y apaga el modo.
  Future<void> dismissByDrag() async {
    if (!bubble.dismissByDrag()) return;
    await stopTransmit();
    await FloatingModeSettings.instance.setEnabled(false);
    await _overlay.hide();
    notifyListeners();
  }

  Future<void> openPanel() async {
    bubble.openPanel();
    await _refreshDevices();
    await _refreshOverlay();
    notifyListeners();
  }

  Future<void> closePanel() async {
    bubble.closePanel();
    await _refreshOverlay();
    notifyListeners();
  }

  Future<void> setDeviceEnabled(String id, bool enabled) async {
    selection.setEnabled(id, enabled);
    await _publishTargets();
    await _refreshOverlay();
    notifyListeners();
  }

  Future<void> setDeviceVolume(String id, int volume) async {
    selection.setVolume(id, volume);
    final streamId = _outgoingStreamId;
    if (streamId != null) {
      await _sendControl(id, LiveProtocol.volumeMessage(
        streamId: streamId,
        volume: selection[id]?.volume ?? volume,
      ));
    }
    await _refreshOverlay();
    notifyListeners();
  }

  /// Empieza a capturar y mandar. Pide consentimiento en la plataforma
  /// (Android muestra el diálogo de captura de pantalla).
  Future<void> startTransmit() async {
    if (transmitting) return;
    captureError = null;
    silenceWarning = false;
    silence.reset();
    await _refreshDevices();
    if (selection.receivingCount == 0) {
      statusMessage = selection.connectedCount == 0
          ? 'No hay otros dispositivos conectados.'
          : 'Elegí al menos un dispositivo que pueda recibir el vivo.';
      notifyListeners();
      await _refreshOverlay();
      return;
    }

    final started = await _capture.start();
    if (!started.ok) {
      captureError = started.error;
      statusMessage = started.error;
      notifyListeners();
      await _refreshOverlay();
      return;
    }

    final input = started.format!;
    final wire = LiveAudioFormat.forTransport(engine.transportLabel);
    _wireFormat = wire;
    _framer = PcmFramer(input: input, output: wire);
    _sequence = 0;
    _captureMs = 0;
    final streamId =
        'live-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    _outgoingStreamId = streamId;

    final targets = selection.receiverIds.toList();
    final start = LiveProtocol.startMessage(
      streamId: streamId,
      format: wire,
      targetIds: _targetIdsForWire(targets),
    );
    await _broadcastLive(start, targets);
    for (final id in targets) {
      await _sendControl(id, LiveProtocol.volumeMessage(
        streamId: streamId,
        volume: selection[id]?.volume ?? 80,
      ));
    }

    _captureSub = _capture.chunks.listen(_onCaptured, onError: (Object error) {
      captureError = 'Se cortó la captura del sonido.';
      unawaited(stopTransmit());
    });
    bubble.startTransmitting();
    statusMessage = null;
    notifyListeners();
    await _refreshOverlay();
  }

  Future<void> stopTransmit() async {
    final streamId = _outgoingStreamId;
    _outgoingStreamId = null;
    await _captureSub?.cancel();
    _captureSub = null;
    _framer?.reset();
    _framer = null;
    await _capture.stop();
    if (streamId != null) {
      await _broadcastLive(
        LiveProtocol.stopMessage(streamId),
        selection.devices.map((device) => device.id).toList(),
      );
    }
    bubble.stopTransmitting();
    if (!_disposed) notifyListeners();
    await _refreshOverlay();
  }

  void _onCaptured(Uint8List chunk) {
    final framer = _framer;
    final format = _wireFormat;
    final streamId = _outgoingStreamId;
    if (framer == null || format == null || streamId == null) return;
    for (final pcm in framer.add(chunk)) {
      if (silence.addPcm(pcm, frameMs: LiveAudioFormat.frameMs)) {
        silenceWarning = true;
        statusMessage =
            'No llega sonido. Algunas apps no dejan capturar lo que reproducen.';
        notifyListeners();
        unawaited(_refreshOverlay());
      } else if (silenceWarning && !silence.isSilent) {
        silenceWarning = false;
        statusMessage = null;
        notifyListeners();
      }
      final packet = LivePacket(
        sequence: _sequence++,
        captureMs: _captureMs,
        sampleRate: format.sampleRate,
        channels: format.channels,
        pcm: pcm,
      ).encode();
      _captureMs += LiveAudioFormat.frameMs;
      unawaited(_sendPackets(packet));
    }
  }

  Future<void> _sendPackets(Uint8List packet) async {
    final targets = selection.receiverIds;
    if (engine.isHost) {
      for (final id in targets) {
        if (!_livePeers.contains(id)) continue;
        await engine.sendLivePacketTo(id, packet);
      }
      return;
    }
    // El invitado solo habla con el anfitrión. Él reproduce si está
    // elegido y reenvía al resto de los elegidos.
    final host = engine.hostAddress;
    if (host != null) await engine.sendLivePacketTo(host, packet);
  }

  void _onLiveFrame(LiveFrameEvent event) {
    final packet = LivePacket.tryDecode(event.packet);
    if (packet == null) return;

    // Anfitrión: si el vivo lo manda un invitado, reenviar a los otros
    // elegidos. El anfitrión reproduce solo si él está en la lista.
    if (engine.isHost &&
        _incomingFrom != null &&
        event.address == _incomingFrom &&
        _incomingStreamId != null) {
      unawaited(_relay(packet.encode(), except: event.address));
    }

    if (_incomingStreamId == null) return;
    if (engine.isHost && _incomingFrom != null && event.address != _incomingFrom) {
      return;
    }
    jitter.push(packet);
  }

  Future<void> _relay(Uint8List packet, {required String except}) async {
    for (final id in _relayTargets) {
      if (id == except || id == 'host') continue;
      await engine.sendLivePacketTo(id, packet);
    }
  }

  List<String> _relayTargets = const [];

  void _onLiveControl(Map<String, dynamic> message, String from) {
    switch (message['type']) {
      case LiveProtocol.caps:
        final version = LiveProtocol.parseCapsVersion(message);
        if (version != null) {
          _livePeers.add(from);
          engine.liveVersions[from] = version;
          unawaited(_refreshDevices());
          if (engine.isHost) unawaited(_sendRoster());
        }
      case LiveProtocol.roster:
        final roster = LiveProtocol.parseRoster(message);
        if (roster != null) {
          _roster = roster;
          unawaited(_refreshDevices());
        }
      case LiveProtocol.start:
        unawaited(_onStart(message, from));
      case LiveProtocol.stop:
        final streamId = LiveProtocol.parseStopId(message);
        if (streamId != null && streamId == _incomingStreamId) {
          unawaited(_stopReceiving());
        }
      case LiveProtocol.targets:
        final streamId = message['streamId'] as String?;
        if (streamId != null && streamId == _incomingStreamId) {
          final targets = (message['targets'] as List? ?? const [])
              .whereType<String>()
              .toList();
          _relayTargets = targets;
          final forMe = engine.isGuest || targets.contains('host');
          if (!forMe) {
            unawaited(_pausePlayback());
          } else if (!_playingLive) {
            unawaited(_resumePlayback());
          }
        }
      case LiveProtocol.volume:
        final to = message['to'] as String?;
        if (engine.isHost && to != null && to != 'host') {
          unawaited(engine.sendControlToGuest(to, {
            'type': LiveProtocol.volume,
            'streamId': message['streamId'],
            'volume': message['volume'],
          }));
          return;
        }
        final streamId = message['streamId'] as String?;
        final volume = (message['volume'] as num?)?.toInt();
        if (streamId != null &&
            streamId == _incomingStreamId &&
            volume != null) {
          unawaited(_sink.setVolume(volume.clamp(0, 100) / 100));
        }
    }
  }

  Future<void> _onStart(Map<String, dynamic> message, String from) async {
    final start = LiveProtocol.parseStart(message);
    if (start == null) return;
    // Un vivo nuevo reemplaza al anterior.
    if (_incomingStreamId != null) await _stopReceiving();
    _incomingStreamId = start.streamId;
    _incomingFrom = from;
    _relayTargets = start.targetIds;
    _wireFormat = start.format;
    jitter.reset();

    // Al invitado solo le llega el start si el anfitrión lo eligió (o se
    // lo reenvió). El anfitrión reproduce solo si él está en la lista.
    final forMe = engine.isGuest || start.targetIds.contains('host');
    if (engine.isHost) {
      unawaited(_relayStart(start, from));
    }
    if (!forMe) {
      notifyListeners();
      return;
    }
    await _beginPlayback(start.format);
  }

  Future<void> _relayStart(LiveStart start, String from) async {
    for (final guest in engine.guests) {
      if (guest.address == from) continue;
      if (!_livePeers.contains(guest.address)) continue;
      if (!start.targetIds.contains(guest.address)) continue;
      await engine.sendControlToGuest(guest.address, LiveProtocol.startMessage(
        streamId: start.streamId,
        format: start.format,
        targetIds: start.targetIds,
      ));
    }
  }

  Future<void> _beginPlayback(LiveAudioFormat format) async {
    // El ajuste fino de este equipo también corre el vivo: un parlante
    // Bluetooth atrasa, y latencyMs positivo adelanta el archivo. Acá se
    // atrasa el arranque lo mismo, para que el vivo salga junto.
    final latency = math.max(0, engine.latencyMs);
    if (latency > 0) {
      await Future<void>.delayed(Duration(milliseconds: latency));
    }
    if (_incomingStreamId == null) return;
    await _sink.start(format);
    _playingLive = true;
    _playTimer?.cancel();
    _playTimer = Timer.periodic(
      const Duration(milliseconds: LiveAudioFormat.frameMs),
      (_) => _drainJitter(format),
    );
    statusMessage = 'Recibiendo sonido en vivo';
    notifyListeners();
  }

  void _drainJitter(LiveAudioFormat format) {
    final pull = jitter.pull();
    switch (pull.kind) {
      case JitterPullKind.waiting:
        return;
      case JitterPullKind.ready:
        // El vivo respeta el lado elegido para este dispositivo. Por
        // Bluetooth viaja en mono: ahí no hay lados que separar.
        unawaited(_sink.write(format.channels == 2
            ? keepStereoSide(pull.pcm!, engine.channels)
            : pull.pcm!));
      case JitterPullKind.missing:
        unawaited(_sink.write(silentPacket(format)));
    }
  }

  Future<void> _pausePlayback() async {
    _playTimer?.cancel();
    _playTimer = null;
    _playingLive = false;
    await _sink.stop();
  }

  Future<void> _resumePlayback() async {
    final format = _wireFormat;
    if (format == null || _incomingStreamId == null) return;
    await _beginPlayback(format);
  }

  Future<void> _stopReceiving() async {
    _incomingStreamId = null;
    _incomingFrom = null;
    _relayTargets = const [];
    _playTimer?.cancel();
    _playTimer = null;
    jitter.reset();
    _playingLive = false;
    await _sink.stop();
    if (statusMessage == 'Recibiendo sonido en vivo') statusMessage = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> _announce() async {
    final message = LiveProtocol.capsMessage(name: localName);
    if (engine.isHost) {
      for (final guest in engine.guests) {
        await engine.sendControlToGuest(guest.address, message);
      }
    } else if (engine.hostAddress != null) {
      await engine.sendLiveControlTo(engine.hostAddress!, message);
    }
  }

  Future<void> _sendRoster() async {
    if (!engine.isHost) return;
    final devices = <({String id, String name, bool live})>[
      (id: 'host', name: localName, live: true),
      for (final guest in engine.guests)
        (
          id: guest.address,
          name: guest.name,
          live: _livePeers.contains(guest.address),
        ),
    ];
    for (final guest in engine.guests) {
      final mine = [
        for (final device in devices)
          if (device.id != guest.address) device,
      ];
      await engine.sendControlToGuest(
          guest.address, LiveProtocol.rosterMessage(mine));
    }
  }

  Future<void> _refreshDevices() async {
    final connected = <LiveDevice>[];
    if (engine.isHost) {
      for (final guest in engine.guests) {
        connected.add(LiveDevice(
          id: guest.address,
          name: guest.name,
          supportsLive: _livePeers.contains(guest.address),
        ));
      }
    } else {
      if (_roster.isEmpty && engine.hostAddress != null) {
        connected.add(LiveDevice(
          id: 'host',
          name: engine.hostName ?? 'Anfitrión',
          supportsLive: _livePeers.contains(engine.hostAddress),
        ));
      } else {
        for (final device in _roster) {
          connected.add(LiveDevice(
            id: device.id,
            name: device.name,
            supportsLive: device.live,
          ));
        }
      }
    }
    selection.syncConnected(connected);
    if (!_disposed) notifyListeners();
  }

  int _seenGuests = -1;
  PartySyncStatus? _seenStatus;

  void _onEngine() {
    if (engine.status == PartySyncStatus.idle) {
      unawaited(stopTransmit());
      unawaited(_stopReceiving());
      _seenGuests = -1;
      _seenStatus = engine.status;
      unawaited(_refreshOverlay());
      return;
    }
    final guests = engine.connectedGuestCount;
    if (guests != _seenGuests || engine.status != _seenStatus) {
      _seenGuests = guests;
      _seenStatus = engine.status;
      unawaited(_announce());
      unawaited(_refreshDevices());
      if (engine.isHost) unawaited(_sendRoster());
      unawaited(_refreshOverlay());
    }
  }

  void _onModeChanged() {
    final enabled = FloatingModeSettings.instance.enabled;
    if (enabled == bubble.modeEnabled) return;
    unawaited(setMode(enabled));
  }

  Future<void> _publishTargets() async {
    final streamId = _outgoingStreamId;
    if (streamId == null) return;
    final targets = selection.receiverIds.toList();
    final message = LiveProtocol.targetsMessage(
      streamId: streamId,
      targetIds: _targetIdsForWire(targets),
    );
    if (engine.isHost) {
      for (final device in selection.devices) {
        if (!device.connected || !device.supportsLive) continue;
        if (device.receivesLive) {
          await engine.sendControlToGuest(device.id, message);
        } else {
          await engine.sendControlToGuest(
              device.id, LiveProtocol.stopMessage(streamId));
        }
      }
      return;
    }
    await _broadcastLive(message, targets);
  }

  /// En el cable, el anfitrión se llama `host` para que el invitado lo
  /// reconozca. Las direcciones de los invitados quedan igual.
  List<String> _targetIdsForWire(List<String> targets) {
    if (engine.isHost) return targets;
    return [
      for (final id in targets) id,
    ];
  }

  Future<void> _broadcastLive(
      Map<String, dynamic> message, List<String> ids) async {
    if (engine.isHost) {
      for (final id in ids) {
        if (id == 'host') continue;
        await engine.sendControlToGuest(id, message);
      }
      return;
    }
    final host = engine.hostAddress;
    if (host != null) await engine.sendLiveControlTo(host, message);
  }

  Future<void> _sendControl(String id, Map<String, dynamic> message) async {
    if (engine.isHost) {
      await engine.sendControlToGuest(id, message);
      return;
    }
    final host = engine.hostAddress;
    if (host == null) return;
    // El volumen de un invitado hacia otro pasa por el anfitrión.
    await engine.sendLiveControlTo(host, {
      ...message,
      'to': id,
    });
  }

  Future<void> _refreshOverlay() async {
    if (!bubble.visible) {
      await _overlay.hide();
      return;
    }
    final permission = await _overlay.permission();
    if (permission != OverlayPermission.granted) return;
    await _overlay.show(OverlaySnapshot(
      transmitting: transmitting,
      panelOpen: bubble.panelOpen,
      receivingCount: selection.receivingCount,
      sourceLabel: sourceLabel,
      devices: [
        for (final device in selection.devices)
          OverlayDevice(
            id: device.id,
            name: device.name,
            enabled: device.enabled,
            volume: device.volume,
            supportsLive: device.supportsLive,
            connected: device.connected,
          ),
      ],
      status: statusMessage ??
          (selection.connectedCount == 0
              ? 'Conectá otros dispositivos en Sincronizar.'
              : ''),
      canTransmit: selection.receivingCount > 0,
    ));
  }

  void _onOverlayAction(OverlayAction action) {
    switch (action.type) {
      case 'tap':
        if (bubble.panelOpen) {
          unawaited(closePanel());
        } else {
          unawaited(openPanel());
        }
      case 'closePanel':
        unawaited(closePanel());
      case 'toggle':
        final id = action.payload['id'] as String?;
        final enabled = action.payload['enabled'] == true;
        if (id != null) unawaited(setDeviceEnabled(id, enabled));
      case 'volume':
        final id = action.payload['id'] as String?;
        final volume = (action.payload['volume'] as num?)?.toInt();
        if (id != null && volume != null) unawaited(setDeviceVolume(id, volume));
      case 'transmit':
        if (transmitting) {
          unawaited(stopTransmit());
        } else {
          unawaited(startTransmit());
        }
      case 'stop':
        unawaited(stopTransmit());
      case 'dismiss':
        unawaited(dismissByDrag());
      case 'hide':
        unawaited(setMode(false));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    engine.onLiveFrame = null;
    engine.onLiveControl = null;
    engine.removeListener(_onEngine);
    _overlaySub?.cancel();
    _captureSub?.cancel();
    _playTimer?.cancel();
    FloatingModeSettings.instance.removeListener(_onModeChanged);
    unawaited(_capture.stop());
    unawaited(_sink.stop());
    unawaited(_overlay.hide());
    super.dispose();
  }
}
