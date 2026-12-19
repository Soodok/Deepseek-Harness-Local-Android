import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_detail_pages.dart';
import 'settings_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');
typedef _Data = Map<Object?, Object?>;

extension on _Data {
  _Data object(String key) =>
      this[key] is _Data ? this[key] as _Data : const {};
  String text(String key) => (this[key] as String?)?.trim() ?? '';
  int number(String key) => this[key] as int? ?? 0;
}

class UpdateSettingsPage extends StatefulWidget {
  const UpdateSettingsPage({super.key});

  @override
  State<UpdateSettingsPage> createState() => _UpdateSettingsPageState();
}

class _UpdateSettingsPageState extends State<UpdateSettingsPage>
    with WidgetsBindingObserver {
  _Data? _snapshot;
  late final Timer _poll;
  bool _readFailed = false;
  bool _reading = false;
  bool _working = false;
  int _readSequence = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!_working &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
          ModalRoute.of(context)?.isCurrent != false) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent != false) {
      unawaited(_refresh(replace: true));
    }
  }

  @override
  void dispose() {
    _poll.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh({bool replace = false}) async {
    if (_reading && !replace) return;
    final sequence = ++_readSequence;
    _reading = true;
    try {
      final snapshot = await _channel.invokeMapMethod<Object?, Object?>(
        'updateSnapshot',
      );
      if (snapshot == null) throw StateError('Missing update snapshot');
      if (!mounted || sequence != _readSequence) return;
      setState(() {
        _snapshot = snapshot;
        _readFailed = false;
      });
    } catch (_) {
      if (mounted && sequence == _readSequence && !_readFailed) {
        setState(() => _readFailed = true);
      }
    } finally {
      if (sequence == _readSequence) _reading = false;
    }
  }

  Future<String> _invoke(String method, [_Data? args]) async =>
      await _channel.invokeMethod<String>(method, args) ?? 'unavailable';

  Future<void> _run(Future<String> Function() action) async {
    if (_working || _readFailed) return;
    setState(() => _working = true);
    try {
      final status = await action();
      if (!mounted || status == 'cancelled') return;
      final feedback = switch (status) {
        'ok' => null,
        'permissionRequired' => '请允许安装未知应用，返回后再次点击安装。',
        'busy' => '另一项更新任务正在进行',
        'stale' => '更新状态已变化，请重试',
        _ => '无法执行升级操作，请重试',
      };
      if (feedback != null) _showMessage(feedback);
      await _refresh(replace: true);
    } catch (_) {
      if (mounted) {
        _showMessage('无法执行升级操作，请重试');
        await _refresh(replace: true);
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    bool danger = false,
  }) => showSettingsConfirm(
    context,
    title: title,
    message: message,
    confirmLabel: action,
    danger: danger,
  );

  Future<void> _download(_Data info) => _run(() async {
    final args = {
      'versionCode': info.number('versionCode'),
      'packageMode': info.text('packageMode'),
    };
    Future<String> download(bool allowMetered) =>
        _invoke('updateDownload', {...args, 'allowMetered': allowMetered});
    if (_snapshot?['requiresMeteredConsent'] != true) {
      final status = await download(false);
      if (!mounted || status != 'confirmMetered') return status;
    }
    final size = info.number('sizeMb');
    final approved = await _confirm(
      '使用计费网络下载？',
      size > 0 ? '安装包约 $size MB，可能产生流量费用。' : '下载可能产生流量费用。',
      '继续下载',
    );
    return approved && mounted ? download(true) : 'cancelled';
  });

  Future<void> _deleteApk(int version) => _run(() async {
    final approved = await _confirm(
      '删除安装包？',
      '需要安装时，可重新下载。',
      '确认删除',
      danger: true,
    );
    return approved && mounted
        ? _invoke('updateDeleteApk', {'versionCode': version})
        : 'cancelled';
  });

  Future<String> _setPreference(String key, Object value) =>
      _invoke('updateSetPreference', {'key': key, 'value': value});

  Future<void> _setWifiOnly(bool value) => _run(() async {
    if (!value &&
        !await _confirm(
          '关闭 Wi-Fi 限制？',
          '应用可能通过计费网络自动下载安装包，产生流量费用。',
          '允许使用移动数据',
        )) {
      return 'cancelled';
    }
    return mounted ? _setPreference('wifiOnly', value) : 'cancelled';
  });

  Future<void> _changeStrategy(String current) => _run(() async {
    final value = await showSettingsChoice<String>(
      context,
      title: '安装包策略',
      selected: current,
      choices: [
        for (final mode in ['auto', 'keep'])
          SettingsChoice(mode, _strategyLabel(mode)),
      ],
    );
    return mounted && value != null && value != current
        ? _setPreference('packageStrategy', value)
        : 'cancelled';
  });

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final canCheck =
        snapshot != null &&
        _canStart(snapshot) &&
        !const {
          'checking',
          'downloading',
          'verifying',
          'installing',
        }.contains(snapshot.object('app').text('phase'));
    return SettingsDetailPage(
      title: '升级',
      actions: [
        if (snapshot != null)
          IconButton(
            tooltip: '重新检查应用更新',
            onPressed: canCheck
                ? () => _run(() => _invoke('updateCheck'))
                : null,
            icon: const Icon(Icons.refresh),
          ),
      ],
      children: [
        if (_readFailed)
          SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.error_outline),
                title: const Text('无法读取升级状态'),
                subtitle: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => _refresh(replace: true),
                    child: const Text('重新读取'),
                  ),
                ),
              ),
            ],
          ),
        if (snapshot == null && !_readFailed)
          const Center(child: CircularProgressIndicator()),
        if (snapshot != null) ...[
          ..._grouped(_appSection(snapshot)),
          SizedBox(height: SettingsGroup.gapOf(context)),
          ..._grouped(_runtimeSection(snapshot)),
          SizedBox(height: SettingsGroup.gapOf(context)),
          ..._grouped(_preferencesSection(snapshot.object('preferences'))),
        ],
      ],
    );
  }

  bool get _canEdit => !_working && !_readFailed;

  bool _canStart(_Data snapshot) => _canEdit && snapshot['busy'] != true;

  List<Widget> _appSection(_Data snapshot) {
    final app = snapshot.object('app');
    final prefs = snapshot.object('preferences');
    final info = app.object('info');
    final phase = app.text('phase');
    final version = app.text('versionName');
    final targetVersion = info.text('versionName');
    final choices = (app['choices'] as List?)?.whereType<_Data>() ?? const [];
    final downloaded = app.number('downloadedVersionCode');
    final downloadedName = app.text('downloadedVersionName');
    final lastCheck = app.number('lastCheckAt');
    final progress = app.number('progress').clamp(0, 100);
    final busyPhase = const {
      'checking',
      'downloading',
      'verifying',
      'installing',
    }.contains(phase);
    final canStart = !busyPhase && _canStart(snapshot);
    final hasCandidate =
        info.isNotEmpty &&
        downloaded != info.number('versionCode') &&
        const {'available', 'failed', 'cancelled'}.contains(phase);
    final canIgnore =
        hasCandidate &&
        info.number('versionCode') > prefs.number('ignoredVersionCode');
    final error = app.text('error');
    final status = switch (phase) {
      'checking' => '正在检查应用更新',
      'up_to_date' => '已是最新版本',
      'available' ||
      'needs_choice' => targetVersion.isEmpty ? '有可用更新' : '可更新至 $targetVersion',
      'downloading' => '正在下载 · $progress%',
      'verifying' => '正在校验安装包',
      'downloaded' => '安装包已就绪',
      'cancelled' => '下载已取消',
      'installing' => '正在提交系统安装',
      'failed' => error.isEmpty ? '应用更新失败' : error,
      'unavailable' => error.isEmpty ? '无法检查应用更新' : error,
      _ => '尚未检查应用更新',
    };
    return [
      _sectionTitle('应用更新'),
      ListTile(
        leading: const Icon(Icons.system_update_outlined),
        title: Text(version.isEmpty ? '当前应用版本未知' : '当前应用版本 $version'),
        subtitle: Text(
          lastCheck <= 0 ? status : '$status\n上次检查 ${_formatDate(lastCheck)}',
        ),
      ),
      if (phase == 'downloading') _progressBar(progress, '安装包下载进度'),
      if (phase == 'needs_choice')
        for (final choice in choices)
          if (choice.number('versionCode') != downloaded)
            _packageRow(choice, canStart, choose: true),
      if (hasCandidate) _packageRow(info, canStart),
      if (downloaded > 0) ...[
        if (phase != 'downloaded' || downloadedName.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: Text(
              '已下载安装包 ${downloadedName.isNotEmpty ? downloadedName : downloaded}',
            ),
            subtitle:
                info['runtimePrepare'] == true &&
                    info.number('versionCode') == downloaded
                ? const Text('更新后首次启动会准备运行时')
                : null,
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.install_mobile),
              onPressed: canStart
                  ? () => _run(
                      () =>
                          _invoke('updateInstall', {'versionCode': downloaded}),
                    )
                  : null,
              label: const Text('安装更新'),
            ),
            TextButton.icon(
              icon: const Icon(Icons.delete_outline),
              onPressed: canStart ? () => _deleteApk(downloaded) : null,
              label: const Text('删除安装包'),
            ),
          ],
        ),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          // An update is already offered or downloaded: the one thing to do
          // is download / install it, so "check again" steps aside (L9).
          if (!hasCandidate && downloaded <= 0)
            OutlinedButton(
              onPressed: canStart
                  ? () => _run(() => _invoke('updateCheck'))
                  : null,
              child: const Text('检查应用更新'),
            ),
          TextButton.icon(
            icon: const Icon(Icons.open_in_new),
            onPressed: _canEdit
                ? () => _run(() => _invoke('updateOpenRelease'))
                : null,
            label: const Text('发布页面'),
          ),
          if (canIgnore)
            TextButton(
              onPressed: canStart
                  ? () => _run(
                      () => _invoke('updateIgnore', {
                        'versionCode': info.number('versionCode'),
                      }),
                    )
                  : null,
              child: const Text('忽略此版本'),
            ),
        ],
      ),
    ];
  }

  Widget _packageRow(_Data info, bool enabled, {bool choose = false}) {
    final withRuntime = info.text('packageMode') == 'full';
    final size = info.number('sizeMb');
    final runtimeVersion = info.text('runtimeVersion');
    final details = [
      if (size > 0) '$size MB',
      if (withRuntime && runtimeVersion.isNotEmpty) runtimeVersion,
      if (info['runtimePrepare'] == true) '首次启动会准备运行时',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilledButton.tonalIcon(
            onPressed: enabled ? () => _download(info) : null,
            icon: const Icon(Icons.download_outlined),
            label: Text(
              !choose ? '下载安装包' : (withRuntime ? '下载应用和运行时' : '仅下载应用'),
            ),
          ),
          if (details.isNotEmpty)
            Text(
              details.join(' · '),
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  List<Widget> _runtimeSection(_Data snapshot) {
    final runtime = snapshot.object('runtime');
    final installed = runtime.text('installedVersion');
    final phase = runtime.text('phase');
    final version = runtime.text('version');
    final progress = runtime.number('progress').clamp(0, 100);
    final error = runtime.text('error');
    final active = const {
      'preparing',
      'downloading',
      'extracting',
    }.contains(phase);
    final status = switch (phase) {
      'preparing' => '正在检查运行时更新',
      'downloading' => '正在下载运行时 · $progress%',
      'extracting' => '正在安装运行时 · $progress%',
      'done' => version.isEmpty ? '运行时已是最新' : '运行时已就绪 · $version',
      'cancelled' => '运行时更新已取消',
      'failed' => error.isEmpty ? '运行时更新失败' : error,
      _ => '',
    };
    return [
      _sectionTitle('运行时更新'),
      ListTile(
        leading: const Icon(Icons.memory_outlined),
        title: Text(installed.isEmpty ? '未检测到已安装的运行时' : '当前运行时 $installed'),
        subtitle: status.isEmpty ? null : Text(status),
      ),
      if (phase == 'downloading' || phase == 'extracting')
        _progressBar(progress, '运行时更新进度'),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          onPressed: !active && _canStart(snapshot)
              ? () => _run(() => _invoke('updateRuntime'))
              : null,
          icon: const Icon(Icons.refresh),
          label: const Text('检查运行时更新'),
        ),
      ),
    ];
  }

  List<Widget> _preferencesSection(_Data preferences) {
    final strategy = preferences.text('packageStrategy');
    final ignoredVersion = preferences.number('ignoredVersionCode');
    final ignoredName = preferences.text('ignoredVersionName');
    return [
      _sectionTitle('偏好'),
      _switchRow('自动检查应用更新', preferences['autoCheck'] == true, (value) {
        _run(() => _setPreference('autoCheck', value));
      }),
      _switchRow(
        '仅在 Wi-Fi 下自动下载',
        preferences['wifiOnly'] == true,
        _setWifiOnly,
      ),
      _switchRow('更新索引允许代理备用', preferences['proxyFallback'] == true, (value) {
        _run(() => _setPreference('proxyFallback', value));
      }),
      ListTile(
        title: const Text('安装包策略'),
        subtitle: Text(_strategyLabel(strategy)),
        trailing: const Icon(Icons.chevron_right),
        onTap: _canEdit ? () => _changeStrategy(strategy) : null,
      ),
      // Only when a version is actually ignored: an empty "未忽略版本" row
      // could not be acted on (L9).
      if (ignoredVersion > 0)
        ListTile(
          title: const Text('已忽略的版本'),
          subtitle: Text(
            ignoredName.isEmpty ? '$ignoredVersion' : ignoredName,
          ),
          trailing: IconButton(
            tooltip: '清除忽略',
            icon: const Icon(Icons.clear),
            onPressed: _canEdit
                ? () => _run(() => _invoke('updateClearIgnored'))
                : null,
          ),
        ),
    ];
  }

  Widget _switchRow(String label, bool value, ValueChanged<bool> change) =>
      SwitchListTile(
        title: Text(label),
        value: value,
        onChanged: _canEdit ? change : null,
      );

  Widget _sectionTitle(String title) => SettingsSectionTitle(title);

  /// A section's title over one shared group. Rows divide the group; a
  /// button bar or progress bar stays with the row above it, inset like the
  /// row's text, so no line cuts a row from its actions.
  List<Widget> _grouped(List<Widget> section) {
    final [title, ...rows] = section;
    final blocks = <List<Widget>>[];
    for (final row in rows) {
      final isRow = row is ListTile || row is SwitchListTile;
      if (isRow || blocks.isEmpty) blocks.add([]);
      blocks.last.add(
        isRow
            ? row
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: row,
              ),
      );
    }
    return [
      title,
      SettingsGroup(
        children: [
          for (final block in blocks)
            block.length == 1
                ? block.single
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: block,
                  ),
        ],
      ),
    ];
  }

  Widget _progressBar(int progress, String label) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: LinearProgressIndicator(
      value: progress / 100,
      semanticsLabel: label,
      semanticsValue: '$progress%',
    ),
  );

  String _formatDate(int milliseconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    final localizations = MaterialLocalizations.of(context);
    return '${localizations.formatShortDate(date)} '
        '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date))}';
  }

  String _strategyLabel(String value) => value == 'keep' ? '保持当前包形态' : '自动选择';
}
