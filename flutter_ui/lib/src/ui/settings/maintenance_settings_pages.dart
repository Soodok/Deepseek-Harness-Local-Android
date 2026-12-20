import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import '../../model/tool_content.dart';
import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import 'personal_workflow_pages.dart';
import 'settings_detail_pages.dart';
import 'update_settings_page.dart';
import 'settings_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Future<Map<Object?, Object?>> _read(
  String method, [
  Map<String, Object>? args,
]) async =>
    await _channel.invokeMapMethod<Object?, Object?>(method, args) ??
    (throw StateError('Settings response unavailable'));

String _text(Object? value) => value is String ? value : '';
int _count(Object? value) => value is int ? value : 0;

void _message(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

Future<void> _copyPath(BuildContext context, String path) async {
  try {
    await Clipboard.setData(ClipboardData(text: path));
    if (context.mounted) _message(context, '已复制路径');
  } catch (_) {
    if (context.mounted) _message(context, '无法复制路径');
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String detail,
  String action, {
  bool danger = false,
}) => showSettingsConfirm(
  context,
  title: title,
  message: detail,
  confirmLabel: action,
  danger: danger,
);

class DiagnosticsSettingsPage extends StatefulWidget {
  const DiagnosticsSettingsPage({super.key});

  @override
  State<DiagnosticsSettingsPage> createState() =>
      _DiagnosticsSettingsPageState();
}

class _DiagnosticsSettingsPageState extends State<DiagnosticsSettingsPage> {
  String _id = 'engine';
  String? _log;
  String _path = '';
  int _size = 0;
  bool _failed = false;
  bool _autoRefresh = true;
  int _request = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_autoRefresh &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final sequence = ++_request;
    try {
      final data = await _read('diagnosticsLog', {'id': _id});
      if (!mounted || sequence != _request) return;
      final text = _text(data['text']);
      final path = _text(data['path']);
      final size = _count(data['size']);
      if (_log == text && _size == size && _path == path && !_failed) return;
      setState(() {
        _log = text;
        _path = path;
        _size = size;
        _failed = false;
      });
    } catch (_) {
      if (mounted && sequence == _request && !_failed) {
        setState(() => _failed = true);
      }
    }
  }

  Future<void> _share() async {
    try {
      if (await _channel.invokeMethod<bool>('diagnosticsShare', {'id': _id}) ==
          true)
        return;
    } catch (_) {
      // The system share target may be unavailable.
    }
    if (mounted) _message(context, '无法分享此日志');
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final log = _log;
    return SettingsDetailPage(
      title: '诊断与日志',
      actions: [
        IconButton(
          tooltip: '刷新日志',
          icon: const Icon(Icons.refresh),
          onPressed: _refresh,
        ),
        IconButton(
          tooltip: '分享完整日志',
          icon: const Icon(Icons.ios_share_outlined),
          onPressed: log == null || log.isEmpty ? null : _share,
        ),
      ],
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'engine', label: Text('引擎')),
            ButtonSegment(value: 'boot', label: Text('启动')),
          ],
          selected: {_id},
          onSelectionChanged: (values) {
            if (_id == values.single) return;
            setState(() {
              _id = values.single;
              _log = null;
              _path = '';
              _size = 0;
              _failed = false;
            });
            unawaited(_refresh());
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('自动刷新'),
          value: _autoRefresh,
          onChanged: (value) => setState(() => _autoRefresh = value),
        ),
        if (_path.isNotEmpty) _PathRow(label: '日志路径', path: _path),
        if (_failed)
          ListTile(
            leading: const Icon(Icons.error_outline),
            title: const Text('日志暂不可读'),
            trailing: TextButton(onPressed: _refresh, child: const Text('重试')),
          )
        else if (log == null)
          const LinearProgressIndicator()
        else if (log.isEmpty)
          const ListTile(title: Text('暂无日志'))
        else ...[
          Text(
            _size > 256 * 1024 ? '文件 $_size B · 仅显示末尾 256 KB' : '文件 $_size B',
            style: TextStyle(color: colors.inkSoft),
          ),
          const SizedBox(height: 12),
          SelectableText(
            log,
            style: TextStyle(
              fontFamily: 'monospace',
              color: colors.ink,
              fontSize: DshTokens.of(context).text.meta,
            ),
          ),
        ],
      ],
    );
  }
}

