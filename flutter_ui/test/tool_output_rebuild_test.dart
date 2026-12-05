import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/tool_process_card.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ToolRun _reasoning(String text) => ToolRun(
  id: 'r',
  name: 'think',
  status: ToolStatus.complete,
  content: ToolContent(title: 't', reasoning: text),
);

String _body(String marker) =>
    List.generate(40, (i) => '$marker 第 $i 行推理').join('\n');

/// The parent rebuilds through [_Host.of]; the card under it is opened once.
class _Host extends StatefulWidget {
  const _Host({required this.tool, this.mood = DshMood.mist});

  final ToolRun tool;
  final DshMood mood;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  // Built once per mood, as the app does: a new ThemeData per rebuild is a
  // real theme change and would rightly restyle every field.
  static final _themes = {
    for (final mood in DshMood.values) mood: DshTheme.light(mood: mood),
  };

  void rebuild() => setState(() {});

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: _themes[widget.mood],
    themeAnimationDuration: Duration.zero,
    home: Scaffold(
      body: SingleChildScrollView(child: ToolProcessCard(tool: widget.tool)),
    ),
  );
}

Future<void> _open(WidgetTester tester, ToolRun tool) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_Host(tool: tool));
  await tester.tap(find.byKey(const ValueKey('process-reasoning-r')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

EditableText _field(WidgetTester tester) => tester.widget<EditableText>(
  find.descendant(
    of: find.byKey(const ValueKey('process-output-r-reasoning')),
    matching: find.byType(EditableText),
  ),
);

void main() {
  testWidgets('a parent rebuild with unchanged output skips the field '
      'subtree', (tester) async {
    final tool = _reasoning(_body('同一段'));
    await _open(tester, tool);

    var fieldRebuilds = 0;
    widgets.debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is EditableText) fieldRebuilds++;
    };
    addTearDown(() => widgets.debugOnRebuildDirtyWidget = null);
    for (var i = 0; i < 5; i++) {
      tester.state<_HostState>(find.byType(_Host)).rebuild();
      await tester.pump(const Duration(milliseconds: 16));
    }
    widgets.debugOnRebuildDirtyWidget = null;

    expect(fieldRebuilds, 0);
  });

  testWidgets('changed output still reaches the field', (tester) async {
    await _open(tester, _reasoning(_body('旧内容')));
    expect(_field(tester).controller.text, contains('旧内容'));

    await tester.pumpWidget(_Host(tool: _reasoning(_body('新内容'))));
    await tester.pump(const Duration(milliseconds: 16));

    expect(_field(tester).controller.text, contains('新内容'));
    expect(_field(tester).controller.text, isNot(contains('旧内容')));
  });

  testWidgets('a mood change restyles a kept field even when its own '
      'inputs stay equal', (tester) async {
    // Mist and sand share the reasoning accent, so the field's inputs compare
    // equal across the switch: only the inherited palette (body ink) changes.
    expect(
      DshPalette.colorsFor(DshMood.sand, Brightness.light).thought,
      DshPalette.colorsFor(DshMood.mist, Brightness.light).thought,
    );
    final tool = _reasoning(_body('同一段'));
    await _open(tester, tool);
    expect(
      _field(tester).style.color,
      DshPalette.colorsFor(DshMood.mist, Brightness.light).inkSoft,
    );

    await tester.pumpWidget(_Host(tool: tool, mood: DshMood.sand));
    await tester.pump(const Duration(milliseconds: 16));

    expect(
      _field(tester).style.color,
      DshPalette.colorsFor(DshMood.sand, Brightness.light).inkSoft,
    );
  });
}
