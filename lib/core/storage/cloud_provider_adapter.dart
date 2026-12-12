import 'cloud_provider_id.dart';
import 'cloud_storage.dart';

/// Вызывается, когда облако выдало новые учётные данные (например, после
/// обновления токена). Их нужно сохранить вместо старых.
typedef CredentialsChanged = Future<void> Function(String credentials);

/// Точка подключения облачного сервиса к приложению.
///
/// Чтобы добавить новое облако, создайте реализацию этого интерфейса в
/// `providers/` и зарегистрируйте её в `CloudProviderRegistry` (см. `main.dart`).
abstract interface class CloudProviderAdapter {
  CloudProviderId get id;

  /// `false`, если в сборке не задан ключ приложения для этого облака.
  bool get isConfigured;

  /// Проводит вход пользователя и возвращает учётные данные в виде строки.
  /// Формат строки знает только сам адаптер.
  ///
  /// В вебе метод нужно вызывать прямо из обработчика нажатия: до открытия
  /// окна входа в нём не должно быть `await`.
  Future<String> signIn();

  CloudStorage createStorage(
    String credentials, {
    required CredentialsChanged onCredentialsChanged,
  });

  /// Запрашивает профиль пользователя (почту, имя) по учётным данным.
  /// Возвращает `null`, если провайдер не предоставляет профиль или произошла ошибка.
  Future<CloudAccountProfile?> fetchProfile(String credentials) =>
      Future.value(null);
}

/// Профиль пользователя в облачном сервисе (почта, имя).
class CloudAccountProfile {
  const CloudAccountProfile({this.email, this.displayName});

  final String? email;
  final String? displayName;
}

/// Облако со входом по почте и паролю прямо в приложении, без браузера.
/// [signIn] у такого облака не используется.
abstract interface class PasswordCloudAdapter implements CloudProviderAdapter {
  /// Бросает [SecondFactorRequiredException], если нужен код 2FA.
  Future<String> signInWithPassword({
    required String email,
    required String password,
    String? secondFactorCode,
  });
}

/// Облако на своём сервере: вход по адресу сервера, логину и паролю
/// (WebDAV). [signIn] и [signInWithPassword] у такого облака не используются.
abstract interface class ServerCloudAdapter implements PasswordCloudAdapter {
  /// Нужно ли поле «Регион» (S3).
  bool get hasRegion;

  /// Проверяет доступ к серверу и возвращает учётные данные строкой.
  /// Бросает [FormatException] для неверного адреса.
  Future<String> signInToServer({
    required String serverUrl,
    required String username,
    required String password,
    String? region,
  });

  /// Подпись аккаунта для списка: `логин@сервер`.
  String accountLabel({required String serverUrl, required String username});
}

/// Набор доступных облаков. Облака, которых нет в реестре, показываются в
/// интерфейсе как «скоро».
class CloudProviderRegistry {
  CloudProviderRegistry(Iterable<CloudProviderAdapter> adapters)
    : _adapters = {for (final a in adapters) a.id: a};

  final Map<CloudProviderId, CloudProviderAdapter> _adapters;

  bool supports(CloudProviderId id) => _adapters.containsKey(id);

  CloudProviderAdapter adapterFor(CloudProviderId id) {
    final adapter = _adapters[id];
    if (adapter == null) {
      throw UnsupportedError('${id.title} is not supported');
    }
    return adapter;
  }
}
