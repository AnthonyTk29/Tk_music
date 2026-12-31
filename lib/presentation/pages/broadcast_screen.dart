import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/domain/broadcast/broadcast_join_code.dart';
import 'package:tk_music/presentation/pages/qr_scan_screen.dart';
import 'package:tk_music/presentation/widgets/app_header.dart';
import 'package:tk_music/presentation/widgets/channel_side_buttons.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/presentation/widgets/invite_qr.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/broadcast/broadcast_invite_loader.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/broadcast/broadcast_settings.dart';
import 'package:tk_music/services/broadcast/link_conflict.dart';
import 'package:tk_music/services/device_name.dart';
import 'package:tk_music/services/floating_mode_settings.dart';
import 'package:tk_music/services/live/floating_bubble_controller.dart';
import 'package:tk_music/services/live/live_stream_session.dart';
import 'package:tk_music/services/live/platform_live_io.dart';
import 'package:tk_music/services/sync_invite.dart';
import 'package:tk_music/services/wifi_sync_transport.dart';

/// Transmitir el sonido del equipo. Módulo aparte de Sincronizar: no pide
/// canciones ni usa su cola.
class BroadcastScreen extends StatefulWidget {
  const BroadcastScreen({
    super.key,
    this.debugSession,
    this.debugPermissionGranted,
  });

  /// Solo para pruebas y capturas: muestra una sesión ya enlazada.
  final BroadcastSession? debugSession;

  /// Solo para pruebas: reemplaza el pedido de permiso de Bluetooth.
  final Future<bool> Function()? debugPermissionGranted;

  @override
  State<BroadcastScreen> createState() => _BroadcastScreenState();
}

