import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/main.dart';
import 'package:dsh_native_chat/src/bridge/engine_sessions_native.dart';
import 'package:dsh_native_chat/src/model/settings_model.dart';
import 'package:dsh_native_chat/src/state/settings_controller.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_settings_service.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_detail_pages.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_home.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_scope.dart';

class _AccountRpc extends DshRpcConnection {
  _AccountRpc() : super(webUrl: 'http://127.0.0.1:1234/?token=test');

  Map<String, Object?> state = {
    'status': 'credential-stored',
    'links': {'usageUrl': 'https://platform.deepseek.com/usage'},
    'attempt': null,
  };
  Object? profile;
  bool signOutDuringProfileRead = false;
  final discoveryRequests = <Map<String, Object?>>[];

  @override
  Future<Object?> call(String endpoint, Map<String, Object?> arguments) async {
    if (endpoint == 'account/getState') return state;
    if (endpoint == 'account/getProfile') {
      if (signOutDuringProfileRead) {
        signOutDuringProfileRead = false;
        state = {'status': 'signed-out', 'attempt': null, 'links': {}};
        return null;
      }
      if (profile is List) {
        final outcomes = profile as List<Object?>;
        return outcomes.removeAt(0);
      }
      return profile;
    }
    if (endpoint == 'session/list') return {'items': []};
    if (endpoint == 'llm/discoverModels') {
      discoveryRequests.add(arguments['request'] as Map<String, Object?>);
      return [
        {'id': 'discovered-model'},
      ];
    }
    return null;
  }

  @override
  Future<void> close() async {}
}

class _RaceService implements SettingsService, CancelableSignIn {
  final signInGate = Completer<void>();
  final cancelGate = Completer<void>();
  AccountProfile? profile;

  @override
  bool get isDemo => false;

  @override
  Future<AccountProfile?> loadProfile() async => profile;

  @override
  Future<UsageHistory> loadUsage() async => UsageHistory(
    days: const [],
    from: DateTime(2026, 1, 1),
    through: DateTime(2026, 1, 1),
  );

  @override
  Future<void> signIn() => signInGate.future;

  @override
  Future<void> cancelSignIn() async {
    await cancelGate.future;
    profile = const AccountProfile(id: 'committed', displayName: '已完成授权');
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<void> close() async {}
}

class _ProviderService extends EngineUnavailableSettingsService
    implements ModelProviderSettings {
  _ProviderService({this.route = 'existing-route'});

  final String route;
  final discoveredProviders = <String?>[];

  ModelProviderProfile get profile => ModelProviderProfile(
    route: route,
    api: 'openai-completions',
    baseUrl: 'http://127.0.0.1:8000/v1',
    models: ['existing-model'],
  );

  @override
  Future<ProviderSettingsSnapshot?> loadModelProviders() async => (
    revision: 1,
    writable: true,
    providers: [profile],
  );

  @override
  Future<void> addModelProvider(
    ProviderSettingsSnapshot snapshot,
    ModelProviderProfile profile,
  ) async {}

  @override
  Future<void> updateModelProvider(
    ProviderSettingsSnapshot snapshot,
    ModelProviderProfile profile,
  ) async {}

  @override
  Future<void> removeModelProvider(
    ProviderSettingsSnapshot snapshot,
    String route,
  ) async {}

  @override
  Future<List<String>> discoverProviderModels({
    required String baseUrl,
    required String api,
    String? apiKey,
    String? provider,
  }) async {
    discoveredProviders.add(provider);
    return ['existing-model', 'discovered-model'];
  }

  @override
  Future<void> setModelProviderKey(String reference, String value) async {}
}

class _ServiceSwitchHarness extends StatefulWidget {
  const _ServiceSwitchHarness({
    required this.first,
    required this.second,
  });

  final _ProviderService first, second;

  @override
  State<_ServiceSwitchHarness> createState() => _ServiceSwitchHarnessState();
}

class _ServiceSwitchHarnessState extends State<_ServiceSwitchHarness> {
  late SettingsController _settings = SettingsController(widget.first);

