import 'package:flutter/foundation.dart';

enum PostKind { text, link, file, folder }

/// Описание прикреплённого файла. Сами байты лежат в облаке отдельно.
@immutable
class Attachment {
  const Attachment({
    required this.id,
    required this.fileName,
    required this.size,
    this.mimeType,
  });

  factory Attachment.fromJson(Map<String, dynamic> json) => Attachment(
    id: json['id'] as String,
    fileName: json['name'] as String,
    size: (json['size'] as num).toInt(),
    mimeType: json['mime'] as String?,
  );

  final String id;
  final String fileName;
  final int size;
  final String? mimeType;

  static const _imageExtensions = {
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif', //
  };

  /// Фото, которое можно показать в ленте (по типу или расширению). Если
  /// формат не поддерживается на устройстве, запись показывается как файл.
  bool get isImage {
    final mime = mimeType;
    if (mime != null && mime.startsWith('image/')) return !mime.contains('svg');
    return _imageExtensions.contains(_extension);
  }

  static const _textExtensions = {
    'txt', 'text', 'md', 'markdown', 'csv', 'tsv', 'json', 'xml', 'log', //
    'ini', 'conf', 'cfg', 'yaml', 'yml', 'toml', 'srt', 'vtt', 'sub',
    'html', 'htm', 'css', 'js', 'ts', 'dart', 'py', 'java', 'kt', 'swift',
    'c', 'h', 'cpp', 'hpp', 'cs', 'go', 'rs', 'rb', 'php', 'sh', 'bat',
    'ps1', 'sql', 'svg',
  };

  /// Текстовый файл, который можно прочитать прямо в приложении.
  bool get isText {
    if (_textExtensions.contains(_extension)) return true;
    final mime = mimeType ?? '';
    return mime.startsWith('text/') ||
        mime == 'application/json' ||
        mime == 'application/xml';
  }

  /// Markdown — показывается с оформлением.
  bool get isMarkdown =>
      _extension == 'md' ||
      _extension == 'markdown' ||
      mimeType == 'text/markdown';

  /// Документ Word (.docx) — показывается его текст.
  bool get isDocx =>
      _extension == 'docx' ||
      mimeType ==
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

  static const _videoExtensions = {
    'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', '3gp', 'wmv', 'mpg', 'mpeg', //
  };
  static const _audioExtensions = {
    'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'flac', 'wav', 'wma', 'amr', //
  };

  /// Видео — играет встроенный плеер (или другое приложение).
  bool get isVideo =>
      _videoExtensions.contains(_extension) ||
      (mimeType?.startsWith('video/') ?? false);

  /// Музыка и голосовые — играет встроенный плеер (или другое приложение).
  bool get isAudio =>
      _audioExtensions.contains(_extension) ||
      (mimeType?.startsWith('audio/') ?? false);

  /// Можно прочитать прямо в приложении: текст, Markdown или .docx.
  bool get isReadable => isText || isDocx;

  /// Расширение имени файла в нижнем регистре (без точки).
  String get _extension {
    final dot = fileName.lastIndexOf('.');
    return dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': fileName,
    'size': size,
    if (mimeType != null) 'mime': mimeType,
  };
}

/// Один файл внутри прикреплённой папки.
@immutable
class FolderEntry {
  const FolderEntry({
    required this.id,
    required this.relativePath,
    required this.size,
    this.mimeType,
    this.tags = const [],
  });

