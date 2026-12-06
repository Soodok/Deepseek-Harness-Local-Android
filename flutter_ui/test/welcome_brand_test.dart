import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/message_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _EmptyTransport extends FixtureTransport {
  @override
  Stream<ChatEvent> get events => Stream.value(
    const ChatEvent.snapshot(generation: 1, sequence: 0, messages: []),
  );
}

void main() {
  testWidgets(
    'welcome brand keeps its shorter visual ratio in different bounds',
    (tester) async {
      final controller = ChatController(_EmptyTransport());
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(body: MessageList(controller: controller)),
        ),
      );
      await tester.pump();
      final brand = find.byKey(const ValueKey('welcome-brand'));
      final customPaint = tester.widget<CustomPaint>(
        find.descendant(of: brand, matching: find.byType(CustomPaint)),
      );
      for (final size in const [
        Size(252, 185.46),
        Size(252, 100),
        Size(100, 252),
      ]) {
        final canvas = TestRecordingCanvas();
        customPaint.painter!.paint(canvas, size);
        final scale = canvas.invocations
            .singleWhere((call) => call.invocation.memberName == #scale)
            .invocation
            .positionalArguments;
        final sx = scale[0] as double;
        final sy = scale[1] as double? ?? sx;
        expect(sy / sx, closeTo(.84, .000001));
        expect(sx * 56.2, lessThanOrEqualTo(size.width));
        expect(sy * 41.36, lessThanOrEqualTo(size.height));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );
}
