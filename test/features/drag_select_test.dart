import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/vault_session_factory.dart';
import 'package:transmitter/core/crypto/aes_gcm_cipher.dart';
import 'package:transmitter/core/files/external_opener.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/files/media_picker.dart';
import 'package:transmitter/core/share/outgoing_share.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/core/vault/vault_key.dart';
import 'package:transmitter/data/encrypted_cloud_post_repository.dart';
import 'package:transmitter/data/post_repository.dart';
import 'package:transmitter/features/feed/feed_controller.dart';
import 'package:transmitter/features/feed/feed_screen.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../support/fake_file_transfer_service.dart';

class _DragSessionFactory implements VaultSessionFactory {
  _DragSessionFactory(this.repo);

  final PostRepository repo;

  @override
  Future<PostRepository> open(VaultKey key) async => repo;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('FeedController.selectRange и Shift+клик выделяют и снимают диапазон', () async {
    final repo = EncryptedCloudPostRepository(
      storage: InMemoryCloudStorage(),
      vaultId: 'v_range',
      cipher: AesGcmCipher(List<int>.filled(32, 9)),
      deviceName: 'PC',
    );
    final p1 = await repo.sendText('Первый');
    final p2 = await repo.sendText('Второй');
    final p3 = await repo.sendText('Третий');
    final p4 = await repo.sendText('Четвёртый');

    final feed = FeedController(
      repo,
      files: FakeFileTransferService(),
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(feed.dispose);
    await feed.refresh();

    final ordered = [p1, p2, p3, p4];
    final base = <String>{};

    // Проводим от 0 до 2 — выделены p1, p2, p3.
    feed.selectRange(ordered, 0, 2, select: true, baseSelection: base);
    expect(feed.selectedCount, 3);
    expect(feed.isSelected(p1), isTrue);
    expect(feed.isSelected(p2), isTrue);
    expect(feed.isSelected(p3), isTrue);
    expect(feed.isSelected(p4), isFalse);

    // Вернули курсор назад на 1 — p3 снялся, остались p1, p2.
    feed.selectRange(ordered, 0, 1, select: true, baseSelection: base);
    expect(feed.selectedCount, 2);
    expect(feed.isSelected(p3), isFalse);

    // Shift+клик по p4 выделяет диапазон p2..p4.
    feed.toggleSelectionWithRange(p4, ordered, shiftPressed: true);
    expect(feed.selectedCount, 4);
  });

  testWidgets('мышь (Telegram Desktop): зажатие ЛКМ и проведение выделяет несколько постов', (
    tester,
  ) async {
    var tick = 0;
    final repo = EncryptedCloudPostRepository(
      storage: InMemoryCloudStorage(),
      vaultId: 'v_mouse_drag',
      cipher: AesGcmCipher(List<int>.filled(32, 10)),
      deviceName: 'PC',
      clock: () => DateTime.utc(2026, 1, 1, 12, tick++),
    );
    await repo.sendText('Пост 1');
    await repo.sendText('Пост 2');
    await repo.sendText('Пост 3');

    final key = VaultKey(
      secret: List<int>.filled(32, 10),
      provider: CloudProviderId.dropbox,
      label: 'Доска',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<VaultSessionFactory>(create: (_) => _DragSessionFactory(repo)),
          Provider<FileTransferService>(create: (_) => FakeFileTransferService()),
          Provider<MediaPicker>(create: (_) => const NoMediaPicker()),
          Provider<ExternalOpener>(create: (_) => const NoExternalOpener()),
          Provider<ShareSender>(create: (_) => const DisabledShareSender()),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FeedScreen.vault(key),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final p1Center = tester.getCenter(find.text('Пост 1'));
    final p3Center = tester.getCenter(find.text('Пост 3'));

    // Зажимаем ЛКМ на «Пост 1» и ведём курсор к «Пост 3».
    final gesture = await tester.startGesture(
      p1Center,
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await tester.pump();
    await gesture.moveTo(Offset(p1Center.dx, (p1Center.dy + p3Center.dy) / 2));
    await tester.pump();
    await gesture.moveTo(p3Center);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // В шапке режима выделения отображается «Выбрано: 3».
    expect(find.text('Выбрано: 3'), findsOneWidget);
  });

  testWidgets('сенсорный экран: долгое нажатие и проведение пальцем выделяет диапазон постов', (
    tester,
  ) async {
    var tick = 0;
    final repo = EncryptedCloudPostRepository(
      storage: InMemoryCloudStorage(),
      vaultId: 'v_touch_drag',
      cipher: AesGcmCipher(List<int>.filled(32, 11)),
      deviceName: 'Phone',
      clock: () => DateTime.utc(2026, 1, 1, 12, tick++),
    );
    await repo.sendText('Запись A');
    await repo.sendText('Запись B');
    await repo.sendText('Запись C');

    final key = VaultKey(
      secret: List<int>.filled(32, 11),
      provider: CloudProviderId.dropbox,
      label: 'Доска',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<VaultSessionFactory>(create: (_) => _DragSessionFactory(repo)),
          Provider<FileTransferService>(create: (_) => FakeFileTransferService()),
          Provider<MediaPicker>(create: (_) => const NoMediaPicker()),
          Provider<ExternalOpener>(create: (_) => const NoExternalOpener()),
          Provider<ShareSender>(create: (_) => const DisabledShareSender()),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FeedScreen.vault(key),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final aCenter = tester.getCenter(find.text('Запись A'));
    final cCenter = tester.getCenter(find.text('Запись C'));

    // Долгое нажатие пальцем на «Запись A», затем проведение до «Запись C».
    final gesture = await tester.startGesture(
      aCenter,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await gesture.moveTo(cCenter);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('Выбрано: 3'), findsOneWidget);
  });
}
