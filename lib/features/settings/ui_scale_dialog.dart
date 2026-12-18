import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/l10n.dart';
import '../../app/ui_scale_controller.dart';

/// Краткая подпись текущего масштаба для экрана настроек.
String uiScaleSummary(UiScaleController controller) => '${controller.percent}%';

/// Диалог настройки размера (масштаба) интерфейса.
Future<void> showUiScaleDialog(
  BuildContext context,
  UiScaleController controller,
) {
  return showDialog<void>(
    context: context,
    builder: (context) => ChangeNotifierProvider<UiScaleController>.value(
      value: controller,
      child: const _UiScaleDialog(),
    ),
  );
}

class _UiScaleDialog extends StatelessWidget {
  const _UiScaleDialog();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final controller = context.watch<UiScaleController>();

    return AlertDialog(
      title: Text(l.uiScaleTitle),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.uiScaleDescription,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '${controller.percent}%',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: l.uiScaleDecrease,
                  icon: const Icon(Icons.remove),
                  onPressed: controller.scale > UiScaleController.minScale + 0.001
                      ? controller.decrease
                      : null,
                ),
                Expanded(
                  child: Slider(
                    value: controller.scale,
                    min: UiScaleController.minScale,
                    max: UiScaleController.maxScale,
                    divisions: UiScaleController.divisions,
                    label: '${controller.percent}%',
                    onChanged: controller.setScale,
                  ),
                ),
                IconButton(
                  tooltip: l.uiScaleIncrease,
                  icon: const Icon(Icons.add),
                  onPressed: controller.scale < UiScaleController.maxScale - 0.001
                      ? controller.increase
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in UiScaleController.presets)
                  ChoiceChip(
                    label: Text('${(preset * 100).round()}%'),
                    selected: (controller.scale - preset).abs() < 0.001,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => controller.setScale(preset),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: controller.isDefault ? null : controller.reset,
          child: Text(l.uiScaleReset),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.closeAction),
        ),
      ],
    );
  }
}
