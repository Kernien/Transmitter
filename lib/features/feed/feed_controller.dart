import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../core/errors/app_error.dart';
import '../../core/files/external_opener.dart';
import '../../core/files/file_transfer_service.dart';
import '../../core/files/image_editor.dart';
import '../../core/files/media_picker.dart';
import '../../core/share/outgoing_share.dart';
import '../../core/utils/clock.dart';
import '../../core/vault/vault_key.dart';
import '../../data/post_repository.dart';
import '../../domain/post.dart';
import '../../domain/transfer_progress.dart';
import 'attachment_previews.dart';
import 'selection_exporter.dart';

/// Результат предпросмотра группы фото перед отправкой.
typedef AlbumPreviewResult = ({List<PickedFile> files, String caption});

/// Колбэк предпросмотра группы из 2+ фото перед отправкой (`null` — отмена).
typedef AlbumPreviewCallback =
    Future<AlbumPreviewResult?> Function(
      List<PickedFile> images,
      String initialCaption,
    );

/// Состояние ленты одной базы: загрузка, периодический опрос облака,
/// отправка, удаление постов и сохранение файлов.
class FeedController extends ChangeNotifier {
  FeedController(
    this._repository, {
    required this._files,
    required this._pollInterval,
    this._media = const NoMediaPicker(),
    this._opener = const NoExternalOpener(),
    this._share = const DisabledShareSender(),
    this._clock = DateTime.now,
    ExportTexts exportTexts = ExportTexts.english,
  }) : _exporter = SelectionExporter(_repository, exportTexts) {
    // Повторный вход в ленту: записи уже известны — показываем их сразу,
    // обновление идёт в фоне.
    final cached = _repository.cachedPosts;
    if (cached != null) {
      _posts = cached;
      _initialLoad = false;
    }
  }

  final PostRepository _repository;
  final FileTransferService _files;
  final MediaPicker _media;
  final ExternalOpener _opener;
  final ShareSender _share;
  final Duration _pollInterval;
  final Clock _clock;
  final SelectionExporter _exporter;
  Timer? _timer;
  bool _refreshing = false;
  bool _disposed = false;

  List<Post> _posts = const [];
  bool _initialLoad = true;
  bool _sending = false;
  bool _bulkBusy = false;
  final Set<String> _saving = {};
  final Map<String, TransferProgress> _transfers = {};
  final Set<String> _cancelledTransfers = {};
  final Set<String> _selected = {};
  Object? _error;

  List<Post> get posts => _posts;

  /// Все уникальные теги постов в текущей ленте, отсортированные по алфавиту.
  List<String> get allTags {
    final set = <String>{};
    for (final p in _posts) {
      set.addAll(p.tags);
    }
    final list = set.toList();
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return List.unmodifiable(list);
  }
  bool get isInitialLoad => _initialLoad;
  bool get isSending => _sending;

  /// Последняя ошибка; текст на языке интерфейса — `describeError`.
  Object? get error => _error;

  /// Идёт ли сейчас скачивание файла из этого поста.
  bool isSaving(Post post) => _saving.contains(post.id);

  /// Прогресс передачи файла для этого поста (`null`, если передача не идёт).
  TransferProgress? transferProgress(Post post) => _transfers[post.id];

  /// Проверяет, была ли отменена передача.
  bool isTransferCancelled(String id) => _cancelledTransfers.contains(id);

  /// Отменяет передачу конкретного файла или папки.
  void cancelTransfer(String id) {
    _cancelledTransfers.add(id);
    _transfers.remove(id);
    if (id.startsWith('pending_')) {
      _posts = _posts.where((p) => p.id != id).toList();
    }
    _sending = _transfers.isNotEmpty;
    _notify();
  }

  /// Отменяет текущую отправку.
  void cancelActiveSend() {
    for (final id in _transfers.keys.toList()) {
      _cancelledTransfers.add(id);
    }
    _transfers.clear();
    _posts = _posts.where((p) => !p.id.startsWith('pending_')).toList();
    _sending = false;
    _notify();
  }

  // ---- Выделение нескольких постов ----

  String? _lastSelectedPostId;

  bool get isSelecting => _selected.isNotEmpty;
  int get selectedCount => _selected.length;
  Set<String> get selectedIds => Set.unmodifiable(_selected);

  /// Идёт групповое скачивание или удаление.
  bool get isBulkBusy => _bulkBusy;

  bool isSelected(Post post) => _selected.contains(post.id);

  void toggleSelection(Post post) {
    if (post.id.startsWith('pending_')) return;
    if (!_selected.remove(post.id)) _selected.add(post.id);
    _lastSelectedPostId = post.id;
    _notify();
  }

  /// Переключает выделение поста; если зажат Shift и уже есть выделенные
  /// посты, выделяет весь диапазон между последним выбранным и [post].
  void toggleSelectionWithRange(
    Post post,
    List<Post> orderedPosts, {
    required bool shiftPressed,
  }) {
    if (shiftPressed && isSelecting && _lastSelectedPostId != null) {
      final from = orderedPosts.indexWhere((p) => p.id == _lastSelectedPostId);
      final to = orderedPosts.indexWhere((p) => p.id == post.id);
      if (from >= 0 && to >= 0) {
        selectRange(orderedPosts, from, to, select: true);
        return;
      }
    }
    toggleSelection(post);
  }

  /// Выделяет или снимает выделение со всех постов в диапазоне [fromIndex]..[toIndex]
  /// списка [orderedPosts] поверх базового набора [baseSelection] (для drag-to-select).
  void selectRange(
    List<Post> orderedPosts,
    int fromIndex,
    int toIndex, {
    required bool select,
    Set<String>? baseSelection,
  }) {
    if (orderedPosts.isEmpty) return;
    final start = (fromIndex < toIndex ? fromIndex : toIndex).clamp(
      0,
      orderedPosts.length - 1,
    );
    final end = (fromIndex > toIndex ? fromIndex : toIndex).clamp(
      0,
      orderedPosts.length - 1,
    );
    final next = Set<String>.from(baseSelection ?? _selected);
    for (var i = start; i <= end; i++) {
      final id = orderedPosts[i].id;
      if (id.startsWith('pending_')) continue;
      if (select) {
        next.add(id);
      } else {
        next.remove(id);
      }
    }
    if (next.length == _selected.length && _selected.containsAll(next)) {
      return;
    }
    _selected
      ..clear()
      ..addAll(next);
    if (toIndex >= 0 && toIndex < orderedPosts.length) {
      _lastSelectedPostId = orderedPosts[toIndex].id;
    }
    _notify();
  }

  void selectAll() {
    _selected.addAll(
      _posts.where((p) => !p.id.startsWith('pending_')).map((p) => p.id),
    );
    _notify();
  }

  void clearSelection() {
    _selected.clear();
    _lastSelectedPostId = null;
    _notify();
  }

  List<Post> get _selectedPosts =>
      _posts.where((p) => _selected.contains(p.id)).toList();

