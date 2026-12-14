import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_detail_pages.dart' show SettingsDetailPage, SettingsGroup;

const _channel = MethodChannel('app.dsh.mobile/native_chat');

class UserInstructionsPage extends StatefulWidget {
  const UserInstructionsPage({super.key});

  @override
  State<UserInstructionsPage> createState() => _UserInstructionsPageState();
}

class _UserInstructionsPageState extends State<UserInstructionsPage> {
  final _editor = TextEditingController();
  String? _saved;
  String? _notice;
  bool _busy = false;
  bool _confirming = false;

  bool get _dirty => _saved != null && _editor.text != _saved;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<bool> _confirmDiscard() async {
    if (_confirming) return false;
    _confirming = true;
    try {
      return await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('舍弃未保存的修改？'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(false),
                  child: const Text('继续编辑'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(true),
                  child: const Text('舍弃'),
                ),
              ],
            ),
          ) ??
          false;
    } finally {
      _confirming = false;
    }
  }

  Future<void> _load() async {
    if (_busy || (_dirty && !await _confirmDiscard()) || !mounted) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final text = await _channel.invokeMethod<String>(
        'personalSettingsReadInstructions',
      );
      if (text == null) throw StateError('Instructions unavailable');
      if (!mounted) return;
      _editor.text = text;
      setState(() => _saved = text);
    } catch (_) {
      if (mounted) setState(() => _notice = '无法读取自定义指令');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final original = _saved;
    if (_busy || !_dirty || original == null) return;
    final text = _editor.text;
    setState(() => _busy = true);
    try {
      final saved = await _channel.invokeMethod<String>(
        'personalSettingsSaveInstructions',
        {'original': original, 'text': text},
      );
      if (saved == null) throw StateError('Instructions not saved');
      if (!mounted) return;
      if (_editor.text != saved) _editor.text = saved;
      setState(() {
        _saved = saved;
        _notice = '已保存，新会话生效';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        final code = error is PlatformException ? error.code : null;
        _notice = switch (code) {
          'instructions_conflict' => '指令已在别处更新，修改尚未保存',
          'instructions_invalid' => '指令中含有保留的分隔标记，修改尚未保存',
          _ => '保存失败，修改尚未保存',
        };
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_dirty,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || _busy || !_dirty) return;
      if (await _confirmDiscard() && context.mounted) {
        Navigator.of(context).pop();
      }
    },
    child: SettingsDetailPage(
      title: '自定义指令',
      actions: [
        IconButton(
          tooltip: '重新读取指令',
          onPressed: _busy ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_saved != null) ...[
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text('保存在本机 AGENTS.md 的用户段，对新会话生效。'),
          ),
          TextField(
            controller: _editor,
            readOnly: _busy,
            minLines: 8,
            maxLines: 16,
            textAlignVertical: TextAlignVertical.top,
            onChanged: (_) => setState(() => _notice = null),
            decoration: const InputDecoration(
              labelText: '指令内容',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              onPressed: _dirty && !_busy ? _save : null,
              icon: const Icon(Icons.save_outlined),
              label: const Text('保存'),
            ),
          ),
        ],
        if (_notice case final notice?)
          Semantics(liveRegion: true, child: Text(notice)),
      ],
    ),
  );
}

class FeedbackSettingsPage extends StatefulWidget {
  const FeedbackSettingsPage({super.key});

  @override
  State<FeedbackSettingsPage> createState() => _FeedbackSettingsPageState();
}

