import 'dart:async';

import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/composer_draft.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';

import 'package:dsh_native_chat/src/bridge/engine_sessions_native.dart';
import 'package:dsh_native_chat/src/bridge/engine_sessions_stub.dart' as stub;
import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/bridge/native_prompt_journal.dart';
import 'package:dsh_native_chat/src/bridge/web_panel_shortcuts.dart';
import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/state/session_prompt_queue.dart';
import 'package:dsh_native_chat/src/state/settings_controller.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_session_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/device_picker.dart';
import 'package:dsh_native_chat/src/ui/overflow_title.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_page.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'dsh_session_projection_test.dart' show record, snapshot, user;
import 'settings_controller_test.dart' show FakeService;

class _Rpc extends DshRpcConnection {
  _Rpc() : super(webUrl: 'http://127.0.0.1/?token=test-only');
  final calls = <({String endpoint, Map<String, Object?> args})>[];
  final streams = <StreamController<Map<String, Object?>>>[];
  Future<Object?>? catalog;
  Future<Object?>? creation;
  Future<Object?>? promptReceipt;
  Object? workspaceRegistration;
  Set<String> archivedSessions = {};
  List<String> pinnedSessions = [];
  List<Map<String, Object?>>? workspaceItems;
  StreamController<Map<String, Object?>>? workspaceStream;
  StreamController<Map<String, Object?>>? sessionStream;
  List<Map<String, Object?>> presets = const [];
  Future<String>? selectedPreset;
  bool failSelectionLocked = false;
  bool closed = false;
  bool failCreation = false;
  bool failCatalog = false;
  bool holdWorkspaceBaseline = false;
  Map<String, Object?> sessionValues = {};
  Map<String, List<Map<String, Object?>>> sessionRecords = {};
  String rewindChild = 'child';

  void emitWorkspaceBaseline() => workspaceStream!.add({
    'type': 'baseline',
    'value': {
      'items': workspaceItems ?? [],
      'archivedSessionIds': archivedSessions.toList(),
      'pinnedSessionIds': [],
    },
  });

  @override
  Future<void> connect() async {}

  @override
  Future<Object?> callTrackingDelivery(
    String endpoint,
    Map<String, Object?> args, {
    void Function()? checkPeer,
  }) => call(endpoint, args);

  @override
  Future<Object?> call(String endpoint, Map<String, Object?> args) async {
    calls.add((endpoint: endpoint, args: args));
    switch (endpoint) {
      case 'session/list':
        if (failCatalog) {
          throw const DshRpcException('test/catalog-failed', 'catalog offline');
        }
        return catalog == null ? {'items': []} : await catalog!;
      case 'turnRewind/list':
        return {
          'ok': true,
          'value': {'turns': []},
        };
      case 'turnRewind/rewind':
        return {
          'ok': true,
          'value': {
            'status': 'rewound',
            'sessionId': (args['request'] as Map)['sessionId'],
            'childSessionId': rewindChild,
            'turn': 1,
            'files': {
              'applied': false,
              'restored': [],
              'skipped': [],
              'conflicts': [],
            },
          },
        };
      case 'agentPresets/list':
        return {'presets': presets};
      case 'agentPresets/select':
        if (failSelectionLocked) {
          throw const DshRpcException('agent-preset/locked', 'already started');
        }
        return selectedPreset == null
            ? args['agentPreset']
            : await selectedPreset!;
      case 'workspace/create':
        return workspaceRegistration;
      case 'workspace/archiveSession':
      case 'workspace/unarchiveSession':
        final id = (args['request'] as Map)['sessionId'] as String;
        if (endpoint == 'workspace/archiveSession') {
          archivedSessions.add(id);
        } else {
          archivedSessions.remove(id);
        }
        final ids = archivedSessions.toList();
        workspaceStream!.add({'type': 'archived', 'archivedSessionIds': ids});
        return {'archivedSessionIds': ids};
      case 'workspace/pinSession':
      case 'workspace/unpinSession':
        final id = (args['request'] as Map)['sessionId'] as String;
        pinnedSessions = [
          if (endpoint == 'workspace/pinSession') id,
          for (final other in pinnedSessions)
            if (other != id) other,
        ];
        workspaceStream!.add({
          'type': 'pinned',
          'pinnedSessionIds': pinnedSessions,
        });
        return {'pinnedSessionIds': pinnedSessions};
      case 'session/create':
        if (failCreation) {
          throw const DshRpcException(
            'test/create-failed',
            'directory unavailable',
          );
        }
        return creation == null ? {'sessionId': 'parent'} : await creation!;
      case 'session/prompt':
        return promptReceipt == null
            ? {'accepted': true}
            : await promptReceipt!;
      case 'session/state':
        return {
          'cursor': -1,
          'active': true,
          'running': false,
          'queue': [],
          'pendingInput': [],
        };
      case 'session/projections':
        return {
          'kind': 'sequenced',
          'asOfSeq': -1,
          'values': {'subagentCatalog': []},
        };
      default:
        return null;
    }
  }

  @override
  Stream<Map<String, Object?>> follow(
    String endpoint,
    Map<String, Object?> args,
  ) {
    final stream = StreamController<Map<String, Object?>>();
    streams.add(stream);
    if (endpoint == 'workspace/follow') {
      calls.add((endpoint: endpoint, args: args));
      workspaceStream = stream;
      if (!holdWorkspaceBaseline) emitWorkspaceBaseline();
    } else if (endpoint == r'$events') {
      stream.add({
        'type': 'ready',
        'clientId': 'owner',
        'host': {'home': '/home'},
      });
    } else {
      sessionStream = stream;
      final request = args['request'] as Map;
      final id = (request['address'] as Map)['sessionId'] as String;
      final records = sessionRecords[id] ?? const <Map<String, Object?>>[];
      final frame = snapshot(
        records.length - 1,
        records,
        values: sessionValues,
      );
      (frame['header'] as Map)['id'] = id;
      stream.add(frame);
    }
    return stream.stream;
  }

  @override
  Future<void> close() async {
    closed = true;
    for (final stream in streams) {
      unawaited(stream.close());
    }
  }
}

HostInfo _host(
  String token, {
  bool available = true,
  String domain = 'local-native-domain',
  String generation = 'boot-1',
}) => HostInfo(
  webUrl: 'http://127.0.0.1/?token=$token',
  state: available ? 'healthy' : 'starting',
  available: available,
  workspaceDomain: domain,
  workspaceGeneration: generation,
);

Map<String, Object?> _row(
  String id, {
  String? title,
  num updatedAt = 1,
  bool openable = true,
  bool blank = false,
}) => {
  'sessionId': id,
  'updatedAt': updatedAt,
  'cwd': '/engine/project',
  'blank': blank,
  if (!openable) 'formatStatus': 'migration-required',
  if (title != null)
    'projections': {
      'kind': 'sequenced',
      'asOfSeq': 1,
      'values': {'title': title},
    },
};

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  // Startup also waits (bounded) for the Session handoff, so settle past it.
  await tester.pump(const Duration(milliseconds: 600));
}

NativeSessionTransport _transport(WidgetTester tester) =>
    tester.widget<ChatShell>(find.byType(ChatShell)).controller.transport
        as NativeSessionTransport;

Map<String, Object?> _workspace(String id, String title, List<String> rows) => {
  'workspaceId': id,
  'path': '/engine/' + id,
  'title': title,
  'sessionIds': rows,
  'createdAt': '2026-11-22T00:00:00Z',
  'updatedAt': '2026-11-22T00:00:00Z',
};

void _workspacePhone(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(393, 851);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _WorkspacePrefs {
  final disk = <String, Object?>{};
  final writes = <Map<Object?, Object?>>[];
  final clears = <Map<Object?, Object?>>[];
  final reads = <Map<Object?, Object?>>[];
  bool failReads = false, failWrites = false, mismatchReadback = false;
  Future<Object?>? pendingRead;
  Object? forcedReceipt;
  Future<Object?> handle(MethodCall call) async {
    if (call.method != 'readDefaultWorkspace' &&
        call.method != 'clearDefaultWorkspace' &&
        call.method != 'writeDefaultWorkspace')
      return null;
    final args = call.arguments as Map;
    final domain = args['domain'] as String;
    if (call.method == 'writeDefaultWorkspace') {
      writes.add(Map<Object?, Object?>.from(args));
      if (failWrites) return false;
      if (!mismatchReadback) disk[domain] = args['target'];
      return true;
    }
    if (call.method == 'clearDefaultWorkspace') {
      clears.add(Map<Object?, Object?>.from(args));
      if (failWrites) return false;
      if (!mismatchReadback) disk.remove(domain);
      return true;
    }
    reads.add(Map<Object?, Object?>.from(args));
    if (failReads) throw PlatformException(code: 'test/read-failed');
    if (pendingRead != null) return await pendingRead!;
    return forcedReceipt ??
        {
          'domain': domain,
          'generation': args['generation'],
          'target': disk[domain],
        };
  }
}

List<Map<String, Object?>> _workspaceRequests(_Rpc rpc) => rpc.calls
    .where((c) => c.endpoint == 'session/create')
    .map((c) => c.args)
    .toList();
const _homeRequest = {'request': <String, Object?>{}};
const _alphaRequest = {
  'request': {'workspaceId': 'alpha'},
};
const _bravoRequest = {
  'request': {'workspaceId': 'bravo'},
};
const _alphaTarget = {'workspaceId': 'alpha', 'path': '/engine/alpha'};
const _bravoTarget = {'workspaceId': 'bravo', 'path': '/engine/bravo'};
const _homeTarget = {'home': true};
const _localDomain = 'local-native-domain';
const _directoryChannel = MethodChannel('app.dsh.mobile/native_workspace');
final _preferenceRetry = find.byKey(
  const ValueKey('workspace-preference-retry'),
);
bool _validatesAlpha(MethodCall call) =>
    call.method == 'validateRegisteredWorkspaceDirectory' &&
    (call.arguments as Map)['path'] == '/engine/alpha';

Future<void> _chooseWorkspace(WidgetTester tester, String label) async {
  final capsule = find.byKey(const ValueKey('welcome-workspace-capsule'));
  await tester.tap(capsule);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(
    find.descendant(
      of: find.byKey(const ValueKey('welcome-workspace-glass')),
      matching: find.text(label),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await _settle(tester);
}

Future<void> _bootstrapCreate(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('engine-bootstrap-retry')));
  await _settle(tester);
}

Future<void> _ordinaryWorkspaceCreate(WidgetTester tester) async {
  if (find.text('新建会话').hitTestable().evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('session-menu')));
    await _settle(tester);
  }
  await tester.tap(find.text('新建会话'));
  await _settle(tester);
}

Future<void> _groupWorkspaceCreate(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(const ValueKey('session-menu')));
  await _settle(tester);
  final button = find.byKey(ValueKey('new-session-workspace-' + id));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await _settle(tester);
}

