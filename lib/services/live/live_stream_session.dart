import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:tk_music/domain/live/floating_bubble_state.dart';
import 'package:tk_music/domain/live/jitter_buffer.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/domain/live/live_delay.dart';
import 'package:tk_music/domain/live/live_device.dart';
import 'package:tk_music/domain/live/live_packet.dart';
import 'package:tk_music/domain/live/live_protocol.dart';
import 'package:tk_music/domain/live/silence_detector.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/live/live_link.dart';

import 'live_audio_io.dart';
import 'pcm_frames.dart';

/// Lo que la burbuja necesita de una sesión de vivo, sin conocer el motor.
abstract class BubbleLiveSession extends ChangeNotifier {
  LiveDeviceSelection get selection;
  bool get transmitting;
  String? get statusMessage;
  String get sourceLabel;

  Future<void> refreshDevices();
  Future<void> setDeviceEnabled(String id, bool enabled);
  Future<void> setDeviceVolume(String id, int volume);
  Future<void> startTransmit();
  Future<void> stopTransmit();
}

/// Sesión de audio en vivo encima del enlace de Transmitir sonido.
///
/// El audio solo sale hacia los dispositivos que el usuario dejó prendidos
/// y que anunciaron el protocolo de vivo.
class LiveStreamSession extends BubbleLiveSession {
  LiveStreamSession({
    required this.link,
    required SystemAudioCapture capture,
    required LiveAudioSink sink,
    this.localName = 'Este dispositivo',
  })  : _capture = capture,
        _sink = sink {
    link.onLiveFrame = _onLiveFrame;
    link.onLiveControl = _onLiveControl;
    link.addListener(_onEngine);
    unawaited(_announce());
  }

  final LiveLink link;
  final String localName;
  final SystemAudioCapture _capture;
  final LiveAudioSink _sink;

  final bubble = FloatingBubbleState();
  @override
  final selection = LiveDeviceSelection();
  final jitter = JitterBuffer();
  final silence = SilenceDetector();

  @override
  String? statusMessage;
  String? captureError;
  bool silenceWarning = false;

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

  @override
  bool get transmitting => _outgoingStreamId != null;
  bool get receiving => _incomingStreamId != null;

  LiveDelayEstimate get delayEstimate => link.isWifi
      ? LiveDelayEstimate.wifi(buffer: jitter)
      : LiveDelayEstimate.bluetooth(buffer: jitter);

  @override
  String get sourceLabel =>
      link.transportLabel == 'Bluetooth' ? 'Sonido del teléfono' : _sourceForPlatform();

  String _sourceForPlatform() {
    // El texto del panel: en la PC la fuente es el sonido de la PC.
    return defaultTargetPlatform == TargetPlatform.windows
        ? 'Sonido de la PC'
        : 'Sonido del teléfono';
  }

  Future<void> openPanel() async {
    bubble.openPanel();
    await _refreshDevices();
    notifyListeners();
  }

  Future<void> closePanel() async {
    bubble.closePanel();
    notifyListeners();
  }

  @override
  Future<void> setDeviceEnabled(String id, bool enabled) async {
    selection.setEnabled(id, enabled);
    await _publishTargets();
    notifyListeners();
  }

  @override
  Future<void> setDeviceVolume(String id, int volume) async {
    selection.setVolume(id, volume);
    final streamId = _outgoingStreamId;
    if (streamId != null) {
      await _sendControl(id, LiveProtocol.volumeMessage(
        streamId: streamId,
        volume: selection[id]?.volume ?? volume,
      ));
    }
    notifyListeners();
  }

