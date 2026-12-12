import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../../errors/app_error.dart';
import '../../cloud_storage.dart';

/// Учётные данные сервера WebDAV (Nextcloud, ownCloud, NAS и т. п.).
class WebDavCredentials {
  const WebDavCredentials({
    required this.serverUrl,
    required this.username,
    required this.password,
  });

  /// Адрес с протоколом, например `https://cloud.example.com/remote.php/dav/files/me`.
  final String serverUrl;
  final String username;
  final String password;

  String encode() => jsonEncode({
    's': serverUrl,
    'u': username,
    'p': password,
  });

  factory WebDavCredentials.decode(String value) {
    final json = jsonDecode(value) as Map<String, dynamic>;
    return WebDavCredentials(
      serverUrl: json['s'] as String,
      username: json['u'] as String,
      password: json['p'] as String,
    );
  }

  /// Приводит адрес к виду без пробелов и завершающих `/`. Бросает
  /// [FormatException], если адрес не http(s).
  static String normalizeUrl(String input) {
    var url = input.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw FormatException('Invalid WebDAV address: $input');
    }
    return url;
  }
}

/// Хранилище на сервере WebDAV. Все файлы лежат в папке [rootFolder] внутри
/// указанного адреса, чтобы не засорять остальные данные пользователя.
class WebDavStorage implements CloudStorage {
  WebDavStorage({
    required this.credentials,
    required this._client,
    this.rootFolder = 'Transmitter',
  }) : _base = WebDavCredentials.normalizeUrl(credentials.serverUrl);

  static const String _provider = 'WebDAV';

  final WebDavCredentials credentials;
  final String rootFolder;
  final http.Client _client;
  final String _base;

  /// Папки, которые уже созданы в этом сеансе, — чтобы не слать MKCOL повторно.
  final Set<String> _knownFolders = {};

  Map<String, String> get _auth => {
    'Authorization':
        'Basic ${base64.encode(utf8.encode('${credentials.username}:${credentials.password}'))}',
  };

  /// Полный адрес папки или файла по относительному пути.
  Uri _uri(String path, {bool folder = false}) {
    final segments = [
      rootFolder,
      ...path.split('/').where((s) => s.isNotEmpty),
    ];
    final encoded = segments.map(Uri.encodeComponent).join('/');
    return Uri.parse('$_base/$encoded${folder ? '/' : ''}');
  }