class _FeedbackSettingsPageState extends State<FeedbackSettingsPage> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _contact = TextEditingController();
  bool _attachLogs = false;
  bool _attachDevice = false;
  bool _busy = false;
  String? _error;

  bool get _hasContent =>
      _title.text.trim().isNotEmpty || _body.text.trim().isNotEmpty;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _contact.dispose();
    super.dispose();
  }

  Future<void> _preview() async {
    if (_busy || !_hasContent) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    String? id;
    try {
      final snapshot = await _channel.invokeMapMethod<String, String>(
        'personalSettingsPreviewFeedback',
        {
          'title': _title.text,
          'body': _body.text,
          'contact': _contact.text,
          'attachLogs': _attachLogs,
          'attachDevice': _attachDevice,
        },
      );
      id = snapshot?['id'];
      final text = snapshot?['text'];
      final installId = snapshot?['installId'];
      if (id == null ||
          id.isEmpty ||
          text == null ||
          text.isEmpty ||
          installId == null ||
          installId.isEmpty) {
        throw StateError('Feedback preview unavailable');
      }
      if (!mounted) return;
      final preview = _FeedbackPreviewPage(
        id: id,
        text: text,
        installId: installId,
      );
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => preview));
    } catch (_) {
      if (mounted) setState(() => _error = '无法生成反馈预览，请重试');
    } finally {
      if (id != null) {
        try {
          await _channel.invokeMethod<void>('personalSettingsDiscardFeedback', {
            'id': id,
          });
        } catch (_) {
          // A new preview or closing the host also drops this snapshot.
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsDetailPage(
    title: '反馈问题',
    children: [
      if (_busy) const LinearProgressIndicator(),
      TextField(
        controller: _title,
        readOnly: _busy,
        textInputAction: TextInputAction.next,
        onChanged: (_) => setState(() => _error = null),
        decoration: const InputDecoration(labelText: '一句话概括'),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _body,
        readOnly: _busy,
        minLines: 4,
        maxLines: 10,
        onChanged: (_) => setState(() => _error = null),
        decoration: const InputDecoration(
          labelText: '问题描述',
          alignLabelWithHint: true,
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _contact,
        readOnly: _busy,
        decoration: const InputDecoration(labelText: '联系方式（可选）'),
      ),
      const SizedBox(height: 16),
      SettingsGroup(
        children: [
          SwitchListTile(
            title: const Text('附带最近日志'),
            value: _attachLogs,
            onChanged: _busy
                ? null
                : (value) => setState(() => _attachLogs = value),
          ),
          SwitchListTile(
            title: const Text('包含设备型号'),
            value: _attachDevice,
            onChanged: _busy
                ? null
                : (value) => setState(() => _attachDevice = value),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (_error case final error?)
        Semantics(liveRegion: true, child: Text(error)),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FilledButton.icon(
          onPressed: _hasContent && !_busy ? _preview : null,
          icon: const Icon(Icons.preview_outlined),
          label: const Text('预览'),
        ),
      ),
    ],
  );
}

class _FeedbackPreviewPage extends StatefulWidget {
  const _FeedbackPreviewPage({
    required this.id,
    required this.text,
    required this.installId,
  });

  final String id;
  final String text;
  final String installId;

  @override
  State<_FeedbackPreviewPage> createState() => _FeedbackPreviewPageState();
}

class _FeedbackPreviewPageState extends State<_FeedbackPreviewPage> {
  bool _sending = false;
  bool _expired = false;
  String? _receipt;
  String? _error;

  Future<void> _copy() async {
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      message = '已复制到剪贴板';
    } catch (_) {
      message = '无法复制报告';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _send() async {
    if (_sending || _expired || _receipt != null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final receipt = await _channel.invokeMethod<String>(
        'personalSettingsSendFeedback',
        {'id': widget.id},
      );
      if (receipt == null) throw StateError('Feedback not sent');
      if (mounted) setState(() => _receipt = receipt);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _expired =
            error is PlatformException &&
            error.code == 'report_preview_expired';
        _error = _expired ? '预览已失效，请返回后重新预览' : '发送失败，可重试或复制报告';
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_sending,
    child: SettingsDetailPage(
      title: '反馈预览',
      children: [
        const Text('收件方：soodok.online'),
        Text('安装 ID：${widget.installId}'),
        const SizedBox(height: 10),
        if (_sending) const LinearProgressIndicator(),
        if (_receipt case final receipt?)
          Semantics(
            liveRegion: true,
            child: Text(receipt.isEmpty ? '报告已收到' : '报告已收到，编号 $receipt'),
          ),
        if (_error case final error?)
          Semantics(liveRegion: true, child: Text(error)),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy_outlined),
              label: const Text('复制报告'),
            ),
            if (_receipt == null)
              FilledButton.icon(
                onPressed: _sending || _expired ? null : _send,
                icon: const Icon(Icons.send_outlined),
                label: Text(_sending ? '发送中' : '确认发送'),
              ),
          ],
        ),
        const Divider(),
        SelectableText(widget.text),
      ],
    ),
  );
}

class DeveloperSettingsPage extends StatefulWidget {
  const DeveloperSettingsPage({super.key});

  @override
  State<DeveloperSettingsPage> createState() => _DeveloperSettingsPageState();
}

class _DeveloperSettingsPageState extends State<DeveloperSettingsPage> {
  bool? _enabled;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() => _update(disable: false);

  Future<void> _update({required bool disable}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final enabled = await _channel.invokeMethod<bool>(
        disable
            ? 'personalSettingsDisableDeveloper'
            : 'personalSettingsDeveloperEnabled',
      );
      if (enabled == null || (disable && enabled)) {
        throw StateError('Developer preference unavailable');
      }
      if (!mounted) return;
      setState(() => _enabled = enabled);
      if (disable) await Navigator.of(context).maybePop();
    } catch (_) {
      if (mounted) {
        setState(() => _error = disable ? '无法关闭开发者模式，请重试' : '无法读取开发者模式');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsDetailPage(
    title: '开发者选项',
    children: [
      if (_busy) const LinearProgressIndicator(),
      if (_enabled case final enabled?)
        SettingsGroup(
          children: [
            SwitchListTile(
              title: const Text('开发者模式'),
              value: enabled,
              onChanged: enabled && !_busy
                  ? (_) => _update(disable: true)
                  : null,
            ),
          ],
        ),
      if (_error case final error?) ...[
        Semantics(liveRegion: true, child: Text(error)),
        if (_enabled == null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(onPressed: _read, child: const Text('重试')),
          ),
      ],
    ],
  );
}
