import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../../errors/app_error.dart';
import '../../cloud_storage.dart';

/// Подпись запросов AWS Signature Version 4 (для S3 и совместимых хранилищ).
class S3Signer {
  const S3Signer({
    required this.accessKey,
    required this.secretKey,
    required this.region,
  });

  final String accessKey;
  final String secretKey;
  final String region;

  /// Значение `x-amz-content-sha256` для тела без подписи содержимого.
  static const String unsignedPayload = 'UNSIGNED-PAYLOAD';

  static String sha256Hex(List<int> data) => sha256.convert(data).toString();

  /// Кодирование по правилам AWS: оставляет только `A-Za-z0-9-_.~`.
  static String encode(String value) {
    final out = StringBuffer();
    for (final byte in utf8.encode(value)) {
      final c = String.fromCharCode(byte);
      if (RegExp(r'[A-Za-z0-9\-_.~]').hasMatch(c)) {
        out.write(c);
      } else {
        out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return out.toString();
  }

  /// Возвращает заголовки, которые нужно добавить к запросу: `x-amz-date`,
  /// `x-amz-content-sha256` и `Authorization`. [headers] — остальные заголовки
  /// запроса, которые тоже попадают в подпись (например `range`).
  Map<String, String> sign({
    required String method,
    required Uri uri,
    required String payloadHash,
    Map<String, String> headers = const {},
    required DateTime now,
  }) {
    final utc = now.toUtc();
    final date = _two(utc.year, 4) + _two(utc.month) + _two(utc.day);
    final amzDate =
        '${date}T${_two(utc.hour)}${_two(utc.minute)}${_two(utc.second)}Z';

    final host = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    final signed = <String, String>{
      for (final e in headers.entries) e.key.toLowerCase(): e.value.trim(),
      'host': host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
    };
    final names = signed.keys.toList()..sort();
    final canonicalHeaders = names.map((n) => '$n:${signed[n]}\n').join();
    final signedHeaders = names.join(';');

    final query = uri.queryParametersAll.entries
        .expand((e) => e.value.map((v) => MapEntry(encode(e.key), encode(v))))
        .toList()
      ..sort((a, b) {
        final c = a.key.compareTo(b.key);
        return c != 0 ? c : a.value.compareTo(b.value);
      });
    final canonicalQuery = query.map((e) => '${e.key}=${e.value}').join('&');

    final canonicalRequest = [
      method,
      uri.path.isEmpty ? '/' : uri.path,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final scope = '$date/$region/s3/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      sha256Hex(utf8.encode(canonicalRequest)),
    ].join('\n');

    List<int> hmac(List<int> key, String data) =>
        Hmac(sha256, key).convert(utf8.encode(data)).bytes;
    final signingKey = hmac(
      hmac(hmac(hmac(utf8.encode('AWS4$secretKey'), date), region), 's3'),
      'aws4_request',
    );
    final signature = Hmac(
      sha256,
      signingKey,
    ).convert(utf8.encode(stringToSign)).toString();

    return {
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadHash,
      'Authorization':
          'AWS4-HMAC-SHA256 Credential=$accessKey/$scope, '
          'SignedHeaders=$signedHeaders, Signature=$signature',
    };
  }

  static String _two(int v, [int width = 2]) => v.toString().padLeft(width, '0');
}

/// Учётные данные S3-совместимого хранилища (MinIO, Ceph, Cloudflare R2, AWS).
class S3Credentials {
  const S3Credentials({
    required this.endpoint,
    required this.accessKey,
    required this.secretKey,
    this.region = defaultRegion,
  });

  static const String defaultRegion = 'us-east-1';

  /// Адрес сервера вместе с именем бакета: `https://s3.example.com/мой-бакет`
  /// (адресация «через путь»).
  final String endpoint;
  final String accessKey;
  final String secretKey;
  final String region;

  String encode() => jsonEncode({
    'e': endpoint,
    'a': accessKey,
    's': secretKey,
    'r': region,
  });

  factory S3Credentials.decode(String value) {
    final json = jsonDecode(value) as Map<String, dynamic>;
    return S3Credentials(
      endpoint: json['e'] as String,
      accessKey: json['a'] as String,
      secretKey: json['s'] as String,
      region: json['r'] as String? ?? defaultRegion,
    );
  }

  /// Убирает пробелы и завершающие `/`, проверяет, что в адресе есть бакет.
  /// Бросает [FormatException], если адрес не подходит.
  static String normalizeEndpoint(String input) {
    var url = input.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        uri.pathSegments.where((s) => s.isNotEmpty).length != 1) {
      throw FormatException('Invalid S3 address (need https://host/bucket): $input');
    }
    return url;
  }
}

/// Хранилище в бакете S3. Файлы лежат под префиксом [rootFolder]; «папки» —
/// это префиксы ключей (пустая папка отмечается пустым объектом `папка/`).
class S3Storage implements CloudStorage {
  S3Storage({
    required this.credentials,
    required this._client,
    this.rootFolder = 'Transmitter',
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _signer = S3Signer(
         accessKey: credentials.accessKey,
         secretKey: credentials.secretKey,
         region: credentials.region,
       ),
       _endpoint = Uri.parse(S3Credentials.normalizeEndpoint(credentials.endpoint));

  static const String _provider = 'S3';

  final S3Credentials credentials;
  final String rootFolder;
  final http.Client _client;
  final DateTime Function() _clock;
  final S3Signer _signer;
  final Uri _endpoint;

  /// Папки, для которых уже создан маркер.
  final Set<String> _knownFolders = {};

  String get _bucket => _endpoint.pathSegments.firstWhere((s) => s.isNotEmpty);

  /// Ключ объекта: `Transmitter/путь`.
  String _key(String path) => [
    rootFolder,
    ...path.split('/').where((s) => s.isNotEmpty),
  ].join('/');

  Uri _objectUri(String key, {Map<String, String>? query}) {
    final encodedKey = key.split('/').map(S3Signer.encode).join('/');
    final q = query == null || query.isEmpty
        ? ''
        : '?${query.entries.map((e) => '${S3Signer.encode(e.key)}=${S3Signer.encode(e.value)}').join('&')}';
    final port = _endpoint.hasPort ? ':${_endpoint.port}' : '';
    return Uri.parse(
      '${_endpoint.scheme}://${_endpoint.host}$port/${S3Signer.encode(_bucket)}/$encodedKey$q',
    );
  }

  Uri _bucketUri(Map<String, String> query) {
    final port = _endpoint.hasPort ? ':${_endpoint.port}' : '';
    final q = query.entries
        .map((e) => '${S3Signer.encode(e.key)}=${S3Signer.encode(e.value)}')
        .join('&');
    return Uri.parse(
      '${_endpoint.scheme}://${_endpoint.host}$port/${S3Signer.encode(_bucket)}?$q',
    );
  }

  http.Request _request(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
    String? payloadHash,
  }) {
    final hash =
        payloadHash ?? S3Signer.sha256Hex(body ?? const <int>[]);
    final request = http.Request(method, uri)
      ..headers.addAll({
        ...headers,
        ..._signer.sign(
          method: method,
          uri: uri,
          payloadHash: hash,
          headers: headers,
          now: _clock(),
        ),
      });
    if (body != null) request.bodyBytes = body;
    return request;
  }

  Future<http.Response> _send(http.Request request) async =>
      http.Response.fromStream(await _client.send(request));

  /// Проверяет доступ к бакету (имя и ключи подходят).
  Future<void> checkBucket() async {
    final response = await _send(
      _request('GET', _bucketUri({'list-type': '2', 'max-keys': '1'})),
    );
    if (response.statusCode != 200) _fail(response.statusCode, response.body);
  }

  @override
  Future<void> ensureFolder(String path) async {
    final segments = [
      rootFolder,
      ...path.split('/').where((s) => s.isNotEmpty),
    ];
    final built = <String>[];
    for (final segment in segments) {
      built.add(segment);
      final key = built.join('/');
      if (_knownFolders.contains(key)) continue;
      final response = await _send(
        _request('PUT', _objectUri('$key/'), body: const <int>[]),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _fail(response.statusCode, response.body);
      }
      _knownFolders.add(key);
    }
  }

  /// Содержимое «папки»: файлы и подпапки (одной страницей запросов).
  Future<({List<RemoteFile> files, List<String> folders})> _list(
    String folder,
  ) async {
    final prefix = '${_key(folder)}/';
    final files = <RemoteFile>[];
    final folders = <String>[];
    String? token;
    do {
      final response = await _send(
        _request(
          'GET',
          _bucketUri({
            'list-type': '2',
            'prefix': prefix,
            'delimiter': '/',
            'continuation-token': ?token,
          }),
        ),
      );
      if (response.statusCode != 200) _fail(response.statusCode, response.body);
      final doc = XmlDocument.parse(response.body);
      for (final e in doc.descendants.whereType<XmlElement>()) {
        if (e.name.local == 'Contents') {
          final key = _child(e, 'Key');
          if (key == null || key == prefix) continue;
          files.add(
            RemoteFile(
              name: key.substring(prefix.length),
              size: int.tryParse(_child(e, 'Size') ?? '') ?? 0,
            ),
          );
        } else if (e.name.local == 'CommonPrefixes') {
          final p = _child(e, 'Prefix');
          if (p != null && p.length > prefix.length) {
            folders.add(p.substring(prefix.length, p.length - 1));
          }
        }
      }
      final truncated =
          doc.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'IsTruncated')
              .map((e) => e.innerText.trim())
              .firstOrNull ==
          'true';
      token = truncated
          ? doc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'NextContinuationToken')
                .map((e) => e.innerText.trim())
                .firstOrNull
          : null;
    } while (token != null);
    return (files: files, folders: folders);
  }

