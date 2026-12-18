import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/app_lock_controller.dart';
import 'package:transmitter/app/cache_settings.dart';
import 'package:transmitter/app/language_controller.dart';
import 'package:transmitter/app/theme_controller.dart';
import 'package:transmitter/app/ui_scale_controller.dart';
import 'package:transmitter/core/device/device_identity.dart';
import 'package:transmitter/core/persistence/blob_cache.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/features/settings/settings_sheet.dart';
import 'package:transmitter/l10n/app_localizations.dart';

void main() {
  test('по умолчанию масштаб 100%', () async {
    final controller = UiScaleController(InMemoryKeyValueStore());
    await controller.load();
    expect(controller.scale, 1.0);
    expect(controller.percent, 100);
    expect(controller.isDefault, isTrue);
  });

  test('выбор масштаба нормализуется, сохраняется и переживает перезапуск', () async {
    final store = InMemoryKeyValueStore();
    final controller = UiScaleController(store);
    await controller.load();

    await controller.setScale(1.16); // округлится до 1.15
    expect(controller.percent, 115);

    await controller.setScale(2.5); // ограничится 1.4
    expect(controller.percent, 140);

    await controller.setScale(0.2); // ограничится 0.8
    expect(controller.percent, 80);

    await controller.setScale(1.25);
    final reloaded = UiScaleController(store);
    await reloaded.load();
    expect(reloaded.percent, 125);
    expect(reloaded.isDefault, isFalse);
  });

  test('повреждённая запись в хранилище оставляет 100%', () async {
    final store = InMemoryKeyValueStore();
    await store.write('ui_scale', 'not-a-number');
    final controller = UiScaleController(store);
    await controller.load();
    expect(controller.percent, 100);
  });

  test('increase, decrease и reset работают с шагом 5%', () async {
    final controller = UiScaleController(InMemoryKeyValueStore());
    await controller.increase();
    expect(controller.percent, 105);
    await controller.decrease();
    await controller.decrease();
    expect(controller.percent, 95);
    await controller.reset();
    expect(controller.percent, 100);
  });

  testWidgets('UiScaleWrapper пересчитывает MediaQuery.size и devicePixelRatio', (
    tester,
  ) async {
    Size? innerSize;
    double? innerDpr;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(1000, 800), devicePixelRatio: 2.0),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: UiScaleWrapper(
            scale: 1.25,
            child: Builder(
              builder: (context) {
                final mq = MediaQuery.of(context);
                innerSize = mq.size;
                innerDpr = mq.devicePixelRatio;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );

    expect(innerSize, const Size(800, 640));
    expect(innerDpr, closeTo(2.5, 0.001));
  });

  testWidgets('«Настройки» → «Размер интерфейса» → пресет и сброс', (
    tester,
  ) async {
    final store = InMemoryKeyValueStore();
    final uiScale = UiScaleController(store);
    await uiScale.load();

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
          ChangeNotifierProvider<UiScaleController?>.value(value: uiScale),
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
    expect(find.text('Размер интерфейса'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);

    await tester.tap(find.text('Размер интерфейса'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ChoiceChip, '115%'));
    await tester.pumpAndSettle();
    expect(uiScale.percent, 115);

    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(uiScale.percent, 100);
  });
}

class _TestDeviceNameSuggester implements DeviceNameSuggester {
  @override
  Future<String> suggest() async => 'Test device';
}
