import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import 'settings_background.dart';
import 'store_settings_pages.dart';

const MethodChannel _petChannel = MethodChannel('app.dsh.mobile/native_chat');

Map<String, Object?> _map(Object? value) => value is Map
    ? {
        for (final entry in value.entries)
          if (entry.key is String) entry.key as String: entry.value,
      }
    : const {};

List<Map<String, Object?>> _maps(Object? value) => value is List
    ? value.map(_map).where((item) => item['id'] is String).toList()
    : const [];

Future<Object?> _invoke(String method, [Map<String, Object?>? arguments]) =>
    _petChannel.invokeMethod<Object?>(method, arguments);

String _errorMessage(Object error) => switch (error) {
  MissingPluginException() => '当前宿主不支持桌宠设置。',
  PlatformException(:final message) when message != null => message,
  _ => '操作失败，请稍后重试。',
};

void _notify(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ==
    true;

class PetSettingsPage extends StatefulWidget {
  const PetSettingsPage({super.key});

  @override
  State<PetSettingsPage> createState() => _PetSettingsPageState();
}

class _PetSettingsPageState extends State<PetSettingsPage>
    with WidgetsBindingObserver {
  Map<String, Object?>? _snapshot;
  List<Map<String, Object?>> _packs = const [];
  List<Map<String, Object?>> _remotePacks = const [];
  bool _loading = true;
  bool _refreshing = false;
  bool _busy = false;
  bool _importing = false;
  String? _error;
  bool _packsExpanded = false;
  bool _remoteExpanded = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (ModalRoute.isCurrentOf(context) != false &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          (!_busy || _importing) &&
          _snapshot != null) {
        unawaited(_load(includePacks: false, quiet: true));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_busy &&
        ModalRoute.isCurrentOf(context) != false) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load({bool includePacks = true, bool quiet = false}) async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    if (_snapshot == null) setState(() => _loading = true);
    try {
      var next = _map(await _invoke('petSettingsSnapshot'));
      if (next['enabled'] is! bool) throw const FormatException();
      final nextPhase = _map(next['task'])['phase'];
      final refreshPacks =
          includePacks || (nextPhase == 'done' && _task['phase'] != 'done');
      final packs = refreshPacks
          ? _maps(await _invoke('petListPacks'))
          : _packs;
      if (refreshPacks &&
          next['packReady'] != packs.any((p) => p['current'] == true)) {
        next = _map(await _invoke('petSettingsSnapshot'));
        if (next['enabled'] is! bool) throw const FormatException();
      }
      if (!mounted) return;
      setState(() {
        _snapshot = next;
        _packs = packs;
        if (_packs.isEmpty) _packsExpanded = false;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!quiet) _setUnavailable(_errorMessage(error));
    } finally {
      _refreshing = false;
    }
  }

  void _setUnavailable([String message = '当前宿主没有桌宠设置能力']) {
    if (!mounted) return;
    setState(() {
      _snapshot = null;
      _loading = false;
      _error = message;
    });
  }

  bool get _running => _snapshot?['running'] == true;
  bool get _enabled => _snapshot?['enabled'] == true || _running;
  bool get _permission => _snapshot?['permission'] == true;
  bool get _packReady => _snapshot?['packReady'] == true;
  String get _bridge => _snapshot?['bridge'] as String? ?? 'unknown';
  int get _sizeDp => (_snapshot?['sizeDp'] as num?)?.round() ?? 150;
  bool get _soundEnabled => _snapshot?['soundEnabled'] == true;
  bool get _engineRunning => _snapshot?['engineRunning'] != false;

  String? get _readinessTitle {
    if (!_engineRunning) return '引擎未运行';
    if (!_permission) return '需要悬浮窗权限';
    if (!_packReady) return '需要动画包';
    if (_bridge == 'disabled') return '需要重启引擎';
    if (_bridge != 'ready') return '桌宠桥插件未就绪';
    return null;
  }

  String get _readinessDetail => switch (_readinessTitle) {
    '引擎未运行' => '启动引擎后即可使用桌宠。',
    '需要悬浮窗权限' => '授权后，桌宠才能显示在其他应用上方。',
    '需要动画包' => '安装一组动画资源后即可开启桌宠。',
    '需要重启引擎' => '桌宠桥插件已启用，重启引擎后即可连接。',
    '桌宠桥插件未就绪' => '安装并启用桌宠桥插件以连接引擎。',
    _ =>
      _running
          ? (_map(_snapshot?['status'])['connected'] == true
                ? '已连接到引擎。'
                : '桌宠正在等待引擎连接。')
          : '桌宠已具备运行条件。',
  };

  Future<void> _runReadinessAction() async {
    switch (_readinessTitle) {
      case '引擎未运行':
        await _restartEngine();
      case '需要悬浮窗权限':
        await _run(_openOverlayPermission);
      case '需要动画包':
        await _scrollToPacks();
        await _fetchPacks();
      case '需要重启引擎':
        await _restartEngine();
      case '桌宠桥插件未就绪':
        await _openPlugins();
      default:
        return;
    }
  }

  List<int> get _sizes =>
      (_snapshot?['sizes'] as List?)
          ?.whereType<num>()
          .map((value) => value.round())
          .toList() ??
      const [120, 150, 180, 240, 320, 400, 480, 600, 720, 1024];

  Future<void> _setEnabled(bool value) async {
    if (value && !_permission) {
      if (await _confirm(
        context,
        title: '需要悬浮窗权限',
        message: '桌宠需要悬浮窗权限才能显示在其他应用上方。',
        action: '前往授权',
      )) {
        await _run(_openOverlayPermission);
      }
      return;
    }
    if (value && !_packReady) {
      if (await _confirm(
        context,
        title: '需要动画包',
        message: '安装动画包后才能开启桌宠。',
        action: '查看可下载的动画包',
      )) {
        await _scrollToPacks();
        await _fetchPacks();
      }
      return;
    }
    if (value && _bridge != 'ready') {
      if (await _confirm(
        context,
        title: '桌宠桥插件未就绪',
        message: '请安装并启用受支持的桌宠桥插件。',
        action: '打开插件商店',
      )) {
        await _openPlugins();
      }
      return;
    }
    await _run(
      () => _invoke('petSetEnabled', {'enabled': value}),
      success: value ? '已请求开启桌宠' : null,
    );
  }

  Future<void> _run(
    Future<Object?> Function() action, {
    String? success,
    bool refreshPacks = false,
    bool importing = false,
  }) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _importing = importing;
    });
    try {
      final receipt = await action();
      if (receipt == false) throw const FormatException();
      if (mounted && receipt != null && success != null) {
        _notify(context, success);
      }
    } on Object catch (error) {
      if (mounted) _notify(context, _errorMessage(error));
    } finally {
      if (mounted) {
        await _load(includePacks: refreshPacks, quiet: true);
        if (mounted) {
          setState(() {
            _busy = false;
            _importing = false;
          });
        }
      }
    }
  }

  Future<void> _chooseSize() async {
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('桌宠大小'),
        children: [
          for (final size in _sizes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, size),
              child: Row(
                children: [
                  Expanded(child: Text('$size dp')),
                  if (size == _sizeDp)
                    Icon(
                      Icons.check_rounded,
                      color: DshPalette.of(context).ice,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
    if (selected == null || selected == _sizeDp) return;
    await _run(
      () => _invoke('petSetSize', {'sizeDp': selected}),
      success: '桌宠大小已更新',
    );
  }

  Future<void> _showTestBubble() async {
    await _run(() => _invoke('petShowTestBubble'), success: '已发送测试气泡');
  }

  Future<void> _togglePacks() async {
    if (_packs.isEmpty) {
      await _fetchPacks();
      return;
    }
    setState(() => _packsExpanded = !_packsExpanded);
  }

  Future<void> _selectPack(Map<String, Object?> pack) async {
    final id = pack['id'];
    if (id is! String || pack['current'] == true) return;
    await _run(
      () => _invoke('petSelectPack', {'id': id}),
      success: '已切换桌宠动画包',
      refreshPacks: true,
    );
  }

  Future<void> _deletePack(Map<String, Object?> pack) async {
    final id = pack['id'];
    if (id is! String) return;
    final installedAt = _installedAt(pack);
    if (!await _confirm(
      context,
      title: '删除动画包',
      message:
          '确定删除「${pack['name'] ?? id}」吗？本地动画文件将被移除。'
          '${installedAt == null ? '' : '\n安装于 $installedAt'}',
      action: '删除',
    ))
      return;
    await _run(
      () => _invoke('petDeletePack', {
        'id': id,
        'installedAt': pack['installedAt'],
        'confirmed': true,
      }),
      success: '动画包已删除',
      refreshPacks: true,
    );
  }

  Future<void> _fetchPacks() async {
    if (_remoteExpanded) {
      setState(() => _remoteExpanded = false);
      return;
    }
    if (_remotePacks.isNotEmpty) {
      setState(() => _remoteExpanded = true);
      return;
    }
    await _run(() async {
      final raw = await _invoke('petFetchPacks');
      if (!mounted) return raw;
      setState(() {
        _remotePacks = _maps(raw);
        _remoteExpanded = true;
      });
      return raw;
    });
  }

  Future<void> _downloadPack(Map<String, Object?> pack) async {
    final id = pack['id'];
    if (id is! String) return;
    await _run(
      () => _invoke('petDownloadPack', {'id': id}),
      success: '已开始下载动画包',
    );
  }

  Map<String, Object?> get _task => _map(_snapshot?['task']);
  bool get _packBusy =>
      ['downloading', 'installing', 'importing'].contains(_task['phase']);

  Future<void> _editIndexUrl() async {
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _PetIndexDialog(_snapshot?['indexUrl'] as String? ?? ''),
    );
    if (chosen == null) return;
    await _run(() async {
      final result = await _invoke('petSetIndexUrl', {'url': chosen});
      if (mounted && result == true) {
        setState(() {
          _remotePacks = const [];
          _remoteExpanded = false;
        });
      }
      return result;
    });
  }

  Future<void> _restartEngine() async {
    if (!await _confirm(
      context,
      title: '重启引擎',
      message: '重启会中断当前引擎任务。',
      action: '重启',
    ))
      return;
    await _run(
      () => _invoke('petRestartEngine', {'confirmed': true}),
      success: '已请求重启引擎',
    );
  }

  Future<void> _scrollToPacks() async {
    final anchor = _downloadAnchor.currentContext;
    if (anchor != null) {
      await Scrollable.ensureVisible(
        anchor,
        duration: const Duration(milliseconds: 200),
      );
    }
  }

  final _downloadAnchor = GlobalKey();

  Future<void> _openLines() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => const PetLinesPage()),
    );
    await _load();
  }

  Future<void> _openPlugins() async {
    if (!mounted || _busy) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            const PluginSettingsPage(initialSearch: 'dsh-pet-bridge'),
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _snapshot == null) {
      return const _PetPage(title: '悬浮桌宠', children: [_Loading()]);
    }
    if (_snapshot == null) {
      return _PetPage(
        title: '悬浮桌宠',
        children: [_LoadError(_error ?? '桌宠设置不可用', onRetry: _load)],
      );
    }
    final taskPhase = _task['phase'] as String? ?? 'idle';
    final status = _map(_snapshot?['status']);
    final statusError = status['error'] as String?;
    final readinessTitle = _readinessTitle;
    return _PetPage(
      title: '悬浮桌宠',
      children: [
        _PetReadinessPanel(
          title: readinessTitle ?? (_running ? '桌宠正在运行' : '桌宠已准备好'),
          detail: [
            _readinessDetail,
            if (statusError != null && statusError.isNotEmpty) statusError,
          ].join(' '),
          ready: readinessTitle == null,
          actionLabel: switch (readinessTitle) {
            '引擎未运行' => '启动引擎',
            '需要悬浮窗权限' => '前往授权',
            '需要动画包' => '查看动画包',
            '需要重启引擎' => '重启引擎',
            '桌宠桥插件未就绪' => '打开插件商店',
            _ => null,
          },
          onAction: readinessTitle == null || _busy
              ? null
              : _runReadinessAction,
        ),
        if (readinessTitle == null || _enabled)
          SwitchListTile(
            key: const ValueKey('pet-enabled'),
            contentPadding: EdgeInsets.zero,
            title: const Text('启用桌宠'),
            subtitle: Text(
              _running
                  ? '桌宠显示在其他应用上方'
                  : _enabled
                  ? '条件满足后桌宠将自动运行'
                  : '桌宠当前已关闭',
            ),
            value: _enabled,
            onChanged: _busy ? null : _setEnabled,
          ),
        const SizedBox(height: 16),
        const _SectionTitle('动画包'),
        _SettingsGroup(
          children: [
            ListTile(
              key: const ValueKey('pet-installed-packs'),
              title: const Text('已安装动画包'),
              subtitle: Text(
                _packs.isEmpty
                    ? '尚未安装'
                    : '当前使用 ${_packs.where((p) => p['current'] == true).map((p) => p['name']).firstOrNull ?? '未选择'}',
              ),
              trailing: Icon(
                _packsExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
              onTap: _busy ? null : _togglePacks,
            ),
            if (_packsExpanded)
              for (final pack in _packs) _packTile(pack),
            KeyedSubtree(
              key: _downloadAnchor,
              child: ListTile(
                key: const ValueKey('pet-download-packs'),
                title: const Text('下载动画包'),
                subtitle: _remoteExpanded
                    ? Text('可下载 ${_remotePacks.length} 个动画包')
                    : null,
                trailing: Icon(
                  _remoteExpanded
                      ? Icons.expand_less_rounded
                      : Icons.download_rounded,
                ),
                onTap: _busy ? null : _fetchPacks,
              ),
            ),
            if (_remoteExpanded)
              for (final pack in _remotePacks) _remotePackTile(pack),
            ListTile(
              key: const ValueKey('pet-import-pack'),
              title: const Text('导入本地动画包'),
              subtitle: const Text('选择 .zip 资源包并校验后安装'),
              trailing: const Icon(Icons.file_upload_outlined),
              onTap: _busy || _packBusy
                  ? null
                  : () => _run(
                      _openPackPicker,
                      success: '动画包已导入',
                      refreshPacks: true,
                      importing: true,
                    ),
            ),
            ListTile(
              title: const Text('动画包索引地址'),
              subtitle: Text(_snapshot?['indexUrl'] as String? ?? ''),
              trailing: const Icon(Icons.edit_outlined),
              onTap: _busy ? null : _editIndexUrl,
            ),
            if (taskPhase != 'idle') _taskTile(taskPhase),
          ],
        ),
        const SizedBox(height: 24),
        const _SectionTitle('外观与互动'),
        _SettingsGroup(
          children: [
            ListTile(
              key: const ValueKey('pet-size'),
              title: const Text('桌宠大小'),
              subtitle: const Text('调整悬浮角色的显示尺寸'),
              trailing: Text('$_sizeDp dp'),
              onTap: _busy ? null : _chooseSize,
            ),
            SwitchListTile(
              key: const ValueKey('pet-sound'),
              title: const Text('点击音效'),
              subtitle: const Text('桌宠互动时播放音效'),
              value: _soundEnabled,
              onChanged: _busy
                  ? null
                  : (value) =>
                        _run(() => _invoke('petSetSound', {'enabled': value})),
            ),
            ListTile(
              key: const ValueKey('pet-test-bubble'),
              title: const Text('测试气泡'),
              subtitle: const Text('向正在运行的桌宠发送一条测试台词'),
              trailing: const Icon(Icons.chat_bubble_outline_rounded),
              onTap: !_running || _busy || status['bridgeMissing'] == true
                  ? null
                  : _showTestBubble,
            ),
            ListTile(
              key: const ValueKey('pet-lines'),
              title: const Text('台词库'),
              subtitle: Text(_lineCountText),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _busy ? null : _openLines,
            ),
          ],
        ),
      ],
    );
  }

  String get _lineCountText {
    final count = _snapshot?['linesCount'];
    return count is num ? '$count 条台词' : '管理台词';
  }

  Widget _packTile(Map<String, Object?> pack) {
    final colors = DshPalette.of(context);
    final id = pack['id'] as String? ?? '';
    final current = pack['current'] == true;
    return ListTile(
      key: ValueKey('pet-pack-$id'),
      title: Text(pack['name'] as String? ?? id),
      subtitle: Text(
        [
          if (current) '使用中',
          '${pack['animations'] ?? 0} 个动画',
          ?_byteSize(pack['bytes']),
          ?_installedAt(pack),
        ].join(' · '),
      ),
      leading: Icon(
        current ? Icons.check_circle_rounded : Icons.circle_outlined,
        color: current ? colors.good : colors.inkFaint,
      ),
      trailing: IconButton(
        key: ValueKey('pet-delete-$id'),
        tooltip: '删除动画包',
        icon: const Icon(Icons.delete_outline_rounded),
        onPressed: _busy || _packBusy ? null : () => _deletePack(pack),
      ),
      onTap: current || _busy || _packBusy ? null : () => _selectPack(pack),
    );
  }

  Widget _remotePackTile(Map<String, Object?> pack) {
    final id = pack['id'] as String? ?? '';
    return ListTile(
      key: ValueKey('pet-download-$id'),
      title: Text(pack['name'] as String? ?? id),
      subtitle: Text(
        [
          if (pack['resolution'] case final String resolution) resolution,
          if (pack['animations'] case final int count when count > 0)
            '$count 个动画',
          ?_byteSize(pack['size']),
        ].join(' · '),
      ),
      trailing: const Icon(Icons.download_rounded),
      onTap: _busy || _packBusy ? null : () => _downloadPack(pack),
    );
  }

  Widget _taskTile(String phase) {
    final percent = (_task['percent'] as num?)?.clamp(0, 100).round();
    final name = _task['name'] as String? ?? '';
    final cancelling = _task['cancelling'] == true;
    final title = switch (phase) {
      'downloading' when cancelling => '正在取消下载',
      'downloading' => '正在下载 $name',
      'installing' => '正在安装 $name',
      'importing' => '正在导入动画包',
      'done' => '$name 已安装',
      'failed' => '下载或安装失败',
      'cancelled' => '下载已取消',
      _ => name,
    };
    final route = switch (_task['viaProxy']) {
      true => '代理',
      false => '直连',
      _ => null,
    };
    return ListTile(
      key: const ValueKey('pet-download-task'),
      title: Text(title),
      subtitle: switch (phase) {
        'downloading' || 'installing' || 'importing' => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(
                value: phase == 'installing' ? null : (percent ?? 0) / 100,
              ),
              if (phase != 'installing')
                Text('${percent ?? 0}%${route == null ? '' : ' · $route'}'),
            ],
          ),
        ),
        'failed' => Text(_task['error'] as String? ?? '请重试'),
        _ => null,
      },
      trailing: phase == 'downloading'
          ? IconButton(
              key: const ValueKey('pet-cancel-download'),
              tooltip: '取消下载',
              icon: const Icon(Icons.close_rounded),
              onPressed: _busy || cancelling
                  ? null
                  : () => _run(() => _invoke('petCancelDownload')),
            )
          : _packBusy
          ? null
          : IconButton(
              tooltip: '关闭下载结果',
              icon: const Icon(Icons.close_rounded),
              onPressed: _busy
                  ? null
                  : () => _run(() => _invoke('petClearDownload')),
            ),
    );
  }

  String? _installedAt(Map<String, Object?> pack) {
    final time = pack['installedAt'];
    if (time is! int || time <= 0) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(time);
    final labels = MaterialLocalizations.of(context);
    return '${labels.formatCompactDate(date)} ${labels.formatTimeOfDay(TimeOfDay.fromDateTime(date))}';
  }

  String? _byteSize(Object? raw) {
    if (raw is! num || raw <= 0) return null;
    const mib = 1024 * 1024;
    final (amount, unit) = raw >= mib * 1024
        ? (raw / (mib * 1024), 'GB')
        : raw >= mib
        ? (raw / mib, 'MB')
        : (raw / 1024, 'KB');
    return '${amount.toStringAsFixed(amount >= 10 ? 0 : 1)} $unit';
  }

  Future<Object?> _openOverlayPermission() =>
      _invoke('petOpenOverlayPermission');
  Future<Object?> _openPackPicker() => _invoke('petImportPack');
}

