import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../model/engine_session.dart';
import '../theme/dsh_theme.dart';
import '../theme/dsh_tokens.dart';
import '../transport/dsh_rpc_connection.dart';
import 'design/dsh_floating_panel.dart';
import 'glass_panel.dart';
import 'sheet_chrome.dart';
import 'settings/connection_settings_pages.dart';

typedef HubVerify = Future<HubDevice> Function(String code);
typedef HubLogin = Future<HubVerify> Function(
  Uri origin,
  String user,
  String password,
);

class DeviceConnection {
  DeviceConnection(this.device, this.name);
  final HubDevice device;
  final String name;
  final _drafts = <String, String>{};
  Future<String?> readDraft(String id) async => _drafts[id];
  Future<bool> writeDraft(String id, String text) async {
    if (text.isEmpty) {
      _drafts.remove(id);
    } else {
      _drafts[id] = text;
    }
    return true;
  }
}

class DeviceDirectory {
  final saved = <Uri, String>{};
  final signedIn = <Uri, DeviceConnection>{};
  late final Future<void> loaded = _load();

  Future<void> _load() async {
    final rows = await HostBridge.readHubDevices();
    for (final entry in rows.entries) {
      try {
        final uri = RemoteHubLogin.originOf(entry.key);
        saved.putIfAbsent(uri, () => entry.value);
      } on FormatException {
        continue;
      }
    }
  }

  Future<void> persist() => HostBridge.saveHubDevices({
    for (final entry in saved.entries) entry.key.origin: entry.value,
  });
}

typedef DeviceChoice = ({DeviceConnection? target});

Future<DeviceChoice?> showDevicePicker(
  BuildContext context, {
  required DeviceDirectory directory,
  required DeviceConnection? current,
  required ValueListenable<bool> online,
  required bool localAvailable,
  HubLogin? login,
}) => showDshBottomPanel<DeviceChoice>(
  context,
  builder: (_) => _Picker(
    directory: directory,
    current: current,
    online: online,
    localAvailable: localAvailable,
    login:
        login ??
        (uri, user, password) async =>
            (await RemoteHubLogin.start(uri, user, password)).verify,
  ),
);

class _Picker extends StatefulWidget {
  const _Picker({
    required this.directory,
    required this.current,
    required this.online,
    required this.localAvailable,
    required this.login,
  });
  final DeviceDirectory directory;
  final DeviceConnection? current;
  final ValueListenable<bool> online;
  final bool localAvailable;
  final HubLogin login;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _address = TextEditingController();
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  HubVerify? _verify;
  bool _form = false;
  bool _busy = false;
  String? _error;
  DeviceDirectory get _directory => widget.directory;

  @override
  void initState() {
    super.initState();
    _directory.loaded.then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    for (final field in [_address, _name, _user, _password, _code]) {
      field.dispose();
    }
    super.dispose();
  }

  void _edit([Uri? uri]) {
    setState(() {
      _form = true;
      _error = null;
      _verify = null;
      _address.text = uri?.origin ?? '';
      _name.text = _directory.saved[uri] ?? '';
      _user.clear();
      _password.clear();
      _code.clear();
    });
  }

