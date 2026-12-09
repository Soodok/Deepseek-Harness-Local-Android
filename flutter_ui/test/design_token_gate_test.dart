import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Hard-coded values the design tokens replace: radii, font sizes,
/// millisecond durations and named curves.
final _literal = RegExp(
  r'(?:BorderRadius|Radius)\.circular\(\s*[0-9.]+\s*\)'
  r'|fontSize:\s*[0-9.]+'
  r'|Duration\(\s*milliseconds:\s*[0-9]+\s*\)'
  r'|\bCurves\.\w+',
);

int countLiterals(String source) => _literal.allMatches(source).length;

const _root = 'lib/src/ui/';

/// Literal counts per file under lib/src/ui, settings pages excluded (they
/// are outside the design-system round). Files with none are left out.
Map<String, int> scanLiterals() {
  final counts = <String, int>{};
  for (final entity in Directory(_root).listSync(recursive: true)) {
    if (entity is! File) continue;
    final path = entity.path.replaceAll('\\', '/');
    if (!path.endsWith('.dart')) continue;
    final relative = path.substring(path.indexOf(_root) + _root.length);
    if (relative.startsWith('settings/')) continue;
    final n = countLiterals(entity.readAsStringSync());
    if (n > 0) counts[relative] = n;
  }
  return counts;
}

void main() {
  test('the counter sees each kind of literal', () {
    expect(
      countLiterals(
        'BorderRadius.circular(12) Radius.circular(4) fontSize: 13.5, '
        'Duration(milliseconds: 220) Curves.easeOut',
      ),
      5,
    );
  });

  test('the counter ignores token reads', () {
    // Negative control for the test above.
    expect(
      countLiterals(
        'BorderRadius.circular(t.radius.md) fontSize: t.text.body '
        'Duration.zero motion.enter m.base Radius.circular(radius)',
      ),
      0,
    );
  });

  test('shared components read only tokens', () {
    final design = {
      for (final e in scanLiterals().entries)
        if (e.key.startsWith('design/')) e.key: e.value,
    };
    expect(design, isEmpty);
  });

  test('no file under lib/src/ui hard-codes them', () {
    // Every batch has migrated; the baseline is gone and the rule is now
    // absolute. Use DshTokens (or DshWaits for non-motion waits).
    expect(scanLiterals(), isEmpty);
  });
}
