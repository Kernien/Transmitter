import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/app_lock_controller.dart';
import 'package:transmitter/app/cache_settings.dart';
import 'package:transmitter/app/feature_flags_controller.dart';
import 'package:transmitter/app/language_controller.dart';
import 'package:transmitter/app/theme_controller.dart';
import 'package:transmitter/core/crypto/aes_gcm_cipher.dart';
import 'package:transmitter/core/device/device_identity.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/persistence/blob_cache.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/data/encrypted_cloud_post_repository.dart';
import 'package:transmitter/domain/post.dart';
import 'package:transmitter/features/feed/feed_controller.dart';
import 'package:transmitter/features/feed/widgets/compose_bar.dart';
import 'package:transmitter/features/settings/settings_sheet.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../support/fake_file_transfer_service.dart';

void main() {
  test('по умолчанию все продвинутые модули выключены', () async {
    final store = InMemoryKeyValueStore();
    final controller = FeatureFlagsController(store);
    await controller.load();

    expect(controller.subVaults, isFalse);
    expect(controller.folders, isFalse);
    expect(controller.tags, isFalse);
    expect(controller.enabledCount, 0);
  });

  test('настройки модулей сохраняются и переживают перезапуск', () async {
    final store = InMemoryKeyValueStore();
    final controller = FeatureFlagsController(store);
    await controller.load();

    await controller.setEnabled(AppFeature.folders, true);
    await controller.setEnabled(AppFeature.tags, true);
    expect(controller.enabledCount, 2);

    final reloaded = FeatureFlagsController(store);
    await reloaded.load();
    expect(reloaded.subVaults, isFalse);
    expect(reloaded.folders, isTrue);
    expect(reloaded.tags, isTrue);
    expect(reloaded.enabledCount, 2);
  });

  test('повреждённая запись в хранилище не ломает загрузку', () async {
    final store = InMemoryKeyValueStore();
    await store.write('ui_feature_flags', '{broken json');
    final controller = FeatureFlagsController(store);
    await controller.load();

    expect(controller.enabledCount, 0);
  });

  test('адаптивное включение активирует модуль при наличии данных на доске', () {
    final controller = FeatureFlagsController(InMemoryKeyValueStore());
    expect(controller.isSubVaultsActive(hasExisting: false), isFalse);
    expect(controller.isSubVaultsActive(hasExisting: true), isTrue);

    expect(controller.isFoldersActive(hasExisting: false), isFalse);
    expect(controller.isFoldersActive(hasExisting: true), isTrue);

    expect(controller.isTagsActive(hasExisting: false), isFalse);
    expect(controller.isTagsActive(hasExisting: true), isTrue);
  });

  testWidgets('«Настройки» → «Дополнительные функции» → переключение тумблера', (
    tester,
  ) async {
    final store = InMemoryKeyValueStore();
    final flags = FeatureFlagsController(store);
    await flags.load();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeController(store)),
          ChangeNotifierProvider(create: (_) => LanguageController(store)),
          ChangeNotifierProvider(create: (_) => AppLockController(store)),
          ChangeNotifierProvider(
            create: (_) => DeviceIdentity(store, _TestDeviceNameSuggester()),
          ),
          ChangeNotifierProvider(
            create: (_) => CacheSettings(const NoBlobCache(), store),
          ),
          ChangeNotifierProvider<FeatureFlagsController?>.value(value: flags),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSettingsSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Дополнительные функции'), findsOneWidget);
    expect(find.text('Базовый режим — чистый интерфейс'), findsOneWidget);

    await tester.tap(find.text('Дополнительные функции'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Отправка папок'));
    await tester.pumpAndSettle();
    expect(flags.folders, isTrue);

    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();

    expect(find.text('Включено: 1 из 3'), findsOneWidget);
  });

  testWidgets('ComposeBar скрывает кнопку папки в базовом режиме и показывает при включении или наличии папок', (
    tester,
  ) async {
    final store = InMemoryKeyValueStore();
    final flags = FeatureFlagsController(store);
    final repo = EncryptedCloudPostRepository(
      storage: InMemoryCloudStorage(),
      vaultId: 'v1',
      cipher: AesGcmCipher(List<int>.filled(32, 7)),
      deviceName: 'TestPC',
    );
    final feed = FeedController(
      repo,
      files: FakeFileTransferService(),
      pollInterval: const Duration(hours: 1),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FeatureFlagsController?>.value(value: flags),
          ChangeNotifierProvider.value(value: feed),
        ],
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ComposeBar()),
        ),
      ),
    );

    // В базовом режиме без папок кнопка скрыта.
    expect(find.byIcon(Icons.create_new_folder_outlined), findsNothing);

    // Включаем модуль — кнопка появляется.
    await flags.setEnabled(AppFeature.folders, true);
    await tester.pump();
    expect(find.byIcon(Icons.create_new_folder_outlined), findsOneWidget);

    // Выключаем модуль обратно — кнопка снова скрыта.
    await flags.setEnabled(AppFeature.folders, false);
    await tester.pump();
    expect(find.byIcon(Icons.create_new_folder_outlined), findsNothing);

    // На доске появляется пост-папка (например, после импорта) — кнопка появляется адаптивно.
    await repo.sendFolder(
      folderName: 'Docs',
      files: [
        PickedFile(
          name: 'a.txt',
          bytes: Uint8List.fromList([1, 2, 3]),
          relativePath: 'a.txt',
        ),
      ],
    );
    await feed.refresh();
    await tester.pump();
    expect(feed.posts.any((p) => p.kind == PostKind.folder), isTrue);
    expect(find.byIcon(Icons.create_new_folder_outlined), findsOneWidget);
  });
}

class _TestDeviceNameSuggester implements DeviceNameSuggester {
  @override
  Future<String> suggest() async => 'Test device';
}