  Future<void> _connect([DeviceConnection? existing]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var connection = existing;
      if (connection == null) {
        final uri = RemoteHubLogin.originOf(_address.text);
        final verify = _verify;
        if (verify == null) {
          if (_user.text.trim().isEmpty || _password.text.isEmpty) {
            throw const FormatException('请填写目标设备的账号和密码');
          }
          final challenge = await widget.login(
            uri,
            _user.text.trim(),
            _password.text,
          );
          if (!mounted) return;
          _password.clear();
          _verify = challenge;
          return;
        }
        if (_code.text.trim().isEmpty) throw const FormatException('请填写动态码');
        final device = await verify(_code.text.trim());
        if (!mounted) return;
        _code.clear();
        final label = _name.text.trim();
        connection = DeviceConnection(
          device,
          label.isEmpty ? uri.authority : label,
        );
      }
      final peer = connection.device.open();
      try {
        EngineSession.fromResponse(
          await peer.call('session/list', {'_request': <String, Object?>{}}),
        );
      } finally {
        unawaited(peer.close());
      }
      if (!mounted) return;
      await _directory.loaded;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final uri = connection.device.origin;
      _directory.signedIn[uri] = connection;
      _directory.saved[uri] = connection.name;
      unawaited(_directory.persist());
      Navigator.of(context).pop<DeviceChoice>((target: connection));
    } on FormatException catch (e) {
      if (mounted) _error = e.message;
    } on Object catch (e) {
      if (!mounted) return;
      if (existing != null) _edit(existing.device.origin);
      _error = e is DshRpcException && e.code.startsWith('hub/')
          ? e.message
          : '无法读取远程会话，请检查网络、权限或重新登录';
      _verify = null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final current = widget.current;
    return FloatingSheetInsets(
      child: GlassPanel(
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (_form)
                      IconButton(
                        tooltip: '返回',
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                _form = false;
                                _error = null;
                                _verify = null;
                                _password.clear();
                                _code.clear();
                              }),
                      ),
                    Expanded(
                      child: Text(
                        _form ? '连接设备' : '切换设备',
                        style: TextStyle(
                          fontSize: DshTokens.of(context).text.panelTitle,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                if (!_form) ...[
                  ListTile(
                    key: const ValueKey('hub-local'),
                    contentPadding: const EdgeInsets.only(left: 8),
                    minLeadingWidth: 24,
                    horizontalTitleGap: 12,
                    leading: const Icon(Icons.phone_android_rounded),
                    title: _deviceTitle(
                      '本机',
                      widget.localAvailable ? '已就绪' : '未就绪',
                      widget.localAvailable ? palette.good : palette.warn,
                    ),
                    subtitle: const Text('Android'),
                    trailing: current == null
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: _busy
                        ? null
                        : () =>
                              Navigator.of(context)
                                  .pop<DeviceChoice>((target: null)),
                  ),
                  for (final row in _directory.saved.entries)
                    ValueListenableBuilder<bool>(
                      valueListenable: widget.online,
                      builder: (_, online, _) => _deviceRow(row, online),
                    ),
                  const Divider(),
                  ListTile(
                    leading: const Icon(Icons.add_rounded),
                    title: const Text('连接新设备'),
                    contentPadding: const EdgeInsets.only(left: 8),
                    minLeadingWidth: 24,
                    horizontalTitleGap: 12,
                    onTap: _busy ? null : () => _edit(),
                  ),
                  ListTile(
                    leading: const Icon(Icons.devices_rounded),
                    contentPadding: const EdgeInsets.only(left: 8),
                    minLeadingWidth: 24,
                    horizontalTitleGap: 12,
                    title: const Text('允许其他设备连接本机'),
                    subtitle: Text(
                      '局域网 · Cloudflare Tunnel',
                      style: TextStyle(
                        fontSize: DshTokens.of(context).text.label,
                        color: palette.inkSoft,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : () => openRemoteHubHostGuide(context),
                  ),
                ] else if (_verify == null) ...[
                  _field(
                    'origin',
                    _address,
                    '守卫地址',
                    hint: 'https://hub.example.com',
                    type: TextInputType.url,
                  ),
                  _field('name', _name, '设备名称（选填）'),
                  _field('user', _user, 'Remote Hub 账号'),
                  _field('password', _password, '密码', secret: true),
                  const SizedBox(height: 10),
                  Text(
                    '仅保存设备名和地址。HTTP 仅用于可信局域网，公网请使用 HTTPS。',
                    style: TextStyle(
                      color: palette.inkSoft,
                      fontSize: DshTokens.of(context).text.meta,
                    ),
                  ),
                ] else ...[
                  _addressLine(_address.text),
                  _field('code', _code, '动态码或备用码', secret: true),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(_error!, style: TextStyle(color: palette.bad)),
                  ),
                if (_busy) const LinearProgressIndicator(),
                if (_form) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const ValueKey('hub-submit'),
                    onPressed: _busy ? null : () => _connect(),
                    child: Text(_verify == null ? '下一步' : '验证并切换'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _deviceTitle(String name, String state, Color color) => Row(
    children: [
      Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      const SizedBox(width: 8),
      StatusPill(label: state, color: color),
    ],
  );

  Widget _addressLine(String address) => Tooltip(
    message: address,
    excludeFromSemantics: true,
    child: Text(
      address,
      textDirection: TextDirection.ltr,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: DshPalette.of(context).inkSoft,
        fontSize: DshTokens.of(context).text.label,
      ),
    ),
  );

  Widget _deviceRow(MapEntry<Uri, String> row, bool online) {
    final uri = row.key;
    final active = uri == widget.current?.device.origin;
    final connection = _directory.signedIn[uri];
    final palette = DshPalette.of(context);
    final (state, color) = active
        ? (online ? ('已连接', palette.good) : ('已断开', palette.bad))
        : connection == null
        ? ('已保存', palette.inkSoft)
        : ('已登录', palette.sendBlue);
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 8),
      minLeadingWidth: 24,
      horizontalTitleGap: 12,
      leading: Icon(
        active ? Icons.check_rounded : Icons.computer_rounded,
        color: active ? palette.sendBlue : palette.inkSoft,
      ),
      title: _deviceTitle(row.value, state, color),
      subtitle: _addressLine(uri.origin),
      onTap: _busy
          ? null
          : () {
              if (active && online) {
                Navigator.of(context).pop();
              } else if (connection == null || active) {
                _edit(uri);
              } else {
                _connect(connection);
              }
            },
      trailing: PopupMenuButton<String>(
        enabled: !_busy,
        onSelected: (action) {
          if (action == 'login') return _edit(uri);
          setState(() {
            _directory.signedIn.remove(uri);
            if (action == 'forget') _directory.saved.remove(uri);
          });
          if (action == 'forget') unawaited(_directory.persist());
          if (active) Navigator.of(context).pop<DeviceChoice>((target: null));
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'login', child: Text('重新登录')),
          if (connection != null)
            const PopupMenuItem(value: 'disconnect', child: Text('断开连接')),
          const PopupMenuItem(value: 'forget', child: Text('移除设备')),
        ],
      ),
    );
  }

  Widget _field(
    String key,
    TextEditingController field,
    String label, {
    TextInputType? type,
    String? hint,
    bool secret = false,
  }) => TextField(
    key: ValueKey('hub-$key'),
    controller: field,
    enabled: !_busy,
    keyboardType: type,
    autocorrect: false,
    enableSuggestions: false,
    obscureText: secret,
    decoration: InputDecoration(labelText: label, hintText: hint),
  );
}
