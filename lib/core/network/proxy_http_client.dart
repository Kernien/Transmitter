import 'package:http/http.dart' as http;

import 'proxy_config.dart';
import 'proxy_http_client_web.dart'
    if (dart.library.io) 'proxy_http_client_io.dart'
    as impl;

/// HTTP-клиент с поддержкой динамического переключения прокси (HTTP / SOCKS5)
/// без перезапуска приложения. В вебе работает как обычный [http.Client].
abstract class ProxyHttpClient extends http.BaseClient {
  ProxyHttpClient.protected();

  /// Поддерживается ли ручная настройка прокси на текущей платформе.
  static bool get isSupported => impl.isProxySupported;

  /// Создаёт платформенный клиент.
  factory ProxyHttpClient({ProxyConfig initial = ProxyConfig.none}) =>
      impl.createProxyHttpClient(initial: initial);

  /// Применяет новые настройки прокси ко всем последующим запросам.
  void updateConfig(ProxyConfig config);
}