  static String? _child(XmlElement element, String name) => element
      .childElements
      .where((e) => e.name.local == name)
      .map((e) => e.innerText)
      .firstOrNull;

  @override
  Future<List<RemoteFile>> listFiles(String folder) async =>
      (await _list(folder)).files;

  @override
  Future<List<String>> listFolders(String folder) async =>
      (await _list(folder)).folders;

  @override
  Future<void> upload(
    String path,
    Uint8List bytes, {
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, bytes.length);
    final response = await _send(
      _request(
        'PUT',
        _objectUri(_key(path)),
        headers: {'content-type': 'application/octet-stream'},
        body: bytes,
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _fail(response.statusCode, response.body);
    }
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> uploadStream(
    String path,
    Stream<List<int>> stream, {
    required int length,
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, length);
    final uri = _objectUri(_key(path));
    final base = _request(
      'PUT',
      uri,
      headers: {'content-type': 'application/octet-stream'},
      payloadHash: S3Signer.unsignedPayload,
    );
    final request = http.StreamedRequest('PUT', uri)
      ..contentLength = length
      ..headers.addAll(base.headers);
    var sent = 0;
    final pump = stream.listen(
      (chunk) {
        request.sink.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, length);
      },
      onError: (Object e, StackTrace s) {
        request.sink.addError(e, s);
        request.sink.close();
      },
      onDone: request.sink.close,
      cancelOnError: true,
    );
    try {
      final response = await http.Response.fromStream(
        await _client.send(request),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _fail(response.statusCode, response.body);
      }
    } finally {
      await pump.cancel();
    }
    onProgress?.call(length, length);
  }

  @override
  Future<Uint8List> download(String path, {ProgressCallback? onProgress}) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in downloadStream(path, onProgress: onProgress)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Stream<Uint8List> downloadStream(
    String path, {
    ProgressCallback? onProgress,
  }) async* {
    final response = await _client.send(
      _request('GET', _objectUri(_key(path))),
    );
    if (response.statusCode == 404) {
      await response.stream.drain<void>();
      throw StorageNotFoundException(path);
    }
    if (response.statusCode != 200) {
      _fail(response.statusCode, await response.stream.bytesToString());
    }
    final total = response.contentLength ?? 0;
    var received = 0;
    onProgress?.call(0, total);
    await for (final chunk in response.stream) {
      received += chunk.length;
      onProgress?.call(received, total);
      yield Uint8List.fromList(chunk);
    }
  }

  @override
  Future<void> delete(String path) async {
    final response = await _send(_request('DELETE', _objectUri(_key(path))));
    if (response.statusCode == 404) return;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _fail(response.statusCode, response.body);
    }
  }

