import 'broadcast_invite.dart';

/// Resultado de leer lo que el invitado escribió o pegó.
class BroadcastJoinInput {
  const BroadcastJoinInput._({
    required this.kind,
    this.address,
    this.invite,
    this.bluetoothName,
    this.message,
  });

  final BroadcastJoinKind kind;
  final String? address;
  final BroadcastInvite? invite;
  final String? bluetoothName;
  final String? message;

  bool get ok =>
      kind == BroadcastJoinKind.wifi ||
      kind == BroadcastJoinKind.liveLink ||
      kind == BroadcastJoinKind.bluetoothName;
}

enum BroadcastJoinKind { wifi, liveLink, bluetoothName, sync, invalid }

/// Código corto de Wi-Fi: `IP:puerto`. Alcanza para conectarse.
class BroadcastJoinCode {
  static String wifi(String address, int port) => '$address:$port';

  static BroadcastJoinInput parse(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) {
      return const BroadcastJoinInput._(
        kind: BroadcastJoinKind.invalid,
        message: 'Escribe el código o pega el enlace.',
      );
    }
    if (BroadcastInvite.isSyncInvite(text)) {
      return const BroadcastJoinInput._(
        kind: BroadcastJoinKind.sync,
        message:
            'Ese enlace es de Sincronizar, no de Transmitir sonido. Ábrelo desde Sincronizar.',
      );
    }
    final invite = BroadcastInvite.parse(text);
    if (invite != null) {
      return BroadcastJoinInput._(
        kind: BroadcastJoinKind.liveLink,
        invite: invite,
      );
    }
    final wifi = _wifi(text);
    if (wifi != null) {
      return BroadcastJoinInput._(
        kind: BroadcastJoinKind.wifi,
        address: wifi,
      );
    }
    if (text.contains(':')) {
      return const BroadcastJoinInput._(
        kind: BroadcastJoinKind.invalid,
        message: 'Ese código Wi-Fi no es válido. Usa la forma 192.168.1.10:47820.',
      );
    }
    if (text.contains('://') || text.contains(' ')) {
      return const BroadcastJoinInput._(
        kind: BroadcastJoinKind.invalid,
        message: 'Ese código no es de Transmitir sonido.',
      );
    }
    return BroadcastJoinInput._(
      kind: BroadcastJoinKind.bluetoothName,
      bluetoothName: text,
    );
  }

  static String? _wifi(String text) {
    final colon = text.lastIndexOf(':');
    if (colon <= 0) return null;
    final host = text.substring(0, colon);
    final port = int.tryParse(text.substring(colon + 1));
    if (!_ipv4(host) || port == null || port < 1 || port > 65535) return null;
    return '$host:$port';
  }

  static bool _ipv4(String text) {
    final parts = text.split('.');
    return parts.length == 4 &&
        parts.every((part) {
          final n = int.tryParse(part);
          return n != null && n >= 0 && n <= 255;
        });
  }
}
