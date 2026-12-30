import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/presentation/pages/qr_scan_screen.dart';
import 'package:tk_music/presentation/widgets/app_header.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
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
  const BroadcastScreen({super.key});

  @override
  State<BroadcastScreen> createState() => _BroadcastScreenState();
}

class _BroadcastScreenState extends State<BroadcastScreen> {
  BroadcastSession? _session;
  bool _useWifi = BroadcastSettings.instance.useWifi;
  String _deviceName = 'Este dispositivo';
  List<PairedBluetoothDevice>? _devices;
  String? _permissionError;
  String? _error;
  bool _guest = false;

  @override
  void initState() {
    super.initState();
    final current = BroadcastSession.active ?? BroadcastSession.held;
    if (current != null && current.isActive) {
      _session = current;
      current.addListener(_onSession);
    }
    unawaited(_loadName());
  }

  Future<void> _loadName() async {
    final name = await localDeviceName();
    if (mounted && name != null) setState(() => _deviceName = name);
  }

  void _onSession() {
    final session = _session;
    if (session == null || session.isActive || !mounted) return;
    setState(() => _session = null);
  }

  @override
  void dispose() {
    final session = _session;
    session?.removeListener(_onSession);
    if (session != null &&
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

  Future<bool> _ensureBluetooth() async {
    if (!isAndroidPlatform) return true;
    final status = await Permission.bluetoothConnect.request();
    if (status.isGranted) return true;
    setState(() => _permissionError =
        'Hace falta el permiso de Bluetooth para enlazar dispositivos.');
    return false;
  }

  Future<void> _startHost() async {
    if (!await _closeSyncIfNeeded()) return;
    if (!_useWifi && !await _ensureBluetooth()) return;
    final session = BroadcastSession(
      transport: broadcastTransport(wifi: _useWifi, deviceName: _deviceName),
      localName: _deviceName,
    );
    try {
      await session.startHost();
    } catch (e) {
      await session.stop();
      if (mounted) {
        setState(() => _error = 'No se pudo abrir el enlace. Revisa la conexión.');
      }
      return;
    }
    _attachLive(session);
    session.addListener(_onSession);
    if (mounted) setState(() => _session = session);
  }

  Future<void> _joinWifi(String address, String name) async {
    if (!await _closeSyncIfNeeded()) return;
    await _join(address, name);
  }

  Future<void> _joinBluetooth(PairedBluetoothDevice device) async {
    if (!await _closeSyncIfNeeded()) return;
    if (!await _ensureBluetooth()) return;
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
        setState(() => _error = 'No se pudo unir al anfitrión.');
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
    if (!await _ensureBluetooth()) return;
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
    if (!await _ensureBluetooth()) return;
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
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _startHost,
          child: const Text('Crear enlace'),
        ),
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
      animation: Listenable.merge([session, if (session.live != null) session.live!]),
      builder: (context, _) {
        final live = session.live;
        final devices = live?.selection.devices ?? const [];
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(session.statusMessage ?? 'Enlace abierto',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text(
              'Ya están enlazados. Puedes abrir otra app y tocar Transmitir, '
              'o hacerlo desde aquí. No hace falta elegir una canción.',
            ),
            if (session.isHost && session.hostingReady) ...[
              const SizedBox(height: 16),
              _BroadcastQr(session: session, room: _deviceName),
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
                  value: device.enabled,
                  onChanged: device.supportsLive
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
              onPressed: live == null
                  ? null
                  : () => unawaited(live.transmitting
                      ? live.stopTransmit()
                      : live.startTransmit()),
              child: Text(live?.transmitting == true ? 'Detener' : 'Transmitir'),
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

class _BroadcastQr extends StatelessWidget {
  const _BroadcastQr({required this.session, required this.room});

  final BroadcastSession session;
  final String room;

  Future<BroadcastInvite?> _invite() async {
    if (session.isWifi) {
      final addresses = await WifiSyncService.localAddresses();
      if (addresses.isEmpty) return null;
      return BroadcastInvite(
        transport: BroadcastTransport.wifi,
        room: room,
        addresses: addresses,
        port: session.wifiPort ?? WifiSyncService.liveServerPort,
      );
    }
    final local = await BluetoothSyncService(
      serviceUuid: BluetoothSyncService.liveServiceUuid,
      serviceName: 'tk_music_live',
      windowsChannel: 23,
    ).localAdapter();
    if (local.name == null && local.address == null) return null;
    return BroadcastInvite(
      transport: BroadcastTransport.bluetooth,
      room: room,
      bluetoothName: local.name,
      bluetoothAddress: local.address,
      bluetoothChannel: local.channel ?? 23,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<BroadcastInvite?>(
      future: _invite(),
      builder: (context, snapshot) {
        final invite = snapshot.data;
        if (invite == null) {
          return const Text('Preparando el QR de Transmitir sonido...');
        }
        return Column(
          children: [
            QrImageView(data: invite.encode(), size: 180),
            const SizedBox(height: 8),
            const Text('Este QR es solo de Transmitir sonido.'),
          ],
        );
      },
    );
  }
}
