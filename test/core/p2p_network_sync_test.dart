import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:transmitter/core/p2p/p2p_discovery_io.dart';
import 'package:transmitter/core/p2p/p2p_protocol.dart';
import 'package:transmitter/core/p2p/p2p_sync_engine.dart';
import 'package:transmitter/core/p2p/platform_p2p_sync.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/providers/p2p/p2p_storage_io.dart';
import 'package:transmitter/core/vault/vault_key.dart';

void main() {
  group('P2P Network Sync (TCP + Discovery)', () {
    late Directory dirA;
    late Directory dirB;
    late IoP2pStorage storageA;
    late IoP2pStorage storageB;
    late IoP2pSyncService syncServiceA;
    late IoP2pSyncService syncServiceB;

    final key = VaultKey(
      secret: List<int>.generate(32, (i) => i + 1),
      provider: CloudProviderId.p2p,
      label: 'Тестовая P2P доска',
    );

    setUp(() {
      dirA = Directory.systemTemp.createTempSync('p2p_sync_test_a_');
      dirB = Directory.systemTemp.createTempSync('p2p_sync_test_b_');
      storageA = IoP2pStorage(dirA);
      storageB = IoP2pStorage(dirB);

      syncServiceA = IoP2pSyncService(storage: storageA, peerId: 'peer_aaa');
      syncServiceB = IoP2pSyncService(storage: storageB, peerId: 'peer_bbb');
    });

    tearDown(() async {
      syncServiceA.dispose();
      syncServiceB.dispose();
      if (dirA.existsSync()) dirA.deleteSync(recursive: true);
      if (dirB.existsSync()) dirB.deleteSync(recursive: true);
    });

    test('двусторонняя синхронизация постов и файлов между двумя узлами', () async {
      final portB = await syncServiceB.start();
      await syncServiceA.start();

      final hashA = await syncServiceA.registerBoard(key);
      final hashB = await syncServiceB.registerBoard(key);
      expect(hashA, hashB);

      final entryA = syncServiceA.boardEntryByHash(hashA)!;
      final entryB = syncServiceB.boardEntryByHash(hashB)!;
      expect(entryA.vaultFolder, entryB.vaultFolder);

      final vaultFolder = entryA.vaultFolder;

      // 1. Узел A создает пост и вложение
      await storageA.upload('$vaultFolder/posts/1000_postA.post', Uint8List.fromList([1, 2, 3]));
      await storageA.upload('$vaultFolder/files/attachmentA.bin', Uint8List.fromList([4, 5, 6, 7]));

      // 2. Узел B создает свой пост
      await storageB.upload('$vaultFolder/posts/2000_postB.post', Uint8List.fromList([8, 9, 10]));

      // 3. Узел A инициирует синхронизацию с B (peer_aaa < peer_bbb)
      final peerB = DiscoveredPeer(
        peerId: 'peer_bbb',
        address: '127.0.0.1',
        tcpPort: portB,
        matchingHashes: [hashA],
      );

      var syncedAtA = false;
      var syncedAtB = false;

      syncServiceA.onBoardSynced.listen((f) {
        if (f == vaultFolder) syncedAtA = true;
      });
      syncServiceB.onBoardSynced.listen((f) {
        if (f == vaultFolder) syncedAtB = true;
      });

      await syncServiceA.syncWithPeer(peerB);

      // Проверяем: узел A получил пост от B!
      final postsAtA = await storageA.listFiles('$vaultFolder/posts');
      final namesAtA = postsAtA.map((p) => p.name).toSet();
      expect(namesAtA, contains('1000_postA.post'));
      expect(namesAtA, contains('2000_postB.post'));
      expect(syncedAtA, isTrue);

      // Проверяем: узел B получил пост и файл от A!
      final postsAtB = await storageB.listFiles('$vaultFolder/posts');
      final namesAtB = postsAtB.map((p) => p.name).toSet();
      expect(namesAtB, contains('1000_postA.post'));
      expect(namesAtB, contains('2000_postB.post'));

      final filesAtB = await storageB.listFiles('$vaultFolder/files');
      final fileNamesAtB = filesAtB.map((f) => f.name).toSet();
      expect(fileNamesAtB, contains('attachmentA.bin'));

      final downloadedContent = await storageB.download('$vaultFolder/files/attachmentA.bin');
      expect(downloadedContent, Uint8List.fromList([4, 5, 6, 7]));
      expect(syncedAtB, isTrue);
    });

    test('P2pProtocol вычисляет одинаковые хэши для одинаковых ключей', () {
      final hash1 = P2pProtocol.discoveryHash(key.secret);
      final hash2 = P2pProtocol.discoveryHash(List.from(key.secret));
      expect(hash1, hash2);

      final diffKey = List<int>.filled(32, 99);
      final hashDiff = P2pProtocol.discoveryHash(diffKey);
      expect(hashDiff, isNot(hash1));
    });

    test('P2pProtocol рукопожатие успешно проверяет HMAC доказательство', () {
      const nonce = 'random_test_nonce_123';
      final proof = P2pProtocol.computeAuthProof(key.secret, nonce);

      expect(P2pProtocol.verifyAuthProof(key.secret, nonce, proof), isTrue);
      expect(P2pProtocol.verifyAuthProof(key.secret, 'wrong_nonce', proof), isFalse);
      expect(
        P2pProtocol.verifyAuthProof(List.filled(32, 0), nonce, proof),
        isFalse,
      );
    });

    test('P2pSyncEngine регистрирует доски и отслеживает активных пиров', () async {
      final engine = P2pSyncEngine(
        storage: storageA,
        peerId: 'peer_engine',
        sync: syncServiceA,
      );

      expect(engine.isRunning, isFalse);
      await engine.registerVault(key);
      expect(engine.isRunning, isTrue);
      expect(engine.activePeersFor(key), 0);

      // Эмулируем обнаружение пира
      final hash = P2pProtocol.discoveryHash(key.secret);
      final discoveredPeer = DiscoveredPeer(
        peerId: 'remote_peer_1',
        address: '127.0.0.1',
        tcpPort: 12345,
        matchingHashes: [hash],
      );

      // Внутренний обработчик обнаружения пира
      engine.handlePeerDiscovered(discoveredPeer);
      expect(engine.activePeersFor(key), 1);

      engine.unregisterVault(key);
      expect(engine.activePeersFor(key), 0);
      expect(engine.isRunning, isFalse);
      engine.dispose();
    });

    test('P2pSyncEngine без явного peerId назначает один peerId для discovery и sync', () {
      final engine = P2pSyncEngine(storage: storageA);
      addTearDown(engine.dispose);

      expect(engine.discovery.peerId, isNotEmpty);
      expect(engine.sync.peerId, engine.discovery.peerId);
    });

    test('синхронизация открытой доски с разными локальными именами папок через vaultFolderResolver', () async {
      final plainKey = VaultKey(
        secret: List<int>.generate(32, (i) => i + 40),
        provider: CloudProviderId.p2p,
        label: 'Открытая P2P',
        isEncrypted: false,
      );

      final customA = IoP2pSyncService(
        storage: storageA,
        peerId: 'peer_aaa',
        vaultFolderResolver: (_) async => 'Папка на ПК [1111]',
      );
      final customB = IoP2pSyncService(
        storage: storageB,
        peerId: 'peer_bbb',
        vaultFolderResolver: (_) async => 'Папка на телефоне [2222]',
      );
      addTearDown(() {
        customA.dispose();
        customB.dispose();
      });

      final portB = await customB.start();
      await customA.start();

      final hashA = await customA.registerBoard(plainKey);
      final hashB = await customB.registerBoard(plainKey);
      expect(hashA, hashB);

      await storageA.upload(
        'Папка на ПК [1111]/posts/100_a.json',
        Uint8List.fromList([11, 22]),
      );
      await storageA.upload(
        'Папка на ПК [1111]/files/doc.txt',
        Uint8List.fromList([33, 44, 55]),
      );
      await storageB.upload(
        'Папка на телефоне [2222]/posts/200_b.json',
        Uint8List.fromList([66, 77]),
      );

      await customA.syncWithPeer(
        DiscoveredPeer(
          peerId: 'peer_bbb',
          address: '127.0.0.1',
          tcpPort: portB,
          matchingHashes: [hashA],
        ),
      );

      final postsA = await storageA.listFiles('Папка на ПК [1111]/posts');
      expect(postsA.map((e) => e.name), containsAll(['100_a.json', '200_b.json']));

      final postsB = await storageB.listFiles('Папка на телефоне [2222]/posts');
      expect(postsB.map((e) => e.name), containsAll(['100_a.json', '200_b.json']));

      final downloaded = await storageB.download('Папка на телефоне [2222]/files/doc.txt');
      expect(downloaded, Uint8List.fromList([33, 44, 55]));
    });

    test('синхронизация нескольких P2P-досок с одним пиром за один вызов syncWithPeer', () async {
      final key2 = VaultKey(
        secret: List<int>.generate(32, (i) => 200 - i),
        provider: CloudProviderId.p2p,
        label: 'Вторая P2P доска',
      );

      final portB = await syncServiceB.start();
      await syncServiceA.start();

      final hash1 = await syncServiceA.registerBoard(key);
      await syncServiceB.registerBoard(key);
      final hash2 = await syncServiceA.registerBoard(key2);
      await syncServiceB.registerBoard(key2);

      final folder1 = syncServiceA.boardEntryByHash(hash1)!.vaultFolder;
      final folder2 = syncServiceA.boardEntryByHash(hash2)!.vaultFolder;

      await storageA.upload('$folder1/posts/p1.post', Uint8List.fromList([1, 2]));
      await storageB.upload('$folder2/posts/p2.post', Uint8List.fromList([3, 4]));

      await syncServiceA.syncWithPeer(
        DiscoveredPeer(
          peerId: 'peer_bbb',
          address: '127.0.0.1',
          tcpPort: portB,
          matchingHashes: [hash1, hash2],
        ),
      );

      final posts1B = await storageB.listFiles('$folder1/posts');
      expect(posts1B.map((e) => e.name), contains('p1.post'));

      final posts2A = await storageA.listFiles('$folder2/posts');
      expect(posts2A.map((e) => e.name), contains('p2.post'));
    });

    test('узел с большим peerId может инициировать синхронизацию при force: true', () async {
      final portA = await syncServiceA.start();
      await syncServiceB.start();

      final hash = await syncServiceA.registerBoard(key);
      await syncServiceB.registerBoard(key);
      final folder = syncServiceA.boardEntryByHash(hash)!.vaultFolder;

      await storageA.upload('$folder/posts/from_a.post', Uint8List.fromList([9, 8, 7]));

      await syncServiceB.syncWithPeer(
        DiscoveredPeer(
          peerId: 'peer_aaa',
          address: '127.0.0.1',
          tcpPort: portA,
          matchingHashes: [hash],
        ),
        force: true,
      );

      final postsAtB = await storageB.listFiles('$folder/posts');
      expect(postsAtB.map((e) => e.name), contains('from_a.post'));
    });

    test('IoP2pDiscoveryService привязывается к указанному UDP-порту без ошибки reusePort', () async {
      // Находим свободный UDP-порт и передаём его явно
      final probe = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      final testPort = probe.port;
      probe.close();

      final discovery = IoP2pDiscoveryService(
        peerId: 'peer_disc_test',
        discoveryPort: testPort,
      );
      addTearDown(discovery.dispose);

      await discovery.start(tcpPort: 50000);
      expect(discovery.boundPort, testPort);
    });

    test('computeBroadcastTargets добавляет направленные broadcast-адреса подсетей', () {
      final targets = IoP2pDiscoveryService.computeBroadcastTargets([
        InternetAddress('127.0.0.1'), // loopback — игнорируем
        InternetAddress('192.168.31.10'), // LAN/Wi-Fi
        InternetAddress('192.168.31.25'), // та же подсеть — дедуплицируется
        InternetAddress('10.8.0.2'), // VPN / вторая подсеть
        InternetAddress('::1'), // IPv6 — игнорируем
      ]);

      expect(
        targets.map((a) => a.address).toList(),
        ['255.255.255.255', '192.168.31.255', '10.8.0.255'],
      );
    });
  });
}
