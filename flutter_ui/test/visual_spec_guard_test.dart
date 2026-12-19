// Guards the visual spec (VISUAL_SPEC.md at the repository root) on the
// settings code: tokens instead of literals, the shared dialog and page
// entry points, the 4/8 grid, three font weights and verb button labels.
//
// A failure here means a change added something the spec forbids. Use the
// token or component the message names; do not widen the rules or the
// baselines to make the test pass (VISUAL_SPEC.md §11–12).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source of every Dart file under [dir], line comments removed.
Map<String, String> _sources(String dir) {
  final out = <String, String>{};
  for (final entity in Directory(dir).listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final name = entity.path.replaceAll('\\', '/');
    out[name] = entity
        .readAsLinesSync()
        .map((line) => line.split('//').first)
        .join('\n');
  }
  return out;
}

/// "file:line  match" for every hit of [pattern] in [sources].
List<String> _hits(
  Map<String, String> sources,
  RegExp pattern, {
  bool Function(RegExpMatch match)? where,
}) {
  final out = <String>[];
  sources.forEach((file, text) {
    for (final m in pattern.allMatches(text)) {
      if (where != null && !where(m)) continue;
      final line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
      out.add('$file:$line  ${m.group(0)}');
    }
  });
  return out;
}

const _settingsDir = 'lib/src/ui/settings';

void main() {
  final settings = _sources(_settingsDir);
  final everything = _sources('lib');

  test('the settings sources are where the guard looks', () {
    expect(settings, isNotEmpty);
    expect(settings.keys.any((f) => f.endsWith('settings_ui.dart')), isTrue);
  });

  test('no literal font sizes: use SettingsType or the text theme', () {
    expect(_hits(settings, RegExp(r'fontSize:\s*\d')), isEmpty);
  });

  test('no literal corner radii: use SettingsRadius', () {
    expect(_hits(settings, RegExp(r'Radius\.circular\(\s*\d')), isEmpty);
  });

  test('no literal colours: use DshPalette roles', () {
    expect(
      _hits(settings, RegExp(r'\bColors\.(?!transparent\b|white\b|black\b)\w+')),
      isEmpty,
    );
    // Third-party brand marks keep their brand colour; nothing else may.
    const brand = {'maintenance_settings_pages.dart': 2};
    final colours = _hits(settings, RegExp(r'\bColor\(0x'));
    final perFile = <String, int>{};
    for (final hit in colours) {
      final file = hit.split(':').first.split('/').last;
      perFile[file] = (perFile[file] ?? 0) + 1;
    }
    perFile.forEach((file, count) {
      expect(
        count,
        lessThanOrEqualTo(brand[file] ?? 0),
        reason: 'Color(0x…) in $file: use a DshPalette role\n'
            '${colours.where((h) => h.contains(file)).join('\n')}',
      );
    });
  });

  test('spacing stays on the 4/8 grid', () {
    bool offGrid(String n) {
      final v = double.parse(n);
      return v % 4 != 0;
    }

    final insets = <String>[];
    for (final hit in _hits(settings, RegExp(r'EdgeInsets\.\w+\(([^)]*)\)'))) {
      final args = hit.substring(hit.indexOf('(') + 1);
      final numbers = RegExp(r'(?<![\w.])(\d+(?:\.\d+)?)')
          .allMatches(args)
          .map((m) => m.group(1)!);
      if (numbers.any(offGrid)) insets.add(hit);
    }
    expect(insets, isEmpty, reason: 'use SettingsSpace (4/8/12/16/24/32)');

    // Gaps (a SizedBox with only a width or only a height and no child): the
    // grid, plus a 1–2 hairline between a title and its subtitle.
    final gaps = _hits(
      settings,
      RegExp(r'SizedBox\(\s*(?:width|height):\s*(\d+(?:\.\d+)?)\s*,?\s*\)'),
      where: (m) {
        final v = double.parse(m.group(1)!);
        return v > 2 && v % 4 != 0;
      },
    );
    expect(gaps, isEmpty, reason: 'use SettingsSpace (4/8/12/16/24/32)');
  });

  test('font weights are 400, 500 or 600 only', () {
    expect(
      _hits(settings, RegExp(r'FontWeight\.(w700|w800|w900|bold)\b')),
      isEmpty,
    );
  });

  test('dialogs go through the shared entry points', () {
    // showSettingsDialog / showDshDialog animate blur and exit; a bare
    // showDialog brings back the one-frame blur and the shrinking exit.
    expect(
      _hits(everything, RegExp(r'\b(showDialog|showGeneralDialog)\s*[<(]')),
      isEmpty,
    );
  });

  test('settings pages open with SettingsPageRoute', () {
    expect(
      _hits(
        settings,
        RegExp(r'\bMaterialPageRoute\s*[<(]'),
      ).where((h) => !h.contains('settings_ui.dart')),
      isEmpty,
    );
  });

  test('haptics go through InteractionHaptics only', () {
    expect(
      _hits(everything, RegExp(r'\bHapticFeedback\.')).where(
        (h) => !h.contains('interaction_haptics.dart'),
      ),
      isEmpty,
      reason: 'add a moment to InteractionHaptics (VISUAL_SPEC.md §8)',
    );
  });

  test('buttons say what they do, never a bare OK', () {
    expect(
      _hits(settings, RegExp(r"""Text\(\s*['"](确定|好的|OK|Ok|是)['"]\s*\)""")),
      isEmpty,
    );
  });
}
