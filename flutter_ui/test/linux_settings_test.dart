import 'dart:async';

import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/model/settings_model.dart';
import 'package:dsh_native_chat/src/theme/display_scale.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_detail_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(320, 680);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    DshDisplayScope(
      size: DshDisplaySize.standard,
      child: MaterialApp(
        theme: dark ? DshTheme.dark() : DshTheme.light(),
        builder: (context, child) =>
            DshDisplayCanvas(child: child ?? const SizedBox.shrink()),
        home: page,
      ),
    ),
  );
  await tester.pump();
}

void main() {
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );

  test('Linux snapshot keeps only the two supported base environments', () {
    final snapshot = LinuxSettingsSnapshot.fromMap({
      'active': 'ubuntu',
      'linuxEnabled': true,
      'options': [
        {
          'id': 'alpine',
          'name': 'Alpine',
          'version': '3.22',
          'state': 'ready',
          'deployed': true,
        },
        {
          'id': 'ubuntu',
          'name': 'Ubuntu',
          'version': '24.04',
          'state': 'not_deployed',
          'deployed': false,
        },
        {
          'id': 'alpine323',
          'name': 'Alpine Edge',
          'version': '3.23',
          'state': 'ready',
          'deployed': true,
        },
      ],
    });

    expect(snapshot.activeId, 'ubuntu');
    expect(snapshot.linuxEnabled, isTrue);
    expect(snapshot.options.map((option) => option.id), ['alpine', 'ubuntu']);
  });

  testWidgets(
    'Linux settings has no command input and installs a selected distro',
    (tester) async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            calls.add(call);
            if (call.method == 'linuxSettingsSnapshot') {
              return {
                'active': 'alpine',
                'linuxEnabled': false,
                'options': [
                  {
                    'id': 'alpine',
                    'name': 'Alpine',
                    'version': '3.22',
                    'state': 'ready',
                    'deployed': true,
                  },
                  {
                    'id': 'ubuntu',
                    'name': 'Ubuntu',
                    'version': '24.04',
                    'state': 'not_deployed',
                    'deployed': false,
                  },
                ],
              };
            }
            if (call.method == 'installLinuxEnvironment') {
              return {'ok': true, 'active': call.arguments['id']};
            }
            return null;
          });

      await _pump(tester, const LinuxSettingsPage());
      expect(find.byKey(const ValueKey('linux-option-alpine')), findsOneWidget);
      expect(find.byKey(const ValueKey('linux-option-ubuntu')), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('命令'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('linux-option-ubuntu')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('linux-install-ubuntu')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('linux-install-ubuntu')));
      await tester.pump();

      expect(
        calls.map((call) => call.method),
        contains('installLinuxEnvironment'),
      );
      expect(
        calls
            .lastWhere((call) => call.method == 'installLinuxEnvironment')
            .arguments,
        {'id': 'ubuntu'},
      );
    },
  );

  test('HostBridge parses Linux environment receipts', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'linuxSettingsSnapshot') {
        return {'active': 'alpine', 'linuxEnabled': false, 'options': const []};
      }
      return null;
    });

    final snapshot = await HostBridge.readLinuxSettings();
    expect(snapshot, isNotNull);
    expect(snapshot!.activeId, 'alpine');
  });

  testWidgets('a prepared environment can be retried and selected', (
    tester,
  ) async {
    var enabled = false;
    var restartPending = true;
    var engineState = 'ready';
    var attempts = 0;
    var restarts = 0;
    final pending = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'installLinuxEnvironment') {
            expect(call.arguments, {'id': 'alpine'});
            if (++attempts == 1) return {'ok': false};
            return pending.future;
          }
          if (call.method == 'restartLinuxEngine') {
            restarts++;
            restartPending = false;
            engineState = 'starting';
            return true;
          }
          return {
            'active': 'alpine',
            'linuxEnabled': enabled,
            'restartPending':
                enabled && (restartPending || engineState == 'failed'),
            'engineState': engineState,
            'options': [
              {
                'id': 'alpine',
                'name': 'Alpine',
                'version': '3.23',
                'state': 'ready',
                'deployed': true,
              },
            ],
          };
        });

    await _pump(tester, const LinuxSettingsPage(), dark: true);
    final use = find.widgetWithText(FilledButton, '使用 Alpine');
    await tester.tap(use);
    await tester.pump();
    expect(find.textContaining('请稍后重试'), findsOneWidget);
    await tester.tap(use);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('linux-install-progress')),
      findsOneWidget,
    );
    enabled = true;
    pending.complete({'ok': true, 'restartPending': true});
    await tester.pump();
    expect(restarts, 1);
    expect(use, findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('正在重启引擎'), findsOneWidget);
    engineState = 'failed';
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('当前环境'), findsNothing);
    expect(find.textContaining('未能确认引擎已重启'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '重启引擎'));
    await tester.pump();
    engineState = 'ready';
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(restarts, 2);
    expect(find.textContaining('当前环境'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preview shows an unavailable state without old settings', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (_) async => null);
    await _pump(tester, const LinuxSettingsPage());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('linux-unavailable')), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('selected Linux environment can start a stopped engine', (
    tester,
  ) async {
    var state = 'stopped';
    var starts = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'restartLinuxEngine') {
            starts++;
            state = 'ready';
            return true;
          }
          return {
            'active': 'ubuntu',
            'linuxEnabled': true,
            'engineState': state,
            'options': [
              {
                'id': 'ubuntu',
                'name': 'Ubuntu',
                'state': 'ready',
                'deployed': true,
              },
            ],
          };
        });
    await _pump(tester, const LinuxSettingsPage());
    await tester.tap(find.widgetWithText(FilledButton, '启动引擎'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(starts, 1);
    expect(find.text('当前环境'), findsOneWidget);
  });

  testWidgets('reopening Linux settings follows an engine already starting', (
    tester,
  ) async {
    var state = 'starting';
    var restarts = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'restartLinuxEngine') {
            restarts++;
            return true;
          }
          return {
            'active': 'ubuntu',
            'linuxEnabled': true,
            'engineState': state,
            'options': [
              {
                'id': 'ubuntu',
                'name': 'Ubuntu',
                'state': 'ready',
                'deployed': true,
              },
              {
                'id': 'alpine',
                'name': 'Alpine',
                'state': 'ready',
                'deployed': true,
              },
            ],
          };
        });
    await _pump(tester, const LinuxSettingsPage());
    expect(find.text('正在启动所选环境…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('linux-option-alpine')));
    await tester.pump();
    expect(find.byKey(const ValueKey('linux-install-alpine')), findsNothing);
    state = 'ready';
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('当前环境'), findsOneWidget);
    expect(restarts, 0);
  });

  testWidgets('Linux selector and primary action fit narrow large text', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          _channel,
          (_) async => {
            'active': 'ubuntu',
            'options': [
              {'id': 'ubuntu', 'name': 'Ubuntu', 'version': '24.04'},
              {'id': 'alpine', 'name': 'Alpine', 'version': '3.22'},
            ],
          },
        );
    await _pump(tester, const LinuxSettingsPage(), dark: true);
    final ubuntu = find.byKey(const ValueKey('linux-option-ubuntu'));
    final alpine = find.byKey(const ValueKey('linux-option-alpine'));
    final install = find.byKey(const ValueKey('linux-install-ubuntu'));
    expect(
      tester.getTopLeft(alpine).dy,
      greaterThan(tester.getTopLeft(ubuntu).dy),
    );
    expect(install.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('installation binds friendly progress to the selected distro', (
    tester,
  ) async {
    final install = Completer<Map<String, Object?>>();
    Map<String, String> progress = {'id': 'alpine', 'phase': 'checking'};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'linuxInstallProgress') return progress;
          if (call.method == 'installLinuxEnvironment') return install.future;
          return {
            'active': 'ubuntu',
            'options': [
              {'id': 'ubuntu', 'name': 'Ubuntu', 'state': 'not_deployed'},
            ],
          };
        });
    await _pump(tester, const LinuxSettingsPage());
    await tester.tap(find.byKey(const ValueKey('linux-install-ubuntu')));
    await tester.pump();
    expect(find.text('正在检查 Ubuntu…'), findsNothing);
    progress = {'id': 'ubuntu', 'phase': 'downloading'};
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在下载 Ubuntu…'), findsOneWidget);
    progress = {'id': 'ubuntu', 'phase': 'extracting'};
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在解包 Ubuntu…'), findsOneWidget);
    install.complete({'ok': false});
    await tester.pumpAndSettle();
    expect(find.text('正在解包 Ubuntu…'), findsNothing);
    expect(find.byKey(const ValueKey('linux-install-ubuntu')), findsOneWidget);
  });
}
