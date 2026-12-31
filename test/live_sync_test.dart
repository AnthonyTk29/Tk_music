import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tk_music/domain/live/live_play_schedule.dart';
import 'package:tk_music/domain/live/live_sync_label.dart';
import 'package:tk_music/domain/live/playout_clock.dart';
import 'package:tk_music/domain/sync/clock_offset.dart';
import 'package:tk_music/services/live/live_delay_store.dart';

class _Receiver {
  _Receiver({
    required this.offsetMs,
    required this.driftPerTick,
    required this.latencyMs,
  });

  final int offsetMs;
  final int driftPerTick;
  final int latencyMs;
  final trim = DriftStepper();
  int errorMs = 0;
  int _tick = 0;

  void tick() {
    _tick++;
    // El error audible es el desfase de reloj, la deriva acumulada y lo
    // que el horario no compensó de la latencia, menos el ajuste.
    errorMs = offsetMs + driftPerTick * _tick + (latencyMs - latencyMs) + trim.trimMs;
    trim.apply(errorMs);
  }
}

void main() {
  test('el desfase sale de las mediciones más rápidas', () {
    final clock = ClockOffsetEstimator();
    clock.addRoundTrip(t0: 0, t1: 40, t2: 42, t3: 10);
    clock.addRoundTrip(t0: 100, t1: 130, t2: 131, t3: 104);
    clock.addRoundTrip(t0: 200, t1: 280, t2: 281, t3: 210);
    final sample = clock.finish();
    expect(sample, isNotNull);
    expect(sample!.rttMs, 3);
    expect(clock.measured, isTrue);
  });

  test('la corrección suave no salta un desfase chico de una vez', () {
    final smoother = OffsetSmoother();
    expect(smoother.nudge(10), 10);
    expect(smoother.nudge(20), 12);
    expect(smoother.nudge(20), 14);
  });

  test('con autosync el ajuste manual se suma y no reemplaza el desfase', () {
    const schedule = LivePlaySchedule(
      targetDelayMs: 220,
      manualDelayMs: 30,
      offsetMs: 15,
    );
    expect(schedule.localPlayMs(1000), 1000 + 220 + 30 - 15);
  });

  test('sin autosync solo cuenta el ajuste manual', () {
    const schedule = LivePlaySchedule(
      targetDelayMs: 0,
      manualDelayMs: 40,
      offsetMs: 0,
    );
    expect(schedule.localPlayMs(1000), 1040);
  });

  test('Sincronizado solo se dice si se midió el error de reproducción', () {
    expect(
      liveSyncLabel(
        autoSync: true,
        protocolVersion: 2,
        offsetMs: 12,
      ),
      'Reloj medido · desfase +12 ms',
    );
    expect(
      liveSyncLabel(
        autoSync: true,
        protocolVersion: 2,
        offsetMs: 12,
        playoutErrorMs: 8,
      ),
      'Sincronizado · error 8 ms',
    );
    expect(
      liveSyncLabel(
        autoSync: true,
        protocolVersion: 2,
        playoutErrorMs: 90,
      ),
      'Desfasado · +90 ms',
    );
    expect(
      liveSyncLabel(autoSync: false, protocolVersion: 2),
      'Solo ajuste manual',
    );
  });

  test('la latencia de salida adelanta la escritura', () {
    const schedule = LivePlaySchedule(
      targetDelayMs: 220,
      outputLatencyMs: 30,
    );
    expect(schedule.localPlayMs(1000), 1190);
  });

  test('el error usa el cuadro que suena ahora, no un paquete viejo', () {
    final clock = PlayoutClock();
    // 20 ms a 1000 Hz: 20 cuadros por paquete.
    clock.record(const PlayoutMark(frameStart: 0, frameEnd: 20, audibleAtMs: 1000));
    clock.record(const PlayoutMark(frameStart: 20, frameEnd: 40, audibleAtMs: 1020));
    // El parlante marcó el cuadro 10 en t=990. 20 ms después suena el
    // cuadro 30, que es del segundo paquete, no del primero.
    final error = clock.errorMs(
      framePosition: 10,
      stampWallMs: 990,
      sampleWallMs: 1010,
      sampleRate: 1000,
    );
    // El cuadro 30 tenía que oírse en 1010. El error es 0.
    // Comparar "ahora" con el primer paquete habría dado 10 ms de más
    // aunque el parlante fuera a tiempo.
    expect(error, 0);
  });

  test('dos receptores convergen y una muestra mala no da un salto', () {
    // Cada receptor arranca con otro reloj, otra deriva y otra latencia.
    final receivers = [
      _Receiver(offsetMs: 18, driftPerTick: 1, latencyMs: 24),
      _Receiver(offsetMs: -14, driftPerTick: -1, latencyMs: 40),
    ];
    for (var tick = 0; tick < 40; tick++) {
      for (final receiver in receivers) {
        receiver.tick();
      }
    }
    for (final receiver in receivers) {
      expect(receiver.errorMs.abs(), lessThanOrEqualTo(8));
    }
    final before = receivers.first.trim.trimMs;
    receivers.first.trim.apply(90);
    expect((receivers.first.trim.trimMs - before).abs(), lessThanOrEqualTo(2));
  });

  test('la demora y el autosync se recuerdan', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LiveDelayStore();
    expect(await store.readAutoSync(), isTrue);
    await store.writeAutoSync(false);
    await store.write('guest-1', 25);
    expect(await store.readAutoSync(), isFalse);
    expect(await store.read('guest-1'), 25);
  });
}
