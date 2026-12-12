import 'package:flutter/foundation.dart';

import '../core/network/proxy_config.dart';
import '../core/network/proxy_http_client.dart';
import '../core/persistence/key_value_store.dart';

/// Управление настройками прокси-сервера (HTTP / SOCKS5).
/// Хранится только на этом устройстве и применяется ко всем сетевым запросам.
class ProxyController extends ChangeNotifier {
  ProxyController(
    this._store, {
    this.onChanged,
    bool? isAvailable,
  }) : isAvailable = isAvailable ?? ProxyHttpClient.isSupported;

  static const String _storeKey = 'ui_proxy_config';

  final SecureKeyValueStore _store;
  final void Function(ProxyConfig config)? onChanged;

  /// Доступна ли настройка прокси на этой платформе (`false` в вебе).
  final bool isAvailable;

  ProxyConfig _config = ProxyConfig.none;

  ProxyConfig get config => _config;

  Future<void> load() async {
    final stored = await _store.read(_storeKey);
    if (stored != null && stored.isNotEmpty) {
      try {
        _config = ProxyConfig.decode(stored);
      } catch (_) {
        _config = ProxyConfig.none;
      }
    }
    onChanged?.call(_config);
    notifyListeners();
  }

  Future<void> save(ProxyConfig config) async {
    final normalized = config.type == ProxyType.none
        ? ProxyConfig.none
        : ProxyConfig(
            type: config.type,
            host: config.host.trim(),
            port: config.port,
            username: config.username,
            password: config.password,
          );
    _config = normalized;
    if (normalized == ProxyConfig.none) {
      await _store.delete(_storeKey);
    } else {
      await _store.write(_storeKey, normalized.encode());
    }
    onChanged?.call(_config);
    notifyListeners();
  }
}
