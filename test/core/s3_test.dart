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
import 'package:transmitter/core/storage/providers/s3/s3_adapter.dart';
import 'package:transmitter/core/storage/providers/s3/s3_storage.dart';

/// Мини-S3 в памяти (адресация через путь, один бакет). Проверяет только
/// наличие подписи с нужным ключом доступа; сама подпись проверяется отдельно.
class FakeS3Server {
  FakeS3Server({this.bucket = 'bucket', this.accessKey = 'AK', this.pageSize = 2});

  final String bucket;
  final String accessKey;
  final int pageSize;
  final Map<String, Uint8List> objects = {};

  late final http.Client client = MockClient((request) async {
    final auth = request.headers['Authorization'] ?? '';
    if (!auth.startsWith('AWS4-HMAC-SHA256 Credential=$accessKey/') ||
        request.headers['x-amz-date'] == null ||
        request.headers['x-amz-content-sha256'] == null) {
      return _error(403, 'InvalidAccessKeyId');
    }
    final segments = request.url.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty || segments.first != bucket) {
      return _error(404, 'NoSuchBucket');
    }
    final key = segments.skip(1).join('/');
    // Ключ с завершающим «/» (маркер папки) теряет его в pathSegments.
    final fullKey = request.url.path.endsWith('/') && key.isNotEmpty
        ? '$key/'
        : key;
    switch (request.method) {
      case 'GET':
        if (key.isEmpty) return _list(request.url.queryParameters);
        final bytes = objects[fullKey];
        return bytes == null
            ? _error(404, 'NoSuchKey')
            : http.Response.bytes(bytes, 200);
      case 'PUT':
        final copy = request.headers['x-amz-copy-source'];
        if (copy != null) {
          final source = Uri.decodeFull(copy).split('/').skip(2).join('/');
          final bytes = objects[source];
          if (bytes == null) return _error(404, 'NoSuchKey');
          objects[fullKey] = bytes;
          return http.Response('<CopyObjectResult/>', 200);
        }
        objects[fullKey] = request.bodyBytes;
        return http.Response('', 200);
      case 'DELETE':
        objects.remove(fullKey);
        return http.Response('', 204);
    }
    return _error(405, 'MethodNotAllowed');
  });

  static http.Response _error(int status, String code) =>
      http.Response('<Error><Code>$code</Code></Error>', status);

  http.Response _list(Map<String, String> q) {
    final prefix = q['prefix'] ?? '';
    final delimiter = q['delimiter'];
    final start = q['continuation-token'] ?? '';
    final keys = objects.keys.where((k) => k.startsWith(prefix)).toList()
      ..sort();
    final contents = <String>[];
    final prefixes = <String>{};
    for (final k in keys) {
      final rest = k.substring(prefix.length);
      if (delimiter != null && rest.contains(delimiter)) {
        prefixes.add('$prefix${rest.substring(0, rest.indexOf(delimiter) + 1)}');
      } else {
        contents.add(k);
      }
    }
    final remaining = contents.where((k) => k.compareTo(start) > 0).toList();
    final page = remaining.take(pageSize).toList();
    final truncated = remaining.length > page.length;
    final buffer = StringBuffer('<ListBucketResult>');
    for (final k in page) {
      buffer.write(
        '<Contents><Key>${_esc(k)}</Key><Size>${objects[k]!.length}</Size></Contents>',
      );
    }
    // Общие префиксы отдаём на первой странице.
    if (start.isEmpty) {
      for (final p in prefixes) {
        buffer.write('<CommonPrefixes><Prefix>${_esc(p)}</Prefix></CommonPrefixes>');
      }
    }
    buffer.write('<IsTruncated>$truncated</IsTruncated>');
    if (truncated) {
      buffer.write(
        '<NextContinuationToken>${_esc(page.last)}</NextContinuationToken>',
      );
    }
    buffer.write('</ListBucketResult>');
    return http.Response.bytes(
      utf8.encode(buffer.toString()),
      200,
      headers: {'content-type': 'application/xml; charset=utf-8'},
    );
  }

  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;');
}

S3Storage storageFor(FakeS3Server server) => S3Storage(
  credentials: S3Credentials(
    endpoint: 'https://s3.example.com/${server.bucket}',
    accessKey: server.accessKey,
    secretKey: 'secret',
  ),
  client: server.client,
);

