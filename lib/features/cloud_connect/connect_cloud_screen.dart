import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/l10n.dart';
import '../../app/widgets/content_width.dart';
import '../../core/auth/auth_browser.dart';
import '../../core/errors/app_error.dart';
import '../../core/storage/cloud_connection_service.dart';
import '../../core/storage/cloud_provider_adapter.dart';
import '../../core/storage/cloud_provider_id.dart';
import '../../core/storage/cloud_storage.dart';

/// Вход в облако на этом устройстве. Возвращает `true` при успехе.
class ConnectCloudScreen extends StatefulWidget {
  const ConnectCloudScreen({super.key, required this.provider});

  final CloudProviderId provider;

  @override
  State<ConnectCloudScreen> createState() => _ConnectCloudScreenState();
}

class _ConnectCloudScreenState extends State<ConnectCloudScreen> {
  bool _busy = false;
  Object? _error;

  /// Номер попытки: результат отменённой попытки игнорируется.
  int _attempt = 0;

  // Вход по паролю (MEGA) или на свой сервер (WebDAV).
  final _serverUrl = TextEditingController();
  final _region = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _showPassword = false;
  bool _needsCode = false;

  @override
  void dispose() {
    _serverUrl.dispose();
    _region.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final errorColor = Theme.of(context).colorScheme.error;
    final adapter = context.read<CloudConnectionService>().adapterFor(
      widget.provider,
    );
    final title = widget.provider.title;
    final withPassword = adapter is PasswordCloudAdapter;
    final withServer = adapter is ServerCloudAdapter;

    return CenteredPageFrame(
      maxWidth: 600,
      child: Scaffold(
        appBar: AppBar(title: Text(l.connectTitle(title))),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              widget.provider == CloudProviderId.s3
                  ? l.s3SignInExplanation
                  : withServer
                  ? l.serverSignInExplanation(title)
                  : withPassword
                  ? l.passwordSignInExplanation(title)
                  : l.connectExplanation(title),
            ),
            const SizedBox(height: 24),
            if (!adapter.isConfigured)
              Text(
                l.cloudNotConfigured(title),
                style: TextStyle(color: errorColor),
              )
            else if (withPassword)
              ..._passwordForm(l, title, withServer: withServer)
            else if (_busy) ...[
              const Center(child: CircularProgressIndicator()),
              const SizedBox(height: 16),
              Text(l.finishSignInInBrowser, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              TextButton(onPressed: _cancel, child: Text(l.cancel)),
            ] else
              FilledButton.icon(
                icon: const Icon(Icons.login),
                label: Text(l.signInTo(title)),
                onPressed: _connect,
              ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(_errorText(l, _error!), style: TextStyle(color: errorColor)),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _passwordForm(
    AppLocalizations l,
    String title, {
    bool withServer = false,
  }) {
    final s3 = widget.provider == CloudProviderId.s3;
    return [
    AutofillGroup(
      child: Column(
        children: [
          if (withServer) ...[
            TextField(
              controller: _serverUrl,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: l.serverUrlLabel,
                hintText: s3 ? l.s3EndpointHint : l.serverUrlHint,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _email,
            enabled: !_busy,
            keyboardType: withServer
                ? TextInputType.text
                : TextInputType.emailAddress,
            autocorrect: !withServer,
            autofillHints: [
              withServer ? AutofillHints.username : AutofillHints.email,
            ],
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: s3
                  ? l.accessKeyLabel
                  : withServer
                  ? l.usernameLabel
                  : l.emailLabel,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _password,
            enabled: !_busy,
            obscureText: !_showPassword,
            autofillHints: const [AutofillHints.password],
            textInputAction: _needsCode || s3
                ? TextInputAction.next
                : TextInputAction.done,
            onSubmitted: (_) {
              if (!_needsCode && !s3) _connectWithPassword();
            },
            decoration: InputDecoration(
              labelText: s3 ? l.secretKeyLabel : l.passwordLabel,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _showPassword ? l.hidePassword : l.showPassword,
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
          ),
          if (s3) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _region,
              enabled: !_busy,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _connectWithPassword(),
              decoration: InputDecoration(
                labelText: l.regionLabel,
                hintText: 'us-east-1',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ],
      ),
    ),
    if (_needsCode) ...[
      const SizedBox(height: 16),
      TextField(
        controller: _code,
        enabled: !_busy,
        autofocus: true,
        keyboardType: TextInputType.number,
        autofillHints: const [AutofillHints.oneTimeCode],
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _connectWithPassword(),
        decoration: InputDecoration(
          labelText: l.secondFactorCodeLabel,
          border: const OutlineInputBorder(),
        ),
      ),
    ],
    const SizedBox(height: 24),
    if (_busy) ...[
      const Center(child: CircularProgressIndicator()),
      const SizedBox(height: 16),
      Text(l.signingIn, textAlign: TextAlign.center),
    ] else
      FilledButton.icon(
        icon: const Icon(Icons.login),
        label: Text(l.signInTo(title)),
        onPressed: _connectWithPassword,
      ),
  ];
  }

  /// Понятные ошибки — как есть, остальные — «Не удалось подключиться: …».
  static String _errorText(AppLocalizations l, Object error) =>
      error is CodedError ? l.describeError(error) : l.connectFailed('$error');

  void _connect() {
    // connect() вызывается до setState и без await перед ним: в вебе окно
    // входа должно открыться прямо в обработчике нажатия.
    final future = context.read<CloudConnectionService>().connect(
      widget.provider,
    );
    _await(future);
  }

  void _connectWithPassword() {
    if (_busy) return;
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) return;
    final service = context.read<CloudConnectionService>();
    final Future<void> future;
    if (service.adapterFor(widget.provider) is ServerCloudAdapter) {
      final serverUrl = _serverUrl.text.trim();
      if (serverUrl.isEmpty) return;
      future = service.connectToServer(
        widget.provider,
        serverUrl: serverUrl,
        username: email,
        password: password,
        region: _region.text,
      );
    } else {
      future = service.connectWithPassword(
        widget.provider,
        email: email,
        password: password,
        secondFactorCode: _needsCode ? _code.text : null,
      );
    }
    _await(future);
  }

  Future<void> _await(Future<void> future) async {
    final attempt = ++_attempt;
    setState(() {
      _busy = true;
      _error = null;
    });
    Object? error;
    try {
      await future;
    } on AuthCancelledException {
      error = null;
    } catch (e) {
      error = e;
    }
    if (!mounted || attempt != _attempt) return;
    if (error == null &&
        context.read<CloudConnectionService>().isConnected(widget.provider)) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
      if (error is SecondFactorRequiredException) {
        _needsCode = true;
      } else if (error != null) {
        if (_needsCode) {
          _code.clear();
        } else {
          _password.clear();
        }
      }
    });
  }

  void _cancel() => setState(() {
    _attempt++;
    _busy = false;
  });
}
