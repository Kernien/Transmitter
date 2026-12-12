import 'package:http/http.dart' as http;

import 'proxy_config.dart';
import 'proxy_http_client.dart';

bool get isProxySupported => false;

ProxyHttpClient createProxyHttpClient({
  ProxyConfig initial = ProxyConfig.none,
}) => _WebProxyHttpClient();

class _WebProxyHttpClient extends ProxyHttpClient {
  _WebProxyHttpClient() : super.protected();

  final http.Client _inner = http.Client();

  @override
  void updateConfig(ProxyConfig config) {}

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    _inner.close();
    super.close();
  }
}
