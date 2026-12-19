import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/settings/pet_settings_pages.dart';
import 'package:dsh_native_chat/src/ui/settings/store_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.hitTestable().evaluate().isEmpty &&
      find.byType(Scrollable).evaluate().length == 1) {
    await tester.scrollUntilVisible(target.hitTestable(), 150, maxScrolls: 12);
  }
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Map<String, Object?> state;
  late Map<String, Object?> packTask;
  late Object? Function(MethodCall) onCall;

  Iterable<Object?> arguments(String method) => calls
      .where((call) => call.method == method)
      .map((call) => call.arguments);

  setUp(() {
    calls = [];
    state = {
      'enabled': false,
      'running': false,
      'engineRunning': true,
      'permission': true,
      'bridge': 'ready',
      'packReady': true,
      'sizeDp': 150,
      'sizes': [120, 150, 180],
      'soundEnabled': true,
      'linesCount': 3,
      'indexUrl': 'https://example.test/index.json',
    };
    packTask = {};
    onCall = (call) => switch (call.method) {
      'petSettingsSnapshot' => {...state, 'task': packTask},
      'petListPacks' => [
        {
          'id': 'test-pack',
          'name': 'Test Pet',
          'current': true,
          'animations': 21,
          'bytes': 1000000,
          'installedAt': 1795833908639,
        },
      ],
      'petListLines' => [
        {'id': 'boot', 'title': '开机', 'count': 3, 'customized': true},
      ],
      'petReadLines' ||
      'petSaveLines' ||
      'petResetLines' => {'text': '原始台词', 'customized': true},
      _ => true,
    };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return onCall(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  Future<void> open(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: brightness == Brightness.light
            ? DshTheme.light()
            : DshTheme.dark(),
        home: const PetSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'status shows overlay permission as the next action before enabling',
    (tester) async {
      state['permission'] = false;
      await open(tester);
      expect(find.text('需要悬浮窗权限'), findsOneWidget);
      expect(_key('pet-enabled'), findsNothing);
      expect(arguments('petSetEnabled'), isEmpty);
      expect(arguments('petOpenOverlayPermission'), isEmpty);
      await _tap(tester, find.text('前往授权'));
      expect(arguments('petOpenOverlayPermission'), [null]);
      expect(arguments('petSetEnabled'), isEmpty);
    },
  );

  testWidgets('size and sound changes use the persisted host values', (
    tester,
  ) async {
    final handler = onCall;
    onCall = (call) {
      if (call.method == 'petSetSize') state['sizeDp'] = 180;
      if (call.method == 'petSetSound') state['soundEnabled'] = false;
      return handler(call);
    };
    await open(tester, brightness: Brightness.dark);
    await _tap(tester, _key('pet-size'));
    // 180 dp is shown as 120% of the default size.
    await _tap(tester, find.text('120%'));
    expect(arguments('petSetSize'), [
      {'sizeDp': 180},
    ]);
    expect(find.text('120%'), findsOneWidget);
    await _tap(tester, _key('pet-sound'));
    expect(arguments('petSetSound'), [
      {'enabled': false},
    ]);
    expect(tester.widget<SwitchListTile>(_key('pet-sound')).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing bridge opens Flutter plugin settings', (tester) async {
    state['bridge'] = 'missing';
    await open(tester);
    expect(find.text('桌宠桥插件未就绪'), findsOneWidget);
    await _tap(tester, find.text('打开插件商店'));
    expect(
      tester
          .widget<PluginSettingsPage>(find.byType(PluginSettingsPage))
          .initialSearch,
      'dsh-pet-bridge',
    );
    expect(arguments('petSetEnabled'), isEmpty);
    expect(arguments('petOpenPluginStore'), isEmpty);
  });

  testWidgets('disabled bridge offers the required engine restart', (
    tester,
  ) async {
    state['bridge'] = 'disabled';
    await open(tester);
    expect(find.text('需要重启引擎'), findsOneWidget);
    await _tap(tester, find.text('重启引擎'));
    expect(find.text('重启会中断当前引擎任务。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(arguments('petRestartEngine'), isEmpty);
  });

  testWidgets('deleting a pack requires identifying it and confirming', (
    tester,
  ) async {
    await open(tester);
    await _tap(tester, _key('pet-installed-packs'));
    await _tap(tester, _key('pet-delete-test-pack'));
    expect(find.textContaining('Test Pet'), findsWidgets);
    expect(arguments('petDeletePack'), isEmpty);
    await _tap(tester, find.text('取消'));
    expect(arguments('petDeletePack'), isEmpty);
    await _tap(tester, _key('pet-delete-test-pack'));
    await _tap(tester, find.text('删除'));
    expect(arguments('petDeletePack'), [
      {'id': 'test-pack', 'installedAt': 1795833908639, 'confirmed': true},
    ]);
  });

  testWidgets('download progress and cancellation use the running host task', (
    tester,
  ) async {
    final handler = onCall;
    onCall = (call) {
      if (call.method == 'petFetchPacks') {
        return [
          {'id': 'remote', 'name': 'Remote Pet', 'size': 1024},
        ];
      }
      if (call.method == 'petDownloadPack') {
        packTask = {
          'phase': 'downloading',
          'name': 'Remote Pet',
          'percent': 38,
        };
      }
      if (call.method == 'petCancelDownload') {
        packTask = {'phase': 'cancelled', 'name': 'Remote Pet'};
      }
      return handler(call);
    };
    await open(tester);
    await _tap(tester, _key('pet-download-packs'));
    await _tap(tester, _key('pet-download-remote'));
    expect(arguments('petDownloadPack'), [
      {'id': 'remote'},
    ]);
    expect(find.textContaining('38%'), findsOneWidget);
    await _tap(tester, _key('pet-cancel-download'));
    expect(arguments('petCancelDownload'), [null]);
    expect(find.textContaining('已取消'), findsOneWidget);
  });

  testWidgets('lines editor saves a category and confirms resetting it', (
    tester,
  ) async {
    await open(tester);
    await _tap(tester, _key('pet-lines'));
    expect(find.text('台词库'), findsOneWidget);
    await _tap(tester, _key('pet-lines-boot'));
    expect(arguments('petReadLines'), [
      {'id': 'boot'},
    ]);
    final input = _key('pet-lines-text');
    expect(tester.widget<TextField>(input).controller?.text, '原始台词');
    await tester.enterText(input, '第一句\n第二句');
    await _tap(tester, _key('pet-save-lines'));
    expect(arguments('petSaveLines'), [
      {'id': 'boot', 'text': '第一句\n第二句'},
    ]);
    await _tap(tester, _key('pet-reset-lines'));
    expect(arguments('petResetLines'), isEmpty);
    await _tap(tester, find.text('恢复'));
    expect(arguments('petResetLines'), [
      {'id': 'boot', 'confirmed': true},
    ]);
  });

  testWidgets(
    'lines import requires consent and export reports picker cancel',
    (tester) async {
      final handler = onCall;
      onCall = (call) {
        if (call.method == 'petImportLines' ||
            call.method == 'petExportLines') {
          return null;
        }
        return handler(call);
      };
      await open(tester);
      await _tap(tester, _key('pet-lines'));
      await _tap(tester, _key('pet-import-lines'));
      expect(arguments('petImportLines'), isEmpty);
      await _tap(tester, find.text('继续导入'));
      expect(arguments('petImportLines'), [
        {'confirmed': true},
      ]);
      await _tap(tester, _key('pet-export-lines'));
      expect(arguments('petExportLines'), [null]);
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets('unavailable state offers retry without writing settings', (
    tester,
  ) async {
    final handler = onCall;
    onCall = (_) => throw MissingPluginException();
    await open(tester);
    expect(_key('pet-enabled'), findsNothing);
    onCall = handler;
    await _tap(tester, find.text('重试'));
    expect(_key('pet-enabled'), findsOneWidget);
    expect(calls.map((call) => call.method).toSet(), {
      'petSettingsSnapshot',
      'petListPacks',
    });
  });
}
