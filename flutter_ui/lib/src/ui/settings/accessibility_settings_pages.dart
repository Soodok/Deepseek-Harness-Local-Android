import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../chat_strings.dart';
import 'settings_background.dart';
import 'settings_detail_pages.dart' show groupSettingsRows;
import 'settings_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');
const _rates = ['-20%', '-10%', '+0%', '+10%', '+20%', '+30%'];

Future<T?> _call<T>(String operation, [Object? arguments]) =>
    _channel.invokeMethod<T>('accessibilitySettings$operation', arguments);

Future<Map<String, Object?>> _read(
  String operation, [
  Object? arguments,
]) async {
  final data = await _channel.invokeMapMethod<String, Object?>(
    'accessibilitySettings$operation',
    arguments,
  );
  return data ?? (throw PlatformException(code: 'missing_snapshot'));
}

String _text(BuildContext context, String chinese, String english) =>
    DshChatStrings.of(context).languageCode == 'zh' ? chinese : english;

ValueKey<String> _key(String id) => ValueKey('accessibility-settings-$id');

String _string(Object? value) => value is String ? value : '';

List<Map<Object?, Object?>> _rows(Object? value) =>
    value is List ? value.whereType<Map<Object?, Object?>>().toList() : [];

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));
}

class AccessibilityControls extends StatefulWidget {
  const AccessibilityControls({super.key});

  @override
  State<AccessibilityControls> createState() => _AccessibilityControlsState();
}

