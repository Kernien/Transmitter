import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../app/l10n.dart';
import '../../../core/files/file_transfer_service.dart';
import '../../../core/files/image_editor.dart';
import '../../../domain/post.dart';
import '../feed_controller.dart';

/// Диалог предпросмотра группы фото перед отправкой: позволяет просмотреть
/// миниатюры, изменить порядок, повернуть, убрать лишние снимки, добрать ещё
/// фото и написать подпись. Возвращает `null` при отмене.
Future<AlbumPreviewResult?> showAlbumComposeDialog(
  BuildContext context, {
  required FeedController feed,
  required List<PickedFile> initialFiles,
  String initialCaption = '',
}) => showDialog<AlbumPreviewResult>(
  context: context,
  builder: (_) => _AlbumComposeDialog(
    feed: feed,
    initialFiles: initialFiles,
    initialCaption: initialCaption,
  ),
);

class _PreviewItem {
  _PreviewItem({required this.file, this.bytes});

  PickedFile file;
  Uint8List? bytes;
  bool loading = false;
  bool transforming = false;
}

class _AlbumComposeDialog extends StatefulWidget {
  const _AlbumComposeDialog({
    required this.feed,
    required this.initialFiles,
    required this.initialCaption,
  });

  final FeedController feed;
  final List<PickedFile> initialFiles;
  final String initialCaption;

  @override
  State<_AlbumComposeDialog> createState() => _AlbumComposeDialogState();
}

class _AlbumComposeDialogState extends State<_AlbumComposeDialog> {
  late final List<_PreviewItem> _items;
  late final TextEditingController _captionController;

  @override
  void initState() {
    super.initState();
    _captionController = TextEditingController(text: widget.initialCaption);
    _items = [
      for (final f in widget.initialFiles)
        _PreviewItem(file: f, bytes: f.hasBytesInMemory ? f.bytes : null),
    ];
    for (final item in _items) {
      if (item.bytes == null) _loadBytes(item);
    }
  }

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  Future<void> _loadBytes(_PreviewItem item) async {
    if (item.loading || item.bytes != null) return;
    item.loading = true;
    try {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in item.file.openRead()) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (!mounted) return;
      setState(() {
        item.bytes = bytes;
        item.file = PickedFile(
          name: item.file.name,
          bytes: bytes,
          mimeType: item.file.mimeType,
        );
      });
    } catch (_) {
      // Если не удалось прочитать предпросмотр — оставляем иконку-заглушку.
    } finally {
      item.loading = false;
    }
  }

  Future<void> _rotate(_PreviewItem item, ImageTransformKind kind) async {
    if (item.transforming) return;
    if (item.bytes == null) await _loadBytes(item);
    final raw = item.bytes;
    if (raw == null || !mounted) return;

    setState(() => item.transforming = true);
    try {
      final transformed = await compute(
        transformImageBytes,
        ImageTransformRequest(
          bytes: raw,
          fileName: item.file.name,
          kind: kind,
        ),
      );
      if (!mounted) return;
      if (transformed != null) {
        setState(() {
          item.bytes = transformed;
          item.file = PickedFile(
            name: item.file.name,
            bytes: transformed,
            mimeType: item.file.mimeType,
          );
        });
      }
    } finally {
      if (mounted) setState(() => item.transforming = false);
    }
  }

  Future<void> _addMore() async {
    final added = await widget.feed.pickAdditionalImages();
    if (!mounted || added.isEmpty) return;
    setState(() {
      for (final f in added) {
        final item = _PreviewItem(
          file: f,
          bytes: f.hasBytesInMemory ? f.bytes : null,
        );
        _items.add(item);
        if (item.bytes == null) _loadBytes(item);
      }
    });
  }

  void _move(int index, int delta) {
    final next = index + delta;
    if (next < 0 || next >= _items.length) return;
    setState(() {
      final item = _items.removeAt(index);
      _items.insert(next, item);
    });
  }

  void _remove(int index) {
    setState(() => _items.removeAt(index));
    if (_items.isEmpty) Navigator.of(context).pop();
  }

  void _submit() {
    if (_items.isEmpty || _items.any((it) => it.transforming)) return;
    Navigator.of(context).pop((
      files: [for (final it in _items) it.file],
      caption: _captionController.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final anyBusy = _items.any((it) => it.transforming);
    final albumCount = (_items.length / Post.maxAlbumSize).ceil();

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      title: Row(
        children: [
          Expanded(
            child: Text(
              l.albumPreviewTitle(_items.length),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: l.addPhotos,
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: anyBusy ? null : _addMore,
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_items.length > Post.maxAlbumSize)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  l.albumSplitHint(albumCount),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: GridView.builder(
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 165,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.9,
                  ),
                  itemCount: _items.length,
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (item.bytes != null)
                                    Image.memory(
                                      item.bytes!,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => const Center(
                                        child: Icon(Icons.image_outlined),
                                      ),
                                    )
                                  else
                                    const Center(
                                      child: SizedBox.square(
                                        dimension: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    left: 6,
                                    top: 6,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        '${index + 1}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    right: 4,
                                    top: 4,
                                    child: InkWell(
                                      onTap: item.transforming
                                          ? null
                                          : () => _remove(index),
                                      borderRadius: BorderRadius.circular(12),
                                      child: const DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: Colors.black54,
                                          shape: BoxShape.circle,
                                        ),
                                        child: Padding(
                                          padding: EdgeInsets.all(4),
                                          child: Icon(
                                            Icons.close,
                                            size: 16,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (item.transforming)
                                    const ColoredBox(
                                      color: Colors.black38,
                                      child: Center(
                                        child: SizedBox.square(
                                          dimension: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            ColoredBox(
                              color: theme.colorScheme.surfaceContainer,
                              child: Row(
                                children: [
                                  _MiniToolButton(
                                    icon: Icons.chevron_left,
                                    onPressed: index > 0 && !item.transforming
                                        ? () => _move(index, -1)
                                        : null,
                                  ),
                                  _MiniToolButton(
                                    tooltip: l.rotateLeft,
                                    icon: Icons.rotate_left,
                                    onPressed: item.transforming
                                        ? null
                                        : () => _rotate(
                                            item,
                                            ImageTransformKind.rotateLeft,
                                          ),
                                  ),
                                  _MiniToolButton(
                                    tooltip: l.rotateRight,
                                    icon: Icons.rotate_right,
                                    onPressed: item.transforming
                                        ? null
                                        : () => _rotate(
                                            item,
                                            ImageTransformKind.rotateRight,
                                          ),
                                  ),
                                  _MiniToolButton(
                                    icon: Icons.chevron_right,
                                    onPressed:
                                        index < _items.length - 1 &&
                                                !item.transforming
                                            ? () => _move(index, 1)
                                            : null,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _captionController,
              minLines: 1,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l.albumCaptionHint,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.send, size: 18),
          label: Text(l.sendCount(_items.length)),
          onPressed: anyBusy || _items.isEmpty ? null : _submit,
        ),
      ],
    );
  }
}

class _MiniToolButton extends StatelessWidget {
  const _MiniToolButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      onTap: onPressed,
      child: SizedBox(
        height: 28,
        child: Center(
          child: Icon(
            icon,
            size: 16,
            color: onPressed == null
                ? Theme.of(context).disabledColor
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
    return Expanded(
      child: tooltip != null ? Tooltip(message: tooltip!, child: button) : button,
    );
  }
}
