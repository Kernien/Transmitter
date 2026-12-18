import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';

import 'package:local_auth/local_auth.dart';

import 'app/app.dart';
import 'app/app_config.dart';
import 'app/app_lock_controller.dart';
import 'app/feature_flags_controller.dart';
import 'app/proxy_controller.dart';
import 'app/cache_settings.dart';
import 'app/language_controller.dart';
import 'app/theme_controller.dart';
import 'app/ui_scale_controller.dart';
import 'app/vault_session_factory.dart';
import 'app/widgets/splash_screen.dart';
import 'core/auth/auth_browser.dart';
import 'core/auth/platform_auth_browser.dart';
import 'core/device/device_identity.dart';
import 'core/device/platform_device_name_suggester.dart';
import 'core/device/local_biometric_authenticator.dart';
import 'core/files/android_gallery_picker.dart';
import 'core/files/file_picker_transfer_service.dart';
import 'core/files/media_picker.dart';
import 'core/files/platform_external_opener.dart';
import 'core/network/proxy_http_client.dart';
import 'core/persistence/platform_blob_cache.dart';
import 'core/persistence/platform_key_value_store.dart';
import 'core/share/android_incoming_share_source.dart';
import 'core/share/incoming_share.dart';
import 'core/share/outgoing_share.dart';
import 'core/storage/cloud_connection_service.dart';
import 'core/storage/cloud_provider_adapter.dart';
import 'core/storage/cloud_provider_id.dart';
import 'core/storage/providers/dropbox/dropbox_adapter.dart';
import 'core/storage/providers/dropbox/dropbox_public_reader.dart';
import 'core/storage/providers/google_drive/google_drive_adapter.dart';
import 'core/storage/providers/google_drive/google_public_reader.dart';
import 'core/storage/providers/mega/mega_adapter.dart';
import 'core/storage/providers/s3/s3_adapter.dart';
import 'core/storage/providers/webdav/webdav_adapter.dart';
import 'core/storage/providers/mega/mega_public_reader.dart';
import 'core/p2p/p2p_sync_engine.dart';
import 'core/storage/providers/p2p/p2p_adapter.dart';
import 'core/storage/providers/p2p/platform_p2p_storage.dart';
import 'core/vault/vault_key.dart';
import 'core/vault/reader_key_store.dart';
import 'core/vault/vault_key_store.dart';
import 'features/feed/media_player_screen.dart';
import 'features/vaults/vaults_controller.dart';