class _BroadcastScreenState extends State<BroadcastScreen>
    with WidgetsBindingObserver {
  BroadcastSession? _session;
  bool _useWifi = BroadcastSettings.instance.useWifi;
  String _deviceName = 'Este dispositivo';
  List<PairedBluetoothDevice>? _devices;
  String? _permissionError;
  String? _error;
  bool _guest = false;
  bool _creating = false;
  BroadcastInviteResult? _invite;
  final _joinCode = TextEditingController();
  final _invites = BroadcastInviteLoader();
  Future<void> Function()? _retryAfterPermission;

  @override
  void initState() {
    super.initState();
    final current =
        widget.debugSession ?? BroadcastSession.active ?? BroadcastSession.held;
    if (current != null && current.isActive) {
      current.reclaim();
      _session = current;
      current.addListener(_onSession);
    }
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadName());
    if (_session?.isHost == true) unawaited(_loadInvite());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _session?.isHost == true) {
      unawaited(_loadInvite());
    }
  }

  Future<void> _loadName() async {
    final name = await localDeviceName();
    if (mounted && name != null) setState(() => _deviceName = name);
  }

  void _onSession() {
    final session = _session;
    if (session == null || session.isActive || !mounted) return;
    setState(() {
      _error = session.notice ?? session.statusMessage;
      _session = null;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _joinCode.dispose();
    final session = _session;
    session?.removeListener(_onSession);
    if (widget.debugSession != null) {
      // La prueba o la captura es dueña de la sesión.
    } else if (session != null &&
        FloatingModeSettings.instance.enabled &&
        session.isActive) {
      session.hold();
      FloatingBubbleController.instance?.attachLive(session.live);
    } else if (session != null) {
      FloatingBubbleController.instance?.attachLive(null);
      unawaited(session.stop());
    }
    super.dispose();
  }

  Future<bool> _closeSyncIfNeeded() async {
    if (!LinkActivity.syncActive) return true;
    const conflict = LinkConflict(
      active: LinkModule.sync,
      requested: LinkModule.broadcast,
    );
    final close = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hay otro enlace abierto'),
        content: Text(conflict.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Volver'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cerrar Sincronizar'),
          ),
        ],
      ),
    );
    if (close != true) return false;
    await LinkActivity.closeSync();
    return true;
  }

  Future<bool> _ensureBluetooth({Future<void> Function()? retry}) async {
    if (widget.debugPermissionGranted != null) {
      if (await widget.debugPermissionGranted!()) return true;
    } else {
      if (!isAndroidPlatform) return true;
      final status = await Permission.bluetoothConnect.request();
      if (status.isGranted) return true;
    }
    _retryAfterPermission = retry;
    setState(() => _permissionError =
        'Hace falta el permiso de Bluetooth para enlazar dispositivos.');
    return false;
  }

  Future<void> _startHost() async {
    setState(() {
      _error = null;
      _permissionError = null;
      _creating = true;
    });
    if (!await _closeSyncIfNeeded()) {
      if (mounted) setState(() => _creating = false);
      return;
    }
    if (!_useWifi && !await _ensureBluetooth(retry: _startHost)) {
      if (mounted) setState(() => _creating = false);
      return;
    }
    if (!_useWifi) {
      final capacity = await BluetoothSyncService().capacity();
      if (!capacity.enabled || capacity.reason == 'bluetooth_off') {
        if (mounted) {
          setState(() {
            _creating = false;
            _error =
                'Bluetooth está apagado. Enciéndelo y toca Reintentar.';
          });
        }
        return;
      }
    } else {
      final addresses = await WifiSyncService.localWifiAddresses();
      if (addresses.isEmpty) {
        if (mounted) {
          setState(() {
            _creating = false;
            _error =
                'No hay Wi-Fi. Conecta este teléfono a la red y toca Reintentar.';
          });
        }
        return;
      }
    }
    final session = BroadcastSession(
      transport: broadcastTransport(wifi: _useWifi, deviceName: _deviceName),
      localName: _deviceName,
    );
    try {
      await session.startHost();
    } catch (e) {
      await session.stop();
      if (mounted) {
        setState(() {
          _creating = false;
          _error = _useWifi
              ? 'No se pudo abrir el enlace Wi-Fi. Revisa la red y toca Reintentar.'
              : 'No se pudo abrir el enlace Bluetooth. Revisa que esté encendido y toca Reintentar.';
        });
      }
      return;
    }
    _attachLive(session);
    session.addListener(_onSession);
    if (mounted) {
      setState(() {
        _session = session;
        _creating = false;
      });
    }
    await _loadInvite();
  }

  Future<void> _loadInvite() async {
    final session = _session;
    if (session == null || !session.isHost) return;
    final result = await _invites.load(session: session, room: _deviceName);
    if (mounted) setState(() => _invite = result);
  }

  Future<void> _joinTyped() async {
    final parsed = BroadcastJoinCode.parse(_joinCode.text);
    if (!parsed.ok) {
      setState(() => _error = parsed.message);
      return;
    }
    setState(() => _error = null);
    if (parsed.kind == BroadcastJoinKind.wifi) {
      setState(() => _useWifi = true);
      await _joinWifi(parsed.address!, 'Anfitrión');
      return;
    }
    if (parsed.kind == BroadcastJoinKind.liveLink) {
      await _joinInvite(parsed.invite!);
      return;
    }
    if (!await _ensureBluetooth(retry: _joinTyped)) return;
    final devices = await BluetoothSyncService().getPairedDevices();
    final name = parsed.bluetoothName!.toLowerCase();
    PairedBluetoothDevice? host;
    for (final device in devices) {
      if (device.name.toLowerCase() == name) host = device;
    }
    if (host == null) {
      setState(() => _error =
          'No encontré "$parsed.bluetoothName" entre los dispositivos emparejados. Empareja primero en los ajustes del sistema.');
      return;
    }
    setState(() => _useWifi = false);
    await _joinBluetooth(host);
  }

  Future<void> _joinInvite(BroadcastInvite invite) async {
    if (invite.transport == BroadcastTransport.wifi) {
      final own = await WifiSyncService.localAddresses();
      final best = pickHostAddress(invite.addresses, own);
      final port = invite.port ?? WifiSyncService.liveServerPort;
      setState(() => _useWifi = true);
      await _joinWifi('$best:$port', invite.room);
      return;
    }
    if (!supportsBluetoothSync) {
      setState(() => _error =
          'Este dispositivo no puede usar Bluetooth para transmitir.');
      return;
    }
    if (!await _ensureBluetooth(retry: () => _joinInvite(invite))) return;
    final devices = await BluetoothSyncService().getPairedDevices();
    final host = _findHost(invite, devices);
    if (host == null) {
      setState(() => _error =
          'Para unirte por Bluetooth, primero empareja este dispositivo con '
          '"${invite.bluetoothName ?? invite.room}" en los ajustes del sistema.');
      return;
    }
    if (invite.bluetoothChannel != null) {
      BluetoothSyncService.channelHints[host.address.toUpperCase()] =
          invite.bluetoothChannel!;
    }
    setState(() => _useWifi = false);
    await _joinBluetooth(host);
  }

  Future<void> _joinWifi(String address, String name) async {
    if (!await _closeSyncIfNeeded()) return;
    await _join(address, name);
  }

  Future<void> _joinBluetooth(PairedBluetoothDevice device) async {
    if (!await _closeSyncIfNeeded()) return;
    if (!await _ensureBluetooth(retry: () => _joinBluetooth(device))) return;
    await _join(device.address, device.name);
  }

  Future<void> _join(String address, String name) async {
    final session = BroadcastSession(
      transport: broadcastTransport(wifi: _useWifi, deviceName: _deviceName),
      localName: _deviceName,
    );
    try {
      await session.join(address, hostName: name);
    } catch (e) {
      await session.stop();
      if (mounted) {
        setState(() => _error =
            'El anfitrión no respondió. Revisa el código y que el enlace siga abierto.');
      }
      return;
    }
    _attachLive(session);
    session.addListener(_onSession);
    if (mounted) setState(() => _session = session);
  }

  void _attachLive(BroadcastSession session) {
    final io = createLiveIo();
    final live = LiveStreamSession(
      link: session,
      capture: io.capture,
      sink: io.sink,
      localName: _deviceName,
    );
    session.attachLive(live);
    FloatingBubbleController.instance?.attachLive(live);
  }

  Future<void> _scanQr() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (scanned == null || !mounted) return;
    if (BroadcastInvite.isSyncInvite(scanned)) {
      setState(() => _error =
          'Este QR es de Sincronizar, no de Transmitir sonido. Ábrelo desde Sincronizar.');
      return;
    }
    final invite = BroadcastInvite.parse(scanned);
    if (invite == null) {
      setState(() => _error = 'Ese QR no es de Transmitir sonido.');
      return;
    }
    if (invite.transport == BroadcastTransport.wifi) {
      final own = await WifiSyncService.localAddresses();
      final best = pickHostAddress(invite.addresses, own);
      final port = invite.port ?? WifiSyncService.liveServerPort;
      setState(() => _useWifi = true);
      await _joinWifi('$best:$port', invite.room);
      return;
    }
    if (!supportsBluetoothSync) {
      setState(() => _error =
          'Este dispositivo no puede usar Bluetooth para transmitir.');
      return;
    }
    if (!await _ensureBluetooth(retry: _scanQr)) return;
    final devices = await BluetoothSyncService().getPairedDevices();
    final host = _findHost(invite, devices);
    if (host == null) {
      setState(() => _error =
          'Para unirte por Bluetooth, primero empareja este dispositivo con '
          '"${invite.bluetoothName ?? invite.room}" en los ajustes del sistema.');
      return;
    }
    if (invite.bluetoothChannel != null) {
      BluetoothSyncService.channelHints[host.address.toUpperCase()] =
          invite.bluetoothChannel!;
    }
    setState(() => _useWifi = false);
    await _joinBluetooth(host);
  }

  PairedBluetoothDevice? _findHost(
      BroadcastInvite invite, List<PairedBluetoothDevice> paired) {
    final address = invite.bluetoothAddress?.toUpperCase();
    if (address != null) {
      for (final device in paired) {
        if (device.address.toUpperCase() == address) return device;
      }
    }
    final name = invite.bluetoothName?.toLowerCase();
    if (name == null) return null;
    for (final device in paired) {
      if (device.name.toLowerCase() == name) return device;
    }
    return null;
  }

  Future<void> _loadDevices() async {
    if (!await _ensureBluetooth(retry: _loadDevices)) return;
    final devices = await BluetoothSyncService().getPairedDevices();
    if (mounted) setState(() => _devices = devices);
  }

  Future<void> _stop() async {
    final session = _session;
    _session = null;
    FloatingBubbleController.instance?.attachLive(null);
    await session?.stop();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      appBar: AppBar(
        title: const AppHeaderTitle(section: 'Transmitir sonido'),
      ),
      body: session == null ? _setup() : _linked(session),
    );
  }

  Widget _setup() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, icon: Icon(Icons.wifi), label: Text('Wi-Fi')),
            ButtonSegment(
                value: false,
                icon: Icon(Icons.bluetooth),
                label: Text('Bluetooth')),
          ],
          selected: {_useWifi},
          onSelectionChanged: (value) {
            final wifi = value.first;
            setState(() {
              _useWifi = wifi;
              _guest = false;
            });
            unawaited(BroadcastSettings.instance.setUseWifi(wifi));
            if (!wifi) unawaited(_loadDevices());
          },
        ),
        const SizedBox(height: 12),
        Text(
          _useWifi
              ? 'Todos en la misma red Wi-Fi. No hace falta elegir una canción.'
              : 'Por Bluetooth hay que emparejar antes los dispositivos en los ajustes del sistema.',
          style: theme.textTheme.bodyMedium,
        ),
        if (!_useWifi) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => unawaited(BluetoothSyncService().openSystemSettings()),
            child: const Text('Abrir ajustes de Bluetooth'),
          ),
        ],
        if (_permissionError != null) ...[
          const SizedBox(height: 8),
          Text(_permissionError!, style: TextStyle(color: theme.colorScheme.error)),
          TextButton(
            onPressed: () {
              final retry = _retryAfterPermission;
              setState(() => _permissionError = null);
              if (retry != null) {
                unawaited(retry());
              } else if (!_useWifi) {
                unawaited(_loadDevices());
              }
            },
            child: const Text('Reintentar'),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _creating ? null : _startHost,
          child: Text(_creating ? 'Creando enlace...' : 'Crear enlace'),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: _creating ? null : _startHost,
            child: const Text('Reintentar'),
          ),
        ],
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () {
            setState(() => _guest = true);
            if (!_useWifi) unawaited(_loadDevices());
          },
          child: const Text('Unirme a un enlace'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _scanQr,
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Unirme con QR'),
        ),
        if (_guest) ...[
          const SizedBox(height: 16),
          TextField(
            controller: _joinCode,
            decoration: const InputDecoration(
              labelText: 'Código o enlace',
              hintText: '192.168.1.10:47820 o tkmusic://live...',
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _joinTyped,
            child: const Text('Unirme con este código'),
          ),
        ],
        if (_guest && _useWifi) _WifiJoin(onJoin: _joinWifi),
        if (_guest && !_useWifi) ...[
          const SizedBox(height: 16),
          if (_devices == null)
            const Text('Buscando dispositivos emparejados...')
          else if (_devices!.isEmpty)
            const Text('No hay dispositivos emparejados. Empareja primero en los ajustes del sistema.')
          else
            for (final device in _devices!)
              ListTile(
                title: Text(device.name),
                onTap: () => _joinBluetooth(device),
              ),
        ],
      ],
    );
  }

  Widget _linked(BroadcastSession session) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        session,
        ChannelSplitSettings.instance,
        if (session.live != null) session.live!,
      ]),
      builder: (context, _) {
        final live = session.live;
        final devices = live?.selection.devices ?? const [];
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(session.statusMessage ?? 'Enlace abierto',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              session.connectedGuestCount > 0 ||
                  (session.isGuest && session.isActive)
                  ? 'Ya están enlazados. Puedes abrir otra app y tocar Transmitir, '
                      'o hacerlo desde aquí. No hace falta elegir una canción.'
                  : 'Falta que el otro dispositivo confirme el enlace. Muéstrale el QR o el código.',
            ),
            const SizedBox(height: 8),
            Text(
              session.diagnostic,
              key: const ValueKey('broadcast-diagnostic'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (live != null && live.listenLabel.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                live.listenLabel,
                key: const ValueKey('receiving-from'),
              ),
              if (live.channelNotice != null) ...[
                const SizedBox(height: 6),
                Text(
                  live.channelNotice!,
                  key: const ValueKey('channel-notice'),
                ),
              ],
              if (live.listening) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  key: const ValueKey('receive-level'),
                  value: (live.receiveLevel.clamp(0, 100)) / 100,
                ),
              ],
            ],
            if (live != null && live.transmitting) ...[
              const SizedBox(height: 12),
              const Text(
                'Este equipo sigue sonando al instante; los demás se alinean entre sí un poco después.',
              ),
              SwitchListTile(
                key: const ValueKey('autosync'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Autosincronizar'),
                subtitle: const Text(
                  'Mide el reloj de cada equipo y lo corrige durante la reproducción. El ajuste manual se suma aparte.',
                ),
                value: live.autoSync,
                onChanged: (value) => unawaited(live.setAutoSync(value)),
              ),
              TextButton(
                key: const ValueKey('resync-all'),
                onPressed: () => unawaited(live.resyncAll()),
                child: const Text('Volver a sincronizar'),
              ),
              for (final device in devices)
                _DelayControls(live: live, deviceId: device.id, name: device.name),
              if (ChannelSplitSettings.instance.enabled) ...[
                const SizedBox(height: 12),
                Text(
                  'Este dispositivo sigue sonando con la otra app, así que aquí no se elige el lado.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Text('Lado de cada receptor',
                    style: Theme.of(context).textTheme.titleSmall),
                for (final device in devices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(device.name),
                    subtitle: Text(
                      live.channelsFor(device.id) == null
                          ? 'Necesita la última versión de TK Music'
                          : channelSideLabel(live.channelsFor(device.id)!),
                    ),
                    trailing: ChannelSideButtons(
                      value: live.channelsFor(device.id),
                      onChanged: (value) =>
                          unawaited(live.setDeviceChannels(device.id, value)),
                    ),
                  ),
              ],
            ],
            if (session.isHost && session.hostingReady) ...[
              const SizedBox(height: 16),
              BroadcastHostInvite(
                result: _invite,
                onRetry: _loadInvite,
              ),
            ],
            const SizedBox(height: 16),
            Text('Dispositivos enlazados',
                style: Theme.of(context).textTheme.titleSmall),
            if (devices.isEmpty)
              const Text('Todavía no hay otro dispositivo enlazado.')
            else
              for (final device in devices)
                SwitchListTile(
                  title: Text(device.name),
                  subtitle: Text(device.receiveLabel),
                  value: device.enabled,
                  onChanged: device.switchEnabled
                      ? (value) => live?.setDeviceEnabled(device.id, value)
                      : null,
                ),
            const SizedBox(height: 8),
            SwitchListTile(
              title: const Text('Burbuja flotante'),
              value: FloatingModeSettings.instance.enabled,
              onChanged: (value) {
                final controller = FloatingBubbleController.instance;
                if (controller != null) {
                  unawaited(controller.setEnabled(value));
                } else {
                  unawaited(FloatingModeSettings.instance.setEnabled(value));
                }
                setState(() {});
              },
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: live == null ||
                      (!live.transmitting && live.selection.receivingCount == 0)
                  ? null
                  : () => unawaited(live.transmitting
                      ? live.stopTransmit()
                      : live.startTransmit()),
              child: Text(live?.transmitting == true ? 'Detener' : 'Transmitir'),
            ),
            if (live != null &&
                !live.transmitting &&
                live.selection.receivingCount == 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(live.transmitHint),
              ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _stop,
              child: const Text('Cerrar enlace'),
            ),
          ],
        );
      },
    );
  }
}

