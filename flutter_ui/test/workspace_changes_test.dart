import 'package:dsh_native_chat/src/model/workspace_changes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('summary', () {
    test('reads the Host summary as served on the device', () {
      // Captured from the emulator: /api/changes.summary after a write tool.
      final summary = WorkspaceChangeSummary.fromJson({
        'turn': 5,
        'files': [
          {'path': 'b.txt', 'display': 'b.txt', 'added': 2, 'deleted': 0},
        ],
        'total': 1,
        'added': 2,
        'deleted': 0,
      })!;
      expect(summary.turn, 5);
      expect(summary.files.single.display, 'b.txt');
      expect(summary.files.single.added, 2);
      expect(summary.truncated, isFalse);
    });

    test('a capped list says more files changed than it lists', () {
      final summary = WorkspaceChangeSummary.fromJson({
        'turn': 1,
        'files': [
          {'path': 'a', 'display': 'a', 'added': 1, 'deleted': 0},
        ],
        'total': 3,
        'added': 4,
        'deleted': 1,
      })!;
      expect(summary.truncated, isTrue);
    });

    test('binary and oversized flags survive; display falls back to path', () {
      final summary = WorkspaceChangeSummary.fromJson({
        'turn': 2,
        'files': [
          {'path': 'img.png', 'added': 0, 'deleted': 0, 'binary': true},
          {'path': 'big.log', 'added': 0, 'deleted': 0, 'oversized': true},
        ],
        'total': 2,
        'added': 0,
        'deleted': 0,
      })!;
      expect(summary.files[0].binary, isTrue);
      expect(summary.files[0].display, 'img.png');
      expect(summary.files[1].oversized, isTrue);
    });

    test('a malformed entry rejects the whole summary', () {
      Map<String, Object?> withFile(Object? file) => {
        'turn': 1,
        'files': [file],
        'total': 1,
        'added': 0,
        'deleted': 0,
      };
      expect(WorkspaceChangeSummary.fromJson(withFile('a')), isNull);
      expect(
        WorkspaceChangeSummary.fromJson(
          withFile({'path': '', 'added': 0, 'deleted': 0}),
        ),
        isNull,
      );
      expect(
        WorkspaceChangeSummary.fromJson(
          withFile({'path': 'a', 'added': -1, 'deleted': 0}),
        ),
        isNull,
      );
      expect(
        WorkspaceChangeSummary.fromJson({
          'turn': 1,
          'files': const [],
          'total': 1,
        }),
        isNull,
      );
      expect(WorkspaceChangeSummary.fromJson(null), isNull);
    });
  });

  group('comparison', () {
    test('a created file reads with numbered added lines', () {
      // Captured from the emulator: /api/changes.diff for the file above.
      final diff = FileComparison.fromJson({
        'kind': 'text',
        'path': 'b.txt',
        'display': 'b.txt',
        'before': false,
        'after': true,
        'hunks': [
          {
            'oldStart': 1,
            'oldLines': 0,
            'newStart': 1,
            'newLines': 2,
            'lines': ['+line one', '+line two 1796633777'],
          },
        ],
        'coarse': false,
      })!;
      expect(diff.kind, FileComparisonKind.text);
      expect(diff.existedBefore, isFalse);
      expect(diff.existsAfter, isTrue);
      final lines = diff.hunks.single.numbered;
      expect(lines.map((l) => l.kind), [
        DiffLineKind.added,
        DiffLineKind.added,
      ]);
      expect(lines.map((l) => l.newNumber), [1, 2]);
      expect(lines.last.text, 'line two 1796633777');
    });

    test('context and both sides count their own line numbers', () {
      final hunk = DiffHunk.fromJson({
        'oldStart': 10,
        'oldLines': 3,
        'newStart': 12,
        'newLines': 3,
        'lines': [
          ' keep',
          '-old',
          '+new',
          ' tail',
          r'\ No newline at end of file',
        ],
      })!;
      final lines = hunk.numbered;
      expect(lines.length, 4);
      expect([lines[0].oldNumber, lines[0].newNumber], [10, 12]);
      expect(
        [lines[1].kind, lines[1].oldNumber, lines[1].newNumber],
        [DiffLineKind.deleted, 11, null],
      );
      expect(
        [lines[2].kind, lines[2].oldNumber, lines[2].newNumber],
        [DiffLineKind.added, null, 13],
      );
      expect([lines[3].oldNumber, lines[3].newNumber], [12, 14]);
    });

    test('refusals carry no hunks; an unknown kind is not a comparison', () {
      expect(
        FileComparison.fromJson({
          'kind': 'binary',
          'path': 'a.png',
          'display': 'a.png',
        })!.kind,
        FileComparisonKind.binary,
      );
      expect(
        FileComparison.fromJson({'kind': 'oversized', 'path': 'a'})!.kind,
        FileComparisonKind.oversized,
      );
      expect(FileComparison.fromJson({'kind': 'weird', 'path': 'a'}), isNull);
      expect(
        FileComparison.fromJson({
          'kind': 'text',
          'path': 'a',
          'hunks': [
            {'oldStart': 1},
          ],
        }),
        isNull,
      );
    });
  });
}