class _AccessibilityControlsState extends State<AccessibilityControls> {
  late final AppLifecycleListener _lifecycle;
  Map<String, Object?>? _snapshot;
  Timer? _timer;
  var _polls = 0;
  var _request = 0;
  var _foreground = true;
  var _failed = false;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (_foreground) {
          _refresh(restartPolling: true);
        } else {
          _timer?.cancel();
        }
      },
    );
    _refresh(restartPolling: true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool restartPolling = false}) async {
    if (_busy) return;
    if (restartPolling) _polls = 8;
    final request = ++_request;
    try {
      final data = await _read('Snapshot');
      if (!mounted || request != _request) return;
      _apply(data);
    } on Exception {
      if (!mounted || request != _request) return;
      setState(() => _failed = true);
      _schedulePoll();
    }
  }

  void _apply(Map<String, Object?> data) {
    setState(() {
      _snapshot = data;
      _failed = false;
    });
    _schedulePoll();
  }

  void _schedulePoll() {
    _timer?.cancel();
    final data = _snapshot;
    final transitioning =
        data != null &&
        (data['serviceEnabled'] == true) != (data['service'] == 'connected');
    if (_foreground && !_busy && transitioning && _polls > 0) {
      _polls--;
      _timer = Timer(DshWaits.hostPoll, _refresh);
    }
  }

  Future<void> _change(String operation, bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    _timer?.cancel();
    _request++;
    try {
      final data = await _read(operation, {'enabled': enabled});
      if (!mounted) return;
      if (operation == 'SetService') _polls = 8;
      _apply(data);
    } on Exception catch (error) {
      if (!mounted) return;
      final unauthorized =
          error is PlatformException && error.code == 'unauthorized';
      _notice(
        context,
        unauthorized
            ? _text(context, '请在 Android 设置中授权。', 'Use Android settings.')
            : _text(context, '更改未生效。', 'The change did not take effect.'),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _refresh();
      }
    }
  }

  Future<void> _openAndroid() async {
    if (_busy) return;
    try {
      if (await _call<bool>('OpenAndroid') == true) return;
    } on Exception {
      // An OEM may omit the Settings destination.
    }
    if (!mounted) return;
    _notice(
      context,
      _text(context, '无法打开 Android 设置。', 'Could not open Android settings.'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final connected = snapshot?['service'] == 'connected';
    final enabled = snapshot?['serviceEnabled'] == true;
    final safety = _string(snapshot?['safety']);
    final status = switch (snapshot?['service']) {
      'connected' when !enabled => _text(context, '正在断开', 'Disconnecting'),
      'connected' => _text(context, '已连接', 'Connected'),
      'waiting' => _text(
        context,
        '已开启，等待连接',
        'Enabled, waiting for connection',
      ),
      'disabled' => _text(context, '未开启', 'Disabled'),
      _ => _text(context, '状态未知', 'Unknown'),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snapshot == null && !_failed) const LinearProgressIndicator(),
        if (_failed)
          ListTile(
            key: _key('retry'),
            leading: const Icon(Icons.refresh),
            title: Text(
              _text(context, '重新读取无障碍状态', 'Retry accessibility status'),
            ),
            onTap: () => _refresh(restartPolling: true),
          ),
        if (snapshot?['directToggle'] == true)
          SwitchListTile(
            key: _key('service-toggle'),
            secondary: const Icon(Icons.accessibility_new),
            title: Text(
              _text(context, 'DSH 无障碍服务', 'DSH accessibility service'),
            ),
            subtitle: Text(status),
            value: enabled,
            onChanged: _busy || _failed
                ? null
                : (value) => _change('SetService', value),
          )
        else
          ListTile(
            leading: const Icon(Icons.accessibility_new),
            title: Text(
              _text(context, 'DSH 无障碍服务', 'DSH accessibility service'),
            ),
            subtitle: Text(status),
          ),
        ListTile(
          key: _key('android'),
          leading: const Icon(Icons.settings_outlined),
          title: Text(
            _text(context, 'Android 无障碍设置', 'Android accessibility settings'),
          ),
          trailing: const Icon(Icons.open_in_new),
          onTap: _busy ? null : _openAndroid,
        ),
        if (snapshot != null) ...[
          SwitchListTile(
            key: _key('overlay'),
            secondary: const Icon(Icons.picture_in_picture_alt_outlined),
            title: Text(_text(context, '状态悬浮窗', 'Status overlay')),
            subtitle: connected
                ? null
                : Text(
                    _text(context, '需要无障碍服务连接', 'Requires a connected service'),
                  ),
            value: snapshot['overlayShown'] == true,
            onChanged: connected && !_busy && !_failed
                ? (value) => _change('SetOverlay', value)
                : null,
          ),
          SwitchListTile(
            key: _key('touch-markers'),
            secondary: const Icon(Icons.touch_app_outlined),
            title: Text(_text(context, 'AI 触摸点', 'AI touch markers')),
            value: snapshot['touchMarkers'] == true,
            onChanged: _busy || _failed
                ? null
                : (value) => _change('SetTouchMarkers', value),
          ),
        ],
        ListTile(
          key: _key('memory'),
          leading: const Icon(Icons.history),
          title: Text(_text(context, '任务记忆', 'Task memory')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _push(context, const AccessibilityTaskMemoryPage()),
        ),
        ListTile(
          key: _key('voice'),
          leading: const Icon(Icons.mic_none),
          title: Text(_text(context, '语音服务', 'Voice services')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _push(context, const AccessibilityVoicePage()),
        ),
        if (safety.isNotEmpty)
          ListTile(
            key: _key('safety'),
            leading: const Icon(Icons.shield_outlined),
            title: Text(_text(context, '安全边界', 'Safety boundaries')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showSettingsNotice(
              context,
              title: _text(context, '安全边界', 'Safety boundaries'),
              message: safety,
              actionLabel: _text(context, '知道了', 'Got it'),
              icon: Icons.shield_outlined,
            ),
          ),
      ],
    );
  }
}

class AccessibilityTaskMemoryPage extends StatefulWidget {
  const AccessibilityTaskMemoryPage({super.key});

  @override
  State<AccessibilityTaskMemoryPage> createState() => _TaskMemoryPageState();
}

class _TaskMemoryPageState extends State<AccessibilityTaskMemoryPage> {
  Map<String, Object?>? _data;
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final data = await _read('MemorySnapshot');
      if (mounted) {
        setState(() {
          _data = data;
          _failed = false;
        });
      }
    } on Exception {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(String field, bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final changes = await _read('MemoryUpdate', {field: value});
      final recording = changes['recordEnabled'];
      final learning = changes['autoLearn'];
      if (recording is! bool || learning is! bool || changes[field] != value) {
        throw PlatformException(code: 'memory_failed');
      }
      if (mounted) {
        setState(
          () => _data = {
            ...?_data,
            'recordEnabled': recording,
            'autoLearn': learning,
          },
        );
      }
    } on Exception {
      if (mounted) {
        _notice(
          context,
          _text(context, '无法保存记忆设置。', 'Could not save memory settings.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final entries = _rows(data?['entries']);
    final rate = data?['hitRate'];
    final total = data?['total'] ?? 0;
    final pending = data?['pending'] ?? 0;
    return _TaskView(
      title: _text(context, '任务记忆', 'Task memory'),
      actions: [_refreshButton(context, 'memory', _busy ? null : _load)],
      rows: [
        if (_busy) const LinearProgressIndicator(),
        if (_failed)
          ListTile(
            leading: const Icon(Icons.cloud_off_outlined),
            title: Text(
              _text(context, '任务记忆暂不可用', 'Task memory is unavailable'),
            ),
            onTap: _busy ? null : _load,
          ),
        if (data != null) ...[
          ListTile(
            leading: const Icon(Icons.analytics_outlined),
            title: Text(
              _text(
                context,
                '$total 条记忆 · $pending 条待确认',
                '$total memories · $pending pending',
              ),
            ),
            subtitle: rate is num
                ? Text(
                    _text(
                      context,
                      '本应用命中率 ${(rate * 100).round()}%',
                      'This app hit rate ${(rate * 100).round()}%',
                    ),
                  )
                : null,
          ),
          SwitchListTile(
            key: _key('memory-record'),
            title: Text(_text(context, '任务录制', 'Record tasks')),
            value: data['recordEnabled'] == true,
            onChanged: _busy || _failed
                ? null
                : (value) => _change('recordEnabled', value),
          ),
          SwitchListTile(
            key: _key('memory-learn'),
            title: Text(_text(context, '自动学习', 'Learn automatically')),
            value: data['autoLearn'] == true,
            onChanged: _busy || _failed
                ? null
                : (value) => _change('autoLearn', value),
          ),
          const Divider(),
          if (entries.isEmpty)
            ListTile(title: Text(_text(context, '暂无任务记忆', 'No task memories'))),
          for (final entry in entries)
            if (entry['id'] case final String id when id.isNotEmpty)
              ListTile(
                key: _key('memory-entry-$id'),
                title: Text(_memoryTitle(context, entry)),
                subtitle: Text(_memorySummary(context, entry)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _push(context, _MemoryDetailPage(id: id)),
              ),
        ],
      ],
    );
  }
}

String _memoryTitle(BuildContext context, Map<Object?, Object?> data) {
  final title = _string(data['title']);
  final intent = _string(data['intent']);
  return title.isNotEmpty
      ? title
      : intent.isNotEmpty
      ? intent
      : _text(context, '未命名任务', 'Untitled task');
}

String _memorySummary(BuildContext context, Map<Object?, Object?> data) {
  final steps = data['steps'] ?? 0;
  final status = data['pending'] == true
      ? _text(context, '待确认', 'Pending')
      : data['state'] == 'disabled'
      ? _text(context, '已停用', 'Disabled')
      : '';
  return [
    if (_string(data['pkg']).isNotEmpty) _string(data['pkg']),
    _text(context, '$steps 步', '$steps steps'),
    if (status.isNotEmpty) status,
  ].join(' · ');
}

class _MemoryDetailPage extends StatefulWidget {
  const _MemoryDetailPage({required this.id});

  final String id;

  @override
  State<_MemoryDetailPage> createState() => _MemoryDetailPageState();
}

class _MemoryDetailPageState extends State<_MemoryDetailPage> {
  late var _requested = _read('MemoryDetail', {'id': widget.id});

  void _refresh() =>
      setState(() => _requested = _read('MemoryDetail', {'id': widget.id}));

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _requested,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final loading = snapshot.connectionState == ConnectionState.waiting;
      return _TaskView(
        title: _text(context, '记忆详情', 'Memory details'),
        actions: [
          _refreshButton(context, 'memory-detail', loading ? null : _refresh),
        ],
        rows: [
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError)
            ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(
                _text(context, '无法读取这条记忆', 'Could not load this memory'),
              ),
              onTap: _refresh,
            )
          else if (data != null) ...[
            ListTile(
              title: Text(_memoryTitle(context, data)),
              subtitle: Text(_memorySummary(context, data)),
            ),
            if (_string(data['intent']).isNotEmpty &&
                data['intent'] != data['title'])
              ListTile(title: Text(_string(data['intent']))),
            for (final (index, action) in _rows(data['actions']).indexed)
              ListTile(
                leading: Text('${index + 1}'),
                title: Text(_string(action['action'])),
                subtitle: _string(action['target']).isEmpty
                    ? null
                    : Text(_string(action['target'])),
              ),
          ],
        ],
      );
    },
  );
}

class AccessibilityVoicePage extends StatefulWidget {
  const AccessibilityVoicePage({super.key});

  @override
  State<AccessibilityVoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<AccessibilityVoicePage> {
  final _endpoint = TextEditingController();
  final _model = TextEditingController();
  final _apiKey = TextEditingController();
  late final AppLifecycleListener _lifecycle;
  Map<String, Object?>? _saved;
  var _mode = 'legacy';
  var _recognizer = 'system';
  var _edge = false;
  var _voice = '';
  var _rate = '+0%';
  var _clearKey = false;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refreshCompanion);
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _endpoint.dispose();
    _model.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _apply(Map<String, Object?> data) {
    setState(() {
      _saved = data;
      _mode = data['mode'] == 'cloud' || data['mode'] == 'local'
          ? data['mode']! as String
          : 'legacy';
      _recognizer = data['preferredRecognizer'] == 'plugin'
          ? 'plugin'
          : 'system';
      _edge = data['ttsEnabled'] == true;
      _voice = _string(data['ttsVoice']);
      _rate = _rates.contains(data['ttsRate'])
          ? data['ttsRate']! as String
          : '+0%';
      _endpoint.text = _string(data['cloudEndpoint']);
      _model.text = _string(data['cloudModel']);
      _apiKey.clear();
      _clearKey = false;
    });
  }

  Future<void> _load() => _working(() async {
    final data = await _read('VoiceSnapshot');
    if (mounted) _apply(data);
  });

  Future<void> _refreshCompanion() async {
    if (_saved == null) return;
    try {
      final data = await _read('VoiceSnapshot');
      if (mounted && _saved != null) {
        setState(
          () => _saved = {
            ..._saved!,
            'pluginInstalled': data['pluginInstalled'],
            'pluginStatus': data['pluginStatus'],
          },
        );
      }
    } on Exception {
      // Keep the current draft and last observed package state.
    }
  }

  Future<void> _openCompanion(String action) => _working(() async {
    if (await _call<bool>('VoiceCompanion', {'action': action}) != true &&
        mounted) {
      _notice(
        context,
        _text(context, '无法打开离线识别操作。', 'Could not open offline recognition.'),
      );
    }
  });

  Future<void> _save() => _working(() async {
    final saved = _saved;
    if (saved == null) return;
    final changes = <String, Object>{
      if (_mode != 'legacy' && _mode != saved['mode']) 'mode': _mode,
      if (_recognizer != (saved['preferredRecognizer'] ?? 'system'))
        'preferredRecognizer': _recognizer,
      if (_mode == 'cloud' &&
          _endpoint.text.trim() != _string(saved['cloudEndpoint']))
        'cloudEndpoint': _endpoint.text.trim(),
      if (_mode == 'cloud' &&
          _model.text.trim() != _string(saved['cloudModel']))
        'cloudModel': _model.text.trim(),
      if (_mode == 'cloud' && (_clearKey || _apiKey.text.trim().isNotEmpty))
        'cloudApiKey': _clearKey ? '' : _apiKey.text.trim(),
      if (_edge != (saved['ttsEnabled'] == true)) 'ttsEnabled': _edge,
      if (_voice.isNotEmpty && _voice != saved['ttsVoice']) 'ttsVoice': _voice,
      if (_rate != saved['ttsRate']) 'ttsRate': _rate,
    };
    if (changes.isEmpty) return;
    final data = await _read('VoiceUpdate', changes);
    if (mounted) {
      _apply(data);
      _notice(context, _text(context, '语音设置已保存。', 'Voice settings saved.'));
    }
  });

  Future<void> _preview() => _working(() async {
    if (await _call<bool>('VoicePreview') != true && mounted) {
      _notice(context, _text(context, '无法播放试听。', 'Could not play the sample.'));
    }
  });

  Future<void> _working(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Exception {
      if (mounted) {
        _notice(
          context,
          _text(context, '语音服务操作失败。', 'The voice operation failed.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _saved;
    final voices = _rows(data?['voices']);
    final installed = data?['pluginInstalled'] == true;
    final companion = data?['pluginStatus'];
    final hasKey = data?['cloudKeyConfigured'] == true;
    return _TaskView(
      title: _text(context, '语音服务', 'Voice services'),
      actions: [
        if (data != null)
          IconButton(
            key: _key('voice-save'),
            tooltip: _text(context, '保存', 'Save'),
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save_outlined),
          ),
      ],
      rows: [
        if (_busy) const LinearProgressIndicator(),
        if (data == null && !_busy)
          ListTile(
            key: _key('refresh-voice'),
            leading: const Icon(Icons.refresh),
            title: Text(_text(context, '重新读取语音设置', 'Retry voice settings')),
            onTap: _load,
          ),
        if (data != null) ...[
          _SectionTitle(_text(context, '语音识别', 'Speech recognition')),
          if (_mode == 'legacy')
            ListTile(
              leading: const Icon(Icons.auto_mode),
              title: Text(_text(context, '当前：自动选择', 'Current: automatic')),
            ),
          _modeOption(
            'local',
            _text(context, '本地 / 系统', 'Local / system'),
            Icons.phone_android,
          ),
          _modeOption(
            'cloud',
            _text(context, '自用 API', 'Custom API'),
            Icons.cloud_outlined,
          ),
          if (_mode != 'cloud')
            _dropdown(
              label: _text(context, '识别引擎', 'Recognition engine'),
              value: installed && _recognizer == 'plugin' ? 'plugin' : 'system',
              options: {
                'system': _text(context, '系统默认', 'System default'),
                if (installed)
                  'plugin': _text(context, 'DSH 本地识别', 'DSH local recognition'),
              },
              onChanged: (value) => setState(() => _recognizer = value),
            ),
          if (_mode != 'cloud' && companion is String) ...[
            ListTile(
              key: _key('voice-companion'),
              leading: const Icon(Icons.record_voice_over_outlined),
              title: Text(
                _text(context, 'DSH 离线识别', 'DSH offline recognition'),
              ),
              subtitle: Text(switch (companion) {
                'ready' => _text(
                  context,
                  '配置识别模型',
                  'Configure recognition model',
                ),
                'outdated' => _text(context, '下载更新', 'Download update'),
                _ => _text(context, '下载安装包', 'Download installer'),
              }),
              trailing: const Icon(Icons.open_in_new),
              onTap: _busy
                  ? null
                  : () => _openCompanion(
                      companion == 'ready' ? 'configure' : 'release',
                    ),
            ),
            if (companion == 'ready')
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _busy ? null : () => _openCompanion('default'),
                      child: Text(
                        _text(context, '设为系统默认', 'Set as system default'),
                      ),
                    ),
                    TextButton(
                      key: _key('voice-companion-check'),
                      onPressed: _busy ? null : () => _openCompanion('check'),
                      child: Text(
                        _text(context, '识别自检', 'Run recognition check'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (_mode == 'cloud') ...[
            _field(
              'voice-endpoint',
              _endpoint,
              _text(context, 'API 地址', 'API endpoint'),
              keyboardType: TextInputType.url,
            ),
            _field('voice-model', _model, _text(context, '模型', 'Model')),
            _field(
              'voice-api-key',
              _apiKey,
              _text(context, 'API 密钥', 'API key'),
              hint: hasKey ? _text(context, '已配置', 'Configured') : null,
              secret: true,
              enabled: !_clearKey,
            ),
            if (hasKey)
              CheckboxListTile(
                key: _key('voice-clear-key'),
                title: Text(_text(context, '移除已保存密钥', 'Remove saved key')),
                value: _clearKey,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _clearKey = value == true),
              ),
          ],
          const Divider(),
          _SectionTitle(_text(context, '语音合成', 'Speech synthesis')),
          SwitchListTile(
            key: _key('voice-edge'),
            title: Text(_text(context, 'Edge 神经语音', 'Edge neural speech')),
            subtitle: Text(
              _text(context, '关闭时使用系统引擎', 'Uses the system engine when off'),
            ),
            value: _edge,
            onChanged: _busy ? null : (value) => setState(() => _edge = value),
          ),
          if (_edge) ...[
            _dropdown(
              label: _text(context, '音色', 'Voice'),
              value: _voice,
              options: {
                for (final item in voices)
                  if (item case {
                    'id': final String id,
                    'label': final String label,
                  })
                    id: label,
              },
              onChanged: (value) => setState(() => _voice = value),
            ),
            _dropdown(
              label: _text(context, '语速', 'Rate'),
              value: _rate,
              options: {for (final rate in _rates) rate: rate},
              onChanged: (value) => setState(() => _rate = value),
            ),
          ],
          ListTile(
            key: _key('voice-preview'),
            leading: const Icon(Icons.play_arrow),
            title: Text(_text(context, '试听已保存设置', 'Preview saved settings')),
            onTap: _busy ? null : _preview,
          ),
        ],
      ],
    );
  }

  Widget _modeOption(String mode, String label, IconData icon) => ListTile(
    key: _key('voice-$mode'),
    leading: Icon(icon),
    title: Text(label),
    selected: _mode == mode,
    trailing: Icon(
      _mode == mode ? Icons.radio_button_checked : Icons.radio_button_unchecked,
    ),
    onTap: _busy ? null : () => setState(() => _mode = mode),
  );

  Widget _field(
    String id,
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,
    bool enabled = true,
    TextInputType? keyboardType,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: TextField(
      key: _key(id),
      controller: controller,
      readOnly: _busy || !enabled,
      obscureText: secret,
      enableSuggestions: !secret,
      autocorrect: false,
      keyboardType: keyboardType,
      decoration: InputDecoration(labelText: label, hintText: hint),
    ),
  );

  Widget _dropdown({
    required String label,
    required String value,
    required Map<String, String> options,
    required ValueChanged<String> onChanged,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: DropdownButtonFormField<String>(
      key: ValueKey((label, value)),
      isExpanded: true,
      initialValue: options.containsKey(value) ? value : null,
      decoration: InputDecoration(labelText: label),
      borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
      dropdownColor: DshPalette.of(context).surface,
      items: [
        for (final entry in options.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      onChanged: _busy
          ? null
          : (value) {
              if (value != null) onChanged(value);
            },
    ),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );
}

class _TaskView extends StatelessWidget {
  const _TaskView({
    required this.title,
    required this.actions,
    required this.rows,
  });

  final String title;
  final List<Widget> actions;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: DshPalette.of(context).paper,
    appBar: AppBar(title: Text(title), actions: actions),
    body: SettingsBackdrop(
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: SettingsSpace.maxWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                SettingsSpace.page,
                SettingsSpace.s,
                SettingsSpace.page,
                SettingsSpace.xxl,
              ),
              children: groupSettingsRows(rows),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _refreshButton(BuildContext context, String id, VoidCallback? refresh) =>
    IconButton(
      key: _key('refresh-$id'),
      tooltip: _text(context, '刷新', 'Refresh'),
      onPressed: refresh,
      icon: const Icon(Icons.refresh),
    );

void _push(BuildContext context, Widget page) {
  Navigator.of(context).push(SettingsPageRoute<void>(builder: (_) => page));
}
