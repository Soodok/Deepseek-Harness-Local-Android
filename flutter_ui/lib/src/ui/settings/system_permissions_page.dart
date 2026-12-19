import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../chat_strings.dart';
import 'accessibility_settings_pages.dart';
import 'settings_background.dart';
import 'settings_detail_pages.dart';
import 'settings_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Future<T?> _call<T>(String operation, [Object? arguments]) =>
    _channel.invokeMethod<T>('systemPermission$operation', arguments);

String _text(BuildContext context, String chinese, String english) =>
    DshChatStrings.of(context).languageCode == 'zh' ? chinese : english;

ValueKey<String> _key(String id) => ValueKey('system-permission-$id');

class SystemPermissionsPage extends StatefulWidget {
  const SystemPermissionsPage({super.key, this.engineOnly = false});

  final bool engineOnly;

  @override
  State<SystemPermissionsPage> createState() => _SystemPermissionsPageState();
}

class _SystemPermissionsPageState extends State<SystemPermissionsPage> {
  late final _PermissionModel _model;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _model = _PermissionModel(widget.engineOnly)..refresh();
    _lifecycle = AppLifecycleListener(onResume: _model.refresh);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _push(Widget page, {bool refreshOnReturn = false}) async {
    await Navigator.of(context)
        .push<void>(SettingsPageRoute(builder: (_) => page));
    if (mounted && refreshOnReturn) await _model.refresh();
  }

