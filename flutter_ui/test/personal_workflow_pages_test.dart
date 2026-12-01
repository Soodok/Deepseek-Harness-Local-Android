import 'package:dsh_native_chat/src/ui/settings/personal_workflow_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  const preview =
      '## What happened\n\nReviewed report\n\n| device | (hidden) |';
  const installId = '3c28e4bc0b2d40439324b67088f46882';
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];
  String? copied;
  late String instructions;
  late bool developerEnabled;
  late bool failSave;
  late bool failSend;
  const sendMethod = 'personalSettingsSendFeedback';
  const previewMethod = 'personalSettingsPreviewFeedback';
  const discardMethod = 'personalSettingsDiscardFeedback';

  Iterable<MethodCall> takeCalls(String method) =>
      calls.where((call) => call.method == method);

  setUp(() {
    calls.clear();
    copied = null;
    instructions = 'Existing instruction';
    developerEnabled = true;
    failSave = false;
    failSend = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'personalSettingsReadInstructions':
          return instructions;
        case 'personalSettingsSaveInstructions':
          if (failSave) throw PlatformException(code: 'instructions_conflict');
          instructions = (call.arguments['text'] as String).trim();
          return instructions;
        case previewMethod:
          return {'id': 'preview-1', 'text': preview, 'installId': installId};
        case sendMethod:
          if (failSend) throw PlatformException(code: 'report_send_failed');
          return 'receipt-1';
        case discardMethod:
          return null;
        case 'personalSettingsDeveloperEnabled':
          return developerEnabled;
        case 'personalSettingsDisableDeveloper':
          developerEnabled = false;
          return developerEnabled;
        default:
          throw MissingPluginException(call.method);
      }
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> open(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push<void>(MaterialPageRoute(builder: (_) => page)),
              child: const Text('Open settings'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.pump();
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openPreview(WidgetTester tester) async {
    await tap(tester, find.text('预览'));
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      preview,
    );
    expect(find.text('安装 ID：$installId'), findsOneWidget);
  }

  testWidgets('instructions load and can be cleared with explicit save', (
    tester,
  ) async {
    await open(tester, const UserInstructionsPage());
    final field = find.byType(TextField);
    final save = find.widgetWithText(FilledButton, '保存');
    expect(tester.widget<TextField>(field).controller!.text, instructions);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    await tester.enterText(field, '');
    expect(takeCalls('personalSettingsSaveInstructions'), isEmpty);
    await tap(tester, save);

    expect(takeCalls('personalSettingsSaveInstructions').single.arguments, {
      'original': 'Existing instruction',
      'text': '',
    });
    expect(find.text('已保存，新会话生效'), findsOneWidget);
  });

  testWidgets('an instructions conflict preserves the unsaved draft', (
    tester,
  ) async {
    failSave = true;
    await open(tester, const UserInstructionsPage());
    final field = find.byType(TextField);
    await tester.enterText(field, 'Keep this draft');
    await tap(tester, find.text('保存'));

    expect(tester.widget<TextField>(field).controller!.text, 'Keep this draft');
    expect(find.text('指令已在别处更新，修改尚未保存'), findsOneWidget);
  });

  testWidgets(
    'feedback preview defaults diagnostics off and can be dismissed',
    (tester) async {
      await open(tester, const FeedbackSettingsPage());
      final previewButton = find.widgetWithText(FilledButton, '预览');
      expect(tester.widget<FilledButton>(previewButton).onPressed, isNull);
      expect(find.text('确认发送'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Problem');
      await openPreview(tester);

      expect(takeCalls(previewMethod).single.arguments, {
        'title': 'Problem',
        'body': '',
        'contact': '',
        'attachLogs': false,
        'attachDevice': false,
      });
      expect(takeCalls(sendMethod), isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(takeCalls(discardMethod).single.arguments, {'id': 'preview-1'});
      expect(takeCalls(sendMethod), isEmpty);
    },
  );

  testWidgets('feedback copies and sends the same frozen preview', (
    tester,
  ) async {
    await open(tester, const FeedbackSettingsPage());
    await tester.enterText(find.byType(TextField).first, 'Problem');
    await tap(tester, find.text('附带最近日志'));
    await tap(tester, find.text('包含设备型号'));
    await openPreview(tester);
    expect(takeCalls(previewMethod).single.arguments, {
      'title': 'Problem',
      'body': '',
      'contact': '',
      'attachLogs': true,
      'attachDevice': true,
    });

    await tap(tester, find.text('复制报告'));
    expect(copied, preview);
    expect(takeCalls(sendMethod), isEmpty);

    // The mock method channel records approval without making a network call.
    await tap(tester, find.text('确认发送'));
    expect(takeCalls(sendMethod).single.arguments, {'id': 'preview-1'});
    expect(takeCalls(previewMethod), hasLength(1));
    expect(find.text('报告已收到，编号 receipt-1'), findsOneWidget);
    expect(find.text('确认发送'), findsNothing);
  });

  testWidgets('failed feedback send leaves the approved text available', (
    tester,
  ) async {
    failSend = true;
    await open(tester, const FeedbackSettingsPage());
    await tester.enterText(find.byType(TextField).first, 'Problem');
    await openPreview(tester);
    await tap(tester, find.text('确认发送'));
    expect(find.text('发送失败，可重试或复制报告'), findsOneWidget);
    await tap(tester, find.text('复制报告'));

    expect(copied, preview);
    expect(takeCalls(previewMethod), hasLength(1));
    expect(takeCalls(sendMethod), hasLength(1));
  });

  testWidgets('developer mode uses the current flag and switches off', (
    tester,
  ) async {
    await open(tester, const DeveloperSettingsPage());
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    await tap(tester, find.text('开发者模式'));

    expect(takeCalls('personalSettingsDisableDeveloper'), hasLength(1));
    expect(find.text('Open settings'), findsOneWidget);
    await tap(tester, find.text('Open settings'));
    final mode = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(mode.value, isFalse);
    expect(mode.onChanged, isNull);
  });
}
