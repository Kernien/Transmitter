import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../features/app_lock/app_lock_gate.dart';
import '../core/device/device_identity.dart';
import '../core/files/external_opener.dart';
import '../core/files/file_transfer_service.dart';
import '../core/files/media_picker.dart';
import '../core/share/incoming_share.dart';
import '../core/share/outgoing_share.dart';
import '../core/storage/cloud_connection_service.dart';
import '../features/device/device_name_prompt.dart';
import '../features/share_target/incoming_share_listener.dart';
import '../features/vaults/vaults_controller.dart';
import '../features/vaults/vaults_screen.dart';
import '../l10n/app_localizations.dart';
import 'cache_settings.dart';
import '../core/p2p/p2p_sync_engine.dart';
import 'app_lock_controller.dart';
import 'feature_flags_controller.dart';
import 'proxy_controller.dart';
import 'language_controller.dart';
import 'theme_controller.dart';
import 'ui_scale_controller.dart';
import 'vault_session_factory.dart';

class TransmitterApp extends StatelessWidget {
  TransmitterApp({
    super.key,
    required this.appLock,
    required this.connections,
    required this.vaults,
    required this.device,
    required this.language,
    required this.cacheSettings,
    required this.theme,
    this.uiScale,
    this.featureFlags,
    this.proxy,
    this.httpClient,
    required this.sessions,
    required this.files,
    this.media = const NoMediaPicker(),
    this.opener = const NoExternalOpener(),
    required this.incomingShares,
    required this.shareSender,
    this.p2pSyncEngine,
  }) : _navigatorKey = GlobalKey<NavigatorState>();

  final P2pSyncEngine? p2pSyncEngine;
  final AppLockController appLock;
  final CloudConnectionService connections;
  final VaultsController vaults;
  final DeviceIdentity device;
  final LanguageController language;
  final CacheSettings cacheSettings;
  final ThemeController theme;
  final UiScaleController? uiScale;
  final FeatureFlagsController? featureFlags;
  final ProxyController? proxy;
  final http.Client? httpClient;
  final VaultSessionFactory sessions;
  final FileTransferService files;
  final MediaPicker media;
  final ExternalOpener opener;
  final IncomingShareSource incomingShares;
  final ShareSender shareSender;
  final GlobalKey<NavigatorState> _navigatorKey;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: connections),
        ChangeNotifierProvider.value(value: vaults),
        ChangeNotifierProvider.value(value: device),
        ChangeNotifierProvider.value(value: language),
        ChangeNotifierProvider.value(value: cacheSettings),
        ChangeNotifierProvider.value(value: theme),
        ChangeNotifierProvider<UiScaleController?>.value(value: uiScale),
        ChangeNotifierProvider<FeatureFlagsController?>.value(
          value: featureFlags,
        ),
        ChangeNotifierProvider<ProxyController?>.value(value: proxy),
        Provider<http.Client?>.value(value: httpClient),
        ChangeNotifierProvider.value(value: appLock),
        ChangeNotifierProvider<P2pSyncEngine?>.value(value: p2pSyncEngine),
        Provider.value(value: sessions),
        Provider<FileTransferService>.value(value: files),
        Provider<MediaPicker>.value(value: media),
        Provider<ExternalOpener>.value(value: opener),
        Provider<IncomingShareSource>.value(value: incomingShares),
        Provider<ShareSender>.value(value: shareSender),
      ],
      child: Consumer2<LanguageController, ThemeController>(
        builder: (context, language, theme, _) => MaterialApp(
          navigatorKey: _navigatorKey,
          title: 'Transmitter',
          // Язык: выбранный в приложении или (null) как в системе — русский
          // или английский, для остальных языков английский. Тексты —
          // lib/l10n/*.arb.
          locale: language.locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          // Оформление: как в системе или выбранный пресет.
          theme: theme.light,
          darkTheme: theme.dark,
          themeMode: theme.mode,
          builder: (context, child) {
            final scale = context.watch<UiScaleController?>()?.scale ?? 1.0;
            return UiScaleWrapper(
              scale: scale,
              child: AppLockGate(
                controller: appLock,
                vaults: vaults,
                sessions: sessions,
                navigatorKey: _navigatorKey,
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: const IncomingShareListener(
            child: DeviceNamePrompt(child: VaultsScreen()),
          ),
        ),
      ),
    );
  }
}
