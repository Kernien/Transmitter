import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/cache_settings.dart';
import '../../app/app_lock_controller.dart';
import '../../app/feature_flags_controller.dart';
import '../../app/proxy_controller.dart';
import '../../app/l10n.dart';
import '../../app/language_controller.dart';
import '../../app/theme_controller.dart';
import '../../app/ui_scale_controller.dart';
import '../../core/device/device_identity.dart';
import '../../core/update/app_update_service.dart';
import '../cloud_connect/clouds_screen.dart';
import '../device/device_name_dialog.dart';
import '../app_lock/app_lock_settings_screen.dart';
import 'about_dialog.dart';
import 'features_dialog.dart';
import 'language_dialog.dart';
import 'proxy_dialog.dart';
import 'storage_dialog.dart';
import 'theme_dialog.dart';
import 'ui_scale_dialog.dart';

/// «Настройки»: устройство, облака, оформление, язык и место на устройстве.
Future<void> showSettingsSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _SettingsSheet(),
    );

class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = context.watch<ThemeController>().theme;
    final language = context.watch<LanguageController>().language;
    final cache = context.watch<CacheSettings>();
    final device = context.watch<DeviceIdentity>();
    final appLock = context.watch<AppLockController>();
    FeatureFlagsController? featureFlags;
    try {
      featureFlags = context.watch<FeatureFlagsController?>();
    } on ProviderNotFoundException {
      featureFlags = null;
    }
    ProxyController? proxy;
    try {
      proxy = context.watch<ProxyController?>();
    } on ProviderNotFoundException {
      proxy = null;
    }
    UiScaleController? uiScale;
    try {
      uiScale = context.watch<UiScaleController?>();
    } on ProviderNotFoundException {
      uiScale = null;
    }
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                l.settings,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: Text(l.deviceNameTitle),
              subtitle: Text(device.name),
              onTap: () => showDeviceNameDialog(context),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(l.clouds),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const CloudsScreen())),
            ),
            if (proxy != null && proxy.isAvailable)
              ListTile(
                leading: const Icon(Icons.vpn_key_outlined),
                title: Text(l.proxyTitle),
                subtitle: Text(proxySummary(l, proxy.config)),
                onTap: () => showProxyDialog(context),
              ),
            ListTile(
              leading: const Icon(Icons.lock_outline),
              title: Text(l.appLockTitle),
              subtitle: Text(
                appLock.isEnabled
                    ? l.appLockEnabledSubtitle
                    : l.appLockDisabledSubtitle,
              ),
              onTap: () => showAppLockSettings(context),
            ),
            ListTile(
              leading: const Icon(Icons.palette_outlined),
              title: Text(l.theme),
              subtitle: Text(themeName(l, theme)),
              onTap: () => showThemeDialog(context),
            ),
            if (uiScale != null)
              ListTile(
                leading: const Icon(Icons.zoom_in_outlined),
                title: Text(l.uiScaleTitle),
                subtitle: Text(uiScaleSummary(uiScale)),
                onTap: () => showUiScaleDialog(context, uiScale!),
              ),
            if (featureFlags != null)
              ListTile(
                leading: const Icon(Icons.tune_outlined),
                title: Text(l.advancedFeaturesTitle),
                subtitle: Text(featuresSummary(l, featureFlags)),
                onTap: () => showFeaturesDialog(context),
              ),
            ListTile(
              leading: const Icon(Icons.translate),
              title: Text(l.language),
              subtitle: Text(
                language == AppLanguage.system
                    ? l.languageSystem
                    : language.nativeName,
              ),
              onTap: () => showLanguageDialog(context),
            ),
            if (cache.isAvailable)
              ListTile(
                leading: const Icon(Icons.sd_storage_outlined),
                title: Text(l.storageTitle),
                subtitle: Text(
                  l.storageLimitValue(l.fileSize(cache.limitBytes)),
                ),
                onTap: () => showStorageDialog(context),
              ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(l.aboutAppTitle),
              subtitle: Text(l.appVersionLabel(AppUpdateService.defaultCurrentVersion)),
              onTap: () => showAboutAppDialog(context),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