  /// Все ключи под префиксом (без разделителя), включая вложенные папки.
  Future<List<String>> _allKeys(String prefix) async {
    final keys = <String>[];
    String? token;
    do {
      final response = await _send(
        _request(
          'GET',
          _bucketUri({
            'list-type': '2',
            'prefix': prefix,
            'continuation-token': ?token,
          }),
        ),
      );
      if (response.statusCode != 200) _fail(response.statusCode, response.body);
      final doc = XmlDocument.parse(response.body);
      for (final e in doc.descendants.whereType<XmlElement>()) {
        if (e.name.local == 'Contents') {
          final key = _child(e, 'Key');
          if (key != null) keys.add(key);
        }
      }
      final truncated =
          doc.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'IsTruncated')
              .map((e) => e.innerText.trim())
              .firstOrNull ==
          'true';
      token = truncated
          ? doc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'NextContinuationToken')
                .map((e) => e.innerText.trim())
                .firstOrNull
          : null;
    } while (token != null);
    return keys;
  }

  /// В S3 нет переименования: объекты копируются под новый префикс и
  /// удаляются под старым.
  @override
  Future<void> renameFolder(String fromPath, String toPath) async {
    final from = fromPath.split('/').where((s) => s.isNotEmpty).join('/');
    final to = toPath.split('/').where((s) => s.isNotEmpty).join('/');
    if (from.isEmpty || to.isEmpty || from == to) return;
    final fromPrefix = '${_key(from)}/';
    final toPrefix = '${_key(to)}/';
    final keys = await _allKeys(fromPrefix);
    if (keys.isEmpty) return;
    // Если целевая папка уже есть, ничего не трогаем.
    if ((await _allKeys(toPrefix)).isNotEmpty) return;
    for (final key in keys) {
      final target = toPrefix + key.substring(fromPrefix.length);
      final source =
          '/${S3Signer.encode(_bucket)}/${key.split('/').map(S3Signer.encode).join('/')}';
      final response = await _send(
        _request(
          'PUT',
          _objectUri(target),
          headers: {'x-amz-copy-source': source},
          body: const <int>[],
        ),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _fail(response.statusCode, response.body);
      }
    }
    for (final key in keys) {
      final response = await _send(_request('DELETE', _objectUri(key)));
      if (response.statusCode != 404 &&
          (response.statusCode < 200 || response.statusCode >= 300)) {
        _fail(response.statusCode, response.body);
      }
    }
    _knownFolders.removeWhere(
      (k) => k == _key(from) || k.startsWith('${_key(from)}/'),
    );
  }

  static Never _fail(int statusCode, String body) {
    String code = '';
    try {
      code = XmlDocument.parse(body).descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'Code')
              .map((e) => e.innerText.trim())
              .firstOrNull ??
          '';
    } catch (_) {}
    if (statusCode == 401 ||
        statusCode == 403 ||
        code == 'InvalidAccessKeyId' ||
        code == 'SignatureDoesNotMatch') {
      throw const StorageAuthException();
    }
    if (code == 'QuotaExceeded' ||
        code == 'EntityTooLarge' ||
        statusCode == 507) {
      throw const StorageQuotaException();
    }
    if (statusCode == 429 || code == 'SlowDown') {
      throw const StorageException(ErrorCode.cloudRateLimited, {
        'provider': _provider,
      });
    }
    final details = code.isEmpty ? '$statusCode' : '$statusCode: $code';
    throw StorageException.request(_provider, details);
  }
}
