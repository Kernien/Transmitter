import 'package:flutter/foundation.dart';

import '../core/crypto/aes_gcm_cipher.dart';
import '../core/crypto/board_signature.dart';
import '../core/crypto/cipher.dart';
import '../core/crypto/plaintext_cipher.dart';
import '../core/errors/app_error.dart';
import '../core/persistence/blob_cache.dart';
import '../core/storage/cloud_storage.dart';
import '../core/storage/public_sharing.dart';
import '../core/vault/reader_key.dart';
import '../core/vault/vault_key.dart';
import '../domain/post.dart';
import 'board_manifest_codec.dart';
import 'encrypted_cloud_post_repository.dart';
import 'post_repository.dart';

/// Владелец закрыл доступ к доске: опись по ссылке больше не открывается.
class BoardClosedException implements Exception, CodedError {
  const BoardClosedException();

  @override
  ErrorCode get code => ErrorCode.boardClosed;

  @override
  Map<String, Object> get args => const {};

  @override
  String toString() => describeForLog(this);
}

/// Публичная доска со стороны читателя: только чтение, без входа в облако.
///
/// Лента — из описи по ссылке (подпись владельца проверяется до
/// расшифровки), файлы — по своим ссылкам, тем же ключом. Изменить ничего
/// нельзя: методы записи бросают [UnsupportedError], а интерфейс их не
/// предлагает ([isReadOnly]).
class PublicBoardRepository implements PostRepository {
  PublicBoardRepository({
    required this._reader,
    required ReaderKey key,
    this._blobs = const NoBlobCache(),
  }) : _locator = key.locator,
       _cipher = key.isEncrypted
           ? AesGcmCipher(key.encryptionKey)
           : const PlaintextCipher(),
       _verifier = BoardVerifier(key.ownerPublicKey);

  final PublicFileReader _reader;
  final String _locator;
  final Cipher _cipher;
  final BoardVerifier _verifier;

  /// Последняя опись на устройстве — доска открывается сразу, даже без сети.
  final BlobCache _blobs;
  static const String _manifestKey = 'manifest.board';

  /// Адреса файлов из последней прочитанной описи.
  Map<String, String> _files = const {};

  List<Post>? _lastPosts;
  String? _ownerLabel;

  /// Название доски у владельца из последней описи (он мог её переименовать).
  String? get ownerLabel => _ownerLabel;

  @override
  List<Post>? get cachedPosts => _lastPosts;

  @override
  bool get isReadOnly => true;

  @override
  int get maxFileSize => VaultKey.absoluteMaxFileSize;

  @override
  Object? get backgroundError => null;

  @override
  Future<List<Post>> fetchPosts() async {
    final Uint8List bytes;
    try {
      bytes = await _reader.download(_locator);
    } on StorageNotFoundException {
      // Доступ закрыт — сохранённая копия больше не нужна.
      await _blobs.delete(_manifestKey);
      for (final id in _files.keys) {
        await _blobs.delete(attachmentCacheKey(id));
      }
      throw const BoardClosedException();
    }
    final posts = await _apply(bytes);
    await _blobs.write(_manifestKey, bytes);
    return posts;
  }

  @override
  Future<void> warmUp() async {
    if (_lastPosts != null) return;
    final bytes = await _blobs.read(_manifestKey);
    if (bytes == null) return;
    try {
      await _apply(bytes);
    } on Object {
      await _blobs.delete(_manifestKey);
    }
  }

  /// Проверяет подпись, расшифровывает и запоминает опись.
  Future<List<Post>> _apply(Uint8List bytes) async {
    final snapshot = await BoardManifestCodec(_cipher).decode(bytes, _verifier);
    // Файлы записей, которые владелец удалил, убираем и из кеша.
    for (final id in _files.keys) {
      if (!snapshot.fileLocators.containsKey(id)) {
        await _blobs.delete(attachmentCacheKey(id));
      }
    }
    _files = snapshot.fileLocators;
    _ownerLabel = snapshot.label;
    return _lastPosts = snapshot.posts;
  }

