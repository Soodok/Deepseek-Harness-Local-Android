import 'dart:async';

import 'package:dsh_native_chat/src/ui/settings/connection_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<MethodCall> calls;
  late bool lanEnabled;
  late bool lanCodePending;
  late bool remoteEnabled;
  late bool paired;
  late int pairingSeconds;
  late Completer<Map<String, Object?>>? pendingPairingStatus;
  late String? savedProxy;

  Map<String, Object?> sharing() => {
    'lanEnabled': lanEnabled,
    'lanRunning': false,
    'lanAddresses': lanEnabled ? ['http://192.0.2.4:3090'] : [],
    'lanCodePending': lanCodePending,
    'remoteEnabled': remoteEnabled,
    'remoteRunning': remoteEnabled,
    'remoteAddresses': remoteEnabled ? ['http://192.0.2.4:3091'] : [],
    'maxPairs': 8,
    'pairs': paired
        ? [
            {'id': 'opaque-device-1', 'name': 'Office PC', 'pairedAt': 42},
          ]
        : [],
  };

  Map<String, Object?> pairing() => {
    'code': pairingSeconds > 0 ? '004221' : null,
    'remainingSeconds': pairingSeconds,
  };

  Map<String, Object?> proxy() => {
    'proxy': savedProxy ?? 'https://proxy.example/',
    'defaultProxy': 'https://proxy.example/',
    'isDefault': savedProxy == null,
  };

  setUp(() {
    calls = [];
    lanEnabled = false;
    lanCodePending = false;
    remoteEnabled = false;
    paired = false;
    pairingSeconds = 0;
    pendingPairingStatus = null;
    savedProxy = null;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      final args = call.arguments as Map?;
      switch (call.method) {
        case 'connectionSettingsStatus':
          return sharing();
        case 'connectionSettingsSetLan':
          lanEnabled = args!['enabled'] as bool;
          lanCodePending = lanEnabled;
          return sharing();
        case 'connectionSettingsTakeLanCode':
          if (!lanCodePending) return null;
          lanCodePending = false;
          return {'code': '102938', 'address': 'http://192.0.2.4:3090'};
        case 'connectionSettingsSetRemote':
          remoteEnabled = args!['enabled'] as bool;
          if (!remoteEnabled) paired = false;
          return sharing();
        case 'connectionSettingsOpenPairing':
          pairingSeconds = 2;
          return pairing();
        case 'connectionSettingsPairingStatus':
          if (pendingPairingStatus case final pending?) return pending.future;
          pairingSeconds = 0;
          return pairing();
        case 'connectionSettingsClosePairing':
          pairingSeconds = 0;
          return true;
        case 'connectionSettingsRevokePair':
        case 'connectionSettingsResetRemoteKey':
          paired = false;
          return sharing();
        case 'connectionSettingsProxy':
          return proxy();
        case 'connectionSettingsSetProxy':
          final raw = (args!['proxy'] as String).trim();
          if (raw == 'https://') {
            throw PlatformException(code: 'invalid_proxy');
          }
          savedProxy = raw.isEmpty ? '' : 'https://mirror.example';
          return proxy();
        case 'connectionSettingsResetProxy':
          savedProxy = null;
          return proxy();
      }
      throw MissingPluginException(call.method);
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  testWidgets('LAN enable requires consent and shows its code once', (
    tester,
  ) async {
    await _pumpSharing(tester);
    expect(calls.map((call) => call.method), ['connectionSettingsStatus']);
    await _tap(tester, find.byKey(const ValueKey('connection-settings-lan')));
    expect(find.textContaining('可信网络'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(calls, hasLength(1));

    await _tap(tester, find.byKey(const ValueKey('connection-settings-lan')));
    await _tap(tester, find.text('允许开启'));
    expect(calls[1].arguments, {'enabled': true, 'confirmed': true});
    expect(find.text('102938'), findsOneWidget);
    await _tap(tester, find.text('关闭'));
    expect(find.text('102938'), findsNothing);
    expect(find.text('已开启 · 监听未就绪'), findsOneWidget);

    await _tap(tester, find.byTooltip('刷新共享状态'));
    expect(
      calls.where((call) => call.method == 'connectionSettingsTakeLanCode'),
      hasLength(1),
    );
    await _tap(tester, find.byKey(const ValueKey('connection-settings-lan')));
    expect(calls.last.method, 'connectionSettingsSetLan');
    expect(calls.last.arguments, {'enabled': false});
    expect(find.text('http://192.0.2.4:3090'), findsNothing);
  });

  testWidgets('remote enable requires consent and off clears paired devices', (
    tester,
  ) async {
    await _pumpSharing(tester);
    final remote = find.byKey(const ValueKey('connection-settings-remote'));
    await _tap(tester, remote);
    expect(find.textContaining('相机'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(calls, hasLength(1));
    await _tap(tester, remote);
    await _tap(tester, find.text('允许开启'));
    expect(calls.last.arguments, {'enabled': true, 'confirmed': true});
    paired = true;
    await _tap(tester, find.byTooltip('刷新共享状态'));
    expect(find.text('Office PC'), findsOneWidget);

    await _tap(tester, remote);
    expect(calls.last.method, 'connectionSettingsSetRemote');
    expect(calls.last.arguments, {'enabled': false});
    expect(find.text('Office PC'), findsNothing);
  });

  testWidgets('pairing is explicit and clears the code when host ends it', (
    tester,
  ) async {
    remoteEnabled = true;
    await _pumpSharing(tester);
    expect(calls.map((call) => call.method), ['connectionSettingsStatus']);
    await _tap(tester, find.text('配对设备'));
    expect(find.text('004221'), findsOneWidget);
    expect(find.text('剩余 2 秒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'connectionSettingsPairingStatus');
    expect(find.text('004221'), findsNothing);
    expect(find.text('配对码已失效'), findsOneWidget);
    await _tap(tester, find.text('关闭'));
    expect(
      calls.map((call) => call.method),
      contains('connectionSettingsClosePairing'),
    );
  });

  testWidgets('a delayed host reply cannot restore an expired pairing code', (
    tester,
  ) async {
    remoteEnabled = true;
    final pending = pendingPairingStatus = Completer();
    await _pumpSharing(tester);
    await _tap(tester, find.text('配对设备'));
    await tester.pump(const Duration(seconds: 1));
    expect(calls.last.method, 'connectionSettingsPairingStatus');
    expect(find.text('004221'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('004221'), findsNothing);
    pending.complete({'code': '004221', 'remainingSeconds': 1});
    await tester.pumpAndSettle();
    expect(find.text('配对码已失效'), findsOneWidget);
    expect(find.text('004221'), findsNothing);
    await _tap(tester, find.text('关闭'));
  });

  testWidgets('leaving an active pairing dialog closes the native window', (
    tester,
  ) async {
    remoteEnabled = true;
    await _pumpSharing(tester);
    await _tap(tester, find.text('配对设备'));
    expect(find.text('004221'), findsOneWidget);
    await _tap(tester, find.text('关闭'));
    expect(pairingSeconds, 0);
    expect(
      calls.where((call) => call.method == 'connectionSettingsClosePairing'),
      hasLength(1),
    );
  });

  testWidgets('revoke confirms and sends only the opaque device ID', (
    tester,
  ) async {
    remoteEnabled = true;
    paired = true;
    await _pumpSharing(tester);
    await _tap(tester, find.byTooltip('撤销 Office PC'));
    await _tap(tester, find.text('取消'));
    expect(calls, hasLength(1));
    await _tap(tester, find.byTooltip('撤销 Office PC'));
    await _tap(tester, find.text('撤销'));
    expect(calls.last.method, 'connectionSettingsRevokePair');
    expect(calls.last.arguments, {'id': 'opaque-device-1', 'confirmed': true});
    expect(find.text('Office PC'), findsNothing);
  });

  testWidgets('resetting the remote key requires consent and clears devices', (
    tester,
  ) async {
    remoteEnabled = true;
    paired = true;
    await _pumpSharing(tester);
    await _tap(tester, find.text('重置密钥'));
    await _tap(tester, find.text('取消'));
    expect(calls, hasLength(1));
    await _tap(tester, find.text('重置密钥'));
    await _tap(tester, find.widgetWithText(FilledButton, '重置密钥'));
    expect(calls.last.method, 'connectionSettingsResetRemoteKey');
    expect(calls.last.arguments, {'confirmed': true});
    expect(find.text('Office PC'), findsNothing);
  });

  testWidgets('unavailable sharing status does not offer active controls', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(_channel, (_) async => null);
    await _pumpSharing(tester);
    expect(find.text('无法读取连接共享状态'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byTooltip('刷新共享状态'), findsOneWidget);
  });

  testWidgets('proxy uses host validation and preserves an invalid draft', (
    tester,
  ) async {
    await _pumpProxy(tester);
    final input = find.byType(TextField);
    expect(
      tester.widget<TextField>(input).controller!.text,
      'https://proxy.example/',
    );
    await tester.enterText(input, 'https://');
    await _tap(tester, find.text('保存'));
    expect(calls.last.arguments, {'proxy': 'https://'});
    expect(find.text('代理地址无效，请填写 HTTP(S) 地址'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, 'https://');

    await tester.enterText(input, 'mirror.example/');
    await _tap(tester, find.text('保存'));
    expect(find.text('自定义代理'), findsOneWidget);
    expect(
      tester.widget<TextField>(input).controller!.text,
      'https://mirror.example',
    );
  });

  testWidgets('proxy saves blank as direct and resets with a separate action', (
    tester,
  ) async {
    await _pumpProxy(tester);
    final input = find.byType(TextField);
    await tester.enterText(input, '');
    await _tap(tester, find.text('保存'));
    expect(calls.last.method, 'connectionSettingsSetProxy');
    expect(calls.last.arguments, {'proxy': ''});
    expect(find.text('直连 GitHub'), findsOneWidget);

    await _tap(tester, find.text('恢复默认'));
    expect(calls.last.method, 'connectionSettingsResetProxy');
    expect(find.text('默认代理'), findsOneWidget);
    expect(
      tester.widget<TextField>(input).controller!.text,
      'https://proxy.example/',
    );
  });
}

Future<void> _pumpSharing(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: ConnectionSharingSettingsSection()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpProxy(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(home: RuntimeDownloadSettingsPage()),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
