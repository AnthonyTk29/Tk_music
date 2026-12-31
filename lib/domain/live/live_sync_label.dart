/// Texto de alineación. "Sincronizado" solo si se midió el error de
/// reproducción y quedó dentro de [toleranceMs]. Si solo hay reloj, no
/// se afirma que el parlante ya esté alineado.
String liveSyncLabel({
  required bool autoSync,
  required int protocolVersion,
  int? peerVersion,
  int? offsetMs,
  int? playoutErrorMs,
  int toleranceMs = 40,
}) {
  if (!autoSync) return 'Solo ajuste manual';
  if (peerVersion != null && peerVersion < protocolVersion) {
    return 'Actualiza TK Music en ese equipo';
  }
  if (playoutErrorMs != null) {
    if (playoutErrorMs.abs() <= toleranceMs) {
      return 'Sincronizado · error $playoutErrorMs ms';
    }
    final sign = playoutErrorMs > 0 ? '+' : '';
    return 'Desfasado · $sign$playoutErrorMs ms';
  }
  if (offsetMs == null) return 'Sincronizando';
  final sign = offsetMs > 0 ? '+' : '';
  return 'Reloj medido · desfase $sign$offsetMs ms';
}
