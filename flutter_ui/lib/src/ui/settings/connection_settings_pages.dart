import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_detail_pages.dart' show SettingsDetailPage;

const _channel = MethodChannel('app.dsh.mobile/native_chat');

typedef _SettingsMap = Map<Object?, Object?>;

Future<T?> _invoke<T>(String action, [Map<String, Object>? args]) =>
    _channel.invokeMethod<T>('connectionSettings$action', args);

Future<_SettingsMap> _read(String action, [Map<String, Object>? args]) async =>
    await _invoke<_SettingsMap>(action, args) ??
    (throw StateError('Connection settings response unavailable'));

List<String> _addresses(Object? value) =>
    value is List ? value.whereType<String>().toList() : const [];

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String detail,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class _PairedDevice {
  const _PairedDevice(this.id, this.name, this.pairedAt);

  static Iterable<_PairedDevice> fromList(Object? value) sync* {
    if (value is! List) return;
    for (final device in value.whereType<_SettingsMap>()) {
      final id = device['id'];
      final name = device['name'];
      final pairedAt = device['pairedAt'];
      if (id is! String || id.isEmpty || name is! String) continue;
      yield _PairedDevice(id, name, pairedAt is int ? pairedAt : 0);
    }
  }

  final String id;
  final String name;
  final int pairedAt;
}

class _SharingStatus {
  _SharingStatus(_SettingsMap data)
    : lanEnabled = data['lanEnabled'] as bool,
      lanRunning = data['lanRunning'] as bool,
      lanAddresses = _addresses(data['lanAddresses']),
      lanCodePending = data['lanCodePending'] == true,
      remoteEnabled = data['remoteEnabled'] as bool,
      remoteRunning = data['remoteRunning'] as bool,
      remoteAddresses = _addresses(data['remoteAddresses']),
      maxPairs = data['maxPairs'] as int,
      pairs = _PairedDevice.fromList(data['pairs']).toList();

  final bool lanEnabled;
  final bool lanRunning;
  final List<String> lanAddresses;
  final bool lanCodePending;
  final bool remoteEnabled;
  final bool remoteRunning;
  final List<String> remoteAddresses;
  final int maxPairs;
  final List<_PairedDevice> pairs;
}

class ConnectionSharingSettingsSection extends StatefulWidget {
  const ConnectionSharingSettingsSection({super.key});

  @override
  State<ConnectionSharingSettingsSection> createState() =>
      _ConnectionSharingSettingsSectionState();
}

