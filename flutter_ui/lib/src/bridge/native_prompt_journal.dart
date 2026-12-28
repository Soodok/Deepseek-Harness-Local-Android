import 'package:flutter/services.dart';

import '../model/composer_model.dart';
import '../state/session_prompt_queue.dart';

/// Only explicitly queued local messages persist content. Ordinary sends retain
/// a device-local ticket and digest until the delivery outcome is known.
class NativePromptJournal implements PromptJournal, PromptDeliveryJournal {
  NativePromptJournal(this.domain, this.sessionId);

  final String domain;
  final String sessionId;
  static const _channel = MethodChannel('app.dsh.mobile/native_chat');
  static const _codec = StandardMessageCodec();
  bool _available = true;
  bool _receipts = false;
  bool _indexFailed = false;
  String? _receipt;
  int _unreadable = 0;

  @override
  bool get tracksDelivery => _receipts && _available;
  @override
  String? get receipt => _receipt;
  @override
  int get unreadable => _unreadable;

  @override
  Future<String> prepare(PromptSubmission item, {
    required bool retry,
    required bool queueOnly,
  }) async {
    // Exclude transient file handles, request id, permission and steering mode.
    // Re-selecting identical files after restart must still match the same send.
    final payload = _codec.encodeMessage([
      item.text,
      for (final file in item.attachments) [file.name, file.bytes],
    ])!;
    final chosen = await _invoke('prepare', {
      'id': item.requestId,
      'body': Uint8List.sublistView(payload),
      'previous': _receipt,
      'retry': retry,
      'queueOnly': queueOnly,
    });
    if (chosen is! String || (chosen != item.requestId && chosen != _receipt)) {
      throw StateError('Invalid delivery ticket');
    }
    if (!queueOnly) _receipt = chosen;
    return chosen;
  }

  @override
  Future<void> complete(String id) async {
    if (_receipt != id) return;
    if (await _invoke('complete', {'id': id}) != true) {
      throw StateError('Could not clear delivery ticket');
    }
    if (_receipt == id) _receipt = null;
  }

  @override
  bool get available => _available;

  Future<Object?> _invoke(String action, [Map<String, Object?> args = const {}]) =>
      _channel.invokeMethod<Object?>('queuedPrompt', {
        'action': action,
        'domain': domain,
        'sessionId': sessionId,
        ...args,
      });

  @override
  Future<List<PromptSubmission>> restore() async {
    Object? ids;
    // Only an initial, absent bridge means a legacy host. During recovery, a
    // missing reply cannot establish that there is no outstanding receipt.
    final requireIndex = _receipts || _indexFailed;
    _indexFailed = true;
    try {
      ids = await _invoke('list', {'includeReceipt': true});
    } on MissingPluginException {
      if (requireIndex) rethrow;
      ids = null;
    }
    if (ids == null && !requireIndex) {
      _available = false;
      _indexFailed = false;
      return const [];
    }
    if (ids is Map) {
      if (!ids.containsKey('receipt') || ids['ids'] is! List) {
        throw const FormatException('Incomplete outbox index');
      }
      _receipt = ids['receipt'] as String?;
      _receipts = true;
      ids = ids['ids'];
    } else if (_receipts) {
      throw const FormatException('Missing delivery information');
    }
    if (ids is! List) throw const FormatException('Invalid outbox index');
    _indexFailed = false;
    final items = <PromptSubmission>[];
    _unreadable = 0;
    for (final id in ids) {
      try {
        items.add(await _read(id as String));
      } on Object {
        // Leave the unreadable record in place; other drafts remain usable.
        _unreadable++;
      }
    }
    return items;
  }

  Future<PromptSubmission> _read(String id) async {
    final bytes = await _invoke('read', {'id': id}) as Uint8List;
    final value = _codec.decodeMessage(ByteData.sublistView(bytes));
    if (value is! Map || value['version'] != 1 || value['id'] != id) {
      throw const FormatException('Invalid queued message');
    }
    final files = (value['files'] as List).cast<Map>();
    return PromptSubmission(
      requestId: id,
      text: value['text'] as String,
      permission: ComposerPermission.values.byName(value['permission'] as String),
      modelId: value['modelId'] as String?,
      reasoningEffort: value['effort'] as String?,
      applyPermission: value['applyPermission'] as bool,
      applyModel: value['applyModel'] as bool,
      attachments: [
        for (final file in files)
          PromptAttachment(
            id: file['id'] as String,
            name: file['name'] as String,
            bytes: file['bytes'] as Uint8List,
          ),
      ],
    );
  }

  @override
  Future<void> save(PromptSubmission item) async {
    final payload = _codec.encodeMessage({
      'version': 1,
      'id': item.requestId,
      'text': item.text,
      'permission': item.permission.name,
      'modelId': item.modelId,
      'effort': item.reasoningEffort,
      'applyPermission': item.applyPermission,
      'applyModel': item.applyModel,
      'files': [
        for (final file in item.attachments)
          {'id': file.id, 'name': file.name, 'bytes': file.bytes},
      ],
    })!;
    if (await _invoke('save', {
      'id': item.requestId,
      'payload': Uint8List.sublistView(payload),
    }) != true) {
      throw StateError('Outbox not saved');
    }
  }

  @override
  Future<void> remove(PromptSubmission item) async {
    if (await _invoke('remove', {
      'id': item.requestId,
      'shared': [
        for (final file in item.attachments)
          if (file.id.startsWith('shared:')) file.id.substring(7),
      ],
    }) != true) {
      throw StateError('Outbox not cleared');
    }
  }
}