  @override
  Widget build(BuildContext context) => _PermissionView(
    model: _model,
    title: widget.engineOnly
        ? _text(context, '引擎运行身份', 'Engine identity')
        : _text(context, '应用权限中心', 'App permissions'),
    rows: (data) => widget.engineOnly
        ? [
            for (final mode in ['normal', 'shizuku', 'root'])
              _modeRow(data, mode),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.admin_panel_settings_outlined),
              title: const Text('Root'),
              subtitle: Text(
                data['rootDetected'] == true
                    ? _text(context, '检测到 su', 'su detected')
                    : _text(context, '未检测到 su', 'su not detected'),
              ),
            ),
            ListTile(
              key: _key('shizuku-status'),
              leading: const Icon(Icons.security_outlined),
              title: const Text('Shizuku'),
              subtitle: Text(_shizukuStatus(context, data['shizuku'])),
              trailing: data['shizuku'] == 'requestable'
                  ? const Icon(Icons.chevron_right)
                  : null,
              onTap: data['shizuku'] == 'requestable' && !_model.busy
                  ? () => _perform(
                      context,
                      _model,
                      () => _call<bool>('RequestShizuku'),
                      denied: _shizukuStatus(context, 'requestable'),
                    )
                  : null,
            ),
          ]
        : [
            _entry(
              'android',
              Icons.phonelink_lock_outlined,
              _text(context, 'Android 应用权限', 'Android app permissions'),
              null,
              () => _push(_AndroidPermissionsPage(model: _model)),
            ),
            _entry(
              'accessibility',
              Icons.accessibility_new,
              _text(context, '无障碍服务', 'Accessibility service'),
              _accessibilityStatus(context, data['accessibility']),
              () => _push(const _AccessibilityPage()),
            ),
            if (data['capabilities'] is List)
              _entry(
                'capabilities',
                Icons.tune,
                _text(context, '设备能力', 'Device capabilities'),
                null,
                () => _push(_CapabilitiesPage(model: _model)),
              ),
            _entry(
              'engine',
              Icons.engineering_outlined,
              _text(context, '引擎运行身份', 'Engine identity'),
              _modeLabel(context, data['mode']),
              () => _push(
                const SystemPermissionsPage(engineOnly: true),
                refreshOnReturn: true,
              ),
            ),
            if (data['ttsEngineCount'] case final int count)
              ListTile(
                key: _key('tts-preview'),
                leading: const Icon(Icons.record_voice_over_outlined),
                title: Text(_text(context, '语音合成试听', 'Speech preview')),
                subtitle: Text(
                  count > 0
                      ? _text(context, '语音引擎 ×$count', 'Speech engines ×$count')
                      : _text(context, '未检测到语音引擎', 'No speech engine detected'),
                ),
                trailing: const Icon(Icons.play_arrow_outlined),
                onTap: count <= 0 || _model.busy
                    ? null
                    : () => _perform(
                        context,
                        _model,
                        () => _call<bool>('TtsPreview'),
                        denied: _text(
                          context,
                          '无法播放试听',
                          'Could not play preview',
                        ),
                      ),
              ),
            const Divider(),
            _entry(
              'declared',
              Icons.fact_check_outlined,
              _text(context, '已声明权限清单', 'Declared permissions'),
              _text(
                context,
                '已授权 ${data['granted']} / ${data['declared']}',
                'Granted ${data['granted']} / ${data['declared']}',
              ),
              () => _push(_DeclaredPermissionsPage(model: _model)),
            ),
            _batchRow(),
          ],
  );

  Widget _entry(
    String id,
    IconData icon,
    String title,
    String? status,
    VoidCallback onTap,
  ) => ListTile(
    key: _key(id),
    leading: Icon(icon),
    title: Text(title),
    subtitle: status == null ? null : Text(status),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );

  Widget _modeRow(Map<Object?, Object?> data, String mode) {
    final current = data['mode'] == mode;
    final available = switch (mode) {
      'root' => data['rootDetected'] == true,
      'shizuku' => data['shizuku'] != 'unavailable',
      _ => true,
    };
    return ListTile(
      key: _key('mode-$mode'),
      selected: current,
      leading: Icon(
        current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
      ),
      title: Text(_modeLabel(context, mode)),
      subtitle: !available || current
          ? Text(
              current
                  ? _text(context, '当前选择', 'Current selection')
                  : _text(context, '当前不可用', 'Unavailable'),
            )
          : null,
      onTap: !available || current || _model.busy
          ? null
          : () => _setMode(mode, data['shizuku'] == 'granted'),
    );
  }

  Future<void> _setMode(String mode, bool shizukuGranted) async {
    if (mode == 'root') {
      final proceed = await _confirm(
        context,
        id: 'root-continue',
        danger: true,
        title: _text(context, '使用 Root 运行引擎', 'Run the engine as Root'),
        body: _text(
          context,
          'Root 模式允许引擎访问受系统保护的数据和设置。',
          'Root mode lets the engine access protected system data and settings.',
        ),
        action: _text(context, '继续', 'Continue'),
      );
      if (!proceed || !mounted) return;
      final accepted = await _confirm(
        context,
        id: 'root-confirm',
        danger: true,
        title: _text(context, '切换引擎运行身份', 'Change engine identity'),
        body: _text(
          context,
          '将以 Root 身份重启引擎，正在执行的任务可能中断。',
          'The engine will restart as Root. Active tasks may be interrupted.',
        ),
        action: _text(context, '切换并重启', 'Switch and restart'),
      );
      if (!accepted || !mounted) return;
    }
    await _perform(
      context,
      _model,
      () async {
        if (mode == 'shizuku' &&
            !shizukuGranted &&
            await _call<bool>('RequestShizuku') != true) {
          return false;
        }
        return _call<bool>('SetMode', {
          'mode': mode,
          'confirmed': mode == 'root',
        });
      },
      denied: mode == 'shizuku' ? _shizukuStatus(context, 'requestable') : null,
    );
  }

  Widget _batchRow() {
    final progress = _model.batch;
    final running = progress?['running'] == true;
    final done = progress?['done'] ?? 0;
    final total = progress?['total'] ?? 0;
    final lastGranted = progress?['lastGranted'] as int? ?? -1;
    final lastFailed = progress?['lastFailed'] as int? ?? -1;
    return ListTile(
      key: _key('batch'),
      leading: const Icon(Icons.playlist_add_check_outlined),
      title: Text(_text(context, '批量授予权限', 'Bulk grant permissions')),
      subtitle: running
          ? Text('$done / $total')
          : lastGranted >= 0
          ? Text(
              lastFailed < 0
                  ? _text(
                      context,
                      '上次成功 $lastGranted 项',
                      'Last run: $lastGranted granted',
                    )
                  : _text(
                      context,
                      '上次成功 $lastGranted 项，失败 $lastFailed 项',
                      'Last run: $lastGranted granted, $lastFailed failed',
                    ),
            )
          : null,
      onTap: running || _model.busy ? null : _grantAll,
    );
  }

  Future<void> _grantAll() async {
    final accepted = await _confirm(
      context,
      id: 'batch-confirm',
      title: _text(context, '批量授予权限', 'Bulk grant permissions'),
      body: _text(
        context,
        '使用 Root 或 Shizuku 尝试授予本应用声明的所有权限。系统可能在过程中关闭应用。',
        'Use Root or Shizuku to try granting every permission this app declares. Android may close the app during the operation.',
      ),
      action: _text(context, '开始授权', 'Start granting'),
    );
    if (!accepted || !mounted) return;
    await _perform(context, _model, () async {
      final progress = await _call<Map<Object?, Object?>>('GrantAll', {
        'confirmed': true,
      });
      if (progress == null) return false;
      _model.setBatch(progress);
      return true;
    });
  }
}

