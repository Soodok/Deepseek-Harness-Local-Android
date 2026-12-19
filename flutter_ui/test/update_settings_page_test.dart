import 'package:dsh_native_chat/src/ui/settings/update_settings_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Map<String, Object?> app;
  late Map<String, Object?> runtime;
  late Map<String, Object?> preferences;
  late bool metered;
  late bool busy;
  late String downloadResult;
  late bool snapshotFails;

  const appOnly = {
    'versionCode': 160,
    'versionName': '1.6.0',
    'packageMode': 'noruntime',
    'sizeMb': 32,
  };
  const full = {
    'versionCode': 160,
    'versionName': '1.6.0',
    'packageMode': 'full',
    'sizeMb': 220,
    'runtimeVersion': 'engine-2',
    'runtimePrepare': true,
  };

  Iterable<MethodCall> actions() =>
      calls.where((call) => call.method != 'updateSnapshot');

  setUp(() {
    calls.clear();
    app = {'phase': 'idle', 'versionName': '1.5.0', 'versionCode': 150};
    runtime = {'phase': 'idle', 'installedVersion': 'engine-1'};
    preferences = {
      'autoCheck': true,
      'wifiOnly': true,
      'proxyFallback': true,
      'packageStrategy': 'auto',
      'ignoredVersionCode': 0,
    };
    metered = false;
    busy = false;
    downloadResult = 'ok';
    snapshotFails = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'updateSnapshot':
          if (snapshotFails) throw PlatformException(code: 'update_error');
          return {
            'app': app,
            'runtime': runtime,
            'preferences': preferences,
            'busy': busy,
            'requiresMeteredConsent': metered,
          };
        case 'updateCheck':
          app['phase'] = 'needs_choice';
          app['info'] = full;
          app['choices'] = [appOnly, full];
          return 'ok';
        case 'updateDownload':
          if (downloadResult != 'ok') return downloadResult;
          app['phase'] = 'downloading';
          app['progress'] = 37;
          busy = true;
          return 'ok';
        case 'updateInstall':
          return 'permissionRequired';
        case 'updateDeleteApk':
          app.remove('downloadedVersionCode');
          app['phase'] = 'available';
          return 'ok';
        case 'updateRuntime':
          runtime['phase'] = 'extracting';
          runtime['progress'] = 64;
          busy = true;
          return 'ok';
        case 'updateSetPreference':
          final args = call.arguments as Map<Object?, Object?>;
          preferences[args['key']! as String] = args['value'];
          return 'ok';
        case 'updateClearIgnored':
          preferences['ignoredVersionCode'] = 0;
          return 'ok';
        default:
          throw PlatformException(code: 'unexpected_method');
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester, {double height = 900}) async {
    await tester.binding.setSurfaceSize(Size(390, height));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: UpdateSettingsPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('manual check remains available with a cached update', (tester) async {
    app['phase'] = 'available';
    app['info'] = full;
    preferences['autoCheck'] = false;
    await open(tester);
    await tester.tap(find.byTooltip('重新检查应用更新'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateCheck');
  });

  testWidgets('manual check exposes both native package choices', (
    tester,
  ) async {
    await open(tester);
    expect(find.textContaining('1.5.0'), findsOneWidget);
    await tester.tap(find.text('检查应用更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('32 MB'), findsOneWidget);
    expect(find.textContaining('220 MB'), findsOneWidget);
    await tester.tap(find.text('仅下载应用'));
    await tester.pumpAndSettle();
    expect(actions().map((call) => call.method), [
      'updateCheck',
      'updateDownload',
    ]);
    expect(actions().last.arguments, {
      'versionCode': 160,
      'packageMode': 'noruntime',
      'allowMetered': false,
    });
    expect(find.textContaining('37%'), findsOneWidget);
  });

  testWidgets('metered download runs only after explicit confirmation', (
    tester,
  ) async {
    app['phase'] = 'available';
    app['info'] = appOnly;
    metered = true;
    await open(tester);
    await tester.tap(find.text('下载安装包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(actions(), isEmpty);
    await tester.tap(find.text('下载安装包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续下载'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateDownload');
    expect(actions().single.arguments['allowMetered'], isTrue);
  });

  testWidgets('network change during download request requires new consent', (
    tester,
  ) async {
    app['phase'] = 'available';
    app['info'] = appOnly;
    downloadResult = 'confirmMetered';
    await open(tester);
    await tester.tap(find.text('下载安装包'));
    await tester.pumpAndSettle();
    expect(find.text('继续下载'), findsOneWidget);
    expect(actions().single.arguments['allowMetered'], isFalse);
    downloadResult = 'ok';
    await tester.tap(find.text('继续下载'));
    await tester.pumpAndSettle();
    expect(actions().last.arguments['allowMetered'], isTrue);
    expect(find.textContaining('37%'), findsOneWidget);
  });

  testWidgets('install and delete target the downloaded version', (
    tester,
  ) async {
    app['phase'] = 'downloaded';
    app['info'] = full;
    app['downloadedVersionCode'] = 160;
    await open(tester);
    await tester.tap(find.text('安装更新'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateInstall');
    expect(actions().single.arguments, {'versionCode': 160});
    expect(find.textContaining('安装未知应用'), findsOneWidget);

    await tester.tap(find.text('删除安装包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();
    expect(actions().last.method, 'updateDeleteApk');
    expect(actions().last.arguments, {'versionCode': 160});
    expect(find.text('安装更新'), findsNothing);
    expect(find.text('下载安装包'), findsOneWidget);
  });

  testWidgets('runtime update shows progress and blocks concurrent checks', (
    tester,
  ) async {
    await open(tester);
    expect(find.textContaining('engine-1'), findsOneWidget);
    await tester.tap(find.text('检查运行时更新'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateRuntime');
    expect(find.textContaining('64%'), findsOneWidget);
    final check = find.ancestor(
      of: find.text('检查应用更新'),
      matching: find.byType(OutlinedButton),
    );
    expect(tester.widget<OutlinedButton>(check).onPressed, isNull);
    runtime = {'phase': 'failed', 'error': '运行时不可用'};
    busy = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('运行时不可用'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(check).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    final reads = calls.length;
    await tester.pump(const Duration(seconds: 3));
    expect(calls, hasLength(reads));
  });

  testWidgets('metered auto-download preference commits only on confirmation', (
    tester,
  ) async {
    await open(tester);
    final wifi = find.widgetWithText(SwitchListTile, '仅在 Wi-Fi 下自动下载');
    await tester.ensureVisible(wifi);
    await tester.tap(wifi);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(actions(), isEmpty);
    expect(tester.widget<SwitchListTile>(wifi).value, isTrue);

    await tester.tap(wifi);
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许使用移动数据'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateSetPreference');
    expect(actions().single.arguments, {'key': 'wifiOnly', 'value': false});
    expect(tester.widget<SwitchListTile>(wifi).value, isFalse);
  });

  testWidgets('ignored version can be cleared without starting a check', (
    tester,
  ) async {
    preferences['ignoredVersionCode'] = 160;
    await open(tester, height: 1100);
    expect(find.text('160'), findsOneWidget);
    await tester.tap(find.byTooltip('清除忽略'));
    await tester.pumpAndSettle();
    expect(actions().single.method, 'updateClearIgnored');
    // Nothing is ignored any more, so the row (and its clear action) is gone.
    expect(find.text('已忽略的版本'), findsNothing);
  });

  testWidgets('an unavailable snapshot offers an in-page retry', (
    tester,
  ) async {
    snapshotFails = true;
    await open(tester);
    expect(find.text('无法读取升级状态'), findsOneWidget);
    snapshotFails = false;
    await tester.tap(find.text('重新读取'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1.5.0'), findsOneWidget);
    expect(actions(), isEmpty);
  });
}
