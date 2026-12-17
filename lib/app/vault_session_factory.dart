import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;

import '../core/crypto/aes_gcm_cipher.dart';
import '../core/crypto/board_signature.dart';
import '../core/crypto/cipher.dart';
import '../core/crypto/plaintext_cipher.dart';
import '../core/crypto/vault_key_derivation.dart';
import '../core/persistence/blob_cache.dart';
import '../core/storage/cloud_connection_service.dart';
import '../core/storage/cloud_storage.dart';
import '../core/storage/cloud_provider_id.dart';
import '../core/storage/public_sharing.dart';
import '../core/vault/reader_key.dart';
import '../core/vault/vault_key.dart';
import '../data/board_publisher.dart';
import '../data/encrypted_cloud_post_repository.dart';
import '../data/post_repository.dart';
import '../data/public_board_repository.dart';
import '../data/publishing_post_repository.dart';
import '../data/sub_vault_store.dart';
import '../data/vault_settings.dart';

/// Собирает [PostRepository] для выбранного ключа: выводит секреты,
/// берёт хранилище подключённого облака и настраивает шифрование.
///
/// Открытые сессии живут, пока работает приложение: при повторном входе в
/// ленту уже скачанные записи не загружаются заново. Сессия базы
/// пересоздаётся после нового входа в облако (у старой устаревший токен) и
/// после смены имени устройства (им подписываются новые записи).
///
/// Здесь же — настройки баз в облаке ([VaultSettingsRemote]): для них нужны
/// те же ключи и хранилище.
class VaultSessionFactory implements VaultSettingsRemote, SubVaultsRemote {
  VaultSessionFactory({
    required this._connections,
    required this._deviceName,
    this._readers = const {},
    this._cache = const NoBlobCache(),
    this._derivation = const VaultKeyDerivation(),
  });

  /// Кеш на устройстве: у каждой базы и доски своя область.
  final BlobCache _cache;

  /// Чтение публичных досок без входа — по облакам.
  final Map<CloudProviderId, PublicFileReader> _readers;

  final CloudConnectionService _connections;

  /// Имя устройства берётся в момент открытия базы: его можно поменять.
  final String Function() _deviceName;
  final VaultKeyDerivation _derivation;

  final Map<String, ({String stamp, Future<PostRepository> session})>
  _sessions = {};
  final Map<String, PostRepository> _boards = {};
  final Map<String, ({String stamp, List<VaultKey> children})>
  _subVaultCache = {};

  /// Отбрасывает сессии с ключами, когда ключи на устройстве сбрасываются.
  void clearSessions() {
    _sessions.clear();
    _boards.clear();
    _subVaultCache.clear();
  }

  /// Лента базы. Если облако умеет открывать файлы по ссылке, изменения
  /// сразу попадают и в публичную доску (когда доступ на чтение открыт).
  String? _effectiveAccountId(VaultKey key) =>
      _connections.findAccountForVault(key)?.id ?? key.accountId;

  /// Лента базы. Если облако умеет открывать файлы по ссылке, изменения
  /// сразу попадают и в публичную доску (когда доступ на чтение открыт).
  Future<PostRepository> open(VaultKey key) {
    final accountId = _effectiveAccountId(key);
    final id =
        '${key.provider.code}:${accountId ?? ''}:${key.isEncrypted}:${base64Url.encode(key.secret)}';
    final stamp =
        '${_connections.connectionEpoch(key.provider, accountId)}/${_deviceName()}/'
        '${key.maxFileSize}/${key.isEncrypted ? '' : key.label}';
    final cached = _sessions[id];
    if (cached != null && cached.stamp == stamp) return cached.session;

    final session = _create(key, accountId: accountId);
    _sessions[id] = (stamp: stamp, session: session);
    // Неудачную попытку (нет сети, не подключено облако) не запоминаем.
    session.then(
      (_) {},
      onError: (Object _) {
        if (identical(_sessions[id]?.session, session)) _sessions.remove(id);
      },
    );
    return session;
  }

  Future<PostRepository> _create(VaultKey key, {String? accountId}) async {
    final secrets = await _derivation.derive(key.secret);
    final storage = _connections.storageFor(key.provider, accountId: accountId);
    final vaultFolder = await _resolveVaultFolder(key, storage, secrets);
    final repository = _repository(key, storage, secrets, vaultFolder);
    final publisher = await _publisher(
      key,
      storage,
      secrets,
      vaultFolder,
      repository,
    );
    return publisher == null
        ? repository
        : PublishingPostRepository(repository, publisher);
  }

