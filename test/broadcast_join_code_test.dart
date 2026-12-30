import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/broadcast/broadcast_invite.dart';
import 'package:tk_music/domain/broadcast/broadcast_join_code.dart';
import 'package:tk_music/services/sync_invite.dart';

void main() {
  test('el código Wi-Fi se arma y se vuelve a leer', () {
    final code = BroadcastJoinCode.wifi('192.168.1.10', 47820);
    expect(code, '192.168.1.10:47820');
    final parsed = BroadcastJoinCode.parse(code);
    expect(parsed.kind, BroadcastJoinKind.wifi);
    expect(parsed.address, code);
  });

  test('el enlace tkmusic://live se reconoce', () {
    const invite = BroadcastInvite(
      transport: BroadcastTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47820,
    );
    final parsed = BroadcastJoinCode.parse(invite.encode());
    expect(parsed.kind, BroadcastJoinKind.liveLink);
    expect(parsed.invite?.port, 47820);
  });

  test('entradas inválidas y el enlace de Sincronizar se rechazan', () {
    expect(BroadcastJoinCode.parse('').kind, BroadcastJoinKind.invalid);
    expect(BroadcastJoinCode.parse('999.1.1.1:47820').kind,
        BroadcastJoinKind.invalid);
    expect(BroadcastJoinCode.parse('192.168.1.10:99999').kind,
        BroadcastJoinKind.invalid);
    const sync = SyncInvite(
      transport: InviteTransport.wifi,
      room: 'Sala',
      addresses: ['192.168.1.10'],
      port: 47810,
    );
    final parsed = BroadcastJoinCode.parse(sync.encode());
    expect(parsed.kind, BroadcastJoinKind.sync);
    expect(parsed.message, contains('Sincronizar'));
  });

  test('un nombre Bluetooth con espacios se acepta', () {
    final parsed = BroadcastJoinCode.parse('Infinix SMART 9');
    expect(parsed.kind, BroadcastJoinKind.bluetoothName);
    expect(parsed.bluetoothName, 'Infinix SMART 9');
  });

  test('sin direcciones Wi-Fi no hay código de enlace', () {
    const invite = BroadcastInvite(
      transport: BroadcastTransport.wifi,
      room: 'Sala',
      addresses: [],
      port: 47820,
    );
    expect(BroadcastInvite.parse(invite.encode()), isNull);
  });
}
