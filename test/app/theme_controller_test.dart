import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/app/cache_settings.dart';
import 'package:transmitter/app/app_lock_controller.dart';
import 'package:transmitter/app/language_controller.dart';
import 'package:transmitter/app/theme_controller.dart';
import 'package:transmitter/core/device/device_identity.dart';
import 'package:transmitter/core/persistence/blob_cache.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/features/settings/settings_sheet.dart';
import 'package:transmitter/features/settings/theme_dialog.dart';
import 'package:transmitter/l10n/app_localizations.dart';

void main() {
  test('зоны окна различаются по тону: шапка, карточки и фон не сливаются', () {
    for (final theme in AppTheme.values) {
      for (final b in Brightness.values) {
        final data = theme.data(b);
        final scheme = data.colorScheme;
        expect(
          data.appBarTheme.backgroundColor,
          isNot(scheme.surface),
          reason: '${theme.name}/$b: шапка совпала с фоном ленты',
        );
        expect(
          data.cardTheme.color,
          isNot(scheme.surface),
          reason: '${theme.name}/$b: карточка совпала с фоном ленты',
        );
        expect(
          scheme.surfaceContainerLow,
          isNot(scheme.surface),
          reason: '${theme.name}/$b: боковая панель совпала с лентой',
        );
      }
    }
  });

  test('выбор оформления сохраняется на устройстве', () async {
    final store = InMemoryKeyValueStore();
    final controller = ThemeController(store);
    await controller.load();
    expect(controller.theme, AppTheme.system);
    expect(controller.mode, ThemeMode.system);

    await controller.select(AppTheme.forest);
    final reloaded = ThemeController(store);
    await reloaded.load();
    expect(reloaded.theme, AppTheme.forest);
    expect(reloaded.mode, ThemeMode.dark);
  });

  test('пресеты: светлые, тёмные и чёрная «Ночь»', () {
    expect(AppTheme.light.data(Brightness.dark).brightness, Brightness.light);
    expect(AppTheme.dark.data(Brightness.light).brightness, Brightness.dark);
    expect(AppTheme.ocean.data(Brightness.dark).brightness, Brightness.light);
    expect(
      AppTheme.night.data(Brightness.light).colorScheme.surface,
      Colors.black,
    );
    // «Как в системе» — по настройке устройства.
    expect(AppTheme.system.data(Brightness.dark).brightness, Brightness.dark);
    // Пресеты различаются основным цветом.
    final primaries = {
      for (final t in AppTheme.values.where((t) => t != AppTheme.system))
        t.data(Brightness.light).colorScheme.primary,
    };
    expect(primaries.length, greaterThanOrEqualTo(5));
  });

  test('темы редакторов: родные фон и акцент, всегда тёмные', () {
    final dracula = AppTheme.dracula.data(Brightness.light).colorScheme;
    expect(dracula.brightness, Brightness.dark);
    expect(dracula.surface, const Color(0xFF282A36));
    expect(dracula.primary, const Color(0xFFBD93F9));
    expect(dracula.onSurface, const Color(0xFFF8F8F2));

    final palettes = [
      for (final t in AppTheme.values)
        if (t.palette != null) t,
    ];
    expect(palettes, hasLength(19));
    for (final t in palettes) {
      expect(t.brightness, Brightness.dark, reason: t.name);
      final scheme = t.data(Brightness.light).colorScheme;
      // Текст и кнопки читаются на фоне (контраст не меньше 4.5:1).
      expect(_contrast(scheme.onSurface, scheme.surface), greaterThan(4.5));
      expect(_contrast(scheme.onPrimary, scheme.primary), greaterThan(4.5));
    }
    // Фоны у всех тем разные.
    expect({
      for (final t in palettes) t.data(Brightness.dark).colorScheme.surface,
    }, hasLength(19));

    final viceCity = AppTheme.viceCity.data(Brightness.light).colorScheme;
    expect(viceCity.primary, const Color(0xFFFF5C8D));
    expect(viceCity.secondary, const Color(0xFF00F0FF));
    expect(viceCity.surface, const Color(0xFF1D1739));

    expect(
      AppTheme.dawnOfWar4.data(Brightness.light).colorScheme.primary,
      const Color(0xFFE2B44B),
    );
    expect(
      AppTheme.spaceMarines.data(Brightness.light).colorScheme.primary,
      const Color(0xFFE05263),
    );
    expect(
      AppTheme.orks.data(Brightness.light).colorScheme.primary,
      const Color(0xFF7EC850),
    );
    expect(
      AppTheme.necrons.data(Brightness.light).colorScheme.primary,
      const Color(0xFF39E682),
    );
    expect(
      AppTheme.adeptusMechanicus.data(Brightness.light).colorScheme.primary,
      const Color(0xFFEA5B44),
    );
    final blackBook = AppTheme.blackBook.data(Brightness.light).colorScheme;
    expect(blackBook.primary, const Color(0xFFEBE8DE));
    expect(blackBook.surface, const Color(0xFF181816));
    expect(blackBook.secondary, const Color(0xFFD14B3F));
  });

  testWidgets('«Настройки» → «Оформление» → пресет', (tester) async {
    final store = InMemoryKeyValueStore();
    final theme = ThemeController(store);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: theme),
          ChangeNotifierProvider(create: (_) => LanguageController(store)),
          ChangeNotifierProvider(create: (_) => AppLockController(store)),
          ChangeNotifierProvider(
            create: (_) => DeviceIdentity(store, _TestDeviceNameSuggester()),
          ),
          ChangeNotifierProvider(
            create: (_) => CacheSettings(const NoBlobCache(), store),
          ),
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
    expect(find.text('Оформление'), findsOneWidget);
    expect(find.text('Язык'), findsWidgets);
    // В вебе (кеша на диске нет) пункта «Место на устройстве» нет.
    expect(find.text('Место на устройстве'), findsNothing);

    await tester.tap(find.text('Оформление'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Night (black)'));
    await tester.pumpAndSettle();
    expect(theme.theme, AppTheme.night);
  });

  test('названия всех тем всегда на английском даже при русской локали', () {
    final ru = lookupAppLocalizations(const Locale('ru'));
    final en = lookupAppLocalizations(const Locale('en'));
    for (final t in AppTheme.values) {
      expect(themeName(ru, t), themeName(en, t), reason: t.name);
      expect(
        RegExp(r'[А-Яа-яЁё]').hasMatch(themeName(ru, t)),
        isFalse,
        reason: '${t.name}: ${themeName(ru, t)}',
      );
    }
  });
}

class _TestDeviceNameSuggester implements DeviceNameSuggester {
  @override
  Future<String> suggest() async => 'Test device';
}

/// Контраст двух цветов по WCAG.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}
