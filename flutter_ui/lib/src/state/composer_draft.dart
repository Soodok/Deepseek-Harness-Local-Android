import 'package:flutter/foundation.dart';

/// The composer text as owned by the conversation shell, not the text field.
///
/// The field is a view: an action that fills it (retracting a message, editing
/// one, restoring a draft) bumps [revision], and the field adopts the new text
/// once. Typing writes back without bumping the revision, so a late write from
/// an earlier action cannot overwrite what a person just typed.
class ComposerDraft extends ChangeNotifier {
  ComposerDraft({String initialText = '', this.onTextChanged})
    : _text = initialText;

  final ValueChanged<String>? onTextChanged;
  String _text;
  int _revision = 0;
  int _edit = 0;
  bool _disposed = false;

  // This acknowledgement belongs to the draft, even when its original
  // composer has already gone away. Never clear a newer edit with equal text.
  VoidCallback clearOnAcceptance(String sent) {
    final edit = _edit;
    return () {
      if (!_disposed && _edit == edit && _text == sent) clear();
    };
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  String get text => _text;
  int get revision => _revision;

  bool get isBlank => _text.trim().isEmpty;

  /// Seeds an untouched draft from storage without treating it as a new edit.
  void hydrate(String text) {
    if (_text == text) return;
    _text = text;
    _edit++;
    notifyListeners();
  }

  /// Adopt text typed by the person. No revision change: this is the source.
  void record(String text) {
    if (_text == text) return;
    _text = text;
    _edit++;
    onTextChanged?.call(text);
    notifyListeners();
  }

  /// Replace the draft and tell the field to adopt it.
  void replace(String text, {bool persist = true}) {
    final changed = _text != text;
    _text = text;
    _edit++;
    if (changed && persist) onTextChanged?.call(text);
    _revision++;
    notifyListeners();
  }

  /// [existing] with [text] added as its own paragraph.
  static String joined(String existing, String text) {
    final body = text.trim();
    if (body.isEmpty) return existing;
    return existing.trim().isEmpty
        ? body
        : existing.trimRight() + '\n\n' + body;
  }

  /// Append text as its own paragraph.
  void append(String text) {
    if (text.trim().isEmpty) return;
    replace(joined(_text, text));
  }

  void clear() => replace('');
}
