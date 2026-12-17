import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/core/crypto/aes_gcm_cipher.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/core/vault/vault_key_store.dart';
import 'package:transmitter/data/encrypted_cloud_post_repository.dart';
import 'package:transmitter/features/feed/feed_controller.dart';
import 'package:transmitter/features/vaults/manage_tags_dialog.dart';
import 'package:transmitter/features/vaults/vaults_controller.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../support/fake_file_transfer_service.dart';

void main() {
  Widget buildApp(Widget child) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('ru'),
      home: Scaffold(body: child),
    );
  }

  testWidgets('ManageTagsDialog: отображение тегов, добавление и сохранение', (
    tester,
  ) async {
    List<String>? result;

    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await ManageTagsDialog.show(
                context,
                initialTags: ['Работа'],
                availableTags: ['Работа', 'Проект', 'Архив'],
              );
            },
            child: const Text('Открыть'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();

    // Поле ввода нового тега сразу активно (в фокусе) без дополнительного клика
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.autofocus, isTrue);
    expect(field.focusNode?.hasPrimaryFocus, isTrue);

    // Начальный тег виден
    expect(find.text('#Работа'), findsOneWidget);
    // Доступные теги, которых нет в начальных
    expect(find.text('#Проект'), findsOneWidget);
    expect(find.text('#Архив'), findsOneWidget);

    // Добавляем тег кликом по подсказке
    await tester.tap(find.text('#Проект'));
    await tester.pumpAndSettle();

    // Вводим новый тег через поле ввода
    await tester.enterText(find.byType(TextField), '  #Клиенты  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('#Клиенты'), findsOneWidget);

    // Сохраняем
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(result, ['Работа', 'Проект', 'Клиенты']);
  });

  testWidgets('ManageTagsDialog: удаление тега', (tester) async {
    List<String>? result;

    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await ManageTagsDialog.show(
                context,
                initialTags: ['Работа', 'Архив'],
                availableTags: ['Работа', 'Архив'],
              );
            },
            child: const Text('Открыть'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();

    // Удаляем тег 'Работа' нажатием на крестик
    final deleteButtons = find.byIcon(Icons.close);
    expect(deleteButtons, findsNWidgets(2));
    await tester.tap(deleteButtons.first);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.text('#Работа'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.text('#Архив'),
      ),
      findsOneWidget,
    );

    // Сохраняем
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(result, ['Архив']);
  });

  testWidgets('ManageTagsDialog: отмена не возвращает результат', (tester) async {
    List<String>? result = ['some'];

    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await ManageTagsDialog.show(
                context,
                initialTags: ['Работа'],
                availableTags: ['Работа'],
              );
            },
            child: const Text('Открыть'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    expect(result, isNull);
  });

  testWidgets('ManageTagsDialog: текст из поля ввода автоматически сохраняется при клике «Сохранить»', (
    tester,
  ) async {
    List<String>? result;

    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await ManageTagsDialog.show(
                context,
                initialTags: [],
              );
            },
            child: const Text('Открыть'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();

    // Пользователь вводит тег '#vault', но не жмёт ни Enter, ни кнопку '+'
    await tester.enterText(find.byType(TextField), '#vault');
    await tester.pumpAndSettle();

    // Сразу нажимаем «Сохранить»
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(result, ['vault']);
  });

  testWidgets('ManageTagsDialog: удаление тега из существующих через диалог подтверждения', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              await ManageTagsDialog.show(
                context,
                initialTags: ['Работа'],
                availableTags: ['Работа', 'Опечатка'],
              );
            },
            child: const Text('Открыть'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();

    expect(find.text('#Опечатка'), findsOneWidget);

    // Нажимаем на иконку корзинки у тега '#Опечатка'
    final trashIcon = find.descendant(
      of: find.widgetWithText(RawChip, '#Опечатка'),
      matching: find.byIcon(Icons.delete_outline),
    );
    expect(trashIcon, findsOneWidget);
    await tester.tap(trashIcon);
    await tester.pumpAndSettle();

    // Открылся диалог подтверждения
    expect(find.text('Удалить тег #Опечатка?'), findsOneWidget);
    expect(
      find.text('Тег будет удалён из списка и снят со всех связанных элементов.'),
      findsOneWidget,
    );

    // Нажимаем «Удалить тег»
    await tester.tap(find.text('Удалить тег'));
    await tester.pumpAndSettle();

    // Тег '#Опечатка' исчез из диалога
    expect(find.text('#Опечатка'), findsNothing);
  });

  testWidgets('ManageTagsDialog.promptAndRename обновляет тег в базах, постах и папках', (
    tester,
  ) async {
    final store = InMemoryKeyValueStore();
    final vaults = VaultsController(VaultKeyStore(store));
    await vaults.load();
    final v = await vaults.create(
      provider: CloudProviderId.dropbox,
      label: 'Доска',
    );
    await vaults.setTags(v, ['Старый']);

    final repo = EncryptedCloudPostRepository(
      storage: InMemoryCloudStorage(),
      vaultId: 'v1',
      cipher: AesGcmCipher(List<int>.filled(32, 3)),
      deviceName: 'PC',
    );
    final feed = FeedController(
      repo,
      files: FakeFileTransferService(),
      pollInterval: const Duration(hours: 1),
    );
    await feed.sendText('Заметка');
    final textPost = feed.posts.first;
    await feed.setPostTags(textPost, ['Старый', 'Важно']);

    await repo.sendFolder(
      folderName: 'Docs',
      files: [
        PickedFile(
          name: 'a.txt',
          bytes: Uint8List.fromList([1, 2]),
          relativePath: 'sub/a.txt',
        ),
      ],
    );
    await feed.refresh();
    final folderPost = feed.posts.firstWhere((p) => p.folder != null);
    final updatedFolderInit = folderPost.folder!.copyWith(
      files: [folderPost.folder!.files.single.withTags(['Старый'])],
      dirTags: const {'sub': ['Старый']},
    );
    await repo.updateFolderStructure(
      post: folderPost,
      updatedFolder: updatedFolderInit,
    );
    await feed.refresh();

    String? renamed;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: vaults),
          ChangeNotifierProvider.value(value: feed),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  renamed = await ManageTagsDialog.promptAndRename(
                    context,
                    'Старый',
                  );
                },
                child: const Text('Переименовать'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Переименовать'));
    await tester.pumpAndSettle();

    expect(find.text('Переименовать тег #Старый'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Обновлённый');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(renamed, 'Обновлённый');
    expect(vaults.vaults.single.tags, ['Обновлённый']);
    expect(vaults.allTags, ['Обновлённый']);

    final updatedText = feed.posts.firstWhere((p) => p.id == textPost.id);
    expect(updatedText.explicitTags, ['Обновлённый', 'Важно']);

    final updatedFolder =
        feed.posts.firstWhere((p) => p.id == folderPost.id).folder!;
    expect(updatedFolder.files.single.tags, ['Обновлённый']);
    expect(updatedFolder.dirTags['sub'], ['Обновлённый']);
  });
}
