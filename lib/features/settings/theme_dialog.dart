import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/l10n.dart';
import '../../app/theme_controller.dart';

final AppLocalizations _enThemeL10n = lookupAppLocalizations(
  const Locale('en'),
);

/// Название пресета оформления — всегда на английском, независимо от языка
/// интерфейса и платформы (приложение или веб-версия).
String themeName(AppLocalizations l, AppTheme theme) => switch (theme) {
  AppTheme.system => _enThemeL10n.themeSystem,
  AppTheme.light => _enThemeL10n.themeLight,
  AppTheme.dark => _enThemeL10n.themeDark,
  AppTheme.ocean => _enThemeL10n.themeOcean,
  AppTheme.forest => _enThemeL10n.themeForest,
  AppTheme.sunset => _enThemeL10n.themeSunset,
  AppTheme.night => _enThemeL10n.themeNight,
  AppTheme.dracula => _enThemeL10n.themeDracula,
  AppTheme.nord => _enThemeL10n.themeNord,
  AppTheme.oneDark => _enThemeL10n.themeOneDark,
  AppTheme.solarized => _enThemeL10n.themeSolarized,
  AppTheme.gruvbox => _enThemeL10n.themeGruvbox,
  AppTheme.catppuccin => _enThemeL10n.themeCatppuccin,
  AppTheme.tokyoNight => _enThemeL10n.themeTokyoNight,
  AppTheme.monokai => _enThemeL10n.themeMonokai,
  AppTheme.githubDark => _enThemeL10n.themeGithubDark,
  AppTheme.rosePine => _enThemeL10n.themeRosePine,
  AppTheme.ayuMirage => _enThemeL10n.themeAyuMirage,
  AppTheme.everforest => _enThemeL10n.themeEverforest,
  AppTheme.viceCity => _enThemeL10n.themeViceCity,
  AppTheme.dawnOfWar4 => _enThemeL10n.themeDawnOfWar4,
  AppTheme.spaceMarines => _enThemeL10n.themeSpaceMarines,
  AppTheme.orks => _enThemeL10n.themeOrks,
  AppTheme.necrons => _enThemeL10n.themeNecrons,
  AppTheme.adeptusMechanicus => _enThemeL10n.themeAdeptusMechanicus,
  AppTheme.blackBook => _enThemeL10n.themeBlackBook,
};

/// Выбор оформления: как в системе или один из пресетов (с образцом цвета).
Future<void> showThemeDialog(BuildContext context) {
  final controller = context.read<ThemeController>();
  return showDialog<void>(
    context: context,
    builder: (context) => ChangeNotifierProvider.value(
      value: controller,
      child: const _ThemeDialog(),
    ),
  );
}

class _ThemeDialog extends StatelessWidget {
  const _ThemeDialog();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final controller = context.watch<ThemeController>();
    final platform = MediaQuery.platformBrightnessOf(context);
    return AlertDialog(
      title: Text(l.theme),
      contentPadding: const EdgeInsets.symmetric(vertical: 12),
      content: SingleChildScrollView(
        child: RadioGroup<AppTheme>(
          groupValue: controller.theme,
          onChanged: (theme) {
            if (theme != null) controller.select(theme);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final theme in AppTheme.values)
                RadioListTile<AppTheme>(
                  value: theme,
                  title: Text(themeName(l, theme)),
                  secondary: _Swatch(theme.data(platform)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.closeAction),
        ),
      ],
    );
  }
}

/// Образец: фон пресета и его основной цвет.
class _Swatch extends StatelessWidget {
  const _Swatch(this.theme);

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: scheme.surface,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.outlineVariant),
      ),
      alignment: Alignment.center,
      child: CircleAvatar(radius: 9, backgroundColor: scheme.primary),
    );
  }
}