  factory FolderEntry.fromJson(Map<String, dynamic> json) => FolderEntry(
    id: json['id'] as String,
    relativePath: json['path'] as String,
    size: (json['size'] as num).toInt(),
    mimeType: json['mime'] as String?,
    tags: (json['tags'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
  );

  final String id;

  /// Относительный путь файла внутри папки (например, `sub/file.txt`),
  /// разделитель всегда `/`.
  final String relativePath;
  final int size;
  final String? mimeType;

  /// Явные теги файла для поиска и группировки.
  final List<String> tags;

  /// Имя файла без пути.
  String get fileName => relativePath.split('/').last;

  /// Возвращает ту же запись файла с обновлёнными тегами.
  FolderEntry withTags(List<String> tags) => FolderEntry(
    id: id,
    relativePath: relativePath,
    size: size,
    mimeType: mimeType,
    tags: tags,
  );

  FolderEntry copyWith({
    String? id,
    String? relativePath,
    int? size,
    String? mimeType,
    List<String>? tags,
  }) => FolderEntry(
    id: id ?? this.id,
    relativePath: relativePath ?? this.relativePath,
    size: size ?? this.size,
    mimeType: mimeType ?? this.mimeType,
    tags: tags ?? this.tags,
  );

  /// Преобразует элемент папки во вложение [Attachment] для открытия
  /// во встроенных просмотрщиках или сохранения отдельного файла.
  Attachment toAttachment() => Attachment(
    id: id,
    fileName: fileName,
    size: size,
    mimeType: mimeType,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': relativePath,
    'size': size,
    if (mimeType != null) 'mime': mimeType,
    if (tags.isNotEmpty) 'tags': tags,
  };
}

/// Прикреплённая папка со структурой файлов и каталогов.
@immutable
class FolderAttachment {
  const FolderAttachment({
    required this.name,
    required this.files,
    this.dirTags = const {},
  });

  factory FolderAttachment.fromJson(Map<String, dynamic> json) =>
      FolderAttachment(
        name: json['name'] as String,
        files: [
          for (final item in (json['files'] as List))
            FolderEntry.fromJson(item as Map<String, dynamic>),
        ],
        dirTags: json['dirs'] is Map
            ? {
                for (final entry in (json['dirs'] as Map).entries)
                  if (entry.value is List)
                    entry.key.toString(): (entry.value as List)
                        .map((x) => x.toString())
                        .toList(),
              }
            : const {},
      );

  final String name;
  final List<FolderEntry> files;

  /// Явные теги подпапок: ключ — относительный путь подпапки без начального
  /// и конечного слэша (например, `photos` или `docs/work`), значение — список тегов.
  final Map<String, List<String>> dirTags;

  int get fileCount => files.length;
  int get totalSize => files.fold(0, (sum, f) => sum + f.size);

  /// Все уникальные теги внутри папки (файлов и подпапок).
  Set<String> get allTags {
    final result = <String>{};
    for (final f in files) {
      result.addAll(f.tags);
    }
    for (final tags in dirTags.values) {
      result.addAll(tags);
    }
    return result;
  }

  /// Возвращает ту же структуру папки с обновлёнными тегами файла [fileId].
  FolderAttachment withFileTags(String fileId, List<String> tags) =>
      FolderAttachment(
        name: name,
        files: [
          for (final f in files)
            if (f.id == fileId) f.withTags(tags) else f,
        ],
        dirTags: dirTags,
      );

  /// Возвращает ту же структуру папки с обновлёнными тегами подпапки [dirPath].
  FolderAttachment withDirTags(String dirPath, List<String> tags) {
    final nextDirs = Map<String, List<String>>.from(dirTags);
    if (tags.isEmpty) {
      nextDirs.remove(dirPath);
    } else {
      nextDirs[dirPath] = tags;
    }
    return FolderAttachment(
      name: name,
      files: files,
      dirTags: nextDirs,
    );
  }

  FolderAttachment copyWith({
    String? name,
    List<FolderEntry>? files,
    Map<String, List<String>>? dirTags,
  }) => FolderAttachment(
    name: name ?? this.name,
    files: files ?? this.files,
    dirTags: dirTags ?? this.dirTags,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'files': [for (final f in files) f.toJson()],
    if (dirTags.isNotEmpty) 'dirs': dirTags,
  };
}

/// Комментарий к записи: пояснение, которое можно добавить, изменить или
/// удалить с любого устройства базы. Хранится отдельно от записи.
@immutable
class PostNote {
  const PostNote({
    required this.postId,
    required this.text,
    required this.editedAt,
    required this.editorDevice,
  });

  factory PostNote.fromJson(Map<String, dynamic> json) => PostNote(
    postId: json['post'] as String,
    text: json['text'] as String,
    editedAt: DateTime.fromMillisecondsSinceEpoch(
      (json['ts'] as num).toInt(),
      isUtc: true,
    ),
    editorDevice: (json['from'] as String?) ?? '',
  );

  final String postId;
  final String text;
  final DateTime editedAt;

  /// Устройство, с которого комментарий изменили последним.
  final String editorDevice;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'post': postId,
    'text': text,
    'ts': editedAt.toUtc().millisecondsSinceEpoch,
    'from': editorDevice,
  };
}

/// Отметка о закреплении записи: хранится отдельно от записи,
/// как и комментарий.
@immutable
class PostPin {
  const PostPin({
    required this.postId,
    required this.isPinned,
    required this.pinnedAt,
  });

  factory PostPin.fromJson(Map<String, dynamic> json) => PostPin(
    postId: json['post'] as String,
    isPinned: (json['pinned'] as bool?) ?? true,
    pinnedAt: DateTime.fromMillisecondsSinceEpoch(
      (json['ts'] as num).toInt(),
      isUtc: true,
    ),
  );

  final String postId;
  final bool isPinned;
  final DateTime pinnedAt;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'post': postId,
    'pinned': isPinned,
    'ts': pinnedAt.toUtc().millisecondsSinceEpoch,
  };
}

/// Одна запись в базе: текст, ссылка, файл или папка.
@immutable
class Post {
  const Post({
    required this.id,
    required this.kind,
    required this.createdAt,
    required this.senderDevice,
    this.text = '',
    this.attachment,
    this.attachments = const [],
    this.folder,
    this.note,
    this.isPinned = false,
    this.explicitTags = const [],
  });

  /// Максимальное количество фотографий в одном посте-альбоме (как в Telegram).
  static const int maxAlbumSize = 10;

