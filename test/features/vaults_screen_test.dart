import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/cache_settings.dart';
import 'package:transmitter/app/app_lock_controller.dart';
import 'package:transmitter/app/language_controller.dart';
import 'package:transmitter/app/theme_controller.dart';
import 'package:transmitter/app/vault_session_factory.dart';
import 'package:transmitter/core/files/external_opener.dart';
import 'package:transmitter/core/files/file_transfer_service.dart';
import 'package:transmitter/core/files/media_picker.dart';
import 'package:transmitter/core/persistence/blob_cache.dart';
import 'package:transmitter/core/device/device_identity.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/share/outgoing_share.dart';
import 'package:transmitter/core/storage/cloud_connection_service.dart';
import 'package:transmitter/core/storage/cloud_provider_adapter.dart';
import 'package:transmitter/core/errors/app_error.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/cloud_storage.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/core/vault/vault_key.dart';
import 'package:transmitter/core/vault/vault_key_store.dart';
import 'package:transmitter/data/vault_settings.dart';
import 'package:transmitter/features/feed/feed_screen.dart';
import 'package:transmitter/features/vaults/vaults_controller.dart';
import 'package:transmitter/features/vaults/vaults_screen.dart';
import 'package:transmitter/l10n/app_localizations.dart';

import '../core/device_identity_test.dart' show FakeSuggester;
import '../support/fake_file_transfer_service.dart';

/// Облачные настройки баз в памяти; [fail] — облако недоступно.
class FakeSettings implements VaultSettingsRemote {
  final Map<String, VaultSettings> saved = {};
  bool fail = false;

  @override
  Future<VaultSettings?> loadSettings(VaultKey key) async => saved[key.label];

  @override
  Future<void> saveSettings(VaultKey key, VaultSettings settings) async {
    if (fail) throw const StorageAuthException(ErrorCode.cloudNotConnected);
    saved[key.label] = settings;
  }
}

Future<VaultsController> pumpScreen(
  WidgetTester tester,
  VaultSettingsRemote settings,
) async {
  final store = InMemoryKeyValueStore();
  final vaults = VaultsController(VaultKeyStore(store), settings: settings);
  await vaults.create(label: 'Работа', provider: CloudProviderId.dropbox);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) =>
              CloudConnectionService(CloudProviderRegistry(const []), store),
        ),
        ChangeNotifierProvider.value(value: vaults),
        ChangeNotifierProvider(
          create: (_) =>
              DeviceIdentity(store, FakeSuggester(() async => 'Тест')),
        ),
        ChangeNotifierProvider(
          create: (_) => CacheSettings(const NoBlobCache(), store),
        ),
      ],
      child: const MaterialApp(
        locale: Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: VaultsScreen(),
      ),
    ),
  );
  return vaults;
}

