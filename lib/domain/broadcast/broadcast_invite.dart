/// Por dónde se une el invitado de Transmitir sonido.
enum BroadcastTransport { wifi, bluetooth }

/// QR de Transmitir sonido. Usa `tkmusic://live`, distinto del
/// `tkmusic://join` de Sincronizar, para que un código no abra el otro módulo.
class BroadcastInvite {
  const BroadcastInvite({
    required this.transport,
    required this.room,
    this.addresses = const [],
    this.port,
    this.bluetoothName,
    this.bluetoothAddress,
    this.bluetoothChannel,
  });

  final BroadcastTransport transport;
  final String room;
  final List<String> addresses;
  final int? port;
  final String? bluetoothName;
  final String? bluetoothAddress;
  final int? bluetoothChannel;

  static const scheme = 'tkmusic';
  static const host = 'live';

  String encode() => Uri(
        scheme: scheme,
        host: host,
        queryParameters: {
          'v': '1',
          'm': 'live',
          't': transport == BroadcastTransport.wifi ? 'wifi' : 'bt',
          'n': room,
          if (addresses.isNotEmpty) 'h': addresses.join(','),
          if (port != null) 'p': '$port',
          if (bluetoothName != null) 'b': bluetoothName!,
          if (bluetoothAddress != null) 'a': bluetoothAddress!,
          if (bluetoothChannel != null) 'c': '$bluetoothChannel',
        },
      ).toString();

  /// `null` si no es un QR de Transmitir sonido.
  static BroadcastInvite? parse(String? text) {
    final uri = Uri.tryParse(text?.trim() ?? '');
    if (uri == null || uri.scheme != scheme || uri.host != host) return null;
    final q = uri.queryParameters;
    if (q['m'] != null && q['m'] != 'live') return null;
    final room = (q['n'] ?? '').trim();
    switch (q['t']) {
      case 'wifi':
        final addresses = (q['h'] ?? '')
            .split(',')
            .map((a) => a.trim())
            .where(_isIpv4)
            .toList();
        if (addresses.isEmpty) return null;
        return BroadcastInvite(
          transport: BroadcastTransport.wifi,
          room: room,
          addresses: addresses,
          port: int.tryParse(q['p'] ?? ''),
        );
      case 'bt':
        final name = q['b']?.trim();
        final address = q['a']?.trim();
        if ((name == null || name.isEmpty) &&
            (address == null || address.isEmpty)) {
          return null;
        }
        return BroadcastInvite(
          transport: BroadcastTransport.bluetooth,
          room: room,
          bluetoothName: name == null || name.isEmpty ? null : name,
          bluetoothAddress: address == null || address.isEmpty ? null : address,
          bluetoothChannel: int.tryParse(q['c'] ?? ''),
        );
      default:
        return null;
    }
  }

  /// El QR es de TK Music, pero de Sincronizar.
  static bool isSyncInvite(String? text) {
    final uri = Uri.tryParse(text?.trim() ?? '');
    return uri != null && uri.scheme == scheme && uri.host == 'join';
  }

  static bool _isIpv4(String text) {
    final parts = text.split('.');
    return parts.length == 4 &&
        parts.every((p) {
          final n = int.tryParse(p);
          return n != null && n >= 0 && n <= 255;
        });
  }
}
