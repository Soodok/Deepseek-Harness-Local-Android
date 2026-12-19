import 'dart:async';

import 'package:dsh_native_chat/src/ui/settings/diagnostics_overview_page.dart';
import 'package:dsh_native_chat/src/ui/settings/maintenance_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late FutureOr<Object?> Function(MethodCall) respond;

  setUp(() {
    calls.clear();
    respond = (call) => throw MissingPluginException(call.method);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return respond(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester, String label) async {
    await tester.pumpWidget(const MaterialApp(home: DiagnosticsOverviewPage()));
    expect(calls, isEmpty);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('health check shows warnings and can retry a channel failure', (
    tester,
  ) async {
    var checks = 0;
    respond = (call) {
      if (call.method != 'diagnosticOverviewHealthCheck' || ++checks == 1) {
        throw PlatformException(code: 'diagnostic_overview_failed');
      }
      return {
        'issues': 1,
        'fixed': 0,
        'items': [
          {
            'id': 'storage.allfiles',
            'title': 'All files access',
            'status': 'warn',
            'detail': 'not granted',
          },
        ],
      };
    };
    await open(tester, '健康体检');
    expect(find.text('体检未完成'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('发现 1 项问题'), findsOneWidget);
    expect(find.text('所有文件访问权限'), findsOneWidget);
    expect(find.text('警告'), findsOneWidget);
    expect(find.text('not granted'), findsOneWidget);
    expect(checks, 2);
  });

  testWidgets('missing results do not look like a passed health check', (tester) async {
    respond = (_) => {'items': [], 'issues': 0};
    await open(tester, '健康体检');
    expect(find.text('未发现问题'), findsNothing);
    expect(find.text('体检未完成'), findsOneWidget);
  });

  testWidgets('plugin warning is separate from engine availability', (tester) async {
    respond = (_) => {
      'issues': 0,
      'items': [
        {'id': 'plugins.live', 'status': 'warn', 'detail': 'example-plugin'},
      ],
      'engineState': 'Degraded',
    };
    await open(tester, '健康体检');
    expect(find.text('发现 1 项问题'), findsOneWidget);
    expect(find.text('引擎运行中，部分插件异常'), findsOneWidget);
    expect(find.text('example-plugin'), findsOneWidget);
  });

  testWidgets('a stopped engine is not a clean bill of health', (tester) async {
    respond = (_) => {
      'engineState': 'Stopped',
      'items': [
        {'id': 'plugins.live', 'status': 'unverified'},
      ],
    };
    await open(tester, '健康体检');
    expect(find.text('体检未完成'), findsOneWidget);
    expect(find.text('本机引擎已停止'), findsOneWidget);
    expect(find.text('未验证'), findsOneWidget);
    expect(find.text('未发现问题'), findsNothing);
  });

  testWidgets('Linux download is opt-in and recheck exposes remaining issues', (tester) async {
    respond = (_) => {
      'restartRequested': true,
      'verified': false,
      'afterIssues': 0,
      'after': {
        'items': [
          {'id': 'linux.node', 'status': 'warn', 'detail': 'Node 22'},
          {'id': 'plugins.live', 'status': 'unverified'},
        ],
      },
    };
    await open(tester, '一键修复');
    await tester.tap(find.text('开始修复'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许联网修复 Linux 依赖'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认修复'));
    await tester.pumpAndSettle();
    expect(calls.single.arguments, {'confirm': true, 'repairLinux': true});
    expect(find.textContaining('修复后 0 项问题'), findsNothing);
    expect(find.textContaining('复检未完成'), findsOneWidget);
    expect(find.text('Node 22'), findsOneWidget);
  });

  testWidgets('a completed restart uses the final report, not the request', (tester) async {
    respond = (_) => {
      'restartRequested': true,
      'verified': true,
      'after': {
        'engineState': 'Healthy',
        'verified': true,
        'items': [{'id': 'plugins.live', 'status': 'ok'}],
      },
    };
    await open(tester, '一键修复');
    await tester.tap(find.text('开始修复'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认修复'));
    await tester.pumpAndSettle();
    expect(find.textContaining('正在重启'), findsNothing);
    expect(find.text('引擎运行正常'), findsOneWidget);
  });

  testWidgets('startup preserves step order and shows failure and log detail', (
    tester,
  ) async {
    respond = (call) => switch (call.method) {
      'diagnosticOverviewStartup' => {
        'stage': 'failed',
        'startedAt': 1795800000000,
        'elapsedMs': 920,
        'failure': 'engine exited',
        'steps': [
          {'key': 'spawn', 'durationMs': 100, 'atMs': 200},
          {'key': 'health-poll', 'durationMs': 720, 'atMs': 920},
        ],
        'logTail': 'retained boot trace',
      },
      _ => throw MissingPluginException(call.method),
    };
    await open(tester, '启动详情');
    expect(find.text('启动失败'), findsOneWidget);
    expect(find.text('engine exited'), findsOneWidget);
    expect(find.textContaining('累计 920 ms'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('启动引擎')).dy,
      lessThan(tester.getTopLeft(find.text('等待引擎就绪')).dy),
    );
    await tester.ensureVisible(find.text('启动日志片段'));
    await tester.tap(find.text('启动日志片段'));
    await tester.pumpAndSettle();
    expect(find.text('retained boot trace'), findsOneWidget);
  });

  testWidgets('startup has an empty state and can refresh an active attempt', (
    tester,
  ) async {
    var reads = 0;
    respond = (_) => ++reads == 1
        ? {'stage': 'idle', 'startedAt': 0, 'steps': [], 'logTail': ''}
        : {
            'stage': 'extracting',
            'startedAt': 1795800000000,
            'running': true,
            'currentStep': 'runtime-install',
            'installFraction': 0.5,
            'elapsedMs': 4000,
            'steps': [],
          };
    await open(tester, '启动详情');
    expect(find.text('暂无启动记录'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新启动详情'));
    await tester.pump();
    expect(find.text('正在解压运行时'), findsOneWidget);
    expect(find.text('准备运行时'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(calls.map((call) => call.method), [
      'diagnosticOverviewStartup',
      'diagnosticOverviewStartup',
    ]);
  });

  testWidgets(
    'repair requires confirmation, reports each outcome and offers an explicit restart',
    (tester) async {
      final repair = Completer<Object?>();
      var restarts = 0;
      respond = (call) => switch (call.method) {
        'diagnosticOverviewRepair' => repair.future,
        'diagnosticOverviewRestart' => ++restarts > 1,
        _ => throw MissingPluginException(call.method),
      };
      await open(tester, '一键修复');
      await tester.tap(find.text('开始修复'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      await tester.tap(find.text('开始修复'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认修复'));
      await tester.pump();
      expect(calls.single.method, 'diagnosticOverviewRepair');
      expect(calls.single.arguments, {'confirm': true});
      expect(find.text('正在修复'), findsOneWidget);
      expect(find.text('重启引擎'), findsNothing);
      repair.complete({
        'fixed': 1,
        'clean': 1,
        'skipped': 1,
        'failed': 1,
        'beforeIssues': 2,
        'afterIssues': 1,
        'engineStopped': true,
        'restartNeeded': true,
        'steps': [
          {'id': 'ownership', 'status': 'fixed', 'detail': 'restored'},
          {'id': 'logs', 'status': 'clean'},
          {'id': 'pnpm', 'status': 'skipped'},
          {'id': 'extensions', 'status': 'failed', 'detail': 'repair failed'},
        ],
      });
      await tester.pumpAndSettle();
      expect(find.text('修复前 2 项问题 · 修复后 1 项问题'), findsOneWidget);
      expect(find.text('已修复 1 项 · 正常 1 项 · 跳过 1 项 · 失败 1 项'), findsOneWidget);
      expect(find.text('文件属主与权限'), findsOneWidget);
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('repair failed'), findsOneWidget);
      expect(calls, hasLength(1));

      await tester.ensureVisible(find.text('重启引擎'));
      await tester.tap(find.text('重启引擎'));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'diagnosticOverviewRestart');
      expect(calls.last.arguments, {'confirm': true});
      expect(find.text('无法请求重启引擎，请重试'), findsOneWidget);

      await tester.tap(find.text('重启引擎'));
      await tester.pumpAndSettle();
      expect(find.text('已请求重启引擎'), findsOneWidget);
      expect(find.text('重启引擎'), findsNothing);
      expect(restarts, 2);
    },
  );

  for (final engineStopped in [false, true]) {
    testWidgets(
      'clean repair offers restart only if it stopped the engine ($engineStopped)',
      (tester) async {
        respond = (call) {
          expect(call.method, 'diagnosticOverviewRepair');
          return {
            'fixed': 0,
            'clean': 1,
            'skipped': 0,
            'failed': 0,
            'engineStopped': engineStopped,
            'restartNeeded': false,
            'steps': [],
          };
        };
        await open(tester, '一键修复');
        await tester.tap(find.text('开始修复'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认修复'));
        await tester.pumpAndSettle();
        expect(find.text('已修复 0 项 · 正常 1 项 · 跳过 0 项 · 失败 0 项'), findsOneWidget);
        expect(
          find.text('重启引擎'),
          engineStopped ? findsOneWidget : findsNothing,
        );
        expect(calls, hasLength(1));
      },
    );
  }

  testWidgets('log entry opens the existing Flutter log page and its channel', (
    tester,
  ) async {
    respond = (call) => switch (call.method) {
      'diagnosticsLog' => {'text': 'original engine log', 'size': 19},
      _ => throw MissingPluginException(call.method),
    };
    await open(tester, '查看日志');
    expect(find.byType(DiagnosticsSettingsPage), findsOneWidget);
    expect(find.text('original engine log'), findsOneWidget);
    expect(calls.first.arguments, {'id': 'engine'});
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
