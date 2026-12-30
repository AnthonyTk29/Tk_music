import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/domain/broadcast/broadcast_join_code.dart';
import 'package:tk_music/services/bluetooth_sync_bridge.dart';
import 'package:tk_music/services/broadcast/broadcast_session.dart';
import 'package:tk_music/services/wifi_sync_transport.dart';

enum BroadcastInviteProblem { noWifi, bluetoothOff, noBluetoothName }

class BroadcastInviteResult {
  const BroadcastInviteResult.ok(this.invite, this.joinCode)
      : problem = null,
        message = null;

  const BroadcastInviteResult.fail(this.problem, this.message)
      : invite = null,
        joinCode = null;

  final BroadcastInvite? invite;
  final String? joinCode;
  final BroadcastInviteProblem? problem;
  final String? message;

  bool get ok => invite != null;
}

/// Arma la invitación del anfitrión una vez por intento.
class BroadcastInviteLoader {
  Future<BroadcastInviteResult> load({
    required BroadcastSession session,
    required String room,
  }) async {
    if (session.isWifi) {
      final addresses = await WifiSyncService.localWifiAddresses();
      if (addresses.isEmpty) {
        return const BroadcastInviteResult.fail(
          BroadcastInviteProblem.noWifi,
          'No hay una dirección Wi-Fi. Conecta este teléfono a la misma red que el otro y reintenta.',
        );
      }
      final port = session.wifiPort ?? WifiSyncService.liveServerPort;
      final invite = BroadcastInvite(
        transport: BroadcastTransport.wifi,
        room: room,
        addresses: addresses,
        port: port,
      );
      return BroadcastInviteResult.ok(
        invite,
        BroadcastJoinCode.wifi(addresses.first, port),
      );
    }

    final local = await BluetoothSyncService(
      serviceUuid: BluetoothSyncService.liveServiceUuid,
      serviceName: 'tk_music_live',
      windowsChannel: 23,
    ).localAdapter();
    if (local.name == null && local.address == null) {
      return const BroadcastInviteResult.fail(
        BroadcastInviteProblem.noBluetoothName,
        'No se pudo leer el nombre Bluetooth de este dispositivo. Enciende Bluetooth y reintenta.',
      );
    }
    final invite = BroadcastInvite(
      transport: BroadcastTransport.bluetooth,
      room: room,
      bluetoothName: local.name,
      bluetoothAddress: local.address,
      bluetoothChannel: local.channel ?? 23,
    );
    return BroadcastInviteResult.ok(invite, local.name ?? local.address);
  }
}