Future<void> chooseFileSize(WidgetTester tester, String size) async {
  await tester.tap(find.byIcon(Icons.more_vert).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Размер файлов…'));
  await tester.pumpAndSettle();
  expect(find.text('Максимальный размер файла'), findsOneWidget);
  await tester.tap(find.text(size));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('«Размер файлов…»: новый лимит сохраняется', (tester) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);
    expect(find.textContaining('25 МБ'), findsNothing, reason: 'не подключено');

    await chooseFileSize(tester, '100 МБ');
    expect(vaults.vaults.single.maxFileSize, 100 * 1024 * 1024);
    expect(settings.saved['Работа']!.maxFileSize, 100 * 1024 * 1024);
  });

  testWidgets('«Размер файлов…» без облака — понятная ошибка', (tester) async {
    final settings = FakeSettings()..fail = true;
    final vaults = await pumpScreen(tester, settings);

    await chooseFileSize(tester, '100 МБ');
    expect(vaults.vaults.single.maxFileSize, VaultKey.defaultMaxFileSize);
    expect(find.textContaining('Не удалось сохранить'), findsOneWidget);
  });

  testWidgets('имя устройства и облака доступны в настройках', (tester) async {
    final store = InMemoryKeyValueStore();
    final device = DeviceIdentity(store, FakeSuggester(() async => 'Тест'));
    await device.rename('Ноутбук');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                CloudConnectionService(CloudProviderRegistry(const []), store),
          ),
          ChangeNotifierProvider(
            create: (_) => VaultsController(VaultKeyStore(store)),
          ),
          ChangeNotifierProvider.value(value: device),
          ChangeNotifierProvider(create: (_) => LanguageController(store)),
          ChangeNotifierProvider(create: (_) => ThemeController(store)),
          ChangeNotifierProvider(create: (_) => AppLockController(store)),
          ChangeNotifierProvider(
            create: (_) => CacheSettings(const NoBlobCache(), store),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: VaultsScreen(),
        ),
      ),
    );

    expect(find.byIcon(Icons.badge_outlined), findsNothing);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Ноутбук'), findsOneWidget);
    expect(find.text('Облака'), findsOneWidget);
    await tester.tap(find.text('Имя устройства'));
    await tester.pumpAndSettle();
    expect(find.text('Имя устройства'), findsNWidgets(2));
    expect(find.widgetWithText(TextField, 'Ноутбук'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Облака'));
    await tester.pumpAndSettle();
    expect(find.text('Dropbox'), findsOneWidget);
  });

  testWidgets('база без шифрования отмечается в списке', (tester) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);
    await vaults.create(
      label: 'Фото архив',
      provider: CloudProviderId.dropbox,
      isEncrypted: false,
    );
    await tester.pumpAndSettle();

    expect(find.text('Фото архив'), findsOneWidget);
    expect(find.textContaining('открытая'), findsOneWidget);
    expect(find.byIcon(Icons.folder_open_outlined), findsOneWidget);
  });

  testWidgets('закрепление базы: переключение в меню и значок булавки', (tester) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);

    // Изначально значка булавки нет.
    expect(find.byIcon(Icons.push_pin), findsNothing);

    // Открываем меню базы.
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    expect(find.text('Закрепить'), findsOneWidget);

    // Закрепляем базу.
    await tester.tap(find.text('Закрепить'));
    await tester.pumpAndSettle();

    // Появился значок булавки.
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(vaults.isPinned(vaults.vaults.first), isTrue);

    // В меню теперь пункт «Открепить».
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    expect(find.text('Открепить'), findsOneWidget);

    // Открепляем.
    await tester.tap(find.text('Открепить'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.push_pin), findsNothing);
    expect(vaults.isPinned(vaults.vaults.first), isFalse);
  });

  testWidgets('смена значка базы обновляет значок в списке', (tester) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);

    // Изначально стандартный замок
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);

    // Открываем меню базы
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    expect(find.text('Значок доски…'), findsOneWidget);

    // Открываем диалог выбора значка
    await tester.tap(find.text('Значок доски…'));
    await tester.pumpAndSettle();
    expect(find.text('Значок доски'), findsOneWidget);

    // Выбираем иконку работы (портфель)
    await tester.tap(find.byIcon(Icons.work_outline));
    await tester.pumpAndSettle();

    // Сохраняем
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.work_outline), findsOneWidget);
    expect(vaults.vaults.first.icon, 'work');
    expect(settings.saved['Работа']!.icon, 'work');
  });

  testWidgets('широкий монитор: список досок и открытая лента рядом (Master-Detail)', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final store = InMemoryKeyValueStore();
    final storage = InMemoryCloudStorage();
    final connections = CloudConnectionService(
      CloudProviderRegistry([_FakeAdapter(storage)]),
      store,
    );
    await connections.connect(CloudProviderId.dropbox);

    final settings = FakeSettings();
    final vaults = VaultsController(VaultKeyStore(store), settings: settings);
    await vaults.create(
      label: 'Работа',
      provider: CloudProviderId.dropbox,
      isEncrypted: false,
    );
    await vaults.create(
      label: 'Личное',
      provider: CloudProviderId.dropbox,
      isEncrypted: false,
    );

    final sessions = VaultSessionFactory(
      connections: connections,
      deviceName: () => 'ПК',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: connections),
          ChangeNotifierProvider.value(value: vaults),
          Provider<VaultSessionFactory>.value(value: sessions),
          Provider<FileTransferService>(create: (_) => FakeFileTransferService()),
          Provider<MediaPicker>.value(value: const NoMediaPicker()),
          Provider<ExternalOpener>.value(value: const NoExternalOpener()),
          Provider<ShareSender>.value(value: const DisabledShareSender()),
          ChangeNotifierProvider(
            create: (_) =>
                DeviceIdentity(store, FakeSuggester(() async => 'ПК')),
          ),
          ChangeNotifierProvider(
            create: (_) => CacheSettings(const NoBlobCache(), store),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: VaultsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Изначально справа подсказка выбора доски, а слева — список.
    expect(find.text('Выберите доску в списке слева'), findsOneWidget);
    // Боковую панель от ленты отделяет тонкая линия (и тон фона).
    expect(find.byType(VerticalDivider), findsNothing);
    expect(find.text('Работа'), findsOneWidget);
    expect(find.text('Личное'), findsOneWidget);

    // Нажимаем на доску «Работа» — она открывается справа без перехода на новый экран.
    await tester.tap(find.text('Работа'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.text('Выберите доску в списке слева'), findsNothing);
    // Список слева по-прежнему виден рядом с лентой.
    expect(find.text('Личное'), findsOneWidget);
    // Стрелки «Назад» во встроенной ленте нет.
    expect(find.byIcon(Icons.arrow_back), findsNothing);

    // Переключаемся на доску «Личное».
    await tester.tap(find.text('Личное'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.text('Личное'), findsNWidgets(2)); // в списке и в заголовке ленты

    // Сжимаем окно до узкого — правая панель исчезает, остаётся список досок.
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    expect(find.byType(VerticalDivider), findsNothing);
    expect(find.byType(FeedScreen), findsNothing);

    // Открываем доску «Работа» в узком окне (отдельным маршрутом со стрелкой «Назад»).
    await tester.tap(find.text('Работа'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);

    // Снова растягиваем окно до широкого — отдельный маршрут закрывается,
    // и появляются обе панели (список досок слева + открытая доска «Работа» справа).
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(VerticalDivider), findsNothing);
    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsNothing);
    expect(find.text('Личное'), findsOneWidget);
    expect(find.text('Работа'), findsNWidgets(2));
  });

  testWidgets('поиск баз по названию фильтрует список', (tester) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);
    await vaults.create(label: 'Личное', provider: CloudProviderId.googleDrive);
    await tester.pumpAndSettle();

    expect(find.text('Работа'), findsOneWidget);
    expect(find.text('Личное'), findsOneWidget);

    // Нажимаем значок поиска
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    // Вводим поисковый запрос
    await tester.enterText(find.byType(TextField), 'лич');
    await tester.pumpAndSettle();

    expect(find.text('Личное'), findsOneWidget);
    expect(find.text('Работа'), findsNothing);

    // Очищаем поиск
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    expect(find.text('Работа'), findsOneWidget);
    expect(find.text('Личное'), findsOneWidget);

    // Закрываем поиск
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('теги досок: отображение бейджей и фильтрация по чипам', (
    tester,
  ) async {
    final settings = FakeSettings();
    final vaults = await pumpScreen(tester, settings);
    await vaults.create(
      label: 'Личное',
      provider: CloudProviderId.googleDrive,
    );
    await tester.pumpAndSettle();

    // Пока тегов у досок нет — панель чипов скрыта, даже если есть теги файлов/постов
    vaults.registerTags(['ТолькоФайл']);
    await tester.pumpAndSettle();
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('#ТолькоФайл'), findsNothing);

    // Добавляем тег первой базе
    final work = vaults.vaults.firstWhere((v) => v.label == 'Работа');
    await vaults.setTags(work, ['Важное']);
    await tester.pumpAndSettle();

    // Появился бейдж на карточке и панель фильтрации (тег файла сюда не попадает)
    expect(find.text('#Важное'), findsNWidgets(2)); // один в чипе фильтра, один в карточке
    expect(find.text('#ТолькоФайл'), findsNothing);
    expect(find.text('Все'), findsOneWidget);

    // Нажимаем чип '#Важное' — отображается только база 'Работа'
    await tester.tap(find.widgetWithText(FilterChip, '#Важное'));
    await tester.pumpAndSettle();

    expect(find.text('Работа'), findsOneWidget);
    expect(find.text('Личное'), findsNothing);

    // Нажимаем чип 'Все' — снова видны обе базы
    await tester.tap(find.widgetWithText(FilterChip, 'Все'));
    await tester.pumpAndSettle();

    expect(find.text('Работа'), findsOneWidget);
    expect(find.text('Личное'), findsOneWidget);
  });

  testWidgets('ПКМ и долгий тап на доске открывают контекстное меню действий', (tester) async {
    final settings = FakeSettings();
    await pumpScreen(tester, settings);
    await tester.pumpAndSettle();

    expect(find.text('Работа'), findsOneWidget);

    // ПКМ на карточке доски
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Работа')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('Показать ключ / QR'), findsOneWidget);
    expect(find.text('Размер файлов…'), findsOneWidget);

    // Закрываем меню тапом в пустоту
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    expect(find.text('Показать ключ / QR'), findsNothing);

    // Долгий тап на доске
    await tester.longPress(find.text('Работа'));
    await tester.pumpAndSettle();

    expect(find.text('Показать ключ / QR'), findsOneWidget);
    expect(find.text('Размер файлов…'), findsOneWidget);
  });
}

class _FakeAdapter implements CloudProviderAdapter {
  _FakeAdapter(this.storage);

  final CloudStorage storage;

  @override
  CloudProviderId get id => CloudProviderId.dropbox;

  @override
  bool get isConfigured => true;

  @override
  Future<String> signIn() async => 'token';

  @override
  Future<CloudAccountProfile?> fetchProfile(String credentials) async => null;

  @override
  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  }) => storage;
}
