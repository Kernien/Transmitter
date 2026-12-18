import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/l10n.dart';
import '../../core/files/image_editor.dart';
import '../../domain/post.dart';
import 'feed_controller.dart';
import 'widgets/folder_conflict_dialog.dart';

/// Просмотр и редактирование фото на весь экран (одиночных и альбомов):
/// увеличение, перелистывание свайпом/стрелками, поворот, отражение,
/// замена, добавление и удаление отдельных снимков.
class ImageViewerScreen extends StatefulWidget {
  const ImageViewerScreen({
    super.key,
    required this.feed,
    required this.post,
    this.initialIndex = 0,
  });

  final FeedController feed;
  final Post post;
  final int initialIndex;

  static Future<void> open(
    BuildContext context,
    FeedController feed,
    Post post, {
    int initialIndex = 0,
  }) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => ImageViewerScreen(
        feed: feed,
        post: post,
        initialIndex: initialIndex,
      ),
    ),
  );

  @override
  State<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends State<ImageViewerScreen> {
  late PageController _pageController;
  late int _index;
  bool _busy = false;
  late Post _latestPost;

  @override
  void initState() {
    super.initState();
    _latestPost = widget.feed.postById(widget.post.id) ?? widget.post;
    final count = _latestPost.allAttachments.length;
    _index = count == 0 ? 0 : widget.initialIndex.clamp(0, count - 1);
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Post get _currentPost =>
      widget.feed.postById(widget.post.id) ?? _latestPost;

  bool get _canEdit =>
      !widget.feed.isReadOnly &&
      widget.feed.postById(widget.post.id) != null &&
      !widget.post.id.startsWith('pending_');

  void _goToPage(int next, int count) {
    if (next < 0 || next >= count) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _transform(Post post, Attachment att, ImageTransformKind kind) async {
    if (_busy) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.transformPhoto(post, att, kind);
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

  Future<void> _replace(Post post, Attachment att) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.pickAndReplacePhoto(post, att);
      if (updated != null) _latestPost = updated;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPhotos(Post post) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.feed.pickAndAddAlbumPhotos(post);
      if (updated != null && mounted) {
        _latestPost = updated;
        final lastIdx = updated.allAttachments.length - 1;
        setState(() => _index = lastIdx);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pageController.hasClients) {
            _pageController.jumpToPage(lastIdx);
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Post post, Attachment att) async {
    if (_busy) return;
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
      final nextIdx = _index.clamp(0, updated.allAttachments.length - 1);
      setState(() => _index = nextIdx);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(nextIdx);
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    return AnimatedBuilder(
      animation: widget.feed,
      builder: (context, _) {
        final post = _currentPost;
        final attachments = post.allAttachments;
        if (attachments.isEmpty) {
          return const Scaffold(backgroundColor: Colors.black);
        }
        final safeIndex = _index.clamp(0, attachments.length - 1);
        final attachment = attachments[safeIndex];
        final isAlbum = attachments.length > 1;
        final canEdit = _canEdit;

        return Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent && isAlbum) {
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                _goToPage(safeIndex - 1, attachments.length);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                _goToPage(safeIndex + 1, attachments.length);
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(
                isAlbum
                    ? '${safeIndex + 1} / ${attachments.length}'
                    : attachment.fileName,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                if (widget.feed.canOpenExternally)
                  IconButton(
                    tooltip: l.openWith,
                    icon: const Icon(Icons.open_in_new),
                    onPressed: _busy
                        ? null
                        : () => widget.feed.openAttachmentExternally(attachment),
                  ),
                if (widget.feed.canShare && !isAlbum)
                  IconButton(
                    tooltip: l.share,
                    icon: const Icon(Icons.share),
                    onPressed: _busy ? null : () => widget.feed.sharePost(post),
                  ),
                if (isAlbum)
                  IconButton(
                    tooltip: l.saveAllPhotos,
                    icon: const Icon(Icons.download_for_offline_outlined),
                    onPressed: _busy
                        ? null
                        : () async {
                            if (await widget.feed.saveAllAlbumPhotos(
                              post,
                              folderName: l.albumFolderDefaultName,
                              onConflict: (info) =>
                                  showFolderConflictDialog(context, info),
                            )) {
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    l.savedFolder(l.albumFolderDefaultName),
                                  ),
                                ),
                              );
                            }
                          },
                  ),
                IconButton(
                  tooltip: l.save,
                  icon: const Icon(Icons.download),
                  onPressed: _busy
                      ? null
                      : () async {
                          final ok = isAlbum
                              ? await widget.feed.saveSingleAttachment(attachment)
                              : await widget.feed.saveAttachment(post);
                          if (ok) {
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(l.savedFile(attachment.fileName)),
                              ),
                            );
                          }
                        },
                ),
              ],
            ),
            body: Stack(
              children: [
                PageView.builder(
                  controller: _pageController,
                  itemCount: attachments.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (context, i) => _PhotoPage(
                    key: ValueKey(attachments[i].id),
                    feed: widget.feed,
                    attachment: attachments[i],
                  ),
                ),
                if (isAlbum && safeIndex > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: IconButton.filledTonal(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.chevron_left, size: 28),
                        onPressed: () =>
                            _goToPage(safeIndex - 1, attachments.length),
                      ),
                    ),
                  ),
                if (isAlbum && safeIndex < attachments.length - 1)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: IconButton.filledTonal(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.chevron_right, size: 28),
                        onPressed: () =>
                            _goToPage(safeIndex + 1, attachments.length),
                      ),
                    ),
                  ),
                if (_busy)
                  const ColoredBox(
                    color: Colors.black45,
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
            bottomNavigationBar: canEdit
                ? ColoredBox(
                    color: Colors.black87,
                    child: SafeArea(
                      top: false,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: l.rotateLeft,
                                color: Colors.white,
                                icon: const Icon(Icons.rotate_left),
                                onPressed: _busy
                                    ? null
                                    : () => _transform(
                                        post,
                                        attachment,
                                        ImageTransformKind.rotateLeft,
                                      ),
                              ),
                              IconButton(
                                tooltip: l.rotateRight,
                                color: Colors.white,
                                icon: const Icon(Icons.rotate_right),
                                onPressed: _busy
                                    ? null
                                    : () => _transform(
                                        post,
                                        attachment,
                                        ImageTransformKind.rotateRight,
                                      ),
                              ),
                              IconButton(
                                tooltip: l.flipHorizontal,
                                color: Colors.white,
                                icon: const Icon(Icons.flip),
                                onPressed: _busy
                                    ? null
                                    : () => _transform(
                                        post,
                                        attachment,
                                        ImageTransformKind.flipHorizontal,
                                      ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: l.replacePhoto,
                                color: Colors.white,
                                icon: const Icon(Icons.find_replace_outlined),
                                onPressed: _busy
                                    ? null
                                    : () => _replace(post, attachment),
                              ),
                              if (attachments.length < Post.maxAlbumSize)
                                IconButton(
                                  tooltip: l.addPhotos,
                                  color: Colors.white,
                                  icon: const Icon(
                                    Icons.add_photo_alternate_outlined,
                                  ),
                                  onPressed: _busy
                                      ? null
                                      : () => _addPhotos(post),
                                ),
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: l.deletePhoto,
                                color: Colors.redAccent,
                                icon: const Icon(Icons.delete_outline),
                                onPressed: _busy
                                    ? null
                                    : () => _delete(post, attachment),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }
}

class _PhotoPage extends StatelessWidget {
  const _PhotoPage({super.key, required this.feed, required this.attachment});

  final FeedController feed;
  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FutureBuilder(
      future: feed.previews.load(attachment),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (snapshot.hasError) {
          return Center(
            child: Text(
              l.describeError(snapshot.error!),
              style: const TextStyle(color: Colors.white),
            ),
          );
        }
        if (bytes == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return InteractiveViewer(
          maxScale: 8,
          child: Center(
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Text(
                l.imageUnsupported,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        );
      },
    );
  }
}
