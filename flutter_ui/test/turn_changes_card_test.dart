import 'package:dsh_native_chat/src/model/workspace_changes.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/native_action_transport.dart';
import 'package:dsh_native_chat/src/transport/turn_changes_service.dart';
import 'package:dsh_native_chat/src/ui/turn_changes_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Source implements TurnChangesSource {
  _Source(this.view, {this.comparison});
  final TurnChangesView view;
  final FileComparison? comparison;
  final compared = <int>[];

  @override
  Future<TurnChangesView> load(WorkspaceChangesRef ref) async => view;

  @override
  Future<FileComparison?> compare(WorkspaceChangesRef ref, int index) async {
    compared.add(index);
    return comparison;
  }
}

const _ref = WorkspaceChangesRef(seq: 98, turn: 5);

final _live = WorkspaceChangeSummary(
  turn: 5,
  files: const [
    ChangedFile(path: 'b.txt', display: 'b.txt', added: 2, deleted: 1),
    ChangedFile(
      path: 'logo.png',
      display: 'logo.png',
      added: 0,
      deleted: 0,
      binary: true,
    ),
  ],
  total: 2,
  added: 2,
  deleted: 1,
);

const _diff = FileComparison(
  kind: FileComparisonKind.text,
  path: 'b.txt',
  display: 'b.txt',
  hunks: [
    DiffHunk(
      oldStart: 1,
      oldLines: 2,
      newStart: 1,
      newLines: 3,
      lines: [' keep', '-gone', '+line one', '+line two'],
    ),
  ],
);

Future<void> _pump(WidgetTester tester, TurnChangesSource? source) =>
    tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: TurnChangesCapsule(ref: _ref, source: source),
        ),
      ),
    );

String _label(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('turn-changes-label-98')))
    .data!;

void main() {
  testWidgets('the capsule counts files and lines, then opens a diff', (
    tester,
  ) async {
    final source = _Source(TurnChangesView(live: _live), comparison: _diff);
    await _pump(tester, source);
    await tester.pumpAndSettle();
    expect(_label(tester), '改动 2 个文件');
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('turn-changes-98')));
    await tester.pumpAndSettle();
    expect(find.text('共 2 个文件 · +2 −1'), findsOneWidget);
    expect(find.text('二进制'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('turn-changes-file-0')));
    await tester.pumpAndSettle();
    expect(source.compared, [0]);
    expect(find.byKey(const ValueKey('turn-changes-diff')), findsOneWidget);
    expect(find.text('line one'), findsOneWidget);
    expect(find.text('gone'), findsOneWidget);
    expect(find.text('@@ −1,2 +1,3 @@'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('turn-changes-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('turn-changes-file-1')), findsOneWidget);
  });

  testWidgets('after a restart the snapshot record names the files', (
    tester,
  ) async {
    final source = _Source(
      const TurnChangesView(
        recorded: [RecordedFile('b.txt', RecordedFileStatus.created)],
      ),
    );
    await _pump(tester, source);
    await tester.pumpAndSettle();
    expect(_label(tester), '改动 1 个文件');
    // No line counts survive a restart; none are invented.
    expect(find.textContaining('+'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('turn-changes-98')));
    await tester.pumpAndSettle();
    expect(find.text('逐行差异只在引擎本次运行期间保留'), findsOneWidget);
    expect(find.byKey(const ValueKey('turn-changes-recorded')), findsOneWidget);
    expect(find.text('新建'), findsOneWidget);
    // A recorded row has no comparison to open.
    await tester.tap(find.byKey(const ValueKey('turn-changes-recorded-b.txt')));
    await tester.pumpAndSettle();
    expect(source.compared, isEmpty);
  });

  testWidgets('with nothing left it says so instead of an empty list', (
    tester,
  ) async {
    await _pump(tester, _Source(const TurnChangesView()));
    await tester.pumpAndSettle();
    expect(_label(tester), '本回合改动了文件');
    await tester.tap(find.byKey(const ValueKey('turn-changes-98')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('turn-changes-expired')), findsOneWidget);
  });

  testWidgets('a comparison the Host dropped is said, not shown blank', (
    tester,
  ) async {
    await _pump(tester, _Source(TurnChangesView(live: _live)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('turn-changes-98')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('turn-changes-file-0')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('turn-changes-diff-gone')),
      findsOneWidget,
    );
  });

  testWidgets('without a Host to ask the line opens nothing', (tester) async {
    await _pump(tester, null);
    await tester.pumpAndSettle();
    expect(_label(tester), '本回合改动了文件');
    final button = tester.widget<TextButton>(
      find.byKey(const ValueKey('turn-changes-98')),
    );
    expect(button.onPressed, isNull);
  });
}
