import 'package:flutter/foundation.dart';

import 'package:tk_music/services/bluetooth_sync_bridge.dart';

/// Un dispositivo del enlace de Transmitir sonido.
class LivePeer {
  const LivePeer({required this.address, required this.name});

  final String address;
  final String name;
}

/// Enlace que usa el audio en vivo. No conoce la cola de Sincronizar.
abstract class LiveLink extends ChangeNotifier {
  bool get isHost;
  bool get isGuest;
  bool get isWifi;
  bool get linkOpen;
  String get transportLabel;
  String? get hostAddress;
  String? get hostName;
  int get latencyMs;
  int get connectedGuestCount;
  List<LivePeer> get guests;
  Map<String, int> get liveVersions;

  void Function(LiveFrameEvent event)? onLiveFrame;
  void Function(Map<String, dynamic> message, String from)? onLiveControl;

  Future<void> sendControlToGuest(String address, Map<String, dynamic> payload);
  Future<void> sendLiveControlTo(String address, Map<String, dynamic> payload);
  Future<void> sendLivePacketTo(String address, List<int> packet);
}
