import 'package:flutter/foundation.dart';

import '../../core/storage/cloud_provider_id.dart';
import '../../core/vault/reader_key.dart';
import '../../core/vault/reader_key_codec.dart';
import '../../core/vault/reader_key_store.dart';
import '../../core/vault/vault_key.dart';
import '../../core/vault/vault_key_codec.dart';
import '../../core/vault/vault_key_store.dart';
import '../../data/vault_settings.dart';

/// Ключи на этом устройстве: базы (владелец) и публичные доски (читатель).
/// Создание, импорт, переименование, удаление. Название и лимит размера
/// файла у базы общие для всех её устройств ([VaultSettingsRemote]).
class VaultsController extends ChangeNotifier {
  VaultsController(
    this._store, {
    this._readers,
    this._settings,
    this._codec = const VaultKeyCodec(),
    this._readerCodec = const ReaderKeyCodec(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final VaultKeyStore _store;
  final ReaderKeyStore? _readers;

  /// Настройки баз в облаке (название, лимит); `null` — только на устройстве.
  final VaultSettingsRemote? _settings;
  final DateTime Function() _clock;
  final VaultKeyCodec _codec;
  final ReaderKeyCodec _readerCodec;

  List<VaultKey> _vaults = const [];
  List<ReaderKey> _boards = const [];

  /// Адреса досок, которые читатель переименовал сам.
  Set<String> _customLabels = const {};

  /// Идентификатор закреплённой доски на этом устройстве.
  String? _pinnedId;

  List<VaultKey> get vaults => List.unmodifiable(_vaults);

  final Set<String> _knownTags = {};
  final Map<String, List<VaultKey>> _subVaultsMap = {};

  /// Регистрирует известные теги в глобальном пуле тегов устройства.
  void registerTags(Iterable<String> tags) {
    var changed = false;
    for (final tag in tags) {
      final norm = VaultKey.normalizeTag(tag);
      if (norm != null && _knownTags.add(norm)) {
        changed = true;
      }
    }
    if (changed) {
      _store.saveKnownTags(_knownTags);
      notifyListeners();
    }
  }

  /// Все уникальные теги среди баз пользователя, поддосок и ранее
  /// созданных тегов, отсортированные по алфавиту.
  List<String> get allTags {
    final set = <String>{..._knownTags};
    for (final v in _vaults) {
      set.addAll(v.tags);
    }
    for (final list in _subVaultsMap.values) {
      for (final v in list) {
        set.addAll(v.tags);
      }
    }
    final list = set.toList();
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return List.unmodifiable(list);
  }

  final Map<String, Set<String>> _subVaultIds = {};

  /// Скрывает повторно импортированный ключ, если путь к нему уже найден.
  List<VaultKey> get rootVaults {
    final visited = <String>{};
    final nested = <String>{};
    void visit(String id) {
      if (!visited.add(id)) return;
      final children = _subVaultIds[id] ?? const <String>{};
      nested.addAll(children);
      children.forEach(visit);
    }

    for (final vault in _vaults) {
      visit(idOfKey(vault));
    }
    return [
      for (final vault in _vaults)
        if (!nested.contains(idOfKey(vault))) vault,
    ];
  }

  void rememberSubVaults(VaultKey parent, List<VaultKey> children) {
    final id = idOfKey(parent);
    final childIds = children.map(idOfKey).toSet();
    _subVaultsMap[id] = children;
    for (final child in children) {
      registerTags(child.tags);
    }
    if (setEquals(_subVaultIds[id], childIds)) return;
    _subVaultIds[id] = childIds;
    notifyListeners();
  }

  /// Публичные доски, которые на этом устройстве можно только читать.
  List<ReaderKey> get boards => List.unmodifiable(_boards);

  /// Идентификатор закреплённой доски (если есть).
  String? get pinnedId => _pinnedId;

  /// Закреплена ли доска (база [VaultKey] или публичная доска [ReaderKey]).
  bool isPinned(Object key) => _pinnedId != null && _pinnedId == idOfKey(key);

  /// Закреплённая база (если есть).
  VaultKey? get pinnedVault =>
      _vaults.where((v) => isPinned(v)).firstOrNull;

  /// Закреплённая публичная доска (если есть).
  ReaderKey? get pinnedBoard =>
      _boards.where((b) => isPinned(b)).firstOrNull;

  /// Закреплённый ключ: [VaultKey] или [ReaderKey], либо `null`.
  Object? get pinnedKey => pinnedVault ?? pinnedBoard;

  /// Переключает закрепление доски на этом устройстве. Если была закреплена
  /// эта же — открепляет. Если другая — закрепляет эту и открепляет старую.
  Future<void> togglePinned(Object key) async {
    if (isPinned(key)) {
      await setPinned(null);
    } else {
      await setPinned(key);
    }
  }

  /// Устанавливает или сбрасывает закреплённую доску на этом устройстве.
  Future<void> setPinned(Object? key) async {
    final nextId = key != null ? idOfKey(key) : null;
    if (_pinnedId == nextId) return;
    _pinnedId = nextId;
    await _store.savePinnedId(nextId);
    notifyListeners();
  }

  /// Детерминированный идентификатор доски, не зависящий от переименований.
  static String idOfKey(Object key) {
    if (key is VaultKey) {
      final hex = key.secret
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      return 'vault_${key.provider.code}_${key.isEncrypted ? 'enc' : 'plain'}_$hex';
    } else if (key is ReaderKey) {
      return 'board_${key.provider.code}_${key.locator}';
    }
    throw ArgumentError('Unsupported key type: $key');
  }

  Future<void> load() async {
    _vaults = await _store.loadAll();
    final savedTags = await _store.loadKnownTags();
    _knownTags.addAll(savedTags);
    final stored = await _readers?.loadAll();
    _boards = stored?.keys ?? const [];
    _customLabels = stored?.customLabels ?? const {};
    final savedPinned = await _store.loadPinnedId();
    if (savedPinned != null) {
      final exists = _vaults.any((v) => idOfKey(v) == savedPinned) ||
          _boards.any((b) => idOfKey(b) == savedPinned);
      _pinnedId = exists ? savedPinned : null;
      if (!exists) {
        await _store.savePinnedId(null);
      }
    } else {
      _pinnedId = null;
    }
    notifyListeners();
  }

  Future<VaultKey> create({
    required String label,
    required CloudProviderId provider,
    int maxFileSize = VaultKey.defaultMaxFileSize,
    bool isEncrypted = true,
    String? accountId,
    String? accountEmail,
    String? icon,
  }) async {
    final key = VaultKey.generate(
      provider: provider,
      label: label.trim(),
      maxFileSize: maxFileSize,
      isEncrypted: isEncrypted,
      accountId: accountId,
      accountEmail: accountEmail,
      icon: icon,
    );
    await _save([..._vaults, key]);
    return key;
  }

  /// Привязывает базу к конкретному аккаунту облака.
  Future<void> setVaultAccount(
    VaultKey key, {
    String? accountId,
    String? accountEmail,
  }) async {
    final current = _current(key) ?? key;
    await _replace(
      current.copyWith(accountId: accountId, accountEmail: accountEmail),
    );
  }

  /// Добавляет ключ базы из строки или QR-кода. Если такой ключ уже есть,
  /// возвращает существующий. Бросает [FormatException] для неверной строки.
  Future<VaultKey> importCode(String code) async {
    final key = _codec.decode(code);
    for (final existing in _vaults) {
      if (existing.sameVaultAs(key)) return existing;
    }
    await _save([..._vaults, key]);
    return key;
  }

  /// Добавляет ключ базы ([VaultKey]) или ключ читателя ([ReaderKey]) —
  /// какой из них, видно по строке.
  Future<Object> importAny(String code) async {
    if (!ReaderKeyCodec.looksLikeReaderKey(code)) return importCode(code);
    final key = _readerCodec.decode(code);
    for (final existing in _boards) {
      if (existing.sameBoardAs(key)) return existing;
    }
    await _saveBoards([..._boards, key]);
    return key;
  }

  String exportCode(VaultKey key) => _codec.encode(key);

  String exportBoardCode(ReaderKey key) => _readerCodec.encode(key);

  /// Новое название базы — на всех её устройствах: сначала в облако, потом
  /// сюда. Если записать в облако не удалось (например, оно не подключено),
  /// бросает ошибку облака и ничего не меняет.
  Future<void> rename(VaultKey key, String label) =>
      _change(key, (k) => k.copyWith(label: label.trim()));

  /// Новый лимит размера файла — так же, как [rename]. Уже загруженные
  /// файлы остаются, лимит действует для новых.
  Future<void> setMaxFileSize(VaultKey key, int maxFileSize) =>
      _change(key, (k) => k.copyWith(maxFileSize: maxFileSize));

  /// Новый значок базы (код из каталога или эмодзи, либо null для сброса) —
  /// синхронизируется через настройки в облаке.
  Future<void> setIcon(VaultKey key, String? icon) =>
      _change(key, (k) => k.copyWith(icon: icon, clearIcon: icon == null));

  /// Список тегов базы — синхронизируется через настройки в облаке.
  Future<void> setTags(VaultKey key, List<String> tags) =>
      _change(key, (k) => k.copyWith(tags: tags));

  /// Удаляет тег из глобального пула известных тегов, а также снимает его
  /// со всех баз пользователя и поддосок.
  Future<void> deleteTag(String tag) async {
    final norm = VaultKey.normalizeTag(tag);
    if (norm == null) return;
    final lower = norm.toLowerCase();
    final initialKnownLen = _knownTags.length;
    _knownTags.removeWhere((t) => t.toLowerCase() == lower);
    var changed = _knownTags.length != initialKnownLen;

    for (final v in [..._vaults]) {
      if (v.tags.any((t) => t.toLowerCase() == lower)) {
        final newTags = v.tags.where((t) => t.toLowerCase() != lower).toList();
        await setTags(v, newTags);
        changed = true;
      }
    }

    for (final entry in _subVaultsMap.entries) {
      final list = entry.value;
      var subChanged = false;
      final newList = <VaultKey>[];
      for (final child in list) {
        if (child.tags.any((t) => t.toLowerCase() == lower)) {
          final newTags = child.tags.where((t) => t.toLowerCase() != lower).toList();
          newList.add(child.copyWith(tags: newTags));
          subChanged = true;
        } else {
          newList.add(child);
        }
      }
      if (subChanged) {
        _subVaultsMap[entry.key] = newList;
        changed = true;
      }
    }

    if (changed) {
      await _store.saveKnownTags(_knownTags);
      notifyListeners();
    }
  }

  /// Переименовывает тег во всём глобальном пуле известных тегов, а также
  /// во всех базах пользователя и поддосках (без дубликатов при слиянии).
  /// Возвращает нормализованное новое имя тега или `null`, если изменений нет.
  Future<String?> renameTag(String oldTag, String newTag) async {
    final oldNorm = VaultKey.normalizeTag(oldTag);
    final newNorm = VaultKey.normalizeTag(newTag);
    if (oldNorm == null || newNorm == null || oldNorm == newNorm) return null;

    final oldLower = oldNorm.toLowerCase();
    final newLower = newNorm.toLowerCase();

    var changed = false;
    final currentKnown = _knownTags.toList();
    final nextKnown = _replaceTagInList(currentKnown, oldLower, newLower, newNorm);
    if (!nextKnown.any((t) => t == newNorm)) {
      nextKnown.add(newNorm);
    }
    if (!_listEquals(nextKnown, currentKnown)) {
      _knownTags
        ..clear()
        ..addAll(nextKnown);
      changed = true;
    }

    for (final v in [..._vaults]) {
      if (v.tags.any((t) => t.toLowerCase() == oldLower)) {
        final nextTags = _replaceTagInList(v.tags, oldLower, newLower, newNorm);
        await setTags(v, nextTags);
        changed = true;
      }
    }

    for (final entry in _subVaultsMap.entries) {
      final list = entry.value;
      var subChanged = false;
      final newList = <VaultKey>[];
      for (final child in list) {
        if (child.tags.any((t) => t.toLowerCase() == oldLower)) {
          final nextTags = _replaceTagInList(
            child.tags,
            oldLower,
            newLower,
            newNorm,
          );
          newList.add(child.copyWith(tags: nextTags));
          subChanged = true;
        } else {
          newList.add(child);
        }
      }
      if (subChanged) {
        _subVaultsMap[entry.key] = newList;
        changed = true;
      }
    }

    if (changed) {
      await _store.saveKnownTags(_knownTags);
      notifyListeners();
    }
    return newNorm;
  }

  static List<String> _replaceTagInList(
    List<String> tags,
    String oldLower,
    String newLower,
    String newTag,
  ) {
    final result = <String>[];
    var inserted = false;
    for (final t in tags) {
      final lower = t.toLowerCase();
      if (lower == oldLower || lower == newLower) {
        if (!inserted) {
          result.add(newTag);
          inserted = true;
        }
      } else {
        result.add(t);
      }
    }
    return result;
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _change(
    VaultKey key,
    VaultKey Function(VaultKey current) update,
  ) async {
    final next = update(_current(key) ?? key);
    await _settings?.saveSettings(
      next,
      VaultSettings(
        label: next.label,
        maxFileSize: next.maxFileSize,
        updatedAt: _clock().toUtc(),
        icon: next.icon,
        tags: next.tags,
      ),
    );
    await _replace(next);
  }

  /// Подтягивает настройки баз из облака: их могли поменять на другом
  /// устройстве. Базы без подключённого облака и ошибки сети пропускаются.
  Future<void> refreshSettings({VaultKey? only}) async {
    final settings = _settings;
    if (settings == null) return;
    for (final key in [..._vaults]) {
      if (only != null && !key.sameVaultAs(only)) continue;
      final VaultSettings? remote;
      try {
        remote = await settings.loadSettings(key);
      } catch (e) {
        debugPrint('Vault settings not refreshed: $e');
        continue;
      }
      // Ключ могли удалить или изменить, пока шёл запрос.
      final current = _current(key);
      if (remote == null || current == null || !remote.differsFrom(current)) {
        continue;
      }
      await _replace(
        current.copyWith(
          label: remote.label,
          maxFileSize: remote.maxFileSize,
          icon: remote.icon,
          clearIcon: remote.icon == null,
          tags: remote.tags,
        ),
      );
    }
  }

  VaultKey? _current(VaultKey key) =>
      _vaults.where((k) => k.sameVaultAs(key)).firstOrNull;

  Future<void> _replace(VaultKey next) =>
      _save([for (final k in _vaults) k.sameVaultAs(next) ? next : k]);

  /// Своё название доски: название от владельца его больше не меняет.
  Future<void> renameBoard(ReaderKey key, String label) => _saveBoards(
    [
      for (final k in _boards)
        k.sameBoardAs(key) ? k.copyWith(label: label.trim()) : k,
    ],
    customLabels: {..._customLabels, key.locator},
  );

  /// Текущее название доски на этом устройстве.
  String boardLabel(ReaderKey key) =>
      _boards.where((k) => k.sameBoardAs(key)).firstOrNull?.label ?? key.label;

  /// Владелец переименовал доску: название обновляется, если читатель не
  /// задал своё.
  Future<void> applyOwnerLabel(ReaderKey key, String ownerLabel) async {
    if (_customLabels.contains(key.locator)) return;
    final current = _boards.where((k) => k.sameBoardAs(key)).firstOrNull;
    if (current == null || current.label == ownerLabel) return;
    await _saveBoards([
      for (final k in _boards)
        k.sameBoardAs(key) ? k.copyWith(label: ownerLabel) : k,
    ]);
  }

  /// Удаляет ключ только с этого устройства. Данные в облаке остаются.
  Future<void> remove(VaultKey key) async {
    if (isPinned(key)) {
      await setPinned(null);
    }
    await _save(_vaults.where((k) => !k.sameVaultAs(key)).toList());
  }

  Future<void> removeBoard(ReaderKey key) async {
    if (isPinned(key)) {
      await setPinned(null);
    }
    await _saveBoards(
      _boards.where((k) => !k.sameBoardAs(key)).toList(),
      customLabels: _customLabels.difference({key.locator}),
    );
  }

  /// Сбрасывает ключи баз и читателей только на этом устройстве.
  /// Данные и учётные записи облаков не затрагиваются.
  Future<void> clearLocalKeys() async {
    await _store.saveAll(const []);
    await _store.savePinnedId(null);
    _pinnedId = null;
    final readers = _readers;
    if (readers != null) await readers.saveAll(const [], const {});
    _vaults = const [];
    _subVaultIds.clear();
    _boards = const [];
    _customLabels = const {};
    _knownTags.clear();
    await _store.saveKnownTags(const {});
    notifyListeners();
  }

  Future<void> _save(List<VaultKey> next) async {
    await _store.saveAll(next);
    _vaults = next;
    notifyListeners();
  }

  Future<void> _saveBoards(
    List<ReaderKey> next, {
    Set<String>? customLabels,
  }) async {
    final readers = _readers;
    if (readers == null) throw StateError('Boards are not available');
    final custom = customLabels ?? _customLabels;
    await readers.saveAll(next, custom);
    _boards = next;
    _customLabels = custom;
    notifyListeners();
  }
}
