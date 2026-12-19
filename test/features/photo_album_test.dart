import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:transmitter/core/crypto/aes_gcm_cipher.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/files/image_editor.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/data/encrypted_cloud_post_repository.dart';
import 'package:transmitter/domain/post.dart';
import 'package:transmitter/features/feed/feed_controller.dart';
import 'package:transmitter/features/feed/widgets/album_compose_dialog.dart';
import 'package:transmitter/features/feed/widgets/post_tile.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../support/fake_file_transfer_service.dart';

Uint8List _makePng(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(200, 50, 50));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  test('Post сериализует альбом с полем file для обратной совместимости', () {
    final post = Post(
      id: 'p1',
      kind: PostKind.file,
      createdAt: DateTime.utc(2026, 1, 1),
      senderDevice: 'PC',
      text: 'Отпуск',
      attachment: const Attachment(id: 'a1', fileName: '1.png', size: 10),
      attachments: const [
        Attachment(id: 'a1', fileName: '1.png', size: 10),
        Attachment(id: 'a2', fileName: '2.png', size: 20),
      ],
    );

    final json = post.toJson();
    expect((json['file'] as Map)['id'], 'a1');
    expect((json['files'] as List).length, 2);

    final restored = Post.fromJson(json);
    expect(restored.isAlbum, isTrue);
    expect(restored.allAttachments.length, 2);
    expect(restored.attachment?.id, 'a1');

    final single = restored.withAttachments([restored.allAttachments.first]);
    expect(single.isAlbum, isFalse);
    expect(single.attachments, isEmpty);
    expect(single.attachment?.id, 'a1');
  });

  test('transformImageBytes поворачивает, отражает и безопасно обрабатывает битые байты', () {
    final png = _makePng(4, 2);
    final rotated = transformImageBytes(
      ImageTransformRequest(
        bytes: png,
        fileName: 'test.png',
        kind: ImageTransformKind.rotateRight,
      ),
    )!;
    final decoded = img.decodeImage(rotated)!;
    expect(decoded.width, 2);
    expect(decoded.height, 4);

    final flipped = transformImageBytes(
      ImageTransformRequest(
        bytes: png,
        fileName: 'test.jpg',
        kind: ImageTransformKind.flipHorizontal,
      ),
    );
    expect(flipped, isNotNull);

    final broken = transformImageBytes(
      ImageTransformRequest(
        bytes: Uint8List.fromList([1, 2, 3]),
        fileName: 'bad.png',
        kind: ImageTransformKind.rotateLeft,
      ),
    );
    expect(broken, isNull);
  });

  test('EncryptedCloudPostRepository: отправка, добавление, замена, удаление фото и всего альбома', () async {
    final cloud = InMemoryCloudStorage();
    final repo = EncryptedCloudPostRepository(
      storage: cloud,
      vaultId: 'v_album',
      cipher: AesGcmCipher(List<int>.filled(32, 3)),
      deviceName: 'PC',
    );

    final png = _makePng(2, 2);
    final album = await repo.sendAlbum(
      files: [
        PickedFile(name: '1.png', bytes: png, mimeType: 'image/png'),
        PickedFile(name: '2.png', bytes: png, mimeType: 'image/png'),
      ],
      caption: 'Два фото',
    );
    expect(album.isAlbum, isTrue);
    expect(album.allAttachments.length, 2);
    expect(album.text, 'Два фото');

    final withThird = await repo.addAlbumPhotos(
      post: album,
      files: [PickedFile(name: '3.png', bytes: png, mimeType: 'image/png')],
    );
    expect(withThird.allAttachments.length, 3);

    final oldSecondId = withThird.allAttachments[1].id;
    final replaced = await repo.replaceAlbumPhoto(
      post: withThird,
      attachmentId: oldSecondId,
      file: PickedFile(name: '2_new.png', bytes: _makePng(3, 3), mimeType: 'image/png'),
    );
    expect(replaced.allAttachments[1].fileName, '2_new.png');
    expect(replaced.allAttachments[1].id, isNot(oldSecondId));

    final afterRemove = await repo.removeAlbumPhoto(
      post: replaced,
      attachmentId: replaced.allAttachments.first.id,
    );
    expect(afterRemove!.allAttachments.length, 2);

    await repo.deletePost(afterRemove);
    final remainingPosts = await repo.fetchPosts();
    expect(remainingPosts, isEmpty);
  });

  test('FeedController группирует 12 фото в альбомы по 10 и 2', () async {
    final cloud = InMemoryCloudStorage();
    final repo = EncryptedCloudPostRepository(
      storage: cloud,
      vaultId: 'v_grp',
      cipher: AesGcmCipher(List<int>.filled(32, 4)),
      deviceName: 'PC',
    );
    final files = FakeFileTransferService();
    final png = _makePng(2, 2);
    files.nextPicks = [
      for (var i = 0; i < 12; i++)
        PickedFile(name: 'p$i.png', bytes: png, mimeType: 'image/png'),
    ];

    final feed = FeedController(
      repo,
      files: files,
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(feed.dispose);

    final ok = await feed.attachFile(caption: 'Большая серия');
    expect(ok, isTrue);
    expect(feed.posts.length, 2);
    expect(feed.posts[0].allAttachments.length, 10);
    expect(feed.posts[0].text, 'Большая серия');
    expect(feed.posts[1].allAttachments.length, 2);
    expect(feed.posts[1].text, isEmpty);
  });

  testWidgets('PostTile показывает коллаж и открывает ImageViewerScreen с редактированием', (
    tester,
  ) async {
    final cloud = InMemoryCloudStorage();
    final repo = EncryptedCloudPostRepository(
      storage: cloud,
      vaultId: 'v_ui',
      cipher: AesGcmCipher(List<int>.filled(32, 5)),
      deviceName: 'PC',
    );
    final png = _makePng(4, 2);
    final feed = FeedController(
      repo,
      files: FakeFileTransferService(),
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(feed.dispose);

    await feed.sendAlbum([
      PickedFile(name: 'a.png', bytes: png, mimeType: 'image/png'),
      PickedFile(name: 'b.png', bytes: png, mimeType: 'image/png'),
      PickedFile(name: 'c.png', bytes: png, mimeType: 'image/png'),
    ], caption: 'Три снимка');
    final album = feed.posts.single;

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: feed,
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PostTile(post: album)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Три снимка'), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(3));

    // Открываем первое фото в просмотрщике.
    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();

    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byIcon(Icons.rotate_left), findsOneWidget);
    expect(find.byIcon(Icons.rotate_right), findsOneWidget);
    expect(find.byIcon(Icons.flip), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
  });

  testWidgets('контекстное меню альбома открывает «Изменить альбом» с правкой подписи и порядка', (
    tester,
  ) async {
    final cloud = InMemoryCloudStorage();
    final repo = EncryptedCloudPostRepository(
      storage: cloud,
      vaultId: 'v_edit_album',
      cipher: AesGcmCipher(List<int>.filled(32, 6)),
      deviceName: 'PC',
    );
    final png = _makePng(2, 2);
    final feed = FeedController(
      repo,
      files: FakeFileTransferService(),
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(feed.dispose);

    await feed.sendAlbum([
      PickedFile(name: 'first.png', bytes: png, mimeType: 'image/png'),
      PickedFile(name: 'second.png', bytes: png, mimeType: 'image/png'),
    ], caption: 'Старая подпись');
    final album = feed.posts.single;

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: feed,
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PostTile(post: album)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Открываем меню поста и выбираем «Изменить альбом».
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Изменить альбом'), findsOneWidget);

    await tester.tap(find.text('Изменить альбом'));
    await tester.pumpAndSettle();

    expect(find.text('first.png'), findsOneWidget);
    expect(find.text('second.png'), findsOneWidget);
    expect(find.byIcon(Icons.rotate_left), findsNWidgets(2));

    // Меняем подпись и сохраняем.
    await tester.enterText(find.byType(TextField), 'Новая подпись');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(feed.posts.single.text, 'Новая подпись');

    // Меняем порядок фото через updateAlbum.
    final reordered = await feed.updateAlbum(
      feed.posts.single,
      attachments: feed.posts.single.allAttachments.reversed.toList(),
    );
    expect(reordered!.allAttachments.first.fileName, 'second.png');
  });

  testWidgets('предпросмотр перед отправкой группы фото: отмена, удаление лишнего и подпись', (
    tester,
  ) async {
    final cloud = InMemoryCloudStorage();
    final repo = EncryptedCloudPostRepository(
      storage: cloud,
      vaultId: 'v_preview',
      cipher: AesGcmCipher(List<int>.filled(32, 8)),
      deviceName: 'PC',
    );
    final files = FakeFileTransferService();
    final png = _makePng(2, 2);
    files.nextPicks = [
      PickedFile(name: 'one.png', bytes: png, mimeType: 'image/png'),
      PickedFile(name: 'two.png', bytes: png, mimeType: 'image/png'),
      PickedFile(name: 'three.png', bytes: png, mimeType: 'image/png'),
    ];
    final feed = FeedController(
      repo,
      files: files,
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(feed.dispose);

    // 1. Отмена предпросмотра не отправляет посты.
    final cancelled = await feed.attachFile(
      onPreviewAlbum: (_, _) async => null,
    );
    expect(cancelled, isFalse);
    expect(feed.posts, isEmpty);

    // 2. Диалог предпросмотра: убираем 1 фото, пишем подпись, нажимаем «Отправить (2)».
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: feed,
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  feed.attachFile(
                    onPreviewAlbum: (images, caption) => showAlbumComposeDialog(
                      context,
                      feed: feed,
                      initialFiles: images,
                      initialCaption: caption,
                    ),
                  );
                },
                child: const Text('pick'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();

    expect(find.text('Отправка фото (3)'), findsOneWidget);
    expect(find.text('Отправить (3)'), findsOneWidget);

    // Удаляем первое фото из предпросмотра.
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pumpAndSettle();
    expect(find.text('Отправить (2)'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'С предпросмотром');
    await tester.tap(find.text('Отправить (2)'));
    await tester.pumpAndSettle();

    expect(feed.posts, hasLength(1));
    expect(feed.posts.single.allAttachments.map((a) => a.fileName), [
      'two.png',
      'three.png',
    ]);
    expect(feed.posts.single.text, 'С предпросмотром');
  });
}
