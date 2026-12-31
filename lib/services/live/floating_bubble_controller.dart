import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:tk_music/domain/live/floating_bubble_state.dart';
import 'package:tk_music/services/floating_mode_settings.dart';
import 'package:tk_music/services/live/live_audio_io.dart';
import 'package:tk_music/domain/entities/audio_channels.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';

/// Dueño de la burbuja. No depende de que haya una sesión de Sincronizar:
/// el modo se puede prender desde Ajustes y la burbuja aparece igual.
class FloatingBubbleController extends ChangeNotifier
    with WidgetsBindingObserver {
  FloatingBubbleController({
    required FloatingOverlay overlay,
    FloatingModeSettings? settings,
  })  : _overlay = overlay,
        _settings = settings ?? FloatingModeSettings.instance {
    _overlaySub = _overlay.actions.listen(_onAction);
    _settings.addListener(_onSettings);
  }

  static FloatingBubbleController? instance;

  final FloatingOverlay _overlay;
  final FloatingModeSettings _settings;
  final bubble = FloatingBubbleState();

  StreamSubscription<OverlayAction>? _overlaySub;
  BubbleLiveSession? _live;
  bool _observing = false;
  bool permissionMissing = false;
  String? permissionMessage;
  bool _applyingMode = false;

  /// La pantalla de Sincronizar escucha esto para abrirse desde el panel.
  final connectRequests = StreamController<void>.broadcast();

  BubbleLiveSession? get live => _live;

  Future<void> start() async {
    instance = this;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    attachLive(BroadcastSession.held?.live);
    if (_settings.enabled) {
      await _showIfAllowed(requestIfMissing: false);
    }
  }

  /// Prende o apaga el modo. Si falta el permiso, lo pide y deja el ajuste
  /// encendido para poder reintentar al volver.
  Future<void> setEnabled(bool enabled) async {
    if (_applyingMode) return;
    _applyingMode = true;
    try {
      if (!enabled) {
        permissionMissing = false;
        permissionMessage = null;
        await _live?.stopTransmit();
        bubble.setMode(false);
        await _settings.setEnabled(false);
        await _overlay.hide();
        await _closeHeldBroadcast();
        notifyListeners();
        return;
      }
      // El estado visible se marca antes de guardar: si no, el aviso del
      // ajuste vuelve a entrar acá y el modo nunca termina de prenderse.
      bubble.setMode(true);
      await _settings.setEnabled(true);
      await _showIfAllowed(requestIfMissing: true);
    } finally {
      _applyingMode = false;
    }
  }

  Future<void> retryPermission() => _showIfAllowed(requestIfMissing: true);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _settings.enabled) {
      unawaited(_showIfAllowed(requestIfMissing: false));
    }
  }

  /// Si la sesión quedó en segundo plano, apagar la burbuja la cierra.
  /// Con la pantalla abierta, la sesión sigue y se controla desde ahí.
  Future<void> _closeHeldBroadcast() async {
    final held = BroadcastSession.held;
    if (held == null) return;
    attachLive(null);
    await held.stop();
  }

  Future<void> refresh() => _refreshOverlay();

  Future<void> dismissByDrag() async {
    if (!bubble.dismissByDrag()) return;
    await _live?.stopTransmit();
    permissionMissing = false;
    permissionMessage = null;
    await _settings.setEnabled(false);
    await _overlay.hide();
    await _closeHeldBroadcast();
    notifyListeners();
  }

  void _onSettings() {
    if (_applyingMode) return;
    if (_settings.enabled == bubble.modeEnabled) return;
    unawaited(setEnabled(_settings.enabled));
  }

  /// La sesión de Transmitir sonido engancha su vivo acá.
  void attachLive(BubbleLiveSession? next) {
    if (identical(next, _live)) {
      unawaited(_refreshOverlay());
      return;
    }
    _live?.removeListener(_onLive);
    _live = next;
    _live?.addListener(_onLive);
    unawaited(_live?.refreshDevices() ?? Future.value());
    unawaited(_refreshOverlay());
  }

  void _onLive() => unawaited(_refreshOverlay());

  Future<void> _showIfAllowed({required bool requestIfMissing}) async {
    if (!_settings.enabled) return;
    bubble.setMode(true);
    final permission = await _overlay.permission();
    if (permission == OverlayPermission.granted) {
      permissionMissing = false;
      permissionMessage = null;
      await _overlay.prepareToStayVisible();
      await _refreshOverlay();
      notifyListeners();
      return;
    }
    permissionMissing = true;
    permissionMessage = permission == OverlayPermission.unavailable
        ? 'Este equipo no puede mostrar la burbuja encima de otras apps.'
        : 'Falta el permiso "Mostrar sobre otras apps". Sin ese permiso la burbuja no puede aparecer.';
    if (requestIfMissing && permission == OverlayPermission.denied) {
      await _overlay.requestPermission();
    }
    notifyListeners();
  }

  Future<void> _refreshOverlay() async {
    if (!bubble.visible || permissionMissing) {
      if (!bubble.visible) await _overlay.hide();
      return;
    }
    final live = _live;
    final devices = live?.selection.devices ?? const [];
    final connected = live?.selection.connectedCount ?? 0;
    final receiving = live?.selection.receivingCount ?? 0;
    final transmitting = live?.transmitting ?? false;
    final receivingNow = live?.listening == true;
    final baseListen = live?.listenLabel ?? '';
    final notice = live is LiveStreamSession ? live.channelNotice : null;
    final listenText = notice == null || baseListen.isEmpty
        ? baseListen
        : '$baseListen. $notice';
    final status = listenText.isNotEmpty
        ? listenText
        : (live?.statusMessage ??
            (connected == 0
                ? 'No hay dispositivos conectados.'
                : (live?.transmitHint ?? '')));
    await _overlay.show(OverlaySnapshot(
      transmitting: transmitting,
      panelOpen: bubble.panelOpen,
      receivingCount: receiving,
      sourceLabel: live?.sourceLabel ?? 'Sonido del teléfono',
      transportLabel: connected == 0 ? '' : (live?.transportLabel ?? ''),
      receivingFrom: listenText.isEmpty ? null : listenText,
      receiveLevel: receivingNow ? (live?.receiveLevel ?? 0) : 0,
      listenText: listenText,
      listening: receivingNow,
      showSync: live?.transmitting == true,
      autoSync: live is LiveStreamSession ? live.autoSync : true,
      devices: [
        for (final device in devices)
          OverlayDevice(
            id: device.id,
            name: device.name,
            enabled: device.enabled,
            volume: device.volume,
            supportsLive: device.supportsLive,
            connected: device.connected,
            switchEnabled: device.switchEnabled,
            receiveLabel: device.receiveLabel,
            delayMs: live is LiveStreamSession ? live.delayFor(device.id) : 0,
            syncLabel:
                live is LiveStreamSession ? live.syncLabelFor(device.id) : '',
            channels: live is LiveStreamSession
                ? live.channelsFor(device.id)?.name
                : null,
            showChannels: live is LiveStreamSession &&
                live.transmitting &&
                ChannelSplitSettings.instance.enabled,
          ),
      ],
      status: status,
      canTransmit: transmitting || receiving > 0,
      showConnect: connected == 0,
    ));
  }

  void _onAction(OverlayAction action) {
    switch (action.type) {
      case 'tap':
        unawaited(_togglePanel());
      case 'closePanel':
        bubble.closePanel();
        unawaited(_refreshOverlay());
      case 'toggle':
        final id = action.payload['id'] as String?;
        final enabled = action.payload['enabled'] == true;
        if (id != null) unawaited(_live?.setDeviceEnabled(id, enabled));
      case 'delay':
        final id = action.payload['id'] as String?;
        final delay = (action.payload['delayMs'] as num?)?.toInt();
        final live = _live;
        if (id != null && delay != null && live is LiveStreamSession) {
          unawaited(live.setDeviceDelay(id, delay));
        }
      case 'autosync':
        final live = _live;
        if (live is LiveStreamSession) {
          unawaited(live.setAutoSync(action.payload['enabled'] == true));
        }
      case 'resync':
        final live = _live;
        if (live is LiveStreamSession) unawaited(live.resyncAll());
      case 'channels':
        final id = action.payload['id'] as String?;
        final raw = action.payload['channels'] as String?;
        final live = _live;
        final parsed = AudioChannels.tryParse(raw);
        if (id != null && parsed != null && live is LiveStreamSession) {
          unawaited(live.setDeviceChannels(id, parsed));
        }
      case 'volume':
        final id = action.payload['id'] as String?;
        final volume = (action.payload['volume'] as num?)?.toInt();
        if (id != null && volume != null) {
          unawaited(_live?.setDeviceVolume(id, volume));
        }
      case 'transmit':
        final live = _live;
        if (live == null || live.selection.receivingCount == 0) {
          unawaited(_refreshOverlay());
          return;
        }
        if (live.transmitting) {
          unawaited(live.stopTransmit());
        } else {
          unawaited(live.startTransmit());
        }
      case 'stop':
        unawaited(_live?.stopTransmit());
      case 'connect':
        connectRequests.add(null);
      case 'dismiss':
        unawaited(dismissByDrag());
      case 'hide':
        unawaited(setEnabled(false));
    }
  }

  Future<void> _togglePanel() async {
    if (bubble.panelOpen) {
      bubble.closePanel();
    } else {
      bubble.openPanel();
      await _live?.refreshDevices();
    }
    await _refreshOverlay();
    notifyListeners();
  }

  @override
  void dispose() {
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    _overlaySub?.cancel();
    _settings.removeListener(_onSettings);
    _live?.removeListener(_onLive);
    connectRequests.close();
    if (identical(instance, this)) instance = null;
    super.dispose();
  }
}
