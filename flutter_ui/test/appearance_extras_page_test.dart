import 'dart:async';

import 'package:dsh_native_chat/src/ui/settings/appearance_extras_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Map<String, Object> preferences;
  late bool failRead;
  late bool failWrite;
  late Completer<void>? writeGate;

  setUp(() {
    calls = [];
    preferences = {
      'orientation': 'auto',
      'immersive': 'status',
      'dock': 'left',
      'zoom': 95,
      'officialMobileLayout': false,
    };
    failRead = false;
    failWrite = false;
    writeGate = null;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'appearanceExtrasGet':
          if (failRead) throw PlatformException(code: 'unavailable');
          return preferences;
        case 'appearanceExtrasSet':
          await writeGate?.future;
          if (failWrite) throw PlatformException(code: 'save_failed');
          preferences.addAll(Map<String, Object>.from(call.arguments as Map));
          return preferences;
        default:
          throw MissingPluginException(call.method);
      }
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  testWidgets('reads the saved preferences and names both Web scopes', (
    tester,
  ) async {
    await _pump(tester);
    expect(calls.map((call) => call.method), ['appearanceExtrasGet']);
    expect(find.text('Web 外观'), findsOneWidget);
    expect(find.text('应用内 Web 界面'), findsOneWidget);
    expect(find.text('引擎 Web 界面'), findsOneWidget);
    expect(find.text('跟随设备旋转'), findsOneWidget);
    expect(find.text('仅隐藏状态栏'), findsOneWidget);
    expect(find.text('灵动岛 · 左侧'), findsOneWidget);
    expect(find.text('95%'), findsOneWidget);
    expect(find.textContaining('重启引擎后生效'), findsOneWidget);
    expect(find.text('设置页背景图'), findsNothing);
  });

  testWidgets('saves individual Web shell choices and reads back each value', (
    tester,
  ) async {
    await _pump(tester);

    await _tap(tester, find.text('屏幕方向'));
    await _tap(tester, find.text('横屏'));
    expect(calls.last.method, 'appearanceExtrasSet');
    expect(calls.last.arguments, {'orientation': 'landscape'});
    expect(find.text('横屏'), findsOneWidget);

    await _tap(tester, find.text('沉浸模式'));
    await _tap(tester, find.text('隐藏状态栏和导航栏'));
    expect(calls.last.arguments, {'immersive': 'status_nav'});
    expect(find.text('隐藏状态栏和导航栏'), findsOneWidget);

    await _tap(tester, find.text('状态悬浮窗'));
    await _tap(tester, find.text('底部工具栏'));
    expect(calls.last.arguments, {'dock': 'bottom'});
    expect(find.text('底部工具栏'), findsOneWidget);
  });

  testWidgets(
    'Web zoom edits use the existing steps and save only on confirm',
    (tester) async {
      await _pump(tester);
      await _tap(tester, find.text('网页缩放'));
      final slider = tester.widget<Slider>(find.byType(Slider));
      expect((slider.min, slider.max, slider.divisions), (50, 150, 20));
      expect(slider.value, 95);
      slider.onChanged!(120);
      await tester.pump();
      await _tap(tester, find.text('取消'));
      expect(calls, hasLength(1));
      expect(find.text('95%'), findsOneWidget);

      await _tap(tester, find.text('网页缩放'));
      await _tap(tester, find.text('恢复默认'));
      await _tap(tester, find.text('保存'));
      expect(calls.last.arguments, {'zoom': 90});
      expect(find.text('90%'), findsOneWidget);
    },
  );

  testWidgets(
    'mobile layout only changes its own setting after save succeeds',
    (tester) async {
      await _pump(tester);
      final layout = find.byType(SwitchListTile);
      writeGate = Completer<void>();
      await tester.tap(layout);
      await tester.pump();
      expect(calls.last.arguments, {'officialMobileLayout': true});
      expect(tester.widget<SwitchListTile>(layout).value, isFalse);
      expect(tester.widget<SwitchListTile>(layout).onChanged, isNull);
      writeGate!.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(layout).value, isTrue);
      expect(calls.map((call) => call.method), [
        'appearanceExtrasGet',
        'appearanceExtrasSet',
      ]);
    },
  );

  testWidgets('read failure can retry and failed writes retain saved values', (
    tester,
  ) async {
    failRead = true;
    await _pump(tester);
    expect(find.text('无法读取 Web 外观设置'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    failRead = false;
    await _tap(tester, find.text('重试'));

    failWrite = true;
    await _tap(tester, find.byType(SwitchListTile));
    expect(find.text('未能保存 Web 外观设置'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      false,
    );
    failWrite = false;
    await _tap(tester, find.byType(SwitchListTile));
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      true,
    );
  });
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: WebShellAppearancePage()));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
