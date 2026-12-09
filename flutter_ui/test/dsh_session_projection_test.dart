import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/subagent_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/model/turn_notice.dart';
import 'package:dsh_native_chat/src/model/workspace_changes.dart';
import 'package:dsh_native_chat/src/state/chat_reducer.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/dsh_session_projection.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> record(
  int seq,
  String type,
  Map<String, Object?> data, {
  Object surfaceOp = 'append',
  int? time,
}) => {
  'type': 'event',
  'event': {
    'seq': seq,
    // A real envelope carries the engine's clock; retry windows compare it
    // against the device clock, so a test may state it explicitly.
    'time': time ?? seq * 10,
    'type': type,
    'data': data,
    'surfaceOp': surfaceOp,
  },
};
Map<String, Object?> user(int seq, String text) => record(seq, 'user/message', {
  'id': 'u$seq',
  'source': {'kind': 'user'},
  'content': [
    {'type': 'text', 'text': text},
  ],
});
Map<String, Object?> assistant(int seq, String text, {int step = 1}) =>
    record(seq, 'assistant/message', {
      'turn': 1,
      'step': step,
      'message': {
        'id': 'a$seq',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
      'stream': [],
    });
Map<String, Object?> snapshot(
  int cursor,
  List<Map<String, Object?>> records, {
  Map<String, Object?> values = const {},
  Map<String, Object?>? live,
}) => {
  'type': 'snapshot',
  'header': {'id': 'parent', 'version': 2, 'createdAt': 0, 'isSeeded': false},
  'cursor': cursor,
  'records': records,
  'hasMore': false,
  'projections': {'asOfSeq': cursor, 'values': values},
  'assistantStream': live ?? {'revision': 0},
};
Map<String, Object?> liveFrame(Map<String, Object?> frame) => {
  'type': 'assistant-stream',
  'frame': frame,
};

void main() {
  late DshSessionProjection projection;
  late ChatState state;
  late List<ChatEvent> seen;
  void apply(List<ChatEvent> events) {
    for (final event in events) {
      state = ChatReducer.apply(state, event);
      seen.add(event);
    }
  }

  setUp(() {
    projection = DshSessionProjection(sessionId: 'parent', generation: 3);
    state = ChatState.empty();
    seen = [];
  });

  test('renders names for durable file and image blocks on history reopen', () {
    apply(projection.accept(snapshot(0, [
      record(0, 'user/message', {
        'source': {'kind': 'user'},
        'content': [
          {
            'type': 'file',
            'attachment': {'name': '报告.pdf', 'attachmentId': 'sha256:file'},
          },
          {
            'type': 'image',
            'attachment': {'name': 'photo.png', 'attachmentId': 'sha256:image'},
          },
        ],
      }),
    ])));
    expect(state.messages.single.text, '附件：报告.pdf\n附件：photo.png');
    expect(state.messages.single.seq, 0);
  });

  test('a message admitted after the first step joins the running turn', () {
    apply(projection.accept(snapshot(6, [
      record(0, 'turn/start', {'turn': 1}),
      record(1, 'step/start', {'turn': 1, 'step': 1}),
      user(2, 'opening ask'),
      record(3, 'step/start', {'turn': 1, 'step': 2}),
      user(4, 'also check the tests'),
      record(5, 'turn/end', {
        'turn': 1,
        'reason': {'kind': 'completed'},
      }),
      user(6, 'next ask'),
    ])));
    final roles = {for (final m in state.messages) m.text: m.role};
    expect(roles['opening ask'], ChatRole.user);
    expect(roles['also check the tests'], ChatRole.steering);
    expect(roles['next ask'], ChatRole.user);
  });

  test('coalesces a reasoning burst without dropping or reordering chunks', () {
    apply(projection.accept(snapshot(-1, const [])));
    apply(projection.accept(record(0, 'turn/start', {'turn': 1})));
    apply(
      projection.accept(
        liveFrame({
          'type': 'start',
          'revision': 1,
          'attemptId': 'burst',
          'startedAfterSeq': 0,
          'turn': 1,
          'step': 1,
        }),
      ),
    );
    final chunks = List.generate(1200, (index) => 'thought-$index\n');
    for (var index = 0; index < chunks.length; index++) {
      expect(
        projection.accept(
          liveFrame({
            'type': 'chunk',
            'revision': 2 + index,
            'attemptId': 'burst',
            'index': index,
            'chunk': {
              'type': 'reasoning-delta',
              'index': 0,
              'text': chunks[index],
            },
          }),
          deferAssistantChunk: true,
        ),
        isEmpty,
      );
      if (index == 599) {
        final first = projection.flushAssistantChunks();
        expect(
          first.where((event) => event.kind == ChatEventKind.delta),
          hasLength(1),
        );
        apply(first);
      }
    }
    final batch = projection.flushAssistantChunks();
    expect(
      batch.where((event) => event.kind == ChatEventKind.delta),
      hasLength(1),
    );
    apply(batch);
    expect(state.messages.last.reasoning, chunks.join());
    expect(state.status, ChatStatus.streaming);
    expect(projection.flushAssistantChunks(), isEmpty);
  });

  test('internal model context stays out of conversation while user and turn errors remain visible', () {
    final records = <Map<String, Object?>>[
      record(0, 'system/message', {
        'message': {
          'content': [
            {'type': 'text', 'text': 'internal system seed'},
          ],
          'source': {'kind': 'system-prompt'},
        },
      }),
      record(1, 'developer/message', {
        'message': {
          'content': [
            {'type': 'text', 'text': 'internal developer seed'},
          ],
        },
      }),
      for (final kind in [
        'user-approval',
        'agent-instructions',
        'runtime-context',
        'skill-catalog',
        'time-context',
      ])
        record(
          2 +
              [
                'user-approval',
                'agent-instructions',
                'runtime-context',
                'skill-catalog',
                'time-context',
              ].indexOf(kind),
          'user/message',
          {
            'source': {'kind': kind},
            'content': [
              {'type': 'text', 'text': 'internal ' + kind},
            ],
          },
        ),
      user(7, 'Please reply NATIVE_UI_OK'),
      record(8, 'turn/end', {
        'turn': 1,
        'reason': {
          'kind': 'error',
          'error': {'code': 'MISSING_CREDENTIAL', 'message': 'no API key'},
        },
      }),
    ];
    apply(projection.accept(snapshot(8, records)));
    expect(projection.cursor, 8);
    expect(
      state.messages.where((m) => m.text.startsWith('internal ')),
      isEmpty,
    );
    expect(
      state.messages.where((m) => m.role == ChatRole.user).single.text,
      'Please reply NATIVE_UI_OK',
    );
    expect(state.messages.last.text, contains('模型尚未配置'));
    expect(state.messages.last.text, contains('API Key'));
    expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
  });

  test(
    'snapshot sorts exact real envelopes and maps tools by source.callId',
    () {
      apply(
        projection.accept(
          snapshot(5, [
            record(5, 'tool/result', {
              'turn': 1,
              'step': 1,
              'message': {
                'source': {'kind': 'tool', 'callId': 'call-1'},
                'content': [
                  {'type': 'text', 'text': 'output unique-tail'},
                ],
              },
              'meta': {
                'exitCode': 7,
                'stdout': 'typed stdout',
                'stderr': 'typed stderr',
              },
            }),
            record(4, 'tool/call', {
              'turn': 1,
              'step': 1,
              'callId': 'call-1',
              'name': 'bash',
              'arguments': r'{"command":"echo test","workdir":"/project"}',
            }),
            assistant(3, 'run'),
            user(2, 'hello'),
          ]),
        ),
      );
      expect(state.messages.map((m) => m.text), ['hello', 'run']);
      expect(state.tools.single.id, 'call-1');
      expect(state.tools.single.messageId, state.messages.last.id);
      expect(state.tools.single.status, ToolStatus.complete);
      expect(
        state.tools.single.content!.reasoning,
        contains('output unique-tail'),
      );
      expect(state.tools.single.content!.command!.command, 'echo test');
      expect(state.tools.single.content!.command!.exitCode, 7);
      expect(state.tools.single.content!.command!.stdout, 'typed stdout');
      expect(state.status, ChatStatus.ready);
      expect(seen.map((e) => e.sequence), List.generate(seen.length, (i) => i));
      expect(seen.every((e) => e.generation == 3), isTrue);
      expect(state.needsResync, isFalse);
    },
  );

  group('a shell result read back from its rendered text', () {
    // Replays keep only the text the model saw: stdout, an optional
    // "[stderr]" section, then status markers (dsh-shell parseExitStatus).
    CommandResult run(
      String text, {
      Map<String, Object?>? meta,
      bool error = false,
    }) {
      apply(
        projection.accept(
          snapshot(4, [
            user(2, 'go'),
            assistant(3, 'run'),
            record(4, 'tool/call', {
              'turn': 1,
              'step': 1,
              'callId': 'c',
              'name': 'bash',
              'arguments': r'{"command":"make","description":"build"}',
            }),
          ]),
        ),
      );
      apply(
        projection.accept(
          record(5, 'tool/result', {
            'turn': 1,
            'step': 1,
            'message': {
              'source': {'kind': 'tool', 'callId': 'c'},
              'content': [
                {'type': 'text', 'text': text},
              ],
              if (error) 'isError': true,
            },
            'meta': ?meta,
          }),
        ),
      );
      return state.tools.single.content!.command!;
    }

    test('splits output, error output and the exit code', () {
      final c = run(
        'built ok\n[stderr]\nwarning: x\n[exit code: 2]',
        meta: {'cwd': '/w'},
      );
      expect(c.stdout, 'built ok');
      expect(c.stderr, 'warning: x');
      expect(c.exitCode, 2);
      expect(c.cwd, '/w');
    });

    test('no marker is a clean exit and "(no output)" is no output', () {
      final c = run('(no output)');
      expect(c.stdout, isEmpty);
      expect(c.exitCode, 0);
    });

    test('other markers stay in the text and keep their exit code', () {
      final c = run('rejected.\n[timed out after 20000ms]\n[exit code: 1]');
      expect(c.stdout, 'rejected.\n[timed out after 20000ms]');
      expect(c.exitCode, 1);
    });

    test('a command moved to the background has no exit code yet', () {
      final c = run(
        'partial\n[still running after 30000ms; moved to background job j1]\n'
        'The command keeps running in the background.',
      );
      expect(c.exitCode, isNull);
      expect(c.stdout, startsWith('partial'));
    });

    test('a killed command keeps its signal line and has no exit code', () {
      final c = run('out\n[killed by signal: SIGTERM]');
      expect(c.exitCode, isNull);
      expect(c.stdout, 'out\n[killed by signal: SIGTERM]');
    });

    test('an infrastructure failure is not read as command output', () {
      final c = run('spawn failed', error: true);
      expect(c.stdout, isEmpty);
      expect(c.exitCode, isNull);
    });
  });

  test('durable duplicates consume no client sequence and gaps fail until rebaseline', () {
    apply(projection.accept(snapshot(2, [user(2, 'before')])));
    final count = seen.length;
    expect(projection.accept(user(2, 'duplicate')), isEmpty);
    expect(
      () => projection.accept(assistant(4, 'gap')),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/sequence-gap',
        ),
      ),
    );
    expect(projection.cursor, 2);
    expect(
      () => projection.accept(assistant(3, 'late repair')),
      throwsA(isA<DshRpcException>()),
    );
    expect(seen, hasLength(count));
    apply(projection.accept(snapshot(4, [user(4, 'replacement')])));
    expect(state.messages.single.text, 'replacement');
    apply(projection.accept(assistant(5, 'fresh')));
    expect(state.messages.map((m) => m.text), ['replacement', 'fresh']);
    expect(state.needsResync, isFalse);
  });

  test('reasoning, text and raw code blocks fold compact records without duplication', () {
    apply(
      projection.accept(
        snapshot(
          0,
          [user(0, 'question')],
          live: {
            'revision': 10,
            'activeAttempt': {
              'attemptId': 'attempt',
              'turn': 1,
              'step': 1,
              'startedAfterSeq': 0,
              'nextIndex': 4,
              'stream': [
                {
                  'type': 'reasoning-chunks',
                  'time0': 1,
                  'index': 0,
                  'dt': [],
                  'texts': ['think'],
                },
                {
                  'type': 'text-chunks',
                  'time0': 2,
                  'index': 1,
                  'dt': [1],
                  'texts': ['hel', 'lo'],
                },
                {
                  'type': 'chunk',
                  'time': 4,
                  'chunk': {
                    'type': 'block-end',
                    'index': 2,
                    'block': {
                      'type': 'code',
                      'language': 'dart',
                      'code': 'print(1);',
                    },
                  },
                },
              ],
            },
          },
        ),
      ),
    );
    expect(state.messages.last.text, contains('hello'));
    expect(state.messages.last.text, contains('print(1);'));
    expect(state.messages.last.text, isNot(contains('think')));
    expect(state.messages.last.reasoning, 'think');
    expect(state.messages.last.isStreaming, isTrue);
    final appended = projection.accept(
      liveFrame({
        'type': 'chunk',
        'attemptId': 'attempt',
        'revision': 11,
        'index': 4,
        'time': 5,
        'chunk': {'type': 'text-delta', 'index': 1, 'text': '!'},
      }),
    );
    apply(appended);
    expect(state.messages.last.text, contains('hello!'));
    expect(
      projection.accept(
        liveFrame({
          'type': 'chunk',
          'attemptId': 'attempt',
          'revision': 11,
          'index': 4,
          'time': 5,
          'chunk': {'type': 'text-delta', 'index': 1, 'text': '!'},
        }),
      ),
      isEmpty,
    );
    apply(
      projection.accept(
        record(1, 'assistant/message', {
          'turn': 1,
          'step': 1,
          'message': {
            'id': 'settled',
            'content': [
              {'type': 'reasoning', 'text': 'think'},
              {'type': 'text', 'text': 'hello!'},
              {'type': 'code', 'language': 'dart', 'code': 'print(1);'},
            ],
          },
          'stream': [],
        }),
      ),
    );
    apply(
      projection.accept(
        liveFrame({
          'type': 'end',
          'attemptId': 'attempt',
          'revision': 12,
          'index': 5,
          'outcome': {
            'kind': 'committed',
            'seq': 1,
            'eventType': 'assistant/message',
          },
        }),
      ),
    );
    expect(
      state.messages.where((m) => m.role == ChatRole.assistant),
      hasLength(1),
    );
    expect(state.messages.last.isStreaming, isFalse);
    expect(state.messages.last.text, contains('hello!'));
    expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
  });

  test(
    'live prefix growth emits deltas without replaying the history window',
    () {
      apply(projection.accept(snapshot(0, [user(0, 'prompt')])));
      apply(
        projection.accept(
          liveFrame({
            'type': 'start',
            'revision': 1,
            'attemptId': 'a',
            'startedAfterSeq': 0,
            'turn': 1,
            'step': 1,
          }),
        ),
      );
      apply(
        projection.accept(
          liveFrame({
            'type': 'chunk',
            'revision': 2,
            'attemptId': 'a',
            'index': 0,
            'time': 1,
            'chunk': {'type': 'text-delta', 'index': 0, 'text': 'par'},
          }),
        ),
      );
      final events = projection.accept(
        liveFrame({
          'type': 'chunk',
          'revision': 3,
          'attemptId': 'a',
          'index': 1,
          'time': 2,
          'chunk': {'type': 'text-delta', 'index': 0, 'text': 'tial'},
        }),
      );
      expect(events.where((e) => e.kind == ChatEventKind.snapshot), isEmpty);
      apply(events);
      expect(state.messages.last.text, 'partial');
    },
  );

  test('assistant revisions and dense indexes detect gaps separately from durable seq', () {
    apply(projection.accept(snapshot(-1, [])));
    expect(
      () => projection.accept(
        liveFrame({
          'type': 'start',
          'revision': 2,
          'attemptId': 'a',
          'startedAfterSeq': -1,
          'turn': 1,
          'step': 1,
        }),
      ),
      throwsA(
        isA<DshRpcException>().having(
          (e) => e.code,
          'code',
          'session/assistant-gap',
        ),
      ),
    );
    apply(projection.accept(snapshot(-1, [])));
    apply(
      projection.accept(
        liveFrame({
          'type': 'start',
          'revision': 1,
          'attemptId': 'a',
          'startedAfterSeq': -1,
          'turn': 1,
          'step': 1,
        }),
      ),
    );
    expect(
      () => projection.accept(
        liveFrame({
          'type': 'chunk',
          'revision': 2,
          'attemptId': 'a',
          'index': 1,
          'time': 1,
          'chunk': {'type': 'text-delta', 'index': 0, 'text': 'gap'},
        }),
      ),
      throwsA(isA<DshRpcException>()),
    );
  });

  test(
    'idle clears streaming without completing an interrupted tool or turn',
    () {
      apply(
        projection.accept(
          snapshot(2, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, 'run'),
            record(2, 'tool/call', {
              'turn': 1,
              'step': 1,
              'callId': 'pending',
              'name': 'unknown',
              'arguments': '{}',
            }),
          ]),
        ),
      );
      expect(state.status, ChatStatus.streaming);
      apply(projection.idle(throughSeq: 1));
      expect(state.status, ChatStatus.streaming);
      apply(projection.idle(throughSeq: 2));
      expect(state.status, ChatStatus.ready);
      expect(state.tools.single.status, ToolStatus.running);
      expect(state.messages.every((m) => !m.isStreaming), isTrue);
      expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
    },
  );

  test(
    'todos baseline, whole writes and turn/start project as visible steps',
    () {
      apply(
        projection.accept(
          snapshot(
            0,
            [user(0, 'plan')],
            values: {
              'todos': [
                {'content': 'first', 'status': 'in_progress'},
                {'content': 'second', 'status': 'pending'},
              ],
            },
          ),
        ),
      );
      expect(state.tools.single.content!.steps.map((s) => s.status), [
        StepState.running,
        StepState.pending,
      ]);
      apply(
        projection.accept(
          record(1, 'todo/write', {
            'todos': [
              {'content': 'first', 'status': 'completed'},
              {'content': 'second', 'status': 'completed'},
            ],
          }),
        ),
      );
      expect(
        state.tools.single.content!.steps.every(
          (s) => s.status == StepState.completed,
        ),
        isTrue,
      );
      apply(projection.accept(record(2, 'turn/start', {'turn': 2})));
      expect(state.tools.where((t) => t.content!.steps.isNotEmpty), isEmpty);
    },
  );

  test('unknown tool output and failure identity stay lossless and do not become actions', () {
    apply(projection.accept(snapshot(0, [user(0, 'question')])));
    apply(
      projection.accept(
        record(1, 'tool/call', {
          'turn': 1,
          'step': 1,
          'callId': 'x',
          'name': 'future_tool',
          'arguments': '{invalid-json',
        }),
      ),
    );
    apply(
      projection.accept(
        record(2, 'tool/result', {
          'turn': 1,
          'step': 1,
          'message': {
            'source': {'callId': 'x'},
            'isError': true,
            'content': [
              {
                'type': 'future-block',
                'payload': {'tail': 'opaque-尾部'},
              },
              {'type': 'text', 'text': 'ask_user_question is only text'},
            ],
          },
          'error': {'name': 'Failure', 'code': 'X', 'reason': 'raw reason'},
          'meta': {
            'anything': [1, 2],
          },
        }),
      ),
    );
    final tool = state.tools.single;
    expect(tool.name, 'future_tool');
    expect(tool.status, ToolStatus.failed);
    expect(tool.content!.reasoning, contains('{invalid-json'));
    expect(tool.content!.reasoning, contains('opaque-尾部'));
    expect(tool.content!.reasoning, contains('anything'));
    expect(tool.detail, contains('raw reason'));
    expect(
      seen.where(
        (e) =>
            e.kind == ChatEventKind.question ||
            e.kind == ChatEventKind.approval,
      ),
      isEmpty,
    );
  });

  test('surface replacement removes the addressed rows and keeps non-human context distinct', () {
    apply(
      projection.accept(
        snapshot(1, [user(0, 'old'), assistant(1, 'old reply')]),
      ),
    );
    apply(
      projection.accept(
        record(
          2,
          'user/message',
          {
            'id': 'checkpoint',
            'source': {'kind': 'compact-checkpoint'},
            'content': [
              {'type': 'text', 'text': 'summary'},
            ],
          },
          surfaceOp: {'op': 'replace', 'startSeq': 0, 'endSeq': 1},
        ),
      ),
    );
    expect(state.messages.single.text, 'summary');
    expect(state.messages.single.role, ChatRole.system);
    expect(state.needsResync, isFalse);
  });

  group('model retries', () {
    Map<String, Object?> failedAttempt(int seq) =>
        record(seq, 'assistant/attempt', {
          'turn': 1,
          'step': 1,
          'stream': [
            {
              'type': 'chunk',
              'time': 1,
              'chunk': {
                'type': 'finish',
                'reason': {
                  'kind': 'error',
                  'failure': {'message': 'busy', 'code': 'SERVER'},
                },
              },
            },
          ],
        });
    Map<String, Object?> retry(int seq, int attempt) =>
        record(seq, 'llm/retry', {
          'retryId': 'r$attempt',
          'turn': 1,
          'step': 1,
          'provider': 'p',
          'mode': 'normal',
          'retry': attempt,
          'maxRetries': 5,
          'delayMs': 10,
          'failure': {'message': 'busy', 'code': 'SERVER'},
        });
    List<String> retryRows() => [
      for (final m in state.messages)
        if (m.role == ChatRole.system && m.text.startsWith('模型请求')) m.text,
    ];

    test('back-to-back retries read as one line with the latest count', () {
      apply(
        projection.accept(
          snapshot(11, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '问'),
            failedAttempt(2),
            retry(3, 1),
            record(4, 'llm/retry-started', {'retryId': 'r1'}),
            failedAttempt(5),
            retry(6, 2),
            record(7, 'llm/retry-started', {'retryId': 'r2'}),
            failedAttempt(8),
            retry(9, 3),
            record(10, 'llm/retry-started', {'retryId': 'r3'}),
            assistant(11, '答'),
          ]),
        ),
      );
      final rows = retryRows();
      expect(rows, hasLength(1));
      // The answer came after it: the row says the retries worked, in the past.
      expect(rows.single, '模型请求失败，重试 3 次后恢复');
      expect(state.messages.map((m) => m.text).last, '答');
    });

    test('a retry after the model said something starts a new line', () {
      apply(
        projection.accept(
          snapshot(4, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '问'),
            retry(2, 1),
            assistant(3, '先说一句'),
            retry(4, 2),
          ]),
        ),
      );
      final rows = retryRows();
      expect(rows, hasLength(2));
      expect(rows.first, '模型请求失败，重试 1 次后恢复');
      // Still the newest thing in a running turn: it is retrying right now.
      expect(rows.last, startsWith('模型请求失败，正在重试（第 2/5 次）'));
    });

    test('retries that end in the failure leave the cause to its card', () {
      apply(
        projection.accept(
          snapshot(7, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '问'),
            failedAttempt(2),
            retry(3, 1),
            failedAttempt(4),
            retry(5, 2),
            failedAttempt(6),
            record(7, 'turn/end', {
              'turn': 1,
              'reason': {
                'kind': 'error',
                'error': {'message': 'busy', 'code': 'SERVER'},
              },
            }),
          ]),
        ),
      );
      expect(retryRows(), ['模型请求重试 2 次后仍失败']);
      final notices = state.messages.where((m) => m.role == ChatRole.notice);
      expect(notices.single.notice!.kind, TurnNoticeKind.failed);
      // The cause is said once, on the card.
      expect(
        state.messages.where((m) => m.text.contains('busy')),
        hasLength(1),
      );
    });

    test('a provider reply in JSON is read, not repeated raw', () {
      const raw =
          '503: {"message":"QA temporary failure","type":"server_error"}';
      apply(
        projection.accept(
          snapshot(3, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '问'),
            record(2, 'llm/retry', {
              'retryId': 'r1',
              'turn': 1,
              'step': 1,
              'retry': 1,
              'maxRetries': 5,
              'delayMs': 10,
              'failure': {'message': raw, 'code': 'SERVER'},
            }),
            record(3, 'turn/end', {
              'turn': 1,
              'reason': {
                'kind': 'error',
                'error': {'message': raw, 'code': 'SERVER'},
              },
            }),
          ]),
        ),
      );
      final card = state.messages.singleWhere(
        (m) => m.role == ChatRole.notice,
      );
      expect(card.text, '服务端返回 503：QA temporary failure（SERVER）');
      // The raw reply stays available in the details.
      expect(card.notice!.detail, contains('server_error'));
      expect(
        state.messages.where((m) => m.text.contains('{')),
        isEmpty,
      );
    });
  });

  group('provider refusal', () {
    // DSH 0.2.2-rc.3 reports a provider's content refusal as CONTENT_REFUSED
    // (it was MALFORMED_RESPONSE before); its upgrade guide asks clients to
    // say the provider refused. The message is the adapter's English text,
    // with the provider's explanation after the colon when there is one.
    String refusalCard(String message) {
      apply(
        projection.accept(
          snapshot(2, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '问'),
            record(2, 'turn/end', {
              'turn': 1,
              'reason': {
                'kind': 'error',
                'error': {'message': message, 'code': 'CONTENT_REFUSED'},
              },
            }),
          ]),
        ),
      );
      return state.messages
          .singleWhere((m) => m.role == ChatRole.notice)
          .text;
    }

    test('a content refusal is named as the provider refusing', () {
      expect(
        refusalCard(
          'DeepSeek refused to answer under its content safety review',
        ),
        '模型提供方拒绝回答：请求未通过内容安全审查。',
      );
    });

    test('a content refusal keeps the provider explanation', () {
      expect(
        refusalCard(
          'DeepSeek refused to answer under its content safety review: '
          'image blocked',
        ),
        '模型提供方拒绝回答：请求未通过内容安全审查（image blocked）。',
      );
    });
  });

  group('workspace changes', () {
    // Order as recorded on the emulator: the Host announces the turn's
    // changes after the last step, just before the turn ends.
    List<Map<String, Object?>> changedTurn() => [
      record(0, 'turn/start', {'turn': 1}),
      user(1, 'WRITE b.txt'),
      assistant(2, '完成。'),
      record(3, 'workspace/changes', {'turn': 1}),
      record(4, 'turn/end', {
        'turn': 1,
        'reason': {'kind': 'completed'},
      }),
    ];

    test('the announcement becomes one row that points at the record', () {
      apply(projection.accept(snapshot(4, changedTurn())));
      final rows = state.messages.where((m) => m.changes != null).toList();
      expect(rows, hasLength(1));
      expect(rows.single.role, ChatRole.system);
      expect(rows.single.changes, const WorkspaceChangesRef(seq: 3, turn: 1));
      expect(rows.single.seq, 3);
      // It closes the turn: after the answer, before anything else.
      expect(state.messages.last, same(rows.single));
      // The answer is still the turn's final answer.
      expect(
        state.messages.singleWhere((m) => m.role == ChatRole.assistant)
            .isFinalAnswer,
        isTrue,
      );
    });

    test('a malformed announcement adds nothing', () {
      final records = changedTurn();
      records[3] = record(3, 'workspace/changes', {'turn': 'five'});
      apply(projection.accept(snapshot(4, records)));
      expect(state.messages.where((m) => m.changes != null), isEmpty);
    });
  });

  group('a forked ending', () {
    // A rewind child inherits its parent up to the cut. When the cut fell just
    // after a turn had opened, the engine closes that empty turn with the
    // forked reason: nothing happened in it, so it is the seam of the rewind,
    // not news for the reader.
    Map<String, Object?> forkedEnd(int seq, int turn) => record(seq, 'turn/end', {
      'turn': turn,
      'reason': {'kind': 'forked'},
    });
    Map<String, Object?> injected(int seq) => record(seq, 'user/message', {
      'id': 'm$seq',
      'source': {'kind': 'plugin:memory'},
      'content': [
        {'type': 'text', 'text': 'memory notes'},
      ],
    });

    test('an empty turn closed at the fork point leaves no card', () {
      apply(
        projection.accept(
          snapshot(7, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '第一轮'),
            assistant(2, '第一轮回答'),
            record(3, 'turn/end', {
              'turn': 1,
              'reason': {'kind': 'completed'},
            }),
            record(4, 'turn/start', {'turn': 2}),
            injected(5),
            forkedEnd(6, 2),
            record(7, 'session/end-seed', {'inherited': true}),
          ]),
        ),
      );
      expect(state.messages.where((m) => m.role == ChatRole.notice), isEmpty);
      expect(state.messages.map((m) => m.text), ['第一轮', '第一轮回答']);
    });

    test('a turn cut after it said something still says it was forked', () {
      apply(
        projection.accept(
          snapshot(4, [
            record(0, 'turn/start', {'turn': 1}),
            user(1, '做一半'),
            assistant(2, '正在处理'),
            forkedEnd(3, 1),
            record(4, 'session/end-seed', {'inherited': true}),
          ]),
        ),
      );
      final notices = state.messages.where((m) => m.role == ChatRole.notice);
      expect(notices.single.notice!.kind, TurnNoticeKind.forked);
    });
  });

  test('only completed turn/end reports complete; failure and cancellation remain explicit', () {
    for (final kind in [
      'error',
      'aborted',
      'interrupted',
      'max-tokens',
      'blocked',
      'completed',
    ]) {
      projection = DshSessionProjection(sessionId: 'parent', generation: 3);
      state = ChatState.empty();
      seen.clear();
      apply(projection.accept(snapshot(0, [user(0, 'prompt')])));
      apply(
        projection.accept(
          record(1, 'turn/end', {
            'turn': 1,
            'reason': {
              'kind': kind,
              if (kind == 'error')
                'error': {'code': 'PROVIDER', 'message': 'provider failed'},
            },
          }),
        ),
      );
      expect(
        seen.any((e) => e.kind == ChatEventKind.turnComplete),
        kind == 'completed',
      );
      // A turn ending is durable conversation content, never a transport
      // failure: the connection banner and its retry stay out of it.
      expect(state.error, isNull);
      expect(seen.where((e) => e.kind == ChatEventKind.error), isEmpty);
      if (kind == 'completed') {
        expect(state.messages.where((m) => m.role == ChatRole.notice), isEmpty);
      } else {
        final notice = state.messages.last.notice!;
        expect(state.messages.last.role, ChatRole.notice);
        expect(notice.kind.name, isNotEmpty);
        if (kind == 'error') {
          expect(notice.code, 'PROVIDER');
          expect(notice.message, contains('provider failed'));
          expect(notice.isFailure, isTrue);
        }
      }
      expect(state.messages.every((m) => !m.isStreaming), isTrue);
    }
  });

  test('catalog refresh preserves true child addresses and one-shot read-only mode', () {
    apply(projection.accept(snapshot(0, [user(0, 'delegate')])));
    const address = SubagentAddress(
      parentSessionId: 'parent',
      childSessionId: 'child',
      mode: SubagentMode.oneShot,
    );
    apply(
      projection.catalog([
        const AgentTask(
          id: 'child',
          name: 'worker',
          task: 'work',
          status: AgentState.waiting,
          address: address,
        ),
      ]),
    );
    expect(state.tools.single.content!.agents.single.address, address);
    expect(state.tools.single.content!.agents.single.address!.canSend, isFalse);
    expect(
      () => state.tools.single.content!.agents.add(
        const AgentTask(id: 'bad', name: '', task: ''),
      ),
      throwsUnsupportedError,
    );
  });

  test('a human echo inside a live turn never reads as the turn finishing', () {
    // Real journal shape: the prompt is spliced into the inbox, then echoed
    // onto the surface as its own user row while the turn keeps running.
    apply(
      projection.accept(
        snapshot(5, [
          assistant(0, 'first answer'),
          record(1, 'step/end', {'turn': 3, 'step': 1}),
          record(2, 'turn/end', {
            'turn': 3,
            'reason': {'kind': 'completed'},
          }),
          user(3, 'second prompt'),
          record(4, 'turn/start', {'turn': 4}),
          record(5, 'step/start', {'turn': 4, 'step': 1}),
        ]),
      ),
    );
    expect(state.status, ChatStatus.streaming);
    // The prompt is echoed onto the surface as a closed user row while the
    // turn keeps running; its delta must not state "the turn is over".
    apply(projection.accept(user(6, 'second prompt')));
    expect(
      state.status,
      ChatStatus.streaming,
      reason: 'a closed user row must not state "the turn is over"',
    );
    expect(state.messages.any((m) => m.isStreaming), isTrue);
    expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
    // Only the durable ending closes it; no retry or completion is invented.
    apply(
      projection.accept(
        record(7, 'turn/end', {
          'turn': 4,
          'reason': {
            'kind': 'aborted',
            'reason': {'kind': 'user'},
          },
        }),
      ),
    );
    expect(state.status, ChatStatus.ready);
    expect(state.messages.every((m) => !m.isStreaming), isTrue);
    expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
  });

  test(
    'a scheduled model retry keeps the turn running through a stale idle read',
    () {
      apply(
        projection.accept(
          snapshot(3, [
            user(0, 'run it'),
            record(1, 'turn/start', {'turn': 5}),
            record(2, 'step/start', {'turn': 5, 'step': 1}),
            record(3, 'assistant/attempt', {
              'turn': 5,
              'step': 1,
              'stream': [
                {
                  'type': 'chunk',
                  'time': 1,
                  'chunk': {
                    'type': 'finish',
                    'reason': {
                      'kind': 'error',
                      'failure': {
                        'message': 'stream idle timeout',
                        'code': 'TIMEOUT',
                      },
                    },
                  },
                },
              ],
            }),
          ]),
        ),
      );
      expect(state.status, ChatStatus.streaming);
      final announced = DateTime.now().millisecondsSinceEpoch;
      apply(
        projection.accept(
          record(4, 'llm/retry', {
            'retryId': 'r1',
            'turn': 5,
            'step': 1,
            'provider': 'p',
            'mode': 'normal',
            'retry': 1,
            'maxRetries': 5,
            'delayMs': 491.5,
            'failure': {'message': 'stream idle timeout', 'code': 'TIMEOUT'},
          }, time: announced),
        ),
      );
      expect(state.status, ChatStatus.streaming);
      // The retry is durable progress and must be readable, not swallowed: the
      // person sees that the model request failed and is being retried.
      final retryRow = state.messages.singleWhere(
        (m) => m.text.startsWith('模型请求失败，正在重试'),
      );
      expect(retryRow.role, ChatRole.system);
      expect(retryRow.text, contains('1/5'));
      expect(retryRow.text, contains('stream idle timeout'));
      // A state read that says "not running" cannot settle a turn the engine is
      // about to retry: the retry window must stay visibly live.
      apply(projection.idle(throughSeq: 4));
      expect(state.status, ChatStatus.streaming);
      expect(state.messages.any((m) => m.isStreaming), isTrue);
      expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
      apply(
        projection.accept(
          record(5, 'llm/retry-started', {
            'retryId': 'r1',
            'turn': 5,
            'step': 1,
            'retry': 1,
          }),
        ),
      );
      expect(state.status, ChatStatus.streaming);
      apply(
        projection.accept(
          record(6, 'turn/end', {
            'turn': 5,
            'reason': {'kind': 'completed'},
          }),
        ),
      );
      expect(state.status, ChatStatus.ready);
      expect(
        seen.where((e) => e.kind == ChatEventKind.turnComplete),
        hasLength(1),
      );
    },
  );

  test('an old retry window cannot hold a dead turn open forever', () {
    // Negative control for the retry guard: once the announced delay has long
    // passed with no progress, a not-running state read must be trusted, so an
    // engine that died mid-retry still returns the conversation to ready.
    final stale = DateTime.now().millisecondsSinceEpoch - 120000;
    apply(
      projection.accept(
        snapshot(4, [
          user(0, 'run it'),
          record(1, 'turn/start', {'turn': 5}),
          record(2, 'step/start', {'turn': 5, 'step': 1}),
          record(3, 'assistant/attempt', {
            'turn': 5,
            'step': 1,
            'stream': <Object?>[],
          }),
          record(4, 'llm/retry', {
            'retryId': 'r1',
            'turn': 5,
            'step': 1,
            'provider': 'p',
            'mode': 'normal',
            'retry': 1,
            'maxRetries': 5,
            'delayMs': 500,
            'failure': {'message': 'boom', 'code': 'SERVER'},
          }, time: stale),
        ]),
      ),
    );
    expect(state.status, ChatStatus.streaming);
    apply(projection.idle(throughSeq: 4));
    expect(state.status, ChatStatus.ready);
    expect(state.messages.every((m) => !m.isStreaming), isTrue);
    expect(seen.where((e) => e.kind == ChatEventKind.turnComplete), isEmpty);
  });

  test(
    'invalid snapshot identity and missing tail never publish partial windows',
    () {
      expect(
        () => projection.accept({
          ...snapshot(-1, []),
          'header': {'id': 'other'},
        }),
        throwsA(isA<DshRpcException>()),
      );
      expect(
        () => projection.accept(snapshot(2, [user(0, 'missing tail')])),
        throwsA(isA<DshRpcException>()),
      );
      expect(seen, isEmpty);
    },
  );
}
