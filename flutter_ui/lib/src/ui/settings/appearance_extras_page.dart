import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/display_scale.dart';
import 'settings_detail_pages.dart' show SettingsDetailPage;

const _channel = MethodChannel('app.dsh.mobile/native_chat');
const _orientations = {'portrait': '竖屏', 'landscape': '横屏', 'auto': '跟随设备旋转'};
const _immersiveModes = {
  'off': '显示系统栏',
  'status': '仅隐藏状态栏',
  'status_nav': '隐藏状态栏和导航栏',
};
const _docks = {
  'top': '灵动岛 · 顶部',
  'left': '灵动岛 · 左侧',
  'right': '灵动岛 · 右侧',
  'bottom': '底部工具栏',
};
const _minZoom = 50;
const _maxZoom = 150;
const _zoomStep = 5;
const _defaultZoom = 90;

class WebShellAppearancePage extends StatefulWidget {
  const WebShellAppearancePage({super.key});

  @override
  State<WebShellAppearancePage> createState() => _WebShellAppearancePageState();
}

class _WebShellAppearancePageState extends State<WebShellAppearancePage> {
  _AppearanceSnapshot? _snapshot;
  bool _busy = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_update());
  }

  Future<void> _update([Map<String, Object>? change]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _loadFailed = false;
    });
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        change == null ? 'appearanceExtrasGet' : 'appearanceExtrasSet',
        change,
      );
      if (!mounted) return;
      if (response == null) {
        throw StateError('Web appearance response unavailable');
      }
      final snapshot = _AppearanceSnapshot.fromMap(response);
      setState(() => _snapshot = snapshot);
    } catch (_) {
      if (!mounted) return;
      if (change == null) {
        setState(() => _loadFailed = true);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能保存 Web 外观设置')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _choice({
    required String title,
    required IconData icon,
    required String field,
    required String current,
    required Map<String, String> choices,
    String? scope,
  }) => _tile(
    title: title,
    icon: icon,
    value: choices[current]!,
    scope: scope,
    onTap: () async {
      final picked = await showDialog<String>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: Text(title),
          children: [
            for (final MapEntry(:key, :value) in choices.entries)
              ListTile(
                selected: key == current,
                leading: Icon(
                  key == current
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(value),
                onTap: () => Navigator.pop(dialog, key),
              ),
          ],
        ),
      );
      if (mounted && picked != null && picked != current) {
        await _update({field: picked});
      }
    },
  );

  Widget _tile({
    required String title,
    required IconData icon,
    required String value,
    required VoidCallback onTap,
    String? scope,
  }) => ListTile(
    minTileHeight: DshDisplayScope.atLeastTarget(context, 56),
    enabled: !_busy,
    leading: Icon(icon),
    title: Text(title),
    subtitle: scope == null
        ? Text(value)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text(value), Text(scope)],
          ),
    isThreeLine: scope != null,
    trailing: const Icon(Icons.chevron_right),
    onTap: _busy ? null : onTap,
  );

  Future<void> _chooseZoom(int current) async {
    var draft = current;
    final picked = await showDialog<int>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDraft) => AlertDialog(
          title: const Text('网页缩放'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$draft%'),
              Slider(
                value: draft.toDouble(),
                min: _minZoom.toDouble(),
                max: _maxZoom.toDouble(),
                divisions: (_maxZoom - _minZoom) ~/ _zoomStep,
                label: '$draft%',
                semanticFormatterCallback: (value) => '${value.round()}%',
                onChanged: (value) => setDraft(() => draft = value.round()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => setDraft(() => draft = _defaultZoom),
              child: const Text('恢复默认'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, draft),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (mounted && picked != null && picked != current) {
      await _update({'zoom': picked});
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    return SettingsDetailPage(
      title: 'Web 外观',
      children: [
        if (_busy && snapshot == null) const LinearProgressIndicator(),
        if (_loadFailed)
          ListTile(
            leading: const Icon(Icons.error_outline),
            title: const Text('无法读取 Web 外观设置'),
            trailing: TextButton(onPressed: _update, child: const Text('重试')),
          ),
        if (snapshot != null) ...[
          const _SectionHeading('应用内 Web 界面'),
          _choice(
            title: '屏幕方向',
            icon: Icons.screen_rotation_outlined,
            field: 'orientation',
            current: snapshot.orientation,
            choices: _orientations,
            scope: '也供部分 Android 页面使用',
          ),
          _choice(
            title: '沉浸模式',
            icon: Icons.fullscreen,
            field: 'immersive',
            current: snapshot.immersive,
            choices: _immersiveModes,
          ),
          _choice(
            title: '状态悬浮窗',
            icon: Icons.dock_outlined,
            field: 'dock',
            current: snapshot.dock,
            choices: _docks,
          ),
          _tile(
            title: '网页缩放',
            icon: Icons.zoom_in,
            value: '${snapshot.zoom}%',
            scope: '用于应用内 Web 的移动布局',
            onTap: () => _chooseZoom(snapshot.zoom),
          ),
          const Divider(height: 24),
          const _SectionHeading('引擎 Web 界面'),
          SwitchListTile(
            secondary: const Icon(Icons.phone_iphone_outlined),
            title: const Text('官方推荐手机布局'),
            subtitle: const Text('社区移动布局插件 · 重启引擎后生效'),
            value: snapshot.officialMobileLayout,
            onChanged: _busy
                ? null
                : (enabled) => _update({'officialMobileLayout': enabled}),
          ),
        ],
      ],
    );
  }
}

class _AppearanceSnapshot {
  _AppearanceSnapshot.fromMap(Map<Object?, Object?> data)
    : orientation = _choiceValue(data['orientation'], _orientations),
      immersive = _choiceValue(data['immersive'], _immersiveModes),
      dock = _choiceValue(data['dock'], _docks),
      zoom = (data['zoom'] as int).clamp(_minZoom, _maxZoom),
      officialMobileLayout = data['officialMobileLayout'] as bool;

  final String orientation;
  final String immersive;
  final String dock;
  final int zoom;
  final bool officialMobileLayout;

  static String _choiceValue(Object? value, Map<String, String> choices) {
    if (value is String && choices.containsKey(value)) return value;
    throw const FormatException('Invalid Web appearance preference');
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: Semantics(
      header: true,
      child: Text(label, style: Theme.of(context).textTheme.titleSmall),
    ),
  );
}
