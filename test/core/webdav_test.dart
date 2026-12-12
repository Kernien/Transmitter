import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/storage/cloud_connection_service.dart';
import 'package:transmitter/core/storage/cloud_provider_adapter.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/cloud_storage.dart';
import 'package:transmitter/core/storage/providers/webdav/webdav_adapter.dart';
import 'package:transmitter/core/storage/providers/webdav/webdav_storage.dart';

/// Мини-сервер WebDAV в памяти: достаточно для проверки хранилища.
class FakeDavServer {
  FakeDavServer({this.user = 'me', this.password = 'pw'});

  final String user;
  final String password;
  final Set<String> folders = {''};
  final Map<String, Uint8List> files = {};
  final List<String> log = [];

  late final http.Client client = MockClient((request) async {
    log.add('${request.method} ${request.url.path}');
    final expected = 'Basic ${base64.encode(utf8.encode('$user:$password'))}';
    if (request.headers['Authorization'] != expected) {
      return http.Response('no', 401);
    }
    final path = _path(request.url);
    switch (request.method) {
      case 'MKCOL':
        if (folders.contains(path) || files.containsKey(path)) {
          return http.Response('', 405);
        }
        if (!folders.contains(_parent(path))) return http.Response('', 409);
        folders.add(path);
        return http.Response('', 201);
      case 'PROPFIND':
        if (!folders.contains(path)) return http.Response('', 404);
        final depth = request.headers['Depth'];
        final buffer = StringBuffer(
          '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">',
        );
        buffer.write(_entry(path, folder: true));
        if (depth == '1') {
          for (final f in folders) {
            if (f.isNotEmpty && _parent(f) == path) {
              buffer.write(_entry(f, folder: true));
            }
          }
          for (final e in files.entries) {
            if (_parent(e.key) == path) {
              buffer.write(_entry(e.key, size: e.value.length));
            }
          }
        }
        buffer.write('</d:multistatus>');
        return http.Response(buffer.toString(), 207);
      case 'PUT':
        if (!folders.contains(_parent(path))) return http.Response('', 409);
        files[path] = request.bodyBytes;
        return http.Response('', 201);
      case 'GET':
        final bytes = files[path];
        return bytes == null
            ? http.Response('', 404)
            : http.Response.bytes(bytes, 200);
      case 'DELETE':
        if (files.remove(path) != null) return http.Response('', 204);
        if (folders.remove(path)) return http.Response('', 204);
        return http.Response('', 404);
      case 'MOVE':
        final target = _path(Uri.parse(request.headers['Destination']!));
        if (!folders.contains(path)) return http.Response('', 404);
        if (folders.contains(target)) return http.Response('', 412);
        folders.remove(path);
        folders.add(target);
        for (final key in files.keys.toList()) {
          if (key.startsWith('$path/')) {
            files[target + key.substring(path.length)] = files.remove(key)!;
          }
        }
        return http.Response('', 201);
    }
    return http.Response('', 405);
  });

  static String _path(Uri uri) {
    final decoded = Uri.decodeFull(uri.path);
    final trimmed = decoded.replaceAll(RegExp(r'^/+|/+$'), '');
    return trimmed;
  }

