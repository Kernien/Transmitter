import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/post.dart';
import 'board_publisher.dart';
import 'post_repository.dart';

/// Обёртка над репозиторием владельца: после чтения ленты и каждого
/// изменения обновляет опись публичной доски (если доступ на чтение открыт).
///
/// Обновление идёт в фоне и не задерживает ленту; его ошибка видна в
/// [backgroundError], но не мешает работать с записями.
class PublishingPostRepository implements PostRepository {
  PublishingPostRepository(this._inner, this._publisher);

  final PostRepository _inner;
  final BoardPublisher _publisher;

  Object? _error;
  List<Post>? _latest;
  Future<void>? _running;
  Future<void>? _refreshing;
  bool _again = false;

  @override
  int get maxFileSize => _inner.maxFileSize;

  @override
  bool get isReadOnly => _inner.isReadOnly;

  @override
  List<Post>? get cachedPosts => _inner.cachedPosts;

  @override
  Future<void> warmUp() => _inner.warmUp();

  @override
  Object? get backgroundError => _error ?? _inner.backgroundError;

  /// Завершение фонового обновления описи (для тестов).
  @visibleForTesting
  Future<void> get idle async {
    await _refreshing;
    while (_running != null) {
      await _running;
    }
  }

  @override
  Future<List<Post>> fetchPosts() async {
    final posts = await _inner.fetchPosts();
    _schedule(posts);
    return posts;
  }

  @override
  Future<Post> sendText(String text) => _changed(_inner.sendText(text));

  @override
  Future<Post> sendFile({
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    String caption = '',
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.sendFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      caption: caption,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> sendFileStream({
    required String fileName,
    required Stream<List<int>> stream,
    required int size,
    String? mimeType,
    String caption = '',
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.sendFileStream(
      fileName: fileName,
      stream: stream,
      size: size,
      mimeType: mimeType,
      caption: caption,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> sendFolder({
    required String folderName,
    required List<PickedFile> files,
    String caption = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _changed(
    _inner.sendFolder(
      folderName: folderName,
      files: files,
      caption: caption,
      onProgress: onProgress,
      isCancelled: isCancelled,
    ),
  );

  @override
  Future<Uint8List> downloadAttachment(
    Attachment attachment, {
    ProgressCallback? onProgress,
  }) => _inner.downloadAttachment(attachment, onProgress: onProgress);

  @override
  Stream<Uint8List> downloadAttachmentStream(
    Attachment attachment, {
    ProgressCallback? onProgress,
  }) => _inner.downloadAttachmentStream(attachment, onProgress: onProgress);

  @override
  Future<void> deletePost(Post post) => _changed(_inner.deletePost(post));

  @override
  Future<Post> setNote(Post post, String text) =>
      _changed(_inner.setNote(post, text));

  @override
  Future<Post> setPinned(Post post, bool isPinned) =>
      _changed(_inner.setPinned(post, isPinned));

  @override
  Future<Post> updatePostTags(Post post, List<String> tags) =>
      _changed(_inner.updatePostTags(post, tags));

  @override
  Future<Post> updateFileContent({
    required Post post,
    required Uint8List bytes,
    String? fileName,
    String? mimeType,
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.updateFileContent(
      post: post,
      bytes: bytes,
      fileName: fileName,
      mimeType: mimeType,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> replaceFile({
    required Post post,
    required PickedFile file,
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.replaceFile(
      post: post,
      file: file,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> renameAttachment({
    required Post post,
    required String newFileName,
  }) => _changed(
    _inner.renameAttachment(
      post: post,
      newFileName: newFileName,
    ),
  );

  @override
  Future<Post> replaceFolder({
    required Post post,
    required String folderName,
    required List<PickedFile> files,
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _changed(
    _inner.replaceFolder(
      post: post,
      folderName: folderName,
      files: files,
      onProgress: onProgress,
      isCancelled: isCancelled,
    ),
  );

  @override
  Future<Post> renameFolder({
    required Post post,
    required String newFolderName,
  }) => _changed(
    _inner.renameFolder(
      post: post,
      newFolderName: newFolderName,
    ),
  );

  @override
  Future<Post?> updateFolderStructure({
    required Post post,
    required FolderAttachment updatedFolder,
    List<String> removedEntryIds = const [],
  }) => _changed(
    _inner.updateFolderStructure(
      post: post,
      updatedFolder: updatedFolder,
      removedEntryIds: removedEntryIds,
    ),
  );

  @override
  Future<Post> replaceFolderEntry({
    required Post post,
    required String entryId,
    required Uint8List bytes,
    String? newRelativePath,
    String? mimeType,
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.replaceFolderEntry(
      post: post,
      entryId: entryId,
      bytes: bytes,
      newRelativePath: newRelativePath,
      mimeType: mimeType,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> sendAlbum({
    required List<PickedFile> files,
    String caption = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _changed(
    _inner.sendAlbum(
      files: files,
      caption: caption,
      onProgress: onProgress,
      isCancelled: isCancelled,
    ),
  );

  @override
  Future<Post> addAlbumPhotos({
    required Post post,
    required List<PickedFile> files,
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _changed(
    _inner.addAlbumPhotos(
      post: post,
      files: files,
      onProgress: onProgress,
      isCancelled: isCancelled,
    ),
  );

  @override
  Future<Post?> removeAlbumPhoto({
    required Post post,
    required String attachmentId,
  }) => _changed(
    _inner.removeAlbumPhoto(post: post, attachmentId: attachmentId),
  );

  @override
  Future<Post> replaceAlbumPhoto({
    required Post post,
    required String attachmentId,
    required PickedFile file,
    ProgressCallback? onProgress,
  }) => _changed(
    _inner.replaceAlbumPhoto(
      post: post,
      attachmentId: attachmentId,
      file: file,
      onProgress: onProgress,
    ),
  );

  @override
  Future<Post> updateAlbum({
    required Post post,
    List<Attachment>? attachments,
    String? text,
  }) => _changed(
    _inner.updateAlbum(post: post, attachments: attachments, text: text),
  );

  @override
  Future<Post> addFilesToFolder({
    required Post post,
    required List<PickedFile> files,
    String targetSubdir = '',
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) => _changed(
    _inner.addFilesToFolder(
      post: post,
      files: files,
      targetSubdir: targetSubdir,
      onProgress: onProgress,
      isCancelled: isCancelled,
    ),
  );

  Future<T> _changed<T>(Future<T> change) async {
    final result = await change;
    // Лента уже в кеше репозитория: запрос — только список файлов.
    final refreshing = _inner.fetchPosts().then(_schedule, onError: _remember);
    _refreshing = refreshing;
    unawaited(refreshing);
    return result;
  }

  /// Обновления идут по одному; пришедшие во время обновления записи
  /// попадут в следующий проход.
  void _schedule(List<Post> posts) {
    _latest = posts;
    if (_running != null) {
      _again = true;
      return;
    }
    _running = _drain().whenComplete(() => _running = null);
  }

  Future<void> _drain() async {
    do {
      _again = false;
      try {
        await _publisher.sync(_latest!);
        _error = null;
      } catch (e) {
        _remember(e);
      }
    } while (_again);
  }

  void _remember(Object error) {
    debugPrint('Board update failed: $error');
    _error = error;
  }
}
