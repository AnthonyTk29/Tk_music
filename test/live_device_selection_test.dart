import 'package:flutter_test/flutter_test.dart';
import 'package:tk_music/domain/live/live_device.dart';

void main() {
  LiveDevice device(String id, {bool live = true}) => LiveDevice(
        id: id,
        name: id,
        supportsLive: live,
      );

  test('solo reciben los prendidos, conectados y con versión de vivo', () {
    final selection = LiveDeviceSelection([
      device('sala'),
      device('celular'),
      device('viejo', live: false),
    ]);
    selection.setEnabled('celular', false);
    expect(selection.receiverIds, {'sala'});
    expect(selection.receivingCount, 1);
  });

  test('apagar el interruptor saca al dispositivo del envío', () {
    final selection = LiveDeviceSelection([device('pc')]);
    expect(selection['pc']!.receivesLive, isTrue);
    selection.setEnabled('pc', false);
    expect(selection.receiverIds, isEmpty);
  });

  test('el interruptor guarda la intención aunque falte la confirmación', () {
    final selection = LiveDeviceSelection([
      LiveDevice(
        id: 'nuevo',
        name: 'nuevo',
        supportsLive: false,
        enabled: false,
        linkState: 'checking',
      ),
    ]);
    selection.setEnabled('nuevo', true);
    expect(selection['nuevo']!.enabled, isTrue);
    expect(selection.receiverIds, isEmpty);
  });

  test('una versión incompatible no se puede prender', () {
    final selection = LiveDeviceSelection([
      LiveDevice(
        id: 'viejo',
        name: 'viejo',
        supportsLive: false,
        enabled: false,
        linkState: 'incompatible',
      ),
    ]);
    selection.setEnabled('viejo', true);
    expect(selection['viejo']!.enabled, isFalse);
    expect(selection.receiverIds, isEmpty);
  });

  test('el volumen queda entre 0 y 100', () {
    final selection = LiveDeviceSelection([device('pc')]);
    selection.setVolume('pc', 140);
    expect(selection['pc']!.volume, 100);
    selection.setVolume('pc', -4);
    expect(selection['pc']!.volume, 0);
  });

  test('al reconectar se conservan interruptor y volumen', () {
    final selection = LiveDeviceSelection([device('pc')]);
    selection.setEnabled('pc', false);
    selection.setVolume('pc', 35);
    selection.syncConnected(const []);
    expect(selection['pc']!.connected, isFalse);
    expect(selection.receiverIds, isEmpty);
    selection.syncConnected([device('pc')]);
    expect(selection['pc']!.enabled, isFalse);
    expect(selection['pc']!.volume, 35);
    expect(selection['pc']!.connected, isTrue);
  });
}