void main() {
  group('S3Signer', () {
    test('подпись совпадает с примером из документации AWS (GET Object с Range)', () {
      const signer = S3Signer(
        accessKey: 'AKIAIOSFODNN7EXAMPLE',
        secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        region: 'us-east-1',
      );
      final headers = signer.sign(
        method: 'GET',
        uri: Uri.parse('https://examplebucket.s3.amazonaws.com/test.txt'),
        payloadHash: S3Signer.sha256Hex(const <int>[]),
        headers: {'range': 'bytes=0-9'},
        now: DateTime.utc(2013, 5, 24),
      );
      expect(
        headers['Authorization'],
        'AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, '
        'SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, '
        'Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
      );
      expect(headers['x-amz-date'], '20130524T000000Z');
    });

    test('кодирование оставляет только безопасные символы', () {
      expect(S3Signer.encode('a b/ф!*(\')~-_.'), 'a%20b%2F%D1%84%21%2A%28%27%29~-_.');
    });
  });

  group('S3Storage', () {
    test('ensureFolder создаёт маркеры папок и не повторяет запросы', () async {
      final server = FakeS3Server();
      final storage = storageFor(server);
      await storage.ensureFolder('v/files');
      expect(
        server.objects.keys,
        containsAll(['Transmitter/', 'Transmitter/v/', 'Transmitter/v/files/']),
      );
      expect(await storage.listFolders('v'), ['files']);
    });

    test('загрузка, список с постраничным чтением, чтение и удаление', () async {
      final server = FakeS3Server();
      final storage = storageFor(server);
      await storage.ensureFolder('v');
      for (var i = 0; i < 5; i++) {
        await storage.upload('v/файл $i.bin', Uint8List.fromList([i]));
      }
      final files = await storage.listFiles('v');
      expect(files.map((f) => f.name), unorderedEquals([for (var i = 0; i < 5; i++) 'файл $i.bin']));
      expect(files.first.size, 1);
      expect(await storage.download('v/файл 3.bin'), [3]);
      await storage.delete('v/файл 3.bin');
      expect(await storage.listFiles('v'), hasLength(4));
      await storage.delete('v/нет.bin');
    });

    test('потоковая загрузка и скачивание', () async {
      final server = FakeS3Server();
      final storage = storageFor(server);
      await storage.ensureFolder('v');
      final progress = <int>[];
      await storage.uploadStream(
        'v/big.bin',
        Stream.fromIterable([
          [1, 2],
          [3],
        ]),
        length: 3,
        onProgress: (c, t) => progress.add(c),
      );
      expect(progress.last, 3);
      expect(server.objects['Transmitter/v/big.bin'], [1, 2, 3]);
      final got = <int>[];
      await for (final chunk in storage.downloadStream('v/big.bin')) {
        got.addAll(chunk);
      }
      expect(got, [1, 2, 3]);
    });

    test('нет файла — StorageNotFoundException, нет папки — пустые списки', () async {
      final storage = storageFor(FakeS3Server());
      expect(
        () => storage.download('нет.bin'),
        throwsA(isA<StorageNotFoundException>()),
      );
      expect(await storage.listFiles('нет'), isEmpty);
      expect(await storage.listFolders('нет'), isEmpty);
    });

    test('renameFolder копирует все объекты под новый префикс', () async {
      final server = FakeS3Server();
      final storage = storageFor(server);
      await storage.ensureFolder('old/sub');
      await storage.upload('old/a.bin', Uint8List.fromList([1]));
      await storage.upload('old/sub/b.bin', Uint8List.fromList([2]));
      await storage.renameFolder('old', 'new');
      expect(await storage.download('new/a.bin'), [1]);
      expect(await storage.download('new/sub/b.bin'), [2]);
      expect(server.objects.keys.where((k) => k.startsWith('Transmitter/old/')), isEmpty);
      await storage.renameFolder('missing', 'other');
    });

    test('неверный ключ доступа — StorageAuthException', () async {
      final server = FakeS3Server();
      final storage = S3Storage(
        credentials: const S3Credentials(
          endpoint: 'https://s3.example.com/bucket',
          accessKey: 'WRONG',
          secretKey: 's',
        ),
        client: server.client,
      );
      expect(() => storage.listFiles(''), throwsA(isA<StorageAuthException>()));
    });

    test('учётные данные и адрес бакета', () {
      const c = S3Credentials(
        endpoint: 'https://s3.example.com/b',
        accessKey: 'a',
        secretKey: 's',
        region: 'eu-1',
      );
      final back = S3Credentials.decode(c.encode());
      expect(back.endpoint, c.endpoint);
      expect(back.region, 'eu-1');
      expect(
        S3Credentials.normalizeEndpoint(' https://s3.example.com/b/ '),
        'https://s3.example.com/b',
      );
      expect(
        () => S3Credentials.normalizeEndpoint('https://s3.example.com'),
        throwsFormatException,
      );
      expect(
        () => S3Credentials.normalizeEndpoint('https://s3.example.com/a/b'),
        throwsFormatException,
      );
    });
  });

  group('S3Adapter', () {
    test('вход проверяет бакет и создаёт аккаунт ключ@сервер/бакет', () async {
      final server = FakeS3Server();
      final service = CloudConnectionService(
        CloudProviderRegistry([S3Adapter(client: server.client)]),
        InMemoryKeyValueStore(),
      );
      final account = await service.connectToServer(
        CloudProviderId.s3,
        serverUrl: 'https://s3.example.com/bucket',
        username: 'AK',
        password: 'secret',
        region: '',
      );
      expect(account.email, 'AK@s3.example.com/bucket');
      expect(service.isConnected(CloudProviderId.s3), isTrue);
      expect(CloudProviderId.fromCode('s3'), CloudProviderId.s3);
    });

    test('неверный ключ не сохраняет аккаунт', () async {
      final server = FakeS3Server();
      final service = CloudConnectionService(
        CloudProviderRegistry([S3Adapter(client: server.client)]),
        InMemoryKeyValueStore(),
      );
      await expectLater(
        service.connectToServer(
          CloudProviderId.s3,
          serverUrl: 'https://s3.example.com/bucket',
          username: 'BAD',
          password: 'secret',
        ),
        throwsA(isA<StorageAuthException>()),
      );
      expect(service.isConnected(CloudProviderId.s3), isFalse);
    });
  });
}
