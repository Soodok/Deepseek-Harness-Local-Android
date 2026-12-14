import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';
import 'advanced_maintenance_page.dart';
import 'maintenance_settings_pages.dart';
import 'settings_detail_pages.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');
typedef _Report = Map<Object?, Object?>;

Future<_Report> _read(String action, [Map<String, bool>? arguments]) async =>
    await _channel.invokeMapMethod<Object?, Object?>(
      'diagnosticOverview$action',
      arguments,
    ) ??
    (throw StateError('Diagnostics response unavailable'));

Iterable<_Report> _rows(Object? value) =>
    value is List<Object?> ? value.whereType<_Report>() : const [];
String _text(Object? value) => value is String ? value : '';
int _count(Object? value) => value is int ? value : 0;

class DiagnosticsOverviewPage extends StatelessWidget {
  const DiagnosticsOverviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    void open(Widget page) =>
        Navigator.of(context)
            .push<void>(MaterialPageRoute(builder: (_) => page));

    return SettingsDetailPage(
      title: '诊断与日志',
      children: [
        SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('健康体检'),
              subtitle: const Text('运行时、存储权限与配置'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const _DiagnosticsReadPage(health: true)),
            ),
            ListTile(
              leading: const Icon(Icons.timeline),
              title: const Text('启动详情'),
              subtitle: const Text('最近一次启动的阶段和耗时'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const _DiagnosticsReadPage(health: false)),
            ),
            ListTile(
              leading: const Icon(Icons.article_outlined),
              title: const Text('查看日志'),
              subtitle: const Text('引擎日志与启动日志'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const DiagnosticsSettingsPage()),
            ),
          ],
        ),
        SizedBox(height: SettingsGroup.gapOf(context)),
        SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.build_outlined),
              title: const Text('一键修复'),
              subtitle: const Text('修复常见的本机引擎问题'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const _DiagnosticsRepairPage()),
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('高级维护'),
              subtitle: const Text('删除对话、清理数据与插件应急开关'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const AdvancedMaintenancePage()),
            ),
          ],
        ),
      ],
    );
  }
}

class _DiagnosticsReadPage extends StatefulWidget {
  const _DiagnosticsReadPage({required this.health});

  final bool health;

  @override
  State<_DiagnosticsReadPage> createState() => _DiagnosticsReadPageState();
}

class _DiagnosticsReadPageState extends State<_DiagnosticsReadPage> {
  _Report? _report;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final report = await _read(widget.health ? 'HealthCheck' : 'Startup');
      if (mounted) setState(() => _report = report);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    return SettingsDetailPage(
      title: widget.health ? '健康体检' : '启动详情',
      actions: [
        IconButton(
          tooltip: widget.health ? '重新体检' : '刷新启动详情',
          onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      children: [
        if (_loading) const LinearProgressIndicator(),
        if (_failed)
          ListTile(
            leading: const Icon(Icons.error_outline),
            title: Text(widget.health ? '体检未完成' : '无法读取启动详情'),
            trailing: TextButton(onPressed: _load, child: const Text('重试')),
          ),
        if (report != null)
          ...(widget.health
              ? _healthReport(report)
              : _startupReport(context, report)),
      ],
    );
  }
}

List<Widget> _healthReport(_Report report) {
  final issues = _count(report['issues']);
  final fixed = _count(report['fixed']);
  return [
    ListTile(
      leading: Icon(
        issues == 0 ? Icons.check_circle_outline : Icons.warning_amber,
      ),
      title: Text(issues == 0 ? '未发现问题' : '发现 $issues 项问题'),
      subtitle: fixed > 0 ? Text('已修复 $fixed 项') : null,
    ),
    const Divider(),
    for (final item in _rows(report['items']))
      _Finding(item: item, labels: _healthLabels),
  ];
}

List<Widget> _startupReport(BuildContext context, _Report report) {
  final hasTrace = _count(report['startedAt']) > 0;
  final stage = _text(report['stage']);
  final failure = _text(report['failure']);
  final currentStep = _text(report['currentStep']);
  final fraction = report['installFraction'];
  final steps = _rows(report['steps']);
  final log = _text(report['logTail']);
  return [
    if (!hasTrace)
      ListTile(title: Text(log.isEmpty ? '暂无启动记录' : '本次应用进程暂无启动记录'))
    else ...[
      ListTile(
        leading: Icon(
          stage == 'failed' ? Icons.error_outline : Icons.timer_outlined,
        ),
        title: Text(_bootStages[stage] ?? '启动记录'),
        subtitle: Text(
          '${report['running'] == true ? '已用' : '总耗时'} '
          '${_count(report['elapsedMs'])} ms'
          '${report['runtimeReused'] == true ? ' · 已复用运行时' : ''}',
        ),
      ),
      if (failure.isNotEmpty)
        ListTile(title: const Text('失败原因'), subtitle: SelectableText(failure)),
      if ((stage == 'downloading' || stage == 'extracting') &&
          fraction is num &&
          fraction.isFinite)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: fraction.clamp(0, 1).toDouble()),
              Text('${(fraction.clamp(0, 1) * 100).round()}%'),
            ],
          ),
        ),
      if (steps.isNotEmpty || currentStep.isNotEmpty) const Divider(),
      for (final step in steps)
        ListTile(
          leading: const Icon(Icons.check_circle_outline),
          title: Text(_bootStep(step['key'])),
          subtitle: Text(
            '耗时 ${_count(step['durationMs'])} ms\n'
            '累计 ${_count(step['atMs'])} ms',
          ),
        ),
      if (report['running'] == true && currentStep.isNotEmpty)
        ListTile(
          leading: const Icon(Icons.pending_outlined),
          title: Text(_bootStep(currentStep)),
          subtitle: const Text('进行中'),
        ),
    ],
    if (log.isNotEmpty)
      ExpansionTile(
        leading: const Icon(Icons.article_outlined),
        title: const Text('启动日志片段'),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          SelectableText(
            log,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: DshTokens.of(context).text.mono,
            ),
          ),
        ],
      ),
  ];
}