class _WifiJoin extends StatefulWidget {
  const _WifiJoin({required this.onJoin});
  final Future<void> Function(String address, String name) onJoin;

  @override
  State<_WifiJoin> createState() => _WifiJoinState();
}

class _WifiJoinState extends State<_WifiJoin> {
  late final Stream<List<WifiHost>> _hosts = WifiSyncService.discoverHosts(
    discoveryPort: WifiSyncService.liveDiscoveryPort,
    askPort: WifiSyncService.liveServerPort,
    module: 'live',
  );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<WifiHost>>(
      stream: _hosts,
      builder: (context, snapshot) {
        final hosts = snapshot.data ?? const <WifiHost>[];
        if (hosts.isEmpty) {
          return const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('Buscando enlaces de Transmitir sonido en la red...'),
          );
        }
        return Column(
          children: [
            for (final host in hosts)
              ListTile(
                title: Text(host.name),
                subtitle: Text(host.address),
                onTap: () => widget.onJoin(host.address, host.name),
              ),
          ],
        );
      },
    );
  }
}

class BroadcastHostInvite extends StatelessWidget {
  const BroadcastHostInvite({super.key, required this.result, required this.onRetry});

  final BroadcastInviteResult? result;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final current = result;
    if (current == null) {
      return const Text('Preparando el QR y el código...');
    }
    if (!current.ok) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(current.message ?? 'No se pudo armar el QR.'),
          TextButton(onPressed: onRetry, child: const Text('Reintentar')),
        ],
      );
    }
    final invite = current.invite!;
    final bluetooth = invite.transport == BroadcastTransport.bluetooth;
    return Column(
      children: [
        InviteQr(data: invite.encode(), size: 220),
        const SizedBox(height: 12),
        Text(
          bluetooth ? 'Nombre Bluetooth' : 'Código para unirse',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        SelectableText(
          current.joinCode ?? '',
          key: const ValueKey('join-code'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        if (bluetooth)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Android no deja leer la dirección Bluetooth de este teléfono. '
              'El otro equipo tiene que estar emparejado con este nombre y '
              'elegirlo en la lista, o escanear el QR.',
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: () => Clipboard.setData(
                ClipboardData(text: current.joinCode ?? ''),
              ),
              child: const Text('Copiar código'),
            ),
            TextButton(
              onPressed: () => Clipboard.setData(
                ClipboardData(text: invite.encode()),
              ),
              child: const Text('Copiar enlace'),
            ),
            TextButton(onPressed: onRetry, child: const Text('Actualizar')),
          ],
        ),
      ],
    );
  }
}