  /// Проверяет, что по адресу отвечает WebDAV и логин с паролем подходят.
  Future<void> checkServer() async {
    final response = await _send(
      'PROPFIND',
      Uri.parse('$_base/'),
      headers: {'Depth': '0'},
    );
    if (response.statusCode != 207) _fail(response.statusCode, response.body);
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
      final uri = Uri.parse(
        '$_base/${built.map(Uri.encodeComponent).join('/')}/',
      );
      final response = await _send('MKCOL', uri);
      // 201 — создана, 405 — уже есть.
      if (response.statusCode != 201 && response.statusCode != 405) {
        _fail(response.statusCode, response.body);
      }
      _knownFolders.add(key);
    }
  }

  Future<List<_Entry>?> _propfind(String folder) async {
    final response = await _send(
      'PROPFIND',
      _uri(folder, folder: true),
      headers: {'Depth': '1', 'Content-Type': 'application/xml'},
      body: utf8.encode(
        '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop>'
        '<d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>',
      ),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode != 207) _fail(response.statusCode, response.body);
    return _parse(response.body, _uri(folder, folder: true));
  }

  /// Разбирает ответ `multistatus`, пропуская саму запрошенную папку.
  static List<_Entry> _parse(String body, Uri requested) {
    final document = XmlDocument.parse(body);
    final requestedPath = _decodedPath(requested.path);
    final result = <_Entry>[];
    for (final response in document.descendants.whereType<XmlElement>().where(
      (e) => e.name.local == 'response',
    )) {
      final href = response.childElements
          .where((e) => e.name.local == 'href')
          .map((e) => e.innerText.trim())
          .firstOrNull;
      if (href == null) continue;
      final hrefPath = href.startsWith('http')
          ? Uri.parse(href).path
          : (Uri.tryParse(href)?.path ?? href);
      final path = _decodedPath(hrefPath);
      if (path == requestedPath) continue;
      final isFolder = response.descendants
          .whereType<XmlElement>()
          .any((e) => e.name.local == 'collection');
      final length = response.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'getcontentlength')
          .map((e) => int.tryParse(e.innerText.trim()))
          .firstOrNull;
      final segments = path.split('/').where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      result.add(
        _Entry(name: segments.last, isFolder: isFolder, size: length ?? 0),
      );
    }
    return result;
  }

  /// Путь без завершающего `/` и с раскодированными символами.
  static String _decodedPath(String path) {
    var decoded = Uri.decodeFull(path);
    while (decoded.length > 1 && decoded.endsWith('/')) {
      decoded = decoded.substring(0, decoded.length - 1);
    }
    return decoded;
  }

  @override
  Future<List<RemoteFile>> listFiles(String folder) async {
    final entries = await _propfind(folder);
    if (entries == null) return [];
    return [
      for (final e in entries)
        if (!e.isFolder) RemoteFile(name: e.name, size: e.size),
    ];
  }

  @override
  Future<List<String>> listFolders(String folder) async {
    final entries = await _propfind(folder);
    if (entries == null) return [];
    return [
      for (final e in entries)
        if (e.isFolder) e.name,
    ];
  }

  @override
  Future<void> upload(
    String path,
    Uint8List bytes, {
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, bytes.length);
    final response = await _send(
      'PUT',
      _uri(path),
      headers: {'Content-Type': 'application/octet-stream'},
      body: bytes,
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
    final request = http.StreamedRequest('PUT', _uri(path))
      ..contentLength = length
      ..headers.addAll({
        ..._auth,
        'Content-Type': 'application/octet-stream',
      });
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
    final request = http.Request('GET', _uri(path))..headers.addAll(_auth);
    final response = await _client.send(request);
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
    final response = await _send('DELETE', _uri(path));
    if (response.statusCode == 404) return;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _fail(response.statusCode, response.body);
    }
  }

  @override
  Future<void> renameFolder(String fromPath, String toPath) async {
    final from = fromPath.split('/').where((s) => s.isNotEmpty).join('/');
    final to = toPath.split('/').where((s) => s.isNotEmpty).join('/');
    if (from.isEmpty || to.isEmpty || from == to) return;
    final response = await _send(
      'MOVE',
      _uri(from, folder: true),
      headers: {
        'Destination': _uri(to, folder: true).toString(),
        'Overwrite': 'F',
      },
    );
    // 404 — исходной папки нет, 412 — целевая уже существует.
    if (response.statusCode == 404 || response.statusCode == 412) return;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _fail(response.statusCode, response.body);
    }
    _knownFolders.removeWhere((k) => k == from || k.startsWith('$from/'));
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final request = http.Request(method, uri)
      ..headers.addAll({..._auth, ...headers});
    if (body != null) request.bodyBytes = body;
    return http.Response.fromStream(await _client.send(request));
  }

  static Never _fail(int statusCode, String body) {
    if (statusCode == 401 || statusCode == 403) {
      throw const StorageAuthException();
    }
    if (statusCode == 507 || statusCode == 413) {
      throw const StorageQuotaException();
    }
    if (statusCode == 429) {
      throw const StorageException(ErrorCode.cloudRateLimited, {
        'provider': _provider,
      });
    }
    var details = body.trim();
    if (details.length > 200) details = '${details.substring(0, 200)}…';
    throw StorageException.request(
      _provider,
      details.isEmpty ? '$statusCode' : '$statusCode: $details',
    );
  }
}

class _Entry {
  const _Entry({
    required this.name,
    required this.isFolder,
    required this.size,
  });

  final String name;
  final bool isFolder;
  final int size;
}
