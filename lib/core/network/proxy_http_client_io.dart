import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'proxy_config.dart';
import 'proxy_http_client.dart';
import 'socks5_tunnel.dart';

bool get isProxySupported => true;

ProxyHttpClient createProxyHttpClient({
  ProxyConfig initial = ProxyConfig.none,
}) => _IoProxyHttpClient(initial: initial);

class _IoProxyHttpClient extends ProxyHttpClient {
  _IoProxyHttpClient({ProxyConfig initial = ProxyConfig.none})
    : _config = initial,
      _inner = _buildClient(initial),
      super.protected();

  ProxyConfig _config;
  http.Client _inner;

  @override
  void updateConfig(ProxyConfig config) {
    if (_config == config) return;
    _config = config;
    final old = _inner;
    _inner = _buildClient(config);
    old.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    _inner.close();
    super.close();
  }

  static http.Client _buildClient(ProxyConfig config) {
    final io = HttpClient();
    if (!config.isEnabled) {
      return IOClient(io);
    }
    switch (config.type) {
      case ProxyType.none:
        return IOClient(io);
      case ProxyType.http:
        io.findProxy = (_) => 'PROXY ${config.host.trim()}:${config.port}';
        if (config.hasCredentials) {
          io.addProxyCredentials(
            config.host.trim(),
            config.port,
            '',
            HttpClientBasicCredentials(config.username, config.password),
          );
        }
        return IOClient(io);
      case ProxyType.socks5:
        // Отключаем системный HTTP-прокси, чтобы трафик шёл через connectionFactory.
        io.findProxy = (_) => 'DIRECT';
        io.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
          final port = uri.hasPort
              ? uri.port
              : (uri.scheme == 'https' ? 443 : 80);
          return startSocks5Connect(
            proxy: config,
            targetHost: uri.host,
            targetPort: port,
          );
        };
        return IOClient(io);
    }
  }
}
