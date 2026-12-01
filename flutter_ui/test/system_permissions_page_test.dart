import 'dart:async';

import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/settings/system_permissions_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Finder _row(String id) => find.byKey(ValueKey('system-permission-$id'));

Future<void> _tap(WidgetTester tester, String id) async {
  await tester.ensureVisible(_row(id));
  await tester.tap(_row(id));
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  Future<Object?> Function(MethodCall) handle, {
  bool engineOnly = false,
}) async {
  tester.view.physicalSize = const Size(320, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, handle);
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.dark(),
      home: SystemPermissionsPage(engineOnly: engineOnly),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, Object> _snapshot({
  bool microphone = false,
  String accessibility = 'disabled',
  String mode = 'normal',
  String shizuku = 'unavailable',
}) => {
  'mode': mode,
  'rootDetected': true,
  'shizuku': shizuku,
  'accessibility': accessibility,
  'android': [
    {'id': 'microphone', 'granted': microphone, 'runtime': true},
    {'id': 'storage', 'granted': true, 'runtime': false},
  ],
  'declared': 2,
  'granted': 1,
  'batch': {'running': false, 'done': 0, 'total': 0, 'lastGranted': -1},
};

void main() {
  testWidgets('Android consent and Accessibility use typed platform actions', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var mic = false;
    var accessibility = 'disabled';
    await _pump(tester, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot(microphone: mic, accessibility: accessibility);
        case 'systemPermissionRequestRuntime':
          mic = true;
          return true;
        case 'accessibilitySettingsSnapshot':
          return {
            'service': accessibility,
            'serviceEnabled': accessibility != 'disabled',
          };
        case 'accessibilitySettingsOpenAndroid':
          return true;
      }
      throw StateError(call.method);
    });

    await _tap(tester, 'android');
    await _tap(tester, 'android-microphone');
    expect(
      calls
          .singleWhere((call) => call.method.endsWith('RequestRuntime'))
          .arguments,
      {'target': 'microphone'},
    );
    expect(
      find.descendant(
        of: _row('android-microphone'),
        matching: find.text('已授权'),
      ),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _tap(tester, 'accessibility');
    await tester.tap(
      find.byKey(const ValueKey('accessibility-settings-android')),
    );
    await tester.pumpAndSettle();
    expect(
      calls
          .singleWhere(
            (call) => call.method == 'accessibilitySettingsOpenAndroid',
          )
          .arguments,
      isNull,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    accessibility = 'waiting';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('已开启，等待连接'), findsOneWidget);
    expect(
      calls.where((call) => call.method == 'accessibilitySettingsSnapshot'),
      hasLength(2),
    );
  });

  testWidgets('engine-only view requires both Root confirmations', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var mode = 'normal';
    await _pump(tester, (call) async {
      calls.add(call);
      if (call.method == 'systemPermissionSnapshot') {
        expect(call.arguments, {'engineOnly': true});
        return _snapshot(mode: mode)..remove('android');
      }
      if (call.method == 'systemPermissionSetMode') {
        mode = 'root';
        return true;
      }
      throw StateError(call.method);
    }, engineOnly: true);

    expect(_row('android'), findsNothing);
    expect(_row('accessibility'), findsNothing);
    expect(_row('declared'), findsNothing);
    expect(_row('tts-preview'), findsNothing);
    await _tap(tester, 'mode-root');
    await _tap(tester, 'root-continue');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method.endsWith('SetMode')), isEmpty);

    await _tap(tester, 'mode-root');
    await _tap(tester, 'root-continue');
    await _tap(tester, 'root-confirm');
    expect(
      calls.singleWhere((call) => call.method.endsWith('SetMode')).arguments,
      {'mode': 'root', 'confirmed': true},
    );
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
  });

  testWidgets('Shizuku denial does not write the engine mode', (tester) async {
    var authorized = false;
    var installedMode = 'normal';
    var requests = 0;
    var writes = 0;
    await _pump(tester, (call) async {
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot(
            mode: installedMode,
            shizuku: authorized ? 'granted' : 'requestable',
          );
        case 'systemPermissionRequestShizuku':
          return authorized = ++requests == 2;
        case 'systemPermissionSetMode':
          writes++;
          installedMode = 'shizuku';
          return true;
      }
      throw StateError(call.method);
    }, engineOnly: true);

    await _tap(tester, 'mode-shizuku');
    expect(writes, 0);
    expect(find.text('Shizuku 未授权'), findsWidgets);
    await _tap(tester, 'mode-shizuku');
    expect(writes, 1);
    expect(installedMode, 'shizuku');
  });

  testWidgets('Android consent does not enable the device capability', (
    tester,
  ) async {
    var androidGranted = false;
    var aiEnabled = false;
    final calls = <MethodCall>[];
    await _pump(tester, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot()
            ..['capabilities'] = [
              {
                'id': 'camera',
                'title': '相机',
                'description': '拍摄照片',
                'available': androidGranted,
                'enabled': aiEnabled,
                'target': 'camera',
                'runtime': true,
              },
            ];
        case 'systemPermissionRequestRuntime':
          return androidGranted = true;
        case 'systemPermissionSetCapability':
          expect(call.arguments, {'id': 'camera', 'enabled': true});
          return aiEnabled = true;
      }
      throw StateError(call.method);
    });

    await _tap(tester, 'capabilities');
    await _tap(tester, 'capability-request-camera');
    expect(aiEnabled, isFalse);
    expect(
      calls.where((call) => call.method.endsWith('SetCapability')),
      isEmpty,
    );
    await _tap(tester, 'capability-camera');
    expect(aiEnabled, isTrue);
  });

  testWidgets('TTS preview requests the fixed sample and handles failure', (
    tester,
  ) async {
    final requests = <MethodCall>[];
    final pending = Completer<bool>();
    var engines = 0;
    await _pump(tester, (call) async {
      if (call.method == 'systemPermissionSnapshot') {
        return _snapshot()..['ttsEngineCount'] = engines;
      }
      if (call.method == 'systemPermissionTtsPreview') {
        requests.add(call);
        return pending.future;
      }
      throw StateError(call.method);
    });

    expect(find.text('未检测到语音引擎'), findsOneWidget);
    expect(tester.widget<ListTile>(_row('tts-preview')).onTap, isNull);
    engines = 2;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('语音引擎 ×2'), findsOneWidget);

    await tester.tap(_row('tts-preview'));
    await tester.pump();
    expect(requests.single.arguments, isNull);
    expect(tester.widget<ListTile>(_row('tts-preview')).onTap, isNull);
    pending.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('无法播放试听'), findsOneWidget);
    expect(tester.widget<ListTile>(_row('tts-preview')).onTap, isNotNull);
  });

  testWidgets('existing virtual-screen and Linux access can only be revoked', (
    tester,
  ) async {
    final changes = <MethodCall>[];
    var virtualScreenPreference = true;
    await _pump(tester, (call) async {
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot()
            ..['capabilities'] = [
              {
                'id': 'vscreen',
                'title': '虚拟屏',
                'description': '',
                'available': false,
                'enabled': virtualScreenPreference,
                'allowEnable': false,
              },
              {
                'id': 'linux',
                'title': 'Linux',
                'description': '',
                'available': true,
                'enabled': false,
                'allowEnable': false,
                'deployed': false,
              },
            ];
        case 'systemPermissionSetCapability':
          changes.add(call);
          virtualScreenPreference = false;
          return true;
      }
      throw StateError(call.method);
    });

    await _tap(tester, 'capabilities');
    expect(find.textContaining('AI 授权偏好已开启'), findsOneWidget);
    expect(find.textContaining('需要 Root 运行身份'), findsOneWidget);
    expect(find.textContaining('容器未部署'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(_row('capability-revoke-linux'), findsNothing);
    expect(changes, isEmpty);

    await _tap(tester, 'capability-revoke-vscreen');
    expect(changes.single.arguments, {'id': 'vscreen', 'enabled': false});
    expect(find.textContaining('AI 授权偏好已开启'), findsNothing);
    expect(_row('capability-revoke-vscreen'), findsNothing);
  });

  testWidgets('manifest filter and revoke target the selected declaration', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var cameraGranted = true;
    await _pump(tester, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot();
        case 'systemPermissionDeclared':
          return [
            {'name': 'android.permission.CAMERA', 'granted': cameraGranted},
            {'name': 'android.permission.RECORD_AUDIO', 'granted': false},
          ];
        case 'systemPermissionChangeDeclared':
          cameraGranted = false;
          return true;
      }
      throw StateError(call.method);
    });

    await _tap(tester, 'declared');
    await tester.enterText(find.byType(TextField), 'camera');
    await tester.pumpAndSettle();
    expect(find.text('android.permission.RECORD_AUDIO'), findsNothing);
    await _tap(tester, 'declared-android.permission.CAMERA');
    expect(
      calls.where((call) => call.method.endsWith('ChangeDeclared')),
      isEmpty,
    );
    await _tap(tester, 'declared-confirm');
    expect(
      calls
          .singleWhere((call) => call.method.endsWith('ChangeDeclared'))
          .arguments,
      {
        'name': 'android.permission.CAMERA',
        'granted': false,
        'confirmed': true,
      },
    );
    expect(find.text('未授权'), findsWidgets);
    await _tap(tester, 'filter-granted');
    expect(find.text('没有符合条件的权限'), findsOneWidget);
  });

  testWidgets('a missing native snapshot remains retryable', (tester) async {
    var available = false;
    await _pump(tester, (call) async {
      if (!available) throw MissingPluginException();
      return _snapshot();
    });
    expect(find.text('无法读取权限状态'), findsOneWidget);
    expect(_row('android'), findsNothing);
    available = true;
    await _tap(tester, 'retry');
    expect(_row('android'), findsOneWidget);
  });

  testWidgets('bulk grant is explicit and polls through completion', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var status = {'running': false, 'done': 0, 'total': 0, 'lastGranted': -1};
    await _pump(tester, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'systemPermissionSnapshot':
          return _snapshot()..['batch'] = status;
        case 'systemPermissionGrantAll':
          status = {'running': true, 'done': 1, 'total': 7, 'lastGranted': -1};
          return status;
        case 'systemPermissionGrantProgress':
          status = {
            'running': false,
            'done': 7,
            'total': 7,
            'lastGranted': 3,
            'lastFailed': 4,
          };
          return status;
      }
      throw StateError(call.method);
    });

    await _tap(tester, 'batch');
    expect(calls.where((call) => call.method.endsWith('GrantAll')), isEmpty);
    await _tap(tester, 'batch-confirm');
    expect(
      calls.singleWhere((call) => call.method.endsWith('GrantAll')).arguments,
      {'confirmed': true},
    );
    expect(find.text('1 / 7'), findsOneWidget);
    expect(tester.widget<ListTile>(_row('batch')).onTap, isNull);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
      calls.where((call) => call.method.endsWith('GrantProgress')),
      hasLength(1),
    );
    expect(find.text('上次成功 3 项，失败 4 项'), findsOneWidget);
  });
}