  /// Сохраняет выбранное одним файлом (см. [SelectionExporter]).
  /// Возвращает `true`, если файл сохранён; после этого выделение снимается.
  Future<bool> saveSelected() => _runBulk(() async {
    final exported = await _exporter.export(_selectedPosts, now: _clock());
    final saved = await _files.saveFile(
      fileName: exported.fileName,
      bytes: exported.bytes,
      mimeType: exported.mimeType,
    );
    if (saved) _selected.clear();
    return saved;
  });

  /// Удаляет выбранные посты на всех устройствах. Возвращает число удалённых.
  Future<int> deleteSelected() async {
    var deleted = 0;
    await _runBulk(() async {
      for (final post in _selectedPosts) {
        await _repository.deletePost(post);
        _posts = _posts.where((p) => p.id != post.id).toList();
        _selected.remove(post.id);
        deleted++;
        _notify();
      }
      return true;
    });
    return deleted;
  }

  // ---- «Поделиться» в другие приложения ----

  bool get canShare => _share.isAvailable;

  /// Содержимое вложений для превью и просмотра фото (с кешем в памяти).
  late final AttachmentPreviews previews = AttachmentPreviews(
    _repository.downloadAttachment,
  );

  /// Публичная доска у читателя: без отправки, комментариев и удаления.
  bool get isReadOnly => _repository.isReadOnly;

  /// Лимит размера файла в этой базе.
  int get maxFileSize => _repository.maxFileSize;

  /// Сервис выбора и сохранения файлов.
  FileTransferService get files => _files;

  /// Открывает системное меню «Поделиться» для одного поста.
  Future<void> sharePost(Post post) async {
    if (_saving.contains(post.id)) return;
    _saving.add(post.id);
    _notify();
    try {
      await _shareMany([post]);
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _saving.remove(post.id);
      _notify();
    }
  }

  /// Делится выбранными постами разом: тексты одним сообщением, файлы
  /// вложениями. После этого выделение снимается.
  Future<bool> shareSelected() => _runBulk(() async {
    await _shareMany(_selectedPosts);
    _selected.clear();
    return true;
  });

  Future<void> _shareMany(List<Post> posts) async {
    final ordered = [...posts]
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final text = ordered
        .map((p) => p.text)
        .where((t) => t.isNotEmpty)
        .join('\n\n');
    final files = <OutgoingFile>[
      for (final post in ordered) ...[
        if (post.attachment case final attachment?)
          OutgoingFile(
            name: attachment.fileName,
            bytes: await _repository.downloadAttachment(attachment),
            mimeType: attachment.mimeType,
          ),
        if (post.folder case final folder?)
          for (final entry in folder.files)
            OutgoingFile(
              name: entry.fileName,
              bytes: await _repository.downloadAttachment(entry.toAttachment()),
              mimeType: entry.mimeType,
            ),
      ],
    ];
    await _share.share(text: text, files: files);
  }

  Future<bool> _runBulk(Future<bool> Function() action) async {
    if (_bulkBusy || _selected.isEmpty) return false;
    _bulkBusy = true;
    _error = null;
    _notify();
    try {
      return await action();
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _bulkBusy = false;
      _notify();
    }
  }

  void start() {
    _firstLoad();
    _timer = Timer.periodic(_pollInterval, (_) => refresh());
  }

  /// Сначала — записи, сохранённые на устройстве (лента появляется сразу,
  /// даже без сети), затем обновление из облака.
  Future<void> _firstLoad() async {
    if (_initialLoad) {
      try {
        await _repository.warmUp();
      } catch (e) {
        debugPrint('Local cache unavailable: $e');
      }
      final cached = _repository.cachedPosts;
      if (cached != null && _initialLoad) {
        _posts = cached;
        _initialLoad = false;
        _notify();
      }
    }
    await refresh();
  }

  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final remote = await _repository.fetchPosts();
      // Посты, удалённые на других устройствах, больше нельзя выбрать.
      final ids = remote.map((p) => p.id).toSet();
      _selected.retainWhere(ids.contains);
      // Например, не удалось обновить публичную доску: лента работает,
      // но владелец должен об этом знать.
      _error = _repository.backgroundError;

      // Сохраняем локальные временные записи, которые ещё загружаются.
      // Важно не удалять их по совпадению имени файла или папки с уже
      // существующими в ленте старыми постами, иначе при повторной отправке
      // папки или файла с тем же именем карточка загрузки пропадёт из ленты.
      final pending = _posts.where((p) => p.id.startsWith('pending_')).toList();
      final activePending = pending.where((p) {
        return _transfers.containsKey(p.id) && !_cancelledTransfers.contains(p.id);
      }).toList();

