import 'package:http/http.dart' as http;

import '../../cloud_provider_adapter.dart';
import '../../cloud_provider_id.dart';
import '../../cloud_storage.dart';
import 'webdav_storage.dart';

/// Собственный сервер WebDAV: Nextcloud, ownCloud, NAS (Synology, QNAP) и др.
/// Вход — адрес сервера, логин и пароль (для Nextcloud лучше пароль приложения).
class WebDavAdapter implements ServerCloudAdapter {
  WebDavAdapter({required this._client});

  final http.Client _client;

  final Map<String, WebDavStorage> _storages = {};

  @override
  CloudProviderId get id => CloudProviderId.webdav;

  @override
  bool get isConfigured => true;

  @override
  bool get hasRegion => false;

  @override
  Future<String> signIn() =>
      throw UnsupportedError('WebDAV signs in with a server address');

  @override
  Future<String> signInWithPassword({
    required String email,
    required String password,
    String? secondFactorCode,
  }) => throw UnsupportedError('WebDAV signs in with a server address');

  @override
  Future<String> signInToServer({
    required String serverUrl,
    required String username,
    required String password,
    String? region,
  }) async {
    final credentials = WebDavCredentials(
      serverUrl: WebDavCredentials.normalizeUrl(serverUrl),
      username: username,
      password: password,
    );
    await WebDavStorage(credentials: credentials, client: _client)
        .checkServer();
    return credentials.encode();
  }

  @override
  String accountLabel({required String serverUrl, required String username}) {
    final host = Uri.parse(WebDavCredentials.normalizeUrl(serverUrl)).host;
    return '$username@$host';
  }

  @override
  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  }) => _storages.putIfAbsent(
    credentials,
    () => WebDavStorage(
      credentials: WebDavCredentials.decode(credentials),
      client: _client,
    ),
  );

  @override
  Future<CloudAccountProfile?> fetchProfile(String credentials) async {
    try {
      final c = WebDavCredentials.decode(credentials);
      final label = accountLabel(serverUrl: c.serverUrl, username: c.username);
      return CloudAccountProfile(email: label, displayName: label);
    } catch (_) {
      return null;
    }
  }
}