  /// Empieza a capturar y mandar. Pide consentimiento en la plataforma
  /// (Android muestra el diálogo de captura de pantalla).
  @override
  Future<void> startTransmit() async {
    if (transmitting) return;
    captureError = null;
    silenceWarning = false;
    silence.reset();
    await _refreshDevices();
    if (selection.receivingCount == 0) {
      statusMessage = selection.connectedCount == 0
          ? 'No hay otros dispositivos conectados.'
          : 'Elige al menos un dispositivo que pueda recibir el vivo.';
      notifyListeners();
      return;
    }

    final started = await _capture.start();
    if (!started.ok) {
      captureError = started.error;
      statusMessage = started.error;
      notifyListeners();
      return;
    }

    final input = started.format!;
    final wire = LiveAudioFormat.forTransport(link.transportLabel);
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
  }

  @override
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
    if (link.isHost) {
      for (final id in targets) {
        if (!_livePeers.contains(id)) continue;
        await link.sendLivePacketTo(id, packet);
      }
      return;
    }
    // El invitado solo habla con el anfitrión. Él reproduce si está
    // elegido y reenvía al resto de los elegidos.
    final host = link.hostAddress;
    if (host != null) await link.sendLivePacketTo(host, packet);
  }

  void _onLiveFrame(LiveFrameEvent event) {
    final packet = LivePacket.tryDecode(event.packet);
    if (packet == null) return;

    // Anfitrión: si el vivo lo manda un invitado, reenviar a los otros
    // elegidos. El anfitrión reproduce solo si él está en la lista.
    if (link.isHost &&
        _incomingFrom != null &&
        event.address == _incomingFrom &&
        _incomingStreamId != null) {
      unawaited(_relay(packet.encode(), except: event.address));
    }

    if (_incomingStreamId == null) return;
    if (link.isHost && _incomingFrom != null && event.address != _incomingFrom) {
      return;
    }
    jitter.push(packet);
  }

  Future<void> _relay(Uint8List packet, {required String except}) async {
    for (final id in _relayTargets) {
      if (id == except || id == 'host') continue;
      await link.sendLivePacketTo(id, packet);
    }
  }

  List<String> _relayTargets = const [];

  void _onLiveControl(Map<String, dynamic> message, String from) {
    switch (message['type']) {
      case LiveProtocol.caps:
        final version = LiveProtocol.parseCapsVersion(message);
        if (version != null) {
          _livePeers.add(from);
          link.liveVersions[from] = version;
          unawaited(_refreshDevices());
          if (link.isHost) {
            unawaited(_sendRoster());
            unawaited(_offerLiveToLateGuest(from));
          }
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
          final forMe = link.isGuest || targets.contains('host');
          if (!forMe) {
            unawaited(_pausePlayback());
          } else if (!_playingLive) {
            unawaited(_resumePlayback());
          }
        }
      case LiveProtocol.volume:
        final to = message['to'] as String?;
        if (link.isHost && to != null && to != 'host') {
          unawaited(link.sendControlToGuest(to, {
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
    final forMe = link.isGuest || start.targetIds.contains('host');
    if (link.isHost) {
      unawaited(_relayStart(start, from));
    }
    if (!forMe) {
      notifyListeners();
      return;
    }
    await _beginPlayback(start.format);
  }

  Future<void> _relayStart(LiveStart start, String from) async {
    for (final guest in link.guests) {
      if (guest.address == from) continue;
      if (!_livePeers.contains(guest.address)) continue;
      if (!start.targetIds.contains(guest.address)) continue;
      await link.sendControlToGuest(guest.address, LiveProtocol.startMessage(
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
    final latency = math.max(0, link.latencyMs);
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
        unawaited(_sink.write(pull.pcm!));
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
    if (link.isHost) {
      for (final guest in link.guests) {
        await link.sendControlToGuest(guest.address, message);
      }
    } else if (link.hostAddress != null) {
      await link.sendLiveControlTo(link.hostAddress!, message);
    }
  }

  Future<void> _sendRoster() async {
    if (!link.isHost) return;
    final devices = <({String id, String name, bool live})>[
      (id: 'host', name: localName, live: true),
      for (final guest in link.guests)
        (
          id: guest.address,
          name: guest.name,
          live: _livePeers.contains(guest.address),
        ),
    ];
    for (final guest in link.guests) {
      final mine = [
        for (final device in devices)
          if (device.id != guest.address) device,
      ];
      await link.sendControlToGuest(
          guest.address, LiveProtocol.rosterMessage(mine));
    }
  }

  @override
  Future<void> refreshDevices() => _refreshDevices();

  Future<void> _refreshDevices() async {
    final connected = <LiveDevice>[];
    if (link.isHost) {
      for (final guest in link.guests) {
        connected.add(LiveDevice(
          id: guest.address,
          name: guest.name,
          supportsLive: _livePeers.contains(guest.address),
        ));
      }
    } else {
      if (_roster.isEmpty && link.hostAddress != null) {
        connected.add(LiveDevice(
          id: 'host',
          name: link.hostName ?? 'Anfitrión',
          supportsLive: _livePeers.contains(link.hostAddress),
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
  bool? _seenOpen;

  void _onEngine() {
    if (!link.linkOpen) {
      unawaited(stopTransmit());
      unawaited(_stopReceiving());
      _seenGuests = -1;
      _seenOpen = link.linkOpen;
      return;
    }
    final guests = link.connectedGuestCount;
    if (guests != _seenGuests || link.linkOpen != _seenOpen) {
      _seenGuests = guests;
      _seenOpen = link.linkOpen;
      unawaited(_announce());
      unawaited(_refreshDevices());
      if (link.isHost) unawaited(_sendRoster());
    }
  }

  /// Un invitado que se une cuando ya se está transmitiendo recibe el vivo.
  Future<void> _offerLiveToLateGuest(String from) async {
    final streamId = _outgoingStreamId;
    final format = _wireFormat;
    if (streamId == null || format == null || !link.isHost) return;
    await _refreshDevices();
    final device = selection[from];
    if (device == null || !device.receivesLive) return;
    await link.sendControlToGuest(
      from,
      LiveProtocol.startMessage(
        streamId: streamId,
        format: format,
        targetIds: _targetIdsForWire(selection.receiverIds.toList()),
      ),
    );
    await link.sendControlToGuest(
      from,
      LiveProtocol.volumeMessage(
        streamId: streamId,
        volume: selection[from]?.volume ?? 80,
      ),
    );
  }

  Future<void> _publishTargets() async {
    final streamId = _outgoingStreamId;
    if (streamId == null) return;
    final targets = selection.receiverIds.toList();
    final message = LiveProtocol.targetsMessage(
      streamId: streamId,
      targetIds: _targetIdsForWire(targets),
    );
    if (link.isHost) {
      for (final device in selection.devices) {
        if (!device.connected || !device.supportsLive) continue;
        if (device.receivesLive) {
          await link.sendControlToGuest(device.id, message);
        } else {
          await link.sendControlToGuest(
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
    if (link.isHost) return targets;
    return [
      for (final id in targets) id,
    ];
  }

  Future<void> _broadcastLive(
      Map<String, dynamic> message, List<String> ids) async {
    if (link.isHost) {
      for (final id in ids) {
        if (id == 'host') continue;
        await link.sendControlToGuest(id, message);
      }
      return;
    }
    final host = link.hostAddress;
    if (host != null) await link.sendLiveControlTo(host, message);
  }

  Future<void> _sendControl(String id, Map<String, dynamic> message) async {
    if (link.isHost) {
      await link.sendControlToGuest(id, message);
      return;
    }
    final host = link.hostAddress;
    if (host == null) return;
    // El volumen de un invitado hacia otro pasa por el anfitrión.
    await link.sendLiveControlTo(host, {
      ...message,
      'to': id,
    });
  }

  @override
  void dispose() {
    _disposed = true;
    link.onLiveFrame = null;
    link.onLiveControl = null;
    link.removeListener(_onEngine);
    _captureSub?.cancel();
    _playTimer?.cancel();
    unawaited(_capture.stop());
    unawaited(_sink.stop());
    super.dispose();
  }
}
