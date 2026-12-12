import 'package:http/http.dart' as http;

import '../../cloud_provider_adapter.dart';
import '../../cloud_provider_id.dart';
import '../../cloud_storage.dart';
import 's3_storage.dart';

/// S3-совместимое хранилище: MinIO, Ceph, Cloudflare R2, Backblaze B2, AWS S3.
/// Вход — адрес с именем бакета, ключ доступа, секретный ключ и регион.
class S3Adapter implements ServerCloudAdapter {
  S3Adapter({required this._client});

  final http.Client _client;

  final Map<String, S3Storage> _storages = {};

  @override
  CloudProviderId get id => CloudProviderId.s3;

  @override
  bool get isConfigured => true;

  @override
  bool get hasRegion => true;

  @override
  Future<String> signIn() =>
      throw UnsupportedError('S3 signs in with access keys');

  @override
  Future<String> signInWithPassword({
    required String email,
    required String password,
    String? secondFactorCode,
  }) => throw UnsupportedError('S3 signs in with access keys');

  @override
  Future<String> signInToServer({
    required String serverUrl,
    required String username,
    required String password,
    String? region,
  }) async {
    final credentials = S3Credentials(
      endpoint: S3Credentials.normalizeEndpoint(serverUrl),
      accessKey: username,
      secretKey: password,
      region: (region == null || region.trim().isEmpty)
          ? S3Credentials.defaultRegion
          : region.trim(),
    );
    await S3Storage(credentials: credentials, client: _client).checkBucket();
    return credentials.encode();
  }

  @override
  String accountLabel({required String serverUrl, required String username}) {
    final uri = Uri.parse(S3Credentials.normalizeEndpoint(serverUrl));
    return '$username@${uri.host}${uri.path}';
  }

  @override
  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  }) => _storages.putIfAbsent(
    credentials,
    () => S3Storage(
      credentials: S3Credentials.decode(credentials),
      client: _client,
    ),
  );

  @override
  Future<CloudAccountProfile?> fetchProfile(String credentials) async {
    try {
      final c = S3Credentials.decode(credentials);
      final label = accountLabel(serverUrl: c.endpoint, username: c.accessKey);
      return CloudAccountProfile(email: label, displayName: label);
    } catch (_) {
      return null;
    }
  }
}
