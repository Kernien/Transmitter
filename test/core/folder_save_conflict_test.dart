import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transmitter/core/files/directory/platform_directory_io.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/domain/post.dart';
import 'package:transmitter/features/feed/widgets/folder_conflict_dialog.dart';
import 'package:transmitter/l10n/app_localizations.dart';

FolderEntry _entry(String id, String relativePath) => FolderEntry(
  id: id,
  relativePath: relativePath,
  size: 3,
  mimeType: 'text/plain',
);

void main() {
  group('uniqueFilePath', () {
    test('добавляет (2), (3) перед расширением и для файлов без расширения', () {
      final sep = Platform.pathSeparator;
      final taken = <String>{
        'dir${sep}doc.pdf',
        'dir${sep}doc (2).pdf',
        'dir${sep}README',
        'dir$sep.gitignore',
      };
      expect(
        uniqueFilePath('dir${sep}doc.pdf', exists: taken.contains),
        'dir${sep}doc (3).pdf',
      );
      expect(
        uniqueFilePath('dir${sep}README', exists: taken.contains),
        'dir${sep}README (2)',
      );
      expect(
        uniqueFilePath('dir$sep.gitignore', exists: taken.contains),
        'dir$sep.gitignore (2)',
      );
    });
  });

  group('saveFolderToDirectory: разрешение конфликтов', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('folder_conflict_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<void> writeExisting(String rel, String content) async {
      final file = File(
        '${tempDir.path}/MyFolder/$rel'.replaceAll('/', Platform.pathSeparator),
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }

    Future<String> readFile(String rel) async {
      final file = File(
        '${tempDir.path}/MyFolder/$rel'.replaceAll('/', Platform.pathSeparator),
      );
      return file.readAsString();
    }

    test('без конфликтов onConflict не вызывается', () async {
      var asked = 0;
      final saved = await saveFolderToDirectory(
        targetPath: tempDir.path,
        folderName: 'MyFolder',
        entries: [_entry('1', 'a.txt')],
        getFileBytes: (_) async => Uint8List.fromList(utf8.encode('NEW')),
        onConflict: (_) async {
          asked++;
          return const FileConflictResolution(FileConflictAction.replace);
        },
      );
      expect(saved, isTrue);
      expect(asked, 0);
      expect(await readFile('a.txt'), 'NEW');
    });

    test('skip оставляет старый файл и не скачивает его, но сохраняет новый', () async {
      await writeExisting('a.txt', 'OLD');
      final downloaded = <String>[];

      final saved = await saveFolderToDirectory(
        targetPath: tempDir.path,
        folderName: 'MyFolder',
        entries: [_entry('1', 'a.txt'), _entry('2', 'b.txt')],
        getFileBytes: (att) async {
          downloaded.add(att.id);
          return Uint8List.fromList(utf8.encode('NEW_${att.id}'));
        },
        onConflict: (info) async {
          expect(info.folderName, 'MyFolder');
          expect(info.relativePath, 'a.txt');
          expect(info.remainingConflicts, 1);
          return const FileConflictResolution(FileConflictAction.skip);
        },
      );

      expect(saved, isTrue);
      expect(downloaded, ['2']);
      expect(await readFile('a.txt'), 'OLD');
      expect(await readFile('b.txt'), 'NEW_2');
    });

    test('rename сохраняет копию под свободным именем рядом со старым файлом', () async {
      await writeExisting('sub/a.txt', 'OLD');

      final saved = await saveFolderToDirectory(
        targetPath: tempDir.path,
        folderName: 'MyFolder',
        entries: [_entry('1', 'sub/a.txt')],
        getFileBytes: (_) async => Uint8List.fromList(utf8.encode('NEW')),
        onConflict: (_) async =>
            const FileConflictResolution(FileConflictAction.rename),
      );

      expect(saved, isTrue);
      expect(await readFile('sub/a.txt'), 'OLD');
      expect(await readFile('sub/a (2).txt'), 'NEW');
    });

    test('replace перезаписывает файл; applyToAll применяет ко всем оставшимся', () async {
      await writeExisting('a.txt', 'OLD_A');
      await writeExisting('b.txt', 'OLD_B');
      var calls = 0;

      final saved = await saveFolderToDirectory(
        targetPath: tempDir.path,
        folderName: 'MyFolder',
        entries: [_entry('1', 'a.txt'), _entry('2', 'b.txt')],
        getFileBytes: (att) async =>
            Uint8List.fromList(utf8.encode('NEW_${att.id}')),
        onConflict: (info) async {
          calls++;
          expect(info.remainingConflicts, 2);
          return const FileConflictResolution(
            FileConflictAction.replace,
            applyToAll: true,
          );
        },
      );

      expect(saved, isTrue);
      expect(calls, 1);
      expect(await readFile('a.txt'), 'NEW_1');
      expect(await readFile('b.txt'), 'NEW_2');
    });

    test('cancel прерывает сохранение до скачивания файлов', () async {
      await writeExisting('a.txt', 'OLD');
      var downloads = 0;

      final saved = await saveFolderToDirectory(
        targetPath: tempDir.path,
        folderName: 'MyFolder',
        entries: [_entry('1', 'a.txt'), _entry('2', 'b.txt')],
        getFileBytes: (_) async {
          downloads++;
          return Uint8List.fromList(utf8.encode('NEW'));
        },
        onConflict: (_) async =>
            const FileConflictResolution(FileConflictAction.cancel),
      );

      expect(saved, isFalse);
      expect(downloads, 0);
      expect(await readFile('a.txt'), 'OLD');
      expect(
        File('${tempDir.path}${Platform.pathSeparator}MyFolder${Platform.pathSeparator}b.txt')
            .existsSync(),
        isFalse,
      );
    });
  });

  testWidgets('showFolderConflictDialog возвращает действие и флаг applyToAll', (
    tester,
  ) async {
    FileConflictResolution? result;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showFolderConflictDialog(
                  context,
                  const FileConflictInfo(
                    folderName: 'Docs',
                    relativePath: 'sub/report.pdf',
                    remainingConflicts: 3,
                  ),
                );
              },
              child: const Text('ask'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('ask'));
    await tester.pumpAndSettle();

    expect(find.text('Файл уже существует'), findsOneWidget);
    expect(find.text('sub/report.pdf'), findsOneWidget);
    expect(find.text('Применить ко всем оставшимся (3)'), findsOneWidget);

    await tester.tap(find.text('Применить ко всем оставшимся (3)'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Переименовать'));
    await tester.pumpAndSettle();

    expect(result?.action, FileConflictAction.rename);
    expect(result?.applyToAll, isTrue);
  });
}