class _AndroidPermissionsPage extends StatelessWidget {
  const _AndroidPermissionsPage({required this.model});

  final _PermissionModel model;

  @override
  Widget build(BuildContext context) => _PermissionView(
    model: model,
    title: _text(context, 'Android 应用权限', 'Android app permissions'),
    rows: (data) => [
      for (final row in (data['android'] as List<Object?>? ?? const []))
        if (row case {'id': final String id, 'granted': final bool granted})
          _permissionRow(context, id, granted, row['runtime'] == true),
      const Divider(),
      ListTile(
        key: _key('open-app'),
        leading: const Icon(Icons.settings_outlined),
        title: Text(_text(context, 'Android 应用设置', 'Android app settings')),
        trailing: const Icon(Icons.open_in_new),
        onTap: model.busy ? null : () => _openSettings(context, model, 'app'),
      ),
    ],
  );

  Widget _permissionRow(
    BuildContext context,
    String id,
    bool granted,
    bool runtime,
  ) {
    final (chinese, english, icon) = switch (id) {
      'storage' => ('所有文件访问', 'All files access', Icons.folder_outlined),
      'notifications' => (
        '发送通知',
        'Notifications',
        Icons.notifications_outlined,
      ),
      'microphone' => ('麦克风', 'Microphone', Icons.mic_none),
      'camera' => ('相机', 'Camera', Icons.photo_camera_outlined),
      'location' => ('位置', 'Location', Icons.location_on_outlined),
      'bluetooth' => ('蓝牙', 'Bluetooth', Icons.bluetooth),
      'notificationAccess' => (
        '通知使用权',
        'Notification access',
        Icons.notifications_active_outlined,
      ),
      'installApps' => ('安装未知应用', 'Install unknown apps', Icons.install_mobile),
      'exactAlarms' => ('精确闹钟', 'Exact alarms', Icons.alarm),
      _ => (id, id, Icons.shield_outlined),
    };
    return ListTile(
      key: _key('android-$id'),
      leading: Icon(icon),
      title: Text(_text(context, chinese, english)),
      subtitle: Text(_grantStatus(context, granted)),
      trailing: Icon(
        runtime && !granted ? Icons.chevron_right : Icons.open_in_new,
      ),
      onTap: model.busy
          ? null
          : runtime && !granted
          ? () => _requestRuntime(context, model, id)
          : () => _openSettings(context, model, id),
    );
  }
}

class _AccessibilityPage extends StatelessWidget {
  const _AccessibilityPage();

  @override
  Widget build(BuildContext context) => SettingsDetailPage(
    title: _text(context, '无障碍服务', 'Accessibility service'),
    children: const [AccessibilityControls()],
  );
}

class _CapabilitiesPage extends StatelessWidget {
  const _CapabilitiesPage({required this.model});

  final _PermissionModel model;