class BackupSettingsPage extends StatefulWidget {
  const BackupSettingsPage({super.key});

  @override
  State<BackupSettingsPage> createState() => _BackupSettingsPageState();
}

class _BackupSettingsPageState extends State<BackupSettingsPage> {
  Map<Object?, Object?>? _info;
  bool _busy = false;
  bool _restartNeeded = false;
  String? _note;
  double? _progress;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final info = await _read('backupInfo');
      if (mounted) setState(() => _info = info);
    } catch (_) {
      if (mounted) setState(() => _note = '备份管理暂不可用');
    }
  }

  Future<void> _operate(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final note = await action();
      if (mounted) setState(() => _note = note);
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => _note = switch (error.message) {
            'not_a_zip' => '所选文件不是可用的 ZIP 备份',
            'encrypted_zip' => '无法导入加密的 ZIP 备份',
            'backup_memory' => '备份索引所需内存不足。请关闭其他应用后重试。',
            'backup_space' => '可用存储空间不足。请腾出空间或更换导出位置后重试。',
            'incompatible_session_format' =>
                '会话日志格式不兼容，未导入任何数据。请保留原备份，使用支持 Zstd 的版本重新导出（.jsonl.zstd）。',
            _ => '操作失败，请检查备份、存储空间和引擎状态后重试',
          },
        );
      }
    } catch (_) {
      if (mounted) setState(() => _note = '操作未完成，请重试');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _pick(String action) => _operate(() async {
    final timer = Timer.periodic(DshWaits.hostPoll, (_) async {
      try {
        final progress = await _read('backupProgress');
        final total = _count(progress['total']);
        if (mounted && _busy && total > 0) {
          setState(
            () =>
                _progress = (_count(progress['done']) / total).clamp(0.0, 1.0),
          );
        }
      } catch (_) {
        // Before the system picker returns, no progress is reported.
      }
    });
    try {
      final info = await _read('backupPick', {'action': action});
      if (info['status'] == 'cancelled') return '已取消选择';
      if (info['status'] != 'done')
        throw StateError('Backup was not completed');
      final attachmentFiles = _count(info['attachmentFiles']);
      final titleFiles = _count(info['titleFiles']);
      final counts = [
        '${_count(info['sessions'])} 个会话文件',
        '${_count(info['workspaces'])} 个工作区文件',
        if (attachmentFiles > 0) '$attachmentFiles 个附件存储文件',
        if (titleFiles > 0) '$titleFiles 个会话标题索引文件',
      ].join('、');
      final preferences = _count(info['preferences']);
      if (action == 'import') {
        final registry = info['registryChanged'] == true ? '。已更新工作区分组' : '';
        final skipped = _count(info['skipped']);
        final ignored = skipped > 0 ? '。已跳过 $skipped 个不支持的条目' : '';
        final settings = preferences > 0
            ? '。已恢复 $preferences 项应用偏好，重新打开应用后生效'
            : '';
        await _load();
        return '已导入 $counts，保留 ${_count(info['kept'])} 个现有文件'
            '$registry$ignored$settings';
      }
      final settings = preferences > 0 ? '、$preferences 项应用偏好' : '';
      return '已导出 $counts$settings${info['registry'] == false ? '。备份未包含工作区注册表' : ''}';
    } finally {
      timer.cancel();
    }
  });

  Future<void> _recover() => _operate(() async {
    final found = await _channel.invokeMethod<int>('backupScan');
    if (!mounted) return null;
    if (found == null) throw StateError('Recovery scan unavailable');
    if (found == 0) return '未找到可恢复的会话';
    if (!await _confirm(context, '恢复 $found 个会话？', '恢复期间会暂时停止本机引擎。', '恢复') ||
        !mounted) {
      return '已取消恢复';
    }
    final count = await _channel.invokeMethod<int>('backupRecover');
    if (count == null) throw StateError('Recovery result unavailable');
    return '已恢复 $count 个会话';
  });

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final enabled = info != null && !_busy;
    final ids =
        (info?['configurations'] as List?)?.whereType<String>() ?? const [];
    return SettingsDetailPage(
      title: '备份与恢复',
      children: [
        if (_busy) LinearProgressIndicator(value: _progress),
        if (_note case final note?) ...[
          SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(note),
                trailing: info == null
                    ? TextButton(onPressed: _load, child: const Text('重试'))
                    : null,
              ),
            ],
          ),
          SizedBox(height: SettingsGroup.gapOf(context)),
        ],
        const SettingsSectionTitle('应用数据'),
        SettingsGroup(
          children: [
            if (_text(info?['workspacePath']) case final path
                when path.isNotEmpty)
              _PathRow(label: '工作区目录', path: path),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: const Text('导出备份'),
              subtitle: const Text('包含会话、附件、工作区（含自选项目）和部分偏好。备份可能涉及隐私，请妥善保管。'),
              enabled: enabled,
              onTap: enabled ? () => _pick('export') : null,
            ),
            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: const Text('导入备份'),
              subtitle: const Text('合并 ZIP 备份，保留现有文件和偏好'),
              enabled: enabled,
              onTap: enabled ? () => _pick('import') : null,
            ),
            ListTile(
              leading: const Icon(Icons.restore_rounded),
              title: const Text('恢复对话'),
              subtitle: const Text('扫描并登记本机未列出的会话'),
              enabled: enabled,
              onTap: enabled ? _recover : null,
            ),
          ],
        ),
        SizedBox(height: SettingsGroup.gapOf(context)),
        const SettingsSectionTitle('配置与兼容'),
        SettingsGroup(
          children: [
            if (ids.isEmpty) const ListTile(title: Text('暂无可编辑的配置文件')),
            for (final id in ids.where(_configLabels.containsKey))
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(_configLabels[id]!),
                trailing: const Icon(Icons.chevron_right),
                enabled: enabled,
                onTap: enabled
                    ? () => Navigator.of(context).push<void>(
                        SettingsPageRoute(
                          builder: (_) => _BackupConfigPage(id: id),
                        ),
                      )
                    : null,
              ),
            SwitchListTile(
              title: const Text('官方 DSH 导出包导入'),
              subtitle: Text(
                info?['chatImportAvailable'] == true
                    ? '重启引擎后生效'
                    : '当前运行时不提供此能力',
              ),
              value:
                  info?['chatImportAvailable'] == true &&
                  info?['chatImportEnabled'] == true,
              onChanged: enabled && info['chatImportAvailable'] == true
                  ? (value) => _operate(() async {
                      final applied = await _channel.invokeMethod<bool>(
                        'backupSetChatImport',
                        {'enabled': value},
                      );
                      if (applied != value)
                        throw StateError('Preference not applied');
                      if (mounted) {
                        setState(() {
                          _info = {...info, 'chatImportEnabled': applied};
                          _restartNeeded = true;
                        });
                      }
                      return '已保存，重启引擎后生效';
                    })
                  : null,
            ),
          ],
        ),
        if (_restartNeeded)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy
                  ? null
                  : () => _operate(() async {
                      if (await _channel.invokeMethod<bool>('backupRestart') !=
                          true) {
                        throw StateError('Restart unavailable');
                      }
                      if (mounted) setState(() => _restartNeeded = false);
                      return '已请求重启引擎';
                    }),
              child: const Text('重启引擎'),
            ),
          ),
      ],
    );
  }
}