/// Точка сборки зависимостей. Конкретные реализации создаются только здесь,
/// остальной код получает их через интерфейсы.
Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  // Экран запуска, пока загружаются ключи и настройки. На Android и в вебе —
  // системный (держится до готовности приложения), на компьютере его нет —
  // там такой же рисует Flutter.
  if (kIsWeb || isAndroid) {
    FlutterNativeSplash.preserve(widgetsBinding: binding);
  } else {
    runApp(const SplashScreen());
  }
  MediaPlayerScreen.initialize();

  // Ключи баз и токены облаков. Идентификатор — как у приложения на
  // Android и Linux (папка данных на Linux).
  final secureStore = createPlatformKeyValueStore(
    appId: 'app.transmitter.transmitter',
  );
  final httpClient = ProxyHttpClient();
  final proxy = ProxyController(
    secureStore,
    onChanged: httpClient.updateConfig,
  );
  await proxy.load();
  final appLock = AppLockController(
    secureStore,
    biometrics: isAndroid
        ? LocalAuthBiometricAuthenticator(LocalAuthentication())
        : const NoBiometricAuthenticator(),
  );

  // Язык интерфейса (системный или выбранный в приложении). Тексты вне
  // виджетов — страница входа в браузере, подсказки имени устройства,
  // диалог сохранения — берутся из него в момент показа.
  final language = LanguageController(secureStore);
  // Записи и открытые файлы на устройстве (зашифрованные), с лимитом.
  final deviceCache = await createPlatformBlobCache();
  final cacheSettings = CacheSettings(deviceCache, secureStore);
  await cacheSettings.load();
  await language.load();
  // Оформление (как в системе или пресет) — как язык, на устройстве.
  final theme = ThemeController(secureStore);
  await theme.load();
  // Продвинутые модули интерфейса (поддоски, папки, теги).
  final uiScale = UiScaleController(secureStore);
  await uiScale.load();
  final featureFlags = FeatureFlagsController(secureStore);
  await featureFlags.load();
  AuthPageTexts authTexts() {
    final l = language.current;
    return AuthPageTexts(
      title: l.authPageTitle,
      closeHint: l.authPageClose,
      returnLabel: l.authPageReturn,
    );
  }

  final authBrowser = createPlatformAuthBrowser(texts: authTexts);
  final p2pStorage = await createPlatformP2pStorage();

  // Сюда добавляются адаптеры облаков по мере их реализации.
  final registry = CloudProviderRegistry([
    DropboxAdapter(
      appKey: AppConfig.dropboxAppKey,
      browser: authBrowser,
      client: httpClient,
    ),
    GoogleDriveAdapter(
      clientId: kIsWeb
          ? AppConfig.googleWebClientId
          : AppConfig.googleDesktopClientId,
      clientSecret: kIsWeb ? '' : AppConfig.googleDesktopClientSecret,
      browserFlow: kIsWeb,
      browser: createLoopbackAuthBrowser(texts: authTexts),
      client: httpClient,
    ),
    // Вход по почте и паролю: ключ приложения не нужен.
    MegaAdapter(client: httpClient),
    // Свой сервер WebDAV: адрес, логин и пароль.
    WebDavAdapter(client: httpClient),
    // S3-совместимое хранилище: адрес с бакетом, ключ доступа и секретный ключ.
    S3Adapter(client: httpClient),
    P2pAdapter(storage: p2pStorage),
  ]);

  final connections = CloudConnectionService(registry, secureStore);
  final device = DeviceIdentity(
    secureStore,
    createPlatformDeviceNameSuggester(
      workProfileLabel: () => language.current.deviceWorkProfile,
      browserName: () => language.current.deviceBrowserName,
    ),
  );
  final sessions = VaultSessionFactory(
    connections: connections,
    deviceName: () => device.name,
    // Записи на устройстве: лента открывается сразу, даже без сети.
    cache: deviceCache,
    // Публичные доски читаются по ссылкам, без входа в облако.
    readers: {
      CloudProviderId.dropbox: DropboxPublicReader(httpClient),
      CloudProviderId.googleDrive: GooglePublicReader(
        client: httpClient,
        apiKey: AppConfig.googleApiKey,
      ),
      CloudProviderId.mega: MegaPublicReader(httpClient),
    },
  );
  final vaults = VaultsController(
    VaultKeyStore(secureStore),
    readers: ReaderKeyStore(secureStore),
    // Название и лимит размера файла — общие для всех устройств базы.
    settings: sessions,
  );
  await Future.wait([
    connections.load(),
    vaults.load(),
    device.load(),
    appLock.load(),
  ]);
  // Названия и лимиты могли поменять на другом устройстве — в фоне.
  // P2P-синхронизация запускается по требованию, только если есть P2P-доски.
  final p2pSyncEngine = P2pSyncEngine(
    storage: p2pStorage,
    vaultFolderResolver: sessions.resolveVaultFolder,
  );

  void updateP2pVaults() {
    final p2pKeys = vaults.vaults
        .where((v) => v.provider == CloudProviderId.p2p)
        .toSet();
    for (final key in p2pKeys) {
      p2pSyncEngine.registerVault(key);
    }
    for (final key in p2pSyncEngine.registeredVaults.toList()) {
      if (!p2pKeys.contains(key)) {
        p2pSyncEngine.unregisterVault(key);
      }
    }
  }
  vaults.addListener(updateP2pVaults);
  updateP2pVaults();

  unawaited(vaults.refreshSettings());

  final externalOpener = createPlatformExternalOpener();
  unawaited(externalOpener.cleanUp());

  runApp(
    TransmitterApp(
      appLock: appLock,
      connections: connections,
      vaults: vaults,
      device: device,
      sessions: sessions,
      language: language,
      cacheSettings: cacheSettings,
      theme: theme,
      uiScale: uiScale,
      featureFlags: featureFlags,
      proxy: proxy,
      httpClient: httpClient,
      p2pSyncEngine: p2pSyncEngine,
      files: FilePickerTransferService(
        saveDialogTitle: () => language.current.actionSaveFile,
      ),
      // На телефоне фото удобнее выбирать в Галерее, чем в файлах.
      media: isAndroid ? const AndroidGalleryPicker() : const NoMediaPicker(),
      // «Открыть в другом приложении»; копии прошлых открытий удаляются.
      opener: externalOpener,
      incomingShares: isAndroid
          ? AndroidIncomingShareSource(
              maxFileSize: VaultKey.absoluteMaxFileSize,
            )
          : const NoIncomingShares(),
      // Системное меню «Поделиться» есть на телефонах; на компьютере и в вебе
      // те же задачи решают «Копировать» и «Сохранить».
      shareSender: SharePlusSender(isAvailable: isAndroid),
    ),
  );
  // Приложение готово: системный экран запуска убирается (если он был).
  FlutterNativeSplash.remove();
}

bool get isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