  @override
  Widget build(BuildContext context) => _PermissionView(
    model: model,
    title: _text(context, '设备能力', 'Device capabilities'),
    rows: (data) => [
      for (final capability in (data['capabilities'] as List? ?? const []))
        if (capability case {
          'id': final String id,
          'title': final String title,
          'description': final String description,
          'available': final bool available,
          'enabled': final bool enabled,
        }) ...[
          if (capability['allowEnable'] == false)
            _revocationRow(
              context,
              id: id,
              title: title,
              enabled: enabled,
              available: available,
              deployed: capability['deployed'] as bool?,
            )
          else ...[
            SwitchListTile(
              key: _key('capability-$id'),
              value: enabled,
              title: Text(title),
              subtitle: Text(
                available
                    ? description
                    : '$description\n${_text(context, '需要 Android 授权', 'Requires Android permission')}',
              ),
              onChanged: model.busy || (!available && !enabled)
                  ? null
                  : (value) => _setCapability(context, id, value),
            ),
            if (!available)
              if (capability case {
                'target': final String target,
                'runtime': final bool runtime,
              })
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    key: _key('capability-request-$id'),
                    icon: const Icon(Icons.lock_open_outlined),
                    label: Text(
                      _text(
                        context,
                        '管理 $title 授权',
                        'Manage $title permission',
                      ),
                    ),
                    onPressed: model.busy
                        ? null
                        : () => runtime
                              ? _requestRuntime(context, model, target)
                              : _openSettings(context, model, target),
                  ),
                ),
          ],
          const Divider(height: 1),
        ],
    ],
  );

  Future<void> _setCapability(BuildContext context, String id, bool enabled) =>
      _perform(
        context,
        model,
        () => _call<bool>('SetCapability', {'id': id, 'enabled': enabled}),
      );

  Widget _revocationRow(
    BuildContext context, {
    required String id,
    required String title,
    required bool enabled,
    required bool available,
    required bool? deployed,
  }) {
    final status = [
      enabled
          ? _text(context, 'AI 授权偏好已开启', 'AI access preference is on')
          : _text(context, 'AI 授权偏好已关闭', 'AI access preference is off'),
      if (id == 'vscreen' && !available)
        _text(context, '需要 Root 运行身份', 'Requires Root engine identity'),
      if (deployed != null)
        deployed
            ? _text(context, '容器已部署', 'Container deployed')
            : _text(context, '容器未部署', 'Container not deployed'),
    ];
    return ListTile(
      key: _key('capability-$id'),
      title: Text(title),
      subtitle: Text(status.join('\n')),
      trailing: enabled
          ? TextButton(
              key: _key('capability-revoke-$id'),
              onPressed: model.busy
                  ? null
                  : () => _setCapability(context, id, false),
              child: Text(_text(context, '撤销授权', 'Revoke access')),
            )
          : null,
    );
  }
}

enum _PermissionFilter { all, granted, missing }

class _DeclaredPermissionsPage extends StatefulWidget {
  const _DeclaredPermissionsPage({required this.model});

  final _PermissionModel model;

  @override
  State<_DeclaredPermissionsPage> createState() =>
      _DeclaredPermissionsPageState();
}

class _DeclaredPermissionsPageState extends State<_DeclaredPermissionsPage> {
  late final AppLifecycleListener _lifecycle;
  List<({String name, bool granted})>? _entries;
  String _search = '';
  _PermissionFilter _filter = _PermissionFilter.all;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _load);
    unawaited(_load());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final raw = await _call<List<Object?>>('Declared');
      if (!mounted || request != _request) return;
      setState(() {
        _entries =
            [
              for (final entry in raw ?? const [])
                if (entry case {
                  'name': final String name,
                  'granted': final bool granted,
                })
                  (name: name, granted: granted),
            ]..sort(
              (a, b) => a.granted == b.granted
                  ? a.name.compareTo(b.name)
                  : (a.granted ? -1 : 1),
            );
        _failed = raw == null;
      });
    } on Exception {
      if (mounted && request == _request) setState(() => _failed = true);
    }
  }

  Future<void> _change(String name, bool granted) async {
    final accepted = await _confirm(
      context,
      id: 'declared-confirm',
      danger: !granted,
      title: granted
          ? _text(context, '授予权限', 'Grant permission')
          : _text(context, '撤销权限', 'Revoke permission'),
      body: granted
          ? name
          : '$name\n\n${_text(context, '撤销后 Android 可能关闭应用。', 'Android may close the app after revocation.')}',
      action: granted
          ? _text(context, '授权', 'Grant')
          : _text(context, '撤销', 'Revoke'),
    );
    if (!accepted || !mounted) return;
    await _perform(
      context,
      widget.model,
      () => _call<bool>('ChangeDeclared', {
        'name': name,
        'granted': granted,
        'confirmed': true,
      }),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.model,
    builder: (context, _) {
      final entries = _entries;
      final shown = entries?.where((entry) {
        final matchesStatus = switch (_filter) {
          _PermissionFilter.all => true,
          _PermissionFilter.granted => entry.granted,
          _PermissionFilter.missing => !entry.granted,
        };
        return matchesStatus && entry.name.toLowerCase().contains(_search);
      }).toList();
      final mutationDisabled =
          widget.model.busy ||
          widget.model.batch?['running'] == true ||
          (widget.model.snapshot?['rootDetected'] != true &&
              widget.model.snapshot?['shizuku'] != 'granted');
      return _PermissionScaffold(
        title: _text(context, '已声明权限清单', 'Declared permissions'),
        onRefresh: _load,
        child: _failed
            ? _PermissionLoadError(retry: _load)
            : shown == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  TextField(
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: _text(
                        context,
                        '搜索权限名称',
                        'Search permission names',
                      ),
                    ),
                    onChanged: (value) =>
                        setState(() => _search = value.trim().toLowerCase()),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        for (final filter in _PermissionFilter.values)
                          ChoiceChip(
                            key: _key('filter-${filter.name}'),
                            label: Text(switch (filter) {
                              _PermissionFilter.all => _text(
                                context,
                                '全部',
                                'All',
                              ),
                              _PermissionFilter.granted => _grantStatus(
                                context,
                                true,
                              ),
                              _PermissionFilter.missing => _grantStatus(
                                context,
                                false,
                              ),
                            }),
                            selected: filter == _filter,
                            onSelected: (_) => setState(() => _filter = filter),
                          ),
                      ],
                    ),
                  ),
                  if (mutationDisabled &&
                      !widget.model.busy &&
                      widget.model.batch?['running'] != true)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(_errorText(context, 'no_channel')),
                    ),
                  Expanded(
                    child: shown.isEmpty
                        ? Center(
                            child: Text(
                              _text(
                                context,
                                '没有符合条件的权限',
                                'No matching permissions',
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: shown.length,
                            itemBuilder: (context, index) {
                              final entry = shown[index];
                              return ListTile(
                                key: _key('declared-${entry.name}'),
                                title: Text(entry.name),
                                subtitle: Text(
                                  _grantStatus(context, entry.granted),
                                ),
                                trailing: Icon(
                                  entry.granted
                                      ? Icons.remove_circle_outline
                                      : Icons.add_circle_outline,
                                ),
                                onTap: mutationDisabled
                                    ? null
                                    : () => _change(entry.name, !entry.granted),
                              );
                            },
                          ),
                  ),
                ],
              ),
      );
    },
  );
}