const _configLabels = {'workspace': '工作区注册表', 'plugins': '插件配置'};

class _BackupConfigPage extends StatefulWidget {
  const _BackupConfigPage({required this.id});
  final String id;

  @override
  State<_BackupConfigPage> createState() => _BackupConfigPageState();
}

class _BackupConfigPageState extends State<_BackupConfigPage> {
  final _editor = TextEditingController();
  String? _original;
  bool _busy = false;
  bool _confirming = false;
  String? _note;
  String _path = '';
  bool get _dirty => _original != null && _editor.text != _original;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadPath());
  }

  Future<void> _loadPath() async {
    try {
      final path = await _channel.invokeMethod<String>('backupConfigPath', {
        'id': widget.id,
      });
      if (mounted && path != null) setState(() => _path = path);
    } catch (_) {
      // A path is optional when an older host can still read the configuration.
    }
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    if (_dirty && !await _confirm(
          context,
          '重新读取配置？',
          '未保存的修改会被舍弃。',
          '重新读取',
          danger: true,
        ))
      return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final text = await _channel.invokeMethod<String>('backupReadConfig', {
        'id': widget.id,
      });
      if (text == null) throw StateError('Configuration unavailable');
      if (!mounted) return;
      setState(() {
        _original = _editor.text = text;
        _note = null;
      });
    } catch (_) {
      if (mounted) setState(() => _note = '无法读取配置文件');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final original = _original;
    final text = _editor.text;
    if (original == null || !_dirty || _busy) return;
    setState(() => _busy = true);
    try {
      if (await _channel.invokeMethod<bool>('backupWriteConfig', {
            'id': widget.id,
            'original': original,
            'text': text,
          }) !=
          true)
        throw StateError('Save unavailable');
      if (mounted)
        setState(() {
          _original = text;
          _note = '已保存配置';
        });
    } catch (_) {
      if (mounted) setState(() => _note = '保存失败。请检查 JSON 格式，并确认文件未被其他操作修改。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_dirty && !_busy,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || _busy || _confirming || !_dirty) return;
      _confirming = true;
      final discard = await _confirm(
        context,
        '舍弃修改？',
        '配置文件有未保存的修改。',
        '舍弃',
        danger: true,
      );
      _confirming = false;
      if (discard && context.mounted) Navigator.of(context).pop();
    },
    child: SettingsDetailPage(
      title: _configLabels[widget.id]!,
      actions: [
        IconButton(
          tooltip: '重新读取',
          icon: const Icon(Icons.refresh),
          onPressed: _busy ? null : _load,
        ),
        IconButton(
          tooltip: '保存配置',
          icon: const Icon(Icons.save_outlined),
          onPressed: _busy || !_dirty ? null : _save,
        ),
      ],
      children: [
        if (_path.isNotEmpty) _PathRow(label: '配置路径', path: _path),
        if (_busy) const LinearProgressIndicator(),
        if (_note case final note?)
          Padding(padding: const EdgeInsets.all(8), child: Text(note)),
        if (_original != null)
          TextField(
            controller: _editor,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            minLines: 12,
            maxLines: 24,
            textAlignVertical: TextAlignVertical.top,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: DshTokens.of(context).text.mono,
            ),
            decoration: const InputDecoration(
              labelText: 'JSON 配置',
              border: OutlineInputBorder(),
            ),
          ),
      ],
    ),
  );
}

