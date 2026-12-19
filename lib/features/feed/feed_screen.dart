import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/app_config.dart';
import '../../app/app_lock_controller.dart';
import '../../app/feature_flags_controller.dart';
import '../../app/l10n.dart';
import '../../app/vault_session_factory.dart';
import '../../app/widgets/content_width.dart';
import '../../app/widgets/context_menu_region.dart';
import '../../app/widgets/empty_state_view.dart';
import '../../app/widgets/horizontal_wheel_scroll.dart';
import '../../core/files/external_opener.dart';
import '../../core/files/file_transfer_service.dart';
import '../../core/files/media_picker.dart';
import '../../core/p2p/p2p_sync_engine.dart';
import '../../core/share/outgoing_share.dart';
import '../../core/storage/cloud_provider_id.dart';
import '../../core/vault/reader_key.dart';
import '../../core/vault/vault_key.dart';
import '../../data/post_repository.dart';
import '../../data/public_board_repository.dart';
import '../../data/sub_vault_store.dart';
import '../../domain/post.dart';
import '../vaults/manage_tags_dialog.dart';
import '../vaults/sub_vaults_screen.dart';
import '../vaults/vault_icon.dart';
import '../vaults/vaults_controller.dart';
import '../vaults/vaults_screen.dart' show kWideScreenBreakpoint;
import 'feed_controller.dart';
import 'folder_viewer_screen.dart';
import 'image_viewer_screen.dart';
import 'media_player_screen.dart';
import 'selection_exporter.dart';
import 'text_viewer_screen.dart';
import 'widgets/album_compose_dialog.dart';
import 'widgets/compose_bar.dart';
import 'widgets/folder_conflict_dialog.dart';
import 'widgets/post_tile.dart';

enum _ViewMode { feed, files }

/// Лента постов одной базы или публичной доски.
class FeedScreen extends StatefulWidget {
  /// База владельца: всё можно.
  FeedScreen.vault(
    VaultKey vault, {
    super.key,
    this.embedded = false,
    this.parentPath = const [],
  }) : label = vault.label,
       pollInterval = AppConfig.pollInterval,
       liveLabel = null,
       onOwnerLabel = null,
       boardKey = vault,
       _open = ((sessions) => sessions.open(vault));

  /// Публичная доска у читателя: только чтение, без входа в облако.
  ///
  /// [liveLabel] — текущее название доски (оно может смениться, пока лента
  /// открыта), [onOwnerLabel] — владелец прислал новое название.
  FeedScreen.board(
    ReaderKey board, {
    super.key,
    this.liveLabel,
    this.onOwnerLabel,
    this.embedded = false,
  }) : parentPath = const [],
       label = board.label,
       pollInterval = AppConfig.boardPollInterval,
       boardKey = board,
       _open = ((sessions) async => sessions.openAsReader(board));

  final List<String> parentPath;
  final String label;
  final String Function(BuildContext context)? liveLabel;
  final void Function(String ownerLabel)? onOwnerLabel;
  final Duration pollInterval;
  final Object? boardKey;

  /// Встроена ли лента в правую панель широкого экрана (без кнопки «Назад»).
  final bool embedded;
  final Future<PostRepository> Function(VaultSessionFactory) _open;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  late final Future<PostRepository> _repository = widget._open(
    context.read<VaultSessionFactory>(),
  );
  bool _poppingOnResize = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Если лента была открыта отдельным экраном в узком окне, а затем окно
    // растянули до двухпанельного режима, закрываем этот маршрут, чтобы
    // показать обе панели (список досок слева + эту же ленту справа).
    if (widget.parentPath.isEmpty &&
        !widget.embedded &&
        !_poppingOnResize &&
        MediaQuery.sizeOf(context).width >= kWideScreenBreakpoint) {
      _poppingOnResize = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (ModalRoute.of(context)?.isCurrent == true &&
            Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        } else {
          _poppingOnResize = false;
        }
      });
    }
  }

  String get _title {
    final label = widget.liveLabel?.call(context) ?? widget.label;
    return label.isEmpty ? context.l10n.vaultFallbackTitle : label;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final exportTexts = ExportTexts(
      textFileName: l.exportTextFileName,
      fileNote: l.exportFileNote,
    );
    return FutureBuilder<PostRepository>(
      future: _repository,
      builder: (context, snapshot) {
        final repository = snapshot.data;
        if (repository == null) {
          return Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: !widget.embedded,
              title: Text(_title),
            ),
            body: Center(
              child: snapshot.hasError
                  ? Text(
                      context.l10n.openVaultFailed(
                        context.l10n.describeError(snapshot.error!),
                      ),
                    )
                  : const CircularProgressIndicator(),
            ),
          );
        }
        return ChangeNotifierProvider(
          create: (context) {
            final vaults = context.read<VaultsController?>();
            final feed = FeedController(
              repository,
              files: context.read<FileTransferService>(),
              media: context.read<MediaPicker>(),
              opener: context.read<ExternalOpener>(),
              share: context.read<ShareSender>(),
              pollInterval: widget.pollInterval,
              exportTexts: exportTexts,
            )..start();

            void syncTags() {
              final tags = feed.allTags;
              if (tags.isNotEmpty) {
                vaults?.registerTags(tags);
              }
            }
            syncTags();
            feed.addListener(syncTags);

            final onOwnerLabel = widget.onOwnerLabel;
            if (onOwnerLabel != null && repository is PublicBoardRepository) {
              feed.addListener(() {
                final ownerLabel = repository.ownerLabel;
                if (ownerLabel != null) onOwnerLabel(ownerLabel);
              });
            }
            return feed;
          },
          child: _FeedView(
            title: _title,
            parentPath: widget.parentPath,
            boardKey: widget.boardKey,
            embedded: widget.embedded,
          ),
        );
      },
    );
  }
}

class _FeedView extends StatefulWidget {
  const _FeedView({
    required this.title,
    required this.parentPath,
    this.boardKey,
    this.embedded = false,
  });

