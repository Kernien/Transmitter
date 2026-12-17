import 'dart:io';
import 'dart:typed_data';

import 'package:mime/mime.dart';

import '../../../domain/post.dart';
import '../file_transfer_service.dart';

bool get isDirectorySupported => true;

Future<PickedFolder?> readDirectoryFromPath(
  String path, {
  required int maxSize,
  required int inMemoryThreshold,
}) async {
  final dir = Directory(path);
  if (!await dir.exists()) return null;

  final normPath = path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final parts = normPath.split('/').where((s) => s.isNotEmpty).toList();
  final folderName = parts.isEmpty ? 'folder' : parts.last;

  final files = <PickedFile>[];
  final entities = dir.listSync(recursive: true, followLinks: false);

  for (final entity in entities) {
    if (entity is! File) continue;
    final entityNorm = entity.path.replaceAll('\\', '/');
    var rel = entityNorm.substring(normPath.length);
    if (rel.startsWith('/')) rel = rel.substring(1);

    final fileName = entity.uri.pathSegments.last;
    final mimeType = lookupMimeType(fileName);
    int size;
    try {
      size = entity.lengthSync();
    } on FileSystemException {
      // Пропускаем недоступные или удалённые временные файлы (например, блокировка ОС).
      continue;
    }

    if (size > maxSize) {
      files.add(
        PickedFile.tooLarge(
          name: fileName,
          size: size,
          mimeType: mimeType,
          relativePath: rel,
        ),
      );
      continue;
    }

    // Потоковое чтение по требованию: не читаем все файлы сразу в память
    // при сканировании каталога, благодаря чему папка появляется на доске мгновенно.
    files.add(
      PickedFile.fromStream(
        name: fileName,
        size: size,
        openRead: entity.openRead,
        mimeType: mimeType,
        relativePath: rel,
      ),
    );
  }

  return PickedFolder(name: folderName, files: files);
}

Future<bool> saveFolderToDirectory({
  required String targetPath,
  required String folderName,
  required List<FolderEntry> entries,
  required Future<Uint8List> Function(Attachment) getFileBytes,
  FileConflictResolver? onConflict,
}) async {
  final baseDir = Directory(
    '$targetPath/$folderName'.replaceAll('/', Platform.pathSeparator),
  );

  // Сначала определяем, какие файлы уже существуют на диске, чтобы
  // запросить разрешение конфликтов последовательно до начала скачивания.
  final entryPaths = <String>[
    for (final entry in entries)
      '${baseDir.path}/${entry.relativePath}'
          .replaceAll('/', Platform.pathSeparator),
  ];

  final conflictIndices = <int>[];
  if (await baseDir.exists()) {
    for (var i = 0; i < entryPaths.length; i++) {
      if (await File(entryPaths[i]).exists()) {
        conflictIndices.add(i);
      }
    }
  }

  final tasks = <({FolderEntry entry, String targetPath})>[];
  final reservedPaths = <String>{};
  final conflictSet = conflictIndices.toSet();
  var remainingConflicts = conflictIndices.length;
  FileConflictAction? rememberedAction;

  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final originalPath = entryPaths[i];
    if (!conflictSet.contains(i)) {
      tasks.add((entry: entry, targetPath: originalPath));
      reservedPaths.add(originalPath);
      continue;
    }

    FileConflictAction action;
    if (rememberedAction != null) {
      action = rememberedAction;
    } else if (onConflict != null) {
      final resolution = await onConflict(
        FileConflictInfo(
          folderName: folderName,
          relativePath: entry.relativePath,
          remainingConflicts: remainingConflicts,
        ),
      );
      action = resolution.action;
      if (resolution.applyToAll && action != FileConflictAction.cancel) {
        rememberedAction = action;
      }
    } else {
      action = FileConflictAction.replace;
    }
    remainingConflicts--;

    switch (action) {
      case FileConflictAction.cancel:
        return false;
      case FileConflictAction.skip:
        continue;
      case FileConflictAction.replace:
        tasks.add((entry: entry, targetPath: originalPath));
        reservedPaths.add(originalPath);
      case FileConflictAction.rename:
        final renamed = uniqueFilePath(
          originalPath,
          exists: (p) => reservedPaths.contains(p) || File(p).existsSync(),
        );
        tasks.add((entry: entry, targetPath: renamed));
        reservedPaths.add(renamed);
    }
  }

  if (!await baseDir.exists()) {
    await baseDir.create(recursive: true);
  }

  const maxConcurrency = 6;
  var nextIndex = 0;
  Object? firstError;
  StackTrace? firstStack;

  Future<void> worker() async {
    while (true) {
      if (firstError != null) return;
      final index = nextIndex++;
      if (index >= tasks.length) return;
      final task = tasks[index];
      try {
        final file = File(task.targetPath);
        final parent = file.parent;
        if (!await parent.exists()) {
          await parent.create(recursive: true);
        }
        final bytes = await getFileBytes(task.entry.toAttachment());
        await file.writeAsBytes(bytes, flush: true);
      } on Object catch (e, st) {
        if (firstError == null) {
          firstError = e;
          firstStack = st;
        }
        return;
      }
    }
  }

  final workerCount =
      tasks.length < maxConcurrency ? tasks.length : maxConcurrency;
  if (workerCount > 0) {
    await Future.wait([for (var w = 0; w < workerCount; w++) worker()]);
  }

  if (firstError != null) {
    Error.throwWithStackTrace(firstError!, firstStack!);
  }
  return true;
}

/// Подбирает свободный путь файла рядом с [path]: `doc.pdf` → `doc (2).pdf`.
String uniqueFilePath(String path, {required bool Function(String) exists}) {
  if (!exists(path)) return path;
  final sep = Platform.pathSeparator;
  final sepIndex = path.lastIndexOf(sep);
  final dir = sepIndex >= 0 ? path.substring(0, sepIndex + 1) : '';
  final name = sepIndex >= 0 ? path.substring(sepIndex + 1) : path;
  final dot = name.lastIndexOf('.');
  final hasExt = dot > 0;
  final stem = hasExt ? name.substring(0, dot) : name;
  final ext = hasExt ? name.substring(dot) : '';
  for (var n = 2; ; n++) {
    final candidate = '$dir$stem ($n)$ext';
    if (!exists(candidate)) return candidate;
  }
}
