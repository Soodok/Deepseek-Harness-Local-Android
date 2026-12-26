import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/shared_draft_inbox.dart';
import '../bridge/host_bridge.dart';
import '../state/chat_controller.dart';

class ComposerShareInbox extends StatefulWidget {
  const ComposerShareInbox({
    super.key, required this.sessionId, required this.controller, required this.editing,
    required this.child,
  });
  final String sessionId;
  final ChatController controller;
  final bool editing;
  final Widget child;

  @override
  State<ComposerShareInbox> createState() => _ComposerShareInboxState();
}

class _ComposerShareInboxState extends State<ComposerShareInbox> {
  static _ComposerShareInboxState? _active;
  Set<String> _attached = {};
  // Removals can outlive their composer during an immediate drawer switch.
  static final Map<String, Set<String>> _removing = {};
  bool _running = false, _again = false;
  bool _deferred = false;
  bool _waitingForQueue = false;
  int _revision = 0;
  bool get _current => mounted && identical(_active, this);

  @override
  void initState() {
    super.initState();
    _active = this;
    _attached = _sharedIds();
    widget.controller.addListener(_observe);
    HostBridge.sharedFilesFor.addListener(_hostReported);
    sharedDraftChannel.setMethodCallHandler((call) async {
      if (!_current) return;
      if (call.method == 'reveal') {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      if (call.method == 'changed' || call.method == 'reveal') await _refresh();
    });
    _hostReported();
    final pending = _removing[widget.sessionId];
    if (pending != null) unawaited(_release(widget.sessionId, Set.of(pending)));
  }

  void _hostReported() {
    if (HostBridge.sharedFilesFor.value == widget.sessionId) unawaited(_refresh());
  }

  Set<String> _sharedIds() => {
    for (final file in [
      ...widget.controller.attachments,
      for (final item in widget.controller.queuedSubmissions) ...item.attachments,
    ])
      if (file.id.startsWith('shared:')) file.id.substring(7),
  };

  void _observe() {
    if (_waitingForQueue && !widget.controller.queueRestoreFailed) {
      _waitingForQueue = false;
      unawaited(_refresh());
    }
    final next = _sharedIds();
    final removed = _attached.difference(next);
    _attached = next;
    if (removed.isEmpty) return;
    _revision++;
    (_removing[widget.sessionId] ??= {}).addAll(removed);
    // Sending or explicitly removing a chip releases its durable copy. Widget
    // disposal/session switching does not change the controller's attachments.
    unawaited(_release(widget.sessionId, removed));
  }

  Future<void> _release(String session, Set<String> ids) async {
    try {
      for (final id in ids) {
        await sharedDraftChannel.invokeMethod<bool>('remove', {'sessionId': session, 'id': id});
        _removing[session]?.remove(id);
      }
      if (_removing[session]?.isEmpty == true) _removing.remove(session);
      if (_current) await _refresh();
    } on MissingPluginException {
      // Retry from the next mounted Android composer.
    } on PlatformException {
      if (_current) _notice('分享附件的移除状态尚未保存。', () => _release(session, ids));
    }
  }

  @override
  void didUpdateWidget(covariant ComposerShareInbox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_deferred && oldWidget.editing && !widget.editing) {
      _deferred = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    }
  }

  void _notice(String text, Future<void> Function() retry) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(
      content: Text(text), action: SnackBarAction(label: '重试', onPressed: () => unawaited(retry())),
    ));
  }

  Future<void> _refresh() async {
    if (!_current || !widget.controller.supportsAttachments) return;
    if (widget.editing) { _deferred = true; return; }
    if (_running) { _again = true; return; }
    _running = true;
    final session = widget.sessionId;
    final controller = widget.controller;
    final revision = _revision;
    bool current() => _current && !widget.editing && widget.sessionId == session &&
        _revision == revision && identical(widget.controller, controller);
    try {
      await controller.queueReady;
      if (!current()) return;
      if (controller.queueRestoreFailed) {
        _waitingForQueue = true;
        return;
      }
      final raw = await sharedDraftChannel.invokeListMethod<Object?>('list', {'sessionId': session});
      if (!current() || raw == null) return;
      final rows = raw.map(SharedDraftFile.fromWire);
      await importSharedDraft(
        controller: controller, current: current, rows: rows.toList(), read: readSharedDraftFile,
        removed: (id) => _removing[session]?.contains(id) == true,
        confirm: (id) async {
          final ok = await sharedDraftChannel.invokeMethod<bool>('confirm', {'sessionId': session, 'id': id});
          if (ok != true && _attached.contains(id)) throw StateError('分享文件尚未确认');
        },
      );
    } on MissingPluginException {
      // Widget previews do not have the Android inbox.
    } on PlatformException catch (error) {
      if (current() && error.code != 'share/session-changed') _notice('分享文件读取失败。', _refresh);
    } on Object catch (error) {
      if (current()) _notice('分享文件仍保存在草稿收件箱。$error', _refresh);
    } finally {
      _running = false;
      if (_again && _current) { _again = false; unawaited(_refresh()); }
    }
  }

  @override
  void dispose() {
    if (identical(_active, this)) {
      _active = null;
      sharedDraftChannel.setMethodCallHandler(null);
    }
    HostBridge.sharedFilesFor.removeListener(_hostReported);
    widget.controller.removeListener(_observe);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