class PetLinesPage extends StatefulWidget {
  const PetLinesPage({super.key});

  @override
  State<PetLinesPage> createState() => _PetLinesPageState();
}

class _PetLinesPageState extends State<PetLinesPage> {
  List<Map<String, Object?>> _categories = const [];
  String? _error;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    try {
      final raw = await _invoke('petListLines');
      if (raw is! List) throw const FormatException();
      if (!mounted) return;
      setState(() {
        _categories = _maps(raw);
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errorMessage(error);
      });
    }
  }

  Future<void> _openCategory(Map<String, Object?> category) async {
    final id = category['id'];
    if (id is! String) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _PetLinesEditorPage(
          id: id,
          title: category['title'] as String? ?? id,
        ),
      ),
    );
    await _load();
  }

  Future<void> _export() =>
      _run(() => _invoke('petExportLines'), success: (_) => '台词库已导出');

  Future<void> _import() async {
    if (!await _confirm(
      context,
      title: '导入台词库',
      message: '文件包含的分类会覆盖当前台词。',
      action: '继续导入',
    ))
      return;
    await _run(
      () => _invoke('petImportLines', {'confirmed': true}),
      success: (value) => '已导入 $value 个分类',
    );
  }

  Future<void> _resetAll() async {
    if (!await _confirm(
      context,
      title: '恢复全部内置台词',
      message: '所有分类的自定义台词都会被移除。',
      action: '恢复',
    ))
      return;
    await _run(
      () => _invoke('petResetAllLines', {'confirmed': true}),
      success: (_) => '已恢复全部内置台词',
    );
  }

  Future<void> _run(
    Future<Object?> Function() action, {
    required String Function(Object value) success,
  }) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final receipt = await action();
      if (receipt == false) throw const FormatException();
      if (!mounted || receipt == null) return;
      _notify(context, success(receipt));
      await _load();
    } on Object catch (error) {
      if (mounted) _notify(context, _errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _PetPage(
      title: '台词库',
      children: _loading
          ? const [_Loading()]
          : _error != null
          ? [_LoadError(_error!, onRetry: _load)]
          : [
              const _SectionTitle('导入与导出'),
              _SettingsGroup(
                children: [
                  ListTile(
                    key: const ValueKey('pet-export-lines'),
                    title: const Text('导出台词库'),
                    subtitle: const Text('保存为 JSON 文件'),
                    trailing: const Icon(Icons.file_download_outlined),
                    onTap: _busy ? null : _export,
                  ),
                  ListTile(
                    key: const ValueKey('pet-import-lines'),
                    title: const Text('导入台词库'),
                    subtitle: const Text('从 JSON 文件恢复自定义台词'),
                    trailing: const Icon(Icons.file_upload_outlined),
                    onTap: _busy ? null : _import,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const _SectionTitle('分类'),
              _SettingsGroup(
                children: [
                  for (final category in _categories)
                    ListTile(
                      key: ValueKey('pet-lines-${category['id']}'),
                      title: Text(
                        category['title'] as String? ??
                            category['id'] as String,
                      ),
                      subtitle: Text(
                        '${category['count'] ?? 0} 条${category['customized'] == true ? ' · 已自定义' : ''}',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy ? null : () => _openCategory(category),
                    ),
                ],
              ),
              const SizedBox(height: 24),
              _SettingsGroup(
                children: [
                  ListTile(
                    key: const ValueKey('pet-reset-all-lines'),
                    title: const Text('恢复全部内置台词'),
                    trailing: const Icon(Icons.restore_rounded),
                    onTap:
                        _busy ||
                            !_categories.any((c) => c['customized'] == true)
                        ? null
                        : _resetAll,
                  ),
                ],
              ),
            ],
    );
  }
}

class _PetLinesEditorPage extends StatefulWidget {
  const _PetLinesEditorPage({required this.id, required this.title});
  final String id;
  final String title;

  @override
  State<_PetLinesEditorPage> createState() => _PetLinesEditorPageState();
}

class _PetLinesEditorPageState extends State<_PetLinesEditorPage> {
  late final TextEditingController _controller;
  String _savedText = '';
  String? _error;
  bool _customized = false;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _read();
  }

  Future<void> _read() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await _invoke('petReadLines', {'id': widget.id});
      if (!mounted) return;
      _applyLines(raw);
    } on Object catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _applyLines(Object? raw) {
    final data = _map(raw);
    final text = data['text'];
    if (text is! String) throw const FormatException();
    setState(() {
      _savedText = text;
      _controller.text = text;
      _customized = data['customized'] == true;
    });
  }

  Future<void> _write(
    String method,
    Map<String, Object?> arguments,
    String success,
  ) async {
    if (!mounted || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final raw = await _invoke(method, {'id': widget.id, ...arguments});
      if (!mounted) return;
      _applyLines(raw);
      _notify(context, success);
    } on Object catch (error) {
      if (mounted) _notify(context, _errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() =>
      _write('petSaveLines', {'text': _controller.text}, '台词已保存');

  Future<void> _reset() async {
    if (!await _confirm(
      context,
      title: '恢复内置台词',
      message: '当前分类的自定义台词会被移除。',
      action: '恢复',
    ))
      return;
    await _write('petResetLines', {'confirmed': true}, '已恢复内置台词');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _PetPage(
      title: widget.title,
      children: _loading
          ? const [_Loading()]
          : _error != null
          ? [_LoadError(_error!, onRetry: _read)]
          : [
              _SettingsGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: TextField(
                      key: const ValueKey('pet-lines-text'),
                      controller: _controller,
                      minLines: 8,
                      maxLines: 18,
                      readOnly: _busy,
                      textAlignVertical: TextAlignVertical.top,
                      keyboardType: TextInputType.multiline,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: '台词（每行一句）',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _SettingsGroup(
                children: [
                  ListTile(
                    key: const ValueKey('pet-save-lines'),
                    title: const Text('保存'),
                    trailing: const Icon(Icons.save_outlined),
                    onTap:
                        _busy ||
                            _controller.text.trim().isEmpty ||
                            _controller.text == _savedText
                        ? null
                        : _save,
                  ),
                  ListTile(
                    key: const ValueKey('pet-reset-lines'),
                    title: const Text('恢复内置台词'),
                    trailing: const Icon(Icons.restore_rounded),
                    onTap: _busy || !_customized ? null : _reset,
                  ),
                ],
              ),
            ],
    );
  }
}

class _PetPage extends StatelessWidget {
  const _PetPage({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: colors.paper,
      appBar: AppBar(
        title: Text(
          title,
          style: theme.textTheme.titleLarge?.copyWith(
            color: colors.ink,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: colors.paper,
        foregroundColor: colors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: SettingsBackdrop(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator()),
  );
}

class _LoadError extends StatelessWidget {
  const _LoadError(this.message, {required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      children: [
        const SizedBox(height: 24),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        FilledButton(onPressed: onRetry, child: const Text('重试')),
      ],
    ),
  );
}

class _PetIndexDialog extends StatefulWidget {
  const _PetIndexDialog(this.url);
  final String url;

  @override
  State<_PetIndexDialog> createState() => _PetIndexDialogState();
}

class _PetIndexDialogState extends State<_PetIndexDialog> {
  late final _controller = TextEditingController(text: widget.url);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('动画包索引地址'),
    content: TextField(
      controller: _controller,
      keyboardType: TextInputType.url,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'HTTP 或 HTTPS 地址'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, ''),
        child: const Text('使用默认'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: const Text('保存'),
      ),
    ],
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
    child: Text(
      text,
      style: TextStyle(
        color: DshPalette.of(context).inkSoft,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.line.withValues(alpha: .42)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 20,
                endIndent: 20,
                color: colors.line.withValues(alpha: .5),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _PetReadinessPanel extends StatelessWidget {
  const _PetReadinessPanel({
    required this.title,
    required this.detail,
    required this.ready,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String detail;
  final bool ready;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final accent = ready ? colors.good : colors.warn;
    return Material(
      color: colors.surfaceRaised,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  ready ? Icons.check_circle_rounded : Icons.info_rounded,
                  color: accent,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        detail,
                        style: TextStyle(
                          color: colors.inkSoft,
                          fontSize: 13,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.tonal(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