class _PathRow extends StatelessWidget {
  const _PathRow({required this.label, required this.path});
  final String label, path;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.folder_outlined),
    title: Text(label),
    subtitle: SelectableText(path),
    trailing: IconButton(
      tooltip: '复制$label',
      onPressed: () => _copyPath(context, path),
      icon: const Icon(Icons.copy_rounded),
    ),
  );
}

class AboutSettingsPage extends StatefulWidget {
  const AboutSettingsPage({super.key});

  @override
  State<AboutSettingsPage> createState() => _AboutSettingsPageState();
}

class _AboutSettingsPageState extends State<AboutSettingsPage> {
  Map<Object?, Object?>? _info;
  bool _busy = false;
  bool _readFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_readFailed) setState(() => _readFailed = false);
    try {
      final info = await _read('aboutInfo');
      if (info.isEmpty) throw StateError('Application info unavailable');
      if (mounted) setState(() => _info = info);
    } catch (_) {
      if (mounted) setState(() => _readFailed = true);
    }
  }

  Future<void> _toggle(bool value) async {
    final info = _info;
    if (_busy || info == null) return;
    setState(() => _busy = true);
    try {
      final applied = await _channel.invokeMethod<bool>(
        'aboutSetReportDisabled',
        {'disabled': value},
      );
      if (applied != value) throw StateError('Preference not applied');
      if (mounted) {
        setState(() => _info = {...?_info, 'reportDisabled': applied});
      }
    } catch (_) {
      if (mounted) _message(context, '隐私设置未保存');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlock() async {
    try {
      if (await _channel.invokeMethod<bool>('aboutTapVersion') == true &&
          mounted) {
        _message(context, '已解锁开发者选项');
        await _load();
      }
    } catch (_) {
      // Version disclosure is also available in Flutter previews.
    }
  }

  Future<void> _link(String url, String title) async {
    final opened = await HostBridge.openResource(
      OutputResource(id: url, title: title, uri: url, kind: ResourceKind.link),
    );
    if (!opened && mounted) await _copy(url, '已复制链接');
  }

  Future<void> _copy(String text, String message) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _message(context, message);
    } catch (_) {
      if (mounted) _message(context, '复制失败');
    }
  }

  Future<void> _qq(String id) async {
    try {
      if (await _channel.invokeMethod<bool>('aboutOpenQq') == true) return;
    } catch (_) {
      // Fall back to a copyable group number.
    }
    if (mounted) await _copy(id, '已复制群号');
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final colors = DshPalette.of(context);
    final launcherIcon = info?['launcherIcon'];
    final version = _text(info?['version']);
    final repo = _text(info?['repository']);
    final qq = _text(info?['qq']);
    final telegram = _text(info?['telegram']);
    final projects = switch (info?['projects']) {
      final List items => items.whereType<Map>().where(
        (project) => _text(project['name']).isNotEmpty,
      ),
      _ => const <Map>[],
    };
    final projectSections = <String, List<Map>>{
      '应用与运行时组件': [],
      '可选组件与集成': [],
      '代码与协议来源': [],
    };
    for (final project in projects) {
      final section = switch (project['category']) {
        'optional' => '可选组件与集成',
        'reference' => '代码与协议来源',
        _ => '应用与运行时组件',
      };
      projectSections[section]!.add(project);
    }
    final contributors = switch (info?['contributors']) {
      final List items => items.whereType<String>(),
      _ => const <String>[],
    };
    return SettingsDetailPage(
      title: '关于',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 20, 12, 24),
          child: Column(
            children: [
              SizedBox.square(
                dimension: 80,
                child: launcherIcon is Uint8List && launcherIcon.isNotEmpty
                    ? Image(
                        image: MemoryImage(launcherIcon),
                        excludeFromSemantics: true,
                        errorBuilder: (_, _, _) =>
                            const Center(child: DshMark(size: 50)),
                      )
                    : const Center(child: DshMark(size: 50)),
              ),
              const SizedBox(height: 12),
              Semantics(
                header: true,
                child: Text(
                  'DSH Mobile',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: colors.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (info?['fork'] == true)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('社区分支', style: TextStyle(color: colors.inkSoft)),
                ),
              if (version.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: TextButton(
                        onPressed: _unlock,
                        style: TextButton.styleFrom(
                          foregroundColor: colors.inkSoft,
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Text(version, textAlign: TextAlign.center),
                      ),
                    ),
                    IconButton(
                      tooltip: '复制版本号',
                      onPressed: () => _copy(version, '已复制版本号'),
                      icon: const Icon(Icons.copy_rounded, size: 18),
                    ),
                  ],
                )
              else if (info == null && !_readFailed)
                const SizedBox(
                  height: 48,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: '正在读取应用信息',
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.system_update_outlined),
                label: const Text('应用更新', textAlign: TextAlign.center),
                onPressed: () => Navigator.of(context).push<void>(
                  SettingsPageRoute(builder: (_) => const UpdateSettingsPage()),
                ),
              ),
            ],
          ),
        ),
        if (_readFailed)
          Column(
            children: [
              const Text('应用详情暂不可读', textAlign: TextAlign.center),
              TextButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        if (info?['reportDisabled'] is bool)
          _AboutSection(
            title: '隐私',
            children: [
              SwitchListTile(
                title: const Text('关闭问题反馈'),
                subtitle: const Text('关闭后不再询问是否发送问题报告'),
                value: info?['reportDisabled'] == true,
                onChanged: _busy ? null : _toggle,
              ),
            ],
          ),
        if (repo.isNotEmpty ||
            qq.isNotEmpty ||
            telegram.isNotEmpty ||
            contributors.isNotEmpty ||
            projects.isNotEmpty)
          _AboutSection(
            title: '开源与社区',
            children: [
              if (repo.isNotEmpty)
                _AboutLink(
                  icon: _AboutBrandIcon('github', color: colors.ink),
                  title: 'GitHub 仓库',
                  onTap: () => _link('https://github.com/$repo', repo),
                ),
              if (qq.isNotEmpty)
                _AboutLink(
                  icon: _AboutBrandIcon('qq', color: colors.ink),
                  title: 'QQ 交流群',
                  subtitle: qq,
                  onTap: () => _qq(qq),
                ),
              if (telegram.isNotEmpty)
                _AboutLink(
                  icon: _AboutBrandIcon(
                    'telegram',
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF70D3FF)
                        : const Color(0xFF0879AF),
                  ),
                  title: 'Telegram 交流群',
                  onTap: () => _link(telegram, 'Telegram'),
                ),
              if (contributors.isNotEmpty || projects.isNotEmpty)
                _AboutLink(
                  icon: const Icon(Icons.volunteer_activism_outlined, size: 22),
                  title: '开源致谢',
                  external: false,
                  onTap: () => Navigator.of(context).push<void>(
                    SettingsPageRoute(
                      builder: (creditsContext) => SettingsDetailPage(
                        title: '开源致谢',
                        children: [
                          _AboutSection(
                            title: '许可证',
                            children: [
                              _AboutLink(
                                icon: const Icon(
                                  Icons.description_outlined,
                                  size: 22,
                                ),
                                title: 'Flutter 与 Dart 许可证',
                                external: false,
                                // The framework's licence page, but on the
                                // settings route and theme (title, rows,
                                // transition) instead of its default look.
                                onTap: () => Navigator.of(creditsContext).push(
                                  SettingsPageRoute<void>(
                                    builder: (_) => LicensePage(
                                      applicationName: 'DSH Mobile',
                                      applicationVersion: version,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (contributors.isNotEmpty)
                            _AboutSection(
                              title: '贡献者',
                              children: [
                                for (final contributor in contributors)
                                  ListTile(title: Text(contributor)),
                              ],
                            ),
                          for (final section in projectSections.entries)
                            if (section.value.isNotEmpty)
                              _AboutSection(
                                title: section.key,
                                children: [
                                  for (final project in section.value)
                                    _AboutLink(
                                      icon: const Icon(
                                        Icons.code_rounded,
                                        size: 22,
                                      ),
                                      title: _text(project['name']),
                                      onTap: _text(project['url']).isEmpty
                                          ? null
                                          : () => _link(
                                              _text(project['url']),
                                              _text(project['name']),
                                            ),
                                    ),
                                ],
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        if (info?['developerEnabled'] == true)
          SettingsGroup(
            children: [
              _AboutLink(
                icon: const Icon(Icons.developer_mode, size: 22),
                title: '开发者选项',
                external: false,
                onTap: () async {
                  await Navigator.of(context).push<void>(
                    SettingsPageRoute(
                      builder: (_) => const DeveloperSettingsPage(),
                    ),
                  );
                  if (mounted) await _load();
                },
              ),
            ],
          ),
      ],
    );
  }
}

class _AboutSection extends StatelessWidget {
  const _AboutSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  // The shared title over a shared group, as on every settings page.
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: SettingsGroup.gapOf(context)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionTitle(title),
        SettingsGroup(children: children),
      ],
    ),
  );
}

class _AboutLink extends StatelessWidget {
  const _AboutLink({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.external = true,
  });

  final Widget icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool external;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: SizedBox.square(dimension: 32, child: Center(child: icon)),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    trailing: onTap == null
        ? null
        : Icon(external ? Icons.open_in_new : Icons.chevron_right, size: 20),
    onTap: onTap,
  );
}

class _AboutBrandIcon extends StatelessWidget {
  const _AboutBrandIcon(this.name, {required this.color});

  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: .10),
    ),
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: ColorFiltered(
        colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
        child: Image.asset(
          'assets/about/$name.png',
          width: 22,
          height: 22,
          excludeFromSemantics: true,
        ),
      ),
    ),
  );
}