      _posts = [...remote, ...activePending];
    } catch (e) {
      _error = e;
      // Владелец закрыл доску: старые записи не показываем — их файлы уже
      // не открыть. При других ошибках (нет сети) лента остаётся.
      if (e is CodedError && e.code == ErrorCode.boardClosed) {
        _posts = const [];
        _selected.clear();
      }
    } finally {
      _refreshing = false;
      _initialLoad = false;
      _notify();
    }
  }

  /// Возвращает `true`, если сообщение отправлено.
  Future<bool> sendText(String text) =>
      _runSend(() => _repository.sendText(text));

  /// Предлагает выбрать один или несколько файлов и отправляет их по очереди
  /// (подпись [caption] прикрепляется к первому отправленному файлу).
  /// Возвращает `true`, если отправлен хотя бы один файл (`false` — отмена или ошибка).
  Future<bool> attachFile({
    String caption = '',
    AlbumPreviewCallback? onPreviewAlbum,
  }) => _attach(
    () => _files.pickFiles(maxSize: _repository.maxFileSize),
    caption: caption,
    onPreviewAlbum: onPreviewAlbum,
  );

  /// Предлагает выбрать папку на устройстве и отправляет её как единый пост
  /// со структурой файлов.
  Future<bool> attachFolder({String caption = ''}) async {
    if (_sending) return false;
    final PickedFolder? folder;
    try {
      folder = await _files.pickFolder(maxSize: _repository.maxFileSize);
    } catch (e) {
      _error = e;
      _notify();
      return false;
    }
    if (folder == null || folder.files.isEmpty) return false;
    return sendFolder(folder, caption: caption);
  }

  /// Отправляет папку со всеми файлами.
  Future<bool> sendFolder(PickedFolder folder, {String caption = ''}) async {
    final tempId =
        'pending_${_clock().millisecondsSinceEpoch}_folder_${folder.name}';
    final entries = [
      for (var i = 0; i < folder.files.length; i++)
        FolderEntry(
          id: 'pending_entry_${i}_${folder.files[i].name}',
          relativePath: folder.files[i].pathInFolder,
          size: folder.files[i].size,
          mimeType: folder.files[i].mimeType,
        ),
    ];
    final folderAttachment = FolderAttachment(
      name: folder.name,
      files: entries,
    );
    final pendingPost = Post(
      id: tempId,
      kind: PostKind.folder,
      createdAt: _clock(),
      senderDevice: '',
      text: caption.trim(),
      folder: folderAttachment,
    );
    _posts = [..._posts, pendingPost];
    _sending = true;
    _transfers[tempId] = TransferProgress(
      transferred: 0,
      total: folder.totalSize,
      bytesPerSecond: 0,
    );
    _notify();

    try {
      final tracker = TransferTracker(clock: _clock);
      _transfers[tempId] = tracker.update(0, folder.totalSize);
      _notify();

      final realPost = await _repository.sendFolder(
        folderName: folder.name,
        files: folder.files,
        caption: caption,
        onProgress: (count, total) {
          _transfers[tempId] = tracker.update(count, total);
          _notify();
        },
        isCancelled: () => isTransferCancelled(tempId),
      );
      final hasPending = _posts.any((p) => p.id == tempId);
      if (hasPending) {
        _posts = [for (final p in _posts) p.id == tempId ? realPost : p];
      } else {
        _posts = [..._posts.where((p) => p.id != realPost.id), realPost];
      }
      _transfers.remove(tempId);
      _error = null;
      _notify();
      return true;
    } catch (e) {
      _posts = _posts.where((p) => p.id != tempId).toList();
      _transfers.remove(tempId);
      if (e is! TransferCancelledException && !isTransferCancelled(tempId)) {
        _error = e;
      }
      _notify();
      return false;
    } finally {
      _cancelledTransfers.remove(tempId);
      _sending = _transfers.isNotEmpty;
      _notify();
    }
  }

  /// Отправляет альбом из 2–[Post.maxAlbumSize] изображений одним постом.
  Future<bool> sendAlbum(List<PickedFile> files, {String caption = ''}) async {
    if (files.isEmpty) return false;
    final limited = files.length > Post.maxAlbumSize
        ? files.sublist(0, Post.maxAlbumSize)
        : files;
    final nowMs = _clock().millisecondsSinceEpoch;
    final tempId = 'pending_${nowMs}_album_${limited.length}';
    final tempAttachments = <Attachment>[];
    for (var i = 0; i < limited.length; i++) {
      final f = limited[i];
      final attId = '${tempId}_$i';
      final att = Attachment(
        id: attId,
        fileName: f.name,
        size: f.size,
        mimeType: f.mimeType,
      );
      if (f.hasBytesInMemory && f.bytes.length <= attachmentPreviewAutoLimit) {
        previews.remember(attId, f.bytes);
      }
      tempAttachments.add(att);
    }
    final totalSize = limited.fold<int>(0, (sum, f) => sum + f.size);
    final pendingPost = Post(
      id: tempId,
      kind: PostKind.file,
      createdAt: _clock(),
      senderDevice: '',
      text: caption.trim(),
      attachment: tempAttachments.first,
      attachments: tempAttachments.length > 1 ? tempAttachments : const [],
    );
    _posts = [..._posts, pendingPost];
    _sending = true;
    _transfers[tempId] = TransferProgress(
      transferred: 0,
      total: totalSize,
      bytesPerSecond: 0,
    );
    _notify();

    try {
      final tracker = TransferTracker(clock: _clock);
      _transfers[tempId] = tracker.update(0, totalSize);
      _notify();

      final realPost = await _repository.sendAlbum(
        files: limited,
        caption: caption,
        onProgress: (count, total) {
          _transfers[tempId] = tracker.update(count, total);
          _notify();
        },
        isCancelled: () => isTransferCancelled(tempId),
      );
      final realList = realPost.allAttachments;
      for (var i = 0; i < realList.length && i < limited.length; i++) {
        final f = limited[i];
        if (f.hasBytesInMemory &&
            f.bytes.length <= attachmentPreviewAutoLimit) {
          previews.remember(realList[i].id, f.bytes);
        }
      }
      final hasPending = _posts.any((p) => p.id == tempId);
      if (hasPending) {
        _posts = [for (final p in _posts) p.id == tempId ? realPost : p];
      } else {
        _posts = [..._posts.where((p) => p.id != realPost.id), realPost];
      }
      _transfers.remove(tempId);
      _error = null;
      _notify();
      return true;
    } catch (e) {
      _posts = _posts.where((p) => p.id != tempId).toList();
      _transfers.remove(tempId);
      if (e is! TransferCancelledException && !isTransferCancelled(tempId)) {
        _error = e;
      }
      _notify();
      return false;
    } finally {
      _cancelledTransfers.remove(tempId);
      _sending = _transfers.isNotEmpty;
      _notify();
    }
  }

  /// Можно ли выбрать фото или видео в Галерее (на телефоне).
  bool get canAttachMedia => _media.isAvailable;

  /// Можно ли открыть файл в другом приложении (на устройствах — да).
  bool get canOpenExternally => _opener.isAvailable;

  /// Открывает файл поста программой по умолчанию (или на выбор).
  Future<void> openExternally(Post post) async {
    final attachment = post.attachment;
    if (attachment == null || _saving.contains(post.id)) return;
    _saving.add(post.id);
    _notify();
    try {
      final cached = previews.peek(attachment);
      final Uint8List bytes;
      if (cached != null) {
        bytes = cached;
      } else {
        final tracker = TransferTracker(clock: _clock);
        _transfers[post.id] = tracker.update(0, attachment.size);
        _notify();
        bytes = await _repository.downloadAttachment(
          attachment,
          onProgress: (count, total) {
            _transfers[post.id] = tracker.update(count, total);
            _notify();
          },
        );
      }
      await _opener.open(
        fileName: attachment.fileName,
        bytes: bytes,
        mimeType: attachment.mimeType,
      );
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _saving.remove(post.id);
      _transfers.remove(post.id);
      _notify();
    }
  }

  /// Открытие отдельного вложения внешней программой.
  Future<void> openAttachmentExternally(Attachment attachment) async {
    try {
      final cached = previews.peek(attachment);
      final Uint8List bytes;
      if (cached != null) {
        bytes = cached;
      } else {
        bytes = await _repository.downloadAttachment(attachment);
      }
      await _opener.open(
        fileName: attachment.fileName,
        bytes: bytes,
        mimeType: attachment.mimeType,
      );
      _error = null;
    } catch (e) {
      _error = e;
      _notify();
    }
  }

  /// Скачивание байтов вложения (для вьюверов).
  Future<Uint8List> downloadAttachment(
    Attachment attachment, {
    ProgressCallback? onProgress,
  }) => _repository.downloadAttachment(attachment, onProgress: onProgress);

  /// Как [attachFile], но фото или видео выбираются в Галерее.
  Future<bool> attachMedia({
    String caption = '',
    AlbumPreviewCallback? onPreviewAlbum,
  }) => _attach(
    () => _media.pickMedia(maxSize: _repository.maxFileSize),
    caption: caption,
    onPreviewAlbum: onPreviewAlbum,
  );

  /// Открывает выбор дополнительных изображений для диалога предпросмотра.
  Future<List<PickedFile>> pickAdditionalImages() async {
    try {
      final picked = _media.isAvailable
          ? await _media.pickMedia(maxSize: _repository.maxFileSize)
          : await _files.pickFiles(maxSize: _repository.maxFileSize);
      return picked
          .where(
            (f) =>
                !f.isTooLarge &&
                f.size <= _repository.maxFileSize &&
                _isPickedImage(f),
          )
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<bool> _attach(
    Future<List<PickedFile>> Function() pick, {
    required String caption,
    AlbumPreviewCallback? onPreviewAlbum,
  }) async {
    if (_sending) return false;
    final List<PickedFile> picked;
    try {
      picked = await pick();
    } catch (e) {
      _error = e;
      _notify();
      return false;
    }
    if (picked.isEmpty) return false;
    return await _sendPickedFiles(
          picked,
          caption: caption,
          onPreviewAlbum: onPreviewAlbum,
        ) >
        0;
  }

  /// Отправляет файлы, перетащенные в окно, по очереди.
  /// Если перетащена папка, она отправляется как отдельный пост-папка.
  /// Все файлы сразу появляются на доске со статусом передачи.
  /// Возвращает, сколько файлов отправлено; ошибки попадают в [error].
  Future<int> sendDroppedFiles(
    List<XFile> files, {
    AlbumPreviewCallback? onPreviewAlbum,
  }) async {
    if (files.isEmpty) return 0;

    // Если перетащена ровно одна папка
    if (files.length == 1 && files.first.path.isNotEmpty) {
      final folder = await _files.readDirectory(
        files.first.path,
        maxSize: _repository.maxFileSize,
      );
      if (folder != null && folder.files.isNotEmpty) {
        final ok = await sendFolder(folder);
        return ok ? 1 : 0;
      }
    }

    // Если перетащено 2+ изображений подходящего размера — отправляем их
    // через _sendPickedFiles, чтобы они сгруппировались в альбомы по 10 шт.
    if (files.length >= 2) {
      final picked = <PickedFile>[];
      var imageCount = 0;
      for (final f in files) {
        final size = await f.length();
        final tooLarge = size > _repository.maxFileSize;
        final isImg = Attachment(
          id: '',
          fileName: f.name,
          size: size,
          mimeType: f.mimeType,
        ).isImage;
        if (!tooLarge && isImg) imageCount++;
        if (tooLarge) {
          picked.add(
            PickedFile.tooLarge(name: f.name, size: size, mimeType: f.mimeType),
          );
        } else if (isImg && size <= attachmentPreviewAutoLimit) {
          picked.add(
            PickedFile(
              name: f.name,
              bytes: await f.readAsBytes(),
              mimeType: f.mimeType,
            ),
          );
        } else {
          picked.add(
            PickedFile.fromStream(
              name: f.name,
              size: size,
              openRead: f.openRead,
              mimeType: f.mimeType,
            ),
          );
        }
      }
      if (imageCount >= 2) {
        return _sendPickedFiles(picked, onPreviewAlbum: onPreviewAlbum);
      }
    }

    final queue = <({XFile file, String tempId, int size, bool isImage})>[];
    final pendingPosts = <Post>[];
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final size = await file.length();
      final tempId =
          'pending_${_clock().millisecondsSinceEpoch}_${i}_${file.name}';
      final attachment = Attachment(
        id: tempId,
        fileName: file.name,
        size: size,
        mimeType: file.mimeType,
      );
      final post = Post(
        id: tempId,
        kind: PostKind.file,
        createdAt: _clock().add(Duration(milliseconds: i)),
        senderDevice: '',
        attachment: attachment,
      );
      queue.add((
        file: file,
        tempId: tempId,
        size: size,
        isImage: attachment.isImage,
      ));
      pendingPosts.add(post);
      _transfers[tempId] = TransferProgress(
        transferred: 0,
        total: size,
        bytesPerSecond: 0,
      );
    }

    _posts = [..._posts, ...pendingPosts];
    _sending = true;
    _notify();

    var sent = 0;
    Object? lastError;
    for (final item in queue) {
      final tempId = item.tempId;
      if (isTransferCancelled(tempId)) {
        _cancelledTransfers.remove(tempId);
        _transfers.remove(tempId);
        _posts = _posts.where((p) => p.id != tempId).toList();
        _notify();
        continue;
      }
      try {
        if (item.size > _repository.maxFileSize) {
          throw FileTooLargeException(item.size, _repository.maxFileSize);
        }
        final picked = await _files.readFile(
          item.file,
          maxSize: _repository.maxFileSize,
        );
        if (isTransferCancelled(tempId)) {
          _cancelledTransfers.remove(tempId);
          _transfers.remove(tempId);
          _posts = _posts.where((p) => p.id != tempId).toList();
          _notify();
          continue;
        }
        if (item.isImage &&
            picked.hasBytesInMemory &&
            picked.bytes.length <= attachmentPreviewAutoLimit) {
          previews.remember(tempId, picked.bytes);
        }
        final tracker = TransferTracker(clock: _clock);
        _transfers[tempId] = tracker.update(0, picked.size);
        _notify();

        final realPost = picked.hasBytesInMemory
            ? await _repository.sendFile(
                fileName: picked.name,
                bytes: picked.bytes,
                mimeType: picked.mimeType,
                onProgress: (count, total) {
                  if (isTransferCancelled(tempId)) {
                    throw const TransferCancelledException();
                  }
                  _transfers[tempId] = tracker.update(count, total);
                  _notify();
                },
              )
            : await _repository.sendFileStream(
                fileName: picked.name,
                stream: picked.openRead(),
                size: picked.size,
                mimeType: picked.mimeType,
                onProgress: (count, total) {
                  if (isTransferCancelled(tempId)) {
                    throw const TransferCancelledException();
                  }
                  _transfers[tempId] = tracker.update(count, total);
                  _notify();
                },
              );
        if (realPost.attachment case final realAttachment?
            when realAttachment.isImage &&
                picked.hasBytesInMemory &&
                picked.bytes.length <= attachmentPreviewAutoLimit) {
          previews.remember(realAttachment.id, picked.bytes);
        }
        final hasPending = _posts.any((p) => p.id == tempId);
      if (hasPending) {
        _posts = [for (final p in _posts) p.id == tempId ? realPost : p];
      } else {
        _posts = [..._posts.where((p) => p.id != realPost.id), realPost];
      }
        _transfers.remove(tempId);
        _cancelledTransfers.remove(tempId);
        _notify();
        sent++;
      } catch (e) {
        _posts = _posts.where((p) => p.id != tempId).toList();
        _transfers.remove(tempId);
        if (e is! TransferCancelledException && !isTransferCancelled(tempId)) {
          lastError = e is FileError ? e : FileError(item.file.name, e);
        }
        _cancelledTransfers.remove(tempId);
        _notify();
      }
    }

    _sending = false;
    _error = lastError;
    _notify();
    return sent;
  }

  static bool _isPickedImage(PickedFile file) => Attachment(
    id: '',
    fileName: file.name,
    size: file.size,
    mimeType: file.mimeType,
  ).isImage;

  Future<int> _sendPickedFiles(
    List<PickedFile> picked, {
    String caption = '',
    AlbumPreviewCallback? onPreviewAlbum,
  }) async {
    var trimmedCaption = caption.trim();
    var captionAssigned = false;

    // Если выбрано 2 и более изображений подходящего размера — показываем
    // предпросмотр (если передан onPreviewAlbum) и группируем их в альбомы
    // по Post.maxAlbumSize (10) как в Telegram.
    var validImages = <PickedFile>[];
    final others = <PickedFile>[];
    for (final file in picked) {
      if (!file.isTooLarge &&
          file.size <= _repository.maxFileSize &&
          _isPickedImage(file)) {
        validImages.add(file);
      } else {
        others.add(file);
      }
    }

    var sent = 0;
    if (validImages.length >= 2) {
      if (onPreviewAlbum != null) {
        final preview = await onPreviewAlbum(validImages, trimmedCaption);
        if (preview == null || preview.files.isEmpty) {
          if (others.isEmpty) return 0;
          validImages = const [];
        } else {
          validImages = preview.files;
          trimmedCaption = preview.caption.trim();
        }
      }

      if (validImages.length >= 2) {
        for (var i = 0; i < validImages.length; i += Post.maxAlbumSize) {
          final end = (i + Post.maxAlbumSize < validImages.length)
              ? i + Post.maxAlbumSize
              : validImages.length;
          final chunk = validImages.sublist(i, end);
          if (chunk.length >= 2) {
            final albumCaption = !captionAssigned ? trimmedCaption : '';
            captionAssigned = true;
            final ok = await sendAlbum(chunk, caption: albumCaption);
            if (ok) sent += chunk.length;
          } else {
            others.insertAll(0, chunk);
          }
        }
      } else if (validImages.length == 1) {
        others.insert(0, validImages.first);
      }
      if (others.isEmpty) return sent;
      picked = others;
    }

    final queue = <({PickedFile file, String tempId, String caption})>[];
    final pendingPosts = <Post>[];
    for (var i = 0; i < picked.length; i++) {
      final file = picked[i];
      final itemCaption = (!captionAssigned && !file.isTooLarge)
          ? trimmedCaption
          : '';
      if (!file.isTooLarge) captionAssigned = true;
      final tempId =
          'pending_${_clock().millisecondsSinceEpoch}_${i}_${file.name}';
      final attachment = Attachment(
        id: tempId,
        fileName: file.name,
        size: file.size,
        mimeType: file.mimeType,
      );
      if (!file.isTooLarge &&
          file.hasBytesInMemory &&
          file.bytes.length <= attachmentPreviewAutoLimit &&
          attachment.isImage) {
        previews.remember(tempId, file.bytes);
      }
      final post = Post(
        id: tempId,
        kind: PostKind.file,
        createdAt: _clock().add(Duration(milliseconds: i)),
        senderDevice: '',
        text: itemCaption,
        attachment: attachment,
      );
      queue.add((file: file, tempId: tempId, caption: itemCaption));
      pendingPosts.add(post);
      _transfers[tempId] = TransferProgress(
        transferred: 0,
        total: file.size,
        bytesPerSecond: 0,
      );
    }

    _posts = [..._posts, ...pendingPosts];
    _sending = true;
    _notify();

    Object? lastError;
    for (final item in queue) {
      final tempId = item.tempId;
      final file = item.file;
      if (isTransferCancelled(tempId)) {
        _cancelledTransfers.remove(tempId);
        _transfers.remove(tempId);
        _posts = _posts.where((p) => p.id != tempId).toList();
        _notify();
        continue;
      }
      try {
        if (file.isTooLarge || file.size > _repository.maxFileSize) {
          throw FileTooLargeException(file.size, _repository.maxFileSize);
        }
        final tracker = TransferTracker(clock: _clock);
        _transfers[tempId] = tracker.update(0, file.size);
        _notify();

        final realPost = file.hasBytesInMemory
            ? await _repository.sendFile(
                fileName: file.name,
                bytes: file.bytes,
                mimeType: file.mimeType,
                caption: item.caption,
                onProgress: (count, total) {
                  if (isTransferCancelled(tempId)) {
                    throw const TransferCancelledException();
                  }
                  _transfers[tempId] = tracker.update(count, total);
                  _notify();
                },
              )
            : await _repository.sendFileStream(
                fileName: file.name,
                stream: file.openRead(),
                size: file.size,
                mimeType: file.mimeType,
                caption: item.caption,
                onProgress: (count, total) {
                  if (isTransferCancelled(tempId)) {
                    throw const TransferCancelledException();
                  }
                  _transfers[tempId] = tracker.update(count, total);
                  _notify();
                },
              );
        if (realPost.attachment case final realAttachment?
            when realAttachment.isImage &&
                file.hasBytesInMemory &&
                file.bytes.length <= attachmentPreviewAutoLimit) {
          previews.remember(realAttachment.id, file.bytes);
        }
        final hasPending = _posts.any((p) => p.id == tempId);
      if (hasPending) {
        _posts = [for (final p in _posts) p.id == tempId ? realPost : p];
      } else {
        _posts = [..._posts.where((p) => p.id != realPost.id), realPost];
      }
        _transfers.remove(tempId);
        _cancelledTransfers.remove(tempId);
        _notify();
        sent++;
      } catch (e) {
        _posts = _posts.where((p) => p.id != tempId).toList();
        _transfers.remove(tempId);
        if (e is! TransferCancelledException && !isTransferCancelled(tempId)) {
          lastError = (picked.length > 1 && e is! FileError)
              ? FileError(file.name, e)
              : e;
        }
        _cancelledTransfers.remove(tempId);
        _notify();
      }
    }

    _sending = _transfers.isNotEmpty;
    _error = lastError;
    _notify();
    return sent;
  }

  /// Удаляет все посты базы на всех устройствах. Возвращает число удалённых.
  Future<int> clearAll() async {
    var deleted = 0;
    _error = null;
    _selected.clear();
    for (final post in List.of(_posts)) {
      try {
        await _repository.deletePost(post);
        _posts = _posts.where((p) => p.id != post.id).toList();
        deleted++;
      } catch (e) {
        _error = e;
      }
      _notify();
    }
    return deleted;
  }

  /// Скачивает и расшифровывает файл поста, затем предлагает его сохранить.
  /// Возвращает `true`, если файл сохранён.
  Future<bool> saveAttachment(Post post) async {
    final attachment = post.attachment;
    if (attachment == null || _saving.contains(post.id)) return false;
    _saving.add(post.id);
    _notify();
    try {
      final cached = previews.peek(attachment);
      final Uint8List bytes;
      if (cached != null) {
        bytes = cached;
      } else {
        final tracker = TransferTracker(clock: _clock);
        _transfers[post.id] = tracker.update(0, attachment.size);
        _notify();
        bytes = await _repository.downloadAttachment(
          attachment,
          onProgress: (count, total) {
            _transfers[post.id] = tracker.update(count, total);
            _notify();
          },
        );
      }
      final saved = await _files.saveFile(
        fileName: attachment.fileName,
        bytes: bytes,
        mimeType: attachment.mimeType,
      );
      _error = null;
      return saved;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _saving.remove(post.id);
      _transfers.remove(post.id);
      _notify();
    }
  }

  /// Скачивает и расшифровывает все файлы папки, сохраняя структуру каталогов на диск
  /// (или единым zip-архивом в вебе).
  Future<bool> saveFolder(
    Post post, {
    FileConflictResolver? onConflict,
  }) async {
    final folder = post.folder;
    if (folder == null || _saving.contains(post.id)) return false;
    _saving.add(post.id);
    _notify();
    try {
      final tracker = TransferTracker(clock: _clock);
      _transfers[post.id] = tracker.update(0, folder.totalSize);
      _notify();

      final progressByEntry = <String, int>{};
      void updateFolderProgress() {
        var sum = 0;
        for (final v in progressByEntry.values) {
          sum += v;
        }
        _transfers[post.id] = tracker.update(sum, folder.totalSize);
        _notify();
      }

      final saved = await _files.saveFolder(
        folderName: folder.name,
        entries: folder.files,
        onConflict: onConflict,
        getFileBytes: (entryAttachment) async {
          final bytes = await _repository.downloadAttachment(
            entryAttachment,
            onProgress: (count, total) {
              progressByEntry[entryAttachment.id] =
                  total > 0
                      ? (count / total * entryAttachment.size).toInt()
                      : count;
              updateFolderProgress();
            },
          );
          progressByEntry[entryAttachment.id] = entryAttachment.size;
          updateFolderProgress();
          return bytes;
        },
      );
      _error = null;
      return saved;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _saving.remove(post.id);
      _transfers.remove(post.id);
      _notify();
    }
  }

  /// Возвращает актуальную версию поста по [id], если он есть в ленте.
  Post? postById(String id) {
    for (final p in _posts) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Сохраняет конкретное вложение (например, одно фото из альбома).
  Future<bool> saveSingleAttachment(Attachment attachment) async {
    try {
      final cached = previews.peek(attachment);
      final bytes = cached ?? await _repository.downloadAttachment(attachment);
      final saved = await _files.saveFile(
        fileName: attachment.fileName,
        bytes: bytes,
        mimeType: attachment.mimeType,
      );
      _error = null;
      return saved;
    } catch (e) {
      _error = e;
      _notify();
      return false;
    }
  }

  /// Сохраняет все фото альбома в выбранную папку (или zip в вебе).
  Future<bool> saveAllAlbumPhotos(
    Post post, {
    required String folderName,
    FileConflictResolver? onConflict,
  }) async {
    final list = post.allAttachments;
    if (list.isEmpty) return false;
    final used = <String>{};
    final entries = <FolderEntry>[];
    for (var i = 0; i < list.length; i++) {
      final a = list[i];
      var name = a.fileName.isEmpty ? 'photo_${i + 1}.jpg' : a.fileName;
      if (!used.add(name.toLowerCase())) {
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var n = 2;
        while (!used.add('${stem}_$n$ext'.toLowerCase())) {
          n++;
        }
        name = '${stem}_$n$ext';
      }
      entries.add(
        FolderEntry(
          id: a.id,
          relativePath: name,
          size: a.size,
          mimeType: a.mimeType,
        ),
      );
    }
    final virtualPost = post.withFolder(
      FolderAttachment(name: folderName, files: entries),
    );
    return saveFolder(virtualPost, onConflict: onConflict);
  }

  /// Поворачивает или отражает фото [attachment] в посте [post] (одиночном или альбоме).
  /// Возвращает обновлённый пост или `null` при ошибке.
  Future<Post?> transformPhoto(
    Post post,
    Attachment attachment,
    ImageTransformKind kind,
  ) async {
    if (isReadOnly) return null;
    try {
      final cached = previews.peek(attachment);
      final rawBytes =
          cached ?? await _repository.downloadAttachment(attachment);
      final transformed = await compute(
        transformImageBytes,
        ImageTransformRequest(
          bytes: rawBytes,
          fileName: attachment.fileName,
          kind: kind,
        ),
      );
      if (transformed == null) {
        return null;
      }
      final file = PickedFile(
        name: attachment.fileName,
        bytes: transformed,
        mimeType: attachment.mimeType,
      );
      final updated = await _repository.replaceAlbumPhoto(
        post: post,
        attachmentId: attachment.id,
        file: file,
      );
      final index = post.allAttachments.indexWhere(
        (a) => a.id == attachment.id,
      );
      if (index >= 0 && index < updated.allAttachments.length) {
        previews.remember(updated.allAttachments[index].id, transformed);
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Открывает выбор нового фото и заменяет им [attachment] в посте [post].
  Future<Post?> pickAndReplacePhoto(Post post, Attachment attachment) async {
    if (isReadOnly) return null;
    try {
      final picked = _media.isAvailable
          ? await _media.pickMedia(maxSize: _repository.maxFileSize)
          : await _files.pickFiles(maxSize: _repository.maxFileSize);
      final candidate = picked.where(_isPickedImage).firstOrNull;
      if (candidate == null) return null;
      if (candidate.isTooLarge || candidate.size > _repository.maxFileSize) {
        throw FileTooLargeException(candidate.size, _repository.maxFileSize);
      }
      final updated = await _repository.replaceAlbumPhoto(
        post: post,
        attachmentId: attachment.id,
        file: candidate,
      );
      final index = post.allAttachments.indexWhere(
        (a) => a.id == attachment.id,
      );
      if (index >= 0 &&
          index < updated.allAttachments.length &&
          candidate.hasBytesInMemory &&
          candidate.bytes.length <= attachmentPreviewAutoLimit) {
        previews.remember(updated.allAttachments[index].id, candidate.bytes);
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Открывает выбор фото и добавляет их в пост [post] (до [Post.maxAlbumSize]).
  Future<Post?> pickAndAddAlbumPhotos(Post post) async {
    if (isReadOnly) return null;
    final remaining = Post.maxAlbumSize - post.allAttachments.length;
    if (remaining <= 0) return post;
    try {
      final picked = _media.isAvailable
          ? await _media.pickMedia(maxSize: _repository.maxFileSize)
          : await _files.pickFiles(maxSize: _repository.maxFileSize);
      final images = picked
          .where(
            (f) =>
                !f.isTooLarge &&
                f.size <= _repository.maxFileSize &&
                _isPickedImage(f),
          )
          .take(remaining)
          .toList();
      if (images.isEmpty) return null;
      final oldCount = post.allAttachments.length;
      final updated = await _repository.addAlbumPhotos(
        post: post,
        files: images,
      );
      for (var i = 0; i < images.length; i++) {
        final f = images[i];
        final idx = oldCount + i;
        if (idx < updated.allAttachments.length &&
            f.hasBytesInMemory &&
            f.bytes.length <= attachmentPreviewAutoLimit) {
          previews.remember(updated.allAttachments[idx].id, f.bytes);
        }
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Удаляет конкретное фото [attachment] из альбома (или весь пост, если оно одно).
  /// Возвращает обновлённый пост или `null`, если пост был удалён.
  Future<Post?> removePhoto(Post post, Attachment attachment) async {
    if (isReadOnly) return null;
    try {
      if (!post.isAlbum) {
        await delete(post);
        return null;
      }
      final updated = await _repository.removeAlbumPhoto(
        post: post,
        attachmentId: attachment.id,
      );
      if (updated == null) {
        _posts = _posts.where((p) => p.id != post.id).toList();
      } else {
        _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      }
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Обновляет порядок фото и/или подпись альбома (или одиночного фото).
  Future<Post?> updateAlbum(
    Post post, {
    List<Attachment>? attachments,
    String? text,
  }) async {
    if (isReadOnly) return null;
    try {
      final updated = await _repository.updateAlbum(
        post: post,
        attachments: attachments,
        text: text,
      );
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Сохраняет отдельный файл из папки.
  Future<bool> saveFolderEntry(FolderEntry entry) async {
    try {
      final bytes = await _repository.downloadAttachment(entry.toAttachment());
      return await _files.saveFile(
        fileName: entry.fileName,
        bytes: bytes,
        mimeType: entry.mimeType,
      );
    } catch (e) {
      _error = e;
      _notify();
      return false;
    }
  }

  /// Список закреплённых постов доски (от новых к старым).
  List<Post> get pinnedPosts =>
      _posts.where((p) => p.isPinned).toList().reversed.toList();

  /// Закрепляет или открепляет пост.
  Future<bool> togglePin(Post post) async {
    try {
      final updated = await _repository.setPinned(post, !post.isPinned);
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      return true;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _notify();
    }
  }

  /// Задаёт комментарий к посту; пустой текст удаляет его.
  /// Возвращает `true`, если изменение сохранено в облаке.
  Future<bool> setNote(Post post, String text) async {
    try {
      final updated = await _repository.setNote(post, text);
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      return true;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _notify();
    }
  }

  /// Задаёт явные теги записи.
  /// Возвращает `true`, если изменение сохранено в облаке.
  Future<bool> setPostTags(Post post, List<String> tags) async {
    try {
      final updated = await _repository.updatePostTags(post, tags);
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      return true;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _notify();
    }
  }

  /// Удаляет тег из явных тегов постов, а также тегов файлов и папок в текущей ленте.
  Future<void> deleteTagGlobally(String tag) async {
    final norm = VaultKey.normalizeTag(tag);
    if (norm == null) return;
    final lower = norm.toLowerCase();

    for (final post in [..._posts]) {
      var postModified = false;
      var currentPost = post;

      if (currentPost.explicitTags.any((t) => t.toLowerCase() == lower)) {
        final nextExplicit = currentPost.explicitTags
            .where((t) => t.toLowerCase() != lower)
            .toList();
        try {
          final updated = await _repository.updatePostTags(currentPost, nextExplicit);
          currentPost = updated;
          postModified = true;
        } catch (e) {
          debugPrint('Failed to update explicit tags on post ${post.id}: $e');
        }
      }

      if (currentPost.folder != null) {
        final folder = currentPost.folder!;
        var folderModified = false;

        final nextDirs = <String, List<String>>{};
        for (final entry in folder.dirTags.entries) {
          final filtered = entry.value
              .where((t) => t.toLowerCase() != lower)
              .toList();
          if (filtered.isNotEmpty) {
            nextDirs[entry.key] = filtered;
          }
          if (filtered.length != entry.value.length) {
            folderModified = true;
          }
        }

        final nextFiles = folder.files.map((f) {
          if (f.tags.any((t) => t.toLowerCase() == lower)) {
            folderModified = true;
            return f.withTags(
              f.tags.where((t) => t.toLowerCase() != lower).toList(),
            );
          }
          return f;
        }).toList();

        if (folderModified) {
          final updatedFolder = folder.copyWith(
            files: nextFiles,
            dirTags: nextDirs,
          );
          try {
            final updatedPost = await _repository.updateFolderStructure(
              post: currentPost,
              updatedFolder: updatedFolder,
            );
            if (updatedPost != null) {
              currentPost = updatedPost;
              postModified = true;
            }
          } catch (e) {
            debugPrint('Failed to update folder structure on post ${post.id}: $e');
          }
        }
      }

      if (postModified) {
        _posts = [for (final p in _posts) p.id == currentPost.id ? currentPost : p];
      }
    }

    _notify();
  }

  /// Переименовывает тег во всех явных тегах постов, а также в тегах файлов
  /// и папок внутри постов-папок в текущей ленте.
  Future<void> renameTagGlobally(String oldTag, String newTag) async {
    final oldNorm = VaultKey.normalizeTag(oldTag);
    final newNorm = VaultKey.normalizeTag(newTag);
    if (oldNorm == null || newNorm == null || oldNorm == newNorm) return;

    final oldLower = oldNorm.toLowerCase();
    final newLower = newNorm.toLowerCase();

    List<String> replaceIn(List<String> tags) {
      final result = <String>[];
      var inserted = false;
      for (final t in tags) {
        final lower = t.toLowerCase();
        if (lower == oldLower || lower == newLower) {
          if (!inserted) {
            result.add(newNorm);
            inserted = true;
          }
        } else {
          result.add(t);
        }
      }
      return result;
    }

    for (final post in [..._posts]) {
      var postModified = false;
      var currentPost = post;

      if (currentPost.explicitTags.any((t) => t.toLowerCase() == oldLower)) {
        final nextExplicit = replaceIn(currentPost.explicitTags);
        try {
          final updated = await _repository.updatePostTags(
            currentPost,
            nextExplicit,
          );
          currentPost = updated;
          postModified = true;
        } catch (e) {
          debugPrint('Failed to rename explicit tags on post ${post.id}: $e');
        }
      }

      if (currentPost.folder != null) {
        final folder = currentPost.folder!;
        var folderModified = false;

        final nextDirs = <String, List<String>>{};
        for (final entry in folder.dirTags.entries) {
          if (entry.value.any((t) => t.toLowerCase() == oldLower)) {
            nextDirs[entry.key] = replaceIn(entry.value);
            folderModified = true;
          } else {
            nextDirs[entry.key] = entry.value;
          }
        }

        final nextFiles = folder.files.map((f) {
          if (f.tags.any((t) => t.toLowerCase() == oldLower)) {
            folderModified = true;
            return f.withTags(replaceIn(f.tags));
          }
          return f;
        }).toList();

        if (folderModified) {
          final updatedFolder = folder.copyWith(
            files: nextFiles,
            dirTags: nextDirs,
          );
          try {
            final updatedPost = await _repository.updateFolderStructure(
              post: currentPost,
              updatedFolder: updatedFolder,
            );
            if (updatedPost != null) {
              currentPost = updatedPost;
              postModified = true;
            }
          } catch (e) {
            debugPrint(
              'Failed to rename folder tags on post ${post.id}: $e',
            );
          }
        }
      }

      if (postModified) {
        _posts = [
          for (final p in _posts) p.id == currentPost.id ? currentPost : p,
        ];
      }
    }

    _notify();
  }

  /// Обновляет содержимое файла поста (например, после редактирования текста
  /// прямо в приложении) и синхронизирует кеш превью.
  Future<Post?> updateFileContent(
    Post post,
    Uint8List bytes, {
    String? fileName,
    String? mimeType,
  }) async {
    try {
      final updated = await _repository.updateFileContent(
        post: post,
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
      );
      if (updated.attachment case final newAtt?) {
        previews.remember(newAtt.id, bytes);
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Обновляет структуру папки поста (переименование, перемещение или удаление
  /// файлов и подпапок). Возвращает обновлённый пост или `null`, если папка
  /// стала пустой и пост был удалён (или произошла ошибка).
  Future<Post?> updateFolderStructure(
    Post post,
    FolderAttachment updatedFolder, {
    List<String> removedEntryIds = const [],
  }) async {
    try {
      final updated = await _repository.updateFolderStructure(
        post: post,
        updatedFolder: updatedFolder,
        removedEntryIds: removedEntryIds,
      );
      if (updated == null) {
        _posts = _posts.where((p) => p.id != post.id).toList();
        _selected.remove(post.id);
      } else {
        _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      }
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return post;
    }
  }

  /// Заменяет один файл [entryId] внутри папки поста новыми байтами [bytes]
  /// (например, после редактирования текстового файла или выбора замены с диска).
  Future<Post?> replaceFolderEntry(
    Post post,
    String entryId,
    Uint8List bytes, {
    String? newRelativePath,
    String? mimeType,
  }) async {
    try {
      final updated = await _repository.replaceFolderEntry(
        post: post,
        entryId: entryId,
        bytes: bytes,
        newRelativePath: newRelativePath,
        mimeType: mimeType,
      );
      final newEntry = updated.folder?.files.firstWhere(
        (e) =>
            e.relativePath ==
            (newRelativePath ??
                post.folder?.files
                    .firstWhere((old) => old.id == entryId)
                    .relativePath),
        orElse: () => updated.folder!.files.first,
      );
      if (newEntry != null) {
        previews.remember(newEntry.id, bytes);
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Предлагает выбрать один файл на устройстве и заменяет им элемент
  /// [entry] внутри папки поста [post].
  Future<Post?> pickAndReplaceFolderEntry(Post post, FolderEntry entry) async {
    final List<PickedFile> picked;
    try {
      picked = await _files.pickFiles(maxSize: _repository.maxFileSize);
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
    if (picked.isEmpty) return null;
    final file = picked.first;
    if (file.isTooLarge || file.size > _repository.maxFileSize) {
      _error = FileTooLargeException(file.size, _repository.maxFileSize);
      _notify();
      return null;
    }
    final Uint8List bytes;
    if (file.hasBytesInMemory) {
      bytes = file.bytes;
    } else {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        builder.add(chunk);
      }
      bytes = builder.takeBytes();
    }
    final slash = entry.relativePath.lastIndexOf('/');
    final dirPrefix = slash < 0 ? '' : entry.relativePath.substring(0, slash + 1);
    final newPath = '$dirPrefix${file.name}';
    return replaceFolderEntry(
      post,
      entry.id,
      bytes,
      newRelativePath: newPath,
      mimeType: file.mimeType,
    );
  }

  /// Предлагает выбрать один или несколько файлов на устройстве и добавляет их
  /// в подкаталог [targetSubdir] папки поста [post].
  Future<Post?> pickAndAddFilesToFolder(
    Post post, {
    String targetSubdir = '',
  }) async {
    final List<PickedFile> picked;
    try {
      picked = await _files.pickFiles(maxSize: _repository.maxFileSize);
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
    if (picked.isEmpty) return null;
    try {
      final updated = await _repository.addFilesToFolder(
        post: post,
        files: picked,
        targetSubdir: targetSubdir,
      );
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Заменяет файл в посте [post] новым файлом [file] с отслеживанием прогресса.
  Future<Post?> replaceFile(Post post, PickedFile file) async {
    final tracker = TransferTracker(clock: _clock);
    _transfers[post.id] = tracker.update(0, file.size);
    _sending = true;
    _notify();

    try {
      final updated = await _repository.replaceFile(
        post: post,
        file: file,
        onProgress: (count, total) {
          if (isTransferCancelled(post.id)) {
            throw const TransferCancelledException();
          }
          _transfers[post.id] = tracker.update(count, total);
          _notify();
        },
      );
      if (updated.attachment case final newAtt?) {
        if (file.hasBytesInMemory) {
          previews.remember(newAtt.id, file.bytes);
        } else {
          previews.evict(post.attachment?.id ?? '');
        }
      }
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      if (e is! TransferCancelledException && !isTransferCancelled(post.id)) {
        _error = e;
      }
      _notify();
      return null;
    } finally {
      _transfers.remove(post.id);
      _cancelledTransfers.remove(post.id);
      _sending = _transfers.isNotEmpty;
      _notify();
    }
  }

  /// Переименовывает прикреплённый файл отдельного поста [post] в [newName].
  Future<Post?> renameAttachment(Post post, String newName) async {
    try {
      final updated = await _repository.renameAttachment(
        post: post,
        newFileName: newName,
      );
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  /// Заменяет содержимое папки поста новой папкой [folderName] с файлами [files].
  Future<Post?> replaceFolder(
    Post post, {
    required String folderName,
    required List<PickedFile> files,
  }) async {
    final totalSize = files.fold(0, (sum, f) => sum + f.size);
    final tracker = TransferTracker(clock: _clock);
    _transfers[post.id] = tracker.update(0, totalSize);
    _sending = true;
    _notify();

    try {
      final updated = await _repository.replaceFolder(
        post: post,
        folderName: folderName,
        files: files,
        onProgress: (count, total) {
          if (isTransferCancelled(post.id)) {
            throw const TransferCancelledException();
          }
          _transfers[post.id] = tracker.update(count, total);
          _notify();
        },
        isCancelled: () => isTransferCancelled(post.id),
      );
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      if (e is! TransferCancelledException && !isTransferCancelled(post.id)) {
        _error = e;
      }
      _notify();
      return null;
    } finally {
      _transfers.remove(post.id);
      _cancelledTransfers.remove(post.id);
      _sending = _transfers.isNotEmpty;
      _notify();
    }
  }

  /// Переименовывает прикреплённую папку поста [post] в [newFolderName].
  Future<Post?> renameFolder(Post post, String newFolderName) async {
    try {
      final updated = await _repository.renameFolder(
        post: post,
        newFolderName: newFolderName,
      );
      _posts = [for (final p in _posts) p.id == post.id ? updated : p];
      _error = null;
      _notify();
      return updated;
    } catch (e) {
      _error = e;
      _notify();
      return null;
    }
  }

  Future<void> delete(Post post) async {
    try {
      await _repository.deletePost(post);
      _posts = _posts.where((p) => p.id != post.id).toList();
      _selected.remove(post.id);
      _error = null;
    } catch (e) {
      _error = e;
    }
    _notify();
  }

  Future<bool> _runSend(Future<Post> Function() send) async {
    if (_sending) return false;
    _sending = true;
    _notify();
    try {
      final post = await send();
      _posts = [..._posts.where((p) => p.id != post.id), post];
      _error = null;
      return true;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _sending = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
