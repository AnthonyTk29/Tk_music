import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/domain/live/floating_bubble_state.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/domain/live/jitter_buffer.dart';
import 'package:tk_music/domain/live/live_audio_format.dart';
import 'package:tk_music/domain/live/live_delay.dart';
import 'package:tk_music/domain/live/live_device.dart';
import 'package:tk_music/domain/live/live_packet.dart';
import 'package:tk_music/domain/live/live_protocol.dart';
import 'package:tk_music/domain/live/live_sync_label.dart';
import 'package:tk_music/domain/live/playout_clock.dart';
import 'package:tk_music/domain/live/live_play_schedule.dart';
import 'package:tk_music/domain/live/silence_detector.dart';
import 'package:tk_music/domain/sync/clock_offset.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/live/live_link.dart';

import 'live_audio_io.dart';
import 'live_delay_store.dart';
import 'pcm_frames.dart';

/// Lo que la burbuja necesita de una sesión de vivo, sin conocer el motor.
abstract class BubbleLiveSession extends ChangeNotifier {
  LiveDeviceSelection get selection;
  bool get transmitting;
  String? get statusMessage;
  String get sourceLabel;
  String get transportLabel;
  bool get receiving;
  String? get receivingFrom;
  int get receiveLevel;
  String get transmitHint;
  String get listenLabel;
  bool get listening;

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
    this.statusInterval = const Duration(seconds: 1),
    this.statusTimeout = const Duration(milliseconds: 2500),
    LiveDelayStore? delays,
    this.playoutDelayMs = targetDelayMs,
  })  : _capture = capture,
        _sink = sink,
        _delays = delays ?? LiveDelayStore() {
    link.onLiveFrame = _onLiveFrame;
    link.onLiveControl = _onLiveControl;
    link.addListener(_onEngine);
    unawaited(_announce());
    unawaited(_loadAutoSync());
    ChannelSplitSettings.instance.addListener(_onChannelSplit);
  }

  final LiveLink link;
  final String localName;
  final Duration statusInterval;
  final Duration statusTimeout;
  final SystemAudioCapture _capture;
  final LiveAudioSink _sink;
  final LiveDelayStore _delays;
  final _clock = ClockOffsetEstimator();
  final _smoother = OffsetSmoother();
  final _deviceDelay = <String, int>{};
  final _deviceOffset = <String, int>{};
  final _devicePlayoutError = <String, int>{};
  final _channelPeers = <String>{};
  final _deviceChannels = <String, AudioChannels>{};
  AudioChannels _localChannels = AudioChannels.both;
  final _arrivedAt = <int, DateTime>{};
  final _playout = PlayoutClock();
  final _drift = DriftStepper();
  int _framesWritten = 0;
  int _outputLatencyMs = 0;
  int? _playoutErrorMs;
  DateTime? _lastListenNotify;
  String? _shownListenLabel;
  int _shownListenLevel = -1;
  final _loadedDelays = <String>{};
  Timer? _clockTimer;
  int _manualDelayMs = 0;
  bool _autoSyncPlayback = true;
  int _hostEpochMs = 0;
  bool autoSync = true;
  static const targetDelayMs = 220;
  final int playoutDelayMs;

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
  Timer? _statusTimer;
  Timer? _capsTimer;
  Timer? _expireTimer;
  PcmFramer? _framer;
  LiveAudioFormat? _wireFormat;
  String? _outgoingStreamId;
  String? _incomingStreamId;
  String? _incomingFrom;
  int _sequence = 0;
  bool _playingLive = false;
  bool _disposed = false;
  final Set<String> _livePeers = {};
  final Set<String> _incompatible = {};
  final Map<String, _PeerReceive> _peerReceive = {};
  List<({String id, String name, bool live})> _roster = const [];
  DateTime? _lastIncomingPacket;
  int _incomingLevel = 0;
  bool _incomingPackets = false;
  DateTime? _transmitStarted;
  DateTime? _lastStatusSent;
  bool _reportedPackets = false;

  @override
  bool get transmitting => _outgoingStreamId != null;
  @override
  bool get receiving => _incomingStreamId != null && _playingLive;

  @override
  String get transportLabel => link.transportLabel;

  @override
  String? get receivingFrom {
    if (!receiving) return null;
    if (link.isGuest) return link.hostName ?? 'el anfitrión';
    final from = _incomingFrom;
    if (from == null) return localName;
    for (final guest in link.guests) {
      if (guest.address == from) return guest.name;
    }
    return from;
  }

  @override
  int get receiveLevel => receiving ? _incomingLevel : 0;

  /// Texto del receptor. Solo afirma que escucha si el sonido llega de verdad.
  @override
  String get listenLabel {
    if (!link.linkOpen && link.isGuest) return 'Se cortó el enlace.';
    if (_incomingStreamId == null) return '';
    final name = _sourceName;
    if (!_playingLive) return 'La transmisión de $name está apagada.';
    final last = _lastIncomingPacket;
    final fresh = last != null &&
        DateTime.now().difference(last) <= statusTimeout;
    if (!fresh) return 'No llega la transmisión de $name.';
    if (_incomingLevel < 3) return 'Llega sin sonido de $name.';
    return 'Escuchando la transmisión de $name';
  }

  @override
  bool get listening =>
      listenLabel.startsWith('Escuchando la transmisión de');

  int? offsetFor(String id) => _deviceOffset[id];

  /// `null` si ese equipo no puede separar los lados.
  AudioChannels? channelsFor(String id) {
    if (!_channelPeers.contains(id) &&
        !(id == 'host' && _channelPeers.contains(link.hostAddress))) {
      return null;
    }
    return _deviceChannels[id] ?? AudioChannels.both;
  }

  AudioChannels get localChannels => _localChannels;

  String? get channelNotice {
    if (_localChannels == AudioChannels.both) return null;
    final side = _localChannels == AudioChannels.left
        ? 'Suena solo el lado izquierdo (L)'
        : 'Suena solo el lado derecho (R)';
    return '$side, elegido por quien transmite';
  }

  int delayFor(String id) {
    final saved = _deviceDelay[id] ?? 0;
    if (autoSync) return saved;
    return saved.clamp(-manualAdvanceLimitMs, 500);
  }

  String get _sourceName {
    if (link.isGuest) {
      final host = link.hostName;
      if (host != null && host.isNotEmpty) return host;
      return 'el anfitrión';
    }
    final from = _incomingFrom;
    if (from == null) return localName;
    for (final guest in link.guests) {
      if (guest.address == from) return guest.name;
    }
    return from;
  }

  /// Estado real de alineación. Sin medición no se inventa un número.
  String syncLabelFor(String id) {
    final version = link.liveVersions[id] ??
        (id == 'host' ? link.liveVersions[link.hostAddress] : null);
    return liveSyncLabel(
      autoSync: autoSync,
      protocolVersion: LiveProtocol.version,
      peerVersion: version,
      offsetMs: offsetFor(id),
      playoutErrorMs: _devicePlayoutError[id],
    );
  }

  int get hostEpochMs => _hostEpochMs;

  int get appliedManualDelayMs => _manualDelayMs;

  /// Con Autosincronizar apagado no se puede adelantar más que el colchón.
  int get manualAdvanceLimitMs =>
      jitter.targetPackets * LiveAudioFormat.frameMs;

  @override
  String get transmitHint {
    if (selection.connectedCount == 0) {
      return 'No hay otros dispositivos conectados.';
    }
    if (selection.devices.any((device) =>
        device.connected && device.linkState == 'checking')) {
      return 'Falta que el otro equipo confirme que puede recibir el sonido.';
    }
    if (selection.devices.any((device) =>
        device.connected && device.linkState == 'incompatible')) {
      return 'Hay un equipo con una versión que no puede recibir este sonido.';
    }
    if (selection.receivingCount == 0) {
      return 'Enciende al menos un dispositivo listo para transmitir.';
    }
    return '';
  }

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
    await _announce();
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
    final device = selection[id];
    if (device != null && device.linkState != 'ready') {
      device.receiveLabel = 'Comprobando...';
      await _announce();
      await _requestCaps(id);
    }
    if (transmitting) await _publishTargets();
    await _refreshDevices();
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
      statusMessage = transmitHint;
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
    final streamId =
        'live-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    _outgoingStreamId = streamId;

    final targets = selection.receiverIds.toList();
    _hostEpochMs = _hostNowFull();
    final start = LiveProtocol.startMessage(
      streamId: streamId,
      format: wire,
      targetIds: _targetIdsForWire(targets),
      hostEpochMs: _hostEpochMs,
      autoSync: autoSync,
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
    _transmitStarted = DateTime.now();
    _expireTimer ??= Timer.periodic(statusInterval, (_) => _expireStatuses());
    statusMessage = null;
    unawaited(_refreshDevices());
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
    _transmitStarted = null;
    _peerReceive.clear();
    if (!_disposed) {
      unawaited(_refreshDevices());
      notifyListeners();
    }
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
        captureMs: _captureStamp(),
        sampleRate: format.sampleRate,
        channels: format.channels,
        pcm: pcm,
      ).encode();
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
    _lastIncomingPacket = DateTime.now();
    _incomingPackets = true;
    _incomingLevel = _levelOf(packet.pcm);
    _arrivedAt[packet.sequence] = _lastIncomingPacket!;
    _arrivedAt.removeWhere((sequence, _) => sequence < packet.sequence - 32);
    _refreshListen();
    final lastStatus = _lastStatusSent;
    if (!_reportedPackets ||
        lastStatus == null ||
        DateTime.now().difference(lastStatus) >= statusInterval) {
      unawaited(_sendStatus());
    }
    final overflowBefore = jitter.droppedOverflow;
    jitter.push(packet);
    if (jitter.droppedOverflow != overflowBefore) _playout.reset();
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
          if (version > LiveProtocol.version) {
            _incompatible.add(from);
            _livePeers.remove(from);
          } else {
            _incompatible.remove(from);
            _livePeers.add(from);
            link.liveVersions[from] = version;
            if (message['channels'] == true) {
              _channelPeers.add(from);
              if (transmitting) unawaited(_sendChannels(from));
            } else {
              _channelPeers.remove(from);
            }
          }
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
      case LiveProtocol.status:
        final status = LiveProtocol.parseStatus(message);
        final offset = (message['offsetMs'] as num?)?.toInt();
        if (offset != null) _deviceOffset[from] = offset;
        final playout = (message['playoutErrorMs'] as num?)?.toInt();
        if (playout != null) {
          _devicePlayoutError[from] = playout;
        } else {
          _devicePlayoutError.remove(from);
        }
        if (status != null && status.streamId == _outgoingStreamId) {
          _peerReceive[from] = _PeerReceive(
            at: DateTime.now(),
            packets: status.packets,
            playing: status.playing,
            level: status.level,
          );
          unawaited(_refreshDevices());
        }
      case LiveProtocol.clockPing:
        final t0 = (message['t0'] as num?)?.toInt();
        if (t0 == null) return;
        final t1 = DateTime.now().millisecondsSinceEpoch;
        unawaited(_replyClock(from, t0, t1));
      case LiveProtocol.clockPong:
        final t0 = (message['t0'] as num?)?.toInt();
        final t1 = (message['t1'] as num?)?.toInt();
        final t2 = (message['t2'] as num?)?.toInt();
        if (t0 == null || t1 == null || t2 == null) return;
        _clock.addRoundTrip(
          t0: t0,
          t1: t1,
          t2: t2,
          t3: DateTime.now().millisecondsSinceEpoch,
        );
      case LiveProtocol.delay:
        final to = message['to'] as String?;
        if (link.isHost && to != null && to != 'host') {
          unawaited(link.sendControlToGuest(to, {
            'type': LiveProtocol.delay,
            'streamId': message['streamId'],
            'delayMs': message['delayMs'],
          }));
          return;
        }
        final delayMs = (message['delayMs'] as num?)?.toInt();
        if (delayMs != null) {
          _manualDelayMs = _clampManual(delayMs);
          _applyManualWindow();
          notifyListeners();
        }
      case LiveProtocol.resync:
        unawaited(_measureClock());
      case LiveProtocol.channels:
        final to = message['to'] as String?;
        if (link.isHost && to != null && to != 'host') {
          unawaited(link.sendControlToGuest(to, {
            'type': LiveProtocol.channels,
            'value': message['value'],
          }));
          return;
        }
        final parsed = AudioChannels.tryParse(message['value']);
        if (parsed != null) {
          // Quien recibe aplica lo que eligió quien transmite, aunque en
          // este equipo el ajuste esté apagado.
          _localChannels = parsed;
          notifyListeners();
        }
      case LiveProtocol.autosync:
        _autoSyncPlayback = message['on'] != false;
        _manualDelayMs = _clampManual(_manualDelayMs);
        _applyManualWindow();
        if (_autoSyncPlayback) unawaited(_measureClock());
        notifyListeners();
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
    _hostEpochMs = start.hostEpochMs ?? 0;
    _autoSyncPlayback = start.autoSync;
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
        hostEpochMs: start.hostEpochMs,
        autoSync: start.autoSync,
      ));
    }
  }

  Future<void> _beginPlayback(LiveAudioFormat format) async {
    // El ajuste fino de este equipo también corre el vivo: un parlante
    // Bluetooth atrasa, y latencyMs positivo adelanta el archivo. Acá se
    // atrasa el arranque lo mismo, para que el vivo salga junto.
    if (_incomingStreamId == null) return;
    await _sink.start(format);
    _playingLive = true;
    _framesWritten = 0;
    _playout.reset();
    _drift.reset();
    _arrivedAt.clear();
    unawaited(_sampleTiming());
    _playTimer?.cancel();
    _playTimer = Timer.periodic(
      const Duration(milliseconds: LiveAudioFormat.frameMs),
      (_) => _drainJitter(format),
    );
    statusMessage = listenLabel;
    _statusTimer?.cancel();
    _statusTimer = Timer.periodic(statusInterval, (_) => unawaited(_sendStatus()));
    unawaited(_sendStatus());
    notifyListeners();
  }

  void _drainJitter(LiveAudioFormat format) {
    final next = jitter.nextPacket;
    if (!_autoSyncPlayback && next != null) {
      final arrived = _arrivedAt[next.sequence];
      final cushion = (manualAdvanceLimitMs + _manualDelayMs)
          .clamp(0, jitter.maxPackets * LiveAudioFormat.frameMs);
      if (arrived != null &&
          DateTime.now().difference(arrived).inMilliseconds < cushion) {
        return;
      }
    }
    if (next != null &&
        _autoSyncPlayback &&
        playoutDelayMs > 0 &&
        _clockReady &&
        _hostEpochMs > 0) {
      final late = _schedule().latenessMs(
        _hostEpochMs + next.captureMs,
        DateTime.now().millisecondsSinceEpoch,
      );
      // Todavía no es su hora: se espera para sonar junto con los demás.
      if (late < -4) return;
      // Llegó tarde: se descarta para no atrasar lo que sigue.
      if (late > 60) {
        jitter.dropNext();
        _playout.reset();
        return;
      }
    }
    final pull = jitter.pull();
    switch (pull.kind) {
      case JitterPullKind.waiting:
        return;
      case JitterPullKind.ready:
        _writeHeard(pull.pcm!, pull.captureMs);
      case JitterPullKind.missing:
        _playout.reset();
        _writeHeard(silentPacket(format), null);
    }
  }

  bool get _clockReady => link.isHost || _clock.measured;

  LivePlaySchedule _schedule() => LivePlaySchedule(
        targetDelayMs: playoutDelayMs,
        manualDelayMs: _manualDelayMs + _drift.trimMs,
        offsetMs: link.isHost ? 0 : (_smoother.appliedMs ?? _clock.offsetMs ?? 0),
        outputLatencyMs: _outputLatencyMs,
      );

  Future<void> _pausePlayback() async {
    _playTimer?.cancel();
    _playTimer = null;
    _playingLive = false;
    await _sink.stop();
    _playout.reset();
    _refreshListen(force: true);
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
    _statusTimer?.cancel();
    _statusTimer = null;
    _incomingPackets = false;
    _incomingLevel = 0;
    await _sink.stop();
    _playout.reset();
    _arrivedAt.clear();
    _refreshListen(force: true);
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
    _capsTimer ??= Timer.periodic(statusInterval, (_) {
      if (_disposed) return;
      final waiting = selection.devices.any(
          (device) => device.connected && device.linkState == 'checking');
      if (waiting || _livePeers.isEmpty) unawaited(_announce());
    });
  }

  Future<void> _requestCaps(String id) async {
    final message = LiveProtocol.capsMessage(name: localName);
    if (link.isHost) {
      await link.sendControlToGuest(id, message);
      return;
    }
    final host = link.hostAddress;
    if (host != null) await link.sendLiveControlTo(host, message);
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
        connected.add(_deviceFor(guest.address, guest.name));
      }
    } else {
      if (_roster.isEmpty && link.hostAddress != null) {
        connected.add(_deviceFor('host', link.hostName ?? 'Anfitrión',
            confirmed: _livePeers.contains(link.hostAddress)));
      } else {
        for (final device in _roster) {
          connected.add(_deviceFor(device.id, device.name, confirmed: device.live));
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
      _refreshListen(force: true);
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
      unawaited(_measureClock());
      unawaited(loadSavedDelays());
      if (link.isHost) unawaited(_sendRoster());
      _expireTimer ??= Timer.periodic(statusInterval, (_) => _expireStatuses());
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
      _startPayload(streamId, format),
    );
    await _sendSavedDelay(from);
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
        if (!device.connected) continue;
        if (device.receivesLive) {
          final format = _wireFormat;
          if (format != null) {
            await link.sendControlToGuest(
              device.id,
              _startPayload(streamId, format),
            );
          }
          await link.sendControlToGuest(device.id, message);
          await link.sendControlToGuest(
            device.id,
            LiveProtocol.volumeMessage(
              streamId: streamId,
              volume: device.volume,
            ),
          );
        } else if (device.supportsLive) {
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
    if (_disposed) return;
    _disposed = true;
    link.onLiveFrame = null;
    link.onLiveControl = null;
    link.removeListener(_onEngine);
    ChannelSplitSettings.instance.removeListener(_onChannelSplit);
    _captureSub?.cancel();
    _playTimer?.cancel();
    _statusTimer?.cancel();
    _capsTimer?.cancel();
    _expireTimer?.cancel();
    _clockTimer?.cancel();
    unawaited(_capture.stop());
    unawaited(_sink.stop());
    super.dispose();
  }

  LiveDevice _deviceFor(String id, String name, {bool? confirmed}) {
    final live = confirmed ?? _livePeers.contains(id);
    final incompatible = _incompatible.contains(id) ||
        (link.isGuest && id == 'host' && _incompatible.contains(link.hostAddress));
    final state = incompatible
        ? 'incompatible'
        : (live ? 'ready' : 'checking');
    final current = selection[id];
    final enabled = current?.enabled ?? true;
    return LiveDevice(
      id: id,
      name: name,
      supportsLive: live && !incompatible,
      enabled: enabled,
      linkState: state,
      receiveLabel: _labelFor(id, state, enabled),
    );
  }

  String _labelFor(String id, String state, bool enabled) {
    if (!enabled) return 'Apagado';
    if (state == 'incompatible') {
      return 'La versión de ese equipo no puede recibir este sonido';
    }
    if (state != 'ready') return 'Comprobando...';
    if (!transmitting) return 'Listo';
    final report = _peerReceive[id] ??
        (link.isGuest && id == 'host' ? _peerReceive[link.hostAddress] : null);
    final fresh = report != null &&
        DateTime.now().difference(report.at) <= statusTimeout;
    if (fresh) {
      final heard = !report.packets || !report.playing
          ? 'No está recibiendo'
          : (report.level >= 3
              ? 'Recibiendo sonido'
              : 'Llega sin sonido (silencio)');
      return '$heard · ${syncLabelFor(id)}';
    }
    final started = _transmitStarted;
    if (started != null && DateTime.now().difference(started) < statusTimeout) {
      return 'Comprobando...';
    }
    return 'No está recibiendo';
  }

  void _expireStatuses() {
    if (_disposed) return;
    final before = selection.devices.map((device) => device.receiveLabel).join();
    unawaited(_refreshDevices().then((_) {
      final after = selection.devices.map((device) => device.receiveLabel).join();
      if (before != after && !_disposed) notifyListeners();
    }));
    _refreshListen(force: true);
    unawaited(_sampleTiming());
  }

  Future<void> _sendStatus() async {
    final streamId = _incomingStreamId;
    if (streamId == null || _disposed) return;
    final lastStatus = _lastStatusSent;
    if (_reportedPackets &&
        lastStatus != null &&
        DateTime.now().difference(lastStatus) < statusInterval) {
      return;
    }
    _lastStatusSent = DateTime.now();
    final last = _lastIncomingPacket;
    final packets = last != null &&
        DateTime.now().difference(last) <= statusTimeout &&
        _incomingPackets;
    final message = LiveProtocol.statusMessageWithOffset(
      streamId: streamId,
      packets: packets,
      playing: _playingLive,
      level: packets ? _incomingLevel : 0,
      offsetMs: link.isHost ? 0 : _clock.offsetMs,
      playoutErrorMs: _playoutErrorMs,
    );
    _incomingPackets = false;
    _reportedPackets = packets;
    if (link.isHost) {
      final from = _incomingFrom;
      if (from != null) await link.sendControlToGuest(from, message);
      return;
    }
    final host = link.hostAddress;
    if (host != null) await link.sendLiveControlTo(host, message);
  }

  int _hostNowFull() {
    final local = DateTime.now().millisecondsSinceEpoch;
    if (link.isHost) return local;
    return local + (_clock.offsetMs ?? 0);
  }

  /// Milisegundos desde el arranque, en el reloj del anfitrión.
  int _captureStamp() {
    final elapsed = _hostNowFull() - _hostEpochMs;
    if (elapsed < 0) return 0;
    return elapsed & 0xFFFFFFFF;
  }

  Future<void> _loadAutoSync() async {
    autoSync = await _delays.readAutoSync();
  }

  Future<void> _replyClock(String from, int t0, int t1) async {
    final pong = LiveProtocol.clockPongMessage(
      t0: t0,
      t1: t1,
      t2: DateTime.now().millisecondsSinceEpoch,
    );
    if (link.isHost) {
      await link.sendControlToGuest(from, pong);
      return;
    }
    final host = link.hostAddress;
    if (host != null) await link.sendLiveControlTo(host, pong);
  }

  Future<void> _measureClock() async {
    if (!link.linkOpen || _disposed) return;
    if (link.isHost) {
      // El anfitrión no mide su propio reloj. Cada receptor mide el suyo.
      _clockTimer?.cancel();
      _clockTimer = Timer(const Duration(seconds: 4), () {
        if (!_disposed && link.linkOpen && autoSync) unawaited(_measureClock());
      });
      return;
    }
    if (!autoSync && !_autoSyncPlayback) return;
    _clock.beginRound();
    for (var i = 0; i < 4; i++) {
      if (_disposed || !link.linkOpen) return;
      final ping = LiveProtocol.clockPingMessage(
        DateTime.now().millisecondsSinceEpoch,
      );
      final host = link.hostAddress;
      if (host != null) await link.sendLiveControlTo(host, ping);
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final sample = _clock.finish();
    if (sample != null) {
      _smoother.nudge(sample.offsetMs);
      notifyListeners();
    }
    _clockTimer?.cancel();
    _clockTimer = Timer(const Duration(seconds: 8), () {
      if (!_disposed && link.linkOpen && _autoSyncPlayback) {
        unawaited(_measureClock());
      }
    });
  }

  /// Ajuste fino de un receptor. Solo lo usa quien transmite.
  Future<void> setDeviceDelay(String id, int delayMs) async {
    final saved = delayMs.clamp(-200, 500);
    _deviceDelay[id] = saved;
    final clamped = autoSync ? saved : saved.clamp(-manualAdvanceLimitMs, 500);
    await _delays.write(id, saved);
    final streamId = _outgoingStreamId ?? '';
    final message = LiveProtocol.delayMessage(
      streamId: streamId,
      delayMs: clamped,
    );
    if (link.isHost) {
      await link.sendControlToGuest(id, message);
    } else {
      final host = link.hostAddress;
      if (host != null) {
        await link.sendLiveControlTo(host, {...message, 'to': id});
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> resetDeviceDelay(String id) => setDeviceDelay(id, 0);

  Future<void> setAutoSync(bool on) async {
    autoSync = on;
    await _delays.writeAutoSync(on);
    final message = LiveProtocol.autosyncMessage(on);
    if (link.isHost) {
      for (final guest in link.guests) {
        await link.sendControlToGuest(guest.address, message);
      }
    } else {
      final host = link.hostAddress;
      if (host != null) await link.sendLiveControlTo(host, message);
    }
    if (on) {
      unawaited(_measureClock());
    }
    for (final device in selection.devices) {
      final saved = _deviceDelay[device.id];
      if (saved != null) unawaited(setDeviceDelay(device.id, saved));
    }
    notifyListeners();
  }

  Future<void> resyncAll() async {
    if (!autoSync) {
      notifyListeners();
      return;
    }
    await _measureClock();
    final message = LiveProtocol.resyncMessage();
    if (link.isHost) {
      for (final guest in link.guests) {
        await link.sendControlToGuest(guest.address, message);
      }
    }
    notifyListeners();
  }

  Future<void> loadSavedDelays() async {
    for (final device in selection.devices) {
      if (!_loadedDelays.add(device.id)) continue;
      final saved = await _delays.read(device.id);
      if (saved != 0) await setDeviceDelay(device.id, saved);
    }
  }

  void _onChannelSplit() {
    if (_disposed) return;
    if (!ChannelSplitSettings.instance.enabled) {
      _localChannels = AudioChannels.both;
      for (final id in _deviceChannels.keys.toList()) {
        unawaited(setDeviceChannels(id, AudioChannels.both));
      }
    }
    notifyListeners();
  }

  /// Quien transmite elige el lado de un receptor. El parlante de este
  /// equipo no se toca: sigue sonando la otra app, no el audio capturado.
  Future<void> setDeviceChannels(String id, AudioChannels value) async {
    if (!ChannelSplitSettings.instance.enabled && value != AudioChannels.both) {
      return;
    }
    final peer = id == 'host' ? link.hostAddress : id;
    if (peer == null || !_channelPeers.contains(peer)) return;
    _deviceChannels[id] = value;
    await _sendChannels(id);
    notifyListeners();
  }

  Future<void> _sendChannels(String id) async {
    final value = _deviceChannels[id] ??
        (id == link.hostAddress ? _deviceChannels['host'] : null) ??
        AudioChannels.both;
    final message = LiveProtocol.channelsMessage(value.name);
    if (link.isHost) {
      await link.sendControlToGuest(id, message);
      return;
    }
    final host = link.hostAddress;
    if (host == null) return;
    await link.sendLiveControlTo(host, {...message, 'to': id});
  }

  int _clampManual(int delayMs) {
    final min = _autoSyncPlayback ? -200 : -manualAdvanceLimitMs;
    return delayMs.clamp(min, 500);
  }

  Map<String, dynamic> _startPayload(String streamId, LiveAudioFormat format) {
    return LiveProtocol.startMessage(
      streamId: streamId,
      format: format,
      targetIds: _targetIdsForWire(selection.receiverIds.toList()),
      hostEpochMs: _hostEpochMs,
      autoSync: autoSync,
    );
  }

  Future<void> _sendSavedDelay(String id) async {
    final delay = _deviceDelay[id] ?? await _delays.read(id);
    if (delay == 0) return;
    await link.sendControlToGuest(
      id,
      LiveProtocol.delayMessage(streamId: _outgoingStreamId ?? '', delayMs: delay),
    );
  }

  void _applyManualWindow() {
    if (_autoSyncPlayback) {
      jitter.startPackets = null;
      return;
    }
    final cushion = (manualAdvanceLimitMs + _manualDelayMs)
        .clamp(0, manualAdvanceLimitMs);
    final packets = (cushion / LiveAudioFormat.frameMs).ceil().clamp(1, jitter.targetPackets);
    jitter.startPackets = packets;
  }

  void _refreshListen({bool force = false}) {
    if (_disposed) return;
    final label = listenLabel;
    final level = receiveLevel;
    final now = DateTime.now();
    final changed = label != _shownListenLabel || level != _shownListenLevel;
    if (!force && !changed) return;
    final due = _lastListenNotify == null ||
        now.difference(_lastListenNotify!) >= const Duration(milliseconds: 120);
    if (!force && !due && label == _shownListenLabel) return;
    _lastListenNotify = now;
    _shownListenLabel = label;
    _shownListenLevel = level;
    if (label.isNotEmpty) statusMessage = label;
    notifyListeners();
  }

  void _writeHeard(Uint8List pcm, int? captureMs) {
    final format = _wireFormat;
    final channels = format?.channels ?? 2;
    final frames = pcm.length ~/ (2 * channels);
    final start = _framesWritten;
    _framesWritten += frames;
    if (captureMs != null && _hostEpochMs > 0) {
      // La hora audible es la del horario, sin volver a sumar la latencia:
      // el horario ya adelantó la escritura.
      final audible = _schedule().localPlayMs(_hostEpochMs + captureMs) +
          _outputLatencyMs;
      _playout.record(PlayoutMark(
        frameStart: start,
        frameEnd: _framesWritten,
        audibleAtMs: audible,
      ));
    }
    // Quien transmite no reproduce esta captura: su parlante sigue con la
    // otra app. El lado solo se aplica en quien recibe.
    final side = transmitting ? AudioChannels.both : _localChannels;
    final formatChannels = format?.channels ?? 2;
    unawaited(_sink.write(keepChannelSide(pcm, side, formatChannels)));
  }

  Future<void> _sampleTiming() async {
    if (!_playingLive || _disposed) return;
    final timing = await _sink.readTiming();
    if (timing == null) {
      _playoutErrorMs = null;
      return;
    }
    if (timing.outputLatencyMs != null && timing.outputLatencyMs! >= 0) {
      _outputLatencyMs = timing.outputLatencyMs!;
    }
    if (!timing.confident ||
        timing.stampNs == null ||
        timing.monoNs == null ||
        timing.wallMs == null) {
      _playoutErrorMs = null;
      return;
    }
    final stampWall = wallMsFromMonotonic(
      stampNs: timing.stampNs!,
      monoNs: timing.monoNs!,
      wallMs: timing.wallMs!,
    );
    final sampleWall = DateTime.now().millisecondsSinceEpoch;
    final error = _playout.errorMs(
      framePosition: timing.framePosition,
      stampWallMs: stampWall,
      sampleWallMs: sampleWall,
      sampleRate: timing.sampleRate,
    );
    _playoutErrorMs = error;
    if (error != null && _autoSyncPlayback) _drift.apply(error);
  }

  int _levelOf(Uint8List pcm) {
    if (pcm.length < 2) return 0;
    var sum = 0.0;
    final samples = pcm.length ~/ 2;
    final data = ByteData.sublistView(pcm);
    for (var i = 0; i < samples; i++) {
      final sample = data.getInt16(i * 2, Endian.little) / 32768.0;
      sum += sample * sample;
    }
    final rms = math.sqrt(sum / samples);
    return (rms * 140).clamp(0, 100).round();
  }
}

class _PeerReceive {
  const _PeerReceive({
    required this.at,
    required this.packets,
    required this.playing,
    required this.level,
  });

  final DateTime at;
  final bool packets;
  final bool playing;
  final int level;
}
