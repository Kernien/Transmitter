import 'package:flutter/material.dart';

import '../../app/l10n.dart';
import '../../app/widgets/content_width.dart';
import '../../core/files/image_editor.dart';
import '../../domain/post.dart';
import 'feed_controller.dart';
import 'image_viewer_screen.dart';

/// Экран редактирования альбома после отправки: изменение подписи, порядка
/// фотографий (перетаскиванием), поворот, отражение, замена, добавление и удаление.
class AlbumEditorScreen extends StatefulWidget {
  const AlbumEditorScreen({
    super.key,
    required this.feed,
    required this.post,
  });

  final FeedController feed;
  final Post post;

  static Future<void> open(
    BuildContext context,
    FeedController feed,
    Post post,
  ) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => AlbumEditorScreen(feed: feed, post: post),
    ),
  );

  @override
  State<AlbumEditorScreen> createState() => _AlbumEditorScreenState();
}

class _AlbumEditorScreenState extends State<AlbumEditorScreen> {
  late final TextEditingController _captionController;
  late Post _latestPost;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _latestPost = widget.feed.postById(widget.post.id) ?? widget.post;
    _captionController = TextEditingController(text: _latestPost.text);
  }

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  Post get _currentPost =>
      widget.feed.postById(widget.post.id) ?? _latestPost;

  Future<void> _saveCaption() async {
    final post = _currentPost;
    final trimmed = _captionController.text.trim();
    if (_busy || trimmed == post.text) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.updateAlbum(post, text: trimmed);
      if (updated != null) _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    if (_busy) return;
    final post = _currentPost;
    final list = List<Attachment>.from(post.allAttachments);
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex == newIndex || oldIndex < 0 || newIndex < 0) return;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);

    setState(() => _busy = true);
    try {
      final updated = await widget.feed.updateAlbum(post, attachments: list);
      if (updated != null) _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _transform(Attachment att, ImageTransformKind kind) async {
    if (_busy) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.transformPhoto(_currentPost, att, kind);
      if (!mounted) return;
      if (updated != null) {
        _latestPost = updated;
      } else {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              widget.feed.error != null
                  ? l.describeError(widget.feed.error!)
                  : l.photoTransformFailed,
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _replace(Attachment att) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.pickAndReplacePhoto(_currentPost, att);
      if (updated != null) _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPhotos() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.pickAndAddAlbumPhotos(_currentPost);
      if (updated != null) _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Attachment att) async {
    if (_busy) return;
    final post = _currentPost;
    final l = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.deletePhoto),
        content: Text(post.isAlbum ? l.deletePhotoConfirm : l.deleteFileTitle),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final updated = await widget.feed.removePhoto(post, att);
      if (!mounted) return;
      if (updated == null || updated.allAttachments.isEmpty) {
        Navigator.of(context).pop();
        return;
      }
      _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: widget.feed,
      builder: (context, _) {
        final post = _currentPost;
        final attachments = post.allAttachments;
        final captionDirty = _captionController.text.trim() != post.text;

        return Scaffold(
          appBar: AppBar(
            title: Text(l.editAlbum),
            actions: [
              if (attachments.length < Post.maxAlbumSize)
                IconButton(
                  tooltip: l.addPhotos,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: _busy ? null : _addPhotos,
                ),
              if (captionDirty)
                TextButton(
                  onPressed: _busy ? null : _saveCaption,
                  child: Text(l.save),
                ),
            ],
          ),
          body: Stack(
            children: [
              ContentWidth(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: TextField(
                        controller: _captionController,
                        enabled: !_busy,
                        minLines: 1,
                        maxLines: 3,
                        decoration: InputDecoration(
                          labelText: l.albumCaptionHint,
                          border: const OutlineInputBorder(),
                          suffixIcon: captionDirty
                              ? IconButton(
                                  tooltip: l.save,
                                  icon: const Icon(Icons.check),
                                  onPressed: _busy ? null : _saveCaption,
                                )
                              : null,
                        ),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _saveCaption(),
                      ),
                    ),
                    if (attachments.length > 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          l.albumReorderHint,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Expanded(
                      child: ReorderableListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                        itemCount: attachments.length,
                        onReorder: _reorder,
                        itemBuilder: (context, index) {
                          final att = attachments[index];
                          return Card(
                            key: ValueKey(att.id),
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Row(
                                children: [
                                  GestureDetector(
                                    onTap: _busy
                                        ? null
                                        : () => ImageViewerScreen.open(
                                            context,
                                            widget.feed,
                                            post,
                                            initialIndex: index,
                                          ),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: SizedBox(
                                        width: 64,
                                        height: 64,
                                        child: _EditorThumb(
                                          key: ValueKey('thumb_${att.id}'),
                                          feed: widget.feed,
                                          attachment: att,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          att.fileName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium,
                                        ),
                                        Text(
                                          l.fileSize(att.size),
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                        Wrap(
                                          spacing: 0,
                                          children: [
                                            IconButton(
                                              tooltip: l.rotateLeft,
                                              iconSize: 20,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(
                                                Icons.rotate_left,
                                              ),
                                              onPressed: _busy
                                                  ? null
                                                  : () => _transform(
                                                      att,
                                                      ImageTransformKind
                                                          .rotateLeft,
                                                    ),
                                            ),
                                            IconButton(
                                              tooltip: l.rotateRight,
                                              iconSize: 20,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(
                                                Icons.rotate_right,
                                              ),
                                              onPressed: _busy
                                                  ? null
                                                  : () => _transform(
                                                      att,
                                                      ImageTransformKind
                                                          .rotateRight,
                                                    ),
                                            ),
                                            IconButton(
                                              tooltip: l.flipHorizontal,
                                              iconSize: 20,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(Icons.flip),
                                              onPressed: _busy
                                                  ? null
                                                  : () => _transform(
                                                      att,
                                                      ImageTransformKind
                                                          .flipHorizontal,
                                                    ),
                                            ),
                                            IconButton(
                                              tooltip: l.replacePhoto,
                                              iconSize: 20,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const Icon(
                                                Icons.find_replace_outlined,
                                              ),
                                              onPressed: _busy
                                                  ? null
                                                  : () => _replace(att),
                                            ),
                                            IconButton(
                                              tooltip: l.deletePhoto,
                                              iconSize: 20,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              color: theme.colorScheme.error,
                                              icon: const Icon(
                                                Icons.delete_outline,
                                              ),
                                              onPressed: _busy
                                                  ? null
                                                  : () => _delete(att),
                                            ),
                                          ],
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
                  ],
                ),
              ),
              if (_busy)
                const ColoredBox(
                  color: Colors.black26,
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _EditorThumb extends StatelessWidget {
  const _EditorThumb({
    super.key,
    required this.feed,
    required this.attachment,
  });

  final FeedController feed;
  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final cached = feed.previews.peek(attachment);
    if (cached != null) {
      return Image.memory(cached, fit: BoxFit.cover);
    }
    return FutureBuilder(
      future: feed.previews.load(attachment),
      builder: (context, snapshot) {
        final bytes = feed.previews.peek(attachment);
        if (bytes != null) {
          return Image.memory(bytes, fit: BoxFit.cover);
        }
        return ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Center(child: Icon(Icons.image_outlined, size: 22)),
        );
      },
    );
  }
}
