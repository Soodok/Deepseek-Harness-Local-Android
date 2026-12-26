import 'dart:async';

import 'package:flutter/foundation.dart';

import '../model/composer_model.dart';

/// Record only explicitly queued messages in this device and Session.
abstract interface class PromptJournal {
  bool get available;
  Future<List<PromptSubmission>> restore();
  Future<void> save(PromptSubmission item);
  Future<void> remove(PromptSubmission item);
}

/// Available on local hosts with durable receipts. Remote queues remain scoped
/// to one login and never send files or drafts through the local channel.
abstract interface class PromptDeliveryJournal {
  bool get tracksDelivery;
  String? get receipt;
  int get unreadable;
  Future<String> prepare(PromptSubmission item, {
    required bool retry,
    required bool queueOnly,
  });
  Future<void> complete(String id);
}

/// Local drafts waiting for a manual send. One instance belongs to one session
/// in the current host. An outstanding receipt can outlive its chat screen.
class SessionPromptQueue extends ChangeNotifier {
  SessionPromptQueue({
    PromptJournal? journal,
    this.memoryOnlyNotice,
    Future<bool> Function()? readMarker,
    Future<bool> Function(bool pending)? writeMarker,
  }) : _journal = journal, _writeMarker = writeMarker {
    ready = journal == null ? Future<void>.value() : _restore(journal);
    if (readMarker != null) {
      _loadingMarker = true;
      unawaited(_loadMarker(readMarker));
    }
  }

  final PromptJournal? _journal;
  final String? memoryOnlyNotice;
  late Future<void> ready;
  bool _loadingJournal = false;
  bool _restorationFailed = false;
  bool get restorationFailed => _restorationFailed;
  final _removing = <PromptSubmission>{};

  PromptDeliveryJournal? get _delivery {
    final journal = _journal;
    return journal is PromptDeliveryJournal ? journal as PromptDeliveryJournal : null;
  }

  int get unreadable => _delivery?.unreadable ?? 0;
  bool _submitting = false;
  bool get submitting => _submitting;
  bool get tracksDelivery => _delivery?.tracksDelivery == true;
  bool get hasReceipt => !_submitting && _delivery?.receipt != null;
  bool get invalidReceipt => _delivery?.receipt == 'invalid';

  // Shared by controllers which hand this Session over to one another.
  void setSubmitting(bool value) {
    _submitting = value;
    notifyListeners();
  }

  Future<String> prepare(PromptSubmission item, {
    required bool retry,
    required bool queueOnly,
  }) async {
    // A failed directory read is not a legacy host without receipts.
    if (_loadingJournal || _restorationFailed) {
      throw StateError('待发队列和发送记录尚未读取完成。');
    }
    final delivery = _delivery;
    if (delivery == null || !delivery.tracksDelivery ||
        (queueOnly && (delivery.receipt == null || invalidReceipt))) {
      return item.requestId!;
    }
    return delivery.prepare(item, retry: retry, queueOnly: queueOnly);
  }

  Future<void> complete(String? id) async {
    final delivery = _delivery;
    if (id == null || delivery == null || delivery.receipt != id) return;
    try {
      await delivery.complete(id);
    } on Object {
      // The retained ticket is still shown; a retry can safely use it.
    }
  }

  Future<void> forgetReceipt() async {
    if (!hasReceipt || _loadingJournal || _restorationFailed) return;
    setSubmitting(true);
    try {
      await complete(_delivery?.receipt);
      if (_delivery?.receipt == null) startAttempt();
    } finally {
      setSubmitting(false);
    }
  }

  Future<void> retryRestore() async {
    final journal = _journal;
    if (journal == null || _loadingJournal || _submitting || sending ||
        _removing.isNotEmpty || !journal.available) return;
    ready = _restore(journal);
    notifyListeners();
    await ready;
  }

  Future<void> _restore(PromptJournal journal) async {
    _loadingJournal = true;
    try {
      final recovered = await journal.restore();
      _restorationFailed = false;
      final known = _items.map((e) => e.requestId).toSet();
      _items.addAll(recovered.where((e) => known.add(e.requestId)));
      if (_items.length > 1 && _items.every((e) => e.requestId != null)) {
        _items.sort((a, b) => a.requestId!.compareTo(b.requestId!));
      }
      if (_items.isNotEmpty) _notice = '已找回待发消息，请核对聊天记录后再发送。';
    } on Object {
      // Do not replace an unreadable queue with an empty one.
      _restorationFailed = true;
    }
    _loadingJournal = false;
    notifyListeners();
  }