  @override
  Future<Uint8List> downloadAttachment(
    Attachment attachment, {
    ProgressCallback? onProgress,
  }) async {
    final key = attachmentCacheKey(attachment.id);
    final cached = await _blobs.read(key);
    if (cached != null) {
      try {
        return await _cipher.decrypt(cached);
      } on DecryptionException {
        await _blobs.delete(key);
      }
    }
    final locator = _files[attachment.id];
    if (locator == null) throw StorageNotFoundException(attachment.fileName);
    final encrypted = await _reader.download(locator, onProgress: onProgress);
    final bytes = await _cipher.decrypt(encrypted);
    if (encrypted.length <= EncryptedCloudPostRepository.maxCachedAttachmentSize) {
      try {
        await _blobs.write(key, encrypted);
      } catch (_) {
        // Ошибка кеширования не должна прерывать скачивание.
      }
    }
    return bytes;
  }

  @override
  Stream<Uint8List> downloadAttachmentStream(
    Attachment attachment, {
    ProgressCallback? onProgress,
  }) async* {
    final key = attachmentCacheKey(attachment.id);
    final cached = await _blobs.read(key);
    if (cached != null) {
      try {
        final result = await _cipher.decrypt(cached);
        onProgress?.call(cached.length, cached.length);
        yield result;
        return;
      } on DecryptionException {
        await _blobs.delete(key);
      }
    }
    final locator = _files[attachment.id];
    if (locator == null) throw StorageNotFoundException(attachment.fileName);
    final encryptedStream = _reader.downloadStream(
      locator,
      onProgress: onProgress,
    );
    yield* _cipher.decryptStream(encryptedStream);
  }

  @override
  Future<Post> sendText(String text) => _readOnly();

  @override
  Future<Post> sendFile({
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    String caption = '',
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> sendFileStream({
    required String fileName,
    required Stream<List<int>> stream,
    required int size,
    String? mimeType,
    String caption = '',
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> sendFolder({
    required String folderName,
    required List<PickedFile> files,
    String caption = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _readOnly();

  @override
  Future<void> deletePost(Post post) => _readOnly();

  @override
  Future<Post> setNote(Post post, String text) => _readOnly();

  @override
  Future<Post> setPinned(Post post, bool isPinned) => _readOnly();

  @override
  Future<Post> updatePostTags(Post post, List<String> tags) => _readOnly();

  @override
  Future<Post> updateFileContent({
    required Post post,
    required Uint8List bytes,
    String? fileName,
    String? mimeType,
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> replaceFile({
    required Post post,
    required PickedFile file,
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> renameAttachment({
    required Post post,
    required String newFileName,
  }) => _readOnly();

  @override
  Future<Post> replaceFolder({
    required Post post,
    required String folderName,
    required List<PickedFile> files,
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _readOnly();

  @override
  Future<Post> renameFolder({
    required Post post,
    required String newFolderName,
  }) => _readOnly();

  @override
  Future<Post?> updateFolderStructure({
    required Post post,
    required FolderAttachment updatedFolder,
    List<String> removedEntryIds = const [],
  }) => _readOnly();

  @override
  Future<Post> replaceFolderEntry({
    required Post post,
    required String entryId,
    required Uint8List bytes,
    String? newRelativePath,
    String? mimeType,
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> addFilesToFolder({
    required Post post,
    required List<PickedFile> files,
    String targetSubdir = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _readOnly();

  @override
  Future<Post> sendAlbum({
    required List<PickedFile> files,
    String caption = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _readOnly();

  @override
  Future<Post> addAlbumPhotos({
    required Post post,
    required List<PickedFile> files,
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _readOnly();

  @override
  Future<Post?> removeAlbumPhoto({
    required Post post,
    required String attachmentId,
  }) => _readOnly();

  @override
  Future<Post> replaceAlbumPhoto({
    required Post post,
    required String attachmentId,
    required PickedFile file,
    ProgressCallback? onProgress,
  }) => _readOnly();

  @override
  Future<Post> updateAlbum({
    required Post post,
    List<Attachment>? attachments,
    String? text,
  }) => _readOnly();

  static Never _readOnly() =>
      throw UnsupportedError('Public board is read-only');
}
