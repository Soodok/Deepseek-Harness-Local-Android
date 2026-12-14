import 'package:flutter/foundation.dart';

import '../model/composer_model.dart';

/// Local drafts waiting for a manual send. One instance belongs to one session
/// in the current host. An outstanding receipt can outlive its chat screen.
class SessionPromptQueue extends ChangeNotifier {
  final _items = <PromptSubmission>[];
  PromptSubmission? _sending;
  final _steerAttempts = <PromptSubmission, PromptSubmission>{};
  String? _notice;

  List<PromptSubmission> get items => List.unmodifiable(_items);
  PromptSubmission? get first => _items.firstOrNull;
  bool get sending => _sending != null;
  String? get notice => _notice;
  bool canRemove(PromptSubmission item) => !identical(item, _sending);

  PromptSubmission steerAttempt(PromptSubmission item) =>
      _steerAttempts.putIfAbsent(item, item.asSteer);

  PromptSubmission dispatchAttempt(PromptSubmission item) =>
      _steerAttempts[item] ?? item;

  void add(PromptSubmission item) {
    _items.add(item);
    notifyListeners();
  }

  void remove(PromptSubmission item) {
    if (!canRemove(item)) return;
    if (identical(first, item)) _notice = null;
    _steerAttempts.remove(item);
    if (_items.remove(item)) notifyListeners();
  }

  PromptSubmission? begin() {
    if (sending || _items.isEmpty) return null;
    _sending = _items.first;
    notifyListeners();
    return _sending;
  }

  void finish(
    PromptSubmission item, {
    String? error,
    bool retainSteerAttempt = false,
  }) {
    if (!identical(item, _sending)) return;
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
