import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:transmitter/core/persistence/key_value_store.dart';
import 'package:transmitter/core/storage/cloud_connection_service.dart';
import 'package:transmitter/core/storage/cloud_provider_adapter.dart';
import 'package:transmitter/core/storage/cloud_provider_id.dart';
import 'package:transmitter/core/storage/cloud_storage.dart';
import 'package:transmitter/core/storage/in_memory_cloud_storage.dart';
import 'package:transmitter/features/cloud_connect/connect_cloud_screen.dart';
import 'package:transmitter/l10n/app_localizations.dart';

/// Облако со входом по паролю и кодом 2FA «123456».
class _PasswordAdapter implements PasswordCloudAdapter {
  final attempts = <(String, String, String?)>[];

  @override
  CloudProviderId get id => CloudProviderId.mega;

  @override
  bool get isConfigured => true;

  @override
  Future<String> signIn() => throw UnsupportedError('password only');

  @override
  Future<String> signInWithPassword({
    required String email,
    required String password,
    String? secondFactorCode,
  }) async {
    attempts.add((email, password, secondFactorCode));
    if (secondFactorCode != '123456') {
      throw const SecondFactorRequiredException();
    }
    return 'session';
  }

  @override
  Future<CloudAccountProfile?> fetchProfile(String credentials) async => null;

  @override
  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  }) => InMemoryCloudStorage();
}

void main() {
  testWidgets('MEGA: почта и пароль, затем код 2FA', (tester) async {
    final adapter = _PasswordAdapter();
    final service = CloudConnectionService(
      CloudProviderRegistry([adapter]),
      InMemoryKeyValueStore(),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: service,
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConnectCloudScreen(provider: CloudProviderId.mega),
        ),
      ),
    );

    expect(find.textContaining('Пароль не сохраняется'), findsOneWidget);
    expect(
      find.widgetWithText(TextField, 'Код двухфакторной аутентификации'),
      findsNothing,
    );

    await tester.enterText(find.widgetWithText(TextField, 'Почта'), 'me@x.org');
    await tester.enterText(find.widgetWithText(TextField, 'Пароль'), 'secret');
    await tester.tap(find.text('Войти в MEGA'));
    await tester.pumpAndSettle();

    expect(
      find.text('Введите код из приложения-аутентификатора'),
      findsOneWidget,
    );
    final codeField = find.widgetWithText(
      TextField,
      'Код двухфакторной аутентификации',
    );
    expect(codeField, findsOneWidget);

    await tester.enterText(codeField, '123456');
    await tester.tap(find.text('Войти в MEGA'));
    await tester.pumpAndSettle();

    expect(adapter.attempts, [
      ('me@x.org', 'secret', null),
      ('me@x.org', 'secret', '123456'),
    ]);
    expect(service.isConnected(CloudProviderId.mega), isTrue);
  });

  testWidgets('WebDAV: адрес сервера, логин и пароль', (tester) async {
    final adapter = _ServerAdapter();
    final service = CloudConnectionService(
      CloudProviderRegistry([adapter]),
      InMemoryKeyValueStore(),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: service,
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConnectCloudScreen(provider: CloudProviderId.webdav),
        ),
      ),
    );

    expect(find.textContaining('Подключите свой сервер'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Адрес сервера'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Почта'), findsNothing);

    await tester.enterText(
      find.widgetWithText(TextField, 'Адрес сервера'),
      'https://dav.example.com/dav',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Логин'), 'me');
    await tester.enterText(find.widgetWithText(TextField, 'Пароль'), 'secret');
    await tester.tap(find.text('Войти в WebDAV'));
    await tester.pumpAndSettle();

    expect(adapter.attempts, [('https://dav.example.com/dav', 'me', 'secret')]);
    expect(service.isConnected(CloudProviderId.webdav), isTrue);
  });

  testWidgets('S3: адрес с бакетом, ключи и регион', (tester) async {
    final adapter = _ServerAdapter(id: CloudProviderId.s3);
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = CloudConnectionService(
      CloudProviderRegistry([adapter]),
      InMemoryKeyValueStore(),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: service,
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConnectCloudScreen(provider: CloudProviderId.s3),
        ),
      ),
    );

    expect(find.textContaining('S3-совместимое хранилище'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Адрес сервера'),
      'https://s3.example.com/bucket',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Ключ доступа (Access key ID)'),
      'AK',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Секретный ключ (Secret access key)'),
      'SK',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Регион (необязательно)'),
      'eu-1',
    );
    await tester.tap(find.text('Войти в S3'));
    await tester.pumpAndSettle();

    expect(adapter.attempts, [('https://s3.example.com/bucket', 'AK', 'SK')]);
    expect(adapter.lastRegion, 'eu-1');
    expect(service.isConnected(CloudProviderId.s3), isTrue);
  });
}

/// Облако на своём сервере (как WebDAV).
class _ServerAdapter implements ServerCloudAdapter {
  _ServerAdapter({this.id = CloudProviderId.webdav});

  final attempts = <(String, String, String)>[];
  String? lastRegion;

  @override
  final CloudProviderId id;

  @override
  bool get isConfigured => true;

  @override
  bool get hasRegion => id == CloudProviderId.s3;

  @override
  Future<String> signIn() => throw UnsupportedError('server only');

  @override
  Future<String> signInWithPassword({
    required String email,
    required String password,
    String? secondFactorCode,
  }) => throw UnsupportedError('server only');

  @override
  Future<String> signInToServer({
    required String serverUrl,
    required String username,
    required String password,
    String? region,
  }) async {
    attempts.add((serverUrl, username, password));
    lastRegion = region;
    return 'creds';
  }

  @override
  String accountLabel({required String serverUrl, required String username}) =>
      '$username@dav.example.com';

  @override
  Future<CloudAccountProfile?> fetchProfile(String credentials) async => null;

  @override
  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  }) => InMemoryCloudStorage();
}