class _DiagnosticsRepairPage extends StatefulWidget {
  const _DiagnosticsRepairPage();

  @override
  State<_DiagnosticsRepairPage> createState() => _DiagnosticsRepairPageState();
}

class _DiagnosticsRepairPageState extends State<_DiagnosticsRepairPage> {
  bool _repairing = false;
  bool _restarting = false;
  bool _restartOffered = false;
  _Report? _report;
  String? _note;

  bool get _busy => _repairing || _restarting;

  Future<void> _repair() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('执行一键修复？'),
        content: const Text(
          '修复前会停止本机引擎，当前对话或任务可能中断。'
          '修复会调整配置并清理过期日志，不会执行深度重置。'
          '修复结束后可自行重启引擎。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认修复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;
    setState(() {
      _repairing = true;
      _report = null;
      _note = null;
    });
    try {
      final report = await _read('Repair', {'confirm': true});
      if (!mounted) return;
      setState(() {
        _report = report;
        _restartOffered =
            _restartOffered ||
            report['restartNeeded'] == true ||
            report['engineStopped'] == true;
        _note = report['engineStopped'] == true ? '本机引擎已停止，可在方便时重启。' : null;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      final details = error.details;
      setState(() {
        _restartOffered =
            _restartOffered ||
            (details is Map && details['engineStopped'] == true);
        _note = switch (error.code) {
          'diagnostic_overview_stop_failed' => '无法确认引擎已停止，未执行修复。',
          'diagnostic_overview_engine_busy' => '引擎正在启动或维护，请稍后重试。',
          _ => '修复未完成，请重试。',
        };
      });
    } catch (_) {
      if (mounted) setState(() => _note = '修复未完成，请重试。');
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  Future<void> _restart() async {
    if (_busy || !_restartOffered) return;
    setState(() {
      _restarting = true;
      _note = null;
    });
    try {
      final accepted = await _channel.invokeMethod<bool>(
        'diagnosticOverviewRestart',
        {'confirm': true},
      );
      if (accepted != true) throw StateError('Restart unavailable');
      if (!mounted) return;
      setState(() {
        _restartOffered = false;
        _note = '已请求重启引擎';
      });
    } catch (_) {
      if (mounted) setState(() => _note = '无法请求重启引擎，请重试');
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final before = report?['beforeIssues'];
    final after = report?['afterIssues'];
    return PopScope<void>(
      canPop: !_repairing,
      child: SettingsDetailPage(
        title: '一键修复',
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _repair,
                  icon: const Icon(Icons.build_outlined),
                  label: Text(_repairing ? '正在修复' : '开始修复'),
                ),
                if (_restartOffered && !_repairing)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _restart,
                    icon: const Icon(Icons.restart_alt),
                    label: Text(_restarting ? '正在请求重启' : '重启引擎'),
                  ),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_note case final note?)
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(note),
            ),
          if (report != null) ...[
            ListTile(
              title: Text(
                '已修复 ${_count(report['fixed'])} 项 · 正常 ${_count(report['clean'])} 项'
                ' · 跳过 ${_count(report['skipped'])} 项 · 失败 ${_count(report['failed'])} 项',
              ),
              subtitle: Text(
                '修复前 ${before is int ? '$before 项问题' : '体检不可用'} · '
                '修复后 ${after is int ? '$after 项问题' : '体检不可用'}',
              ),
            ),
            const Divider(),
            for (final step in _rows(report['steps']))
              _Finding(item: step, labels: _repairLabels),
          ],
        ],
      ),
    );
  }
}

