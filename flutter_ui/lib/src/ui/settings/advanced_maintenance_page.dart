import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_detail_pages.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

class AdvancedMaintenancePage extends StatelessWidget {
  const AdvancedMaintenancePage({super.key});

  @override
  Widget build(BuildContext context) {
    void open(Widget page) {
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));
    }

    return SettingsDetailPage(
      title: '高级维护',
      children: [
        _MaintenanceLink(
          icon: Icons.delete_outline,
          title: '删除对话',
          subtitle: '选择本机对话，保留工作区',
          onTap: () => open(const _DeleteChatsPage()),
        ),
        _MaintenanceLink(
          icon: Icons.cleaning_services_outlined,
          title: '深度清理',
          subtitle: '备份后清理缓存、日志和运行残留',
          onTap: () => open(const _CleanPage(reset: false)),
        ),
        _MaintenanceLink(
          icon: Icons.restart_alt,
          title: '彻底重置',
          subtitle: '备份后重置引擎用户目录',
          onTap: () => open(const _CleanPage(reset: true)),
        ),
        _MaintenanceLink(
          icon: Icons.extension_off_outlined,
          title: '插件应急开关',
          subtitle: '批量停用或恢复第三方插件',
          onTap: () => open(const _PluginEmergencyPage()),
        ),
      ],
    );
  }
}

