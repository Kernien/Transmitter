import 'dart:convert';

/// Тип прокси-сервера для сетевых запросов приложения.
enum ProxyType {
  none,
  http,
  socks5;

  static ProxyType fromName(String? value) => values.firstWhere(
    (t) => t.name == value,
    orElse: () => ProxyType.none,
  );
}

/// Настройки прокси-сервера (HTTP или SOCKS5).
class ProxyConfig {
  const ProxyConfig({
    this.type = ProxyType.none,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
  });

  static const ProxyConfig none = ProxyConfig();

  final ProxyType type;
  final String host;
  final int port;
  final String username;
  final String password;

  bool get isEnabled =>
      type != ProxyType.none && host.trim().isNotEmpty && port > 0 && port <= 65535;

  bool get hasCredentials => username.isNotEmpty || password.isNotEmpty;

  String get displayAddress => '${host.trim()}:$port';

  String encode() => jsonEncode({
    't': type.name,
    'h': host.trim(),
    'p': port,
    'u': username,
    'w': password,
  });

  factory ProxyConfig.decode(String raw) {
    final json = jsonDecode(raw);
    if (json is! Map<String, dynamic>) return ProxyConfig.none;
    return ProxyConfig(
      type: ProxyType.fromName(json['t'] as String?),
      host: (json['h'] as String? ?? '').trim(),
      port: (json['p'] as num?)?.toInt() ?? 0,
      username: json['u'] as String? ?? '',
      password: json['w'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProxyConfig &&
      other.type == type &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.password == password;

  @override
  int get hashCode => Object.hash(type, host, port, username, password);
}
