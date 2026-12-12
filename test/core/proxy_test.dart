import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transmitter/core/network/proxy_config.dart';
import 'package:transmitter/core/network/proxy_http_client.dart';

/// Минимальный локальный SOCKS5-сервер (RFC 1928 + RFC 1929) для проверки
/// туннелирования реальных HTTP-запросов через [ProxyHttpClient].
class _FakeSocks5Server {
  _FakeSocks5Server({this.expectedUser, this.expectedPass});

  final String? expectedUser;
  final String? expectedPass;
  late ServerSocket _server;
  int connections = 0;

  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close();

  Future<void> _handle(Socket client) async {
    connections++;
    final buf = <int>[];
    final controller = StreamController<List<int>>.broadcast();
    final sub = client.listen(
      (data) {
        buf.addAll(data);
        controller.add(data);
      },
      onDone: controller.close,
      onError: (_) => controller.close(),
    );

    Future<List<int>> readExact(int n) async {
      while (buf.length < n) {
        await controller.stream.first;
      }
      final out = buf.sublist(0, n);
      buf.removeRange(0, n);
      return out;
    }

    try {
      // 1. Приветствие.
      final head = await readExact(2);
      final nMethods = head[1];
      final methods = await readExact(nMethods);

      final requireAuth = expectedUser != null;
      if (requireAuth) {
        if (!methods.contains(0x02)) {
          client.add([0x05, 0xFF]);
          await client.close();
          return;
        }
        client.add([0x05, 0x02]);
        // 2. Авторизация RFC 1929.
        final authHead = await readExact(2);
        final user = utf8.decode(await readExact(authHead[1]));
        final pLen = (await readExact(1))[0];
        final pass = utf8.decode(await readExact(pLen));
        if (user != expectedUser || pass != expectedPass) {
          client.add([0x01, 0x01]);
          await client.close();
          return;
        }
        client.add([0x01, 0x00]);
      } else {
        client.add([0x05, 0x00]);
      }

      // 3. Запрос CONNECT.
      final reqHead = await readExact(4);
      final atyp = reqHead[3];
      String host;
      if (atyp == 0x03) {
        final len = (await readExact(1))[0];
        host = utf8.decode(await readExact(len));
      } else if (atyp == 0x01) {
        final ip = await readExact(4);
        host = ip.join('.');
      } else {
        client.add([0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
        await client.close();
        return;
      }
      final portBytes = await readExact(2);
      final targetPort = (portBytes[0] << 8) | portBytes[1];

      final upstream = await Socket.connect(host, targetPort);
      // 4. Успешный ответ CONNECT.
      client.add([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]);

      if (buf.isNotEmpty) {
        upstream.add(List<int>.from(buf));
        buf.clear();
      }
      unawaited(
        controller.stream.listen(
          upstream.add,
          onDone: upstream.close,
          onError: (_) => upstream.destroy(),
        ).asFuture<void>(),
      );
      upstream.listen(
        client.add,
        onDone: client.close,
        onError: (_) => client.destroy(),
      );
    } catch (_) {
      await sub.cancel();
      client.destroy();
    }
  }
}

void main() {
  group('ProxyConfig', () {
    test('кодируется и читается обратно', () {
      const cfg = ProxyConfig(
        type: ProxyType.socks5,
        host: '127.0.0.1',
        port: 1080,
        username: 'user',
        password: 'pw',
      );
      expect(cfg.isEnabled, isTrue);
      expect(cfg.hasCredentials, isTrue);
      expect(cfg.displayAddress, '127.0.0.1:1080');

      final back = ProxyConfig.decode(cfg.encode());
      expect(back, cfg);
    });

    test('none и невалидный порт считаются выключенными', () {
      expect(ProxyConfig.none.isEnabled, isFalse);
      expect(
        const ProxyConfig(type: ProxyType.http, host: '127.0.0.1', port: 0)
            .isEnabled,
        isFalse,
      );
      expect(
        const ProxyConfig(type: ProxyType.http, host: '', port: 8080).isEnabled,
        isFalse,
      );
    });
  });

  group('ProxyHttpClient', () {
    test('HTTP-прокси направляет запросы через прокси-сервер', () async {
      final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxyServer.close);

      Uri? seenUri;
      proxyServer.listen((req) {
        seenUri = req.requestedUri;
        req.response
          ..statusCode = 200
          ..write('via-http-proxy')
          ..close();
      });

      final client = ProxyHttpClient(
        initial: ProxyConfig(
          type: ProxyType.http,
          host: '127.0.0.1',
          port: proxyServer.port,
        ),
      );
      addTearDown(client.close);

      final response = await client.get(Uri.parse('http://example.test/hello'));
      expect(response.statusCode, 200);
      expect(response.body, 'via-http-proxy');
      expect(seenUri?.host, 'example.test');
      expect(seenUri?.path, '/hello');
    });

    test('SOCKS5 без авторизации туннелирует HTTP-запрос до целевого сервера', () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(target.close);
      target.listen((req) {
        req.response
          ..statusCode = 200
          ..write('ok-via-socks5:${req.uri.path}')
          ..close();
      });

      final socks = _FakeSocks5Server();
      await socks.start();
      addTearDown(socks.close);

      final client = ProxyHttpClient(
        initial: ProxyConfig(
          type: ProxyType.socks5,
          host: '127.0.0.1',
          port: socks.port,
        ),
      );
      addTearDown(client.close);

      final res = await client.get(
        Uri.parse('http://127.0.0.1:${target.port}/ping'),
      );
      expect(res.statusCode, 200);
      expect(res.body, 'ok-via-socks5:/ping');
      expect(socks.connections, greaterThanOrEqualTo(1));
    });

    test('SOCKS5 с авторизацией по логину и паролю (RFC 1929)', () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(target.close);
      target.listen((req) {
        req.response
          ..statusCode = 200
          ..write('authed-ok')
          ..close();
      });

      final socks = _FakeSocks5Server(expectedUser: 'alice', expectedPass: 's3cr3t');
      await socks.start();
      addTearDown(socks.close);

      final client = ProxyHttpClient(
        initial: ProxyConfig(
          type: ProxyType.socks5,
          host: '127.0.0.1',
          port: socks.port,
          username: 'alice',
          password: 's3cr3t',
        ),
      );
      addTearDown(client.close);

      final res = await client.get(
        Uri.parse('http://127.0.0.1:${target.port}/data'),
      );
      expect(res.statusCode, 200);
      expect(res.body, 'authed-ok');

      // Смена пароля на неверный на лету должна отклоняться SOCKS5-сервером.
      client.updateConfig(
        ProxyConfig(
          type: ProxyType.socks5,
          host: '127.0.0.1',
          port: socks.port,
          username: 'alice',
          password: 'wrong',
        ),
      );
      await expectLater(
        client.get(Uri.parse('http://127.0.0.1:${target.port}/data')),
        throwsA(isA<Exception>()),
      );
    });
  });
}