class _MaintenanceLink extends StatelessWidget {
  const _MaintenanceLink({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String detail,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

String _operationError(Object error, String fallback) =>
    switch (error is PlatformException ? error.code : null) {
      'advanced_busy' => '引擎或维护任务正忙，请稍后重试',
      'advanced_stop_failed' => '无法确认引擎已停止，未执行维护',
      'advanced_chats_changed' => '对话列表已变化，请刷新后重新选择',
      'advanced_plugins_changed' => '插件状态已变化，请刷新后重试',
      'advanced_picker_unavailable' => '无法打开系统文件选择器',
      'advanced_backup_failed' => '备份未通过校验，未执行清理',
      _ => fallback,
    };

class _MaintenanceNote extends StatelessWidget {
  const _MaintenanceNote(this.message, {this.detail});

  final String message;
  final String? detail;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: ListTile(
      leading: const Icon(Icons.info_outline),
      title: Text(message),
      subtitle: detail == null ? null : Text(detail!),
    ),
  );
}

class _StoredChat {
  _StoredChat(Map<Object?, Object?> data)
    : id = data['id'] as String,
      title = data['title'] as String,
      cwd = data['cwd'] as String? ?? '',
      archived = data['archived'] == true,
      missing = data['missing'] == true;

  final String id;
  final String title;
  final String cwd;
  final bool archived;
  final bool missing;
}

List<_StoredChat> _chatList(Object? value) => (value as List)
    .cast<Map<Object?, Object?>>()
    .map(_StoredChat.new)
    .toList(growable: false);

class _DeleteChatsPage extends StatefulWidget {
  const _DeleteChatsPage();

  @override
  State<_DeleteChatsPage> createState() => _DeleteChatsPageState();
}

class _DeleteChatsPageState extends State<_DeleteChatsPage> {
  final _selected = <String>{};
  List<_StoredChat>? _chats;
  bool _busy = false;
  bool _confirming = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_busy || _confirming) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final chats = _chatList(
        await _channel.invokeListMethod<Object?>(
          'advancedMaintenanceListChats',
        ),
      );
      if (mounted) {
        setState(() {
          _chats = chats;
          _selected.clear();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _chats = null;
          _selected.clear();
          _notice = _operationError(error, '无法读取对话，请刷新重试');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    if (_busy || _confirming || _selected.isEmpty) return;
    final ids = _selected.toList();
    _confirming = true;
    final confirmed = await _confirm(
      context,
      title: '删除选中的 ${ids.length} 个对话？',
      detail: '引擎会暂时停止。会话文件将移到本机回收站，工作区会保留。',
      action: '确认删除',
    );
    _confirming = false;
    if (!mounted || !confirmed) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        'advancedMaintenanceDeleteChats',
        {'ids': ids, 'confirm': true},
      );
      final removed = response?['removed'] as int;
      final chats = _chatList(response?['remaining']);
      if (mounted) {
        setState(() {
          _selected.clear();
          _chats = chats;
          _notice = removed == ids.length
              ? '已删除 $removed 个对话'
              : '已删除 $removed / ${ids.length} 个对话';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _selected.clear();
          _chats = null;
          _notice = _operationError(error, '无法确认删除结果，请刷新对话列表');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final chats = _chats;
    final canSelect = !_busy && chats != null && chats.isNotEmpty;
    final allSelected = canSelect && _selected.length == chats.length;
    return PopScope<void>(
      canPop: !_busy || _chats == null,
      child: SettingsDetailPage(
        title: '删除对话',
        actions: [
          IconButton(
            tooltip: '刷新对话',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            key: const Key('maintenance-delete-selected'),
            tooltip: '删除选中对话',
            onPressed: _busy || _selected.isEmpty ? null : _delete,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_notice case final notice?) _MaintenanceNote(notice),
          if (canSelect)
            CheckboxListTile(
              value: allSelected,
              title: const Text('全选'),
              subtitle: Text('已选 ${_selected.length} / ${chats.length}'),
              onChanged: (_) => setState(() {
                _selected.clear();
                if (!allSelected)
                  _selected.addAll(chats.map((chat) => chat.id));
              }),
            ),
          if (chats != null && chats.isEmpty)
            const _MaintenanceNote('没有可删除的对话'),
          for (final chat in chats ?? const <_StoredChat>[])
            CheckboxListTile(
              key: ValueKey(chat.id),
              title: Text(chat.title),
              subtitle: switch ([
                if (chat.archived) '已归档',
                if (chat.missing) '仅剩登记记录',
                if (chat.cwd.isNotEmpty) chat.cwd,
              ].join(' · ')) {
                '' => null,
                final detail => Text(detail),
              },
              value: _selected.contains(chat.id),
              onChanged: _busy
                  ? null
                  : (checked) => setState(() {
                      if (checked == true) {
                        _selected.add(chat.id);
                      } else {
                        _selected.remove(chat.id);
                      }
                    }),
            ),
        ],
      ),
    );
  }
}

class _CleanPage extends StatefulWidget {
  const _CleanPage({required this.reset});

  final bool reset;

  @override
  State<_CleanPage> createState() => _CleanPageState();
}

class _CleanPageState extends State<_CleanPage> {
  final _confirmation = TextEditingController();
  bool _busy = false;
  bool _finished = false;
  String? _notice;
  String? _detail;

  @override
  void dispose() {
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _pickBackup() async {
    final word = _confirmation.text;
    if (_busy || _finished || (widget.reset && word != 'RESET')) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _notice = '等待保存备份并执行维护';
      _detail = null;
    });
    try {
      final data = await _channel.invokeMapMethod<Object?, Object?>(
        'advancedMaintenanceClean',
        {
          'mode': widget.reset ? 'reset' : 'deep',
          'confirm': true,
          if (widget.reset) 'confirmation': word,
        },
      );
      if (!mounted) return;
      switch (data?['status']) {
        case 'cancelled':
          setState(() => _notice = '已取消，未执行维护');
        case 'done':
        case 'partial':
          final result = data!;
          final failures = (result['failures'] as List).cast<String>();
          setState(() {
            _finished = true;
            _notice = result['status'] == 'done' ? '已完成' : '清理未全部完成';
            _detail = [
              '已保存备份。移除 ${result['removedEntries']} 项，共 ${result['removedBytes']} B。',
              if (failures.isNotEmpty) '未移除：${failures.join('、')}',
            ].join('\n');
          });
        default:
          throw StateError('Unknown maintenance result');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _notice = _operationError(error, '无法确认维护结果'));
      }
    } finally {
      if (mounted) {
        _confirmation.clear();
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final reset = widget.reset;
    final canStart =
        !_busy && !_finished && (!reset || _confirmation.text == 'RESET');
    return PopScope<void>(
      canPop: !_busy,
      child: SettingsDetailPage(
        title: reset ? '彻底重置' : '深度清理',
        children: [
          ListTile(
            leading: Icon(
              reset ? Icons.warning_amber_rounded : Icons.info_outline,
            ),
            title: Text(reset ? '重置引擎用户目录' : '保留会话、工作区和凭据'),
            subtitle: Text(
              reset ? '清除引擎目录内的对话、凭据及配置。外置目录中的原文件不受影响。' : '移除缓存、日志及运行残留。',
            ),
          ),
          const ListTile(
            leading: Icon(Icons.save_alt),
            title: Text('必须先保存 ZIP 备份'),
            subtitle: Text('备份可能含凭据和密钥。维护期间引擎将暂停，请将备份保存在可信位置。'),
          ),
          if (reset && !_finished)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: TextField(
                controller: _confirmation,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '输入 RESET 确认',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          if (!_finished)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                key: const Key('maintenance-pick-backup'),
                onPressed: canStart ? _pickBackup : null,
                child: Text(reset ? '选择备份位置并重置' : '选择备份位置并清理'),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_notice case final notice?)
            _MaintenanceNote(notice, detail: _detail),
        ],
      ),
    );
  }
}

class _PluginEmergencyPage extends StatefulWidget {
  const _PluginEmergencyPage();

  @override
  State<_PluginEmergencyPage> createState() => _PluginEmergencyPageState();
}

class _PluginEmergencyPageState extends State<_PluginEmergencyPage> {
  bool _busy = false;
  bool _confirming = false;
  bool? _active;
  bool _restoring = false;
  List<String> _packages = const [];
  String? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _readStatus() async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'advancedMaintenancePluginStatus',
    );
    if (!mounted) return;
    setState(() {
      _active = map?['active'] as bool;
      _restoring = map?['restoring'] as bool;
      _packages = (map?['packages'] as List).cast<String>();
    });
  }

  Future<void> _refresh() async {
    if (_busy || _confirming) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await _readStatus();
    } catch (error) {
      if (mounted) {
        setState(() {
          _active = null;
          _notice = _operationError(error, '无法读取插件状态，请刷新重试');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply(bool disable) async {
    if (_busy || _confirming || _packages.isEmpty) return;
    final packages = List<String>.of(_packages);
    _confirming = true;
    final confirmed = await _confirm(
      context,
      title: disable ? '停用第三方插件？' : '恢复第三方插件？',
      detail: '涉及 ${packages.length} 个插件，重启引擎后生效。',
      action: '确认并重启',
    );
    _confirming = false;
    if (!mounted || !confirmed) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>(
        'advancedMaintenanceSetPlugins',
        {'disable': disable, 'confirm': true, 'packages': packages},
      );
      if (map?['restartRequested'] != true)
        throw StateError('Restart unavailable');
      if (!mounted) return;
      await _readStatus();
      if (mounted) setState(() => _notice = '已保存插件设置并请求重启');
    } catch (error) {
      if (mounted) {
        setState(() {
          _active = null;
          _notice = _operationError(error, '无法确认插件操作结果，请刷新状态');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _active;
    return SettingsDetailPage(
      title: '插件应急开关',
      actions: [
        IconButton(
          tooltip: '刷新插件状态',
          icon: const Icon(Icons.refresh),
          onPressed: _busy ? null : _refresh,
        ),
      ],
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_notice case final notice?) _MaintenanceNote(notice),
        if (active != null) ...[
          if (_restoring)
            const _MaintenanceNote('正在恢复插件')
          else if (_packages.isEmpty)
            const _MaintenanceNote('没有可操作的第三方插件')
          else ...[
            for (final name in _packages)
              ListTile(
                leading: const Icon(Icons.extension_outlined),
                title: Text(name),
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                onPressed: _busy ? null : () => _apply(!active),
                child: Text(active ? '恢复第三方插件' : '停用第三方插件'),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