  final List<String> parentPath;
  final String title;
  final Object? boardKey;
  final bool embedded;

  @override
  State<_FeedView> createState() => _FeedViewState();
}

class _FeedViewState extends State<_FeedView> {
  _ViewMode _viewMode = _ViewMode.feed;
  bool _isSearching = false;
  String _searchQuery = '';
  final _searchController = TextEditingController();
  String? _selectedTag;
  StreamSubscription? _p2pSub;
  List<VaultKey> _subVaults = const [];

  @override
  void initState() {
    super.initState();
    final p2pEngine = Provider.of<P2pSyncEngine?>(context, listen: false);
    final key = widget.boardKey;
    if (p2pEngine != null &&
        key is VaultKey &&
        key.provider == CloudProviderId.p2p) {
      _p2pSub = p2pEngine.onBoardSynced.listen((_) {
        if (mounted) context.read<FeedController>().refresh();
      });
    }
    _initSubVaults();
  }

  @override
  void didUpdateWidget(covariant _FeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.boardKey != widget.boardKey) {
      _initSubVaults();
    }
  }

  void _initSubVaults() {
    final key = widget.boardKey;
    if (key is! VaultKey) {
      _subVaults = const [];
      return;
    }
    try {
      final SubVaultsRemote remote = context.read<VaultSessionFactory>();
      _subVaults = remote.cachedSubVaults(key) ?? const [];
    } catch (_) {
      _subVaults = const [];
    }
    unawaited(_loadSubVaults());
  }

  Future<void> _loadSubVaults() async {
    final key = widget.boardKey;
    if (key is! VaultKey) return;
    try {
      final SubVaultsRemote remote = context.read<VaultSessionFactory>();
      final children = await remote.listSubVaults(key);
      if (!mounted) return;
      setState(() => _subVaults = children);
      context.read<VaultsController?>()?.rememberSubVaults(key, children);
    } catch (_) {
      // Если доска недоступна или в тесте используется заглушка — не мешаем ленте.
    }
  }

  @override
  void dispose() {
    _p2pSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selecting = context.select<FeedController, bool>(
      (f) => f.isSelecting,
    );
    final l = context.l10n;

    final PreferredSizeWidget appBar;
    if (selecting) {
      appBar = _selectionAppBar(context);
    } else if (_isSearching) {
      appBar = AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            setState(() {
              _isSearching = false;
              _searchQuery = '';
              _searchController.clear();
            });
          },
        ),
        title: TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: l.searchHint,
            border: InputBorder.none,
          ),
          onChanged: (val) =>
              setState(() => _searchQuery = val.trim().toLowerCase()),
        ),
        actions: [
          if (_searchQuery.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.clear),
              tooltip: l.clearSearch,
              onPressed: () {
                setState(() {
                  _searchQuery = '';
                  _searchController.clear();
                });
              },
            ),
        ],
      );
    } else {
      appBar = _normalAppBar(context);
    }

    return PopScope(
      canPop: !selecting && !_isSearching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (selecting) {
            context.read<FeedController>().clearSelection();
          } else if (_isSearching) {
            setState(() {
              _isSearching = false;
              _searchQuery = '';
              _searchController.clear();
            });
          }
        }
      },
      child: Scaffold(
        appBar: appBar,
        body: _FileDropZone(
          child: ContentWidth(
            child: _FeedBody(
              viewMode: _viewMode,
              searchQuery: _searchQuery,
              selectedTag: _selectedTag,
              subVaults: _subVaults,
              onOpenSubVault: (child) => _openSubVault(context, child),
              onSelectTag: (tag) => setState(() => _selectedTag = tag),
              onModeChanged: (mode) => setState(() => _viewMode = mode),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openSubVault(BuildContext context, VaultKey child) async {
    final path = [...widget.parentPath, widget.title];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FeedScreen.vault(child, parentPath: path),
      ),
    );
    if (mounted) unawaited(_loadSubVaults());
  }

  Future<void> _openSubVaults(BuildContext context, VaultKey key) async {
    final SubVaultsRemote remote = context.read<VaultSessionFactory>();
    final path = [...widget.parentPath, widget.title];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SubVaultsScreen(
          parent: key,
          path: path,
          buildFeed: (child) => FeedScreen.vault(child, parentPath: path),
          remote: remote,
        ),
      ),
    );
    if (mounted) unawaited(_loadSubVaults());
  }

  AppBar _normalAppBar(BuildContext context) {
    final vaults = Provider.of<VaultsController?>(context);
    final key = widget.boardKey;
    final canPin =
        vaults != null &&
        (key is ReaderKey ||
            (key is VaultKey && vaults.vaults.any(key.sameVaultAs)));
    final isPinned = canPin && vaults.isPinned(key!);
    final isReadOnly = context.read<FeedController>().isReadOnly;
    final showSubVaults = key is VaultKey && context.isSubVaultsVisible();

    return AppBar(
      automaticallyImplyLeading: !widget.embedded,
      title: Text(widget.title),
      actions: [
        if (isReadOnly)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Chip(
              avatar: const Icon(Icons.visibility_outlined, size: 18),
              label: Text(context.l10n.readOnly),
            ),
          ),
        if (key is VaultKey && key.provider == CloudProviderId.p2p)
          Consumer<P2pSyncEngine?>(
            builder: (context, engine, _) {
              if (engine == null) return const SizedBox.shrink();
              final peers = engine.activePeersFor(key);
              final hasPeers = peers > 0;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Tooltip(
                  message: hasPeers
                      ? context.l10n.p2pPeersCount(peers)
                      : context.l10n.p2pWaitingPeers,
                  child: Chip(
                    avatar: Icon(
                      hasPeers
                          ? Icons.wifi_tethering
                          : Icons.wifi_tethering_off,
                      size: 16,
                      color: hasPeers
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.outline,
                    ),
                    label: Text(
                      hasPeers
                          ? context.l10n.p2pPeersCount(peers)
                          : context.l10n.p2pWaitingPeers,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              );
            },
          ),
        IconButton(
          tooltip: context.l10n.searchAction,
          icon: const Icon(Icons.search),
          onPressed: () => setState(() => _isSearching = true),
        ),
        if (showSubVaults)
          IconButton(
            tooltip: context.l10n.subVaults,
            icon: const Icon(Icons.account_tree_outlined),
            onPressed: () => _openSubVaults(context, key),
          ),
        if (canPin)
          IconButton(
            tooltip: isPinned ? context.l10n.unpinVault : context.l10n.pinVault,
            icon: Icon(isPinned ? Icons.push_pin : Icons.push_pin_outlined),
            onPressed: () => vaults.togglePinned(key!),
          ),
        if (!isReadOnly)
          PopupMenuButton<String>(
            onSelected: (val) {
              if (val == 'children' && key is VaultKey) {
                _openSubVaults(context, key);
              }
              if (val == 'clear') _confirmClear(context);
              if (val == 'pin' && canPin) {
                vaults.togglePinned(key!);
              }
            },
            itemBuilder: (_) => [
              if (key is VaultKey && context.isSubVaultsVisible(listen: false))
                PopupMenuItem(
                  value: 'children',
                  child: ListTile(
                    leading: const Icon(Icons.account_tree_outlined),
                    title: Text(context.l10n.subVaults),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              if (canPin)
                CheckedPopupMenuItem<String>(
                  value: 'pin',
                  checked: isPinned,
                  child: Text(context.l10n.pinVault),
                ),
              PopupMenuItem(
                value: 'clear',
                child: ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: Text(context.l10n.clearFeed),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          )
        else if (canPin)
          PopupMenuButton<String>(
            onSelected: (val) {
              if (val == 'pin') vaults.togglePinned(key!);
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem<String>(
                value: 'pin',
                checked: isPinned,
                child: Text(context.l10n.pinVault),
              ),
            ],
          ),
      ],
    );
  }

  AppBar _selectionAppBar(BuildContext context) {
    final l = context.l10n;
    final feed = context.watch<FeedController>();
    final busy = feed.isBulkBusy;
    return AppBar(
      backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: IconButton(
        tooltip: l.clearSelection,
        icon: const Icon(Icons.close),
        onPressed: feed.clearSelection,
      ),
      title: Text(l.selectedCount(feed.selectedCount)),
      actions: [
        IconButton(
          tooltip: l.selectAll,
          icon: const Icon(Icons.select_all),
          onPressed: busy ? null : feed.selectAll,
        ),
        if (feed.canShare)
          IconButton(
            tooltip: l.share,
            icon: const Icon(Icons.share),
            onPressed: busy ? null : feed.shareSelected,
          ),
        busy
            ? const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : IconButton(
                tooltip: l.downloadSelected,
                icon: const Icon(Icons.download),
                onPressed: () => _saveSelected(context),
              ),
        if (!feed.isReadOnly)
          IconButton(
            tooltip: l.deleteSelected,
            icon: const Icon(Icons.delete_outline),
            onPressed: busy ? null : () => _confirmDeleteSelected(context),
          ),
      ],
    );
  }

  Future<void> _saveSelected(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = context.l10n.saved;
    if (await context.read<FeedController>().saveSelected()) {
      messenger.showSnackBar(SnackBar(content: Text(saved)));
    }
  }

  Future<void> _confirmDeleteSelected(BuildContext context) async {
    final l = context.l10n;
    final feed = context.read<FeedController>();
    final confirmed = await _confirm(
      context,
      title: l.deleteSelectedTitle(feed.selectedCount),
      text: l.deleteSelectedText,
      action: l.delete,
    );
    if (confirmed) await feed.deleteSelected();
  }

  Future<void> _confirmClear(BuildContext context) async {
    final feed = context.read<FeedController>();
    final confirmed = await _confirm(
      context,
      title: context.l10n.clearFeedTitle,
      text: context.l10n.clearFeedText,
      action: context.l10n.deleteAll,
    );
    if (confirmed) await feed.clearAll();
  }

  static Future<bool> _confirm(
    BuildContext context, {
    required String title,
    required String text,
    required String action,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }
}

/// Принимает файлы, перетащенные в окно (Windows, веб).
class _FileDropZone extends StatefulWidget {
  const _FileDropZone({required this.child});

  final Widget child;

  @override
  State<_FileDropZone> createState() => _FileDropZoneState();
}

class _FileDropZoneState extends State<_FileDropZone> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    // На доску у читателя ничего не отправить.
    if (context.read<FeedController>().isReadOnly) return widget.child;
    final theme = Theme.of(context);
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        // Окно закрыто ПИН-кодом: файлы, брошенные поверх него, не принимаем.
        if (context.read<AppLockController?>()?.isLocked ?? false) return;
        final files = details.files.whereType<DropItemFile>().toList();
        if (files.isNotEmpty) {
          final feed = context.read<FeedController>();
          feed.sendDroppedFiles(
            files,
            onPreviewAlbum: (images, caption) => showAlbumComposeDialog(
              context,
              feed: feed,
              initialFiles: images,
              initialCaption: caption,
            ),
          );
        }
      },
      child: Stack(
        children: [
          widget.child,
          if (_dragging)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.9,
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: theme.colorScheme.primary,
                      width: 2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    context.l10n.dropHintOf(
                      context.read<FeedController>().maxFileSize,
                    ),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FeedBody extends StatelessWidget {
  const _FeedBody({
    required this.viewMode,
    required this.searchQuery,
    this.selectedTag,
    required this.subVaults,
    required this.onOpenSubVault,
    required this.onSelectTag,
    required this.onModeChanged,
  });

  final _ViewMode viewMode;
  final String searchQuery;
  final String? selectedTag;
  final List<VaultKey> subVaults;
  final ValueChanged<VaultKey> onOpenSubVault;
  final ValueChanged<String?> onSelectTag;
  final ValueChanged<_ViewMode> onModeChanged;

  List<VaultKey> _filteredSubVaults(String? effectiveTag) {
    if (subVaults.isEmpty) return const [];
    return subVaults.where((child) {
      if (effectiveTag != null && !child.tags.contains(effectiveTag)) {
        return false;
      }
      if (searchQuery.isEmpty) return true;
      if (child.label.toLowerCase().contains(searchQuery)) return true;
      return child.tags.any((t) => t.toLowerCase().contains(searchQuery));
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final feed = context.watch<FeedController>();
    final posts = feed.posts;
    final l = context.l10n;
    final showTags = context.isTagsVisible();
    final showSubVaults = context.isSubVaultsVisible();
    final effectiveTag = showTags ? selectedTag : null;
    final visibleSubVaults = showSubVaults
        ? _filteredSubVaults(effectiveTag)
        : const <VaultKey>[];

    return Column(
      children: [
        if (feed.error != null)
          MaterialBanner(
            content: Text(context.l10n.describeError(feed.error!)),
            actions: [
              TextButton(
                onPressed: feed.refresh,
                child: Text(context.l10n.retry),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Center(
            child: SegmentedButton<_ViewMode>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              segments: [
                ButtonSegment(
                  value: _ViewMode.feed,
                  icon: const Icon(Icons.forum_outlined, size: 16),
                  label: Text(l.feedTab),
                ),
                ButtonSegment(
                  value: _ViewMode.files,
                  icon: const Icon(Icons.folder_outlined, size: 16),
                  label: Text(l.filesTab),
                ),
              ],
              selected: {viewMode},
              onSelectionChanged: (set) => onModeChanged(set.first),
            ),
          ),
        ),
        if (showTags && feed.allTags.isNotEmpty)
          SizedBox(
            height: 38,
            child: HorizontalWheelScroll(
              builder: (_, scrollController) => ListView(
                controller: scrollController,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text(l.filterAll),
                    selected: selectedTag == null,
                    onSelected: (_) => onSelectTag(null),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                for (final tag in feed.allTags)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ContextMenuRegion<String>(
                      onSelected: (action) async {
                        if (action == 'rename') {
                          final renamed =
                              await ManageTagsDialog.promptAndRename(
                                context,
                                tag,
                              );
                          if (renamed != null && selectedTag == tag) {
                            onSelectTag(renamed);
                          }
                        } else if (action == 'delete') {
                          final deleted =
                              await ManageTagsDialog.confirmAndDelete(
                                context,
                                tag,
                              );
                          if (deleted && selectedTag == tag) {
                            onSelectTag(null);
                          }
                        }
                      },
                      itemBuilder: ManageTagsDialog.tagContextMenuItems,
                      child: FilterChip(
                        label: Text('#$tag'),
                        selected: selectedTag == tag,
                        onSelected: (selected) =>
                            onSelectTag(selected ? tag : null),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (viewMode == _ViewMode.feed && visibleSubVaults.isNotEmpty)
          _SubVaultsStrip(
            subVaults: visibleSubVaults,
            onOpenSubVault: onOpenSubVault,
          ),
        if (viewMode == _ViewMode.feed &&
            searchQuery.isEmpty &&
            feed.pinnedPosts.isNotEmpty)
          _PinnedPostsBar(feed: feed, pinnedPosts: feed.pinnedPosts),
        Expanded(
          child: viewMode == _ViewMode.files
              ? _FilesListView(
                  feed: feed,
                  searchQuery: searchQuery,
                  selectedTag: effectiveTag,
                  subVaults: visibleSubVaults,
                  onOpenSubVault: onOpenSubVault,
                )
              : _buildFeedList(context, feed, posts, l, effectiveTag),
        ),
        if (viewMode == _ViewMode.feed &&
            !feed.isReadOnly &&
            searchQuery.isEmpty)
          const ComposeBar(),
      ],
    );
  }

  Widget _buildFeedList(
    BuildContext context,
    FeedController feed,
    List<Post> posts,
    AppLocalizations l,
    String? effectiveTag,
  ) {
    if (feed.isInitialLoad) {
      return const Center(child: CircularProgressIndicator());
    }
    if (posts.isEmpty) {
      return feed.error != null
          ? const SizedBox.shrink()
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  feed.isReadOnly ? l.boardEmpty : l.feedEmpty,
                  textAlign: TextAlign.center,
                ),
              ),
            );
    }
    final q = searchQuery;
    final tagFilter = effectiveTag;
    final filtered = posts.where((p) {
      if (tagFilter != null && !p.tags.contains(tagFilter)) return false;
      if (q.isEmpty) return true;
      if (p.text.toLowerCase().contains(q)) return true;
      if (p.note?.text.toLowerCase().contains(q) == true) return true;
      if (p.attachment?.fileName.toLowerCase().contains(q) == true) {
        return true;
      }
      if (p.folder?.name.toLowerCase().contains(q) == true) return true;
      if (p.folder?.files.any(
            (f) =>
                f.fileName.toLowerCase().contains(q) ||
                f.relativePath.toLowerCase().contains(q),
          ) ==
          true) {
        return true;
      }
      return false;
    }).toList();

    if (filtered.isEmpty) {
      if (q.isNotEmpty || tagFilter != null) {
        return EmptyStateView(
          icon: Icons.search_off_outlined,
          title: l.searchNoResults,
          subtitle: l.searchNoResultsSubtitle,
        );
      }
      return EmptyStateView(
        icon: Icons.forum_outlined,
        title: l.feedEmptyTitle,
        subtitle: l.feedEmptySubtitle,
      );
    }

    final isFiltered = q.isNotEmpty || tagFilter != null;
    final orderedPosts = !isFiltered
        ? filtered.reversed.toList()
        : filtered;
    return _DragSelectFeedList(
      feed: feed,
      orderedPosts: orderedPosts,
      reverse: !isFiltered,
      onTagTap: onSelectTag,
    );
  }
}

class _PostHitTag {
  const _PostHitTag(this.index);
  final int index;
}

/// Список постов ленты с поддержкой выделения проведением (drag-to-select),
/// как в Telegram Desktop и Telegram Mobile:
/// - мышью: зажмите ЛКМ и проведите по постам вверх или вниз;
/// - на сенсорном экране: долгое нажатие на посте и проведение пальцем;
/// - Shift+клик в режиме выделения выделяет диапазон постов.
class _DragSelectFeedList extends StatefulWidget {
  const _DragSelectFeedList({
    required this.feed,
    required this.orderedPosts,
    required this.reverse,
    required this.onTagTap,
  });

  final FeedController feed;
  final List<Post> orderedPosts;
  final bool reverse;
  final ValueChanged<String?> onTagTap;

  @override
  State<_DragSelectFeedList> createState() => _DragSelectFeedListState();
}

class _DragSelectFeedListState extends State<_DragSelectFeedList> {
  final _listKey = GlobalKey();
  final _scrollController = ScrollController();

  int? _mousePointer;
  Offset? _mouseDownPos;
  int? _mouseDownIndex;

  bool _isDragging = false;
  bool _isTouchDragging = false;
  int? _anchorIndex;
  bool _dragSelectValue = true;
  Set<String> _baseSelection = const {};
  Offset? _lastDragGlobalPos;
  double _autoScrollVelocity = 0;
  Timer? _autoScrollTimer;

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  int? _hitTestPostIndex(Offset globalPosition) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(globalPosition);
    final clamped = Offset(
      local.dx.clamp(0.0, box.size.width),
      local.dy.clamp(0.0, box.size.height),
    );
    final result = BoxHitTestResult();
    box.hitTest(result, position: clamped);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is _PostHitTag) {
        return (target.metaData as _PostHitTag).index;
      }
    }
    return null;
  }

  void _startDragAt(int index, Offset globalPosition, {required bool isTouch}) {
    if (index < 0 || index >= widget.orderedPosts.length) return;
    final post = widget.orderedPosts[index];
    if (post.id.startsWith('pending_')) return;

    _anchorIndex = index;
    _baseSelection = Set<String>.from(widget.feed.selectedIds);
    _dragSelectValue = !widget.feed.isSelected(post);
    _lastDragGlobalPos = globalPosition;
    setState(() {
      _isDragging = true;
      _isTouchDragging = isTouch;
    });
    if (isTouch) {
      HapticFeedback.selectionClick();
    }
    widget.feed.selectRange(
      widget.orderedPosts,
      index,
      index,
      select: _dragSelectValue,
      baseSelection: _baseSelection,
    );
  }

  void _updateDragAt(Offset globalPosition) {
    if (!_isDragging || _anchorIndex == null) return;
    _lastDragGlobalPos = globalPosition;
    final currentIndex = _hitTestPostIndex(globalPosition);
    if (currentIndex != null) {
      widget.feed.selectRange(
        widget.orderedPosts,
        _anchorIndex!,
        currentIndex,
        select: _dragSelectValue,
        baseSelection: _baseSelection,
      );
    }
    _updateAutoScroll(globalPosition);
  }

  void _updateAutoScroll(Offset globalPosition) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !_scrollController.hasClients) return;
    final localY = box.globalToLocal(globalPosition).dy;
    const edgeZone = 48.0;
    final height = box.size.height;

    double velocity = 0;
    if (localY < edgeZone) {
      final factor = ((edgeZone - localY) / edgeZone).clamp(0.0, 1.0);
      velocity = (widget.reverse ? 1 : -1) * (4 + 14 * factor);
    } else if (localY > height - edgeZone) {
      final factor = ((localY - (height - edgeZone)) / edgeZone).clamp(0.0, 1.0);
      velocity = (widget.reverse ? -1 : 1) * (4 + 14 * factor);
    }

    _autoScrollVelocity = velocity;
    if (velocity == 0) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }

    _autoScrollTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_isDragging || !_scrollController.hasClients) {
        _autoScrollTimer?.cancel();
        _autoScrollTimer = null;
        return;
      }
      final pos = _scrollController.position;
      final next = (pos.pixels + _autoScrollVelocity).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if ((next - pos.pixels).abs() < 0.5) return;
      _scrollController.jumpTo(next);
      final lastPos = _lastDragGlobalPos;
      if (lastPos != null) {
        final idx = _hitTestPostIndex(lastPos);
        if (idx != null && _anchorIndex != null) {
          widget.feed.selectRange(
            widget.orderedPosts,
            _anchorIndex!,
            idx,
            select: _dragSelectValue,
            baseSelection: _baseSelection,
          );
        }
      }
    });
  }

  void _endDrag() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _mousePointer = null;
    _mouseDownPos = null;
    _mouseDownIndex = null;
    _anchorIndex = null;
    _lastDragGlobalPos = null;
    if (_isDragging || _isTouchDragging) {
      setState(() {
        _isDragging = false;
        _isTouchDragging = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.kind == PointerDeviceKind.mouse &&
            event.buttons == kPrimaryMouseButton) {
          _mousePointer = event.pointer;
          _mouseDownPos = event.position;
          _mouseDownIndex = _hitTestPostIndex(event.position);
        } else if (event.kind != PointerDeviceKind.mouse) {
          _lastDragGlobalPos = event.position;
        }
      },
      onPointerMove: (event) {
        if (_isTouchDragging) {
          _updateDragAt(event.position);
          return;
        }
        if (event.pointer == _mousePointer && _mouseDownPos != null) {
          if (!_isDragging) {
            if ((event.position - _mouseDownPos!).distance >= kTouchSlop) {
              final startIdx =
                  _mouseDownIndex ?? _hitTestPostIndex(event.position);
              if (startIdx != null) {
                _startDragAt(startIdx, event.position, isTouch: false);
                _updateDragAt(event.position);
              }
            }
          } else {
            _updateDragAt(event.position);
          }
        }
      },
      onPointerUp: (_) => _endDrag(),
      onPointerCancel: (_) => _endDrag(),
      child: KeyedSubtree(
        key: _listKey,
        child: ListView.builder(
          controller: _scrollController,
          reverse: widget.reverse,
          physics: _isTouchDragging
              ? const NeverScrollableScrollPhysics()
              : null,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: widget.orderedPosts.length,
          itemBuilder: (context, i) {
            final post = widget.orderedPosts[i];
            return MetaData(
              metaData: _PostHitTag(i),
              behavior: HitTestBehavior.translucent,
              child: PostTile(
                post: post,
                onTagTap: widget.onTagTap,
                onSelectTap: () {
                  final shift = HardwareKeyboard.instance.isShiftPressed;
                  widget.feed.toggleSelectionWithRange(
                    post,
                    widget.orderedPosts,
                    shiftPressed: shift,
                  );
                },
                onLongPressDragStart: () {
                  final pos = _lastDragGlobalPos ?? _mouseDownPos ?? Offset.zero;
                  _startDragAt(i, pos, isTouch: true);
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PinnedPostsBar extends StatefulWidget {
  const _PinnedPostsBar({required this.feed, required this.pinnedPosts});

  final FeedController feed;
  final List<Post> pinnedPosts;

  @override
  State<_PinnedPostsBar> createState() => _PinnedPostsBarState();
}

class _PinnedPostsBarState extends State<_PinnedPostsBar> {
  int _currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    if (widget.pinnedPosts.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l = context.l10n;
    if (_currentIndex >= widget.pinnedPosts.length) {
      _currentIndex = 0;
    }
    final post = widget.pinnedPosts[_currentIndex];

    String previewText;
    if (post.attachment case final att?) {
      previewText = att.fileName;
    } else if (post.folder case final fol?) {
      previewText = fol.name;
    } else if (post.text.isNotEmpty) {
      previewText = post.text.replaceAll('\n', ' ');
    } else {
      previewText = l.untitled;
    }

    final count = widget.pinnedPosts.length;
    final titleText = count > 1
        ? '${l.pinnedPost} (${_currentIndex + 1}/$count)'
        : l.pinnedPost;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          if (count > 1) {
            setState(() {
              _currentIndex = (_currentIndex + 1) % count;
            });
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              Icon(
                Icons.push_pin,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      titleText,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      previewText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (!widget.feed.isReadOnly)
                IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: l.unpinPost,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => widget.feed.togglePin(post),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FileItem {
  _FileItem({
    required this.post,
    this.attachment,
    this.folder,
    required this.name,
    required this.size,
    required this.createdAt,
  });

  final Post post;
  final Attachment? attachment;
  final FolderAttachment? folder;
  final String name;
  final int size;
  final DateTime createdAt;

  bool get isFolder => folder != null;
  bool get isPinned => post.isPinned;

  int get typeOrder {
    if (isFolder) return 0;
    if (attachment?.isImage ?? false) return 1;
    if (attachment?.isVideo ?? false) return 2;
    if (attachment?.isAudio ?? false) return 3;
    return 4;
  }
}

enum FileSortMode {
  dateDesc,
  dateAsc,
  nameAsc,
  nameDesc,
  sizeDesc,
  sizeAsc,
  type,
}

/// Горизонтальная полоса подпапок (поддосок) над лентой постов.
class _SubVaultsStrip extends StatelessWidget {
  const _SubVaultsStrip({
    required this.subVaults,
    required this.onOpenSubVault,
  });

  final List<VaultKey> subVaults;
  final ValueChanged<VaultKey> onOpenSubVault;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    return SizedBox(
      height: 40,
      child: HorizontalWheelScroll(
        builder: (_, scrollController) => ListView.separated(
          controller: scrollController,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          itemCount: subVaults.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final child = subVaults[index];
            final title = child.label.isEmpty
                ? l.vaultFallbackTitle
                : child.label;
            return ActionChip(
              avatar: child.icon != null && child.icon!.isNotEmpty
                  ? VaultIcon.buildWidget(
                      child.icon,
                      isEncrypted: child.isEncrypted,
                      size: 16,
                      color: theme.colorScheme.primary,
                    )
                  : Icon(
                      Icons.folder_outlined,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
              label: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              visualDensity: VisualDensity.compact,
              onPressed: () => onOpenSubVault(child),
            );
          },
        ),
      ),
    );
  }
}

class _FilesListView extends StatefulWidget {
  const _FilesListView({
    required this.feed,
    required this.searchQuery,
    this.selectedTag,
    this.subVaults = const [],
    required this.onOpenSubVault,
  });

  final FeedController feed;
  final String searchQuery;
  final String? selectedTag;
  final List<VaultKey> subVaults;
  final ValueChanged<VaultKey> onOpenSubVault;

  @override
  State<_FilesListView> createState() => _FilesListViewState();
}

class _FilesListViewState extends State<_FilesListView> {
  FileSortMode _sortMode = FileSortMode.dateDesc;

  int _compare(_FileItem a, _FileItem b) {
    switch (_sortMode) {
      case FileSortMode.dateDesc:
        return b.createdAt.compareTo(a.createdAt);
      case FileSortMode.dateAsc:
        return a.createdAt.compareTo(b.createdAt);
      case FileSortMode.nameAsc:
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      case FileSortMode.nameDesc:
        return b.name.toLowerCase().compareTo(a.name.toLowerCase());
      case FileSortMode.sizeDesc:
        return b.size.compareTo(a.size);
      case FileSortMode.sizeAsc:
        return a.size.compareTo(b.size);
      case FileSortMode.type:
        final cmp = a.typeOrder.compareTo(b.typeOrder);
        if (cmp != 0) return cmp;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    }
  }

  String _sortLabel(AppLocalizations l, FileSortMode mode) => switch (mode) {
    FileSortMode.dateDesc => l.sortDateDesc,
    FileSortMode.dateAsc => l.sortDateAsc,
    FileSortMode.nameAsc => l.sortNameAsc,
    FileSortMode.nameDesc => l.sortNameDesc,
    FileSortMode.sizeDesc => l.sortSizeDesc,
    FileSortMode.sizeAsc => l.sortSizeAsc,
    FileSortMode.type => l.sortType,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final feed = widget.feed;
    final isReadOnly = feed.isReadOnly;
    final showTags = context.isTagsVisible();

    final allItems = <_FileItem>[];
    for (final post in feed.posts) {
      if (post.allAttachments.isNotEmpty) {
        for (final att in post.allAttachments) {
          allItems.add(
            _FileItem(
              post: post,
              attachment: att,
              name: att.fileName,
              size: att.size,
              createdAt: post.createdAt,
            ),
          );
        }
      } else if (post.folder case final fol?) {
        final totalSize = fol.files.fold<int>(0, (sum, f) => sum + f.size);
        allItems.add(
          _FileItem(
            post: post,
            folder: fol,
            name: fol.name,
            size: totalSize,
            createdAt: post.createdAt,
          ),
        );
      }
    }

    final subVaults = widget.subVaults;
    if (allItems.isEmpty && subVaults.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l.noFilesYet, textAlign: TextAlign.center),
        ),
      );
    }

    final q = widget.searchQuery;
    final tagFilter = widget.selectedTag;
    final filtered = allItems.where((it) {
      if (tagFilter != null && !it.post.tags.contains(tagFilter)) return false;
      if (q.isEmpty) return true;
      if (it.name.toLowerCase().contains(q)) return true;
      if (it.post.tags.any((t) => t.toLowerCase().contains(q))) return true;
      if (it.isFolder) {
        return it.folder!.files.any(
          (f) =>
              f.fileName.toLowerCase().contains(q) ||
              f.relativePath.toLowerCase().contains(q) ||
              f.tags.any((t) => t.toLowerCase().contains(q)),
        );
      }
      return false;
    }).toList();

    if (filtered.isEmpty && subVaults.isEmpty) {
      if (q.isNotEmpty || tagFilter != null) {
        return EmptyStateView(
          icon: Icons.search_off_outlined,
          title: l.searchNoResults,
          subtitle: l.searchNoResultsSubtitle,
        );
      }
      return EmptyStateView(
        icon: Icons.folder_open_outlined,
        title: l.noFilesYet,
        subtitle: l.filesEmptySubtitle,
      );
    }

    // При обычном просмотре (без поиска) закреплённые файлы показываются в начале.
    final List<_FileItem> items;
    if (q.isEmpty) {
      final pinned = filtered.where((it) => it.isPinned).toList()..sort(_compare);
      final regular = filtered.where((it) => !it.isPinned).toList()..sort(_compare);
      items = [...pinned, ...regular];
    } else {
      items = filtered..sort(_compare);
    }

    final sortButton = PopupMenuButton<FileSortMode>(
      tooltip: l.sortBy,
      initialValue: _sortMode,
      onSelected: (mode) => setState(() => _sortMode = mode),
      itemBuilder: (context) => [
        CheckedPopupMenuItem(
          value: FileSortMode.dateDesc,
          checked: _sortMode == FileSortMode.dateDesc,
          child: Text(l.sortDateDesc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.dateAsc,
          checked: _sortMode == FileSortMode.dateAsc,
          child: Text(l.sortDateAsc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.nameAsc,
          checked: _sortMode == FileSortMode.nameAsc,
          child: Text(l.sortNameAsc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.nameDesc,
          checked: _sortMode == FileSortMode.nameDesc,
          child: Text(l.sortNameDesc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.sizeDesc,
          checked: _sortMode == FileSortMode.sizeDesc,
          child: Text(l.sortSizeDesc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.sizeAsc,
          checked: _sortMode == FileSortMode.sizeAsc,
          child: Text(l.sortSizeAsc),
        ),
        CheckedPopupMenuItem(
          value: FileSortMode.type,
          checked: _sortMode == FileSortMode.type,
          child: Text(l.sortType),
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sort,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 4),
            Text(
              _sortLabel(l, _sortMode),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );

    final headerCount = subVaults.isEmpty
        ? '${l.filesTab}: ${items.length}'
        : items.isEmpty
        ? '${l.subVaults}: ${subVaults.length}'
        : '${l.subVaults}: ${subVaults.length} · ${l.filesTab}: ${items.length}';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
          child: Row(
            children: [
              Text(
                headerCount,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
              const Spacer(),
              if (items.isNotEmpty) sortButton,
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 80),
            itemCount: subVaults.length + items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              if (index < subVaults.length) {
                final child = subVaults[index];
                final title = child.label.isEmpty
                    ? l.vaultFallbackTitle
                    : child.label;
                return ListTile(
                  leading: child.icon != null && child.icon!.isNotEmpty
                      ? VaultIcon.buildWidget(
                          child.icon,
                          isEncrypted: child.isEncrypted,
                          size: 24,
                          color: theme.colorScheme.primary,
                        )
                      : Icon(
                          Icons.folder,
                          color: theme.colorScheme.primary,
                        ),
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    showTags && child.tags.isNotEmpty
                        ? child.tags.map((t) => '#$t').join(' ')
                        : l.subVaults,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => widget.onOpenSubVault(child),
                );
              }
              final item = items[index - subVaults.length];
              final post = item.post;
              final isPending = post.id.startsWith('pending_');

              IconData iconData;
              Color? iconColor;
              if (item.isFolder) {
                iconData = Icons.folder;
                iconColor = theme.colorScheme.primary;
              } else if (item.attachment?.isImage ?? false) {
                iconData = Icons.image_outlined;
              } else if (item.attachment?.isVideo ?? false) {
                iconData = Icons.videocam_outlined;
              } else if (item.attachment?.isAudio ?? false) {
                iconData = Icons.audiotrack_outlined;
              } else {
                iconData = Icons.description_outlined;
              }

              final subtitleText = item.isFolder
                  ? '${l.folderFilesCount(item.folder!.files.length)} · ${l.fileSize(item.size)}'
                  : '${l.fileSize(item.size)} · ${_formatDate(item.createdAt)}';

              final tile = ListTile(
                leading: Icon(iconData, color: iconColor),
                title: Row(
                  children: [
                    if (item.isPinned) ...[
                      Icon(
                        Icons.push_pin,
                        size: 14,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      subtitleText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (showTags && item.post.tags.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final tag in item.post.tags)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.secondaryContainer
                                    .withValues(alpha: 0.6),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '#$tag',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
                onTap: isPending ? null : () => _openItem(context, feed, item),
                trailing: isPending
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : PopupMenuButton<_FileItemAction>(
                        tooltip: l.actions,
                        onSelected: (action) =>
                            _onAction(context, feed, item, action),
                        itemBuilder: (_) => _buildFileItemMenu(
                          feed: feed,
                          item: item,
                          l: l,
                          theme: theme,
                          isReadOnly: isReadOnly,
                        ),
                      ),
              );

              return ContextMenuRegion<_FileItemAction>(
                enabled: !isPending,
                itemBuilder: (_) => _buildFileItemMenu(
                  feed: feed,
                  item: item,
                  l: l,
                  theme: theme,
                  isReadOnly: isReadOnly,
                ),
                onSelected: (action) =>
                    _onAction(context, feed, item, action),
                child: tile,
              );
            },
          ),
        ),
      ],
    );
  }

  List<PopupMenuEntry<_FileItemAction>> _buildFileItemMenu({
    required FeedController feed,
    required _FileItem item,
    required AppLocalizations l,
    required ThemeData theme,
    required bool isReadOnly,
  }) => [
    PopupMenuItem(
      value: _FileItemAction.save,
      child: Row(
        children: [
          const Icon(Icons.download, size: 20),
          const SizedBox(width: 12),
          Text(item.isFolder ? l.saveFolder : l.actionSaveFile),
        ],
      ),
    ),
    if (feed.canOpenExternally && !item.isFolder)
      PopupMenuItem(
        value: _FileItemAction.openWith,
        child: Row(
          children: [
            const Icon(Icons.open_in_new, size: 20),
            const SizedBox(width: 12),
            Text(l.openWith),
          ],
        ),
      ),
    if (!isReadOnly && context.isTagsVisible(listen: false))
      PopupMenuItem(
        value: _FileItemAction.tags,
        child: Row(
          children: [
            const Icon(Icons.label_outline, size: 20),
            const SizedBox(width: 12),
            Text(l.vaultTagsAction),
          ],
        ),
      ),
    if (!isReadOnly)
      PopupMenuItem(
        value: _FileItemAction.pin,
        child: Row(
          children: [
            Icon(
              item.isPinned ? Icons.push_pin_outlined : Icons.push_pin,
              size: 20,
            ),
            const SizedBox(width: 12),
            Text(item.isPinned ? l.unpinPost : l.pinPost),
          ],
        ),
      ),
    if (!isReadOnly)
      PopupMenuItem(
        value: _FileItemAction.delete,
        child: Row(
          children: [
            Icon(
              Icons.delete_outline,
              size: 20,
              color: theme.colorScheme.error,
            ),
            const SizedBox(width: 12),
            Text(
              l.delete,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
        ),
      ),
  ];

  void _openItem(BuildContext context, FeedController feed, _FileItem item) {
    final post = item.post;
    if (item.isFolder) {
      FolderViewerScreen.open(context, feed, post);
    } else if (item.attachment?.isImage ?? false) {
      final idx = post.allAttachments.indexWhere(
        (a) => a.id == item.attachment!.id,
      );
      ImageViewerScreen.open(
        context,
        feed,
        post,
        initialIndex: idx < 0 ? 0 : idx,
      );
    } else if (item.attachment?.isReadable ?? false) {
      TextViewerScreen.open(context, feed, post);
    } else if ((item.attachment?.isVideo ?? false) ||
        (item.attachment?.isAudio ?? false)) {
      MediaPlayerScreen.open(context, feed, post);
    } else {
      feed.saveAttachment(post);
    }
  }

  Future<void> _onAction(
    BuildContext context,
    FeedController feed,
    _FileItem item,
    _FileItemAction action,
  ) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    switch (action) {
      case _FileItemAction.save:
        if (item.isFolder) {
          if (await feed.saveFolder(
            item.post,
            onConflict: (info) => showFolderConflictDialog(context, info),
          )) {
            messenger.showSnackBar(
              SnackBar(content: Text(l.savedFolder(item.name))),
            );
          }
        } else {
          final att = item.attachment;
          final ok = (item.post.isAlbum && att != null)
              ? await feed.saveSingleAttachment(att)
              : await feed.saveAttachment(item.post);
          if (ok) {
            messenger.showSnackBar(
              SnackBar(content: Text(l.savedFile(item.name))),
            );
          }
        }
      case _FileItemAction.openWith:
        if (item.post.isAlbum && item.attachment != null) {
          await feed.openAttachmentExternally(item.attachment!);
        } else {
          await feed.openExternally(item.post);
        }
      case _FileItemAction.tags:
        final selected = await ManageTagsDialog.show(
          context,
          initialTags: item.post.explicitTags,
          availableTags: feed.allTags,
        );
        if (selected != null) {
          await feed.setPostTags(item.post, selected);
        }
      case _FileItemAction.pin:
        await feed.togglePin(item.post);
      case _FileItemAction.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              item.isFolder ? l.deleteFolderTitle : l.deleteFileTitle,
            ),
            content: Text(l.deleteItemText),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.delete),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          await feed.delete(item.post);
        }
    }
  }

  static String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$day.$month $hour:$minute';
  }
}

enum _FileItemAction { save, openWith, tags, pin, delete }