  // Ordinary file selections remain transient. Their marker is separate from
  // explicit queue records and never contains attachment data.
  final Future<bool> Function(bool pending)? _writeMarker;
  final _files = <PromptAttachment>[];
  bool _loadingMarker = false;
  bool _needsReselection = false;
  bool _saveFailed = false;
  int _markerRevision = 0;
  bool get loadingMarker => _loadingMarker || _loadingJournal;
  bool get needsReselection => _needsReselection;
  bool get markerSaveFailed => _saveFailed;
  List<PromptAttachment> get files => List.unmodifiable(_files);
  int _attempt = 0;
  PromptSubmission? _unconfirmedDraft;
  PromptSubmission? get unconfirmedDraft => _unconfirmedDraft;

  // A late receipt from a replaced screen cannot revive an older retry.
  int startAttempt({bool retry = false}) {
    if (!retry) _unconfirmedDraft = null;
    return ++_attempt;
  }

  void recordAttempt(int attempt, {PromptSubmission? unconfirmed}) {
    if (attempt == _attempt) _unconfirmedDraft = unconfirmed;
  }

  Future<void> _loadMarker(Future<bool> Function() read) async {
    try {
      _needsReselection = await read();
    } on Object {
      // Don't assume that an unreadable marker meant "no files".
      _needsReselection = true;
    }
    _loadingMarker = false;
    notifyListeners();
  }

  Future<void> _persistMarker() async {
    final write = _writeMarker;
    if (write == null) return;
    final revision = ++_markerRevision;
    var saved = false;
    try {
      saved = await write(_files.isNotEmpty || _needsReselection);
    } on Object {
      // Let the user know the selection cannot be recovered on restart.
    }
    if (revision != _markerRevision) return;
    _saveFailed = !saved;
    notifyListeners();
  }

  void replaceFiles(Iterable<PromptAttachment> files) {
    final next = files.toList();
    _files..clear()..addAll(next);
    unawaited(_persistMarker());
    notifyListeners();
  }

  void acknowledgeReselection() {
    if (_loadingMarker || !_needsReselection) return;
    _needsReselection = false;
    unawaited(_persistMarker());
    notifyListeners();
  }

  final _items = <PromptSubmission>[];
  PromptSubmission? _sending;
  final _steerAttempts = <PromptSubmission, PromptSubmission>{};
  String? _notice;

  List<PromptSubmission> get items => List.unmodifiable(_items);
  PromptSubmission? get first => _items.firstOrNull;
  bool get sending => _sending != null;
  String? get notice => _notice ?? memoryOnlyNotice ??
      (_journal?.available == false ? '当前版本无法保存队列，退出前请先发送。' : null);
  bool canRemove(PromptSubmission item) =>
      !_loadingJournal && !identical(item, _sending) && !_removing.contains(item);

  PromptSubmission steerAttempt(PromptSubmission item) =>
      _steerAttempts.putIfAbsent(item, item.asSteer);

  PromptSubmission dispatchAttempt(PromptSubmission item) =>
      _steerAttempts[item] ?? item;

  /// A failed save leaves the composer and its original attachments intact.
  Future<bool> enqueue(PromptSubmission item) async {
    final journal = _journal;
    if (journal != null) {
      await ready;
      if (_restorationFailed) return false;
      if (journal.available) {
        try {
          await journal.save(item);
        } on Object {
          return false;
        }
      }
    }
    add(item);
    return true;
  }

  void add(PromptSubmission item) {
    _items.add(item);
    notifyListeners();
  }

  void remove(PromptSubmission item) {
    if (!_items.contains(item) || !canRemove(item)) return;
    final journal = _journal;
    if (journal != null && journal.available) {
      _removing.add(item);
      notifyListeners();
      unawaited(_removeSaved(journal, item));
      return;
    }
    _removeLocal(item);
  }

  Future<void> _removeSaved(PromptJournal journal, PromptSubmission item) async {
    try {
      await journal.remove(item);
      _removeLocal(item);
    } on Object {
      _notice = '未能移除待发消息，请重试。';
    } finally {
      _removing.remove(item);
      notifyListeners();
    }
  }

  void _removeLocal(PromptSubmission item) {
    if (identical(first, item)) _notice = null;
    _steerAttempts.remove(item);
    if (_items.remove(item)) notifyListeners();
  }

  PromptSubmission? begin() {
    if (_loadingJournal || _restorationFailed || submitting || sending ||
        _items.isEmpty || _removing.contains(first)) return null;
    _sending = _items.first;
    notifyListeners();
    return _sending;
  }

  Future<void> finish(
    PromptSubmission item, {
    String? error,
    bool retainSteerAttempt = false,
  }) async {
    if (!identical(item, _sending)) return;
    final journal = _journal;
    if (error == null && journal != null && journal.available) {
      try {
        await journal.remove(item);
      } on Object {
        error = '消息已送达，但未能清理本地副本，请点移除。';
      }
    }
    if (error == null) {
      _items.remove(item);
      _steerAttempts.remove(item);
    } else if (!retainSteerAttempt) {
      _steerAttempts.remove(item);
    }
    _sending = null;
    _notice = error;
    notifyListeners();
  }
}