/// Ajuste fino de un receptor. Solo aparece en quien transmite.
class _DelayControls extends StatelessWidget {
  const _DelayControls({
    required this.live,
    required this.deviceId,
    required this.name,
  });

  final LiveStreamSession live;
  final String deviceId;
  final String name;

  @override
  Widget build(BuildContext context) {
    final delay = live.delayFor(deviceId);
    return Column(
      key: ValueKey('delay-$deviceId'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$name · ${live.syncLabelFor(deviceId)}'),
        Row(
          children: [
            IconButton(
              key: ValueKey('delay-minus-$deviceId'),
              onPressed: () => unawaited(live.setDeviceDelay(deviceId, delay - 10)),
              icon: const Icon(Icons.remove),
            ),
            Text('$delay ms'),
            IconButton(
              key: ValueKey('delay-plus-$deviceId'),
              onPressed: () => unawaited(live.setDeviceDelay(deviceId, delay + 10)),
              icon: const Icon(Icons.add),
            ),
            TextButton(
              key: ValueKey('delay-reset-$deviceId'),
              onPressed: () => unawaited(live.resetDeviceDelay(deviceId)),
              child: const Text('Restablecer'),
            ),
          ],
        ),
        Slider(
          key: ValueKey('delay-slider-$deviceId'),
          min: live.autoSync ? -200 : -live.manualAdvanceLimitMs.toDouble(),
          max: 500,
          divisions: live.autoSync ? 70 : 56,
          value: delay
              .clamp(
                live.autoSync ? -200 : -live.manualAdvanceLimitMs,
                500,
              )
              .toDouble(),
          label: '$delay ms',
          onChanged: (value) =>
              unawaited(live.setDeviceDelay(deviceId, value.round())),
        ),
      ],
    );
  }
}
