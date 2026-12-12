import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/l10n.dart';
import '../../app/proxy_controller.dart';
import '../../core/network/proxy_config.dart';

/// Краткая подпись текущего состояния прокси для экрана настроек.
String proxySummary(AppLocalizations l, ProxyConfig config) {
  if (!config.isEnabled) return l.proxyDisabled;
  final proto = config.type == ProxyType.socks5 ? 'SOCKS5' : 'HTTP';
  return '$proto · ${config.displayAddress}';
}

/// Диалог настройки HTTP / SOCKS5 прокси.
Future<void> showProxyDialog(BuildContext context) {
  final controller = context.read<ProxyController>();
  return showDialog<void>(
    context: context,
    builder: (context) => ChangeNotifierProvider.value(
      value: controller,
      child: _ProxyDialog(initial: controller.config),
    ),
  );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});

  final ProxyConfig initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late ProxyType _type = widget.initial.type;
  late final TextEditingController _host = TextEditingController(
    text: widget.initial.host,
  );
  late final TextEditingController _port = TextEditingController(
    text: widget.initial.port > 0 ? '${widget.initial.port}' : '',
  );
  late final TextEditingController _username = TextEditingController(
    text: widget.initial.username,
  );
  late final TextEditingController _password = TextEditingController(
    text: widget.initial.password,
  );
  bool _showPassword = false;
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = context.l10n;
    if (_type == ProxyType.none) {
      await context.read<ProxyController>().save(ProxyConfig.none);
      if (mounted) Navigator.pop(context);
      return;
    }
    final host = _host.text.trim();
    if (host.isEmpty) {
      setState(() => _error = l.proxyInvalidHost);
      return;
    }
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      setState(() => _error = l.proxyInvalidPort);
      return;
    }
    await context.read<ProxyController>().save(
      ProxyConfig(
        type: _type,
        host: host,
        port: port,
        username: _username.text,
        password: _password.text,
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final enabled = _type != ProxyType.none;

    return AlertDialog(
      title: Text(l.proxyTitle),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.proxyHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              SegmentedButton<ProxyType>(
                segments: [
                  ButtonSegment(
                    value: ProxyType.none,
                    label: Text(l.proxyNone),
                  ),
                  const ButtonSegment(
                    value: ProxyType.http,
                    label: Text('HTTP'),
                  ),
                  const ButtonSegment(
                    value: ProxyType.socks5,
                    label: Text('SOCKS5'),
                  ),
                ],
                selected: {_type},
                onSelectionChanged: (set) {
                  setState(() {
                    _type = set.first;
                    _error = null;
                  });
                },
              ),
              if (enabled) ...[
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _host,
                        autocorrect: false,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l.proxyHostLabel,
                          hintText: '127.0.0.1',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _port,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l.proxyPortLabel,
                          hintText: _type == ProxyType.socks5 ? '1080' : '8080',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _username,
                  autocorrect: false,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: l.proxyUsernameLabel,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _password,
                  obscureText: !_showPassword,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _save(),
                  decoration: InputDecoration(
                    labelText: l.proxyPasswordLabel,
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: _showPassword ? l.hidePassword : l.showPassword,
                      icon: Icon(
                        _showPassword
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _showPassword = !_showPassword),
                    ),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(onPressed: _save, child: Text(l.save)),
      ],
    );
  }
}