  /// Публичная доска у читателя — только чтение, вход в облако не нужен.
  PostRepository openAsReader(ReaderKey key) {
    final reader = _readers[key.provider];
    if (reader == null) {
      throw UnsupportedError('${key.provider.title} boards are not supported');
    }
    final id = '${key.provider.code}:${key.locator}';
    return _boards.putIfAbsent(
      id,
      () => PublicBoardRepository(
        reader: reader,
        key: key,
        blobs: _cache.scope(
          'board-${hash.sha256.convert(utf8.encode(id)).toString().substring(0, 32)}',
        ),
      ),
    );
  }

  /// Управление доступом на чтение; `null`, если облако не умеет
  /// открывать файлы по ссылке.
  Future<BoardPublisher?> openBoard(VaultKey key) async {
    final accountId = _effectiveAccountId(key);
    final secrets = await _derivation.derive(key.secret);
    final storage = _connections.storageFor(key.provider, accountId: accountId);
    final vaultFolder = await _resolveVaultFolder(key, storage, secrets);
    return _publisher(
      key,
      storage,
      secrets,
      vaultFolder,
      _repository(key, storage, secrets, vaultFolder),
    );
  }

  @override
  Future<VaultSettings?> loadSettings(VaultKey key) async {
    final accountId = _effectiveAccountId(key);
    if (!_connections.isConnected(key.provider, accountId: accountId)) return null;
    return (await _settings(key)).load();
  }

  @override
  Future<void> saveSettings(VaultKey key, VaultSettings settings) async =>
      (await _settings(key, renameFolder: true)).save(settings);

  String _subVaultCacheKey(VaultKey parent) {
    final accountId = _effectiveAccountId(parent) ?? '';
    return '${parent.provider.code}:$accountId:${parent.isEncrypted}:${base64Url.encode(parent.secret)}';
  }

  String _subVaultCacheStamp(VaultKey parent) {
    final accountId = _effectiveAccountId(parent);
    return '${_connections.connectionEpoch(parent.provider, accountId)}';
  }

  @override
  List<VaultKey>? cachedSubVaults(VaultKey parent) {
    final cached = _subVaultCache[_subVaultCacheKey(parent)];
    if (cached != null && cached.stamp == _subVaultCacheStamp(parent)) {
      return cached.children;
    }
    return null;
  }

  @override
  Future<List<VaultKey>> listSubVaults(VaultKey parent) async {
    final children = await (await _subVaults(parent)).list();
    final resolved = await Future.wait(children.map(_withRemoteSettings));
    _subVaultCache[_subVaultCacheKey(parent)] = (
      stamp: _subVaultCacheStamp(parent),
      children: List.unmodifiable(resolved),
    );
    return resolved;
  }

  Future<VaultKey> _withRemoteSettings(VaultKey child) async {
    final settings = await loadSettings(child);
    return settings == null
        ? child
        : child.copyWith(
            label: settings.label,
            maxFileSize: settings.maxFileSize,
            icon: settings.icon ?? child.icon,
            tags: settings.tags.isNotEmpty ? settings.tags : child.tags,
          );
  }

  @override
  Future<VaultKey> createSubVault(VaultKey parent, String label) async {
    final created = await (await _subVaults(parent)).create(label);
    final current = cachedSubVaults(parent);
    if (current != null) {
      final updated = [...current, created]
        ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      _subVaultCache[_subVaultCacheKey(parent)] = (
        stamp: _subVaultCacheStamp(parent),
        children: List.unmodifiable(updated),
      );
    }
    return created;
  }

  @override
  Future<VaultKey> renameSubVault(
    VaultKey parent,
    VaultKey child,
    String label,
  ) async {
    final next = child.copyWith(label: label.trim());
    await saveSettings(
      next,
      VaultSettings(
        label: next.label,
        maxFileSize: next.maxFileSize,
        updatedAt: DateTime.now().toUtc(),
        icon: next.icon,
        tags: next.tags,
      ),
    );
    await (await _subVaults(parent)).update(next);
    _updateCachedSubVault(parent, next);
    return next;
  }

  @override
  Future<VaultKey> setSubVaultMaxFileSize(
    VaultKey parent,
    VaultKey child,
    int maxFileSize,
  ) async {
    final next = child.copyWith(maxFileSize: maxFileSize);
    await saveSettings(
      next,
      VaultSettings(
        label: next.label,
        maxFileSize: next.maxFileSize,
        updatedAt: DateTime.now().toUtc(),
        icon: next.icon,
        tags: next.tags,
      ),
    );
    await (await _subVaults(parent)).update(next);
    _updateCachedSubVault(parent, next);
    return next;
  }

