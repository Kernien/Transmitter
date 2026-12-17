import 'package:flutter/material.dart';

import '../../../app/l10n.dart';
import '../../../core/files/file_transfer_service.dart';

/// Диалог разрешения конфликта при сохранении папки на диск, когда целевой
/// файл уже существует. Возвращает выбранное действие (или `cancel`, если
/// диалог закрыт).
Future<FileConflictResolution> showFolderConflictDialog(
  BuildContext context,
  FileConflictInfo conflict,
) async {
  if (!context.mounted) {
    return const FileConflictResolution(FileConflictAction.cancel);
  }
  final result = await showDialog<FileConflictResolution>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FolderConflictDialog(conflict: conflict),
  );
  return result ?? const FileConflictResolution(FileConflictAction.cancel);
}

class _FolderConflictDialog extends StatefulWidget {
  const _FolderConflictDialog({required this.conflict});

  final FileConflictInfo conflict;

  @override
  State<_FolderConflictDialog> createState() => _FolderConflictDialogState();
}

class _FolderConflictDialogState extends State<_FolderConflictDialog> {
  bool _applyToAll = false;

  void _pick(FileConflictAction action) {
    Navigator.pop(
      context,
      FileConflictResolution(
        action,
        applyToAll: action != FileConflictAction.cancel && _applyToAll,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return AlertDialog(
      title: Text(l.fileConflictTitle),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.fileConflictMessage(widget.conflict.folderName)),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                widget.conflict.relativePath,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
            if (widget.conflict.remainingConflicts > 1) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: _applyToAll,
                onChanged: (v) => setState(() => _applyToAll = v ?? false),
                title: Text(
                  l.fileConflictApplyAll(widget.conflict.remainingConflicts),
                ),
              ),
            ],
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.end,
      actionsOverflowButtonSpacing: 8,
      actions: [
        TextButton(
          onPressed: () => _pick(FileConflictAction.cancel),
          child: Text(l.cancel),
        ),
        OutlinedButton(
          onPressed: () => _pick(FileConflictAction.skip),
          child: Text(l.fileConflictSkip),
        ),
        OutlinedButton(
          onPressed: () => _pick(FileConflictAction.rename),
          child: Text(l.fileConflictRename),
        ),
        FilledButton(
          onPressed: () => _pick(FileConflictAction.replace),
          child: Text(l.fileConflictReplace),
        ),
      ],
    );
  }
}