class _ConnectionSharingSettingsSectionState
    extends State<ConnectionSharingSettingsSection>
    with WidgetsBindingObserver {
  _SharingStatus? _status;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_update());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent != false) {
      unawaited(_update());
    }
  }

  Future<void> _update([
    String action = 'Status',
    Map<String, Object>? args,
  ]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = _SharingStatus(await _read(action, args));
      if (!mounted) return;
      setState(() => _status = status);
      if (status.lanCodePending && ModalRoute.of(context)?.isCurrent != false) {
        await _showLanCode();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (action == 'Status') _status = null;
        _error = action == 'Status' ? '无法读取连接共享状态' : '连接共享设置未能更新，请刷新状态';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showLanCode() async {
    final data = await _invoke<_SettingsMap>('TakeLanCode');
    final code = data?['code'];
    if (!mounted ||
        code is! String ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final address = data?['address'];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('局域网访问验证码'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CopyValue(value: code, label: '复制验证码', prominent: true),
            if (address is String) _CopyValue(value: address, label: '复制访问地址'),
            const Text('此验证码仅显示一次。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggle({required bool enabled, required bool remote}) async {
    if (enabled) {
      final consent = await _confirm(
        context,
        title: remote ? '开启远程访问手机能力？' : '开启局域网访问 WebUI？',
        detail: remote
            ? '已配对设备可通过局域网调用读屏、点击、通知、相机、定位、传感器和 Linux 容器等手机能力。请仅与信任的设备配对。'
            : '可访问此地址并通过验证的人可以使用本机 AI 读写文件、执行命令和控制屏幕。请仅在可信网络开启，用完及时关闭。',
        action: '允许开启',
      );
      if (!mounted || !consent) return;
    }
    await _update(remote ? 'SetRemote' : 'SetLan', {
      'enabled': enabled,
      if (enabled) 'confirmed': true,
    });
  }

  Future<void> _pair() async {
    setState(() => _busy = true);
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => const _PairingDialog(),
      );
    } finally {
      try {
        await _invoke<bool>('ClosePairing');
      } catch (_) {
        if (mounted) setState(() => _error = '无法关闭配对窗口，请关闭远程访问');
      }
      if (mounted) {
        setState(() => _busy = false);
        if (_error == null) await _update();
      }
    }
  }

  Future<void> _revoke(_PairedDevice device) async {
    final confirm = await _confirm(
      context,
      title: '撤销「${device.name}」？',
      detail: '此设备的配对权限会立即失效。',
      action: '撤销',
    );
    if (!mounted || !confirm) return;
    await _update('RevokePair', {'id': device.id, 'confirmed': true});
  }

  Future<void> _resetRemoteKey() async {
    final confirm = await _confirm(
      context,
      title: '重置远程访问密钥？',
      detail: '所有已配对设备会被撤销，之后需要重新配对。',
      action: '重置密钥',
    );
    if (!mounted || !confirm) return;
    await _update('ResetRemoteKey', {'confirmed': true});
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '连接共享',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: '刷新共享状态',
              onPressed: _busy ? null : _update,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (_busy && status == null) const LinearProgressIndicator(),
        if (_error case final error?) _SettingsError(error),
        if (status != null) ...[
          SwitchListTile(
            key: const ValueKey('connection-settings-lan'),
            title: const Text('局域网访问 WebUI'),
            subtitle: Text(
              _listenerStatus(status.lanEnabled, status.lanRunning),
            ),
            value: status.lanEnabled,
            onChanged: _busy
                ? null
                : (enabled) => _toggle(enabled: enabled, remote: false),
          ),
          if (status.lanEnabled) ..._addressRows(status.lanAddresses),
          const Divider(),
          SwitchListTile(
            key: const ValueKey('connection-settings-remote'),
            title: const Text('远程访问手机能力'),
            subtitle: Text(
              _listenerStatus(status.remoteEnabled, status.remoteRunning),
            ),
            value: status.remoteEnabled,
            onChanged: _busy
                ? null
                : (enabled) => _toggle(enabled: enabled, remote: true),
          ),
          if (status.remoteEnabled) ...[
            ..._addressRows(status.remoteAddresses),
            ListTile(
              title: Text('已配对设备 ${status.pairs.length}/${status.maxPairs}'),
            ),
            for (final device in status.pairs)
              ListTile(
                key: ValueKey(device.id),
                leading: const Icon(Icons.devices_outlined),
                title: Text(device.name),
                subtitle: device.pairedAt > 0
                    ? Text(
                        MaterialLocalizations.of(context).formatShortDate(
                          DateTime.fromMillisecondsSinceEpoch(device.pairedAt),
                        ),
                      )
                    : null,
                trailing: IconButton(
                  tooltip: '撤销 ${device.name}',
                  onPressed: _busy ? null : () => _revoke(device),
                  icon: const Icon(Icons.link_off),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed:
                        _busy ||
                            !status.remoteRunning ||
                            status.pairs.length >= status.maxPairs
                        ? null
                        : _pair,
                    icon: const Icon(Icons.add_link),
                    label: const Text('配对设备'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _resetRemoteKey,
                    child: const Text('重置密钥'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  String _listenerStatus(bool enabled, bool running) {
    if (!enabled) return running ? '已关闭 · 监听仍在停止' : '已关闭';
    return running ? '已开启' : '已开启 · 监听未就绪';
  }

  Iterable<Widget> _addressRows(List<String> addresses) => [
    if (addresses.isEmpty) const ListTile(title: Text('未检测到局域网地址')),
    for (final address in addresses)
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: _CopyValue(value: address, label: '复制访问地址'),
      ),
  ];
}

class _PairingDialog extends StatefulWidget {
  const _PairingDialog();

  @override
  State<_PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<_PairingDialog>
    with WidgetsBindingObserver {
  Timer? _poll;
  Timer? _expiry;
  String? _code;
  int _seconds = 0;
  int _generation = 0;
  bool _opening = true;
  bool _reading = false;
  bool _foreground = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _expiry?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _clear();
  }

  void _clear({String? error}) {
    _generation++;
    _poll?.cancel();
    _expiry?.cancel();
    setState(() {
      _code = null;
      _seconds = 0;
      _opening = false;
      _reading = false;
      _error = error;
    });
  }

  Future<void> _open() async {
    _poll?.cancel();
    _expiry?.cancel();
    final generation = ++_generation;
    setState(() {
      _opening = true;
      _reading = false;
      _code = null;
      _error = null;
    });
    try {
      final data = await _read('OpenPairing');
      if (!_current(generation)) return;
      if (!_apply(data)) return;
      _expiry = Timer(Duration(seconds: _seconds), _clear);
      _poll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_readStatus(generation)),
      );
    } catch (error) {
      if (!_current(generation)) return;
      _clear(
        error: error is PlatformException && error.code == 'pairing_limit'
            ? '已达到配对上限，请先撤销一台设备'
            : '无法打开配对窗口',
      );
    }
  }

  bool _current(int generation) =>
      mounted && _foreground && generation == _generation;

  Future<void> _readStatus(int generation) async {
    if (!_current(generation) || _reading) return;
    _reading = true;
    try {
      final data = await _read('PairingStatus');
      if (_current(generation)) _apply(data);
    } catch (_) {
      if (_current(generation)) _clear(error: '无法读取配对状态');
    } finally {
      if (_current(generation)) _reading = false;
    }
  }

  bool _apply(_SettingsMap data) {
    final code = data['code'];
    final seconds = data['remainingSeconds'];
    if (code is! String || seconds is! int || seconds <= 0) {
      _clear();
      return false;
    }
    setState(() {
      _code = code;
      _seconds = seconds;
      _opening = false;
    });
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    return AlertDialog(
      scrollable: true,
      title: const Text('远程设备配对'),
      content: _opening
          ? const LinearProgressIndicator()
          : code == null
          ? Text(_error ?? '配对码已失效')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CopyValue(value: code, label: '复制配对码', prominent: true),
                Text('剩余 $_seconds 秒'),
              ],
            ),
      actions: [
        TextButton(
          onPressed: _opening || !_foreground ? null : _open,
          child: const Text('重新生成'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _CopyValue extends StatelessWidget {
  const _CopyValue({
    required this.value,
    required this.label,
    this.prominent = false,
  });

  final String value;
  final String label;
  final bool prominent;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          value,
          style: prominent ? Theme.of(context).textTheme.headlineMedium : null,
        ),
      ),
      IconButton(
        tooltip: label,
        icon: const Icon(Icons.copy_outlined),
        onPressed: () => Clipboard.setData(ClipboardData(text: value)),
      ),
    ],
  );
}

class _SettingsError extends StatelessWidget {
  const _SettingsError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}

class RuntimeDownloadSettingsPage extends StatefulWidget {
  const RuntimeDownloadSettingsPage({super.key});

  @override
  State<RuntimeDownloadSettingsPage> createState() =>
      _RuntimeDownloadSettingsPageState();
}

class _RuntimeDownloadSettingsPageState
    extends State<RuntimeDownloadSettingsPage> {
  final _input = TextEditingController();
  String? _saved;
  String? _defaultProxy;
  bool _isDefault = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_request('Proxy'));
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _request(String action, [Map<String, Object>? args]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await _read(action, args);
      final saved = data['proxy'] as String;
      final defaultProxy = data['defaultProxy'] as String;
      final isDefault = data['isDefault'] as bool;
      if (!mounted) return;
      _input.value = TextEditingValue(
        text: saved,
        selection: TextSelection.collapsed(offset: saved.length),
      );
      setState(() {
        _saved = saved;
        _defaultProxy = defaultProxy;
        _isDefault = isDefault;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is PlatformException && error.code == 'invalid_proxy'
            ? '代理地址无效，请填写 HTTP(S) 地址'
            : action == 'Proxy'
            ? '无法读取下载代理'
            : '无法保存下载代理，请重试';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _save() => unawaited(_request('SetProxy', {'proxy': _input.text}));

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    return SettingsDetailPage(
      title: '运行时下载代理',
      children: [
        if (saved == null) ...[
          if (_busy) const LinearProgressIndicator(),
          if (_error case final error?) _SettingsError(error),
          if (!_busy)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: () => _request('Proxy'),
                child: const Text('重试'),
              ),
            ),
        ] else ...[
          Text(
            saved.isEmpty
                ? '直连 GitHub'
                : _isDefault
                ? '默认代理'
                : '自定义代理',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _input,
            readOnly: _busy,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: '代理前缀地址',
              hintText: _defaultProxy,
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('留空使用直连。自定义代理须支持「代理地址/GitHub 地址」格式。'),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                onPressed: _busy ? null : () => _request('ResetProxy'),
                child: const Text('恢复默认'),
              ),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: const Text('保存'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
