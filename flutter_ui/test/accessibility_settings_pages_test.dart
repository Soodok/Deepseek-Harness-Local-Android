import 'package:dsh_native_chat/src/ui/settings/accessibility_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Finder _control(String id) =>
    find.byKey(ValueKey('accessibility-settings-$id'));

Future<void> _tap(WidgetTester tester, String id) async {
  await tester.ensureVisible(_control(id));
  await tester.tap(_control(id));
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  Future<Object?> Function(MethodCall) handle,
) async {
  tester.view.physicalSize = const Size(320, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, handle);
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: AccessibilityControls()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, Object> _snapshot({
  String service = 'disabled',
  bool authorized = false,
  bool markers = false,
  bool overlay = false,
}) => {
  'service': service,
  'serviceEnabled': service != 'disabled',
  'directToggle': authorized,
  'touchMarkers': markers,
  'overlayShown': overlay,
  'safety': 'System permission pages are read-only.',
};

void main() {
  testWidgets('unauthorized service remains linked to Android consent', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var service = 'disabled';
    await _pump(tester, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'accessibilitySettingsSnapshot':
          return _snapshot(service: service);
        case 'accessibilitySettingsOpenAndroid':
          return true;
      }
      throw StateError(call.method);
    });

    expect(_control('service-toggle'), findsNothing);
    expect(
      tester.widget<SwitchListTile>(_control('overlay')).onChanged,
      isNull,
    );
    await _tap(tester, 'android');
    expect(calls.where((c) => c.method.endsWith('SetService')), isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    service = 'connected';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(_control('overlay')).onChanged,
      isNotNull,
    );
  });

  testWidgets('authorized service, overlay and markers read back real state', (
    tester,
  ) async {
    final writes = <MethodCall>[];
    var service = 'disabled';
    var overlay = false;
    var markers = false;
    await _pump(tester, (call) async {
      switch (call.method) {
        case 'accessibilitySettingsSetService':
          writes.add(call);
          service = 'waiting';
        case 'accessibilitySettingsSetOverlay':
          writes.add(call);
          overlay = true;
        case 'accessibilitySettingsSetTouchMarkers':
          writes.add(call);
          markers = true;
        case 'accessibilitySettingsSnapshot':
          break;
        default:
          throw StateError(call.method);
      }
      return _snapshot(
        service: service,
        authorized: true,
        markers: markers,
        overlay: overlay,
      );
    });

    await _tap(tester, 'service-toggle');
    expect(find.text('已开启，等待连接'), findsOneWidget);
    service = 'connected';
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    await _tap(tester, 'overlay');
    await _tap(tester, 'touch-markers');
    expect(writes.map((call) => call.method), [
      'accessibilitySettingsSetService',
      'accessibilitySettingsSetOverlay',
      'accessibilitySettingsSetTouchMarkers',
    ]);
    expect(
      writes.map((call) => call.arguments),
      everyElement({'enabled': true}),
    );
    expect(tester.widget<SwitchListTile>(_control('overlay')).value, isTrue);
    expect(
      tester.widget<SwitchListTile>(_control('touch-markers')).value,
      isTrue,
    );
  });

  testWidgets('safety disclosure is read-only', (tester) async {
    final calls = <String>[];
    await _pump(tester, (call) async {
      calls.add(call.method);
      return _snapshot();
    });

    await _tap(tester, 'safety');
    expect(find.text('System permission pages are read-only.'), findsOneWidget);
    expect(calls, ['accessibilitySettingsSnapshot']);
  });

  testWidgets('a failed refresh disables mutations until the status is read', (
    tester,
  ) async {
    var unavailable = false;
    var authorized = true;
    await _pump(tester, (call) async {
      expect(call.method, 'accessibilitySettingsSnapshot');
      if (unavailable) throw PlatformException(code: 'unavailable');
      return _snapshot(service: 'connected', authorized: authorized);
    });

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    unavailable = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(_control('service-toggle')).onChanged,
      isNull,
    );
    expect(
      tester.widget<SwitchListTile>(_control('overlay')).onChanged,
      isNull,
    );

    unavailable = false;
    authorized = false;
    await _tap(tester, 'retry');
    expect(_control('service-toggle'), findsNothing);
    expect(
      tester.widget<SwitchListTile>(_control('overlay')).onChanged,
      isNotNull,
    );
  });

  testWidgets(
    'memory distinguishes offline, opens details and writes one flag',
    (tester) async {
      var offline = true;
      var recording = true;
      final changes = <Object?>[];
      await _pump(tester, (call) async {
        switch (call.method) {
          case 'accessibilitySettingsSnapshot':
            return _snapshot();
          case 'accessibilitySettingsMemoryUpdate':
            changes.add(call.arguments);
            recording = false;
          case 'accessibilitySettingsMemorySnapshot':
            break;
          case 'accessibilitySettingsMemoryDetail':
            expect(call.arguments, {'id': 'row-1'});
            return {
              'id': 'row-1',
              'title': 'Saved task',
              'intent': 'Task intent',
            };
          default:
            throw StateError(call.method);
        }
        if (offline) throw PlatformException(code: 'memory_offline');
        return {
          'recordEnabled': recording,
          'autoLearn': false,
          'total': 1,
          'pending': 0,
          'entries': [
            {
              'id': 'row-1',
              'title': 'Saved task',
              'pkg': 'app.example',
              'steps': 3,
            },
          ],
        };
      });

      await _tap(tester, 'memory');
      expect(find.text('任务记忆暂不可用'), findsOneWidget);
      expect(_control('memory-record'), findsNothing);
      offline = false;
      await _tap(tester, 'refresh-memory');
      await _tap(tester, 'memory-record');
      expect(changes.single, {'recordEnabled': false});
      expect(
        tester.widget<SwitchListTile>(_control('memory-record')).value,
        isFalse,
      );
      await _tap(tester, 'memory-entry-row-1');
      expect(find.text('Task intent'), findsOneWidget);
    },
  );

  testWidgets('voice saves explicit changes without resending a stored key', (
    tester,
  ) async {
    final writes = <Object?>[];
    var mode = 'local';
    await _pump(tester, (call) async {
      switch (call.method) {
        case 'accessibilitySettingsSnapshot':
          return _snapshot();
        case 'accessibilitySettingsVoiceUpdate':
          writes.add(call.arguments);
          mode = 'cloud';
        case 'accessibilitySettingsVoiceSnapshot':
          break;
        default:
          throw StateError(call.method);
      }
      return {
        'mode': mode,
        'cloudEndpoint': 'https://example.invalid/asr',
        'cloudModel': 'asr-model',
        'cloudKeyConfigured': true,
        'pluginInstalled': false,
        'ttsEnabled': false,
        'ttsVoice': 'voice-1',
        'ttsRate': '+0%',
        'voices': [
          {'id': 'voice-1', 'label': 'Voice 1'},
        ],
      };
    });

    await _tap(tester, 'voice');
    await _tap(tester, 'voice-cloud');
    expect(writes, isEmpty);
    final key = tester.widget<TextField>(_control('voice-api-key'));
    expect(key.obscureText, isTrue);
    expect(key.controller?.text, isEmpty);
    await _tap(tester, 'voice-save');
    expect(writes.single, containsPair('mode', 'cloud'));
    expect(writes.single, isNot(contains('cloudApiKey')));
  });

  testWidgets('voice companion actions follow the package status on return', (
    tester,
  ) async {
    final actions = <Object?>[];
    var status = 'missing';
    await _pump(tester, (call) async {
      return switch (call.method) {
        'accessibilitySettingsSnapshot' => _snapshot(),
        'accessibilitySettingsVoiceSnapshot' => {
          'mode': 'local',
          'pluginStatus': status,
          'pluginInstalled': status != 'missing',
          'ttsRate': '+0%',
        },
        'accessibilitySettingsVoiceCompanion' => () {
          actions.add(call.arguments);
          return true;
        }(),
        _ => throw StateError(call.method),
      };
    });
    await _tap(tester, 'voice');
    await _tap(tester, 'voice-companion');
    expect(actions, [
      {'action': 'release'},
    ]);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    status = 'ready';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await _tap(tester, 'voice-companion');
    await _tap(tester, 'voice-companion-check');
    expect(actions, [
      {'action': 'release'},
      {'action': 'configure'},
      {'action': 'check'},
    ]);
  });
}
