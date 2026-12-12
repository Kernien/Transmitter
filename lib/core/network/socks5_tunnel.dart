import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'proxy_config.dart';

/// Устанавливает TCP-соединение с [targetHost]:[targetPort] через SOCKS5-прокси
/// (RFC 1928, опциональная авторизация по логину и паролю по RFC 1929) и
/// возвращает нативный [ConnectionTask<Socket>] для [HttpClient.connectionFactory].
/// Для HTTPS-запросов [HttpClient] сам выполняет TLS-рукопожатие поверх
/// возвращённого сокета.
Future<ConnectionTask<Socket>> startSocks5Connect({
  required ProxyConfig proxy,
  required String targetHost,
  required int targetPort,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final raw = await RawSocket.connect(proxy.host, proxy.port, timeout: timeout);
  final reader = _RawSocketReader(raw);

  try {
    // 1. Приветствие: версия 5 + поддерживаемые методы авторизации.
    final useAuth = proxy.hasCredentials;
    if (useAuth) {
      raw.write(Uint8List.fromList([0x05, 0x02, 0x00, 0x02]));
    } else {
      raw.write(Uint8List.fromList([0x05, 0x01, 0x00]));
    }

    final greeting = await reader.readExact(2, timeout);
    if (greeting[0] != 0x05) {
      throw SocketException('SOCKS5: invalid protocol version ${greeting[0]}');
    }
    final method = greeting[1];
    if (method == 0xFF) {
      throw const SocketException('SOCKS5: no acceptable authentication method');
    }

    // 2. Авторизация по логину/паролю (RFC 1929), если сервер её выбрал.
    if (method == 0x02) {
      final userBytes = utf8.encode(proxy.username);
      final passBytes = utf8.encode(proxy.password);
      if (userBytes.length > 255 || passBytes.length > 255) {
        throw const SocketException('SOCKS5: credentials exceed 255 bytes');
      }
      final authReq = BytesBuilder(copy: false)
        ..addByte(0x01)
        ..addByte(userBytes.length)
        ..add(userBytes)
        ..addByte(passBytes.length)
        ..add(passBytes);
      raw.write(authReq.takeBytes());

      final authResp = await reader.readExact(2, timeout);
      if (authResp[1] != 0x00) {
        throw const SocketException('SOCKS5: authentication failed');
      }
    } else if (method != 0x00) {
      throw SocketException('SOCKS5: unsupported auth method $method');
    }

    // 3. Запрос CONNECT с доменным именем (ATYP = 0x03), чтобы DNS резолвился на прокси.
    final hostBytes = utf8.encode(targetHost);
    if (hostBytes.length > 255) {
      throw const SocketException('SOCKS5: target host name too long');
    }
    final connectReq = BytesBuilder(copy: false)
      ..add([0x05, 0x01, 0x00, 0x03])
      ..addByte(hostBytes.length)
      ..add(hostBytes)
      ..addByte((targetPort >> 8) & 0xFF)
      ..addByte(targetPort & 0xFF);
    raw.write(connectReq.takeBytes());

    // 4. Чтение ответа CONNECT.
    final header = await reader.readExact(4, timeout);
    if (header[0] != 0x05 || header[1] != 0x00) {
      throw SocketException('SOCKS5: CONNECT failed (reply code ${header[1]})');
    }
    switch (header[3]) {
      case 0x01: // IPv4 + port
        await reader.readExact(4 + 2, timeout);
      case 0x03: // Domain + port
        final len = (await reader.readExact(1, timeout))[0];
        await reader.readExact(len + 2, timeout);
      case 0x04: // IPv6 + port
        await reader.readExact(16 + 2, timeout);
      default:
        throw SocketException('SOCKS5: unknown address type ${header[3]}');
    }
  } catch (_) {
    await reader.cancel();
    raw.close();
    rethrow;
  }

  // 5. Локальный одноразовый loopback-мост, чтобы вернуть нативный
  // ConnectionTask<Socket> через Socket.startConnect.
  final bridgeServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  unawaited(
    bridgeServer.first
        .then((serverSocket) async {
          await bridgeServer.close();
          final leftover = reader.takeLeftover();
          if (leftover.isNotEmpty) {
            serverSocket.add(leftover);
          }
          reader.pipeTo(serverSocket);
          serverSocket.listen(
            (data) {
              try {
                var offset = 0;
                while (offset < data.length) {
                  final written = raw.write(data, offset, data.length - offset);
                  if (written == 0) break;
                  offset += written;
                }
              } catch (_) {
                raw.close();
                serverSocket.destroy();
              }
            },
            onDone: () {
              try {
                raw.shutdown(SocketDirection.send);
              } catch (_) {
                raw.close();
              }
            },
            onError: (_) {
              raw.close();
              serverSocket.destroy();
            },
          );
        })
        .catchError((_) async {
          await bridgeServer.close();
          await reader.cancel();
          raw.close();
        }),
  );

  return Socket.startConnect(InternetAddress.loopbackIPv4, bridgeServer.port);
}

/// Буферизированное чтение точного числа байт из [RawSocket] с последующей
/// передачей всех оставшихся данных в [Socket].
class _RawSocketReader {
  _RawSocketReader(this._raw) {
    _sub = _raw.listen(_onEvent, onError: _onError, onDone: _onDone);
  }

  final RawSocket _raw;
  late final StreamSubscription<RawSocketEvent> _sub;
  final List<int> _buffer = [];
  Completer<void>? _waiter;
  Object? _error;
  bool _closed = false;
  Socket? _target;

  void _onEvent(RawSocketEvent event) {
    if (event == RawSocketEvent.read) {
      final data = _raw.read();
      if (data == null || data.isEmpty) return;
      final target = _target;
      if (target != null) {
        target.add(data);
      } else {
        _buffer.addAll(data);
        _wake();
      }
    } else if (event == RawSocketEvent.readClosed ||
        event == RawSocketEvent.closed) {
      _closed = true;
      _wake();
      _target?.close();
    }
  }

  void _onError(Object error) {
    _error = error;
    _wake();
    _target?.destroy();
  }

  void _onDone() {
    _closed = true;
    _wake();
    _target?.close();
  }

  void _wake() {
    final w = _waiter;
    if (w != null && !w.isCompleted) {
      _waiter = null;
      w.complete();
    }
  }

  Future<Uint8List> readExact(int count, Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (_buffer.length < count) {
      if (_error != null) throw _error!;
      if (_closed) {
        throw const SocketException('SOCKS5: unexpected end of stream');
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw const SocketException('SOCKS5: handshake timeout');
      }
      _waiter ??= Completer<void>();
      await _waiter!.future.timeout(remaining);
    }
    final result = Uint8List.fromList(_buffer.sublist(0, count));
    _buffer.removeRange(0, count);
    return result;
  }

  Uint8List takeLeftover() {
    final data = Uint8List.fromList(_buffer);
    _buffer.clear();
    return data;
  }

  void pipeTo(Socket target) {
    _target = target;
    if (_closed) {
      target.close();
    }
  }

  Future<void> cancel() => _sub.cancel();
}
