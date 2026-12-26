import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/chat_reducer.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/state/session_prompt_queue.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dsh_rpc_connection_test.dart' show LoopbackDshHost, RpcRequest;
import 'dsh_session_projection_test.dart'
    show snapshot, user, assistant, record;

Map<String, Object?> args(RpcRequest r) =>
    Map<String, Object?>.from((r.envelope['payload'] as Map)['args'] as Map);
Map<String, Object?> request(RpcRequest r) =>
    Map<String, Object?>.from(args(r)['request'] as Map);

void main() {
  test('native interactions project, reply and withdraw through the parent sequence', () async {
    final host = LoopbackDshHost();
    await host.start();
    final rpc = DshRpcConnection(webUrl: host.webUrl);
    final live = NativeSessionTransport(
      rpc: rpc,
      sessionId: 'parent',
      enableInteractions: true,
    );
    var state = ChatState.empty();
    final changes = StreamController<ChatState>.broadcast(sync: true);
    final events = <ChatEvent>[];
    final sub = live.events.listen((e) {
      events.add(e);
      state = ChatReducer.apply(state, e);
      changes.add(state);
    });
    addTearDown(() async {
      await live.close();
      await sub.cancel();
      await changes.close();
      await host.close();
    });
    Future<void> until(bool Function(ChatState) predicate) async {
      if (!predicate(state))
        await changes.stream
            .firstWhere(predicate)
            .timeout(const Duration(seconds: 3));
    }

    host.onFrame = (r) {
      if (r.frame['type'] != 'open') return;
      if (r.frame['endpoint'] == r'$events') {
        host.item(r, {
          'type': 'ready',
          'clientId': 'owner',
          'host': {'home': '/home'},
        });
      } else {
        host.item(r, snapshot(0, [user(0, 'initial')]));
      }
    };
    host.onCall = (r) async => switch (r.endpoint) {
      'session/state' => {
        'cursor': 0,
        'active': true,
        'running': false,
        'queue': [],
        'pendingInput': [],
      },
      'session/projections' => {
        'kind': 'sequenced',
        'asOfSeq': 0,
        'values': {'subagentCatalog': []},
      },
      _ => null,
    };
    await live.connect();
    await until((s) => s.messages.isNotEmpty);
    final channel = await host.waitFrame(
      (r) => r.frame['type'] == 'open' && r.frame['endpoint'] == r'$events',
    );
    void approval(String id) => host.item(channel, {
      'type': 'waterfall',
      'event': 'approval/request',
      'eventId': id,
      'agentId': 'parent',
      'request': {'toolName': 'write', 'reason': 'Write file'},
    });
    approval('a1');
    await until((s) => s.approval != null);
    await live.approve(state.approval!.requestId);
    await until((s) => s.approval == null);
    expect(
      args(
        host.requests.lastWhere((r) => r.endpoint == r'$events/result'),
      )['outcome'],
      {'kind': 'result', 'value': 'allowed-once'},
    );
    approval('reject-me');
    await until((s) => s.approval != null);
    await live.rejectApproval(state.approval!.requestId);
    await until((s) => s.approval == null);
    expect(
      args(host.requests.lastWhere((r) => r.endpoint == r'$events/result')),
      containsPair('outcome', {'kind': 'result', 'value': 'rejected'}),
    );
    expect(host.requests.where((r) => r.endpoint == 'session/cancel'), isEmpty);
    host.item(channel, {
      'type': 'waterfall',
      'event': 'user-questions/request',
      'eventId': 'q1',
      'agentId': 'parent',
      'request': {
        'questions': [
          {
            'id': 'question',
            'question': 'Choose',
            'multiSelect': true,
            'options': [
              {'label': 'Alpha'},
              {'label': 'Beta'},
            ],
          },
        ],
      },
    });
    await until((s) => s.question != null);
    final id = state.question!.requestId;
    expect(state.question!.draftKey, isNotNull);
    await live.answerQuestion(
      id,
      QuestionAnswer(selected: ['Alpha'], custom: 'and check Gamma'),
    );
    await until((s) => s.question == null);
    expect(
      args(
        host.requests.lastWhere((r) => r.endpoint == r'$events/result'),
      )['outcome'],
      {
        'kind': 'result',
        'value': {
          'answers': [
            {
              'id': 'question',
              'selected': ['Alpha'],
              'custom': 'and check Gamma',
            },
          ],
        },
      },
    );
    approval('a2');
    await until((s) => s.approval != null);
    final cancelled = state.approval!.requestId;
    host.item(channel, {'type': 'cancel', 'eventId': 'a2'});
    await until((s) => s.approval == null);
    await expectLater(live.approve(cancelled), throwsA(isA<DshRpcException>()));
    expect(state.needsResync, isFalse);
    expect(events.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
  });

  late LoopbackDshHost host;
  late DshRpcConnection rpc;
  late NativeSessionTransport transport;
  late ChatState state;
  late List<ChatEvent> events;
  late StreamController<ChatState> changed;
  late StreamSubscription<ChatEvent> subscription;
  late List<String> presets;
  Future<ChatState> until(bool Function(ChatState) test) => test(state)
      ? Future.value(state)
      : changed.stream.firstWhere(test).timeout(const Duration(seconds: 4));
  setUp(() async {
    host = LoopbackDshHost();
    await host.start();
    rpc = DshRpcConnection(webUrl: host.webUrl);
    transport = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
    state = ChatState.empty();
    events = [];
    changed = StreamController<ChatState>.broadcast(sync: true);
    subscription = transport.events.listen((event) {
      events.add(event);
      state = ChatReducer.apply(state, event);
      changed.add(state);
    });
    presets = ['read-only', 'workspace-write', 'danger-full-access'];
    host.onCall = (r) async => switch (r.endpoint) {
      'session/list' => {
        'items': [
          {'sessionId': 'parent', 'title': 'session'},
        ],
      },
      'models/catalog' => {
        'default': {'provider': 'provider', 'model': 'm'},
        'groups': [
          {
            'id': 'provider',
            'name': 'Provider',
            'models': [
              {
                'id': 'm',
                'name': 'Visible Model',
                'description': 'real catalog model',
                'reasoning': {
                  'efforts': [
                    {'id': 'low', 'name': 'Low'},
                    {'id': 'high', 'name': 'High'},
                  ],
                  'defaultEffort': 'low',
                },
              },
            ],
          },
        ],
        'failures': [],
      },
      'permissionPresets/catalog' => {
        'options': [
          for (final p in presets) {'value': p, 'name': p},
        ],
        'defaultOptions': [],
        'defaultPreset': 'workspace-write',
      },
      'commands/execute' => {
        'commandId': 'command-1',
        'result': {'kind': 'success', 'text': 'preset selected'},
      },
      'session/selectModel' => {
        'selected': {'provider': 'provider', 'model': 'm'},
      },
      'session/state' => {
        'cursor': 0,
        'active': true,
        'running': false,
        'queue': [],
        'pendingInput': [],
      },
      'session/projections' => {
        'kind': 'sequenced',
        'asOfSeq': 0,
        'values': {'subagentCatalog': []},
      },
      'session/events' => {
        'cursor': 0,
        'records': [user(0, 'history')],
        'hasMore': false,
      },
      'session/prompt' || 'session/cancel' => {'accepted': true},
      _ => null,
    };
    host.onFrame = (r) {
      if (r.frame['type'] == 'open')
        host.item(r, snapshot(0, [user(0, 'initial')]));
    };
  });
  tearDown(() async {
    await transport.close();
    await subscription.cancel();
    await rpc.close();
    await host.close();
    await changed.close();
  });

  test('same official model stays selectable through two distinct routes', () async {
    final original = host.onCall!;
    host.onCall = (r) async => r.endpoint == 'models/catalog'
        ? {
            'groups': [
              for (final id in ['deepseek-account', 'deepseek-official'])
                {
                  'id': id,
                  'name': 'DeepSeek',
                  'models': [
                    {'id': 'same', 'name': 'Same model'},
                  ],
                },
            ],
          }
        : await original(r);
    await transport.loadModelCatalog();
    expect(transport.models.map((m) => m.group), ['DeepSeek 账号', 'DeepSeek API Key']);
    expect(transport.models.map((m) => m.id), [
      '["deepseek-account","same"]',
      '["deepseek-official","same"]',
    ]);
  });

  test('inherited prompt does not depend on optional catalogs', () async {
    final models = Completer<Object?>();
    final permissions = Completer<Object?>();
    final original = host.onCall!;
    final modelEntered = Completer<void>();
    host.onCall = (call) {
      if (call.endpoint == 'models/catalog') {
        modelEntered.complete();
        return models.future;
      }
      if (call.endpoint == 'permissionPresets/catalog') {
        return permissions.future;
      }
      return original(call);
    };
    host.onFrame = (frame) {
      if (frame.frame['type'] == 'open') {
        host.item(frame, snapshot(0, [user(0, 'initial')], values: {
          'permissions': {'currentValue': 'read-only'},
        }));
      }
    };
    try {
      await transport.connect().timeout(const Duration(seconds: 2));
      expect(
        host.requests.where((call) => call.endpoint == 'models/catalog'),
        isEmpty,
      );
      final loading = transport.loadModelCatalog();
      await modelEntered.future.timeout(const Duration(seconds: 2));
      await transport.sendSubmission(
        PromptSubmission(
          text: 'use current configuration',
          modelId: null,
          permission: ComposerPermission.readOnly,
          applyModel: false,
          applyPermission: false,
        ),
      ).timeout(const Duration(seconds: 2));
      expect(host.requests.where((call) => call.endpoint == 'session/prompt'),
          hasLength(1));
      models.complete(await original(
        host.requests.singleWhere((call) => call.endpoint == 'models/catalog'),
      ));
      await loading;
      expect(transport.models.single.label, 'Visible Model');
    } finally {
      if (!models.isCompleted) models.complete(null);
      permissions.complete(null);
    }
  });

  test(
    'list uses _request, follow stays addressed and real events become visible',
    () async {
      final sessions = await NativeSessionTransport.listSessions(rpc);
      expect(sessions.single['sessionId'], 'parent');
      expect(
        args(host.requests.singleWhere((r) => r.endpoint == 'session/list')),
        {'_request': {}},
      );
      await transport.connect();
      await until((s) => s.messages.isNotEmpty);
      final open = host.frames.singleWhere((r) => r.frame['type'] == 'open');
      expect(open.frame['endpoint'], 'session/follow');
      expect(open.frame['payload'], {
        'args': {
          'request': {
            'address': {'kind': 'session', 'sessionId': 'parent'},
            'assistantStream': true,
            'maxMessages': 500,
            'turnWindow': {'minMessages': 50, 'minTurns': 2},
          },
        },
      });
      host.item(open, assistant(1, 'visible reply'));
      await until((s) => s.messages.any((m) => m.text == 'visible reply'));
      expect(state.needsResync, isFalse);
      expect(transport.isFixture, isFalse);
      expect((await transport.readHistory()).single.text, 'history');
      final page = request(
        host.requests.singleWhere((r) => r.endpoint == 'session/events'),
      );
      expect(page, {
        'address': {'kind': 'session', 'sessionId': 'parent'},
        'maxMessages': 500,
        'turnWindow': {'minMessages': 50, 'minTurns': 2},
      });
    },
  );

  test(
    'prompt and stop preserve real RPC arguments and do not invent completion',
    () async {
      await transport.connect();
      await transport.sendPrompt('hello');
      expect(host.uploads, isEmpty);
      await transport.stop();
      final prompt = request(
        host.requests.singleWhere((r) => r.endpoint == 'session/prompt'),
      );
      expect(prompt, {
        'sessionId': 'parent',
        'requestId': isA<String>(),
        'mode': 'queue',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
      });
      expect(
        request(
          host.requests.singleWhere((r) => r.endpoint == 'session/cancel'),
        ),
        {'sessionId': 'parent'},
      );
      expect(
        events.where((e) => e.kind == ChatEventKind.turnComplete),
        isEmpty,
      );
    },
  );

  test('a steering submission asks the Host to join the running turn', () async {
    await transport.connect();
    await transport.sendSubmission(
      PromptSubmission(
        text: 'also check the tests',
        modelId: null,
        permission: ComposerPermission.readOnly,
        applyModel: false,
        steer: true,
      ),
    );
    final prompt = request(
      host.requests.singleWhere((r) => r.endpoint == 'session/prompt'),
    );
    expect(prompt['mode'], 'steer');
    expect(transport, isA<SteeringTransport>());
  });

  test('retrying an unconfirmed interjection after reopening uses its ID', () async {
    final queue = SessionPromptQueue();
    final original = PromptSubmission(
      text: 'continue',
      modelId: null,
      requestId: PromptSubmission.nextRequestId(),
      permission: ComposerPermission.workspaceWrite,
      modelRevision: 17,
      permissionRevision: 18,
      steer: true,
    );
    queue.recordAttempt(queue.startAttempt(), unconfirmed: original);
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(r, snapshot(0, [user(0, 'initial')], values: {
          'permissions': {'currentValue': 'read-only'},
        }));
      }
    };
    final controller = ChatController(
      NativeSessionTransport(rpc: rpc, sessionId: 'parent'), queue: queue,
    );
    addTearDown(controller.dispose);
    await controller.start();
    await Future<void>.delayed(Duration.zero);
    expect(await controller.sendPrompt('continue'), isTrue);
    final prompt = request(
      host.requests.singleWhere((r) => r.endpoint == 'session/prompt'),
    );
    expect(prompt['mode'], 'queue');
    expect(prompt['requestId'], original.requestId);
    expect(host.requests.where((r) => r.endpoint == 'commands/execute'), isEmpty);
    expect(queue.unconfirmedDraft, isNull);
    expect(await controller.sendPrompt('continue'), isTrue);
    final last = host.requests.lastWhere((r) => r.endpoint == 'session/prompt');
    expect(request(last)['requestId'], isNot(original.requestId));
  });

  test('retry after a lost prompt receipt keeps the same request identity', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(r, snapshot(0, [user(0, 'initial')], values: {
          'permissions': {'currentValue': 'read-only'},
        }));
      }
    };
    final original = host.onCall!;
    final accepted = <Object?>{};
    host.onCall = (r) async {
      if (r.endpoint == 'session/prompt') {
        accepted.add(request(r)['requestId']);
        host.wrongRpcId = host.requests.where(
          (call) => call.endpoint == 'session/prompt',
        ).length == 1;
        return {'accepted': true};
      }
      return original(r);
    };
    final live = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
    addTearDown(live.close);
    final controller = ChatController(live);
    addTearDown(controller.dispose);
    await controller.start();
    expect(await controller.sendPrompt('keep this draft'), isFalse);
    final error = controller.state.error;
    // A clean response to the second call simulates the Host accepting a
    // duplicate request ID without creating another user message.
    host.wrongRpcId = false;
    await controller.reconnect();
    expect(await controller.sendPrompt('keep this draft'), isTrue);
    expect(accepted, hasLength(1));
    expect(error, contains('尚未确认'));
    expect(await controller.sendPrompt('keep this draft'), isTrue);
    expect(accepted, hasLength(2));
  });

  test('an intervening prompt expires the unconfirmed identity', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(r, snapshot(0, [user(0, 'initial')], values: {
          'permissions': {'currentValue': 'read-only'},
        }));
      }
    };
    final original = host.onCall!;
    final accepted = <Object?>{};
    host.onCall = (r) async {
      if (r.endpoint == 'session/prompt') {
        accepted.add(request(r)['requestId']);
        host.wrongRpcId = host.requests.where(
          (call) => call.endpoint == 'session/prompt',
        ).length == 1;
        return {'accepted': true};
      }
      return original(r);
    };
    final live = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
    addTearDown(live.close);
    final controller = ChatController(live);
    addTearDown(controller.dispose);
    await controller.start();
    expect(await controller.sendPrompt('keep this draft'), isFalse);
    host.wrongRpcId = false;
    await controller.reconnect();
    expect(await controller.sendPrompt('different prompt'), isTrue);
    expect(await controller.sendPrompt('keep this draft'), isTrue);
    expect(accepted, hasLength(3));
  });

  test('draft file selection stays with a session when its screen closes', () async {
    final markers = <bool>[];
    final queue = SessionPromptQueue(
      writeMarker: (pending) async {
        markers.add(pending);
        return true;
      },
    );
    ChatController open() => ChatController(
      NativeSessionTransport(rpc: rpc, sessionId: 'parent'), queue: queue,
    );
    final first = open();
    final file = PromptAttachment(id: 'f', name: 'chart.png', bytes: Uint8List(8));
    first.addAttachments([file]);
    first.dispose();
    final second = open();
    addTearDown(second.dispose);
    expect(second.attachments.single, same(file));
    expect(SessionPromptQueue().files, isEmpty);
    second.removeAttachment('f');
    await Future<void>.delayed(Duration.zero);
    expect(markers, [true, false]);
    expect(queue.files, isEmpty);
    expect(host.requests.where((r) => r.endpoint == 'session/prompt'), isEmpty);
  });

  test('late failure cannot revive a superseded retry', () {
    final queue = SessionPromptQueue();
    final old = queue.startAttempt();
    final current = queue.startAttempt();
    queue.recordAttempt(current);
    queue.recordAttempt(old, unconfirmed: PromptSubmission(
      text: 'old', modelId: null, permission: ComposerPermission.readOnly,
    ));
    expect(queue.unconfirmedDraft, isNull);
  });

  test('restored draft cannot send without checking missing files', () async {
    final marker = Completer<bool>();
    final queue = SessionPromptQueue(readMarker: () => marker.future);
    final live = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
    final controller = ChatController(live, queue: queue);
    addTearDown(controller.dispose);
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(r, snapshot(0, [user(0, 'initial')], values: {
          'permissions': {'currentValue': 'read-only'},
        }));
      }
    };
    await controller.start();
    expect(controller.canSend, isFalse);
    marker.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.needsAttachmentReselection, isTrue);
    expect(await controller.sendPrompt('caption only'), isFalse);
    expect(host.requests.where((r) => r.endpoint == 'session/prompt'), isEmpty);
    controller.acknowledgeAttachmentSelection();
    expect(controller.canSend, isTrue);
  });

  test('a prompt that times out is not automatically replayed', () async {
    await transport.connect();
    final original = host.onCall!;
    final delayed = Completer<void>();
    addTearDown(() => delayed.complete());
    host.onCall = (r) async {
      if (r.endpoint == 'session/prompt') await delayed.future;
      return original(r);
    };
    await expectLater(
      transport.sendPrompt('slow receipt'),
      throwsA(isA<DshRpcException>().having(
        (e) => e.code, 'code', 'session/prompt-outcome-unknown',
      )),
    );
    expect(
      host.requests.where((r) => r.endpoint == 'session/prompt'),
      hasLength(1),
    );
  });

  test('reopening a real read-only session displays its model and never upgrades on send', () async {
    final original = host.onCall!;
    host.onCall = (r) async => r.endpoint == 'models/catalog'
        ? {
            'default': {'provider': 'provider', 'model': 'catalog-default'},
            'groups': [
              {
                'id': 'provider',
                'models': [
                  {'id': 'catalog-default', 'name': 'Catalog Default'},
                  {'id': 'm', 'name': 'Restored Session Model'},
                ],
              },
            ],
            'failures': [],
          }
        : await original(r);
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(
          r,
          snapshot(
            0,
            [user(0, 'initial')],
            values: {
              'modelSelection': {
                'lastUsed': {
                  'provider': 'provider',
                  'model': 'catalog-default',
                },
                'next': {'provider': 'provider', 'model': 'm'},
              },
              'permissions': {'currentValue': 'read-only'},
            },
          ),
        );
      }
    };
    final live = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
    final controller = ChatController(live);
    addTearDown(controller.dispose);
    await controller.start();
    await Future<void>.delayed(Duration.zero);
    expect(controller.selectedModelId, '["provider","m"]');
    expect(controller.modelLabel, 'm');
    await controller.loadModelCatalog();
    expect(controller.modelLabel, 'Restored Session Model');
    expect(controller.permission, ComposerPermission.readOnly);
    expect(await controller.sendPrompt('保留 Host 只读权限'), isTrue);
    expect(
      host.requests.where((r) => r.endpoint == 'session/prompt'),
      hasLength(1),
    );
    expect(
      host.requests.where((r) => r.endpoint == 'commands/execute'),
      isEmpty,
    );
    expect(
      host.requests.where((r) => r.endpoint == 'session/selectModel'),
      isEmpty,
    );
    await live.close();
  });

  test(
    'reads nested catalog efforts and applies the selected effort before sending',
    () async {
      final original = host.onCall!;
      host.onCall = (r) async => r.endpoint == 'session/selectModel'
          ? {
              'selected': {
                'provider': 'provider',
                'model': 'm',
                'reasoningEffort': 'high',
              },
            }
          : await original(r);
      await transport.loadModelCatalog();
      expect(transport.models.single.efforts.map((effort) => effort.label), [
        'Low',
        'High',
      ]);
      // The provider group and its default effort come from the catalog.
      expect(transport.models.single.group, 'Provider');
      expect(transport.models.single.defaultEffort, 'low');
      await transport.sendSubmission(
        PromptSubmission(
          text: 'with effort',
          modelId: transport.models.single.id,
          reasoningEffort: 'high',
          permission: ComposerPermission.readOnly,
        ),
      );
      final selection = host.requests.singleWhere(
        (r) => r.endpoint == 'session/selectModel',
      );
      expect(request(selection)['reasoningEffort'], 'high');
      expect(transport.composerConfiguration.reasoningEffort, 'high');
    },
  );

  test(
    'opening snapshot restores next model and current session permission',
    () async {
      host.onFrame = (r) {
        if (r.frame['type'] == 'open') {
          host.item(
            r,
            snapshot(
              0,
              [user(0, 'initial')],
              values: {
                'modelSelection': {
                  'lastUsed': {
                    'provider': 'old-provider',
                    'model': 'old-model',
                  },
                  'next': {
                    'provider': 'provider',
                    'model': 'm',
                    'reasoningEffort': 'high',
                  },
                },
                'permissions': {'currentValue': 'read-only'},
              },
            ),
          );
        }
      };
      await transport.connect();
      expect(transport.composerConfiguration.modelId, '["provider","m"]');
      expect(
        transport.composerConfiguration.permission,
        ComposerPermission.readOnly,
      );
      expect(transport.composerConfiguration.permissionPreset, 'read-only');
      expect(
        host.requests.where((r) => r.endpoint == 'commands/execute'),
        isEmpty,
      );
      expect(
        host.requests.where((r) => r.endpoint == 'session/selectModel'),
        isEmpty,
      );
    },
  );

  test(
    'a restored model remains identifiable when its catalog is unavailable',
    () async {
      final original = host.onCall!;
      host.onCall = (r) async => r.endpoint == 'models/catalog'
          ? {'groups': [], 'failures': []}
          : await original(r);
      host.onFrame = (r) {
        if (r.frame['type'] == 'open') {
          host.item(
            r,
            snapshot(
              0,
              [user(0, 'initial')],
              values: {
                'modelSelection': {
                  'lastUsed': null,
                  'next': {'provider': 'host-provider', 'model': 'host-model'},
                },
                'permissions': {'currentValue': 'read-only'},
              },
            ),
          );
        }
      };
      final live = NativeSessionTransport(rpc: rpc, sessionId: 'parent');
      final controller = ChatController(live);
      addTearDown(controller.dispose);
      await controller.start();
      expect(controller.modelLabel, 'host-model');
      await live.close();
    },
  );

  test('inherited unknown permission is refused before prompt or configuration writes', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open')
        host.item(
          r,
          snapshot(
            0,
            [user(0, 'initial')],
            values: {
              'permissions': {'currentValue': 'custom'},
            },
          ),
        );
    };
    await transport.connect();
    await expectLater(
      transport.sendSubmission(
        PromptSubmission(
          text: 'must not run',
          modelId: null,
          permission: ComposerPermission.readOnly,
          applyPermission: false,
          applyModel: false,
        ),
      ),
      throwsA(isA<DshRpcException>()),
    );
    expect(
      host.requests.where(
        (r) =>
            r.endpoint == 'session/prompt' ||
            r.endpoint == 'commands/execute' ||
            r.endpoint == 'session/selectModel',
      ),
      isEmpty,
    );
  });

  test('unknown permission received during model selection refuses prompt admission', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open')
        host.item(
          r,
          snapshot(
            0,
            [user(0, 'initial')],
            values: {
              'permissions': {'currentValue': 'read-only'},
            },
          ),
        );
    };
    await transport.connect();
    await transport.refreshCatalog();
    final original = host.onCall!;
    final entered = Completer<void>(), release = Completer<Object?>();
    host.onCall = (r) async {
      if (r.endpoint == 'session/selectModel') {
        entered.complete();
        return release.future;
      }
      if (r.endpoint == 'session/projections')
        return {
          'kind': 'sequenced',
          'asOfSeq': 1,
          'values': {
            'permissions': {'currentValue': 'custom'},
          },
        };
      return await original(r);
    };
    final sending = transport.sendSubmission(
      PromptSubmission(
        text: 'must remain blocked',
        modelId: '["provider","m"]',
        permission: ComposerPermission.readOnly,
        applyModel: true,
        applyPermission: false,
      ),
    );
    await entered.future;
    await transport.refreshConfiguration();
    expect(transport.composerConfiguration.permission, isNull);
    final rejected = expectLater(sending, throwsA(isA<DshRpcException>()));
    release.complete({
      'selected': {'provider': 'provider', 'model': 'm'},
    });
    await rejected;
    expect(host.requests.where((r) => r.endpoint == 'session/prompt'), isEmpty);
    expect(
      host.requests.where((r) => r.endpoint == 'commands/execute'),
      isEmpty,
    );
  });

  test('inherited submissions ignore catalog defaults and never write configuration', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open')
        host.item(
          r,
          snapshot(
            0,
            [user(0, 'initial')],
            values: {
              'permissions': {'currentValue': 'read-only'},
            },
          ),
        );
    };
    await transport.connect();
    await transport.sendSubmission(
      PromptSubmission(
        text: 'inherit the host',
        modelId: 'not-a-catalog-route',
        permission: ComposerPermission.workspaceWrite,
        applyModel: false,
        applyPermission: false,
      ),
    );
    expect(
      host.requests.where((r) => r.endpoint == 'session/prompt'),
      hasLength(1),
    );
    expect(
      host.requests.where((r) => r.endpoint == 'commands/execute'),
      isEmpty,
    );
    expect(
      host.requests.where((r) => r.endpoint == 'session/selectModel'),
      isEmpty,
    );
  });

  test(
    'configuration refresh uses real request shape and ignores cached hints',
    () async {
      host.onFrame = (r) {
        if (r.frame['type'] == 'open') {
          host.item(
            r,
            snapshot(
              0,
              [user(0, 'initial')],
              values: {
                'permissions': {'currentValue': 'read-only'},
              },
            ),
          );
        }
      };
      await transport.connect();
      await transport.refreshCatalog();
      final original = host.onCall!;
      host.onCall = (r) async => r.endpoint == 'session/projections'
          ? {
              'kind': 'migration-required',
              'values': {
                'permissions': {'currentValue': 'danger-full-access'},
              },
            }
          : await original(r);
      await expectLater(
        transport.refreshConfiguration(),
        throwsA(isA<DshRpcException>()),
      );
      expect(
        transport.composerConfiguration.permission,
        ComposerPermission.readOnly,
      );
      final reads = host.requests.where(
        (r) => r.endpoint == 'session/projections',
      );
      expect(request(reads.last), {'sessionId': 'parent'});
    },
  );

  test(
    'late configuration read cannot undo an acknowledged permission change',
    () async {
      await transport.connect();
      await transport.refreshCatalog();
      final original = host.onCall!;
      final entered = Completer<void>(), release = Completer<Object?>();
      host.onCall = (r) async {
        if (r.endpoint == 'session/projections') {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        }
        return await original(r);
      };
      final pending = transport.refreshConfiguration();
      await entered.future;
      await transport.sendSubmission(
        PromptSubmission(
          text: 'explicitly read only',
          modelId: null,
          permission: ComposerPermission.readOnly,
          applyModel: false,
        ),
      );
      release.complete({
        'kind': 'sequenced',
        'asOfSeq': 0,
        'values': {
          'permissions': {'currentValue': 'danger-full-access'},
        },
      });
      await pending;
      expect(
        transport.composerConfiguration.permission,
        ComposerPermission.readOnly,
      );
    },
  );

  test('follow configuration events refresh through exact projections and reject older cuts', () async {
    host.onFrame = (r) {
      if (r.frame['type'] == 'open') {
        host.item(
          r,
          snapshot(
            0,
            [user(0, 'initial')],
            values: {
              'permissions': {'currentValue': 'danger-full-access'},
            },
          ),
        );
      }
    };
    await transport.connect();
    await transport.refreshCatalog();
    final original = host.onCall!;
    var cut = 0;
    final entered = Completer<void>();
    host.onCall = (r) async {
      if (r.endpoint != 'session/projections') return await original(r);
      if (!entered.isCompleted) entered.complete();
      return {
        'kind': 'sequenced',
        'asOfSeq': cut,
        'values': {
          'permissions': {'currentValue': 'read-only'},
          'subagentCatalog': [],
        },
      };
    };
    final channel = await host.waitFrame(
      (r) =>
          r.frame['type'] == 'open' && r.frame['endpoint'] == 'session/follow',
    );
    host.item(channel, {
      'type': 'event',
      'event': {
        'seq': 1,
        'time': 10,
        'type': 'permission/preset',
        'data': {'preset': 'read-only'},
      },
    });
    await entered.future;
    await transport.refreshConfiguration();
    expect(
      transport.composerConfiguration.permission,
      ComposerPermission.fullAccess,
    );
    cut = 1;
    await transport.refreshConfiguration();
    expect(
      transport.composerConfiguration.permission,
      ComposerPermission.readOnly,
    );
  });

  test(
    'reconnect restores the new Host choice instead of the previous projection',
    () async {
      var permission = 'danger-full-access';
      host.onFrame = (r) {
        if (r.frame['type'] == 'open') {
          host.item(
            r,
            snapshot(
              0,
              [user(0, 'initial')],
              values: {
                'modelSelection': {
                  'lastUsed': null,
                  'next': {'provider': 'provider', 'model': 'm'},
                },
                'permissions': {'currentValue': permission},
              },
            ),
          );
        }
      };
      await transport.connect();
      expect(
        transport.composerConfiguration.permission,
        ComposerPermission.fullAccess,
      );
      permission = 'read-only';
      await transport.reconnect();
      expect(
        transport.composerConfiguration.permission,
        ComposerPermission.readOnly,
      );
      expect(
        host.requests.where((r) => r.endpoint == 'commands/execute'),
        isEmpty,
      );
    },
  );

  test('composer exposes models and sends verified permission command before prompt', () async {
    await transport.loadModelCatalog();
    if (transport.permissions.length != ComposerPermission.values.length) {
      await transport.composerConfigurationChanges
          .firstWhere((_) =>
              transport.permissions.length == ComposerPermission.values.length)
          .timeout(const Duration(seconds: 2));
    }
    expect(transport.models.single.label, 'Visible Model');
    expect(transport.supportsAttachments, isTrue);
    expect(transport.permissions, ComposerPermission.values);
    expect(transport.models.single.description, contains('real catalog model'));
    expect(() => transport.models.clear(), throwsUnsupportedError);
    for (final permission in ComposerPermission.values) {
      await transport.sendSubmission(
        PromptSubmission(
          text: permission.name,
          modelId: transport.models.single.id,
          permission: permission,
        ),
      );
    }
    final mutations = host.requests
        .where(
          (r) => [
            'commands/execute',
            'session/selectModel',
            'session/prompt',
          ].contains(r.endpoint),
        )
        .toList();
    expect(
      mutations.where((r) => r.endpoint == 'session/prompt'),
      hasLength(3),
    );
    for (final permission in ComposerPermission.values) {
      final command = mutations.singleWhere(
        (r) =>
            r.endpoint == 'commands/execute' &&
            args(r)['line'] == '/permission ' + permission.wireValue,
      );
      expect(args(command), {
        'agentId': 'parent',
        'line': '/permission ' + permission.wireValue,
        'submittedAttachments': [],
      });
    }
    expect(
      request(mutations.firstWhere((r) => r.endpoint == 'session/selectModel')),
      {'sessionId': 'parent', 'provider': 'provider', 'model': 'm'},
    );
  });

  test('unsupported submission parts fail before changing model, policy or sending', () async {
    presets.remove('read-only');
    await transport.connect();
    final before = host.requests.length;
    await expectLater(
      transport.sendSubmission(
        PromptSubmission(
          text: 'blocked',
          modelId: null,
          permission: ComposerPermission.readOnly,
        ),
      ),
      throwsA(isA<DshRpcException>()),
    );
    await expectLater(
      transport.sendSubmission(
        PromptSubmission(
          text: 'blocked',
          modelId: 'invented',
          permission: ComposerPermission.workspaceWrite,
        ),
      ),
      throwsA(isA<DshRpcException>()),
    );
    await expectLater(
      transport.sendSubmission(
        PromptSubmission(
          text: 'blocked',
          modelId: null,
          permission: ComposerPermission.workspaceWrite,
          attachments: List.generate(
            6,
            (i) => PromptAttachment(
              id: 'file-$i',
              name: 'data.bin',
              bytes: Uint8List(0),
            ),
          ),
        ),
      ),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/invalid-attachments',
        ),
      ),
    );
    expect(
      host.requests
          .skip(before)
          .where(
            (r) => [
              'session/prompt',
              'session/selectModel',
              'commands/execute',
            ].contains(r.endpoint),
          ),
      isEmpty,
    );
  });

  PromptSubmission attached(String text, List<PromptAttachment> files) =>
      PromptSubmission(
        text: text,
        modelId: null,
        permission: ComposerPermission.workspaceWrite,
        applyModel: false,
        applyPermission: true,
        attachments: files,
      );

  PromptAttachment file(String name, List<int> bytes) => PromptAttachment(
    id: name,
    name: name,
    bytes: Uint8List.fromList(bytes),
  );

  test('uploads files before sending an ordered attachment-only prompt', () async {
    final original = host.onCall!;
    int? uploadsAtPrompt;
    host.onCall = (r) async {
      if (r.endpoint == 'session/prompt') uploadsAtPrompt = host.uploads.length;
      return original(r);
    };
    await transport.sendSubmission(attached('', [
      file('report.pdf', [37, 80, 68, 70]),
      file('audio.png', [73, 68, 51]),
      file('photo', [137, 80, 78, 71, 13, 10, 26, 10]),
    ]));
    expect(uploadsAtPrompt, 3);
    expect(host.uploads.map((upload) => upload.uri.queryParameters), [
      {'sessionId': 'parent', 'name': 'report.pdf'},
      {'sessionId': 'parent', 'name': 'audio.png'},
      {'sessionId': 'parent', 'name': 'photo', 'mediaType': 'image/png'},
    ]);
    expect(
      request(host.requests.singleWhere((r) => r.endpoint == 'session/prompt')),
      {
        'sessionId': 'parent',
        'requestId': isA<String>(),
        'mode': 'queue',
        'content': [
          for (var i = 1; i <= 3; i++) {'type': 'file', 'receiptId': 'receipt-$i'},
        ],
      },
    );
  });

  test('rejects aggregate attachment size before uploading', () async {
    final full = PromptAttachment(
      id: 'full',
      name: 'full.bin',
      bytes: Uint8List(20 * 1024 * 1024),
    );
    await expectLater(
      transport.sendSubmission(attached('blocked', [full, file('extra', [1])])),
      throwsA(isA<DshRpcException>().having(
        (e) => e.code, 'code', 'session/invalid-attachments',
      )),
    );
    expect(host.uploads, isEmpty);
    expect(
      host.requests.where(
        (r) => [
          'session/prompt',
          'session/selectModel',
          'commands/execute',
        ].contains(r.endpoint),
      ),
      isEmpty,
    );
  });

  test('second upload rejection prevents prompt and retry uses new receipts', () async {
    host.onUpload = (_) async => host.uploads.length == 2
        ? {
            'ok': false,
            'error': {'code': 'upload/rejected', 'message': 'rejected', 'details': {}},
          }
        : {
            'ok': true,
            'value': {'receiptId': 'receipt-${host.uploads.length}'},
          };
    final submission = attached('keep text', [file('one', [1]), file('two', [2])]);
    await expectLater(
      transport.sendSubmission(submission),
      throwsA(isA<DshRpcException>().having(
        (e) => e.code, 'code', 'upload/rejected',
      )),
    );
    expect(host.requests.where((r) => r.endpoint == 'session/prompt'), isEmpty);
    expect(host.requests.where((r) => r.endpoint == 'commands/execute'), isEmpty);
    await transport.sendSubmission(submission);
    expect(
      request(host.requests.singleWhere((r) => r.endpoint == 'session/prompt'))['content'],
      [
        {'type': 'file', 'receiptId': 'receipt-3'},
        {'type': 'file', 'receiptId': 'receipt-4'},
        {'type': 'text', 'text': 'keep text'},
      ],
    );
  });

  test('reconnect during an upload prevents stale prompt submission', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    host.onUpload = (_) async {
      entered.complete();
      await release.future;
      return {'ok': true, 'value': {'receiptId': 'old-receipt'}};
    };
    final rejected = expectLater(
      transport.sendSubmission(attached('', [file('one', [1])])),
      throwsA(isA<DshRpcException>()),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 3));
      await transport.reconnect();
    } finally {
      release.complete();
    }
    await rejected;
    expect(host.requests.where((r) => r.endpoint == 'session/prompt'), isEmpty);
  });

  test('business failures and malformed receipts propagate instead of appearing accepted', () async {
    await transport.connect();
    host.failure = {
      'code': 'session/agent-busy',
      'message': 'busy',
      'details': {'reason': 'real reason'},
    };
    await expectLater(
      transport.sendPrompt('retry'),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/agent-busy',
        ),
      ),
    );
    host.failure = null;
    host.onCall = (r) async => {'ok': true};
    await expectLater(
      transport.sendPrompt('bad receipt'),
      throwsA(isA<DshRpcException>()),
    );
    final count = host.requests.length;
    await expectLater(
      transport.approve('approval'),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/unsupported',
        ),
      ),
    );
    await expectLater(
      transport.answer('question', 'answer'),
      throwsA(isA<DshRpcException>()),
    );
    expect(host.requests, hasLength(count));
  });

  test('gap reports an error, then explicit reconnect replaces the window in a new generation', () async {
    await transport.connect();
    await until((s) => s.messages.isNotEmpty);
    final old = host.frames.singleWhere((r) => r.frame['type'] == 'open');
    final oldGeneration = state.generation;
    host.item(old, assistant(2, 'gap'));
    await until((s) => s.status == ChatStatus.error);
    expect(state.error, contains('sequence-gap'));
    host.onFrame = (r) {
      if (r.frame['type'] == 'open')
        host.item(r, snapshot(5, [user(5, 'fresh')]));
    };
    await transport.reconnect();
    await until((s) => s.messages.singleOrNull?.text == 'fresh');
    host.item(old, assistant(1, 'stale generation'));
    expect(state.generation, greaterThan(oldGeneration));
    expect(state.needsResync, isFalse);
    expect(host.frames.where((r) => r.frame['type'] == 'open'), hasLength(2));
    expect(
      events
          .where((e) => e.generation == state.generation)
          .map((e) => e.sequence),
      orderedEquals(
        List.generate(
          events.where((e) => e.generation == state.generation).length,
          (i) => i,
        ),
      ),
    );
  });

  test('passive idle state clears streaming and pending actions direct users to Web', () async {
    await transport.connect();
    await until((s) => s.messages.isNotEmpty);
    final open = host.frames.singleWhere((r) => r.frame['type'] == 'open');
    host.item(open, record(1, 'turn/start', {'turn': 1}));
    await until((s) => s.status == ChatStatus.streaming);
    host.onCall = (r) async => {
      'cursor': 1,
      'active': false,
      'running': false,
      'queue': null,
      'pendingInput': [],
    };
    await transport.refreshState();
    await until((s) => s.status == ChatStatus.ready);
    expect(events.any((e) => e.kind == ChatEventKind.turnComplete), isFalse);
    host.onCall = (r) async => {
      'cursor': 1,
      'active': true,
      'running': true,
      'queue': [],
      'pendingInput': ['question'],
    };
    await expectLater(
      transport.refreshState(),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/unsupported',
        ),
      ),
    );
    expect(events.any((e) => e.kind == ChatEventKind.question), isFalse);
  });

  test(
    'catalog refresh delegates real child identities and one-shot cannot send',
    () async {
      final original = host.onCall!;
      host.onCall = (r) async {
        if (r.endpoint == 'session/projections')
          return {
            'kind': 'sequenced',
            'asOfSeq': 0,
            'values': request(r)['sessionId'] == 'parent'
                ? {
                    'subagentCatalog': [
                      {
                        'id': 'child',
                        'mode': 'one-shot',
                        'label': 'worker',
                        'createdAt': 0,
                      },
                    ],
                  }
                : {
                    'subagent': {
                      'mode': 'one-shot',
                      'label': 'worker',
                      'seq': 0,
                    },
                    'subagentTiming': {'lastTurnCompleted': false},
                  },
          };
        return original(r);
      };
      await transport.connect();
      await transport.refreshCatalog();
      await until((s) => s.tools.any((t) => t.content!.agents.isNotEmpty));
      final child = state.tools
          .expand((t) => t.content!.agents)
          .single
          .address!;
      expect(child.parentSessionId, 'parent');
      expect(child.childSessionId, 'child');
      expect(child.canSend, isFalse);
      final before = host.requests
          .where((r) => r.endpoint == 'subagents/prompt')
          .length;
      await expectLater(
        transport.sendSubagent(child, 'blocked', requestId: 'req'),
        throwsA(isA<DshRpcException>()),
      );
      expect(
        host.requests.where((r) => r.endpoint == 'subagents/prompt'),
        hasLength(before),
      );
    },
  );

  test('close during opening rejects connect without waiting for a snapshot timeout', () async {
    host.onFrame = (_) {};
    final pending = expectLater(
      transport.connect(),
      throwsA(isA<DshRpcException>()),
    );
    await host.waitFrame((r) => r.frame['type'] == 'open');
    await transport.close();
    await pending.timeout(const Duration(seconds: 2));
  });

  test(
    'permission command failure stops submission before prompt admission',
    () async {
      await transport.connect();
      final original = host.onCall!;
      host.onCall = (r) async => r.endpoint == 'commands/execute'
          ? {
              'commandId': 'permission',
              'result': {'kind': 'error', 'text': 'blocked preset'},
            }
          : await original(r);
      await expectLater(
        transport.sendSubmission(
          PromptSubmission(
            text: 'must not send',
            modelId: null,
            permission: ComposerPermission.workspaceWrite,
          ),
        ),
        throwsA(
          isA<DshRpcException>().having(
            (e) => e.code,
            'code',
            'session/permission-failed',
          ),
        ),
      );
      expect(
        host.requests.where((r) => r.endpoint == 'session/prompt'),
        isEmpty,
      );
    },
  );

  test(
    'close cancels follow and timer and rejects a late catalog result',
    () async {
      await transport.connect();
      await until((s) => s.messages.isNotEmpty);
      final entered = Completer<void>(), release = Completer<Object?>();
      host.onCall = (r) async {
        if (r.endpoint == 'session/projections') {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        }
        return null;
      };
      final pending = transport.refreshCatalog().catchError((Object _) {});
      await entered.future;
      await transport.close();
      final count = events.length;
      release.complete({
        'kind': 'sequenced',
        'asOfSeq': 0,
        'values': {'subagentCatalog': []},
      });
      await pending;
      expect(events, hasLength(count));
      await expectLater(transport.connect(), throwsA(isA<DshRpcException>()));
      await expectLater(
        transport.refreshCatalog(),
        throwsA(isA<DshRpcException>()),
      );
      await expectLater(
        transport.refreshState(),
        throwsA(isA<DshRpcException>()),
      );
      final cancelled = await host.waitFrame(
        (r) => r.frame['type'] == 'cancel',
      );
      expect(cancelled.frame['type'], 'cancel');
    },
  );
}