  static String _parent(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  static String _entry(String path, {bool folder = false, int size = 0}) {
    final href = '/${path.split('/').map(Uri.encodeComponent).join('/')}'
        '${folder && path.isNotEmpty ? '/' : ''}';
    return '<d:response><d:href>$href</d:href><d:propstat><d:prop>'
        '${folder ? '<d:resourcetype><d:collection/></d:resourcetype>' : '<d:resourcetype/><d:getcontentlength>$size</d:getcontentlength>'}'
        '</d:prop></d:propstat></d:response>';
  }
}

WebDavStorage storageFor(FakeDavServer server) => WebDavStorage(
  credentials: WebDavCredentials(
    serverUrl: 'https://dav.example.com',
    username: server.user,
    password: server.password,
  ),
  client: server.client,
);

void main() {
  group('WebDavStorage', () {
    test('ensureFolder создаёт вложенные папки внутри папки Transmitter', () async {
      final server = FakeDavServer();
      final storage = storageFor(server);
      await storage.ensureFolder('vault/files');
      expect(server.folders, containsAll(['Transmitter', 'Transmitter/vault', 'Transmitter/vault/files']));
      // Повторный вызов не шлёт лишних запросов.
      final before = server.log.length;
      await storage.ensureFolder('vault/files');
      expect(server.log.length, before);
    });

    test('загрузка, список, чтение и удаление файла', () async {
      final server = FakeDavServer();
      final storage = storageFor(server);
      await storage.ensureFolder('v');
      await storage.upload('v/файл с пробелом.bin', Uint8List.fromList([1, 2, 3]));
      final files = await storage.listFiles('v');
      expect(files.single.name, 'файл с пробелом.bin');
      expect(files.single.size, 3);
      expect(await storage.download('v/файл с пробелом.bin'), [1, 2, 3]);
      await storage.delete('v/файл с пробелом.bin');
      expect(await storage.listFiles('v'), isEmpty);
      // Удаление несуществующего файла ничего не делает.
      await storage.delete('v/нет.bin');
    });

    test('потоковая загрузка и скачивание с прогрессом', () async {
      final server = FakeDavServer();
      final storage = storageFor(server);
      await storage.ensureFolder('v');
      final progress = <int>[];
      await storage.uploadStream(
        'v/big.bin',
        Stream.fromIterable([
          [1, 2],
          [3, 4, 5],
        ]),
        length: 5,
        onProgress: (c, t) => progress.add(c),
      );
      expect(progress.last, 5);
      expect(server.files['Transmitter/v/big.bin'], [1, 2, 3, 4, 5]);
      final got = <int>[];
      await for (final chunk in storage.downloadStream('v/big.bin')) {
        got.addAll(chunk);
      }
      expect(got, [1, 2, 3, 4, 5]);
    });

    test('несуществующая папка — пустые списки, файл — StorageNotFoundException', () async {
      final storage = storageFor(FakeDavServer());
      expect(await storage.listFiles('нет'), isEmpty);
      expect(await storage.listFolders('нет'), isEmpty);
      expect(
        () => storage.download('нет/файла.bin'),
        throwsA(isA<StorageNotFoundException>()),
      );
    });

    test('listFolders возвращает только подпапки', () async {
      final server = FakeDavServer();
      final storage = storageFor(server);
      await storage.ensureFolder('v/a');
      await storage.ensureFolder('v/b');
      await storage.upload('v/file.bin', Uint8List(1));
      expect(await storage.listFolders('v'), unorderedEquals(['a', 'b']));
    });

    test('renameFolder переносит папку с файлами и не падает без исходной', () async {
      final server = FakeDavServer();
      final storage = storageFor(server);
      await storage.ensureFolder('old');
      await storage.upload('old/f.bin', Uint8List.fromList([9]));
      await storage.renameFolder('old', 'new');
      expect(await storage.download('new/f.bin'), [9]);
      await storage.renameFolder('missing', 'other');
      await storage.renameFolder('new', 'new');
    });

    test('неверный пароль — StorageAuthException', () async {
      final server = FakeDavServer();
      final storage = WebDavStorage(
        credentials: WebDavCredentials(
          serverUrl: 'https://dav.example.com',
          username: server.user,
          password: 'wrong',
        ),
        client: server.client,
      );
      expect(
        () => storage.listFiles(''),
        throwsA(isA<StorageAuthException>()),
      );
    });

    test('учётные данные кодируются и читаются обратно', () {
      const c = WebDavCredentials(
        serverUrl: 'https://x.org/dav',
        username: 'user',
        password: 'p:w',
      );
      final back = WebDavCredentials.decode(c.encode());
      expect(back.serverUrl, c.serverUrl);
      expect(back.username, c.username);
      expect(back.password, c.password);
    });

    test('адрес сервера нормализуется, неверный отвергается', () {
      expect(
        WebDavCredentials.normalizeUrl(' https://x.org/dav/// '),
        'https://x.org/dav',
      );
      expect(
        () => WebDavCredentials.normalizeUrl('ftp://x.org'),
        throwsFormatException,
      );
      expect(() => WebDavCredentials.normalizeUrl('не адрес'), throwsFormatException);
    });
  });

  group('WebDavAdapter', () {
    test('вход на сервер проверяет доступ и создаёт аккаунт логин@сервер', () async {
      final server = FakeDavServer();
      final registry = CloudProviderRegistry([
        WebDavAdapter(client: server.client),
      ]);
      final service = CloudConnectionService(registry, InMemoryKeyValueStore());
      final account = await service.connectToServer(
        CloudProviderId.webdav,
        serverUrl: 'https://dav.example.com/',
        username: 'me',
        password: 'pw',
      );
      expect(account.email, 'me@dav.example.com');
      expect(service.isConnected(CloudProviderId.webdav), isTrue);
    });

    test('неверный пароль не сохраняет аккаунт', () async {
      final server = FakeDavServer();
      final registry = CloudProviderRegistry([
        WebDavAdapter(client: server.client),
      ]);
      final service = CloudConnectionService(registry, InMemoryKeyValueStore());
      await expectLater(
        service.connectToServer(
          CloudProviderId.webdav,
          serverUrl: 'https://dav.example.com',
          username: 'me',
          password: 'bad',
        ),
        throwsA(isA<StorageAuthException>()),
      );
      expect(service.isConnected(CloudProviderId.webdav), isFalse);
    });

    test('код облака для ключей — webdav', () {
      expect(CloudProviderId.webdav.code, 'webdav');
      expect(CloudProviderId.fromCode('webdav'), CloudProviderId.webdav);
    });
  });
}
