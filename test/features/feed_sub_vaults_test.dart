import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/feature_flags_controller.dart';
import 'package:transmitter/app/vault_session_factory.dart';
import 'package:transmitter/core/crypto/aes_gcm_cipher.dart';
import 'package:transmitter/core/files/external_opener.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/files/media_picker.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/share/outgoing_share.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/core/vault/vault_key.dart';
import 'package:transmitter/data/encrypted_cloud_post_repository.dart';
import 'package:transmitter/data/post_repository.dart';
import 'package:transmitter/features/feed/feed_screen.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../support/fake_file_transfer_service.dart';

class _SubVaultSessionFactory implements VaultSessionFactory {
  _SubVaultSessionFactory(this.repos, this.childrenByParent);

  final Map<String, PostRepository> repos;
  final Map<String, List<VaultKey>> childrenByParent;

  @override
  Future<PostRepository> open(VaultKey key) async => repos[key.label]!;

  @override
  List<VaultKey>? cachedSubVaults(VaultKey parent) =>
      childrenByParent[parent.label];

  @override
  Future<List<VaultKey>> listSubVaults(VaultKey parent) async =>
      childrenByParent[parent.label] ?? const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('подпапки отображаются в ленте и во вкладке «Файлы» и открываются по клику', (
    tester,
  ) async {
    final parentCloud = InMemoryCloudStorage();
    final childCloud = InMemoryCloudStorage();

    final parentRepo = EncryptedCloudPostRepository(
      storage: parentCloud,
      vaultId: 'parent_v',
      cipher: AesGcmCipher(List<int>.filled(32, 1)),
      deviceName: 'Device',
    );
    final childRepo = EncryptedCloudPostRepository(
      storage: childCloud,
      vaultId: 'child_v',
      cipher: AesGcmCipher(List<int>.filled(32, 2)),
      deviceName: 'Device',
    );

    await parentRepo.sendText('Пост в родительской доске');
    await childRepo.sendText('Пост внутри подпапки');

    final parentKey = VaultKey(
      secret: List<int>.filled(32, 1),
      provider: CloudProviderId.dropbox,
      label: 'Главная доска',
    );
    final childKey = VaultKey(
      secret: List<int>.filled(32, 2),
      provider: CloudProviderId.dropbox,
      label: 'Проекты',
    );

    final sessions = _SubVaultSessionFactory(
      {'Главная доска': parentRepo, 'Проекты': childRepo},
      {'Главная доска': [childKey]},
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<VaultSessionFactory>.value(value: sessions),
          Provider<FileTransferService>(
            create: (_) => FakeFileTransferService(),
          ),
          Provider<MediaPicker>(create: (_) => const NoMediaPicker()),
          Provider<ExternalOpener>(create: (_) => const NoExternalOpener()),
          Provider<ShareSender>(create: (_) => const DisabledShareSender()),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FeedScreen.vault(parentKey),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. В ленте виден чип подпапки «Проекты».
    expect(find.widgetWithText(ActionChip, 'Проекты'), findsOneWidget);

    // 2. Переключаемся на вкладку «Файлы»: даже без файлов в родительской доске
    // подпапка «Проекты» отображается в списке.
    await tester.tap(find.byIcon(Icons.folder_outlined).first);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ListTile, 'Проекты'), findsOneWidget);

    // 3. Клик по подпапке открывает её ленту с постом «Пост внутри подпапки».
    await tester.tap(find.widgetWithText(ListTile, 'Проекты'));
    await tester.pumpAndSettle();

    expect(find.text('Пост внутри подпапки'), findsOneWidget);
  });

  testWidgets('переключение флагов subVaults и tags скрывает и показывает их в FeedScreen', (
    tester,
  ) async {
    final parentCloud = InMemoryCloudStorage();
    final parentRepo = EncryptedCloudPostRepository(
      storage: parentCloud,
      vaultId: 'parent_v',
      cipher: AesGcmCipher(List<int>.filled(32, 1)),
      deviceName: 'Device',
    );
    await parentRepo.sendText('Пост с #важно');

    final parentKey = VaultKey(
      secret: List<int>.filled(32, 1),
      provider: CloudProviderId.dropbox,
      label: 'Главная доска',
    );
    final childKey = VaultKey(
      secret: List<int>.filled(32, 2),
      provider: CloudProviderId.dropbox,
      label: 'Проекты',
    );

    final sessions = _SubVaultSessionFactory(
      {'Главная доска': parentRepo},
      {'Главная доска': [childKey]},
    );
    final flags = FeatureFlagsController(InMemoryKeyValueStore());

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FeatureFlagsController?>.value(value: flags),
          Provider<VaultSessionFactory>.value(value: sessions),
          Provider<FileTransferService>(
            create: (_) => FakeFileTransferService(),
          ),
          Provider<MediaPicker>(create: (_) => const NoMediaPicker()),
          Provider<ExternalOpener>(create: (_) => const NoExternalOpener()),
          Provider<ShareSender>(create: (_) => const DisabledShareSender()),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FeedScreen.vault(parentKey),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // По умолчанию всё выключено: нет кнопки поддосок, полосы подпапок и тегов.
    expect(find.byIcon(Icons.account_tree_outlined), findsNothing);
    expect(find.widgetWithText(ActionChip, 'Проекты'), findsNothing);
    expect(find.text('#важно'), findsNothing);

    // Включаем subVaults и tags — всё появляется.
    await flags.setEnabled(AppFeature.subVaults, true);
    await flags.setEnabled(AppFeature.tags, true);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.account_tree_outlined), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'Проекты'), findsOneWidget);
    expect(find.text('#важно'), findsAtLeastNWidgets(1));

    // Выключаем обратно — всё снова исчезает.
    await flags.setEnabled(AppFeature.subVaults, false);
    await flags.setEnabled(AppFeature.tags, false);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.account_tree_outlined), findsNothing);
    expect(find.widgetWithText(ActionChip, 'Проекты'), findsNothing);
    expect(find.text('#важно'), findsNothing);
  });
}
