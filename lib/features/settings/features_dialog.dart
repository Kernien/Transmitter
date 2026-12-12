import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/feature_flags_controller.dart';
import '../../app/l10n.dart';

/// Краткая подпись для пункта «Дополнительные функции» в настройках.
String featuresSummary(AppLocalizations l, FeatureFlagsController controller) {
  final count = controller.enabledCount;
  final total = AppFeature.values.length;
  if (count == 0) return l.advancedFeaturesSubtitleNone;
  if (count == total) return l.advancedFeaturesSubtitleAll;
  return l.advancedFeaturesSubtitleCount(count, total);
}

/// Диалог управления продвинутыми модулями интерфейса.
Future<void> showFeaturesDialog(BuildContext context) {
  final controller = context.read<FeatureFlagsController>();
  return showDialog<void>(
    context: context,
    builder: (context) => ChangeNotifierProvider.value(
      value: controller,
      child: const _FeaturesDialog(),
    ),
  );
}

class _FeaturesDialog extends StatelessWidget {
  const _FeaturesDialog();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final controller = context.watch<FeatureFlagsController>();

    return AlertDialog(
      title: Text(l.advancedFeaturesTitle),
      contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Text(
                  l.advancedFeaturesDescription,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.account_tree_outlined),
                title: Text(l.featureSubVaultsTitle),
                subtitle: Text(l.featureSubVaultsSubtitle),
                value: controller.subVaults,
                onChanged: (v) => controller.setEnabled(AppFeature.subVaults, v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.create_new_folder_outlined),
                title: Text(l.featureFoldersTitle),
                subtitle: Text(l.featureFoldersSubtitle),
                value: controller.folders,
                onChanged: (v) => controller.setEnabled(AppFeature.folders, v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.label_outline),
                title: Text(l.featureTagsTitle),
                subtitle: Text(l.featureTagsSubtitle),
                value: controller.tags,
                onChanged: (v) => controller.setEnabled(AppFeature.tags, v),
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