  void switchService() {
    setState(() {
      _settings.dispose();
      _settings = SettingsController(widget.second);
    });
  }

  @override
  void dispose() {
    _settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsScope(
    controller: _settings,
    child: MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () =>
                showSettingsDestination(context, SettingsDestination.models),
            child: const Text('open settings'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('standalone settings entry does not bootstrap a chat session', (
    tester,
  ) async {
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'engineInfo') {
            return {
              'state': 'Healthy',
              'available': true,
              'webUrl': 'http://127.0.0.1:1/?token=test',
              'workspaceDomain': 'test',
              'workspaceGeneration': '1',
            };
          }
          if (call.method == 'consumeInitialSettings') {
            return {'destination': 'home'};
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(const DshApp(preview: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.byType(EngineHome), findsNothing);
    expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
    expect(calls, isNot(contains('initialSession')));
    expect(calls, isNot(contains('setSession')));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a null profile reply after sign-out clears the cached identity', () async {
    final rpc = _AccountRpc();
    final service = NativeSettingsService(
      rpc: rpc,
      callbackOrigin: Uri.parse('http://127.0.0.1:1234'),
      openBrowser: (_) async => false,
    );
    final controller = SettingsController(
      service,
      initialProfile: const AccountProfile(
        id: 'cached',
        displayName: '已缓存资料',
      ),
    );

    rpc.state = {
      'status': 'credential-stored',
      'attempt': null,
      'links': {'usageUrl': 'https://platform.deepseek.com/usage'},
    };
    rpc.signOutDuringProfileRead = true;
    await controller.refresh();

    expect(controller.profile, isNull);
    expect(controller.error, isNull);
    controller.dispose();
  });

  test('native model discovery includes the edited provider route', () async {
    final rpc = _AccountRpc();
    final service = NativeSettingsService(
      rpc: rpc,
      callbackOrigin: Uri.parse('http://127.0.0.1:1234'),
      openBrowser: (_) async => false,
    );

    await service.discoverProviderModels(
      baseUrl: 'http://127.0.0.1:8000/v1',
      api: 'openai-completions',
      provider: 'existing-route',
    );

    expect(
      rpc.discoveryRequests.single['provider'],
      'existing-route',
    );
    await service.close();
  });

  test('cancel reconciles account state when the engine already committed', ()
      async {
    final service = _RaceService();
    final controller = SettingsController(service);
    final login = controller.signIn();
    final cancel = controller.cancelSignIn();

    service.cancelGate.complete();
    await cancel;
    service.signInGate.complete();
    await login;

    expect(controller.profile?.id, 'committed');
    expect(controller.busy, isFalse);
    controller.dispose();
  });

  testWidgets('model discovery identifies the provider being edited', (
    tester,
  ) async {
    final service = _ProviderService();
    await tester.pumpWidget(
      MaterialApp(
        home: ModelConfigurationPage(controller: null, providers: service),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider-edit-existing-route')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider-discover')));
    await tester.pumpAndSettle();

    expect(service.discoveredProviders, ['existing-route']);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider-edit-existing-route')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('provider-url')),
      'https://other.example/v1',
    );
    await tester.tap(find.byKey(const ValueKey('provider-discover')));
    await tester.pumpAndSettle();

    expect(
      service.discoveredProviders,
      ['existing-route', null],
      reason: 'changed destinations must not reuse saved provider credentials',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('model page rebinds after the active engine service changes', (
    tester,
  ) async {
    final first = _ProviderService();
    final second = _ProviderService(route: 'replacement-route');
    await tester.pumpWidget(
      _ServiceSwitchHarness(
        first: first,
        second: second,
      ),
    );
    await tester.tap(find.text('open settings'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('provider-edit-existing-route')),
      findsOneWidget,
    );

    final state = tester.state<_ServiceSwitchHarnessState>(
      find.byType(_ServiceSwitchHarness),
    );
    state.switchService();
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('provider-edit-replacement-route')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
