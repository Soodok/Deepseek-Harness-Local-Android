import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/model/settings_model.dart';
import 'package:dsh_native_chat/src/theme/display_scale.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_detail_pages.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');
const _toggle = ValueKey('remote-hub-toggle');

Map<String, Object> _hub({
  bool enabled = true,
  bool running = true,
  bool pending = false,
  bool blocked = false,
}) => {
  'enabled': enabled,
  'installed': true,
  'running': running,
  'pending': pending,
  'blocked': blocked,
  'lan': false,
  'port': 8443,
  'version': '0.5.5',
  'devices': 2,
};

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  DshDisplaySize size = DshDisplaySize.compact,
}) async {
  tester.view.physicalSize = const Size(432, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    DshDisplayScope(
      size: size,
      child: MaterialApp(
        theme: DshTheme.light(displayFactor: size.factor),
        builder: (context, child) =>
            DshDisplayCanvas(child: child ?? const SizedBox.shrink()),
        home: page,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets('without a native host the page claims no connection', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          return null;
        });
    await _pump(tester, const ConnectionsPage());
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('connections-native')), findsOneWidget);
    expect(find.text('手动 SSH'), findsOneWidget);
    expect(find.text('Windows 主机'), findsNothing);
    expect(find.text('Linux 主机'), findsNothing);
    expect(find.textContaining('无法读取 Remote Hub'), findsOneWidget);
    expect(find.byKey(_toggle), findsNothing);
    expect(find.byKey(const ValueKey('connections-status')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('connections-status')),
        matching: find.textContaining('未检测到'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('已连接'), findsNothing);
    expect(
      calls.map((call) => call.method),
      unorderedEquals([
        'engineInfo',
        'connectionSettingsRemoteHubStatus',
        'connectionSettingsStatus',
      ]),
    );
  });

  testWidgets('an observed Host names its runtime instead of a fake peer', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method != 'engineInfo') return true;
          return {
            'webUrl': 'http://127.0.0.1:7060',
            'state': 'Healthy',
            'available': true,
            'runtimeMode': 'linux',
            'runtimeResolved': true,
            'distro': 'alpine',
          };
        });
    await _pump(tester, const ConnectionsPage());
    expect(tester.takeException(), isNull);
    expect(find.textContaining('DSH Alpine'), findsWidgets);
    expect(find.textContaining('未连接任何 SSH 主机'), findsNothing);
    expect(find.textContaining('已连接 1'), findsNothing);
  });

  testWidgets('SSH settings open the shared native form and return', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          return call.method == 'engineInfo' ? null : true;
        });
    await _pump(tester, const ConnectionsPage());
    await _tap(tester, find.text('手动 SSH'));
    expect(find.widgetWithText(AppBar, '手动 SSH'), findsOneWidget);
    expect(find.byKey(const ValueKey('ssh-host')), findsOneWidget);
    expect(find.byKey(const ValueKey('ssh-fingerprint')), findsOneWidget);
    expect(find.byKey(const ValueKey('ssh-connect')), findsOneWidget);
    expect(find.textContaining('已连接'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connections-status')), findsOneWidget);
    expect(
      calls.map((call) => call.method),
      unorderedEquals([
        'engineInfo',
        'connectionSettingsRemoteHubStatus',
        'connectionSettingsStatus',
      ]),
    );
  });

  test(
    'the destination names the connection work, not the engine internals',
    () {
      expect(SettingsDestination.connections.title, '连接与远程');
      expect(SettingsDestination.connections.subtitle, contains('Remote Hub'));
    },
  );

  testWidgets('Remote Hub asks before restarting and trusts the reply', (
    tester,
  ) async {
    final writes = <Object?>[];
    var ready = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          switch (call.method) {
            case 'connectionSettingsRemoteHubStatus':
              return ready ? _hub() : _hub(enabled: false, running: false);
            case 'connectionSettingsRemoteHubSet':
              writes.add(call.arguments);
              return _hub(running: false, pending: true);
            default:
              return null;
          }
        });
    await _pump(tester, const ConnectionsPage());
    final toggle = find.byKey(_toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await _tap(tester, toggle);
    expect(find.textContaining('中断'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(writes, isEmpty);
    await _tap(tester, toggle);
    await _tap(tester, find.text('确认重启'));
    expect(writes, [
      {'enabled': true},
    ]);
    expect(find.textContaining('等待重启'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggle).onChanged, isNotNull);
    expect(find.byKey(const ValueKey('remote-hub-devices')), findsNothing);
    ready = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-hub-devices')), findsOneWidget);
    expect(writes, hasLength(1));
  });

  testWidgets('Hub routes only the requested Web page or local setup', (
    tester,
  ) async {
    final actions = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') return _hub();
          if (!call.method.startsWith('connectionSettingsRemoteHub'))
            return null;
          actions.add(call);
          return call.arguments?['page'] != 'account';
        });
    await _pump(tester, const ConnectionsPage());
    expect(find.textContaining('仅本机'), findsOneWidget);
    expect(find.textContaining('8443'), findsOneWidget);
    expect(find.textContaining('已连接'), findsNothing);
    for (final target in ['setup', 'devices', 'account']) {
      await _tap(tester, find.byKey(ValueKey('remote-hub-$target')));
    }
    expect(actions.map((call) => call.method), [
      'connectionSettingsRemoteHubSetup',
      'connectionSettingsRemoteHubOpen',
      'connectionSettingsRemoteHubOpen',
    ]);
    expect(actions.map((call) => call.arguments), [
      null,
      {'page': 'devices'},
      {'page': 'account'},
    ]);
    expect(find.textContaining('未能打开'), findsOneWidget);
  });

  testWidgets('a blocked Hub cannot masquerade as a running one', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') {
            return _hub(blocked: true);
          }
          return null;
        });
    await _pump(tester, const ConnectionsPage());
    expect(find.textContaining('受限'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-hub-devices')), findsNothing);
    expect(find.byKey(const ValueKey('remote-hub-account')), findsNothing);
  });

  testWidgets('host guide uses the live guard port and opens the local tools', (
    tester,
  ) async {
    final actions = <MethodCall>[];
    var lan = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') {
            return {..._hub(), 'port': 8544, 'lan': lan};
          }
          if (call.method == 'engineInfo' ||
              call.method == 'connectionSettingsStatus') {
            return null;
          }
          actions.add(call);
          return true;
        });
    await _pump(tester, const ConnectionsPage());
    await _tap(tester, find.text('让其他设备连接本机'));
    expect(find.widgetWithText(AppBar, '让其他设备连接本机'), findsOneWidget);
    expect(find.textContaining('仅本机'), findsWidgets);
    expect(find.textContaining('8443'), findsNothing);
    expect(actions, isEmpty);
    for (final target in ['setup', 'account', 'devices']) {
      await _tap(tester, find.byKey(ValueKey('remote-hub-$target')));
    }
    expect(actions.map((call) => call.arguments), [
      null,
      {'page': 'account'},
      {'page': 'devices'},
    ]);
    await _tap(tester, find.text('Cloudflare Tunnel'));
    expect(find.textContaining('http://127.0.0.1:8544'), findsOneWidget);
    expect(find.textContaining('公网域名'), findsWidgets);
    expect(find.textContaining('WebUI'), findsWidgets);
    expect(find.textContaining('cloudflared'), findsWidgets);
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Cloudflare 官方教程'));
    expect(actions.last.method, 'openResource');
    expect(
      Uri.parse(actions.last.arguments['uri']).host,
      'developers.cloudflare.com',
    );
    lan = true;
    await tester.drag(find.byType(ListView), const Offset(0, 1200));
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('刷新 Remote Hub 状态'));
    expect(find.textContaining('局域网端口 8544'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('局域网端口 8544'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('applying host config restarts only after confirmation', (
    tester,
  ) async {
    final writes = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') return _hub();
          if (call.method == 'connectionSettingsRemoteHubSet') {
            writes.add(call.arguments);
            return _hub(running: false, pending: true);
          }
          return null;
        });
    await _pump(tester, const ConnectionsPage());
    await _tap(tester, find.text('让其他设备连接本机'));
    await _tap(tester, find.text('重启本机引擎'));
    await _tap(tester, find.text('取消'));
    expect(writes, isEmpty);
    await _tap(tester, find.text('重启本机引擎'));
    await _tap(tester, find.text('确认重启'));
    expect(writes, [
      {'enabled': true},
    ]);
    expect(find.textContaining('等待重启'), findsOneWidget);
    expect(find.text('重启本机引擎'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('host guide when off does not start or advertise a listener', (
    tester,
  ) async {
    final writes = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') {
            return _hub(enabled: false, running: false);
          }
          if (call.method == 'connectionSettingsRemoteHubSet') {
            writes.add(call.arguments);
          }
          return null;
        });
    await _pump(tester, const ConnectionsPage(), size: DshDisplaySize.relaxed);
    await _tap(tester, find.text('让其他设备连接本机'));
    expect(find.byKey(const ValueKey('remote-hub-devices')), findsNothing);
    await _tap(tester, find.text('Cloudflare Tunnel'));
    expect(find.textContaining('8443'), findsNothing);
    expect(find.textContaining('https://hub.example.com'), findsOneWidget);
    await _tap(tester, find.byKey(_toggle));
    await _tap(tester, find.text('取消'));
    expect(writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('engine recovers after Hub is already disabled', (tester) async {
    var stopping = false;
    var ready = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          switch (call.method) {
            case 'connectionSettingsRemoteHubSet':
              stopping = true;
              ready = false;
              return _hub(enabled: false, running: false, pending: true);
            case 'connectionSettingsRemoteHubStatus':
              return _hub(enabled: !stopping, running: !stopping);
            case 'engineInfo':
              return {
                'runtimeResolved': true,
                'runtimeMode': 'native',
                'state': ready ? 'Healthy' : 'Starting',
              };
            default:
              return null;
          }
        });
    await _pump(tester, const ConnectionsPage());
    await _tap(tester, find.byKey(_toggle));
    await _tap(tester, find.text('确认重启'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('宿主状态：启动中'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byKey(_toggle)).value, isFalse);
    ready = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('宿主状态：运行中'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-hub-devices')), findsNothing);
  });

  testWidgets('a failed stop clears stale actions until a fresh read', (
    tester,
  ) async {
    var stopping = false;
    final writes = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'connectionSettingsRemoteHubStatus') {
            return _hub(enabled: !stopping, running: true);
          }
          if (call.method == 'connectionSettingsRemoteHubSet') {
            writes.add(call.arguments);
            stopping = true;
            throw PlatformException(code: 'restart_failed');
          }
          return null;
        });
    await _pump(tester, const ConnectionsPage());
    final devices = find.byKey(const ValueKey('remote-hub-devices'));
    expect(devices, findsOneWidget);
    await _tap(tester, find.byKey(_toggle));
    expect(writes, isEmpty);
    await _tap(tester, find.text('确认重启'));
    expect(writes, [
      {'enabled': false},
    ]);
    expect(devices, findsNothing);
    expect(find.textContaining('无法确认'), findsOneWidget);
    await _tap(tester, find.byTooltip('刷新 Remote Hub 状态'));
    expect(find.textContaining('服务仍在运行'), findsOneWidget);
    expect(devices, findsNothing);
    stopping = false;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(devices, findsOneWidget);
  });

  testWidgets(
    'a missing plugin shows setup and keeps LAN and pairing distinct',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            if (call.method == 'connectionSettingsRemoteHubStatus') {
              return {..._hub(running: false), 'installed': false};
            }
            if (call.method == 'connectionSettingsStatus') {
              return {
                'lanEnabled': false,
                'lanRunning': false,
                'remoteEnabled': true,
                'remoteRunning': true,
                'maxPairs': 4,
                'pairs': [
                  {'id': '1', 'name': '我的电脑'},
                ],
              };
            }
            return null;
          });
      await _pump(
        tester,
        const ConnectionsPage(),
        size: DshDisplaySize.relaxed,
      );
      expect(find.textContaining('尚未安装'), findsOneWidget);
      expect(find.byKey(const ValueKey('remote-hub-devices')), findsNothing);
      expect(find.byKey(const ValueKey('remote-hub-setup')), findsOneWidget);
      expect(find.text('我的电脑'), findsOneWidget);
      expect(find.text('局域网访问 WebUI'), findsOneWidget);
      expect(find.text('配对设备'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