  factory Post.fromJson(Map<String, dynamic> json) {
    final parsedFiles = json['files'] is List
        ? [
            for (final item in (json['files'] as List))
              Attachment.fromJson(item as Map<String, dynamic>),
          ]
        : const <Attachment>[];
    final single = json['file'] == null
        ? (parsedFiles.isNotEmpty ? parsedFiles.first : null)
        : Attachment.fromJson(json['file'] as Map<String, dynamic>);
    return Post(
      id: json['id'] as String,
      kind: PostKind.values.asNameMap()[json['kind'] as String] ?? PostKind.file,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (json['ts'] as num).toInt(),
        isUtc: true,
      ),
      senderDevice: (json['from'] as String?) ?? '',
      text: (json['text'] as String?) ?? '',
      attachment: single,
      attachments: parsedFiles.length > 1 ? parsedFiles : const [],
      folder: json['folder'] == null
          ? null
          : FolderAttachment.fromJson(json['folder'] as Map<String, dynamic>),
      isPinned: (json['pinned'] as bool?) ?? false,
      explicitTags:
          (json['tags'] as List?)?.map((e) => e.toString()).toList() ??
          const [],
    );
  }

  final String id;
  final PostKind kind;
  final DateTime createdAt;
  final String senderDevice;

  /// Текст сообщения, адрес ссылки или подпись к файлу/папке/альбому.
  final String text;
  final Attachment? attachment;

  /// Список вложений для поста-альбома (от 2 до [maxAlbumSize] фото).
  /// Для одиночного файла пуст; при этом `file` в JSON всегда указывает на
  /// первое фото ради обратной совместимости со старыми версиями.
  final List<Attachment> attachments;
  final FolderAttachment? folder;

  /// Является ли запись альбомом (несколько фото в одном посте).
  bool get isAlbum => attachments.length > 1;

  /// Все вложения записи (весь альбом, либо одиночное вложение, либо пусто).
  List<Attachment> get allAttachments {
    if (attachments.isNotEmpty) return attachments;
    final single = attachment;
    return single != null ? [single] : const [];
  }

  /// Комментарий к записи. В JSON записи не входит: хранится отдельно.
  final PostNote? note;

  /// Закреплена ли запись наверху доски.
  final bool isPinned;

  /// Явные теги записи, назначенные пользователем через диалог управления тегами.
  final List<String> explicitTags;

  static final RegExp _tagRegex = RegExp(
    r'(?:^|\s)#([\p{L}\p{N}_-]+)',
    unicode: true,
  );

  /// Все уникальные теги, найденные в тексте записи, комментарии,
  /// явных тегах записи, а также тегах содержимого папки (если это папка).
  List<String> get tags {
    final result = <String>{};
    final combined = note != null ? '$text ${note!.text}' : text;
    for (final match in _tagRegex.allMatches(combined)) {
      final tag = match.group(1);
      if (tag != null && tag.isNotEmpty) {
        result.add(tag);
      }
    }
    result.addAll(explicitTags);
    if (folder != null) {
      result.addAll(folder!.allTags);
    }
    return List.unmodifiable(result.toList());
  }

  /// Та же запись с другим комментарием (`null` — без комментария).
  Post withNote(PostNote? note) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с изменённым статусом закрепления.
  Post withPinned(bool pinned) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: pinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с обновлённым прикреплённым файлом.
  Post withAttachment(Attachment attachment) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с обновлённым списком вложений альбома.
  /// Если в [items] один элемент, пост становится обычным одиночным фото.
  Post withAttachments(List<Attachment> items) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: items.isNotEmpty ? items.first : null,
    attachments: items.length > 1 ? List.unmodifiable(items) : const [],
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с обновлённым текстом (подписью).
  Post withText(String text) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с обновлённой прикреплённой папкой.
  Post withFolder(FolderAttachment folder) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: explicitTags,
  );

  /// Та же запись с обновлёнными явными тегами.
  Post withExplicitTags(List<String> tags) => Post(
    id: id,
    kind: kind,
    createdAt: createdAt,
    senderDevice: senderDevice,
    text: text,
    attachment: attachment,
    attachments: attachments,
    folder: folder,
    note: note,
    isPinned: isPinned,
    explicitTags: tags,
  );

  Map<String, dynamic> toJson() {
    final primary = attachments.isNotEmpty ? attachments.first : attachment;
    return {
      'v': 1,
      'id': id,
      'kind': kind.name,
      'ts': createdAt.toUtc().millisecondsSinceEpoch,
      'from': senderDevice,
      'text': text,
      if (primary != null) 'file': primary.toJson(),
      if (attachments.length > 1)
        'files': [for (final a in attachments) a.toJson()],
      if (folder != null) 'folder': folder!.toJson(),
      if (isPinned) 'pinned': true,
      if (explicitTags.isNotEmpty) 'tags': explicitTags,
    };
  }
}