class _DeliveryTransport extends Fake
    implements DshTransport, ComposerTransport, SteeringTransport {
  final frames = StreamController<ChatEvent>.broadcast(sync: true);
  final sent = <PromptSubmission>[];
  bool loseReceipt = false;
  @override
  Stream<ChatEvent> get events => frames.stream;
  @override
  bool get isFixture => false;
  @override
  List<ComposerModel> get models => const [];
  @override
  Future<void> connect() async {
    frames.add(const ChatEvent.snapshot(generation: 1, sequence: 0, messages: []));
  }
  @override
  Future<void> sendSubmission(PromptSubmission submission) async {
    sent.add(submission);
    if (loseReceipt) throw const PromptOutcomeUnknown();
  }
  @override
  Future<void> close() => frames.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('app.dsh.mobile/native_chat');
  final nativeMessenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _WorkspacePrefs defaultPrefs;
  final validations = <Map<Object?, Object?>>[];
  setUp(() {
    defaultPrefs = _WorkspacePrefs();
    nativeMessenger.setMockMethodCallHandler(
      nativeChannel,
      defaultPrefs.handle,
    );
    validations.clear();
    nativeMessenger.setMockMethodCallHandler(_directoryChannel, (call) async {
      if (call.method != 'validateRegisteredWorkspaceDirectory') return null;
      validations.add(Map<Object?, Object?>.from(call.arguments as Map));
      return true;
    });
  });
  tearDown(() {
    nativeMessenger.setMockMethodCallHandler(nativeChannel, null);
    nativeMessenger.setMockMethodCallHandler(_directoryChannel, null);
  });

  testWidgets(
    'device picker above sessions offers local host and new connection',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1120, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final local = _Rpc()
        ..catalog = Future.value({
          'items': [_row('same', title: '手机记录')],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('A'), createRpc: (_) => local),
        ),
      );
      await _settle(tester);
      final picker = find.byKey(const ValueKey('session-device'));
      expect(picker, findsOneWidget);
      expect(
        tester.getCenter(picker).dy,
        lessThan(
          tester.getCenter(find.byKey(const ValueKey('sessions-heading'))).dy,
        ),
      );
      await tester.tap(picker);
      await tester.pumpAndSettle();
      expect(find.text('连接新设备'), findsOneWidget);
      expect(find.text('允许其他设备连接本机'), findsOneWidget);
      await tester.tap(find.text('连接新设备'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('hub-origin')),
        'http://example.com:3080',
      );
      await tester.tap(find.byKey(const ValueKey('hub-submit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('HTTPS'), findsWidgets);
      expect(local.closed, isFalse);
    },
  );

  testWidgets(
    'device addresses stay on one line while connection state changes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 690);
      addTearDown(tester.view.reset);
      final directory = DeviceDirectory();
      await directory.loaded;
      final uri = Uri.parse('https://studio-long-hostname.example.com:8443');
      const name = '工作室的超长名称设备 Studio';
      final target = DeviceConnection(HubDevice(uri, _Rpc.new), name);
      directory.saved[uri] = name;
      directory.signedIn[uri] = target;
      directory.saved[Uri.parse('http://127.0.0.1:58952')] = 'Office';
      final online = ValueNotifier(true);
      addTearDown(online.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDevicePicker(
                  context,
                  directory: directory,
                  current: target,
                  online: online,
                  localAvailable: true,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final address = find.text(uri.origin);
      expect(address, findsOneWidget);
      expect(tester.widget<Text>(address).maxLines, 1);
      expect(tester.widget<Text>(address).overflow, TextOverflow.ellipsis);
      expect(find.text('已保存'), findsOneWidget);
      expect(
        tester.getCenter(find.text('已连接')).dy,
        closeTo(tester.getCenter(find.text(name)).dy, 2),
      );
      final before = tester.getRect(address);
      online.value = false;
      await tester.pumpAndSettle();
      expect(find.text('已断开'), findsOneWidget);
      expect(find.text('已连接'), findsNothing);
      expect(tester.getRect(address), before);
      await tester.longPress(address);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(uri.origin, findRichText: true), findsNWidgets(2));
      expect(find.byKey(const ValueKey('hub-origin')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'device switch isolates equal session IDs, workspaces and local restarts',
    (tester) async {
      _workspacePhone(tester);
      final localPeers = <_Rpc>[];
      final remotePeers = <_Rpc>[];
      final draftReads = <String>[];
      WebPanelShortcutProvider? shortcuts() =>
          WebPanelShortcutScope.maybeOf(tester.element(find.byType(ChatShell)));
      nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'listWebPanelShortcuts') {
          return [{'id': 'tools', 'label': 'Tools', 'order': 1}];
        }
        if (call.method == 'openWebPanelShortcut') {
          fail('A previous host must not open a local panel');
        }
        if (call.method == 'readSessionDraft') {
          if ((call.arguments as Map)['attachmentMarker'] == true) return null;
          draftReads.add((call.arguments as Map)['id'] as String);
          return '手机草稿';
        }
        return defaultPrefs.handle(call);
      });
      _Rpc peer(bool local) {
        final rpc = _Rpc()
          ..catalog = Future.value({
            'items': [
              _row('same', title: local ? '手机记录' : '远端记录'),
              if (!local) _row('other', title: '另一条远端记录'),
            ],
          })
          ..workspaceItems = local
              ? []
              : [
                  _workspace('server', 'Server', ['same', 'other']),
                ];
        (local ? localPeers : remotePeers).add(rpc);
        return rpc;
      }

      Widget home(String token) => MaterialApp(
        home: EngineHome(
          host: _host(token),
          createRpc: (_) => peer(true),
          login: (url, user, pass) async =>
              (code) async => HubDevice(url, () => peer(false)),
        ),
      );
      await tester.pumpWidget(home('A'));
      await _settle(tester);
      final localPanels = shortcuts()!;
      expect((await localPanels.listShortcuts()).single.id, 'tools');
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('session-device')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接新设备'));
      await tester.pumpAndSettle();
      for (final entry in {
        'origin': 'https://demo.example',
        'user': 'tester',
        'password': 'demo',
      }.entries) {
        await tester.enterText(
          find.byKey(ValueKey('hub-${entry.key}')),
          entry.value,
        );
      }
      await tester.tap(find.byKey(const ValueKey('hub-submit')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('hub-code')), '123456');
      await tester.tap(find.byKey(const ValueKey('hub-submit')));
      await tester.pumpAndSettle();
      expect(localPeers.every((p) => p.closed), isTrue);
      expect(shortcuts(), isNull);
      expect(await localPanels.openShortcut('tools'), isFalse);
      expect(draftReads, ['same']);
      expect(find.text('手机草稿'), findsNothing);
      expect(find.textContaining('demo.example'), findsWidgets);
      expect(_transport(tester).enableInteractions, isFalse);
      expect(
        remotePeers.expand((p) => p.calls).map((c) => c.endpoint),
        isNot(contains(anyOf('turnRewind/list', 'messageFeedback/list'))),
      );
      expect(
        localPeers.expand((p) => p.calls).map((c) => c.endpoint),
        contains('turnRewind/list'),
      );
      await tester.pumpWidget(home('B'));
      await _settle(tester);
      final shell = tester.widget<ChatShell>(find.byType(ChatShell));
      expect(shell.sessions.map((s) => s.title), ['远端记录', '另一条远端记录']);
      expect(await shell.onNewSession!(), isTrue);
      await _settle(tester);
      expect(validations, isEmpty);
      expect(remotePeers.expand(_workspaceRequests), [
        {
          'request': {'workspaceId': 'server'},
        },
      ]);
      expect(defaultPrefs.reads, hasLength(1));
      remotePeers.last.sessionStream!.addError(
        const DshRpcException('connection/disconnected', 'test disconnect'),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('session-device')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('已断开'), findsOneWidget);
      expect(find.text('https://demo.example'), findsOneWidget);
      expect(_transport(tester).supportsAttachments, isFalse);
      await tester.tap(find.byKey(const ValueKey('hub-local')));
      await tester.pumpAndSettle();
      expect(remotePeers.every((p) => p.closed), isTrue);
      expect(shortcuts(), isNot(same(localPanels)));
      expect((await shortcuts()!.listShortcuts()).single.label, 'Tools');
      expect(
        tester.widget<ChatShell>(find.byType(ChatShell)).sessions.single.title,
        '手机记录',
      );
      expect(find.text('手机草稿'), findsOneWidget);
    },
  );

  testWidgets(
    'device with only archived sessions can recover one without creating a blank',
    (tester) async {
      _workspacePhone(tester);
      final remotePeers = <_Rpc>[];
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('A', available: false),
            login: (url, user, pass) async =>
                (code) async => HubDevice(url, () {
                  final rpc = _Rpc()
                    ..archivedSessions = {'archived'}
                    ..catalog = Future.value({
                      'items': [_row('archived', title: '存档对话')],
                    });
                  remotePeers.add(rpc);
                  return rpc;
                }),
          ),
        ),
      );
      await tester.tap(find.byTooltip('切换设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接新设备'));
      await tester.pumpAndSettle();
      for (final entry in {
        'origin': 'https://demo.example',
        'user': 'tester',
        'password': 'demo',
      }.entries) {
        await tester.enterText(
          find.byKey(ValueKey('hub-${entry.key}')),
          entry.value,
        );
      }
      await tester.tap(find.byKey(const ValueKey('hub-submit')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('hub-code')), '123456');
      await tester.tap(find.byKey(const ValueKey('hub-submit')));
      await tester.pumpAndSettle();
      expect(find.text('暂无可打开的远程会话'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sessions-archived-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('session-archive-menu-archived')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消归档'));
      await tester.pumpAndSettle();
      expect(_transport(tester).sessionId, 'archived');
      expect(remotePeers.expand(_workspaceRequests), isEmpty);
    },
  );

  for (final mismatch in [false, true]) {
    testWidgets(
      mismatch ? 'directory registration rejects a different Host path' : 'confirmed directory registration persists the Host group for new conversations',
      (tester) async {
        _workspacePhone(tester);
        const directoryChannel = MethodChannel(
          'app.dsh.mobile/native_workspace',
        );
        const uri =
            'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
        const path = '/storage/emulated/0/Documents';
        final methods = <String>[];
        nativeMessenger.setMockMethodCallHandler(directoryChannel, (
          call,
        ) async {
          if (_validatesAlpha(call)) return true;
          methods.add(call.method);
          switch (call.method) {
            case 'pickSharedWorkspace':
            case 'validateWorkspaceDirectory':
              return {
                'domain': 'local-native-domain',
                'generation': 'boot-1',
                'kind': 'shared',
                'name': 'Documents',
                'path': path,
                'uri': uri,
              };
            case 'rememberWorkspaceDirectory':
            case 'validateRegisteredWorkspaceDirectory':
              return true;
            default:
              return null;
          }
        });
        addTearDown(
          () =>
              nativeMessenger.setMockMethodCallHandler(directoryChannel, null),
        );
        final workspace = _workspace('documents', 'Documents', []);
        workspace['path'] = mismatch ? '/engine/other' : path;
        final catalog = _Rpc()
          ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
          ..workspaceRegistration = {'created': true, 'workspace': workspace}
          ..catalog = Future.value({
            'items': [_row('initial', blank: true)],
          });
        await tester.pumpWidget(
          MaterialApp(
            home: EngineHome(
              host: _host('directory-registration'),
              createRpc: (_) => catalog,
            ),
          ),
        );
        await _settle(tester);
        await _chooseWorkspace(tester, 'Alpha');
        await _chooseWorkspace(tester, '选择手机共享目录');
        expect(
          catalog.calls
              .where((c) => c.endpoint == 'workspace/create')
              .map((c) => c.args),
          [
            {
              'request': {'path': path},
            },
          ],
        );
        expect(_transport(tester).sessionId, 'initial');
        expect(_workspaceRequests(catalog), isEmpty);
        expect(find.text('工作区：Alpha'), findsOneWidget);
        if (mismatch) {
          expect(defaultPrefs.disk[_localDomain], _alphaTarget);
          expect(find.textContaining('工作区目录不可用'), findsOneWidget);
          expect(methods, [
            'pickSharedWorkspace',
            'validateWorkspaceDirectory',
          ]);
        } else {
          catalog.workspaceItems = [
            _workspace('alpha', 'Alpha', []),
            workspace,
          ];
          catalog.emitWorkspaceBaseline();
          await _settle(tester);
          expect(find.text('工作区：Documents'), findsOneWidget);
          expect(defaultPrefs.disk[_localDomain], {
            'workspaceId': 'documents',
            'path': path,
          });
          expect(_workspaceRequests(catalog), isEmpty);
          catalog.creation = Future.value({'sessionId': 'in-documents'});
          await _ordinaryWorkspaceCreate(tester);
          expect(_transport(tester).sessionId, 'in-documents');
          expect(_workspaceRequests(catalog), [
            {
              'request': {'workspaceId': 'documents'},
            },
          ]);
          expect(methods, [
            'pickSharedWorkspace',
            'validateWorkspaceDirectory',
            'rememberWorkspaceDirectory',
            'validateRegisteredWorkspaceDirectory',
          ]);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'directory authorization waits for a post-registration workspace feed frame',
    (tester) async {
      _workspacePhone(tester);
      const directoryChannel = MethodChannel('app.dsh.mobile/native_workspace');
      const uri =
          'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
      const path = '/storage/emulated/0/Documents';
      final methods = <String>[];
      final remembered = Completer<bool>();
      nativeMessenger.setMockMethodCallHandler(directoryChannel, (call) async {
        if (_validatesAlpha(call)) return true;
        methods.add(call.method);
        switch (call.method) {
          case 'pickSharedWorkspace':
          case 'validateWorkspaceDirectory':
            return {
              'domain': 'local-native-domain',
              'generation': 'boot-1',
              'kind': 'shared',
              'name': 'Documents',
              'path': path,
              'uri': uri,
            };
          case 'rememberWorkspaceDirectory':
            return remembered.future;
          default:
            return null;
        }
      });
      addTearDown(
        () => nativeMessenger.setMockMethodCallHandler(directoryChannel, null),
      );
      final alpha = _workspace('alpha', 'Alpha', []);
      final documents = _workspace('documents', 'Documents', []);
      documents['path'] = path;
      final catalog = _Rpc()
        ..workspaceItems = [alpha, documents]
        ..workspaceRegistration = {'created': false, 'workspace': documents}
        ..catalog = Future.value({
          'items': [_row('initial', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('directory-feed-confirm'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      await _chooseWorkspace(tester, 'Alpha');
      catalog.holdWorkspaceBaseline = true;
      await _chooseWorkspace(tester, '选择手机共享目录');

      expect(
        catalog.calls.where((call) => call.endpoint == 'workspace/follow'),
        hasLength(2),
      );
      expect(methods, ['pickSharedWorkspace', 'validateWorkspaceDirectory']);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      expect(defaultPrefs.writes.single['target'], _alphaTarget);

      catalog.holdWorkspaceBaseline = false;
      catalog.emitWorkspaceBaseline();
      await _settle(tester);
      expect(methods, [
        'pickSharedWorkspace',
        'validateWorkspaceDirectory',
        'rememberWorkspaceDirectory',
      ]);
      expect(defaultPrefs.writes.single['target'], _alphaTarget);
      expect(_workspaceRequests(catalog), isEmpty);
      remembered.complete(true);
      await _settle(tester);
      expect(defaultPrefs.writes.map((write) => write['target']), [
        _alphaTarget,
        {'workspaceId': 'documents', 'path': path},
      ]);
      expect(find.text('工作区：Documents'), findsOneWidget);
      expect(_workspaceRequests(catalog), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('cancelled directory selection retains the previous target', (
    tester,
  ) async {
    _workspacePhone(tester);
    const directoryChannel = MethodChannel('app.dsh.mobile/native_workspace');
    final methods = <String>[];
    nativeMessenger.setMockMethodCallHandler(directoryChannel, (call) async {
      if (_validatesAlpha(call)) return true;
      methods.add(call.method);
      return null;
    });
    addTearDown(
      () => nativeMessenger.setMockMethodCallHandler(directoryChannel, null),
    );
    final catalog = _Rpc()
      ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
      ..catalog = Future.value({
        'items': [_row('initial', blank: true)],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('directory-cancel'),
          createRpc: (_) => catalog,
        ),
      ),
    );
    await _settle(tester);
    await _chooseWorkspace(tester, 'Alpha');
    await _chooseWorkspace(tester, '选择手机共享目录');

    expect(methods, ['pickSharedWorkspace']);
    expect(
      catalog.calls.where((call) => call.endpoint == 'workspace/create'),
      isEmpty,
    );
    expect(_workspaceRequests(catalog), isEmpty);
    expect(find.text('工作区：Alpha'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'recovery picker registers a directory without opening until retry',
    (tester) async {
      _workspacePhone(tester);
      const directoryChannel = MethodChannel('app.dsh.mobile/native_workspace');
      const uri =
          'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
      const path = '/storage/emulated/0/Documents';
      final methods = <String>[];
      nativeMessenger.setMockMethodCallHandler(directoryChannel, (call) async {
        methods.add(call.method);
        switch (call.method) {
          case 'pickSharedWorkspace':
          case 'validateWorkspaceDirectory':
            return {
              'domain': 'local-native-domain',
              'generation': 'boot-1',
              'kind': 'shared',
              'name': 'Documents',
              'path': path,
              'uri': uri,
            };
          case 'rememberWorkspaceDirectory':
          case 'validateRegisteredWorkspaceDirectory':
            return true;
          default:
            return null;
        }
      });
      addTearDown(
        () => nativeMessenger.setMockMethodCallHandler(directoryChannel, null),
      );
      final workspace = _workspace('documents', 'Documents', []);
      workspace['path'] = path;
      final catalog = _Rpc()
        ..failCreation = true
        ..workspaceRegistration = {'created': true, 'workspace': workspace};
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('directory-recovery'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('engine-bootstrap-retry')),
        findsOneWidget,
      );
      expect(_workspaceRequests(catalog), [_homeRequest]);

      await _chooseWorkspace(tester, '选择手机共享目录');
      catalog.workspaceItems = [workspace];
      catalog.emitWorkspaceBaseline();
      await _settle(tester);
      expect(find.text('工作区：Documents'), findsOneWidget);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(methods, [
        'pickSharedWorkspace',
        'validateWorkspaceDirectory',
        'rememberWorkspaceDirectory',
      ]);

      catalog.failCreation = false;
      catalog.creation = Future.value({'sessionId': 'recovery-directory'});
      await tester.tap(find.byKey(const ValueKey('engine-bootstrap-retry')));
      await _settle(tester);
      expect(_transport(tester).sessionId, 'recovery-directory');
      expect(_workspaceRequests(catalog), [
        _homeRequest,
        {
          'request': {'workspaceId': 'documents'},
        },
      ]);
      expect(methods.last, 'validateRegisteredWorkspaceDirectory');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'invalid registered-directory authorization blocks session creation',
    (tester) async {
      _workspacePhone(tester);
      const directoryChannel = MethodChannel('app.dsh.mobile/native_workspace');
      const uri =
          'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
      const path = '/storage/emulated/0/Documents';
      final methods = <String>[];
      nativeMessenger.setMockMethodCallHandler(directoryChannel, (call) async {
        if (_validatesAlpha(call)) return true;
        methods.add(call.method);
        switch (call.method) {
          case 'pickSharedWorkspace':
          case 'validateWorkspaceDirectory':
            return {
              'domain': 'local-native-domain',
              'generation': 'boot-1',
              'kind': 'shared',
              'name': 'Documents',
              'path': path,
              'uri': uri,
            };
          case 'rememberWorkspaceDirectory':
            return true;
          case 'validateRegisteredWorkspaceDirectory':
            return false;
          default:
            return null;
        }
      });
      addTearDown(
        () => nativeMessenger.setMockMethodCallHandler(directoryChannel, null),
      );
      final workspace = _workspace('documents', 'Documents', []);
      workspace['path'] = path;
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..workspaceRegistration = {'created': true, 'workspace': workspace}
        ..catalog = Future.value({
          'items': [_row('initial', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('directory-revoked'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      await _chooseWorkspace(tester, 'Alpha');
      await _chooseWorkspace(tester, '选择手机共享目录');
      catalog.workspaceItems = [_workspace('alpha', 'Alpha', []), workspace];
      catalog.emitWorkspaceBaseline();
      await _settle(tester);
      expect(find.text('工作区：Documents'), findsOneWidget);

      await _ordinaryWorkspaceCreate(tester);
      expect(methods.last, 'validateRegisteredWorkspaceDirectory');
      expect(_workspaceRequests(catalog), isEmpty);
      expect(find.textContaining('工作区目录已失效'), findsOneWidget);
      expect(find.text('工作区：Documents'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'workspace feed orders groups and rows and creates in that group',
    (tester) async {
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('second', 'Design', ['old', 'new']),
          _workspace('first', 'Dev', ['dev']),
        ]
        ..catalog = Future.value({
          'items': [
            _row('new', title: 'Newest', updatedAt: 30),
            _row('dev', title: 'Build', updatedAt: 20),
            _row('old', title: 'Older', updatedAt: 10),
          ],
        });
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('workspaces'),
            createRpc: (_) => opens++ == 0 ? catalog : _Rpc(),
          ),
        ),
      );
      await _settle(tester);
      expect(
        catalog.calls.singleWhere((c) => c.endpoint == 'workspace/follow').args,
        isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      double top(Key key) => tester.getTopLeft(find.byKey(key)).dy;
      expect(
        top(const ValueKey('session-row-old')),
        lessThan(top(const ValueKey('session-row-new'))),
      );
      expect(
        tester.getTopLeft(find.text('Design')).dy,
        lessThan(tester.getTopLeft(find.text('Dev')).dy),
      );
      catalog.workspaceStream!.add({
        'type': 'order',
        'workspaceIds': ['first', 'second'],
      });
      await _settle(tester);
      expect(
        tester.getTopLeft(find.text('Dev')).dy,
        lessThan(tester.getTopLeft(find.text('Design')).dy),
      );
      await tester.tap(
        find.byKey(const ValueKey('new-session-workspace-first')),
      );
      await _settle(tester);
      expect(
        catalog.calls.singleWhere((c) => c.endpoint == 'session/create').args,
        {
          'request': {'workspaceId': 'first'},
        },
      );
      expect(_transport(tester).sessionId, 'parent');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'explicit retry reconnects failed catalogue without waiting for backoff',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs();
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('retry-catalogue'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      catalog.workspaceStream!.addError(
        StateError('catalogue temporarily offline'),
      );
      await tester.pump();
      expect(
        catalog.calls.where((c) => c.endpoint == 'workspace/follow'),
        hasLength(1),
      );
      await tester.pump();
      await tester.tap(_preferenceRetry);
      await tester.pump();
      expect(
        catalog.calls.where((c) => c.endpoint == 'workspace/follow'),
        hasLength(2),
      );
      expect(_workspaceRequests(catalog), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pending preference never locks empty bootstrap explicit Home recovery',
    (tester) async {
      _workspacePhone(tester);
      final wait = Completer<Object?>();
      final prefs = _WorkspacePrefs()..pendingRead = wait.future;
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'pending-explicit-home'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('pending-preference'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      expect(
        find.byKey(const ValueKey('workspace-once-home')),
        findsOneWidget,
        reason: 'Unknown preferences must leave an explicit Home escape before timeout',
      );
      await tester.tap(find.byKey(const ValueKey('workspace-once-home')));
      await _settle(tester);
      expect(prefs.writes, isEmpty);
      expect(prefs.clears, isEmpty);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(_transport(tester).sessionId, 'pending-explicit-home');
      wait.complete({
        'domain': 'local-native-domain',
        'generation': 'boot-1',
        'target': {'workspaceId': 'alpha', 'path': '/engine/alpha'},
      });
      await _settle(tester);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(_transport(tester).sessionId, 'pending-explicit-home');
      catalog.creation = Future.value({'sessionId': 'after-pending-default'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_homeRequest, _alphaRequest]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('unknown preference cannot implicitly save displayed Home', (
    tester,
  ) async {
    _workspacePhone(tester);
    final prefs = _WorkspacePrefs()..failReads = true;
    nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
    final catalog = _Rpc()
      ..catalog = Future.value({
        'items': [_row('existing', blank: true)],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('unknown-save'),
          createRpc: (_) => catalog,
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('welcome-workspace-capsule')));
    await _settle(tester);
    expect(find.text('Home'), findsOneWidget);
    for (final oldAction in ['设为默认', '清除默认', '仅本次 Home', '重试读取工作区与默认']) {
      expect(find.text(oldAction), findsNothing);
    }
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(
      prefs.writes,
      isEmpty,
      reason: 'Unknown receipt plus display Home is not explicit selection',
    );
    expect(prefs.clears, isEmpty);
    expect(_workspaceRequests(catalog), isEmpty);
    expect(_transport(tester).sessionId, 'existing');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'choosing Home after a failed read persists exactly one Home target',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()..failReads = true;
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('explicit-home-save'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      prefs.failReads = false;
      await _chooseWorkspace(tester, 'Home');
      expect(prefs.writes, [
        {
          'domain': 'local-native-domain',
          'generation': 'boot-1',
          'target': {'home': true},
        },
      ]);
      expect(prefs.clears, isEmpty);
      expect(prefs.disk['local-native-domain'], {'home': true});
      expect(_workspaceRequests(catalog), isEmpty);
      expect(_transport(tester).sessionId, 'existing');
      expect(find.text('工作区：Home'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'selecting a workspace changes only its domain after readback and keeps the session',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/engine/alpha',
        }
        ..disk['other-domain'] = {'home': true};
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('alpha', 'Alpha', []),
          _workspace('bravo', 'Bravo', []),
        ]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('choose-workspace'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      final before = _transport(tester);
      final readsBefore = prefs.reads.length;
      final readback = Completer<Object?>();
      prefs.pendingRead = readback.future;
      await _chooseWorkspace(tester, 'Bravo');
      expect(prefs.writes, [
        {
          'domain': _localDomain,
          'generation': 'boot-1',
          'target': _bravoTarget,
        },
      ]);
      expect(prefs.clears, isEmpty);
      expect(prefs.reads.length, readsBefore + 1);
      expect(prefs.disk, {
        _localDomain: _bravoTarget,
        'other-domain': {'home': true},
      });
      expect(find.text('工作区：Alpha'), findsOneWidget);
      expect(_workspaceRequests(catalog), isEmpty);
      readback.complete({
        'domain': _localDomain,
        'generation': 'boot-1',
        'target': _bravoTarget,
      });
      await _settle(tester);
      expect(find.text('工作区：Bravo'), findsOneWidget);
      expect(identical(_transport(tester), before), isTrue);
      expect(_transport(tester).sessionId, 'existing');
      expect(_workspaceRequests(catalog), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final failure in [
    'commit',
    'unchanged',
    'Home',
    'old-generation',
    'other-domain',
    'read-error',
    'missing-target',
    'null-target',
    'wrong-path',
  ]) {
    testWidgets('selection keeps confirmed Alpha after $failure', (
      tester,
    ) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/engine/alpha',
        }
        ..disk['other-domain'] = {'home': true};
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('alpha', 'Alpha', []),
          _workspace('bravo', 'Bravo', []),
        ]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('selection-failure'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      final readsBefore = prefs.reads.length;
      prefs.failWrites = failure == 'commit';
      prefs.mismatchReadback = failure == 'unchanged';
      prefs.failReads = failure == 'read-error';
      if ([
        'Home',
        'old-generation',
        'other-domain',
        'missing-target',
        'null-target',
        'wrong-path',
      ].contains(failure)) {
        prefs.forcedReceipt = {
          'domain': failure == 'other-domain'
              ? 'other-domain'
              : 'local-native-domain',
          'generation': failure == 'old-generation' ? 'old-boot' : 'boot-1',
          if (failure != 'missing-target')
            'target': switch (failure) {
              'Home' => _homeTarget,
              'null-target' => null,
              'wrong-path' => {..._bravoTarget, 'path': '/old/bravo'},
              _ => _bravoTarget,
            },
        };
      }
      await _chooseWorkspace(tester, 'Bravo');
      expect(prefs.writes, [
        {
          'domain': _localDomain,
          'generation': 'boot-1',
          'target': _bravoTarget,
        },
      ]);
      expect(prefs.clears, isEmpty);
      if (failure != 'commit')
        expect(prefs.reads.length, greaterThan(readsBefore));
      expect(prefs.disk['other-domain'], _homeTarget);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      expect(_preferenceRetry, findsOneWidget);
      expect(_transport(tester).sessionId, 'existing');
      expect(_workspaceRequests(catalog), isEmpty);
      await _ordinaryWorkspaceCreate(tester);
      expect(
        _workspaceRequests(catalog),
        anyOf(isEmpty, equals([_alphaRequest])),
        reason:
            'An uncertain readback can block creation or use confirmed Alpha.',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'choosing Home in recovery saves it and waits for explicit creation',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/old/alpha',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'explicit-recovery'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('empty-select-home'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      await _chooseWorkspace(tester, 'Home');
      expect(prefs.writes, [
        {'domain': _localDomain, 'generation': 'boot-1', 'target': _homeTarget},
      ]);
      expect(prefs.clears, isEmpty);
      expect(prefs.disk[_localDomain], _homeTarget);
      expect(_workspaceRequests(catalog), isEmpty);
      expect(
        find.byKey(const ValueKey('engine-bootstrap-retry')),
        findsOneWidget,
      );
      await _bootstrapCreate(tester);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(_transport(tester).sessionId, 'explicit-recovery');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'late selection readback from replaced Host cannot replace the current selection',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/engine/alpha',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final old = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      final next = _Rpc()
        ..workspaceItems = [_workspace('bravo', 'Bravo', [])]
        ..catalog = Future.value({
          'items': [_row('new-host-session', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('old-selection-host'),
            createRpc: (_) => old,
          ),
        ),
      );
      await _settle(tester);
      final wait = Completer<Object?>();
      prefs.pendingRead = wait.future;
      await _chooseWorkspace(tester, 'Home');
      expect(prefs.writes.single['target'], _homeTarget);
      prefs.pendingRead = null;
      prefs.disk['local-native-domain'] = {
        'workspaceId': 'bravo',
        'path': '/engine/bravo',
      };
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('new-selection-host', generation: 'boot-2'),
            createRpc: (_) => next,
          ),
        ),
      );
      await _settle(tester);
      wait.complete({
        'domain': 'local-native-domain',
        'generation': 'boot-1',
        'target': _homeTarget,
      });
      await _settle(tester);
      expect(find.text('工作区：Bravo'), findsOneWidget);
      expect(_transport(tester).sessionId, 'new-host-session');
      expect(_workspaceRequests(old), isEmpty);
      expect(_workspaceRequests(next), isEmpty);
      expect(prefs.clears, isEmpty);
      expect(prefs.writes, [
        {'domain': _localDomain, 'generation': 'boot-1', 'target': _homeTarget},
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'native default saves with readback and cold bootstrap retains it',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs();
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('save-default'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      await _chooseWorkspace(tester, 'Alpha');
      expect(_workspaceRequests(catalog), isEmpty);
      expect(_transport(tester).sessionId, 'existing');
      expect(prefs.writes, [
        {
          'domain': 'local-native-domain',
          'generation': 'boot-1',
          'target': {'workspaceId': 'alpha', 'path': '/engine/alpha'},
        },
      ]);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      expect(validations.map((c) => c['path']), ['/engine/alpha']);
      await tester.pumpWidget(const SizedBox.shrink());
      final cold = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'cold-default'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('cold-token', generation: 'boot-2'),
            createRpc: (_) => cold,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(cold), [_alphaRequest]);
      expect(_transport(tester).sessionId, 'cold-default');
      cold.creation = Future.value({'sessionId': 'cold-second'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(cold), [_alphaRequest]);
      expect(validations, [
        for (final generation in ['boot-1', 'boot-2', 'boot-2'])
          {
            'domain': _localDomain,
            'generation': generation,
            'path': '/engine/alpha',
          },
      ]);
      expect(_transport(tester).sessionId, 'cold-default');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'selected Home persists through drawer group creation, failure and retry',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/engine/alpha',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('alpha', 'Alpha', []),
          _workspace('bravo', 'Bravo', []),
        ]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('home-override'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      await _chooseWorkspace(tester, 'Home');
      expect(_workspaceRequests(catalog), isEmpty);
      expect(prefs.disk[_localDomain], _homeTarget);
      catalog.creation = Future.value({'sessionId': 'group-bravo'});
      await _groupWorkspaceCreate(tester, 'bravo');
      expect(_transport(tester).sessionId, 'group-bravo');
      catalog.failCreation = true;
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_bravoRequest, _homeRequest]);
      expect(_transport(tester).sessionId, 'group-bravo');
      catalog.failCreation = false;
      catalog.creation = Future.value({'sessionId': 'retried-home'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_transport(tester).sessionId, 'retried-home');
      catalog.creation = Future.value({'sessionId': 'home-again'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [
        _bravoRequest,
        _homeRequest,
        _homeRequest,
      ]);
      expect(_transport(tester).sessionId, 'retried-home');
      expect(prefs.disk[_localDomain], _homeTarget);
      expect(prefs.writes, hasLength(1));
      expect(validations.map((c) => c['path']), ['/engine/bravo']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'explicit drawer Home leaves the selected workspace for subsequent creations',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'bravo',
          'path': '/engine/bravo',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('alpha', 'Alpha', []),
          _workspace('bravo', 'Bravo', []),
        ]
        ..catalog = Future.value({
          'items': [_row('existing', blank: true)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('drawer-home'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      await _chooseWorkspace(tester, 'Alpha');
      expect(_workspaceRequests(catalog), isEmpty);
      catalog.creation = Future.value({'sessionId': 'explicit-home'});
      await _groupWorkspaceCreate(tester, 'ungrouped');
      expect(_workspaceRequests(catalog), [_homeRequest]);
      catalog.creation = Future.value({'sessionId': 'retained-alpha'});
      await _ordinaryWorkspaceCreate(tester);
      catalog.creation = Future.value({'sessionId': 'second-alpha'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_homeRequest, _alphaRequest]);
      expect(_transport(tester).sessionId, 'retained-alpha');
      expect(prefs.disk[_localDomain], _alphaTarget);
      expect(
        validations.map((c) => c['path']),
        List.filled(3, '/engine/alpha'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'unknown preference empty bootstrap exposes retry reselect and explicit Home',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()..failReads = true;
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'recovered-home'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('unknown-prefs'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      expect(
        find.byKey(const ValueKey('engine-bootstrap-retry')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('welcome-workspace-capsule')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('workspace-once-home')));
      await _settle(tester);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(_transport(tester).sessionId, 'recovered-home');
      // An explicit Home recovery does not turn the failed preference into unset.
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      prefs.failReads = false;
      await tester.tap(find.byTooltip('关闭会话抽屉'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(_preferenceRetry);
      await _settle(tester);
      expect(prefs.writes, isEmpty);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      catalog.creation = Future.value({'sessionId': 'retried-in-alpha'});
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_homeRequest, _alphaRequest]);
      expect(_transport(tester).sessionId, 'retried-in-alpha');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pending catalogue never emits empty bootstrap and resolves when baseline arrives',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/engine/alpha',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..holdWorkspaceBaseline = true
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'after-baseline'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('pending-catalogue'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      expect(find.byKey(const ValueKey('workspace-once-home')), findsOneWidget);
      catalog.emitWorkspaceBaseline();
      await _settle(tester);
      expect(_workspaceRequests(catalog), [_alphaRequest]);
      expect(_transport(tester).sessionId, 'after-baseline');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'removed or repathed saved target requires reselect without fallback request',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['local-native-domain'] = {
          'workspaceId': 'alpha',
          'path': '/old-alpha',
        };
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'reselected-alpha'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('repathed'), createRpc: (_) => catalog),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      await _chooseWorkspace(tester, 'Alpha');
      expect(prefs.disk[_localDomain], _alphaTarget);
      expect(_workspaceRequests(catalog), isEmpty);
      await _bootstrapCreate(tester);
      expect(_workspaceRequests(catalog), [_alphaRequest]);
      expect(_transport(tester).sessionId, 'reselected-alpha');
      catalog.workspaceStream!.add({'type': 'remove', 'workspaceId': 'alpha'});
      await _settle(tester);
      await _ordinaryWorkspaceCreate(tester);
      expect(_workspaceRequests(catalog), [_alphaRequest]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final drawerGroup in [false, true]) {
    final action = drawerGroup ? 'drawer group' : 'ordinary';
    testWidgets(
      'existing group selection and $action creation each wait for permission',
      (tester) async {
        _workspacePhone(tester);
        defaultPrefs.disk[_localDomain] = _alphaTarget;
        var permission = Completer<bool>();
        final paths = <Object?>[];
        nativeMessenger.setMockMethodCallHandler(_directoryChannel, (
          call,
        ) async {
          if (call.method != 'validateRegisteredWorkspaceDirectory')
            return null;
          paths.add((call.arguments as Map)['path']);
          return permission.future;
        });
        final catalog = _Rpc()
          ..workspaceItems = [
            _workspace('alpha', 'Alpha', []),
            _workspace('bravo', 'Bravo', []),
          ]
          ..catalog = Future.value({
            'items': [_row('existing', blank: true)],
          });
        await tester.pumpWidget(
          MaterialApp(
            home: EngineHome(
              host: _host('validate-existing'),
              createRpc: (_) => catalog,
            ),
          ),
        );
        await _settle(tester);

        await _chooseWorkspace(tester, 'Bravo');
        expect(paths, ['/engine/bravo']);
        expect(defaultPrefs.writes, isEmpty);
        expect(_workspaceRequests(catalog), isEmpty);
        permission.complete(false);
        await _settle(tester);
        expect(find.text('工作区：Alpha'), findsOneWidget);
        expect(defaultPrefs.writes, isEmpty);
        expect(defaultPrefs.disk[_localDomain], _alphaTarget);
        expect(tester.takeException(), isNull);

        permission = Completer<bool>();
        await _chooseWorkspace(tester, 'Bravo');
        expect(defaultPrefs.writes, isEmpty);
        permission.complete(true);
        await _settle(tester);
        expect(defaultPrefs.writes.single['target'], _bravoTarget);
        expect(find.text('工作区：Bravo'), findsOneWidget);
        expect(_workspaceRequests(catalog), isEmpty);

        permission = Completer<bool>();
        if (drawerGroup) {
          await _groupWorkspaceCreate(tester, 'alpha');
        } else {
          await _ordinaryWorkspaceCreate(tester);
        }
        expect(paths, [
          '/engine/bravo',
          '/engine/bravo',
          drawerGroup ? '/engine/alpha' : '/engine/bravo',
        ]);
        expect(_workspaceRequests(catalog), isEmpty);
        permission.complete(false);
        await _settle(tester);
        expect(_workspaceRequests(catalog), isEmpty);
        expect(defaultPrefs.disk[_localDomain], _bravoTarget);
        expect(_transport(tester).sessionId, 'existing');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'cold bootstrap waits for native validation and blocks a revoked saved path',
    (tester) async {
      _workspacePhone(tester);
      defaultPrefs.disk[_localDomain] = _alphaTarget;
      final permission = Completer<bool>();
      final attempts = <Map<Object?, Object?>>[];
      nativeMessenger.setMockMethodCallHandler(_directoryChannel, (call) async {
        if (call.method != 'validateRegisteredWorkspaceDirectory') return null;
        attempts.add(Map<Object?, Object?>.from(call.arguments as Map));
        return permission.future;
      });
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])];
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('cold-revoke', generation: 'boot-2'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(attempts, [
        {
          'domain': _localDomain,
          'generation': 'boot-2',
          'path': '/engine/alpha',
        },
      ]);
      expect(_workspaceRequests(catalog), isEmpty);
      permission.complete(false);
      await _settle(tester);
      expect(_workspaceRequests(catalog), isEmpty);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace-once-home')));
      await _settle(tester);
      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(defaultPrefs.disk[_localDomain], _alphaTarget);
      expect(defaultPrefs.writes, isEmpty);
      expect(defaultPrefs.clears, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'same workspace ID never crosses data domains and old generation receipt is ignored',
    (tester) async {
      _workspacePhone(tester);
      final prefs = _WorkspacePrefs()
        ..disk['domain-a'] = {'workspaceId': 'alpha', 'path': '/engine/alpha'};
      final late = Completer<Object?>();
      prefs.pendingRead = late.future;
      nativeMessenger.setMockMethodCallHandler(nativeChannel, prefs.handle);
      final old = _Rpc()..workspaceItems = [_workspace('alpha', 'Alpha', [])];
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('old-host', domain: 'domain-a'),
            createRpc: (_) => old,
          ),
        ),
      );
      await tester.pump();
      prefs.pendingRead = null;
      prefs.disk['domain-b'] = {'workspaceId': 'alpha', 'path': '/other-alpha'};
      final current = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])];
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('new-host', domain: 'domain-b', generation: 'boot-2'),
            createRpc: (_) => current,
          ),
        ),
      );
      await _settle(tester);
      late.complete({
        'domain': 'domain-a',
        'generation': 'boot-1',
        'target': {'workspaceId': 'alpha', 'path': '/engine/alpha'},
      });
      await _settle(tester);
      expect(_workspaceRequests(old), isEmpty);
      expect(_workspaceRequests(current), isEmpty);
      expect(find.byKey(const ValueKey('workspace-once-home')), findsOneWidget);
      current.creation = Future.value({'sessionId': 'explicit-new-domain'});
      await _chooseWorkspace(tester, 'Alpha');
      expect(_workspaceRequests(current), isEmpty);
      expect(prefs.writes, [
        {'domain': 'domain-b', 'generation': 'boot-2', 'target': _alphaTarget},
      ]);
      await _bootstrapCreate(tester);
      expect(_workspaceRequests(current), [_alphaRequest]);
      expect(_transport(tester).sessionId, 'explicit-new-domain');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('persistent default reuses an unsent session and its draft', (
    tester,
  ) async {
    nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'readDefaultWorkspace') {
        return {
          'domain': 'local-native-domain',
          'generation': 'boot-1',
          'target': {'workspaceId': 'alpha', 'path': '/engine/alpha'},
        };
      }
      return null;
    });
    final catalog = _Rpc()
      ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
      ..catalog = Future.value({
        'items': [_row('existing', blank: true)],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('persistent-default'),
          createRpc: (_) => catalog,
        ),
      ),
    );
    await _settle(tester);
    catalog.creation = Future.value({'sessionId': 'default-first'});
    await _ordinaryWorkspaceCreate(tester);
    final original = _transport(tester);
    expect(original.sessionId, 'default-first');
    await tester.enterText(find.byType(EditableText), 'Unsent draft');
    tester.testTextInput.hide();
    catalog.creation = Future.value({'sessionId': 'unexpected'});
    await _ordinaryWorkspaceCreate(tester);
    expect(_transport(tester), same(original));
    expect(find.text('Unsent draft'), findsOneWidget);
    expect(find.text('新建会话').hitTestable(), findsNothing);
    await _ordinaryWorkspaceCreate(tester);
    expect(_workspaceRequests(catalog), [_alphaRequest]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pinning a session lifts it above its group and back', (
    tester,
  ) async {
    _workspacePhone(tester);
    final catalog = _Rpc()
      ..workspaceItems = [
        _workspace('alpha', 'Alpha', ['one', 'two']),
      ]
      ..catalog = Future.value({
        'items': [
          _row('one', title: 'First chat'),
          _row('two', title: 'Second chat'),
        ],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(host: _host('pin'), createRpc: (_) => catalog),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu')));
    await _settle(tester);
    const second = ValueKey('session-row-two');
    expect(find.byKey(const ValueKey('session-section-pinned')), findsNothing);
    // A long press opens the same menu as the … button.
    await tester.longPress(find.byKey(second));
    await _settle(tester);
    await tester.tap(find.text('置顶会话'));
    await _settle(tester);
    expect(catalog.pinnedSessions, ['two']);
    final pinned = find.byKey(const ValueKey('session-section-pinned'));
    expect(pinned, findsOneWidget);
    double y(Finder f) => tester.getTopLeft(f).dy;
    expect(y(pinned), lessThan(y(find.byKey(second))));
    expect(y(find.byKey(second)), lessThan(y(find.text('Alpha'))));
    expect(find.byKey(const ValueKey('session-pinned-two')), findsOneWidget);
    // Listed once: no second copy under its workspace.
    expect(find.byKey(second), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('session-archive-menu-two')));
    await _settle(tester);
    await tester.tap(find.text('取消置顶'));
    await _settle(tester);
    expect(catalog.pinnedSessions, isEmpty);
    expect(pinned, findsNothing);
    expect(y(find.text('Alpha')), lessThan(y(find.byKey(second))));
    final pins = catalog.calls.where(
      (call) => call.endpoint.contains('inSession'),
    );
    expect(pins.map((call) => call.endpoint), [
      'workspace/pinSession',
      'workspace/unpinSession',
    ]);
    expect(pins.map((call) => call.args), [
      {
        'request': {'sessionId': 'two'},
      },
      {
        'request': {'sessionId': 'two'},
      },
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'archive and restore only the selected session without moving its group',
    (tester) async {
      _workspacePhone(tester);
      final catalog = _Rpc()
        ..workspaceItems = [
          _workspace('alpha', 'Alpha', ['one', 'two']),
        ]
        ..catalog = Future.value({
          'items': [
            _row('one', title: 'First chat'),
            _row('two', title: 'Second chat'),
          ],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('archive'), createRpc: (_) => catalog),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      final toggle = find.byKey(const ValueKey('sessions-archived-toggle'));
      const first = ValueKey('session-row-one');
      const second = ValueKey('session-row-two');
      final menu = find.byKey(const ValueKey('session-archive-menu-one'));
      await tester.tap(toggle);
      await _settle(tester);
      expect(find.text('没有已归档的会话'), findsOneWidget);
      expect(catalog.archivedSessions, isEmpty);
      await tester.tap(toggle);
      await _settle(tester);
      await tester.tap(menu);
      await _settle(tester);
      await tester.tap(find.text('归档会话'));
      await _settle(tester);
      expect(_transport(tester).sessionId, 'two');
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      expect(find.byKey(first), findsNothing);
      expect(find.byKey(second), findsOneWidget);
      expect(catalog.archivedSessions, {'one'});
      await tester.tap(toggle);
      await _settle(tester);
      expect(find.byKey(first), findsOneWidget);
      await tester.tap(find.byKey(first));
      await _settle(tester);
      expect(_transport(tester).sessionId, 'two');
      expect(menu.hitTestable(), findsOneWidget);
      expect(find.byKey(second), findsNothing);
      await tester.tap(menu);
      await _settle(tester);
      await tester.tap(find.text('取消归档'));
      await _settle(tester);
      expect(catalog.archivedSessions, isEmpty);
      expect(
        catalog.calls
            .where(
              (call) =>
                  call.endpoint.endsWith('archiveSession') ||
                  call.endpoint.endsWith('ArchiveSession'),
            )
            .map((call) => call.args),
        [
          {
            'request': {'sessionId': 'one'},
          },
          {
            'request': {'sessionId': 'one'},
          },
        ],
      );
      await tester.tap(toggle);
      await _settle(tester);
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('未分组'), findsNothing);
      expect(find.byKey(first), findsOneWidget);
      expect(find.byKey(second), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'archiving the open blank replaces it even when it is missing from the list',
    (tester) async {
      _workspacePhone(tester);
      final catalog = _Rpc()..creation = Future.value({'sessionId': 'blank'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('archive-blank'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_transport(tester).sessionId, 'blank');
      catalog.creation = Future.value({'sessionId': 'fresh'});
      catalog.archivedSessions.add('blank');
      catalog.workspaceStream!.add({
        'type': 'archived',
        'archivedSessionIds': ['blank'],
      });
      await _settle(tester);
      expect(_transport(tester).sessionId, 'fresh');
      await _ordinaryWorkspaceCreate(tester);
      expect(_transport(tester).sessionId, 'fresh');
      expect(_workspaceRequests(catalog), [_homeRequest, _homeRequest]);
      expect(catalog.archivedSessions, {'blank'});
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('delayed archive baseline rejects an archived handoff', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          if (call.method == 'initialSession') return 'old';
          return defaultPrefs.handle(call);
        });
    final catalog = _Rpc()
      ..holdWorkspaceBaseline = true
      ..archivedSessions = {'old'}
      ..catalog = Future.value({
        'items': [
          _row('old', title: 'Archived'),
          _row('active', title: 'Active'),
        ],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('archived-handoff'),
          createRpc: (_) => catalog,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ChatShell), findsNothing);
    catalog.emitWorkspaceBaseline();
    await _settle(tester);
    expect(_transport(tester).sessionId, 'active');
    expect(_workspaceRequests(catalog), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'empty session catalog waits for archive baseline before create',
    (tester) async {
      _workspacePhone(tester);
      final catalog = _Rpc()
        ..holdWorkspaceBaseline = true
        ..catalog = Future.value({'items': []})
        ..creation = Future.value({'sessionId': 'fresh'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('empty-catalog-delayed-archive'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(_workspaceRequests(catalog), isEmpty);
      expect(find.byType(ChatShell), findsNothing);

      catalog.emitWorkspaceBaseline();
      await _settle(tester);

      expect(_workspaceRequests(catalog), [_homeRequest]);
      expect(_transport(tester).sessionId, 'fresh');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('welcome selection creates once for the chosen workspace', (
    tester,
  ) async {
    defaultPrefs.disk[_localDomain] = _homeTarget;
    final catalog = _Rpc()
      ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
      ..catalog = Future.value({'items': []})
      ..creation = Future.value({'sessionId': 'initial'});
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('welcome-workspace'),
          createRpc: (_) => catalog,
        ),
      ),
    );
    await _settle(tester);

    List<Map<String, Object?>> creates() => catalog.calls
        .where((call) => call.endpoint == 'session/create')
        .map((call) => call.args)
        .toList();
    const homeRequest = {'request': <String, Object?>{}};
    const alphaRequest = {
      'request': {'workspaceId': 'alpha'},
    };
    expect(find.text('工作区：Home'), findsOneWidget);
    expect(creates(), [homeRequest]);
    await tester.tap(find.byKey(const ValueKey('welcome-workspace-capsule')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('welcome-workspace-glass')),
      findsOneWidget,
    );
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('工作区：Alpha'), findsOneWidget);
    expect(_transport(tester).sessionId, 'initial');
    expect(creates(), [homeRequest]);

    Future<void> createFromDrawer(String id) async {
      catalog.creation = Future.value({'sessionId': id});
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      await tester.tap(find.text('新建会话'));
      await _settle(tester);
    }

    await createFromDrawer('created-in-alpha');
    expect(_transport(tester).sessionId, 'created-in-alpha');
    expect(find.text('工作区：Alpha'), findsOneWidget);
    expect(creates(), [homeRequest, alphaRequest]);
    await createFromDrawer('second-in-alpha');
    expect(_transport(tester).sessionId, 'created-in-alpha');
    expect(creates(), [homeRequest, alphaRequest]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'new chats default to a real Host group when preference is unset',
    (tester) async {
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..creation = Future.value({'sessionId': 'grouped'});
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('first-workspace'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_workspaceRequests(catalog), [_alphaRequest]);
      expect(find.text('工作区：Alpha'), findsOneWidget);
      expect(defaultPrefs.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final waiting in [false, true]) {
    testWidgets(
      'new Home session after a prompt ${waiting ? 'in flight' : 'is accepted'}',
      (tester) async {
        final response = Completer<Object?>();
        final catalog = _Rpc()..creation = Future.value({'sessionId': 'first'});
        final chat = _Rpc()..promptReceipt = response.future;
        var peerCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: EngineHome(
              host: _host('prompt-then-new'),
              createRpc: (_) => peerCount++ == 0 ? catalog : chat,
            ),
          ),
        );
        await _settle(tester);
        final sent = _transport(tester).sendPrompt('First message');
        final settled = sent.then<void>((_) {}, onError: (Object _) {});
        await _settle(tester);
        expect(
          chat.calls.where((c) => c.endpoint == 'session/prompt'),
          hasLength(1),
        );
        if (!waiting) {
          response.complete({'accepted': true});
          await sent;
        }
        catalog.creation = Future.value({'sessionId': 'second'});
        await _ordinaryWorkspaceCreate(tester);
        expect(_workspaceRequests(catalog), [_homeRequest, _homeRequest]);
        expect(_transport(tester).sessionId, 'second');
        if (waiting) response.complete({'accepted': true});
        await settled;
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'late session creation keeps navigation and the persistent workspace selection',
    (tester) async {
      final pendingCreate = Completer<Object?>();
      final catalog = _Rpc()
        ..workspaceItems = [_workspace('alpha', 'Alpha', [])]
        ..catalog = Future.value({
          'items': [
            _row('initial-blank', blank: true, updatedAt: 2),
            _row('existing', title: 'Existing session'),
          ],
        })
        ..creation = pendingCreate.future;
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('workspace-create-navigation'),
            createRpc: (_) => catalog,
          ),
        ),
      );
      await _settle(tester);
      expect(_transport(tester).sessionId, 'initial-blank');
      await tester.tap(find.byKey(const ValueKey('welcome-workspace-capsule')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      await tester.tap(find.text('新建会话'));
      await _settle(tester);

      List<Map<String, Object?>> creates() => catalog.calls
          .where((call) => call.endpoint == 'session/create')
          .map((call) => call.args)
          .toList();
      const alphaRequest = {
        'request': {'workspaceId': 'alpha'},
      };
      expect(creates(), [alphaRequest]);
      final existingRow = find.byKey(const ValueKey('session-row-existing'));
      if (existingRow.hitTestable().evaluate().isEmpty) {
        await tester.tap(find.byKey(const ValueKey('session-menu')));
        await _settle(tester);
      }
      await tester.ensureVisible(existingRow);
      await tester.tap(existingRow);
      await _settle(tester);
      expect(_transport(tester).sessionId, 'existing');
      pendingCreate.complete({'sessionId': 'created-in-alpha'});
      await _settle(tester);
      expect(_transport(tester).sessionId, 'existing');

      catalog.creation = Future.value({'sessionId': 'second-in-alpha'});
      await tester.tap(find.byKey(const ValueKey('session-menu')));
      await _settle(tester);
      await tester.tap(find.text('新建会话'));
      await _settle(tester);
      expect(creates(), [alphaRequest, alphaRequest]);
      expect(_transport(tester).sessionId, 'second-in-alpha');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('blank mode reads the roster and commits a host selection', (
    tester,
  ) async {
    final catalog = _Rpc()
      ..presets = [
        {'id': 'normal', 'name': 'Host default', 'isDefault': true},
        {'id': 'creative', 'name': 'Creative', 'isDefault': false},
      ]
      ..catalog = Future.value({
        'items': [_row('blank', blank: true)],
      });
    final chat = _Rpc();
    var opens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('preset'),
          createRpc: (_) => opens++ == 0 ? catalog : chat,
        ),
      ),
    );
    await _settle(tester);
    expect(
      catalog.calls.singleWhere((c) => c.endpoint == 'agentPresets/list').args,
      isEmpty,
    );
    ChatShell shell() => tester.widget<ChatShell>(find.byType(ChatShell));
    expect(shell().agentPresets.map((row) => row.label), [
      'Host default',
      'Creative',
    ]);
    expect(shell().selectedAgentPresetId, 'normal');
    expect(shell().agentPresetLocked, isFalse);
    // The ready frame arrives after the shell has mounted and subscribed.
    await tester.pumpAndSettle();
    expect(chat.sessionStream, isNotNull);
    expect(shell().onSelectAgentPreset, isNotNull);
    final select = shell().onSelectAgentPreset!;
    expect(await select('not-advertised'), isFalse);
    final committed = Completer<String>();
    chat.selectedPreset = committed.future;
    final picker = find.byKey(const ValueKey('welcome-agent-preset'));
    bool optionSelected(String id) => tester
        .widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(ValueKey('welcome-agent-option-$id')),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Semantics && widget.properties.selected != null,
                ),
              )
              .first,
        )
        .properties
        .selected!;
    expect(optionSelected('normal'), isTrue);
    final capsule = tester.widget<Container>(
      find.byKey(const ValueKey('welcome-agent-capsule')),
    );
    expect((capsule.decoration! as BoxDecoration).border, isNull);
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: picker, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
    expect(find.text('Host default'), findsOneWidget);
    await tester.tap(find.text('Creative'));
    await tester.pumpAndSettle();
    expect(shell().selectedAgentPresetId, 'normal');
    expect(shell().onSelectAgentPreset, isNull);
    committed.complete('creative');
    await _settle(tester);
    expect(optionSelected('creative'), isTrue);
    expect(
      chat.calls.singleWhere((c) => c.endpoint == 'agentPresets/select').args,
      {'agentId': 'blank', 'agentPreset': 'creative'},
    );
    expect(shell().selectedAgentPresetId, 'creative');
    chat.sessionStream!.add(record(0, 'turn/start', {'turn': 1}));
    await _settle(tester);
    expect(shell().agentPresetLocked, isTrue);
    expect(shell().onSelectAgentPreset, isNull);
    expect(await select('normal'), isFalse);
    expect(
      chat.calls.where((c) => c.endpoint == 'agentPresets/select'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a retracted message comes back in the forked session composer', (
    tester,
  ) async {
    // Drafts belong to their Session. The retracted words must land in the
    // composer of the Session the rewind opened, not in the one left behind.
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    final writes = <Map<Object?, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readSessionDraft') return '';
      if (call.method == 'writeSessionDraft') {
        writes.add(call.arguments as Map<Object?, Object?>);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final peer = _Rpc()
      ..catalog = Future.value({
        'items': [_row('origin', title: 'Origin')],
      })
      ..sessionRecords['origin'] = [
        record(0, 'turn/start', {'turn': 1}),
        user(1, '撤回这一句'),
        record(2, 'turn/end', {
          'turn': 1,
          'reason': {'kind': 'completed'},
        }),
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(host: _host('retract'), createRpc: (_) => peer),
      ),
    );
    await _settle(tester);
    expect(_transport(tester).sessionId, 'origin');
    final retract = find.byKey(
      const ValueKey('message-retract-origin:event:1'),
    );
    // The connection banner grows the floating header; the transcript's top
    // padding follows one frame later. Tap once the button is clear of it.
    await tester.pump();
    await tester.ensureVisible(retract);
    await tester.tap(retract);
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('retract-confirm')));
    await _settle(tester);

    expect(_transport(tester).sessionId, 'child');
    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('composer-input')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, '撤回这一句');
    expect(writes, contains(equals({'id': 'child', 'text': '撤回这一句'})));
    expect(
      writes.where((w) => w['id'] == 'origin' && w['text'] == '撤回这一句'),
      isEmpty,
      reason: 'the Session left behind keeps its own draft',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('late draft hydration keeps text typed in the mounted composer', (
    tester,
  ) async {
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    final read = Completer<String>();
    final writes = <Map<Object?, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readSessionDraft') return read.future;
      if (call.method == 'writeSessionDraft') {
        writes.add(call.arguments as Map<Object?, Object?>);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final peer = _Rpc()
      ..catalog = Future.value({
        'items': [_row('draft-session', title: 'Draft session')],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(host: _host('draft'), createRpc: (_) => peer),
      ),
    );
    await _settle(tester);
    final input = find.byKey(const ValueKey('composer-input'));
    await tester.enterText(input, 'Fresh draft');
    await tester.pump();
    read.complete('Saved draft');
    await _settle(tester);
    expect(find.text('Fresh draft'), findsOneWidget);
    expect(writes, [
      {'id': 'draft-session', 'text': 'Fresh draft'},
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an empty catalogue starts a blank Session with no directory form',
    (tester) async {
      final peer = _Rpc();
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('blank'), createRpc: (_) => peer),
        ),
      );
      await _settle(tester);
      expect(find.byType(ChatShell), findsOneWidget);
      expect(_transport(tester).sessionId, 'parent');
      expect(_transport(tester).enableInteractions, isTrue);
      // The Host owns the working directory: nothing is invented here, so the
      // request carries no cwd and the UI never asks for a path.
      expect(peer.calls.lastWhere((c) => c.endpoint == 'session/create').args, {
        'request': <String, Object?>{},
      });
      expect(find.byKey(const ValueKey('engine-cwd')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      expect(peer.closed, isTrue);
    },
  );

  testWidgets(
    'the catalogue opens its newest Session directly, without a picker',
    (tester) async {
      final peer = _Rpc()
        ..catalog = Future.value({
          'items': [
            _row('older', title: '旧对话', updatedAt: 1),
            _row('newer', title: '新对话', updatedAt: 9),
          ],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('direct'), createRpc: (_) => peer),
        ),
      );
      await _settle(tester);
      expect(find.byType(ChatShell), findsOneWidget);
      expect(_transport(tester).sessionId, 'newer');
      expect(peer.calls.where((c) => c.endpoint == 'session/create'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('direct retries survive queue reconstruction without automatic replay', () async {
    String? ticket;
    Uint8List? fingerprintInput;
    var denyWrite = false;
    var denyList = false;
    nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      final args = call.arguments as Map;
      switch (args['action']) {
        case 'list':
          if (denyList) throw PlatformException(code: 'cannot-list');
          return {'ids': <String>[], 'receipt': ticket};
        case 'prepare':
          if (denyWrite) return false;
          expect(args['previous'], ticket);
          if (ticket != null && args['retry'] == true) {
            expect(args['body'], orderedEquals(fingerprintInput!));
            return ticket;
          }
          fingerprintInput = args['body'] as Uint8List;
          ticket = args['id'] as String;
          return ticket;
        case 'complete':
          expect(args['id'], ticket);
          ticket = null;
          return true;
        default:
          throw StateError('Unexpected sender action');
      }
    });
    Future<ChatController> open(_DeliveryTransport host) async {
      final queue = SessionPromptQueue(journal: NativePromptJournal('local', 'test'));
      await queue.ready;
      final controller = ChatController(host, queue: queue);
      await controller.start();
      return controller;
    }
    final original = _DeliveryTransport()..loseReceipt = true;
    final first = await open(original);
    expect(await first.sendPrompt('lost'), isFalse);
    final id = original.sent.single.requestId;
    expect(ticket, id);
    first.dispose();

    final next = _DeliveryTransport();
    denyList = true;
    final second = await open(next);
    addTearDown(second.dispose);
    expect(second.queueRestoreFailed, isTrue);
    expect(second.canSend, isFalse);
    expect(await second.sendPrompt('lost'), isFalse);
    await second.retryQueueRestore();
    expect(await second.sendPrompt('lost', steer: true), isFalse);
    expect(next.sent, isEmpty);
    expect(ticket, id);
    denyList = false;
    await second.retryQueueRestore();
    expect(second.queueRestoreFailed, isFalse);
    expect(next.sent, isEmpty);
    expect(second.hasReceipt, isTrue);
    expect(await second.sendPrompt('lost'), isTrue);
    expect(next.sent.single.requestId, id);
    expect(ticket, isNull);
    expect(await second.sendPrompt('lost'), isTrue);
    expect(next.sent.last.requestId, isNot(id));
    next.loseReceipt = true;
    expect(await second.sendPrompt('new draft'), isFalse);
    final unconfirmed = ticket;
    await second.forgetReceipt();
    expect(ticket, isNull);
    next.loseReceipt = false;
    expect(await second.sendPrompt('new draft'), isTrue);
    expect(next.sent.last.requestId, isNot(unconfirmed));
    denyWrite = true;
    expect(await second.sendPrompt('blocked'), isFalse);
    expect(next.sent.last.text, 'new draft');
    denyWrite = false;

    // Lose a steering receipt, rebuild the journal, then re-select the
    // same bytes through a new file handle after the turn has ended.
    PromptAttachment attachment(String handle) => PromptAttachment(
      id: handle, name: 'doc.txt', bytes: Uint8List.fromList([5, 6, 7]),
    );
    final steering = _DeliveryTransport()..loseReceipt = true;
    final third = await open(steering);
    steering.frames.add(const ChatEvent.delta(
      generation: 1, sequence: 1, messageId: 'stream', role: ChatRole.assistant,
      text: 'running', done: false,
    ));
    third.addAttachments([attachment('first-handle')]);
    expect(await third.sendPrompt('plus file', steer: true), isFalse);
    final prior = steering.sent.single;
    expect(prior.steer, isTrue);
    expect(ticket, prior.requestId);
    third.dispose();
    final fresh = _DeliveryTransport();
    final fourth = await open(fresh);
    addTearDown(fourth.dispose);
    expect(fourth.attachments, isEmpty);
    expect(fresh.sent, isEmpty);
    fourth.addAttachments([attachment('new-handle')]);
    expect(await fourth.sendPrompt('plus file'), isTrue);
    expect(fresh.sent.single.steer, isFalse);
    expect(fresh.sent.single.requestId, prior.requestId);
    expect(ticket, isNull);
  });

  test('a failed directory read must not downgrade to a missing bridge', () async {
    Object? reply = {'ids': null, 'receipt': null};
    nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async => reply);
    final queue = SessionPromptQueue(journal: NativePromptJournal('local', 'test'));
    await queue.ready;
    expect(queue.restorationFailed, isTrue);
    reply = null;
    await queue.retryRestore();
    expect(queue.restorationFailed, isTrue);
    reply = {'ids': <String>[], 'receipt': 'native-q-1'};
    await queue.retryRestore();
    expect(queue.restorationFailed, isFalse);
    expect(queue.hasReceipt, isTrue);
    expect(queue.tracksDelivery, isTrue);
  });

  test('damaged outbox row stays on disk, good and new records remain usable', () async {
    final disk = <String, Uint8List>{};
    nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      final args = call.arguments as Map;
      if (args['action'] == 'list') return disk.keys.toList();
      final key = args['id'] as String;
      if (args['action'] == 'read') return disk[key];
      if (args['action'] == 'save') {
        disk[key] = args['payload'] as Uint8List;
        return true;
      }
      throw StateError('Unexpected method');
    });
    PromptSubmission item(String text) => PromptSubmission(
      requestId: PromptSubmission.nextRequestId(),
      text: text, permission: ComposerPermission.readOnly, modelId: null,
    );
    final journal = NativePromptJournal('d', 's');
    await journal.save(item('first'));
    await journal.save(item('second'));
    final firstKey = disk.keys.first;
    final original = disk[firstKey]!;
    disk[firstKey] = Uint8List(0);
    final queue = SessionPromptQueue(journal: NativePromptJournal('d', 's'));
    await queue.ready;
    expect(queue.restorationFailed, isFalse);
    expect(queue.unreadable, 1);
    expect(queue.items.single.text, 'second');
    expect(await queue.enqueue(item('third')), isTrue);
    expect(disk[firstKey], isEmpty);
    disk[firstKey] = original;
    await queue.retryRestore();
    expect(queue.unreadable, 0);
    expect(queue.items.map((item) => item.text), ['first', 'second', 'third']);
  });

  test('a late enqueue clears only the submitted revision of the original draft', () {
    final draft = ComposerDraft(initialText: 'A');
    final accepted = draft.clearOnAcceptance('A');
    accepted();
    expect(draft.text, isEmpty);
    draft.record('A');
    final stale = draft.clearOnAcceptance('A');
    draft.record('B');
    draft.record('A');
    stale();
    expect(draft.text, 'A');
    final afterClosing = draft.clearOnAcceptance('A');
    draft.dispose();
    afterClosing();
  });

  test('queued drafts recover their files and ticket before manual dispatch', () async {
    final disk = <String, Uint8List>{};
    var reject = false;
    nativeMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      expect(call.method, 'queuedPrompt');
      final args = call.arguments as Map;
      expect(args['domain'], 'device');
      expect(args['sessionId'], 'local');
      if (args['action'] == 'list') return disk.keys.toList();
      final id = args['id'] as String;
      switch (args['action']) {
        case 'save':
          if (reject) return false;
          disk[id] = args['payload'] as Uint8List;
          return true;
        case 'read':
          return disk[id];
        case 'remove':
          expect(args['shared'], ['batch/0']);
          disk.remove(id);
          return true;
        default:
          throw StateError('Unexpected queue method');
      }
    });
    SessionPromptQueue open() => SessionPromptQueue(
      journal: NativePromptJournal('device', 'local'),
    );
    final first = open();
    final item = PromptSubmission(
      requestId: PromptSubmission.nextRequestId(),
      text: '保留待发',
      modelId: 'model',
      reasoningEffort: 'high',
      permission: ComposerPermission.readOnly,
      applyPermission: false,
      attachments: [
        PromptAttachment(id: 'shared:batch/0', name: '记录.txt', bytes: Uint8List.fromList([1, 2, 3])),
      ],
    );
    reject = true;
    expect(await first.enqueue(item), isFalse);
    expect(first.items, isEmpty);
    reject = false;
    expect(await first.enqueue(item), isTrue);
    expect(disk, hasLength(1));
    final second = open();
    await second.ready;
    final restored = second.items.single;
    expect(second.sending, isFalse);
    expect(restored.requestId, item.requestId);
    expect(restored.asSteer().requestId, item.requestId);
    expect(restored.text, item.text);
    expect(restored.applyPermission, isFalse);
    expect(restored.attachments.single.bytes, [1, 2, 3]);
    expect(restored.attachments.single.name, '记录.txt');
    expect(second.begin(), same(restored));
    await second.finish(restored, error: 'unconfirmed');
    expect(disk, hasLength(1));
    expect(second.begin(), same(restored));
    await second.finish(restored);
    expect(disk, isEmpty);
    expect(second.items, isEmpty);
  });

  testWidgets(
    'a local queue follows its session through the drawer and lost receipts',
    (tester) async {
      final catalog = _Rpc()
        ..catalog = Future.value({
          'items': [
            _row('A', title: 'First', updatedAt: 2),
            _row('B', title: 'Second'),
          ],
        });
      final peers = <_Rpc>[];
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(
            host: _host('queue'),
            createRpc: (_) {
              final peer = peers.isEmpty
                  ? catalog
                  : (_Rpc()
                      ..sessionValues = {
                        'permissions': {'currentValue': 'read-only'},
                      });
              peers.add(peer);
              return peer;
            },
          ),
        ),
      );
      await _settle(tester);
      Future<void> open(String id) async {
        await tester.tap(find.byKey(const ValueKey('session-menu')));
        await _settle(tester);
        await tester.tap(find.byKey(ValueKey('session-row-$id')));
        await _settle(tester);
        expect(_transport(tester).sessionId, id);
      }

      final shell = find.byType(ChatShell);
      final original = tester.widget<ChatShell>(shell).controller;
      await original.queuePrompt('only for A');
      await original.queuePrompt('second draft');
      await original.queuePrompt('discard third draft');
      await tester.pump();
      await tester.tap(find.byTooltip('移除待发消息'));
      await _settle(tester);
      await tester.tap(find.text('discard third draft'));
      await _settle(tester);
      expect(original.state.queuedPrompts, ['only for A', 'second draft']);
      await tester.tap(find.byTooltip('移除待发消息'));
      await _settle(tester);
      await tester.tap(
        find.widgetWithText(PopupMenuItem<PromptSubmission>, 'second draft'),
      );
      await _settle(tester);
      await open('B');
      expect(
        tester.widget<ChatShell>(shell).controller.state.queuedPrompts,
        isEmpty,
      );
      await open('A');
      expect(find.text('only for A'), findsOneWidget);
      List<Map<String, Object?>> attempts() => peers
          .expand((p) => p.calls)
          .where((c) => c.endpoint == 'session/prompt')
          .map((c) => c.args['request'] as Map<String, Object?>)
          .toList();
      expect(attempts(), isEmpty);
      peers.last.promptReceipt = Future.value({});
      await tester.tap(find.widgetWithText(TextButton, '发送下一条'));
      await _settle(tester);
      expect(attempts(), hasLength(1));
      await open('B');
      await open('A');
      expect(find.textContaining('尚未确认'), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, '发送下一条'));
      await _settle(tester);
      expect(attempts().map((r) => r['sessionId']), ['A', 'A']);
      expect(attempts().map((r) => r['requestId']).toSet(), hasLength(1));
      expect(find.byKey(const ValueKey('queue-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    },
  );

  testWidgets('the drawer lists Sessions by title only and switches', (
    tester,
  ) async {
    final catalog = _Rpc()
      ..catalog = Future.value({
        'items': [
          _row('first', title: '整理一下周报', updatedAt: 2),
          _row('second', title: '排查构建失败', updatedAt: 1),
        ],
      });
    final peers = <_Rpc>[catalog];
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('drawer'),
          createRpc: (_) {
            // The home's own catalogue peer is the one prepared above; every
            // conversation gets a fresh peer.
            if (peers.length == 1) return catalog;
            final peer = _Rpc();
            peers.add(peer);
            return peer;
          },
        ),
      ),
    );
    await _settle(tester);
    expect(_transport(tester).sessionId, 'first');
    await tester.tap(find.byKey(const ValueKey('session-menu')));
    await _settle(tester);
    expect(find.byType(Drawer), findsOneWidget);
    // Human names only: rows render a title, never a Session identity or cwd.
    final labels = tester
        .widgetList<OverflowTitle>(find.byType(OverflowTitle))
        .map((title) => title.text)
        .toList();
    expect(labels, containsAll(['整理一下周报', '排查构建失败']));
    expect(
      labels.any(
        (label) =>
            label.contains('session') || label.contains('/engine/project'),
      ),
      isFalse,
    );
    expect(find.textContaining('/engine/project'), findsNothing);
    expect(find.textContaining('session-'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('session-row-second')));
    await _settle(tester);
    expect(_transport(tester).sessionId, 'second');
    expect(peers.first.closed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    expect(peers.every((p) => p.closed), isTrue);
  });

  testWidgets(
    'sessions that require migration are skipped, never opened blind',
    (tester) async {
      final peer = _Rpc()
        ..catalog = Future.value({
          'items': [_row('locked', title: '待迁移', openable: false)],
        });
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('locked'), createRpc: (_) => peer),
        ),
      );
      await _settle(tester);
      expect(_transport(tester).sessionId, 'parent');
      expect(find.byKey(const ValueKey('engine-cwd')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'an unreadable catalogue retries automatically and invents no Session',
    (tester) async {
      final peer = _Rpc()..failCatalog = true;
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('broken'), createRpc: (_) => peer),
        ),
      );
      await _settle(tester);
      expect(find.byType(ChatShell), findsNothing);
      expect(find.textContaining('会话列表读取失败'), findsOneWidget);
      expect(peer.calls.where((c) => c.endpoint == 'session/create'), isEmpty);
      peer.failCatalog = false;
      expect(
        find.byKey(const ValueKey('engine-bootstrap-retry')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      expect(find.byType(ChatShell), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a blank Session that cannot be created keeps the failure visible',
    (tester) async {
      final peer = _Rpc()..failCreation = true;
      await tester.pumpWidget(
        MaterialApp(
          home: EngineHome(host: _host('nofail'), createRpc: (_) => peer),
        ),
      );
      await _settle(tester);
      expect(find.byType(ChatShell), findsNothing);
      expect(find.textContaining('新建会话失败'), findsOneWidget);
      expect(find.byKey(const ValueKey('engine-bootstrap-retry')), findsOne);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('host status updates without opening a new connection', (
    tester,
  ) async {
    var count = 0;
    Widget app(String state) => MaterialApp(
      home: EngineHome(
        host: HostInfo(webUrl: '', state: state, available: false),
        createRpc: (_) {
          count++;
          return _Rpc();
        },
      ),
    );
    await tester.pumpWidget(app('starting'));
    await _settle(tester);
    await tester.pumpWidget(app('failed'));
    await _settle(tester);
    expect(find.text('引擎状态：failed'), findsOneWidget);
    expect(count, 0);
  });

  testWidgets('unavailable native home never opens RPC', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('unused', available: false),
          createRpc: (_) {
            opened++;
            return _Rpc();
          },
        ),
      ),
    );
    await _settle(tester);
    expect(opened, 0);
    expect(find.textContaining('等待本机引擎'), findsOneWidget);
    expect(find.byKey(const ValueKey('engine-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('engine-web')), findsOneWidget);
  });

  testWidgets('rotation drops a late catalogue and closes the old peer', (
    tester,
  ) async {
    final pending = Completer<Object?>();
    final old = _Rpc()..catalog = pending.future;
    final fresh = _Rpc()
      ..catalog = Future.value({
        'items': [_row('fresh', title: '新的对话')],
      });
    DshRpcConnection factory(String url) => url.contains('old') ? old : fresh;
    Widget app(HostInfo host) => MaterialApp(
      home: EngineHome(host: host, createRpc: factory),
    );
    await tester.pumpWidget(app(_host('old')));
    await _settle(tester);
    await tester.pumpWidget(app(_host('new')));
    await _settle(tester);
    pending.complete({
      'items': [_row('stale', title: '过期对话')],
    });
    await _settle(tester);
    expect(old.closed, isTrue);
    expect(_transport(tester).sessionId, 'fresh');
    await tester.pumpWidget(app(_host('third', available: false)));
    await _settle(tester);
    expect(fresh.closed, isTrue);
    expect(find.byType(ChatShell), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('home settings reuse the shared settings page', (tester) async {
    final peer = _Rpc()..failCatalog = true;
    final settings = SettingsController(FakeService());
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScope(
          controller: settings,
          child: EngineHome(host: _host('settings'), createRpc: (_) => peer),
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('engine-settings')));
    await _settle(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(peer.calls.where((c) => c.endpoint == 'session/create'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });

  testWidgets('delayed handoff keeps the exact initial session', (
    tester,
  ) async {
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var initialSessionCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'initialSession') {
        initialSessionCalls++;
        return Future<String>.delayed(
          const Duration(milliseconds: 650),
          () => 'A',
        );
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final peer = _Rpc()
      ..catalog = Future.value({
        'items': [
          _row('B', title: 'Other session'),
          _row('A', title: 'Handed-off session'),
        ],
      });
    await tester.pumpWidget(
      MaterialApp(
        home: EngineHome(
          host: _host('delayed-handoff'),
          createRpc: (_) => peer,
        ),
      ),
    );
    // At 600ms the timed-out read must leave the home pending; the handoff
    // resolves at 650ms and is consumed by the scheduled retry.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ChatShell), findsNothing);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pumpAndSettle();

    expect(_transport(tester).sessionId, 'A');
    expect(initialSessionCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stub home explicitly requires Android', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: stub.buildEngineHome(HostInfo.preview)),
    );
    expect(find.textContaining('Android'), findsWidgets);
    expect(find.byType(ChatShell), findsNothing);
  });
}