  @override
  Future<VaultKey> setSubVaultTags(
    VaultKey parent,
    VaultKey child,
    List<String> tags,
  ) async {
    final next = child.copyWith(tags: tags);
    await saveSettings(
      next,
      VaultSettings(
        label: next.label,
        maxFileSize: next.maxFileSize,
        updatedAt: DateTime.now().toUtc(),
        icon: next.icon,
        tags: tags,
      ),
    );
    await (await _subVaults(parent)).update(next);
    _updateCachedSubVault(parent, next);
    return next;
  }

  @override
  Future<void> deleteSubVault(VaultKey parent, VaultKey child) async {
    await (await _subVaults(parent)).delete(child);
    final current = cachedSubVaults(parent);
    if (current != null) {
      final updated = current.where((c) => !c.sameVaultAs(child)).toList();
      _subVaultCache[_subVaultCacheKey(parent)] = (
        stamp: _subVaultCacheStamp(parent),
        children: List.unmodifiable(updated),
      );
    }
  }

  void _updateCachedSubVault(VaultKey parent, VaultKey next) {
    final current = cachedSubVaults(parent);
    if (current == null) return;
    final updated = [
      for (final c in current) c.sameVaultAs(next) ? next : c,
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    _subVaultCache[_subVaultCacheKey(parent)] = (
      stamp: _subVaultCacheStamp(parent),
      children: List.unmodifiable(updated),
    );
  }

  Future<SubVaultStore> _subVaults(VaultKey parent) async {
    final accountId = _effectiveAccountId(parent);
    final secrets = await _derivation.derive(parent.secret);
    return SubVaultStore(
      storage: _connections.storageFor(parent.provider, accountId: accountId),
      parent: parent.copyWith(
        accountId: accountId,
        accountEmail: _connections.findAccountForVault(parent)?.email,
      ),
      vaultId: secrets.vaultId,
      cipher: _cipherFor(parent, secrets),
      derivation: _derivation,
    );
  }

  Future<VaultSettingsStore> _settings(
    VaultKey key, {
    bool renameFolder = false,
  }) async {
    final accountId = _effectiveAccountId(key);
    final secrets = await _derivation.derive(key.secret);
    final storage = _connections.storageFor(key.provider, accountId: accountId);
    final vaultFolder = await _resolveVaultFolder(
      key,
      storage,
      secrets,
      renameToLabel: renameFolder,
    );
    return VaultSettingsStore(
      storage: storage,
      vaultId: vaultFolder,
      cipher: _cipherFor(key, secrets),
    );
  }

  /// Возвращает имя папки доски в хранилище (для зашифрованных — `vaultId`,
  /// для открытых — человекочитаемое имя `Название [код]`).
  Future<String> resolveVaultFolder(VaultKey key) async {
    final accountId = _effectiveAccountId(key);
    final secrets = await _derivation.derive(key.secret);
    final storage = _connections.storageFor(key.provider, accountId: accountId);
    return _resolveVaultFolder(key, storage, secrets);
  }

  Future<String> _resolveVaultFolder(
    VaultKey key,
    CloudStorage storage,
    VaultSecrets secrets, {
    bool renameToLabel = false,
  }) async {
    if (key.isEncrypted) return secrets.vaultId;
    return PlainVaultFolder.resolve(
      storage,
      vaultId: secrets.vaultId,
      label: key.label,
      renameToLabel: renameToLabel,
    );
  }

  Cipher _cipherFor(VaultKey key, VaultSecrets secrets) => key.isEncrypted
      ? AesGcmCipher(secrets.encryptionKey)
      : const PlaintextCipher();

  EncryptedCloudPostRepository _repository(
    VaultKey key,
    CloudStorage storage,
    VaultSecrets secrets,
    String vaultFolder,
  ) => EncryptedCloudPostRepository(
    storage: storage,
    vaultId: vaultFolder,
    cipher: _cipherFor(key, secrets),
    deviceName: _deviceName(),
    maxFileSize: key.maxFileSize,
    plainFileNames: !key.isEncrypted,
    blobs: _cache.scope('${key.provider.code}-${secrets.vaultId}'),
  );

  Future<BoardPublisher?> _publisher(
    VaultKey key,
    CloudStorage storage,
    VaultSecrets secrets,
    String vaultFolder,
    PostRepository posts,
  ) async {
    if (storage is! PublicSharing) return null;
    return BoardPublisher(
      storage: storage,
      sharing: storage as PublicSharing,
      vaultId: vaultFolder,
      cipher: _cipherFor(key, secrets),
      encryptionKey: key.isEncrypted ? secrets.encryptionKey : const [],
      signer: await BoardSigner.fromSeed(
        await _derivation.boardSigningSeed(key.secret),
      ),
      provider: key.provider,
      plainFileNames: !key.isEncrypted,
      loadPosts: posts.fetchPosts,
    );
  }
}
