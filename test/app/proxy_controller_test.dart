import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/app_lock_controller.dart';
import 'package:transmitter/app/cache_settings.dart';
import 'package:transmitter/app/language_controller.dart';
import 'package:transmitter/app/proxy_controller.dart';
import 'package:transmitter/app/theme_controller.dart';
import 'package:transmitter/core/device/device_identity.dart';
import 'package:transmitter/core/network/proxy_config.dart';
import 'package:transmitter/core/persistence/blob_cache.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/features/settings/settings_sheet.dart';
import 'package:transmitter/l10n/app_localizations.dart';

void main() {
  test('настройки прокси сохраняются, вызывают onChanged и переживают перезапуск', () async {
    final store = InMemoryKeyValueStore();
    final applied = <ProxyConfig>[];
    final controller = ProxyController(store, onChanged: applied.add);
    await controller.load();
    expect(controller.config, ProxyConfig.none);
    expect(applied.last, ProxyConfig.none);

    const socks = ProxyConfig(
      type: ProxyType.socks5,
      host: '127.0.0.1',
      port: 1080,
      username: 'u',
      password: 'p',
    );
    await controller.save(socks);
    expect(controller.config, socks);
    expect(applied.last, socks);

    final reloaded = ProxyController(store);
    await reloaded.load();
    expect(reloaded.config, socks);

    await controller.save(ProxyConfig.none);
    final cleared = ProxyController(store);
    await cleared.load();
    expect(cleared.config, ProxyConfig.none);
  });

  test('повреждённая запись в хранилище сбрасывает прокси в none', () async {
    final store = InMemoryKeyValueStore();
    await store.write('ui_proxy_config', 'not-json');
    final controller = ProxyController(store);
    await controller.load();
    expect(controller.config, ProxyConfig.none);
  });

  testWidgets('«Настройки» → «Прокси-сервер» → валидация и сохранение SOCKS5', (
    tester,
  ) async {
    final store = InMemoryKeyValueStore();
    final proxy = ProxyController(store, isAvailable: true);
    await proxy.load();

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
          ChangeNotifierProvider<ProxyController?>.value(value: proxy),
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

    expect(find.text('Прокси-сервер'), findsOneWidget);
    expect(find.text('Не используется'), findsOneWidget);

    await tester.tap(find.text('Прокси-сервер'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('SOCKS5'));
    await tester.pumpAndSettle();

    // Пустой хост — ошибка валидации.
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Укажите адрес прокси-сервера'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Хост (IP или домен)'),
      '127.0.0.1',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Порт'),
      '99999',
    );
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Порт должен быть числом от 1 до 65535'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Порт'),
      '1080',
    );
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(proxy.config.type, ProxyType.socks5);
    expect(proxy.config.host, '127.0.0.1');
    expect(proxy.config.port, 1080);
    expect(find.text('SOCKS5 · 127.0.0.1:1080'), findsOneWidget);
  });
}

class _TestDeviceNameSuggester implements DeviceNameSuggester {
  @override
  Future<String> suggest() async => 'Test device';
}
