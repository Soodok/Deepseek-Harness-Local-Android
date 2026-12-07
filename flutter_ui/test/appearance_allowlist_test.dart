import 'dart:io';

import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:flutter_test/flutter_test.dart';

/// The quoted names inside the first `opener ... )` that follows [anchor].
Set<String> _allowed(String path, String anchor, String opener) {
  final source = File(path).readAsStringSync();
  final at = source.indexOf(anchor);
  expect(at, greaterThanOrEqualTo(0), reason: '$anchor not found in $path');
  final start = source.indexOf(opener, at);
  expect(start, greaterThan(at), reason: '$opener not found after $anchor');
  final end = source.indexOf(')', start);
  return RegExp(
    r'"([^"]+)"',
  ).allMatches(source.substring(start, end)).map((m) => m.group(1)!).toSet();
}

// Source contract only: the Android host stores the palette picked here and
// restores it from backups, so every palette the chat offers has to pass both
// of its allowlists. Real SharedPreferences execution needs Android validation.
void main() {
  final palettes = {for (final mood in DshMood.values) mood.name};

  test('the host saves every palette the chat offers', () {
    final allowed = _allowed(
      '../app/src/main/java/app/dsh/mobile/NativeChatActivity.kt',
      '"writeAppearance" ->',
      'mood !in setOf(',
    );
    expect(palettes.difference(allowed), isEmpty);
  });

  test('a backup restores every palette the chat offers', () {
    final allowed = _allowed(
      '../app/src/main/java/app/dsh/mobile/engine/BackupPreferences.kt',
      '"native_chat_ui" to mapOf(',
      '"mood" to oneOf(',
    );
    expect(palettes.difference(allowed), isEmpty);
  });
}
