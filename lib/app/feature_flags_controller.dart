import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../core/persistence/key_value_store.dart';

/// Продвинутые модули интерфейса, которые можно включать и выключать в настройках.
///
/// По умолчанию выключены (чистый интерфейс для базовых сценариев), но
/// автоматически активируются для конкретной доски, если на ней уже используются
/// (например, при импорте чужой доски с поддосками, папками или тегами).
enum AppFeature {
  /// Вложенные поддоски (Sub-boards).
  subVaults,

  /// Отправка целых папок с сохранением структуры.
  folders,

  /// Теги и метки для досок, постов, файлов и папок.
  tags,
}

/// Управление видимостью продвинутых функций приложения.
/// Хранится только на этом устройстве, как тема и язык.
class FeatureFlagsController extends ChangeNotifier {
  FeatureFlagsController(this._store);

  static const String _storeKey = 'ui_feature_flags';

  final SecureKeyValueStore _store;

  final Map<AppFeature, bool> _enabled = {
    AppFeature.subVaults: false,
    AppFeature.folders: false,
    AppFeature.tags: false,
  };

  bool get subVaults => _enabled[AppFeature.subVaults] ?? false;
  bool get folders => _enabled[AppFeature.folders] ?? false;
  bool get tags => _enabled[AppFeature.tags] ?? false;

  bool isEnabled(AppFeature feature) => _enabled[feature] ?? false;

  int get enabledCount => _enabled.values.where((v) => v).length;

  /// Адаптивная проверка: модуль активен, если включён в настройках
  /// ИЛИ уже используется на этой доске.
  bool isSubVaultsActive({bool hasExisting = false}) =>
      subVaults || hasExisting;

  bool isFoldersActive({bool hasExisting = false}) => folders || hasExisting;

  bool isTagsActive({bool hasExisting = false}) => tags || hasExisting;

  Future<void> load() async {
    final stored = await _store.read(_storeKey);
    if (stored != null && stored.isNotEmpty) {
      try {
        final decoded = jsonDecode(stored);
        if (decoded is Map<String, dynamic>) {
          for (final feature in AppFeature.values) {
            final value = decoded[feature.name];
            if (value is bool) {
              _enabled[feature] = value;
            }
          }
        }
      } catch (_) {
        // Повреждённая запись — оставляем значения по умолчанию.
      }
    }
    notifyListeners();
  }

  Future<void> setEnabled(AppFeature feature, bool enabled) async {
    if (_enabled[feature] == enabled) return;
    _enabled[feature] = enabled;
    await _save();
    notifyListeners();
  }

  Future<void> setAll(bool enabled) async {
    var changed = false;
    for (final feature in AppFeature.values) {
      if (_enabled[feature] != enabled) {
        _enabled[feature] = enabled;
        changed = true;
      }
    }
    if (!changed) return;
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    final payload = {
      for (final entry in _enabled.entries) entry.key.name: entry.value,
    };
    await _store.write(_storeKey, jsonEncode(payload));
  }
}

/// Удобное чтение флагов из контекста виджета.
/// Если [FeatureFlagsController] не передан в дерево (например, в изолированных
/// виджет-тестах), все модули считаются видимыми для обратной совместимости.
extension FeatureFlagsContext on BuildContext {
  FeatureFlagsController? _flags({required bool listen}) {
    try {
      return Provider.of<FeatureFlagsController?>(this, listen: listen);
    } on ProviderNotFoundException {
      return null;
    }
  }

  bool isSubVaultsVisible({bool hasExisting = false, bool listen = true}) {
    final controller = _flags(listen: listen);
    if (controller == null) return true;
    return controller.isSubVaultsActive(hasExisting: hasExisting);
  }

  bool isFoldersVisible({bool hasExisting = false, bool listen = true}) {
    final controller = _flags(listen: listen);
    if (controller == null) return true;
    return controller.isFoldersActive(hasExisting: hasExisting);
  }

  bool isTagsVisible({bool hasExisting = false, bool listen = true}) {
    final controller = _flags(listen: listen);
    if (controller == null) return true;
    return controller.isTagsActive(hasExisting: hasExisting);
  }
}
