import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'p2p_protocol.dart';

/// Сервис сетевого обнаружения устройств в локальной сети через UDP Broadcast.
class IoP2pDiscoveryService {
  IoP2pDiscoveryService({
    String? peerId,
    this.discoveryPort = P2pProtocol.defaultDiscoveryPort,
  }) : peerId = peerId ?? const Uuid().v4();

  final String peerId;
  final int discoveryPort;

  RawDatagramSocket? _socket;
  Timer? _beaconTimer;
  List<InternetAddress> _broadcastTargets = [InternetAddress('255.255.255.255')];
  DateTime? _lastTargetsRefresh;

  /// Активные хэши досок этого устройства для анонса.
  final Set<String> _advertisedHashes = {};

  final StreamController<DiscoveredPeer> _peerController =
      StreamController<DiscoveredPeer>.broadcast();

  Stream<DiscoveredPeer> get onPeerDiscovered => _peerController.stream;

  /// Фактический UDP-порт, на котором слушает сокет обнаружения.
  @visibleForTesting
  int get boundPort => _socket?.port ?? 0;

  int _tcpPort = 0;

  /// Запускает прослушивание сети и периодическую рассылку маяков.
  Future<void> start({required int tcpPort}) async {
    _tcpPort = tcpPort;
    await stop();

    _socket = await _bindSocket();
    if (_socket == null) return;

    _socket?.broadcastEnabled = true;
    _socket?.listen(_onSocketData);

    await _refreshBroadcastTargets();

    // Периодический маяк каждые 3 секунды
    _beaconTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _tickBeacon(),
    );
    broadcastBeacon();
  }

  Future<RawDatagramSocket?> _bindSocket() async {
    // На Windows reusePort не поддерживается Dart — при передаче true сокет
    // выбрасывал исключение и откатывался на случайный порт 0.
    if (!Platform.isWindows) {
      try {
        return await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          discoveryPort,
          reuseAddress: true,
          reusePort: true,
        );
      } catch (_) {}
    }

    try {
      return await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
      );
    } catch (_) {
      // Если основной порт занят, слушаем на свободном порту
      try {
        return await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      } catch (e) {
        debugPrint('Failed to bind UDP discovery socket: $e');
        return null;
      }
    }
  }

  void _tickBeacon() {
    final now = DateTime.now();
    final last = _lastTargetsRefresh;
    if (last == null || now.difference(last).inSeconds >= 15) {
      unawaited(_refreshBroadcastTargets().then((_) => broadcastBeacon()));
    } else {
      broadcastBeacon();
    }
  }

  Future<void> _refreshBroadcastTargets() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final localAddresses = <InternetAddress>[
        for (final iface in interfaces) ...iface.addresses,
      ];
      _broadcastTargets = computeBroadcastTargets(localAddresses);
      _lastTargetsRefresh = DateTime.now();
    } catch (e) {
      debugPrint('Failed to list network interfaces for P2P broadcast: $e');
      _broadcastTargets = [InternetAddress('255.255.255.255')];
    }
  }

  /// Вычисляет список адресов для UDP-рассылки маяков: общий `255.255.255.255`
  /// и направленные broadcast-адреса `/24` (`a.b.c.255`) для всех локальных
  /// IPv4-интерфейсов. Это позволяет маякам уходить в физическую Wi-Fi/LAN
  /// подсеть даже при активном VPN (с разрешённым доступом к локальной сети).
  @visibleForTesting
  static List<InternetAddress> computeBroadcastTargets(
    Iterable<InternetAddress> localAddresses,
  ) {
    final seen = <String>{'255.255.255.255'};
    final targets = <InternetAddress>[InternetAddress('255.255.255.255')];

    for (final addr in localAddresses) {
      if (addr.type != InternetAddressType.IPv4 || addr.isLoopback) continue;
      final octets = addr.rawAddress;
      if (octets.length != 4) continue;
      final directed = '${octets[0]}.${octets[1]}.${octets[2]}.255';
      if (seen.add(directed)) {
        targets.add(InternetAddress(directed));
      }
    }
    return targets;
  }

  /// Обновляет список зарегистрированных досок для поиска.
  void setAdvertisedBoards(Iterable<String> discoveryHashes) {
    _advertisedHashes.clear();
    _advertisedHashes.addAll(discoveryHashes);
    if (_advertisedHashes.isNotEmpty) {
      broadcastBeacon();
    }
  }

  /// Отправляет одиночный широковещательный маяк по всем локальным подсетям.
  void broadcastBeacon() {
    final socket = _socket;
    if (socket == null || _advertisedHashes.isEmpty || _tcpPort == 0) return;

    final message = jsonEncode({
      't': 'trm_beacon',
      'v': 1,
      'peer': peerId,
      'tcp': _tcpPort,
      'boards': _advertisedHashes.toList(),
    });

    final bytes = utf8.encode(message);
    for (final target in _broadcastTargets) {
      try {
        socket.send(bytes, target, discoveryPort);
      } catch (e) {
        // Ошибка отправки в один интерфейс (например, TUN-адаптер VPN) не
        // должна мешать отправке в остальные локальные подсети.
        debugPrint('UDP broadcast beacon error ($target): $e');
      }
    }
  }

  void _onSocketData(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final socket = _socket;
    if (socket == null) return;

    final datagram = socket.receive();
    if (datagram == null) return;

    try {
      final text = utf8.decode(datagram.data);
      final json = jsonDecode(text) as Map<String, dynamic>;
      if (json['t'] != 'trm_beacon') return;

      final remotePeer = json['peer'] as String?;
      if (remotePeer == null || remotePeer == peerId) return; // Свой же маяк

      final remoteTcp = (json['tcp'] as num?)?.toInt() ?? 0;
      if (remoteTcp <= 0) return;

      final remoteBoards = (json['boards'] as List?)?.cast<String>() ?? [];
      final matches =
          remoteBoards.where((b) => _advertisedHashes.contains(b)).toList();

      if (matches.isNotEmpty) {
        final peer = DiscoveredPeer(
          peerId: remotePeer,
          address: datagram.address.address,
          tcpPort: remoteTcp,
          matchingHashes: matches,
        );
        _peerController.add(peer);
      }
    } catch (_) {
      // Некорректный пакет из сети игнорируем
    }
  }

  /// Останавливает сервис и освобождает сокеты.
  Future<void> stop() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _socket?.close();
    _socket = null;
  }

  void dispose() {
    stop();
    _peerController.close();
  }
}
