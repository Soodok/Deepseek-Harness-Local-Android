import 'package:flutter/foundation.dart';

import '../model/composer_model.dart';

/// Local drafts waiting for a manual send. One instance belongs to one session
/// in the current host. An outstanding receipt can outlive its chat screen.
class SessionPromptQueue extends ChangeNotifier {
  final _items = <PromptSubmission>[];
  PromptSubmission? _sending;
  String? _notice;

  List<PromptSubmission> get items => List.unmodifiable(_items);
  PromptSubmission? get first => _items.firstOrNull;
  bool get sending => _sending != null;
  String? get notice => _notice;
  bool canRemove(PromptSubmission item) => !identical(item, _sending);

  void add(PromptSubmission item) {
    _items.add(item);
    notifyListeners();
  }

  void remove(PromptSubmission item) {
    if (!canRemove(item)) return;
    if (identical(first, item)) _notice = null;
    if (_items.remove(item)) notifyListeners();
  }

  PromptSubmission? begin() {
    if (sending || _items.isEmpty) return null;
    _sending = _items.first;
    notifyListeners();
    return _sending;
  }

  void finish(PromptSubmission item, {String? error}) {
    if (!identical(item, _sending)) return;
    if (error == null) _items.remove(item);
    _sending = null;
    _notice = error;
    notifyListeners();
  }
}