class _Finding extends StatelessWidget {
  const _Finding({required this.item, required this.labels});

  final _Report item;
  final Map<String, String> labels;

  @override
  Widget build(BuildContext context) {
    final (label, icon) = switch (item['status']) {
      'ok' || 'clean' => ('正常', Icons.check_circle_outline),
      'fixed' => ('已修复', Icons.build_circle_outlined),
      'warn' => ('警告', Icons.warning_amber),
      'fail' || 'failed' => ('失败', Icons.error_outline),
      'skipped' => ('已跳过', Icons.remove_circle_outline),
      _ => ('状态未知', Icons.info_outline),
    };
    final id = _text(item['id']);
    final title = _text(item['title']);
    final detail = _text(item['detail']);
    return ListTile(
      leading: Icon(icon),
      title: Text(labels[id] ?? (title.isEmpty ? id : title)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(label), if (detail.isNotEmpty) SelectableText(detail)],
      ),
    );
  }
}

String _bootStep(Object? key) => _bootSteps[key] ?? _text(key);

const _bootStages = {
  'preparing': '正在准备运行环境',
  'downloading': '正在下载运行时',
  'extracting': '正在解压运行时',
  'starting': '正在启动引擎',
  'loading': '正在加载引擎服务',
  'ready': '启动完成',
  'failed': '启动失败',
};

const _bootSteps = {
  'guardian-restore': '恢复内置补丁',
  'agent-seed': '写入 Agent 指令',
  'parallel-preflight': '准备启动服务',
  'orphan-reap': '回收残留进程',
  'bridge': '启动能力桥',
  'log-sweep': '回收日志空间',
  'home-owner-check': '检查文件属主',
  'hardssh-install': '准备 SSH 插件',
  'runtime-install': '准备运行时',
  'profile-plugins': '准备内置插件',
  'user-data': '链接用户数据',
  'spawn': '启动引擎',
  'health-poll': '等待引擎就绪',
};

const _healthLabels = {
  'runtime.entry': '引擎入口',
  'runtime.node': 'Node 运行时',
  'runtime.libs': '运行时依赖库',
  'runtime.arch': 'CPU 架构',
  'runtime.ssh': '内置 SSH 插件',
  'storage.home': '应用数据目录',
  'storage.allfiles': '所有文件访问权限',
  'link.sessions': '会话目录链接',
  'link.workspaces': '工作区目录链接',
  'registry': '工作区注册表',
  'sessions': '会话登记',
  'profile': '插件配置',
  'install.residue': '运行时安装',
  'space': '可用存储空间',
};

const _repairLabels = {
  'ownership': '文件属主与权限',
  'stale-locks': '过期锁文件',
  'logs': '日志与缓存',
  'workspace-registry': '工作区注册表',
  'session-trash': '旧会话回收站',
  'shebangs': '运行时脚本入口',
  'corepack': 'Corepack 入口',
  'frontend': '前端缓存',
  'pnpm': 'pnpm 工作区',
  'staged-tgz': '内置插件安装包',
  'extensions': '异常扩展',
  'orphans': '残留进程',
  'guardian': '已隔离的内置补丁',
  'kill-switch': '插件应急开关',
};