class _PermissionModel extends ChangeNotifier {
  _PermissionModel(this.engineOnly);

  final bool engineOnly;
  Map<Object?, Object?>? snapshot;
  Map<Object?, Object?>? batch;
  bool busy = false;
  bool failed = false;
  bool _disposed = false;
  int _request = 0;
  Timer? _poll;

  Future<void> refresh() async {
    if (_disposed) return;
    final request = ++_request;
    try {
      final data = await _call<Map<Object?, Object?>>('Snapshot', {
        'engineOnly': engineOnly,
      });
      if (_disposed || request != _request) return;
      if (data == null || data['mode'] is! String) {
        throw const FormatException('Missing permission snapshot');
      }
      snapshot = data;
      failed = false;
      final progress = data['batch'];
      if (progress is Map<Object?, Object?>) setBatch(progress);
    } on Exception {
      if (_disposed || request != _request) return;
      failed = true;
    }
    notifyListeners();
  }

  void setBatch(Map<Object?, Object?> progress) {
    if (_disposed) return;
    batch = progress;
    _poll?.cancel();
    _poll = progress['running'] == true
        ? Timer(const Duration(seconds: 1), _pollBatch)
        : null;
  }

  Future<void> _pollBatch() async {
    final previous = batch;
    Map<Object?, Object?>? progress;
    try {
      progress = await _call<Map<Object?, Object?>>('GrantProgress');
    } on Exception {
      // Re-read the current state if the dedicated progress call failed.
    }
    if (_disposed || !identical(batch, previous)) return;
    if (progress == null || progress['running'] != true) {
      if (progress != null) setBatch(progress);
      await refresh();
    } else {
      setBatch(progress);
      notifyListeners();
    }
  }

  void setBusy(bool value) {
    if (_disposed) return;
    busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    super.dispose();
  }
}

class _PermissionView extends StatelessWidget {
  const _PermissionView({
    required this.model,
    required this.title,
    required this.rows,
  });

  final _PermissionModel model;
  final String title;
  final List<Widget> Function(Map<Object?, Object?>) rows;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final data = model.snapshot;
      return _PermissionScaffold(
        title: title,
        onRefresh: model.refresh,
        child: model.failed
            ? _PermissionLoadError(retry: model.refresh)
            : data == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  if (model.busy) const LinearProgressIndicator(),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.only(bottom: SettingsSpace.xxl),
                      children: groupSettingsRows(rows(data)),
                    ),
                  ),
                ],
              ),
      );
    },
  );
}

class _PermissionScaffold extends StatelessWidget {
  const _PermissionScaffold({
    required this.title,
    required this.onRefresh,
    required this.child,
  });

  final String title;
  final VoidCallback onRefresh;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    return Scaffold(
      backgroundColor: colors.paper,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: colors.paper,
        foregroundColor: colors.ink,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            tooltip: _text(context, '刷新', 'Refresh'),
            icon: const Icon(Icons.refresh),
            onPressed: onRefresh,
          ),
        ],
      ),
      body: SettingsBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: SettingsSpace.maxWidth,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  SettingsSpace.page,
                  SettingsSpace.s,
                  SettingsSpace.page,
                  0,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PermissionLoadError extends StatelessWidget {
  const _PermissionLoadError({required this.retry});

  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(_text(context, '无法读取权限状态', 'Could not read permission status')),
        TextButton(
          key: _key('retry'),
          onPressed: retry,
          child: Text(_text(context, '重试', 'Retry')),
        ),
      ],
    ),
  );
}

Future<void> _openSettings(
  BuildContext context,
  _PermissionModel model,
  String target,
) => _perform(
  context,
  model,
  () => _call<bool>('OpenSettings', {'target': target}),
  denied: _text(context, '无法打开 Android 设置', 'Could not open Android settings'),
);

Future<void> _requestRuntime(
  BuildContext context,
  _PermissionModel model,
  String target,
) => _perform(
  context,
  model,
  () => _call<bool>('RequestRuntime', {'target': target}),
  denied: _text(
    context,
    '未获授权，可在 Android 应用设置中检查。',
    'Permission was not granted. Check Android app settings.',
  ),
);

Future<void> _perform(
  BuildContext context,
  _PermissionModel model,
  Future<bool?> Function() action, {
  String? denied,
}) async {
  if (model.busy) return;
  model.setBusy(true);
  String? message;
  try {
    if (await action() != true && context.mounted) {
      message = denied ?? _errorText(context, null);
    }
  } on Exception catch (error) {
    if (context.mounted) {
      message = _errorText(
        context,
        error is PlatformException ? error.code : null,
      );
    }
  } finally {
    if (context.mounted && message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    await model.refresh();
    model.setBusy(false);
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String id,
  required String title,
  required String body,
  required String action,
  bool danger = false,
}) => showSettingsConfirm(
  context,
  title: title,
  message: body,
  confirmLabel: action,
  confirmKey: _key(id),
  cancelLabel: _text(context, '取消', 'Cancel'),
  danger: danger,
);

String _modeLabel(BuildContext context, Object? mode) => switch (mode) {
  'root' => 'Root',
  'shizuku' => 'Shizuku',
  'normal' => _text(context, '普通模式', 'Normal'),
  _ => _text(context, '未知', 'Unknown'),
};

String _shizukuStatus(BuildContext context, Object? status) => switch (status) {
  'granted' => _text(context, 'Shizuku 已授权', 'Shizuku authorized'),
  'requestable' => _text(context, 'Shizuku 未授权', 'Shizuku not authorized'),
  _ => _text(context, 'Shizuku 未运行', 'Shizuku not running'),
};

String _accessibilityStatus(BuildContext context, Object? status) =>
    switch (status) {
      'connected' => _text(context, '已连接', 'Connected'),
      'waiting' => _text(
        context,
        '已开启，等待连接',
        'Enabled, waiting for connection',
      ),
      'disabled' => _text(context, '未开启', 'Disabled'),
      _ => _text(context, '状态未知', 'Unknown'),
    };

String _grantStatus(BuildContext context, bool granted) => granted
    ? _text(context, '已授权', 'Granted')
    : _text(context, '未授权', 'Not granted');

String _errorText(BuildContext context, String? code) => switch (code) {
  'no_channel' => _text(
    context,
    '需要 Root 或已授权的 Shizuku。',
    'Root or authorized Shizuku is required.',
  ),
  'unavailable' => _text(
    context,
    '所需权限通道不可用。',
    'The required permission channel is unavailable.',
  ),
  'busy' => _text(
    context,
    '已有权限操作正在进行。',
    'A permission operation is already in progress.',
  ),
  _ => _text(context, '权限操作未生效。', 'The permission change did not take effect.'),
};
